import Combine
import MarginsCore
import MarginsShared
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

struct IPadContentView: View {
    private enum ActiveSheet: String, Identifiable {
        case settings, history, intent
        var id: String { rawValue }
    }

    @ObservedObject var state: AppState
    @ObservedObject private var sync = SyncController.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow

    @State private var columnVisibility: NavigationSplitViewVisibility = .detailOnly
    @State private var showInspector = true
    @State private var activeSheet: ActiveSheet?
    @State private var showImporter = false
    @State private var showPhotoPicker = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var localDocuments: [URL] = []
    @State private var libraryQuery = ""
    @State private var renameTarget: URL?
    @State private var renameText = ""
    @State private var showRename = false
    @State private var shareURL: URL?
    @State private var showShare = false

    var body: some View {
        commandReceivers
    }

    private var splitView: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            IPadLibrarySidebar(
                state: state, sync: sync, localDocuments: $localDocuments, query: $libraryQuery,
                onOpen: openDocument, onNew: createNewDocument, onImport: { showImporter = true },
                onOpenSettings: { activeSheet = .settings },
                onRename: beginRename,
                onDelete: deleteDocument
            )
        } detail: {
            detailWorkspace
        }
        .focusedSceneObject(state)
    }

    private var presentedSheets: some View {
        splitView
            .sheet(item: $activeSheet, content: sheetContent)
            .fileImporter(isPresented: $showImporter, allowedContentTypes: [.marginsDocument], allowsMultipleSelection: false, onCompletion: handleImport)
            .photosPicker(isPresented: $showPhotoPicker, selection: $selectedPhoto, matching: .images)
            .sheet(isPresented: $showShare) {
                if let shareURL { IPadShareSheet(items: [shareURL]) }
            }
            .alert("Margins", isPresented: errorPresented) {
                Button("OK", role: .cancel) {}
            } message: { Text(state.lastError ?? "") }
            .alert("Rename Document", isPresented: $showRename) {
                TextField("Name", text: $renameText)
                Button("Rename") { commitRename() }
                Button("Cancel", role: .cancel) { showRename = false }
            }
    }

    private var lifecycleObservers: some View {
        presentedSheets
            .onChange(of: selectedPhoto) { _, item in
                guard let item else { return }
                Task { await importPhoto(item) }
            }
            .onChange(of: colorScheme) { _, scheme in
                state.effectiveColorScheme = scheme == .dark ? .dark : .light
            }
            .onChange(of: state.zenMode) { _, zen in
                if zen {
                    showInspector = false
                    columnVisibility = .detailOnly
                }
            }
            .onChange(of: state.fileURL) { _, url in
                IPadLibrary.noteOpened(url)
                refreshLocalDocuments()
            }
            .onAppear(perform: appear)
            .onReceive(state.$fileURL) { _ in
                IPadDocumentHost.shared.register(state)
            }
    }

    private var commandReceivers: some View {
        lifecycleObservers
            .onReceive(commandPublisher(.ipadNewDocument)) { _ in createNewDocument() }
            .onReceive(commandPublisher(.ipadImportDocument)) { _ in showImporter = true }
            .onReceive(commandPublisher(.ipadExportHTML)) { _ in Task { await exportHTML() } }
            .onReceive(commandPublisher(.ipadShareMarkdown)) { _ in Task { await shareMarkdown() } }
            .onReceive(commandPublisher(.ipadInsertPhoto)) { _ in showPhotoPicker = true }
            .onReceive(commandPublisher(.ipadToggleAgent)) { _ in toggleIntentUI() }
            .onReceive(commandPublisher(.ipadToggleHistory)) { _ in toggleHistory() }
            .onReceive(commandPublisher(.ipadNewWindow)) { _ in openWindow(value: IPadLibrary.createDocument()) }
    }

    /// Menu commands are posted with the focused scene's `AppState`; every window listens,
    /// so only the targeted one (or the active one, when nothing has focus) may react.
    private func commandPublisher(_ name: Notification.Name) -> AnyPublisher<Notification, Never> {
        let target = state
        return NotificationCenter.default.publisher(for: name)
            .filter { note in
                if let sender = note.object as? AppState { return sender === target }
                return IPadDocumentHost.shared.activeState === target
            }
            .eraseToAnyPublisher()
    }

    private var errorPresented: Binding<Bool> {
        Binding(get: { state.lastError != nil }, set: { if !$0 { state.lastError = nil } })
    }

    private func beginRename(_ url: URL) {
        renameTarget = url
        renameText = url.deletingPathExtension().lastPathComponent
        showRename = true
    }

    @ViewBuilder
    private func sheetContent(_ sheet: ActiveSheet) -> some View {
        switch sheet {
        case .settings:
            IPadSettingsView(state: state)
        case .history:
            IPadHistorySheet(state: state)
        case .intent:
            NavigationStack {
                IPadIntentPane(state: state, draft: $state.composerDraft, onOpenSettings: { activeSheet = .settings })
                    .navigationTitle("Margins Agent")
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { activeSheet = nil } } }
            }
        }
    }

    @ViewBuilder
    private var detailWorkspace: some View {
        let content = VStack(spacing: 0) {
            IPadEditorBanners(state: state, onOpenSettings: { activeSheet = .settings })
            IPadEditorWebView(
                bridge: state.editor,
                onAskMargins: { selection in
                    if !selection.isEmpty { state.composerDraft = "Regarding \"\(selection.prefix(160))\": " }
                    presentIntentUI()
                },
                onRewriteSelection: { selection in
                    if !selection.isEmpty {
                        state.submit("Rewrite the selected passage for clarity and flow: \"\(selection)\"")
                    } else {
                        presentIntentUI()
                    }
                },
                onStartThread: {
                    Task {
                        _ = try? await state.editor.webView.evaluateJavaScript(
                            "window.margins && window.margins.startThreadFromSelection && window.margins.startThreadFromSelection()"
                        )
                    }
                },
                onRequestQuickPrompt: { presentIntentUI() },
                onRunPrompt: { Task { _ = await state.editor.submitCurrentParagraph() } }
            )
            .ignoresSafeArea(.container, edges: .bottom)
        }
        .overlay(alignment: .top) { zenExitBar }
        .navigationTitle(state.doc.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { if !state.zenMode { toolbar } }
        .toolbar(state.zenMode ? .hidden : .visible, for: .navigationBar)
        .environment(\.marginsTheme, state.resolvedTheme)

        if horizontalSizeClass == .regular {
            content
                .inspector(isPresented: historyPresented) {
                    IPadHistoryView(state: state)
                        .inspectorColumnWidth(min: 260, ideal: 320, max: 420)
                }
                .inspector(isPresented: inspectorPresented) {
                    IPadIntentPane(
                        state: state, draft: $state.composerDraft,
                        onOpenSettings: { activeSheet = .settings },
                        onDismiss: { withAnimation { showInspector = false } }
                    )
                    .inspectorColumnWidth(min: 280, ideal: 340, max: 420)
                }
        } else {
            content
        }
    }

    @ViewBuilder
    private var zenExitBar: some View {
        if state.zenMode {
            HStack {
                Spacer()
                Button("Exit Zen") { state.toggleZenMode() }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
        }
    }

    private var historyPresented: Binding<Bool> {
        Binding(get: { state.showHistory && !state.zenMode }, set: { state.showHistory = $0 })
    }

    private var inspectorPresented: Binding<Bool> {
        Binding(get: { showInspector && !state.zenMode && !state.showHistory }, set: { showInspector = $0 })
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if state.busy {
                Button { state.openAgentRuns() } label: {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.small)
                        if state.running.count > 1 { Text("\(state.running.count)").font(.caption.monospaced()) }
                    }
                }
            }
            IPadSyncStatusButton(sync: sync, state: state, onOpenSettings: { activeSheet = .settings })
            IPadAgentMenu(state: state, onOpenSettings: { activeSheet = .settings })
            IPadSemanticZoomControl(state: state)
            Button { state.showOutline.toggle() } label: {
                Label("Outline", systemImage: state.showOutline ? "list.bullet.indent" : "list.bullet")
            }
            Button { state.toggleZenMode() } label: {
                Label("Zen Mode", systemImage: "rectangle.center.inset.filled")
            }
            PhotosPicker(selection: $selectedPhoto, matching: .images) {
                Label("Insert Photo", systemImage: "photo")
            }
            Button { Task { await state.editor.showFind() } } label: {
                Label("Find", systemImage: "magnifyingglass")
            }
            Button { toggleHistory() } label: {
                Label("History", systemImage: "clock.arrow.circlepath")
            }
            Menu {
                Button("Share Document") { shareURL = state.fileURL; showShare = true }
                Button("Export HTML…") { Task { await exportHTML() } }
                Button("Share Markdown…") { Task { await shareMarkdown() } }
                if !sync.isInSyncedLibrary(state.fileURL) {
                    Button("Move to Margins Library") { sync.moveToSyncedLibrary(state: state) }
                }
                Button("Rename…") { beginRename(state.fileURL) }
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            Button { toggleIntentUI() } label: {
                Label(showInspector && horizontalSizeClass == .regular ? "Hide Agent" : "Show Agent", systemImage: "sparkles")
            }
            .keyboardShortcut("i", modifiers: [.command, .option])
            Button { activeSheet = .settings } label: {
                Label("Settings", systemImage: "gearshape")
            }
        }
    }

    private func appear() {
        state.effectiveColorScheme = colorScheme == .dark ? .dark : .light
        IPadLibrary.prepare()
        if !FileManager.default.fileExists(atPath: state.fileURL.path) {
            state.saveNow(includeEmpty: true)
        }
        refreshLocalDocuments()
        sync.refreshLocalLibrary()
        IPadDocumentHost.shared.register(state)
        IPadDocumentHost.shared.openInNewScene = { url in openWindow(value: url) }
        IPadDocumentHost.shared.markActive(state)
    }

    private func toggleIntentUI() {
        if horizontalSizeClass == .regular {
            state.showHistory = false
            withAnimation { showInspector.toggle() }
        } else {
            activeSheet = (activeSheet == .intent) ? nil : .intent
        }
    }

    private func presentIntentUI() {
        if horizontalSizeClass == .regular {
            state.showHistory = false
            showInspector = true
        } else {
            activeSheet = .intent
        }
    }

    private func toggleHistory() {
        if horizontalSizeClass == .regular {
            showInspector = false
            state.showHistory.toggle()
        } else {
            activeSheet = .history
        }
    }

    private func openDocument(_ url: URL) {
        state.open(url)
        IPadLibrary.noteOpened(url)
    }

    private func createNewDocument() {
        let url = IPadLibrary.createDocument()
        state.open(url)
        refreshLocalDocuments()
    }

    private func refreshLocalDocuments() {
        localDocuments = IPadLibrary.documents()
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        if let dest = IPadLibrary.importFile(from: url) {
            state.open(dest)
            refreshLocalDocuments()
        } else {
            state.lastError = "Couldn't import \(url.lastPathComponent)."
        }
    }

    private func deleteDocument(_ url: URL) {
        let wasOpen = url.standardizedFileURL == state.fileURL.standardizedFileURL
        IPadLibrary.delete(url)
        refreshLocalDocuments()
        if wasOpen {
            if let next = localDocuments.first { state.open(next) }
            else { createNewDocument() }
        }
    }

    private func commitRename() {
        guard let target = renameTarget, let dest = IPadLibrary.rename(target, to: renameText) else {
            state.lastError = "Couldn't rename that document."
            showRename = false
            return
        }
        if target.standardizedFileURL == state.fileURL.standardizedFileURL { state.open(dest) }
        refreshLocalDocuments()
        showRename = false
    }

    private func importPhoto(_ item: PhotosPickerItem) async {
        defer { selectedPhoto = nil }
        guard let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty else { return }
        await state.insertImage(data: data, mime: "image/jpeg", alt: "Photo")
        state.scheduleSave()
    }

    private func exportHTML() async {
        if let url = await IPadLibrary.exportHTML(from: state) {
            shareURL = url
            showShare = true
        }
    }

    private func shareMarkdown() async {
        shareURL = await IPadLibrary.markdownURL(for: state)
        showShare = true
    }
}

private struct IPadShareSheet: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

private extension UTType {
    static let marginsDocument = UTType(exportedAs: "com.vivekhaldar.margins.document")
}
