import MarginsCore
import MarginsShared
import SwiftUI

struct ContentView: View {
    @EnvironmentObject var state: AppState
    @ObservedObject private var sync = SyncController.shared
    @ObservedObject private var updater = UpdateController.shared
    @StateObject private var showLibraryPicker = Local(false)
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        editorColumn
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: state.zenMode)
        .sheet(isPresented: $showLibraryPicker.value) {
            LibraryPickerView(sync: sync, onDismiss: { showLibraryPicker.value = false })
        }
        .onReceive(NotificationCenter.default.publisher(for: .marginsOpenLibraryPicker)) { _ in
            if DocumentWindows.shared.keyState === state {
                showLibraryPicker.value = true
            }
        }
        .inspector(isPresented: $state.showHistory) {
            HistoryView()
                .environment(\.interfaceZoom, state.zoom)
                .environment(\.uiFontFamily, state.effectiveFontPreferences.uiFont)
                .uiFont(.body)
                .inspectorColumnWidth(min: 260, ideal: 320, max: 720)
        }
        .navigationTitle(state.doc.title)
        .navigationSubtitle(subtitle)
        .toolbar { toolbar }
        .toolbar(state.zenMode ? .hidden : .visible, for: .windowToolbar)
        .environment(\.marginsTheme, state.resolvedTheme)
        .onAppear { state.effectiveColorScheme = colorScheme == .dark ? .dark : .light }
        .onChange(of: colorScheme) { _, scheme in state.effectiveColorScheme = scheme == .dark ? .dark : .light }
        .alert("Margins", isPresented: Binding(get: { state.lastError != nil }, set: { if !$0 { state.lastError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(state.lastError ?? "")
        }
    }

    private var editorColumn: some View {
        VStack(spacing: 0) {
            if sync.showOnboarding {
                SyncOnboardingBanner(sync: sync)
            }
            if state.pendingExternalChangeURL != nil {
                ExternalChangeBanner(
                    onMerge: { state.mergePendingExternalChange() },
                    onKeepLocal: { state.keepLocalOverExternalChange() },
                    onReload: { state.applyPendingExternalChange() }
                )
            }
            if let entry = sync.entry(for: state.doc.id),
               entry.state == .conflict {
                let sidecar = sync.conflictSidecar(for: state.doc.id)
                let hunks = sidecar?.hunks ?? []
                let conflictName = entry.conflictFilename ?? sidecar?.conflictFilename
                if !hunks.isEmpty || conflictName != nil {
                    ConflictBanner(
                        conflictCount: hunks.count,
                        conflictFilename: conflictName,
                        onPrevious: { state.navigateConflict(delta: -1) },
                        onNext: { state.navigateConflict(delta: 1) },
                        onKeepAllMine: { state.resolveAllConflicts(keepMine: true) },
                        onKeepAllRemote: { state.resolveAllConflicts(keepMine: false) },
                        onOpenConflict: {
                            if let conflictName {
                                let url = AppState.documentsFolder.appendingPathComponent(conflictName)
                                DocumentWindows.shared.open(url)
                            }
                        },
                        onDismiss: {
                            sync.clearConflict(for: state.doc.id)
                        }
                    )
                }
            } else if !state.externalConflictHunks.isEmpty {
                ConflictBanner(
                    conflictCount: state.externalConflictHunks.count,
                    conflictFilename: nil,
                    onPrevious: { state.navigateConflict(delta: -1) },
                    onNext: { state.navigateConflict(delta: 1) },
                    onKeepAllMine: { state.resolveAllConflicts(keepMine: true) },
                    onKeepAllRemote: { state.resolveAllConflicts(keepMine: false) },
                    onOpenConflict: {},
                    onDismiss: { state.externalConflictHunks = [] }
                )
            }
            if let v = state.previewing {
                PreviewBanner(version: v)
                    .environment(\.interfaceZoom, state.zoom)
                    .environment(\.uiFontFamily, state.effectiveFontPreferences.uiFont)
            }
            if state.semanticZoomStop.rawValue < 100 {
                SemanticZoomBanner()
                    .environment(\.interfaceZoom, state.zoom)
                    .environment(\.uiFontFamily, state.effectiveFontPreferences.uiFont)
            }
            ForEach(state.permissionAsks.values.sorted(by: { $0.step < $1.step })) { ask in
                PermissionBanner(ask: ask)
                    .environment(\.interfaceZoom, state.zoom)
                    .environment(\.uiFontFamily, state.effectiveFontPreferences.uiFont)
            }
            EditorView(bridge: state.editor)
        }
        .frame(minWidth: 360, maxWidth: .infinity)
        .layoutPriority(1)
    }

    private var subtitle: String {
        var parts: [String] = []
        if state.pending.total > 0 { parts.append("\(state.pending.total) pending") }
        if let v = state.doc.versions.last { parts.append("v\(v.number)") }
        parts.append(state.fileURL.deletingPathExtension().lastPathComponent)
        return parts.joined(separator: " · ")
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if state.busy {
                Button {
                    state.openAgentRuns()
                } label: {
                    HStack(spacing: 4) {
                        ProgressView().controlSize(.small)
                        if state.running.count > 1 {
                            Text("\(state.running.count)")
                                .uiFont(.caption, design: .monospaced)
                        }
                    }
                }
                .buttonStyle(.borderless)
                .help("View running agent threads")
                .interfaceZoom(state.zoom)
            }
            UpdateStatusPill(updater: updater).interfaceZoom(state.zoom)
            SyncStatusPill(sync: sync).interfaceZoom(state.zoom)
            ProjectMenu().interfaceZoom(state.zoom)
            AgentMenu().interfaceZoom(state.zoom)
            SemanticZoomControl().interfaceZoom(state.zoom)
            Button {
                state.showOutline.toggle()
            } label: {
                Label("Outline", systemImage: state.showOutline ? "list.bullet.indent" : "list.bullet")
            }
            .help(state.showOutline ? "Hide outline (⌃⌘O)" : "Show outline (⌃⌘O)")
            .interfaceZoom(state.zoom)
            Button {
                state.toggleZenMode()
            } label: {
                Label("Zen Mode", systemImage: "rectangle.center.inset.filled")
            }
            .help("Zen Mode (⇧⌘F)")
            .interfaceZoom(state.zoom)
            Button {
                state.showHistory.toggle()
            } label: {
                Label("History", systemImage: "clock.arrow.circlepath")
            }
            .help("Version history (⌥⌘H)")
            .keyboardShortcut("h", modifiers: [.command, .option])
            .interfaceZoom(state.zoom)
        }
    }
}

/// Where the agent works: the author's project folder (so it can write code), or the document's scratch workspace.
struct ProjectMenu: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        Menu {
            if let url = state.projectURL {
                Section(url.path) {
                    Button("Show in Finder") { state.revealWorkspace() }
                    Button("Open in Terminal") { state.openProjectInTerminal() }
                }
                Button("Change Project Folder…") { state.chooseProjectFolder() }
                Button("Stop Using Project Folder") { state.setProjectFolder(nil) }
            } else {
                if let name = state.projectName { Text("“\(name)” is missing") }
                Button("Choose Project Folder…") { state.chooseProjectFolder() }
                Text("Pick a folder (e.g. a code repo) and the agent can write code, run builds and edit files there.")
            }
            let recent = state.recentProjectFolders
            if !recent.isEmpty {
                Section("Recent Projects") {
                    ForEach(recent, id: \.self) { url in
                        Button {
                            state.selectProjectFolder(url)
                        } label: {
                            Label(ProjectFolderStore.displayLabel(for: url, among: recent), systemImage: "folder")
                        }
                    }
                    Button("Clear Recent Projects") { state.clearRecentProjectFolders() }
                }
            }
            Divider()
            Text(hint)
        } label: {
            Label(state.projectName ?? "No project", systemImage: state.projectURL != nil ? "folder.fill" : "folder")
                .labelStyle(.titleAndIcon)
        }
        .help(state.projectURL.map { "Agent works in \($0.path)" } ?? "Choose a project folder for the agent to work in")
    }

    private var hint: String {
        switch state.toolPolicy {
        case .full: return "Agent tools: Full — can change files and run commands."
        case .unrestricted: return "Agent tools: Unrestricted — can change anything on this Mac."
        case .research: return "Agent tools: Research — read-only (Copilot asks before changes)."
        case .off: return "Agent tools: Off — the agent only edits the document."
        }
    }
}

struct PreviewBanner: View {
    @EnvironmentObject var state: AppState
    @Environment(\.marginsTheme) private var theme
    let version: Version

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "clock.arrow.circlepath")
            Text("Viewing **v\(version.number)** — \(version.slug)").lineLimit(1)
            Text(version.createdAt, style: .relative).foregroundStyle(.secondary) + Text(" ago").foregroundStyle(.secondary)
            Spacer()
            Button("Return to latest") { state.returnToLatest() }
            Button("Restore this version") { state.restore(version) }
                .buttonStyle(.borderedProminent)
        }
        .uiFont(.callout)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(theme.swiftUIColor("threadBg"))
        .overlay(Divider(), alignment: .bottom)
    }
}

private struct PermissionBanner: View {
    @EnvironmentObject var state: AppState
    @Environment(\.interfaceZoom) private var zoom
    let ask: PermissionAsk

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: ask.request.kind.symbol)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text(ask.request.title)
                    .uiFont(.callout, weight: .semibold)
                    .lineLimit(1)
                if !ask.request.detail.isEmpty {
                    Text(ask.request.detail)
                        .uiFont(.caption, design: .monospaced)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            }
            Spacer()
            Button("Allow") { state.answerPermission(step: ask.step, .allowOnce) }
            Button("Allow all") { state.answerPermission(step: ask.step, .allowAlways) }
                .help("Allow this and similar actions for the rest of this instruction")
            Button("Deny") { state.answerPermission(step: ask.step, .deny) }
        }
        .uiFont(.callout)
        .controlSize(UITypography.controlSize(for: zoom))
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.orange.opacity(0.08))
        .overlay(Divider(), alignment: .bottom)
    }
}

