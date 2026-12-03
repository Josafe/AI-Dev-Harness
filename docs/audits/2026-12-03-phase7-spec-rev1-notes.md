# Phase 7 spec, Revision 1: notes for the owner

Spec: `specs/harness-phase-7-providers-and-escalation.md` (Revision 1). Base: Revision 0 (`9b0d944`) on `claude/brave-morse-e23cb5`. Inputs: your decisions D-701 to D-716 ("Accept all") and the independent review `docs/audits/2026-12-03-phase7-spec-review.md` (branch `claude/blissful-rhodes-5412a1`, F-01 to F-26). No code changed. Counts: 19 FR (FR-719 is new), 6 NFR, 15 AC, 0 open OQ (OQ-701 to OQ-712 closed). The validation result is at the end.

## In one paragraph
The harness can call four kinds of model provider: local Ollama, OpenAI-compatible servers, the Anthropic API and `claude -p` on your plan. Only the spec writer, the reviser and the developer may escalate along a chain of profiles; the reviewer never does. Escalation is automatic, but only when a deterministic check fails, only within your opt-in file in `%APPDATA%\ai-harness\` and only within the spend limits (2 USD per run, 10 USD per UTC day). Spend is counted in a ledger that fails closed: if the ledger cannot be written, no remote call is made, and the run stops with exit 5. `claude -p` runs in an empty folder outside every repository, with one fixed settings text that turns off hooks, auto memory and `CLAUDE.md` files. Managed settings remain the known limit. Every output stays an untrusted draft.

## Findings and how they were resolved

| F | Sev | Resolution | Where |
|---|---|---|---|
| F-01 | blocker | The call folder is under `%LOCALAPPDATA%\ai-harness\cli\`, outside the harness and the target. It is refused when an ancestor holds `.git`, and it is deleted after the call. The egress record lists `notCovered[]` (the managed policy, the CLI's own traffic). AC-704 checks the folder location; AC-714 places a canary `CLAUDE.md` above the folder. | FR-702, FR-705, FR-714, AC-704, AC-714, RK-702 |
| F-02 | major | `--settings` is passed only with the fixed literal (`disableAllHooks`, `autoMemoryEnabled` false, `claudeMdExcludes`), together with `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1`. A-702 is withdrawn; managed settings are the residual RK-702 (D-701). | FR-705, AC-704, A-702, RK-702 |
| F-03 | major | `temperature`, `top_p` and `top_k` are never sent to `anthropic` (version `2026-10-21` rejects them). `defaults.options` and `num_ctx` apply to Ollama profiles only, so they raise no warning for other types (D-713). A-706 is withdrawn: the version header is a documented requirement (DOC-02). The anthropic fixture of AC-703 includes the shipped `temperature`. | FR-701 item 3, FR-702, FR-704, AC-703, A-706 |
| F-04 | major | One rule: a check runs per step and is recorded only in `step.check`; the check stage keeps one record for the kept step. Each step's proposal goes to `proposal\step<k>\`, and the kept step is copied to `proposal\`. AC-705 runs a two-step `develop` and asserts the stage list and the folders. | FR-708, FR-709, AC-705 |
| F-05 | major | Each child writes a structured step result through the new `-ResultFile` parameter. Triggers come only from that file. An unknown or missing result is `stage_failed`, never a trigger. AC-705 has rows for an unwritable telemetry log and for a missing result file. | FR-708, FR-719, AC-705 |
| F-06 | major | The opt-in lives at `%APPDATA%\ai-harness\remote-optin.json`. Copies are ignored with `optin_copy_ignored`. The hook refuses any shell command that names `remote-optin`, and there is a `deny` rule (D-705). AC-708 tests the copies and AC-713 the hook samples. | FR-713, FR-717, AC-708, AC-713 |
| F-07 | major | A fail-closed spend ledger, `logs\remote-spend\<date>.jsonl`. A reserve record is written before each attempt and a settle record after it, and only today's file is read. `ledger_unwritable` stops the run with exit 5. AC-709 has the fail-closed rows. | FR-711 item 5, AC-709 |
| F-08 | major | The renames: `spend_limit_exceeded`, the `spend` section, `spend_overrun` and the run summary `spend` (D-710). `budget_exceeded` stays the context-budget warning. The `context_budget` trigger needs `budgetMode` `enforce` (D-711 ii). | FR-708, FR-711, FR-719 |
| F-09 | major | The new FR-719 has one table: engine or not, run category, exit code, retried or not, trigger or not, and the hint. It names all six schema enums. `transport_unreachable` maps to `provider_unreachable` for non-Ollama types. Error bodies are parsed per type, and non-Ollama hints never name Ollama. | FR-702, FR-719, AC-703, AC-712 |
| F-10 | major | The transport request gains `Headers` and `Purpose` `provider-call`; the result gains `responseHeaders` (`retry-after`, `x-should-retry`, `request-id`). Header values are never logged. A new fake host is added; `engine-fake-host.ps1` is not edited. | FR-702, FR-718, NFR-705 |
| F-11 | minor | Classification by `error_code` at any status; 402 gives `provider_spend_limit`; 504 and 529 are retried as 5xx; `x-should-retry: false` is honored (D-714). A-711 notes that the code of the 400 spend-limit case is not documented. | FR-703, FR-704, AC-703, A-711 |
| F-12 | minor | Remote profiles: `timeoutSec` at most 600; `reservedOutputTokens`, `contextWindow` and `charsPerToken` are required (D-713). Streaming stays out of scope (D-716, RK-711). | FR-701 item 3, AC-702, RK-711 |
| F-13 | minor | New `systemRole` (`system` or `developer`). `reasoning_content` counts as thinking characters, never as text. The README notes the per-model sampling limits. | FR-702, FR-703, AC-703 |
| F-14 | minor | The credential key-name rule now covers the whole registry, `options` included, ignoring case. | FR-706 item 2, AC-702 |
| F-15 | minor | `command` must resolve to a `.exe`; `.cmd`, `.bat` and `.ps1` are refused. The process tree is ended with `taskkill.exe /PID <n> /T /F`, now the one helper allowed by NFR-701. | FR-705, NFR-701, NFR-703, AC-704 |
| F-16 | minor | Telemetry `schema_version` 3; the CSV chain v1, v2, v3. The move to `model-calls.v3.csv` is the one accepted visible change. | FR-712, NFR-704, AC-701, AC-710 |
| F-17 | minor | `-Model` and `AI_HARNESS_MODEL` keep the profile's provider. With a non-Ollama profile they are refused unless `-Profile` is given. | FR-707, AC-712 |
| F-18 | minor | The skill's workflow request names the chain, the remote providers and the remaining spend. The contrast with D-614 is written down (D-702). | FR-707, FR-717, AC-713 |
| F-19 | minor | AC-701 adds a golden and the list of volatile fields. AC-714 forces the failure with a model that is not installed. New mutations: the opt-in check after the request, the target-side opt-in honored, and redaction after the cut. | AC-701, AC-707, AC-708, AC-714 |
| F-20 | nit | `--max-budget-usd` is only a backstop: its stop is `provider_error`, and the harness's own check is the limit. | FR-705 |
| F-21 | nit | Not Verified now states how Revision 0's validation really ran. The A-range in the text is corrected. | Not Verified, Assumptions |
| F-22 | nit | DOC-01 adds `manual` (an alias of `default`) and the note that replacing the system prompt drops the safety instructions. | DOC-01, FR-705 |
| F-23 | nit | RK-710 states 997 bytes of headroom. AC-713 asserts the byte count. | FR-717, RK-710, AC-713 |
| F-24 | nit | `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1` is set (the variable is confirmed in the docs). `notCovered[]` says what the egress record does not cover. | FR-705, FR-714 |
| F-25 | nit | Canonicalization is defined: `GetFullPath`, trailing separators trimmed, ordinal case-insensitive equality, links and short names not resolved (fail closed). | FR-713 item 2, AC-708 |
| F-26 | nit | The match rule is quoted. `price_table_stale` (more than 30 days) and `price_tier_not_modeled` are added (D-715); the latter works through the optional `modeledUpToTokens` field. | FR-711 item 3, AC-709 |

## Readings of decisions (please check)
- **D-710 "fields `spend*`":** read as the spend names: section `spend` (fields `perRunUsd`, `perDayUsd`, `perRunRemoteCalls`, `perDayRemoteCalls`), warning `spend_overrun`, run summary `spend`.
- **D-714 "every HTTP attempt counts toward USD":** each attempt is checked and reserved in the ledger. An attempt whose response reports no usage (a failed one, for example) counts at its estimate. This is conservative: it may count more than the provider charges.
- **D-715 "a tier the table does not model":** the table has no machine-readable tier today. The warning uses a new optional field `modeledUpToTokens`, which you may add to `.ai/usage-report.json`. Without the field, no warning is possible, and the README says so.
- **D-701 "`claudeMdExcludes` for everything":** the literal uses `**/CLAUDE.md` and `**/CLAUDE.local.md`. Whether these patterns match Windows paths is A-712, checked live by AC-714.
- **F-17 extension:** `AI_HARNESS_MODEL` gets the same refusal as `-Model`. The review named only `-Model`.
- **The hook and the `deny` rule** move to package A, together with the opt-in check (D-709: the opt-in lands in A).

## External facts rechecked on 2026-12-03 (official pages; partly verbatim, partly from summaries of long pages)
- Claude Code (`code.claude.com/docs/en/`: memory, settings, hooks, cli-reference, env-vars, headless, setup):
  - Confirmed: the `CLAUDE.md` walk-up. `claudeMdExcludes` uses globs on absolute paths and cannot exclude a managed file. `autoMemoryEnabled` and `CLAUDE_CODE_DISABLE_AUTO_MEMORY=1` turn auto memory off (`0` forces it on). `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC` exists (any non-empty value).
  - Confirmed: `disableAllHooks` can be passed through `--settings` and cannot disable managed hooks. `--settings` takes inline JSON or a path, ranks above user, project and local settings, and below managed settings.
  - Confirmed: `--permission-mode` includes `manual` as an alias of `default`. Replacing the system prompt drops the safety instructions. `--max-budget-usd` stops on estimated spend; its exit code is not documented. `settings.local.json` is read at the repository root (exceptions include Windows). The native install is `claude.exe`, and npm installs the same native binary.
  - Not documented: `is_error` and the usage field names.
- Anthropic API (`platform.claude.com/docs/en/api/`: versioning, errors, messages):
  - Confirmed: the header is required. The latest version is `2026-10-21`, which removes `temperature`, `top_p` and `top_k` (a 400 on every model).
  - Confirmed: the error codes 400, 401, 402, 403, 404, 409, 413, 429, 500, 504 and 529. A user-set spend limit gives a 400 (a Claude Code workspace can give a 429). `enforced_spend_limit_reached` appears in a 429 example. `retry-after` and `x-should-retry` exist.
  - Confirmed: the advice on long non-streaming requests (over 10 minutes).
  - Not found: `ramp_limit_exceeded` as a code (only "ramp limits" causing a 429).
- OpenAI and llama.cpp:
  - Confirmed: `developer` replaces `system` for o1 and newer; `max_tokens` is deprecated. The llama.cpp server has `message.reasoning_content` and `--api-key`.
  - Not confirmed: the OpenAI error body shape (A-710); llama.cpp `max_tokens` (A-705).
- .NET and Windows (`learn.microsoft.com`): `Process.Kill(bool)` exists only in .NET Core 3.0 and later; .NET Framework has `Kill()` only. CreateProcess runs a batch file only through `cmd.exe /c`.

## Not resolved
Nothing is left open for you. Four checks are left to the packages: the `deny` rule syntax (A-713, package A); the `claude -p` JSON fields (A-703, package D); the `claudeMdExcludes` match on Windows paths (A-712, AC-714); and whether `proposal check` ignores `proposal\step<k>\` without a change (AC-705).

## Next
1. Edit the roadmap (D-708), or approve that edit, before package A.
2. Merge this revision and tag `phase7-base`.
3. Then packages A to F, and the final QA.

## Validation
`[CHECKED: powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/harness.ps1 validate -SpecFile specs/harness-phase-7-providers-and-escalation.md -> exit 0]` (`STATUS: PASS`). It ran from the worktree root, and the `PreToolUse` hook allowed it in this session. The command checks only the required sections and the `Source` values. A script check confirmed that the traceability matrix equals the inverse of the `Verifies:` lines.
