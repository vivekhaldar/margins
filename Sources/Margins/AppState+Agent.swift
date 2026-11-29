import AppKit
import Foundation
import MarginsCore

extension AppState {
    // MARK: - agent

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
                    DispatchQueue.main.async {
                        MainActor.assumeIsolated {
                            guard let self, self.documentSessionID == documentID, self.activeRunIDs[step] == runID, self.running[step] != nil else { cont.resume(returning: .deny); return }
                            self.permissionAsks[step] = PermissionAsk(request: request, step: step) { d in cont.resume(returning: d) }
                        }
                    }
                }
            })
    }

    func apply(_ event: AgentEvent, step: Int) {
        switch event {
        case .thought(let chunk):
            let prior = thoughtBreak.remove(step) == nil ? (liveThought[step] ?? "") : ""
            let text = prior + chunk
            if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { liveThought[step] = String(text.suffix(600)) }
        case .step(var s):
            updateIntent(step) { intent in
                var steps = intent.steps ?? []
                if let i = steps.firstIndex(where: { $0.id == s.id }) {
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
        running[step]?.cancel()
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

    func stopAll() { running.keys.forEach(stop(step:)) }

    func finish(_ step: Int, documentID: UUID) {
        guard documentSessionID == documentID else { return }
        answerPermission(step: step, .deny)
        running[step] = nil
        liveThought[step] = nil
        thoughtBreak.remove(step)
        let failed = activeRunIDs[step].flatMap { id in doc.annotationRuns.first { $0.id == id }?.status } == "failed"
            || doc.intents.first(where: { $0.kind == .instruction && $0.step == step })?.status == .failed
        updateIntent(step) { intent in
            intent.steps = intent.steps?.map { var s = $0; if s.status == .running { s.status = failed ? .failed : .done }; return s }
        }
        if let runID = activeRunIDs.removeValue(forKey: step),
           let index = doc.annotationRuns.firstIndex(where: { $0.id == runID }) {
            let intent = doc.intents.first { $0.kind == .instruction && $0.step == step }
            if doc.annotationRuns[index].status == "working" { doc.annotationRuns[index].status = intent?.status.rawValue ?? "done" }
            doc.annotationRuns[index].refinements = intent?.refinements ?? []
            if let error = intent?.error, !doc.annotationRuns[index].notes.contains(error) { doc.annotationRuns[index].notes.append(error) }
            doc.annotationRuns[index].steps = doc.annotationRuns[index].steps.map { var s = $0; if s.status == .running { s.status = failed ? .failed : .done }; return s }
        }
        inFlight = max(0, inFlight - 1)
        scheduleSave()
    }

    func beginRun(step: Int, config: ProviderConfig, refinement: String? = nil) -> UUID {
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
        return annotations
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

    var workspaceURL: URL { projectURL ?? AgentContext.workspace(for: doc.id) }

    func revealWorkspace() { NSWorkspace.shared.activateFileViewerSelecting([workspaceURL]) }

    // MARK: - project folder

    /// Per-machine project folder path, falling back to legacy `doc.projectFolder` for migration.
    var projectFolderPath: String? {
        _ = projectFolderRevision
        return projectFolderStore.folder(for: doc.id, fallbackDocumentFolder: doc.projectFolder)
    }

    /// The document's project folder, if set and still present.
    var projectURL: URL? {
        guard let p = projectFolderPath else { return nil }
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: p, isDirectory: &dir), dir.boolValue else { return nil }
        return URL(fileURLWithPath: p, isDirectory: true)
    }

    var projectName: String? { projectFolderPath.map { URL(fileURLWithPath: $0).lastPathComponent } }

    func chooseProjectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Use as Project"
        panel.message = "The agent will work in this folder: it can read it and, with Full agent tools, change files and run commands there."
        if let p = projectFolderPath { panel.directoryURL = URL(fileURLWithPath: p) }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        setProjectFolder(url)
        if !toolPolicy.canWrite { offerFullAgent(for: url) }
    }

    func setProjectFolder(_ url: URL?) {
        projectFolderStore.setFolder(url?.standardizedFileURL.path, for: doc.id)
        projectFolderRevision += 1
        if doc.projectFolder != nil {
            doc.projectFolder = nil
            scheduleSave()
        }
    }

    /// Changing files needs Full agent: Codex and Claude can't ask mid-run, so Research is read-only for them.
    private func offerFullAgent(for url: URL) {
        let alert = NSAlert()
        alert.messageText = "Let the agent change files in “\(url.lastPathComponent)”?"
        alert.informativeText = """
            Agent tools are set to \(toolPolicy.shortTitle). To write code, edit files and run builds or tests in this \
            project, switch to Full agent. With Research, Copilot asks before each change; Codex and Claude can only read.
            """
        alert.addButton(withTitle: "Use Full Agent")
        alert.addButton(withTitle: "Keep \(toolPolicy.shortTitle)")
        if alert.runModal() == .alertFirstButtonReturn { toolPolicy = .full }
    }

    func openProjectInTerminal() {
        guard let url = projectURL else { return }
        let term = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([url], withApplicationAt: term, configuration: NSWorkspace.OpenConfiguration())
    }

    func openProjectFile(_ path: String) {
        guard let root = projectURL else { return }
        let url = root.appendingPathComponent(path)
        if FileManager.default.fileExists(atPath: url.path) { NSWorkspace.shared.open(url) }
        else { NSWorkspace.shared.activateFileViewerSelecting([url.deletingLastPathComponent()]) }
    }

    /// Snapshot of the project's working tree before an agent run (nil if no project, no tools, or not git).
    func projectSnapshot(_ agent: AgentContext?) async -> (URL, ProjectChanges.Snapshot)? {
        guard let agent, agent.project else { return nil }
        let dir = agent.workspace
        return await Task.detached { ProjectChanges.snapshot(dir).map { (dir, $0) } }.value
    }

    /// Records which project files the run touched on the intent.
    func recordProjectChanges(_ before: (URL, ProjectChanges.Snapshot)?, step: Int, session: UUID) async {
        guard documentSessionID == session else { return }
        guard let (dir, snap) = before else { return }
        let files = await Task.detached { ProjectChanges.snapshot(dir).map { ProjectChanges.changed(from: snap, to: $0) } }.value ?? []
        guard documentSessionID == session else { return }
        if let runID = activeRunIDs[step], let index = doc.annotationRuns.firstIndex(where: { $0.id == runID }) {
            doc.annotationRuns[index].files = files
        }
        if !files.isEmpty { updateIntent(step) { $0.files = Array(Set(($0.files ?? []) + files)).sorted() } }
    }
}
