#if os(macOS)
import Foundation
@testable import MarginsCore

private func onlyStep(_ events: [AgentEvent]) -> AgentStep? {
    guard events.count == 1, case .step(let step) = events[0] else { return nil }
    return step
}

private func onlyThought(_ events: [AgentEvent]) -> String? {
    guard events.count == 1, case .thought(let text) = events[0] else { return nil }
    return text
}

func runCLIProvidersTests() {
    test("CodexExecProvider.unwrapShell strips login-shell wrappers and matching quotes") {
        check(CodexExecProvider.unwrapShell("/bin/zsh -lc 'echo hi'") == "echo hi", "zsh single quotes")
        check(CodexExecProvider.unwrapShell("/bin/bash -lc \"ls -la\"") == "ls -la", "bash double quotes")
        check(CodexExecProvider.unwrapShell("bash -lc make") == "make", "unquoted command")
        check(CodexExecProvider.unwrapShell("zsh -lc 'it\"s'") == "it\"s", "inner quote kept")
        check(CodexExecProvider.unwrapShell("zsh -lc 'mismatch\"") == "'mismatch\"", "mismatched quotes are left alone")
        check(CodexExecProvider.unwrapShell("zsh -lc '") == "'", "single quote character is not unwrapped")
        check(CodexExecProvider.unwrapShell("git status") == "git status", "plain commands unchanged")
        check(CodexExecProvider.unwrapShell("/usr/bin/zsh -lc 'x'") == "/usr/bin/zsh -lc 'x'", "unknown shell path unchanged")
    }

    test("CodexExecProvider.events covers file, MCP, reasoning and ignored items") {
        let file = #"{"type":"item.completed","item":{"id":"f1","type":"file_change","status":"completed","changes":[{"path":"/w/a/notes.md"},{"path":"b.swift"}]}}"#
        let step = onlyStep(CodexExecProvider.events(file))
        check(step?.kind == .edit && step?.title == "Edit files" && step?.detail == "notes.md, b.swift" && step?.status == .done,
              "file_change lists base names")
        let declined = #"{"type":"item.completed","item":{"id":"f2","type":"file_change","status":"declined"}}"#
        check(onlyStep(CodexExecProvider.events(declined))?.status == .failed, "declined change is failed")
        let mcp = #"{"type":"item.updated","item":{"id":"m1","type":"mcp_tool_call","server":"docs","tool":"search"}}"#
        let mcpStep = onlyStep(CodexExecProvider.events(mcp))
        check(mcpStep?.title == "docs.search" && mcpStep?.status == .running && mcpStep?.kind == .other, "MCP call named server.tool")
        let bareMCP = #"{"type":"item.started","item":{"id":"m2","type":"mcp_tool_call"}}"#
        check(onlyStep(CodexExecProvider.events(bareMCP))?.title == "Tool", "nameless MCP call titled Tool")
        let okCommand = #"{"type":"item.completed","item":{"id":"c1","type":"command_execution","command":"bash -lc 'true'","exit_code":0}}"#
        check(onlyStep(CodexExecProvider.events(okCommand))?.status == .done, "exit 0 is done")

        let reasoning = #"{"type":"item.completed","item":{"id":"r1","type":"reasoning","text":"Plan first"}}"#
        check(onlyThought(CodexExecProvider.events(reasoning)) == "Plan first\n", "completed reasoning is a thought")
        let earlyReasoning = #"{"type":"item.started","item":{"id":"r2","type":"reasoning","text":"partial"}}"#
        check(CodexExecProvider.events(earlyReasoning).isEmpty, "unfinished reasoning is ignored")
        let narration = #"{"type":"item.completed","item":{"id":"a1","type":"agent_message","text":"Looking at the file."}}"#
        check(onlyThought(CodexExecProvider.events(narration)) == "Looking at the file.\n", "interim narration is a thought")

        for ignored in ["not json", #"{"type":"turn.completed"}"#, #"{"type":"item.completed","item":{"type":"reasoning"}}"#,
                        #"{"type":"item.completed","item":{"id":"x","type":"todo_list"}}"#] {
            check(CodexExecProvider.events(ignored).isEmpty, "ignored line: \(ignored)")
        }
    }

    test("CodexExecProvider JSONL extraction and errors") {
        let jsonl = [
            #"{"type":"item.completed","item":{"type":"agent_message","text":"first"}}"#,
            "garbage",
            #"{"type":"item.started","item":{"type":"agent_message","text":"not done"}}"#,
            #"{"type":"item.completed","item":{"type":"agent_message","text":"last"}}"#,
        ].joined(separator: "\n")
        check(CodexExecProvider.lastAgentMessage(jsonl: jsonl) == "last", "last completed agent message wins")
        check(CodexExecProvider.lastAgentMessage(jsonl: "") == nil, "no message in empty output")
        let nested = #"{"type":"turn.failed","error":{"message":"quota exceeded"}}"#
        check(CodexExecProvider.firstError(jsonl: "noise\n" + nested) == "quota exceeded", "nested turn.failed message")
        check(CodexExecProvider.firstError(jsonl: #"{"type":"error"}"#) == nil, "error without message is skipped")
        check(CodexExecProvider.firstError(jsonl: #"{"type":"item.completed","message":"x"}"#) == nil, "non-error types ignored")
        check(CodexExecProvider.policyArguments(.off) == ["-s", "read-only", "-c", "web_search=\"disabled\""], "off disables search")
        check(CodexExecProvider.policyArguments(.full).contains("sandbox_workspace_write.network_access=true"), "full allows network")
    }

    test("CodexExecProvider.parseModelsCache filters, sorts and de-duplicates") {
        let json = #"""
        {"models":[
          {"slug":"b","display_name":"  ","visibility":"list","priority":2},
          {"slug":"hidden","display_name":"Hidden","visibility":"hide","priority":0},
          {"slug":"a","display_name":" Model A ","visibility":"list","priority":1},
          {"slug":"","display_name":"Empty","visibility":"list","priority":0},
          {"slug":"c","visibility":"list"},
          {"slug":"a","display_name":"Dup","visibility":"list","priority":5},
          {"slug":"d","visibility":"list"}
        ]}
        """#
        let models = CodexExecProvider.parseModelsCache(Data(json.utf8))
        check(models.map(\.id) == ["a", "b", "c", "d"], "listed models sorted by priority, then file order")
        check(models.first?.name == "Model A", "display name trimmed")
        check(models[1].name == "b", "blank display name falls back to slug")
        check(CodexExecProvider.parseModelsCache(Data("{}".utf8)).isEmpty, "missing models key yields nothing")
        check(CodexExecProvider.parseModelsCache(Data("nope".utf8)).isEmpty, "invalid JSON yields nothing")
    }

    test("ClaudeCodeProvider.describe, events and extract edge cases") {
        let expected: [(String, ToolKind, String)] = [
            ("WebFetch", .fetch, "Fetch web page"), ("WebSearch", .search, "Search the web"), ("Read", .read, "Read file"),
            ("Grep", .search, "Search files"), ("Glob", .search, "Search files"), ("Bash", .execute, "Run command"),
            ("Write", .edit, "Edit file"), ("Edit", .edit, "Edit file"), ("MultiEdit", .edit, "Edit file"),
            ("TodoWrite", .other, "TodoWrite"),
        ]
        for (tool, kind, title) in expected {
            let described = ClaudeCodeProvider.describe(tool)
            check(described.0 == kind && described.1 == title, "describe \(tool)")
        }

        let names = ClaudeCodeProvider.ToolNames()
        let thinking = #"{"type":"assistant","message":{"content":[{"type":"thinking","thinking":"hmm"},{"type":"text","text":"Reading now"},{"type":"text","text":"{\"edits\":[]}"}]}}"#
        let events = ClaudeCodeProvider.events(thinking, names: names)
        let thoughts = events.compactMap { event -> String? in if case .thought(let t) = event { return t } else { return nil } }
        check(thoughts == ["hmm\n", "Reading now\n"], "thinking and prose text become thoughts, JSON answer does not")
        let userText = #"{"type":"user","message":{"content":[{"type":"text","text":"tool output"}]}}"#
        check(ClaudeCodeProvider.events(userText, names: names).isEmpty, "user-role text is not narration")
        let orphan = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"unknown"}]}}"#
        check(ClaudeCodeProvider.events(orphan, names: names).isEmpty, "result for an unknown tool id is dropped")
        let bash = #"{"type":"assistant","message":{"content":[{"type":"tool_use","id":"t9","name":"Bash","input":{"command":"swift build"}}]}}"#
        check(onlyStep(ClaudeCodeProvider.events(bash, names: names))?.detail == "swift build", "tool input detail")
        let ok = #"{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"t9"}]}}"#
        let done = onlyStep(ClaudeCodeProvider.events(ok, names: names))
        check(done?.status == .done && done?.kind == .execute && done?.detail == "swift build", "result reuses the remembered tool")
        check(ClaudeCodeProvider.events("{}", names: names).isEmpty && ClaudeCodeProvider.events("x", names: names).isEmpty,
              "lines without content are ignored")

        func extractError(_ stdout: String, stderr: String = "") -> ProviderError? {
            do { _ = try ClaudeCodeProvider.extract(stdout: stdout, status: 3, stderr: stderr); return nil } catch {
                return error as? ProviderError
            }
        }
        if case .processFailed(_, let status, let output)? = extractError("not json", stderr: "login required") {
            check(status == 3 && output == "login required", "non-JSON output reports the process failure and stderr")
        } else { check(false, "non-JSON output throws processFailed") }
        if case .processFailed(_, _, let output)? = extractError("plain") { check(output == "plain", "stdout used when stderr empty") }
        else { check(false, "non-JSON without stderr throws processFailed") }
        if case .protocolError(let message)? = extractError(#"{"type":"result"}"#) {
            check(message.contains("no result"), "missing result is a protocol error")
        } else { check(false, "missing result throws protocolError") }
        let nonObject = #"{"type":"result","structured_output":"text","result":"fallback"}"#
        check(try ClaudeCodeProvider.extract(stdout: nonObject, status: 0, stderr: "") == "fallback",
              "non-object structured_output falls back to result")
        check(ClaudeCodeProvider.policyArguments(.off) == ["--tools", ""], "off disables every tool")
        let full = ClaudeCodeProvider.policyArguments(.full)
        check(full.contains("dontAsk") && full.joined(separator: " ").contains("Bash,Write,Edit"), "full pre-approves writes")
        check(ClaudeCodeProvider.schemaArguments(nil).isEmpty, "no schema, no flag")
    }
}
#endif
