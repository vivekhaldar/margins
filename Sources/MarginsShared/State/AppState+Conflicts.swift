import Foundation
import MarginsCore

public extension AppState {
    var canMergeConflictWithAgent: Bool {
        activeProvider != nil && !busy
    }

    func syncConflictsToEditor(sidecar: ConflictSidecar? = nil) async {
        let resolvedSidecar = sidecar ?? SyncController.shared.conflictSidecar(for: doc.id)
        let hunks = resolvedSidecar?.hunks ?? externalConflictHunks
        let timestamp: String?
        if let sidecarDate = resolvedSidecar?.remoteModifiedAt {
            timestamp = sidecarDate.formatted(date: .abbreviated, time: .shortened)
        } else if !externalConflictHunks.isEmpty {
            timestamp = "Disk"
        } else {
            timestamp = nil
        }
        await editor.setConflicts(hunks, remoteTimestamp: timestamp, canMergeWithAgent: canMergeConflictWithAgent)
    }

    func reloadForConflictSync(sidecar: ConflictSidecar? = nil) {
        let url = fileURL.standardizedFileURL
        if !busy, previewing == nil, !hasUnsavedLocalEdits,
           var incoming = try? readDocument(at: url).document {
            incoming.pruneAssets()
            if incoming != doc {
                reloadFromExternalChange(url)
                return
            }
        }
        Task { await syncConflictsToEditor(sidecar: sidecar) }
    }

    func navigateConflict(delta: Int) {
        Task { await editor.navigateConflict(delta: delta) }
    }

    func resolveAllConflicts(keepMine: Bool) {
        Task { await editor.resolveAllConflicts(choice: keepMine ? "mine" : "remote") }
    }

    func handleConflictMessage(_ type: String, _ body: [String: Any]) -> Bool {
        switch type {
        case "conflictResolved":
            handleConflictResolvedMessage(body)
            return true
        case "mergeConflictWithAgent":
            handleMergeConflictWithAgentMessage(body)
            return true
        default:
            return false
        }
    }

    private func handleConflictResolvedMessage(_ body: [String: Any]) {
        guard previewing == nil else { return }
        if let html = body["html"] as? String {
            doc.html = doc.internalizeImages(html)
        }
        if let annotations = captureAnnotations(in: body) {
            doc.annotations = annotations
        }
        let remainingRaw = body["remainingIds"] as? [String] ?? []
        let remainingIDs = Set(remainingRaw.compactMap(UUID.init(uuidString:)))
        let indicesRaw = body["remainingIndices"] as? [String: Int] ?? [:]
        var remainingIndices: [UUID: Int] = [:]
        for (key, value) in indicesRaw {
            if let uuid = UUID(uuidString: key) { remainingIndices[uuid] = value }
        }

        if SyncController.shared.conflictSidecar(for: doc.id) != nil {
            if remainingIDs.isEmpty {
                let resolvedDoc = doc
                let docID = doc.id
                Task {
                    await SyncController.shared.completeConflictResolution(for: docID, resolvedDocument: resolvedDoc)
                }
            } else {
                SyncController.shared.updateConflictHunks(for: doc.id, remainingIDs: remainingIDs, remainingIndices: remainingIndices)
                scheduleSave()
            }
        } else if !externalConflictHunks.isEmpty {
            externalConflictHunks = externalConflictHunks.compactMap { hunk in
                guard remainingIDs.contains(hunk.id) else { return nil }
                var updated = hunk
                if let newIndex = remainingIndices[hunk.id] { updated.blockIndex = newIndex }
                return updated
            }
            if externalConflictHunks.isEmpty {
                doc.snapshot(
                    html: doc.html,
                    slug: "resolved external conflict",
                    author: .you,
                    detail: "Resolved external file conflict inline",
                    annotations: doc.annotations
                )
                saveNow(includeEmpty: true)
            } else {
                scheduleSave()
            }
        }
    }

    private func handleMergeConflictWithAgentMessage(_ body: [String: Any]) {
        guard canMergeConflictWithAgent else {
            lastError = "Configure a model provider in Settings to merge conflicts with an agent."
            return
        }
        let conflictID = (body["conflictId"] as? String) ?? ""
        let blockID = (body["blockId"] as? String) ?? ""
        let hunkDict = body["hunk"] as? [String: Any] ?? [:]
        let baseHTML = hunkDict["baseHTML"] as? String ?? "(none)"
        let localHTML = hunkDict["localHTML"] as? String ?? "(deleted)"
        let remoteHTML = hunkDict["remoteHTML"] as? String ?? "(deleted)"

        let targetHint = blockID.isEmpty ? "the conflicting block" : "block [\(blockID)]"
        let prompt = """
        Synthesize the two conflicting edits to \(targetHint) into a single coherent block that preserves both authors' intent.
        Base version: \(baseHTML)
        Local version (this Mac): \(localHTML)
        Remote version (Drive): \(remoteHTML)
        Replace only \(targetHint) with the synthesized result.
        """

        Task {
            if !conflictID.isEmpty {
                _ = try? await editor.call("window.margins.resolveConflict(id, action)", ["id": conflictID, "action": "mine"])
            }
            submit(prompt)
        }
    }
}
