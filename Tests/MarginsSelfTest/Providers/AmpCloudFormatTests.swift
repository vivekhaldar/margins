import Foundation
@testable import MarginsCore

func runAmpCloudFormatTests() {
    let thread = "T-0f1e2d3c-4b5a-6978-8796-a5b4c3d2e1f0"

    test("AmpCloudClient.decodeEvent init, progress and result details") {
        check(AmpCloudClient.decodeEvent(#"{"type":"system","subtype":"init","thread_id":"\#(thread)"}"#) == .initialized(threadID: thread),
              "init falls back to thread_id")
        check(AmpCloudClient.decodeEvent(#"{"type":"system","subtype":"init","session_id":"bad id"}"#) == .ignored,
              "init with an invalid thread id is ignored")
        check(AmpCloudClient.decodeEvent(#"{"type":"system","is_error":true,"result":"Auth expired"}"#)
              == .error(message: "Auth expired", subtype: nil), "is_error system event reads result")
        check(AmpCloudClient.decodeEvent(#"{"type":"system","subtype":"error"}"#) == .error(message: "", subtype: "error"),
              "error subtype without text")

        let long = String(repeating: "a", count: 200)
        let progress = AmpCloudClient.decodeEvent(
            #"{"type":"assistant","message":{"content":[{"type":"text","text":"\n\n  First line  \nsecond"},{"type":"tool_use"},{"type":"tool_use","name":"Bash"},{"type":"text","text":"\#(long)"},{"type":"image"}]}}"#)
        if case .progress(let text) = progress {
            let lines = text.components(separatedBy: "\n")
            check(lines.count == 4, "one progress line per text or tool part")
            check(lines[0] == "First line", "first non-empty line of text, trimmed")
            check(lines[1] == "→ tool" && lines[2] == "→ Bash", "tool uses named, with a fallback")
            check(lines[3].count == 160 && lines[3].hasSuffix("…"), "long text capped at 160 characters")
        } else { check(false, "assistant content yields progress") }
        check(AmpCloudClient.decodeEvent(#"{"type":"assistant","message":{"content":[{"type":"text","text":"   "}]}}"#) == .ignored,
              "blank assistant text is ignored")
        check(AmpCloudClient.decodeEvent(#"{"type":"assistant"}"#) == .ignored, "assistant without content is ignored")
        check(AmpCloudClient.decodeEvent(#"{"type":"result","result":"All done"}"#) == .result("All done"), "result text")
        check(AmpCloudClient.decodeEvent(#"{"type":"result","error":"only error"}"#) == .result("only error"),
              "non-error result falls back to the error field")
        check(AmpCloudClient.decodeEvent("  {\"type\":\"result\"}  ") == .result(""), "whitespace around a line is tolerated")
        check(AmpCloudClient.decodeEvent("[1,2]") == .ignored && AmpCloudClient.decodeEvent("") == .ignored, "non-object lines ignored")
    }

    test("AmpCloudClient.streamOutcome and detachedOutcome") {
        let ok = ProcessResult(status: 0, stdout: "", stderr: "")
        let terminal = AmpTurnOutcome.completed(threadID: thread, result: "r")
        check(AmpCloudClient.streamOutcome(.init(threadID: thread, terminal: terminal), ProcessResult(status: 9, stdout: "", stderr: ""),
                                           secret: nil) == terminal, "a seen result wins regardless of exit code")
        check(AmpCloudClient.streamOutcome(.init(threadID: thread, terminal: nil), ProcessResult(status: 1, stdout: "", stderr: ""), secret: nil)
              == .disconnected(threadID: thread, detail: "Stream closed before Amp reported a result (exit 1)."),
              "a started thread without a result is disconnected")
        let failed = AmpCloudClient.streamOutcome(.init(threadID: nil, terminal: nil),
                                                  ProcessResult(status: 2, stdout: "out", stderr: "  key sk-123 rejected \n"), secret: "sk-123")
        check(failed == .failed(threadID: nil, message: "key [REDACTED] rejected"), "failure prefers trimmed, redacted stderr")
        let stdoutOnly = AmpCloudClient.streamOutcome(.init(threadID: nil, terminal: nil),
                                                      ProcessResult(status: 2, stdout: " from stdout ", stderr: " "), secret: nil)
        check(stdoutOnly == .failed(threadID: nil, message: "from stdout"), "falls back to stdout")
        let silent = AmpCloudClient.streamOutcome(.init(threadID: nil, terminal: nil), ProcessResult(status: 5, stdout: "", stderr: ""), secret: nil)
        check(silent == .failed(threadID: nil, message: "amp exited with status 5."), "falls back to the exit status")
        let huge = AmpCloudClient.streamOutcome(.init(threadID: nil, terminal: nil),
                                                ProcessResult(status: 1, stdout: "", stderr: String(repeating: "e", count: 5000)), secret: nil)
        if case .failed(_, let message) = huge { check(message.count == 2000, "failure output capped at 2000 characters") }
        else { check(false, "huge failure output still fails") }
        check(AmpCloudClient.streamOutcome(.init(threadID: nil, terminal: nil), ok, secret: nil)
              == .disconnected(threadID: nil, detail: "amp exited without starting a thread."), "clean exit without a thread")

        let printed = ProcessResult(status: 0, stdout: "", stderr: "See https://ampcode.com/threads/\(thread) for progress")
        check(AmpCloudClient.detachedOutcome(printed, secret: nil) == .submitted(threadID: thread), "thread URL found on stderr")
        if case .disconnected(.none, let detail) = AmpCloudClient.detachedOutcome(ok, secret: nil) {
            check(detail.contains("no thread URL"), "accepted but no URL")
        } else { check(false, "detached run without URL is disconnected") }
        check(AmpCloudClient.detachedOutcome(ProcessResult(status: 3, stdout: "", stderr: ""), secret: nil)
              == .failed(threadID: nil, message: "amp exited with status 3."), "detached failure")
    }

    test("AmpCloudClient thread ids, project validation and prompt packaging") {
        check(AmpCloudClient.isValidThreadID(thread) && AmpCloudClient.isValidThreadID("T-abc"), "valid ids")
        for bad in ["", "T-", "t-abc", "T-abc/def", "T-abc def", "X-abc", " T-abc"] {
            check(!AmpCloudClient.isValidThreadID(bad), "invalid id \(bad.debugDescription)")
        }
        check(AmpCloudClient.threadURL(for: thread)?.hasSuffix("/" + thread) == true, "thread URL built for valid ids")
        check(AmpCloudClient.threadURL(for: "nope") == nil, "no URL for invalid ids")
        check(AmpCloudClient.threadID(inText: "a https://ampcode.com/threads/T-1 b https://ampcode.com/threads/T-2") == "T-1",
              "first thread URL wins")

        check((try? AmpCloudClient.validateProject("  o.k/re_po-1 \n")) == "o.k/re_po-1", "valid project trimmed")
        for bad in ["owner", "o/r/x", "/r", "o/", "o r/x", "o/r;ls"] {
            check((try? AmpCloudClient.validateProject(bad)) == nil, "invalid project \(bad.debugDescription)")
        }
        check(AmpCloudClient.parseGitHubRemote("GIT@GITHUB.COM:Owner/Repo.git") == "Owner/Repo", "remote prefix is case-insensitive")
        check(AmpCloudClient.parseGitHubRemote("git://github.com/o/r.git//") == "o/r", "git:// with trailing slashes")

        check(AmpCloudClient.packagePrompt(instruction: "  ", excerpt: "  ctx  ").hasPrefix("Document context"),
              "blank instruction keeps only the context section")
        check(AmpCloudClient.packagePrompt(instruction: "Go", excerpt: " \n ") == "Go\n\n" + PromptBuilder.cloudResultNote, "blank excerpt omitted")
        check(AmpCloudClient.packagePrompt(instruction: "", excerpt: nil).isEmpty, "nothing in, nothing out")

        let secret = "tok-9"
        check(AmpStreamEvent.progress("a tok-9").redacted(secret) == .progress("a [REDACTED]"), "progress redacted")
        check(AmpStreamEvent.error(message: "tok-9", subtype: "x tok-9").redacted(secret)
              == .error(message: "[REDACTED]", subtype: "x [REDACTED]"), "error message and subtype redacted")
        check(AmpStreamEvent.initialized(threadID: thread).redacted(secret) == .initialized(threadID: thread), "init untouched")
        check(AmpStreamEvent.result("tok-9").redacted(nil) == .result("tok-9"), "no secret, no change")
    }
}
