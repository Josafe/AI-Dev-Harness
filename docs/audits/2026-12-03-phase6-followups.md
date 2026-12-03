# Phase 6 follow-ups (package D, section 6)

Base: master 9cdc55e, tag `phase6-done`. Source: `docs/audits/2026-12-03-phase6-d.md`, section 6.

1. `scripts/hooks/check-harness-cwd.ps1`: the refusal reason now reads "the command line changes the directory in a command that runs harness.ps1", true whether the cd-like word comes before or after `harness.ps1` in the line. No test pinned the old text.
2. `.claude/skills/harness/SKILL.md`: step 3 now says `record` always passes the command with `-CommandFile`, never `-Command`, so `-Command` is not proposed first. The skill has 123 lines and still eight steps.
3. `scripts/test-claude-integration.ps1`: the skill-body check (F-03) pinned the old sentence (quote, dollar sign, backtick). It now requires a sentence with `-CommandFile`, `record`, "always" and "never `-Command`". This is the only test change.

Verification (this session):
- [CHECKED: scripts/test-claude-integration.ps1 -> exit 0] 30 passed, 0 failed. A first run after the skill edit failed 2 checks (F-03 pin); fixed as in item 3.
- [CHECKED: scripts\test-all.ps1 -> exit 0] STATUS: PASS WITH SKIPS; 37 suites discovered, 36 executed, 34 passed, 2 passed with skips, 0 failed; skipped suite: test-spec-integration.ps1 (as recorded by the runner).

Not done: no push, merge, amend or tag. The owner does the git operations.
