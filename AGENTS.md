# Margins — Agent Instructions

## Presubmit, Slop, and Quality Checks

Before finishing any task, run:

```sh
scripts/check.sh --diff
```

For the full repository check (also enforced in CI on every push and PR to `main`):

```sh
scripts/check.sh --all
```

For the full-repo `desloppify` quality gate (Swift + JS):

```sh
scripts/check-slop.sh          # full objective profile
scripts/check-slop.sh --fast   # faster ci profile
```

### What each check enforces

1. **`scripts/check.sh [--diff | --staged | --all] [--lint-only]`** — Primary presubmit runner:
   - **`scripts/slop-check.py`**: Zero-dependency structural and hygiene check on `Sources/**/*.swift` and `Sources/MarginsShared/Resources/Editor/*.js` (file length, function length, empty `catch` blocks, stray `print`/`debugPrint`/`console.log`/`debugger`).
   - **Build & tests** (skipped with `--lint-only` or `--staged`): on macOS 14+ (Swift 5.10+), runs `swift build`, `swift run MarginsSelfTest`, and `swift scripts/test-editor-semantic-zoom.swift`; on all platforms with Node, runs `scripts/test-annotation-alignment.js`, `scripts/test-formatting.js`, `scripts/test-zen.js`, and `scripts/test-semantic-zoom.js`. On Linux agent containers (`.agents/setup`), Swift steps are skipped automatically.
   - **Linters**: runs `swiftlint` (`.swiftlint.yml`) and `eslint` (`eslint.config.mjs`) on changed files (`--diff`/`--staged`) or all production files (`--all`). Optional locally; required in CI (`CI=true`).
2. **`scripts/check-slop.sh [--fast]`** — Full-repo `desloppify` gate (requires `desloppify` or `uvx`):
   - Scans both Swift and JavaScript (excluding `.build` and `build`) and exits non-zero with `[lang/detector] file: summary` diagnostics on any actionable issue.
   - Verified non-secret identifiers and test fixtures are allowlisted in `ALLOWED_SECURITY`, and browser-script-only noise (`orphaned`, `test_coverage`, `stale_exclude`) is filtered in `IGNORED_JS_DETECTORS`.
3. **CI (`.github/workflows/ci.yml`)** — Runs on `macos-15` for every push and PR to `main`:
   - Runs `CI=true scripts/check.sh --all`.
   - On PRs, runs a diff-scoped `desloppify` ratchet (`--profile ci`) against the base SHA and fails only on *new* T3/T4 issues introduced in changed `Sources/**/*.swift` or `Sources/MarginsShared/Resources/Editor/*.js` files.

### Fixing gate findings

When a gate fails, fix the reported items directly—split files over 500 LOC, extract helpers to lower function length or cyclomatic complexity, deduplicate boilerplate, group flat directories, or add verified false-positive test fixtures to `ALLOWED_SECURITY` in `scripts/check-slop.sh`—then re-run `scripts/check-slop.sh` and `scripts/check.sh --all`.

## Architecture & Domain-Extension Layout

Keep large coordinators split by cohesive domain extensions rather than growing monolithic files:

- **`AppState` (`Sources/MarginsShared/State/` + macOS-only extensions in `Sources/Margins/State/`)**
  - `AppState.swift` — core `@Observable` state, initialization, zoom, preferences
  - `AppState+Providers.swift` — model provider discovery, selection, and configuration
  - `AppState+Project.swift` / `AppState+MacProject.swift` — project folder, git status, and workspace metadata
  - `AppState+Files.swift` / `AppState+MacFiles.swift` — file loading, saving, external reload, and document switching
  - `AppState+Agent.swift` / `AppState+AgentLifecycle.swift` — agent turns, selection threads, diffs, and review actions
  - `AppState+CloudAgents.swift` / `AppState+AmpCloud.swift` — Copilot Cloud and Amp Cloud runs
  - `AppState+Theme.swift`, `AppState+Zen.swift`, `AppState+SemanticZoom.swift`, `AppState+SemanticZoomActions.swift` — presentation modes
- **SwiftUI views (`Sources/Margins/Views/` and `Sources/MarginsIPad/`)** — split by feature (`ContentView.swift`, `IntentPane.swift`, `CloudIntentViews.swift`, `SettingsView.swift`, `HistoryView.swift`, `SemanticZoomViews.swift`, etc.)
- **`SyncEngine` (`Sources/MarginsCore/Sync/`)**
  - `SyncEngine.swift` — sync lifecycle, scheduling, state, and error handling
  - `SyncEngine+Reconciliation.swift` — pull/push reconciliation, conflict handling, change coalescing
  - `SyncEngine+Files.swift` — local file I/O and Markdown serialization helpers
- **Embedded editor (`Sources/MarginsShared/Resources/Editor/`)**
  - Loaded via `<script>` tags in `editor.html` (`live-apps.js`, `annotations-align.js`, `annotations.js`, `tracked-diff.js`, `editor-dom.js`, `editor-links-media.js`, `editor-find-keys.js`, `editor-threads-outline.js`, `editor.js`, `annotations-ui.js`, `formatting.js`, `theme.js`, `zen.js`, `semantic-zoom.js`) with zero npm runtime dependencies. Keep them plain browser scripts.

## Structural Guardrails

- Keep production files under **500 LOC** and functions under **80 LOC** (existing legacy functions are ratcheted at their current size in `scripts/slop-check.py` and must not grow).
- Decompose complex functions before exceeding cyclomatic complexity or nesting limits (`.swiftlint.yml`, `eslint.config.mjs`).
- Never leave empty `catch` blocks in editor scripts — log or handle errors explicitly.
- Do not leave stray `print(` / `debugPrint(` in `Sources/Margins`, `Sources/MarginsShared`, `Sources/MarginsIPad`, or `Sources/MarginsCore`, or `console.log` / `debugger` in `Sources/MarginsShared/Resources/Editor/*.js`.

## Optional Local Git Hooks

Enable the repo's opt-in git hooks locally with:

```sh
git config core.hooksPath .githooks
```

This activates two hooks:

- **`.githooks/pre-commit`**: runs `scripts/check.sh --staged` (fast < 2s hygiene and lint check on staged files).
- **`.githooks/pre-push`**: runs `scripts/check-slop.sh` (full-repo `desloppify` gate before pushing).
