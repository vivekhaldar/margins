import Foundation
@testable import MarginsCore

actor MockCloudCommandRunner: CloudCommandRunner {
    struct Call: Sendable {
        var executable: URL
        var arguments: [String]
        var stdin: String?
        var cwd: URL?
        var environment: [String: String]? = nil
    }

    private let ghURL: URL?
    private let binaries: [String: URL]
    private var handlers: [@Sendable (Call, (@Sendable (String) -> Void)?) async throws -> ProcessResult]
    private var recordedCalls: [Call] = []

    init(
        ghURL: URL? = URL(fileURLWithPath: "/usr/local/bin/gh"),
        binaries: [String: URL] = [:],
        handlers: [@Sendable (Call, (@Sendable (String) -> Void)?) async throws -> ProcessResult] = []
    ) {
        self.ghURL = ghURL
        self.binaries = binaries
        self.handlers = handlers
    }

    nonisolated func locate(_ name: String) -> URL? {
        name == "gh" ? ghURL : binaries[name]
    }

    func calls() -> [Call] { recordedCalls }

    func run(
        _ executable: URL, arguments: [String], stdin: String?, cwd: URL?,
        environment: [String: String]?, onLine: (@Sendable (String) -> Void)?
    ) async throws -> ProcessResult {
        let call = Call(executable: executable, arguments: arguments, stdin: stdin, cwd: cwd, environment: environment)
        recordedCalls.append(call)
        guard !handlers.isEmpty else {
            throw CopilotCloudError.invalidResponse("Unexpected CLI call: \(arguments.joined(separator: " "))")
        }
        let handler = handlers.removeFirst()
        return try await handler(call, onLine)
    }
}


func runCloudModelTests() {
    test("CloudTaskRef persistence round-trip and legacy document backward compatibility") {
        let checkedAt = Date(timeIntervalSince1970: 1_730_000_000)
        let ref = CloudTaskRef(
            repo: "vivekhaldar/margins",
            baseRef: "main",
            taskID: "task-123",
            htmlURL: "https://github.com/vivekhaldar/margins/tasks/task-123",
            sessionID: "sess-9",
            cloudState: "in_progress",
            pullRequestURL: "https://github.com/vivekhaldar/margins/pull/42",
            lastCheckedAt: checkedAt,
            createPullRequest: true,
            pullRequestReason: "Needs a code change."
        )
        let intent = Intent(step: 1, text: "Audit sync engine", status: .working, provider: "Copilot Cloud", cloudTask: ref)
        let doc = MarginsDocument(html: "<h1>Notes</h1>", intents: [intent], versions: [], nextStep: 2)
        let encoded = try doc.encoded()
        let decoded = try MarginsDocument.decode(encoded)
        check(decoded.intents.count == 1, "round-trip preserves intent count")
        check(decoded.intents[0].cloudTask == ref, "round-trip preserves CloudTaskRef fields")
        let legacyRef = #"{"repo":"o/r","baseRef":"main","taskID":"t","htmlURL":"","cloudState":"completed","createPullRequest":false}"#
        let oldRef = try JSONDecoder().decode(CloudTaskRef.self, from: Data(legacyRef.utf8))
        check(oldRef.pullRequestReason == nil && !oldRef.createPullRequest, "CloudTaskRef without a PR reason still decodes")

        // Legacy document JSON without `cloudTask` must decode cleanly with `cloudTask == nil`.
        let legacyJSON = """
        {
          "format": 2,
          "html": "<h1>Legacy</h1>",
          "intents": [{
            "id": "11111111-1111-1111-1111-111111111111",
            "kind": "instruction",
            "step": 1,
            "text": "Tighten prose",
            "createdAt": "2026-01-01T00:00:00Z",
            "status": "done",
            "summary": "Done",
            "notes": [],
            "refinements": [],
            "provider": "Claude"
          }],
          "versions": [],
          "nextStep": 2
        }
        """
        let legacyDoc = try MarginsDocument.decode(Data(legacyJSON.utf8))
        check(legacyDoc.intents.count == 1 && legacyDoc.intents[0].cloudTask == nil, "legacy intent decodes with cloudTask == nil")
    }

    test("CloudTask payload construction, excerpt packaging, and read-only guardrails") {
        let roReq = CloudTaskRequest(
            repo: "octo/repo",
            baseRef: "main",
            instruction: "Explain the sync conflict logic",
            excerpt: "Selected passage from Margins",
            createPullRequest: false,
            model: "claude-sonnet-4.5",
            customAgent: "reviewer"
        )
        let (roPrompt, roJSON) = try CopilotCloudClient.buildStartPayload(for: roReq)
        let roObj = try JSONSerialization.jsonObject(with: Data(roJSON.utf8)) as? [String: Any]
        check(roObj?["base_ref"] as? String == "main", "base_ref included")
        check(roObj?["create_pull_request"] as? Bool == false, "create_pull_request false")
        check(roObj?["model"] as? String == "claude-sonnet-4.5", "optional model included")
        check(roObj?["custom_agent"] as? String == "reviewer", "optional custom_agent included")
        check(roPrompt.contains("Selected passage from Margins"), "excerpt packaged into prompt")
        check(roPrompt.contains(CopilotCloudClient.readOnlyGuardrail), "read-only guardrail appended when createPullRequest is false")

        let prReq = CloudTaskRequest(
            repo: "octo/repo",
            baseRef: "develop",
            instruction: "Fix typo in README",
            createPullRequest: true
        )
        let (prPrompt, prJSON) = try CopilotCloudClient.buildStartPayload(for: prReq)
        let prObj = try JSONSerialization.jsonObject(with: Data(prJSON.utf8)) as? [String: Any]
        check(prObj?["create_pull_request"] as? Bool == true, "create_pull_request true")
        check(prObj?["model"] == nil && prObj?["custom_agent"] == nil, "omitted optional fields not serialized")
        check(!prPrompt.contains(CopilotCloudClient.readOnlyGuardrail), "read-only guardrail omitted when createPullRequest is true")
    }

    test("CloudTaskState mapping and AgentNotificationCoordinator outcomes") {
        final class CloudMockDelivery: AgentNotificationDelivery {
            var isAvailable = true
            var delivered: [AgentNotificationPayload] = []
            func requestAuthorization() {}
            func deliver(_ payload: AgentNotificationPayload) { delivered.append(payload) }
            func removeDelivered(forDocumentURL url: URL) {}
        }

        let cases: [(String, Intent.Status, Bool, Bool, Bool)] = [
            ("queued", .working, true, false, false),
            ("in_progress", .working, true, false, false),
            ("waiting_for_user", .working, false, true, false),
            ("idle", .working, false, true, false),
            ("completed", .done, false, false, true),
            ("failed", .failed, false, false, true),
            ("cancelled", .failed, false, false, true),
            ("timed_out", .failed, false, false, true),
        ]
        for (raw, expectedStatus, expectedPoll, expectedAttention, expectedTerminal) in cases {
            let state = CloudTaskState(rawState: raw)
            check(state.intentStatus == expectedStatus, "state \(raw) maps to intentStatus \(expectedStatus)")
            check(state.shouldPoll == expectedPoll, "state \(raw) shouldPoll == \(expectedPoll)")
            check(state.needsAttention == expectedAttention, "state \(raw) needsAttention == \(expectedAttention)")
            check(state.isTerminal == expectedTerminal, "state \(raw) isTerminal == \(expectedTerminal)")
        }

        check(CloudTaskState.queued.notificationOutcome(summary: "", detail: "") == nil, "queued emits no notification")
        check(CloudTaskState.inProgress.notificationOutcome(summary: "", detail: "") == nil, "in_progress emits no notification")

        let suite = "margins.cloud.notify.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let delivery = CloudMockDelivery()
        let coordinator = AgentNotificationCoordinator(delivery: delivery, defaults: defaults)
        let docURL = URL(fileURLWithPath: "/tmp/Spec.margins")

        if let attn = CloudTaskState.waitingForUser.notificationOutcome(summary: "", detail: "Confirm schema migration") {
            coordinator.notify(documentURL: docURL, step: 1, outcome: attn, isDocumentFocused: false)
        }
        if let done = CloudTaskState.completed.notificationOutcome(summary: "PR ready", detail: "Opened PR #12") {
            coordinator.notify(documentURL: docURL, step: 2, outcome: done, isDocumentFocused: false)
        }
        if let fail = CloudTaskState.timedOut.notificationOutcome(summary: "", detail: "", error: "Task timed out") {
            coordinator.notify(documentURL: docURL, step: 3, outcome: fail, isDocumentFocused: false)
        }
        check(delivery.delivered.count == 3, "attention, completion, and failure notifications delivered")
        check(delivery.delivered[0].title.contains("Approval needed"), "waiting_for_user uses attention notification")
        check(delivery.delivered[1].body.contains("Opened PR #12"), "completed notification carries detail")
        check(delivery.delivered[2].title.contains("Agent failed"), "timed_out uses failure notification")
    }

    test("CloudTaskFormatter escapes HTML and filters unsafe URLs") {
        let html = CloudTaskFormatter.insertionHTML(
            intentText: "Fallback",
            reply: "Line 1 <script>alert(1)</script>\nLine 2\n\nSecond para",
            log: nil,
            summary: "",
            pullRequestURL: "https://github.com/octo/repo/pull/7",
            htmlURL: "javascript:alert(1)"
        )
        check(html.contains("&lt;script&gt;alert(1)&lt;/script&gt;"), "HTML tags are escaped")
        check(html.contains("<br>"), "single newline converts to <br>")
        check(html.contains("https://github.com/octo/repo/pull/7"), "https PR link preserved")
        check(!html.contains("javascript:"), "unsafe URL scheme rejected")
    }

    test("CloudTaskFormatter.extractSummary keeps the final answer and drops tool steps") {
        let log = """
          I'll start by exploring the repository structure.

        Bash: List files

            $ ls -la
            total 12

        View README.md

            # Project

        Thought

          ## Summary

          The parser lives in Sources/Parser.swift and converts Markdown into
          HTML using a two-pass approach.

          │ File         │ Purpose │
          │──────────────┼─────────│
          │ Parser.swift │ parse   │

          • Handles tables
          • Handles footnotes and a long item that wraps onto the
            next terminal line

        """
        let summary = CloudTaskFormatter.extractSummary(fromLog: log)
        check(summary.hasPrefix("## Summary"), "summary starts at the final answer")
        check(!summary.contains("ls -la") && !summary.contains("README") && !summary.contains("explor"), "tool steps and earlier chatter dropped")
        check(summary.contains("converts Markdown into HTML using"), "terminal hard-wraps are unwrapped")
        check(summary.contains("│ Parser.swift │ parse   │"), "table rows kept intact")
        check(summary.contains("• Handles footnotes and a long item that wraps onto the next terminal line"), "wrapped list item joined")

        let short = CloudTaskFormatter.extractSummary(fromLog: log, maxChars: 140)
        check(!short.contains("│"), "truncation never splits a table")
        check(short.hasSuffix("two-pass approach."), "truncation stops at a paragraph boundary")
        let tiny = CloudTaskFormatter.extractSummary(fromLog: "  " + String(repeating: "word ", count: 50), maxChars: 30)
        check(tiny.count <= 30 && tiny.hasSuffix("…") && !tiny.contains("wor…"), "oversized paragraph cut at a word boundary")

        let withFooter = "  Final answer here.\n\nFor detailed session logs, try:\n\n  gh agent-task view 'abc' --log\n"
        check(CloudTaskFormatter.extractSummary(fromLog: withFooter) == "Final answer here.", "gh footer is ignored")
        check(CloudTaskFormatter.extractSummary(fromLog: "  \n\n") == "", "empty log yields empty summary")

        let nestedBullets = """
              "subject": "tool json"
            }

          Intro paragraph before nested bullets.

          • Top-level item:
              • Nested item that wraps onto the
              next terminal line at indent 6
              • Another nested item with a
                hanging continuation at indent 8

          Closing paragraph.
        """
        let nestedSummary = CloudTaskFormatter.extractSummary(fromLog: nestedBullets)
        check(nestedSummary.hasPrefix("Intro paragraph before nested bullets."), "nested bullet continuations do not truncate earlier prose")
        check(nestedSummary.contains("• Nested item that wraps onto the next terminal line at indent 6"), "wrapped nested bullet joined")
        check(nestedSummary.contains("• Another nested item with a hanging continuation at indent 8"), "hanging nested bullet joined")
        check(nestedSummary.hasSuffix("Closing paragraph."), "closing paragraph preserved after nested bullets")
        check(!nestedSummary.contains("tool json"), "preceding indented JSON still dropped")
    }

    test("CloudLogStreamAccumulator buffers reconnect replay and CloudWatcherPolicy") {
        var fresh = CloudLogStreamAccumulator(existing: nil)
        check(fresh.append("a") == "a" && fresh.append("b") == "a\nb", "first stream publishes immediately")

        var replay = CloudLogStreamAccumulator(existing: "a\nb\nc")
        check(replay.append("a") == nil && replay.append("b") == nil, "replay of already-shown log is buffered")
        check(replay.append("c") == "a\nb\nc", "publishes once replay catches up")
        check(replay.append("d") == "a\nb\nc\nd", "then appends live lines without duplicates")

        check(!CloudWatcherPolicy.shouldStartWatcher(trigger: .focus, watcherRunning: true), "focus leaves a live stream alone")
        check(CloudWatcherPolicy.shouldStartWatcher(trigger: .focus, watcherRunning: false), "focus restarts a missing watcher")
        check(CloudWatcherPolicy.shouldStartWatcher(trigger: .wake, watcherRunning: true), "wake restarts possibly-wedged streams")
        check(!CloudWatcherPolicy.shouldStartWatcher(trigger: .open, watcherRunning: true), "open does not duplicate watchers")
    }

    test("CloudTaskLifecycle folds snapshots into intents and gates notifications") {
        let checked = Date(timeIntervalSince1970: 1_730_000_500)
        let ref = CloudTaskRef(repo: "octo/repo", baseRef: "main", taskID: "t1", htmlURL: "https://github.com/octo/repo/tasks/t1")
        var intent = Intent(step: 3, text: "Audit parser", provider: "Copilot Cloud", cloudTask: ref)
        var plain = Intent(step: 4, text: "Local")
        check(CloudTaskLifecycle.apply(CloudTaskSnapshot(taskID: "x", htmlURL: "", state: "completed"), to: &plain) == nil,
              "non-cloud intents are untouched")
        check(plain.status == .working, "non-cloud status unchanged")

        let running = CloudTaskLifecycle.apply(
            CloudTaskSnapshot(taskID: "t1", htmlURL: "", state: "in_progress", sessionID: "s1"), to: &intent, at: checked)
        check(running == CloudSnapshotTransition(previousState: .queued, newState: .inProgress), "queued → in_progress transition")
        check(running?.continuePolling == true, "in-progress keeps polling")
        check(intent.cloudTask?.sessionID == "s1" && intent.cloudTask?.lastCheckedAt == checked, "session id and check time recorded")
        check(intent.cloudTask?.htmlURL == ref.htmlURL, "empty snapshot URL keeps the known task URL")

        let done = CloudTaskLifecycle.apply(CloudTaskSnapshot(taskID: "t1", htmlURL: "", state: "completed"), to: &intent)
        check(done?.continuePolling == false && intent.status == .done, "completed stops polling and marks done")
        check(intent.cloudTask?.sessionID == "s1", "missing session id in snapshot keeps the previous one")
        CloudTaskLifecycle.applyOutputs(to: &intent, state: .completed, excerpt: "Final answer.", pullRequestURL: "https://github.com/octo/repo/pull/9")
        check(intent.reply == "Final answer." && intent.summary == "Completed with pull request.", "completion records answer and PR summary")
        check(intent.cloudTask?.pullRequestURL == "https://github.com/octo/repo/pull/9", "PR URL stored on the task ref")

        intent.status = .pending
        CloudTaskLifecycle.apply(CloudTaskSnapshot(taskID: "t1", htmlURL: "", state: "completed"), to: &intent)
        check(intent.status == .pending, "inserted (pending review) result is not reset by a later poll")

        var failed = Intent(step: 5, text: "Fail", cloudTask: ref)
        CloudTaskLifecycle.applyOutputs(to: &failed, state: .timedOut, excerpt: "", pullRequestURL: nil)
        check(failed.error == "Cloud task timed out.", "terminal failure without log gets a fallback error")
        failed.error = "Original"
        CloudTaskLifecycle.applyOutputs(to: &failed, state: .failed, excerpt: "log tail", pullRequestURL: nil)
        check(failed.error == "Original", "existing error is preserved")
        var waiting = Intent(step: 6, text: "Ask", cloudTask: ref)
        CloudTaskLifecycle.applyOutputs(to: &waiting, state: .waitingForUser, excerpt: "Which branch?", pullRequestURL: nil)
        check(waiting.reply == "Which branch?" && waiting.error == nil && waiting.summary.isEmpty, "attention state surfaces the question")

        check(CloudTaskLifecycle.shouldNotify(state: .completed, previousState: .inProgress, alreadyNotifiedAttention: false), "completion notifies")
        check(!CloudTaskLifecycle.shouldNotify(state: .completed, previousState: .completed, alreadyNotifiedAttention: false),
              "re-polling a finished task does not re-notify")
        check(CloudTaskLifecycle.shouldNotify(state: .idle, previousState: .idle, alreadyNotifiedAttention: false), "first attention notifies")
        check(!CloudTaskLifecycle.shouldNotify(state: .idle, previousState: .inProgress, alreadyNotifiedAttention: true), "attention notifies once")
        check(intent.cloudActivity == "Copilot Cloud · Completed" && plain.cloudActivity == nil, "cloud activity label for threads")
    }

    test("CloudInsertionPlan targets the right block and builds a tracked edit") {
        let ref = CloudTaskRef(repo: "octo/repo", baseRef: "main", taskID: "t1", htmlURL: "https://github.com/octo/repo/tasks/t1")
        var intent = Intent(step: 7, text: "Summarize", summary: "Cloud task completed.", provider: "Copilot Cloud", cloudTask: ref)
        intent.reply = "Answer <b>here</b>."
        let runID = UUID()
        let plan = CloudInsertionPlan.make(intent: intent, log: nil, focus: ["b2"], blockIDs: ["b1", "b2", "b3"], runID: runID)
        check(plan?.edit.op == .insertAfter && plan?.edit.blockId == "b2", "inserts after the selected block")
        check(plan?.edit.html.contains("Answer &lt;b&gt;here&lt;/b&gt;.") == true, "inserted HTML is escaped")
        check(plan?.run.id == runID && plan?.run.intentId == intent.id && plan?.run.step == 7, "run links the edit to the intent step")
        check(plan?.run.status == "pending" && plan?.run.provider == "Copilot Cloud" && plan?.run.model == "octo/repo", "run attribution")

        check(CloudInsertionPlan.targetBlockID(intent: intent, focus: [], blockIDs: ["b1", "b2"]) == "b2", "no selection → end of document")
        check(CloudInsertionPlan.targetBlockID(intent: intent, focus: ["gone"], blockIDs: ["b1"]) == "b1", "stale selection ignored")
        check(CloudInsertionPlan.targetBlockID(intent: intent, focus: [], blockIDs: []) == "^", "empty document inserts at start")
        var threaded = intent
        threaded.thread = UUID()
        threaded.anchor = "b1"
        threaded.focus = ["b1", "b2"]
        check(CloudInsertionPlan.targetBlockID(intent: threaded, focus: ["b3"], blockIDs: ["b1", "b2", "b3"]) == "b2",
              "thread result lands after the discussed passage, not the current selection")
        threaded.focus = ["deleted"]
        check(CloudInsertionPlan.targetBlockID(intent: threaded, focus: [], blockIDs: ["b0", "b1", "b9"]) == "b1",
              "thread falls back to its anchor block")
        check(CloudInsertionPlan.make(intent: Intent(step: 1, text: "local"), log: nil, focus: [], blockIDs: []) == nil,
              "non-cloud intents have no insertion plan")
        check(CloudInsertionPlan.status(afterChanges: 0) == .done && CloudInsertionPlan.status(afterChanges: 2) == .pending,
              "insertion leaves the intent pending review only when it changed the document")

        var directRef = ref
        directRef.paragraphBlockID = "b2"
        var directIntent = Intent(step: 8, text: "Expand this", status: .done, summary: "Cloud task completed.", provider: "Copilot Cloud", cloudTask: directRef)
        directIntent.reply = "Expanded content."
        let directPlan = CloudInsertionPlan.make(intent: directIntent, log: nil, focus: ["b3"], blockIDs: ["b1", "b2", "b3"])
        check(directPlan?.edit.op == .replace && directPlan?.edit.blockId == "b2",
              "direct paragraph prompt replaces its rough prompt block")
        let fallbackPlan = CloudInsertionPlan.make(intent: directIntent, log: nil, focus: [], blockIDs: ["b1", "b3"])
        check(fallbackPlan?.edit.op == .insertAfter && fallbackPlan?.edit.blockId == "b3",
              "deleted prompt block falls back to insertAfter at document end")

        var doneMain = intent
        doneMain.status = .done
        var doneThread = threaded
        doneThread.status = .done
        check(!CloudInsertionPlan.shouldAutoInsert(intent: doneMain), "main-composer cloud tasks stay manual insert")
        check(CloudInsertionPlan.shouldAutoInsert(intent: doneThread), "selection-thread cloud tasks auto-insert on completion")
        check(CloudInsertionPlan.shouldAutoInsert(intent: directIntent), "direct-prompt cloud tasks auto-insert on completion")
        directIntent.status = .pending
        check(!CloudInsertionPlan.shouldAutoInsert(intent: directIntent), "already-inserted pending tasks do not auto-insert again")
        directIntent.status = .reviewed
        check(!CloudInsertionPlan.shouldAutoInsert(intent: directIntent), "reviewed tasks do not auto-insert again")
    }

}

func runCopilotCloudModelSelectionTests() {
    test("Copilot Cloud model selection: payload, snapshot parsing, ref seeding, and legacy decode") {
        func payload(_ model: String?) throws -> [String: Any]? {
            let request = CloudTaskRequest(repo: "octo/repo", baseRef: "main", instruction: "Explain", model: model)
            let json = try CopilotCloudClient.buildStartPayload(for: request).json
            return try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]
        }
        check(try payload("  gpt-5.4\n")?["model"] as? String == "gpt-5.4", "model is trimmed into the payload")
        check(try payload(nil)?["model"] == nil, "nil model is omitted (GitHub default)")
        check(try payload("")?["model"] == nil, "empty model is omitted (GitHub default)")
        check(try payload(" \n ")?["model"] == nil, "whitespace-only model is omitted (GitHub default)")

        let taskJSON = """
        {"id": "task-1", "state": "in_progress", "model": "top-level",
         "sessions": [
           {"id": "s-old", "created_at": "2026-10-01T10:00:00Z", "model": "sweagent-capi:gpt-5.4"},
           {"id": "s-new", "created_at": "2026-10-01T10:05:00Z", "model": "sweagent-capi:gpt-6-luna"}
         ]}
        """
        let snapshot = try CopilotCloudClient.parseTaskSnapshot(from: Data(taskJSON.utf8))
        check(snapshot.sessionID == "s-new" && snapshot.model == "sweagent-capi:gpt-6-luna", "model comes from the newest session")
        let topLevel = try CopilotCloudClient.parseTaskSnapshot(from: Data(#"{"id":"t","state":"queued","model":"gpt-5.4"}"#.utf8))
        check(topLevel.model == "gpt-5.4", "top-level model is the fallback without sessions")
        let noModel = try CopilotCloudClient.parseTaskSnapshot(from: Data(#"{"id":"t","state":"queued","sessions":[{"id":"s","model":""}]}"#.utf8))
        check(noModel.model == nil, "missing or empty model parses as nil")

        let request = CloudTaskRequest(repo: "octo/repo", baseRef: "main", instruction: "Explain", createPullRequest: true, model: "gpt-5.4")
        let accepted = CloudTaskSnapshot(taskID: "task-1", htmlURL: "https://github.com/t", state: "queued", sessionID: "s1")
        let launchedAt = Date(timeIntervalSince1970: 1_730_000_000)
        let seeded = CloudTaskLifecycle.newRef(for: request, snapshot: accepted, paragraphBlockID: "b1", at: launchedAt)
        check(seeded.model == "gpt-5.4" && seeded.repo == "octo/repo" && seeded.baseRef == "main", "ref is seeded with the requested model")
        check(seeded.taskID == "task-1" && seeded.sessionID == "s1" && seeded.createPullRequest && seeded.paragraphBlockID == "b1",
              "ref carries task identity and launch options")
        check(seeded.lastCheckedAt == launchedAt && seeded.cloudState == "queued", "ref records launch time and state")
        var reported = accepted
        reported.model = "sweagent-capi:gpt-5.4"
        check(CloudTaskLifecycle.newRef(for: request, snapshot: reported, paragraphBlockID: nil).model == "sweagent-capi:gpt-5.4",
              "the model GitHub reports wins over the requested one")
        var defaultRequest = request
        defaultRequest.model = "  "
        check(CloudTaskLifecycle.newRef(for: defaultRequest, snapshot: accepted, paragraphBlockID: nil).model == nil,
              "GitHub default leaves the ref model unset until reported")

        var intent = Intent(step: 1, text: "Explain", status: .working, provider: "Copilot Cloud", cloudTask: seeded)
        var polled = accepted
        polled.state = "in_progress"
        CloudTaskLifecycle.apply(polled, to: &intent)
        check(intent.cloudTask?.model == "gpt-5.4", "polls without a model keep the seeded one")
        polled.model = "sweagent-capi:gpt-6-luna"
        CloudTaskLifecycle.apply(polled, to: &intent)
        check(intent.cloudTask?.model == "sweagent-capi:gpt-6-luna", "polls update the ref with the reported model")

        let encoded = try JSONEncoder().encode(seeded)
        check(try JSONDecoder().decode(CloudTaskRef.self, from: encoded) == seeded, "CloudTaskRef round-trips model")
        let legacy = #"{"repo":"octo/repo","baseRef":"main","taskID":"t","htmlURL":"","cloudState":"completed","createPullRequest":false}"#
        let legacyRef = try JSONDecoder().decode(CloudTaskRef.self, from: Data(legacy.utf8))
        check(legacyRef.model == nil && legacyRef.taskID == "t", "legacy CloudTaskRef without model decodes cleanly")
    }

    test("CopilotCloudModel display names and picker options") {
        check(CopilotCloudModel.displayName(for: "") == CopilotCloudModel.defaultLabel, "empty model shows the GitHub default label")
        check(CopilotCloudModel.displayName(for: "claude-sonnet-5.5") == "Claude Sonnet 5.5", "curated IDs show their names")
        check(CopilotCloudModel.displayName(for: "sweagent-capi:gpt-5.3-codex") == "GPT-5.3-Codex", "sweagent-capi prefix is stripped")
        check(CopilotCloudModel.displayName(for: " my-model ") == "my-model", "custom IDs show as typed")
        check(CopilotCloudModel.curated.allSatisfy { !$0.id.isEmpty && $0.id == $0.id.lowercased() } &&
              Set(CopilotCloudModel.curated.map(\.id)).count == CopilotCloudModel.curated.count,
              "curated IDs are unique, non-empty short IDs")

        let defaults = CopilotCloudModel.options(including: "")
        check(defaults.first?.id == "" && defaults.count == CopilotCloudModel.curated.count + 1, "default options are GitHub default + curated")
        check(CopilotCloudModel.options(including: "gpt-5.3-codex").count == defaults.count, "curated selection adds no custom entry")
        let custom = CopilotCloudModel.options(including: "my-model")
        check(custom.count == defaults.count + 1 && custom[1] == CopilotCloudModel(id: "my-model", name: "my-model"),
              "custom selection is listed after the default")
    }
}
