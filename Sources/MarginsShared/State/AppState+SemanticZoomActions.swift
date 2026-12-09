import Foundation
import MarginsCore

public extension AppState {
    private var promotableSemanticZoomHTML: String? {
        guard semanticZoomStop != .full, !semanticZoomLoading, semanticZoomError == nil,
              let html = semanticZoomHTML else { return nil }
        return try? SemanticZoomHTMLSanitizer.sanitize(html, forPromotion: true)
    }

    func copySemanticZoomMarkdown() {
        guard let html = promotableSemanticZoomHTML else { return }
        PlatformRuntime.services.copyStringToPasteboard(MarkdownExporter.markdown(fromHTML: html))
    }

    func copySemanticZoomRichText() {
        guard let html = promotableSemanticZoomHTML else { return }
        let text = MarkdownExporter.markdown(fromHTML: html)
        PlatformRuntime.services.copyHTMLAndTextToPasteboard(html: html, plainText: text)
    }

    func replaceWithSemanticZoom() {
        guard let html = promotableSemanticZoomHTML else { return }
        let stop = semanticZoomStop, session = documentSessionID
        cancelSemanticZoom()
        Task {
            await editor.clearSemanticZoom()
            await flushAndSave()
            guard documentSessionID == session, !busy, semanticZoomStop == .full else { return }
            cancelDocumentRuns()
            let installedSession = documentSessionID
            if doc.versions.last?.html != doc.html {
                doc.snapshot(html: doc.html, slug: "before summary", author: .you)
            }
            doc.snapshot(html: html, slug: "\(stop.rawValue)% summary", author: .you,
                         detail: "Promoted semantic zoom summary", annotations: DocumentAnnotations())
            pending = PendingInfo()
            await loadEditorDocument(session: installedSession)
            guard documentSessionID == installedSession else { return }
            saveNow()
        }
    }

    func duplicateSemanticZoom() {
        guard let html = promotableSemanticZoomHTML else { return }
        do {
            var duplicate = MarginsDocument(html: html)
            duplicate.assets = doc.assets
            duplicate.snapshot(html: html, slug: "\(semanticZoomStop.rawValue)% summary", author: .you,
                               detail: "Duplicated from \(doc.title)")
            duplicate.pruneAssets()
            let url = Self.uniqueURL(named: "\(doc.title) — Summary")
            try duplicate.encoded().write(to: url, options: .atomic)
            PlatformRuntime.syncDocumentHost?.openSyncedDocument(at: url)
        } catch {
            semanticZoomError = "Couldn't duplicate summary: \(error.localizedDescription)"
        }
    }
}
