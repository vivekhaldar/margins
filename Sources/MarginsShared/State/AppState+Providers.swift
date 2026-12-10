import Foundation
import MarginsCore

public extension AppState {
    // MARK: - Providers

    var activeProvider: ProviderConfig? {
        guard case .local(let id) = agentTarget else { return nil }
        return enabledProviders.first { $0.id == id }
    }

    var lastLocalProvider: ProviderConfig? { enabledProviders.first { $0.id == lastLocalProviderID } }
    var enabledProviders: [ProviderConfig] { providers.filter(\.enabled) }

    var isCloudTarget: Bool { activeCloudBackend != nil }
    var activeCloudBackend: CloudBackend? {
        guard case .cloud(let backend) = agentTarget else { return nil }
        return backend
    }

    func agentTargetChanged(from previous: AgentTarget) {
        guard agentTarget != previous else { return }
        switch agentTarget {
        case .local(let id): lastLocalProviderID = id
        case .cloud(let backend): lastCloudBackend = backend
        }
        Task { await editor.setCloudMode(isCloudTarget) }
        if isCloudTarget { refreshCloudContext(forceRepoResolve: false) }
    }

    func toggleLocalCloudTarget() {
        agentTarget = agentTarget.toggled(lastLocal: lastLocalProviderID, lastCloud: lastCloudBackend,
                                          enabledCloud: enabledCloudBackends)
    }

    func reconcileAgentTarget() {
        lastLocalProviderID = AgentTarget.localFallback(preferred: lastLocalProviderID, providers: providers)
            ?? providers.first?.id ?? lastLocalProviderID
        let target = agentTarget.resolvingDisabledCloud(lastLocal: lastLocalProviderID, enabledCloud: enabledCloudBackends)
        let resolved = isCloudTarget ? target : .local(lastLocalProviderID)
        if agentTarget != resolved { agentTarget = resolved }
    }

    static func readEnabledCloudBackends(_ defaults: UserDefaults) -> Set<CloudBackend> {
        guard let stored = defaults.stringArray(forKey: "enabledCloudBackends") else { return Set(CloudBackend.allCases) }
        return Set(stored.compactMap(CloudBackend.init(rawValue:)))
    }

    static func readCloudPRPolicy(_ defaults: UserDefaults) -> CloudPRPolicy {
        defaults.string(forKey: "cloudPRPolicy").flatMap(CloudPRPolicy.init(rawValue:)) ?? .auto
    }

    static func readCloudPRDecisionModel(_ defaults: UserDefaults) -> CloudPRDecisionModel {
        defaults.data(forKey: CloudPRDecisionModel.defaultsKey)
            .flatMap { try? JSONDecoder().decode(CloudPRDecisionModel.self, from: $0) } ?? CloudPRDecisionModel()
    }

    /// Settings › Copilot Cloud › Decision model, read straight from preferences so every window agrees.
    /// The API key is in the Keychain.
    var cloudPRDecisionModel: CloudPRDecisionModel {
        get { Self.readCloudPRDecisionModel(defaults) }
        set {
            guard newValue != cloudPRDecisionModel, let data = try? JSONEncoder().encode(newValue) else { return }
            objectWillChange.send()
            defaults.set(data, forKey: CloudPRDecisionModel.defaultsKey)
        }
    }

    /// Bounds the whole decision call; the provider's own 300-second request timeout is meant for edits.
    static let cloudPRDecisionSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForResource = CloudPRDecider.timeout
        return URLSession(configuration: configuration)
    }()

    /// Resolved decision model target: either the dedicated Settings › Decision model or the first
    /// enabled OpenAI-compatible provider with a valid base URL and model.
    var resolvedCloudPRDecisionEndpoint: CloudPRDecisionModel.ResolvedEndpoint? {
        cloudPRDecisionModel.resolve(fallbackProviders: providers)
    }

    /// Nil until either a dedicated decision model or an OpenAI-compatible provider is configured.
    var cloudPRDecisionProvider: ModelProvider? {
        guard let target = resolvedCloudPRDecisionEndpoint else { return nil }
        return OpenAICompatibleProvider(displayName: target.displayName, baseURL: target.baseURL,
                                        apiKey: Keychain.get(target.keychainAccount),
                                        session: Self.cloudPRDecisionSession)
    }

    /// Resolves `create_pull_request` for a Copilot Cloud task from the policy and, in Auto, the decision model.
    func decideCloudPR(_ instruction: String, excerpt: String?, context: CloudInvocationContext) async -> CloudPRDecision {
        let policy = cloudPRPolicy
        let target = policy == .auto ? resolvedCloudPRDecisionEndpoint : nil
        let provider = target.map {
            OpenAICompatibleProvider(displayName: $0.displayName, baseURL: $0.baseURL,
                                     apiKey: Keychain.get($0.keychainAccount),
                                     session: Self.cloudPRDecisionSession)
        }
        return await CloudPRDecider.decide(instruction: instruction, excerpt: excerpt, context: context, policy: policy,
                                           provider: provider, model: target?.model ?? "")
    }

    func setModel(_ model: String, for id: UUID) {
        guard let i = providers.firstIndex(where: { $0.id == id }) else { return }
        providers[i].model = model
    }

    func setReasoningEffort(_ effort: ReasoningEffort?, for id: UUID) {
        guard let i = providers.firstIndex(where: { $0.id == id }), providers[i].kind.supportsReasoningEffort else { return }
        providers[i].reasoningEffort = effort
    }

    func reloadProviderSettings() {
        // Snapshot all shared settings before applying changes that can write their defaults.
        let enabled = Self.readEnabledCloudBackends(defaults)
        let prPolicy = Self.readCloudPRPolicy(defaults)
        let detached = defaults.bool(forKey: "ampDefaultDetached")
        let model = defaults.string(forKey: "cloudDefaultModel") ?? ""
        if let data = defaults.data(forKey: "providers"),
           let stored = try? JSONDecoder().decode([ProviderConfig].self, from: data),
           !stored.isEmpty, providers != stored {
            // Existing runs keep their provider; provider(for:) refreshes changed connections on next use.
            for config in providers where !stored.contains(config) { models[config.id] = nil }
            providers = stored
        }
        if enabledCloudBackends != enabled { enabledCloudBackends = enabled }
        if cloudPRPolicy != prPolicy { cloudPRPolicy = prPolicy }
        if ampDefaultDetached != detached { ampDefaultDetached = detached }
        if cloudDefaultModel != model { cloudDefaultModel = model }
    }

    func persistProviders() {
        if let d = try? JSONEncoder().encode(providers) { defaults.set(d, forKey: "providers") }
    }

    func reloadFontPreferences() {
        guard let data = defaults.data(forKey: "fontPreferences"),
              let stored = try? JSONDecoder().decode(FontPreferences.self, from: data) else { return }
        if fontPreferences != stored {
            fontPreferences = stored
        }
    }

    func persistFontPreferences() {
        if let d = try? JSONEncoder().encode(fontPreferences) { defaults.set(d, forKey: "fontPreferences") }
    }

    func applyFontsToEditor() {
        let fonts = effectiveFontPreferences
        let docFont = fonts.documentFontCSS, uiFont = fonts.uiFontCSS
        Task { await editor.setFonts(document: docFont, ui: uiFont) }
    }

    func provider(for config: ProviderConfig) throws -> ModelProvider {
        if let hit = instances[config.id], hit.config.binaryPath == config.binaryPath,
           hit.config.baseURL == config.baseURL, hit.config.kind == config.kind {
            return hit.provider
        }
        instances[config.id]?.provider.shutdown()
        let p = try ProviderFactory.make(config, apiKey: Keychain.get(config.id.uuidString))
        instances[config.id] = (config, p)
        return p
    }

    func invalidate(_ id: UUID) {
        instances[id]?.provider.shutdown()
        instances[id] = nil
        models[id] = nil
    }

    func loadModels(for config: ProviderConfig) async {
        do {
            let list = try await provider(for: config).availableModels()
            models[config.id] = list
        } catch {
            models[config.id] = []
            lastError = error.localizedDescription
        }
    }

    func shutdownProviders() {
        instances.values.forEach { $0.provider.shutdown() }
        instances.removeAll()
    }
}
