import Foundation
import MarginsCore

extension AppState {
    // MARK: - threads

    func openThread(_ id: UUID) {
        previewing = nil
        Task {
            await editor.endPreview()
            await pushThreads()
            await editor.openThread(id)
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

    func pushThreads() async {
        await editor.ready()
        let session = documentSessionID
        let runs = previewing?.annotationRuns ?? doc.annotationRuns
        let enc = JSONEncoder()
        enc.dateEncodingStrategy = .iso8601
        enc.outputFormatting = [.sortedKeys]
        if let data = try? enc.encode(runs), let json = String(data: data, encoding: .utf8), json != lastRunsJSON {
            lastRunsJSON = json
            await editor.setAnnotationRuns(runs, availableIntentIDs: Set(doc.intents.map(\.id)))
        }
        guard documentSessionID == session else { return }
        let list = threadPayload()
        guard let data = try? JSONSerialization.data(withJSONObject: list, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8), json != lastThreadsJSON else { return }
        lastThreadsJSON = json
        await editor.setThreads(list)
    }

    private func threadPayload() -> [[String: Any]] {
        var order: [UUID] = []
        var groups: [UUID: [Intent]] = [:]
        for i in doc.intents where i.kind == .instruction {
            guard let t = i.thread else { continue }
            if groups[t] == nil { order.append(t) }
            groups[t, default: []].append(i)
        }
        return order.map { id in
            let items = groups[id] ?? []
            let first = items.first
            return [
                "id": id.uuidString.lowercased(),
                "quote": first?.quote ?? "",
                "anchor": first?.anchor ?? "",
                "focus": first?.focus ?? [],
                "messages": items.map { m -> [String: Any] in
                    [
                        "step": m.step,
                        "text": m.text,
                        "status": m.status.rawValue,
                        "reply": m.reply ?? "",
                        "summary": m.summary,
                        "notes": m.notes,
                        "files": m.files ?? [],
                        "changes": pending.byStep[m.step] ?? 0,
                        "error": m.error ?? "",
                        "waiting": permissionAsks[m.step] != nil,
                        "activity": m.status == .working ? activity(m) : "",
                    ]
                },
            ]
        }
    }

    /// One line describing what the agent is doing right now.
    private func activity(_ m: Intent) -> String {
        if let s = m.steps?.last(where: { $0.status == .running }), !s.title.isEmpty { return s.title }
        if let t = liveThought[m.step]?.split(whereSeparator: \.isNewline).last(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) {
            return String(t.trimmingCharacters(in: .whitespaces).suffix(140))
        }
        return "Thinking…"
    }
}
