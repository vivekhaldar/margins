import Foundation
import MarginsCore
@testable import MarginsShared

@MainActor
func runAppStateAgentTests() {
    test("AppState.apply streams thoughts and merges tool steps") {
        let f = AppStateFixture()
        defer { f.tearDown() }
        let s = f.state
        s.doc.intents = [instruction(step: 1), instruction(step: 2)]
        s.apply(.thought("Reading "), step: 1)
        s.apply(.thought("the file."), step: 1)
        check(s.liveThought[1] == "Reading the file.", "thought chunks accumulate")
        s.apply(.thought("   \n"), step: 2)
        check(s.liveThought[2] == nil, "whitespace-only thoughts are not shown")
        s.apply(.thought(String(repeating: "x", count: 700)), step: 2)
        check(s.liveThought[2]?.count == 600, "live thought keeps the last 600 characters")

        s.apply(.step(AgentStep(id: "t1", kind: .execute, title: "Run command", detail: "swift build")), step: 1)
        check(s.doc.intents[0].steps?.count == 1 && s.thoughtBreak.contains(1), "a new step is recorded and breaks the thought")
        s.apply(.thought("Build passed."), step: 1)
        check(s.liveThought[1] == "Build passed.", "the next thought starts fresh after a tool call")
        s.apply(.step(AgentStep(id: "t1", kind: .other, title: "", detail: "", status: .done)), step: 1)
        let merged = s.doc.intents[0].steps?.first
        check(merged?.title == "Run command" && merged?.detail == "swift build" && merged?.kind == .execute && merged?.status == .done,
              "updates keep fields the start event had")
        s.apply(.step(AgentStep(id: "empty", kind: .other, title: "", detail: "")), step: 1)
        check(s.doc.intents[0].steps?.count == 1, "a new step with no title or detail is dropped")
        s.doc.intents[0].steps?[0].status = .denied
        s.apply(.step(AgentStep(id: "t1", kind: .execute, title: "Run command", status: .failed)), step: 1)
        check(s.doc.intents[0].steps?.first?.status == .denied, "a denied step stays denied")
        s.apply(.step(AgentStep(id: "t9", kind: .read, title: "Read file")), step: 7)
        check(s.doc.intents.allSatisfy { ($0.steps ?? []).allSatisfy { $0.id != "t9" } }, "events for unknown steps are ignored")
    }

    test("AppState run records: begin, step mirroring, finish and stop") {
        let f = AppStateFixture()
        defer { f.tearDown() }
        let s = f.state
        s.doc.intents = [instruction(step: 3, text: "Add examples")]
        let config = ProviderConfig(kind: .codex, name: "Codex", model: "m1")
        let runID = s.beginRun(step: 3, config: config)
        check(f.services.preparedNotifications == 1, "starting a run prepares notifications")
        check(s.activeRunIDs[3] == runID && s.doc.annotationRuns.count == 1, "run recorded and active")
        let run = s.doc.annotationRuns[0]
        check(run.provider == "Codex" && run.model == "m1" && run.instruction == "Add examples" && run.status == "working"
              && run.parentRunId == nil, "run attribution")

        s.apply(.step(AgentStep(id: "s1", kind: .fetch, title: "Fetch web page", detail: "https://example.com")), step: 3)
        s.apply(.step(AgentStep(id: "s1", kind: .fetch, title: "Fetch web page", detail: "https://example.com", status: .done)), step: 3)
        s.apply(.step(AgentStep(id: "s2", kind: .execute, title: "Run command")), step: 3)
        check(s.doc.annotationRuns[0].steps.map(\.id) == ["s1", "s2"] && s.doc.annotationRuns[0].steps[0].status == .done,
              "steps mirrored into the active run")

        let refinement = s.beginRun(step: 3, config: config, refinement: "shorter")
        check(s.doc.annotationRuns.last?.parentRunId == runID && s.doc.annotationRuns.last?.refinement == "shorter",
              "a refinement links to the latest run for the intent")
        check(s.activeRunIDs[3] == refinement, "the refinement becomes the active run")

        s.doc.intents[0].status = .pending
        s.finishRun(runID, summary: "Added two examples", notes: ["note"])
        let finished = s.doc.annotationRuns[0]
        check(finished.summary == "Added two examples" && finished.notes == ["note"] && finished.status == "pending",
              "finish copies the summary and intent status")
        check(finished.steps.allSatisfy { $0.status != .running }, "finished runs have no running steps")
        s.finishRun(UUID(), summary: "x", notes: [])
        check(s.doc.annotationRuns[0].summary == "Added two examples", "finishing an unknown run is a no-op")

        s.doc.intents = [instruction(step: 4)]
        let stopped = s.beginRun(step: 4, config: config)
        s.apply(.step(AgentStep(id: "live", kind: .execute, title: "Run command")), step: 4)
        var decision: PermissionDecision?
        s.permissionAsks[4] = PermissionAsk(request: PermissionRequest(id: "p", kind: .execute, title: "Run", detail: "rm"), step: 4) {
            decision = $0
        }
        s.stop(step: 4)
        check(decision == .deny && s.permissionAsks[4] == nil, "stopping denies a pending permission ask")
        let stoppedRun = s.doc.annotationRuns.first { $0.id == stopped }
        check(stoppedRun?.status == "failed" && stoppedRun?.notes == ["Stopped."] && stoppedRun?.steps.first?.status == .failed,
              "stopped run marked failed with running steps failed")
        check(s.doc.intents[0].status == .failed && s.doc.intents[0].error == "Stopped."
              && s.doc.intents[0].steps?.first?.status == .failed, "stopped intent marked failed")
        s.stop(step: 4)
        check(s.doc.annotationRuns.first { $0.id == stopped }?.notes == ["Stopped."], "stopping twice doesn't duplicate the note")

        s.doc.intents = [instruction(step: 5, status: .pending)]
        _ = s.beginRun(step: 5, config: config, refinement: "again")
        s.stop(step: 5)
        check(s.doc.intents[0].status == .pending && s.doc.intents[0].error == nil, "stopping a refinement keeps the pending change")
    }

    test("AppState permission answers resume the waiting agent once") {
        let f = AppStateFixture()
        defer { f.tearDown() }
        let s = f.state
        var answers: [PermissionDecision] = []
        s.permissionAsks[2] = PermissionAsk(request: PermissionRequest(id: "p", kind: .fetch, title: "Fetch", detail: "url"), step: 2) {
            answers.append($0)
        }
        s.answerPermission(step: 2, .allowOnce)
        s.answerPermission(step: 2, .deny)
        check(answers == [.allowOnce], "only the first answer is delivered")
        s.answerPermission(step: 9, .allowAlways)
        check(answers.count == 1, "answers for unknown steps are ignored")
    }

    test("AppState agent notifications describe the outcome") {
        let f = AppStateFixture()
        defer { f.tearDown() }
        let s = f.state
        var intent = instruction(step: 1)
        intent.thread = UUID()
        intent.status = .pending
        intent.summary = "Intent summary"
        s.doc.intents = [intent]
        s.doc.versions = [Version(number: 1, html: "", slug: "tighten intro", author: .agent, detail: "", createdAt: Date())]
        f.services.focused = true
        s.notifyAgentRunFinished(step: 1, run: nil, failed: false, cancelled: false)
        let first = f.services.notifications.last
        check(first?.intentID == intent.id && first?.threadID == intent.thread && first?.isDocumentFocused == true
              && first?.documentURL == s.fileURL && first?.wasCancelled == false, "identity and focus passed through")
        check(first?.outcome == .completed(hasEdits: true, summary: "Intent summary", slug: "tighten intro", reply: ""),
              "pending intent reports edits with its summary and the latest version slug")

        var run = AnnotationRun(intentId: intent.id, step: 1, provider: "p", model: "m", instruction: "i", summary: "Run summary",
                                status: "done")
        s.doc.intents[0].status = .done
        s.doc.intents[0].reply = "Looks right."
        s.notifyAgentRunFinished(step: 1, run: run, failed: false, cancelled: false)
        check(f.services.notifications.last?.outcome == .completed(hasEdits: false, summary: "Run summary", slug: "tighten intro",
                                                                   reply: "Looks right."), "run summary preferred, reply included")

        run.notes = ["Network down"]
        s.notifyAgentRunFinished(step: 1, run: run, failed: true, cancelled: false)
        check(f.services.notifications.last?.outcome == .failed(error: "Network down"), "failure falls back to the last run note")
        s.doc.intents[0].error = "Stopped."
        s.notifyAgentRunFinished(step: 1, run: run, failed: true, cancelled: false)
        check(f.services.notifications.last?.wasCancelled == true && f.services.notifications.last?.outcome == .failed(error: "Stopped."),
              "a stopped intent counts as cancelled")
        s.notifyAgentRunFinished(step: 8, run: nil, failed: true, cancelled: true)
        check(f.services.notifications.last?.outcome == .failed(error: "The agent run failed.")
              && f.services.notifications.last?.intentID == nil, "unknown step still notifies with a generic failure")

        s.notifyAgentPermissionNeeded(step: 1, request: PermissionRequest(id: "x", kind: .execute, title: "Run command", detail: "make"))
        check(f.services.notifications.last?.outcome == .permissionNeeded(title: "Run command", detail: "make"), "permission request")
    }

    test("AppState keeps clipboard annotation runs and strips them from annotations") {
        let f = AppStateFixture()
        defer { f.tearDown() }
        let s = f.state
        let existing = AnnotationRun(intentId: UUID(), step: 1, provider: "p", model: "m", instruction: "old")
        s.doc.annotationRuns = [existing]
        let newID = UUID(), intentID = UUID()
        let body: [String: Any] = ["annotations": [
            "revision": 4,
            "runs": [
                ["id": newID.uuidString, "intentId": intentID.uuidString, "step": 2, "provider": "Codex", "model": "m",
                 "createdAt": "2026-03-01T10:00:00.123Z", "instruction": "Paste me", "status": "done"],
                ["id": existing.id.uuidString, "intentId": existing.intentId.uuidString, "createdAt": "2026-03-01T10:00:00Z",
                 "instruction": "duplicate"],
                ["id": "not-a-uuid"],
            ],
        ]]
        let stripped = s.captureAnnotations(in: body)
        check(stripped?.fields["runs"] == nil && stripped?.revision == 4, "runs removed, other fields kept")
        check(s.doc.annotationRuns.count == 2, "only the new valid run is added")
        let added = s.doc.annotationRuns.last
        check(added?.id == newID && added?.instruction == "Paste me" && added?.provider == "Codex", "added run decoded")
        check(s.doc.annotationRuns.first?.instruction == "old", "an existing run is not replaced")
        check(s.captureAnnotations(in: ["annotations": "nope"]) == nil, "non-object annotations are ignored")
        check(s.captureAnnotations(in: [:]) == nil, "missing annotations are ignored")
        check(EditorBridge.annotations(in: ["annotations": ["a": 1]])?.fields["a"] == .number(1), "bridge decodes annotation JSON")
    }
}
