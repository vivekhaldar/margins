import Foundation
import MarginsCore
import UniformTypeIdentifiers

public extension AppState {
    // MARK: - Messages from the Editor

    func handle(_ type: String, _ body: [String: Any]) {
        if let session = body["documentSession"] as? String,
           session.lowercased() != documentSessionID.uuidString.lowercased() { return }
        if handleZenMessage(type, body) { return }
        if handleSemanticZoomMessage(type, body) { return }
        if handleConflictMessage(type, body) { return }
        switch type {
        case "ready":
            lastThreadsJSON = ""
            lastWorkingRunsJSON = ""
            lastRunsJSON = ""
            scheduleThreads()
            let session = documentSessionID
            Task {
                await editor.setOutline(showOutline)
                await editor.setCloudMode(isCloudTarget)
                await applyEditorChrome()
                await loadEditorDocument(session: session)
            }
        case "outline":
            if (body["visible"] as? Bool) == false, showOutline { showOutline = false }
        case "pending":
            handlePendingMessage(body)
        case "dirty":
            reloadGuard.noteEditorDirty((body["dirty"] as? Bool) ?? false)
        case "edited":
            handleEditedMessage(body)
        case "reviewed":
            handleReviewedMessage(body)
        case "annotations":
            guard previewing == nil, let annotations = captureAnnotations(in: body),
                  let html = body["html"] as? String else { return }
            guard annotations != doc.annotations || html != doc.html else { return }
            doc.snapshot(html: doc.internalizeImages(html), slug: "updated annotations", author: .you,
                         detail: "Local comments and provenance", annotations: annotations)
            scheduleSave()
        case "showAnnotationInstruction", "showIntent":
            handleShowIntentMessage(body)
        case "submitParagraph":
            if previewing == nil, let text = body["text"] as? String,
               let blockId = body["blockId"] as? String, !blockId.isEmpty {
                routeParagraphPrompt(text, blockID: blockId, quote: body["quote"] as? String)
            }
        case "ask":
            routeThreadMessage(body)
        case "stop":
            if let s = body["step"] as? NSNumber { stop(step: s.intValue) }
        case "refine":
            if let cid = body["cid"] as? String, let text = body["instruction"] as? String { refine(cid: cid, instruction: text) }
        default:
            break
        }
    }

    private func handlePendingMessage(_ body: [String: Any]) {
        var info = PendingInfo()
        info.total = (body["total"] as? NSNumber)?.intValue ?? 0
        info.selected = (body["selected"] as? NSNumber)?.intValue ?? 0
        for (k, v) in body["byStep"] as? [String: Any] ?? [:] {
            if let s = Int(k) { info.byStep[s] = (v as? NSNumber)?.intValue ?? 0 }
        }
        pending = info
        for i in doc.intents.indices where doc.intents[i].kind == .instruction {
            let n = info.byStep[doc.intents[i].step] ?? 0
            if doc.intents[i].status == .pending && n == 0 { doc.intents[i].status = .reviewed }
            else if doc.intents[i].status == .reviewed && n > 0 { doc.intents[i].status = .pending }
        }
    }

    private func handleEditedMessage(_ body: [String: Any]) {
        let html = doc.internalizeImages(body["html"] as? String ?? doc.html)
        let sections = body["sections"] as? [String] ?? []
        let where_ = sections.isEmpty ? "the document" : sections.map { "§\($0)" }.joined(separator: ", ")
        let text = "You edited \(where_)"
        if let last = doc.intents.last, last.kind == .edit, last.text == text {
            doc.intents[doc.intents.count - 1].createdAt = Date()
        } else {
            doc.intents.append(Intent(kind: .edit, step: 0, text: text, status: .done))
        }
        let annotations = captureAnnotations(in: body)
        doc.snapshot(html: html, slug: "edited \(sections.first ?? "document")".lowercased(), author: .you, detail: where_, annotations: annotations)
        scheduleSave()
    }

    private func handleReviewedMessage(_ body: [String: Any]) {
        let a = (body["accepted"] as? NSNumber)?.intValue ?? 0
        let r = (body["rejected"] as? NSNumber)?.intValue ?? 0
        let sections = body["sections"] as? [String] ?? []
        let parts = [a > 0 ? "accepted \(a)" : nil, r > 0 ? "rejected \(r)" : nil].compactMap { $0 }
        let slug = parts.joined(separator: " · ") + " change\(a + r == 1 ? "" : "s")"
        let annotations = captureAnnotations(in: body)
        doc.snapshot(html: body["html"] as? String ?? doc.html, slug: slug, author: .review,
                     detail: sections.map { "§\($0)" }.joined(separator: ", "), annotations: annotations)
        scheduleSave()
    }

    private func handleShowIntentMessage(_ body: [String: Any]) {
        let activeRuns = (previewing?.annotationRuns.isEmpty == false ? previewing?.annotationRuns : nil) ?? doc.annotationRuns
        let run = (body["runId"] as? String).flatMap(UUID.init(uuidString:)).flatMap { id in
            activeRuns.first { $0.id == id }
        }
        let id = run?.intentId ?? (body["intentId"] as? String).flatMap(UUID.init(uuidString:))
        if let intent = doc.intents.first(where: {
            $0.id == id || (id == nil && $0.kind == .instruction && $0.step == (body["step"] as? NSNumber)?.intValue)
        }) {
            revealedIntentID = intent.id
            instructionRevealRequest = UUID()
        }
    }

    // MARK: - History

    func preview(_ v: Version) {
        if v.id == doc.versions.last?.id { returnToLatest(); return }
        cancelSemanticZoom()
        previewing = v
        let session = documentSessionID
        let annotations = v.annotations.fields.isEmpty ? doc.annotations : v.annotations
        let runs = v.annotationRuns.isEmpty ? doc.annotationRuns : v.annotationRuns
        Task {
            guard documentSessionID == session else { return }
            await editor.clearSemanticZoom()
            await editor.preview(v.html, annotations: annotations)
            guard documentSessionID == session else { return }
            await editor.setAnnotationRuns(runs, availableIntentIDs: Set(doc.intents.map(\.id)))
        }
    }

    func returnToLatest() {
        previewing = nil
        Task {
            await editor.endPreview()
            await editor.setAnnotationRuns(doc.annotationRuns, availableIntentIDs: Set(doc.intents.map(\.id)))
            lastRunsJSON = ""
        }
    }

    func restore(_ v: Version) {
        cancelDocumentRuns()
        previewing = nil
        let session = documentSessionID
        Task {
            guard documentSessionID == session else { return }
            // Preserve the final live edits in history before replacing them.
            await flushAndSave()
            guard documentSessionID == session else { return }
            cancelDocumentRuns()
            saveNow()
            let installedSession = documentSessionID
            reloadGuard.resetForDocumentSwitch()
            let annotations = v.annotations.fields.isEmpty ? doc.annotations : v.annotations
            await editor.load(v.html, annotations: annotations, session: installedSession.uuidString.lowercased())
            guard documentSessionID == installedSession else { return }
            // Keep every historical run resolvable after a restore; current ranges refer only
            // to the restored snapshot. The snapshot's own inspector metadata stays immutable.
            for run in v.annotationRuns where !doc.annotationRuns.contains(where: { $0.id == run.id }) { doc.annotationRuns.append(run) }
            let snapshot = await editor.snapshot()
            guard documentSessionID == installedSession else { return }
            doc.snapshot(html: snapshot?.html ?? v.html, slug: "restored v\(v.number)", author: .you, detail: v.slug,
                         annotations: snapshot?.annotations ?? annotations)
            await editor.setAnnotationRuns(doc.annotationRuns, availableIntentIDs: Set(doc.intents.map(\.id)))
            scheduleSave()
        }
    }

    // MARK: - Files

    nonisolated static var documentsFolder: URL {
        let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("Margins")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    nonisolated static func newUntitledURL() -> URL { uniqueURL(named: "Untitled") }

    nonisolated static func uniqueURL(named base: String, in dir: URL = documentsFolder) -> URL {
        var url = dir.appendingPathComponent(base).appendingPathExtension(MarginsDocument.fileExtension)
        var n = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = dir.appendingPathComponent("\(base) \(n)").appendingPathExtension(MarginsDocument.fileExtension)
            n += 1
        }
        return url
    }

    func newDocument() {
        cancelDocumentRuns()
        let session = documentSessionID
        let replace = {
            // Work submitted while the outgoing WebKit snapshot was draining
            // belongs to that outgoing document too.
            self.cancelDocumentRuns()
            self.saveNow()
            self.reloadGuard.resetForDocumentSwitch()
            self.doc = MarginsDocument()
            self.trustLiveApps(for: self.doc.id)
            self.fileURL = Self.newUntitledURL()
            self.startWatchingCurrentFile()
            self.previewing = nil
            self.pending = PendingInfo()
            self.defaults.removeObject(forKey: "lastDocument")
            self.refreshCloudContext(forceRepoResolve: true)
            let installedSession = self.documentSessionID
            Task { await self.loadEditorDocument(session: installedSession) }
        }
        if editor.isReadyForSnapshot {
            Task {
                await flushAndSave()
                guard documentSessionID == session else { return }
                replace()
            }
        } else {
            saveNow()
            replace()
        }
    }

    func readDocument(at url: URL) throws -> (document: MarginsDocument, needsIDSave: Bool) {
        if SyncController.shared.isInSyncedLibrary(url) {
            let file = try SyncDocument.load(at: url, index: SyncController.shared.index)
            return (file.document, false)
        }
        let data = try Data(contentsOf: url)
        let doc = try MarginsDocument.decode(data)
        let fields = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (doc, fields?["id"] == nil)
    }

    func open(_ url: URL) {
        do {
            let loaded = try readDocument(at: url)
            var d = loaded.document
            d.pruneAssets()
            let compactedOnOpen = d.compact()
            cancelDocumentRuns()
            let session = documentSessionID
            let replace = { (document: MarginsDocument) in
                let reopeningCurrent = self.fileURL.standardizedFileURL == url.standardizedFileURL
                self.cancelDocumentRuns()
                self.saveNow()
                self.reloadGuard.resetForDocumentSwitch()
                var incoming = reopeningCurrent ? ((try? self.readDocument(at: url).document) ?? document) : document
                let compactedIncoming = incoming.compact()
                self.doc = incoming
                self.projectFolderStore.migrateIfNeeded(docID: incoming.id, legacyFolder: incoming.projectFolder)
                self.projectFolderRevision += 1
                self.fileURL = url
                self.startWatchingCurrentFile()
                self.resumeCloudPolling()
                self.refreshCloudContext(forceRepoResolve: true)
                self.previewing = nil
                self.pending = PendingInfo()
                self.defaults.set(url, forKey: "lastDocument")
                PlatformRuntime.services.noteRecentDocument(url)
                let installedSession = self.documentSessionID
                Task { await self.loadEditorDocument(session: installedSession) }
                if !incoming.versions.isEmpty { self.writeMarkdown() }
                if loaded.needsIDSave || compactedOnOpen || compactedIncoming { self.scheduleSave() }
            }
            if editor.isReadyForSnapshot {
                Task {
                    await flushAndSave()
                    guard documentSessionID == session else { return }
                    do {
                        // Reopening the same file must include edits just drained above.
                        var current = try readDocument(at: url).document
                        current.pruneAssets()
                        replace(current)
                    } catch { lastError = "Couldn't open \(url.lastPathComponent): \(error.localizedDescription)" }
                }
            } else {
                saveNow()
                replace(d)
            }
        } catch {
            lastError = "Couldn't open \(url.lastPathComponent): \(error.localizedDescription)"
        }
    }

    /// Load HTML and its matching annotation state together, then persist any conservative
    /// legacy migration performed by the editor (old text starts unattributed).
    func loadEditorDocument(session: UUID) async {
        guard documentSessionID == session else { return }
        let html = doc.html
        let annotations = doc.annotations
        await editor.ready()
        guard documentSessionID == session else { return }
        await editor.setLiveAppsTrusted(liveAppsTrusted)
        await editor.load(html, annotations: annotations, session: session.uuidString.lowercased())
        guard documentSessionID == session else { return }
        if let snapshot = await editor.snapshot(), documentSessionID == session {
            mergeAnnotationRuns(snapshot.annotations)
            let stripped = snapshot.annotations.strippingRuns()
            let changed = snapshot.html != doc.html || stripped != doc.annotations
            doc.html = snapshot.html
            doc.annotations = stripped
            if !html.isEmpty, changed { scheduleSave() }
        }
        await editor.setAnnotationRuns(doc.annotationRuns, availableIntentIDs: Set(doc.intents.map(\.id)))
        lastRunsJSON = ""
        reloadGuard.lastLoadedDocument = doc
        await syncConflictsToEditor()
    }

    /// Drain author edits, review timers, and local comments as one HTML/metadata pair.
    /// This also works while history is open: the editor returns its saved live state.
    func flushAndSave(includeEmpty: Bool = false) async {
        let session = documentSessionID
        if editor.isReadyForSnapshot {
            await editor.flushForSave()
            guard documentSessionID == session else { return }
            if let snapshot = await editor.snapshot(), documentSessionID == session {
                let html = doc.internalizeImages(snapshot.html)
                mergeAnnotationRuns(snapshot.annotations)
                let stripped = snapshot.annotations.strippingRuns()
                if html != doc.html || stripped != doc.annotations {
                    doc.snapshot(html: html, slug: "saved edits", author: .you, annotations: stripped)
                } else { doc.annotations = stripped }
            }
        }
        guard documentSessionID == session else { return }
        await saveAsync(includeEmpty: includeEmpty)
    }

    func exportableHTMLDocument() async -> String {
        let blocks = (try? await editor.blocks().blocks) ?? []
        let body = doc.inliningAssets(blocks.map(\.html).joined(separator: "\n"))
        return "<!doctype html><meta charset=utf-8><title>\(doc.title)</title>\n<body style=\"max-width:720px;margin:40px auto;font:16px/1.6 -apple-system,sans-serif\">\n\(body)\n</body>"
    }

    func isUntitledURL(_ url: URL) -> Bool {
        url.deletingLastPathComponent().standardizedFileURL == Self.documentsFolder.standardizedFileURL
            && url.lastPathComponent.hasPrefix("Untitled")
    }

    func scheduleSave() {
        saveTask?.cancel()
        reloadGuard.hasPendingSave = true
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard !Task.isCancelled else { return }
            await self?.saveAsync()
        }
    }

    private func prepareForSave(includeEmpty: Bool) -> (snapshot: MarginsDocument, url: URL, watcher: FileChangeWatcher?)? {
        guard includeEmpty || !doc.versions.isEmpty || !doc.intents.isEmpty else { return nil }
        // Name untitled docs after their title once they have one.
        if isUntitledURL(fileURL), doc.title != "Untitled" {
            let safe = doc.title.replacingOccurrences(of: "[/:\\\\]", with: "-", options: .regularExpression).prefix(80)
            let newURL = Self.uniqueURL(named: String(safe))
            if FileManager.default.fileExists(atPath: fileURL.path) { try? FileManager.default.moveItem(at: fileURL, to: newURL) }
            try? FileManager.default.removeItem(at: markdownURL)
            try? FileManager.default.removeItem(at: assetsFolderURL)
            fileURL = newURL
            startWatchingCurrentFile()
        }
        return (doc, fileURL, fileWatcher)
    }

    func saveAsync(includeEmpty: Bool = false) async {
        saveTask?.cancel()
        saveTask = nil
        saveWriteGeneration += 1
        let generation = saveWriteGeneration
        guard let target = prepareForSave(includeEmpty: includeEmpty) else {
            if saveTask == nil && saveWriteGeneration == generation { reloadGuard.hasPendingSave = false }
            return
        }
        reloadGuard.hasPendingSave = true
        let queue = saveIOQueue
        let result: Result<Void, Error> = await withCheckedContinuation { continuation in
            queue.async {
                do {
                    let encoded = try target.snapshot.encoded()
                    target.watcher?.markSelfWrite(encoded)
                    try encoded.write(to: target.url, options: .atomic)
                    continuation.resume(returning: .success(()))
                } catch {
                    continuation.resume(returning: .failure(error))
                }
            }
        }
        if saveTask == nil && saveWriteGeneration == generation { reloadGuard.hasPendingSave = false }
        switch result {
        case .success:
            if saveWriteGeneration == generation && fileURL.standardizedFileURL == target.url.standardizedFileURL {
                reloadGuard.lastLoadedDocument = target.snapshot
                defaults.set(target.url, forKey: "lastDocument")
                writeMarkdown()
            }
            SyncController.shared.schedulePush(for: target.url)
        case .failure(let error):
            lastError = "Couldn't save: \(error.localizedDescription)"
        }
    }

    func saveNow(includeEmpty: Bool = false) {
        saveTask?.cancel()
        saveTask = nil
        saveWriteGeneration += 1
        reloadGuard.hasPendingSave = false
        guard let target = prepareForSave(includeEmpty: includeEmpty) else { return }
        do {
            try saveIOQueue.sync {
                let encoded = try target.snapshot.encoded()
                target.watcher?.markSelfWrite(encoded)
                try encoded.write(to: target.url, options: .atomic)
            }
            reloadGuard.lastLoadedDocument = target.snapshot
            defaults.set(target.url, forKey: "lastDocument")
            SyncController.shared.schedulePush(for: target.url)
        } catch {
            lastError = "Couldn't save: \(error.localizedDescription)"
            return
        }
        writeMarkdown()
    }

    /// Plain-Markdown mirror of the current accepted text, kept next to the `.margins` file.
    var markdownURL: URL { fileURL.deletingPathExtension().appendingPathExtension("md") }

    /// `<Title>.assets/`, holding the images the Markdown mirror points at.
    var assetsFolderURL: URL {
        fileURL.deletingPathExtension().appendingPathExtension("assets")
    }

    func writeMarkdown() {
        let folder = assetsFolderURL
        let folderName = folder.lastPathComponent.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? folder.lastPathComponent
        let used = MarginsDocument.assetIDs(in: doc.html).filter { doc.assets[$0] != nil }
        syncAssetFolder(folder, ids: used)
        let md = MarkdownExporter.markdown(fromHTML: doc.html) { [doc] src in
            guard let id = MarginsDocument.assetID(fromSrc: src), let a = doc.assets[id] else { return src }
            return "\(folderName)/\(id).\(a.fileExtension)"
        }
        let url = markdownURL
        if let existing = try? String(contentsOf: url, encoding: .utf8), existing == md { return }
        do {
            try md.write(to: url, atomically: true, encoding: .utf8)
        } catch {
            lastError = "Couldn't write Markdown: \(error.localizedDescription)"
        }
    }

    private func syncAssetFolder(_ folder: URL, ids: Set<String>) {
        let fm = FileManager.default
        guard !ids.isEmpty else { try? fm.removeItem(at: folder); return }
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        let wanted = Dictionary(uniqueKeysWithValues: ids.compactMap { id in doc.assets[id].map { ("\(id).\($0.fileExtension)", $0) } })
        for name in (try? fm.contentsOfDirectory(atPath: folder.path)) ?? [] where wanted[name] == nil {
            try? fm.removeItem(at: folder.appendingPathComponent(name))
        }
        for (name, asset) in wanted where !fm.fileExists(atPath: folder.appendingPathComponent(name).path) {
            try? asset.data.write(to: folder.appendingPathComponent(name), options: .atomic)
        }
    }

    func insertImage(data: Data, mime: String, alt: String = "") async {
        let src = doc.addAsset(data, mime: mime)
        await editor.insertImage(src: src, alt: alt)
    }

    func editLink() { Task { await editor.editLink() } }
}
