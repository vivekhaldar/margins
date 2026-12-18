import MarginsCore
import MarginsShared
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

struct IPadContentView: View {
    private enum ActiveSheet: String, Identifiable {
        case settings
        case history
        case intent
        var id: String { rawValue }
    }

    @ObservedObject var state: AppState
    @ObservedObject private var sync = SyncController.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.colorScheme) private var colorScheme

    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var showInspector = true
    @State private var activeSheet: ActiveSheet?
    @State private var showImporter = false
    @State private var selectedPhoto: PhotosPickerItem?
    @State private var intentDraft = ""
    @State private var localDocuments: [URL] = []

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            sidebar
        } detail: {
            detailWorkspace
        }
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .settings:
                IPadSettingsView(state: state)
            case .history:
                IPadHistorySheet(state: state)
            case .intent:
                NavigationStack {
                    IPadIntentPane(state: state, draft: $intentDraft) {
                        activeSheet = .settings
                    }
                    .navigationTitle("Margins Agent")
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Done") { activeSheet = nil }
                        }
                    }
                }
            }
        }
        .fileImporter(
            isPresented: $showImporter,
            allowedContentTypes: [.marginsDocument, .plainText, .html],
            allowsMultipleSelection: false
        ) { result in
            handleImport(result)
        }
        .onChange(of: selectedPhoto) { _, item in
            guard let item else { return }
            Task { await importPhoto(item) }
        }
        .onChange(of: colorScheme) { _, scheme in
            state.effectiveColorScheme = scheme == .dark ? .dark : .light
        }
        .onAppear {
            state.effectiveColorScheme = colorScheme == .dark ? .dark : .light
            refreshLocalDocuments()
            sync.refreshLocalLibrary()
        }
    }

    private var sidebar: some View {
        List {
            let syncedEntries = sync.index.entries.values.sorted {
                $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending
            }
            if sync.isConnected && !syncedEntries.isEmpty {
                Section("Google Drive Library") {
                    ForEach(syncedEntries, id: \.docID) { entry in
                        Button {
                            Task { await sync.openFromLibrary(entry) }
                        } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.title.isEmpty ? "Untitled" : entry.title)
                                    .font(.body)
                                    .lineLimit(1)
                                Text(entry.filename)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }
            }

            Section("On This iPad") {
                ForEach(localDocuments, id: \.self) { url in
                    Button {
                        state.open(url)
                        UserDefaults.standard.set(url, forKey: "ipadLastDocument")
                    } label: {
                        HStack {
                            Image(systemName: "doc.text")
                                .foregroundStyle(.secondary)
                            Text(url.deletingPathExtension().lastPathComponent)
                                .lineLimit(1)
                            Spacer()
                            if url.standardizedFileURL == state.fileURL.standardizedFileURL {
                                Image(systemName: "checkmark")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tint)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Margins")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { createNewDocument() } label: {
                    Label("New Document", systemImage: "square.and.pencil")
                }
                Button { showImporter = true } label: {
                    Label("Import", systemImage: "square.and.arrow.down")
                }
            }
            ToolbarItem(placement: .bottomBar) {
                Button { activeSheet = .settings } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
            if sync.isConnected {
                ToolbarItem(placement: .bottomBar) {
                    Button {
                        Task { await sync.syncNow() }
                    } label: {
                        Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var detailWorkspace: some View {
        let content = VStack(spacing: 0) {
            if state.pending.total > 0 {
                pendingDiffBar
            }
            IPadEditorWebView(
                bridge: state.editor,
                onAskMargins: { selection in
                    if !selection.isEmpty {
                        intentDraft = "Regarding \"\(selection.prefix(160))\": "
                    }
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
                onRequestQuickPrompt: {
                    presentIntentUI()
                }
            )
            .ignoresSafeArea(.container, edges: .bottom)
        }
        .navigationTitle(state.fileURL.deletingPathExtension().lastPathComponent)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                PhotosPicker(selection: $selectedPhoto, matching: .images) {
                    Label("Insert Photo", systemImage: "photo")
                }
                Button {
                    Task { await state.editor.showFind() }
                } label: {
                    Label("Find", systemImage: "magnifyingglass")
                }
                Button { activeSheet = .history } label: {
                    Label("History", systemImage: "clock.arrow.circlepath")
                }
                ShareLink(item: state.fileURL) {
                    Label("Share", systemImage: "square.and.arrow.up")
                }
                Button {
                    toggleIntentUI()
                } label: {
                    Label(
                        showInspector && horizontalSizeClass == .regular ? "Hide Agent" : "Show Agent",
                        systemImage: "sparkles"
                    )
                    .symbolVariant(showInspector && horizontalSizeClass == .regular ? .fill : .none)
                }
                .keyboardShortcut("i", modifiers: [.command, .option])
                Button { activeSheet = .settings } label: {
                    Label("Settings", systemImage: "gearshape")
                }
            }
        }

        if horizontalSizeClass == .regular {
            content.inspector(isPresented: $showInspector) {
                IPadIntentPane(
                    state: state,
                    draft: $intentDraft,
                    onOpenSettings: { activeSheet = .settings },
                    onDismiss: { withAnimation { showInspector = false } }
                )
                .inspectorColumnWidth(min: 280, ideal: 340, max: 420)
            }
        } else {
            content
        }
    }

    private var pendingDiffBar: some View {
        HStack(spacing: 12) {
            Text("\(state.pending.total) proposed \(state.pending.total == 1 ? "change" : "changes")")
                .font(.subheadline.weight(.medium))
            Spacer()
            Button(role: .destructive) {
                Task { await state.editor.resolve(accept: false, all: true) }
            } label: {
                Text("Reject All")
                    .frame(minHeight: 36)
            }
            .buttonStyle(.bordered)
            Button {
                Task { await state.editor.resolve(accept: true, all: true) }
            } label: {
                Text("Accept All")
                    .frame(minHeight: 36)
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private func toggleIntentUI() {
        if horizontalSizeClass == .regular {
            withAnimation { showInspector.toggle() }
        } else {
            activeSheet = (activeSheet == .intent) ? nil : .intent
        }
    }

    private func presentIntentUI() {
        if horizontalSizeClass == .regular {
            showInspector = true
        } else {
            activeSheet = .intent
        }
    }

    private func createNewDocument() {
        let folder = IPadPlatformServices.shared.defaultSyncFolder()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let url = folder.appendingPathComponent("Document-\(stamp).margins")
        let doc = MarginsDocument()
        state.trustLiveApps(for: doc.id)
        if let data = try? doc.encoded() {
            try? data.write(to: url, options: .atomic)
        }
        state.open(url)
        UserDefaults.standard.set(url, forKey: "ipadLastDocument")
        refreshLocalDocuments()
    }

    private func refreshLocalDocuments() {
        let folder = IPadPlatformServices.shared.defaultSyncFolder()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        )) ?? []
        localDocuments = urls
            .filter { $0.pathExtension.lowercased() == "margins" }
            .sorted { $0.lastPathComponent.localizedCaseInsensitiveCompare($1.lastPathComponent) == .orderedAscending }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        guard case .success(let urls) = result, let url = urls.first else { return }
        let accessed = url.startAccessingSecurityScopedResource()
        defer { if accessed { url.stopAccessingSecurityScopedResource() } }
        let folder = IPadPlatformServices.shared.defaultSyncFolder()
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let dest = folder.appendingPathComponent(url.lastPathComponent)
        try? FileManager.default.removeItem(at: dest)
        try? FileManager.default.copyItem(at: url, to: dest)
        state.open(dest)
        refreshLocalDocuments()
    }

    private func importPhoto(_ item: PhotosPickerItem) async {
        defer { selectedPhoto = nil }
        guard let data = try? await item.loadTransferable(type: Data.self), !data.isEmpty else { return }
        let id = state.doc.addAsset(data, mime: "image/jpeg")
        await state.editor.insertImage(src: state.doc.assetSrc(id), alt: "Photo")
        state.scheduleSave()
    }
}

private extension UTType {
    static let marginsDocument = UTType(exportedAs: "com.margins.document")
}
