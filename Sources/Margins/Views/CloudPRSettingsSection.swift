import MarginsCore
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
        }
        if state.cloudPRPolicy == .auto {
            Section("Decision model") {
                TextField("Base URL", text: $state.cloudPRDecisionModel.baseURL,
                          prompt: Text(CloudPRDecisionModel.defaultBaseURL))
                TextField("Model", text: $state.cloudPRDecisionModel.model, prompt: Text("required"))
                SecureField("API key", text: $ui.value.apiKey, prompt: Text("stored in Keychain"))
                    .onSubmit(saveKey)
                Text(hint).font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button(ui.value.testing ? "Testing…" : "Test decision") { test() }
                        .disabled(ui.value.testing || state.cloudPRDecisionModel.endpoint == nil)
                    if let r = ui.value.testResult { Text(r).font(.caption).foregroundStyle(.secondary).lineLimit(3) }
                }
            }
            .onAppear { ui.value.apiKey = Keychain.get(CloudPRDecisionModel.keychainAccount) ?? "" }
            .onDisappear(perform: saveKey)
        }
    }

    private var hint: String {
        let fallback = "composer tasks open a pull request and thread or paragraph prompts run read-only"
        guard state.cloudPRDecisionModel.endpoint != nil else {
            return "Any OpenAI-compatible Chat Completions endpoint. Until a model is set, \(fallback)."
        }
        return "Asked once per task before launch (at most \(Int(CloudPRDecider.timeout)) s). If the call fails, \(fallback)."
    }

    private func saveKey() {
        let account = CloudPRDecisionModel.keychainAccount
        if ui.value.apiKey != (Keychain.get(account) ?? "") { Keychain.set(ui.value.apiKey, for: account) }
    }

    private func test() {
        saveKey()
        guard let provider = state.cloudPRDecisionProvider else { return }
        let model = state.cloudPRDecisionModel.modelID
        ui.value.testing = true
        ui.value.testResult = nil
        Task {
            defer { ui.value.testing = false }
            do {
                let decision = try await CloudPRDecider.ask(provider, model: model, instruction: Self.sampleInstruction,
                                                            excerpt: nil, context: .composer)
                ui.value.testResult = "OK — \(decision.createPullRequest ? "PR" : "Read-only"): \(decision.reason)"
            } catch {
                ui.value.testResult = error.localizedDescription
            }
        }
    }
}
