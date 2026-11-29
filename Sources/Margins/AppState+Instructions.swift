import Foundation
import MarginsCore

extension AppState {
    // MARK: - instructions

    var busy: Bool { inFlight > 0 }

    func submit(_ raw: String, paragraphBlockID: String? = nil) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let config = activeProvider else { lastError = "Choose a model provider."; return }
        previewing = nil
        let step = doc.nextStep
        doc.nextStep += 1
        doc.intents.append(Intent(step: step, text: text, provider: label(config)))
        let documentID = documentSessionID
        let runID = beginRun(step: step, config: config)
        inFlight += 1
        running[step] = Task {
            defer { finish(step, documentID: documentID) }
            if let paragraphBlockID { await editor.setParagraphWorking(step: step, blockID: paragraphBlockID) }
            do {
                try Task.checkCancellation()
                let provider = try provider(for: config)
                let sources = await fetchSources(for: text, step: step)
                try Task.checkCancellation()
                guard documentSessionID == documentID else { return }
                let snapshot = try await editor.blocks()
                guard documentSessionID == documentID else { return }
                if let paragraphBlockID, !snapshot.blocks.contains(where: { $0.id == paragraphBlockID }) {
                    throw ProviderError.protocolError("The prompt paragraph is no longer in the document. Try again from its current location.")
                }
                let agent = agentContext(step: step, kind: config.kind)
                let prompt: String
                if let paragraphBlockID {
                    prompt = PromptBuilder.paragraphPrompt(blocks: forPrompt(snapshot.blocks), blockId: paragraphBlockID,
                                                           instruction: text, sources: sources)
                } else {
                    prompt = PromptBuilder.editPrompt(blocks: forPrompt(snapshot.blocks), instruction: text,
                                                      focus: snapshot.focus, sources: sources)
                }
                let request = GenerationRequest(
                    system: PromptBuilder.system(tools: agent),
                    prompt: prompt,
                    model: config.model.isEmpty ? nil : config.model, agent: agent, reasoningEffort: config.reasoningEffort)
                let before = await projectSnapshot(agent)
                let plan: EditPlan
                do { plan = try await provider.editPlan(request) } catch { await recordProjectChanges(before, step: step, session: documentID); throw error }
                await recordProjectChanges(before, step: step, session: documentID)
                try Task.checkCancellation()
                guard documentSessionID == documentID else { return }
                if paragraphBlockID != nil && plan.edits.isEmpty {
                    throw ProviderError.protocolError("The agent returned no document update. Retry the paragraph prompt.")
                }
                let edits = plan.edits.map { e -> EditOp in var e = e; e.html = doc.internalizeImages(e.html); return e }
                let result = try await editor.apply(step: step, edits: edits, direct: false,
                                                    runID: runID, expectedRevision: snapshot.revision, blockStates: snapshot.blockStates)
                guard documentSessionID == documentID else { return }
                updateIntent(step) {
                    $0.summary = plan.summary
                    let reply = plan.reply.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !reply.isEmpty { $0.reply = reply }
                    $0.notes = plan.notes
                    if !result.missing.isEmpty {
                        $0.notes.append("Ignored edits to unknown blocks: \(result.missing.joined(separator: ", "))")
                    }
                    $0.status = result.changes == 0 ? .done : .pending
                    if plan.edits.isEmpty && $0.notes.isEmpty && ($0.reply ?? "").isEmpty && ($0.files ?? []).isEmpty {
                        $0.notes = ["No changes were needed."]
                    }
                }
                let slug = plan.slug.isEmpty ? String(text.prefix(48)) : plan.slug
                finishRun(runID, summary: plan.summary, notes: plan.notes)
                doc.snapshot(html: result.html, slug: slug, author: .agent, detail: text, annotations: result.annotations)
                scheduleSave()
            } catch is CancellationError {
                guard documentSessionID == documentID else { return }
                updateIntent(step) { $0.status = .failed; $0.error = "Stopped." }
                scheduleSave()
            } catch {
                guard documentSessionID == documentID else { return }
                updateIntent(step) { $0.status = .failed; $0.error = Task.isCancelled ? "Stopped." : error.localizedDescription }
                scheduleSave()
            }
            if paragraphBlockID != nil { await editor.setParagraphWorking(step: step, blockID: nil) }
        }
    }

    // MARK: - inline discussion

    /// One message in an inline thread about a selected passage. The agent may answer, edit the
    /// selection (as tracked changes for this message's step), or both.
    func discuss(thread: UUID, quote rawQuote: String, focus rawFocus: [String], anchor rawAnchor: String, message raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let config = activeProvider else { lastError = "Choose a model provider."; return }
        previewing = nil
        let prior = doc.intents.filter { $0.kind == .instruction && $0.thread == thread }
        let quote = prior.first?.quote ?? rawQuote
        let focus = prior.first?.focus ?? rawFocus
        let anchor = prior.first?.anchor ?? rawAnchor
        let history = prior.map { p in
            PromptBuilder.ThreadTurn(message: p.text,
                                     reply: p.reply ?? p.error.map { "(no answer: \($0))" } ?? "",
                                     changed: p.status == .pending || p.status == .reviewed ? p.summary : "")
        }
        let step = doc.nextStep
        doc.nextStep += 1
        var intent = Intent(step: step, text: text, provider: label(config))
        intent.thread = thread
        intent.quote = quote
        intent.focus = focus
        intent.anchor = anchor
        doc.intents.append(intent)
        let documentID = documentSessionID
        let runID = beginRun(step: step, config: config)
        inFlight += 1
        running[step] = Task {
            defer { finish(step, documentID: documentID) }
            do {
                let provider = try provider(for: config)
                let sources = await fetchSources(for: text, step: step)
                try Task.checkCancellation()
                guard documentSessionID == documentID else { return }
                let snapshot = try await editor.blocks()
                guard documentSessionID == documentID else { return }
                let live = focus.filter { id in snapshot.blocks.contains { $0.id == id } }
                let agent = agentContext(step: step, kind: config.kind)
                let request = GenerationRequest(
                    system: PromptBuilder.system(tools: agent),
                    prompt: PromptBuilder.discussPrompt(blocks: forPrompt(snapshot.blocks), focus: live.isEmpty ? focus : live,
                                                        quote: quote, history: history, message: text, sources: sources),
                    model: config.model.isEmpty ? nil : config.model, agent: agent, reasoningEffort: config.reasoningEffort)
                let before = await projectSnapshot(agent)
                let plan: EditPlan
                do { plan = try await provider.editPlan(request) } catch { await recordProjectChanges(before, step: step, session: documentID); throw error }
                await recordProjectChanges(before, step: step, session: documentID)
                try Task.checkCancellation()
                guard documentSessionID == documentID else { return }
                var result: EditorBridge.ApplyResult?
                if !plan.edits.isEmpty {
                    let edits = plan.edits.map { e -> EditOp in var e = e; e.html = doc.internalizeImages(e.html); return e }
                    result = try await editor.apply(step: step, edits: edits, direct: false,
                                                    runID: runID, expectedRevision: snapshot.revision, blockStates: snapshot.blockStates)
                    guard documentSessionID == documentID else { return }
                }
                let changed = (result?.changes ?? 0) > 0
                updateIntent(step) {
                    $0.reply = plan.reply.trimmingCharacters(in: .whitespacesAndNewlines)
                    $0.summary = changed ? plan.summary : ""
                    $0.notes = plan.notes
                    if let missing = result?.missing, !missing.isEmpty {
                        $0.notes.append("Ignored edits to unknown blocks: \(missing.joined(separator: ", "))")
                    }
                    if ($0.reply ?? "").isEmpty && !changed {
                        $0.reply = plan.summary.isEmpty ? "No changes needed." : plan.summary
                    }
                    $0.status = changed ? .pending : .done
                }
                finishRun(runID, summary: plan.summary, notes: plan.notes)
                if let result, changed {
                    let slug = plan.slug.isEmpty ? String(text.prefix(48)) : plan.slug
                    doc.snapshot(html: result.html, slug: slug, author: .agent, detail: "On “\(quote.prefix(60))”: \(text)", annotations: result.annotations)
                }
                scheduleSave()
            } catch is CancellationError {
                guard documentSessionID == documentID else { return }
                updateIntent(step) { $0.status = .failed; $0.error = "Stopped." }
                scheduleSave()
            } catch {
                guard documentSessionID == documentID else { return }
                updateIntent(step) { $0.status = .failed; $0.error = Task.isCancelled ? "Stopped." : error.localizedDescription }
                scheduleSave()
            }
        }
    }

    func refine(cid: String, instruction: String) {
        guard let config = activeProvider else { return }
        let documentID = documentSessionID
        Task {
            guard let ctx = await editor.refineContext(cid: cid) else { return }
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
                    let blockSnapshot = try await editor.blocks()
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
                    let before = await projectSnapshot(agent)
                    let plan: EditPlan
                    do { plan = try await provider.editPlan(request) }
                    catch { await recordProjectChanges(before, step: ctx.step, session: documentID); throw error }
                    await recordProjectChanges(before, step: ctx.step, session: documentID)
                    try Task.checkCancellation()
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
}
