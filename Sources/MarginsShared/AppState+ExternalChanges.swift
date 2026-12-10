import Foundation
import MarginsCore

public extension AppState {
    func startWatchingCurrentFile() {
        let watcher = fileWatcher ?? FileChangeWatcher { [weak self] url in
            Task { @MainActor [weak self] in
                self?.reloadFromExternalChange(url)
            }
        }
        fileWatcher = watcher
        watcher.watch(fileURL)
    }

    func reloadFromExternalChange(_ url: URL) {
        let standardized = url.standardizedFileURL
        guard standardized == fileURL.standardizedFileURL else { return }
        guard !busy, previewing == nil else { return }
        guard var incoming = try? readDocument(at: standardized).document else { return }
        incoming.pruneAssets()
        guard incoming != doc else { return }
        guard reloadGuard.shouldReloadImmediately(for: standardized, document: incoming, busy: busy, previewing: previewing != nil) else {
            return
        }
        applyExternalDocument(incoming, persistToDisk: false)
    }

    func applyPendingExternalChange() {
        guard !busy else { return }
        guard let url = reloadGuard.pendingExternalURL else { return }
        let captured = reloadGuard.pendingExternalDocument
        reloadGuard.clearPendingExternalChange()
        guard url.standardizedFileURL == fileURL.standardizedFileURL else { return }
        if var incoming = captured {
            incoming.pruneAssets()
            applyExternalDocument(incoming, persistToDisk: true)
        } else if var incoming = try? readDocument(at: url).document {
            incoming.pruneAssets()
            applyExternalDocument(incoming, persistToDisk: false)
        }
    }

    func keepLocalOverExternalChange() {
        reloadGuard.clearPendingExternalChange()
        Task { await flushAndSave(includeEmpty: true) }
    }

    func mergePendingExternalChange() {
        guard !busy else { return }
        guard let url = reloadGuard.pendingExternalURL else { return }
        let captured = reloadGuard.pendingExternalDocument
        let baseDoc = reloadGuard.lastLoadedDocument
        reloadGuard.clearPendingExternalChange()
        guard url.standardizedFileURL == fileURL.standardizedFileURL else { return }

        Task {
            if editor.isReadyForSnapshot {
                await editor.flushForSave()
                if let snapshot = await editor.snapshot() {
                    doc.html = doc.internalizeImages(snapshot.html)
                    mergeAnnotationRuns(snapshot.annotations)
                    doc.annotations = snapshot.annotations.strippingRuns()
                }
            }
            var incoming: MarginsDocument? = captured
            if incoming == nil {
                incoming = try? readDocument(at: url).document
            }
            guard var remoteDoc = incoming else { return }
            remoteDoc.pruneAssets()

            let result = DocumentMerger.merge(base: baseDoc, local: doc, remote: remoteDoc)
            var merged = result.mergedDocument
            if result.conflicts.isEmpty {
                merged.snapshot(
                    html: merged.html,
                    slug: "merged external change",
                    author: .you,
                    detail: "Auto-merged external disk update with local edits",
                    annotations: merged.annotations
                )
                applyExternalDocument(merged, persistToDisk: true)
            } else {
                applyExternalDocument(merged, persistToDisk: false)
                externalConflictHunks = result.conflicts
                await syncConflictsToEditor()
            }
        }
    }

    private func applyExternalDocument(_ incoming: MarginsDocument, persistToDisk: Bool) {
        cancelDocumentRuns()
        previewing = nil
        saveTask?.cancel()
        saveTask = nil
        saveWriteGeneration += 1
        externalConflictHunks = []
        reloadGuard.resetForDocumentSwitch()
        reloadGuard.lastLoadedDocument = incoming
        doc = incoming
        projectFolderStore.migrateIfNeeded(docID: incoming.id, legacyFolder: incoming.projectFolder)
        projectFolderRevision += 1
        resumeCloudPolling()
        pending = PendingInfo()
        let session = documentSessionID
        Task { await loadEditorDocument(session: session) }
        if persistToDisk {
            saveNow(includeEmpty: true)
        } else if !incoming.versions.isEmpty {
            writeMarkdown()
        }
    }
}
