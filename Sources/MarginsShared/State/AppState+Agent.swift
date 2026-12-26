import Foundation
import MarginsCore

public extension AppState {
    // MARK: - Instructions

    var busy: Bool { inFlight > 0 }

    func submit(_ raw: String, paragraphBlockID: String? = nil, quote: String? = nil) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let config = activeProvider else { lastError = "Choose a model provider."; return }
        prepareForDocumentInstruction()
        let step = doc.nextStep
        doc.nextStep += 1
        doc.intents.append(makeInstructionIntent(step: step, text: text, provider: label(config), paragraphBlockID: paragraphBlockID, quote: quote))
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
                let snapshot = try await instructionBlocks()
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
                var plan = try await executeEditPlan(provider, request: request, agent: agent, step: step, session: documentID)
                plan = try await keepAnswerInDocument(plan, message: text, anchor: paragraphBlockID ?? snapshot.focus.last ?? snapshot.blocks.last?.id ?? "^",
                                                      replace: paragraphBlockID != nil, step: step, provider: provider, request: request)
                if let paragraphBlockID { plan = consumeParagraphPrompt(plan, promptID: paragraphBlockID, blocks: snapshot.blocks) }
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

    // MARK: - Inline Discussion

    /// One message in an inline thread about a selected passage. The agent may answer, edit the
    /// selection (as tracked changes for this message's step), or both.
    func discuss(thread: UUID, quote rawQuote: String, focus rawFocus: [String], anchor rawAnchor: String, message raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard let config = activeProvider else { lastError = "Choose a model provider."; return }
        prepareForDocumentInstruction()
        let prior = doc.intents.filter { $0.kind == .instruction && ($0.thread ?? $0.id) == thread }
        let quote = prior.first?.quote ?? rawQuote
        let focus = prior.first?.focus ?? rawFocus
        let anchor = prior.first?.anchor ?? rawAnchor
        let history = prior.map(threadTurn)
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
                let snapshot = try await instructionBlocks()
                guard documentSessionID == documentID else { return }
                let live = focus.filter { id in snapshot.blocks.contains { $0.id == id } }
                let agent = agentContext(step: step, kind: config.kind)
                let request = GenerationRequest(
                    system: PromptBuilder.system(tools: agent),
                    prompt: PromptBuilder.discussPrompt(blocks: forPrompt(snapshot.blocks), focus: live.isEmpty ? focus : live,
                                                        quote: quote, history: history, message: text, sources: sources),
                    model: config.model.isEmpty ? nil : config.model, agent: agent, reasoningEffort: config.reasoningEffort)
                var plan = try await executeEditPlan(provider, request: request, agent: agent, step: step, session: documentID)
                plan = try await keepAnswerInDocument(plan, message: text, anchor: (live.isEmpty ? focus : live).last ?? snapshot.blocks.last?.id ?? "^",
                                                      step: step, provider: provider, request: request)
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

    /// An earlier thread message as the model sees it in the thread's history.
    private func threadTurn(_ p: Intent) -> PromptBuilder.ThreadTurn {
        PromptBuilder.ThreadTurn(message: p.text, reply: p.reply ?? p.error.map { "(no answer: \($0))" } ?? "",
                                 changed: p.status == .pending || p.status == .reviewed ? p.summary : "")
    }

    func makeInstructionIntent(
        step: Int, text: String, provider: String,
        thread: CloudThreadAnchor? = nil, paragraphBlockID: String? = nil, quote: String? = nil,
        cloudTask: CloudTaskRef? = nil
    ) -> Intent {
        var intent = Intent(step: step, text: text, status: .working, provider: provider, cloudTask: cloudTask)
        if let thread {
            intent.thread = thread.id
            intent.quote = thread.quote
            intent.focus = thread.focus
            intent.anchor = thread.anchor
        } else if let paragraphBlockID {
            intent.thread = UUID()
            intent.anchor = paragraphBlockID
            intent.focus = [paragraphBlockID]
            let trimmed = quote?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            intent.quote = String((trimmed.isEmpty ? text : trimmed).prefix(2000))
        }
        return intent
    }

    func openThread(_ id: UUID) {
        previewing = nil
        Task {
            await editor.endPreview()
            await pushThreads()
            await editor.openThread(id)
        }
    }

    func openAgentRuns() {
        previewing = nil
        Task {
            await editor.endPreview()
            await pushThreads()
            await editor.showAgentRuns()
        }
    }

    /// Threads change with intents, pending counts, live activity and permission prompts; coalesce pushes.
    func scheduleThreads() {
        guard threadsPush == nil else { return }
        threadsPush = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard let self else { return }
            self.threadsPush = nil
            await self.pushThreads()
        }
    }

    private func pushThreads() async {
        await editor.ready()
        let session = documentSessionID
        let runs = (previewing?.annotationRuns.isEmpty == false ? previewing?.annotationRuns : nil) ?? doc.annotationRuns
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        if let data = try? enc.encode(runs), let json = String(data: data, encoding: .utf8), json != lastRunsJSON {
            lastRunsJSON = json
            await editor.setAnnotationRuns(runs, availableIntentIDs: Set(doc.intents.map(\.id)))
        }
        guard documentSessionID == session else { return }
        let working = workingRunsPayload()
        if let data = try? JSONSerialization.data(withJSONObject: working, options: [.sortedKeys]),
           let json = String(data: data, encoding: .utf8), json != lastWorkingRunsJSON {
            lastWorkingRunsJSON = json
            await editor.setWorkingRuns(working)
        }
        guard documentSessionID == session else { return }
        let list = threadPayload()
        guard let data = try? JSONSerialization.data(withJSONObject: list, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8), json != lastThreadsJSON else { return }
        lastThreadsJSON = json
        await editor.setThreads(list)
    }

    private func workingRunsPayload() -> [[String: Any]] {
        doc.intents
            .filter { $0.kind == .instruction && $0.status == .working }
            .map { m in
                let canStop = !CloudBackend.isCloudProvider(m.provider) || m.cloudTask?.resolvedBackend == .amp
                return [
                    "step": m.step,
                    "provider": m.provider,
                    "instruction": m.refinements.last?.text ?? m.text,
                    "activity": activity(m),
                    "waiting": permissionAsks[m.step] != nil,
                    "canStop": canStop,
                    "steps": (m.steps ?? []).suffix(8).map { s in
                        [
                            "id": s.id,
                            "title": s.title,
                            "detail": s.detail,
                            "status": s.status.rawValue,
                        ]
                    },
                ]
            }
    }

    private func threadPayload() -> [[String: Any]] {
        var order: [UUID] = []
        var groups: [UUID: [Intent]] = [:]
        for i in doc.intents where i.kind == .instruction {
            let t = i.thread ?? i.id
            if groups[t] == nil { order.append(t) }
            groups[t, default: []].append(i)
        }
        let iso = ISO8601DateFormatter()
        return order.map { id in
            let items = groups[id] ?? []
            let first = items.first
            let anchor = first?.anchor ?? first?.cloudTask?.paragraphBlockID ?? ""
            let focus = first?.focus ?? (first?.cloudTask?.paragraphBlockID.map { [$0] } ?? [])
            return [
                "id": id.uuidString.lowercased(),
                "quote": first?.quote ?? "",
                "anchor": anchor,
                "focus": focus,
                "createdAt": first.map { iso.string(from: $0.createdAt) } ?? "",
                "updatedAt": items.last.map { iso.string(from: $0.createdAt) } ?? "",
                "messages": items.map { threadMessagePayload($0, iso: iso) },
            ]
        }
    }

    private func threadMessagePayload(_ m: Intent, iso: ISO8601DateFormatter) -> [String: Any] {
        var msg: [String: Any] = [
            "id": m.id.uuidString.lowercased(),
            "step": m.step,
            "text": m.text,
            "provider": m.provider,
            "createdAt": iso.string(from: m.createdAt),
            "status": m.status.rawValue,
            "reply": m.reply ?? "",
            "summary": m.summary,
            "notes": m.notes,
            "files": m.files ?? [],
            "cloud": CloudBackend.isCloudProvider(m.provider),
            "changes": pending.byStep[m.step] ?? 0,
            "error": m.error ?? "",
            "waiting": permissionAsks[m.step] != nil,
            "activity": m.status == .working ? activity(m) : "",
            "steps": (m.steps ?? []).map {
                ["id": $0.id, "kind": $0.kind.rawValue, "title": $0.title, "detail": $0.detail, "status": $0.status.rawValue]
            },
        ]
        if let task = m.cloudTask {
            msg["cloudTask"] = [
                "repo": task.repo,
                "baseRef": task.baseRef,
                "htmlURL": task.htmlURL,
                "pullRequestURL": task.pullRequestURL ?? "",
                "cloudState": task.cloudState,
                "backend": task.resolvedBackend.displayName,
                "model": task.model ?? "",
                "createPullRequest": task.createPullRequest,
            ]
        }
        return msg
    }

    /// One line describing what the agent is doing right now.
    private func activity(_ m: Intent) -> String {
        if let s = m.steps?.last(where: { $0.status == .running }), !s.title.isEmpty { return s.title }
        if let t = liveThought[m.step]?.split(whereSeparator: \.isNewline).last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return String(t.trimmingCharacters(in: .whitespaces).suffix(140))
        }
        return m.cloudActivity ?? "Thinking…"
    }
}
