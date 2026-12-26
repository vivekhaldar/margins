import Foundation

/// Command-Enter lets the agent place its answer where it fits in the document's flow, not only over the
/// rough prompt. This guard makes sure the prompt itself never lingers next to the answer: if no edit
/// touches the prompt block, a `delete` is added, and deletes of the prompt move after the placement edits
/// so the editor scrolls to the new answer. Prompts nested in a larger block (a list item, table cell or
/// quote) are left to the agent, because deleting the whole container would lose unrelated content.
public enum PlacementPolicy {
    /// Top-level tags that hold nothing but the prompt, so deleting the block deletes only the prompt.
    static let standaloneTags: Set<String> = ["p", "h1", "h2", "h3", "h4", "h5", "h6"]

    /// Whether `html` is a single paragraph or heading block rather than a container.
    public static func isStandalone(_ html: String) -> Bool {
        let trimmed = html.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("<") else { return false }
        let name = trimmed.dropFirst().prefix { $0.isLetter || $0.isNumber }.lowercased()
        return standaloneTags.contains(name)
    }

    /// Adds `delete promptID` when no edit targets the prompt, and orders prompt deletes last.
    /// Plans with no edits, or that already replace the prompt, are returned unchanged.
    public static func ensurePromptConsumed(_ plan: EditPlan, promptID: String) -> EditPlan {
        guard !plan.edits.isEmpty else { return plan }
        let targets = plan.edits.filter { $0.blockId == promptID }
        if targets.contains(where: { $0.op == .replace }) { return plan }
        var out = plan
        let others = plan.edits.filter { !($0.blockId == promptID && $0.op == .delete) }
        out.edits = others + [EditOp(op: .delete, blockId: promptID)]
        return out
    }
}
