import MarginsCore
import MarginsShared
import SwiftUI

struct IPadSettingsView: View {
    @ObservedObject var state: AppState
    @ObservedObject private var sync = SyncController.shared
    @ObservedObject private var themeStore = ThemeStore.shared
    @Environment(\.dismiss) private var dismiss

    @State private var baseURL = ""
    @State private var apiKey = ""
    @State private var selectedModel = ""
    @State private var customModel = ""
    @State private var iosClientID = ""
    @State private var savedBanner: String?

    private var openAIProvider: ProviderConfig? {
        state.providers.first { $0.kind == .openAICompatible }
    }

    var body: some View {
        NavigationStack {
            Form {
                llmSection
                googleDriveSection
                appearanceSection
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") {
                        saveOpenAIConfig()
                        dismiss()
                    }
                }
            }
            .onAppear { loadCurrentSettings() }
        }
    }

    private var llmSection: some View {
        Section {
            TextField("Base URL (e.g. https://litellm.example.com/v1)", text: $baseURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("API Key (stored in Keychain)", text: $apiKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            if let provider = openAIProvider {
                let models = state.models[provider.id] ?? []
                if !models.isEmpty {
                    Picker("Model", selection: $selectedModel) {
                        ForEach(models, id: \.id) { model in
                            Text(model.name).tag(model.id)
                        }
                    }
                }
            }
            TextField("Model ID override", text: $customModel)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            HStack {
                Button("Save & Load Models") {
                    saveOpenAIConfig()
                    if let provider = openAIProvider {
                        Task { await state.loadModels(for: provider) }
                    }
                }
                Spacer()
                if let savedBanner {
                    Text(savedBanner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } header: {
            Text("LLM Endpoint (OpenAI-Compatible / LiteLLM)")
        } footer: {
            Text("Works with LiteLLM proxies, OpenAI, OpenRouter, or any OpenAI-compatible /v1 endpoint.")
        }
    }

    private var googleDriveSection: some View {
        Section {
            TextField("iOS OAuth Client ID", text: $iosClientID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .onChange(of: iosClientID) { _, newValue in
                    sync.oauthConfig = GoogleOAuthConfig(clientID: newValue.trimmingCharacters(in: .whitespacesAndNewlines), clientSecret: "")
                }

            if sync.isConnected {
                HStack {
                    Label("Connected", systemImage: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                    Spacer()
                    Button("Sync Now") {
                        Task { await sync.syncNow() }
                    }
                }
                Button("Disconnect Google Drive", role: .destructive) {
                    sync.disconnectGoogleDrive()
                }
            } else {
                Button {
                    sync.connectGoogleDrive()
                } label: {
                    if sync.isSigningIn {
                        ProgressView()
                    } else {
                        Label("Sign in with Google", systemImage: "icloud.and.arrow.up")
                    }
                }
                .disabled(!sync.hasOAuthClient || sync.isSigningIn)
            }

            if let error = sync.lastError, !error.isEmpty {
                Text(error)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("Google Drive Sync")
        } footer: {
            Text("Use the iOS OAuth 2.0 client ID from the same Google Cloud project as macOS Margins so both devices share the same drive.file library.")
        }
    }

    private var appearanceSection: some View {
        Section("Appearance & Theme") {
            Picker("Appearance", selection: $state.appearanceMode) {
                Text("System").tag(AppearanceMode.system)
                Text("Light").tag(AppearanceMode.light)
                Text("Dark").tag(AppearanceMode.dark)
            }
            Picker("Theme", selection: $state.selectedThemeID) {
                ForEach(themeStore.themes) { theme in
                    Text(theme.name).tag(theme.id)
                }
            }
        }
    }

    private func loadCurrentSettings() {
        if let provider = openAIProvider {
            baseURL = provider.baseURL
            apiKey = Keychain.get(provider.id.uuidString) ?? ""
            selectedModel = provider.model
            customModel = provider.model
        }
        iosClientID = sync.oauthConfig.clientID
    }

    private func saveOpenAIConfig() {
        let model = customModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? selectedModel
            : customModel.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)

        if let index = state.providers.firstIndex(where: { $0.kind == .openAICompatible }) {
            state.providers[index].baseURL = trimmedURL
            state.providers[index].model = model
            state.providers[index].enabled = true
            let account = state.providers[index].id.uuidString
            if !apiKey.isEmpty {
                Keychain.set(apiKey, for: account)
            }
            state.agentTarget = .local(state.providers[index].id)
            state.invalidate(state.providers[index].id)
        } else {
            let newProvider = ProviderConfig(
                kind: .openAICompatible,
                name: "LiteLLM / OpenAI",
                enabled: true,
                baseURL: trimmedURL,
                model: model
            )
            if !apiKey.isEmpty {
                Keychain.set(apiKey, for: newProvider.id.uuidString)
            }
            state.providers.append(newProvider)
            state.agentTarget = .local(newProvider.id)
        }
        state.persistProviders()
        savedBanner = "Saved"
    }
}
