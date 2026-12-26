import Foundation
@testable import MarginsCore

/// Returns scripted model outputs in order and records every request.
final class ScriptedPlanProvider: ModelProvider, @unchecked Sendable {
    let kind: ProviderKind = .openAICompatible
    let displayName = "Scripted"
    private var outputs: [String]
    private(set) var requests: [GenerationRequest] = []

    init(_ outputs: [String]) { self.outputs = outputs }

    func availableModels() async throws -> [ModelInfo] { [] }

    func generate(_ request: GenerationRequest) async throws -> String {
        requests.append(request)
        guard !outputs.isEmpty else { throw ProviderError.protocolError("no scripted output") }
        return outputs.removeFirst()
    }
}

private func planJSON(edits: String = "[]", reply: String) -> String {
    let encoded = String(decoding: try! JSONEncoder().encode(reply), as: UTF8.self)
    return #"{"slug":"s","summary":"Summary.","notes":[],"edits":\#(edits),"reply":\#(encoded)}"#
}

func runDocFirstTests() {
    runCanvasPromptTests()
    runReplyPolicyTests()
    runReplyPolicyEnforceTests()
    runPlacementPolicyTests()
}

private func runCanvasPromptTests() {
    test("every prompt knows the canvas") {
        let ws = URL(fileURLWithPath: "/tmp/margins-canvas-test")
        let systems = [PromptBuilder.system] + AgentToolPolicy.allCases.map {
            PromptBuilder.system(tools: AgentContext(policy: $0, workspace: ws, project: $0 == .full))
        }
        for system in systems {
            check(system.contains(PromptBuilder.canvas) && system.contains(PromptBuilder.appRule), "system prompt carries the canvas and app rule")
            check(system.range(of: "THE CANVAS")!.lowerBound < system.range(of: "Rules:")!.lowerBound, "canvas comes right after the intro")
            check(system.contains("reply: at most two sentences") && system.contains("narrow margin card"), "system prompt caps reply")
        }
        let rule = PromptBuilder.appRule
        check(rule.contains("type: 'ask'") && rule.contains("type: 'submitParagraph', text, blockId") &&
              rule.contains("type: 'refine', cid, instruction"), "app rule documents the whole bridge")
        check(PromptBuilder.canvas.contains("Apps don't have to be requested") && PromptBuilder.canvas.contains("at most one app per turn"),
              "apps are a choice, one per turn")
        check(EditPlanSchema.json.contains("At most two plain-text sentences"), "schema caps reply")

        let blocks = [Block(id: "b1", html: "<p>Latency grows with batch size.</p>")]
        check(PromptBuilder.discussPrompt(blocks: blocks, focus: ["b1"], quote: "Latency", history: [], message: "why?")
            .contains(PromptBuilder.appAnswerHint), "threads may answer with an app")
        check(PromptBuilder.paragraphPrompt(blocks: blocks, blockId: "b1", instruction: "show it").contains(PromptBuilder.appAnswerHint),
              "Command-Enter may answer with an app")
        check(PromptBuilder.refinePrompt(blocks: blocks, blockId: "b1", original: "", proposed: "<figure data-app=\"x\"></figure>",
                                         originalInstruction: "a", refinement: "b").contains(PromptBuilder.appRefineHint),
              "refine keeps the app wrapper")
        check(CopilotCloudClient.packagePrompt(for: CloudTaskRequest(repo: "o/r", baseRef: "main", instruction: "Explain sync",
                                                                     createPullRequest: true)).contains(PromptBuilder.cloudResultNote),
              "Copilot cloud prompt asks for finished sections")
        check(AmpCloudClient.packagePrompt(instruction: "Explain sync", excerpt: nil).hasSuffix(PromptBuilder.cloudResultNote),
              "Amp cloud prompt asks for finished sections")
    }

    test("semantic zoom sees apps as interactive captions") {
        let app = #"<figure data-app="lat" data-bid="b7"><canvas></canvas><script>if (a < b) draw('<p>x</p>')</script>"#
            + #"<figcaption>Latency <em>vs</em> batch size</figcaption></figure>"#
        let html = #"<h1 data-bid="b1">Serving</h1><p data-bid="b2">Batching trades latency for throughput.</p>"# + app
        let live = SemanticZoom.liveHTML(html)
        check(live.contains(#"<figure data-bid="b7"><figcaption>Latency vs batch size (interactive)</figcaption></figure>"#),
              "app becomes its caption, marked interactive, with its block id: \(live)")
        check(!live.contains("draw(") && !live.contains("canvas"), "app source never reaches the summarizer")
        check(SemanticZoom.liveWordCount(in: html) == 6, "app captions don't count as prose")
        let prompt = SemanticZoomPromptBuilder.prompt(html: html, stop: .half)
        check(prompt.contains("(interactive)") && prompt.contains("Never drop one silently"), "summarizer keeps app stand-ins")
        check(SemanticZoom.appStandIns("<figure data-app=\"x\"><p>no caption</p></figure>")
            == "<figure><figcaption>Interactive app (interactive)</figcaption></figure>", "uncaptioned app")
    }
}

private func runReplyPolicyTests() {
    let long = String(repeating: "Batching amortizes per-request overhead across the batch. ", count: 8)
    test("reply policy decides what belongs in the document") {
        check(ReplyPolicy.shouldMove(EditPlan(edits: [], reply: long), message: "why?"), "a long reply moves into the document")
        check(ReplyPolicy.shouldMove(EditPlan(edits: [], reply: "Short.\n\nSecond paragraph."), message: "why?"), "paragraphs move")
        check(ReplyPolicy.shouldMove(EditPlan(edits: [], reply: "Tradeoffs:\n- latency\n- cost"), message: "tradeoffs?"), "lists move")
        check(!ReplyPolicy.shouldMove(EditPlan(edits: [], reply: long), message: "Just tell me, why 64?"), "“just tell me” stays a reply")
        check(!ReplyPolicy.shouldMove(EditPlan(edits: [], reply: long), message: "Don’t change anything — is this right?"),
              "curly-quote no-edit phrase stays a reply")
        check(!ReplyPolicy.shouldMove(EditPlan(edits: [], reply: "Accurate as written."), message: "is this accurate?"),
              "a one-line status stays a reply")
        check(!ReplyPolicy.shouldMove(EditPlan(edits: [EditOp(op: .delete, blockId: "b1")], reply: long), message: "why?"),
              "turns with edits are left alone")
    }

    test("reply policy formatting") {
        check(ReplyPolicy.html(fromReply: "Two **costs**:\n\n- wait `8 ms`\n- tail <p99>\n\n1. one\n2) two\nDone.")
            == "<p>Two <strong>costs</strong>:</p><ul><li>wait <code>8 ms</code></li><li>tail &lt;p99&gt;</li></ul>"
            + "<ol><li>one</li><li>two</li></ol><p>Done.</p>", "reply text becomes paragraphs and lists")
        let clipped = ReplyPolicy.clipped(long)
        check(clipped.count <= ReplyPolicy.historyLimit + 1 && clipped.hasSuffix("…"), "history replies are cut to ~200 chars")
        check(ReplyPolicy.statusLine("First sentence. " + long) == "First sentence.", "long status keeps its first sentence")
        let dp = PromptBuilder.discussPrompt(blocks: [], focus: [], quote: "x",
                                             history: [.init(message: "why?", reply: long, changed: "Added b9")], message: "more")
        check(dp.contains("You: \(clipped)\n") && !dp.contains(long), "thread history replays clipped replies")
        check(dp.contains("(You edited the document: Added b9)"), "thread history keeps the edit summary")
    }
}

private func runReplyPolicyEnforceTests() {
    let long = String(repeating: "Larger batches wait longer to fill, so the tail grows. ", count: 8)
    let request = GenerationRequest(system: "sys", prompt: "PROMPT",
                                    agent: AgentContext(policy: .full, workspace: URL(fileURLWithPath: "/tmp")))
    let semaphore = DispatchSemaphore(value: 0)
    Task {
        do { try await checkEnforce(long: long, request: request) } catch { check(false, "reply policy enforce threw \(error)") }
        semaphore.signal()
    }
    semaphore.wait()
}

private func checkEnforce(long: String, request: GenerationRequest) async throws {
    let edits = #"[{"op":"insertAfter","blockId":"b4","html":"<p>Because the tail grows.</p>"}]"#
    let fixed = ScriptedPlanProvider([planJSON(edits: edits, reply: "Added why. " + long)])
    let retried = try await ReplyPolicy.enforce(EditPlan(edits: [], reply: long), message: "why?", anchor: "b4",
                                                provider: fixed, request: request)
    check(retried.outcome == .retried && retried.plan.edits.count == 1, "retry returns the answer as edits")
    check(retried.plan.reply == "Added why.", "retried reply is cut to a status line")
    let retry = fixed.requests.first
    check(retry?.tools == nil && retry?.system == PromptBuilder.system, "retry runs once with tools off")
    check(retry?.prompt.hasPrefix("PROMPT") == true && retry?.prompt.contains(long) == true, "retry quotes the reply back")

    let stubborn = ScriptedPlanProvider([planJSON(reply: long)])
    let inserted = try await ReplyPolicy.enforce(EditPlan(edits: [], reply: "Why:\n- waits\n- tails"), message: "why?",
                                                 anchor: "b4", provider: stubborn, request: request)
    check(inserted.outcome == .inserted && inserted.plan.edits == [EditOp(op: .insertAfter, blockId: "b4",
                                                                         html: "<p>Why:</p><ul><li>waits</li><li>tails</li></ul>")],
          "a stubborn retry falls back to inserting the reply as a tracked change")
    check(ReplyPolicy.isLong(inserted.plan.reply) == false, "fallback reply is a short status")
    let broken = try await ReplyPolicy.enforce(EditPlan(edits: [], reply: long), message: "why?", anchor: "b2", replace: true,
                                               provider: ScriptedPlanProvider([]), request: request)
    check(broken.outcome == .inserted && broken.plan.edits.first?.op == .replace, "failed retry still lands in the document")

    let untouched = ScriptedPlanProvider([])
    for (message, plan, projectWork) in [("just tell me", EditPlan(edits: [], reply: long), false),
                                         ("why?", EditPlan(edits: [], reply: "Short verdict."), false),
                                         ("implement it", EditPlan(edits: [], reply: long), true)] {
        let kept = try await ReplyPolicy.enforce(plan, message: message, anchor: "b4", projectWork: projectWork,
                                                 provider: untouched, request: request)
        check(kept.outcome == .kept && kept.plan == plan, "kept: \(message)")
    }
    check(untouched.requests.isEmpty, "kept turns make no extra model call")
}

private func runPlacementPolicyTests() {
    test("placement policy consumes the Command-Enter prompt") {
        let answer = EditOp(op: .insertAfter, blockId: "b4", html: "<p>Answer.</p>")
        let moved = PlacementPolicy.ensurePromptConsumed(EditPlan(edits: [answer]), promptID: "b9")
        check(moved.edits == [answer, EditOp(op: .delete, blockId: "b9")], "insert elsewhere gains a prompt delete")
        let replaced = EditPlan(edits: [EditOp(op: .replace, blockId: "b9", html: "<p>Answer.</p>")])
        check(PlacementPolicy.ensurePromptConsumed(replaced, promptID: "b9") == replaced, "in-place replace is untouched")
        let deleted = EditPlan(edits: [answer, EditOp(op: .delete, blockId: "b9")])
        check(PlacementPolicy.ensurePromptConsumed(deleted, promptID: "b9") == deleted, "existing delete is untouched")
        let deleteFirst = EditPlan(edits: [EditOp(op: .delete, blockId: "b9"), answer])
        check(PlacementPolicy.ensurePromptConsumed(deleteFirst, promptID: "b9").edits.first == answer,
              "prompt delete moves after the placement edit")
        check(PlacementPolicy.ensurePromptConsumed(EditPlan(edits: []), promptID: "b9").edits.isEmpty, "empty plan stays empty")
        check(PlacementPolicy.isStandalone("<p>do it</p>") && PlacementPolicy.isStandalone("<h2>x</h2>"), "paragraphs are standalone")
        check(!PlacementPolicy.isStandalone("<ul><li>do it</li></ul>") && !PlacementPolicy.isStandalone("<pre>x</pre>"),
              "containers are not deleted")
    }
}
