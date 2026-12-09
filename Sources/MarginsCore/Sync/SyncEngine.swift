import CryptoKit
import Foundation
import OSLog

public enum SyncStatus: Equatable, Sendable {
    case disconnected
    case synced(Date?)
    case syncing
    case offline(pendingCount: Int)
    case conflict(count: Int)
    case error(String)

    public var label: String {
        switch self {
        case .disconnected: return "Local"
        case .synced: return "Synced"
        case .syncing: return "Syncing…"
        case .offline: return "Offline"
        case .conflict(let count): return count > 1 ? "\(count) Conflicts" : "Conflict"
        case .error: return "Sync Error"
        }
    }
}

public enum SyncEvent: Sendable {
    case statusChanged(SyncStatus)
    case indexUpdated(SyncIndex)
    case documentPulled(docID: UUID, url: URL)
    case documentAutoMerged(docID: UUID, url: URL)
    case conflictCreated(docID: UUID, localURL: URL, conflictURL: URL)
    case conflictsUpdated(docID: UUID, hunks: [ConflictHunk])
}

/// Local-first background sync engine coordinating `~/Documents/Margins/*.margins`,
/// `sync-index.json`, and a pluggable `SyncBackend` (Google Drive).
public actor SyncEngine {
    let backend: SyncBackend
    public let documentsFolder: URL
    public let indexURL: URL
    public nonisolated let baseStore: SyncBaseStore
    let hostName: String
    let now: @Sendable () -> Date
    var onEvent: (@Sendable (SyncEvent) -> Void)?
    var canOverwriteLocalFile: (@Sendable (UUID, URL) async -> Bool)?
    var prepareLocalOverwrite: (@Sendable (UUID, URL, Data) async -> Bool)?
    var willWriteLocalFile: (@Sendable (URL, Data) async -> Void)?

    public internal(set) var index: SyncIndex
    public private(set) var status: SyncStatus = .disconnected
    private var isSyncing = false
    var pendingFollowUpPushURLs: Set<URL> = []

    public init(backend: SyncBackend,
                documentsFolder: URL,
                indexURL: URL,
                hostName: String = ProcessInfo.processInfo.hostName,
                now: @escaping @Sendable () -> Date = { Date() },
                onEvent: (@Sendable (SyncEvent) -> Void)? = nil) {
        self.backend = backend
        self.documentsFolder = documentsFolder.standardizedFileURL
        self.indexURL = indexURL.standardizedFileURL
        self.baseStore = SyncBaseStore(rootDirectory: self.indexURL.deletingLastPathComponent())
        self.hostName = hostName
        self.now = now
        self.onEvent = onEvent
        self.index = SyncIndex.load(from: indexURL)
    }

    public func setEventHandler(_ handler: (@Sendable (SyncEvent) -> Void)?) {
        self.onEvent = handler
    }

    public func setCanOverwriteLocalFile(_ handler: (@Sendable (UUID, URL) async -> Bool)?) {
        self.canOverwriteLocalFile = handler
    }

    public func setPrepareLocalOverwrite(_ handler: (@Sendable (UUID, URL, Data) async -> Bool)?) {
        self.prepareLocalOverwrite = handler
    }

    public func setWillWriteLocalFile(_ handler: (@Sendable (URL, Data) async -> Void)?) {
        self.willWriteLocalFile = handler
    }

    public func currentIndex() -> SyncIndex { index }
    public func currentStatus() -> SyncStatus { status }

    /// Scans `documentsFolder` for `.margins` files, updating `sync-index.json` by `doc.id`.
    @discardableResult
    public func scanLocalLibrary() -> SyncIndex {
        do { return try scanLibrary() }
        catch {
            updateStatus(.error(error.localizedDescription))
            return index
        }
    }

    private static let logger = Logger(subsystem: "com.vivekhaldar.margins", category: "SyncEngine")

    private struct ScannedFile {
        let url: URL
        let filename: String
        let file: SyncDocument
        let hash: String
        let mtime: Date
    }

    private func scanLibrary() throws -> SyncIndex {
        let fm = FileManager.default
        try fm.createDirectory(at: documentsFolder, withIntermediateDirectories: true)
        let urls = try fm.contentsOfDirectory(at: documentsFolder, includingPropertiesForKeys: [.contentModificationDateKey], options: [.skipsHiddenFiles])
            .filter { $0.pathExtension == MarginsDocument.fileExtension }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var grouped: [UUID: [ScannedFile]] = [:]
        var orderedIDs: [UUID] = []
        for url in urls {
            let file: SyncDocument
            do { file = try SyncDocument.load(at: url, index: index) }
            catch is DecodingError { continue }
            catch let error as CocoaError where error.code == .fileReadNoSuchFile { continue }
            let mtime = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now()
            let scanned = ScannedFile(
                url: url,
                filename: url.lastPathComponent,
                file: file,
                hash: Self.sha256Hex(file.data),
                mtime: mtime
            )
            let docID = file.document.id
            if grouped[docID] == nil { orderedIDs.append(docID) }
            grouped[docID, default: []].append(scanned)
        }

        var seenIDs = Set<UUID>()
        for docID in orderedIDs {
            guard let candidates = grouped[docID], !candidates.isEmpty else { continue }
            let existing = index.entry(for: docID)
            let canonicalIdx = Self.canonicalCandidateIndex(in: candidates, existing: existing)
            let canonical = candidates[canonicalIdx]
            seenIDs.insert(docID)
            indexScannedFile(canonical)

            for (idx, duplicate) in candidates.enumerated() where idx != canonicalIdx {
                healDuplicateFile(duplicate, originalID: docID, seenIDs: &seenIDs)
            }
        }

        // Clean up local-only entries whose files were removed from disk.
        for (key, entry) in index.entries where !seenIDs.contains(entry.docID) {
            if entry.driveFileId == nil {
                index.entries.removeValue(forKey: key)
            } else if entry.state != .cloudOnly && entry.state != .downloading {
                var updated = entry
                updated.state = .cloudOnly
                index.entries[key] = updated
            }
        }

        persistIndex()
        return index
    }

    private func healDuplicateFile(_ duplicate: ScannedFile, originalID: UUID, seenIDs: inout Set<UUID>) {
        var newID = Self.derivedDuplicateID(from: originalID, filename: duplicate.filename)
        if seenIDs.contains(newID) {
            newID = UUID()
        }
        let reassigned: SyncDocument
        do {
            reassigned = try SyncDocument.reassignID(at: duplicate.url, to: newID)
        } catch {
            Self.logger.error("Failed to reassign duplicate doc.id for \(duplicate.filename, privacy: .public): \(error.localizedDescription, privacy: .public)")
            return
        }
        let mtime = (try? duplicate.url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? duplicate.mtime
        let reassignedScanned = ScannedFile(
            url: duplicate.url,
            filename: duplicate.filename,
            file: reassigned,
            hash: Self.sha256Hex(reassigned.data),
            mtime: mtime
        )
        seenIDs.insert(reassigned.document.id)
        indexScannedFile(reassignedScanned)
        onEvent?(.documentPulled(docID: reassigned.document.id, url: duplicate.url))
    }

    static func derivedDuplicateID(from originalID: UUID, filename: String) -> UUID {
        let digest = Array(SHA256.hash(data: Data("\(originalID.uuidString):\(filename)".utf8)))
        var bytes = Array(digest.prefix(16))
        bytes[6] = (bytes[6] & 0x0F) | 0x50
        bytes[8] = (bytes[8] & 0x3F) | 0x80
        return UUID(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3],
            bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11],
            bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }

    private func indexScannedFile(_ scanned: ScannedFile) {
        let doc = scanned.file.document
        if var existing = index.entry(for: doc.id) {
            let changed = existing.lastSyncedContentHash != scanned.hash || existing.filename != scanned.filename
            existing.filename = scanned.filename
            existing.title = doc.title
            existing.modifiedAt = scanned.mtime
            if existing.state != .conflict {
                existing.state = changed ? .pendingUpload : .synced
            }
            index.setEntry(existing)
        } else {
            index.setEntry(SyncEntry(
                docID: doc.id,
                filename: scanned.filename,
                title: doc.title,
                modifiedAt: scanned.mtime,
                state: .pendingUpload
            ))
        }
    }

    /// Picks the canonical file when multiple files on disk share one `doc.id`.
    /// Prefers non-conflict filenames (matching `existing.filename` first, then synced content hash),
    /// falling back to `existing.filename` if only conflict copies exist.
    private static func canonicalCandidateIndex(in candidates: [ScannedFile], existing: SyncEntry?) -> Int {
        guard candidates.count > 1 else { return 0 }
        let ranked = candidates.enumerated().min { lhs, rhs in
            let lKey = candidateRank(lhs.element, existing: existing)
            let rKey = candidateRank(rhs.element, existing: existing)
            if lKey != rKey { return lKey < rKey }
            return lhs.element.filename < rhs.element.filename
        }
        return ranked?.offset ?? 0
    }

    private static func candidateRank(_ item: ScannedFile, existing: SyncEntry?) -> (Int, Int, Int) {
        let isConflict = isConflictFilename(item.filename) ? 1 : 0
        let matchesExistingName = (item.filename == existing?.filename) ? 0 : 1
        let matchesSyncedHash = (existing?.lastSyncedContentHash != nil && item.hash == existing?.lastSyncedContentHash) ? 0 : 1
        return (isConflict, matchesExistingName, matchesSyncedHash)
    }

    /// Runs a full pull + push cycle. Set `uploadExistingLocal: false` on first connect if the user
    /// chose not to upload pre-existing local documents. Set `lazyDownload: true` to index new remote
    /// documents as `.cloudOnly` without downloading their full JSON immediately.
    @discardableResult
    public func syncAll(uploadExistingLocal: Bool = true, lazyDownload: Bool = false) async -> SyncStatus {
        guard !isSyncing else { return status }
        isSyncing = true
        updateStatus(.syncing)
        defer { isSyncing = false }

        do {
            _ = try scanLibrary()
            let folderID: String
            if let existingFolder = index.folderID {
                folderID = existingFolder
            } else {
                folderID = try await backend.ensureRootFolder()
                index.folderID = folderID
                persistIndex()
            }

            if index.startPageToken == nil {
                try await performInitialPull(folderID: folderID, lazyDownload: lazyDownload)
            } else {
                try await performIncrementalPull(folderID: folderID, lazyDownload: lazyDownload)
            }

            // Push pending local documents.
            let entriesToPush = index.entries.values.filter { entry in
                guard entry.state == .pendingUpload else { return false }
                if entry.driveFileId != nil { return true }
                return uploadExistingLocal
            }
            for entry in entriesToPush {
                try await pushEntry(entry, folderID: folderID)
            }
            try await drainPendingFollowUpPushes(folderID: folderID)

            index.lastSyncedAt = now()
            persistIndex()
            let finalStatus = computeSettledStatus()
            updateStatus(finalStatus)
            return finalStatus
        } catch {
            return handleSyncError(error)
        }
    }

    /// Pushes a single local `.margins` file (called after debounced autosave).
    @discardableResult
    public func pushDocument(at url: URL) async -> SyncStatus {
        let standardized = url.standardizedFileURL
        guard standardized.deletingLastPathComponent() == documentsFolder else {
            return status
        }
        let file: SyncDocument
        do { file = try SyncDocument.load(at: standardized, index: index) }
        catch is DecodingError { return status }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return status }
        catch {
            updateStatus(.error(error.localizedDescription))
            return status
        }
        let doc = file.document
        let hash = Self.sha256Hex(file.data)
        let filename = standardized.lastPathComponent
        var entry = index.entry(for: doc.id) ?? SyncEntry(
            docID: doc.id,
            filename: filename,
            title: doc.title,
            modifiedAt: now(),
            state: .pendingUpload
        )
        entry.filename = filename
        entry.title = doc.title
        entry.modifiedAt = now()
        if entry.state == .conflict {
            index.setEntry(entry)
            persistIndex()
            return status
        }
        if entry.lastSyncedContentHash == hash && entry.driveFileId != nil && entry.state == .synced {
            return status
        }
        entry.state = .pendingUpload
        index.setEntry(entry)
        persistIndex()

        guard !isSyncing else {
            pendingFollowUpPushURLs.insert(standardized)
            return status
        }
        isSyncing = true
        updateStatus(.syncing)
        defer { isSyncing = false }

        do {
            let folderID: String
            if let existing = index.folderID {
                folderID = existing
            } else {
                folderID = try await backend.ensureRootFolder()
                index.folderID = folderID
            }
            try await pushEntry(entry, folderID: folderID)
            try await drainPendingFollowUpPushes(folderID: folderID)
            index.lastSyncedAt = now()
            persistIndex()
            let settled = computeSettledStatus()
            updateStatus(settled)
            return settled
        } catch {
            return handleSyncError(error)
        }
    }

    /// Downloads a `.cloudOnly` document on demand (for example, when opened from the library picker).
    public func ensureLocal(docID: UUID) async throws -> URL {
        guard var entry = index.entry(for: docID) else {
            throw SyncError.invalidResponse("Document not found in sync index.")
        }
        let targetURL = entry.localURL(in: documentsFolder)
        if FileManager.default.fileExists(atPath: targetURL.path), entry.state != .cloudOnly {
            return targetURL
        }
        guard let fileID = entry.driveFileId else {
            throw SyncError.invalidResponse("Document has no remote Drive file ID.")
        }

        entry.state = .downloading
        index.setEntry(entry)
        persistIndex()

        let file = try SyncDocument(await backend.download(fileID: fileID)) { docID }
        let data = file.data
        let doc = file.document
        try FileManager.default.createDirectory(at: documentsFolder, withIntermediateDirectories: true)
        await willWriteLocalFile?(targetURL, data)
        try data.write(to: targetURL, options: .atomic)
        Self.regenerateMarkdown(for: doc, at: targetURL)

        entry.title = doc.title
        entry.lastSyncedContentHash = Self.sha256Hex(data)
        entry.modifiedAt = now()
        entry.state = .synced
        index.setEntry(entry)
        baseStore.saveBase(data, for: docID)
        persistIndex()
        onEvent?(.documentPulled(docID: docID, url: targetURL))
        return targetURL
    }

    public func clearConflict(for docID: UUID) {
        guard var entry = index.entry(for: docID), entry.state == .conflict else { return }
        let localURL = entry.localURL(in: documentsFolder)
        let localHash = (try? Data(contentsOf: localURL)).map(Self.sha256Hex)
        entry.state = (localHash != nil && localHash != entry.lastSyncedContentHash) ? .pendingUpload : .synced
        entry.conflictFilename = nil
        baseStore.removeConflict(for: docID)
        index.setEntry(entry)
        persistIndex()
        onEvent?(.conflictsUpdated(docID: docID, hunks: []))
        updateStatus(computeSettledStatus())
    }

    public func resetSyncState() {
        index = SyncIndex()
        try? FileManager.default.removeItem(at: indexURL)
        baseStore.removeAll()
        updateStatus(.disconnected)
        onEvent?(.indexUpdated(index))
    }

    // MARK: - Status & Persistence

    private func handleSyncError(_ error: Error) -> SyncStatus {
        persistIndex()
        let next: SyncStatus
        if let err = error as? SyncError, err.isOffline {
            next = .offline(pendingCount: index.pendingUploadCount)
        } else {
            next = .error(error.localizedDescription)
        }
        updateStatus(next)
        return next
    }

    func computeSettledStatus() -> SyncStatus {
        let conflicts = index.conflictCount
        if conflicts > 0 { return .conflict(count: conflicts) }
        return .synced(index.lastSyncedAt)
    }

    func persistIndex() {
        try? index.save(to: indexURL)
        onEvent?(.indexUpdated(index))
    }

    func updateStatus(_ newStatus: SyncStatus) {
        status = newStatus
        onEvent?(.statusChanged(newStatus))
    }
}
