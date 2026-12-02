# Specification

**Title:** Harness usage report: how much of the work the local Ollama models do compared with Claude Code (read-only baseline before Phase 5)
**Status:** Revision 2 (2026-12-02), owner decisions D-U01 to D-U09 (the owner accepted every Revision 1 recommendation). Package A (script, config with the owner's prices, fixtures, suite) is merged on master `563e90b` (report `docs/audits/2026-12-02-usage-a.md`). Package B (`-Since`, `-Until`, `-GroupBy`, `-ByPhase`, `-BySession`, README section, AC-U11 run on real data, FR-U07 and AC-U07) is implemented on branch `claude/usage-b-ca2238`, not merged (report `docs/audits/2026-12-02-usage-b.md`). Notes: `docs/audits/2026-12-02-usage-spec-notes.md`.
**Applies to:** AI-Dev-Harness master `5bf90f1` (tag `phase4-done` is an ancestor).
**IDs:** `FR-Unn`, `NFR-Unn`, `AC-Unn`, `D-Unn` (owner decision; D-Unn decides OQ-Unn of the same number), `OQ-Unn` (open question, with a RECOMMENDATION), `RK-Unn`, `A-Unn` (assumption). "Phase 3 NFR-303" is `specs/harness-phase-3-unified-cli.md`; "Phase 4 CC-nn" is `specs/harness-phase-4-claude-code-integration.md`.

## Goal

A read-only report that answers: how many tokens did the local models and Claude Code process, what share was local, and what would it cost at cloud prices. Per period (and per phase, where tags allow) it shows tokens in and out for each source and model, the local share in %, an estimated cloud cost of what Claude did, and the cloud-equivalent cost of the local tokens. It is the baseline for deciding whether Phase 5 (local developer proposals) saves cloud usage, and it can also state "X% of the work runs on your machine". It reads local files only, changes nothing, and prints no prompt or message content. It does not change the CLI, the scripts or the telemetry writer.

## Context

**Local telemetry** (FACT, read 2026-12-02; the data is not copied here). `logs\model-calls.jsonl` (written by `scripts/lib/telemetry.ps1`, `Write-HarnessModelTelemetry`) has one JSON record per model call. Fields used: `timestamp_utc` (end of the call), `run_id` (may be null in old records), `agent`, `model`, `status` (`success` or `error`), `duration_ms`, `load_duration_ns`, `prompt_eval_count` (tokens in), `eval_count` (tokens out). Version 2 records add `schema_version`, `call_id`, `profile`, `model_called`, `thinking_chars` and more; Phase 0 records lack them. The file starts with a BOM. The read found 122 records (the orchestrator counted 117 earlier; the log grows): `status` error records have empty token counts (11 of them), the models include old validation models (`deepseek-r1:32b`, `qwen2.5-coder:*`) and a test record with model `synthetic-test`, and the current profiles in `.ai/config.json` use `qwen3.5:9b` (fast) and `qwen3.6:35b` (deep, review). `logs\` is ignored by git, and each git worktree writes its own `logs\` (Phase 4 D-416), so calls made in a worktree are not in the main file. Local thinking is recorded only as `thinking_chars`; no thinking token count exists.

**Claude Code transcripts** (FACT for the version seen, `version` 2.1.329 in the sample; not a public contract). `%USERPROFILE%\.claude\projects\<project-key>\<sessionId>.jsonl`, one folder per working directory; the key is the path with every non-alphanumeric character replaced by `-`, so a worktree has its own key (the harness key followed by `--claude-worktrees-<name>`). Session subfolders hold `subagents\agent-*.jsonl`. At spec time: 58 session files under the harness key, about 151 MB under the harness and its worktree keys, the largest transcript on the machine about 23 MB. Records of `type` `assistant` carry `message.model`, `message.id`, `requestId`, `timestamp`, `sessionId`, `isSidechain`, `version` and `message.usage` with `input_tokens`, `output_tokens`, `cache_creation_input_tokens`, `cache_read_input_tokens`, `cache_creation.ephemeral_1h_input_tokens` and `ephemeral_5m_input_tokens`, `output_tokens_details.thinking_tokens`, and an `iterations` array. **Observed duplicates:** one API message appears in more than one record (same `message.id` and `requestId`, different `apiBlockIndex`, same `usage` in the sample), so summing every record counts it twice or more (A-U01).

**Git tags** (FACT): `phase0-done` to `phase4-done` and `phase4-base` exist; their dates are tagging times, not work times, and the last three tags fall on the same day, so a phase window is approximate (OQ-U03).

**Prices** are not in the repository and are not decided here (FR-U06).

## Owner decisions

The owner accepted every Revision 1 recommendation as written (2026-12-02); the spec text follows them. Each D-Unn decides the OQ-Unn of the same number: **D-U01** standalone script; **D-U02** allowlist scope; **D-U03** `-Since/-Until/-GroupBy/-ByPhase`, windows approximate; **D-U04** text and `-Json`, HTML later; **D-U05** headline shares are output tokens and cost; **D-U06** the owner fills the prices and picks the reference model before or after package A (`null` gives `n/a`); **D-U07** electricity and time cost out of scope; **D-U08** error records count as failed calls, `synthetic-test` excluded; **D-U09** packages A and B as in Execution Order.

## Open Questions (all decided; text kept for traceability)

Each has a RECOMMENDATION that the owner accepted.

- **OQ-U01 (form):** a standalone `scripts/usage-report.ps1` or a new CLI command `harness usage`. A CLI command changes the Phase 3 contract (parser, exit codes, manifest, tests); this report needs no run, no manifest and no Ollama. **RECOMMENDATION:** standalone script, with its own suite; the CLI may wrap it later.
- **OQ-U02 (scope):** which Claude project keys count. **RECOMMENDATION:** an allowlist: the harness root's key and its worktree keys by default; `-IncludeProject <path>` (repeatable) adds a target project; a key that is not listed is never opened. Sensitive projects are excluded by construction.
- **OQ-U03 (periods and phases):** date ranges plus an optional mapping to git tags. **RECOMMENDATION:** `-Since`, `-Until`, `-GroupBy day|week|month|none`, and `-ByPhase`, which builds windows from an ordered tag list in the config; the output says phase windows are approximate (work overlaps and tags are set later).
- **OQ-U04 (output):** text table plus `-Json`; a static HTML page. **RECOMMENDATION:** text and JSON now; HTML in a later package, once the numbers are trusted.
- **OQ-U05 (what "tokens" and "share" mean):** see FR-U05. Thinking tokens are a subset of output, shown but not added. Cache tokens are separate columns. Claude's cache reads are re-reads of the same context on every turn, so an all-tokens share is dominated by them. **RECOMMENDATION:** the headline shares are the share of **output tokens** and the share of **cost-equivalent**; the all-tokens share is printed too and labeled.
- **OQ-U06 (reference model for the local cloud-equivalent, and the prices):** the owner chooses the reference model and fills the price table from the official pricing page. **RECOMMENDATION:** the model the owner would otherwise use for the same drafting job; the report always names it and says the equivalent ignores quality differences (a 9b local model is not worth a large cloud model). If the owner pays a subscription, the Claude cost is an API-equivalent list-price estimate, not the bill; the output header says so.
- **OQ-U07 (electricity, hardware, local time cost):** **RECOMMENDATION:** out of scope; local wall time (`duration_ms`) is shown, nothing else.
- **OQ-U08 (local records that are not real work):** error records and the `synthetic-test` model. **RECOMMENDATION:** error records count as failed calls with no tokens; models listed in `excludeLocalModels` of the config (default `synthetic-test`) are excluded and counted in a warning.
- **OQ-U09 (packages):** **RECOMMENDATION:** two. A: ingestion, deduplication, totals, prices, text and JSON (gives the whole-history baseline). B: periods, phases, README section. HTML is a later package C only if wanted.

## Functional Requirements

### FR-U01 - Command and parameters

**Source:** USER
**Basis:** Goal, OQ-U01

`scripts/usage-report.ps1`, Windows PowerShell 5.1, no mandatory parameter (Phase 3 NFR-303). Parameters: `-HarnessRoot` (default: the parent of the folder that holds the script); `-ClaudeDir` (default `%USERPROFILE%\.claude\projects`; tests pass a fixture); `-Config` (default `<root>\.ai\usage-report.json`); `-IncludeProject <path>` (repeatable); `-Since`, `-Until` (UTC dates; `-Since` inclusive, `-Until` exclusive; default all time); `-GroupBy` (`none` default); `-ByPhase`; `-BySession`; `-Json`; `-OutFile <path>` (FR-U09). Unknown or bad arguments exit 2 with the first line `ERROR: invalid_arguments: <text>`. Exit codes: 0 report printed (warnings allowed); 2 error (arguments, unreadable config, no source readable). The script never prompts and ends with an explicit `exit`.

### FR-U02 - Sources and scope

**Source:** USER
**Basis:** OQ-U02

Claude side: the folders of `-ClaudeDir` whose name equals the harness key or starts with the harness key followed by `--claude-worktrees-`, plus the key of each `-IncludeProject` path (key rule in Context); in each, `*.jsonl` at the top level and under `<session>\subagents\`. Local side: `<root>\logs\model-calls.jsonl` and every `<root>\.claude\worktrees\*\logs\model-calls.jsonl` that exists, deduplicated by `call_id` (records without one: by `timestamp_utc`, `model` and `run_id`). A missing source is a warning, not an error, unless nothing at all is readable (exit 2). Keys in the config's `excludeKeys` are never opened, even when included by a parameter.

### FR-U03 - Reading local telemetry

**Source:** USER
**Basis:** Context, OQ-U08

One record per JSONL line, BOM dropped, streamed. A line that does not parse, or has no `model` or `timestamp_utc`, is counted in `skipped_lines` and never stops the run. A missing or empty `prompt_eval_count` or `eval_count` counts as 0 tokens and the call is counted in `calls_without_counts`. `status` other than `success` counts in `failed_calls`. `model_called` false counts as no call. Models in `excludeLocalModels` are skipped and counted. The record's time is `timestamp_utc`. Local wall time is the sum of `duration_ms`.

### FR-U04 - Reading Claude transcripts

**Source:** USER
**Basis:** Context, A-U01

Each file is read line by line (NFR-U02); only records of `type` `assistant` with a `message.usage` object count. A record is identified by `message.id` plus `requestId`; the first sight creates the entry, a later record with the same pair replaces the stored usage only when its `output_tokens` is larger (streaming snapshots), otherwise it is a duplicate and is counted in `duplicates_dropped`. A record without `message.id` uses `uuid`; one without either is counted in `skipped_lines`. Missing usage fields count as 0 and are counted in `records_with_missing_fields`; unknown fields are ignored. Records with `message.model` `<synthetic>` or all-zero usage are skipped and counted. The record's time is `timestamp`; its kind is `subagent` when `isSidechain` is true or the file is under `subagents\`, else `main`. The dedup set holds keys only, never records. The `version` values seen are listed in the output; a version outside the set tested (config `knownVersions`) adds a warning, not an error.

### FR-U05 - What is counted as a token

**Source:** USER
**Basis:** OQ-U05

For every source and model the report keeps these separate columns: `in` (Claude `input_tokens`; local `prompt_eval_count`), `cache_write_5m`, `cache_write_1h`, `cache_read` (Claude only), `out` (Claude `output_tokens`; local `eval_count`), `thinking` (Claude `thinking_tokens`, a subset of `out`, never added to it; local: not measured, shown as empty). Derived: `in_all` = `in` + `cache_write_*` + `cache_read`. Local shares, with C = Claude and L = local, as percentages with one decimal: `out_share` = L.out / (L.out + C.out); `cost_share` = L.equiv / (L.equiv + C.cost); `all_tokens_share` = (L.in + L.out) / (L.in + L.out + C.in_all + C.out), always printed with the note that it is dominated by cache reads. A share with a zero or unknown denominator is `n/a`, never 0.

### FR-U06 - Prices and cost

**Source:** USER
**Basis:** OQ-U06

Prices are never in code. The config `.ai/usage-report.json` (new, tracked, a template; the owner fills the values) holds `prices.source_url`, `prices.retrieved` (date), `prices.currency` (`USD`), and `prices.models[]` with `match` (an exact model name as in `message.model`, or a prefix ending in `*`), and per million tokens `input`, `output`, `cache_write_5m`, `cache_write_1h`, `cache_read`; plus `referenceModel` (the name of a `prices.models` entry that prices the local tokens). The template ships with every value `null` and the source URL empty. Claude cost per row = sum of tokens/1e6 × the matching price; local cloud-equivalent per row = `in` × reference `input` + `out` × reference `output` (no cache, no thinking line). A row whose model has no match, or a null price it needs, shows cost `n/a`, is listed in the warnings, and is left out of every total (the total says how many rows it left out); a missing price is never read as 0. The output states the price table's source URL and date, the reference model, and "API list-price estimate, not a bill; local equivalent ignores quality" (A-U03: whether the 5 minute and 1 hour cache-write prices differ, and their size, is for the owner to read from the pricing page).

### FR-U07 - Periods and phases

**Source:** USER
**Basis:** OQ-U03

`-Since/-Until` filter by each record's UTC time. `-GroupBy day|week|month` adds a period column (UTC; week starts Monday). `-ByPhase` takes the ordered `phases[]` of the config (`name`, `tag`, optional `at`: an ISO UTC time that overrides the tag). A tag without `at` is resolved with read-only `git --no-optional-locks for-each-ref` (the tag's creator date, converted to UTC); a tag that cannot be resolved is a warning and merges its window into the next. Phase n covers (time of phase n-1, time of phase n]; the first starts at the beginning, and records after the last tag fall in `after:<last name>`. The output says the windows are approximate. `-ByPhase` and `-GroupBy` together: phases are rows, periods are not shown.

### FR-U08 - Output

**Source:** USER
**Basis:** OQ-U04

Text (default): a header (UTC range, price table date, reference model, the caveats of FR-U06), a table per period or phase with one row per source and model (calls, in, cache write, cache read, out, thinking, cost or equivalent, local wall time), the three shares of FR-U05, then a warnings block (skipped lines, duplicates dropped, rows without a price, excluded models, unknown versions). `-Json`: one JSON document (`schema_version` 1) with the same numbers: `range`, `prices` (source, date, reference model), `rows[]`, `totals`, `shares`, `counters`, `warnings[]`; no table formatting. Numbers are not rounded in JSON; money is rounded to cents only in the text. `-BySession` adds one row per Claude session id and kind (main or subagent) and one per local `run_id`, with counts only.

### FR-U09 - Read-only and privacy

**Source:** USER
**Basis:** AGENTS.md principle 9, Goal

The script opens files only for reading (`FileShare.ReadWrite`, so a live session's transcript can be read) and runs no other program except the read-only git of FR-U07. It uses no network. It writes only to stdout, or to `-OutFile` when that path resolves under `<root>\runs\` (any other path: exit 2 `invalid_arguments`; an existing file is not overwritten). The output holds only counts, model names, dates, versions, session ids, run ids and short project labels (the key's part after the harness key, such as `worktree:p4-a-67e397`; an included project shows only its last path segment). It never holds message or tool content, `cwd`, a git branch, an absolute path, or the user name. It never writes the transcripts' text to a temp file or a log.

### FR-U10 - Documentation

**Source:** PROJECT
**Basis:** Phase 4 FR-408 style

Package B adds a short README section "Usage report": the command, the parameters, the meaning of the shares, the caveats (API-equivalent, tag dates, local logs of removed worktrees are lost), and where the config lives. `AGENTS.md`, `CLAUDE.md`, the CLI and every existing script stay unchanged.

## Non-Functional Requirements

### NFR-U01 - Platform and dependencies
Windows PowerShell 5.1 and .NET Framework only; no module, no external executable (git is optional and only for tag resolution); no hard-coded prices, paths, user names or project names (project-agnostic, AGENTS.md "Purpose").

### NFR-U02 - Streaming and size
Memory use does not grow with the size of a transcript: files are read with a stream reader, one line in memory, a cheap text test (the line holds `"usage"`) before any JSON parse. The full history at spec time (about 151 MB) completes in 5 minutes or less on the owner's machine (target, measured in AC-U10, not a pass criterion of the offline suite). A single line over 16 MB is skipped and counted.

### NFR-U03 - Offline, side-effect-free tests
`scripts/test-usage-report.ps1` follows the `test-all.ps1` suite contract: parses, no mandatory parameter, explicit `exit`, exit 0 only if every assertion passes, no network, Ollama or Claude Code, writes only under `TEMP`, tripwire clean, skipped assertions reported as `SKIPPED_TESTS:`. Fixtures are fixed files under `tests/fixtures/usage/`; expected values are literal numbers worked out by hand in the golden file, never computed with the script.

### NFR-U04 - Tolerance of format drift
An unknown record type, an unknown field, a missing optional field or a new `version` never fails the run. A change that makes every assistant record unreadable (zero counted records from a non-empty source) is a warning `format_unrecognized` naming the file's `version`, so a silent zero is never reported as "no usage".

## Acceptance Criteria

"Suite" is `scripts/test-usage-report.ps1`. "Golden" is `tests/fixtures/usage/expected-summary.json`, hand-computed. "Manual" is recorded in the package report with PASS or FAIL per item.

### AC-U01 - Fixtures and golden
Verifies: NFR-U03
`tests/fixtures/usage/` holds: a fake `-ClaudeDir` with a harness-key folder (main and subagent transcripts), a worktree-key folder, a listed-in-`excludeKeys` folder and an unrelated-project folder; a fake `<root>\logs\model-calls.jsonl` (a Phase 0 record, version 2 records, an error record without counts, a `synthetic-test` record, a malformed line, a BOM); a test config with literal prices; the golden. Each fixture file is below 20 KB.

### AC-U02 - Local telemetry
Verifies: FR-U03, FR-U05
The suite's local totals (calls, failed calls, calls without counts, `in`, `out`, wall time, skipped lines, excluded records) equal the golden. Mutation: removing the `synthetic-test` exclusion changes the call count.

### AC-U03 - Deduplication and missing fields
Verifies: FR-U04, NFR-U04
A fixture message appears three times with the same `message.id` and `requestId` and counts once; a pair with a larger later `output_tokens` keeps the larger; a record without `requestId` uses `message.id`; records without `usage`, with only some usage fields, with model `<synthetic>`, with an unknown `type`, and a truncated line are tolerated with the golden counters (`duplicates_dropped`, `records_with_missing_fields`, `skipped_lines`). A fixture whose every assistant record lacks `usage` gives the warning `format_unrecognized`. Mutation: counting every record doubles the golden totals.

### AC-U04 - Scope and privacy
Verifies: FR-U02, FR-U09
Default scope counts only the harness-key and worktree-key folders; the unrelated and the excluded folders contribute 0 and their key does not appear in the output; `-IncludeProject` adds the unrelated folder's totals; `excludeKeys` wins over `-IncludeProject`. The fixtures contain sentinel strings in message text, `cwd`, branch and file names (for example `SENTINEL-CONTENT`, a fake user name, a fake drive path); none appears in the text output, in the JSON output or in `-BySession`. Mutation: no sentinel check passes when the script is changed to echo `cwd`.

### AC-U05 - Prices, cost and equivalent
Verifies: FR-U06
With the test config the per-row costs and the local equivalent equal the golden, including a row that uses the 1 hour cache-write price and a prefix `match`. A model without a match and a null price give `n/a`, a warning, and are excluded from the totals with the exclusion counted; no run shows 0 for a missing price. The shipped template config has every price `null` and an empty `source_url` (a check of `.ai/usage-report.json`). A static scan finds no digit price in `scripts/usage-report.ps1`.

### AC-U06 - Shares
Verifies: FR-U05
`out_share`, `cost_share` and `all_tokens_share` equal the golden to one decimal; a fixture with no local calls gives 0.0 for the local share, one with no Claude rows gives 100.0, one with neither or with unknown cost gives `n/a`.

### AC-U07 - Periods and phases
Verifies: FR-U07
`-Since/-Until` boundaries (inclusive since, exclusive until), `-GroupBy day|week|month` (a record at 23:59:59Z and one at 00:00:00Z on the next day land in different days; a Sunday and a Monday in different weeks) and `-ByPhase` with `at` times equal the golden; every record falls in exactly one phase (the phase totals add up to the all-time total). A phase tag without `at` is resolved in a temporary git repository created by the suite with two tags (SKIPPED when git is missing); an unknown tag gives a warning and a merged window.

### AC-U08 - Read-only
Verifies: FR-U09
The suite takes SHA-256 hashes of every fixture file and of the tracked harness files before and after a run, and lists `runs\` and the temp root: nothing changes except a new `-OutFile` under `runs\` of a temporary harness root; an `-OutFile` outside `runs\` exits 2 and creates nothing; an existing `-OutFile` is not overwritten. A static scan finds no `Set-Content`, `Out-File`, `Add-Content`, `Remove-Item`, `Invoke-WebRequest`, `Invoke-RestMethod` or `Start-Process` in the script outside the `-OutFile` branch.

### AC-U09 - Forms and exit codes
Verifies: FR-U01, FR-U08
`-Json` output parses and holds the fields of FR-U08 with the golden values; the text output holds the header caveats (price date, reference model, "not a bill") and the three shares; a bad argument and an unreadable config exit 2 with `ERROR:` first; no readable source exits 2; a missing price file and a missing worktree log are warnings with exit 0. Assertions match tokens and numbers, never PowerShell or .NET text.

### AC-U10 - Large input (manual)
Verifies: NFR-U02
A generated 50 MB transcript in `TEMP` (many records, some lines over 1 MB) is read; the run completes, the process working set stays below 300 MB, and the counted totals equal the generator's literal totals. The run time on the full real history is recorded.

### AC-U11 - Real data cross-check (manual)
Verifies: FR-U03, FR-U04, FR-U05, FR-U08
On the owner's machine: the local `calls` equals the number of non-empty lines of `logs\model-calls.jsonl` minus the excluded; the local `in` and `out` equal `Measure-Object -Sum` over the same fields; for one Claude session, the totals equal an independent count (a second method, such as a hand pass over that file's distinct `message.id` values); the result is recorded with the date and the Claude Code version(s) in the transcripts.

### AC-U12 - Suite contract and regression
Verifies: NFR-U01, NFR-U03, FR-U10
`scripts\test-all.ps1` offline runs the new suite and reports PASS, and `test-syntax.ps1` parses the new script. `git diff --name-only phase4-done` lists only the files of "Affected Files". The README section exists (package B).

## Traceability Matrix

| Requirement | Acceptance criteria |
|---|---|
| FR-U01 | AC-U09 |
| FR-U02 | AC-U04 |
| FR-U03 | AC-U02, AC-U11 |
| FR-U04 | AC-U03, AC-U11 |
| FR-U05 | AC-U02, AC-U06, AC-U11 |
| FR-U06 | AC-U05 |
| FR-U07 | AC-U07 |
| FR-U08 | AC-U09, AC-U11 |
| FR-U09 | AC-U04, AC-U08 |
| FR-U10 | AC-U12 |
| NFR-U01 | AC-U12 |
| NFR-U02 | AC-U10 |
| NFR-U03 | AC-U01, AC-U12 |
| NFR-U04 | AC-U03 |

## Affected Files

| File | Change | Requirements |
|---|---|---|
| `scripts/usage-report.ps1` (new; package B extends it) | The report | FR-U01 to FR-U09 |
| `.ai/usage-report.json` (new, tracked; package A holds the owner's prices and the phases) | Prices, reference model, phases, `excludeKeys`, `excludeLocalModels`, `knownVersions` | FR-U02, FR-U06, FR-U07 |
| `scripts/test-usage-report.ps1`, `tests/fixtures/usage/*` (new; package B adds `claude-periods\`, `local-periods\`, the `phases` of `config.test.json` and the golden sections for periods, phases and sessions) | Offline suite, fixtures, golden | NFR-U03, AC-U01 to AC-U09 |
| `README.md` (package B: one section) | Usage report | FR-U10 |
| `scripts/test-claude-integration.ps1` (package A: AC-410 only) | The Phase 4 footprint compares `phase4-base..phase4-done` (D-409) | AC-U12 |
| `docs/audits/2026-12-02-usage-a.md`, `docs/audits/2026-12-02-usage-b.md` (new) | Package reports | Execution Order |

Package B decisions (the spec left them open): a record is de-duplicated first and a window or bucket uses the time of its first sight; a record without a usable time is outside any `-Since`/`-Until` window and, when grouped, falls in `(no time)`; `-BySession` ranks Claude sessions by list-price cost, lists session ids only when they look like ids (`[A-Za-z0-9._-]{1,64}`, otherwise `(none)` or `(no run)`), and the text shows the top 20 per source (`-Json` all); phases use the creator date of the tag via `git for-each-ref %(creatordate:unix)`, end inclusive; a phase dated before the one above it has an empty window and a warning.

Not modified: `.ai/config.json`, the CLI, `scripts/lib/*`, `AGENTS.md`, `CLAUDE.md`, `.claude/*`, telemetry files.

## Execution Order

One package per session; after each, the suite, `scripts\test-all.ps1` offline once as the final run, a report `docs/audits/<date>-usage-<pkg>.md`, then stop for review. Nothing is pushed.

| Step | Package | Needs | Exit check |
|---|---|---|---|
| 0 | Owner decisions D-U01 to D-U09 (done); Revision 2; the owner fills the prices and the reference model, or leaves them `null` | Revision 1 | recorded |
| 1 | **A** Script (ingest, dedupe, totals, prices, shares, text and JSON, `-OutFile`), template config, fixtures, golden, suite | 0 | AC-U01 to AC-U06, AC-U08, AC-U09, AC-U10, AC-U12 |
| 2 | **B** Periods, phases, `-BySession`, README; AC-U11 run on real data | 1 | AC-U07, AC-U11, AC-U12 |

## Edge Cases

- **Prices left `null`:** the report still gives tokens and shares; costs are `n/a`, never 0.
- **A running session's transcript** grows while read: shared read, a half-written last line is skipped and counted.
- **Moved or deleted worktree:** its transcript folder may stay while its `logs\` is gone: local usage of that worktree is missing (README caveat, RK-U02).
- **Claude Code subscription:** cost is the list-price equivalent; the report cannot know the plan (OQ-U06).
- **A target project's own sessions** are not in the harness key; they appear only through `-IncludeProject`.
- **Clock and timezone:** every time is UTC; a day boundary differs from the owner's local day.

## Dependencies

Phase 4 done. The owner supplies the prices and the reference model (OQ-U06). No Ollama, network or Claude Code needed to run the suite; the real-data check needs the owner's `~\.claude\projects` and `logs\`.

## Risks and Rollback

| ID | Risk | Mitigation |
|---|---|---|
| RK-U01 | The transcript format changes (field names, duplicate pattern). | NFR-U04, `knownVersions` warning, `format_unrecognized`, AC-U11 cross-check. |
| RK-U02 | Local telemetry is incomplete (worktree logs removed, runs on another machine). | FR-U02 reads existing worktree logs; README says so; the report states the range of local data. |
| RK-U03 | The share misleads (cache reads, quality differences, tag dates). | OQ-U05 headline shares, FR-U06 caveats, FR-U07 "approximate". |
| RK-U04 | Reading other projects' transcripts leaks private data. | FR-U02 allowlist, FR-U09 no content, AC-U04 sentinels. |

**Rollback.** Delete the script, the config, the suite and the fixtures; revert the README section. No existing file changes behavior.

## Assumptions

- **A-U01:** duplicate records of one message carry the same or a growing `usage`; the larger `output_tokens` is the final one. Verified in one sample only (equal usage); AC-U11 and AC-U03 test it.
- **A-U02:** `thinking_tokens` is a subset of `output_tokens` (as the sample's numbers suggest) and Ollama's `eval_count` includes the model's thinking tokens.
- **A-U03:** the cache-read price is a fraction of the input price and the 1 hour cache write costs more than the 5 minute one; the owner reads the real values; the spec states no price.
- **A-U04:** the top-level `usage` equals the sum of its `iterations`; the script uses the top level.
- **A-U05:** `prompt_eval_count` can be lower than the real prompt when Ollama reuses its cache; local tokens in are then a lower bound.

## Not Verified

- No code, config or fixture exists. The record shapes were read from one transcript and the local logs on 2026-12-02 (Claude Code 2.1.329); other versions were not read.
- The duplicate pattern was seen in the first assistant records of one session; its frequency and the "growing usage" case were not measured.
- Real token totals, shares and costs were not computed here (by design: spec only).
