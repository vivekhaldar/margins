import CryptoKit
import Foundation
import OSLog

extension SyncEngine {
    // MARK: - Library scan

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

    /// Work done by the most recent scan; an unchanged library reads and decodes nothing.
    public func lastScanStats() -> LibraryScanStats { scanCache.stats }

    func scanLibrary() throws -> SyncIndex {
        let fm = FileManager.default
        try fm.createDirectory(at: documentsFolder, withIntermediateDirectories: true)
        let urls = try fm.contentsOfDirectory(at: documentsFolder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
            .filter { $0.pathExtension == MarginsDocument.fileExtension }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }

        var grouped: [UUID: [ScannedFile]] = [:]
        var orderedIDs: [UUID] = []
        for scanned in try scanCache.scan(urls, index: index, now: now()) {
            if grouped[scanned.docID] == nil { orderedIDs.append(scanned.docID) }
            grouped[scanned.docID, default: []].append(scanned)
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
        let reassignedScanned = ScannedFile(url: duplicate.url, file: reassigned, fallbackDate: duplicate.mtime)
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
        if var existing = index.entry(for: scanned.docID) {
            let changed = existing.lastSyncedContentHash != scanned.hash || existing.filename != scanned.filename
            existing.filename = scanned.filename
            existing.title = scanned.title
            existing.modifiedAt = scanned.mtime
            if existing.state != .conflict {
                existing.state = changed ? .pendingUpload : .synced
            }
            index.setEntry(existing)
        } else {
            index.setEntry(SyncEntry(
                docID: scanned.docID,
                filename: scanned.filename,
                title: scanned.title,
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
}
