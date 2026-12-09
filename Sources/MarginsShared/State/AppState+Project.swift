import Foundation
import MarginsCore

public extension AppState {
    // MARK: - Project Folder

    var workspaceURL: URL { projectURL ?? AgentContext.workspace(for: doc.id) }

    /// Per-machine project folder path, falling back to legacy `doc.projectFolder` for migration.
    var projectFolderPath: String? {
        _ = projectFolderRevision
        return projectFolderStore.folder(for: doc.id, fallbackDocumentFolder: doc.projectFolder)
    }

    /// The document's project folder, if set and still present.
    var projectURL: URL? {
        guard let p = projectFolderPath else { return nil }
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p, isDirectory: &dir), dir.boolValue else { return nil }
        return URL(fileURLWithPath: p, isDirectory: true)
    }

    var projectName: String? { projectFolderPath.map { URL(fileURLWithPath: $0).lastPathComponent } }

    /// Recently opened project folders that still exist on disk, excluding the active folder.
    var recentProjectFolders: [URL] {
        _ = projectFolderRevision
        let currentPath = projectURL?.standardizedFileURL.path
        return projectFolderStore.existingRecentFolders()
            .filter { $0 != currentPath }
            .map { URL(fileURLWithPath: $0, isDirectory: true) }
    }

    func clearRecentProjectFolders() {
        projectFolderStore.clearRecentFolders()
    }

    func setProjectFolder(_ url: URL?) {
        projectFolderStore.setFolder(url?.standardizedFileURL.path, for: doc.id)
        projectFolderRevision += 1
        refreshCloudContext(forceRepoResolve: true)
        if doc.projectFolder != nil {
            doc.projectFolder = nil
            scheduleSave()
        }
    }

    /// Snapshot of the project's working tree before an agent run (nil if no project, no tools, or not git).
    func projectSnapshot(_ agent: AgentContext?) async -> (URL, ProjectChanges.Snapshot)? {
        guard let agent, agent.project else { return nil }
        let dir = agent.workspace
        return await Task.detached { ProjectChanges.snapshot(dir).map { (dir, $0) } }.value
    }

    /// Records which project files the run touched on the intent.
    func recordProjectChanges(_ before: (URL, ProjectChanges.Snapshot)?, step: Int, session: UUID) async {
        guard documentSessionID == session else { return }
        guard let (dir, snap) = before else { return }
        let files = await Task.detached { ProjectChanges.snapshot(dir).map { ProjectChanges.changed(from: snap, to: $0) } }.value ?? []
        guard documentSessionID == session else { return }
        if let runID = activeRunIDs[step], let index = doc.annotationRuns.firstIndex(where: { $0.id == runID }) {
            // Invocation evidence is independent of earlier invocations of this intent.
            doc.annotationRuns[index].files = files
        }
        if !files.isEmpty { updateIntent(step) { $0.files = Array(Set(($0.files ?? []) + files)).sorted() } }
    }
}
