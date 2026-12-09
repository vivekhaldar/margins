import MarginsCore
import MarginsShared
import SwiftUI

/// Settings › Copilot Cloud: the Pull requests policy and, in Auto, the model that decides per task.
struct CloudPRSettingsSection: View {
    @EnvironmentObject var state: AppState
    @StateObject private var ui = Local(SectionUI())

    struct SectionUI { var apiKey = ""; var testResult: String?; var testing = false }

    static let sampleInstruction = "Fix the crash when saving an untitled document."

    var body: some View {
        Section("Run defaults") {
            Picker("Pull requests", selection: $state.cloudPRPolicy) {
                ForEach(CloudPRPolicy.allCases) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
            Text(state.cloudPRPolicy.detail).font(.caption).foregroundStyle(.secondary)
            TextField("Default model", text: $state.cloudDefaultModel, prompt: Text("GitHub default"))
            Picker("Known models", selection: $state.cloudDefaultModel) {
                ForEach(CopilotCloudModel.options(including: state.cloudDefaultModel)) { Text($0.name).tag($0.id) }
            }
            Text("GitHub doesn't list cloud models; enter any model ID your Copilot plan allows.")
                .font(.caption).foregroundStyle(.secondary)
        }
        if state.cloudPRPolicy == .auto {
            Section("Decision model") {
                TextField("Base URL", text: $state.cloudPRDecisionModel.baseURL,
                          prompt: Text(CloudPRDecisionModel.defaultBaseURL))
                TextField("Model", text: $state.cloudPRDecisionModel.model, prompt: Text("optional — reuses OpenAI-compatible provider"))
                SecureField("API key", text: $ui.value.apiKey, prompt: Text("stored in Keychain"))
                    .onSubmit(saveKey)
                Text(hint).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(ui.value.testing ? "Testing…" : "Test decision") { test() }
                        .disabled(ui.value.testing || state.resolvedCloudPRDecisionEndpoint == nil)
                    if let r = ui.value.testResult { Text(r).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                }
            }
            .onAppear { ui.value.apiKey = Keychain.get(CloudPRDecisionModel.keychainAccount) ?? "" }
            .onDisappear(perform: saveKey)
        }
    }

    private var hint: String {
        let fallback = "composer tasks open a pull request and thread or paragraph prompts run read-only"
        guard let target = state.resolvedCloudPRDecisionEndpoint else {
            return "Any OpenAI-compatible Chat Completions endpoint (or leave blank to reuse an enabled OpenAI-compatible provider). Until one is configured, \(fallback)."
        }
        if target.isFallbackProvider {
            return "Reusing your configured \"\(target.displayName)\" provider (\(target.model)). Set a model above to override it. If the call fails, \(fallback)."
        }
        return "Asked once per task before launch (at most \(Int(CloudPRDecider.timeout)) s). If the call fails, \(fallback)."
    }

    private func saveKey() {
        let account = CloudPRDecisionModel.keychainAccount
        if ui.value.apiKey != (Keychain.get(account) ?? "") { Keychain.set(ui.value.apiKey, for: account) }
    }

    private func test() {
        saveKey()
        guard let target = state.resolvedCloudPRDecisionEndpoint,
              let provider = state.cloudPRDecisionProvider else { return }
        ui.value.testing = true
        ui.value.testResult = nil
        Task {
            defer { ui.value.testing = false }
            do {
                let decision = try await CloudPRDecider.ask(provider, model: target.model, instruction: Self.sampleInstruction,
                                                            excerpt: nil, context: .composer)
                ui.value.testResult = "OK — \(decision.createPullRequest ? "PR" : "Read-only"): \(decision.reason)"
            } catch {
                ui.value.testResult = error.localizedDescription
            }
        }
    }
}
