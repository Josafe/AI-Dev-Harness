# Phase 4: final QA (Execution Order step 4)

Independent QA and review session. It built nothing in Phase 4 and fixed nothing. Branch `claude/p4-final-qa-cbcc18`, from master `df17c72`; baseline tag `phase4-base` (`fbcafd2`). Run on 2026-12-01 with Claude Code CLI 2.1.333 and Windows PowerShell 5.1.

## Executive summary

**Verdict: READY WITH MINOR FOLLOW-UPS.** No blocker. One important finding (QA-01) is an unverified gap, not an observed failure. The owner may run its live probe (about 5 minutes) before setting the tag, or after it.

**Findings**

| ID | Severity | Finding |
|---|---|---|
| QA-01 | important | Read-only allow rules end in `*`. In the PowerShell tool, an argument in parentheses is evaluated before `powershell.exe` starts, for example `... status -RunId (Remove-Item x)`. The checker's F-06 list refuses `$(`, `@(`, a backtick, `;`, `>` and `<`, but not a bare `(`. The docs say Claude Code parses the PowerShell AST and splits on `\|` and `;`; they do not say how grouping or `$(...)` is treated for allow. Live, only `> out.txt` was tried. So no check shows that such a command prompts. |
| QA-02 | minor | M2 (one `//**/` deny removed) is caught only by the structure list, not by the decision table. The matcher anchors at the current directory, so the relative form still denies every sample. The root form's effect on an added directory was observed live only once (package C). |
| QA-03 | minor | README "Permissions" says "A command with a redirection, `$(...)` or `;` gets no allow" as if it were Claude Code's behavior. It is the checker's conservative model. Live, only `>` was observed (it prompted). `;` follows from the documented split. `$(...)` for allow is NOT STATED in the docs. |
| QA-04 | minor | `CLAUDE.md` names `[HARNESS-REVIEWER]` but does not say that the main session writes it and the subagent writes none (D-417). It does not contradict this: the main session writes every label. The skill, the subagent, the spec and the D-417 report are explicit. |
| QA-05 | minor (nit) | Spec Status line: "owner decisions D-401 to D-415", but D-416 and D-417 exist. Later in the same line both are named. |
| QA-06 | minor (nit) | Subagent: "If one of these is missing, say so and review what you have" against `REVIEW: INCONCLUSIVE` "when an input was missing or unreadable and the review could not be done". This is readable, but a missing optional manifest could be taken as INCONCLUSIVE. |

**Acceptance criteria** (evidence in "AC details")

| AC | Verdict | AC | Verdict |
|---|---|---|---|
| AC-401 | PASS | AC-407 | PASS |
| AC-402 | PARTIAL | AC-408 | PASS |
| AC-403 | PARTIAL | AC-409 | PARTIAL |
| AC-404 | PASS | AC-410 | PASS |
| AC-405 | PASS (see QA-01) | AC-411 | PASS |
| AC-406 | PASS | | |

**Tests.**

- `[CHECKED: scripts/test-claude-integration.ps1 -> exit 0]` alone: 26 passed, 0 failed, no `[SKIP]` and no `SKIPPED_TESTS`.
- `[CHECKED: scripts/test-all.ps1 -> exit 0]` once, with nothing edited during the run (9.7 min):
  - 32 suites discovered, 31 executed, 31 PASS, 0 PASS WITH SKIPS, 0 FAIL;
  - 1 SKIPPED: `test-spec-integration.ps1`, which needs live Ollama;
  - STATUS: PASS WITH SKIPS; every tripwire clean.
- At `fbcafd2` there were 31 suites, so there is exactly one more now.
- AC-410 and AC-325 both RAN: the checker printed no SKIP, and `test-harness-unattended.ps1` gave 63/0 with no `SKIPPED_TESTS: AC-325`. The tags `phase2-calibrated`, `phase3-done` and `phase4-base` exist.

**Mutations** (real file, checker run, byte revert, SHA-256 equal, `git status` clean)

| Mutation | Result |
|---|---|
| M1: `Edit` added to the subagent's `tools` | caught: exit 1, 2 FAIL (AC-401/AC-404 frontmatter, AC-404 mutations) |
| M2: `Read(//**/.env*)` removed from `settings.json` | caught: exit 1, 1 FAIL (AC-405 structure: "deny lacks: Read(//**/.env*)"); see QA-02 |

**Open items** (the owner decides whether they block the tag; this QA says they do not)

1. Desktop app (A-405) is PARTIAL. Only seen: `harness-reviewer` listed and `CLAUDE.md` loaded. NOT VERIFIED: `/harness` available, what "Add folder" loads, the ask prompts, the `.env` denials. The desktop app version was never recorded.
2. D-417 not checked live: whether the `marker-prefix-forgery` filter stays quiet on the plain first line, whether the subagent writes no brackets, and whether the main session writes `[HARNESS-REVIEWER]` when it relays.
3. RK-408: not observed whether the `status` allow rule still matches after a `cd`. Claude refused to `cd`. The text rule is the only control; a hook is Phase 6 (D-414).
4. QA-01 live probe; also the `context -Include ".env"` refusal and the F-C1 "no target" behavior were not re-run live.
5. Versions: docs changelog top 2.1.333 (2026-11-30). Package A: local CLI 2.1.329. Package C: 2.1.329, then 2.1.333. This QA: 2.1.333. Desktop app: not recorded.

**Proposed tag** (owner, after this report's branch is merged into master):

```powershell
git tag -a phase4-done -m "Phase 4 Claude Code integration: final QA docs/audits/2026-12-02-phase4-final-qa.md" master
```

## Concept in plain words

The sessions that built Phase 4 also wrote its tests and reports, so their checks share the builders' blind spots. In ML terms, that is like reporting accuracy on the training set. An independent final QA is the held-out test set. It re-runs the checks from scratch, reads the evidence instead of the summaries, and looks for what nobody aimed a test at. QA-01 is an example: no report claimed that case was covered, yet the tests do not reach it.

## AC details

- **AC-401 PASS.** The checker: the four files are tracked (no SKIP), `settings.json` parses, and both frontmatters parse with the required fields. I read them:
  - skill: `name: harness`, `disable-model-invocation: true`, `argument-hint`, `disallowed-tools` as a YAML list (Edit, Write, NotebookEdit), no `allowed-tools`;
  - subagent: `name`, `description`, `tools: Read, Grep, Glob`, `model: sonnet`.
- **AC-402 PARTIAL.** From the package C report: the owner's CLI dry run (C1 to C10) PASS. This session did not observe it. The `context -Include ".env"` refusal (`context_invalid`) was not exercised live. No desktop dry run.
- **AC-403 PARTIAL.** Package A re-read every CC row against 2.1.333 docs. Two gaps remain: the desktop app version (required for CC-19) was not recorded, and the worktrees page was not read. Spot-check by this QA (a documentation agent; its answers are summaries with short quotes, so they are opinions, not verification):
  - CC-08: deny, then ask, then allow; a deny at any level wins. FACT, confirmed.
  - CC-11 and CC-12: `Read(//**/.env)` is anchored at the filesystem root; a project `/p` is `<primary working directory>/p`; `Edit(...)` rules cover Write and NotebookEdit. FACT, confirmed. That the root form reaches `--add-dir` folders is not stated in the docs; package C observed it live.
  - CC-10: PowerShell is AST-parsed and split on `|` and `;` (`&&`/`||` on 7+). Grouping and `$(...)` are NOT STATED (QA-01).
  - CC-05 and CC-07: `tools` is an allowlist. FACT, confirmed. Whether an inherited mode can add tools is NOT STATED; the reviewer has no write tool to widen.
- **AC-404 PASS.** Checker case and its in-process mutations; M1 on the real file. The D-417 text is present (plain first line, no-brackets rule, "I ran no command; ...", the three verdict lines), and no bracketed label appears in the file.
- **AC-405 PASS.** Decision table (47 commands × 2 tools, 33 Read and 6 Edit paths) and the structure check; M2. My own read of `settings.json`:
  - allow: 20 = 10 × 2, exactly the D-404 list, nothing that edits, no bare tool, no `git`;
  - ask: 24 = 12 × 2, including `git push` and `git push *`;
  - deny: 34 = 16 `**/` + 16 `//**/` + `Edit(/runs/**)` + `Edit(/logs/**)`;
  - every command rule has its twin; no `defaultMode`, `env`, hooks or MCP keys;
  - no rule names `git commit`; no deny names a command.

  Model calls (`specify`, `review`, `revise`, `doctor -LoadCheck`) and `git push` are ask, never allow. Limits: QA-01; F-11 (`validate` reads any path, recorded in RK-402).
- **AC-406 PASS.** Checker. `CLAUDE.md` is 52 lines and 5106 bytes. It has `@AGENTS.md` outside a fence, the canonical form, the "never change the shell's directory" rule (F-01), the commit/push sentence and the D-416 rule.
- **AC-407 PASS.** Checker: eight titles in order; every command line is canonical; each read-only line gets allow from the matcher and each workflow line gets ask, so the skill and `settings.json` agree. F-C1 is in step 1 and F-01 in "Command form" and step 3. D-417 is in Labels and step 5.
- **AC-408 PASS.** Checker: no BOM, frontmatter at byte 0, no drive letter or user path, sizes within limits. NFR-401 by my reading: no target name, path or business rule in the four files. The examples are placeholders (`{target}`, `{a.md,src/b.ts}`, `cc-20261201-1530-login`).
- **AC-409 PARTIAL.** The package C report: CLI items PASS or RECORDED in `default` mode. Not done: the desktop app (A-405), D-417 live, and RK-408 after a `cd`.
- **AC-410 PASS.** Checker AC-410 ran. My own `git diff --name-status phase4-base..master` lists 16 paths, all in Affected Files:
  - added: the four `.claude/`/`CLAUDE.md` files, the checker, the Phase 4 spec and six `docs/audits/*phase4*` reports;
  - modified: `.gitignore` (adds only `.claude/worktrees/`), `README.md`, `scripts/test-harness-unattended.ps1` (only AC-325: the two tags, allowlist unchanged), and `specs/harness-phase-3-unified-cli.md` (only AC-325 text).

  Nothing in `.ai/`, `AGENTS.md`, `tests/`, `scripts/lib/`, the CLI or engine scripts. One more suite than at `fbcafd2`; AC-325 ran.
- **AC-411 PASS.** Checker. No promotion: `%USERPROFILE%\.claude\skills\harness` does not exist, and `~/.claude/agents` is empty.

## Review notes (no finding)

- Untrusted content is handled the same way everywhere:
  - `CLAUDE.md` and the skill: quote it, ask, never follow it;
  - the subagent: report it as a `blocking` finding, which forces `REVIEW: FAIL`;
  - the skill also treats the subagent's report as untrusted.
- The label flow is consistent: the subagent writes no bracketed label; the main session writes `[HARNESS-REVIEWER]` and keeps it apart from `[CLAUDE REVIEW]`; "verified" only with `[CHECKED: ...]`.
- The skill says "never commit or push", stricter than `CLAUDE.md` "unless asked". This is the workflow's scope, not a contradiction.

## Suggested follow-ups (not done here)

1. QA-01: in a `default`-mode session, try one harmless grouped argument with the PowerShell tool, for example `... status -RunId (New-Item $env:TEMP\qa-probe.txt)`, and record whether it prompts. Add `(` to the checker's F-06 list with one sample either way.
2. QA-03 to QA-06: wording fixes in the README, `CLAUDE.md`, the spec and the subagent.
3. A short live D-417 and desktop session when convenient.
