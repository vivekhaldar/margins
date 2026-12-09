import Foundation

/// Local-only persistence for settled sync base snapshots (`sync-bases/<docID>.margins`)
/// and unresolved conflict sidecars (`sync-conflicts/<docID>.json`).
public struct SyncBaseStore: Sendable {
    public let basesDirectory: URL
    public let conflictsDirectory: URL

    public init(rootDirectory: URL) {
        let root = rootDirectory.standardizedFileURL
        self.basesDirectory = root.appendingPathComponent("sync-bases", isDirectory: true)
        self.conflictsDirectory = root.appendingPathComponent("sync-conflicts", isDirectory: true)
    }

    public func baseURL(for docID: UUID) -> URL {
        basesDirectory.appendingPathComponent("\(docID.uuidString).\(MarginsDocument.fileExtension)")
    }

    public func conflictURL(for docID: UUID) -> URL {
        conflictsDirectory.appendingPathComponent("\(docID.uuidString).json")
    }

    public func saveBase(_ data: Data, for docID: UUID) {
        do {
            try FileManager.default.createDirectory(at: basesDirectory, withIntermediateDirectories: true)
            try data.write(to: baseURL(for: docID), options: .atomic)
        } catch {
            // Base snapshots are a best-effort cache; Version.id fallback covers missing entries.
        }
    }

    public func saveBase(_ document: MarginsDocument) {
        guard let data = try? document.encoded() else { return }
        saveBase(data, for: document.id)
    }

    public func loadBase(for docID: UUID) -> MarginsDocument? {
        guard let data = try? Data(contentsOf: baseURL(for: docID)) else { return nil }
        return try? MarginsDocument.decode(data)
    }

    public func removeBase(for docID: UUID) {
        try? FileManager.default.removeItem(at: baseURL(for: docID))
    }

    public func saveConflict(_ sidecar: ConflictSidecar) {
        do {
            try FileManager.default.createDirectory(at: conflictsDirectory, withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            enc.dateEncodingStrategy = .iso8601
            let data = try enc.encode(sidecar)
            try data.write(to: conflictURL(for: sidecar.docID), options: .atomic)
        } catch {
            // Sidecar persistence failure falls back to the raw conflict copy.
        }
    }

    public func loadConflict(for docID: UUID) -> ConflictSidecar? {
        guard let data = try? Data(contentsOf: conflictURL(for: docID)) else { return nil }
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return try? dec.decode(ConflictSidecar.self, from: data)
    }

    public func conflictRemoteBaseURL(for docID: UUID) -> URL {
        conflictsDirectory.appendingPathComponent("\(docID.uuidString.lowercased()).remote-base.\(MarginsDocument.fileExtension)")
    }

    public func saveConflictRemoteBase(_ data: Data, for docID: UUID) {
        do {
            try FileManager.default.createDirectory(at: conflictsDirectory, withIntermediateDirectories: true)
            try data.write(to: conflictRemoteBaseURL(for: docID), options: .atomic)
        } catch {
            // Non-fatal: resolution still pushes cleanly on success.
        }
    }

    public func promoteConflictRemoteBase(for docID: UUID) {
        let pendingURL = conflictRemoteBaseURL(for: docID)
        guard let data = try? Data(contentsOf: pendingURL) else { return }
        saveBase(data, for: docID)
        try? FileManager.default.removeItem(at: pendingURL)
    }

    public func removeConflict(for docID: UUID) {
        try? FileManager.default.removeItem(at: conflictURL(for: docID))
        try? FileManager.default.removeItem(at: conflictRemoteBaseURL(for: docID))
    }

    public func removeAll() {
        try? FileManager.default.removeItem(at: basesDirectory)
        try? FileManager.default.removeItem(at: conflictsDirectory)
    }
}
