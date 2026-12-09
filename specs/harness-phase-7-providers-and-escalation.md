# Specification

**Title:** Harness modernization, Phase 7: model providers and escalation (a provider abstraction in the registry, provider chains per agent, spend limits, a per-target opt-in for data that leaves the machine, standalone use without Claude Code)
**Status:** Revision 1 (2026-12-03), owner decisions D-701 to D-716; ready for implementation once merged. The owner accepted every recommendation ("Accept all"): D-701 to D-712 decide OQ-701 to OQ-712 of the same number; D-713 to D-716 are new (from the review's F-12, its "missing decisions" and F-26). The independent review `docs/audits/2026-12-03-phase7-spec-review.md` (branch `claude/blissful-rhodes-5412a1`, commit `fa4e498`; F-01 to F-26: 1 blocker, 9 major, 9 minor, 7 nits) is applied here. Requirements marked "(D-7nn)" follow that decision. Revision 1 notes: `docs/audits/2026-12-03-phase7-spec-rev1-notes.md`. Next: the owner edits the roadmap (D-708, a precondition of package A), merges this revision into master and tags `phase7-base` on that merge commit, then package A.
**Revisions:** Revision 0 (`9b0d944`, 2026-12-03): the draft with OQ-701 to OQ-712 open. Revision 1 (this, 2026-12-03): the owner decisions, the review findings, a recheck of the external facts that changed.
**Applies to:** AI-Dev-Harness master `6376082` (tag `phase6-done` is an ancestor; the Phase 6 follow-ups are merged) plus Revision 0 of this spec (`9b0d944`).
**IDs:** `FR-7nn`, `NFR-7nn`, `AC-7nn`, `D-7nn` (owner decisions), `OQ-7nn` (all closed), `RK-7nn`, `A-7nn`. XR-nn, O-nn, R-nn and Q-nn are `docs/roadmap/modernization-roadmap.md`; "Phase 1 FR-1nn" is `specs/harness-phase-1-config-registry.md`; "Phase 2 FR-2nn" is `specs/harness-phase-2-shared-engine.md`; "Phase 3 FR-3nn" is `specs/harness-phase-3-unified-cli.md`; "Phase 4 FR-4nn", "CC-nn" and "D-4nn" are `specs/harness-phase-4-claude-code-integration.md`; "Phase 5 FR-5nn" and "D-5nn" are `specs/harness-phase-5-developer-proposals.md`; "Phase 6 FR-6nn" and "D-6nn" are `specs/harness-phase-6-controlled-application.md`; "FR-Unn" and "D-Unn" are `specs/harness-usage-report.md`; "DOC-nn" is an external documentation fact listed in Context; "F-nn" is a finding of `docs/audits/2026-12-03-phase7-spec-review.md`.

## Goal

The harness today talks to one kind of model: a local Ollama server, through `/api/generate`. Phase 7 makes it model- and provider-agnostic, and usable without Claude Code:

- **Providers.** The registry names providers of four types (D-701): `ollama` (today's), `openai-compatible` (chat completions: LM Studio, vLLM, the llama.cpp server, OpenAI), `anthropic` (the Claude Messages API) and `claude-cli` (Claude Code in headless mode, `claude -p`, on the user's plan, isolated by FR-705). Every provider is text in, text out, with no tools.
- **Escalation.** The agents of `spec-generate`, `spec-revise` and `develop-generate` may have an ordered chain of profiles (D-706); the reviewer never escalates. The local model is tried first. When it fails in a way the harness measures deterministically (a parse failure, an `invalid` proposal or spec, a timeout, a load error, an empty answer, a provider error), the stage tries the next profile of the chain, automatically and within the opt-in and the spend limits (D-702). Every step is recorded with its provider and model.
- **Nothing about trust changes.** Every model output, local or remote, small model or large, stays an `untrusted-draft`. The harness still never applies anything (Phase 6 FR-601).
- **Guards.** A spend limit per run and per UTC day stops with exit 5 (D-710), counted in a fail-closed ledger. No target content leaves the machine without a per-target opt-in that the owner writes outside every repository (D-705), and every remote call records what was sent. A credential is read only from an environment variable named in the config and is never written anywhere.
- **Standalone use.** A documented flow runs every step from a terminal, with the human in Claude Code's place; the spec says what Claude Code still adds.

Out of scope: a provider with tools, functions, file access or code execution (roadmap `[X]` "local agents with tools", extended here to every provider); MCP servers (`[X]`); streaming transports, for every provider type (roadmap `[O]`, O-10; D-716); harness auto-apply, commit, push or deploy (`[X]`); embeddings or automatic context selection (`[X]`); provider types beyond the four above (Google, Bedrock, Vertex, Azure-specific APIs); a GUI; the secret-content scan of context files (roadmap `[O]`; RK-705 records the gap); changing who may approve or apply (Phase 6).

## Context

**Verified in code at `6376082`** (FACT, read for Revision 0 and confirmed by the independent review, which also read the line numbers):

- **Registry** (`scripts/lib/config.ps1`, `Assert-HarnessRegistryV2` line 123). Top-level sections `ollama`, `defaults`, `profiles`, `agents`. A profile is `{model, contextWindow, timeoutSec, reservedOutputTokens, think, options}`; an agent is `{profile}`. Unknown keys are a warning (`Add-HarnessUnknownKeys`), not an error. A non-loopback `ollama.url` adds the warning `non_loopback_ollama_url` (roadmap R-11). `ollama.maxAttempts` (1 to 5) and `ollama.retryBackoffSec` (0 to 60) drive the engine retries. `defaults.charsPerToken` (0.01 to 10, default 3.5) and `defaults.budgetMode` (`warn` by default, or `enforce`) drive the context budget. `Get-HarnessEffectiveOptions` merges `defaults.options` into every profile and always adds `num_ctx`. v1 files are converted on load (XR-02).
- **Shipped config** (`.ai/config.json`): `schemaVersion` 2, `ollama.url` `http://localhost:11434`, `ollama.maxAttempts` 2, `defaults.options.temperature` 0.2, no `budgetMode` (so `warn`); profiles `fast` (`qwen3.5:9b`), `deep` and `review` (`qwen3.6:35b`), all `contextWindow` 16384, `timeoutSec` 900; agents `spec` -> `fast`, `spec-reviewer` -> `review`, `spec-reviser` -> `deep`, `developer` -> `deep`.
- **Engine** (`scripts/lib/agent-exec.ps1`). `Invoke-AgentModel` (line 899) is the one model call: it checks the context budget (XR-03, `Test-AgentContextBudget` line 248; in `warn` mode an excess is only the warning `budget_exceeded`), checks availability (`/api/tags`), optionally warms up, then posts to `<ollama.url>/api/generate` with a whitelisted body (Phase 2 FR-207: never `tools` or `functions`). It returns `{status ok|error, text, meta, error {category, httpStatus, detail, hint, retryable, attempts}}` and never throws for a model or transport failure. `Invoke-OllamaHttp` (line 512) is the only `Invoke-RestMethod` call; a `-Transport` script block can replace it (Phase 2 FR-204): it takes `-Request {Url, Method, Body, TimeoutSec, Purpose}` (no headers; `Purpose` sets the content type only for `generate` and `warmup`) and returns `{ok, response, httpStatus, failure {exceptionType, webStatus, body}}` (no response headers). Tests inject fake transports this way; `tests\lib\engine-fake-host.ps1` is the existing fake host.
- **Engine categories** (`Get-AgentErrorCategory` line 382): `http_5xx`, `http_4xx`, `timeout`, `transport_unreachable`, `transport_reset`, `transport_other`, `context_budget_exceeded`, `thinking_budget_exhausted`, `empty_response`, `format_invalid`, `model_not_installed`, `model_load_failed`. They come from the HTTP status, the exception type and `WebException.Status`, never from message text, except the three model-load markers of Phase 3 FR-317. Its hints name Ollama ("Ollama rejected the request"); its detail parser accepts only a string `error`; its `-Category` parameter throws for an unknown name. `http_5xx` and `transport_reset` are retried up to `ollama.maxAttempts`; `model_load_failed` has its own schedule (3 attempts, waits 5 s and 15 s). The CLI maps them to run categories (`cli.ps1` line 958, `$script:HarnessCliEngineCategoryMap`): for example `transport_unreachable` -> `ollama_unreachable`, `empty_response` and `thinking_budget_exhausted` -> `empty_output`, `format_invalid` -> `invalid_output_format`.
- **Where the calls happen.** Each agent stage runs a child script that calls `Invoke-AgentModel` once: `spec-generate` -> `run-agent.ps1` (line 150), `spec-review` -> `review-spec.ps1` (line 146), `spec-revise` -> `revise-spec.ps1` (line 134), `develop-generate` -> `propose-change.ps1` (line 194); the CLI names them in `cli.ps1` line 4549. Each script accepts `-Model` and `-Profile`. The CLI learns a child's engine category only by telemetry correlation (Phase 3 FR-307), which is best effort: a telemetry write failure is only a warning. `review-spec.ps1` folds every engine failure into exit 2.
- **Deterministic checks after a call.** `spec-validate` and `revised-validate` run `validate-spec.ps1`: exit 0 pass, 1 structural failure, 3 the spec needs human input (open questions). `spec-review` reads the reviewer's verdict: exit 0 `PASS`, exit 1 `FAIL` (`review_failed`), exit 2 or a missing output file is `stage_failed` (`workflow.ps1` lines 840 to 871). `proposal-parse` (`cli.ps1` line 3100) gives `valid`, `invalid` (`invalid_output_format` when there are parse errors, else `validation_failed`) or `needs_input` (exit 3); it writes `runs\<id>\proposal\raw.md`, `proposal.json` and `files\NN.txt` once per run, and Phase 6 `proposal check` reads that folder.
- **Manifest** (`scripts/lib/run-manifest.schema.json`). Unknown properties are allowed. A stage has `id`, `kind`, `agent`, `attempt`, `status`, `resolution {profile, model, modelSource, timeoutSec}`, `budget`, `callId`, `engineAttempts`, `warnings`, `verdict`, `output`; the invariant check rejects a duplicate stage id plus attempt, and `attempt` is the review round for `spec-review` and the revision for `spec-revise`. `trust` is `untrusted-draft`, `deterministic-check` or `verified-by-command`. The run category enum appears four times (lines 19, 126, 165, 268) and the engine category enum twice (lines 20, 269).
- **Telemetry** (`scripts/lib/telemetry.ps1`, `Write-HarnessModelTelemetry` line 225). One JSONL record per call (XR-05), `schema_version` 2, with `model`, `profile`, `transport` (always `blocking`), `model_called`, `prompt_eval_count`, `eval_count`, `thinking_chars`, `error_category` and the other v2 fields; no provider, no cost. CSV rows go to `logs\model-calls.csv` (v1 header) or `logs\model-calls.v2.csv`; a file whose header differs is not appended to (XR-05). A telemetry write failure never fails a call.
- **Usage report** (`scripts/usage-report.ps1`, spec `specs/harness-usage-report.md`). It treats every record of `logs\model-calls.jsonl` as local work and prices Claude Code transcripts with the owner's table in `.ai/usage-report.json`, which is tracked in git (`prices.models[] {match, input, output, cache_*}` in USD per million tokens, `source_url`, `retrieved` `2026-12-01`; its `notes` say the higher Haiku rates above 100,000 prompt tokens are not modeled). The price match (line 560) is "exact first, then the longest prefix ending in `*`". Phase 5 FR-509 uses the report to measure the developer agent's share.
- **Prompt parts** (`run-manifest.schema.json`, `budget.parts[].name`): `template`, `project-instructions`, `agent-contract`, `agent-role`, `approved-specification`, `repository-context`, `task`. `project-instructions` and the agent files are harness text; the specification, the repository context and the task are target or user content. Context files pass the sensitive-file exclusion of `build-context.ps1` (XR-04); no content scan exists (roadmap `[O]`).
- **Claude Code files.** `CLAUDE.md` is 57 lines and 7,195 bytes (limit 8 KB). `.claude/settings.json` has `deny` rules `Edit(/runs/**)`, `Edit(/logs/**)` and the `.ai-harness` approval and change folders, and a `PreToolUse` hook on `Bash|PowerShell` (`scripts/hooks/check-harness-cwd.ps1`).
- **Application and standalone pieces already there.** `approve -ApprovedBy`, `develop`, `proposal check [-Verify]`, `record -Executor human` (Phase 6 D-606) and the rollback guidance (Phase 6 FR-605) work from any terminal; the README part "Applying a proposal" describes them for Claude Code.

**Roadmap position** (FACT, `docs/roadmap/modernization-roadmap.md`): the scope table puts "cloud model integration in the harness" in `[X]` (line 618); the approved decisions of section 1 say "Ollama agents remain local, specialized, and without permission to write files or run commands" and "Claude Code is the primary orchestrator" (lines 85, 86); XR-09's table has the row "Local Ollama agents"; R-11 warns that a non-loopback Ollama URL sends target code off the machine. D-708: the owner moves the row to `[M]` for Phase 7 and amends the decision to "model providers stay text-only, local first", before package A. This spec does not edit the roadmap.

**External facts** (Revision 0 read them on 2026-12-03; Revision 1 rechecked every fact it changed on 2026-12-03 against the official pages, partly verbatim and partly from summaries of long pages; the list of checked facts is in the Revision 1 notes; anything marked UNCONFIRMED is an assumption):

- **DOC-01, Claude Code headless** (`https://code.claude.com/docs/en/headless`, `.../cli-reference`, `.../settings`, `.../hooks`, `.../memory`, `.../env-vars`, `.../permission-modes`, `.../authentication`, `.../setup`):
  - `claude -p` takes the prompt as an argument or on stdin; "Piped stdin is capped at 10MB". `--output-format json` gives `result`, `session_id`, `total_cost_usd` and usage metadata (token field names not documented; `is_error` not documented, A-703). Exit 0 on success, non-zero when the run fails.
  - `--system-prompt` and `--system-prompt-file` replace the whole system prompt; replacing it drops all of the default prompt, including tool guidance and safety instructions (harmless here: there are no tools).
  - `--tools ""` disables all built-in tools but not MCP tools; `--disallowedTools "mcp__*"` removes MCP tools; `--allowedTools` only pre-approves. `--strict-mcp-config` skips configured MCP servers; `--disable-slash-commands` disables skills and commands.
  - `--permission-mode` accepts `default`, `acceptEdits`, `plan`, `auto`, `dontAsk`, `bypassPermissions`, or `manual` as an alias for `default`; `dontAsk` "auto-denies every tool call that would otherwise prompt you".
  - **Loading** (revised for F-01): "Claude Code loads `CLAUDE.md` and `CLAUDE.local.md` from your current working directory and every directory above it." In a subdirectory of a git repository, `.claude/settings.local.json` is read at the repository root (with documented exceptions, Windows among them). Without `--bare`, `-p` loads user configuration from `~/.claude` and project hooks run even in an untrusted folder. `--bare` skips hooks, skills, subagents, MCP servers, auto memory and `CLAUDE.md`, but never reads OAuth or the keychain, so it needs `ANTHROPIC_API_KEY`.
  - **Controls** (new for F-02, F-24): `--settings` takes a path or an inline JSON string; command-line settings apply "above your user, project, and local files and below managed settings". `disableAllHooks: true` turns hooks off and can be passed through `--settings`, but "can't disable managed hooks from outside managed settings". `autoMemoryEnabled: false` or `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1` turns auto memory off (the variable set to `0` forces it on). `claudeMdExcludes` skips `CLAUDE.md` files: "Patterns are matched against absolute file paths using glob syntax"; "You can't exclude a managed CLAUDE.md file". `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` set to any non-empty value disables nonessential traffic (auto-updates, telemetry, error reporting).
  - `--max-turns`, `--model`, `--max-budget-usd` ("Stop the run once estimated spend on API calls reaches this amount"; its exit code and result shape are not documented), `--no-session-persistence` and `--fallback-model` exist in print mode. In `-p`, `ANTHROPIC_API_KEY` "is always used when present", ahead of the subscription login.
  - On Windows the native installer installs `claude.exe` (`%USERPROFILE%\.local\bin\claude.exe`), and "The npm package installs the same native binary as the standalone installer".
- **DOC-02, Claude Messages API** (`https://platform.claude.com/docs/en/api/messages`, `.../api/versioning`, `.../api/errors`, `.../build-with-claude/handling-stop-reasons`, `.../models/overview`):
  - `POST /v1/messages`; `model`, `messages` and `max_tokens` (not marked optional); `system` optional; `tools` optional. The response has `content` blocks, `stop_reason` (`end_turn`, `max_tokens`, `stop_sequence`, `tool_use`, `pause_turn`, `refusal`, `model_context_window_exceeded`) and `usage {input_tokens, output_tokens, cache_creation_input_tokens, cache_read_input_tokens, ...}`. The documented curl examples authenticate with `x-api-key`.
  - **Versioning** (revised for F-03): "you must send an `anthropic-version` request header". The latest version is `2026-10-21`; under it "The `temperature`, `top_p`, and `top_k` request parameters are removed. A request that sends any of them returns a 400 error on every model."
  - **Errors** (revised for F-11): `{"type":"error","error":{"type","message"},"request_id"}` with 400 `invalid_request_error`, 401 `authentication_error`, 402 `billing_error`, 403 `permission_error`, 404 `not_found_error`, 409 `conflict_error`, 413 `request_too_large`, 429 `rate_limit_error`, 500 `api_error`, 504 `timeout_error`, 529 `overloaded_error`. "The API also returns a 400 when usage reaches an organization or workspace spend limit you set" (Claude Code workspace limits can return a 429). `error.details.error_code` `enforced_spend_limit_reached` appears in the 429 example of the monthly spend cap; which code the 400 case carries is not stated (A-711). A sharp increase in usage can cause a 429 (ramp limits). `retry-after` is documented, and `x-should-retry` (`true` or `false`).
  - **Long requests** (new for F-12): "Avoid setting a large `max_tokens` value without using the streaming Messages API or Message Batches API"; streaming or batches are advised for requests "especially those over 10 minutes".
  - Model ids listed include `claude-opus-5-5`, `claude-sonnet-5-5`, `claude-haiku-5-5` (each with a 1M context and 128K output; used in this spec only as examples).
- **DOC-03, OpenAI-compatible chat completions** (`https://developers.openai.com/api/reference/resources/chat`, `https://lmstudio.ai/docs/app/api/endpoints/openai`, `https://docs.vllm.ai/en/latest/serving/online_serving/`, the llama.cpp `tools/server/README.md`, `https://docs.ollama.com/api/openai-compatibility`): `POST /v1/chat/completions`; roles include `system` and `user`; "With o1 models and newer, `developer` messages replace the previous `system` messages" (F-13); `max_tokens` is "deprecated in favor of `max_completion_tokens`" and not compatible with o-series models; `tool_choice` "`none` is the default when no tools are present"; `choices[0].message.content` (string or null), `finish_reason` `stop`, `length`, `tool_calls`, `content_filter`; `usage.prompt_tokens`, `usage.completion_tokens`, `usage.completion_tokens_details.reasoning_tokens` (the usage and error shapes are UNCONFIRMED in this revision, A-710). LM Studio serves `http://localhost:1234/v1/chat/completions` and needs no key by default; vLLM and the llama.cpp server offer OpenAI-compatible chat routes with an optional `--api-key`; the llama.cpp server can return reasoning in `message.reasoning_content` (`--reasoning-format`); Ollama also serves `/v1/chat/completions` and ignores the key.
- **DOC-04, Windows and .NET** (new for F-15; `https://learn.microsoft.com/en-us/dotnet/api/system.diagnostics.process.kill`, `https://learn.microsoft.com/en-us/windows/win32/api/processthreadsapi/nf-processthreadsapi-createprocessw`): `Process.Kill(Boolean entireProcessTree)` exists only in .NET Core 3.0 and later and .NET 5 and later; .NET Framework 4.x has only `Kill()`. "To run a batch file, you must start the command interpreter" (`cmd.exe /c`), so a `.cmd` or `.bat` brings back shell parsing.

**Design choices beyond the brief** (marked "Project choices" in the requirements): providers as a new optional registry section, with the existing `ollama` section as an implicit provider; chains as lists of profile names; a derived `location` (`local` or `remote`); escalation steps recorded inside the agent stage, not as new stages; a structured step result from each child script; the spend ledger as one file per UTC day with reserve and settle records; the `claude-cli` call folder under `%LOCALAPPDATA%`; `taskkill.exe` for the process tree; the optional price field `modeledUpToTokens`.

## Functional Requirements

### FR-701 - Providers in the registry

**Source:** USER
**Basis:** the brief (item 1); Phase 1 FR-101 to FR-103; XR-02; D-701, D-712, D-713; F-03, F-12

**Project choices:** the section name, the field names, the implicit provider, `location`.

1. **New optional section `providers {<name>: {...}}`** in registry v2; `schemaVersion` stays 2 (a v2 file without the section is unchanged, NFR-704). A provider name matches `^[a-z][a-z0-9-]{0,31}$`. Each provider has `type` (`ollama`, `openai-compatible`, `anthropic`, `claude-cli`) and the fields of its type (FR-703 to FR-705). A provider that the config defines but no profile uses is a warning `provider_unused`, not an error.
2. **The implicit provider.** The existing `ollama` section is the provider named `ollama` of type `ollama`. A `providers` entry named `ollama` is `registry_invalid` (`provider_name_reserved`).
3. **Profiles name a provider.** A profile gains the optional `provider` (default `ollama`), which must name a provider (else `registry_invalid`, `profile_provider`). `model` stays required: an Ollama tag, an OpenAI-compatible model name, or a Claude model id (for example `claude-sonnet-5-5`). A profile gains the optional `charsPerToken` (0.01 to 10), used instead of `defaults.charsPerToken` for that profile.
   - **Options (F-03).** `defaults.options` (for example `temperature`, `num_ctx`) and the injected `num_ctx` apply only to profiles of a provider of type `ollama`. For any other type, only the profile's own `options` keys that the type's whitelist names are sent (FR-702); any other key of the profile's own `options` gets the load warning `option_not_sent` with its path. No warning is given for a key that comes from `defaults.options` or for the injected `num_ctx`. `think` must be `"default"` for a non-Ollama type.
   - **Remote profiles (D-713).** A profile whose provider is `remote` (item 4) must set `reservedOutputTokens` (sent as the token limit), `contextWindow` and `charsPerToken` itself; no value from `defaults` and no Ollama-tuned default applies (`registry_invalid`, `remote_profile_incomplete`). Its `timeoutSec` must be 1 to 600, because every remote call of Phase 7 is non-streaming (D-716) and the provider advises against non-streaming requests over 10 minutes (DOC-02) (`registry_invalid`, `remote_timeout`).
4. **`location`.** Each provider has a derived `location`: `local` for the implicit `ollama` provider whatever its URL (D-712; the warning `non_loopback_ollama_url` stays), and for an explicit provider of type `ollama` or `openai-compatible` whose URL host is loopback (`localhost`, `127.0.0.1`, `::1`, by the rule of the existing loopback check); `remote` otherwise, and always `remote` for `anthropic` and `claude-cli`. `location` decides the opt-in (FR-713) and the spend limits (FR-711). It cannot be set in the config: a `location` key is ignored with a warning.
5. **All four types are allowed** (D-701). `claude-cli` comes in its own late package (D) with the isolation of FR-705.
6. `config -Json` and `doctor` show each provider with its name, type, location, endpoint (without user info or query string), the name of its credential variable and whether that variable is set, never its value (FR-706).

### FR-702 - Text in, text out

**Source:** USER
**Basis:** the brief (item 1); Phase 2 FR-203, FR-204, FR-207; XR-09; AGENTS.md; F-01, F-03, F-09, F-10, F-13

**Project choices:** the request whitelists, the response mapping table, the transport extension.

Every HTTP provider receives the system text and the prompt text that `Invoke-AgentModel` builds today (byte-identical, Phase 2 FR-203) and returns one text. `claude-cli` receives the same system text and prompt; Claude Code may add instruction sources that cannot be switched off from outside managed settings (FR-705, recorded by FR-714). No provider gets tools, functions, a tool choice, MCP servers, file access or permission to run anything; the harness never runs, evaluates or opens anything a provider returns (NFR-703).

**Request bodies are whitelists** (a static test pins each, AC-703):

| Type | Body keys | Options sent (from the profile's own `options`) | Never sent |
|---|---|---|---|
| `ollama` | as today (`model`, `system`, `prompt`, `stream` false, `options`, `think` when set) | as today | unchanged from Phase 2 |
| `openai-compatible` | `model`, `messages` (one message with the role of `systemRole`, one `user`), `stream` false, the token limit field of FR-703 | `temperature`, `top_p`, `seed` when set | `tools`, `functions`, `tool_choice`, `function_call`, `parallel_tool_calls`, `response_format`, any other key |
| `anthropic` | `model`, `system`, `messages` (one `user`), `max_tokens` | none | `temperature`, `top_p`, `top_k` (removed by API version `2026-10-21`, a 400 on every model, DOC-02), `tools`, `tool_choice`, `mcp_servers`, `container`, `metadata`, any other key |
| `claude-cli` | no body: the fixed argument vector and stdin of FR-705 | none | any tool, permission or MCP enabling flag (FR-705) |

**Responses map to the engine result** (`{status, text, meta, error}`), so every caller and every deterministic check stays as it is:

| Type | Text | Truncated | Refused | Tool use returned | Tokens in / out |
|---|---|---|---|---|---|
| `ollama` | as today | `done_reason` `length` | n/a | n/a | `prompt_eval_count` / `eval_count` |
| `openai-compatible` | `choices[0].message.content` (null is empty); `message.reasoning_content`, when present, counts as thinking characters and is never part of the text | `finish_reason` `length` | `finish_reason` `content_filter` | `finish_reason` `tool_calls` or `function_call`, or a `tool_calls` array | `usage.prompt_tokens` / `usage.completion_tokens` (`reasoning_tokens` recorded apart) |
| `anthropic` | the `text` blocks joined, in order | `stop_reason` `max_tokens` | `stop_reason` `refusal` | any `tool_use` block, or `stop_reason` `tool_use` or `pause_turn` | `input_tokens` + cache fields / `output_tokens` |
| `claude-cli` | the JSON `result` string | n/a | n/a | n/a (no tools exist) | the JSON usage fields when present (A-703) |

- "Truncated" with empty text is `thinking_budget_exhausted`; with text, the warning `output_truncated` (as today).
- "Refused" is the engine category `provider_refused` (FR-719).
- "Tool use returned" is `format_invalid` with detail `tool_use_returned`; the blocks are not executed and not stored apart from the raw response.
- Anthropic `stop_reason` `model_context_window_exceeded` is `context_budget_exceeded`.
- `stripThinking` applies to every type (local OpenAI-compatible servers may return `<think>` blocks in `content`).
- An empty text is `empty_response`; the `-ResponseCheck` hook runs for every type.

**Error bodies are parsed per type** (F-09): `ollama` as today (a string `error`); `anthropic` `error.type`, `error.message`, `error.details.error_code` and `request_id`; `openai-compatible` `error` as a string, or as an object with `message`, `type` and `code` (A-710). The detail is redacted (FR-706) and then cut at 500 characters. The category never comes from message text (XR-05).

**The transport contract is extended** (F-10), and the Ollama path keeps its current request and response exactly:

- The request gains `Headers` (an ordered map of header names to values) and the new `Purpose` value `provider-call`, which sets the content type `application/json`. Header values are never logged, stored or printed; only the names appear in records.
- The result (success and failure) gains `responseHeaders`, holding only `retry-after`, `x-should-retry` and `request-id` (names in lower case) when present.
- Phase 7 tests use a new fake host, `tests\lib\provider-fake-host.ps1`; `tests\lib\engine-fake-host.ps1` is not edited (FR-718).

### FR-703 - The `openai-compatible` provider

**Source:** USER
**Basis:** the brief (item 1); DOC-03; D-714; F-13

**Project choices:** the fields, `maxTokensField`, `systemRole`.

Fields: `baseUrl` (required, `http` or `https`, no user info, no query, no fragment; `/chat/completions` is appended, so `http://localhost:1234/v1` gives `http://localhost:1234/v1/chat/completions`); `apiKeyEnv` (optional for a `local` provider, required for a `remote` one, FR-706); `maxTokensField` (`max_tokens` default, or `max_completion_tokens`; the value is the profile's `reservedOutputTokens`), because OpenAI deprecates `max_tokens` while local servers are not confirmed to accept the new name (A-705); `systemRole` (`system` default, or `developer` for OpenAI models that replace `system` with `developer`, DOC-03); `healthTimeoutSec` (1 to 600, default 15); `maxAttempts` (1 to 5) and `retryBackoffSec` (0 to 60), with the defaults 2 and 5 for a `remote` provider (D-714) and the `ollama` section's values for a `local` one. There is no availability probe: the `/api/tags` check and the warm-up stay `ollama`-only; a missing model shows as `http_4xx` from the call itself. The key, when given, is sent only as `Authorization: Bearer <value>`. Status codes are classified as in FR-704 items 2 to 5 (401 and 403, 429, 5xx, other 4xx), with `x-should-retry` and `retry-after` honored when present. Sampling parameters that a given model does not accept are the owner's to leave out of the profile's `options`; the README says so.

### FR-704 - The `anthropic` provider

**Source:** USER
**Basis:** the brief (item 1); DOC-02; D-714; F-03, F-11

**Project choices:** the fields, the order of the classification rules.

Fields: `baseUrl` (default `https://api.anthropic.com`; `/v1/messages` is appended), `apiKeyEnv` (required), `apiVersion` (the `anthropic-version` header value, required in the config because the header is required, DOC-02; no date is hard-coded in the harness, and the README names the version current when package A is written), `maxAttempts` (default 2), `retryBackoffSec` (default 5) (D-714). Headers: `x-api-key`, `anthropic-version`, `content-type: application/json`. `max_tokens` is the profile's `reservedOutputTokens`. A non-2xx response is classified in this order, from the status and the JSON fields only (XR-05):

1. `error.details.error_code` equal to `enforced_spend_limit_reached`, whatever the status, or HTTP 402 (`billing_error`): `provider_spend_limit`, never retried.
2. HTTP 401 or 403: `auth_failed`, never retried.
3. HTTP 429: `rate_limited`, retried within `maxAttempts`, waiting the `retry-after` seconds when the header holds an integer from 0 to 60, else the backoff rule (Phase 2 FR-212).
4. HTTP 500 to 599 (504 `timeout_error` and 529 `overloaded_error` included): `http_5xx`, retried within `maxAttempts`.
5. Any other 4xx (400, 404, 409, 413 and so on): `http_4xx`, never retried. A 400 for a user-set spend limit whose body has no `error_code` is `http_4xx` (A-711).

A response header `x-should-retry: false` suppresses the retry of items 3 and 4; `x-should-retry: true` never makes a category retryable that is not.

### FR-705 - The `claude-cli` provider

**Source:** USER
**Basis:** the brief (item 1: "using the user's plan", "say how tools and permissions are switched off"); DOC-01, DOC-04; D-701; F-01, F-02, F-15, F-20, F-22, F-24

**Project choices:** the argument vector, the call folder, the environment rules, the process runner, `taskkill.exe`.

Fields: `command` (default `claude`; else an absolute path; no arguments, no shell metacharacters), `maxTurns` (fixed 1, not configurable), `useApiKey` (default `false`), `apiKeyEnv` (required when `useApiKey` is `true`).

**The executable (F-15).** `command` is resolved to a file before the start (an absolute path as is; `claude` through `PATH`, applications only). The resolved file must have the extension `.exe`; a `.cmd`, `.bat`, `.ps1` or any other file is refused before the start with `provider_unavailable` and a hint to install the native `claude.exe` (DOC-01: the native installer and npm both install the native binary; DOC-04: a batch file would run through `cmd.exe`). Nothing is started through a shell.

**One call is one process**, started by a single function of the engine (the process runner, injectable for tests, NFR-705), with:

- **Call folder (F-01, D-701):** a new empty folder `<LocalApplicationData>\ai-harness\cli\<runId>\<callId>\`, where `<LocalApplicationData>` is `[Environment]::GetFolderPath('LocalApplicationData')`. Before the start, the runner checks that the folder is outside the harness root and the target root (the comparison of FR-713 item 2) and that no ancestor folder holds a `.git` file or folder; otherwise nothing is started: `provider_unavailable`, detail `call_folder_in_repository`. The folder holds only the system prompt file. It is deleted after the call, whatever the outcome; the call record goes to `runs\<id>\cli\<callId>.json` `{argv, exitCode, durationMs, callFolder, stdoutSha256, stderrHead (at most 500 characters, redacted)}`, and stdout (redacted) to `runs\<id>\cli\<callId>.stdout.json`.
- **Arguments, fixed and in this order:** `-p`, `--output-format json`, `--model <model>`, `--system-prompt-file <file>` (the system text, written to the call folder; it replaces the whole default system prompt), `--settings <literal>`, `--tools ""`, `--disallowedTools "mcp__*"`, `--strict-mcp-config` (with no `--mcp-config`, so no MCP server loads), `--disable-slash-commands`, `--permission-mode dontAsk`, `--max-turns 1`, `--no-session-persistence`, and `--max-budget-usd <remaining>` (the smaller of the run and day amounts left, FR-711; a backstop only, F-20).
- **The settings literal (F-02, D-701)** is exactly `{"disableAllHooks":true,"autoMemoryEnabled":false,"claudeMdExcludes":["**/CLAUDE.md","**/CLAUDE.local.md"]}`. It is a constant of `providers.ps1`; no config value and no model text enters it. Command-line settings rank above user, project and local settings and below managed settings (DOC-01).
- **Validation:** the model id must match `^[A-Za-z0-9._:-]{1,100}$`; no other value from the config or a model reaches the command line. The flags `--dangerously-skip-permissions`, `--permission-mode bypassPermissions`, `--allowedTools`, `--add-dir`, `--mcp-config`, `--setting-sources`, `--fallback-model` and `--continue`/`--resume` are never passed, and `--settings` is passed only with the literal (a static test, AC-704).
- **Prompt:** written to stdin as UTF-8 bytes without BOM, then stdin is closed. A prompt over 10,000,000 bytes is refused before the start with `context_budget_exceeded` (the documented stdin cap is 10 MB; A-701).
- **Environment:** a copy of the harness process's environment, then: `ANTHROPIC_API_KEY` is removed unless `useApiKey` is `true` (it overrides the plan login in `-p`, DOC-01), and with `useApiKey` `true` it is set from the variable named by `apiKeyEnv` only; `CLAUDE_CODE_DISABLE_AUTO_MEMORY` is set to `1` and `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` is set to `1`, replacing any inherited value (D-701, F-24). No config value enters the environment.
- **Output:** stdout and stderr are read in full, without a deadlock (both read asynchronously), with UTF-8; stdout is parsed as one JSON object. Exit 0 with a string `result` gives the text; a JSON `is_error` true (A-703), a non-zero exit, unparsable stdout or a missing `result` is `provider_error`, with the exit code and at most 500 characters of redacted stderr as detail (FR-706). A run that `--max-budget-usd` stops follows the same rule (`provider_error`); the harness's own check (FR-711) is the limit, and the call is counted as in FR-711.
- **Timeout:** after the profile's `timeoutSec` the runner ends the process tree with `<SystemRoot>\System32\taskkill.exe /PID <pid> /T /F` (the one helper executable; .NET Framework has no tree overload of `Process.Kill`, DOC-04), then `Kill()` on the root process if it still runs: `timeout`. An executable that cannot be started is `provider_unavailable`.
- **Usage and cost:** `total_cost_usd` and the usage fields are recorded when present (FR-712); their absence is not an error.

**What this does not switch off** (RK-702): managed settings, a managed `CLAUDE.md` and managed hooks, which no command-line setting can exclude (DOC-01); user-level settings other than the three keys of the literal (for example user permission rules or a user `env` block); and user instruction files that are not named `CLAUDE.md` or `CLAUDE.local.md`, if any load (not checked). With no tools, a user permission rule has nothing to act on. Replacing the system prompt drops Claude Code's own safety instructions; with no tools and one turn this changes nothing the harness relies on (F-22). FR-714 records the managed sources as not covered; AC-714 checks with a canary whether a `CLAUDE.md` above the call folder reached the model.

### FR-706 - Credentials

**Source:** USER
**Basis:** the brief (item 1: "Credentials come only from an environment variable named in the config"); XR-05; F-14, F-19

1. A credential is read only from the environment variable named by `apiKeyEnv` (pattern `^[A-Z_][A-Z0-9_]{0,63}$`), at the moment of the call, and is held in a local variable of the transport only.
2. Anywhere in the registry (every section, `defaults` and every `options` object included), a key whose name equals, ignoring case, one of `apiKey`, `key`, `token`, `secret`, `password`, `authorization`, `headers`, `env` is `registry_invalid` (`credential_in_config`), whatever its value; so is a `baseUrl` with user info (F-14). The registry never holds a credential.
3. A required variable that is unset or blank is `credential_missing`, decided before any network call or process start (`model_called` false).
4. The credential value is never written to the manifest, telemetry, `logs\`, `runs\` (prompts, outputs, `cli\` records), the console, an `ERROR:` line, a hint, an exception message the harness prints, the spend ledger, or the egress record. Every text the harness stores or prints from a provider's error (the HTTP body detail, the CLI stderr and stdout) passes a redaction that replaces each occurrence of the current credential value with `[REDACTED]`, **before** the 500-character cut.
5. The header names `Authorization` and `x-api-key` are never logged with their values; a fake transport sees them (AC-707) and the real one sends them.

### FR-707 - Provider chains per agent

**Source:** USER
**Basis:** the brief (item 2); XR-02; D-702, D-706; F-17, F-18

**Project choices:** the field name, the chain limit.

- An agent gains the optional `chain`: a list of 2 to 4 distinct profile names; its first entry must equal the agent's `profile`. Without `chain`, the agent has one profile, as today. A chain that names an unknown profile, repeats one, or is longer than 4 is `registry_invalid` (`agent_chain`).
- **Which agents (D-706):** a chain is allowed only on the agents of `spec-generate`, `spec-revise` and `develop-generate` (shipped names `spec`, `spec-reviser`, `developer`). A chain on the reviewer agent (`spec-reviewer`) or any other agent is `registry_invalid` (`agent_chain_not_allowed`): the reviewer's independence from Claude Code is kept. The shipped `.ai/config.json` gets no chain and no provider: escalation is off until the owner adds one (NFR-704).
- **Overrides (F-17).** `-Profile` selects one profile, as today, and turns escalation off for the run (warning `escalation_disabled_by_override`). `-Model` and `AI_HARNESS_MODEL` replace the model inside the resolved profile and keep that profile's provider (XR-02); they also turn escalation off. When the resolved profile's provider is not of type `ollama`, `-Model` or `AI_HARNESS_MODEL` without an explicit `-Profile` is refused before any call (`invalid_arguments`, `model_override_remote`), so a model name meant for one provider never reaches another silently. The switch `-NoEscalation` turns escalation off too.
- **Automatic (D-702).** Escalation runs automatically inside the run, within the opt-in (FR-713) and the spend limits (FR-711); the run never stops to ask, because the CLI is non-interactive (Phase 3 NFR-303). The owner's consent is given before the run: the `/harness` skill's request for a workflow run names the agent's chain, every remote provider the chain can reach and the spend left for the run and the day, so the owner's yes covers them (FR-717). This differs from Phase 6 D-614 ("nothing is pre-authorized"), which is about applying changes to a target, not about which model drafts the text; D-614 is unchanged.

### FR-708 - Escalation triggers and the step loop

**Source:** USER
**Basis:** the brief (item 2); D-707, D-711; F-04, F-05, F-08

A step of a chain fails, and the stage moves to the next profile, only on one of these deterministic signals:

| Trigger | Signal | Stages |
|---|---|---|
| `parse_failure` | proposal `invalid` with at least one parse error; engine `format_invalid` (a `-ResponseCheck` rejection, a tool-use answer) | `develop-generate`; every chain stage |
| `invalid` | `spec-validate` or `revised-validate` exit 1 (structural failure) for the step's output; proposal `invalid` with validation errors only, none of them of a target-state kind (`stale_context`, `replace_without_full_context`) (D-711 iii) | `spec-generate`, `spec-revise`; `develop-generate` |
| `timeout` | engine `timeout` | every chain stage |
| `load_error` | engine `model_load_failed`, `model_not_installed`, `transport_unreachable` | every chain stage |
| `empty_answer` | engine `empty_response`, `thinking_budget_exhausted` | every chain stage |
| `provider_error` | engine `auth_failed`, `rate_limited` after its retries, `provider_spend_limit`, `provider_error`, `provider_unavailable`, `provider_refused`, `http_4xx`, `http_5xx` after retries, `transport_reset`, `transport_other` (D-711 i) | every chain stage |
| `context_budget` | engine `context_budget_exceeded`; it occurs as a failure only when `defaults.budgetMode` is `enforce` (in `warn` mode the excess is only the warning `budget_exceeded`) (D-711 ii) | every chain stage |

- **Never a trigger:** `needs_input` (`validate-spec.ps1` exit 3, proposal `needs_input`; D-707); a proposal `invalid` with a target-state validation error (the stage stops); a review verdict `FAIL`; a `valid` proposal; `credential_missing`, `egress_not_allowed`, `spend_limit_exceeded` (they stop the run, FR-711, FR-713); a stage that the user cancelled; **an unknown category** (F-05): a missing or unreadable step result, or a category not in FR-719, ends the stage as `stage_failed` with detail `step_result_unknown`.
- **Order.** Steps run in chain order, each profile at most once per stage attempt; the engine's own retries (Phase 2 FR-212, Phase 3 FR-317, FR-704) stay inside one step. When the last step fails, the stage fails with the category of the last step, and the run's `error.message` names the number of steps tried.
- **The structured step result (F-05).** When the CLI runs a chain stage, it passes each child script the new optional parameter `-ResultFile <path>`, `runs\<id>\results\<stage>-<attempt>.step<k>.json`. The child writes `{schemaVersion: 1, stage, attempt, step, status (ok|error), engineCategory (or null), callId, httpStatus (or null), providerType}` there before it exits. The CLI takes the step's category from this file only; telemetry correlation (Phase 3 FR-307) still fills the existing fields but never decides a trigger. A child called without `-ResultFile` behaves as today.
- **What is re-run.** A step re-runs the stage's agent call with the next profile, through the same path that `-Profile` uses today, with the same prompt inputs (D-704), then the stage's deterministic check for that output. The deterministic checks themselves never change.
- **Steps and checks (F-04), one rule.** The check (`spec-validate`, `revised-validate` or `proposal-parse`) runs once per step, inside the step loop, and its result is recorded only in that step's `check` (FR-709). The check stage keeps one record per stage attempt, as today (the invariant on stage id plus attempt holds), and that record describes the kept step: the step whose output the stage kept, or the last step when all failed.
- **The proposal folder (F-04).** For a chain run of `develop-generate`, each step's parse writes into `runs\<id>\proposal\step<k>\` (`raw.md`, `proposal.json`, `files\NN.txt`). When the chain ends, the kept step's files are copied into `runs\<id>\proposal\`, the only folder that Phase 6 `proposal check` reads; the `step<k>\` folders are never read by it. Without a chain, the parse writes straight into `proposal\`, as today (NFR-704).

### FR-709 - Steps in the manifest

**Source:** USER
**Basis:** the brief (item 2: "Each attempt is recorded in the manifest with its provider and model"); XR-08; Phase 3 FR-305; F-04, F-08

**Project choices:** recording steps inside the stage, the file names.

- The agent stage keeps one record per stage attempt (review rounds keep their numbers). It gains the optional `escalation {chain, steps[]}`: `chain` is the list of profile names; each step is `{step, profile, provider, providerType, location, model, startedAtUtc, durationMs, callId, outcome (succeeded|failed|skipped), trigger (or null), engineCategory, check {kind (spec-validate|revised-validate|proposal-parse), exitCode, outcome} (or null), httpAttempts, tokensIn, tokensOut, costUsd (or null), costSource, countedUsd, egress (true|false), output {path, sha256}}`. `resolution` describes the kept step (or the last step when all failed).
- Each step's raw output is kept as `runs\<id>\outputs\<stage>-<attempt>.step<k>.raw.md`; the stage's existing output file holds the kept step's text, so later stages read what they read today. A step that failed after writing an artifact into `<target>\.ai-harness\` (a spec file) is replaced by the next step's file; the run folder keeps every step.
- The run gains the optional `escalation {enabled, disabledBy (null|override|switch|no-chain), steps, remoteSteps}` and `spend {countedUsd, reportedUsd, remoteSteps, perRunUsd, perDayUsd, dayCountedUsdAtStart}` summaries. `status -Json` adds both and the egress count; the text form adds one line `escalation: <steps> steps, <remote> remote, <x> USD counted` (AC-712).
- The schema gains these optional keys, and the categories of FR-719 in all six enums. Every existing manifest still validates (NFR-704).

### FR-710 - Trust and application do not change

**Source:** USER
**Basis:** the brief (item 2: "Escalation never changes the trust", "The harness still never applies anything"); XR-08; Phase 6 FR-601; AGENTS.md principles 7 and 9

- Every artifact a model produced, from any provider and any step, has `trust` `untrusted-draft`; the artifact and the proposal document gain `producedBy {provider, providerType, location, model, step}`. No code path derives `trust` from the provider, the location, the model or the step (a static test, AC-706).
- A `claude-cli` or `anthropic` output is not a Claude Code review: it is `[UNTRUSTED DRAFT]` like a local output, never `[CLAUDE REVIEW]` or `[CHECKED: ...]`. A remote verdict verifies nothing; the reviewer agent never escalates (D-706).
- Phase 6 is unchanged: the harness never writes a target file other than the application record, never runs a target command, never runs git; every application needs the owner's approval (D-614).

### FR-711 - Spend limits

**Source:** USER
**Basis:** the brief (item 3); `specs/harness-usage-report.md` FR-U06; D-703, D-710, D-714, D-715; F-07, F-08, F-26

**Project choices:** the field names, the ledger form, the estimate, the UTC day, `modeledUpToTokens`.

1. **Config (D-703, D-710):** a new optional section `spend {perRunUsd, perDayUsd, perRunRemoteCalls, perDayRemoteCalls}`. When the section or a field is absent, the defaults are 2.00 USD and 10 remote calls per run, 10.00 USD and 40 remote calls per UTC day. A value of 0 allows no remote call; a negative value is `registry_invalid`. The context-budget names (`defaults.budgetMode`, the stage `budget` key, the warning `budget_exceeded`) are untouched (F-08).
2. **What counts (D-714):** only steps on a `remote` provider. A local step costs 0 and never stops on spend; its tokens are still recorded. `perRunRemoteCalls` and `perDayRemoteCalls` count steps, not HTTP attempts. In USD, every HTTP attempt counts, retries included, and every `claude-cli` process; `claude-cli` counts with its API-equivalent cost (D-703).
3. **Prices (D-715, F-26):** from the owner's `.ai/usage-report.json` (tracked in git) `prices.models[]`, matched by model id with the usage report's rule: an exact (ordinal) `match` first, then the longest prefix ending in `*`. A remote step whose model has no price is not made: `spend_limit_exceeded`, detail `price_missing`. The warning `price_table_stale` is given when `prices.retrieved` is more than 30 days before the run's UTC date. An entry may carry the optional `modeledUpToTokens` (written by the owner; the harness never writes the file); when the step's estimated input tokens exceed it, the warning `price_tier_not_modeled` is given. Without that field the harness cannot see an unmodeled tier, and the README says so.
4. **Before each attempt:** estimate = estimated input tokens (XR-03, with the profile's `charsPerToken`) x input price + `reservedOutputTokens` x output price. The run total is this run's counted spend; the day total is read from the ledger (item 5). The attempt is not made when run total + estimate > `perRunUsd`, or day total + estimate > `perDayUsd`, or, for the first attempt of a step, the step would pass a call limit.
5. **The spend ledger (F-07).** One append-only file per UTC day, `logs\remote-spend\<yyyy-MM-dd>.jsonl`, written under the telemetry lock and read only for the current UTC date; telemetry is never read for spend. Before each attempt a `reserve` record `{schemaVersion: 1, kind: "reserve", runId, stage, attempt, step, httpAttempt, provider, model, estimateUsd, atUtc}` is written and flushed; only then is the attempt made. After it, a `settle` record `{kind: "settle", runId, stage, attempt, step, httpAttempt, countedUsd, reportedUsd (or null), costSource, atUtc}`. `countedUsd` is the provider-reported cost when there is one (`claude-cli` `total_cost_usd`, `costSource` `provider-reported`), else tokens x prices when the response reports usage (`price-table`), else the estimate (`estimate`: an attempt without a usage report, a failed one included, counts at its estimate). The day total is the sum of today's `settle` `countedUsd` plus the `estimateUsd` of each `reserve` without a `settle`. **Fail-closed:** when a `reserve` record cannot be written, the attempt is not made; when a `settle` record cannot be written, the reservation stays counted and no further remote attempt is made in the run; both end the run with `spend_limit_exceeded`, detail `ledger_unwritable`.
6. **The hard stop:** the run ends with status `failed`, category `spend_limit_exceeded`, **exit 5** (D-710), the line `ERROR: spend_limit_exceeded: <run|day> spend limit <limit> USD; counted <x> USD; next attempt needs about <y> USD` (or the detail `price_missing` or `ledger_unwritable`), and `MANIFEST:` last. It is not an escalation trigger. Exit 5 is a new code of the CLI; `CLAUDE.md` and the README list it.
7. A limit can be passed by the difference between the estimate and the actual cost of the last attempt, and by two runs that start at the same moment (RK-703); the run reports it with the warning `spend_overrun`.

### FR-712 - Telemetry and the usage report

**Source:** USER
**Basis:** the brief (item 3: "Cost and tokens per provider go into telemetry and into the FR-509 usage report"); XR-05; Phase 5 FR-509; FR-U02, FR-U05; F-16

- **Telemetry** records get `schema_version` 3 and gain, at the end: `provider`, `provider_type`, `location`, `input_tokens`, `output_tokens`, `cache_read_tokens`, `cache_write_tokens`, `reasoning_tokens`, `cost_usd` (the reported or price-table cost, null when unknown), `cost_source` (`provider-reported`, `price-table`, `none`), `escalation_step`, `egress`. Every other existing field keeps its name, order and value. For `ollama`, `input_tokens` and `output_tokens` equal `prompt_eval_count` and `eval_count`, which stay. `transport` is `blocking` for HTTP types and `process` for `claude-cli`. Credentials never appear (FR-706).
- **The CSV chain (F-16):** `logs\model-calls.csv` (v1 header), `logs\model-calls.v2.csv` (v2), and now `logs\model-calls.v3.csv`: v3 rows go only to the v3 file, created when missing, appended when its header matches, else skipped with a warning (the XR-05 rule). For an existing install, the shipped config included, CSV rows move from `model-calls.v2.csv` to `model-calls.v3.csv`: this is the one accepted visible change of Phase 7 for an Ollama-only config (NFR-704).
- **The usage report** (`scripts/usage-report.ps1`) reads schema 2 and 3 records. It classifies a record with `location` `remote` as a third source, "remote via harness", never as local work; a record without `location` is local, as today. Its text and JSON add, per provider and model: calls, tokens in and out, and cost (`cost_usd` summed; `n/a` when a record has none). The headline local share keeps its definition (FR-U05) with remote harness calls on the non-local side. The FR-509 measurement of a `develop` run sums local and remote steps apart.

### FR-713 - Data leaving the machine: the per-target opt-in

**Source:** USER
**Basis:** the brief (item 4); roadmap R-11, XR-04; D-704, D-705; F-06, F-25

1. **Where (D-705):** `<ApplicationData>\ai-harness\remote-optin.json`, where `<ApplicationData>` is `[Environment]::GetFolderPath('ApplicationData')` (normally `%APPDATA%`): outside every repository and every Claude Code session directory, written by the owner only; the harness only reads it. If that path lies inside the harness root or the target root, or an ancestor holds a `.git` file or folder, the opt-in counts as missing (`egress_not_allowed`, detail `optin_location_invalid`). A file named `remote-optin*.json` at the harness root, in `<harness>\.ai\`, at the target root or in `<target>\.ai-harness\` is ignored, with the warning `optin_copy_ignored` naming its path (RK-701).
2. **Content:** `{schemaVersion: 1, targets: [{root, providers[], parts[], approvedBy, approvedAtUtc, expiresAtUtc (or null)}]}`. `providers` names providers of the registry; `parts` lists the prompt parts (Context) that may be sent (D-704); `approvedBy` follows the `-ApprovedBy` rule of `approve`. **Root comparison (F-25):** both `root` and the run's target root are passed through `[IO.Path]::GetFullPath`, trailing separators are trimmed (except after a drive root), and the two strings are compared for equality, ordinal and ignoring case. 8.3 short names, `subst` drives, junctions and symbolic links are not resolved, so a target reached through another spelling does not match (fail closed); the README says so. A prefix never matches.
3. **The rule:** before any request or process start of a remote step, the harness checks that the file exists and parses, that an entry matches the target root, names the step's provider, has not expired, and lists every prompt part that the step's prompt holds. Otherwise the step is not made: `egress_not_allowed`, `model_called` false, nothing sent. This is not a trigger: the run stops with exit 2 and the message names the missing condition (the owner adds the opt-in and runs again).
4. A remote step is possible only in a CLI run with `-TargetPath`. The legacy scripts called directly, with no target, refuse a profile on a `remote` provider (`egress_not_allowed`).
5. **What is sent** (D-704): the same prompt as the local step, limited by the opt-in's `parts`: the full system text and prompt of the stage, that is the harness's agent file, contract and project instructions, and the target content the stage uses: the task, the spec (for revise and develop), the review (for revise) and the repository context files (`-Include`, `context`). Nothing else is read from the target for a remote step.
6. **Protection against writes by Claude Code (F-06, D-705):** the `PreToolUse` hook refuses any `Bash` or `PowerShell` command whose text names `remote-optin` (ignoring case), and `.claude/settings.json` denies `Edit` of the file (FR-717). Neither stops the owner, who writes the file outside Claude Code.

### FR-714 - The egress record

**Source:** USER
**Basis:** the brief (item 4: "Say what is sent, and record it"); F-01, F-24

Each remote step adds one entry to the manifest's new optional `egress[]`: `{stage, attempt, step, provider, providerType, endpointHost (or "claude-cli"), model, sentAtUtc, systemSha256, promptSha256, bytes, parts[] {name, chars, sha256}, contextFiles[] {path, sha256} (the run's context files that were in the prompt), optInSha256 (of the opt-in file as read), notCovered[]}`. For `claude-cli` the entry also holds `isolation {settingsSha256 (of the FR-705 literal), envSet [the variable names the runner set], callFolder}`. `notCovered[]` is a fixed list per type: empty for the HTTP types; for `claude-cli` `["managed-policy-instructions", "cli-own-traffic"]`, because a managed `CLAUDE.md`, managed settings and managed hooks cannot be excluded (FR-705), and the CLI's own essential traffic (for example its login) is not part of the prompt. Telemetry has `egress` true for that call. The prompt text itself stays only in `runs\<id>\prompts\` (O-12), as today; no content and no credential goes into the egress record. `status -Json` reports the egress count.

### FR-715 - Standalone use without Claude Code

**Source:** USER
**Basis:** the brief (item 5); Phase 6 D-606, FR-605; XR-09; AGENTS.md principle 9

A new README part "Using the harness without Claude Code" documents, with command lines for a plain PowerShell terminal:

1. Write the task and the spec (by hand or with `specify`; then `review`, `revise`); read every draft as `[UNTRUSTED DRAFT]`.
2. `approve -ApprovedBy <you>` the spec revision you read.
3. `develop`; read `runs\<id>\proposal\proposal.json` and `files\NN.txt` yourself (the human review).
4. `proposal check` (preview), then decide; write the verification lines into a `-Verify` file; `proposal check -Verify <file>` directly before copying.
5. Apply by hand: one `Copy-Item -LiteralPath` per `files[]` path; implement each change item you accept yourself.
6. Run each approved verification command yourself.
7. `record -Executor human -ApprovedBy <you> -Applied <paths> (-CommandFile <file> -ExitCode <n> | -NotVerified)`.
8. Roll back by git or the backup (Phase 6 FR-605) and confirm with `proposal check -RestoredFrom <n>`.

The part names what Claude Code adds and what the human then does instead: context selection for `-Include`; the `[CLAUDE REVIEW]` and the independent `harness-reviewer`; implementing `changes[]` items; the `ask` and `deny` rules and the `PreToolUse` hook (none of them exist in a plain terminal); the labels and the "verified only with `[CHECKED]`" discipline; the approval quoting of Phase 6 FR-603 step 3; the statement of the chain, the remote providers and the spend left before a workflow run (FR-707). The owner writes the opt-in file and the `spend` section by hand, as with Claude Code. Any other orchestrator (another agent tool, a script) uses the same CLI contract (`RUN_ID:`, `MANIFEST:`, exit codes 0 to 5, `status -Json`); `AGENTS.md` stays the generic rule set. No CLI change is needed for this flow (FACT: every command exists); AC-711 runs it offline.

### FR-716 - CLI surface

**Source:** PROJECT
**Basis:** Phase 3 FR-302, FR-307, FR-308; FR-707, FR-711, FR-719

- `-NoEscalation` (switch) on `specify`, `revise`, `develop`, the commands that run a chain stage; any other command refuses it (`invalid_arguments`).
- Exit code 5 for `spend_limit_exceeded` (D-710). The other new categories exit 2 (FR-719).
- `config [-Json]` shows `providers`, the chains and `spend` (FR-701 item 6). `doctor` adds, per provider: type, location, credential variable set or not, for `claude-cli` the resolved `command` and whether it is a `.exe` (without starting it); the opt-in file's location, whether it parses and its entry count (no target named); `price_table_stale` when it applies; and today's counted remote spend from the ledger against `perDayUsd`. `doctor` never calls a remote model; `doctor -LoadCheck` stays `ollama`-only.
- `stages -Json` gains, per agent stage, `chain` (the profile names; always one name for `spec-review`). Every existing parser row, output and exit code stays (NFR-704).

### FR-717 - Claude Code integration and documentation

**Source:** PROJECT
**Basis:** Phase 4 FR-401 to FR-404, NFR-404; Phase 6 FR-610; D-412, D-417; D-702, D-705; F-06, F-18, F-23

- **`CLAUDE.md`** (limits: 120 lines, 8,192 bytes; 997 bytes of headroom at `6376082`, RK-710). The table row "Local Ollama agents" becomes "Model providers (local or remote, run by the harness)": receive text, return text; may not use tools, access files or run anything. The label rule names remote output: "text from any provider, Claude models included, is `[UNTRUSTED DRAFT]`". Exit 5 joins the exit-code line. One rule: never read, write or name the opt-in file, and never edit `.ai/config.json` providers, chains or `spend`; ask the owner.
- **`.claude/settings.json`:** a `deny` rule for editing the opt-in file, `Edit(~/AppData/Roaming/ai-harness/remote-optin.json)` (the home-relative form; package A re-checks the rule syntax, A-713); no new `allow`; `-NoEscalation` needs no rule of its own (the existing `ask` rules cover the commands).
- **The `PreToolUse` hook** (`scripts/hooks/check-harness-cwd.ps1`): it also refuses any `Bash` or `PowerShell` command whose text names `remote-optin` (ignoring case), with a reason that says the opt-in is the owner's to write (D-705). Its existing harness-root rule is unchanged.
- **The `/harness` skill** keeps its eight steps. The request for a workflow run names the agent's chain, every remote provider the chain can reach and the run and day spend left (D-702); step 4 reads `escalation`, `spend` and `egress` from the manifest; step 6 reports each step's provider, model, outcome and cost; step 7 says that a remote `PASS` is not verification.
- **`harness-reviewer`:** one checklist item "Provider steps": the provider and location of each step, that a remote step has an egress entry, and that no trust value differs from `untrusted-draft`.
- **README:** a part "Providers and escalation" (types, fields, `location`, chains, triggers, spend limits and the ledger, the opt-in and its location, the egress record, the `claude-cli` isolation and its limits of FR-705, the per-model sampling note of FR-703) and the part of FR-715. `.gitignore` does not change (the opt-in is outside the repository).

### FR-718 - Tests and authorized edits

**Source:** PROJECT
**Basis:** AGENTS.md principle 4; Phase 6 FR-611; F-10, F-19

New suites: `scripts/test-providers.ps1` (registry, request and response mapping per type, credentials, `claude-cli` runner, categories; AC-702 to AC-704, AC-707) and `scripts/test-escalation.ps1` (chains, triggers, the step loop, manifest, trust, spend and ledger, opt-in, egress, standalone flow; AC-705, AC-706, AC-708 to AC-712). New library code in `scripts/lib/providers.ps1` (transports per type, the process runner, redaction, opt-in, spend ledger and egress functions); `agent-exec.ps1` dispatches on the provider type and keeps the Ollama path byte-identical. New test files: `tests\lib\provider-fake-host.ps1` (the Phase 7 fake host) and the golden `tests\golden\phase7-develop-manifest.json` (AC-701), created by package A from the code at `phase7-base` before any other change. Authorized edits of existing assertions, only: the registry tests' known-key lists (`providers`, `provider`, `chain`, `spend`, `charsPerToken`); the CLI parser and `stages` tables (`-NoEscalation`, `chain`); the telemetry field-order and `schema_version` assertions (the appended fields, version 3, the v3 CSV); the manifest schema cases (new optional keys, the FR-719 categories in the six enums); the CLI category map table (FR-719); `test-claude-integration.ps1` (the `CLAUDE.md` row, size, the `deny` rule, the hook samples, the skill and reviewer phrases); `test-usage-report.ps1` (the remote source, schema 3). `tests\lib\engine-fake-host.ps1` is not edited. No other existing assertion, golden or expected value changes.

### FR-719 - Error categories

**Source:** PROJECT
**Basis:** Phase 2 FR-212; Phase 3 FR-307, FR-308; D-710, D-711; F-05, F-09

**Project choices:** the run categories, `provider_unreachable`, the hint texts.

One table decides every new name. "Engine" means `Get-AgentErrorCategory` accepts it (its `-Category` set grows) and the engine may return it; "Run" is the run and stage `error.category`. Each name goes into all six schema enums that its kind needs: the run category enum at lines 19, 126, 165 and 268, the engine category enum at lines 20 and 269 (line numbers at `6376082`). The CLI category map (`cli.ps1` line 958) gains the rows.

| Name | Engine | Run category | Exit | Retried in the step | Trigger | Hint (no hint for a non-Ollama type names Ollama) |
|---|---|---|---|---|---|---|
| `auth_failed` | yes | `auth_failed` | 2 | no | yes | "The provider <name> refused the key in <VAR>." |
| `rate_limited` | yes | `rate_limited` | 2 | yes, unless `x-should-retry: false` | yes, after retries | "The provider <name> limited the request rate." |
| `provider_spend_limit` | yes | `provider_spend_limit` | 2 | no | yes | "The provider <name> reports a spend or billing limit." |
| `provider_refused` | yes | `provider_refused` | 2 | no | yes | "The model refused the request." |
| `provider_error` | yes | `provider_error` | 2 | no | yes | "claude -p failed (exit <n>)." |
| `provider_unavailable` | yes | `provider_unavailable` | 2 | no | yes | "<command> was not found, is not a .exe, or the call folder is in a repository." |
| `credential_missing` | yes | `credential_missing` | 2 | no | no (stop) | "Set the environment variable <VAR>." |
| `egress_not_allowed` | yes | `egress_not_allowed` | 2 | no | no (stop) | "Add an opt-in entry for this target and provider in <ApplicationData>\ai-harness\remote-optin.json." |
| `spend_limit_exceeded` | yes | `spend_limit_exceeded` | **5** | no | no (stop) | "Raise `spend` in .ai/config.json or wait for the next UTC day." |
| `transport_unreachable` (existing) | yes | `ollama_unreachable` for type `ollama`; the new `provider_unreachable` for the other types | 2 | no | yes (`load_error`) | per type; the Ollama hint unchanged |
| `http_4xx`, `http_5xx`, `transport_reset`, `transport_other` (existing) | yes | `http_error` (unchanged) | 2 | `http_5xx`, `transport_reset` as today | yes (after retries) | the Ollama hints unchanged for `ollama`; a provider-neutral hint for the other types |

The existing rows of the map and their hints for type `ollama` do not change (NFR-704). An engine category not in this table and not existing before is unknown: it is never a trigger, and the stage ends as `stage_failed` (FR-708).

## Non-Functional Requirements

### NFR-701 - Platform and no new dependency

**Source:** PROJECT
**Basis:** Phase 3 NFR-301; Phase 6 NFR-601; F-15

Windows PowerShell 5.1 and .NET Framework only, ASCII source, no SDK, no module from the PowerShell Gallery, no new executable except the user's own `claude.exe` for `claude-cli` and the Windows `taskkill.exe` (FR-705). HTTP goes through `Invoke-RestMethod` or `HttpWebRequest`, as today; TLS 1.2 or later is required for `https` endpoints (A-707). The CLI stays non-interactive.

### NFR-702 - No credential anywhere

**Source:** USER
**Basis:** the brief (item 1); FR-706

No credential value is written to any file, record or console line by any code path, including failures, exceptions, `doctor`, `config` and the spend ledger. The only places a value exists are the process environment, a transport's local variable, an outgoing header and, for `claude-cli` with `useApiKey`, the child's environment. The repository holds no key; tests use generated canary values (AC-707).

### NFR-703 - Nothing a provider returns is executed

**Source:** USER
**Basis:** XR-09; Phase 2 FR-207; Phase 5 NFR-503; Phase 6 NFR-603

`providers.ps1` and the provider paths of `agent-exec.ps1` contain no `Invoke-Expression`, `iex`, `[scriptblock]::Create`, `Add-Type`, `Start-Job`, `ExpandString`, call operator or dot-source on data, and pass no provider text to `-f`, a regex replacement or a wildcard path. The only process starts are the `claude-cli` runner, with the fixed argument vector of FR-705, and its `taskkill.exe` call with a numeric process id. No request carries a tool definition.

### NFR-704 - Backward compatibility

**Source:** USER
**Basis:** the brief (item 7); XR-01; Phase 6 NFR-604; F-16, F-19

A registry without `providers`, `chain` and `spend` (the shipped `.ai/config.json` and any v1 file) gives: byte-identical prompts and request bodies (goldens), the same calls in the same order, the same manifest values except the new optional keys (`escalation.enabled` false, `disabledBy` `no-chain`), the same exit codes, outputs and warnings, and telemetry records whose existing fields are unchanged except `schema_version` (3), with the new fields appended (`provider` `ollama`, `location` `local`, `cost_usd` 0). The one accepted visible change is the CSV file (`model-calls.v3.csv`, FR-712). The legacy scripts keep their parameters and exit codes (`-ResultFile` is a new optional parameter). `AGENTS.md` and `.ai/config.json` do not change.

### NFR-705 - Offline tests

**Source:** USER
**Basis:** the brief (item 6); Phase 2 FR-204; Phase 6 NFR-601; F-10

Every Phase 7 suite runs without a network, without Ollama, without `claude` and without a key: HTTP types through the injected `-Transport` with the FR-702 extension (the fake records header values only to compare them with the canary), `claude-cli` through an injected process runner (which also stands in for `taskkill.exe`). A tripwire fails the suite when a real transport or a real process start is reached. Expected values are literal tables; each key rule has a mutation proof (AC-703 to AC-709).

### NFR-706 - Write boundaries

**Source:** USER
**Basis:** XR-07; Phase 6 NFR-602; D-705

Phase 7 adds no target write. In the harness, only `runs\<id>\` (including the `cli\` records, `results\` and `proposal\step<k>\`) and `logs\` (including `logs\remote-spend\`) change. Outside the harness, the harness writes only the temporary `claude-cli` call folders under `<LocalApplicationData>\ai-harness\cli\` and deletes each after its call. The harness never writes `.ai\config.json`, `.ai\usage-report.json` or the opt-in file.

## Acceptance Criteria

"Suite" names the suite of FR-718. A mutation proof is a temporary edit, the suite run, and a hash-checked revert. The **base fixture** is a temp harness root with a registry holding one `ollama` profile, one local `openai-compatible` profile, one `anthropic` profile and one `claude-cli` profile (the remote ones with `timeoutSec` 600, `reservedOutputTokens`, `contextWindow` and `charsPerToken`), the shipped `defaults` (with `options.temperature` 0.2), a chain over all four for `developer`, a `spend` section, a price table, a temp target, a temp `ApplicationData` and `LocalApplicationData` (outside any repository) and an opt-in file for the target there.

### AC-701 - An Ollama-only config is unchanged

**Source:** USER
**Basis:** NFR-704; F-19

Verifies: FR-701, FR-716, NFR-704

With the shipped `.ai/config.json` and with a v1 fixture: the existing prompt and request goldens match byte for byte; every existing suite passes unchanged except the authorized edits of FR-718; a fake-transport `develop` run gives the manifest of the golden `tests\golden\phase7-develop-manifest.json` (stored by package A from the `phase7-base` code) apart from the new optional keys, after normalizing the volatile fields: the run id, every `*AtUtc` value and `durationMs`, `callId`, the temp roots inside paths, the git fields of `harness`, and the hashes of files that embed one of these; the same exit code and no new warning; the telemetry record's existing fields equal the old ones except `schema_version` 3; the CSV row is in `model-calls.v3.csv`. Mutation: a dispatcher that sends the Ollama request through the `openai-compatible` path fails the golden.

### AC-702 - Registry validation of providers, chains and spend

**Source:** PROJECT
**Basis:** FR-701, FR-706, FR-707, FR-711

Verifies: FR-701, FR-706, FR-707, FR-711

Each of these is `registry_invalid` with its code, before any network call: an unknown `type`; a provider named `ollama`; a profile naming a missing provider; an `apiKey` (and each other key of FR-706 item 2) in a provider, in `defaults`, in `defaults.options` and in a profile's `options`, in any letter case; a `baseUrl` with user info or a query; an `apiKeyEnv` of `lower-case`; a remote provider without `apiKeyEnv`; a `claude-cli` `command` with a space-separated argument; a remote profile without `reservedOutputTokens`, `contextWindow` or `charsPerToken`, and one with `timeoutSec` 601; a chain with an unknown profile, a repeated profile, 5 entries, or a first entry other than `profile`; a chain on `spec-reviewer`; a negative `spend` value. `location` is `local` for `http://127.0.0.1:1234/v1`, `remote` for `https://api.openai.com/v1`, and `local` for the implicit `ollama` provider with a non-loopback URL (with the warning `non_loopback_ollama_url`); a `location` key in the config is ignored with a warning.

### AC-703 - Request, response and category mapping per type

**Source:** USER
**Basis:** FR-702 to FR-704, FR-719

Verifies: FR-702, FR-703, FR-704, FR-719, NFR-703

With the fake host per type: the body keys equal the whitelist exactly (a literal table); the `anthropic` body built from the base fixture (shipped `defaults.options` with `temperature` 0.2) has no `temperature`, `top_p`, `top_k` or `num_ctx`, and the load gives no `option_not_sent` warning for them; no body holds `tools`, `functions`, `tool_choice` or `mcp_servers`; the URL is the documented path; the header names are the documented ones, with `systemRole` `developer` giving a `developer` message. Each response row of FR-702 gives the expected text or category (literal fixtures: `length`, `content_filter`, `tool_calls`, `refusal`, `tool_use`, `max_tokens`, `model_context_window_exceeded`, null content, `<think>` blocks, `reasoning_content` counted as thinking and absent from the text). Errors: 401 gives `auth_failed`; 402 gives `provider_spend_limit`; `enforced_spend_limit_reached` with status 400 and with status 429 gives `provider_spend_limit` and is not retried; 429 with `retry-after: 3` waits 3 s through the injected sleep; 429 and 503 with `x-should-retry: false` are not retried; 504 and 529 are `http_5xx` and retried; an error object body gives its `message` as the detail. Each row of FR-719 gives its run category, exit code and hint, and no hint for a non-Ollama type contains "Ollama"; `transport_unreachable` on an `anthropic` provider gives `provider_unreachable`. Mutation: a body builder that copies `options` unfiltered fails.

### AC-704 - The `claude-cli` runner

**Source:** USER
**Basis:** FR-705

Verifies: FR-705, NFR-703

With a fake process runner: the argument vector equals the literal list of FR-705, with the settings literal byte for byte; the call folder is under the fixture `LocalApplicationData`, outside the harness root and the target root, empty at the start except the system prompt file, and deleted after the call, and `runs\<id>\cli\<callId>.json` holds the record; with `LocalApplicationData` inside a temp git repository (a `.git` folder above it) nothing is started and the category is `provider_unavailable` (`call_folder_in_repository`); stdin holds the prompt bytes exactly (UTF-8, no BOM); `ANTHROPIC_API_KEY` set in the parent is absent from the child's environment, and present (from `apiKeyEnv`) with `useApiKey` true; `CLAUDE_CODE_DISABLE_AUTO_MEMORY` and `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` are `1` in the child even when the parent sets them to `0`; a `command` resolving to `claude.cmd` is refused before the start; JSON stdout with `result` gives the text and the reported cost; `is_error` true, exit 1, a non-JSON stdout, a missing `result`, a timeout (the fake never returns; the runner's `taskkill.exe /PID <n> /T /F` call is observed) and a missing executable give their categories. A static scan finds none of the forbidden flags of FR-705 in the code and `--settings` only next to the literal. Mutations: dropping `--tools ""` from the vector, and a settings literal without `disableAllHooks`, fail.

### AC-705 - Escalation order, triggers and the step loop

**Source:** USER
**Basis:** FR-707, FR-708, FR-709

Verifies: FR-707, FR-708, FR-709

A literal table, one row per trigger of FR-708 and per chain stage: the first step fails with the trigger's signal and the second step is made with the next profile. No second step for: a `valid` proposal; `needs_input`; a proposal `invalid` with `stale_context`; `context_budget_exceeded` as a warning in `warn` mode; a cancelled stage; a step result file that is missing, unparsable or holds an unknown category (the stage ends as `stage_failed`, `step_result_unknown`); a row where telemetry is unwritable still escalates on the step result file's category. The last step's failure ends the stage with that step's category; `-NoEscalation`, `-Profile` and `-Model` make one step and the warning. After a two-step `develop` (step 1 `invalid` with a parse error, step 2 `valid`): the stage list has exactly one `develop-generate` and one `proposal-parse` record for the attempt, each step's `check` holds its parse result, `runs\<id>\proposal\` holds the step 2 files only, and `proposal\step1\` and `proposal\step2\` exist; a `proposal check` preview on that run reads `proposal\` only. Each step is in `escalation.steps[]` with its profile, provider, type, location, model, trigger and output hash, and the step files exist. Mutations: a chain walked in reverse, a `FAIL` verdict treated as a trigger, and a trigger taken from telemetry instead of the step result, fail.

### AC-706 - Trust is unchanged

**Source:** USER
**Basis:** FR-710

Verifies: FR-710

After runs whose kept step is local, `openai-compatible`, `anthropic` and `claude-cli`: every model artifact and the proposal document have `trust` `untrusted-draft` and the right `producedBy`; `verification[]` is empty; the target is byte-identical apart from the artifacts of the existing commands. A static scan finds no assignment of `trust` that reads a provider, location, model or step. Mutation: `trust = 'deterministic-check'` for a remote step fails.

### AC-707 - No credential leaks

**Source:** USER
**Basis:** FR-706, NFR-702

Verifies: FR-706, NFR-702

The suite sets a canary key (a new GUID-based value per run) in the variable named by `apiKeyEnv`, runs every type through success, an HTTP 401 whose fake body echoes the key, an error body that echoes the key after 490 other characters, a CLI failure whose fake stderr and stdout echo it, a `doctor`, a `config -Json` and a `status -Json`, and then searches every file under the run folder, `logs\` (the spend ledger included), the temp target, the temp `ApplicationData` and `LocalApplicationData` and the captured console for the canary (and its Base64 form): none is found, and `[REDACTED]` appears where the echo was. The fake transport saw the canary in exactly the documented header. A missing variable gives `credential_missing` with no request. Mutations: logging the request headers, skipping the redaction, and redacting after the 500-character cut (the echo at character 490 then leaks a prefix of the key) are caught.

### AC-708 - The opt-in is enforced

**Source:** USER
**Basis:** FR-713, FR-714

Verifies: FR-713, FR-714

For a remote step, each of these makes no request (the fake transport's and runner's call counts stay 0) and stops with `egress_not_allowed`, exit 2: no opt-in file; an unparsable one; an entry for another root; an entry for another provider; an expired entry; an entry without `repository-context` while the prompt holds context files; an opt-in file placed only in `<target>\.ai-harness\`, at the target root, in `<harness>\.ai\` or at the harness root (each also gives `optin_copy_ignored`); an `ApplicationData` inside the harness root (`optin_location_invalid`); a legacy script called with a remote profile. Root comparison rows: the same root with a trailing separator and in another letter case matches; `C:\t` does not admit `C:\t2`. With a valid entry, the step is made and `egress[]` holds the FR-714 fields with literal hashes, the `notCovered[]` list of the type, the `claude-cli` `isolation` with the hash of the literal, and no content. A local step needs no opt-in. Mutations: an opt-in check that compares roots by prefix; an opt-in check made after the request (the fake's call count is then 1); an opt-in read from the target-side file; each fails.

### AC-709 - The spend stop and the ledger

**Source:** USER
**Basis:** FR-711

Verifies: FR-711, FR-716

With literal prices and fixture ledger files: an attempt whose estimate passes `perRunUsd` by 0.01 USD is not made, and the run exits 5 with the `ERROR: spend_limit_exceeded` line naming `run`; the same for the day (only today's ledger file counts; yesterday's file is not read); the call-count limits count steps, and a retried 429 counts once as a step and twice in USD; a reserve without a settle counts at its estimate; a remote model without a price (`price_missing`, exit 5); an attempt exactly at the limit is made; local steps never stop; the reported cost replaces the estimate after a `claude-cli` step; `--max-budget-usd` carries the smaller remaining amount. Fail-closed rows: a ledger folder that cannot be written makes no request and exits 5 (`ledger_unwritable`); a settle that cannot be written stops the chain before the next remote attempt; with telemetry unwritable and the ledger fine, the limits still hold. Warnings: `price_table_stale` with `retrieved` 31 days before the run date and not with 30; `price_tier_not_modeled` for an entry with `modeledUpToTokens` below the estimate. Mutations: a check with `>=` instead of `>`, a day total that counts yesterday's file, and a day total that ignores unsettled reserves, fail.

### AC-710 - Telemetry and the usage report

**Source:** USER
**Basis:** FR-712

Verifies: FR-712

The telemetry record of each type has `schema_version` 3, the appended fields with literal values, and the existing fields in their order; the CSV rows go to `model-calls.v3.csv`, which is created when missing and never mixed with the v2 file. `usage-report.ps1` on a fixture log with schema 2 local records and schema 3 local and remote records reports the remote records as "remote via harness", not as local; the local share equals the literal expected value; per-provider calls, tokens and cost match. Mutation: a report that counts remote records as local fails.

### AC-711 - Standalone flow

**Source:** USER
**Basis:** FR-715

Verifies: FR-715

Offline, with a fake provider: `approve`, `develop`, `proposal check -Verify`, a copy of the files by the suite (as a human would), and `record -Executor human` succeed from a plain PowerShell process with no Claude Code variable set; the application record has `executor` `human`. The README part exists and names each step and each Claude Code addition of FR-715.

### AC-712 - CLI surface and categories

**Source:** PROJECT
**Basis:** FR-707, FR-709, FR-716, FR-719

Verifies: FR-707, FR-709, FR-716, FR-719, NFR-704

Parser rows: `-NoEscalation` on `specify`, `revise` and `develop`, refused on `review` and every other command; `-Model` (and `AI_HARNESS_MODEL`) with an agent whose profile is on a non-Ollama provider and no `-Profile` is refused (`model_override_remote`), and accepted with `-Profile`; `stages -Json` shows `chain`; `config -Json` and `doctor` show providers, the opt-in location and count and today's spend, without values. `status -Json` of a two-step run shows the run `escalation` and `spend` summaries and the egress count, and the text form shows the line `escalation: 2 steps, 1 remote, <x> USD counted`. Each FR-719 run category validates in the schema, at all six enums, and maps to its exit code. Every existing CLI case passes unchanged.

### AC-713 - Claude Code files

**Source:** PROJECT
**Basis:** FR-717

Verifies: FR-717

`test-claude-integration.ps1` with the FR-718 edits: the `CLAUDE.md` row and label sentence, exit 5, the opt-in rule; the file is at most 120 lines and at most 8,192 bytes (the byte count is asserted); the `deny` rule; the hook refuses literal `Bash` and `PowerShell` samples that name `remote-optin` (for example `Set-Content "$env:APPDATA\ai-harness\remote-optin.json"` and `echo x > ~/AppData/Roaming/ai-harness/Remote-OptIn.json`) and still allows a sample that does not; the skill keeps eight steps and names the chain, the remote providers, the spend left, `escalation`, `egress` and the remote `PASS` rule; the reviewer keeps exactly Read, Grep, Glob.

### AC-714 - Live escalation (manual)

**Source:** USER
**Basis:** AGENTS.md principles 4 and 7; F-01, F-19

Verifies: FR-705, FR-708, FR-711, FR-713, FR-714

The owner, on a throwaway target under TEMP, with an opt-in for it and `spend.perRunUsd` at most 1.00 USD: one `develop` run whose chain is the local profile then one remote profile (the owner's choice of `anthropic` with their key or `claude-cli` on their plan), with the local step forced to fail deterministically by a local profile whose model is not installed (`model_not_installed`, a `load_error`). Recorded: both steps in the manifest, the egress entry, the counted and reported cost against the price table, the ledger records, the telemetry record, a search of `runs\` and `logs\` for the key (none). For `claude-cli` also: the argument vector as started; whether any user-level hook ran; and a canary `CLAUDE.md` placed in `<LocalApplicationData>\ai-harness\cli\` (above the call folder) holding an instruction to start the answer with a unique word, with the record of whether that word appears in the output. One model call per provider.

### AC-715 - Footprint and regression

**Source:** PROJECT
**Basis:** NFR-704; Phase 6 AC-613

Verifies: FR-718, NFR-701, NFR-705, NFR-706

`git diff --name-status phase7-base` shows only the Affected Files; `scripts\test-all.ps1` offline passes with two more suites than at `phase7-base`; the tripwire of NFR-705 finds no network use and no process start in any Phase 7 suite; after the suites, no folder is left under the fixture `LocalApplicationData\ai-harness\cli\`.

## Traceability Matrix

Inverse of the `Verifies:` lines; the two must stay identical.

| Requirement | Acceptance criteria |
|---|---|
| FR-701 | AC-701, AC-702 |
| FR-702 | AC-703 |
| FR-703 | AC-703 |
| FR-704 | AC-703 |
| FR-705 | AC-704, AC-714 |
| FR-706 | AC-702, AC-707 |
| FR-707 | AC-702, AC-705, AC-712 |
| FR-708 | AC-705, AC-714 |
| FR-709 | AC-705, AC-712 |
| FR-710 | AC-706 |
| FR-711 | AC-702, AC-709, AC-714 |
| FR-712 | AC-710 |
| FR-713 | AC-708, AC-714 |
| FR-714 | AC-708, AC-714 |
| FR-715 | AC-711 |
| FR-716 | AC-701, AC-709, AC-712 |
| FR-717 | AC-713 |
| FR-718 | AC-715 |
| FR-719 | AC-703, AC-712 |
| NFR-701 | AC-715 |
| NFR-702 | AC-707 |
| NFR-703 | AC-703, AC-704 |
| NFR-704 | AC-701, AC-712 |
| NFR-705 | AC-715 |
| NFR-706 | AC-715 |

## Affected Files

| File | Change | Requirements | Package (D-709) |
|---|---|---|---|
| `scripts/lib/providers.ps1` (new) | transports per type, process runner, redaction, opt-in, spend ledger, egress record | FR-702 to FR-706, FR-711, FR-713, FR-714 | A, C, D |
| `scripts/lib/agent-exec.ps1` | dispatch on the provider type; new engine categories, hints and error parsers; transport extension; the Ollama path unchanged | FR-702, FR-708, FR-719 | A |
| `scripts/lib/config.ps1` | `providers`, `provider`, `chain`, `spend`, `charsPerToken`, `location`, remote profile rules, options per type, the credential key rule | FR-701, FR-706, FR-707, FR-711 | A |
| `scripts/lib/cli.ps1`, `scripts/lib/workflow.ps1`, `scripts/lib/run-manifest.schema.json` | the step loop per chain stage, the step result, the proposal step folders, `-NoEscalation`, the override rule, exit 5, manifest keys, the six enums, the category map, `config`, `doctor`, `stages`, `status` | FR-707 to FR-709, FR-711, FR-716, FR-719 | B, C |
| `scripts/lib/telemetry.ps1`, `scripts/usage-report.ps1` | appended fields, schema 3, the v3 CSV, the remote source | FR-712 | C |
| `scripts/run-agent.ps1`, `scripts/revise-spec.ps1`, `scripts/propose-change.ps1`, `scripts/review-spec.ps1` | pass the provider through; `-ResultFile`; refuse a remote profile without a target | FR-708, FR-713 | B |
| `scripts/hooks/check-harness-cwd.ps1`, `.claude/settings.json` | the `remote-optin` refusal; the `deny` rule | FR-713, FR-717 | A |
| `scripts/test-providers.ps1`, `scripts/test-escalation.ps1`, `tests/lib/provider-fake-host.ps1`, `tests/golden/phase7-develop-manifest.json` (new); the FR-718 edits | AC-701 to AC-713, AC-715 | FR-718 | all |
| `CLAUDE.md`, `.claude/skills/harness/SKILL.md`, `.claude/agents/harness-reviewer.md`, `README.md` | FR-715, FR-717 | FR-715, FR-717 | E |
| This spec, `docs/audits/*phase7*` | traceability | all | all |

Not modified: `.ai/config.json` (the owner adds providers, chains and `spend`), `.ai/usage-report.json` (the owner's prices and the optional `modeledUpToTokens`), `.gitignore`, `AGENTS.md`, `.ai/agents/*`, the existing goldens, `tests/lib/engine-fake-host.ps1`, `proposal.ps1`, `application.ps1`, `docs/roadmap/modernization-roadmap.md` (the owner's edit, D-708).

## Execution Order

One package per session. After each: its suites, `scripts\test-all.ps1` offline once as the final run, the mutation proofs its criteria name, a report `docs/audits/<date>-phase7-<pkg>.md`, a commit after each step (the owner's PC is unstable), then **stop for review**. Nothing is pushed; the owner integrates. Six packages, A to F (D-709).

| Step | Package | Needs | Live? | Exit check |
|---|---|---|---|---|
| 0 | Independent review of Revision 0 (done); owner decisions D-701 to D-716 (done); Revision 1 (this); **the owner's roadmap edit of D-708**; the owner merges this revision and tags `phase7-base` | Rev 0 | no | recorded |
| 1 | **A** registry (`providers`, `chain`, `spend`, remote profile rules), credentials and redaction, `openai-compatible` and `anthropic` transports with the fake host, the categories of FR-719, the opt-in check with its hook refusal and `deny` rule (a remote provider cannot be reached before they exist), the AC-701 golden first. **Precondition:** the roadmap shows "cloud model integration in the harness" as `[M]` for Phase 7 (D-708); if not, package A stops and reports | 0 | no | AC-701, AC-702, AC-703, AC-707 (HTTP part), AC-708 (check part), AC-713 (hook and `deny` part) |
| 2 | **B** chains, triggers, the step loop in the CLI and the child scripts, the step result, the proposal step folders, manifest keys, trust, the egress record | A | no | AC-705, AC-706, AC-708 |
| 3 | **C** spend limits, the ledger, exit 5, telemetry fields, usage report | B | no | AC-709, AC-710, AC-712 |
| 4 | **D** `claude-cli` runner and isolation (re-check DOC-01 and DOC-04 against the documentation of that day first) | C | no | AC-704, AC-707 (CLI part) |
| 5 | **E** README parts, `CLAUDE.md`, skill, reviewer, standalone flow test | D | no | AC-711, AC-713 |
| 6 | **F** live escalation | E | **yes**, one call per provider | AC-714 |
| 7 | Final QA by an independent session; tag `phase7-done` (owner) | all | no | AC-701 to AC-715 |

## Edge Cases

- **Every step fails.** The stage fails with the last step's category; the manifest lists all steps; the target holds the last step's artifact only where the existing commands write one (a spec), marked `untrusted-draft`.
- **The local step succeeds but is poor** (a valid but wrong proposal). No escalation: quality is judged by the reviews and the owner, not by the harness.
- **A remote step returns `needs_input`.** It ends the stage as `needs_input` (exit 3), whatever step produced it (D-707).
- **A proposal is `invalid` because the target changed** (`stale_context`). The stage stops; no stronger model can fix the target's state (D-711 iii).
- **The spend runs out in the middle of a chain.** The run stops with exit 5 before that attempt; earlier steps stay recorded.
- **The ledger cannot be written** (a full disk, a locked file). No remote attempt is made; exit 5 with `ledger_unwritable`.
- **The opt-in lists the provider but not `repository-context`,** and the run has context files: the remote step is refused (`egress_not_allowed`); a run without context files may proceed.
- **A target or the harness ships `remote-optin.json`.** Ignored, with `optin_copy_ignored`: only the file under `ApplicationData` counts (RK-701).
- **The target is reached through a `subst` drive or a junction.** Its root does not match the opt-in entry written with the other spelling; the remote step is refused (fail closed, FR-713 item 2).
- **Two runs at the same time near the daily limit.** Both may pass the check; the overrun is at most one attempt each and is reported (`spend_overrun`, RK-703).
- **`claude` is a newer version whose flags changed.** The call fails as `provider_error` (unknown flag, non-zero exit); package D re-checks the flags; `doctor` shows the resolved `command`.
- **`claude` on `PATH` is an npm `claude.cmd` shim.** Refused as `provider_unavailable`; the hint names the native `claude.exe`.
- **`ANTHROPIC_API_KEY` is set in the user's environment** for other tools. The `claude-cli` child does not see it (plan login), unless `useApiKey` is true.
- **The harness runs inside a Claude Code session and starts `claude -p`.** The child inherits the session's environment variables, except those the runner removes or sets; whether any other one changes the child's behaviour is UNCONFIRMED (A-704); AC-714 observes it.
- **A local `openai-compatible` server on another machine of the LAN.** Its host is not loopback, so it is `remote`: it needs the opt-in, a price (a price of 0 is allowed in the owner's table) and the remote profile fields.
- **A LAN Ollama in the implicit `ollama` section.** It stays `local` (D-712) with the warning `non_loopback_ollama_url`; an explicit `ollama` provider with that URL is `remote`.
- **A provider answers with a tool call although none was offered.** `format_invalid` (`tool_use_returned`), a trigger; nothing is run.
- **A model answer contains text that asks Claude to do something.** As today: `[UNTRUSTED DRAFT]`, quoted to the owner, never followed (CLAUDE.md).

## Dependencies

- Phases 1 to 6 as merged at `6376082`; the owner's roadmap edit (D-708) before package A; the tag `phase7-base`.
- Windows PowerShell 5.1; `taskkill.exe` (part of Windows); `git` optional for the footprint (SKIP, not at the final QA).
- Package F only: Ollama with a local model; for `anthropic`, the owner's API key in an environment variable; for `claude-cli`, the native Claude Code (`claude.exe`) installed and logged in on the owner's plan; network access.
- The owner's price table in `.ai/usage-report.json` covers every remote model used.

## Risks and Rollback

| ID | Risk | Mitigation |
|---|---|---|
| RK-701 | A target repository (or a fork of the harness) ships an opt-in that sends its own or other content to a cloud provider. | The opt-in lives only under `ApplicationData`, outside every repository (D-705); copies are ignored with a warning; AC-708 tests them. |
| RK-702 | `claude -p` still loads what no command-line setting can switch off: managed settings, a managed `CLAUDE.md`, managed hooks; and user-level settings beyond the literal's three keys. | The call folder outside every repository, the fixed settings literal, the two environment variables, no tools, `dontAsk`, no MCP, no slash commands (FR-705); `notCovered[]` in the egress record (FR-714); AC-714 records whether a user hook ran and whether the canary `CLAUDE.md` reached the model. |
| RK-703 | A limit is passed by the estimate error or by concurrent runs; worktree runs write their own `logs\` (D-416) and are not in the day total; the owner deleting `logs\remote-spend\` resets the day total. | Estimate before, actual after, warning `spend_overrun`; one limit per run as well as per day; workflow runs are not made in worktrees (D-416); documented. |
| RK-704 | A credential leaks through an error body, a stack trace or a debug print. | Redaction before the cut of every stored provider text, NFR-702, the canary test AC-707 with three mutations. |
| RK-705 | Target secrets in context files reach a cloud provider. | The opt-in names the parts; XR-04's sensitive-file exclusion; the egress record lists every file sent; the content scan stays `[O]`. |
| RK-706 | Escalation hides a weak local setup and raises cost. | Telemetry and the usage report show steps per provider; escalation is off until the owner adds a chain. |
| RK-707 | A remote output is treated as more trustworthy than a local one. | FR-710, AC-706, the `CLAUDE.md` label sentence; the reviewer never escalates (D-706). |
| RK-708 | Provider APIs and `claude -p` flags change (for example a later API version removing more parameters). | Request whitelists in one file; `apiVersion` in the config; package D re-checks DOC-01; `provider_error` instead of a silent change. |
| RK-709 | Plan usage limits of `claude-cli` are reached during a run. | `provider_error` or `rate_limited`, a trigger to the next step or the end of the chain; the owner's choice of chain. |
| RK-710 | `CLAUDE.md` passes its 8,192-byte limit: 7,195 bytes at `6376082` leave 997 bytes for the row, the label sentence, exit 5 and the opt-in rule. | One row, one sentence and one rule there; details in the README; AC-713 asserts the byte count. |
| RK-711 | A long non-streaming remote call is cut by a network idle timeout. | `timeoutSec` at most 600 for remote profiles (D-713); streaming stays out of scope and the risk is accepted (D-716). |

**Rollback of the phase.** Revert packages E to A in reverse order; remove `providers`, `chain` and `spend` from the owner's config (the loader then behaves as at `phase7-base`). No data migration; v3 telemetry files, ledger files and egress records can be deleted by the owner, and so can the opt-in file and `<LocalApplicationData>\ai-harness\`.

## Owner Decisions

The owner's words, in reply to the table of recommendations: "Accept all". D-701 to D-712 decide OQ-701 to OQ-712 of Revision 0; D-713 to D-716 are new.

- **D-701** (OQ-701) all four provider types: `ollama`, `openai-compatible`, `anthropic` and `claude-cli`. `claude-cli` comes in its own late package (D) with the isolation of F-01 and F-02: its call folder is outside every repository and outside the harness; it runs with one fixed literal `--settings` JSON (`disableAllHooks` true, `autoMemoryEnabled` false, `claudeMdExcludes` for every `CLAUDE.md`); it sets `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1`, and `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` (the documentation confirms the variable, DOC-01). No config value enters that JSON. Managed settings remain the residual RK-702 (FR-701, FR-705).
- **D-702** (OQ-702) escalation is automatic inside the run, within the opt-in and the spend limits; `-NoEscalation` turns it off. The `/harness` skill's request for a workflow run names the agent's chain, every remote provider it can reach and the remaining spend, so the owner's yes covers them. The contrast with D-614 is recorded (F-18) (FR-707, FR-717).
- **D-703** (OQ-703) spend limits: 2.00 USD and 10 remote calls per run; 10.00 USD and 40 remote calls per UTC day. `claude-cli` counts with its API-equivalent cost (FR-711).
- **D-704** (OQ-704) a cloud step gets the same prompt as the local step, limited by the opt-in's `parts` (FR-713).
- **D-705** (OQ-705) the opt-in file lives outside every repository and every session directory: `%APPDATA%\ai-harness\remote-optin.json`, written by the owner only. A copy inside the repository or the target is ignored, with a warning. The `PreToolUse` hook refuses any shell command that names `remote-optin`, and an Edit/Write deny rule covers the path too (F-06) (FR-713, FR-717).
- **D-706** (OQ-706) escalation chains are allowed for `spec-generate`, `spec-revise` and `develop-generate` only, never for the reviewer agent: the reviewer's independence from Claude Code is kept. This differs from Revision 0's recommendation (a). The shipped config has no chain (FR-707).
- **D-707** (OQ-707) `needs_input` never triggers escalation (FR-708).
- **D-708** (OQ-708) the roadmap row "cloud model integration in the harness" moves from `[X]` to `[M]` for Phase 7; the decision "Ollama agents remain local" becomes "model providers stay text-only, local first". The owner makes the roadmap edit before package A (or approves it in Revision 1's diff); this spec makes it a precondition of package A and does not edit the roadmap (Execution Order).
- **D-709** (OQ-709) six packages, A to F; the opt-in check lands in A (Execution Order).
- **D-710** (OQ-710) the spend stop exits with the new exit code 5, category `spend_limit_exceeded`. Renames (F-08): config section `spend`, the spend names `spend*` (`spend_overrun`, the run summary `spend`). The existing `budget_exceeded` warning is untouched (FR-711, FR-716, FR-719).
- **D-711** (OQ-711) (i) provider errors trigger escalation: `auth_failed`, `rate_limited` after retries, `provider_spend_limit`, `provider_error`, `provider_unavailable`, `provider_refused`, and HTTP and transport errors after retries. (ii) `context_budget_exceeded` triggers only when `budgetMode` is `enforce`. (iii) an `invalid` proposal triggers only when none of its validation errors is of a target-state kind (`stale_context`, `replace_without_full_context`); otherwise it stops. An unknown category is never a trigger, and the stage fails (F-05) (FR-708, FR-719).
- **D-712** (OQ-712) the implicit `ollama` provider stays `local` whatever its URL; the `non_loopback_ollama_url` warning stays. An explicit `ollama` provider follows the loopback rule (FR-701).
- **D-713** (new, from F-12) remote profiles: `timeoutSec` is at most 600 for non-streaming remote calls; `reservedOutputTokens` (`max_tokens`), `contextWindow` and `charsPerToken` are required per remote profile, with no Ollama-tuned default; `defaults.options` (for example `temperature`, `num_ctx`) apply only to `ollama` profiles (F-03) (FR-701).
- **D-714** (new) retries: `perRunRemoteCalls` counts steps, not HTTP attempts; every HTTP attempt, retries included, counts toward USD; the remote `maxAttempts` default is 2 and `retryBackoffSec` 5; `x-should-retry` false is honored (F-11) (FR-703, FR-704, FR-711).
- **D-715** (new, from F-26) the price table is `.ai/usage-report.json`, tracked in git; a warning when its `retrieved` date is more than 30 days old; a warning when a prompt is above a tier that the table does not model (FR-711).
- **D-716** (new) streaming stays `[O]` (out of scope) for every provider type; the F-12 risk is accepted within the 600-second cap (Goal, RK-711).

2026-12-04, package A open questions; the owner's words: "Perfecte proseguim com cregues convenient" (accepting the four recommendations).

- **D-717** (package A, Q1) the FR-204 static assertion may be edited, minimally: `Invoke-OllamaHttp` stays the only function that calls `Invoke-RestMethod`, and it adds `-Headers` only when Purpose is `provider-call` and `Headers` is non-empty. The Ollama request stays unchanged byte for byte (AC-701). It is the default transport of the HTTP provider types and replaces the `no_default_transport` fail-closed path. `tests\lib\engine-fake-host.ps1` is not edited (FR-718). Header values are never logged, stored or printed (FR-702, FR-706).
- **D-718** (package A, Q3) the interpretations of the package A report (`docs\audits\2026-12-03-phase7-a.md`, "Interpretations") are accepted:
  - an explicit `ollama` provider uses `url`;
  - every opt-in part longer than 0 characters must be listed, `template` included, and unknown parts fail closed;
  - the opt-in entry rules and detail codes;
  - a named `apiKeyEnv` is required on a local `openai-compatible` provider;
  - Anthropic text blocks are joined with no separator;
  - answer text is redacted;
  - `<think>` blocks are removed without a regular expression;
  - the order of the error detail;
  - the provider of `parametersFrom`, also with `-Model`;
  - the registry error codes.
- **D-719** (package A, Q2 and Q4) the `cli.ps1` category map rows and the `run-manifest.schema.json` enums for the FR-719 names stay in package A. The `PreToolUse` refusal of `remote-optin` keeps its six Bash spellings, and package E re-checks the hook filter's case sensitivity.

2026-12-06, package B open questions; the owner's words: "Ja esta preparat, podem proseguir!" (accepting the two recommendations).

- **D-720** (package B, Q1) the static parameter pins of AC-216, AC-302 and FR-506 (`test-engine-callsites-*.ps1`, `test-harness-workflow.ps1`, `test-propose-change.ps1`) may gain `-ResultFile`, `HarnessRoot` and `TargetRoot`, as implied by FR-708 and FR-713 item 4.
- **D-721** (package B, Q2) suites may redirect the opt-in base folder by a one-line patch of a temporary copy of `lib\providers.ps1` (asserting exactly one match); the tracked file and FR-713's single opt-in location are unchanged; no test-only parameter is added.
2026-12-06, package C open questions; the owner's words: "Perfecte, podem proseguir" (accepting the four recommendations).

- **D-722** (package C, Q1) the one-line edit of `tests\lib\engine-fake-host.ps1:626` from `schema_version` 2 to 3 is authorized (the FR-718 `schema_version` assertion, in the protected file); nothing else in that file changes.
- **D-723** (package C, Q2) an unreadable ledger stops the attempt with `spend_limit_exceeded`, detail `ledger_unreadable` (distinct from `ledger_unwritable`).
- **D-724** (package C, Q3) the `manifest.ps1` invariant allows exit 5 only for a failed run with category `spend_limit_exceeded`.
- **D-725** (package C, Q4) costs in the CSV and the console use fixed decimal notation with the invariant culture (e.g. `0.00003`), never exponent notation.

2026-12-07, package D review; owner decisions accepted 2026-12-07.

- **D-726** (package D review) the `claude-cli` child environment drops every variable named by any registry provider's `apiKeyEnv`. The exception is `ANTHROPIC_API_KEY`, which stays when `useApiKey` is true. The code is `Get-ProviderCliEnvironmentChanges` in `scripts/lib/providers.ps1`; `scripts/test-providers.ps1` has an AC-704 environment row and a mutation proof (an environment that keeps another provider's key fails).
- **D-727** (package D review, Q1) `scripts/test-escalation.ps1` may make a second one-line patch of the temporary copy of `lib\providers.ps1`, under the D-721 rules (exactly one match asserted; temp copy only; no test-only parameter): the default process host (`New-ProviderCliProcessHost`) is replaced by a fake, so one `claude-cli` step runs end to end through the CLI. The suite asserts that the manifest's `egress[]` entry holds `isolation` {`settingsSha256`, `envSet`, `callFolder`} and that the manifest validates against the schema.

## Open Questions

None for the owner. Every question of Revision 0 is closed:

- **OQ-701** (providers in v1, `claude-cli` strictness): closed by D-701.
- **OQ-702** (automatic or asked escalation): closed by D-702.
- **OQ-703** (spend defaults, `claude-cli` counting): closed by D-703.
- **OQ-704** (context sent to a cloud provider): closed by D-704.
- **OQ-705** (the opt-in form): closed by D-705.
- **OQ-706** (which stages may escalate): closed by D-706.
- **OQ-707** (`needs_input` as a trigger): closed by D-707.
- **OQ-708** (the roadmap's `[X]` item): closed by D-708.
- **OQ-709** (the package split): closed by D-709.
- **OQ-710** (the exit code of the spend stop): closed by D-710.
- **OQ-711** (other trigger signals): closed by D-711.
- **OQ-712** (the implicit `ollama` provider's location): closed by D-712.

Checks left to the packages, not to new decisions: the `deny` rule syntax for a home-relative path (A-713, package A); the `claude -p` JSON fields (A-703) and the `claudeMdExcludes` match on Windows paths (A-712), package D and AC-714.

## Assumptions

- **A-701:** the 10 MB stdin cap of `claude -p` applies to bytes; the prompts of this harness are far smaller (16k-token windows). Not checked live.
- **A-702:** withdrawn in Revision 1 (F-02): nothing relies on `--setting-sources` any more; the flag is never passed.
- **A-703:** the JSON output of `claude -p` holds `is_error` and token usage fields; the documentation confirms `result`, `session_id`, `total_cost_usd` and "usage" metadata, not the field names. If they are absent, a non-zero exit alone marks a failure and tokens are recorded as null.
- **A-704:** a `claude -p` child started from inside a Claude Code session behaves like one started from a plain terminal, apart from the variables the runner sets or removes; not checked (AC-714 observes it).
- **A-705:** local OpenAI-compatible servers (LM Studio, vLLM, llama.cpp) accept `max_tokens`; not checked for each; `maxTokensField` covers a server that does not.
- **A-706:** withdrawn in Revision 1 (F-03): the `anthropic-version` header is required (DOC-02, a fact).
- **A-707:** Windows PowerShell 5.1 on the owner's machine negotiates TLS 1.2 or later with `api.anthropic.com` and `api.openai.com`; package A checks `[Net.ServicePointManager]::SecurityProtocol` and sets TLS 1.2 for the call when needed.
- **A-708:** .NET Framework's `ProcessStartInfo` has no `ArgumentList`, so the runner builds one `Arguments` string from the fixed vector with the documented Windows quoting rules; only the model id (validated by its pattern), two harness paths, the settings literal (a constant) and the budget number vary.
- **A-709:** the owner's price table rates are the list prices for the remote models used; a plan's real cost differs (FR-U06, D-U06).
- **A-710:** an OpenAI-compatible error body holds `error` as a string or as an object with `message`, `type` and `code`; the shape was not confirmed in this revision. A body of another shape gives no detail, never a wrong category (the category comes from the status).
- **A-711:** a user-set Anthropic spend limit returns 400; whether its body carries `error.details.error_code` `enforced_spend_limit_reached` is not stated (the code appears in a 429 example). Without the code such a 400 is `http_4xx`, still a trigger that costs nothing.
- **A-712:** the `claudeMdExcludes` patterns `**/CLAUDE.md` and `**/CLAUDE.local.md` match Windows absolute paths, the user-level `~/.claude/CLAUDE.md` included; not checked. AC-714 checks the effect with a canary.
- **A-713:** a `deny` rule `Edit(~/...)` covers a file under the user's home folder, and `%APPDATA%` is under the home folder on the owner's machine; package A re-checks the permission-rule syntax. The hook refusal by name does not depend on it.

## Not Verified

- Revision 0: no test, no model call, no `claude -p` call and no network call to a provider ran. The `harness.ps1 validate` command was refused by the `PreToolUse` hook in that worktree session; `scripts/validate-spec.ps1` was run directly instead (exit 0). Revision 0's text said otherwise (F-21).
- Revision 1: no test, no model call, no `claude -p` call and no network call to a provider ran. How the validation of this revision ran is stated in the Revision 1 notes.
- The external facts DOC-01 to DOC-04 were read from the official documentation on 2026-12-03, partly verbatim and partly from summaries of long pages; the UNCONFIRMED points are the assumptions A-701 to A-713 that are not withdrawn. Package A (HTTP types) and package D (`claude-cli`) re-check them before writing code.
- The design of the step loop over the child scripts (FR-708) is from reading `workflow.ps1` and `cli.ps1`; how much of each workflow function changes is not tried. Whether `proposal check` ignores the `proposal\step<k>\` folders without a change is not tried (AC-705 checks it).

## Status Notes

Appended notes; the header `Status:` line above is the Revision 1 text and is not rewritten.

- **2026-12-09 (Phase 7 polish):** the Phase 7 requirements are implemented in packages A to F and merged on master (`cea7e69`). The independent final QA (`docs/audits/2026-12-09-phase7-final-qa.md`, branch `claude/phase7-final-qa-8c67cf`) found no blocking finding. Only the `claude-cli` type was verified with a live call (AC-714); the `anthropic` and `openai-compatible` transports are verified offline only. The QA's minor findings m-1, m-2, m-3 and m-5 are handled in `docs/audits/2026-12-09-phase7-polish.md`; m-4 (the hook `if` filter) is left to the owner. The "ready for implementation once merged" wording of the `Status:` line is therefore historical.
