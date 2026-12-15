import Foundation
@testable import MarginsCore

private func cloudIntent(state: String = "queued", status: Intent.Status = .working, paragraph: String? = nil,
                         backend: CloudBackend? = nil) -> Intent {
    let ref = CloudTaskRef(repo: "octo/repo", baseRef: "main", taskID: "t-1", htmlURL: "https://github.com/t/1",
                           sessionID: "s-0", cloudState: state, paragraphBlockID: paragraph, backend: backend, model: "m-0")
    return Intent(step: 2, text: "Audit the parser", status: status, provider: "Copilot Cloud", cloudTask: ref)
}

func runCopilotCloudLifecycleTests() {
    test("CloudTaskLifecycle.apply folds snapshots without clobbering known fields") {
        var plain = Intent(step: 1, text: "local")
        check(CloudTaskLifecycle.apply(CloudTaskSnapshot(taskID: "x", htmlURL: "", state: "completed"), to: &plain) == nil,
              "non-cloud intents are ignored")
        check(plain.status == .working, "non-cloud intent untouched")

        var intent = cloudIntent()
        let at = Date(timeIntervalSince1970: 42)
        let snap = CloudTaskSnapshot(taskID: "t-1", htmlURL: "", state: "in_progress")
        let transition = CloudTaskLifecycle.apply(snap, to: &intent, at: at)
        check(transition == CloudSnapshotTransition(previousState: .queued, newState: .inProgress), "transition reported")
        check(transition?.continuePolling == true, "in-progress keeps polling")
        check(intent.cloudTask?.htmlURL == "https://github.com/t/1", "empty htmlURL does not erase the known link")
        check(intent.cloudTask?.sessionID == "s-0" && intent.cloudTask?.model == "m-0", "nil session/model keep prior values")
        check(intent.cloudTask?.lastCheckedAt == at, "check time recorded")

        let done = CloudTaskSnapshot(taskID: "t-1", htmlURL: "https://github.com/t/1b", state: "completed", sessionID: "s-1", model: "m-1")
        let final = CloudTaskLifecycle.apply(done, to: &intent)
        check(final?.continuePolling == false && intent.status == .done, "completion stops polling and marks done")
        check(intent.cloudTask?.htmlURL.hasSuffix("1b") == true && intent.cloudTask?.sessionID == "s-1"
              && intent.cloudTask?.model == "m-1", "new values replace old ones")

        for review in [Intent.Status.pending, .reviewed] {
            var reviewed = cloudIntent(state: "completed", status: review)
            CloudTaskLifecycle.apply(CloudTaskSnapshot(taskID: "t-1", htmlURL: "", state: "failed"), to: &reviewed)
            check(reviewed.status == review && reviewed.cloudTask?.cloudState == "failed", "\(review) status survives a later snapshot")
        }
    }

    test("CloudTaskLifecycle.newRef records the request and prefers GitHub's model") {
        let at = Date(timeIntervalSince1970: 7)
        let request = CloudTaskRequest(repo: "o/r", baseRef: "dev", instruction: "x", createPullRequest: true, model: "  asked  ")
        let snap = CloudTaskSnapshot(taskID: "t", htmlURL: "u", state: "queued", sessionID: "s")
        let ref = CloudTaskLifecycle.newRef(for: request, snapshot: snap, paragraphBlockID: "b4", pullRequestReason: "policy", at: at)
        check(ref.repo == "o/r" && ref.baseRef == "dev" && ref.taskID == "t" && ref.htmlURL == "u" && ref.sessionID == "s",
              "identity fields copied")
        check(ref.createPullRequest && ref.pullRequestReason == "policy" && ref.paragraphBlockID == "b4" && ref.lastCheckedAt == at,
              "launch options copied")
        check(ref.model == "asked", "requested model is trimmed when GitHub reports none")
        var reported = snap
        reported.model = "github-model"
        check(CloudTaskLifecycle.newRef(for: request, snapshot: reported, paragraphBlockID: nil).model == "github-model",
              "reported model wins")
        let blank = CloudTaskRequest(repo: "o/r", baseRef: "dev", instruction: "x", model: "   ")
        check(CloudTaskLifecycle.newRef(for: blank, snapshot: snap, paragraphBlockID: nil).model == nil, "blank request model is nil")
    }

    test("CloudTaskLifecycle.applyOutputs per state") {
        var done = cloudIntent()
        CloudTaskLifecycle.applyOutputs(to: &done, state: .completed, excerpt: "Answer", pullRequestURL: "https://pr")
        check(done.reply == "Answer" && done.summary == "Completed with pull request." && done.cloudTask?.pullRequestURL == "https://pr",
              "completion with PR")
        var noPR = cloudIntent()
        noPR.summary = "Existing"
        CloudTaskLifecycle.applyOutputs(to: &noPR, state: .completed, excerpt: "", pullRequestURL: nil)
        check(noPR.summary == "Existing" && noPR.reply == nil, "existing summary kept and empty excerpt ignored")
        var bare = cloudIntent()
        CloudTaskLifecycle.applyOutputs(to: &bare, state: .completed, excerpt: "", pullRequestURL: nil)
        check(bare.summary == "Cloud task completed.", "completion without PR")

        var waiting = cloudIntent()
        CloudTaskLifecycle.applyOutputs(to: &waiting, state: .waitingForUser, excerpt: "Need input", pullRequestURL: nil)
        check(waiting.reply == "Need input" && waiting.error == nil && waiting.summary.isEmpty, "attention records the question only")

        var failed = cloudIntent()
        CloudTaskLifecycle.applyOutputs(to: &failed, state: .timedOut, excerpt: "", pullRequestURL: nil)
        check(failed.error == "Cloud task timed out.", "terminal failure gets a generated error")
        var detailed = cloudIntent()
        CloudTaskLifecycle.applyOutputs(to: &detailed, state: .failed, excerpt: "Build broke", pullRequestURL: nil)
        check(detailed.error == "Build broke", "terminal failure uses the excerpt")
        var prior = cloudIntent()
        prior.error = "Original"
        CloudTaskLifecycle.applyOutputs(to: &prior, state: .cancelled, excerpt: "Later", pullRequestURL: nil)
        check(prior.error == "Original", "an existing error is never overwritten")
        var running = cloudIntent()
        CloudTaskLifecycle.applyOutputs(to: &running, state: .inProgress, excerpt: "partial", pullRequestURL: nil)
        check(running.reply == nil && running.error == nil, "non-terminal states record nothing")
    }

    test("CloudTaskLifecycle.shouldNotify") {
        check(CloudTaskLifecycle.shouldNotify(state: .idle, previousState: .idle, alreadyNotifiedAttention: false),
              "attention notifies the first time even without a change")
        check(!CloudTaskLifecycle.shouldNotify(state: .waitingForUser, previousState: .inProgress, alreadyNotifiedAttention: true),
              "attention notifies once per intent")
        check(CloudTaskLifecycle.shouldNotify(state: .completed, previousState: .inProgress, alreadyNotifiedAttention: true),
              "other states notify on change")
        check(!CloudTaskLifecycle.shouldNotify(state: .completed, previousState: .completed, alreadyNotifiedAttention: false),
              "repeated terminal state is silent")
    }

    test("CloudInsertionPlan targeting, auto-insert and status") {
        let blocks = ["b1", "b2", "b3", "b4"]
        var threaded = cloudIntent()
        threaded.thread = UUID()
        threaded.focus = ["b2", "gone"]
        threaded.anchor = "b3"
        check(CloudInsertionPlan.targetBlockID(intent: threaded, focus: ["b4"], blockIDs: blocks) == "b3",
              "thread results land after the last live thread block")
        threaded.focus = ["gone"]
        threaded.anchor = "also-gone"
        check(CloudInsertionPlan.targetBlockID(intent: threaded, focus: ["b1", "b2", "x"], blockIDs: blocks) == "b2",
              "a vanished thread passage falls back to the last live selected block")
        let plain = cloudIntent()
        check(CloudInsertionPlan.targetBlockID(intent: plain, focus: ["x"], blockIDs: blocks) == "b4", "otherwise the document end")
        check(CloudInsertionPlan.targetBlockID(intent: plain, focus: [], blockIDs: []) == "^", "empty document inserts at the start")

        let paragraph = cloudIntent(paragraph: "b2")
        check(CloudInsertionPlan.targetEdit(intent: paragraph, html: "<p>x</p>", focus: [], blockIDs: blocks)
              == EditOp(op: .replace, blockId: "b2", html: "<p>x</p>"), "a live paragraph prompt is replaced")
        let stale = cloudIntent(paragraph: "b9")
        check(CloudInsertionPlan.targetEdit(intent: stale, html: "h", focus: [], blockIDs: blocks)
              == EditOp(op: .insertAfter, blockId: "b4", html: "h"), "a removed paragraph prompt inserts instead")

        check(CloudInsertionPlan.shouldAutoInsert(intent: paragraph), "paragraph prompts auto-insert")
        check(CloudInsertionPlan.shouldAutoInsert(intent: threaded), "thread prompts auto-insert")
        check(!CloudInsertionPlan.shouldAutoInsert(intent: plain), "pane instructions wait for the author")
        check(!CloudInsertionPlan.shouldAutoInsert(intent: cloudIntent(status: .pending, paragraph: "b2")), "already inserted (pending)")
        check(!CloudInsertionPlan.shouldAutoInsert(intent: cloudIntent(status: .reviewed, paragraph: "b2")), "already reviewed")
        check(!CloudInsertionPlan.shouldAutoInsert(intent: Intent(step: 1, text: "local")), "local intents never auto-insert")
        check(CloudInsertionPlan.status(afterChanges: 0) == .done && CloudInsertionPlan.status(afterChanges: 3) == .pending,
              "status after insertion")

        let runID = UUID(), created = Date(timeIntervalSince1970: 99)
        var amp = cloudIntent(backend: .amp)
        amp.summary = "Summary"
        let plan = CloudInsertionPlan.make(intent: amp, log: nil, focus: [], blockIDs: blocks, runID: runID, createdAt: created)
        check(plan?.run.id == runID && plan?.run.createdAt == created && plan?.run.status == "pending", "run identity and status")
        check(plan?.run.provider == "Amp Cloud" && plan?.run.model == "octo/repo" && plan?.run.step == 2, "run attribution")
        check(plan?.edit.op == .insertAfter && plan?.edit.blockId == "b4", "edit placement")
        check(CloudInsertionPlan.make(intent: Intent(step: 1, text: "x"), log: nil, focus: [], blockIDs: blocks) == nil,
              "no plan for local intents")
        check(cloudIntent(state: "waiting_for_user").cloudActivity == "Copilot Cloud · Needs attention", "cloud activity line")
        check(Intent(step: 1, text: "x").cloudActivity == nil, "no activity for local intents")
    }

    test("CloudLogStreamAccumulator, CloudWatcherPolicy and summary cut-offs") {
        var fresh = CloudLogStreamAccumulator(existing: nil)
        check(fresh.append("one") == "one" && fresh.append("two") == "one\ntwo", "fresh stream publishes every line")
        var replay = CloudLogStreamAccumulator(existing: "line a\nline b")
        check(replay.append("line a") == nil, "replay buffered until it catches up")
        check(replay.append("line b") == "line a\nline b", "publishes once caught up")
        check(replay.append("") == "line a\nline b\n", "keeps publishing afterwards, including blank lines")
        var empty = CloudLogStreamAccumulator(existing: "")
        check(empty.append("x") == "x", "empty existing log publishes immediately")

        check(CloudWatcherPolicy.shouldStartWatcher(trigger: .focus, watcherRunning: false), "focus starts a missing watcher")
        check(!CloudWatcherPolicy.shouldStartWatcher(trigger: .open, watcherRunning: true), "open leaves a live watcher")
        check(CloudWatcherPolicy.shouldStartWatcher(trigger: .wake, watcherRunning: true), "wake always restarts")
        let queued = CloudTaskRef(repo: "o/r", baseRef: "main", taskID: "t", htmlURL: "", cloudState: "queued")
        var ampQueued = queued
        ampQueued.backend = .amp
        var finished = queued
        finished.cloudState = "completed"
        check(CloudWatcherPolicy.shouldWatch(queued) && !CloudWatcherPolicy.shouldWatch(ampQueued) && !CloudWatcherPolicy.shouldWatch(finished),
              "only active Copilot tasks are watched")

        let log = "  Done. Here is the table:\n\n  │ a │ b │\n  │ 1 │ 2 │\n"
        let tableOnly = CloudLogSummarizer.summary(fromLog: "  │ col one │ col two │\n  │ 1       │ 2       │\n", maxChars: 22)
        check(tableOnly == "│ col one │ col two │", "an oversized lone table keeps only whole rows that fit, without an ellipsis")
        check(CloudLogSummarizer.summary(fromLog: log, maxChars: 2000).contains("│ 1 │ 2 │"), "tables stay in the summary")
        let ansi = "\u{1B}[1mBold answer.\u{1B}[0m"
        check(CloudLogSummarizer.summary(fromLog: ansi, maxChars: 200) == "Bold answer.", "ANSI escapes are stripped")
        let afterTool = "  Old prose.\n\nEdit: Sources/a.swift\n\n  New prose."
        check(CloudLogSummarizer.summary(fromLog: afterTool, maxChars: 200) == "New prose.", "only prose after the last tool step")
        let shell = "  Answer.\n\n  $ swift build\n"
        check(CloudLogSummarizer.summary(fromLog: shell, maxChars: 200) == "Answer.", "a trailing command block is skipped")
        let json = "{\"a\":1}"
        check(CloudLogSummarizer.summary(fromLog: json, maxChars: 200).isEmpty, "JSON alone is not an answer")
        let unbroken = String(repeating: "x", count: 50)
        check(CloudLogSummarizer.summary(fromLog: unbroken, maxChars: 10) == String(repeating: "x", count: 9) + "…",
              "a single unbroken word is hard-cut with an ellipsis")
    }
}
