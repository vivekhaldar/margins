import AppKit
import Foundation
import MarginsCore
import MarginsShared

extension AppState {
    func revealWorkspace() { NSWorkspace.shared.activateFileViewerSelecting([workspaceURL]) }

    func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use as Project"
        panel.message = "The agent will work in this folder: it can read it and, with Full agent tools, change files and run commands there."
        if let p = projectFolderPath { panel.directoryURL = URL(fileURLWithPath: p) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        selectProjectFolder(url)
    }

    func selectProjectFolder(_ url: URL) {
        setProjectFolder(url)
        if !toolPolicy.canWrite { offerFullAgent(for: url) }
    }

    /// Changing files needs Full agent: Codex and Claude can't ask mid-run, so Research is read-only for them.
    private func offerFullAgent(for url: URL) {
        let alert = NSAlert()
        alert.messageText = "Let the agent change files in “\(url.lastPathComponent)”?"
        alert.informativeText = """
            Agent tools are set to \(toolPolicy.shortTitle). To write code, edit files and run builds or tests in this \
            project, switch to Full agent. With Research, Copilot asks before each change; Codex and Claude can only read.
            """
        alert.addButton(withTitle: "Use Full Agent")
        alert.addButton(withTitle: "Keep \(toolPolicy.shortTitle)")
        if alert.runModal() == .alertFirstButtonReturn { toolPolicy = .full }
    }

    func openProjectInTerminal() {
        guard let url = projectURL else { return }
        let term = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([url], withApplicationAt: term, configuration: NSWorkspace.OpenConfiguration())
    }

    func openProjectFile(_ path: String) {
        guard let root = projectURL else { return }
        let url = root.appendingPathComponent(path)
        if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.open(url) }
        else { NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()]) }
    }
}
