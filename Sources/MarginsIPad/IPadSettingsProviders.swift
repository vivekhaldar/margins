import MarginsCore
import MarginsShared
import SwiftUI

struct IPadProvidersSettings: View {
    @ObservedObject var state: AppState
    @State private var selectedID: UUID?

    var body: some View {
        List {
            Section("Local") {
                ForEach(state.providers) { provider in
                    NavigationLink {
                        IPadProviderDetail(state: state, providerID: provider.id)
                    } label: {
                        HStack {
                            Image(systemName: provider.enabled ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(provider.enabled ? Color.green : Color.secondary)
                            VStack(alignment: .leading) {
                                Text(provider.name)
                                Text(provider.kind.title).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if state.agentTarget == .local(provider.id) {
                                Text("Active").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                .onDelete(perform: delete)
            }
            Section {
                Button("Add OpenAI-compatible provider") {
                    let provider = ProviderConfig(kind: .openAICompatible, name: "OpenAI-compatible API", enabled: true)
                    state.providers.append(provider)
                    selectedID = provider.id
                }
            } footer: {
                Text("iPad runs OpenAI-compatible endpoints (LiteLLM, OpenAI, OpenRouter, Ollama). Copilot, Codex, Claude Code, pi, and cloud agents need the Mac app.")
            }
        }
        .navigationTitle("Providers")
        .onAppear { selectedID = selectedID ?? state.providers.first?.id }
    }

    private func delete(at offsets: IndexSet) {
        guard state.providers.count > 1 else { return }
        for index in offsets {
            let id = state.providers[index].id
            state.invalidate(id)
            state.providers.removeAll { $0.id == id }
        }
    }
}

struct IPadProviderDetail: View {
    @ObservedObject var state: AppState
    let providerID: UUID
    @State private var apiKey = ""
    @State private var testResult: String?
    @State private var testing = false

    private var index: Int? { state.providers.firstIndex { $0.id == providerID } }

    var body: some View {
        if let index {
            Form {
                Section {
                    Text(state.providers[index].kind.subscriptionNote)
                        .font(.callout).foregroundStyle(.secondary)
                    TextField("Name", text: $state.providers[index].name)
                    Toggle("Enabled", isOn: $state.providers[index].enabled)
                    Button(state.agentTarget == .local(providerID) ? "Active provider" : "Use this provider") {
                        state.agentTarget = .local(providerID)
                    }
                    .disabled(state.agentTarget == .local(providerID) || !state.providers[index].enabled)
                }
                if state.providers[index].kind == .openAICompatible {
                    Section("Endpoint") {
                        TextField("Base URL", text: $state.providers[index].baseURL)
                            .keyboardType(.URL)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        SecureField("API key (stored in Keychain)", text: $apiKey)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        Text("Leave the key empty for local servers like Ollama.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Section("Model") {
                        TextField("Default model", text: $state.providers[index].model)
                            .textInputAutocapitalization(.never)
                        Button(testing ? "Testing…" : "Test connection & list models") { test() }
                            .disabled(testing)
                        if let testResult { Text(testResult).font(.caption).foregroundStyle(.secondary) }
                        if let list = state.models[providerID], !list.isEmpty {
                            Picker("Available", selection: $state.providers[index].model) {
                                ForEach(list) { Text($0.name).tag($0.id) }
                            }
                        }
                    }
                } else {
                    Section {
                        Text("\(state.providers[index].kind.title) requires macOS. Configure an OpenAI-compatible endpoint on iPad.")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle(state.providers[index].name)
            .onAppear { apiKey = Keychain.get(providerID.uuidString) ?? "" }
            .onDisappear(perform: saveKey)
        } else {
            Text("Provider removed").foregroundStyle(.secondary)
        }
    }

    private func saveKey() {
        guard let index, state.providers[index].kind == .openAICompatible else { return }
        if apiKey != (Keychain.get(providerID.uuidString) ?? "") {
            Keychain.set(apiKey, for: providerID.uuidString)
            state.invalidate(providerID)
        }
    }

    private func test() {
        saveKey()
        guard let index else { return }
        state.invalidate(providerID)
        testing = true
        testResult = nil
        let config = state.providers[index]
        Task {
            defer { testing = false }
            do {
                let provider = try state.provider(for: config)
                let list = try await provider.availableModels()
                state.models[providerID] = list
                testResult = "OK — \(list.count) model\(list.count == 1 ? "" : "s")"
            } catch {
                testResult = error.localizedDescription
            }
        }
    }
}
