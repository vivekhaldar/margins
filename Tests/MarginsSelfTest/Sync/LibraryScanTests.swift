import Foundation
@testable import MarginsCore

func runLibraryScanTests() {
    test("SyncDocumentHeader reads ID and title, and rejects non-documents") {
        var doc = MarginsDocument()
        doc.snapshot(html: "<h1>Header <em>only</em></h1><p>Body</p>", slug: "init", author: .you)
        let data = try doc.encoded()
        let header = try SyncDocumentHeader.decode(data)
        check(header.id == doc.id && header.title == doc.title, "header matches the full decode")
        for bad in ["{}", "not json", #"{"html":"<p>x</p>"}"#, #"{"html":"","intents":{},"versions":[],"nextStep":1}"#] {
            check((try? SyncDocumentHeader.decode(Data(bad.utf8))) == nil, "header rejects \(bad)")
        }
        check((try? SyncDocumentHeader.decode(data.prefix(data.count - 20))) == nil, "header rejects a truncated file")
    }

    let done = DispatchSemaphore(value: 0)
    Task {
        do { try await checkIncrementalScans() }
        catch { check(false, "library scan test threw \(error)") }
        done.signal()
    }
    done.wait()
}

private final class TestClock: @unchecked Sendable {
    private let lock = NSLock()
    private var date = Date(timeIntervalSince1970: 1_735_689_600)
    func now() -> Date { lock.withLock { date } }
    func advance(_ interval: TimeInterval) { lock.withLock { date += interval } }
}

private func checkIncrementalScans() async throws {
    let fm = FileManager.default
    let dir = fm.temporaryDirectory.appendingPathComponent("margins-scan-\(UUID().uuidString)")
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: dir) }

    func document(_ title: String) -> MarginsDocument {
        var doc = MarginsDocument()
        doc.snapshot(html: "<h1>\(title)</h1>", slug: "init", author: .you)
        return doc
    }
    func fileURL(_ name: String) -> URL { dir.appendingPathComponent("\(name).margins") }

    let clock = TestClock()
    let engine = SyncEngine(backend: InMemorySyncBackend(), documentsFolder: dir,
                            indexURL: dir.appendingPathComponent("sync-index.json"), now: { clock.now() })
    var first = document("AAAA")
    let second = document("Second")
    try first.encoded().write(to: fileURL("First"), options: .atomic)
    try second.encoded().write(to: fileURL("Second"), options: .atomic)
    try Data("not a document".utf8).write(to: fileURL("Broken"), options: .atomic)

    let initial = await engine.scanLocalLibrary()
    var stats = await engine.lastScanStats()
    check(stats == LibraryScanStats(filesRead: 3, filesDecoded: 3), "first scan reads every file")
    check(initial.entries.count == 2, "first scan skips the unreadable file")

    let repeated = await engine.scanLocalLibrary()
    stats = await engine.lastScanStats()
    check(stats == LibraryScanStats(), "second scan of an unchanged library reads and decodes nothing")
    check(repeated == initial, "second scan leaves the index unchanged")

    // Same size and modified time, different contents.
    let modified = try fm.attributesOfItem(atPath: fileURL("First").path)[.modificationDate] as Any
    first.html = "<h1>BBBB</h1>"
    try first.encoded().write(to: fileURL("First"), options: .atomic)
    try fm.setAttributes([.modificationDate: modified], ofItemAtPath: fileURL("First").path)
    let edited = await engine.scanLocalLibrary()
    stats = await engine.lastScanStats()
    check(stats == LibraryScanStats(filesRead: 1, filesDecoded: 1), "only the edited file is re-read")
    check(edited.entry(for: first.id)?.title == "BBBB", "an edit that preserves size and modified time is seen")

    try fm.setAttributes([.modificationDate: Date()], ofItemAtPath: fileURL("Second").path)
    _ = await engine.scanLocalLibrary()
    stats = await engine.lastScanStats()
    check(stats == LibraryScanStats(filesRead: 1, filesDecoded: 0), "a touched file is hashed but not decoded")

    clock.advance(LibraryScanCache.verificationInterval)
    _ = await engine.scanLocalLibrary()
    stats = await engine.lastScanStats()
    check(stats == LibraryScanStats(filesRead: 3, filesDecoded: 0), "the hourly check re-hashes without decoding")

    try fm.removeItem(at: fileURL("Second"))
    let removed = await engine.scanLocalLibrary()
    check(removed.entry(for: second.id) == nil, "a deleted file leaves the index")

    // Legacy file: migrated once, then cached.
    var fields = try JSONSerialization.jsonObject(with: document("Legacy").encoded()) as? [String: Any] ?? [:]
    fields["id"] = nil
    try JSONSerialization.data(withJSONObject: fields).write(to: fileURL("Legacy"), options: .atomic)
    let migrated = await engine.scanLocalLibrary()
    let onDisk = try SyncDocumentHeader.decode(Data(contentsOf: fileURL("Legacy"))).id
    check(onDisk != nil && migrated.entry(forFilename: "Legacy.margins")?.docID == onDisk, "a legacy ID is persisted by the scan")
    _ = await engine.scanLocalLibrary()
    let settled = await engine.scanLocalLibrary()
    stats = await engine.lastScanStats()
    check(stats == LibraryScanStats() && settled.entry(forFilename: "Legacy.margins")?.docID == onDisk, "a migrated file settles into the cache")
}
