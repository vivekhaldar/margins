# 4. Architecture

```mermaid
flowchart LR
  subgraph App["Margins.app (SwiftUI)"]
    IP[IntentPane<br/>instructions + composer]
    HV[HistoryView]
    AS[AppState<br/>document · versions · providers]
    EB[EditorBridge<br/>WKWebView]
  end
  subgraph Web["Editor (HTML/JS)"]
    ED[editor.js<br/>blocks · tracked changes · review · refine]
  end
  subgraph Core["MarginsCore (Swift library)"]
    PB[PromptBuilder]
    EP[EditPlanParser]
    MP[ModelProvider]
  end
  IP --> AS
  HV --> AS
  AS <--> EB <--> ED
  AS --> PB --> MP
  MP -->|JSON| EP --> AS
  MP --- ACP[copilot --acp]
  MP --- CX[codex exec]
  MP --- CL[claude -p]
  MP --- HTTP[OpenAI-compatible HTTP]
```

## Package layout

| Target | What |
|---|---|
| `MarginsCore` | UI-free library: `EditPlan` + schema + tolerant parser, `PromptBuilder`, the document model (`MarginsDocument`, `Intent`, `Version`), all providers, and the pluggable cloud sync layer (`SyncBackend`, `GoogleOAuth`, `GoogleDriveBackend`, `SyncIndex`, `SyncEngine`). |
| `MarginsShared` | Cross-platform (macOS + iPadOS) app layer: `AppState`, `EditorBridge`, `SyncController`, `ThemeStore`, `PlatformServices`, and the bundled `Resources/Editor` web editor and `Resources/Themes` JSON themes. |
| `Margins` | The macOS SwiftUI shell (`DocumentWindows`, `LibraryPickerView`, `ProjectFolderStore`, `FileChangeWatcher`, `MacPlatformServices`, and macOS views). |
| `MarginsIPad` | Thin iPadOS SwiftUI shell (`MarginsIPad/project.yml`, `Sources/MarginsIPad/`) wrapping `MarginsShared` with touch-first WebView ergonomics and `ASWebAuthenticationSession` OAuth. |
| `MarginsCLI` (`margins-cli`) | Command-line access to the providers: `models`, `edit`. Handy for checking providers without the GUI. |
| `MarginsSelfTest` | Self-test executable for the core logic (stands in for XCTest when only the Command Line Tools are installed). |

## The block model

The document is HTML. Every **top-level block** (`p`, `h1–h3`, `ul`, `ol`, `blockquote`, `pre`, `table`…) carries a stable id, `data-bid="bN"`. The agent sees the document as a list of `{id, html}` blocks plus the ids of any blocks the user has selected (`focus`), and answers with block-level edits. Block granularity keeps the agent's output small and makes it easy to apply edits and show them as tracked changes. Prose replacements display a word-level diff while retaining block-level review.

## Tracked changes in the DOM

A pending change is a wrapper element:

```html
<div class="chg" data-cid="c7" data-step="3" data-bid="b4" data-kind="replace">
  <del contenteditable="false"><p data-bid="b4">old text…</p></del>
  <ins><p>new text…</p></ins>
  <span class="tools">✓ ✕ 💬</span>
</div>
```

- **Accept** unwraps `<ins>` (its first block inherits the original `data-bid`) and drops `<del>`. **Reject** does the reverse.
- If a later instruction edits a block that already has a pending change, the `<ins>` is updated, but the original `<del>` is kept, so rejecting still restores what you actually had.
- The first draft of an empty document is a pending insertion. Accept keeps the generated blocks; reject returns to an empty document. Pending first drafts survive saving and reopening, and stay out of the Markdown mirror until accepted.
- `normalize()` keeps the DOM honest after user edits: it wraps stray text in `<p>`, turns `contenteditable` `<div>`s into `<p>`, and de-duplicates ids cloned by pressing Enter.

`tracked-diff.js` derives a compact display for replacements of a single paragraph, heading, or preformatted block with the same structure. Word tokens include inline formatting and link targets, so adding a link is visible even when its label stays the same. A bounded longest-common-subsequence comparison skips identical prefixes/suffixes, hides the original block, highlights changed ranges in the editable proposal with the CSS Custom Highlight API, and places noneditable removed snippets inline at their corresponding proposal offsets. The original is untouched; unchanged snippets are retained across display refreshes, and their text-node splits are reversed before native editing so typing and undo operate on stable proposal nodes. Annotation coordinates and search separate deleted display text from the proposal. Transient snippets and classes are stripped from snapshots and clipboard HTML, and the display is rebuilt on load, refinement, typing, review, and history preview. Lists, tables, images, structural changes, whitespace-only edits, and large unmatched rewrites retain the full block view. Browsers without Custom Highlights also retain that view.

## Swift ⇄ editor bridge

`EditorBridge` loads `editor.html` from the bundled resources and talks to `window.margins`:

| Swift → JS | JS → Swift (`webkit.messageHandlers.margins`) |
|---|---|
| `load(html)`, `html()`, `getBlocks()` | `ready` |
| `applyEdits(step, edits, direct)` | `pending {total, byStep, selected}` |
| `accept/reject({all\|step\|selected\|cid})` | `edited {sections, html}` (debounced, user typing) |
| `refineContext(cid)`, `applyRefinement(cid, html, n)` | `reviewed {accepted, rejected, sections, html}` |
| `highlightStep`, `revealStep`, `preview`, `endPreview` | `refine {cid, step, instruction}` |
| `insertImage(src, alt)`, `editLink()` | `openURL {url}` |
| `setThreads(list)`, `openThread(id)` | `ask {thread, quote, focus, anchor, message}`, `stop {step}` |

Two more channels serve images. `webkit.messageHandlers.assets` is a reply handler: pasted or dropped image bytes go in as `{mime, data}` and the stored asset's URL comes back. A `WKURLSchemeHandler` for `margins-asset://` serves those assets back to the page.

## Flow of one instruction

1. The composer submits; `AppState` appends an `Intent` (status *working*).
   - `fetchSources` fetches material Margins can get more reliably than an agent: for every YouTube link in the instruction, `YouTube.fetch` (in `MarginsCore`) reads the watch page, calls the innertube `player` endpoint, picks a caption track (human captions in your language first, then auto-captions) and turns the caption XML into paragraphs. Each fetch shows as a step on the card. The result goes into the prompt as a `SOURCE MATERIAL` section (capped at 150k characters per source). A failed fetch is recorded on the step, and the agent still runs.
2. `editor.getBlocks()` → blocks + focus; `PromptBuilder.editPrompt` builds the prompt.
3. The active `ModelProvider` returns text; `EditPlanParser` extracts the plan, with one retry on invalid JSON.
4. `editor.applyEdits(step, edits, direct: false)` renders tracked changes, including the first draft; the intent gets its summary/notes and status *N pending*, or *done* when there are no changes. An empty block snapshot retains whole-document revision protection; other edits validate their target blocks and insertion anchors.
5. A `Version` (author *agent*, slug from the plan) is snapshotted, and the document autosaves.
6. Review or user edits produce further versions (author *review* / *you*) with generated slugs.

## Inline discussion threads

Selecting text in the editor shows an **Ask** chip (⌘J does the same). It opens a thread popover anchored to the selection; the quoted range is highlighted with the CSS Custom Highlight API, so the DOM isn't touched.

1. Sending a message posts `ask {thread, quote, focus, anchor, message}`. `thread` is a UUID made in JS, `focus` lists the blocks the selection touched, and `anchor` is the first of them.
2. `AppState.discuss` appends an ordinary instruction `Intent` carrying `thread`, `quote`, `focus` and `anchor`, so it gets a step number, a card, agent tools, Stop and permission prompts like any instruction. Later messages in the thread reuse the first message's quote and focus.
3. `PromptBuilder.discussPrompt` sends the document, the `SELECTED PASSAGE` and its blocks, earlier turns of this thread (message, reply, what was edited) and the new message. The shared system prompt makes the document the primary output. Content requests such as "say more", explanations and explanatory questions produce edits, with substantive HTML in `edits` and only a short status in `reply`. Expansions preserve the selection and insert nearby in the same section (a selected heading remains a heading); rewrites target the selection. Accuracy/critique discussions and explicit requests not to edit use `reply` without edits, unless a revision is also requested. Project work still reports its outcome in `reply` and edits the document only when asked.
4. Edits apply as tracked changes for that message's step, so review, refine and history work unchanged. The intent stores `reply` and ends as *N pending* if anything changed, otherwise *answered* (`done`).
5. `AppState` pushes the threads (grouped from intents, with live status, current activity, pending counts and permission waits) to `setThreads`. Pushes are coalesced and skipped when nothing changed. The editor redraws the open thread and the 💬 margin markers. A marker sits beside the thread's anchor block and reopens the thread; the quote is found again by whitespace-insensitive text search, because the original `Range` doesn't survive the block being rewritten.

## Agent runs

When the tool policy isn't *Off*, `AppState.submit` attaches an `AgentContext` (in `MarginsCore/Providers/Agent.swift`) to the `GenerationRequest`:

- `policy`: `off | research | full` (`AgentToolPolicy`).
- `workspace`: the document's `projectFolder` if set (and it exists), otherwise the per-document directory, keyed by `MarginsDocument.id`.
- `project`: true when `workspace` is the author's project. `PromptBuilder.system` then says the agent may implement, fix, build and test there (not commit or push unless asked) and report what it did in `reply`. `discussPrompt` adds the same "work outside the document" case.
- `onEvent(AgentEvent)`: `.step(AgentStep)` for each tool call or update (kind, title, detail such as the command or URL, and status running/done/failed/denied) and `.thought(String)` for narration.
- `askPermission(PermissionRequest) async -> PermissionDecision`: called only when `autoDecision(for:)` returns nil, i.e. a non-read-only tool under *Research*. `AppState` stores a `PermissionAsk` for the card, `PermissionPrompt` renders it, and the continuation resumes on Allow / Allow all / Deny.

`PromptBuilder.system(tools:)` adds an agent preamble: which tools are allowed, the workspace path, "cite sources, don't invent facts", and "your final message must be only the edit-plan JSON".

Provider adapters translate their native streams into `AgentEvent`s:

| Provider | Source of events | Permission |
|---|---|---|
| Copilot | ACP `session/update` (`tool_call`, `tool_call_update`, `agent_thought_chunk`, narration flushed when a tool call starts) | `session/request_permission` → `ACPProvider.outcome(decision, options)` |
| Codex | `codex exec --json` lines (`item.started` / `item.completed`) via `CodexProvider.events` | none (sandbox) |
| Claude | `stream-json` lines (`tool_use`, `tool_result`, `thinking`) via `ClaudeProvider.events` | none (allow-list) |

**Changed files.** When `project` is set, `AppState` takes a `ProjectChanges.snapshot` (`git status --porcelain -z -uall` plus each listed path's modification time) off the main thread before and after the run, and stores the difference on the intent as `files`. So pre-existing uncommitted changes aren't attributed to the agent unless it touched them again. Non-git folders give no list. `IntentCard` shows "Changed N files" (click to open), and the thread payload carries `files` for the bubble.

`ProcessRunner.run(onLine:)` streams subprocess stdout line by line. Each run's `Task` is kept in `AppState.running[step]`, so Stop / ⌘. can cancel it. Steps are saved on the `Intent` (`steps`), so a finished card can still show "Used 6 tools · web, shell". The live thought and pending permission asks are transient.

## File format

`*.margins` is JSON:

```json
{ "format": 1, "id": "…uuid…", "html": "…", "nextStep": 4,
  "intents":  [{ "id": "…", "step": 1, "kind": "instruction", "text": "…", "status": "done", "summary": "…",
                 "notes": [], "provider": "GitHub Copilot", "refinements": 0, "createdAt": "…",
                 "steps": [{ "id": "…", "kind": "fetch", "title": "Fetching web content", "detail": "https://…", "status": "done" }],
                 "thread": "…uuid…", "quote": "selected text", "focus": ["b4"], "anchor": "b4", "reply": "…", "files": ["src/app.swift"] }],
  "versions": [{ "id": "…", "number": 1, "slug": "draft rate limiting design note", "author": "agent",
                 "detail": "<instruction>", "html": "…", "createdAt": "…" }],
  "assets":   { "3f9a…": { "mime": "image/svg+xml", "data": "<base64>" } },
  "projectFolder": "/Users/me/src/app" }
```

`assets`, `id`, `steps`, `projectFolder`, `files` and the thread fields (`thread`, `quote`, `focus`, `anchor`, `reply`, present only on inline-discussion messages) are optional, so older files still open. A missing `id` is assigned on open and saved.

Pending changes are saved as part of `html`, so you can quit mid-review and pick it up later.

### Images and diagrams

Images live once in `assets`, keyed by the first 128 bits of their SHA-256. The HTML, including every version snapshot, refers to them as `<img src="margins-asset://img/<id>.<ext>">`, so history does not duplicate image bytes.

- **Agent diagrams.** The system prompt asks for diagrams as inline `<svg>` inside `<figure>`, with an optional `<figcaption>`. Before applying an edit, `MarginsDocument.internalizeImages` moves each `<svg>` (and any `data:` image) into `assets` and replaces it with an `<img>`. Rendering SVG through `<img>` sandboxes it: scripts, external loads and `foreignObject` tricks don't run. When building a prompt, `expandSVGForPrompt` inlines the SVG source again, so the model can revise its own diagrams.
- **User images.** Paste or drag-and-drop image files, or use Insert → Image… (⇧⌘I). They go through the `assets` reply handler.
- **Hygiene.** The editor's sanitizer strips raw `<svg>`/`<math>` and any `<img>` whose `src` isn't `margins-asset:`, `http(s):` or `data:image/…`. Orphaned assets (referenced by neither `html` nor any version) are pruned when a document is opened.
- **Exports.** HTML export inlines assets as `data:` URIs. The Markdown mirror writes them to `<Title>.assets/<id>.<ext>` and links them relatively.

### Markdown mirror

Every save also writes `<Title>.md` next to the `.margins` file. It is generated by `MarkdownExporter` (in `MarginsCore`) from the current `html`, so it always matches the latest version. Pending tracked changes are exported as the **accepted** text: the old side of a change is kept and the proposed side is dropped until you accept it. The JSON stays the source of truth because it holds history and intents. The `.md` is a read-only mirror, rewritten on each save and when a document is opened, so edits made directly to it are overwritten.

## Cloud sync and multi-machine hygiene

Google Drive sync is local-first: the editor always reads and writes `~/Documents/Margins/*.margins`, while `SyncController` coordinates background pushes and pulls through `MarginsCore/Sync/`.

- **Per-machine project folders:** `ProjectFolderStore` maps `doc.id → projectFolder` locally in `UserDefaults` (migrating legacy `doc.projectFolder` fields on open) so synced documents do not overwrite repository paths across Macs.
- **External change detection:** `FileChangeWatcher` watches open `.margins` files for atomic-write replacements, ignores Margins' own saves, and reloads open windows when remote sync updates land on disk.
- **Pluggable backend and Drive client:** `SyncBackend` abstracts remote listing, upload, download, and deletion. `GoogleDriveBackend` uses the narrow `drive.file` scope, tags documents with `appProperties.marginsDocId` so renames update in place, and polls deltas via `changes.list`. `GoogleOAuthClient` implements RFC 7636 S256 PKCE with a `127.0.0.1` loopback server and stores tokens in macOS Keychain (`com.vivekhaldar.margins`).
- **Index and conflict safety:** `SyncIndex` (`~/Library/Application Support/Margins/sync-index.json`) tracks `doc.id ↔ driveFileId`, `lastSyncedRevision`, and `localPath`. `SyncEngine` debounces pushes (3s after autosave, flushed on quit), polls every 45s and on app activation, queues offline writes, regenerates Markdown mirrors on pull, and writes non-destructive `<Title> (Conflict on <Mac> <date>).margins` copies if remote `headRevisionId` moves ahead. See [docs/08-google-drive-sync.md](08-google-drive-sync.md) for user-facing details.

## Packaging

`scripts/build-app.sh` runs a release `swift build`, assembles `Margins.app` (binary, the SwiftPM resource bundle under `Contents/Resources`, and an `Info.plist` declaring the `.margins` document type), optionally merges Google Desktop OAuth credentials (`MarginsGoogleClientID` and `MarginsGoogleClientSecret`) via `scripts/google-client-plist.py`, and ad-hoc code-signs it. `EditorBridge` locates the resource bundle explicitly instead of using `Bundle.module`, which expects it at the `.app` root and would break code signing.

`scripts/build-dmg.sh` wraps the signed app into a compressed HFS+ disk image (`Margins-<version>-<arch>.dmg`) and SHA-256 checksum. `.github/workflows/release.yml` automates GitHub Releases whenever a commit on `main` is tagged with `release_*` (for example `release_0.3.0`): it verifies the tag is on `main`, runs `MarginsSelfTest`, injects credentials from the `MARGINS_GOOGLE_OAUTH_JSON` repository secret, packages and verifies the DMG and source archive, and publishes the release with `RELEASE-SOURCE.json` and `SHA256SUMS.txt`.
