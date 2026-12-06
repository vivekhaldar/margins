import Foundation

/// Settings › Copilot Cloud › Pull requests: whether tasks are submitted with `create_pull_request`.
public enum CloudPRPolicy: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Ask the decision model per task (`CloudPRDecider`).
    case auto
    case always
    case never

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .auto: return "Auto"
        case .always: return "Always"
        case .never: return "Never"
        }
    }

    public var detail: String {
        switch self {
        case .auto:
            return "The decision model reads each instruction and opens a pull request only when the task needs to change the repository."
        case .always: return "Every task may commit changes and open a pull request."
        case .never: return "Every task runs read-only and answers without changing the repository."
        }
    }
}

/// Where a cloud task was launched: context for the decision model, and the default when it is unavailable.
public enum CloudInvocationContext: String, Equatable, Sendable {
    /// Top-level composer instruction.
    case composer
    /// Message in an inline selection thread.
    case inlineThread
    /// Direct `⌘↩` prompt on a document paragraph.
    case paragraphPrompt

    public init(inThread: Bool, onParagraph: Bool) {
        self = inThread ? .inlineThread : (onParagraph ? .paragraphPrompt : .composer)
    }

    /// Composer runs lean toward a PR: closing an unwanted draft PR is cheaper than waiting for a coding
    /// task that comes back as text. Threads and paragraph prompts usually want text for the document.
    public var prefersPullRequest: Bool { self == .composer }

    var promptDescription: String {
        switch self {
        case .composer: return "the top-level task composer"
        case .inlineThread: return "an inline comment thread on a passage the user selected in their document"
        case .paragraphPrompt: return "a direct prompt on one paragraph of the user's document"
        }
    }
}

/// Settings › Copilot Cloud › Decision model: any OpenAI-compatible Chat Completions endpoint. The API key
/// lives in the Keychain under `keychainAccount`, never in preferences or documents.
public struct CloudPRDecisionModel: Codable, Equatable, Sendable {
    public static let defaultsKey = "cloudPRDecisionModel"
    public static let keychainAccount = "cloudPRDecisionModel"
    public static let defaultBaseURL = "https://api.openai.com/v1"

    public var baseURL: String
    public var model: String

    public init(baseURL: String = defaultBaseURL, model: String = "") {
        self.baseURL = baseURL
        self.model = model
    }

    /// Nil until both an http(s) base URL and a model are set.
    public var endpoint: URL? {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let raw = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil else { return nil }
        return url
    }

    public var modelID: String { model.trimmingCharacters(in: .whitespacesAndNewlines) }

    /// A resolved OpenAI-compatible target for `CloudPRDecider`: either the dedicated decision model
    /// or an already-configured OpenAI-compatible provider reused automatically.
    public struct ResolvedEndpoint: Equatable, Sendable {
        public var displayName: String
        public var baseURL: URL
        public var model: String
        public var keychainAccount: String
        public var isFallbackProvider: Bool

        public init(displayName: String, baseURL: URL, model: String, keychainAccount: String, isFallbackProvider: Bool) {
            self.displayName = displayName
            self.baseURL = baseURL
            self.model = model
            self.keychainAccount = keychainAccount
            self.isFallbackProvider = isFallbackProvider
        }
    }

    /// Uses the dedicated decision model when configured; otherwise reuses the first enabled
    /// OpenAI-compatible provider that has a valid HTTP(S) base URL and model.
    public func resolve(fallbackProviders providers: [ProviderConfig]) -> ResolvedEndpoint? {
        if let url = endpoint {
            return ResolvedEndpoint(displayName: "PR decision model", baseURL: url, model: modelID,
                                    keychainAccount: Self.keychainAccount, isFallbackProvider: false)
        }
        for provider in providers where provider.enabled && provider.kind == .openAICompatible {
            let candidate = CloudPRDecisionModel(baseURL: provider.baseURL, model: provider.model)
            if let url = candidate.endpoint {
                return ResolvedEndpoint(displayName: provider.name, baseURL: url, model: candidate.modelID,
                                        keychainAccount: provider.id.uuidString, isFallbackProvider: true)
            }
        }
        return nil
    }
}

public struct CloudPRDecision: Equatable, Sendable {
    public var createPullRequest: Bool
    /// Shown on the task card: the model's reason, the policy, or why the context default was used.
    public var reason: String

    public init(createPullRequest: Bool, reason: String) {
        self.createPullRequest = createPullRequest
        self.reason = reason
    }
}

/// Decides `create_pull_request` before submission. The API fixes it when the task is created, and a
/// PR-enabled task opens a draft PR right away, even if the run ends up changing nothing.
public enum CloudPRDecider {
    /// Upper bound on the decision call so a slow endpoint can't hold a launch for long.
    public static let timeout: TimeInterval = 15
    static let maxReasonLength = 240
    static let maxExcerptLength = 2000

    public static let schema = #"""
    {"type":"object","additionalProperties":false,"required":["create_pull_request","reason"],"properties":{"create_pull_request":{"type":"boolean"},"reason":{"type":"string"}}}
    """#

    public static let system = """
    You decide how a task is submitted to GitHub Copilot's cloud coding agent, which works on a GitHub repository.

    - create_pull_request = true: the agent may commit to a new branch. A draft pull request opens as soon as the task starts and stays open even if nothing changes.
    - create_pull_request = false: the agent runs read-only and can only answer in text, which is shown in the user's document.

    Choose true when carrying out the task means changing files in the repository: code, tests, configuration, build scripts, or repository documentation.
    Choose false when the task asks for information, explanation, investigation, review, analysis, or a plan; when it asks for text to put into the user's document rather than into the repository; or when the user says not to change anything or not to open a pull request.
    Judge what the user actually wants done, not individual words. If it is genuinely unclear, use the default given for the invocation context.

    Reply with JSON only: {"create_pull_request": <boolean>, "reason": "<one short sentence>"}.
    """

    public static func request(instruction: String, excerpt: String?, context: CloudInvocationContext,
                               model: String) -> GenerationRequest {
        let fallback = context.prefersPullRequest ? "open a pull request" : "run read-only"
        var prompt = """
        Invocation context: \(context.promptDescription). Default when unclear: \(fallback).

        Instruction:
        <<<
        \(instruction)
        >>>
        """
        if let excerpt = excerpt?.trimmingCharacters(in: .whitespacesAndNewlines), !excerpt.isEmpty {
            prompt += "\n\nDocument excerpt the instruction refers to:\n<<<\n\(excerpt.prefix(maxExcerptLength))\n>>>"
        }
        return GenerationRequest(system: system, prompt: prompt, model: model, outputSchema: schema,
                                 outputSchemaName: "cloud_pr_decision")
    }

    private struct Reply: Decodable {
        let createPullRequest: Bool
        let reason: String?

        enum CodingKeys: String, CodingKey {
            case createPullRequest = "create_pull_request"
            case reason
        }
    }

    /// Accepts the bare JSON object, or one wrapped in prose or a code fence by servers without strict output.
    public static func parse(_ reply: String) throws -> CloudPRDecision {
        guard let start = reply.firstIndex(of: "{"), let end = reply.lastIndex(of: "}"), start < end,
              let decoded = try? JSONDecoder().decode(Reply.self, from: Data(reply[start...end].utf8)) else {
            throw ProviderError.protocolError("Decision model reply has no boolean create_pull_request: \(reply.prefix(200))")
        }
        let reason = decoded.reason?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return CloudPRDecision(createPullRequest: decoded.createPullRequest,
                               reason: reason.isEmpty ? "Decided by the decision model." : String(reason.prefix(maxReasonLength)))
    }

    /// One call to the decision model; throws on transport, HTTP, or reply errors.
    public static func ask(_ provider: ModelProvider, model: String, instruction: String, excerpt: String?,
                           context: CloudInvocationContext) async throws -> CloudPRDecision {
        let reply = try await provider.generate(request(instruction: instruction, excerpt: excerpt, context: context, model: model))
        return try parse(reply)
    }

    /// `Always`/`Never` skip the model. In `Auto`, a missing or failing model falls back to the context
    /// default so a launch never blocks on it; the reason says so.
    public static func decide(instruction: String, excerpt: String?, context: CloudInvocationContext,
                              policy: CloudPRPolicy, provider: ModelProvider?, model: String) async -> CloudPRDecision {
        switch policy {
        case .always: return CloudPRDecision(createPullRequest: true, reason: "Pull requests: Always.")
        case .never: return CloudPRDecision(createPullRequest: false, reason: "Pull requests: Never.")
        case .auto: break
        }
        guard let provider else { return fallback(context, because: "No decision model is configured") }
        do {
            return try await ask(provider, model: model, instruction: instruction, excerpt: excerpt, context: context)
        } catch {
            return fallback(context, because: "Decision model failed (\(error.localizedDescription))")
        }
    }

    static func fallback(_ context: CloudInvocationContext, because cause: String) -> CloudPRDecision {
        let pr = context.prefersPullRequest
        let reason = "\(cause.prefix(maxReasonLength)); \(pr ? "composer tasks default to a pull request" : "thread and paragraph prompts default to read-only")."
        return CloudPRDecision(createPullRequest: pr, reason: reason)
    }
}
