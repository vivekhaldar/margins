#if DEBUG
import Foundation
import MarginsCore
import MarginsShared

/// Imports a one-time local bootstrap payload (pushed over USB via `devicectl`) into
/// `AppState` and the iOS Keychain, then immediately deletes the plaintext file from disk.
enum IPadConfigBootstrap {
    struct Payload: Decodable {
        let name: String?
        let baseURL: String
        let model: String?
        let apiKey: String?
    }

    private static let filename = "margins-bootstrap.json"

    @MainActor
    static func applyIfPresent(to state: AppState) {
        let fm = FileManager.default
        let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first
        let candidates = [
            docs?.appendingPathComponent(filename),
            fm.temporaryDirectory.appendingPathComponent(filename)
        ].compactMap { $0 }

        guard let fileURL = candidates.first(where: { fm.fileExists(atPath: $0.path) }) else {
            return
        }
        defer { try? fm.removeItem(at: fileURL) }

        guard let data = try? Data(contentsOf: fileURL),
              let payload = try? JSONDecoder().decode(Payload.self, from: data) else {
            return
        }

        let trimmedURL = payload.baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedURL.isEmpty else { return }
        let trimmedModel = (payload.model ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = (payload.apiKey ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let displayName = (payload.name?.trimmingCharacters(in: .whitespacesAndNewlines))
            .flatMap { $0.isEmpty ? nil : $0 } ?? "LiteLLM / OpenAI"

        if let index = state.providers.firstIndex(where: { $0.kind == .openAICompatible }) {
            state.providers[index].name = displayName
            state.providers[index].baseURL = trimmedURL
            if !trimmedModel.isEmpty { state.providers[index].model = trimmedModel }
            state.providers[index].enabled = true
            let account = state.providers[index].id.uuidString
            if !trimmedKey.isEmpty { Keychain.set(trimmedKey, for: account) }
            state.agentTarget = .local(state.providers[index].id)
            state.invalidate(state.providers[index].id)
        } else {
            let provider = ProviderConfig(
                kind: .openAICompatible,
                name: displayName,
                enabled: true,
                baseURL: trimmedURL,
                model: trimmedModel
            )
            if !trimmedKey.isEmpty { Keychain.set(trimmedKey, for: provider.id.uuidString) }
            state.providers.append(provider)
            state.agentTarget = .local(provider.id)
        }
        state.persistProviders()
    }
}
#endif
