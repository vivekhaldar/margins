import Foundation
import MarginsCore

extension AppState {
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
        guard reloadGuard.shouldReloadImmediately(for: standardized, busy: busy, previewing: previewing != nil) else {
            return
        }
        applyExternalDocument(incoming)
    }

    func applyPendingExternalChange() {
        guard let url = reloadGuard.pendingExternalURL else { return }
        reloadGuard.clearPendingExternalChange()
        guard url.standardizedFileURL == fileURL.standardizedFileURL else { return }
        guard var incoming = try? readDocument(at: url).document else { return }
        incoming.pruneAssets()
        applyExternalDocument(incoming)
    }

    func keepLocalOverExternalChange() {
        reloadGuard.clearPendingExternalChange()
        Task { await flushAndSave(includeEmpty: true) }
    }

    private func applyExternalDocument(_ incoming: MarginsDocument) {
        cancelDocumentRuns()
        reloadGuard.resetForDocumentSwitch()
        doc = incoming
        projectFolderStore.migrateIfNeeded(docID: incoming.id, legacyFolder: incoming.projectFolder)
        projectFolderRevision += 1
        resumeCloudPolling()
        pending = PendingInfo()
        let session = documentSessionID
        Task { await loadEditorDocument(session: session) }
        if !incoming.versions.isEmpty { writeMarkdown() }
    }
}
