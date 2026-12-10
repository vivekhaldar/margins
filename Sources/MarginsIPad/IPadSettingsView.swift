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
    @State private var modelID = ""
    @State private var iosClientID = ""
    @State private var savedBanner: String?
    @State private var loadError: String?
    @State private var isLoadingModels = false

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
                    Picker("Model", selection: $modelID) {
                        ForEach(models, id: \.id) { model in
                            Text(model.name).tag(model.id)
                        }
                    }
                }
            }
            TextField("Model ID (e.g. gpt-4o or claude-sonnet-4-5)", text: $modelID)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()

            HStack {
                Button {
                    saveOpenAIConfig()
                    guard let provider = openAIProvider else { return }
                    isLoadingModels = true
                    loadError = nil
                    state.lastError = nil
                    Task {
                        await state.loadModels(for: provider)
                        isLoadingModels = false
                        let loaded = state.models[provider.id] ?? []
                        if let error = state.lastError, !error.isEmpty, loaded.isEmpty {
                            loadError = error
                            savedBanner = nil
                        } else {
                            if modelID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                               let first = loaded.first {
                                modelID = first.id
                                saveOpenAIConfig()
                            }
                            savedBanner = loaded.isEmpty ? "Saved (0 models)" : "Loaded \(loaded.count) models"
                        }
                    }
                } label: {
                    if isLoadingModels {
                        ProgressView()
                    } else {
                        Text("Save & Load Models")
                    }
                }
                .disabled(isLoadingModels || baseURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Spacer()
                if let savedBanner {
                    Text(savedBanner)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            if let loadError {
                Text(loadError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        } header: {
            Text("LLM Endpoint (OpenAI-Compatible / LiteLLM)")
        } footer: {
            Text("Works with LiteLLM proxies, OpenAI, OpenRouter, or any OpenAI-compatible /v1 endpoint.")
        }
    }

    private var googleDriveSection: some View {
        Section {
            if sync.hasBundledOAuthClient {
                Label("Margins iPadOS OAuth client configured", systemImage: "checkmark.shield")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            TextField(
                sync.hasBundledOAuthClient ? "Custom iOS OAuth Client ID (optional)" : "iOS OAuth Client ID",
                text: $iosClientID
            )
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
                HStack {
                    Button {
                        startGoogleSignIn()
                    } label: {
                        if sync.isSigningIn {
                            HStack(spacing: 8) {
                                ProgressView()
                                Text("Signing in…")
                            }
                        } else {
                            Label("Sign in with Google", systemImage: "icloud.and.arrow.up")
                        }
                    }
                    .disabled(sync.isSigningIn)
                    if sync.isSigningIn {
                        Spacer()
                        Button("Cancel", role: .cancel) {
                            sync.cancelSignIn()
                        }
                    }
                }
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

    private func startGoogleSignIn() {
        let trimmed = iosClientID.trimmingCharacters(in: .whitespacesAndNewlines)
        sync.oauthConfig = GoogleOAuthConfig(clientID: trimmed, clientSecret: "")
        guard sync.hasOAuthClient else {
            sync.lastError = "Enter a Google iOS OAuth Client ID above first (create an iOS OAuth 2.0 client ID for bundle ID app.getmargins.ipad in Google Cloud Console)."
            return
        }
        sync.connectGoogleDrive()
    }

    private func loadCurrentSettings() {
        if let provider = openAIProvider {
            baseURL = provider.baseURL
            apiKey = Keychain.get(provider.id.uuidString) ?? ""
            modelID = provider.model
        }
        iosClientID = sync.oauthConfig.clientID
    }

    private func saveOpenAIConfig() {
        let model = modelID.trimmingCharacters(in: .whitespacesAndNewlines)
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
