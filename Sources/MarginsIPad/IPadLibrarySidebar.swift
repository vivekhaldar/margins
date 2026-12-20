import MarginsCore
import MarginsShared
import SwiftUI

struct IPadLibrarySidebar: View {
    @ObservedObject var state: AppState
    @ObservedObject var sync: SyncController
    @Binding var localDocuments: [URL]
    @Binding var query: String
    var onOpen: (URL) -> Void
    var onNew: () -> Void
    var onImport: () -> Void
    var onOpenSettings: () -> Void
    var onRename: (URL) -> Void
    var onDelete: (URL) -> Void

    var body: some View {
        List {
            if sync.isConnected && !filteredEntries.isEmpty {
                Section("Google Drive Library") {
                    ForEach(filteredEntries) { entry in
                        Button {
                            Task { await sync.openFromLibrary(entry) }
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(entry.title.isEmpty ? "Untitled" : entry.title).lineLimit(1)
                                    Text("\(entry.filename) · \(entry.modifiedAt.formatted(.relative(presentation: .named)))")
                                        .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                Spacer()
                                IPadSyncBadge(state: entry.state)
                            }
                        }
                    }
                }
            }
            Section("On This iPad") {
                ForEach(filteredLocal, id: \.self) { url in
                    Button { onOpen(url) } label: {
                        HStack {
                            Image(systemName: "doc.text").foregroundStyle(.secondary)
                            Text(url.deletingPathExtension().lastPathComponent).lineLimit(1)
                            Spacer()
                            if url.standardizedFileURL == state.fileURL.standardizedFileURL {
                                Image(systemName: "checkmark").font(.caption.weight(.semibold)).foregroundStyle(.tint)
                            }
                        }
                    }
                    .contextMenu {
                        Button("Open") { onOpen(url) }
                        Button("Open in New Window") { IPadDocumentHost.shared.openInNewWindow(url) }
                        Button("Rename…") { onRename(url) }
                        Button("Delete", role: .destructive) { onDelete(url) }
                    }
                }
            }
        }
        .searchable(text: $query, prompt: "Search library")
        .navigationTitle("Margins")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button(action: onNew) { Label("New Document", systemImage: "square.and.pencil") }
                Button(action: onImport) { Label("Import", systemImage: "square.and.arrow.down") }
            }
            ToolbarItem(placement: .bottomBar) {
                Button(action: onOpenSettings) { Label("Settings", systemImage: "gearshape") }
            }
            if sync.isConnected {
                ToolbarItem(placement: .bottomBar) {
                    Button { Task { await sync.syncNow() } } label: {
                        Label("Sync", systemImage: "arrow.triangle.2.circlepath")
                    }
                }
            }
        }
    }

    private var filteredEntries: [SyncEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = sync.index.sortedByRecency
        guard !q.isEmpty else { return all }
        return all.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.filename.localizedCaseInsensitiveContains(q)
        }
    }

    private var filteredLocal: [URL] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return localDocuments }
        return localDocuments.filter { $0.deletingPathExtension().lastPathComponent.localizedCaseInsensitiveContains(q) }
    }
}

private struct IPadSyncBadge: View {
    let state: DocumentSyncState

    var body: some View {
        Text(label)
            .font(.caption2)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(tint.opacity(0.14), in: Capsule())
            .foregroundStyle(tint)
    }

    private var label: String {
        switch state {
        case .synced: return "Synced"
        case .pendingUpload: return "Pending"
        case .downloading: return "Downloading"
        case .cloudOnly: return "Cloud-only"
        case .conflict: return "Conflict"
        }
    }

    private var tint: Color {
        switch state {
        case .synced: return .green
        case .pendingUpload: return .secondary
        case .downloading, .cloudOnly: return .blue
        case .conflict: return .orange
        }
    }
}
