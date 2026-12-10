import Foundation
@testable import MarginsCore

func runPiProviderTests() {
    test("pi policy, thinking and model list") {
        check(PiProvider.policyArguments(.off) == ["--no-tools"], "off disables all tools")
        let research = PiProvider.policyArguments(.research)
        check(research.contains("read,grep,find,ls") && !research.joined().contains("bash"), "research is read-only")
        check(PiProvider.policyArguments(.full).contains("read,bash,edit,write,grep,find,ls"), "full adds write tools")
        check(PiProvider.thinkingArguments(nil).isEmpty, "default inherits pi settings")
        check(PiProvider.thinkingArguments(.xhigh) == ["--thinking", "xhigh"], "xhigh passes through")
        check(PiProvider.thinkingArguments(.ultra) == ["--thinking", "max"], "ultra maps to max")
        let table = "provider  model         context\nlitellm   gemini-4-neon 200K\n"
        check(PiProvider.parseModelList(table) == [ModelInfo(id: "litellm/gemini-4-neon", name: "gemini-4-neon (litellm)")],
              "list-models rows become provider/id")
    }

    test("pi json events and result") {
        let names = ClaudeCodeProvider.ToolNames()
        let start = #"{"type":"tool_execution_start","toolCallId":"t1","toolName":"bash","args":{"command":"echo hi"}}"#
        guard case .step(let s)? = PiProvider.events(start, names: names).first else { check(false, "no start step"); return }
        check(s.kind == .execute && s.detail == "echo hi" && s.status == .running, "tool start")
        let end = #"{"type":"tool_execution_end","toolCallId":"t1","toolName":"bash","isError":true}"#
        guard case .step(let e)? = PiProvider.events(end, names: names).first else { check(false, "no end step"); return }
        check(e.status == .failed && e.detail == "echo hi", "tool end keeps detail")

        let ok = """
        {"type":"message_end","message":{"role":"user","content":[{"type":"text","text":"hi"}]}}
        {"type":"message_end","message":{"role":"assistant","content":[{"type":"thinking","thinking":""},{"type":"text","text":"{\\"edits\\":[]}"}],"stopReason":"stop"}}
        """
        check(try PiProvider.extract(jsonl: ok, status: 0, stderr: "") == #"{"edits":[]}"#, "last assistant text")
        let failed = #"{"type":"message_end","message":{"role":"assistant","content":[],"stopReason":"error","errorMessage":"400: bad model"}}"#
        do {
            _ = try PiProvider.extract(jsonl: failed, status: 0, stderr: "")
            check(false, "error stop reason throws")
        } catch {
            check(error.localizedDescription.contains("400: bad model"), "error message surfaced")
        }
        check((try? PiProvider.extract(jsonl: "", status: 1, stderr: "Error: Model not found")) == nil, "no output throws")
    }
}
