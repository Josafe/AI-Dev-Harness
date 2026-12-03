# Specification

**Title:** Harness modernization, Phase 7: model providers and escalation (a provider abstraction in the registry, provider chains per agent, budgets, a per-target opt-in for data that leaves the machine, standalone use without Claude Code)
**Status:** Revision 0 (2026-12-03), a draft for an independent review. No owner decision yet: OQ-701 to OQ-712 are open, each with options and a recommendation. Requirements marked "(OQ-7nn)" are written as that open question recommends, and they change if the owner decides otherwise. Next: an independent review in a separate session, then the owner's decisions D-7nn, then Revision 1, then the tag `phase7-base` (OQ-709), then the packages, then the final QA.
**Applies to:** AI-Dev-Harness master `6376082` (tag `phase6-done` is an ancestor; the Phase 6 follow-ups are merged).
**IDs:** `FR-7nn`, `NFR-7nn`, `AC-7nn`, `D-7nn` (owner decisions; D-7nn will decide OQ-7nn of the same number), `OQ-7nn`, `RK-7nn`, `A-7nn`. XR-nn, O-nn, R-nn and Q-nn are `docs/roadmap/modernization-roadmap.md`; "Phase 1 FR-1nn" is `specs/harness-phase-1-config-registry.md`; "Phase 2 FR-2nn" is `specs/harness-phase-2-shared-engine.md`; "Phase 3 FR-3nn" is `specs/harness-phase-3-unified-cli.md`; "Phase 4 FR-4nn", "CC-nn" and "D-4nn" are `specs/harness-phase-4-claude-code-integration.md`; "Phase 5 FR-5nn" and "D-5nn" are `specs/harness-phase-5-developer-proposals.md`; "Phase 6 FR-6nn" and "D-6nn" are `specs/harness-phase-6-controlled-application.md`; "FR-Unn" and "D-Unn" are `specs/harness-usage-report.md`; "DOC-nn" is an external documentation fact listed in Context.

## Goal

The harness today talks to one kind of model: a local Ollama server, through `/api/generate`. Phase 7 makes it model- and provider-agnostic, and usable without Claude Code:

- **Providers.** The registry names providers of four types: `ollama` (today's), `openai-compatible` (chat completions: LM Studio, vLLM, the llama.cpp server, OpenAI), `anthropic` (the Claude Messages API) and `claude-cli` (Claude Code in headless mode, `claude -p`, on the user's plan). Every provider is text in, text out, with no tools.
- **Escalation.** Each agent may have an ordered chain of profiles. The local model is tried first. When it fails in a way the harness measures deterministically (a parse failure, an `invalid` proposal or spec, a timeout, a load error, an empty answer), the stage tries the next profile of the chain. Every attempt is recorded with its provider and model.
- **Nothing about trust changes.** Every model output, local or remote, small model or large, stays an `untrusted-draft`. The harness still never applies anything (Phase 6 FR-601).
- **Guards.** A budget per run and per day stops with a clear exit code. No target content leaves the machine without a per-target opt-in by the owner, and every remote call records what was sent. A credential is read only from an environment variable named in the config and is never written anywhere.
- **Standalone use.** A documented flow runs every step from a terminal, with the human in Claude Code's place; the spec says what Claude Code still adds.

Out of scope: a provider with tools, functions, file access or code execution (roadmap `[X]` "local agents with tools", extended here to every provider); MCP servers (`[X]`); streaming transports (roadmap `[O]`, O-10); harness auto-apply, commit, push or deploy (`[X]`); embeddings or automatic context selection (`[X]`); provider types beyond the four above (Google, Bedrock, Vertex, Azure-specific APIs); a GUI; the secret-content scan of context files (roadmap `[O]`; RK-705 records the gap); changing who may approve or apply (Phase 6).

## Context

**Verified in code at `6376082`** (FACT, read for this revision):

- **Registry** (`scripts/lib/config.ps1`, `Assert-HarnessRegistryV2` line 123). Top-level sections `ollama`, `defaults`, `profiles`, `agents`. A profile is `{model, contextWindow, timeoutSec, reservedOutputTokens, think, options}`; an agent is `{profile}`. Unknown keys are a warning (`Add-HarnessUnknownKeys`), not an error. A non-loopback `ollama.url` adds the warning `non_loopback_ollama_url` (roadmap R-11). `ollama.maxAttempts` (1 to 5) and `ollama.retryBackoffSec` (0 to 60) drive the engine retries. v1 files are converted on load (XR-02).
- **Shipped config** (`.ai/config.json`): `schemaVersion` 2, `ollama.url` `http://localhost:11434`, profiles `fast` (`qwen3.5:9b`), `deep` and `review` (`qwen3.6:35b`), all `contextWindow` 16384, `timeoutSec` 900; agents `spec` -> `fast`, `spec-reviewer` -> `review`, `spec-reviser` -> `deep`, `developer` -> `deep`.
- **Engine** (`scripts/lib/agent-exec.ps1`). `Invoke-AgentModel` (line 899) is the one model call: it checks the context budget (XR-03, `Test-AgentContextBudget` line 248), checks availability (`/api/tags`), optionally warms up, then posts to `<ollama.url>/api/generate` with a whitelisted body (Phase 2 FR-207: never `tools` or `functions`). It returns `{status ok|error, text, meta, error {category, httpStatus, detail, hint, retryable, attempts}}` and never throws for a model or transport failure. `Invoke-OllamaHttp` (line 512) is the only `Invoke-RestMethod` call; a `-Transport` script block can replace it (Phase 2 FR-204): it takes `-Request {Url, Method, Body, TimeoutSec, Purpose}` and returns `{ok, response, httpStatus, failure {exceptionType, webStatus, body}}`. Tests inject fake transports this way.
- **Engine categories** (`Get-AgentErrorCategory` line 382): `http_5xx`, `http_4xx`, `timeout`, `transport_unreachable`, `transport_reset`, `transport_other`, `context_budget_exceeded`, `thinking_budget_exhausted`, `empty_response`, `format_invalid`, `model_not_installed`, `model_load_failed`. They come from the HTTP status, the exception type and `WebException.Status`, never from message text, except the three model-load markers of Phase 3 FR-317. `http_5xx` and `transport_reset` are retried up to `ollama.maxAttempts`; `model_load_failed` has its own schedule (3 attempts, waits 5 s and 15 s). The CLI maps them to run categories (`cli.ps1` line 959): for example `empty_response` and `thinking_budget_exhausted` -> `empty_output`, `format_invalid` -> `invalid_output_format`.
- **Where the calls happen.** Each agent stage runs a child script that calls `Invoke-AgentModel` once: `spec-generate` -> `run-agent.ps1` (line 150), `spec-review` -> `review-spec.ps1` (line 146), `spec-revise` -> `revise-spec.ps1` (line 134), `develop-generate` -> `propose-change.ps1` (line 194); the CLI names them in `cli.ps1` line 4551. Each script accepts `-Model` and `-Profile`.
- **Deterministic checks after a call.** `spec-validate` and `revised-validate` run `validate-spec.ps1`: exit 0 pass, 1 structural failure, 3 the spec needs human input (open questions). `spec-review` reads the reviewer's verdict: exit 0 `PASS`, exit 1 `FAIL` (`review_failed`), exit 2 or a missing output file is `stage_failed` (`workflow.ps1` lines 840 to 871). `proposal-parse` (`cli.ps1` line 3101) gives `valid`, `invalid` (`invalid_output_format` when there are parse errors, else `validation_failed`) or `needs_input` (exit 3).
- **Manifest** (`scripts/lib/run-manifest.schema.json`). Unknown properties are allowed. A stage has `id`, `kind`, `agent`, `attempt`, `status`, `resolution {profile, model, modelSource, timeoutSec}`, `budget`, `callId`, `engineAttempts`, `warnings`, `verdict`, `output`; the invariant check rejects a duplicate stage id plus attempt, and `attempt` is the review round for `spec-review` and the revision for `spec-revise`. `trust` is `untrusted-draft`, `deterministic-check` or `verified-by-command`. The run `error.category` and `engineCategory` are enums.
- **Telemetry** (`scripts/lib/telemetry.ps1`, `Write-HarnessModelTelemetry` line 225). One JSONL record per call (XR-05) with `model`, `profile`, `transport` (always `blocking`), `model_called`, `prompt_eval_count`, `eval_count`, `thinking_chars`, `error_category` and the other v2 fields; no provider, no cost. A CSV whose header differs from the current one is not appended to; a new file is started (XR-05).
- **Usage report** (`scripts/usage-report.ps1`, spec `specs/harness-usage-report.md`). It treats every record of `logs\model-calls.jsonl` as local work and prices Claude Code transcripts with the owner's table in `.ai/usage-report.json` (`prices.models[] {match, input, output, cache_*}` in USD per million tokens, with `source_url` and `retrieved`; `referenceModel`). Phase 5 FR-509 uses it to measure the developer agent's share.
- **Prompt parts** (`run-manifest.schema.json`, `budget.parts[].name`): `template`, `project-instructions`, `agent-contract`, `agent-role`, `approved-specification`, `repository-context`, `task`. `project-instructions` and the agent files are harness text; the specification, the repository context and the task are target or user content. Context files pass the sensitive-file exclusion of `build-context.ps1` (XR-04); no content scan exists (roadmap `[O]`).
- **Application and standalone pieces already there.** `approve -ApprovedBy`, `develop`, `proposal check [-Verify]`, `record -Executor human` (Phase 6 D-606) and the rollback guidance (Phase 6 FR-605) work from any terminal; the README part "Applying a proposal" describes them for Claude Code.

**Roadmap position** (FACT, `docs/roadmap/modernization-roadmap.md`): the scope table puts "cloud model integration in the harness" in `[X]` (out of scope); the approved decisions of section 1 say "Ollama agents remain local, specialized, and without permission to write files or run commands" and "Claude Code is the primary orchestrator"; XR-09's table has the row "Local Ollama agents"; R-11 warns that a non-loopback Ollama URL sends target code off the machine. O-01 (the timeout fix) was deferred and is not touched here. Phase 7 therefore needs the owner to reverse or narrow the `[X]` item first (OQ-708).

**External facts** (checked on 2026-12-03 against the official documentation; anything marked UNCONFIRMED is an assumption, A-701 to A-708):

- **DOC-01, Claude Code headless** (`https://code.claude.com/docs/en/headless.md`, `.../cli-reference.md`, `.../permission-modes.md`, `.../authentication.md`): `claude -p` takes the prompt as an argument or on stdin; "Piped stdin is capped at 10MB". `--system-prompt` and `--system-prompt-file` replace the whole system prompt and work in print mode. `--tools ""` disables all built-in tools but not MCP tools; `--disallowedTools "mcp__*"` removes MCP tools; `--allowedTools` only pre-approves and does not restrict. Permission modes: `default`, `acceptEdits`, `plan`, `auto`, `dontAsk`, `bypassPermissions`; `dontAsk` "auto-denies every tool call that would otherwise prompt you". `--strict-mcp-config` skips configured MCP servers; `--disable-slash-commands` disables skills and commands; `--setting-sources` takes `user`, `project`, `local`. `--bare` skips hooks, skills, subagents, MCP servers, auto memory and CLAUDE.md, but "never reads OAuth or the keychain", so it needs `ANTHROPIC_API_KEY`. Without `--bare`, `-p` loads what is configured in the working directory and `~/.claude` (CLAUDE.md, hooks, `.mcp.json`), and project hooks run even in an untrusted folder. `--output-format json` gives `result`, `session_id`, `total_cost_usd` and a per-model cost breakdown. `--max-turns`, `--model`, `--max-budget-usd` (a client-side estimate), `--no-session-persistence` and `--fallback-model` exist in print mode. In `-p`, `ANTHROPIC_API_KEY` "is always used when present", ahead of the subscription login. Exit 0 on success, non-zero on failure; failures inside the run (for example missing auth) are printed as the result on stdout.
- **DOC-02, Claude Messages API** (`https://platform.claude.com/docs/en/api/messages`, `.../api/errors`, `.../build-with-claude/handling-stop-reasons`, `.../models/overview`): `POST /v1/messages`; `model` and `messages` required; `system` optional; `tools` optional. The response has `content` blocks, `stop_reason` (`end_turn`, `max_tokens`, `stop_sequence`, `tool_use`, `pause_turn`, `refusal`, `model_context_window_exceeded`; a refusal is an HTTP 200) and `usage {input_tokens, output_tokens, cache_creation_input_tokens, cache_read_input_tokens}`. Errors are `{"type":"error","error":{"type","message"},"request_id"}` with 400, 401 `authentication_error`, 403, 404, 413, 429 `rate_limit_error` (a spend cap sets `error.details.error_code` `enforced_spend_limit_reached`), 500, 529 `overloaded_error`; `retry-after` and `x-should-retry` headers. Model ids listed include `claude-opus-5-5`, `claude-sonnet-5-5`, `claude-haiku-5-5` (used in this spec only as examples).
- **DOC-03, OpenAI-compatible chat completions** (`https://developers.openai.com/api/reference/resources/chat`, `https://lmstudio.ai/docs/app/api/endpoints/openai`, `https://docs.vllm.ai/en/latest/serving/online_serving/`, the llama.cpp `tools/server/README.md`, `https://docs.ollama.com/api/openai-compatibility`): `POST /v1/chat/completions`, `Authorization: Bearer <key>`; roles include `system` and `user`; `max_tokens` is "deprecated in favor of `max_completion_tokens`" on OpenAI; `tool_choice` "`none` is the default when no tools are present"; `choices[0].message.content` (string or null), `finish_reason` `stop`, `length`, `tool_calls`, `content_filter`; `usage.prompt_tokens`, `usage.completion_tokens`, `usage.completion_tokens_details.reasoning_tokens`. LM Studio serves `http://localhost:1234/v1/chat/completions` and needs no key by default; vLLM and the llama.cpp server offer OpenAI-compatible chat routes with an optional `--api-key`; Ollama also serves `/v1/chat/completions` and ignores the key.

**Design choices beyond the brief** (marked "Project choices" in the requirements): providers as a new optional registry section, with the existing `ollama` section as an implicit provider; chains as lists of profile names; a derived `location` (`local` or `remote`); escalation steps recorded inside the agent stage, not as new stages; prices from the owner's `.ai/usage-report.json`; a UTC day for the daily budget; the opt-in file outside the target; new engine categories for providers.

## Functional Requirements

### FR-701 - Providers in the registry

**Source:** USER
**Basis:** the brief (item 1); Phase 1 FR-101 to FR-103; XR-02; OQ-701, OQ-712

**Project choices:** the section name, the field names, the implicit provider, `location`.

1. **New optional section `providers {<name>: {...}}`** in registry v2; `schemaVersion` stays 2 (a v2 file without the section is unchanged, NFR-704). A provider name matches `^[a-z][a-z0-9-]{0,31}$`. Each provider has `type` (`ollama`, `openai-compatible`, `anthropic`, `claude-cli`) and the fields of its type (FR-703 to FR-705). A provider that the config defines but no profile uses is a warning `provider_unused`, not an error.
2. **The implicit provider.** The existing `ollama` section is the provider named `ollama` of type `ollama`. A `providers` entry named `ollama` is `registry_invalid` (`provider_name_reserved`).
3. **Profiles name a provider.** A profile gains the optional `provider` (default `ollama`), which must name a provider (else `registry_invalid`, `profile_provider`). `model` stays required: an Ollama tag, an OpenAI-compatible model name, or a Claude model id (for example `claude-sonnet-5-5`). For a provider of another type than `ollama`, `think` must be `"default"` and only the option keys of that type's whitelist are sent (FR-702); any other option key gets the load warning `option_not_sent` with its path.
4. **`location`.** Each provider has a derived `location`: `local` for type `ollama` (OQ-712) and for type `openai-compatible` whose `baseUrl` host is loopback (`localhost`, `127.0.0.1`, `::1`, by the rule of the existing loopback check); `remote` otherwise, and always `remote` for `anthropic` and `claude-cli`. `location` decides the opt-in (FR-713) and the budget (FR-711). It cannot be set in the config.
5. **Which types are allowed** is OQ-701. Revision 0 specifies all four (recommendation); a type that the owner leaves out is `registry_invalid` (`provider_type_unsupported`).
6. `config -Json` and `doctor` show each provider with its name, type, location, endpoint (without user info or query string), the name of its credential variable and whether that variable is set, never its value (FR-706).

### FR-702 - Text in, text out

**Source:** USER
**Basis:** the brief (item 1); Phase 2 FR-207; XR-09; AGENTS.md

**Project choices:** the request whitelists and the response mapping table.

Every provider receives the system text and the prompt text that `Invoke-AgentModel` builds today (byte-identical, Phase 2 FR-203) and returns one text. No provider gets tools, functions, a tool choice, MCP servers, file access or permission to run anything; the harness never runs, evaluates or opens anything a provider returns (NFR-703).

**Request bodies are whitelists** (a static test pins each, AC-703):

| Type | Body keys | Never sent |
|---|---|---|
| `ollama` | as today (`model`, `system`, `prompt`, `stream` false, `options`, `think` when set) | unchanged from Phase 2 |
| `openai-compatible` | `model`, `messages` (one `system`, one `user`), `stream` false, the token limit field of FR-703, `temperature`, `top_p`, `seed` when set | `tools`, `functions`, `tool_choice`, `function_call`, `parallel_tool_calls`, `response_format`, any other key |
| `anthropic` | `model`, `system`, `messages` (one `user`), `max_tokens`, `temperature` when set | `tools`, `tool_choice`, `mcp_servers`, `container`, `metadata`, any other key |
| `claude-cli` | no body: the fixed argument vector and stdin of FR-705 | any tool, permission or MCP enabling flag (FR-705) |

**Responses map to the engine result** (`{status, text, meta, error}`), so every caller and every deterministic check stays as it is:

| Type | Text | Truncated | Refused | Tool use returned | Tokens in / out |
|---|---|---|---|---|---|
| `ollama` | as today | `done_reason` `length` | n/a | n/a | `prompt_eval_count` / `eval_count` |
| `openai-compatible` | `choices[0].message.content` (null is empty) | `finish_reason` `length` | `finish_reason` `content_filter` | `finish_reason` `tool_calls` or `function_call`, or a `tool_calls` array | `usage.prompt_tokens` / `usage.completion_tokens` (`reasoning_tokens` recorded apart) |
| `anthropic` | the `text` blocks joined, in order | `stop_reason` `max_tokens` | `stop_reason` `refusal` | any `tool_use` block, or `stop_reason` `tool_use` or `pause_turn` | `input_tokens` + cache fields / `output_tokens` |
| `claude-cli` | the JSON `result` string | n/a | n/a | n/a (no tools exist) | the JSON usage fields when present (A-703) |

- "Truncated" with empty text is `thinking_budget_exhausted`; with text, the warning `output_truncated` (as today).
- "Refused" is the new engine category `provider_refused`.
- "Tool use returned" is `format_invalid` with detail `tool_use_returned`; the blocks are not executed and not stored apart from the raw response.
- Anthropic `stop_reason` `model_context_window_exceeded` is `context_budget_exceeded`.
- `stripThinking` applies to every type (local OpenAI-compatible servers may return `<think>` blocks in `content`).
- An empty text is `empty_response`; the `-ResponseCheck` hook runs for every type.

### FR-703 - The `openai-compatible` provider

**Source:** USER
**Basis:** the brief (item 1); DOC-03

**Project choices:** the fields and `maxTokensField`.

Fields: `baseUrl` (required, `http` or `https`, no user info, no query, no fragment; `/chat/completions` is appended, so `http://localhost:1234/v1` gives `http://localhost:1234/v1/chat/completions`); `apiKeyEnv` (optional for a `local` provider, required for a `remote` one, FR-706); `maxTokensField` (`max_tokens` default, or `max_completion_tokens`; the value is the profile's `reservedOutputTokens`), because OpenAI deprecates `max_tokens` while local servers are not confirmed to accept the new name (A-705); `healthTimeoutSec` (1 to 600, default 15); `maxAttempts` and `retryBackoffSec` (the ranges of the `ollama` section). There is no availability probe: the `/api/tags` check and the warm-up stay `ollama`-only; a missing model shows as `http_4xx` from the call itself. The key, when given, is sent only as `Authorization: Bearer <value>`.

### FR-704 - The `anthropic` provider

**Source:** USER
**Basis:** the brief (item 1); DOC-02

**Project choices:** the fields, the retry rule for 429.

Fields: `baseUrl` (default `https://api.anthropic.com`; `/v1/messages` is appended), `apiKeyEnv` (required), `apiVersion` (the `anthropic-version` header value; required in the config, because the current documentation shows a dated value in its example but this revision could not confirm whether the header is required, A-706), `maxAttempts`, `retryBackoffSec`. Headers: `x-api-key`, `anthropic-version`, `content-type: application/json`. `max_tokens` is the profile's `reservedOutputTokens`. HTTP 401 and 403 are the new category `auth_failed` (never retried); 429 is `rate_limited`, retried within `maxAttempts`, waiting the `retry-after` seconds when the header holds an integer from 0 to 60, else the backoff rule (Phase 2 FR-212); a 429 whose JSON `error.details.error_code` equals `enforced_spend_limit_reached` is `provider_spend_limit` and is never retried; 500 to 599 (529 included) stay `http_5xx`. The category comes from the status and these JSON fields, never from message text (XR-05).

### FR-705 - The `claude-cli` provider

**Source:** USER
**Basis:** the brief (item 1: "using the user's plan", "say how tools and permissions are switched off"); DOC-01; OQ-701

**Project choices:** the argument vector, the working folder, the environment rules, the process runner.

Fields: `command` (default `claude`; else an absolute path to the executable; no arguments, no shell metacharacters), `maxTurns` (fixed 1, not configurable), `useApiKey` (default `false`; see the environment rules).

**One call is one process**, started by a single function of the engine (the process runner, injectable for tests, NFR-705), with:

- **Working folder:** a new empty folder under `runs\<id>\cli\<callId>\`, never the target or the harness root, so no project `CLAUDE.md`, `.claude/`, `.mcp.json` or project hooks are found there (DOC-01).
- **Arguments, fixed and in this order:** `-p`, `--output-format json`, `--model <model>`, `--system-prompt-file <file>` (the system text, written to the call folder; it replaces the whole default system prompt), `--tools ""`, `--disallowedTools "mcp__*"`, `--strict-mcp-config` (with no `--mcp-config`, so no MCP server loads), `--disable-slash-commands`, `--permission-mode dontAsk`, `--max-turns 1`, `--no-session-persistence`, and `--max-budget-usd <remaining>` (the budget left for this call, FR-711). The model id must match `^[A-Za-z0-9._:-]{1,100}$`; no other value from the config or a model reaches the command line. The flags `--dangerously-skip-permissions`, `--permission-mode bypassPermissions`, `--allowedTools`, `--add-dir`, `--mcp-config`, `--settings`, `--fallback-model` and `--continue`/`--resume` are never passed (a static test, AC-704).
- **Prompt:** written to stdin as UTF-8 bytes without BOM, then stdin is closed. A prompt over 10,000,000 bytes is refused before the start with `context_budget_exceeded` (the documented stdin cap is 10 MB; A-701).
- **Environment:** a copy of the harness process's environment. Because `ANTHROPIC_API_KEY` overrides the plan login in `-p` (DOC-01), the runner removes `ANTHROPIC_API_KEY` from the child's environment unless `useApiKey` is `true`; with `useApiKey` `true` the provider needs `apiKeyEnv`, and the runner sets `ANTHROPIC_API_KEY` in the child from that variable only.
- **Output:** stdout and stderr are read in full, without a deadlock (both read asynchronously), with UTF-8; stdout is parsed as one JSON object. Exit 0 with a string `result` gives the text; a JSON `is_error` true (A-703), a non-zero exit, unparsable stdout or a missing `result` is the new category `provider_error`, with the exit code and at most 500 characters of redacted stderr as detail (FR-706). The process is killed, with its child processes, after the profile's `timeoutSec`: `timeout`. An executable that cannot be started is `provider_unavailable`.
- **Usage and cost:** `total_cost_usd` and the usage fields are recorded when present (FR-712); their absence is not an error.

**What this does not switch off** (RK-702): without `--bare`, `claude -p` still reads the user-level `~/.claude` configuration, including user hooks, user `CLAUDE.md` and user settings (DOC-01). `--bare` would skip them but cannot use the plan login. With no tools, a user hook on tool events has nothing to fire on; a hook on other events (for example session start) still runs. Whether `--setting-sources` with an empty list also skips user hooks is UNCONFIRMED (A-702). OQ-701 asks the owner to accept this, or to require `--bare` with an API key.

### FR-706 - Credentials

**Source:** USER
**Basis:** the brief (item 1: "Credentials come only from an environment variable named in the config"); XR-05

1. A credential is read only from the environment variable named by `apiKeyEnv` (pattern `^[A-Z_][A-Z0-9_]{0,63}$`), at the moment of the call, and is held in a local variable of the transport only.
2. A provider entry with any of the keys `apiKey`, `key`, `token`, `secret`, `password`, `authorization`, `headers`, `env` is `registry_invalid` (`credential_in_config`), whatever its value; so is a `baseUrl` with user info. The registry never holds a credential.
3. A required variable that is unset or blank is the new category `credential_missing`, decided before any network call or process start (`model_called` false).
4. The credential value is never written to the manifest, telemetry, `logs\`, `runs\` (prompts, outputs, `cli\` folders), the console, an `ERROR:` line, a hint, an exception message the harness prints, or the opt-in and egress records. Every text the harness stores or prints from a provider's error (the HTTP body detail, the CLI stderr) passes a redaction that replaces each occurrence of the current credential value with `[REDACTED]` before the 500-character cut.
5. The header names `Authorization` and `x-api-key` are never logged with their values; a fake transport sees them (AC-707) and the real one sends them.

### FR-707 - Provider chains per agent

**Source:** USER
**Basis:** the brief (item 2); XR-02; OQ-702, OQ-706

**Project choices:** the field name, the chain limit, the override rule.

- An agent gains the optional `chain`: a list of 2 to 4 distinct profile names; its first entry must equal the agent's `profile`. Without `chain`, the agent has one profile, as today. A chain that names an unknown profile, repeats one, or is longer than 4 is `registry_invalid` (`agent_chain`).
- Which agents may have a chain is OQ-706; Revision 0 allows all four (`spec`, `spec-reviewer`, `spec-reviser`, `developer`). The shipped `.ai/config.json` gets no chain and no provider: escalation is off until the owner adds one (NFR-704).
- `-Model` or `-Profile` on a command, or `AI_HARNESS_MODEL`, select one profile as today (XR-02) and turn escalation off for that run (warning `escalation_disabled_by_override`). The new switch `-NoEscalation` turns it off too.
- **Automatic or asked** is OQ-702. Revision 0 writes the recommendation: escalation runs automatically inside the run, within the opt-in (FR-713) and the budget (FR-711); the run never stops to ask, because the CLI is non-interactive (Phase 3 NFR-303).

### FR-708 - Escalation triggers

**Source:** USER
**Basis:** the brief (item 2); OQ-707, OQ-711

A step of a chain fails, and the stage moves to the next profile, only on one of these deterministic signals:

| Trigger | Signal | Stages |
|---|---|---|
| `parse_failure` | proposal `invalid` with at least one parse error; engine `format_invalid` (a `-ResponseCheck` rejection, a tool-use answer) | `develop-generate`; every agent stage |
| `invalid` | `spec-validate` or `revised-validate` exit 1 (structural failure) for the step's output; proposal `invalid` with validation errors only (OQ-711) | `spec-generate`, `spec-revise`; `develop-generate` |
| `timeout` | engine `timeout` | every agent stage |
| `load_error` | engine `model_load_failed`, `model_not_installed`, `transport_unreachable` | every agent stage |
| `empty_answer` | engine `empty_response`, `thinking_budget_exhausted`; review output missing or empty | every agent stage |
| `needs_input` | `validate-spec.ps1` exit 3; proposal `needs_input` | only if OQ-707 says so; Revision 0: never (recommendation) |

- **Never a trigger:** a review verdict `FAIL` (a judgement, not a failure); a `valid` proposal; `credential_missing`, `egress_not_allowed`, `budget_exceeded` (they stop the run, FR-711, FR-713); a stage that the user cancelled.
- **Provider errors** (`auth_failed`, `rate_limited` after its retries, `provider_spend_limit`, `provider_error`, `provider_unavailable`, `provider_refused`, `http_4xx`, `http_5xx` after retries, `transport_reset`, `transport_other`) and `context_budget_exceeded` are OQ-711. Revision 0 writes the recommendation: they are triggers too, because the next provider may succeed and the cause is recorded per step.
- **Order.** Steps run in chain order, each profile at most once per stage attempt; the engine's own retries (Phase 2 FR-212, Phase 3 FR-317) stay inside one step. When the last step fails, the stage fails with the category of the last step, and the run's `error.message` names the number of steps tried.
- **What is re-run.** A step re-runs the stage's agent call with the next profile, through the same path that `-Profile` uses today, with the same prompt inputs; for `spec-generate` and `spec-revise` it then re-runs the validation of that output. The deterministic checks themselves never change.

### FR-709 - Attempts in the manifest

**Source:** USER
**Basis:** the brief (item 2: "Each attempt is recorded in the manifest with its provider and model"); XR-08; Phase 3 FR-305

**Project choices:** recording steps inside the stage, the file names.

- The agent stage keeps one record per stage attempt (the invariant on stage id plus attempt holds; review rounds keep their numbers). It gains the optional `escalation {chain, steps[]}`: `chain` is the list of profile names; each step is `{step, profile, provider, providerType, location, model, startedAtUtc, durationMs, callId, outcome (succeeded|failed|skipped), trigger (or null), engineCategory, check {stage, exitCode} (or null), tokensIn, tokensOut, costUsd, costSource, egress (true|false), output {path, sha256}}`. `resolution` describes the step whose output the stage kept (or the last step when all failed).
- Each step's raw output is kept as `runs\<id>\outputs\<stage>-<attempt>.step<k>.raw.md`; the stage's existing output file holds the kept step's text, so later stages read what they read today. A step that failed after writing an artifact into `<target>\.ai-harness\` (a spec file) is replaced by the next step's file; the run folder keeps every step.
- The run gains the optional `escalation {enabled, disabledBy (null|override|switch|no-chain), steps, remoteSteps}` summary; `status -Json` adds it; the text form adds one line `escalation: <steps> steps, <remote> remote`.
- The schema gains these optional keys, and the engine and run categories gain `auth_failed`, `rate_limited`, `provider_spend_limit`, `provider_refused`, `provider_error`, `provider_unavailable`, `credential_missing`, `egress_not_allowed`, `budget_exceeded`. Every existing manifest still validates (NFR-704).

### FR-710 - Trust and application do not change

**Source:** USER
**Basis:** the brief (item 2: "Escalation never changes the trust", "The harness still never applies anything"); XR-08; Phase 6 FR-601; AGENTS.md principles 7 and 9

- Every artifact a model produced, from any provider and any step, has `trust` `untrusted-draft`; the artifact and the proposal document gain `producedBy {provider, providerType, location, model, step}`. No code path derives `trust` from the provider, the location, the model or the step (a static test, AC-706).
- A `claude-cli` or `anthropic` output is not a Claude Code review: it is `[UNTRUSTED DRAFT]` like a local output, never `[CLAUDE REVIEW]` or `[CHECKED: ...]`. A remote `PASS` verdict verifies nothing.
- Phase 6 is unchanged: the harness never writes a target file other than the application record, never runs a target command, never runs git; every application needs the owner's approval (D-614).

### FR-711 - Budgets

**Source:** USER
**Basis:** the brief (item 3); `specs/harness-usage-report.md` FR-U06; OQ-703, OQ-710

**Project choices:** the field names, the price source, the estimate, the UTC day.

1. **Config:** a new optional `budgets {perRunUsd, perDayUsd, perRunRemoteCalls, perDayRemoteCalls}` section. Defaults are OQ-703; Revision 0 writes the recommendation as the defaults used when the section is absent: 2.00 USD and 10 remote calls per run, 10.00 USD and 40 remote calls per UTC day. A value of 0 allows no remote call.
2. **What counts:** only steps on a `remote` provider. A local step costs 0 and never stops on a budget; its tokens are still recorded. `claude-cli` counts with its API-equivalent cost (OQ-703).
3. **Prices** come from the owner's `.ai/usage-report.json` `prices.models[]`, matched by model id with the usage report's `match` rule. A remote step whose model has no price is refused before the call with `budget_exceeded` and detail `price_missing`: there is no unpriced remote call.
4. **Before each remote step:** estimate = estimated prompt tokens (XR-03) x input price + `reservedOutputTokens` x output price. The run total is the sum of this run's recorded remote costs; the day total is the sum of `cost_usd` of the records in `logs\model-calls.jsonl` whose `timestamp_utc` falls on the current UTC date, read under the telemetry lock. When run total + estimate > `perRunUsd`, day total + estimate > `perDayUsd`, or a call limit would be passed, the step is not made.
5. **After each remote step:** the cost is the provider-reported cost when there is one (`claude-cli` `total_cost_usd`, `costSource` `provider-reported`), else tokens x prices (`price-table`). It is recorded in the step and in telemetry before the next step.
6. **The hard stop:** the run ends with status `failed`, category `budget_exceeded`, **exit 5** (OQ-710), the line `ERROR: budget_exceeded: <run|day> budget <limit> USD; spent <x> USD; next step needs about <y> USD`, and `MANIFEST:` last. The budget stop is not an escalation trigger. Exit 5 is a new code of the CLI; `CLAUDE.md` and the README list it.
7. A budget can be passed by the difference between the estimate and the actual cost of the last step, and by two runs that start at the same moment (RK-703); the report of each run says so when it happens (warning `budget_overrun`).

### FR-712 - Telemetry and the usage report

**Source:** USER
**Basis:** the brief (item 3: "Cost and tokens per provider go into telemetry and into the FR-509 usage report"); XR-05; Phase 5 FR-509; FR-U02, FR-U05

- **Telemetry** records gain, at the end: `provider`, `provider_type`, `location`, `input_tokens`, `output_tokens`, `cache_read_tokens`, `cache_write_tokens`, `reasoning_tokens`, `cost_usd`, `cost_source` (`provider-reported`, `price-table`, `none`), `escalation_step`, `egress`. For `ollama`, `input_tokens` and `output_tokens` equal `prompt_eval_count` and `eval_count`, which stay. `transport` is `blocking` for HTTP types and `process` for `claude-cli`. The CSV gets the new header in a new file `model-calls.v3.csv` (XR-05 rule). Credentials never appear (FR-706).
- **The usage report** (`scripts/usage-report.ps1`) classifies a record with `location` `remote` as a third source, "remote via harness", never as local work; a record without `location` is local, as today. Its text and JSON add, per provider and model: calls, tokens in and out, and cost (`cost_usd` summed; `n/a` when a record has none). The headline local share keeps its definition (FR-U05) with remote harness calls on the non-local side. The FR-509 measurement of a `develop` run sums local and remote steps apart.

### FR-713 - Data leaving the machine: the per-target opt-in

**Source:** USER
**Basis:** the brief (item 4); roadmap R-11, XR-04; OQ-704, OQ-705

The opt-in's form is OQ-705; Revision 0 writes the recommendation.

1. **Where:** `<harness>\.ai\remote-optin.local.json`, git-ignored, written only by the owner; never in the target, because a target repository could ship its own opt-in file (RK-701). The harness only reads it. Claude Code has a `deny` rule for editing it (FR-717).
2. **Content:** `{schemaVersion: 1, targets: [{root, providers[], parts[], approvedBy, approvedAtUtc, expiresAtUtc (or null)}]}`. `root` is an absolute path, compared after canonicalization (ordinal, ignoring case) with the run's target root; `providers` names providers of the registry; `parts` lists the prompt parts (Context) that may be sent (OQ-704); `approvedBy` follows the `-ApprovedBy` rule of `approve`.
3. **The rule:** before any remote step, the harness checks that the file exists and parses, that an entry matches the target root, names the step's provider, has not expired, and lists every prompt part that the step's prompt holds. Otherwise the step is not made: `egress_not_allowed`, `model_called` false, nothing sent. This is not a trigger: the run stops with exit 2 and the message names the missing condition (OQ-702: the owner adds the opt-in and runs again).
4. A remote step is possible only in a CLI run with `-TargetPath`. The legacy scripts called directly, with no target, refuse a profile on a `remote` provider (`egress_not_allowed`).
5. **What is sent** (OQ-704, recommendation: the same prompt as the local step): the full system text and prompt of the stage, that is the harness's agent file, contract and project instructions, and the target content the stage uses: the task, the spec (for review, revise and develop), the review (for revise) and the repository context files (`-Include`, `context`). Nothing else is read from the target for a remote step.

### FR-714 - The egress record

**Source:** USER
**Basis:** the brief (item 4: "Say what is sent, and record it")

Each remote step adds one entry to the manifest's new optional `egress[]`: `{stage, attempt, step, provider, providerType, endpointHost (or "claude-cli"), model, sentAtUtc, systemSha256, promptSha256, bytes, parts[] {name, chars, sha256}, contextFiles[] {path, sha256} (the run's context files that were in the prompt), optInSha256 (of the opt-in file as read)}`. Telemetry has `egress` true for that call. The prompt text itself stays only in `runs\<id>\prompts\` (O-12), as today; no content and no credential goes into the egress record. `status -Json` reports the egress count.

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

The part names what Claude Code adds and what the human then does instead: context selection for `-Include`; the `[CLAUDE REVIEW]` and the independent `harness-reviewer`; implementing `changes[]` items; the `ask` and `deny` rules and the `PreToolUse` hook (none of them exist in a plain terminal); the labels and the "verified only with `[CHECKED]`" discipline; the approval quoting of FR-603 step 3. Any other orchestrator (another agent tool, a script) uses the same CLI contract (`RUN_ID:`, `MANIFEST:`, exit codes, `status -Json`); `AGENTS.md` stays the generic rule set. No CLI change is needed for this flow (FACT: every command exists); AC-711 runs it offline.

### FR-716 - CLI surface

**Source:** PROJECT
**Basis:** Phase 3 FR-302, FR-307, FR-308; FR-707, FR-711

- `-NoEscalation` (switch) on `specify`, `review`, `revise`, `develop`.
- Exit code 5 (`budget_exceeded`, OQ-710). Categories `egress_not_allowed` and `credential_missing` exit 2. The other new engine categories map to the run category `http_error`, except `provider_refused` -> `invalid_output_format` and `auth_failed` -> `http_error` with the hint naming the variable (not its value).
- `config [-Json]` shows `providers`, the chains and the budgets (FR-701 item 6). `doctor` adds, per provider: type, location, credential variable set or not, `claude` found (for `claude-cli`, by resolving `command` without starting it), the opt-in entries for no target (only the count), and today's remote spend against `perDayUsd`. `doctor` never calls a remote model; `doctor -LoadCheck` stays `ollama`-only.
- `stages -Json` gains, per agent stage, `chain` (the profile names). Every existing parser row, output and exit code stays (NFR-704).

### FR-717 - Claude Code integration and documentation

**Source:** PROJECT
**Basis:** Phase 4 FR-401 to FR-404, NFR-404; Phase 6 FR-610; D-412, D-417

- **`CLAUDE.md`** (limits: 120 lines, 8 KB). The table row "Local Ollama agents" becomes "Model providers (local or remote, run by the harness)": receive text, return text; may not use tools, access files or run anything. The label rule names remote output: "text from any provider, Claude models included, is `[UNTRUSTED DRAFT]`". Exit 5 joins the exit-code line. One rule: never edit `.ai/remote-optin.local.json` or `.ai/config.json` providers, chains or budgets; ask the owner.
- **`.claude/settings.json`:** a `deny` rule `Edit(/.ai/remote-optin.local.json)` (no `Read` deny: the file holds no secret); no new `allow`; `-NoEscalation` needs no rule of its own (the existing `ask` rules of the four commands cover it).
- **The `/harness` skill** keeps its eight steps; step 4 reads `escalation` and `egress` from the manifest; step 6 reports each step's provider, model, outcome and cost; step 7 says that a remote `PASS` is not verification.
- **`harness-reviewer`:** one checklist item "Provider steps": the provider and location of each step, that a remote step has an egress entry, and that no trust value differs from `untrusted-draft`.
- **README:** a part "Providers and escalation" (types, fields, `location`, chains, triggers, budgets, the opt-in, the egress record, the `claude-cli` limits of FR-705) and the part of FR-715. `.gitignore` gains `/.ai/remote-optin.local.json`.

### FR-718 - Tests and authorized edits

**Source:** PROJECT
**Basis:** AGENTS.md principle 4; Phase 6 FR-611

New suites: `scripts/test-providers.ps1` (registry, request and response mapping per type, credentials, `claude-cli` runner, AC-702 to AC-704, AC-707) and `scripts/test-escalation.ps1` (chains, triggers, manifest, trust, budgets, opt-in, egress, standalone flow, AC-705, AC-706, AC-708 to AC-711). New library code in `scripts/lib/providers.ps1` (transports per type, the process runner, redaction, opt-in and budget functions); `agent-exec.ps1` dispatches on the provider type and keeps the Ollama path byte-identical. Authorized edits of existing assertions, only: the registry tests' known-key lists (`providers`, `provider`, `chain`, `budgets`); the CLI parser and `stages` tables (`-NoEscalation`, `chain`); the telemetry field-order assertions (the appended fields); the manifest schema cases (new optional keys, new categories); `test-claude-integration.ps1` (the `CLAUDE.md` row, the `deny` rule, the skill and reviewer phrases); `test-usage-report.ps1` (the remote source). No other existing assertion, golden or expected value changes.

## Non-Functional Requirements

### NFR-701 - Platform and no new dependency

**Source:** PROJECT
**Basis:** Phase 3 NFR-301; Phase 6 NFR-601

Windows PowerShell 5.1 and .NET Framework only, ASCII source, no SDK, no module from the PowerShell Gallery, no new executable except the user's own `claude` for `claude-cli`. HTTP goes through `Invoke-RestMethod` or `HttpWebRequest`, as today; TLS 1.2 or later is required for `https` endpoints (A-707). The CLI stays non-interactive.

### NFR-702 - No credential anywhere

**Source:** USER
**Basis:** the brief (item 1); FR-706

No credential value is written to any file, record or console line by any code path, including failures, exceptions, `doctor` and `config`. The only places a value exists are the process environment, a transport's local variable, an outgoing header and, for `claude-cli` with `useApiKey`, the child's environment. The repository holds no key; tests use generated canary values (AC-707).

### NFR-703 - Nothing a provider returns is executed

**Source:** USER
**Basis:** XR-09; Phase 2 FR-207; Phase 5 NFR-503; Phase 6 NFR-603

`providers.ps1` and the provider paths of `agent-exec.ps1` contain no `Invoke-Expression`, `iex`, `[scriptblock]::Create`, `Add-Type`, `Start-Job`, `ExpandString`, call operator or dot-source on data, and pass no provider text to `-f`, a regex replacement or a wildcard path. The only process start is the `claude-cli` runner, with the fixed argument vector of FR-705. No request carries a tool definition.

### NFR-704 - Backward compatibility

**Source:** USER
**Basis:** the brief (item 7); XR-01; Phase 6 NFR-604

A registry without `providers`, `chain` and `budgets` (the shipped `.ai/config.json` and any v1 file) gives: byte-identical prompts and request bodies (goldens), the same calls in the same order, the same manifest values except the new optional keys (`escalation.enabled` false, `disabledBy` `no-chain`), the same exit codes, outputs and warnings, and telemetry records whose existing fields are unchanged (the new fields are appended, with `provider` `ollama`, `location` `local`, `cost_usd` 0). The legacy scripts keep their parameters and exit codes. `AGENTS.md` and `.ai/config.json` do not change.

### NFR-705 - Offline tests

**Source:** USER
**Basis:** the brief (item 6); Phase 2 FR-204; Phase 6 NFR-601

Every Phase 7 suite runs without a network, without Ollama, without `claude` and without a key: HTTP types through the injected `-Transport` (extended with the provider type and the header names; the fake records the header values only to compare them with the canary), `claude-cli` through an injected process runner. A tripwire fails the suite when a real transport or a real process start is reached. Expected values are literal tables; each key rule has a mutation proof (AC-705 to AC-709).

### NFR-706 - Write boundaries

**Source:** USER
**Basis:** XR-07; Phase 6 NFR-602

Phase 7 adds no target write. In the harness, only `runs\<id>\` (including `cli\<callId>\` folders) and `logs\` change. The harness never writes `.ai\config.json`, `.ai\usage-report.json` or `.ai\remote-optin.local.json`.

## Acceptance Criteria

"Suite" names the suite of FR-718. A mutation proof is a temporary edit, the suite run, and a hash-checked revert. The **base fixture** is a temp harness root with a registry holding one `ollama` profile, one local `openai-compatible` profile, one `anthropic` profile and one `claude-cli` profile, a chain over all four for `developer`, a price table, a temp target and an opt-in file for it.

### AC-701 - An Ollama-only config is unchanged

**Source:** USER
**Basis:** NFR-704

Verifies: FR-701, FR-716, NFR-704

With the shipped `.ai/config.json` and with a v1 fixture: the existing prompt and request goldens match byte for byte; every existing suite passes unchanged except the authorized edits of FR-718; a fake-transport `develop` run gives the same manifest as at `phase7-base` apart from the new optional keys, the same exit code and no new warning; the telemetry record's existing fields equal the old ones. Mutation: a dispatcher that sends the Ollama request through the `openai-compatible` path fails the golden.

### AC-702 - Registry validation of providers, chains and budgets

**Source:** PROJECT
**Basis:** FR-701, FR-706, FR-707, FR-711

Verifies: FR-701, FR-706, FR-707, FR-711

Each of these is `registry_invalid` with its code, before any network call: an unknown `type`; a provider named `ollama`; a profile naming a missing provider; an `apiKey` (and each other key of FR-706 item 2) in a provider; a `baseUrl` with user info or a query; an `apiKeyEnv` of `lower-case`; a remote provider without `apiKeyEnv`; a `claude-cli` `command` with a space-separated argument; a chain with an unknown profile, a repeated profile, 5 entries, or a first entry other than `profile`; a negative budget. `location` is `local` for `http://127.0.0.1:1234/v1` and `remote` for `https://api.openai.com/v1`, and a `location` key in the config is ignored with a warning.

### AC-703 - Request and response mapping per type

**Source:** USER
**Basis:** FR-702 to FR-704

Verifies: FR-702, FR-703, FR-704, NFR-703

With a fake transport per type: the body keys equal the whitelist exactly (a literal table), no body holds `tools`, `functions`, `tool_choice` or `mcp_servers`, the URL is the documented path, the header names are the documented ones; each response row of FR-702 gives the expected text or category (literal response fixtures: `length`, `content_filter`, `tool_calls`, `refusal`, `tool_use`, `max_tokens`, `model_context_window_exceeded`, null content, `<think>` blocks); 401 gives `auth_failed`, 429 with `retry-after: 3` waits 3 s through the injected sleep, a 429 with `enforced_spend_limit_reached` is not retried, 529 is `http_5xx`. Mutation: a body builder that copies `options` unfiltered fails.

### AC-704 - The `claude-cli` runner

**Source:** USER
**Basis:** FR-705

Verifies: FR-705, NFR-703

With a fake process runner: the argument vector equals the literal list of FR-705; the working folder is an empty folder under `runs\<id>\cli\`; stdin holds the prompt bytes exactly (UTF-8, no BOM); `ANTHROPIC_API_KEY` set in the parent is absent from the child's environment, and present (from `apiKeyEnv`) with `useApiKey` true; JSON stdout with `result` gives the text and the reported cost; `is_error` true, exit 1, a non-JSON stdout, a missing `result`, a timeout (the fake never returns; the runner's kill is observed) and a missing executable give their categories. A static scan finds none of the forbidden flags of FR-705 in the code. Mutation: dropping `--tools ""` from the vector fails.

### AC-705 - Escalation order and triggers

**Source:** USER
**Basis:** FR-707, FR-708

Verifies: FR-707, FR-708, FR-709

A literal table, one row per trigger of FR-708 and per stage: the first step fails with the trigger's signal and the second step is made with the next profile; a `FAIL` verdict, a `valid` proposal, `needs_input` (OQ-707 recommendation) and a cancelled stage make no second step; the last step's failure ends the stage with that step's category; `-NoEscalation`, `-Profile` and `-Model` make one step and the warning. Each step is in `escalation.steps[]` with its profile, provider, type, location, model, trigger and output hash, and the step files exist. Mutation: a chain walked in reverse, and a `FAIL` verdict treated as a trigger, fail.

### AC-706 - Trust is unchanged

**Source:** USER
**Basis:** FR-710

Verifies: FR-710

After runs whose kept step is local, `openai-compatible`, `anthropic` and `claude-cli`: every model artifact and the proposal document have `trust` `untrusted-draft` and the right `producedBy`; `verification[]` is empty; the target is byte-identical apart from the artifacts of the existing commands. A static scan finds no assignment of `trust` that reads a provider, location, model or step. Mutation: `trust = 'deterministic-check'` for a remote step fails.

### AC-707 - No credential leaks

**Source:** USER
**Basis:** FR-706, NFR-702

Verifies: FR-706, NFR-702

The suite sets a canary key (a new GUID-based value per run) in the variable named by `apiKeyEnv`, runs every type through success, an HTTP 401 whose fake body echoes the key, a CLI failure whose fake stderr echoes it, a `doctor`, a `config -Json` and a `status -Json`, and then searches every file under the run folder, `logs\`, the temp target and the captured console for the canary (and its Base64 form): none is found, and `[REDACTED]` appears where the echo was. The fake transport saw the canary in exactly the documented header. A missing variable gives `credential_missing` with no request. Mutations: logging the request headers, and skipping the redaction, are caught.

### AC-708 - The opt-in is enforced

**Source:** USER
**Basis:** FR-713, FR-714

Verifies: FR-713, FR-714

For a remote step, each of these makes no request (the fake transport's and runner's call counts stay 0) and stops with `egress_not_allowed`, exit 2: no opt-in file; an unparsable one; an entry for another root; an entry for another provider; an expired entry; an entry without `repository-context` while the prompt holds context files; an opt-in file placed only in the target's `.ai-harness\`; a legacy script called with a remote profile. With a valid entry, the step is made and `egress[]` holds the FR-714 fields with literal hashes and no content. A local step needs no opt-in. Mutation: an opt-in check that compares roots by prefix (so `C:\t` admits `C:\t2`) fails.

### AC-709 - The budget stop

**Source:** USER
**Basis:** FR-711

Verifies: FR-711, FR-716

With literal prices and a fixture telemetry log: a step whose estimate passes `perRunUsd` by 0.01 USD is not made, the run exits 5 with the `ERROR: budget_exceeded` line naming `run`; the same for the day (records of the current UTC date only count; a record of yesterday does not); the call-count limits; a remote model without a price (`price_missing`); a step exactly at the limit is made; local steps never stop; the reported cost replaces the estimate after a `claude-cli` step; `--max-budget-usd` carries the remaining amount. Mutation: a check with `>=` instead of `>`, and a day total that counts yesterday, fail.

### AC-710 - Telemetry and the usage report

**Source:** USER
**Basis:** FR-712

Verifies: FR-712

The telemetry record of each type has the appended fields with literal values, and the existing fields in their order; `model-calls.v3.csv` is started when the old header differs. `usage-report.ps1` on a fixture log with local and remote records reports the remote records as "remote via harness", not as local; the local share equals the literal expected value; per-provider calls, tokens and cost match. Mutation: a report that counts remote records as local fails.

### AC-711 - Standalone flow

**Source:** USER
**Basis:** FR-715

Verifies: FR-715

Offline, with a fake provider: `approve`, `develop`, `proposal check -Verify`, a copy of the files by the suite (as a human would), and `record -Executor human` succeed from a plain PowerShell process with no Claude Code variable set; the application record has `executor` `human`. The README part exists and names each step and each Claude Code addition of FR-715.

### AC-712 - CLI surface

**Source:** PROJECT
**Basis:** FR-716

Verifies: FR-716, NFR-704

Parser rows: `-NoEscalation` on the four commands and refused elsewhere; `stages -Json` shows `chain`; `config -Json` and `doctor` show providers without values; every existing CLI case passes unchanged.

### AC-713 - Claude Code files

**Source:** PROJECT
**Basis:** FR-717

Verifies: FR-717

`test-claude-integration.ps1` with the FR-718 edits: the `CLAUDE.md` row and label sentence, exit 5, the opt-in rule; the `deny` rule; the skill keeps eight steps and names `escalation`, `egress` and the remote `PASS` rule; the reviewer keeps exactly Read, Grep, Glob; the size limits hold.

### AC-714 - Live escalation (manual)

**Source:** USER
**Basis:** AGENTS.md principles 4 and 7

Verifies: FR-705, FR-708, FR-711, FR-713, FR-714

The owner, on a throwaway target under TEMP, with an opt-in for it and a budget of at most 1.00 USD: one `develop` run whose chain is the local profile then one remote profile (the owner's choice of `anthropic` with their key or `claude-cli` on their plan), with the local step forced to fail (a `timeoutSec` of 30 on the local profile). Recorded: both steps in the manifest, the egress entry, the reported cost against the price table, the telemetry record, a search of `runs\` and `logs\` for the key (none), and for `claude-cli` the argument vector as started and whether any user-level hook ran. One model call per provider.

### AC-715 - Footprint and regression

**Source:** PROJECT
**Basis:** NFR-704; Phase 6 AC-613

Verifies: FR-718, NFR-701, NFR-705, NFR-706

`git diff --name-status phase7-base` shows only the Affected Files; `scripts\test-all.ps1` offline passes with two more suites than at `phase7-base`; the tripwire of NFR-705 finds no network use and no process start in any Phase 7 suite.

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
| FR-707 | AC-702, AC-705 |
| FR-708 | AC-705, AC-714 |
| FR-709 | AC-705 |
| FR-710 | AC-706 |
| FR-711 | AC-702, AC-709, AC-714 |
| FR-712 | AC-710 |
| FR-713 | AC-708, AC-714 |
| FR-714 | AC-708, AC-714 |
| FR-715 | AC-711 |
| FR-716 | AC-701, AC-709, AC-712 |
| FR-717 | AC-713 |
| FR-718 | AC-715 |
| NFR-701 | AC-715 |
| NFR-702 | AC-707 |
| NFR-703 | AC-703, AC-704 |
| NFR-704 | AC-701, AC-712 |
| NFR-705 | AC-715 |
| NFR-706 | AC-715 |

## Affected Files

| File | Change | Requirements | Package (OQ-709) |
|---|---|---|---|
| `scripts/lib/providers.ps1` (new) | transports per type, process runner, redaction, opt-in, budget, egress record | FR-702 to FR-706, FR-711, FR-713, FR-714 | A, C, D |
| `scripts/lib/agent-exec.ps1` | dispatch on the provider type; new engine categories; the Ollama path unchanged | FR-702, FR-708 | A |
| `scripts/lib/config.ps1` | `providers`, `provider`, `chain`, `budgets`, `location` | FR-701, FR-706, FR-707, FR-711 | A |
| `scripts/lib/cli.ps1`, `scripts/lib/workflow.ps1`, `scripts/lib/run-manifest.schema.json` | chain loop per stage, `-NoEscalation`, exit 5, manifest keys, categories, `config`, `doctor`, `stages`, `status` | FR-707 to FR-709, FR-711, FR-716 | B, C |
| `scripts/lib/telemetry.ps1`, `scripts/usage-report.ps1` | appended fields, v3 CSV, remote source | FR-712 | C |
| `scripts/run-agent.ps1`, `scripts/review-spec.ps1`, `scripts/revise-spec.ps1`, `scripts/propose-change.ps1` | pass the provider through; refuse a remote profile without a target | FR-708, FR-713 | B |
| `scripts/test-providers.ps1`, `scripts/test-escalation.ps1` (new); the FR-718 edits | AC-701 to AC-713, AC-715 | FR-718 | all |
| `CLAUDE.md`, `.claude/settings.json`, `.claude/skills/harness/SKILL.md`, `.claude/agents/harness-reviewer.md`, `README.md`, `.gitignore` | FR-715, FR-717 | FR-715, FR-717 | E |
| This spec, `docs/audits/*phase7*` | traceability | all | all |

Not modified: `.ai/config.json` (the owner adds providers and chains), `.ai/usage-report.json` (the owner's prices), `AGENTS.md`, `.ai/agents/*`, the goldens, `proposal.ps1`, `application.ps1`. The roadmap scope table is the owner's to edit (OQ-708).

## Execution Order

One package per session. After each: its suites, `scripts\test-all.ps1` offline once as the final run, the mutation proofs its criteria name, a report `docs/audits/<date>-phase7-<pkg>.md`, a commit after each step (the owner's PC is unstable), then **stop for review**. Nothing is pushed; the owner integrates. The split is OQ-709; this is the recommendation.

| Step | Package | Needs | Live? | Exit check |
|---|---|---|---|---|
| 0 | Independent review of this revision; owner decisions D-701 to D-712 (including OQ-708 before anything else); Revision 1; the owner merges it and tags `phase7-base` | Rev 0 | no | recorded |
| 1 | **A** registry (`providers`, `chain`, `budgets`), credentials and redaction, `openai-compatible` and `anthropic` transports with fakes, the opt-in check (a remote provider cannot be reached before it exists) | 0 | no | AC-701, AC-702, AC-703, AC-707 (HTTP part), AC-708 (check part) |
| 2 | **B** chains, triggers, the step loop in the CLI and the child scripts, manifest keys, trust, the egress record | A | no | AC-705, AC-706, AC-708 |
| 3 | **C** budgets, exit 5, telemetry fields, usage report | B | no | AC-709, AC-710, AC-712 |
| 4 | **D** `claude-cli` runner (re-check DOC-01 against the documentation of that day first) | C | no | AC-704, AC-707 (CLI part) |
| 5 | **E** README parts, `CLAUDE.md`, skill, reviewer, settings, standalone flow test | D | no | AC-711, AC-713 |
| 6 | **F** live escalation | E | **yes**, one call per provider | AC-714 |
| 7 | Final QA by an independent session; tag `phase7-done` (owner) | all | no | AC-701 to AC-715 |

## Edge Cases

- **Every step fails.** The stage fails with the last step's category; the manifest lists all steps; the target holds the last step's artifact only where the existing commands write one (a spec), marked `untrusted-draft`.
- **The local step succeeds but is poor** (a valid but wrong proposal). No escalation: quality is judged by the reviews and the owner, not by the harness.
- **A remote step returns `needs_input`.** With the recommendation of OQ-707 it ends the stage as `needs_input` (exit 3), whatever step produced it.
- **The budget runs out in the middle of a chain.** The run stops with exit 5 before that step; earlier steps stay recorded.
- **The opt-in lists the provider but not `repository-context`,** and the run has context files: the remote step is refused (`egress_not_allowed`); a run without context files may proceed.
- **A target ships `.ai-harness/remote-optin.local.json`.** Ignored: only the harness-side file counts (RK-701).
- **Two runs at the same time near the daily limit.** Both may pass the check; the overrun is at most one step each and is reported (`budget_overrun`, RK-703).
- **`claude` is a newer version whose flags changed.** The call fails as `provider_error` (unknown flag, non-zero exit); package D re-checks the flags; `doctor` shows the resolved `command`.
- **`ANTHROPIC_API_KEY` is set in the user's environment** for other tools. The `claude-cli` child does not see it (plan login), unless `useApiKey` is true.
- **The harness runs inside a Claude Code session and starts `claude -p`.** The child inherits the session's environment variables; whether any of them changes the child's behaviour is UNCONFIRMED (A-704); AC-714 observes it.
- **A local `openai-compatible` server on another machine of the LAN.** Its host is not loopback, so it is `remote`: it needs the opt-in and a price (a price of 0 is allowed in the owner's table).
- **A provider answers with a tool call although none was offered.** `format_invalid` (`tool_use_returned`), a trigger; nothing is run.
- **A model answer contains text that asks Claude to do something.** As today: `[UNTRUSTED DRAFT]`, quoted to the owner, never followed (CLAUDE.md).

## Dependencies

- Phases 1 to 6 as merged at `6376082`; the owner's decision on OQ-708 before package A; the tag `phase7-base`.
- Windows PowerShell 5.1; `git` optional for the footprint (SKIP, not at the final QA).
- Package F only: Ollama with a local model; for `anthropic`, the owner's API key in an environment variable; for `claude-cli`, Claude Code installed and logged in on the owner's plan; network access.
- The owner's price table in `.ai/usage-report.json` covers every remote model used.

## Risks and Rollback

| ID | Risk | Mitigation |
|---|---|---|
| RK-701 | A target repository ships an opt-in that sends its own or other content to a cloud provider. | The opt-in lives only in the harness (FR-713 item 1); AC-708 tests a target-side file. |
| RK-702 | `claude -p` loads user-level configuration (user hooks, user `CLAUDE.md`, user settings) because `--bare` cannot use the plan login. | No tools, `dontAsk`, empty working folder, no MCP, no slash commands (FR-705); OQ-701 option to require `--bare` with a key; AC-714 records whether a user hook ran. |
| RK-703 | The budget is passed by the estimate error or by concurrent runs; worktree runs write their own `logs\` (D-416) and are not in the day total. | Estimate before, actual after, warning `budget_overrun`; one limit per run as well as per day; documented. |
| RK-704 | A credential leaks through an error body, a stack trace or a debug print. | Redaction of every stored provider text, NFR-702, the canary test AC-707 with two mutations. |
| RK-705 | Target secrets in context files reach a cloud provider. | The opt-in names the parts; XR-04's sensitive-file exclusion; the egress record lists every file sent; the content scan stays `[O]`. |
| RK-706 | Escalation hides a weak local setup and raises cost. | Telemetry and the usage report show steps per provider; escalation is off until the owner adds a chain. |
| RK-707 | A remote output is treated as more trustworthy than a local one. | FR-710, AC-706, the `CLAUDE.md` label sentence. |
| RK-708 | Provider APIs and `claude -p` flags change. | Request whitelists in one file; package D re-checks DOC-01; `provider_error` instead of a silent change. |
| RK-709 | Plan usage limits of `claude-cli` are reached during a run. | `provider_error` or `rate_limited`, a trigger to the next step or the end of the chain; the owner's choice of chain. |
| RK-710 | `CLAUDE.md` passes its 8 KB limit. | One row, one sentence and one rule there; details in the README. |

**Rollback of the phase.** Revert packages E to A in reverse order; remove `providers`, `chain` and `budgets` from the owner's config (the loader then behaves as at `phase7-base`). No data migration; v3 telemetry files and egress records can be deleted by the owner.

## Owner Decisions

None yet. D-701 to D-712 will decide OQ-701 to OQ-712.

## Open Questions

Each has options and a RECOMMENDATION. None is decided.

- **OQ-701 Which providers are in v1, and how strict is `claude-cli`?** Options: (a) all four types; (b) `ollama`, `openai-compatible` and `anthropic` (API key only), `claude-cli` later; (c) `ollama` and `claude-cli` only (no key handling); (d) as (a), but `claude-cli` only with `--bare` and an API key (full isolation, no plan use). **RECOMMENDATION: (a)**, with `claude-cli` in its own late package (D) and RK-702 accepted as a known limit, because the owner wants the plan route and the API route; (d) if user-level hooks or settings on this machine are a concern.
- **OQ-702 Automatic or asked escalation?** Options: (a) automatic inside the run, within the opt-in and the budget, `-NoEscalation` to turn it off; (b) the run stops at the first failure with a suggestion naming the next profile, and the human or Claude re-runs with `-Profile`; (c) automatic between local profiles, asked (b) before the first remote step. **RECOMMENDATION: (a)**: the opt-in and the budget are the consent, set in advance by the owner; the CLI cannot ask (Phase 3 NFR-303). (c) if the owner wants a per-run decision before any spend.
- **OQ-703 Budget defaults, and does `claude-cli` count?** Options: (a) 2.00 USD and 10 remote calls per run, 10.00 USD and 40 calls per UTC day; (b) 0 (no remote call until the owner sets a budget); (c) owner-chosen values. For `claude-cli`: (i) counts with its API-equivalent cost; (ii) counts only calls, not USD. **RECOMMENDATION: (a) with (i)**: small enough to bound a mistake, large enough for a few escalations of a 16k-token prompt to a large model; one limit for both Claude routes. (b) is the safest if the owner prefers to opt in explicitly to spending too.
- **OQ-704 What context goes to a cloud provider?** Options: (a) the same prompt as the local step, limited by the opt-in's `parts`; (b) never the repository context, only the spec and the task; (c) a per-target allowlist of paths. **RECOMMENDATION: (a)**: the escalated step must solve the same task, and a different prompt would make the steps incomparable; the opt-in's `parts` gives (b) per target when wanted.
- **OQ-705 The per-target opt-in form.** Options: (a) a git-ignored harness-side file `.ai/remote-optin.local.json` keyed by target root, written by the owner; (b) a file in `<target>\.ai-harness\`; (c) a per-run flag `-AllowRemote <provider>` with no file; (d) (a) plus (c). **RECOMMENDATION: (a)**: it survives across runs, the harness never writes it, a target cannot ship it (RK-701), and Claude Code can be denied editing it. (d) if the owner also wants a per-run confirmation.
- **OQ-706 Which stages may escalate?** Options: (a) all four agent stages; (b) only `develop-generate`; (c) `spec-generate`, `spec-revise` and `develop-generate`, never the reviewer (an independent review by a stronger model could be mistaken for verification). **RECOMMENDATION: (a)** with no chain in the shipped config; the owner enables per agent. RK-707 and FR-710 cover the reviewer concern.
- **OQ-707 Does `needs_input` trigger escalation?** Options: (a) never; (b) always; (c) only for `develop-generate`. **RECOMMENDATION: (a)**: `needs_input` means the spec or task is ambiguous; a stronger model is more likely to fill the gap with an invented requirement (AGENTS.md principles 1 and 6). The owner answers the open questions instead.
- **OQ-708 Reversing the roadmap's `[X]` item.** Options: (a) the owner moves "cloud model integration in the harness" from `[X]` to `[M]` for Phase 7, and amends the decision "Ollama agents remain local" to "model providers stay text-only, local first"; (b) keep `[X]` and limit Phase 7 to `location` `local` providers (`ollama` and loopback `openai-compatible`), which drops FR-711, FR-713, FR-714 and the remote parts; (c) allow only `claude-cli` as an exception. **RECOMMENDATION: (a)**, because it is what the owner asked for; the edit of the roadmap is the owner's, before package A.
- **OQ-709 The package split.** Options: (a) six packages A to F as in Execution Order; (b) three larger ones (providers and credentials; escalation, budgets and opt-in; `claude-cli`, docs and live); (c) one package per provider type first, escalation after. **RECOMMENDATION: (a)**: small packages fit the unstable PC and the commit-per-step rule, and the opt-in check lands in A, before any remote provider is reachable.
- **OQ-710 The exit code of the budget stop.** Options: (a) exit 2 with the category `budget_exceeded`; (b) a new exit 5; (c) exit 3 (`needs_human_input`: the owner must raise the budget). **RECOMMENDATION: (b)**: the brief asks for a clear code; 2 already means many errors and 3 means the spec needs input. Cost: `CLAUDE.md`, the README and callers learn a new code.
- **OQ-711 Which other signals trigger escalation?** (i) provider errors (`auth_failed`, `rate_limited` after retries, `provider_spend_limit`, `provider_error`, `provider_unavailable`, `provider_refused`, HTTP and transport errors after retries); (ii) `context_budget_exceeded` (the next profile may have a larger window); (iii) a proposal `invalid` with validation errors only (some, like `stale_context` or `path_protected`, come from the target, not the model). Options per item: trigger or stop. **RECOMMENDATION:** (i) trigger; (ii) trigger; (iii) trigger only when no validation error is of a target-state kind (`stale_context`, `replace_without_full_context`), else stop, because a stronger model cannot fix the target's state.
- **OQ-712 Is the implicit `ollama` provider local when its URL is not loopback?** Options: (a) always `local` (today's warning `non_loopback_ollama_url` stays, no opt-in), for backward compatibility; (b) `remote` like any other non-loopback provider (needs the opt-in and a price; may break a config that uses a LAN Ollama today). **RECOMMENDATION: (a)** for the implicit provider only, so existing configs work unchanged (NFR-704); an explicit provider of type `ollama` added in Phase 7 follows the loopback rule. The owner may prefer (b) for a stricter rule.

## Assumptions

- **A-701:** the 10 MB stdin cap of `claude -p` applies to bytes; the prompts of this harness are far smaller (16k-token windows). Not checked live.
- **A-702:** `--setting-sources` with an empty list does not stop user hooks; the documentation does not say (UNCONFIRMED). Nothing relies on it.
- **A-703:** the JSON output of `claude -p` holds `is_error` and token usage fields; the documentation confirms `result`, `session_id` and `total_cost_usd` only. If they are absent, a non-zero exit alone marks a failure and tokens are recorded as null.
- **A-704:** a `claude -p` child started from inside a Claude Code session behaves like one started from a plain terminal; not checked (AC-714 observes it).
- **A-705:** local OpenAI-compatible servers (LM Studio, vLLM, llama.cpp) accept `max_tokens`; not checked for each; `maxTokensField` covers a server that does not.
- **A-706:** the `anthropic-version` header is needed or harmless; the documentation shows it in its example but this revision could not confirm that it is required. The config holds its value, so no date is hard-coded.
- **A-707:** Windows PowerShell 5.1 on the owner's machine negotiates TLS 1.2 or later with `api.anthropic.com` and `api.openai.com`; package A checks `[Net.ServicePointManager]::SecurityProtocol` and sets TLS 1.2 for the call when needed.
- **A-708:** .NET Framework's `ProcessStartInfo` has no `ArgumentList`, so the runner builds one `Arguments` string from the fixed vector with the documented Windows quoting rules; only the model id (validated by its pattern) and two harness paths vary.
- **A-709:** the owner's price table rates are the list prices for the remote models used; a plan's real cost differs (FR-U06, D-U06).

## Not Verified

- Nothing in this revision was run except `harness validate` on this file: no test, no model call, no `claude -p` call, no network call to a provider.
- The external facts DOC-01 to DOC-03 were read from the official documentation on 2026-12-03 through documentation lookups, partly from summaries of long pages; the UNCONFIRMED points are A-701 to A-708. Package A (HTTP types) and package D (`claude-cli`) re-check them before writing code.
- The design of the step loop over the child scripts (FR-708 "What is re-run") is from reading `workflow.ps1` and `cli.ps1`; how much of each workflow function changes is not tried.
