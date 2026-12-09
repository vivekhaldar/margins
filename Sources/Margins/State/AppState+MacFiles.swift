import AppKit
import Foundation
import MarginsCore
import MarginsShared
import UniformTypeIdentifiers

extension AppState {
    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: MarginsDocument.fileExtension) ?? .json]
        panel.directoryURL = Self.documentsFolder
        if panel.runModal() == .OK, let url = panel.url { open(url) }
    }

    func showSavePanel() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: MarginsDocument.fileExtension) ?? .json]
        panel.directoryURL = fileURL.deletingLastPathComponent()
        panel.nameFieldStringValue = fileURL.lastPathComponent
        if panel.runModal() == .OK, let url = panel.url {
            let session = documentSessionID
            Task {
                await flushAndSave()
                guard documentSessionID == session else { return }
                let old = fileURL
                fileURL = url
                saveNow()
                if old != url, isUntitledURL(old) {
                    try? FileManager.default.removeItem(at: old)
                    try? FileManager.default.removeItem(at: old.deletingPathExtension().appendingPathExtension("md"))
                }
            }
        }
    }

    func exportHTML() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.html]
        panel.nameFieldStringValue = doc.title + ".html"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            let page = await exportableHTMLDocument()
            try? page.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    func revealInFinder() { NSWorkspace.shared.activateFileViewerSelecting([fileURL]) }

    func insertImageFromFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, .svg]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        Task {
            for url in panel.urls {
                guard let data = try? Data(contentsOf: url),
                      let mime = Asset.mime(forExtension: url.pathExtension) ?? UTType(filenameExtension: url.pathExtension)?.preferredMIMEType,
                      mime.hasPrefix("image/") else { continue }
                await insertImage(data: data, mime: mime, alt: url.deletingPathExtension().lastPathComponent)
            }
        }
    }

    func revealMarkdown() {
        Task {
            await flushAndSave()
            NSWorkspace.shared.activateFileViewerSelecting([markdownURL])
        }
    }
}
