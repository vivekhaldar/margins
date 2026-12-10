import Foundation
import MarginsCore

public extension AppState {
    // MARK: - Agent Lifecycle

    /// Fetch what agents can't reliably get themselves (YouTube transcripts), shown as steps on the card.
    /// Failures are recorded on the step; the agent still runs and may find another way.
    func fetchSources(for text: String, step: Int) async -> [SourceMaterial] {
        let session = documentSessionID
        var out: [SourceMaterial] = []
        for id in YouTube.videoIDs(in: text) {
            guard documentSessionID == session else { return out }
            let url = "https://www.youtube.com/watch?v=\(id)"
            var s = AgentStep(id: "yt-\(id)", kind: .fetch, title: "Fetching YouTube transcript", detail: url)
            apply(.step(s), step: step)
            do {
                let src = try await YouTube.fetch(id: id)
                out.append(src)
                s.title = "YouTube transcript · \(src.wordCount.formatted()) words"
                s.detail = src.title
                s.status = .done
            } catch {
                s.title = "No YouTube transcript"
                s.detail = error.localizedDescription
                s.status = .failed
            }
            guard documentSessionID == session else { return out }
            apply(.step(s), step: step)
            if Task.isCancelled { break }
        }
        return out
    }

    /// Agent context for one instruction: tool policy, the document's workspace, and callbacks
    /// that stream tool calls onto the instruction card. Nil when tools are off or unsupported.
    func agentContext(step: Int, kind: ProviderKind) -> AgentContext? {
        guard toolPolicy != .off, kind.supportsTools else { return nil }
        updateIntent(step) { if $0.steps == nil { $0.steps = [] } }
        let project = projectURL
        let documentID = documentSessionID
        let runID = activeRunIDs[step]
        return AgentContext(
            policy: toolPolicy,
            workspace: project ?? AgentContext.workspace(for: doc.id),
            project: project != nil,
            onEvent: { [weak self] event in
                DispatchQueue.main.async { MainActor.assumeIsolated {
                    guard let self, self.documentSessionID == documentID, self.activeRunIDs[step] == runID else { return }
                    self.apply(event, step: step)
                } }
            },
            askPermission: { [weak self] request in
                await withCheckedContinuation { cont in
                    DispatchQueue.main.async { MainActor.assumeIsolated {
                        guard let self, self.documentSessionID == documentID, self.activeRunIDs[step] == runID, self.running[step] != nil else { cont.resume(returning: .deny); return }
                        self.permissionAsks[step] = PermissionAsk(request: request, step: step) { d in cont.resume(returning: d) }
                        self.notifyAgentPermissionNeeded(step: step, request: request)
                    } }
                }
            })
    }

    func apply(_ event: AgentEvent, step: Int) {
        switch event {
        case .thought(let chunk):
            // Thoughts stream in chunks; show what the agent has said since its last tool call.
            let prior = thoughtBreak.remove(step) == nil ? (liveThought[step] ?? "") : ""
            let text = prior + chunk
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { liveThought[step] = String(text.suffix(600)) }
        case .step(var s):
            updateIntent(step) { intent in
                var steps = intent.steps ?? []
                if let i = steps.firstIndex(where: { $0.id == s.id }) {
                    // Updates often omit fields the start event had.
                    if s.title.isEmpty { s.title = steps[i].title }
                    if s.detail.isEmpty { s.detail = steps[i].detail }
                    if s.kind == .other { s.kind = steps[i].kind }
                    if steps[i].status == .denied { s.status = .denied }
                    steps[i] = s
                } else if !s.title.isEmpty || !s.detail.isEmpty {
                    steps.append(s)
                    thoughtBreak.insert(step)
                }
                intent.steps = steps
            }
            if let runID = activeRunIDs[step], let index = doc.annotationRuns.firstIndex(where: { $0.id == runID }) {
                if let i = doc.annotationRuns[index].steps.firstIndex(where: { $0.id == s.id }) {
                    doc.annotationRuns[index].steps[i] = s
                } else { doc.annotationRuns[index].steps.append(s) }
            }
        }
    }

    func answerPermission(step: Int, _ decision: PermissionDecision) {
        guard let ask = permissionAsks.removeValue(forKey: step) else { return }
        ask.resume(decision)
    }

    /// Stop the agent working on an instruction.
    func stop(step: Int) {
        answerPermission(step: step, .deny)
        running[step]?.cancel(); stopAmpTurn(step: step)
        guard let runID = activeRunIDs[step], let index = doc.annotationRuns.firstIndex(where: { $0.id == runID }) else { return }
        doc.annotationRuns[index].status = "failed"
        if !doc.annotationRuns[index].notes.contains("Stopped.") { doc.annotationRuns[index].notes.append("Stopped.") }
        doc.annotationRuns[index].steps = doc.annotationRuns[index].steps.map { var step = $0; if step.status == .running { step.status = .failed }; return step }
        let refining = doc.annotationRuns[index].refinement != nil
        updateIntent(step) { intent in
            intent.status = refining ? .pending : .failed
            if !refining { intent.error = "Stopped." }
            intent.steps = intent.steps?.map { var step = $0; if step.status == .running { step.status = .failed }; return step }
        }
        scheduleSave()
    }

    func stopAll() { running.keys.forEach(stop(step:)); cancelCloudPolling(); cancelSemanticZoom() }

    func finish(_ step: Int, documentID: UUID) {
        guard documentSessionID == documentID else { return }
        answerPermission(step: step, .deny)
        running[step] = nil
        liveThought[step] = nil
        thoughtBreak.remove(step)
        let failed = activeRunIDs[step].flatMap { id in doc.annotationRuns.first { $0.id == id }?.status } == "failed" || doc.intents.first(where: { $0.kind == .instruction && $0.step == step })?.status == .failed
        updateIntent(step) { intent in
            // Anything still "running" when the agent finished didn't report completion.
            intent.steps = intent.steps?.map { var s = $0; if s.status == .running { s.status = failed ? .failed : .done }; return s }
        }
        var finishedRun: AnnotationRun?
        if let runID = activeRunIDs.removeValue(forKey: step), let index = doc.annotationRuns.firstIndex(where: { $0.id == runID }) {
            let intent = doc.intents.first { $0.kind == .instruction && $0.step == step }
            if doc.annotationRuns[index].status == "working" { doc.annotationRuns[index].status = intent?.status.rawValue ?? "done" }
            doc.annotationRuns[index].refinements = intent?.refinements ?? []
            if let error = intent?.error, !doc.annotationRuns[index].notes.contains(error) { doc.annotationRuns[index].notes.append(error) }
            doc.annotationRuns[index].steps = doc.annotationRuns[index].steps.map { var s = $0; if s.status == .running { s.status = failed ? .failed : .done }; return s }
            finishedRun = doc.annotationRuns[index]
        }
        notifyAgentRunFinished(step: step, run: finishedRun, failed: failed, cancelled: Task.isCancelled)
        inFlight = max(0, inFlight - 1); scheduleSave()
    }

    func beginRun(step: Int, config: ProviderConfig, refinement: String? = nil) -> UUID {
        prepareAgentNotifications()
        let intent = doc.intents.first { $0.kind == .instruction && $0.step == step }!
        let parent = refinement == nil ? nil : doc.annotationRuns.last(where: { $0.intentId == intent.id && $0.status != "failed" })?.id
        let run = AnnotationRun(intentId: intent.id, step: step, provider: config.name, model: config.model,
                                instruction: intent.text, refinement: refinement, parentRunId: parent,
                                refinements: intent.refinements)
        doc.annotationRuns.append(run)
        activeRunIDs[step] = run.id
        scheduleSave()
        return run.id
    }

    func finishRun(_ id: UUID, summary: String, notes: [String]) {
        guard let index = doc.annotationRuns.firstIndex(where: { $0.id == id }) else { return }
        let intent = doc.intents.first { $0.id == doc.annotationRuns[index].intentId }
        doc.annotationRuns[index].summary = summary
        doc.annotationRuns[index].notes = notes
        doc.annotationRuns[index].status = intent?.status.rawValue ?? "done"
        doc.annotationRuns[index].refinements = intent?.refinements ?? []
        doc.annotationRuns[index].steps = doc.annotationRuns[index].steps.map { var s = $0; if s.status == .running { s.status = .done }; return s }
    }

    /// A trusted internal clipboard may bring its original invocation records with it.
    /// Keep those records so subsequent native pushes and version previews preserve them.
    func mergeAnnotationRuns(_ annotations: DocumentAnnotations) {
        guard case .array(let records) = annotations.fields["runs"] else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let text = try decoder.singleValueContainer().decode(String.self)
            let fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = fractional.date(from: text) ?? ISO8601DateFormatter().date(from: text) { return date }
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "Invalid annotation date"))
        }
        let encoder = JSONEncoder()
        for record in records {
            guard let data = try? encoder.encode(record), let run = try? decoder.decode(AnnotationRun.self, from: data),
                  !doc.annotationRuns.contains(where: { $0.id == run.id }) else { continue }
            doc.annotationRuns.append(run)
        }
    }

    func captureAnnotations(in body: [String: Any]) -> DocumentAnnotations? {
        guard let annotations = EditorBridge.annotations(in: body) else { return nil }
        mergeAnnotationRuns(annotations)
        return annotations.strippingRuns()
    }

    func cancelDocumentRuns() {
        documentSessionID = UUID()
        let interrupted = Set(running.keys)
        stopAll()
        for index in doc.intents.indices where interrupted.contains(doc.intents[index].step) && doc.intents[index].status == .working {
            doc.intents[index].status = .failed
            doc.intents[index].error = "Stopped because the document changed."
        }
        for index in doc.annotationRuns.indices where activeRunIDs.values.contains(doc.annotationRuns[index].id) {
            doc.annotationRuns[index].status = "failed"
            doc.annotationRuns[index].notes.append("Stopped because the document changed.")
        }
        running.removeAll()
        activeRunIDs.removeAll()
        inFlight = 0
        liveThought.removeAll()
        thoughtBreak.removeAll()
    }

    func refine(cid: String, instruction: String) {
        guard let config = lastLocalProvider else { return }
        let documentID = documentSessionID
        Task {
            guard let ctx = await instructionRefineContext(cid: cid) else { return }
            guard documentSessionID == documentID else { return }
            // One agent run per instruction card at a time.
            guard running[ctx.step] == nil else { await editor.refineFailed(cid: cid); return }
            inFlight += 1
            let prior = doc.intents.first { $0.step == ctx.step }
            updateIntent(ctx.step) { $0.refinements.append(.init(text: instruction)); $0.status = .working; $0.error = nil }
            let runID = beginRun(step: ctx.step, config: config, refinement: instruction)
            running[ctx.step] = Task {
                defer {
                    if documentSessionID == documentID {
                        updateIntent(ctx.step) { if $0.status == .working { $0.status = prior?.status ?? .pending } }
                    }
                    finish(ctx.step, documentID: documentID)
                }
                do {
                    let provider = try provider(for: config)
                    let blockSnapshot = try await instructionBlocks()
                    guard documentSessionID == documentID else { return }
                    guard blockSnapshot.blockStates[ctx.blockId] == ctx.blockStates[ctx.blockId] else {
                        throw ProviderError.protocolError("The passage changed before refinement started. Try the refinement again.")
                    }
                    let blocks = forPrompt(blockSnapshot.blocks)
                    let agent = agentContext(step: ctx.step, kind: config.kind)
                    let request = GenerationRequest(
                        system: PromptBuilder.system(tools: agent),
                        prompt: PromptBuilder.refinePrompt(blocks: blocks, blockId: ctx.blockId, original: ctx.original,
                                                           proposed: ctx.proposed, originalInstruction: prior?.text ?? "",
                                                           refinement: instruction),
                        model: config.model.isEmpty ? nil : config.model, agent: agent, reasoningEffort: config.reasoningEffort)
                    let plan = try await executeEditPlan(provider, request: request, agent: agent, step: ctx.step, session: documentID)
                    guard documentSessionID == documentID else { return }
                    guard let edit = plan.edits.first(where: { $0.blockId == ctx.blockId }) ?? plan.edits.first else {
                        throw ProviderError.protocolError("The model returned no refinement.")
                    }
                    let count = doc.intents.first { $0.step == ctx.step }?.refinements.count ?? 1
                    guard let result = try await editor.applyRefinement(cid: cid, html: doc.internalizeImages(edit.html), count: count,
                                                                        runID: runID, expectedRevision: ctx.revision, blockStates: ctx.blockStates,
                                                                        parentRunID: doc.annotationRuns.first(where: { $0.id == runID })?.parentRunId) else {
                        throw ProviderError.protocolError("The proposed change is no longer available. Retry from the current change.")
                    }
                    guard documentSessionID == documentID else { return }
                    updateIntent(ctx.step) { $0.status = .pending }
                    finishRun(runID, summary: plan.summary, notes: plan.notes)
                    doc.snapshot(html: result.html, slug: "refined: \(instruction.lowercased().prefix(40))", author: .agent,
                                 detail: prior.map { "Change from “\($0.text)”" } ?? "", annotations: result.annotations)
                    scheduleSave()
                } catch {
                    guard documentSessionID == documentID else { return }
                    await editor.refineFailed(cid: cid)
                    guard documentSessionID == documentID else { return }
                    let msg = (error is CancellationError || Task.isCancelled) ? "Stopped." : error.localizedDescription
                    updateIntent(ctx.step) { $0.notes.append("Refine failed: \(msg)") }
                    if let index = doc.annotationRuns.firstIndex(where: { $0.id == runID }) {
                        doc.annotationRuns[index].status = "failed"
                        doc.annotationRuns[index].notes.append(msg)
                    }
                }
            }
        }
    }

    func executeEditPlan(
        _ provider: any ModelProvider, request: GenerationRequest,
        agent: AgentContext?, step: Int, session: UUID
    ) async throws -> EditPlan {
        let before = await projectSnapshot(agent)
        let plan: EditPlan
        do { plan = try await provider.editPlan(request) }
        catch { await recordProjectChanges(before, step: step, session: session); throw error }
        await recordProjectChanges(before, step: step, session: session)
        try Task.checkCancellation()
        return plan
    }

    /// Blocks as the model should see them: stored SVG diagrams expanded back to inline `<svg>`.
    func forPrompt(_ blocks: [Block]) -> [Block] {
        blocks.map { Block(id: $0.id, html: doc.expandSVGForPrompt($0.html), pending: $0.pending) }
    }

    func review(step: Int, accept: Bool) { Task { await editor.resolve(accept: accept, step: step) } }
    func reviewAll(accept: Bool) { Task { await editor.resolve(accept: accept, all: true) } }

    func hover(step: Int?) {
        hoveredStep = step
        Task { await editor.highlight(step: step) }
    }

    func reveal(step: Int) { Task { await editor.reveal(step: step) } }

    func updateIntent(_ step: Int, _ body: (inout Intent) -> Void) {
        guard let i = doc.intents.lastIndex(where: { $0.step == step && $0.kind == .instruction }) else { return }
        body(&doc.intents[i])
    }

    func label(_ c: ProviderConfig) -> String {
        c.model.isEmpty ? c.name : "\(c.name) · \(c.model)"
    }

    var isDocumentWindowFocused: Bool {
        PlatformRuntime.services.isDocumentFocused(at: fileURL)
    }

    func prepareAgentNotifications() {
        PlatformRuntime.services.prepareAgentNotifications()
    }

    func notifyAgentRunFinished(step: Int, run: AnnotationRun?, failed: Bool, cancelled: Bool) {
        let intent = doc.intents.first { $0.kind == .instruction && $0.step == step }
        let wasCancelled = cancelled || intent?.error == "Stopped." || (run?.notes.contains("Stopped.") ?? false)
        let outcome: AgentNotificationOutcome
        if failed {
            let errorMessage = intent?.error ?? run?.notes.last ?? "The agent run failed."
            outcome = .failed(error: errorMessage)
        } else {
            let hasEdits = intent?.status == .pending || run?.status == "pending"
            let summary = !(run?.summary.isEmpty ?? true) ? (run?.summary ?? "") : (intent?.summary ?? "")
            let slug = doc.versions.last?.slug ?? ""
            let reply = intent?.reply ?? ""
            outcome = .completed(hasEdits: hasEdits, summary: summary, slug: slug, reply: reply)
        }
        PlatformRuntime.services.notifyAgentOutcome(
            documentURL: fileURL,
            step: step,
            intentID: intent?.id,
            threadID: intent?.thread,
            outcome: outcome,
            wasCancelled: wasCancelled,
            isDocumentFocused: isDocumentWindowFocused
        )
    }

    func notifyAgentPermissionNeeded(step: Int, request: PermissionRequest) {
        let intent = doc.intents.first { $0.kind == .instruction && $0.step == step }
        PlatformRuntime.services.notifyAgentOutcome(
            documentURL: fileURL,
            step: step,
            intentID: intent?.id,
            threadID: intent?.thread,
            outcome: .permissionNeeded(title: request.title, detail: request.detail),
            wasCancelled: false,
            isDocumentFocused: isDocumentWindowFocused
        )
    }
}
