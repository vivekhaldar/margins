# 5. Roadmap

Roughly in priority order.

## Editing quality
- **Extend granular diffs to structured blocks** such as lists and tables. Paragraphs, headings, and preformatted prose already highlight changed words and links without repeating unchanged text.
- **Locked blocks**: mark a section "don't touch" and the agent is told to leave it alone.
- **Streaming**: show the edit plan as it arrives, especially for long first drafts.
- **Smarter scoping**: a selection inside a block becomes a sentence-level focus, not just the whole block.

## Workflow
- **Branching**: try two different directions from the same version and compare them side by side.
- **Markdown import/export**, plus copy-as-Markdown.
- **Reusable instruction snippets**: user-defined quick chips.
- **Multiple windows / documents**: a proper `DocumentGroup`.

## Providers
- **More ACP agents** (Gemini CLI, etc.): the ACP client is generic.
- **Agent mode polish**: per-document tool policy, MCP servers in agent sessions, showing sources/citations as links on the card, and sandboxing Copilot/Claude commands (e.g. `sandbox-exec`) the way Codex already is.
- **Per-instruction model choice** remembered per document.
- Surface **premium-request cost** (Copilot `copilotUsage` multipliers) in the model picker.

## Platform
- An Xcode project, notarized builds.
- Real XCTest / swift-testing suite once built with full Xcode (currently `MarginsSelfTest`).
- Optional sandboxed build that only supports HTTP providers.
- **iPad / iPhone companion app** with Copilot Cloud over the GitHub REST API. See [iOS companion plan](09-ios-copilot-cloud.md).
