# Phase 6 spec, Revision 1: notes for the owner

Spec: `specs/harness-phase-6-controlled-application.md` (Revision 1). Base: master `20e9c3b` plus Revision 0 (`d7d4e57`). No code changed. `[CHECKED: harness validate -SpecFile specs/harness-phase-6-controlled-application.md -> exit 0]`: section names and Source values only.

## In one paragraph
Claude may now apply a `valid` proposal, but only after your own message approves it, every time (D-614). First `harness proposal check` confirms that the target files are still the ones the local model saw and copies them into `runs\<id>\backup\<n>\`. The check that counts runs right before Claude writes, and it stores the test commands you approved. Claude writes the files with Edit and Write, runs only those commands, and `harness record` writes `<target>\.ai-harness\changes\<runId>.json`. Undo is git first, then the backup; `proposal check -RestoredFrom <n>` confirms the restore. The harness never applies, never runs a target command and never runs git.

## Your decisions (one line each)
- D-601 One hook that blocks a harness command run from the wrong folder, only if package C finds it cheap; otherwise no hook (known limit).
- D-602 Your approval covers the named test commands, exactly as written; any other command needs a new approval.
- D-603 Protected files (`.github/`, `CLAUDE.md`, ...) are never part of an application; Claude handles them as a separate task.
- D-604 All or nothing: every proposed file is applied, or none.
- D-605 Backups stay until you delete the run folder; at most 10 MB per file and 50 MB per backup.
- D-606 You may apply a proposal by hand and record it with `-Executor human`.
- D-607 The state is kept in the `develop` run's manifest.
- D-608 The command is spelled `proposal check`.
- D-609 `-ApprovedBy` stores your label, never the chat text.
- D-610 Line ending and BOM changes are warnings, not errors.
- D-611 After a failed test Claude stops; a fix needs a new approval. One application per passing check.
- D-612 You tag `phase6-base` on the merge of this revision.
- D-613 `record` accepts only the approved command lines and says the results are reported, not proven.
- D-614 No pre-authorization; the application record is the only target file the harness writes.

## What changed after the review
- F-01 (blocker): a replaced file that is also listed as a change is one item, not two.
- The check that counts moved to just before the first write (F-02).
- Test commands are bound to the check (F-04, D-613); `-CommandFile` avoids Bash changing the text (F-03).
- New: size limits, a restore check, re-hash of not-applied paths and of the backup, `applications[]` per backup set.
- A read failure is now `stage_failed`; the backup failure test is forced on the write side (F-06).
- The `harness` git fields are copied from the `develop` manifest, so `record` runs no git (F-15).
- Hard links are a known limit (F-23). No open question is left.

## Next
You merge the branches and tag `phase6-base`; then packages A (check), B (record), C (Claude Code files), D (live, with you), final QA.
