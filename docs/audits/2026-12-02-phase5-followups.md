# Phase 5 follow-ups (package after the final QA)

Base: master `6710794`, branch `claude/p5-followups-d4d5d5`. Source: `docs/audits/2026-12-02-phase5-final-qa.md` (Suggested follow-ups, open points 1 to 3, 5a, 5d, 5f). No harness workflow command and no live model was run. Nothing pushed, merged or tagged.

## What changed (one commit each)

| # | Commit | File | Change |
|---|---|---|---|
| 1 | `e4f1ed9` | `scripts/test-harness-develop.ps1` | QA-04. The AC-504 case `specFile = ../../outside.md` gets a second canary. |
| 2 | `8830004` | `specs/harness-phase-5-developer-proposals.md` | New last section "Errata (after phase5-done, 2026-12-02)", 3 bullets (AC-512 suite count, FR-511 edits, AC-511 footprint), citing the QA report. Requirements not rewritten. |
| 3 | `8086bd2` | `.claude/skills/harness/SKILL.md` | One paragraph after the "shell must stay in the harness root" paragraph: in Bash quote `-TargetPath` and use forward slashes. |
| 4 | `a9b465a` | `.claude/agents/harness-reviewer.md` | Proposal checklist item 7, "Named values". `tools: Read, Grep, Glob` unchanged. |

Details:
- **1.** FR-505 resolves `specFile` from `<t>\.ai-harness`, so `../../outside.md` reaches `<t>\..\outside.md`, which is `<temp>\targets\outside.md`. That agrees with the QA. The old canary at `<temp>\outside.md` is two levels above the target. The new file has the same text, so the record's hash matches both and the case still stops on the intended check, not on a stale hash. The existing assertions (absent from every file of the run folder, stage saw nothing) now cover both files; none changed.
- **3.** The task's example `"C:/path/to/target"` fails the AC-408 check (no drive-letter path in the skill), so the line uses `-TargetPath "<drive>:/path/to/target"`. `CLAUDE.md`, README and all suites untouched.

## Tests

- `[CHECKED: scripts/test-harness-develop.ps1 -Only specFile -> exit 0]` 12 passed, 0 failed, `STATUS: PASS`.
- `[CHECKED: scripts/test-claude-integration.ps1 -> exit 1]` on the first try: AC-408 FAIL, `SKILL.md contains a drive letter path: 'C:/'` (my first wording). After the fix: `[CHECKED: scripts/test-claude-integration.ps1 -> exit 0]` 26 passed, 0 failed, `STATUS: PASS`.
- `[CHECKED: scripts/test-harness-develop.ps1 -> exit 0]` 55 passed, 0 failed, `STATUS: PASS`, `SKIPPED_TESTS: develop with a symbolic-link record (no privilege to create it)` (the known SKIP).
- `[CHECKED: scripts/test-all.ps1 (offline, background, run once, after all four commits) -> exit 0]` 36 suites discovered, 35 executed, 34 passed, 1 passed with skips, 0 failed. `FAILED_SUITES: none`, `SKIPPED_SUITES: test-spec-integration.ps1` (needs Ollama), `STATUS: PASS WITH SKIPS`. I passed an extra `-Offline` argument that `test-all.ps1` does not declare; the runner header says "Live suites: not included", so the run was offline.
- Not mutation-tested: I did not re-run the QA's mutation M5 against the new canary. `[CLAUDE REVIEW]` the same-text design should make it fail on the intended assertion, but this is not shown.

## Suites edited

Only `scripts/test-harness-develop.ps1` (3 added lines in the AC-504 case: a comment, `$reached`, one `WriteAllText`). No other suite changed.

## Open questions

- None blocking. Optional: the QA's live probe of the new `ask` and `deny` rules (open point 4, D4) is still not done.
