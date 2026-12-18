import Foundation
import MarginsCore

public extension AppState {
    /// Doc-first guard for a finished turn (see `ReplyPolicy`): a long chat answer with no edits is
    /// re-asked once without tools, then inserted as a tracked change. Turns that changed project
    /// files keep their work report as the reply.
    func keepAnswerInDocument(_ plan: EditPlan, message: String, anchor: String, replace: Bool = false, step: Int,
                              provider: any ModelProvider, request: GenerationRequest) async throws -> EditPlan {
        let files = doc.intents.last { $0.step == step && $0.kind == .instruction }?.files ?? []
        guard ReplyPolicy.shouldMove(plan, message: message), files.isEmpty else { return plan }
        liveThought[step] = "Moving the answer into the document…"
        return try await ReplyPolicy.enforce(plan, message: message, anchor: anchor, replace: replace,
                                             provider: provider, request: request).plan
    }
}
