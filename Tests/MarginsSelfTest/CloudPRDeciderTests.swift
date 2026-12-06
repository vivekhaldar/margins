import Foundation
@testable import MarginsCore

/// Stands in for the decision model endpoint: returns a canned reply and records each request.
final class MockDecisionProvider: ModelProvider, @unchecked Sendable {
    let kind: ProviderKind = .openAICompatible
    let displayName = "Mock decision model"
    private let reply: Result<String, Error>
    private(set) var requests: [GenerationRequest] = []

    init(_ reply: Result<String, Error>) { self.reply = reply }

    func availableModels() async throws -> [ModelInfo] { [] }

    func generate(_ request: GenerationRequest) async throws -> String {
        requests.append(request)
        return try reply.get()
    }
}

private func decide(_ instruction: String, excerpt: String? = nil, context: CloudInvocationContext = .composer,
                    policy: CloudPRPolicy = .auto, provider: ModelProvider?) async -> CloudPRDecision {
    await CloudPRDecider.decide(instruction: instruction, excerpt: excerpt, context: context, policy: policy,
                                provider: provider, model: "decision-model")
}

func runCloudPRDeciderTests() {
    test("CloudPRDecider request, reply parsing, and settings") {
        check(CloudInvocationContext(inThread: false, onParagraph: false) == .composer, "no thread or paragraph is the composer")
        check(CloudInvocationContext(inThread: true, onParagraph: false) == .inlineThread, "thread context")
        check(CloudInvocationContext(inThread: false, onParagraph: true) == .paragraphPrompt, "paragraph context")
        check(CloudPRPolicy(rawValue: "auto") == .auto && CloudPRPolicy.allCases == [.auto, .always, .never], "policy raw values are stable")

        let request = CloudPRDecider.request(instruction: "Make the sync badge stop flickering", excerpt: "  Sync status  ",
                                             context: .inlineThread, model: "m")
        check(request.model == "m" && request.system == CloudPRDecider.system && request.outputSchema == CloudPRDecider.schema,
              "request targets the configured model with the decision schema")
        check(request.prompt.contains("Make the sync badge stop flickering") && request.prompt.contains("Sync status"),
              "prompt carries the instruction and excerpt")
        check(request.prompt.contains(CloudInvocationContext.inlineThread.promptDescription) && request.prompt.contains("run read-only"),
              "prompt names the invocation context and its default")
        check(CloudPRDecider.request(instruction: "x", excerpt: nil, context: .composer, model: "m").prompt.contains("open a pull request"),
              "composer default is a pull request")
        let long = CloudPRDecider.request(instruction: "x", excerpt: String(repeating: "a", count: 5000), context: .composer, model: "m")
        check(long.prompt.contains("Document excerpt") && long.prompt.count < 3000, "long excerpts are truncated")
        check(!CloudPRDecider.request(instruction: "x", excerpt: " \n ", context: .composer, model: "m").prompt.contains("Document excerpt"),
              "blank excerpts are omitted")
        let body = try OpenAICompatibleProvider.requestBody(request, model: "m")
        let jsonSchema = (body["response_format"] as? [String: Any])?["json_schema"] as? [String: Any]
        let schema = jsonSchema?["schema"] as? [String: Any]
        check(jsonSchema?["name"] as? String == "cloud_pr_decision", "OpenAI request uses cloud_pr_decision schema name")
        check(schema?["required"] as? [String] == ["create_pull_request", "reason"], "OpenAI request uses strict decision schema")

        check(try CloudPRDecider.parse(#"{"create_pull_request": true, "reason": "Fixes code."}"#)
              == CloudPRDecision(createPullRequest: true, reason: "Fixes code."), "bare JSON reply")
        check(try CloudPRDecider.parse("```json\n{\"create_pull_request\": false, \"reason\": \" Explains. \"}\n```")
              == CloudPRDecision(createPullRequest: false, reason: "Explains."), "fenced JSON reply")
        check(try CloudPRDecider.parse(#"Sure: {"create_pull_request": false}"#).reason == "Decided by the decision model.",
              "missing reason gets a default")
        check(try CloudPRDecider.parse(#"{"create_pull_request": true, "reason": "\#(String(repeating: "r", count: 900))"}"#)
              .reason.count == CloudPRDecider.maxReasonLength, "long reasons are truncated")
        for bad in ["", "yes", #"{"reason": "x"}"#, #"{"create_pull_request": "true"}"#, #"{"create_pull_request": 1}"#, "} {"] {
            check((try? CloudPRDecider.parse(bad)) == nil, "rejects reply: \(bad)")
        }

        check(CloudPRDecisionModel().endpoint == nil, "default settings need a model")
        check(CloudPRDecisionModel(model: " m ").endpoint?.absoluteString == CloudPRDecisionModel.defaultBaseURL, "OpenAI base URL by default")
        check(CloudPRDecisionModel(model: " m ").modelID == "m", "model ID is trimmed")
        check(CloudPRDecisionModel(baseURL: "file:///tmp", model: "m").endpoint == nil, "non-HTTP endpoints rejected")
        check(CloudPRDecisionModel(baseURL: " http://localhost:11434/v1 ", model: "m").endpoint?.host == "localhost", "local servers allowed")
        let settings = CloudPRDecisionModel(baseURL: "https://example.com/v1", model: "m")
        check(try JSONDecoder().decode(CloudPRDecisionModel.self, from: JSONEncoder().encode(settings)) == settings, "settings round-trip")

        let disabledOpenAI = ProviderConfig(kind: .openAICompatible, name: "Disabled", enabled: false, baseURL: "https://api.openai.com/v1", model: "gpt-4o")
        let cliProvider = ProviderConfig(kind: .copilot, name: "Copilot", enabled: true, model: "claude-sonnet-5.5")
        let incompleteOpenAI = ProviderConfig(kind: .openAICompatible, name: "No Model", enabled: true, baseURL: "https://api.openai.com/v1", model: "")
        let activeOpenAI = ProviderConfig(kind: .openAICompatible, name: "OpenAI", enabled: true, baseURL: "https://api.openai.com/v1", model: "gpt-4.1-mini")
        let providers = [disabledOpenAI, cliProvider, incompleteOpenAI, activeOpenAI]

        let reused = CloudPRDecisionModel().resolve(fallbackProviders: providers)
        check(reused?.isFallbackProvider == true && reused?.displayName == "OpenAI" && reused?.model == "gpt-4.1-mini" &&
              reused?.keychainAccount == activeOpenAI.id.uuidString,
              "unconfigured decision model reuses first enabled OpenAI-compatible provider")
        let dedicated = settings.resolve(fallbackProviders: providers)
        check(dedicated?.isFallbackProvider == false && dedicated?.model == "m" &&
              dedicated?.keychainAccount == CloudPRDecisionModel.keychainAccount,
              "dedicated decision model takes precedence over fallback provider")
        check(CloudPRDecisionModel().resolve(fallbackProviders: [disabledOpenAI, cliProvider, incompleteOpenAI]) == nil,
              "returns nil when no dedicated model or usable OpenAI-compatible provider exists")
    }

    let semaphore = DispatchSemaphore(value: 0)
    Task {
        let pr = MockDecisionProvider(.success(#"{"create_pull_request": true, "reason": "Needs a code change."}"#))
        let readOnly = MockDecisionProvider(.success(#"{"create_pull_request": false, "reason": "Asks a question."}"#))
        let viaModel = await decide("The status badge flickers", context: .inlineThread, provider: pr)
        check(viaModel == CloudPRDecision(createPullRequest: true, reason: "Needs a code change."), "Auto follows the model over the context default")
        check(pr.requests.count == 1 && pr.requests[0].model == "decision-model", "Auto asks the configured model once")
        let answer = await decide("Fix it?", context: .composer, provider: readOnly)
        check(answer == CloudPRDecision(createPullRequest: false, reason: "Asks a question."), "Auto can choose read-only from the composer")

        let always = await decide("Explain sync", policy: .always, provider: readOnly)
        let never = await decide("Fix the crash", policy: .never, provider: pr)
        check(always.createPullRequest && !never.createPullRequest, "Always and Never override the model")
        check(readOnly.requests.count == 1 && pr.requests.count == 1, "Always and Never skip the model call")

        for context in [CloudInvocationContext.composer, .inlineThread, .paragraphPrompt] {
            let missing = await decide("Anything", context: context, provider: nil)
            check(missing.createPullRequest == context.prefersPullRequest && missing.reason.hasPrefix("No decision model is configured"),
                  "unconfigured model falls back to the \(context) default")
        }
        let failing = MockDecisionProvider(.failure(ProviderError.protocolError("HTTP 401")))
        let failed = await decide("Fix the crash", context: .paragraphPrompt, provider: failing)
        check(!failed.createPullRequest && failed.reason.contains("HTTP 401"), "failed call falls back and reports the error")
        let garbled = await decide("Fix the crash", context: .composer, provider: MockDecisionProvider(.success("PR please")))
        check(garbled.createPullRequest && garbled.reason.hasPrefix("Decision model failed"), "unparseable reply falls back")
        semaphore.signal()
    }
    semaphore.wait()
}
