import AppKit
import MarginsCore
import MarginsShared
import SwiftUI

@main
struct MarginsApp: App {
    init() {
        PlatformRuntime.services = MacPlatformServices.shared
        PlatformRuntime.syncDocumentHost = DocumentWindows.shared
    }
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @FocusedObject private var focusedState: AppState?
    @Environment(\.openWindow) private var openWindow

    private var state: AppState { focusedState ?? DocumentWindows.shared.settingsState }

    var body: some Scene {
        WindowGroup("Margins", id: "document", for: URL.self) { $url in
            DocumentWindow(url: $url)
        }
        .defaultSize(width: 1280, height: 820)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") {
                    UpdateController.shared.checkForUpdatesFromMenu()
                }
            }
            CommandGroup(replacing: .newItem) {
                Button("New Document") { openWindow(id: "document") }.keyboardShortcut("n")
                Button("New Window") { openWindow(id: "document") }
                    .keyboardShortcut("n", modifiers: [.command, .shift])
                Button("Open…") {
                    if SyncController.shared.isConnected {
                        NotificationCenter.default.post(name: .marginsOpenLibraryPicker, object: nil)
                    } else {
                        DocumentWindows.shared.showOpenPanel()
                    }
                }.keyboardShortcut("o")
                Button("Open from Disk…") { DocumentWindows.shared.showOpenPanel() }
                    .keyboardShortcut("o", modifiers: [.command, .shift])
                Divider()
                // Keep Close explicit alongside the custom File commands.
                Button("Close Window") { NSApp.keyWindow?.performClose(nil) }
                    .keyboardShortcut("w")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save As…") { state.showSavePanel() }.keyboardShortcut("s", modifiers: [.command, .shift])
                Button("Export HTML…") { state.exportHTML() }.keyboardShortcut("e", modifiers: [.command, .shift])
                Button("Show in Finder") { state.revealInFinder() }
                Button("Show Markdown in Finder") { state.revealMarkdown() }
                Button("Move to Margins Library") { SyncController.shared.moveToSyncedLibrary(state: state) }
                    .disabled(SyncController.shared.isInSyncedLibrary(state.fileURL))
            }
            CommandGroup(after: .textEditing) {
                Button("Find in Document…") { Task { await state.editor.showFind() } }
                    .keyboardShortcut("f")
                Button("Find Next") { Task { await state.editor.findNext() } }
                    .keyboardShortcut("g")
                Button("Find Previous") { Task { await state.editor.findNext(backward: true) } }
                    .keyboardShortcut("g", modifiers: [.command, .shift])
            }
            CommandMenu("Format") {
                formatItems
            }
            CommandMenu("Insert") {
                Button("Link…") { state.editLink() }.keyboardShortcut("k")
                    .disabled(state.semanticZoomStop.rawValue < 100)
                Button("Image…") { state.insertImageFromFile() }.keyboardShortcut("i", modifiers: [.command, .shift])
                    .disabled(state.semanticZoomStop.rawValue < 100)
            }
            viewCommands
            CommandMenu("Review") {
                Button("Accept All Changes") { state.reviewAll(accept: true) }
                    .keyboardShortcut(.return, modifiers: [.command, .shift])
                    .disabled(state.semanticZoomStop.rawValue < 100)
                Button("Reject All Changes") { state.reviewAll(accept: false) }
                    .keyboardShortcut(.delete, modifiers: [.command, .shift])
                    .disabled(state.semanticZoomStop.rawValue < 100)
                Divider()
                Button(state.showHistory ? "Hide History" : "Show History") { state.showHistory.toggle() }
            }
            CommandMenu("Agent") {
                Button(state.isCloudTarget ? "Switch to Local Agent" : "Switch to Cloud Agent") {
                    state.toggleLocalCloudTarget()
                }
                .keyboardShortcut("a", modifiers: [.command, .option, .shift])
                .disabled(state.enabledCloudBackends.isEmpty && !state.isCloudTarget)
                Divider()
                Picker("Tools", selection: Binding(get: { state.toolPolicy }, set: { state.toolPolicy = $0 })) {
                    ForEach(AgentToolPolicy.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                Toggle("Run Live Apps in This Document", isOn: Binding(get: { state.liveAppsTrusted },
                                                                       set: { state.liveAppsTrusted = $0 }))
                Divider()
                Button("Stop All") { state.stopAll() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!state.busy)
                Divider()
                Button("Project Folder…") { state.chooseProjectFolder() }
                    .keyboardShortcut("p", modifiers: [.command, .shift])
                Menu("Recent Projects") {
                    let recent = state.recentProjectFolders
                    if recent.isEmpty {
                        Button("No Recent Projects") {}.disabled(true)
                    } else {
                        ForEach(recent, id: \.self) { url in
                            Button(ProjectFolderStore.displayLabel(for: url, among: recent)) {
                                state.selectProjectFolder(url)
                            }
                        }
                        Divider()
                        Button("Clear Recent Projects") { state.clearRecentProjectFolders() }
                    }
                }
                Button("Stop Using Project Folder") { state.setProjectFolder(nil) }
                    .disabled(state.projectFolderPath == nil)
                Button(state.projectURL == nil ? "Reveal Agent Workspace" : "Show Project in Finder") { state.revealWorkspace() }
            }
        }

        Settings {
            SettingsView().environmentObject(DocumentWindows.shared.settingsState)
        }
    }

    private var viewCommands: some Commands {
        CommandGroup(before: .toolbar) {
            semanticZoomItems
            headingAndFoldItems
            zoomAndModeItems
        }
    }

    @ViewBuilder
    private var semanticZoomItems: some View {
        Button("Shorter Document") { state.stepSemanticZoom(shorter: true) }
            .keyboardShortcut("[", modifiers: [.command, .option])
            .disabled(state.busy || state.semanticZoomStop.rawValue == 10
                || (state.semanticZoomStop.rawValue == 100
                    && (!state.canSemanticZoom || state.semanticZoomSourceWordCount < SemanticZoomStop.minimumWordCount)))
        Button("Longer Document") { state.stepSemanticZoom(shorter: false) }
            .keyboardShortcut("]", modifiers: [.command, .option])
            .disabled(state.busy || state.semanticZoomStop.rawValue == 100)
        Button("Full Document") { state.setSemanticZoom(.full) }
            .keyboardShortcut("0", modifiers: [.command, .option])
            .disabled(state.semanticZoomStop.rawValue == 100)
        Divider()
    }

    @ViewBuilder
    private var headingAndFoldItems: some View {
        Button("Previous Heading") { Task { await state.editor.navigateHeading(delta: -1) } }
            .keyboardShortcut(.upArrow, modifiers: [.command, .control])
        Button("Next Heading") { Task { await state.editor.navigateHeading(delta: 1) } }
            .keyboardShortcut(.downArrow, modifiers: [.command, .control])
        Divider()
        Button("Fold Section") { Task { await state.editor.foldCurrent() } }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .control])
            .disabled(state.semanticZoomStop.rawValue < 100)
        Button("Unfold Section") { Task { await state.editor.unfoldCurrent() } }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .control])
            .disabled(state.semanticZoomStop.rawValue < 100)
        Button("Toggle Fold") { Task { await state.editor.toggleFoldCurrent() } }
            .keyboardShortcut("/", modifiers: [.command, .control])
            .disabled(state.semanticZoomStop.rawValue < 100)
        Button("Fold All Sections") { Task { await state.editor.foldAll() } }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .control, .shift])
            .disabled(state.semanticZoomStop.rawValue < 100)
        Button("Unfold All Sections") { Task { await state.editor.unfoldAll() } }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .control, .shift])
            .disabled(state.semanticZoomStop.rawValue < 100)
        Divider()
    }

    @ViewBuilder
    private var zoomAndModeItems: some View {
        Button("Zoom In") { state.zoomIn() }.keyboardShortcut("+")
        Button("Zoom Out") { state.zoomOut() }.keyboardShortcut("-")
        Button("Actual Size") { state.resetZoom() }.keyboardShortcut("0")
        Divider()
        Button(state.showOutline ? "Hide Outline" : "Show Outline") { state.showOutline.toggle() }
            .keyboardShortcut("o", modifiers: [.command, .control])
        Button(state.zenMode ? "Exit Zen Mode" : "Enter Zen Mode") { state.toggleZenMode() }
            .keyboardShortcut("f", modifiers: [.command, .shift])
        Divider()
    }

    private var formatItems: some View {
        Group {
            Button("Body") { Task { await state.editor.format("paragraph") } }
                .keyboardShortcut("0", modifiers: [.command, .shift])
            Button("Heading 1") { Task { await state.editor.format("h1") } }
                .keyboardShortcut("1", modifiers: [.command, .option])
            Button("Heading 2") { Task { await state.editor.format("h2") } }
                .keyboardShortcut("2", modifiers: [.command, .option])
            Button("Heading 3") { Task { await state.editor.format("h3") } }
                .keyboardShortcut("3", modifiers: [.command, .option])
            Divider()
            Button("Bold") { Task { await state.editor.format("bold") } }.keyboardShortcut("b")
            Button("Italic") { Task { await state.editor.format("italic") } }.keyboardShortcut("i")
            Button("Underline") { Task { await state.editor.format("underline") } }.keyboardShortcut("u")
            Divider()
            Button("Bulleted List") { Task { await state.editor.format("bullets") } }
                .keyboardShortcut("8", modifiers: [.command, .shift])
            Button("Numbered List") { Task { await state.editor.format("numbers") } }
                .keyboardShortcut("7", modifiers: [.command, .shift])
            Button("Checklist") { Task { await state.editor.format("checklist") } }
                .keyboardShortcut("9", modifiers: [.command, .shift])
            Button("Toggle Checked") { Task { await state.editor.format("toggleCheck") } }
                .keyboardShortcut("x", modifiers: [.command, .shift])
            Divider()
            Button("Clear Inline Formatting") { Task { await state.editor.format("removeFormat") } }
                .keyboardShortcut("0", modifiers: [.command, .option, .shift])
        }
        .disabled(state.semanticZoomStop.rawValue < 100)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare SwiftPM executable (no Info.plist).
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        AgentNotifications.shared.installDelegate()
        UpdateController.shared.start()
        installZoomKeys()
        QuitController.shared.install()
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(systemDidWake(_:)),
            name: NSWorkspace.didWakeNotification,
            object: nil
        )
        for name in [NSWindow.didMoveNotification, NSWindow.didResizeNotification,
                     NSWindow.didBecomeKeyNotification, NSWindow.didMiniaturizeNotification,
                     NSWindow.didDeminiaturizeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowSessionChanged(_:)),
                                                   name: name, object: nil)
        }
    }

    @objc private func systemDidWake(_ notification: Notification) {
        MainActor.assumeIsolated {
            DocumentWindows.shared.reconcileCloudTasksAfterWake()
            UpdateController.shared.handleSystemWake()
        }
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        MainActor.assumeIsolated { DocumentWindows.shared.close(window) }
    }

    @objc private func windowSessionChanged(_ notification: Notification) {
        MainActor.assumeIsolated {
            DocumentWindows.shared.persistSession()
            if notification.name == NSWindow.didBecomeKeyNotification,
               let keyState = DocumentWindows.shared.keyState {
                AgentNotifications.shared.clearNotifications(forDocumentURL: keyState.fileURL)
                keyState.pollActiveCloudTasksImmediately(trigger: .focus)
            }
        }
    }

    private var awaitingTermination = false
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if !awaitingTermination {
            guard MainActor.assumeIsolated({ QuitController.shared.confirmQuitWithRunningAgents() }) else {
                return .terminateCancel
            }
            awaitingTermination = true
            Task { @MainActor in
                UpdateController.shared.handleManualQuit()
                await DocumentWindows.shared.prepareToQuit()
                sender.reply(toApplicationShouldTerminate: true)
            }
        }
        return .terminateLater
    }

    /// ⌘= / ⌘+ / ⌘- / ⌘0 regardless of Shift or keyboard layout quirks (menu matching alone misses unshifted ⌘=).
    private var zoomMonitor: Any?
    private func installZoomKeys() {
        zoomMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let mods = event.modifierFlags.intersection([.command, .option, .control])
            guard mods == .command, let ch = event.charactersIgnoringModifiers else { return event }
            guard let state = MainActor.assumeIsolated({ DocumentWindows.shared.keyState }) else { return event }
            switch ch {
            case "=", "+": MainActor.assumeIsolated { state.zoomIn() }
            case "-", "_": MainActor.assumeIsolated { state.zoomOut() }
            case "0": MainActor.assumeIsolated { state.resetZoom() }
            default: return event
            }
            return nil
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        Task { @MainActor in
            for url in urls { DocumentWindows.shared.open(url) }
        }
    }

    // The explicit document session also works when macOS's Resume setting is disabled.
    func applicationShouldSaveSecureApplicationState(_ app: NSApplication) -> Bool { false }
    func applicationShouldRestoreSecureApplicationState(_ app: NSApplication) -> Bool { false }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) {
        MainActor.assumeIsolated {
            DocumentWindows.shared.shutdown()
        }
    }
}
