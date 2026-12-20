import MarginsCore
import MarginsShared
import SwiftUI

struct IPadAgentMenu: View {
    @ObservedObject var state: AppState
    var onOpenSettings: () -> Void

    var body: some View {
        Menu {
            Section("Local") {
                if state.enabledProviders.isEmpty { Text("No enabled providers") }
                ForEach(state.enabledProviders) { provider in
                    Menu {
                        localModels(provider)
                    } label: {
                        if state.agentTarget == .local(provider.id) {
                            Label(provider.name, systemImage: "checkmark")
                        } else {
                            Text(provider.name)
                        }
                    }
                }
            }
            Section("Agent tools") {
                ForEach(AgentToolPolicy.allCases) { policy in
                    Toggle(policy.title, isOn: Binding(
                        get: { state.toolPolicy == policy },
                        set: { _ in state.toolPolicy = policy }
                    ))
                }
                if state.toolPolicy != .off, state.activeProvider?.kind.supportsTools == false {
                    Text("This provider has no tools; it answers from the document only.")
                }
            }
            Divider()
            Button("Providers…", action: onOpenSettings)
        } label: {
            Label(currentLabel, systemImage: "cpu")
                .labelStyle(.titleAndIcon)
                .lineLimit(1)
        }
        .task(id: state.agentTarget) {
            guard let provider = state.activeProvider, state.models[provider.id] == nil else { return }
            if provider.kind == .openAICompatible, (Keychain.get(provider.id.uuidString) ?? "").isEmpty { return }
            await state.loadModels(for: provider)
        }
    }

    @ViewBuilder
    private func localModels(_ provider: ProviderConfig) -> some View {
        let list = state.models[provider.id] ?? []
        if !list.contains(where: { $0.id == "" }) {
            Toggle("Default model", isOn: selection(provider, ""))
        }
        if !provider.model.isEmpty && !list.contains(where: { $0.id == provider.model }) {
            Toggle(provider.model, isOn: selection(provider, provider.model))
        }
        ForEach(list) { model in
            Toggle(model.name, isOn: selection(provider, model.id))
        }
        if list.isEmpty {
            Button("Load models…") { Task { await state.loadModels(for: provider) } }
        }
    }

    private func selection(_ provider: ProviderConfig, _ modelID: String) -> Binding<Bool> {
        Binding(
            get: { state.agentTarget == .local(provider.id) && state.activeProvider?.model == modelID },
            set: { _ in
                state.agentTarget = .local(provider.id)
                state.setModel(modelID, for: provider.id)
            }
        )
    }

    private var currentLabel: String {
        guard let provider = state.activeProvider else { return "No provider" }
        var model = state.models[provider.id]?.first { $0.id == provider.model }?.name ?? provider.model
        if provider.model.isEmpty, let open = model.firstIndex(of: "("), model.hasSuffix(")") {
            model = String(model[model.index(after: open)..<model.index(before: model.endIndex)])
        }
        return "\(provider.name) · \(model.isEmpty ? "Default" : model)"
    }
}

struct IPadSyncStatusButton: View {
    @ObservedObject var sync: SyncController
    @ObservedObject var state: AppState
    var onOpenSettings: () -> Void
    @State private var showPopover = false

    var body: some View {
        Button { showPopover.toggle() } label: {
            Label(pillLabel, systemImage: pillIcon)
                .labelStyle(.titleAndIcon)
                .foregroundStyle(pillColor)
        }
        .popover(isPresented: $showPopover) {
            VStack(alignment: .leading, spacing: 10) {
                Text(sync.isConnected ? "Google Drive Sync" : "Local-Only Mode").fontWeight(.semibold)
                if sync.isConnected {
                    if let last = sync.index.lastSyncedAt {
                        Text("Last synced \(last.formatted(.relative(presentation: .named)))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let err = sync.lastError {
                        Text(err).font(.caption).foregroundStyle(.red).lineLimit(3)
                    }
                    Button("Sync Now") { Task { await sync.syncNow() } }
                        .disabled(sync.status == .syncing)
                } else {
                    Text("Connect Google Drive to sync documents, history, and threads.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Button("Sync Settings…") {
                    showPopover = false
                    onOpenSettings()
                }
            }
            .padding(12)
            .frame(width: 280)
        }
    }

    private var pillLabel: String {
        if !sync.isConnected { return "Local" }
        if sync.entry(for: state.doc.id)?.state == .conflict { return "Conflict" }
        if let merged = sync.recentAutoMergeMessage { return merged }
        switch sync.status {
        case .disconnected: return "Local"
        case .syncing: return "Syncing…"
        case .offline: return "Offline"
        case .error: return "Sync Error"
        case .synced, .conflict: return "Synced"
        }
    }

    private var pillIcon: String {
        if !sync.isConnected { return "ipad" }
        switch sync.status {
        case .syncing: return "arrow.triangle.2.circlepath.icloud"
        case .offline: return "icloud.slash"
        case .error: return "exclamationmark.icloud"
        default: return "checkmark.icloud"
        }
    }

    private var pillColor: Color {
        if !sync.isConnected { return .secondary }
        switch sync.status {
        case .syncing: return .accentColor
        case .offline, .conflict: return .orange
        case .error: return .red
        default: return .secondary
        }
    }
}
