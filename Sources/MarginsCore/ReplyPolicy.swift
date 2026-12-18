import Foundation

/// Keeps agent answers in the document. `reply` is shown in a narrow margin card, so a turn that returns
/// no edits but a long chat answer (past about 300 characters, or with paragraphs or a list) is re-asked
/// once, without tools, to return that content as edits. If it still won't, the reply itself goes in as
/// a tracked change. Either way one reject undoes it. Explicit "don't edit" requests keep their reply.
public enum ReplyPolicy {
    public static let replyLimit = 300
    /// Earlier replies replayed in a thread's history are cut to about this many characters.
    public static let historyLimit = 200

    public enum Outcome: String, Sendable {
        /// The plan was fine as it was.
        case kept
        /// The retry returned the content as edits.
        case retried
        /// The reply itself was inserted as a tracked change.
        case inserted
    }

    /// Phrases that mean the author wants an answer without document changes.
    static let noEditPhrases = [
        "just tell me", "don't change", "dont change", "do not change", "don't edit", "dont edit", "do not edit",
        "without editing", "without changing", "reply only", "answer only", "just answer", "no edits",
        "don't touch", "do not touch", "leave the doc", "don't add", "do not add",
    ]

    public static func asksNotToEdit(_ message: String) -> Bool {
        let m = message.lowercased().replacingOccurrences(of: "’", with: "'")
        return noEditPhrases.contains { m.contains($0) }
    }

    /// Too long for a margin card: past the limit, or with paragraph breaks or list lines.
    public static func isLong(_ reply: String) -> Bool {
        let r = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        return r.count > replyLimit || r.contains("\n\n") || r.split(separator: "\n").contains { listItem(String($0)) != nil }
    }

    /// Whether this turn's answer belongs in the document instead of the chat.
    public static func shouldMove(_ plan: EditPlan, message: String) -> Bool {
        plan.edits.isEmpty && isLong(plan.reply) && !asksNotToEdit(message)
    }

    /// Appended to the original prompt for the single tool-free retry.
    public static func retryNote(reply: String) -> String {
        """


        You answered in "reply" instead of the document. Your reply was:
        <<<
        \(reply)
        >>>
        Return that content as insertAfter edits next to the selected passage, in the document's voice. \
        Keep "reply" to one short sentence. Return ONLY the JSON object.
        """
    }

    /// Applies the policy to a finished turn. `anchor` is the block the answer goes after (the last focused
    /// block, or the end of the document); `replace` replaces it instead (Command-Enter prompts).
    /// `projectWork` turns (the agent changed files) keep their report as a reply.
    public static func enforce(_ plan: EditPlan, message: String, anchor: String, replace: Bool = false,
                               projectWork: Bool = false, provider: any ModelProvider,
                               request: GenerationRequest) async throws -> (plan: EditPlan, outcome: Outcome) {
        guard !projectWork, shouldMove(plan, message: message) else { return (plan, .kept) }
        var retry = request
        retry.agent?.policy = .off
        retry.system = PromptBuilder.system
        retry.prompt += retryNote(reply: plan.reply)
        let again = try? await provider.editPlan(retry)
        try Task.checkCancellation()
        if var again, !again.edits.isEmpty {
            again.reply = statusLine(again.reply)
            return (again, .retried)
        }
        return (fallbackPlan(from: plan, anchor: anchor, replace: replace), .inserted)
    }

    /// Last resort: the reply itself, inserted after (or replacing) `anchor` as one tracked change.
    public static func fallbackPlan(from plan: EditPlan, anchor: String, replace: Bool = false) -> EditPlan {
        let edit = EditOp(op: replace ? .replace : .insertAfter, blockId: anchor, html: html(fromReply: plan.reply))
        return EditPlan(slug: plan.slug.isEmpty ? "answer in document" : plan.slug,
                        summary: plan.summary.isEmpty ? "Added the answer to the document." : plan.summary,
                        notes: plan.notes, edits: [edit], reply: "Put the answer in the document as a tracked change.")
    }

    /// A reply short enough for the margin card; long ones keep their first sentence.
    public static func statusLine(_ reply: String) -> String {
        let r = reply.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isLong(r) else { return r }
        let firstLine = r.split(separator: "\n").first.map(String.init) ?? r
        let sentence = firstLine.range(of: #"^.+?[.!?](\s|$)"#, options: .regularExpression).map { String(firstLine[$0]) } ?? firstLine
        return clipped(sentence.trimmingCharacters(in: .whitespaces), limit: replyLimit)
    }

    /// `text` cut to about `limit` characters at a word boundary.
    public static func clipped(_ text: String, limit: Int = historyLimit) -> String {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.count > limit else { return t }
        let head = t.prefix(limit)
        let cut = head.lastIndex(where: \.isWhitespace).map { head[..<$0] } ?? head
        return cut.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters)) + "…"
    }

    // MARK: - Plain-text reply to HTML

    /// Paragraphs, bullet and numbered lists, with **bold** and `code`; everything else escaped.
    public static func html(fromReply reply: String) -> String {
        var out: [String] = []
        var list: (tag: String, items: [String])?
        var para: [String] = []
        func flush() {
            if !para.isEmpty { out.append("<p>\(para.joined(separator: " "))</p>"); para = [] }
            if let l = list { out.append("<\(l.tag)>" + l.items.map { "<li>\($0)</li>" }.joined() + "</\(l.tag)>"); list = nil }
        }
        for raw in reply.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty { flush(); continue }
            if let item = listItem(line) {
                if !para.isEmpty || (list != nil && list?.tag != item.tag) { flush() }
                if list == nil { list = (item.tag, []) }
                list?.items.append(inline(item.text))
            } else {
                if list != nil { flush() }
                para.append(inline(line))
            }
        }
        flush()
        return out.joined()
    }

    static func listItem(_ line: String) -> (tag: String, text: String)? {
        let t = line.trimmingCharacters(in: .whitespaces)
        for marker in ["- ", "* ", "• "] where t.hasPrefix(marker) { return ("ul", String(t.dropFirst(marker.count))) }
        if let r = t.range(of: #"^\d{1,3}[.)]\s+"#, options: .regularExpression) { return ("ol", String(t[r.upperBound...])) }
        return nil
    }

    static func inline(_ text: String) -> String {
        var s = text.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
        s = s.replacingOccurrences(of: #"\*\*(.+?)\*\*"#, with: "<strong>$1</strong>", options: .regularExpression)
        return s.replacingOccurrences(of: #"`([^`]+)`"#, with: "<code>$1</code>", options: .regularExpression)
    }
}
