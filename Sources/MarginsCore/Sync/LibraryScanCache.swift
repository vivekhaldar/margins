import Darwin
import Foundation

/// Cheap file identity from `stat`. Any write or atomic replace changes at least one field.
struct FileStamp: Equatable, Sendable {
    let size: Int64
    let inode: UInt64
    let modified: Date
    private let modifiedNanoseconds: Int64
    private let changedNanoseconds: Int64

    init?(url: URL) {
        var info = stat()
        guard stat(url.path, &info) == 0 else { return nil }
        size = Int64(info.st_size)
        inode = UInt64(info.st_ino)
        modifiedNanoseconds = Self.nanoseconds(info.st_mtimespec)
        changedNanoseconds = Self.nanoseconds(info.st_ctimespec)
        modified = Date(timeIntervalSince1970: Double(info.st_mtimespec.tv_sec) + Double(info.st_mtimespec.tv_nsec) / 1e9)
    }

    private static func nanoseconds(_ time: timespec) -> Int64 {
        Int64(time.tv_sec) * 1_000_000_000 + Int64(time.tv_nsec)
    }
}

/// What a library scan needs to know about one file, without its decoded contents.
struct ScannedFile: Sendable {
    let url: URL
    let docID: UUID
    let title: String
    let hash: String
    let mtime: Date

    var filename: String { url.lastPathComponent }
}

/// Work done by the most recent library scan.
public struct LibraryScanStats: Equatable, Sendable {
    /// Files whose bytes were read and hashed.
    public internal(set) var filesRead = 0
    /// Files whose JSON was decoded.
    public internal(set) var filesDecoded = 0
}

/// Remembers each library file's ID, title and hash so unchanged files are never re-read.
/// In memory only: the first scan after launch reads every file once.
struct LibraryScanCache: Sendable {
    /// Even files with a matching stamp are re-hashed this often.
    static let verificationInterval: TimeInterval = 60 * 60

    private struct Record {
        let stamp: FileStamp
        let hash: String
        /// Nil when the bytes aren't a valid document.
        let summary: Summary?
    }

    private struct Summary {
        let docID: UUID
        let title: String
    }

    private var records: [String: Record] = [:]
    private var lastVerified: Date?
    private(set) var stats = LibraryScanStats()

    /// Returns the readable documents among `urls`, reading only files that changed since the last scan.
    mutating func scan(_ urls: [URL], index: SyncIndex, now: Date) throws -> [ScannedFile] {
        stats = LibraryScanStats()
        let elapsed = lastVerified.map { now.timeIntervalSince($0) }
        let verifying = elapsed.map { $0 < 0 || $0 >= Self.verificationInterval } ?? true

        var files: [ScannedFile] = []
        for url in urls {
            // Release each file's bytes before reading the next.
            let file = try autoreleasepool { try scanFile(at: url, index: index, trustStamp: !verifying) }
            if let file { files.append(file) }
        }
        let names = Set(urls.map(\.lastPathComponent))
        records = records.filter { names.contains($0.key) }
        if verifying { lastVerified = now }
        return files
    }

    private mutating func scanFile(at url: URL, index: SyncIndex, trustStamp: Bool) throws -> ScannedFile? {
        // Stamp before reading: a write that lands mid-read leaves a stale stamp, so the next scan re-reads.
        guard let stamp = FileStamp(url: url) else { return nil }
        let name = url.lastPathComponent
        let cached = records[name]
        if trustStamp, let cached, cached.stamp == stamp { return Self.scannedFile(at: url, from: cached) }

        let data: Data
        do { data = try Data(contentsOf: url) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
        stats.filesRead += 1
        let hash = SyncEngine.sha256Hex(data)

        let summary: Summary?
        if let cached, cached.hash == hash {
            summary = cached.summary
        } else {
            stats.filesDecoded += 1
            do {
                let header = try SyncDocumentHeader.decode(data)
                guard let docID = header.id else { return try migrateLegacyFile(at: url, index: index) }
                summary = Summary(docID: docID, title: header.title)
            } catch is DecodingError {
                summary = nil
            }
        }
        let record = Record(stamp: stamp, hash: hash, summary: summary)
        records[name] = record
        return Self.scannedFile(at: url, from: record)
    }

    /// Files without an ID take the full, coordinated migration. The rewritten file is cached by the next scan.
    private mutating func migrateLegacyFile(at url: URL, index: SyncIndex) throws -> ScannedFile? {
        records[url.lastPathComponent] = nil
        do {
            let file = try SyncDocument.load(at: url, index: index)
            return ScannedFile(url: url, file: file, fallbackDate: Date())
        } catch is DecodingError {
            return nil
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private static func scannedFile(at url: URL, from record: Record) -> ScannedFile? {
        guard let summary = record.summary else { return nil }
        return ScannedFile(url: url, docID: summary.docID, title: summary.title,
                           hash: record.hash, mtime: record.stamp.modified)
    }
}

extension ScannedFile {
    init(url: URL, file: SyncDocument, fallbackDate: Date) {
        self.init(url: url, docID: file.document.id, title: file.document.title,
                  hash: SyncEngine.sha256Hex(file.data), mtime: FileStamp(url: url)?.modified ?? fallbackDate)
    }
}
