<img src="assets/AppIcon.png" width="128" alt="Margins icon">

# Margins

**Write by refining, not chatting.**

[Download for macOS](https://github.com/vivekhaldar/margins/releases/latest) · [Documentation](#docs) · [Apache 2.0 license](LICENSE)

Margins is a native macOS app for working with an AI agent on a document. You don't trade chat messages with it. On the left you type instructions in natural language. On the right is the document, which the agent edits as **tracked changes**. You accept, reject or refine each change, and you can always type into the document yourself.

The output isn't a reply. It's the document.

```
┌ Instructions ────────────┐┌ Document ──────────────────────────────┐
│ ① Draft a design note…   ││  Design Note: Rate Limiting            │
│   applied · Copilot      ││                                        │
│ ② Add a summary at top   ││ ▌Summary                     ✓ ✕ 💬    │
│   1 pending              ││ ▌We propose per-key limits…            │
│   [Accept these] [Reject]││                                        │
│                          ││  Problem                               │
│ > tighten the prose…     ││  Our public REST API has no…           │
└──────────────────────────┘└────────────────────────────────────────┘
```

## Features

- **Instructions, not turns.** Each instruction becomes a card that shows its status, the agent's one-line summary and any assumptions the agent made. Select some text first to scope an instruction to it.
- **Send a paragraph as a prompt.** Put the cursor in a document paragraph and press ⌘Enter to turn it from a rough prompt into a clean, synthesized answer that fits the document. The agent replaces the prompt in place as a tracked change, so you can accept the answer or reject it to keep your original prompt. In the instruction pane, Enter or ⌘Enter sends the draft, and Shift-Enter adds a newline.
- **Tracked changes.** Agent edits show up as inline insertions and deletions, including the first draft. For a first draft, accept keeps the generated text and reject returns to an empty document. You can review changes in several ways:
  - one at a time: ✓ / ✕, or the keys `A` / `R`;
  - by instruction: "Accept these";
  - by selection: ⌘-click or `X`, then accept or reject the selected ones;
  - all at once.
- **Granular prose diffs.** Small edits show the proposed paragraph once, with red struck-through deletions immediately beside green insertions at the edit location. Link and formatting changes are highlighted too. Accept, reject, and refine still apply to the whole change; structural edits and large rewrites keep the full before/after view.
- **💬 Refine a single change.** Ask the agent to redo just that hunk ("shorter", "more formal"…) without touching the rest of the document.
- **Direct writing from a selection.** Select some text and click **Ask** (or press ⌘J) to open a thread beside that passage. Requests such as "say more about this", "explain this", and "add examples" put the new content into the document as tracked changes, with a short note in the thread. Expansions preserve the selected text and add material in its section; "tighten this" rewrites the passage. Assessments such as "is this accurate?", or an explicit "answer only in this thread; don't edit", get a thread reply. Threads stay as 💬 markers in the margin, so you can reopen and continue them, and each message also appears as a card in the left panel.
- **Attribution and local comments.** Enable **Attribution & comments** to inspect the instruction and recorded activity behind agent text. Select text to add a personal comment without calling an agent; reply, resolve, or reattach it later. Mixed origins and comments survive review, saving, reopening, and version history. The overlay starts hidden; capture continues. [Usage and verification](docs/07-annotations.md).
- **Edit inline.** The document is plain editable rich text. Your edits are respected and recorded.
- **Images and diagrams.** Ask for one ("add a diagram of the request flow"), and the agent draws it as SVG; it can revise it later like any other text. Paste or drag in images, or use Insert → Image… (⇧⌘I). Images are stored inside the `.margins` file, once each, no matter how many versions reference them.
- **Links.** ⌘K links the selection (or edits the link under the caret), and pasting a URL over selected text links it. Click a link for Open ↗ / Edit / Remove; ⌘-click opens it in your browser.
- **Format text.** Use the formatting toolbar or the Format menu: bold (⌘B), italic (⌘I), underline (⌘U), bulleted lists (⇧⌘8), numbered lists (⇧⌘7), and checklists (⇧⌘9). Click a checkbox or press ⇧⌘X to toggle the current task; selecting several tasks toggles them together. Clear inline formatting with ⌥⇧⌘0. Checkbox state is saved with the document and exported as Markdown task lists.
- **Find in the document.** ⌘F opens search and highlights every match, with a match count and a stronger highlight for the current result. Enter / Shift-Enter or ⌘G / ⇧⌘G move between matches; Esc closes search. Search is case-insensitive and includes visible tracked changes and history previews.
- **Outline.** A map of the headings sits beside the page. Click a heading to jump to it; the current section is highlighted, and dots mark sections with pending changes. When the window is narrow it shrinks to a strip of ticks on the right edge that expands on hover. Toggle it with ⌃⌘O or the toolbar button ([mock](docs/mocks/outline.html)).
- **Themes.** Settings → Appearance offers five built-in themes (Warm Editorial by default, Frosted Studio, Swiss Studio, Botanical Ink, Ink & Slate), a System / Light / Dark appearance override, and live previews. Drop your own `*.json` themes into `~/Library/Application Support/Margins/Themes` (**Open Themes Folder**); they load automatically, and any missing color falls back to Warm Editorial. A theme can suggest fonts, but a font you pick in Settings always wins.
- **Zen Mode.** ⇧⌘F (or the toolbar button) hides the instruction pane, history, toolbar, editor bar, and outline so only the page remains. ⌘Enter refinement, inline accept/reject, threads (⌘J), and find (⌘F) still work. Move the pointer to the top edge for a pill with the word count, pending changes, **Typewriter** (keeps the caret line centered) and **Focus** (dims other paragraphs) toggles, and **Exit Zen**. Esc exits once no popover or find bar is open.
- **Zoom the interface.** ⌘+ (or ⌘=) and ⌘− resize the active document window's instructions, composer, document, outline, editor controls, toolbar, and history together. ⌘0 returns to actual size. Zoom ranges from 50% to 300%; new windows inherit the last saved level.
- **Zoom document length.** The toolbar's **Size** control offers a slider and clickable stops for 100%, 75%, 50%, 25%, and 10%. Documents of at least 200 prose words can generate read-only summaries with the selected provider, without tools; unchanged summaries are cached. Use ⌥⌘[ / ⌥⌘] to shorten or lengthen and ⌥⌘0 to return to the editable source. Click a summary heading or double-click a paragraph to jump to its source, copy Markdown or rich text from the banner, or explicitly replace the document (reversible in History) or duplicate the summary into a new window. Summaries never enter autosave.
- **Restore open windows.** Quitting and reopening Margins restores every open document, window position and size, minimized state, and the active document. Windows you close before quitting stay closed. Empty windows are saved too; missing or unreadable documents are skipped.
- **History.** Every version gets a short slug ("add summary at top"), an author (agent / you / review) and the instruction that produced it. You can preview or restore any version.
- **A real agent behind the page.** The backend is a full agent, not a one-shot completion. It can reason, search the web, fetch pages, read files and (if you allow it) run commands before writing its edit. Each tool call streams live onto the instruction card, so you can watch what it's doing. Stop a run with the card's Stop button or ⌘. See [Agent tools](#agent-tools).
- **Code and write in your project.** Point a document at a project folder (the 📁 toolbar menu, or Agent → Project Folder… ⇧⌘P) and the agent works *in that folder*: select a TODO and say "implement this", and it changes the code, runs the build and tests, and reports back. Files it touched are listed on the card ("Changed 2 files", click to open) and in the thread, and the document is only edited if you ask. Use **Full agent** tools for this (Margins offers to switch when you pick a folder); with Research, Copilot asks before each change and Codex/Claude can only read.
- **YouTube links just work.** Paste a YouTube URL into an instruction ("summarize this talk: https://youtu.be/…"), and Margins fetches the video's transcript itself and hands it to the agent, with any provider and at any tool level.
- **Google Drive sync.** Optionally sync your `~/Documents/Margins/` library across Macs through a visible `Margins` folder in Google Drive using the narrow `drive.file` scope. Editing stays local-first and instant while a background engine pushes changes, pulls incremental deltas, and writes non-destructive conflict copies if two Macs diverge offline. When connected, ⌘O opens an in-app library picker with instant search and sync badges (⇧⌘O still opens any file from disk), and project folders stay per-machine. See [Google Drive sync](docs/08-google-drive-sync.md).
- **Bring your own subscription.** Margins uses the model access you already pay for. See [Model providers](#model-providers).

## Install

Download the latest DMG from [GitHub Releases](https://github.com/vivekhaldar/margins/releases/latest), open it, and drag **Margins** into **Applications**. The initial release requires **macOS 14 or later on Apple silicon**. A model provider is configured separately; see [Model providers](#model-providers).

The app is ad-hoc signed, not Apple-notarized. macOS may block the first launch. If you trust the download, try opening it, then use **System Settings → Privacy & Security → Open Anyway**. Release assets include a SHA-256 checksum and a source snapshot for the packaged build.

## Quick start

1. Install and sign in to a supported provider CLI, or configure an OpenAI-compatible endpoint in **Settings** (⌘,).
2. Choose your provider and model in the toolbar.
3. Enter an instruction such as “Draft a short design note about rate limiting.” Review the tracked changes, then accept or reject them.
4. Keep refining in the instruction pane, or write a rough prompt in the document and press ⌘Enter.

Open another document window with **⇧⌘N**. Documents autosave, and open windows are restored when the app restarts.

## Build and run

You need macOS 14+ and the Swift 5.10+ toolchain. The Command Line Tools are enough; Xcode is not required.

```sh
scripts/build-app.sh --open      # release build → build/Margins.app, then launch
```

For development:

```sh
swift build --product Margins && swift run Margins   # run unpackaged
swift run MarginsSelfTest                            # core-logic checks
swift run margins-cli models copilot                 # list models via a provider
swift run margins-cli edit copilot "Draft a haiku about tracked changes"
swift run margins-cli edit copilot --blocks blocks.json --quote "some text" "Is this accurate?"   # inline discussion
swift scripts/make-icon.swift                        # generate assets/AppIcon.png, AppIcon.icns, and site/icon.png
```

> `swift test` and SwiftUI's `@State` macro both need plugins that ship only with Xcode. The project avoids them: the tests are a self-test executable, and view-local state uses a tiny `Local<T>` ObservableObject.

Documents autosave to `~/Documents/Margins/<Title>.margins`, which is JSON and includes the full version history. A plain `<Title>.md` beside it is kept in sync with the current accepted text, with images in `<Title>.assets/` (File → Show Markdown in Finder). Use ⌘O to open (the in-app library picker when Google Drive sync is connected, or Finder otherwise), ⇧⌘O to open any `.margins` file from disk, ⇧⌘S to save a copy elsewhere, and ⇧⌘E to export HTML. ⌘+ / ⌘− / ⌘0 zoom the document; the zoom level is remembered.

## Model providers

| Provider | Uses | Sign in with |
|---|---|---|
| **GitHub Copilot** (default) | `copilot --acp` (Agent Client Protocol over stdio) | `copilot` → `/login` |
| **ChatGPT / Codex** | `codex exec --output-schema …` | `codex login` (ChatGPT plan) |
| **Claude Code** | `claude -p --json-schema …` | `claude` → `/login` (Claude plan) |
| **pi** | `pi -p --mode json …` ([pi coding agent](https://www.npmjs.com/package/@earendil-works/pi-coding-agent)) | Providers and keys in `~/.pi/agent/models.json` (e.g. a LiteLLM proxy) |
| **OpenAI-compatible** | HTTP `/v1/chat/completions` | API key (Keychain), or none for Ollama / LM Studio |

Margins drives each vendor's own CLI, so your subscription is used exactly as the vendor intends. Margins never sees or stores those credentials.

Use the **Agent** menu in the toolbar or the matching chip above the composer to pick a local provider and model, Copilot Cloud, or Amp Cloud. The selection also applies to paragraph prompts (⌘↩) and inline threads. Amp follow-ups stay on Amp when another cloud agent is selected, but pause if Amp is disabled. Use ⌥⇧⌘A to switch between your last-used local and cloud agents. In cloud mode, expand the repository summary above the composer to change run options, including the Copilot Cloud model (empty = GitHub's default). **Settings → Providers** lets you enable agents, check cloud authentication, and choose cloud run defaults such as the default Copilot Cloud model.

Why it works this way: [docs/03-model-providers.md](docs/03-model-providers.md).

For **ChatGPT / Codex** and **pi**, open the model menu and choose **Reasoning effort**: Default (inherit the CLI configuration), Low, Medium, High, Extra high, Max, or Ultra. Supported levels depend on your model and installed CLI version (pi maps Ultra to `max`); use Default if an explicit level is rejected. The choice is saved per provider and applies to new edits, paragraph prompts, discussions, and refinements. Explicit effort appears beside the model in the toolbar. You can also change it in **Settings → Providers**. Other backends do not yet expose effort selection in Margins.

### Agent tools

Pick a tool level from the model menu in the toolbar or from the **Agent → Tools** menu. The setting is remembered.

| Level | What the agent may do |
|---|---|
| **Off** | Answer from the document only (one-shot). |
| **Research** (default) | Search the web, fetch pages and read files freely. Copilot **asks you inline** (Allow / Allow all / Deny) before running a command or writing a file. Codex and Claude just aren't given those tools. |
| **Full agent** | Run commands, write files and use the network inside the document's workspace (or project folder), without asking. |
| **Unrestricted** | No sandbox: act anywhere on your Mac — install tools under `~`, edit config files, ssh to your servers. The agent is told never to use `sudo` or delete things it wasn't asked to. Use deliberately. |

Each document has its own agent workspace at `~/Library/Application Support/Margins/Workspaces/<doc-id>/`, where the agent can keep scratch files across instructions (Agent → Reveal Agent Workspace). If you set a **project folder** for the document, the agent works there instead and may change your files (with Full agent tools). It is told not to commit or push unless asked; in a git repo, Margins lists the files each run changed. Margins also fetches some sources itself, before the agent starts: currently the transcript of any YouTube video linked in the instruction, which agents can't reliably get on their own. Whatever the agent does, its final answer is still an edit plan, so every change arrives as a tracked change for you to review. The OpenAI-compatible provider is always one-shot.

Command-line equivalent: `swift run margins-cli edit copilot --tools research --yes "summarize https://…"` (`--yes` auto-approves permission asks). Add `--project DIR` to let the agent work in a project folder, e.g. `margins-cli edit codex --tools full --project ~/src/app "fix the failing test"`.

## Docs

1. [Motivation](docs/01-motivation.md): why not turn-based chat.
2. [Design journey](docs/02-design-journey.md): from three mockups to tracked changes ([mocks](docs/mocks/index.html)).
3. [Model providers](docs/03-model-providers.md): using Copilot, ChatGPT and Claude subscriptions, and agent mode.
4. [Architecture](docs/04-architecture.md): code layout, edit plans, block model, file format.
5. [Roadmap](docs/05-roadmap.md).
6. [Attribution and comments](docs/07-annotations.md): usage, storage rules, and verification.
7. [Google Drive sync](docs/08-google-drive-sync.md): local-first sync, OAuth, conflict handling, and library picker.
8. [iOS companion plan](docs/09-ios-copilot-cloud.md): iPad/iPhone app with Copilot Cloud over the GitHub REST API (planned).


## Contributing

Bug reports and focused pull requests are welcome through [GitHub Issues](https://github.com/vivekhaldar/margins/issues) and pull requests. Include your macOS version, provider, and steps to reproduce a bug; remove private document text and credentials from logs.

### Presubmit checks and quality gates

Before opening a PR, run the presubmit script:

```sh
scripts/check.sh --diff   # changed files + build + tests
scripts/check.sh --all    # full repo check (also run in CI)
```

`scripts/check.sh` runs:
- **`scripts/slop-check.py`** — zero-dependency structural and hygiene checks on `Sources/**/*.swift` and `Sources/MarginsShared/Resources/Editor/*.js` (500 LOC file cap, 80 LOC function cap, no empty `catch` blocks, no stray `print`/`debugPrint`/`console.log`/`debugger`).
- **Build & tests** — on macOS 14+, `swift build`, `swift run MarginsSelfTest`, and `swift scripts/test-editor-semantic-zoom.swift`; with Node, `scripts/test-annotation-alignment.js`, `scripts/test-formatting.js`, `scripts/test-zen.js`, and `scripts/test-semantic-zoom.js`.
- **Linters** — `swiftlint` (`.swiftlint.yml`) and `eslint` (`eslint.config.mjs`), optional locally and required in CI.

Additional WKWebView editor suites can be run individually: `swift scripts/test-editor-annotations.swift`, `test-editor-concurrency.swift`, `test-editor-diff.swift` (also saves a preview in `build/verification/diff-preview.png`), `test-editor-find.swift`, `test-editor-format.swift`, `test-editor-paragraph.swift`, `test-editor-typing.swift`, and `test-editor-zen.swift`.

For the full-repo `desloppify` quality gate across Swift and JavaScript (requires `desloppify` or `uvx`):

```sh
scripts/check-slop.sh          # full objective profile
scripts/check-slop.sh --fast   # faster ci profile
```

**Opt-in local git hooks:** enable `.githooks/pre-commit` (`scripts/check.sh --staged`, < 2s) and `.githooks/pre-push` (`scripts/check-slop.sh`) with:

```sh
git config core.hooksPath .githooks
```

**CI (`.github/workflows/ci.yml`):** every push and PR to `main` runs `CI=true scripts/check.sh --all` on `macos-15`. PRs also run a diff-scoped `desloppify` ratchet that fails only on *new* T3/T4 issues introduced in changed production Swift or editor JS files. See [AGENTS.md](AGENTS.md) for layout conventions and remediation details.

### Linux orbs

Amp runs `.agents/setup` when preparing an orb snapshot. It ensures Node.js 18+ is
available and runs the dependency-free editor alignment checks. A warm setup reuses
the installed toolchain without package downloads; exact snapshot matches skip setup.
`.agents/resume` only checks Node.js on activation and wake-up. There are no package
dependencies, databases, required secrets, or provider logins for these checks.

```sh
node scripts/test-annotation-alignment.js
```

Linux orbs are useful for editor JavaScript, documentation, and static-site work.
The Swift package cannot build on Linux: the app uses SwiftUI/AppKit/WebKit, and even
`MarginsCore` uses Apple's Security and CryptoKit frameworks. Setup deliberately does
not download a Linux Swift compiler. App builds, `MarginsSelfTest`, packaging, and the
Swift-based editor integration checks still require a Mac with macOS 14+ and Swift
5.10+. Chromium editor inspection in an orb is not a substitute for WKWebView tests.

## Packaging a release

### Automated GitHub Actions releases

Pushing a tag on `main` whose name begins with `release_` (for example `release_0.3.0` or `release_v0.3.0`) triggers `.github/workflows/release.yml` on an Apple silicon macOS runner:

```sh
git tag release_0.3.0 main
git push origin release_0.3.0
```

The workflow verifies that the tagged commit is on `main`, runs `swift run MarginsSelfTest`, injects the Google Desktop OAuth credentials from the `MARGINS_GOOGLE_OAUTH_JSON` repository secret into `Info.plist` via `MARGINS_GOOGLE_OAUTH_FILE`, builds and verifies `Margins-<version>-arm64.dmg` (including mounted app signature and bundled OAuth keys), creates `Margins-<version>-source.zip`, `RELEASE-SOURCE.json`, and `SHA256SUMS.txt`, and publishes a GitHub Release automatically.

### Local packaging

The DMG build reads the Google Desktop OAuth client from `pass` at `margins/google-drive/desktop-oauth`.
Unlock your password store before packaging. To use a Desktop client JSON file instead, set
`MARGINS_GOOGLE_OAUTH_FILE` to its path. The signed app includes the desktop client ID and its
shared client secret. Each user signs in separately and their tokens stay in their Mac's Keychain.
For a standalone app build with the same credentials, set `MARGINS_GOOGLE_OAUTH_FILE` or
`MARGINS_GOOGLE_OAUTH_PASS_ENTRY` when running `scripts/build-app.sh`.

```sh
MARGINS_VERSION=0.3.0 scripts/build-dmg.sh
```

This builds a release app, packages it with an Applications shortcut, README and license, and writes a DMG plus a SHA-256 checksum under `build/`. Set `MARGINS_BUILD_NUMBER` to override the numeric bundle build number. The script builds for the host architecture; it does not notarize or publish the result. Publish the DMG, checksum and matching source snapshot through [GitHub Releases](https://github.com/vivekhaldar/margins/releases).

## License

Copyright 2026 Vivek Haldar. Licensed under the [Apache License, Version 2.0](LICENSE).
