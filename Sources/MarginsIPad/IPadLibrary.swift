import Foundation
import MarginsCore
import MarginsShared

/// Local document library on iPad. Uses the same `Documents/Margins` folder as Google Drive sync
/// (`AppState.documentsFolder`) and migrates files left in the older `Margins Library` directory.
@MainActor
enum IPadLibrary {
    static let lastDocumentKey = "ipadLastDocument"
    private static let legacyFolderName = "Margins Library"

    static var folder: URL { AppState.documentsFolder }

    static func prepare() {
        migrateLegacyLibraryIfNeeded()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    static func documents() -> [URL] {
        prepare()
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        return urls
            .filter { $0.pathExtension.lowercased() == MarginsDocument.fileExtension }
            .sorted { lhs, rhs in
                let l = (try? lhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                let r = (try? rhs.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                if l != r { return l > r }
                return lhs.lastPathComponent.localizedCaseInsensitiveCompare(rhs.lastPathComponent) == .orderedAscending
            }
    }

    static func initialDocumentURL() -> URL {
        prepare()
        if let last = UserDefaults.standard.url(forKey: lastDocumentKey),
           FileManager.default.fileExists(atPath: last.path) {
            return last
        }
        if let first = documents().first { return first }
        return folder.appendingPathComponent("Untitled.margins")
    }

    static func noteOpened(_ url: URL) {
        UserDefaults.standard.set(url, forKey: lastDocumentKey)
    }

    static func createDocument() -> URL {
        prepare()
        let url = AppState.uniqueURL(named: "Untitled", in: folder)
        if let data = try? MarginsDocument().encoded() {
            try? data.write(to: url, options: .atomic)
        }
        return url
    }

    static func importFile(from source: URL) -> URL? {
        prepare()
        // Files already in the library (Files app, open-in-place) open directly instead of being duplicated.
        if contains(source) { return source }
        let accessed = source.startAccessingSecurityScopedResource()
        defer { if accessed { source.stopAccessingSecurityScopedResource() } }
        let dest = uniqueDestination(named: source.lastPathComponent)
        do {
            try FileManager.default.copyItem(at: source, to: dest)
            return dest
        } catch {
            return nil
        }
    }

    static func contains(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL == folder.standardizedFileURL
    }

    static func rename(_ url: URL, to rawName: String) -> URL? {
        let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let safe = trimmed.replacingOccurrences(of: "[/:\\\\]", with: "-", options: .regularExpression)
        let dest = folder.appendingPathComponent(safe).appendingPathExtension(MarginsDocument.fileExtension)
        guard dest.standardizedFileURL != url.standardizedFileURL else { return url }
        guard !FileManager.default.fileExists(atPath: dest.path) else { return nil }
        do {
            try FileManager.default.moveItem(at: url, to: dest)
            moveSidecar(from: url, to: dest, extension: "md")
            moveSidecar(from: url, to: dest, extension: "assets")
            if UserDefaults.standard.url(forKey: lastDocumentKey)?.standardizedFileURL == url.standardizedFileURL {
                noteOpened(dest)
            }
            return dest
        } catch {
            return nil
        }
    }

    static func delete(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("md"))
        try? FileManager.default.removeItem(at: url.deletingPathExtension().appendingPathExtension("assets"))
        if UserDefaults.standard.url(forKey: lastDocumentKey)?.standardizedFileURL == url.standardizedFileURL {
            UserDefaults.standard.removeObject(forKey: lastDocumentKey)
        }
    }

    static func exportHTML(from state: AppState) async -> URL? {
        await state.flushAndSave()
        let page = await state.exportableHTMLDocument()
        let dest = FileManager.default.temporaryDirectory
            .appendingPathComponent(state.doc.title.isEmpty ? "Document" : state.doc.title)
            .appendingPathExtension("html")
        do {
            try page.write(to: dest, atomically: true, encoding: .utf8)
            return dest
        } catch {
            state.lastError = "Couldn't export HTML: \(error.localizedDescription)"
            return nil
        }
    }

    static func markdownURL(for state: AppState) async -> URL {
        await state.flushAndSave()
        return state.markdownURL
    }

    private static func uniqueDestination(named filename: String) -> URL {
        let base = (filename as NSString).deletingPathExtension
        let ext = (filename as NSString).pathExtension
        var dest = folder.appendingPathComponent(filename)
        var n = 2
        while FileManager.default.fileExists(atPath: dest.path) {
            dest = folder.appendingPathComponent("\(base) \(n)").appendingPathExtension(ext)
            n += 1
        }
        return dest
    }

    private static func moveSidecar(from old: URL, to new: URL, extension ext: String) {
        let src = old.deletingPathExtension().appendingPathExtension(ext)
        let dst = new.deletingPathExtension().appendingPathExtension(ext)
        guard FileManager.default.fileExists(atPath: src.path) else { return }
        try? FileManager.default.removeItem(at: dst)
        try? FileManager.default.moveItem(at: src, to: dst)
    }

    /// Moves documents from the pre-parity `Documents/Margins Library` folder into the sync library.
    private static func migrateLegacyLibraryIfNeeded() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let legacy = docs.appendingPathComponent(legacyFolderName, isDirectory: true)
        var isDir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: legacy.path, isDirectory: &isDir), isDir.boolValue else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let items = (try? FileManager.default.contentsOfDirectory(at: legacy, includingPropertiesForKeys: nil)) ?? []
        for item in items {
            let dest = uniqueDestination(named: item.lastPathComponent)
            try? FileManager.default.moveItem(at: item, to: dest)
            if item.pathExtension.lowercased() == MarginsDocument.fileExtension,
               UserDefaults.standard.url(forKey: lastDocumentKey)?.standardizedFileURL == item.standardizedFileURL {
                noteOpened(dest)
            }
        }
        try? FileManager.default.removeItem(at: legacy)
    }
}
