import Foundation

/// What the document canvas can hold. Shared by every edit-plan prompt (composer, Command-Enter,
/// selection threads, refine, the parse retry and the CLI) through `PromptBuilder.system(tools:)`.
public extension PromptBuilder {
    static let canvas = """
    THE CANVAS
    The document is a live page in the author's personal tool, not a static file. A top-level block can be prose, \
    a table, an inline SVG diagram, or a running app (<figure data-app>) with its own HTML, CSS and JavaScript.
    Choose the form the content needs: prose for an argument, a table for a comparison, a diagram for structure, \
    and an app when the reader should be able to change something — a model with parameters, a simulator, \
    a calculator, a clickable map, or a panel that starts agent threads.
    Apps don't have to be requested. Use at most one app per turn, and pair it with a sentence of prose that states \
    the takeaway, so the document still reads well in Markdown export, where an app shows only its caption.
    """

    /// The rule for writing a live app, including the whole bridge an app may use.
    static let appRule = """
    - Live apps: write one self-contained <figure data-app="NAME"> block, NAME a short unique lowercase word. \
      Inside it, anything goes: HTML, <canvas>, inline <svg>, <input>, classes, ids, event handlers, \
      one <style> and one <script>. Scope every CSS selector under figure[data-app="NAME"]. Wrap the script in an IIFE \
      and find its container with document.currentScript.closest('figure'); never rely on top-level globals. \
      No external scripts, stylesheets or network requests, and no nested <figure>. End the figure with a <figcaption>. \
      Apps run in the document page: they may read the document (top-level blocks are #doc > [data-bid]; pending \
      tracked changes are .chg[data-cid]) and drive Margins through window.webkit.messageHandlers.margins.postMessage(msg) \
      with one of three messages: \
      {type: 'ask', thread: crypto.randomUUID(), message, focus: [blockIds], quote} opens an agent thread on those blocks; \
      {type: 'submitParagraph', text, blockId} runs text as a Command-Enter prompt that rewrites block blockId; \
      {type: 'refine', cid, instruction} asks the agent to refine the pending change cid. \
      Existing apps are shown as their source; to change one, replace its whole block with the edited source.
    """

    /// Cloud agents (Copilot, Amp) answer into the document too.
    static let cloudResultNote = "Your final response is inserted into a Margins document as a tracked change, so write "
        + "finished sections (headings, paragraphs, lists), not a chat message or a log of what you did."

    /// Selection threads and Command-Enter prompts may answer with an app beside the passage.
    static let appAnswerHint = """
    The answer may be a live app (<figure data-app>) placed next to the passage, with a sentence of prose stating \
    the takeaway, when the reader should be able to change something to understand it.
    """

    /// Refining a proposal that is an app keeps it an app.
    static let appRefineHint = """
    If the proposal is a live app (<figure data-app="NAME">), keep the figure data-app wrapper and its NAME, \
    and return its full edited source.
    """
}
