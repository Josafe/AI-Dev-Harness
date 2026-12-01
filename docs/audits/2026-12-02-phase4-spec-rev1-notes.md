# Phase 4 specification, Revision 1: notes

**Deliverable:** `specs/harness-phase-4-claude-code-integration.md` (Revision 1, draft for review), from master `fbcafd2`. Only these two documents were added; no `.claude/` file, `CLAUDE.md`, script or test was created or changed. Nothing was pushed. **Check run:** `scripts\validate-spec.ps1` on the spec: STATUS PASS; a one-off script confirmed that the traceability matrix equals the inverse of the `Verifies:` lines (9 FR, 5 NFR, 11 AC). No test was run.

## 1. Read this first: `test-all` will fail on this branch

The Phase 3 case AC-325 (`scripts/test-harness-unattended.ps1`) compares the working tree with the tag `phase2-calibrated` and allows only Phase 3 paths. This spec and these notes are new paths outside that list, so `test-all` fails once they are committed (read from the code, not run). OQ-409 proposes the fix; it can land before or with this spec.

## 2. Open questions for the owner (each with its recommendation)

| OQ | Question, in plain words | Recommendation |
|---|---|---|
| 401 | Should `CLAUDE.md` load `AGENTS.md` into every session, or only mention it? (Once `CLAUDE.md` exists, Claude Code no longer reads `AGENTS.md` by itself.) | Load it with the line `@AGENTS.md`. |
| 402 | What is the skill called, and may Claude start it by itself? | `/harness`; only you start it (`disable-model-invocation: true`). |
| 403 | Should the commands that call the local models and write files (`specify`, `review`, `revise`, `scan`, `context`) run without asking you? | No: Claude asks once per run in Phase 4. |
| 404 | Which exact read-only commands run without a prompt? | `status`, `list`, `stages`, `config`, `validate`, and `doctor` only without `-LoadCheck`. |
| 405 | Should the skill switch off Claude's file-editing tools while it runs? | Yes, Phase 4 applies nothing. |
| 406 | Which model does the reviewer subagent use? | Sonnet (cheaper); "same as main session" if you prefer. |
| 407 | Which secret files is Claude forbidden to read? | The roadmap's four patterns plus the scan's list (`.env*`, keys, certificates, credentials, `.npmrc`, ...). |
| 408 | Other rules: protect run evidence, and what about git? | Claude may not edit `runs/` and `logs/`; `git push` asks; no project rule for commits, and no project git deny (it could never be lifted locally). |
| 409 | How does the Phase 3 footprint test stop failing on Phase 4 files? | Compare the two tags `phase2-calibrated` and `phase3-done`; you set a tag `phase4-base` on `fbcafd2` for the Phase 4 check. |
| 410 | The roadmap wants a "dry run with mocks", but the CLI cannot use mocks from the command line. What then? | No CLI change: a dry run with commands that need no model (`scan`, a refused `context`, `develop`, `validate`), plus one live run by you if Ollama is up. |
| 411 | How does a session reach a project outside the harness? | Start Claude in the harness folder with `claude --add-dir <target>`; for an untrusted target use `additionalDirectories` in your local settings instead. |
| 412 | How does Claude label untrusted text and real checks? | `[UNTRUSTED DRAFT]`, `[CHECKED: <command> -> exit <n>]`, `[CLAUDE REVIEW]` / `[HARNESS-REVIEWER]`. |
| 413 | Checker name, size limits, ignore `.claude/worktrees/` in `.gitignore`? | `scripts/test-claude-integration.ps1`; `CLAUDE.md` at most 120 lines; yes. |
| 414 | Any Claude Code hooks in Phase 4? | None; reconsider in Phase 6. |
| 415 | How is the work split? | Packages A, B, C below. |

## 3. Verified against the documentation, and what stays an assumption

A documentation agent read `code.claude.com/docs/en/` (`skills.md`, `sub-agents.md`, `permissions.md`, `settings.md`, `memory.md`, `tools-reference.md`, `setup.md`) on 2026-12-01. The spec's table CC-01 to CC-18 holds the details. The Claude Code version was not recorded; AC-403 re-checks everything at implementation.

- **FACT:** skill and subagent paths and frontmatter; `allowed-tools` only pre-approves (so the skill must not use it); `tools` allowlist of subagents; deny, then ask, then allow, and a deny anywhere wins; Bash and PowerShell rule syntax and compound splitting; a Bash deny without a PowerShell rule silently disables the PowerShell tool; gitignore path forms; `--add-dir` loads the target's skills and subagents but not its permission rules or `CLAUDE.md`; `additionalDirectories` loads nothing; `@` imports; 2-minute and 10-minute shell timeouts; `run_in_background` with a completion notice.
- **ASSUMPTION:** that Claude Code (not the model) enforces a subagent's `tools` list; whether `Read(**/.env*)` reaches a file in an added folder; how long a skill's `disallowed-tools` lasts; whether `/add-dir` loads configuration like `--add-dir`; `-File scripts/harness.ps1` with forward slashes in both shells; skill `name` length rules; that a BOM hides frontmatter. AC-409 (manual) checks the first two live.

## 4. Proposed packages

| Pkg | Content | Needs | Exit check |
|---|---|---|---|
| A | OQ-409 fix; checker skeleton (frontmatter reader, permission matcher, agnostic scan, footprint); `.claude/settings.json`; `CLAUDE.md`; re-check of the CC table | owner decisions | AC-403, 405, 406, 408, 410, part of 401 |
| B | Skill, subagent, README section "Claude Code" | A | AC-401, 404, 407, 410, 411 |
| C | Manual checks in a real session: live permissions and subagent, dry run | B | AC-402, AC-409 |

Final QA by an independent session, then your tag `phase4-done`.
