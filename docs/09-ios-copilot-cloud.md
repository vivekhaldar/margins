# iOS companion: Copilot Cloud over the GitHub REST API

Status: **plan**, not yet implemented.

This doc describes how Margins becomes an iPad and iPhone app ("Option A: iOS companion"), with **Copilot Cloud called directly over GitHub's REST API** as its first agent backend. It is written as a task list that can be landed as a series of small PRs.

## Why this shape

iOS apps cannot launch child processes. Everything in Margins that shells out therefore cannot run on iOS:

| Code | Runs | iOS |
| --- | --- | --- |
| `ProcessRunner`, `ACPProvider`, `CLIProviders` | `copilot --acp`, `codex exec`, `claude -p` | ✗ |
| `CopilotCloudClient` (via `ProcessCloudCommandRunner`) | `gh api …`, `gh agent-task view …`, `gh auth status`, `gh repo view` | ✗ today, ✓ after this plan |
| `AmpCloudClient`, `AmpCredentialProvider` | `amp …`, `pass show …` | ✗ |
| `ProjectChanges` | `git …` | ✗ |
| `GoogleOAuth` loopback server | binds `127.0.0.1` | needs `ASWebAuthenticationSession` |
| `OpenAICompatibleProvider` | HTTP | ✓ |

Copilot Cloud is the best first agent for iOS:

- Its main operations are already REST calls. `CopilotCloudClient` runs `gh api` against `agents/repos/{owner}/{repo}/tasks` (create, list, fetch). Replacing `gh api` with `URLSession` plus a GitHub token is mechanical.
- It uses the subscription the user already has (Copilot), with GitHub's own sign-in.
- The app-side flow already exists and is process-agnostic: task state transitions (`CloudTaskLifecycle`), result insertion (`CloudInsertionPlan`), PR decision (`CloudPRDecider`, which is HTTP-only), cards (`CloudIntentViews`), and polling (`AppState+CloudAgents`).

The non-goals for the iOS app are local CLI agents, project folders, "Full agent" tools, command permission prompts, git change lists, and Amp Cloud. Mac behavior is unchanged except that, once the REST transport exists, it can be offered on the Mac too (useful when `gh` is not installed and for testing).

## Open questions to resolve first (spikes)

These decide details of later tasks. Do them before writing production code.

**S1. Where does the run's answer come from without `gh agent-task`?**
Today `collectCloudOutputs` gets the final answer from the session log (`fetchSessionLog` → `CloudTaskFormatter.extractSummary`) and the PR URL from `fetchSessionMetadata`. Both go through `gh agent-task view`, which talks to the Copilot API host (`/agents/sessions/{id}` and `/agents/sessions/{id}/logs`) with the `gh`-specific `Copilot-Integration-Id: copilot-4-cli` header. A third-party app should not reuse another client's integration ID, and those endpoints are not documented as public. Check, in order:
1. Does `GET /agents/repos/{owner}/{repo}/tasks/{id}` (public REST) expose the final message, session state, completion time, or PR URL? Record the full payload shape.
2. Is there a documented, public endpoint for session logs usable with a standard GitHub OAuth token and no integration ID?
3. If neither works, choose a fallback:
   - **PR-mode tasks:** read the result from the pull request (`GET /repos/{owner}/{repo}/pulls/{n}` body, `…/pulls/{n}/files` patch for the target `.md` file), found via the task's PR link or by searching the agent's branch.
   - **Read-only tasks:** change the read-only guardrail (`CopilotCloudClient.readOnlyGuardrail`) for REST-mode runs so the agent posts its final answer somewhere reachable over REST, such as a comment on a tracking issue or a PR description. Pick whichever the agent supports without opening a PR.
   - **Minimum viable:** show state transitions and an "Open on GitHub" link without inline results, then add results in a later task.

**S2. Authentication.**
- Confirm which token types the agent-tasks endpoints accept: a classic OAuth App user token (scopes?) or a GitHub App user-to-server token (which permissions?).
- Recommended: register a **GitHub OAuth App** (or GitHub App) for Margins with **device flow** enabled. Device flow needs only a client ID shipped in the app, with no client secret and no redirect server, and works the same on macOS and iOS.
- Record the minimum scopes or permissions needed for: create/list/get agent tasks, `GET /user`, `GET /user/repos`, `GET /repos/{owner}/{repo}`, and reading PRs.
- Check whether organization policies (OAuth app access restrictions, Copilot coding agent policy) block third-party tokens, and what error the API returns, so the UI can explain it.

**S3. Rate limits and polling.** Confirm rate-limit headers on agent-task endpoints and pick a polling interval and back-off that keeps several concurrent tasks well under the limit. Respect `Retry-After` and `X-RateLimit-Reset`.

**S4. App Store review.** Confirm that a client for a user's own GitHub Copilot subscription, with GitHub sign-in and no in-app purchase, raises no review issues. Margins is not reselling access.

Write the results into this doc (replace this section with "Findings") before starting Phase 1.

## Phase 1: REST transport for Copilot Cloud (macOS, no iOS yet)

Goal: `CopilotCloudClient` works with either `gh` or a direct HTTP transport, fully self-tested, shippable on the Mac behind a setting.

**1.1 Introduce a transport seam.**
- Add `protocol CopilotCloudTransport: Sendable` in `MarginsCore/Providers/` with one method per operation the client needs today: `authStatus()`, `repoInfo(for:)`, `createTask(repo:payloadJSON:)`, `listTasks(repo:perPage:)`, `fetchTask(repo:id:)`, `viewerID()`, `sessionLog(repo:sessionID:)`, `sessionMetadata(repo:sessionID:)`, and optionally `followSessionLog`.
- Each method returns raw response `Data` and status, or a typed error. Parsing stays in `CopilotCloudClient`.
- Keep validation (`validateRepo`, `validateIdentifier`), prompt packaging (`packagePrompt`, `buildStartPayload`), recovery after ambiguous POSTs (`recoverSubmittedTask`, `recoveryCandidates`), and all `parse*` helpers in `CopilotCloudClient`, shared by both transports.
- Acceptance: no behavior change on the Mac. Existing self-tests pass.

**1.2 Move the `gh` code into `GHCLICopilotCloudTransport`.**
- Move today's `runner.run(gh, …)` calls behind the protocol, keeping `CloudCommandRunner` injection so existing tests still use a fake runner.
- `repoInfo(for: projectURL)` stays CLI-only. The REST transport takes `owner/repo` instead (see 1.4).
- Keep the file under 500 LOC. `CopilotCloudClient.swift` should shrink.

**1.3 Add `GitHubRESTCopilotCloudTransport`.**
- Uses `URLSession`, base URL `https://api.github.com` (configurable for tests and GHES later), and headers `Accept: application/vnd.github+json`, `X-GitHub-Api-Version`, an `Authorization` header carrying the user's OAuth token, and `User-Agent: Margins`.
- Token comes from an injected `GitHubTokenProvider` (see 1.5). On `401`, refresh once (GitHub App tokens) or report not authenticated.
- Map HTTP failures to `CopilotCloudError` with the same user-facing detail the `gh` path shows today. GitHub's `400 upstream_invalid_argument` for a bad model ID must still show GitHub's message on the card.
- `sessionLog` and `sessionMetadata` follow the S1 outcome. If there is no public endpoint, return a typed "not available over REST" error that the app handles (see 1.6).
- Respect rate-limit headers (S3).
- Never log the token. Redact `Authorization` from any error detail.

**1.4 Resolve repos over REST.**
- `repoInfo(repo:)` → `GET /repos/{owner}/{repo}` → `CloudRepoInfo(repo: full_name, defaultBranch: default_branch)`. Add a parser next to `parseRepoInfo`, which today parses `gh repo view` GraphQL-shaped JSON.
- `listRepos()` → `GET /user/repos?sort=pushed&per_page=50` for an iOS repo picker. Paginate via the `Link` header.

**1.5 GitHub sign-in (device flow) and token storage.**
- `GitHubDeviceFlow` in `MarginsCore`:
  - `POST https://github.com/login/device/code` with the client ID and scopes.
  - Poll `POST https://github.com/login/oauth/access_token`, honoring `interval` and `slow_down`, and stopping on `expired_token` and `access_denied`.
  - Pure request/response parsing, self-tested with canned payloads.
- `GitHubTokenProvider` stores the token (and refresh token and expiry, for GitHub App tokens) in the Keychain under a new account such as `githubCopilotCloudToken`.
  - Reuse `Keychain`, but store JSON, as `KeychainTokenStore` does for Google.
  - On iOS, set `kSecAttrAccessible` to `afterFirstUnlock` so background refreshes work.
- Client ID goes in `Info.plist` (`MarginsGitHubClientID`), mirroring `MarginsGoogleClientID`. Releases bundle it. Dev builds can set it in Settings.
- Sign out deletes the Keychain item. Also revoke the token through the OAuth app's grant-revocation endpoint (needs a client secret, so on device just delete it and link to github.com/settings/applications).

**1.6 App wiring on the Mac.**
- Settings → Providers → Copilot Cloud gets a **Connection** picker: *GitHub CLI (`gh`)* (default, current behavior) or *Sign in with GitHub*, plus the device-flow UI: show the user code, a **Copy code & open github.com/login/device** button, a status line, and **Sign out**.
- `refreshCopilotCloudContext` uses `authStatus()` from whichever transport is selected. With REST, there is no project folder requirement: the repo comes from the document's saved cloud repo or the picker.
- `followCloudSessionLog` and `collectCloudOutputs` degrade gracefully when logs are unavailable (S1 fallback). Cards show state, model, PR link, and "Open on GitHub". Result insertion uses the S1 result source.
- Acceptance: on a Mac without `gh`, a user can sign in with GitHub, launch a composer task and a selection-thread task, see state updates, and get the result inserted as tracked changes (or open it on GitHub if S1 found no inline source).

**1.7 Tests (`Tests/MarginsSelfTest`).**
- A fake `CopilotCloudTransport` exercising `CopilotCloudClient` end to end: start, ambiguous POST recovery, list, fetch, and error mapping.
- REST transport tests use a closure-injected HTTP layer (`(URLRequest) async throws -> (Data, HTTPURLResponse)`), so no network is needed. Cover headers, the `400`, `401`, `403`, `404`, and `422` mappings, rate-limit back-off, and `Link` pagination.
- Device-flow parser tests: `authorization_pending`, `slow_down`, `expired_token`, `access_denied`, and success.
- Token redaction test.

**1.8 Docs.** Update `docs/03-model-providers.md` (Cloud mode section) and the README provider table: Copilot Cloud can use `gh` or GitHub sign-in.

## Phase 2: Make the core build for iOS

Goal: a portable core that compiles for iOS Simulator, with macOS-only code isolated.

**2.1 Platforms.** Add `.iOS(.v17)` to `Package.swift` `platforms`.

**2.2 Split `MarginsCore`.**
- **Portable (`MarginsCore`):** `Document`, `EditPlan`, `Annotations`, `PromptBuilder`, `SemanticZoom*`, `MarkdownExporter`, `Theme*`, `FontPreferences`, `Assets`, `AgentTarget`, `AgentNotificationEngine`, `Providers/Agent.swift`, `ModelProvider`, `OpenAICompatibleProvider`, `CloudPRDecider`, `CopilotCloud*` (client, models, lifecycle, log formatter), the REST transport, device flow, `Sync/*` except the loopback server, and `YouTube`.
- **macOS-only (new target `MarginsMacCore`, or `#if os(macOS)` where a split is not worth it):** `ProcessRunner`, `ACPProvider`, `CLIProviders`, `ProjectChanges`, `FileChangeWatcher` (check), `ProjectFolderStore`, `GHCLICopilotCloudTransport`, `Amp*`, and the `GoogleOAuth` loopback server.
- `MarginsCLI` and the Mac app depend on both.
- Acceptance: `swift build` works for macOS, and `xcodebuild -scheme MarginsCore -destination 'generic/platform=iOS Simulator' build` succeeds.

**2.3 Fix iOS compile issues in the portable core.** Expect Foundation and Security differences:
- Remove `Process` and `ProcessInfo` environment assumptions.
- File locations: no `~/Library/Application Support` literals; use `FileManager` URLs.
- Keychain query attributes.
- Replace each `#if canImport(AppKit)` with a platform-neutral abstraction or move it to macOS-only code.

**2.4 Google Drive OAuth on iOS.** Add an `ASWebAuthenticationSession`-based authorizer behind the same interface as the loopback flow, with an iOS OAuth client ID and a custom URL scheme. `SyncEngine` itself should not change.

**2.5 CI.** Add an iOS Simulator build of the portable core to `scripts/check.sh` (macOS only, skipped elsewhere) and therefore to CI. Run `MarginsSelfTest` logic on macOS as today.

## Phase 3: iPad app (MVP)

Goal: open, edit, and review `.margins` documents on iPad, with Copilot Cloud (REST) and OpenAI-compatible providers.

**3.1 App target.** Add an Xcode project (`Margins-iOS`) that depends on the package, with bundle ID, signing, `Info.plist` keys (`MarginsGitHubClientID`, Google iOS client ID, URL scheme), and the `Editor` and `Themes` resources copied from `Sources/Margins/Resources`. Share the resource folder instead of duplicating it.

**3.2 Shared UI code.** Decide which `Sources/Margins` views compile for both platforms. Move platform-neutral SwiftUI (`IntentPane`, `CloudIntentViews`, `HistoryView`, `SemanticZoomViews`, `AgentMenu`, theme environment) into a shared module or a folder compiled into both targets. Keep the `@StateObject private var … = Local(…)` convention (`LocalState.swift`).

**3.3 Editor host.**
- Add a `UIViewRepresentable` `EditorView` that uses the same `EditorBridge` message handlers and loads the same `editor.html`.
- Split `EditorBridge` so the WKWebView delegate and message plumbing are shared and only view creation is platform-specific.

**3.4 Touch adaptations in editor JS** (plain browser scripts, no new dependencies):
- Larger ✓ / ✕ / 💬 targets on coarse pointers (`@media (pointer: coarse)`).
- An **Ask** action in the selection menu, bridged to the existing ⌘J path.
- Multi-select of changes through a selection mode instead of ⌘-click.
- Keep the A/R/X keys for hardware keyboards.
- Check `contenteditable` caret and selection behavior and the virtual keyboard's effect on scrolling.
- Respect file and function size limits (`scripts/slop-check.py`, `eslint.config.mjs`).

**3.5 Replace AppKit-only code paths.**
- `NSOpenPanel` → `.fileImporter`, or a `DocumentGroup` with a `.margins` UTType.
- `NSWorkspace` "reveal" → remove or open in Files.
- `NSPasteboard` → `UIPasteboard`.
- `SplitResizeHandle` → `NavigationSplitView`.
- `DocumentWindows` and `WindowSession` → iPadOS scenes and scene restoration.
- `SidebarMaterial` → SwiftUI materials.
- Themes folder → app Documents (visible in Files).
- `AgentNotifications` → `UserNotifications`.

**3.6 Agent menu on iOS.** Show only providers whose transports exist on the platform: Copilot Cloud (REST) and OpenAI-compatible. Hide local CLI agents, Amp, the project folder, and tool levels. `AgentTarget` persistence must tolerate documents last used with a Mac-only agent: fall back to Copilot Cloud and show a one-line notice.

**3.7 Repo selection.** Cloud runs need `owner/repo` and a base branch. On iOS there is no project folder, so offer:
- a repo picker (from 1.4),
- a per-document saved repo (already stored in the cloud run options),
- the default branch from the repo info.

**3.8 Background behavior.**
- Polling runs while the app is in the foreground.
- On background, save state and schedule a `BGAppRefreshTask` to check active tasks and post a local notification when one completes.
- On foreground, `pollActiveCloudTasksImmediately(trigger:)` reconciles, as it does after the Mac wakes from sleep.

**3.9 Storage and sync.** Documents live in the app's Documents folder (visible in Files). Google Drive sync works through 2.4, so the Mac and iPad share a library.

**3.10 Acceptance (iPad).**
- Sign in with GitHub.
- Open a synced document.
- Run a composer instruction and a selection thread through Copilot Cloud.
- Review the result as tracked changes with touch.
- Accept or reject, and see the change on the Mac after sync.

## Phase 4: iPhone layout

- Single column: the document is the main view, instructions live in a bottom sheet, and the composer sits above the keyboard.
- "Next change" review flow: swipe to accept or reject, tap for 💬 refine.
- Outline as a scrubber, Zen mode on by default for reading, the Size control in a menu, and interface zoom replaced by Dynamic Type.

## Phase 5: Release

- App Store Connect setup, privacy nutrition labels (GitHub token and Google token, stored on device only), and a review notes account.
- TestFlight beta.
- README: an iOS section with features and limitations (no local agents, no project folders).

## Task checklist

**Spikes**
- [ ] S1 Result source without `gh agent-task` (task payload, public log endpoint, or PR/comment fallback)
- [ ] S2 Token type, scopes, device flow, org-policy errors
- [ ] S3 Rate limits and polling interval
- [ ] S4 App Store review constraints
- [ ] Record findings in this doc

**Phase 1: REST transport (macOS)**
- [ ] 1.1 `CopilotCloudTransport` protocol; client keeps parsing, validation, and recovery
- [ ] 1.2 `GHCLICopilotCloudTransport` (existing behavior)
- [ ] 1.3 `GitHubRESTCopilotCloudTransport` (URLSession, headers, error mapping, rate limits, redaction)
- [ ] 1.4 REST repo info and repo list
- [ ] 1.5 Device flow, Keychain token provider, `MarginsGitHubClientID`
- [ ] 1.6 Settings connection picker and sign-in UI; graceful handling of missing logs
- [ ] 1.7 Self-tests (fake transport, REST via injected HTTP, device flow, redaction)
- [ ] 1.8 Docs: model providers and README

**Phase 2: Portable core**
- [ ] 2.1 `.iOS(.v17)` platform
- [ ] 2.2 Split `MarginsCore` / `MarginsMacCore`
- [ ] 2.3 Fix iOS compile issues
- [ ] 2.4 Google OAuth through `ASWebAuthenticationSession`
- [ ] 2.5 iOS Simulator build in `scripts/check.sh` and CI

**Phase 3: iPad MVP**
- [ ] 3.1 Xcode iOS app target and shared resources
- [ ] 3.2 Shared SwiftUI views
- [ ] 3.3 `UIViewRepresentable` editor host and shared `EditorBridge`
- [ ] 3.4 Touch adaptations in editor JS
- [ ] 3.5 Replace AppKit-only code paths
- [ ] 3.6 Platform-filtered agent menu and fallback for Mac-only agents
- [ ] 3.7 Repo picker and per-document repo
- [ ] 3.8 Background refresh and notifications
- [ ] 3.9 Files-visible storage and Drive sync
- [ ] 3.10 iPad acceptance pass

**Phase 4: iPhone**
- [ ] Single-column layout, bottom-sheet instructions, swipe review, Dynamic Type

**Phase 5: Release**
- [ ] App Store Connect, privacy labels, TestFlight, README iOS section

## Risks

- **No public log or result endpoint (S1).** Inline results on iOS may need the PR or comment fallback, or may ship later than task launch and status.
- **Organization policy.** Orgs that restrict third-party OAuth apps or the Copilot coding agent will block REST mode. Surface GitHub's error clearly and link to the org's settings.
- **Editor on touch.** `contenteditable` selection on iOS is the largest UX unknown. Prototype 3.3 and 3.4 early, possibly in parallel with Phase 1.
- **Code-size limits.** The 500 LOC per file and 80 LOC per function gates apply. Split by domain extensions (`AppState+…`) as on the Mac.
