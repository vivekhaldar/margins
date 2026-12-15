import Foundation
@testable import MarginsCore

func runSyncBaseStoreTests() {
    func scratchRoot() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("margins-basestore-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    let fm = FileManager.default

    test("SyncBaseStore paths live under sync-bases and sync-conflicts") {
        let root = URL(fileURLWithPath: "/tmp/margins-root/./nested/..")
        let store = SyncBaseStore(rootDirectory: root)
        let id = UUID(uuidString: "ABCDEF01-2345-6789-ABCD-EF0123456789")!
        check(store.basesDirectory.path == "/tmp/margins-root/sync-bases", "bases directory is standardized")
        check(store.conflictsDirectory.path == "/tmp/margins-root/sync-conflicts", "conflicts directory is standardized")
        check(store.baseURL(for: id).lastPathComponent == "\(id.uuidString).\(MarginsDocument.fileExtension)", "base file name")
        check(store.conflictURL(for: id).lastPathComponent == "\(id.uuidString).json", "conflict file name")
        check(store.conflictRemoteBaseURL(for: id).lastPathComponent
              == "abcdef01-2345-6789-abcd-ef0123456789.remote-base.\(MarginsDocument.fileExtension)", "remote base uses lowercase id")
    }

    test("SyncBaseStore base snapshots round-trip and are removable") {
        let root = try scratchRoot()
        defer { try? fm.removeItem(at: root) }
        let store = SyncBaseStore(rootDirectory: root)
        var doc = MarginsDocument(html: "<p>Base text</p>")
        doc.nextStep = 7
        check(store.loadBase(for: doc.id) == nil, "missing base loads as nil")
        store.saveBase(doc)
        check(fm.fileExists(atPath: store.baseURL(for: doc.id).path), "saveBase creates the directory and file")
        let loaded = store.loadBase(for: doc.id)
        check(loaded?.html == "<p>Base text</p>" && loaded?.nextStep == 7 && loaded?.id == doc.id, "base round-trips")

        let other = UUID()
        store.saveBase(Data("not json".utf8), for: other)
        check(store.loadBase(for: other) == nil, "corrupt base decodes as nil instead of throwing")
        store.removeBase(for: doc.id)
        check(store.loadBase(for: doc.id) == nil, "removeBase deletes the snapshot")
        store.removeBase(for: UUID())
        check(true, "removing a missing base is harmless")
    }

    test("SyncBaseStore conflict sidecars round-trip with dates and hunks") {
        let root = try scratchRoot()
        defer { try? fm.removeItem(at: root) }
        let store = SyncBaseStore(rootDirectory: root)
        let id = UUID()
        let hunk = ConflictHunk(blockIndex: 2, baseHTML: "<p>a</p>", localHTML: "<p>b</p><p>c</p>", remoteHTML: "<p>d</p>",
                                wordDiffMetadata: [DiffSpan(kind: .removed, text: "b"), DiffSpan(kind: .added, text: "d")])
        let sidecar = ConflictSidecar(docID: id, remoteRevision: "rev-9",
                                      remoteModifiedAt: Date(timeIntervalSince1970: 1_750_000_000),
                                      remoteContentHash: "hash", conflictFilename: "Doc (conflict).margins", hunks: [hunk])
        check(store.loadConflict(for: id) == nil, "missing sidecar is nil")
        store.saveConflict(sidecar)
        let loaded = store.loadConflict(for: id)
        check(loaded == sidecar, "sidecar round-trips exactly")
        check(loaded?.hunks.first?.localBlockCount == 2, "local block count derived from local HTML survives")
        let raw = (try? String(contentsOf: store.conflictURL(for: id), encoding: .utf8)) ?? ""
        check(raw.contains("2025-06-15T") && raw.contains("\"docID\""), "sidecar is ISO-8601 pretty JSON")

        try Data("{".utf8).write(to: store.conflictURL(for: id))
        check(store.loadConflict(for: id) == nil, "corrupt sidecar is nil")
    }

    test("SyncBaseStore promotes a pending remote base and clears conflicts") {
        let root = try scratchRoot()
        defer { try? fm.removeItem(at: root) }
        let store = SyncBaseStore(rootDirectory: root)
        let remote = MarginsDocument(html: "<p>Remote base</p>")
        let id = remote.id
        store.promoteConflictRemoteBase(for: id)
        check(store.loadBase(for: id) == nil, "promoting without a pending base does nothing")

        store.saveBase(MarginsDocument(html: "<p>Old base</p>"))
        store.saveConflictRemoteBase(try remote.encoded(), for: id)
        check(fm.fileExists(atPath: store.conflictRemoteBaseURL(for: id).path), "pending remote base written")
        store.promoteConflictRemoteBase(for: id)
        check(store.loadBase(for: id)?.html == "<p>Remote base</p>", "pending remote base becomes the settled base")
        check(!fm.fileExists(atPath: store.conflictRemoteBaseURL(for: id).path), "pending file removed after promotion")

        store.saveConflict(ConflictSidecar(docID: id, remoteContentHash: "h", hunks: []))
        store.saveConflictRemoteBase(Data("x".utf8), for: id)
        store.removeConflict(for: id)
        check(store.loadConflict(for: id) == nil, "removeConflict deletes the sidecar")
        check(!fm.fileExists(atPath: store.conflictRemoteBaseURL(for: id).path), "removeConflict deletes the pending base")
        check(store.loadBase(for: id) != nil, "removeConflict keeps the settled base")

        store.removeAll()
        check(!fm.fileExists(atPath: store.basesDirectory.path) && !fm.fileExists(atPath: store.conflictsDirectory.path),
              "removeAll deletes both directories")
        store.removeAll()
        check(true, "removeAll on an empty root is harmless")
    }
}
