#if os(macOS)
import Foundation

/// Any model configured in the pi coding agent (`pi -p --mode json`), e.g. an OpenAI-compatible
/// LiteLLM proxy declared in `~/.pi/agent/models.json`. pi resolves endpoints and API keys itself.
public final class PiProvider: ModelProvider {
    public let kind: ProviderKind = .pi
    public let displayName: String
    private let executable: URL

    private static let defaultModel = ModelInfo(id: "", name: "Default (from ~/.pi/agent/settings.json)")
    static let readTools = "read,grep,find,ls"
    static let allTools = "read,bash,edit,write,grep,find,ls"

    public init(displayName: String, executable: URL) {
        self.displayName = displayName
        self.executable = executable
    }

    public func availableModels() async throws -> [ModelInfo] {
        let r = try await ProcessRunner.run(executable, arguments: ["--offline", "--list-models"],
                                            cwd: ProcessRunner.scratchDirectory())
        guard r.status == 0 else { throw ProviderError.processFailed("pi", r.status, r.stderr) }
        return [Self.defaultModel] + Self.parseModelList(r.stdout)
    }

    /// Parse the `pi --list-models` table into `provider/model` ids.
    static func parseModelList(_ table: String) -> [ModelInfo] {
        table.split(separator: "\n").dropFirst().compactMap { line in
            let cols = line.split(separator: " ", omittingEmptySubsequences: true)
            guard cols.count >= 2 else { return nil }
            return ModelInfo(id: "\(cols[0])/\(cols[1])", name: "\(cols[1]) (\(cols[0]))")
        }
    }

    public func generate(_ request: GenerationRequest) async throws -> String {
        let tools = request.tools
        let cwd = tools?.workspace ?? ProcessRunner.scratchDirectory()
        var args = ["-p", "--mode", "json", "--no-session", "--system-prompt", request.system]
        args += Self.thinkingArguments(request.reasoningEffort)
        args += Self.policyArguments(tools?.policy ?? .off)
        if let m = request.model, !m.isEmpty { args += ["--model", m] }
        let emit = request.agent?.onEvent
        let names = ClaudeCodeProvider.ToolNames()
        let r = try await ProcessRunner.run(executable, arguments: args, stdin: request.prompt, cwd: cwd,
                                            onLine: emit.map { emit in { line in Self.events(line, names: names).forEach(emit) } })
        if Task.isCancelled { throw CancellationError() }
        return try Self.extract(jsonl: r.stdout, status: r.status, stderr: r.stderr)
    }

    /// pi thinking levels: off, minimal, low, medium, high, xhigh, max.
    static func thinkingArguments(_ effort: ReasoningEffort?) -> [String] {
        guard let effort else { return [] }
        return ["--thinking", effort == .ultra ? "max" : effort.rawValue]
    }

    /// pi has no sandbox and can't ask Margins mid-run, so `.research` enables only read-only
    /// file tools, and both write policies enable the full built-in tool set.
    public static func policyArguments(_ p: AgentToolPolicy) -> [String] {
        switch p {
        case .off: return ["--no-tools"]
        case .research: return ["--tools", readTools, "--no-mcp"]
        case .full, .unrestricted: return ["--tools", allTools]
        }
    }

    /// Progress events from one `pi --mode json` line.
    static func events(_ line: String, names: ClaudeCodeProvider.ToolNames) -> [AgentEvent] {
        guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
              let type = obj["type"] as? String else { return [] }
        switch type {
        case "tool_execution_start":
            guard let id = obj["toolCallId"] as? String, let tool = obj["toolName"] as? String else { return [] }
            let (kind, title) = describe(tool)
            let detail = ToolInput.detail(obj["args"])
            names[id] = (kind, title, detail)
            return [.step(AgentStep(id: id, kind: kind, title: title, detail: detail))]
        case "tool_execution_end":
            guard let id = obj["toolCallId"] as? String, let (kind, title, detail) = names[id] else { return [] }
            let failed = obj["isError"] as? Bool == true
            return [.step(AgentStep(id: id, kind: kind, title: title, detail: detail, status: failed ? .failed : .done))]
        case "message_end":
            return thoughts(obj["message"] as? [String: Any])
        default:
            return []
        }
    }

    private static func thoughts(_ message: [String: Any]?) -> [AgentEvent] {
        guard let message, message["role"] as? String == "assistant",
              let content = message["content"] as? [[String: Any]] else { return [] }
        return content.compactMap { block in
            switch block["type"] as? String {
            case "thinking":
                guard let t = block["thinking"] as? String, !t.isEmpty else { return nil }
                return .thought(t + "\n")
            case "text":
                // Interim narration; the final answer is the edit plan and starts with "{".
                guard let t = block["text"] as? String, !t.trimmingCharacters(in: .whitespaces).hasPrefix("{") else { return nil }
                return .thought(t + "\n")
            default:
                return nil
            }
        }
    }

    static func describe(_ tool: String) -> (ToolKind, String) {
        switch tool {
        case "read": return (.read, "Read file")
        case "grep", "find", "ls": return (.search, "Search files")
        case "bash": return (.execute, "Run command")
        case "edit", "write": return (.edit, "Edit file")
        default: return (.other, tool)
        }
    }

    /// Final assistant text from `pi --mode json` output, or the provider error that ended the run.
    public static func extract(jsonl: String, status: Int32, stderr: String) throws -> String {
        var last: [String: Any]?
        for line in jsonl.split(separator: "\n") {
            guard let obj = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  obj["type"] as? String == "message_end",
                  let message = obj["message"] as? [String: Any],
                  message["role"] as? String == "assistant" else { continue }
            last = message
        }
        guard let last else { throw ProviderError.processFailed("pi", status, stderr.isEmpty ? jsonl : stderr) }
        if last["stopReason"] as? String == "error" || last["stopReason"] as? String == "aborted" {
            throw ProviderError.protocolError("pi: \(last["errorMessage"] as? String ?? "the model request failed").")
        }
        let text = (last["content"] as? [[String: Any]] ?? [])
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
        guard !text.isEmpty else { throw ProviderError.protocolError("pi returned no answer.") }
        return text
    }
}
#endif
