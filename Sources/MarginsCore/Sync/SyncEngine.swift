import CryptoKit
import Foundation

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
    var scanCache = LibraryScanCache()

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
        guard let entry = stageLocalEntryForPush(doc: doc, url: standardized, hash: hash) else {
            return status
        }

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
