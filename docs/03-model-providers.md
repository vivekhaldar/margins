# 3. Model providers (ADR)

**Status:** accepted · **Context:** a native Mac app that should run on the model access the user *already pays for* (GitHub Copilot, ChatGPT, Claude), not only on metered API keys.

## Requirements

1. Use a **GitHub Copilot** subscription.
2. Use a **ChatGPT** (Plus/Pro/Team) subscription.
3. Ideally others too (Claude Pro/Max, local models, plain API keys).
4. Don't harvest, store or proxy the user's subscription credentials. Use them only the way the vendor intends.
5. ~~Don't give the model tools.~~ *Revised:* let the backend be a **full agent** that can reason and call tools (web, files, shell), within a policy the user picks. Its final output is still a structured edit plan. See [Agent mode](#agent-mode-revision).
6. Be fast enough for an interactive loop.

## Options considered

| Option | Verdict |
|---|---|
| Call the vendors' HTTP APIs with API keys | Supported as a fallback, but **doesn't use subscriptions**, which was the main ask. |
| Reuse OAuth tokens that the official CLIs keep in their config dirs and call private endpoints | **Rejected.** Brittle, likely violates ToS, and means handling credentials Margins shouldn't touch. |
| Copilot SDK | No Swift binding. It wraps the same CLI anyway. |
| **Drive each vendor's official CLI as a subprocess** | **Chosen.** The CLI owns login, token refresh, entitlement checks and model availability. Margins only sends prompts and reads output. |

## Decision

A small `ModelProvider` protocol (`listModels()`, `complete(request)`) with four implementations:

### GitHub Copilot: Agent Client Protocol (ACP)

`copilot --acp --disable-builtin-mcps` speaks [ACP](https://agentclientprotocol.com) (JSON-RPC 2.0 over stdio). Margins:

- starts one long-lived process per provider, in a scratch working directory;
- calls `initialize` advertising **no** client capabilities (`fs.readTextFile/writeTextFile: false`, `terminal: false`), so the agent uses its own built-in tools rather than asking Margins to do file or terminal work;
- creates a session per request (`session/new`, about 0.5 s the first time and ~0 s after that) with `cwd` set to the document's agent workspace, optionally `session/set_model`, then `session/prompt`;
- collects `agent_message_chunk` updates, streams `tool_call` / `tool_call_update` to the UI, and answers `session/request_permission` according to the tool policy, asking the user if the policy says so.

`session/new` also returns the list of models your Copilot plan allows (Claude, GPT, Gemini… with premium-request multipliers), which feeds the model picker. ACP is an open protocol, so other ACP agents (Gemini CLI, etc.) are an easy extension.

### ChatGPT: Codex CLI

`codex exec --json --output-schema <schema> --ephemeral <policy args> --skip-git-repo-check -C <workspace> -c model_reasoning_effort="medium" [-m model] -`

`codex login` with a ChatGPT account means the request runs on the ChatGPT plan. `--output-schema` makes the model return JSON matching Margins' edit-plan schema. Margins reads the final `agent_message` item from the JSONL stream and turns `command_execution`, `web_search`, `file_change` and `mcp_tool_call` items into live tool activity. Codex never asks for permission: its OS sandbox enforces the policy.

### Claude: Claude Code CLI

`claude -p --output-format stream-json --verbose --json-schema <schema> --system-prompt <…> <policy args> [--model]`

`claude /login` with a Claude Pro/Max account uses that plan. Print mode can't prompt for permission, so the policy pre-approves a fixed tool list (`--allowedTools … --permission-mode dontAsk`). Anything else is refused.

### Any configured model: pi coding agent

`pi -p --mode json --no-session --system-prompt <…> <policy args> [--thinking <level>] [--model provider/id]`, prompt on stdin.

[pi](https://www.npmjs.com/package/@earendil-works/pi-coding-agent) reads providers, endpoints and keys from `~/.pi/agent/models.json` (an `apiKey` starting with `!` is a shell command, so it can read the same Keychain item Margins uses for an OpenAI-compatible provider). The model picker lists `pi --list-models` as `provider/id`. pi has no structured-output flag, so the schema is enforced by the system prompt and the edit-plan retry. It has no sandbox, no permission callback and no web tools.

### Cloud mode: Copilot Cloud or Amp remote orbs

The composer's **Cloud** target has a backend picker. *Copilot* submits a GitHub Copilot coding-agent task through `gh`. *Amp* runs a remote orb against a GitHub project (`owner/repo`, pushed code only):

`amp -ox --project <owner/repo> --stream-json --no-archive-after-execute` (prompt on stdin)

Margins reads the NDJSON stream: the init event carries the thread ID (`T-…`), assistant and tool events become the run log, and the final `result` becomes the answer. Selection-thread follow-ups continue the same thread with `amp threads continue <T-…> -ox --stream-json`. **Detached** mode (`amp -ox --project <owner/repo>`) only records the thread link and returns; follow the run on ampcode.com. If the stream drops or Margins quits mid-run, the turn shows *Outcome unknown* with its thread link, since Margins can't reattach.

The API key comes from `pass show AMPCODE/API_KEY` (first line), falling back to `AMP_API_KEY`. It is fetched only when you launch a turn or press Recheck, cached in memory, passed only through the `amp` child's environment, and redacted from logs and errors. Local execution is unchanged.

Copilot Cloud uses GitHub's default model unless you pick one in the **Agent** menu, the composer's run options, or **Settings → Providers → Copilot Cloud → Default model**. Margins sends the short model ID (for example `claude-sonnet-5.5`) as `model` in `POST /agents/repos/{owner}/{repo}/tasks` and omits it for the default. GitHub has no API that lists cloud models, so Margins ships a curated list of verified IDs and also accepts a custom ID in Settings. Which IDs work depends on your Copilot plan and organization policy. If GitHub rejects an ID (it returns HTTP `400` with `upstream_invalid_argument`), the launch fails and the card shows GitHub's error. Task cards show the model GitHub reports in `sessions[].model`.

Copilot's `create_pull_request` is fixed when the task is created, and a PR-enabled task opens a draft PR right away, even if the run changes nothing. So Margins decides it before submitting, using **Settings → Providers → Copilot Cloud → Pull requests**:

- *Always* opens a PR for every task.
- *Never* opens no PRs.
- *Auto* (the default) asks a **decision model** once per task, before launch, through `CloudPRDecider` (in `MarginsCore`). There is no keyword matching: the model reads the instruction, where it was launched (composer, selection thread or ⌘↩ paragraph prompt) and the document excerpt, and returns `{"create_pull_request": bool, "reason": "…"}` as strict JSON.
  - Configure a dedicated endpoint under **Decision model** (base URL defaulting to `https://api.openai.com/v1`, model ID, and API key in the macOS **Keychain**), or leave it blank to automatically reuse your first enabled OpenAI-compatible provider. **Test decision** sends a sample instruction.
  - The call is capped at 15 seconds. If no model is configured or the call fails, the launch still goes ahead using the context default: the composer opens a PR, while selection threads and paragraph prompts run read-only.

Read-only tasks get a guardrail appended to the prompt. Each Copilot task card shows **PR** or **Read-only**; hover over it to see the model's reason, or why the default was used. The old *Open PR by default* setting is not migrated, so existing users start on *Auto*.

### Anything else: OpenAI-compatible HTTP

Base URL + optional API key (stored in the macOS **Keychain**) + model. This covers OpenAI/Azure/OpenRouter API keys and **local** servers such as Ollama (`http://localhost:11434/v1`) and LM Studio with no key.

## The contract: edit plans, not documents

Every provider gets the same prompt and must return a JSON **edit plan**:

```json
{
  "slug": "add summary at top",
  "summary": "Added a short summary section after the title.",
  "notes": ["Summary restates existing content only."],
  "edits": [
    { "op": "insertAfter", "blockId": "b0", "html": "<h2>Summary</h2><p>…</p>" }
  ]
}
```

`op` is `replace | insertAfter | delete`; `blockId` refers to the `data-bid` of a top-level block (`"^"` = start of the document). Block-level edits are small, robust to model sloppiness, and map one-to-one onto tracked changes. The parser is tolerant: it strips code fences and prose around the JSON, and retries once with the parse error if the JSON is invalid.

## Agent mode (revision)

The first version deliberately gave the model no tools. In practice that was too limiting: asked to "summarize this YouTube video", the agent could only apologize. So the backend became a full agent, and the user chooses how much it may do:

| Policy | Copilot (ACP) | Codex | Claude | pi |
|---|---|---|---|---|
| **Off** | every permission request rejected | `-s read-only`, `web_search="disabled"` | `--tools ""` | `--no-tools` |
| **Research** (default) | fetch / search / read auto-allowed; execute / edit / delete → **inline Allow/Deny prompt** | `-s read-only`, `web_search="live"` | `WebFetch, WebSearch, Read, Grep, Glob` | `--tools read,grep,find,ls --no-mcp` |
| **Full agent** | everything allowed | `-s workspace-write`, network on, live search | + `Bash, Write, Edit` | + `bash, edit, write` |
| **Unrestricted** | everything allowed; prompt permits work outside the workspace | `-s danger-full-access`, live search | + `Bash, Write, Edit`, `--dangerously-skip-permissions --add-dir ~` | same as Full agent (no sandbox) |

Design points:

- **The output contract doesn't change.** However much the agent explores, its *final* message must be the edit-plan JSON. Narration before tool calls is shown as "thinking", not parsed. If the final JSON is malformed, the retry asks for a **reformat only** (tools off), so the research isn't repeated.
- **One workspace per document** (`~/Library/Application Support/Margins/Workspaces/<doc-id>/`). Downloads and scratch scripts persist between instructions on the same document and never land next to your files.
- **Visible and stoppable.** Tool calls stream onto the instruction card. Stop (⌘.) cancels the run (ACP `session/cancel`, or the subprocess is terminated).
- **Project folder.** A document can point the agent at the author's project instead of its scratch workspace (`AgentContext.project`). The same policies apply; only the cwd and the prompt change. To write code, use *Full agent*: Codex's `workspace-write` sandbox then covers the project, and Claude gets `Write`/`Edit`/`Bash`. In *Research*, Copilot asks before each write and the other two can only read, so the prompt tells the agent to say so and suggest Full agent.
- **Unrestricted** was added after a real request ("install herdr in my home dir and register my VPS") hit the Full-agent sandbox: Codex's `workspace-write` can't write to `~/.local` or `~/.config`, and the prompt forbade it anyway. Full agent now tells the author to switch to Unrestricted when a task needs that, rather than just failing.
- **Security.** Codex has the strongest guarantee (OS sandbox). Copilot relies on its permission protocol, which Margins answers per policy. Claude relies on its allow-list. In *Full agent*, commands can still reach outside the workspace on Copilot and Claude, so use it deliberately.

**Margins-side sources.** Some content is hard for any agent to reach. YouTube is the clearest case: the watch page has no transcript in its HTML, web search doesn't index captions, and Codex's Research sandbox blocks network commands, so agents ended up "summarizing" the video description. Margins now fetches YouTube transcripts natively, before the model runs, and passes them in as source material. This works for every provider, even with tools off. With the transcript provided, Codex in Research mode wrote a full, linked summary of the talk in ~30 s.

Measured before that change, on "populate doc with summary of <a YouTube talk>": Copilot (Research) fetched the page, asked to run `curl`/`pip`, found no transcript and wrote the summary from the description in ~15 s. Codex (Full) ran searches and commands, found a transcript of the same talk and wrote a detailed summary in ~65 s.

## Measured (M-series Mac, this prototype)

| Provider / model | Typical edit-plan latency |
|---|---|
| Copilot / claude-haiku-5.5 | ~4 s |
| Copilot / claude-sonnet-5.5 (Copilot default) | ~25–30 s for a full first draft |
| Codex / gpt-6.1-sol (medium effort) | ~9 s |

A fast model is plenty for most refinements; switch models per instruction from the toolbar.

## Consequences

- ✅ Uses the subscriptions people already have. Margins never handles their tokens.
- ✅ Each vendor's own CLI keeps entitlement, quota and model lists correct.
- ✅ Tools are opt-in by level, and the default (*Research*) asks before anything that changes state.
- ⚠️ Agent runs are slower and costlier than one-shot edits. Switch to *Off* for quick rewrites.
- ⚠️ Requires the CLIs to be installed and logged in. Settings shows the detected path, and *Test connection* reports problems.
- ⚠️ CLI flags change between versions; each provider is a small adapter that is easy to update.
- ⚠️ Not sandboxed for the Mac App Store (spawning user-installed binaries). That's acceptable for a personal tool. See the [roadmap](05-roadmap.md).
