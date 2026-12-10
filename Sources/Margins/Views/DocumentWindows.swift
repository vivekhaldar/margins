import AppKit
import MarginsCore
import MarginsShared
import SwiftUI
import UniformTypeIdentifiers

/// Routes application events to windows without sharing their document or editor state.
@MainActor
final class DocumentWindows: SyncDocumentHost {
    static let shared = DocumentWindows()

    func openSyncedDocument(at url: URL) { open(url) }

    func reloadOpenDocumentIfNeeded(at url: URL) { reloadOpenWindowIfNeeded(at: url) }

    func isFocused(documentURL url: URL) -> Bool {
        NSApp.isActive && keyState?.fileURL.standardizedFileURL == url.standardizedFileURL
    }
    lazy var settingsState = AppState()
    private var states: [ObjectIdentifier: AppState] = [:]
    private var windows: [ObjectIdentifier: NSWindow] = [:]
    private var allocatedURLs: Set<URL> = []
    private var madeInitialWindow = false
    private let defaults: UserDefaults
    private var restoring: [URL: WindowSession.Window] = [:]
    private var activeRestoreURL: URL?
    private var pendingRegistrations = 0
    private var terminating = false
    /// Closed windows leave the restoration session immediately, while their last
    /// editor snapshot drains asynchronously. Quit waits for these saves too.
    private var closingSaves: [ObjectIdentifier: Task<Void, Never>] = [:]
    private var pendingFocus: [URL: (threadID: UUID?, intentID: UUID?)] = [:]
    private static let sessionKey = "openDocumentWindows"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    private lazy var previousSession: WindowSession = {
        if let data = defaults.data(forKey: Self.sessionKey),
           let session = try? JSONDecoder().decode(WindowSession.self, from: data) {
            return session.restorable(canOpen: Self.canRestore)
        }
        // Migrate the single-document preference only when no window session exists.
        if defaults.object(forKey: Self.sessionKey) == nil,
           let url = defaults.url(forKey: "lastDocument"), Self.canRestore(url) {
            return WindowSession(windows: [.init(url: url, frame: "")])
        }
        return WindowSession()
    }()

    private static func canRestore(_ url: URL) -> Bool {
        guard let data = try? Data(contentsOf: url) else { return false }
        return (try? MarginsDocument.decode(data)) != nil
    }
    private var pendingURLs: [URL] = []
    var openWindow: ((URL) -> Void)? {
        didSet {
            guard let openWindow else { return }
            let queued = pendingURLs
            pendingURLs.removeAll()
            queued.forEach(openWindow)
        }
    }

    var keyState: AppState? {
        guard let window = NSApp.keyWindow else { return nil }
        return states[ObjectIdentifier(window)]
    }

    var frontmostDocumentState: AppState? {
        NSApp.orderedWindows.lazy.compactMap { self.states[ObjectIdentifier($0)] }.first
    }

    var activeInterruptibleAgentCount: Int {
        states.values.reduce(0) { $0 + $1.interruptibleAgentCount }
    }

    func makeState(url: URL?) -> AppState {
        var documentURL = url
        if !madeInitialWindow {
            let session = previousSession
            restoring = Dictionary(uniqueKeysWithValues: session.windows.map { ($0.url.standardizedFileURL, $0) })
            activeRestoreURL = session.activeURL
            // Use the initial scene for one saved document; route the rest through openWindow.
            if documentURL == nil, pendingURLs.isEmpty, let first = session.windows.first {
                documentURL = first.url
            }
            pendingURLs += session.windows.map(\.url).filter {
                $0.standardizedFileURL != documentURL?.standardizedFileURL && !pendingURLs.contains($0)
            }
            madeInitialWindow = true
        }
        var untitled = AppState.newUntitledURL()
        var suffix = 2
        while allocatedURLs.contains(untitled) || FileManager.default.fileExists(atPath: untitled.path) {
            untitled = AppState.documentsFolder.appendingPathComponent("Untitled \(suffix).margins")
            suffix += 1
        }
        allocatedURLs.insert(untitled)
        let state = AppState(untitledURL: untitled)
        if let documentURL {
            state.open(documentURL)
            // A file can disappear between validating the session and constructing its scene.
            if state.fileURL.standardizedFileURL != documentURL.standardizedFileURL {
                restoring.removeValue(forKey: documentURL.standardizedFileURL)
                if activeRestoreURL == documentURL.standardizedFileURL { activeRestoreURL = nil }
            }
        }
        return state
    }

    func register(_ window: NSWindow, state: AppState) {
        let id = ObjectIdentifier(window)
        guard states[id] == nil else { return }
        states[id] = state
        windows[id] = window
        // Own restoration explicitly so the system's Resume preference cannot create duplicates.
        window.isRestorable = false
        let saved = restoring.removeValue(forKey: state.fileURL.standardizedFileURL)
        pendingRegistrations += 1
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self else { return }
            self.pendingRegistrations -= 1
            guard let window, self.states[id] != nil else {
                self.persistSession()
                return
            }
            if let saved {
                let frame = NSRectFromString(saved.frame)
                if frame.width >= 900, frame.height >= 560,
                   NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
                    window.setFrame(window.constrainFrameRect(frame, to: window.screen), display: true)
                } else {
                    window.center()
                }
                if saved.miniaturized { window.miniaturize(nil) }
                if let draft = saved.composerDraft, !draft.isEmpty, state.composerDraft.isEmpty {
                    state.composerDraft = draft
                }
            }
            if self.restoring.isEmpty, self.pendingRegistrations == 0, let active = self.activeRestoreURL {
                self.activeRestoreURL = nil
                if let entry = self.states.first(where: { $0.value.fileURL.standardizedFileURL == active }),
                   let front = self.windows[entry.key], !front.isMiniaturized {
                    front.makeKeyAndOrderFront(nil)
                }
            }
            if !FileManager.default.fileExists(atPath: state.fileURL.path) {
                state.saveNow(includeEmpty: true)
            }
            self.persistSession()
            if let target = self.pendingFocus.removeValue(forKey: state.fileURL.standardizedFileURL) {
                self.reveal(in: state, threadID: target.threadID, intentID: target.intentID)
            }
        }
    }

    func persistSession() {
        guard madeInitialWindow, restoring.isEmpty, pendingRegistrations == 0, !terminating else { return }
        var ordered = Array(NSApp.orderedWindows.reversed()).filter { states[ObjectIdentifier($0)] != nil }
        // Minimized windows may be absent from AppKit's on-screen ordering.
        let included = Set(ordered.map(ObjectIdentifier.init))
        ordered.insert(contentsOf: windows.values.filter { !included.contains(ObjectIdentifier($0)) }, at: 0)
        let entries = ordered.compactMap { window -> WindowSession.Window? in
            guard let state = states[ObjectIdentifier(window)] else { return nil }
            let draft = state.composerDraft.isEmpty ? nil : state.composerDraft
            return .init(
                url: state.fileURL,
                frame: NSStringFromRect(window.frame),
                miniaturized: window.isMiniaturized,
                composerDraft: draft
            )
        }
        let session = WindowSession(windows: entries, activeURL: keyState?.fileURL)
        if let data = try? JSONEncoder().encode(session) { defaults.set(data, forKey: Self.sessionKey) }
    }

    /// Snapshot before AppKit starts closing windows during Quit.
    func prepareToQuit() async {
        for task in Array(closingSaves.values) { await task.value }
        let openStates = Array(states.values)
        for state in openStates { state.stopAll() }
        for state in openStates {
            await state.flushAndSave(includeEmpty: true)
        }
        await SyncController.shared.flushPendingPushes()
        persistSession()
        terminating = true
    }

    func reconcileCloudTasksAfterWake() {
        for state in states.values {
            state.pollActiveCloudTasksImmediately(trigger: .wake)
        }
    }

    func reloadOpenWindowIfNeeded(at url: URL) {
        let standardized = url.standardizedFileURL
        for state in states.values where state.fileURL.standardizedFileURL == standardized {
            state.reloadFromExternalChange(standardized)
        }
    }

    func canSyncOverwriteLocalFile(docID: UUID, url: URL) -> Bool {
        let standardized = url.standardizedFileURL
        for state in states.values where state.doc.id == docID || state.fileURL.standardizedFileURL == standardized {
            if state.hasUnsavedLocalEdits || state.busy || state.previewing != nil {
                return false
            }
        }
        return true
    }

    func prepareSyncOverwrite(docID: UUID, url: URL, data: Data) -> Bool {
        guard canSyncOverwriteLocalFile(docID: docID, url: url) else { return false }
        markSelfWrite(at: url, data: data)
        return true
    }

    func markSelfWrite(at url: URL, data: Data) {
        let standardized = url.standardizedFileURL
        for state in states.values where state.fileURL.standardizedFileURL == standardized {
            state.fileWatcher?.markSelfWrite(data)
        }
    }

    func syncConflictsUpdated(for docID: UUID, sidecar: ConflictSidecar?) {
        for state in states.values where state.doc.id == docID {
            state.reloadForConflictSync(sidecar: sidecar)
        }
    }

    func close(_ window: NSWindow) {
        let id = ObjectIdentifier(window)
        guard let state = states.removeValue(forKey: id) else { return }
        windows[id] = nil
        state.stopAll()
        closingSaves[id] = Task { [weak self] in
            await state.flushAndSave(includeEmpty: true)
            state.shutdownProviders()
            self?.closingSaves[id] = nil
        }
        persistSession()
        NotificationCenter.default.post(name: .marginsInterruptibleAgentsChanged, object: nil)
    }

    func open(_ url: URL) {
        if let entry = states.first(where: { $0.value.fileURL.standardizedFileURL == url.standardizedFileURL }) {
            windows[entry.key]?.makeKeyAndOrderFront(nil)
        } else if let openWindow {
            openWindow(url)
        } else {
            pendingURLs.append(url)
        }
    }

    func focus(_ url: URL, threadID: UUID? = nil, intentID: UUID? = nil) {
        let standardized = url.standardizedFileURL
        if let entry = states.first(where: { $0.value.fileURL.standardizedFileURL == standardized }) {
            windows[entry.key]?.makeKeyAndOrderFront(nil)
            reveal(in: entry.value, threadID: threadID, intentID: intentID)
        } else {
            if threadID != nil || intentID != nil { pendingFocus[standardized] = (threadID, intentID) }
            open(standardized)
        }
    }

    private func reveal(in state: AppState, threadID: UUID?, intentID: UUID?) {
        if let threadID {
            state.openThread(threadID)
        } else if let intentID {
            state.revealedIntentID = intentID
            state.instructionRevealRequest = UUID()
        }
    }

    func showOpenPanel() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.init(filenameExtension: MarginsDocument.fileExtension) ?? .json]
        panel.directoryURL = AppState.documentsFolder
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { panel.urls.forEach(open) }
    }

    func shutdown() {
        for state in states.values {
            state.saveNow()
            state.stopAll()
            state.shutdownProviders()
        }
        settingsState.shutdownProviders()
    }
}

struct DocumentWindow: View {
    @StateObject private var state: AppState
    @Binding private var url: URL?
    @Environment(\.openWindow) private var openWindow

    init(url: Binding<URL?>) {
        _url = url
        _state = StateObject(wrappedValue: DocumentWindows.shared.makeState(url: url.wrappedValue))
    }

    var body: some View {
        ContentView()
            .environmentObject(state)
            .focusedSceneObject(state)
            .frame(minWidth: 900, minHeight: 560)
            .background(WindowRegistration(state: state))
            .onReceive(state.$fileURL) {
                url = $0
                // @Published emits before the property changes; read the settled URL next turn.
                DispatchQueue.main.async { DocumentWindows.shared.persistSession() }
            }
            .onAppear {
                DocumentWindows.shared.openWindow = { url in openWindow(id: "document", value: url) }
            }
    }
}

private struct WindowRegistration: NSViewRepresentable {
    let state: AppState

    func makeNSView(context: Context) -> RegistrationView { RegistrationView(state: state) }
    func updateNSView(_ nsView: RegistrationView, context: Context) {}

    final class RegistrationView: NSView {
        let state: AppState
        init(state: AppState) {
            self.state = state
            super.init(frame: .zero)
        }
        required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window else { return }
            DocumentWindows.shared.register(window, state: state)
        }
    }
}
