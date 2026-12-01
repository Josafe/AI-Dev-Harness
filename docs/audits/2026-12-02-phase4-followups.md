# Phase 4 follow-ups after the tag `phase4-done` (`e9d2aee`)

Branch `claude/p4-followups-88af87`, from `e9d2aee`. Source: `docs/audits/2026-12-02-phase4-final-qa.md` (QA-01 to QA-06) and the live probe of the orchestrator (2026-12-01, Claude Code 2.1.333). Nothing pushed, tagged or merged.

## Result

| ID | Outcome | Where |
|---|---|---|
| QA-01 | **Closed as SAFE** by live probe: a grouping `(...)` or `$(...)` in an allowed command prompts in both tools. | spec CC-20 |
| QA-07 (new) | In 2.1.333 the allow rules work only through the **Bash** tool; through the PowerShell tool every `powershell.exe ... harness.ps1` command prompts (nested PowerShell cannot be validated). The `PowerShell(...)` twins stay (F-08), harmless. | spec CC-20, RK-409; `CLAUDE.md`, skill, README |
| QA-02 | **Recorded only**, no code change: the decision table cannot tell `Read(**/.env*)` from `Read(//**/.env*)`; removing one `//**/` deny is caught by the structure list only. | spec Not Verified |
| QA-03 | Fixed: README "Permissions" now separates observed (`>`, `$(...)`, nested PowerShell prompt), documented (`;` splits) and checker-model-only (backtick, `<`, `@(`). | README |
| QA-04 | Fixed: `CLAUDE.md` says the main session writes `[HARNESS-REVIEWER]`; the subagent writes no bracketed label (D-417). | `CLAUDE.md` |
| QA-05 | Fixed: Status line reads D-401 to D-417. | spec |
| QA-06 | Fixed: a missing optional input (manifest, local review) is noted and the review goes on; `REVIEW: INCONCLUSIVE` only for a missing required input (artifact, task text). | subagent |

Probe table (P1 to P5 and control) is in spec CC-20. Not closed: RK-408, the desktop-app items (A-405), the live D-417 check.

## Checker

Two sentence checks in `CLAUDE.md` (Bash tool; label line), one in the skill (Bash tool), two in the subagent (QA-06), each with a mutation. Existing cases kept. `CLAUDE.md` is 54 lines (limit 120).

## Verification

- `[CHECKED: scripts/test-claude-integration.ps1 -> exit 0]` alone: 26 passed, 0 failed.
- Mutation: the Bash-tool sentence removed from the real skill: exit 1, 2 FAIL (AC-407 "skill lacks one sentence with 'Bash tool', 'PowerShell tool' and 'prompt' (QA-07)"). Reverted; SHA-256 equal to before (`fce4689b...`).
- `[CHECKED: scripts/test-all.ps1 -> exit 0]` once, nothing edited during the run: 32 suites discovered, 31 executed, 31 PASS, 0 FAIL; 1 SKIPPED (`test-spec-integration.ps1`, needs live Ollama); STATUS: PASS WITH SKIPS.
- Not checked live: that Claude follows the new Bash-tool sentence; the text is proven by the checker only.

## Commits

`67894ab` spec; `8666f03` README; `1c5bca0` `CLAUDE.md`, skill, subagent, checker; this report.
