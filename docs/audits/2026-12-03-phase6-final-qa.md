# Phase 6 final QA (independent, light)

Branch `claude/nostalgic-dubinsky-36f884` from `f146f5e` (master `3f876de` plus the package D report). One Sonnet session. Every judgement is `[CLAUDE REVIEW]`. No workflow command, no model, no git write other than the commit of this file. Evidence is taken from reports A to D; code and tests were read only where a claim needed it.

## AC table
| AC | Verdict | Evidence |
|---|---|---|
| AC-601 | PASS | A: 7 conflict cases, exit 1, no backup, `check_failed`; mutation M1 below fails the `stale` case. |
| AC-602 | PASS | B: 20 refusals, exit 2, target/manifest/run folder byte-identical (suite, test-all PASS). |
| AC-603 | PASS | A and B: tripwire (hashes, timestamps, listings) on every check and record case; live footprint see AC-612. |
| AC-604 | PASS | A: exact backup (CRLF, BOM, binary), index hashes, set 2 leaves set 1; backup failure exit 2. |
| AC-605 | PASS | A: refusals, integrity, lock, approval stale/unbound; exit codes as FR-608. |
| AC-606 | PASS | B: exits 3/1/0 and statuses, entries, origins, warnings, D-611 two applications. |
| AC-607 | PASS | B: all refusals incl. changes junction (ran); mutation M2 below. |
| AC-608 | PASS | B: AST scan, canary stored unchanged, `bash -c` ran, no canary file. |
| AC-609 | PASS | A: manifest suite 34 cases incl. new schema cases. |
| AC-610 | PASS | A and B: parser rows, `stages` 14 entries, existing CLI cases unchanged. |
| AC-611 | PASS | C: `test-claude-integration.ps1` 30 passed; settings, CLAUDE.md, skill, reviewer within limits; mutations M1-M4 in C; M3 below. |
| AC-612 | PASS (accepted) | D: every functional step passed live (approve, develop, checks, Write, verify, record, rollback, restore, Edit refusals, hook, LF). Footprint = cumulative windows; `ask` prompts inferred. Owner accepted both (D open points 1 and 2): "Val podem seguir". |
| AC-613 | PASS | Diff below; test-all line below: 37 discovered, one more than at `phase6-base` (36). Not skipped. |
| AC-614 | PASS | A offline (exit 1 then 0, `restore_confirmed`, changed index exit 2); D live: check-3 exit 1, check-4 exit 0. |

## test-all
`[CHECKED: powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/test-all.ps1 -> exit 0]`, offline, nothing written during it, at `f146f5e`:
```
Suites discovered: 37 | Executed: 36 | Passed: 35 | Passed with skips: 1 | Failed: 0 | Skipped: 1
FAILED_SUITES: none
SKIPPED_SUITES: test-spec-integration.ps1
STATUS: PASS WITH SKIPS
```
Skipped, NOT verified: `test-spec-integration.ps1` (live, needs Ollama); the symbolic-link record case in `test-harness-develop.ps1` (no privilege). Suite count at base: `git ls-tree` shows 37 `scripts/test-*` files, minus `test-all.ps1` itself = 36.

## AC-613 footprint
`[CHECKED: git diff --name-status refs/tags/phase6-base HEAD -> exit 0]`: 21 entries, all Affected Files: `.claude/` (agent, settings, skill), `CLAUDE.md`, `README.md`, `scripts/hooks/check-harness-cwd.ps1`, `scripts/lib/application.ps1`, `cli.ps1`, `run-manifest.schema.json`, `scripts/test-harness-apply.ps1`, `test-claude-integration.ps1` and the FR-611 suites (cli, manifest, concurrency, scan-context), `test-harness-develop.ps1` (errata), the spec, four audit reports. Nothing under `.ai/`, `AGENTS.md`, goldens or other `scripts/lib/`.

## Mutations (temporary edit, narrow run, revert, `sha256sum -c` of the three files OK, `git status --short` empty)
| Id | Rule | Edit | Run | Result |
|---|---|---|---|---|
| Q1 | stale blocks the check | `application.ps1`: `stale` returns `$null` | `test-harness-apply.ps1 -Only "AC-601 stale"` | caught: exit 1 expected, got 0 (exit 1) |
| Q2 | `record` refuses a command not in `verify[]` | `cli.ps1` D-613 loop: `if ($true)` for the command comparison | `-Only "AC-607 binding"` | caught: tripwire, record written for the unapproved command (exit 1) |
| Q3 | hook blocks cd-then-harness | `check-harness-cwd.ps1`: `$false -and` before the cd test | `test-claude-integration.ps1` | caught: D-601 hook decision case failed, 29/30 (exit 1) |

## Not verified
Per-command footprint and the `ask`/Write prompts live (accepted by the owner as evidence, inferred); Opus behaviour (D ran on Sonnet); PowerShell 7; other targets; the live suite; the symbolic-link case.

## Verdict
**READY** for the tag `phase6-done`. The owner merges and tags; nothing was pushed, merged or tagged here.

## Follow-up candidates (package D section 6, none done)
1. Hook message: say "in a command with harness.ps1" instead of "before".
2. Skill: say "`record` always with `-CommandFile`", so Claude does not propose `-Command` first.
3. Guide: the approval template used placeholders that the owner sent unfilled; give a filled example or a different form.
4. Guide: the model note (Opus asked, session ran on Sonnet): say how to check or set the model before the run.
