# Phase 4 specification, Revision 1: independent review

**Reviewed:** `specs/harness-phase-4-claude-code-integration.md` Revision 1 and its notes, against `AGENTS.md`, `docs/phase3-context.md`, roadmap Phase 4, XR-04, XR-06, XR-09, XR-10, the README "Unified CLI", `scripts/test-harness-unattended.ps1` (AC-325) and `scripts/validate-spec.ps1`. The reviewer did not write Revision 1. **Result:** 2 blockers, 6 important, 5 nits. No contradiction with D-302 (no `-Background` or `cancel` is used), no harness-agnosticism break, no Phase 5 or 6 scope creep beyond F-12.

## Documentation spot-check (2026-12-01, `code.claude.com/docs/en/`, by a documentation agent; Claude Code version not recorded)

| Row | Result | Evidence page |
|---|---|---|
| CC-08 deny, ask, allow; deny anywhere wins; lists merge | confirmed | `permissions`, `settings` |
| CC-10 PowerShell rules; Bash deny turns PowerShell off | confirmed with qualifiers: only "on Windows with Git Bash installed"; the cure is a **scoped** `PowerShell(...)` rule; a Bash rule does not restrict the PowerShell tool; the 5.1 split on `\|` and `;` only is implied, not stated | `tools-reference`, `permissions` |
| CC-11 path forms; Read deny | **corrected:** `/p` anchors at the **primary working directory**, not the repository root. A Read deny also blocks Edit and Write (not NotebookEdit), best-effort for Grep and Glob, and for shell commands Claude Code recognizes (`cat`, `head`, `tail`, `sed`, `tee`, redirection targets), not for arbitrary subprocesses | `permissions` |
| CC-14 added directories | confirmed; `/add-dir` loads skills and subagents like `--add-dir` (was ASSUMPTION) | `permissions`, `skills` |
| CC-13 `auto`, `bypassPermissions` from project or local settings | confirmed (ignored there since v2.1.257) | `settings` |
| CC-03 `disallowed-tools` duration | **now FACT:** the restriction clears on the next user message | `skills` |
| CC-05, CC-06 | confirmed; `model` also takes `fable`; an unset subagent mode inherits the parent's | `sub-agents` |
| Desktop app | "+" then "Add folder" adds a folder to a running local session; Worktree is off by default. Whether project skills, subagents and `CLAUDE.md` load as in the CLI, and whether "Add folder" loads the folder's skills like `/add-dir`: not stated | `desktop` |

## Findings

| ID | Sev | Finding | Proposed fix |
|---|---|---|---|
| F-01 | blocker | The allow rules match `-File scripts/harness.ps1`, a path relative to the shell's current directory. The shell's directory persists, and an added target is a working directory: after `cd <target>`, a target that ships its own `scripts/harness.ps1` runs **target code without a prompt** under an allow meant for read-only commands. | `CLAUDE.md` and skill rule: every harness command runs from the harness root; never change directory. AC-406/AC-407 check the sentence. AC-409 records whether the allow still matches after a `cd`. New RK-408. |
| F-02 | blocker | AC-325 compares the working tree with `phase2-calibrated`; any Phase 4 path fails `test-all` (FACT by reading the code, as Revision 1 says; not run before the fix). | D-409 applied now (test compares the two Phase 3 tags); Phase 3 spec AC-325 text updated. |
| F-03 | important | `disallowed-tools` (D-405) clears on the next user message (CC-03, now FACT). The skill's first step asks questions, so the block ends early; NFR-405 and FR-402 step 8 must not rely on it. It also contradicts the "Task text with quotes" edge case (Claude cannot write the task file in the same turn). | State the limit in FR-402 and NFR-405; the text of step 8 is the control. Task file: written only after the user agrees, in a later turn, under the permission mode. |
| F-04 | important | CC-11 says `/p` is relative to the project root; it is the primary working directory. In a desktop Worktree session that is the worktree. | Correct CC-11; D-408 rules still protect the active harness copy's `runs/` and `logs/`. |
| F-05 | important | Desktop app (orchestrator finding): Revision 1 names only `claude --add-dir`. With Worktree on, the harness root is the worktree: `runs\` and `logs\` land there and go when it is removed, and the untracked `settings.local.json` is absent. | FR-406 desktop path: start in the harness folder, Worktree off, add the target with "+", "Add folder". Loading of skills there: ASSUMPTION, checked by AC-409. New OQ-416 on Worktree off for real runs. |
| F-06 | important | Wildcard read-only allows (`P status *`, `P validate *`) could match a command with redirection (`> file`), a subexpression `$(...)` or a chained statement. CC-09 splits compounds, but redirection and subexpressions in a PowerShell rule are not documented. | AC-405 table adds such samples with expected "not allow" (the matcher refuses `>`, `$(`, backtick and `;` inside an allow match); AC-409 tries one redirection live. |
| F-07 | important | AC-410 and AC-325 SKIP without git or the tags. A final QA that sees SKIP would pass a footprint that was never checked. | Final QA (Execution Order step 4) requires both cases to run, not SKIP. |
| F-08 | important | CC-10 rationale: the project has no Bash deny (D-407 are `Read`, D-408 `git push` is ask), but the owner's local git denies are Bash denies; the scoped `PowerShell(...)` twins of FR-404 are what keep the PowerShell tool on. | Say so in FR-404 and the edge case; AC-405 keeps the twin check. |
| F-09 | nit | AC-408 pattern `[A-Za-z]:[\\/]` matches `https://` in any URL. | Use `(?<![A-Za-z])[A-Za-z]:[\\/]`. |
| F-10 | nit | D-409 leaves the follow-up commits between `phase3-done` and `fbcafd2` (OQ-322, OQ-323, OQ-315 to OQ-318) outside every footprint check. | Record as known; those were reviewed when merged. |
| F-11 | nit | `validate -SpecFile <any path>` is allowed without a prompt and reads any file; it prints only section names and `**Source:**` values. | Record in RK-402; no rule change. |
| F-12 | nit | FR-407 example "a project's test command" invites running target code, which Phase 4 does not need (Phase 6 runs verification). | Drop the example. |
| F-13 | nit | CC-05 omits `fable`; CC-06's mode inheritance is broader than stated. | Update the rows. |

**Not verified:** the doc rows were read by an agent, not tried live; AC-409 remains the live check.
