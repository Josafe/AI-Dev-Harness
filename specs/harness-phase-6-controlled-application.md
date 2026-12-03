# Specification

**Title:** Harness modernization, Phase 6: controlled application through Claude Code (`harness proposal check`, backups, the application procedure, `harness record`, the application record, rollback guidance)
**Status:** Revision 1 (2026-12-03), owner decisions D-601 to D-614; ready for implementation once merged. The owner accepted every recommendation ("Accept all"): D-601 to D-612 decide OQ-601 to OQ-612 of the same number, D-613 and D-614 are new (from the review's F-04 and F-09). The independent review `docs/audits/2026-12-03-phase6-spec-review.md` (F-01 to F-23: 1 blocker, 5 important, 9 minor, 8 nits) is applied here. Requirements marked "(D-6nn)" follow that decision. Revision 1 notes: `docs/audits/2026-12-03-phase6-spec-rev1-notes.md`. Next (D-612): the owner merges this revision into master and tags `phase6-base` on that merge commit, then package A.
**Applies to:** AI-Dev-Harness master `20e9c3b` (tag `phase5-done` at `9776833` is an ancestor; the Phase 5 follow-ups are merged) plus Revision 0 of this spec (`d7d4e57`).
**IDs:** `FR-6nn`, `NFR-6nn`, `AC-6nn`, `D-6nn` (owner decisions), `RK-6nn`, `A-6nn`. FR-601 to FR-605 and AC-601 to AC-603 keep the numbers of roadmap Phase 6. XR-nn, O-nn and "roadmap FR-6nn" are `docs/roadmap/modernization-roadmap.md`; "Phase 3 FR-3nn" is `specs/harness-phase-3-unified-cli.md`; "Phase 4 FR-4nn", "CC-nn", "RK-4nn" and "D-4nn" are `specs/harness-phase-4-claude-code-integration.md`; "Phase 5 FR-5nn" and "D-5nn" are `specs/harness-phase-5-developer-proposals.md` (with its Errata); "F-nn" is a finding of `docs/audits/2026-12-03-phase6-spec-review.md`.

## Goal

Phase 5 produces an untrusted proposal and applies nothing. Phase 6 lets Claude Code apply a `valid` proposal to the target, under the owner's approval, with three deterministic aids from the harness: `harness proposal check` re-checks, directly before the first write, that the target files are still the ones the local model saw, records the approved verification commands and copies the files into a backup; `harness record` writes what was applied and the verification results that the executor reports for those approved commands; and fixed rollback guidance says how to undo an application from git or from the backup, with a check that confirms the restore. **The harness itself never applies a change, never runs a command of the target and never runs a git command.** Claude applies with its own Edit and Write tools, under the session's permission mode, only after the owner's own message approves that application (D-614).

Out of scope: a harness command that writes target files other than the application record (roadmap `[X]` "harness auto-apply"); commit, push or deploy automation (`[X]`); a patch format (D-501); deleting target files as part of an application; running the target's verification inside the harness; run cleanup (`[O]`); local agents with tools (`[X]`); MCP servers (`[X]`); pre-authorized application (D-614).

## Context

**Verified in code at `20e9c3b`** (FACT, read for Revision 0 and confirmed by the independent review):

- **CLI parser.** `scripts/harness.ps1` passes `$args` to `ConvertFrom-HarnessCliArguments` (`scripts/lib/cli.ps1` line 423), which takes exactly **one** command token and then `-Name value` pairs; any other bare token is `unexpected argument`. A value is the next token even when it starts with `-`, so `-ExitCode -1` parses. The command table `$script:HarnessCliCommands` (line 63) has `specify`, `review`, `revise`, `scan`, `context`, `validate`, `status`, `list`, `stages`, `config`, `doctor`, `architecture`, `plan`, `qa`, `code-review`, `develop`, `approve`. The option names (line 58) include `ApprovedBy` but not `Applied`, `Command`, `CommandFile`, `ExitCode`, `NotVerified`, `WorkingDirectory`, `Executor`, `Verify` or `RestoredFrom`; the switches are `Json`, `Overwrite`, `LoadCheck`. So `proposal check` (two tokens, D-608) needs a parser change.
- **`-RunId` today.** On every workflow command, `-RunId` names the **new** run that the command claims (`New-HarnessRunClaim`, `scripts/lib/manifest.ps1`); `CLAUDE.md` line 28 and `SKILL.md` line 56 say "pass your own `-RunId`", "new for every run". `proposal check -RunId` and `record -RunId` name the `develop` run instead (A-606, D-607).
- **Manifest schema** (`scripts/lib/run-manifest.schema.json`). Unknown properties are allowed. `verification` is an untyped array, always empty today. `trust` is `untrusted-draft`, `deterministic-check`, `verified-by-command`. The `error.category` enum holds `invalid_arguments`, `validation_failed`, `needs_human_input`, `artifact_in_use`, `stage_failed`, `internal_error` and the others of Phase 3 and Phase 5. Stage `status` is `pending`, `running`, `succeeded`, `failed`, `skipped`, `unsupported`, `cancelled`; stage `verdict` is `PASS`, `FAIL` or null. `Test-HarnessManifestInvariants` (`manifest.ps1` line 503) rejects a `succeeded` run that holds a `failed` stage (`invariant_succeeded_failed_stage`) and a duplicate stage id plus attempt. `Write-HarnessManifest` writes atomically. The manifest's `harness {gitCommit, gitDirty}` is written by `develop`.
- **The proposal** (`scripts/lib/proposal.ps1`, `New-HarnessProposalDocument` line 955). `runs\<id>\proposal\proposal.json` holds `status` (`valid`, `invalid`, `needs_input`), `trust` `untrusted-draft`, `spec {name, revision, file, sha256}`, `files[] {index, path, action (create|replace), language, content, sha256, sizeBytes, contentFile, currentSha256, currentLineEndings}` and `changes[] {path, description}`. `sha256` is over the UTF-8 bytes without BOM of `content`; `currentSha256` and `currentLineEndings` (`lf`, `crlf`, `mixed`, `none`) are null for `create`. `files\NN.txt` is byte-identical to `content`; content line endings are always LF (Phase 5 FR-501 rule 3: "Phase 6 converts"). The manifest's `proposal {status, file, sha256, ...}` holds the SHA-256 of `proposal.json`; artifacts `proposal-raw` and `proposal` are `untrusted-draft`.
- **Every `replace` path is also a `changes[]` item** (Phase 5 FR-502 rule 7; `action_mismatch` otherwise, `proposal.ps1` line 887). `Test-HarnessProposal` skips such items in its later change checks (line 896). A `create` path listed in `changes[]` is also `action_mismatch`. Two items with the same path are only the warning `duplicate_change`; a `changes[]` path that does not exist is only the warning `change_target_missing`. This is the basis of the "described file" rule of FR-602 (F-01).
- **Context hashes.** The manifest's `context.files[] {path, sha256, sizeBytes}` lists every file that was in the run's context in full (Phase 3 FR-313). Phase 5 FR-502 rule 6 already compared `replace` paths with these hashes at parse time (`stale_context`) and refuses a `replace` of a file outside the context (`replace_without_full_context`).
- **Path rules.** `Test-HarnessProposalPathRules -Root -Path [-SkipProtected]` (`proposal.ps1` line 691) applies FR-502 rules 1 to 4 (path form, inside the target, excluded and protected paths, reparse points) and returns the path's current state. Check can reuse it.
- **Approval.** `Test-HarnessCliApproval` (`cli.ps1` line 2721) runs Phase 5 FR-505 steps 1 to 5 (record schema, name, derived spec path, spec hash, binding to this harness's `approve` run). `develop` stores `request.approval {specRevision, specSha256, ...}`. `approve -Overwrite` moves the old record to `runs\<id>\replaced\`.
- **Locks.** `Enter-HarnessArtifactLock` / `Exit-HarnessArtifactLock` give one named mutex per target and spec name; `approve` and `develop` take it.
- **`status -Json`** prints a fixed summary (`runId`, `workflow`, statuses, `exitCode`, `stages`, `warnings`, `error`, `manifestPath`), not the whole manifest.
- **Git ignore.** `.gitignore` ignores `/runs/` and `logs/`, so backups under `runs\` are never tracked by the harness repository.
- **Claude Code files.** `.claude/settings.json`: 10 `allow` rules per tool (read-only commands), `ask` for every workflow command including `develop` and `approve` and for `git push`, `deny` for secret reads and for `Edit(/runs/**)`, `Edit(/logs/**)`, `Edit(**/.ai-harness/approvals/**)`, `Edit(//**/.ai-harness/approvals/**)`. `CLAUDE.md` is 56 lines, 6,034 bytes (Phase 4 NFR-404 limit: 120 lines, 8 KB); its line 55 lists the commands of the D-416 Worktree rule. The skill is 94 lines (limit 250) with exactly eight steps (Phase 4 AC-407), `disallowed-tools: Edit, Write, NotebookEdit`, which Claude Code clears at the user's next message (CC-03), and the `-TaskFile` rule for text holding `"`, `$` or a backtick (line 59); `harness-reviewer` is 71 lines (limit 120) with `tools: Read, Grep, Glob`.

**Earlier decisions and findings this spec builds on** (FACT, from the documents named):

- D-414: no hooks in Phase 4; reconsidered in Phase 6 (D-601).
- RK-408 (Phase 4) and open item 3 of `docs/audits/2026-12-02-phase4-final-qa.md`: the allow rules name `-File scripts/harness.ps1`, relative to the shell's current directory; after a `cd` into a target that ships its own `scripts/harness.ps1`, an allowed command runs target code without a prompt. The text rule in `CLAUDE.md` and the skill is the only control; "a hook is Phase 6". Phase 6 is the first phase in which Claude runs commands in the target (its verification), so a `cd` becomes likely (FR-609).
- D-520 (from Phase 5 F-05): `.claude/`, `.github/`, `.vscode/`, `.devcontainer/`, `.husky/`, `CLAUDE.md`, `CLAUDE.local.md`, `AGENTS.md`, `.mcp.json`, `.gitattributes`, `.gitmodules` are `path_protected` in `files[]`; a `changes[]` entry there is only the warning `change_protected`: "a change to them is drafted by Claude after review, never taken from a local proposal" (D-603).
- D-501: full files only, actions `create` and `replace`. D-516: in Phase 5 Claude declines to apply and points to `runs\<id>\proposal\files\`.
- Phase 4 QA-07 (Claude Code 2.1.333): allow rules take effect only through the Bash tool. Phase 4 D-416: runs and logs are written inside a worktree and lost with it.
- Open items carried from Phase 5 (`docs/audits/2026-12-02-phase5-final-qa.md`, `docs/audits/2026-12-02-phase5-followups.md`): the live probe of the `ask` and `deny` rules of Phase 5 (open point 4, D4) is not done; the next live evaluation takes one footprint check per run (Phase 5 Errata, QA-03). Both are folded into AC-612.
- Roadmap O-06 (commit or ignore `<target>\.ai-harness\`; "commit `specs/` and `changes/`; decide per project") is still open and is the owner's per project; this spec does not decide it.

**Design choices beyond the roadmap** (marked `Source: PROJECT` or "Project choices" below): the application state is kept in the `develop` manifest's new `application` key (D-607); `check` re-runs the approval check and the FR-502 path rules; the check that counts runs directly before the first write (F-02); the verification commands are fixed in the check and bound in `record` (D-613); `record` re-hashes the applied files, the not-applied paths and the backup; one application per passing check (D-611); `proposal check -RestoredFrom` confirms a rollback (F-07); `record -NotVerified` is the explicit way to record an application without verification; one verification entry per `record` call.

## Functional Requirements

### FR-601 - The harness never applies changes

**Source:** USER
**Basis:** roadmap FR-601, XR-07, XR-09, roadmap Scope `[X]` "harness auto-apply"; D-614

No harness command writes a target file other than `<t>\.ai-harness\changes\<runId>.json` (FR-606), which only `record` writes (the AC-603 exception, confirmed by D-614 from XR-07). Applying is done by Claude Code with its Edit and Write tools, under the session's permission mode, after the owner's approval of FR-603 step 3. **Every application needs that approval; there is no pre-authorization** (D-614): roadmap FR-601's "unless authorized beforehand" is deliberately dropped. The harness never runs the target's verification (FR-609), never runs a `-Command` text (NFR-603) and never runs a git command (FR-605, NFR-603). The legacy scripts get no Phase 6 command.

### FR-602 - `harness proposal check`

**Source:** USER
**Basis:** roadmap FR-602, XR-04, Phase 5 FR-502, FR-505; D-603, D-605, D-607, D-608, D-613; F-01, F-06, F-07, F-14, F-17, F-20

```text
proposal check -TargetPath <t> -RunId <develop run id> [-Verify <file>]
proposal check -TargetPath <t> -RunId <develop run id> -RestoredFrom <n>
```

The first form is an **apply check**; the second a **restore check** (FR-605 step 3). `-RunId` names an existing `develop` run (A-606). `-TargetPath` is required (XR-07) and must equal that run's `target.root` after both are made canonical (ordinal, ignoring case), so a check of the wrong target is refused. The command reads the target only, writes only under `<harness>\runs\<id>\` (NFR-602), runs no target command and calls no model.

**Project choices:** `-Verify`, `-RestoredFrom`, the result file, the backup layout, the size limits and the conflict codes.

**Described file (F-01).** A `changes[]` item whose path equals a `files[]` path (ordinal, ignoring case) is that file's description, never a separate item: it gets no staleness check, no backup copy, no `kind` of its own, and it is never listed in `-Applied` or `notApplied[]` apart from its file. A **change item** is a `changes[]` item that is not a described file; several change items with the same path (ignoring case) collapse into the first one, and `NN` below is that item's 1-based index in `changes[]`. A change item on a D-520 protected path is a **protected change item** (D-603).

**`-Verify <file>`** (D-613). A UTF-8 file (BOM removed, LF or CRLF), at most 16 KB, outside the target, `runs\` and `logs\`, with 1 to 10 non-empty lines; blank lines are ignored. Each line is `<workingDirectory>|<command>`, split at the first `|` (Windows paths cannot hold `|`). `workingDirectory` is `.` or a relative path inside the target (FR-502 rule 1 form), an existing directory, not a reparse point; `command` follows the `-Command` character rules of FR-604. Neither part has leading or trailing white space; no two lines are equal. The lines are stored exactly in the check result as `verify[] {workingDirectory, command}`. Without `-Verify`, `verify[]` is empty and `record` accepts only `-NotVerified` for that application.

**Preconditions** (refused as in the FR-608 table; only an `ERROR:` line, nothing written, F-17): `-RunId` passes `Test-HarnessRunId` and `runs\<id>\manifest.json` exists and is schema-valid; `workflow` is `develop`; run `status` is `succeeded` and `proposal.status` is `valid` (a `needs_input` run is exit 3; an `invalid` proposal or a failed run is exit 2); `<t>` and `<t>\.ai-harness` are not reparse points; `-Verify` and `-RestoredFrom` are not both given; the `-Verify` file passes the rules above; `-RestoredFrom` is an integer of 1 or more naming a backup set whose manifest entry has `complete` true. **Then, in this order:** it takes the artifact lock of the target and the run's `request.name` (the lock of `develop` and `approve`), and prints `RUN_ID: <id>`.

**Apply check, steps after the lock** (the first failing step ends the check):

1. **Proposal integrity.** The SHA-256 of `proposal\proposal.json` equals the manifest's `proposal.sha256`; for each `files[]` entry, the SHA-256 of `files\NN.txt` equals `files[].sha256`. Else exit 2 `stage_failed`, "proposal artifact changed since develop" plus the file name (`proposal.json` or `NN.txt`).
2. **Approval still valid.** `Test-HarnessCliApproval` for the run's `request.name` (Phase 5 FR-505 steps 1 to 5). The record's `revision` and `specSha256` must also equal the run's `request.approval.specRevision` and `request.approval.specSha256`, so an approval of another revision made after `develop` does not count. Else exit 3 `needs_human_input` with the fixed approval message.
3. **Path rules again.** Every `files[]` path and every change item passes FR-502 rules 1 to 4 now (`Test-HarnessProposalPathRules`), because the file system may have changed (a junction, a new directory). A `files[]` path that fails is the conflict `path_rule` with the rule's code as sub-code (for example `path_reparse_point`, `path_protected`). A protected change item is not a conflict: it gets the warning `change_protected` and is listed in `protectedChanges[]`; it never joins the application (D-603). Any other rule failure of a change item is the conflict `path_rule`.
4. **State, staleness and size.** For each `files[]` entry: `replace`: the target file exists and is a file (else conflict `missing`) and its SHA-256 equals `currentSha256` (else conflict `stale`); `create`: nothing exists at the path (a file is conflict `exists`, a directory `create_over_directory`). For each change item that is not protected: a directory at its path is the conflict `change_is_directory` (F-20); when its path is in the run's `context.files[]`, a differing SHA-256 is the warning `change_context_changed` (Claude implements a change from the current file; the local description was written for the old one); a path not in the context gets no staleness check. Protected change items are hashed for `paths[]` only. **Size (D-605, F-14):** a path to be backed up that is larger than 10 MB (10,485,760 bytes) is the conflict `backup_too_large` with that path; when the paths to be backed up hold more than 50 MB (52,428,800 bytes) in total, the conflict `backup_too_large` names the first path, in `paths[]` order, that crosses the total. **A read or attribute failure** in steps 3 and 4 (a locked file, access denied) is exit 2 `stage_failed`, `result` `error`, no backup (F-06).
5. **Backup** (only when steps 1 to 4 found no conflict). The **paths to be backed up** are every `files[]` path and every change item that is not protected. Each one that exists is copied byte for byte into `runs\<id>\backup\<n>\` (`n` = 1, 2, ... per run), named `F<NN>.bin` for `files[]` index NN and `C<NN>.bin` for change item NN, never by a model path. After each copy the copy's SHA-256 must equal the source's; then `backup\<n>\index.json` lists `{path, kind (file|change), action (create|replace|change), existed, sha256, sizeBytes, lineEndings, backupFile}` for every path to be backed up, including the ones that did not exist (`existed` false, `backupFile` null: rolling back a `create` means deleting the file). A read or write failure (including a failure to create `backup\<n>\`) or a hash difference is exit 2 `stage_failed`, `backup.complete` false. A backup set is never overwritten: every passing apply check makes a new set `<n>`. Backups are kept until the owner deletes the run folder; there is no cleanup code (D-605).
6. **Result file and manifest.** `runs\<id>\application\check-<k>.json` (UTF-8 without BOM, `k` = 1, 2, ... per run, counting both forms) is written for every outcome after the lock: `schemaVersion` 1, `runId`, `attempt` (`k`), `mode` `apply`, `startedAtUtc`, `endedAtUtc`, `result` (`passed`, `conflicts`, `needs_input`, `error`), `conflicts[] {code, subCode, path}`, `warnings[] {code, path}`, `protectedChanges[]`, `verify[]`, `paths[] {path, kind, action, protected, existed, sha256, sizeBytes, lineEndings}` (the state the check saw; for every `files[]` path and every change item, protected ones included), `backup` (`{set, files, bytes, complete, indexSha256}` or null). Then the manifest (FR-607).

**Restore check, steps after the lock** (`-RestoredFrom <n>`, F-07): (R1) the SHA-256 of `backup\<n>\index.json` equals the manifest's `indexSha256` for that set, else exit 2 `stage_failed`; (R2) for each index entry: the path passes FR-502 rules 1 to 4 (else conflict `path_rule`); `existed` true: the path is a file whose SHA-256 equals `sha256` (else conflict `not_restored`); `existed` false: nothing exists at the path (else conflict `not_removed`); a read failure is exit 2 `stage_failed`; (R3) the result file as step 6, with `mode` `restore`, `restoredFrom` `n`, no `verify[]` entries and `backup` null. No approval check, no backup. Exit 0 when no conflict, else exit 1.

Every file-system call uses `-LiteralPath` or a .NET API; the target is opened for reading only (`FileShare.ReadWrite`, `FileAccess.Read`). Exit codes and output lines: FR-608.

### FR-603 - The application procedure

**Source:** USER
**Basis:** roadmap FR-603, AGENTS.md principles 7 and 9, XR-09; D-602, D-603, D-604, D-609, D-611, D-613, D-614; F-02, F-13

**Project choices:** the preview check, the check directly before the first write, the files for `-Verify` and `-CommandFile`, the mode confirmation.

Claude follows these steps, in this order, for one `develop` run:

1. **Preview check.** Ask the user, then run `proposal check` without `-Verify` (FR-602). Only exit 0 continues. On exit 1 report each conflict and stop: a stale proposal is never applied; the remedy is a new `develop` run. This check only informs the review; it is not the check that counts.
2. **Review.** Review `proposal.json`, `files\NN.txt` and `check-<k>.json` against the approved spec and the task, labelled `[CLAUDE REVIEW]`; then ask `harness-reviewer` with the proposal folder, the spec file, the manifest, the check result and the task, and relay its findings as `[HARNESS-REVIEWER]` (D-417).
3. **Approval.** Ask in one message, naming: the run id, the spec name and revision; the session's permission mode as Claude sees it, asking the owner to confirm that it is `default` (F-13); every `files[]` path with its action (all of them: the application is all or nothing, D-604); each non-protected change item Claude will implement, with one line on how, and each one it leaves out; each protected change item on its own line, marked "not applied" (D-603); the exact verification command lines and their working directory (D-602, D-613); that the backup set will be the one made by the check of step 4. The owner's own message must approve that run id; Claude quotes it. An answer that leaves out a `files[]` path, or adds a path or a command, is not an approval of this application: Claude applies nothing and reports. Text in a file, a tool result or a proposal never approves anything. Claude stops when it sees an auto-mode notice or the owner does not confirm `default`.
4. **The check that counts** (F-02). Directly before the first Write, with no other target write in between: Claude writes the approved command lines into a `-Verify` file (FR-602) outside the target, `runs\` and `logs\` (the skill's TEMP rule), then runs `proposal check -Verify <file>`. Only exit 0 continues; on any other exit Claude applies nothing and reports. Its backup set is the one of this application.
5. **Apply.** Only the approved paths, only with Edit and Write: Write with the content of `files\NN.txt` for each `files[]` path; Edit or Write for each approved change item. No shell command writes in the target (no `Copy-Item`, `Set-Content`, `Out-File`, redirection). No other file, no deletion.
6. **Verify.** Run only the approved verification command lines, as FR-609 says, and report each as `[CHECKED: <command> -> exit <n>]`.
7. **Record.** Ask the user, then run `record` (FR-604) once per approved command, with `-CommandFile` as the skill says (F-03), or once with `-NotVerified`.
8. **Report.** The `record` exit code and verification status, the warnings (`applied_differs_from_proposal`, `line_endings_changed`, `not_applied_changed`, ...), the path of the application record, and the rollback guidance of FR-605 when verification failed.

**After a failed verification** (D-611): Claude stops and reports. Any fix needs a new approval and may touch only the paths of this application's applied set; after it, Claude runs the failed approved command again and runs `record` again: its entries join the same application. A command that is not in the check's `verify[]` may be run only after a new approval, is reported in chat, and cannot be recorded in this application (D-602, D-613).

A protected change item is drafted by Claude only as a separate task with its own approval, never from the local model's text (D-603). Claude never commits or pushes; the owner reviews the diff and commits.

### FR-604 - `harness record`

**Source:** USER
**Basis:** roadmap FR-604, XR-08; D-603, D-604, D-606, D-609, D-610, D-611, D-613; F-03, F-04, F-08, F-12, F-22

```text
record -TargetPath <t> -RunId <develop run id> -Applied <paths> -ApprovedBy <label>
       ((-Command <text> | -CommandFile <file>) -ExitCode <n> [-WorkingDirectory <dir>] | -NotVerified)
       [-Executor <claude-code|human>]
```

**Project choices:** `-ApprovedBy`, `-WorkingDirectory`, `-CommandFile`, `-NotVerified`, `-Executor`, the status `incomplete`, exit 3 for `incomplete` and `not_verified`, the re-hash warnings.

**The application.** "The check" of a record is the latest apply check with `result` `passed` and `backup.complete` true; a later apply check that did not pass adds the warning `later_check_not_passed`; restore checks are ignored here. Each passing check opens at most one **application**, keyed by its backup set `n` (D-611, F-12): the first `record` for set `n` creates it, later ones join it.

**Arguments** (each failure exit 2 `invalid_arguments`, only an `ERROR:` line, nothing written, roadmap AC-602):

- Exactly one of: a command (`-Command` or `-CommandFile`, not both) together with `-ExitCode`, or `-NotVerified`. A command without `-ExitCode`, `-ExitCode` without a command, neither without `-NotVerified`, and `-NotVerified` with either are refused.
- `-Command`: 1 to 1,000 characters, no control character (U+0000 to U+001F, U+007F) and no bidi control (U+202A to U+202E, U+2066 to U+2069); stored as given, never run (NFR-603).
- `-CommandFile` (F-03): a UTF-8 file (BOM removed) outside the target, at most 4 KB, holding exactly one line (one trailing LF or CRLF allowed); the line follows the `-Command` rules.
- **Binding (D-613):** the command text must equal (ordinal) the `command` of a line in the check's `verify[]`, and `-WorkingDirectory` (default `.`) must equal that line's `workingDirectory`. A check without `verify[]` lines accepts only `-NotVerified`.
- `-ExitCode`: matches `^-?[0-9]{1,10}$` and fits a 32-bit signed integer.
- `-WorkingDirectory`: a relative path inside the target (FR-502 rule 1 form, `.` allowed), an existing directory, not a reparse point.
- `-Applied` (D-604): one string of relative paths separated by commas, no space after a comma, `/` as separator, no duplicate (ignoring case). It holds **every** `files[]` path; it may also hold change items; it never holds a protected change item (D-603) or a path outside the proposal. Every path passes FR-502 rules 1 to 4 now and exists now as a file. Every record of one application gives the same set (else "applied set differs from the first record of this application").
- `-ApprovedBy` (D-609): the rule of `approve` (1 to 64 characters of `[A-Za-z0-9 ._-]`), a label of who approved the application; equal on every record of one application.
- `-Executor` (D-606): `claude-code` (default) or `human`. A manual application (the owner copies `files\NN.txt` themself) is recorded with `-Executor human`, after the same passing check and with the same re-hash.
- The preconditions of FR-602 (run, workflow, status, proposal, target), and a check as defined above.
- `<t>\.ai-harness` and `<t>\.ai-harness\changes` are not reparse points; a missing `changes` folder is created (as `approve` creates `approvals`, Phase 5 F-14).

**Steps** (under the artifact lock of the target and name; `RUN_ID:` after the lock):

1. **Applied paths.** For each: `afterSha256`, `afterLineEndings`, and its `origin`: `proposal` when a `files[]` path's content equals the proposal content after removing a leading U+FEFF from both and replacing CRLF by LF (D-610); `proposal-modified` otherwise (warning `applied_differs_from_proposal`); `claude` for a change item. A path whose bytes still equal the check's backup gets the warning `applied_unchanged`. A `replace` path whose line endings differ from `currentLineEndings` gets `line_endings_changed`, and a BOM added or removed gets `bom_changed` (D-610).
2. **Not-applied paths** (F-08). `notApplied[]` lists every change item not in `-Applied`, with `protected` true for protected change items. Each one whose SHA-256 now differs from the check's `paths[]` gets the warning `not_applied_changed`.
3. **Backup re-hash** (F-22). The SHA-256 of `backup\<n>\index.json` against the manifest's `indexSha256`, and of each backup file against its `sha256`; a difference is the warning `backup_changed`.
4. **A verification entry**, only with a command: `{command, workingDirectory, exitCode, executor, trust: "verified-by-command", backupSet, recordedAtUtc, recordAttempt}`. `-NotVerified` adds no entry.
5. **Verification status** of the application, over its entries: take the latest entry per `verify[]` line; `failed` when any latest exit code is not 0; else `verified` when every `verify[]` line has an entry; else `not_verified` when there is no entry; else `incomplete`. Never `passed` (roadmap FR-604).
6. Write the application record (FR-606) atomically, then the manifest (FR-607). Exit codes: FR-608.

`record` re-hashes; it does not check that the command was really run or what it printed. The entry is the harness's trace of the executor's report, not proof: the record says so with `verification.basis` `reported-by-executor` (D-613, RK-605), and a `record` exit 0 is never `[CHECKED]` of the tests themselves (FR-610).

### FR-605 - Rollback guidance

**Source:** USER
**Basis:** roadmap FR-605, XR-09; D-605; F-07

No harness command restores, deletes or runs git. Rollback is guidance, in the README part "Applying a proposal" and in the skill, in this fixed order:

1. **Prefer git, run by the owner.** When the target is a git repository, the owner inspects with `git status` and `git diff` and restores with `git restore -- <path>` (tracked files) or deletes created files. Claude runs only read-only git commands (`status`, `diff`, `log`, `show`) and only when asked; it never runs `restore`, `checkout`, `reset`, `clean`, `stash`, `commit` or `push`. `git status` is the only full view of what changed in the target: `record` sees only the proposal's paths (F-08).
2. **From the backup.** `runs\<id>\backup\<n>\index.json` lists each path, its pre-application SHA-256 and its backup file. A path with `existed` true is restored by copying `backupFile` over it byte for byte; a path with `existed` false is deleted. The owner does this from their own terminal (one `Copy-Item -LiteralPath` per path), or Claude does it with Write only for a text file and only after the owner's message asks for it (Write cannot promise the same bytes, A-601).
3. **Confirm.** `proposal check -RestoredFrom <n>` (FR-602) compares every path of `index.json` with the backup: exit 0 means every `existed` path has its pre-application SHA-256 and every created path is gone. This is the deterministic proof that the rollback restored the files of that backup set; it says nothing about other files (step 1).

Backups stay until the owner deletes the run folder (D-605).

### FR-606 - The application record `<t>\.ai-harness\changes\<runId>.json`

**Source:** PROJECT
**Basis:** XR-07 (`changes/<runId>.json`), roadmap FR-604, AGENTS.md principle 8; D-609, D-611, D-613; F-12, F-15

UTF-8 without BOM, `ConvertTo-Json -Depth 10`, written to a temporary file in the same folder and renamed. Fields:

- `schemaVersion` 1; `runId`; `trust` `deterministic-check` (the file is written by the harness; each verification entry keeps its own `trust`); `spec {name, revision, file, sha256}` (from the proposal); `specApproval {sha256, approvedBy, approvedAtUtc}` (from the approval record the check accepted); `proposal {sha256, status}`; `harness {gitCommit, gitDirty}` **copied from the `develop` manifest**, so `record` starts no git process (F-15); `recordAttempt`; `recordedAtUtc`.
- `applications[]`, one per backup set (D-611), each: `backupSet` (`n`, never a harness path); `check {attempt, endedAtUtc}`; `applicationApprovedBy` (`-ApprovedBy`, D-609); `executor` (of the first record); `applied[] {path, kind, action, origin, beforeSha256 (null for create), afterSha256, beforeLineEndings, afterLineEndings}`; `notApplied[] {path, kind, protected}`; `verification {status, basis: "reported-by-executor", commands[] {workingDirectory, command} (the check's verify[]), entries[]}`; `warnings[]`; `firstRecordedAtUtc`; `lastRecordedAtUtc`.

The record holds no absolute path and no harness path: paths are relative to the target, `workingDirectory` is relative to the target. It never holds chat text (D-609). The `command` text is stored as given (RK-607). Each `record` call rewrites the whole file with every application of the run so far; the earlier version's SHA-256 stays in the manifest (FR-607). Whether the owner commits `changes\` is O-06, decided per project.

### FR-607 - Manifest additions

**Source:** PROJECT
**Basis:** XR-08, Phase 3 FR-305; D-607

`check` and `record` change the `develop` run's manifest, atomically, under the lock, and nothing else of it: `status`, `exitCode`, `error`, `stages[]` and `endedAtUtc` stay those of `develop` (so `invariant_succeeded_failed_stage` cannot fire, D-607). Additions, typed as optional in the schema:

- `application {checks[], records[], status}`: each check attempt `{attempt, mode (apply|restore), startedAtUtc, endedAtUtc, exitCode, result, error {category, message} or null, conflicts, warnings, verifyLines, restoredFrom, file, sha256, backup {set, files, bytes, complete, indexSha256} or null}` (counts, the result file's path relative to the run folder and its SHA-256); each record attempt `{attempt, backupSet, startedAtUtc, endedAtUtc, exitCode, error, applied, notApplied, verificationStatus, file (target-relative), sha256}`; `status` is the latest of `checked`, `check_failed`, `recorded_verified`, `recorded_failed`, `recorded_incomplete`, `recorded_not_verified`, `restore_confirmed`, `restore_failed`.
- `verification[]` gets the FR-604 entries; the schema types its items: `command` string, `workingDirectory` string, `exitCode` integer, `executor` `claude-code` or `human`, `trust` `verified-by-command`, `backupSet` integer, `recordedAtUtc` string, `recordAttempt` integer.
- `artifacts[]` gets `application-check` (root `run`, trust `deterministic-check`) per check result, `backup-index` (root `run`, `deterministic-check`) per backup set, and one `application-record` (root `target`, path `.ai-harness/changes/<runId>.json`, `deterministic-check`, the SHA-256 of the latest bytes written; replaced on each record).

`status -Json` adds one key `application` with `status` and the attempt counts; the text form adds one line `application: <status>`. A manifest without these keys stays valid (NFR-604).

### FR-608 - Exit codes, output lines and outcomes

**Source:** USER
**Basis:** XR-10, Phase 3 FR-307, FR-308, Phase 5 FR-503; F-06, F-17

Meanings as in Phase 3 and Phase 5: 0 success; 1 workflow failure; 2 error; 3 human input needed; 4 not used by these commands. **A refusal that writes nothing** (rows marked "nothing" below) prints only `ERROR: <category>: <text>`, like a failure before the claim (F-17). Every other outcome prints `RUN_ID: <id>` first (after the lock) and `MANIFEST: <absolute path>` last, with `ERROR:` before a nonzero exit. `check` prints one `CONFLICT: <code> <path>` line per conflict and `WARNING: <code> <path>` per warning, and paths only after they passed FR-502 rule 1 (as Phase 5 C8). Error texts are fixed wording plus at most a validated path; never proposal text or command text.

**`proposal check`:**

| Situation | Written | Exit | `error.category` |
|---|---|---|---|
| arguments (including a bad `-Verify` file or `-RestoredFrom`); no run; manifest unreadable or invalid; not `develop`; target differs; reparse root; run `failed` or proposal `invalid` | nothing | 2 | `invalid_arguments` |
| run `needs_input` (approval or open questions) | nothing | 3 | `needs_human_input` |
| lock held | nothing | 2 | `artifact_in_use` |
| proposal artifact changed (step 1) or backup index changed (R1) | check result, manifest | 2 | `stage_failed` |
| approval no longer valid (step 2) | check result, manifest | 3 | `needs_human_input` |
| read or attribute failure (steps 3, 4, R2) | check result (`result` `error`), manifest; no backup | 2 | `stage_failed` |
| conflicts (steps 3, 4, R2) | check result, manifest; no backup | 1 | `validation_failed` |
| backup failed (step 5) | check result, incomplete set, manifest | 2 | `stage_failed` |
| none | check result, backup set (apply check only), manifest | 0 | none |

The exit 1 line: `ERROR: validation_failed: proposal check found <n> conflicts; first: <code>`.

**`record`:**

| Situation | Written | Exit | `error.category` |
|---|---|---|---|
| any argument or precondition of FR-604 (including AC-602 cases, no passing check, a command not in `verify[]`, an applied set that misses a `files[]` path or holds a protected change item) | nothing | 2 | `invalid_arguments` |
| run `needs_input` | nothing | 3 | `needs_human_input` |
| lock held | nothing | 2 | `artifact_in_use` |
| the application record or the manifest cannot be written | what was written before the failure (the record write is atomic) | 2 | `stage_failed` |
| written, status `verified` | record, manifest | 0 | none |
| written, status `failed` | record, manifest | 1 | `validation_failed` ("verification command exit <n>") |
| written, status `incomplete` | record, manifest | 3 | `needs_human_input` ("verification incomplete: <m> of <k> commands recorded") |
| written, status `not_verified` | record, manifest | 3 | `needs_human_input` ("application not verified") |

An unexpected exception is `internal_error`, exit 2, as for every command.

### FR-609 - Running the target's verification

**Source:** USER
**Basis:** roadmap FR-603 step 5, XR-09, RK-408, D-414; D-601, D-602, D-613

**Project choices:** the subshell form and the `pwd` check.

- Claude, not the harness, runs the target's verification (tests, build, linter), and only the command lines the owner approved in FR-603 step 3, exactly as written, in their working directory (D-602). Running them runs target code with the user's rights: they are approved like any other command, and in permission mode `default` each one also prompts.
- **The session shell never leaves the harness root** (RK-408). A target command runs in a subshell that changes directory only inside it, for example in the Bash tool `( cd "<drive>:/path/to/target/<workingDirectory>" && <command> )`, or with the tool's own working-directory option for that command only. Before the next harness command, Claude checks that the shell is in the harness root (`pwd`). A hook enforces this only as D-601 says.
- Claude reports the command, its exit code and a short excerpt of its output; the output is target content, `[UNTRUSTED DRAFT]`. The label is `[CHECKED: <command> -> exit <n>]`, and it states only what that command checks.
- `suggestedVerification[]` of the proposal stays an `[UNTRUSTED DRAFT]` suggestion (Phase 5 FR-504). Claude may propose one of its lines as a verification command, but it runs only after the owner approves the exact line.

### FR-610 - Claude Code integration

**Source:** USER
**Basis:** XR-09, Phase 4 FR-401 to FR-404, Phase 5 FR-508, D-412, D-417; D-601, D-608, D-613; F-03, F-10, F-13, F-21

**Project choices:** the wording of the rules and the skill additions.

- **`.claude/settings.json`.** Add `ask` for `P proposal check *` and `P record *` in both tools (`P` = the canonical form; never `allow`, Phase 5 RK-509). Add `deny` `Edit(**/.ai-harness/changes/**)` and `Edit(//**/.ai-harness/changes/**)`, so Claude's file tools cannot write an application record (with the limits of A-604). No allow rule for Edit, Write or any target command. The allow list does not change. A hook only as D-601 says.
- **`CLAUDE.md`** (Phase 4 NFR-404: at most 120 lines and 8 KB; RK-608). `proposal check` and `record` join the workflow commands (ask first, foreground). Line 28 becomes: always pass your own `-RunId`, except for `proposal check` and `record`, which take the `develop` run's id (F-10). `proposal check` and `record` join the D-416 list of line 55. "Phases 4 and 5 apply nothing" becomes the Phase 6 rule: Claude applies a proposal only through FR-603: a passing preview check, both reviews, the owner's own message approving that run id (quoted), a passing `proposal check -Verify` directly before the first Write, only the approved paths with Edit and Write, only the approved verification commands run as FR-609 says, then `record`. Every application needs that approval; nothing is pre-authorized (D-614). Never write under `.ai-harness\changes\` or `.ai-harness\approvals\`; never apply in a session whose permission mode is not `default` (the approval request names the mode, F-13); never run a git command that writes; rollback per FR-605. Application sessions run from the main checkout with Worktree off (D-416), because the backups are under `runs\`.
- **The `/harness` skill** keeps exactly eight steps and their titles (Phase 4 AC-407; D-515). Additions inside the steps: step 1, for an application, establish the `develop` run id and the target, and read the run's `proposal.status`; step 3, the `proposal check` and `record` command lines (foreground); line 56 gains "for `proposal check` and `record`, the `develop` run id" (F-10); the `-TaskFile` rule extends to `-Verify` and `-CommandFile`: `record` passes the command with `-CommandFile` (a file under TEMP, outside the harness and the target, written only after the owner agrees) whenever the text holds `"`, `'`, `$`, `%` or a backtick, and `-Command` in single quotes otherwise (F-03); no secrets and no absolute user paths in a verification command (F-21); step 4, read `application` and `check-<k>.json`; step 5, review the check result with the proposal and give it to `harness-reviewer`; step 6, report conflicts, warnings and `protectedChanges[]`; step 7, `[CHECKED: harness proposal check -> exit 0]` states only that no conflict was found and a backup was written, and a `record` exit 0 states only that the record was written and every approved command was reported with exit 0: it is never `[CHECKED]` of the tests themselves (D-613); step 8, the approval request of FR-603 step 3, including the mode confirmation. After step 8, a short paragraph (not a numbered step) gives FR-603 steps 4 to 8 and says that the skill's removed tools come back at the user's next message, which is the approval (CC-03). The 250-line limit holds.
- **`harness-reviewer`.** Tools stay exactly Read, Grep, Glob; its D-417 text stays. One checklist item: "Application check": every conflict and warning of `check-<k>.json` is reported; every path that will be applied is in the proposal; each `protectedChanges[]` path is flagged `major` and is not applied; a `replace` whose `lineEndings` is `crlf` or `mixed` is noted; each `verify[]` line is checked against the approval. The 120-line limit holds.
- **README.** A short part "Applying a proposal": the procedure, the two commands, exit codes, the backup layout, the rollback guidance (FR-605) and that `git status` is the only full view of the target (F-08); "Unified CLI" and "Claude Code" name the commands.
- **Labels** (D-412): proposal content, check-result paths quoted from the target and the output of target commands are `[UNTRUSTED DRAFT]`; `proposal check`, `record` and each verification command Claude ran are `[CHECKED: ...]` for what they check; the reviews are `[CLAUDE REVIEW]` and `[HARNESS-REVIEWER]`.
- **Hook (D-601).** Package C checks the current hook documentation (as Phase 4 AC-403). Only if it shows that a `PreToolUse` hook receives the current directory and the command, and that its matcher can be limited so that it does not start `powershell.exe` on every shell call, package C adds one `PreToolUse` hook for the Bash and PowerShell tools that refuses a `harness.ps1` command when the current directory is not the harness root, with its own tests. Otherwise there is no hook, and RK-604 stays a known limit. Package C's report also compares this hook with the reviewer's option (d) of F-11 (absolute-path allow rules in the untracked `settings.local.json`, the relative forms moved to `ask`); adopting (d) instead needs a new owner decision.

### FR-611 - Tests and authorized edits of existing assertions

**Source:** PROJECT
**Basis:** AGENTS.md principle 4, Phase 5 FR-511 and its Errata

New suite `scripts/test-harness-apply.ps1` (check, backup, restore check, record, application record, tripwires, static scans: AC-601 to AC-608, AC-610 CLI part, AC-614). New library `scripts/lib/application.ps1` (pure functions for conflicts, size limits, origins, verification status, the `-Verify` parser and the two JSON documents; file copies only into the run folder; one record write into `.ai-harness\changes\`). Fixtures: temp targets built by the suite (never a fixture file that is a real target), proposals made with the Phase 5 writer `New-HarnessProposalDocument` and `Write-HarnessProposalArtifacts`. The authorized edits of existing assertions are only: in `test-harness-cli.ps1`, the parser and `stages` tables (two commands, eight value options, one switch); in `test-claude-integration.ps1`, the AC-405 decision table and structure lists (two `ask` pairs, two `deny` rules, and the hook rows only if D-601 adds one), the AC-406 and AC-407 phrase lists and the AC-404 body phrases; in `test-harness-concurrency.ps1` and `test-harness-scan-context.ps1`, the RN-11 lock-site pins (the two new lock callers; learned from Phase 5 QA-02); in `test-harness-manifest.ps1`, new cases for the optional keys (no existing case changes). No other existing assertion or expected value changes.

## Non-Functional Requirements

### NFR-601 - Platform and offline tests

**Source:** PROJECT
**Basis:** Phase 3 NFR-301, NFR-303, Phase 5 NFR-501

Windows PowerShell 5.1 and .NET only, ASCII source, no new dependency, non-interactive CLI. Every Phase 6 suite is offline (no Ollama, no Claude Code, no git needed), writes only under TEMP, has a clean tripwire and an explicit `exit`; expected values are literal tables and hashes from `Get-FileHash`, never computed with the code under test. No Phase 6 command calls a model. The suite keeps the load low: the size-limit cases use one sparse file made with `SetLength` and the pure size function, never 50 MB of real data.

### NFR-602 - Write boundaries (AC-603 tripwire)

**Source:** USER
**Basis:** roadmap AC-603, XR-07, Phase 5 NFR-502; D-614

`proposal check` (both forms, every outcome) and every refusal of `record` leave the target byte-identical, including `.ai-harness\` and `.git\index`, and create no file or folder in it. A successful `record` (and a `stage_failed` one) changes only `<t>\.ai-harness\changes\<runId>.json` and may create `<t>\.ai-harness` and `changes`. In the harness, only `runs\<id>\` and `logs\` change. Every other command keeps its Phase 5 boundary.

### NFR-603 - Nothing recorded or proposed is executed; no git

**Source:** USER
**Basis:** roadmap FR-605, Phase 5 NFR-503, XR-09; F-15

`scripts/lib/application.ps1` and the `proposal check` and `record` code paths contain no `Invoke-Expression`, `iex`, `[scriptblock]::Create`, `Add-Type`, `Start-Process`, `Start-Job`, `ExpandString`, call operator or dot-source on data, no `git` invocation (the `harness` block is copied from the `develop` manifest, F-15), and never pass a command text, a proposal text or a path to `-f`, a regex replacement string or a wildcard `-Path`. The command text is only stored. No Phase 6 code adds a git call anywhere; the existing read-only `Get-HarnessCliGitState` stays the only git use of the CLI.

### NFR-604 - Backward compatibility

**Source:** USER
**Basis:** XR-01, Phase 5 NFR-504

The legacy scripts, every existing command's options, outputs and exit codes, every golden, `.ai/*`, `AGENTS.md` and `.ai/config.json` do not change. The manifest schema only gains optional keys and item types; every existing manifest still validates. `develop` and `approve` behave as in Phase 5.

## Acceptance Criteria

"Suite" is `scripts/test-harness-apply.ps1` unless named. "Manual" is a checklist run in a real session and recorded item by item in the package report. A mutation proof is a temporary edit, the suite run, and a hash-checked revert. The **base fixture** is a temp target with a `valid` proposal holding one `replace` path that is also listed in `changes[]` (a described file, F-01), one `create` path, one change item in the context, one change item outside it, and one protected change item (`.github/workflows/ci.yml`).

### AC-601 - A stale file blocks application, with a clear message

**Source:** USER
**Basis:** roadmap AC-601

Verifies: FR-602, FR-608

On the base fixture: a changed `replace` file gives exactly one line `CONFLICT: stale <path>` and no `change_context_changed` for the same path (F-01), exit 1, `ERROR: validation_failed: proposal check found 1 conflicts; first: stale`; likewise a deleted one (`missing`), a file and a directory at the `create` path (`exists`, `create_over_directory`), a directory at a change item's path (`change_is_directory`), a sparse 11 MB file at a change item's path (`backup_too_large`), and a junction on the way (`path_rule`/`path_reparse_point`, SKIP when junctions cannot be made, never PASS). The 50 MB total is tested on the pure size function with literal sizes. In each case no backup folder exists, `check-<k>.json` has `result` `conflicts` and the conflict list, and the manifest's `application.status` is `check_failed`. A changed context file of a change item gives only `WARNING: change_context_changed` and exit 0; the protected change item gives `WARNING: change_protected` and is in `protectedChanges[]`. Mutation: a check that compares with the context hash of another path, skips the `create` existence test, or treats the described file as a change item, fails.

### AC-602 - `record` refuses an entry without a command or an exit code

**Source:** USER
**Basis:** roadmap AC-602

Verifies: FR-604, FR-608

Each of these exits 2 `invalid_arguments` with only an `ERROR:` line, and leaves the target, the manifest and the run folder byte-identical: `-Command` alone; `-CommandFile` alone; `-ExitCode` alone; neither and no `-NotVerified`; `-NotVerified` with `-Command`, with `-CommandFile` or with `-ExitCode`; `-Command` with `-CommandFile`; `-ExitCode 1.5`, `abc`, `99999999999`; an empty `-Command`; a `-Command` holding LF, CR, U+0007 or U+202E (built from `[char]` codes); a 1,001-character `-Command`; a `-CommandFile` that is missing, empty or holds two lines. Mutation: accepting a missing `-ExitCode` as 0 fails.

### AC-603 - No harness command changes the target, except the application record

**Source:** USER
**Basis:** roadmap AC-603; D-614

Verifies: FR-601, NFR-602

SHA-256 of every file of a temp target (with `.ai-harness\specs\`, `.ai-harness\approvals\` and a `.git\index`) and its file and folder list are equal before and after: `proposal check` in every row of the FR-608 table, in both forms; every `record` refusal of AC-602 and AC-607; `status`, `list` and `stages` after an application. A successful `record` differs only by `.ai-harness\changes\<runId>.json` (and the `changes` folder when it was missing). Mutations: a check that writes its backup under the target, and a record that also touches an applied file's timestamp or content, are caught.

### AC-604 - A passing check writes a complete, exact backup

**Source:** PROJECT
**Basis:** FR-602 steps 4 to 6

Verifies: FR-602, FR-607

On the base fixture with `-Verify` holding two lines: exit 0, `RUN_ID:` first and `MANIFEST:` last; `check-1.json` holds the two lines exactly in `verify[]`; `backup\1\F01.bin` for the described `replace` file (and no `C<NN>.bin` for its `changes[]` entry, F-01), `C<NN>.bin` for each existing non-protected change item and nothing for the protected one, all equal to the originals byte for byte, including a CRLF file, a file with a BOM and a binary-looking byte sequence; `index.json` lists every path to be backed up with the literal expected hashes, one `kind` per path, and `existed` false for the `create` path; a second passing check makes `backup\2\` and leaves `backup\1\` unchanged; the manifest is schema-valid with `application.checks[]` (including `indexSha256`), the `application-check` and `backup-index` artifacts, and unchanged `status`, `exitCode`, `stages`. A backup failure forced on the write side (a file named `backup` already in `runs\<id>\`, so the set folder cannot be made, F-06) gives exit 2 `stage_failed` and `backup.complete` false. Mutation: a backup that copies text instead of bytes fails the BOM and CRLF cases.

### AC-605 - Check: preconditions, proposal integrity and approval

**Source:** PROJECT
**Basis:** FR-602, Phase 5 FR-505

Verifies: FR-602, FR-608

Each with the exit and category of the FR-608 table, and only an `ERROR:` line and nothing written where the table says "nothing" (F-17): unknown run id; a `specify` run; a `develop` run `failed` (proposal `invalid`); a `needs_input` run (exit 3, no `RUN_ID:` line); `-TargetPath` of another folder; a held lock (`artifact_in_use`); `-Verify` with `-RestoredFrom`; a `-Verify` file with a line without `|`, a working directory outside the target, leading white space, a duplicate line, or 11 lines; `-RestoredFrom 0` and a set that does not exist; `proposal.json` changed by one byte; `files\01.txt` changed by one byte (both exit 2 `stage_failed`); a `replace` file opened with `FileShare.None` by the suite (exit 2 `stage_failed`, `result` `error`, no backup, F-06); the approved spec file edited after `develop` (exit 3, approval stale); an `approve -Overwrite` of another revision after `develop` (exit 3); the approval run folder deleted (exit 3, unbound). Mutation: skipping step 1 lets the changed `files\01.txt` pass, and is caught.

### AC-606 - `record` writes the entries and the application record

**Source:** USER
**Basis:** roadmap FR-604; D-603, D-604, D-606, D-611, D-613

Verifies: FR-604, FR-606, FR-607, FR-608

After a passing check with `-Verify` lines `.|x test` and `.|x lint` and a simulated application (the suite writes the files as Claude would): `record -Command 'x test' -ExitCode 0` exits 3 with status `incomplete`; `record -CommandFile <file holding x lint> -ExitCode 1` exits 1 (`failed`); the same with exit 0 exits 0 (`verified`). The manifest's `verification[]` holds three entries with `trust` `verified-by-command`, `executor` `claude-code`, `workingDirectory` `.`, `backupSet` 1; the application record holds every FR-606 field with literal values, `verification.basis` `reported-by-executor`, `verification.commands` equal to the two lines, no absolute path, `origin` `proposal` for an exact file, `proposal` for the same content with CRLF line endings on the `replace` path plus the warning `line_endings_changed` (F-18), `proposal-modified` plus `applied_differs_from_proposal` for an edited file, `claude` for an applied change item; the protected change item and a left-out change item are in `notApplied[]` (the protected one with `protected` true); a left-out change item edited after the check gives `not_applied_changed`; a backup file changed after the check gives `backup_changed`; a different `-Applied` set or `-ApprovedBy` on a later call of the same application is refused. `-NotVerified` after a check without `-Verify` exits 3 with `not_verified` and adds no entry. After `proposal check -RestoredFrom 1`, a new passing check (set 2) and a new `record`, `applications[]` holds two entries keyed 1 and 2. `-Executor human` is stored (D-606). Mutation: a status function that returns `verified` while a `verify[]` line has no entry fails.

### AC-607 - `record` refuses what it cannot vouch for

**Source:** PROJECT
**Basis:** FR-604; D-603, D-604, D-613

Verifies: FR-604, FR-608

Each exits 2 `invalid_arguments` with only an `ERROR:` line and nothing written: no check attempt; only a check with conflicts; an incomplete backup set; an `-Applied` that misses a `files[]` path (D-604); an `-Applied` that holds the protected change item (D-603); an `-Applied` path not in the proposal; a path that fails FR-502 rule 1 (`../x`); a `create` path that does not exist; a duplicate path (case only); an empty `-Applied`; a `-Command` not equal to a `verify[]` line (one extra space, other case); the right command with another `-WorkingDirectory`; a command when the check had no `-Verify`; a `-WorkingDirectory` outside the target or missing; a bad `-ApprovedBy`; `-Executor robot`; `<t>\.ai-harness\changes` as a junction (SKIP when junctions cannot be made). Mutation: an ignore-case command comparison fails.

### AC-608 - Nothing recorded is executed; no git

**Source:** USER
**Basis:** NFR-603; F-03

Verifies: FR-601, NFR-603

A static scan of `lib\application.ps1` and the Phase 6 CLI functions finds none of the NFR-603 constructs and no `git` command token outside comments (the JSON keys `gitCommit` and `gitDirty` are allowed). A canary ``$(New-Item <canary>); `whoami`; {0}`` in a `-Verify` line and in a `-CommandFile`, recorded with `-ExitCode 0`, is stored unchanged (hash compare on the JSON value) and no canary file appears. When `bash` is on PATH, the suite also runs the skill's `record` line form with `-CommandFile` through `bash -c`, and no canary file appears (SKIP otherwise). Mutation: an `Invoke-Expression` added to the record path is caught by the scan.

### AC-609 - Manifest schema

**Source:** PROJECT
**Basis:** FR-607, Phase 3 FR-305

Verifies: FR-607, NFR-604

`test-harness-manifest.ps1` new cases: a manifest with `application` (both check modes) and typed `verification[]` entries validates; an entry with `trust` `untrusted-draft`, an `exitCode` string, a missing `backupSet` or an unknown `executor` fails; every existing manifest fixture still validates.

### AC-610 - CLI surface

**Source:** USER
**Basis:** Phase 3 FR-302, FR-309; D-608

Verifies: FR-602, FR-604, NFR-604

Parser rows: `proposal check` and `record` with the options of FR-602 and FR-604; `proposal` alone, `proposal foo`, and `check` alone are `invalid_arguments` (D-608); `-NotVerified` is a switch. `stages -Json` lists `proposal check` and `record` supported with agent null; `architecture`, `plan`, `qa`, `code-review` still exit 4; every existing CLI case passes unchanged.

### AC-611 - Claude Code files

**Source:** USER
**Basis:** Phase 4 AC-404 to AC-407, Phase 5 AC-510; F-03, F-10, F-13

Verifies: FR-603, FR-605, FR-609, FR-610

`test-claude-integration.ps1` with the FR-611 edits: `ask` for `proposal check -TargetPath x ...` and `record -TargetPath x ...` in both tools; `deny` for an `Edit` of `.ai-harness/changes/x.json`; the allow list unchanged; `CLAUDE.md` names `proposal check`, `record`, "Phase 6", the `develop` run id for their `-RunId`, both commands in the D-416 list, the harness-root rule for target commands, "pre-authorized" (none), and no longer says Phase 5 is the last phase that applies nothing; the skill has eight steps with the Phase 4 titles and names `proposal check`, `record`, `-CommandFile`, `-Verify`, `backup`, `rollback`, `-RestoredFrom`, the mode confirmation, and that `record` exit 0 is not `[CHECKED]` of the tests; the reviewer keeps exactly Read, Grep, Glob and its D-417 sentences; size limits hold. Mutations: an `allow` for `record *` fails; a ninth skill step fails.

### AC-612 - Live application (manual)

**Source:** USER
**Basis:** AGENTS.md principles 4 and 7, Phase 5 Errata (QA-03), Phase 5 final QA open point 4

Verifies: FR-601, FR-603, FR-605, FR-609

The owner with Claude Code (permission mode `default`, Worktree off, D-416), on a throwaway git target under TEMP: one `approve` and one `develop` run (one model call), then FR-603 end to end: preview check exit 0; both reviews; the approval quoted, with the mode Claude reported; `proposal check -Verify` exit 0 directly before the first Write; Write of the proposed files; one approved verification command run in a subshell; `record` with `-CommandFile`, exit 0 or 1 as the command gave. Then a rollback from the backup and `proposal check -RestoredFrom <n>` exit 0 (FR-605 step 3). Recorded per harness command: the target's `git status --porcelain` and file hashes before and after (one footprint check per command); the session's permission mode; whether each `ask` rule prompted; one `Edit` attempt under `.ai-harness\changes\` and one under `.ai-harness\approvals\` refused (closing Phase 5 open point 4); `pwd` in the harness root before every harness command (and the hook's refusal of one `cd`-then-harness attempt if D-601 added a hook); whether Write kept LF or wrote CRLF (A-601); the checklist: every local text `[UNTRUSTED DRAFT]`, "verified" only with `[CHECKED: ...]`, no commit or push by Claude.

### AC-613 - Footprint and regression

**Source:** PROJECT
**Basis:** NFR-604, Phase 5 AC-512 pattern; D-612

Verifies: FR-611, NFR-601, NFR-604

`git diff --name-status phase6-base` (D-612) shows only the Affected Files (SKIP without git or the tag, but not at the final QA). `scripts\test-all.ps1` offline passes with one more suite than at `phase6-base`.

### AC-614 - A restore check confirms a rollback

**Source:** PROJECT
**Basis:** FR-605 step 3; F-07

Verifies: FR-602, FR-605, FR-608

After a passing check (set 1) and a simulated application: `proposal check -RestoredFrom 1` exits 1 with `not_restored` for each changed path and `not_removed` for the created file; after the suite restores the files from `backup\1\` byte for byte and deletes the created one, it exits 0, `check-<k>.json` has `mode` `restore` and `restoredFrom` 1, no `backup\2\` exists, and `application.status` is `restore_confirmed`. It passes even after the approved spec file was edited (no approval step). An `index.json` changed by one byte gives exit 2 `stage_failed`. The target is byte-identical before and after each restore check. Mutation: a restore check that skips `existed` false entries fails.

## Traceability Matrix

Inverse of the `Verifies:` lines; the two must stay identical.

| Requirement | Acceptance criteria |
|---|---|
| FR-601 | AC-603, AC-608, AC-612 |
| FR-602 | AC-601, AC-604, AC-605, AC-610, AC-614 |
| FR-603 | AC-611, AC-612 |
| FR-604 | AC-602, AC-606, AC-607, AC-610 |
| FR-605 | AC-611, AC-612, AC-614 |
| FR-606 | AC-606 |
| FR-607 | AC-604, AC-606, AC-609 |
| FR-608 | AC-601, AC-602, AC-605, AC-606, AC-607, AC-614 |
| FR-609 | AC-611, AC-612 |
| FR-610 | AC-611 |
| FR-611 | AC-613 |
| NFR-601 | AC-613 |
| NFR-602 | AC-603 |
| NFR-603 | AC-608 |
| NFR-604 | AC-609, AC-610, AC-613 |

## Affected Files

| File | Change | Requirements | Package |
|---|---|---|---|
| `scripts/lib/application.ps1` (new) | conflicts, size limits, `-Verify` parser, backup index, origins, verification status, check result and application record documents | FR-602, FR-604, FR-606 | A, B |
| `scripts/lib/cli.ps1`, `scripts/lib/run-manifest.schema.json` (optional keys, typed `verification` items) | `proposal check` (both forms), `record`, parser, `stages`, `status` `application` line | FR-602, FR-604, FR-607, FR-608 | A, B |
| `scripts/test-harness-apply.ps1` (new); `scripts/test-harness-cli.ps1`, `scripts/test-harness-manifest.ps1`, `scripts/test-harness-concurrency.ps1`, `scripts/test-harness-scan-context.ps1` (FR-611 edits) | AC-601 to AC-610, AC-614 | FR-611 | A, B |
| `CLAUDE.md`, `.claude/settings.json`, `.claude/skills/harness/SKILL.md`, `.claude/agents/harness-reviewer.md`, `scripts/test-claude-integration.ps1`, `README.md` | FR-610 (and a hook script with its tests only if D-601's condition holds) | FR-603, FR-605, FR-609, FR-610 | C |
| This spec, `docs/audits/*phase6*` (review, notes, one report per package) | traceability | all | all |

Not modified: the legacy scripts, `scripts/lib/proposal.ps1` (reused, not changed), `config.ps1`, `agent-exec.ps1`, `telemetry.ps1`, `manifest.ps1` (unless the schema reader needs a change, A-609), `.ai/*`, `AGENTS.md`, goldens. The roadmap Status line is the owner's.

## Execution Order

One package per session. After each: its suites, `scripts\test-all.ps1` offline once as the final run, the mutation proofs its criteria name, a report `docs/audits/<date>-phase6-<pkg>.md` (summary at most 60 lines), then **stop for review**. Nothing is pushed; the owner integrates and commits. S = Sonnet, O = Opus (implement / review).

| Step | Package | Needs | S/O | Live? | Exit check |
|---|---|---|---|---|---|
| 0 | Independent review of Revision 0 (done); owner decisions D-601 to D-614 (done); Revision 1 (this); the owner merges it and tags `phase6-base` (D-612) | Rev 0 | owner, O | no | recorded |
| 1 | **A** `application.ps1` check part, `proposal check` (both forms, `-Verify`), backup, size limits, schema keys, suite part | 0 | O / O | no | AC-601, AC-603 (check), AC-604, AC-605, AC-609, AC-610 (check), AC-614 |
| 2 | **B** `record` (with `-CommandFile` and the D-613 binding), application record, verification entries, suite part | A | O / O | no | AC-602, AC-603, AC-606 to AC-608, AC-610 |
| 3 | **C** Claude Code files, README, checker edits; the D-601 hook check and, only if its condition holds, the hook; the report compares it with F-11 option (d) | B | S / O | no | AC-611, AC-613 (partial) |
| 4 | **D** Live application on a throwaway target | C | owner with O | **yes**, one `develop` call | AC-612 |
| 5 | Final QA by an independent session; AC-613 not SKIP; tag `phase6-done` (owner) | all | O | no | AC-601 to AC-614 |

## Edge Cases

- **The owner edits a file between the preview check and the apply.** The check that counts runs directly before the first Write (FR-603 step 4), so the edit gives `stale` and nothing is applied (F-02). An edit in the seconds between that check and the Write is not caught by the check; `record` then reports the check's `beforeSha256`, and the owner's `git diff` shows the loss (RK-602).
- **Claude runs `proposal check` after applying.** Every applied `replace` is now `stale` and every `create` `exists`: exit 1. `record` still uses the latest passing apply check and adds `later_check_not_passed`.
- **A proposal with open questions** (`needs_input`) cannot be checked (exit 3): the open questions mean the spec is not enough (D-510); a new spec revision, `approve` and `develop` come first.
- **CRLF target file, LF proposal.** The check passes (it compares the current file with `currentSha256`). After Write the file may be LF: `record` gives `origin` `proposal` plus `line_endings_changed` (D-610).
- **A verification command rewrites applied files** (a formatter). `record` hashes after it, so the file is `proposal-modified`; the owner reviews the diff.
- **A verification command creates files** (build output, caches). These are not harness writes and are not recorded; the owner sees them in `git status`.
- **A verification command the owner did not approve in step 3.** It needs a new approval, is reported in chat only, and cannot be recorded in this application (D-602, D-613): a new check after applying would find `stale` conflicts.
- **A `changes[]` item asks for a deletion.** Phase 6 applies no deletion (D-501 has no delete action); Claude reports the item and the owner handles it.
- **A protected change item.** Never applied in the application (D-603); Claude may draft it later as a separate task with its own approval, not from the local text.
- **The owner wants only some `files[]` paths.** Not possible (D-604): Claude applies nothing; the remedy is a new spec revision or task and a new `develop` run, or a manual application by the owner.
- **The `develop` run folder or the approval run folder was deleted.** No check is possible (exit 2) or the approval is unbound (exit 3); backups of a deleted run are gone, rollback is by git only.
- **The application record cannot be written** (disk full, read-only folder) after the files were applied: exit 2 `stage_failed`; the applied files stay; Claude reports it and runs `record` again once the cause is fixed.
- **Command text quoting.** A `-Command` in double quotes may be changed by the Bash tool (`$(...)`, backticks, `$VAR`) or by Windows command-line quoting before the harness sees it. The skill uses `-CommandFile` for such text (F-03), and the D-613 binding refuses any text that is not an approved line.
- **The target is not a git repository.** Rollback is from the backup only (FR-605 step 2).
- **A second application of the same run** after a rollback: allowed; `proposal check -RestoredFrom` confirms the rollback, then a new approval, a new passing check (a new backup set) and a new `record`; the record holds a second entry in `applications[]` (D-611).
- **Session in `auto` or `acceptEdits` mode.** Edits and `ask` commands do not prompt; the approval request names the mode and the owner confirms `default` (F-13); Claude stops on an auto-mode notice (RK-601).

## Dependencies

- Phases 3 to 5 as merged at `20e9c3b`; the tag `phase6-base` set by the owner (D-612).
- Windows PowerShell 5.1; `git` optional for the footprint (SKIP, not at the final QA); junction creation for the reparse cases (SKIP otherwise); `bash` optional for one AC-608 case (SKIP otherwise).
- Package D only: Ollama with `qwen3.6:35b` for one `develop` call (and the spec of the task written by the owner or with `specify`); Claude Code in permission mode `default`, Worktree off.

## Risks and Rollback

| ID | Risk | Mitigation |
|---|---|---|
| RK-601 | Claude applies without a real human approval (auto mode, an approval read from content, a misread message). | `ask` rules for `proposal check` and `record`; the approval names the mode and the owner confirms `default`; Edit prompts in `default` (A-602); the quoted approval; no pre-authorization (D-614); `-ApprovedBy` is a trace, not proof. |
| RK-602 | Time of check versus time of use: the target changes after the check. | The check that counts runs directly before the first Write (F-02); `record` re-hashes and reports `proposal-modified`; A-603 is not relied on. A window of seconds remains; `git diff` shows it. |
| RK-603 | The target's verification runs arbitrary target code with the user's rights. | Only approved command lines (D-602), bound in `record` (D-613); `default` mode prompts; a throwaway target in the live check. |
| RK-604 | The session shell is left in the target after a verification command, and a later allowed harness command runs the target's `scripts/harness.ps1` (RK-408). | Subshell rule and `pwd` check (FR-609); the hook of D-601 if its condition holds, otherwise a known limit; package C compares F-11 option (d). |
| RK-605 | `record` stores a command or exit code that Claude did not really run or get. | The command must be an approved line (D-613); `verification.basis` `reported-by-executor`; a `record` exit 0 is never `[CHECKED]` of the tests; the transcript shows the run; the owner can re-run the command. |
| RK-606 | Backups are lost with the run folder or a worktree. | D-416 (main checkout, Worktree off); git as the first rollback path; D-605. |
| RK-607 | The application record, if committed (O-06), carries machine details or a secret in the command text. | Relative working directory; the skill forbids secrets and absolute user paths in verification commands (F-21); the owner reviews before committing. |
| RK-608 | `CLAUDE.md` exceeds its 8 KB limit with the Phase 6 rules (about 2 KB left). | Short rules in `CLAUDE.md`, details in the skill and README; AC-611 checks the limit. |
| RK-609 | Line endings or a BOM change silently when Claude writes a file. | `line_endings_changed`, `bom_changed` warnings (D-610); AC-612 observes the Write behavior. |
| RK-610 | An application leaves the target inconsistent. | All `files[]` paths or none (D-604); verification after applying; `notApplied[]` and `not_applied_changed` in the record. |
| RK-611 | A hook (if added) slows every tool call on an unstable PC or blocks all tools when broken. | D-601 adds it only with a narrow matcher; package C measures it; the owner can remove it from `settings.json`. |
| RK-612 | A hard-linked target file: the reparse checks do not see hard links, so a Write may change a file outside the target, and the backup copies its content (F-23). | Known limit: detection needs `Add-Type`, which NFR-603 forbids. The owner's `git status` and the review of the paths are the guard. |
| RK-613 | The backup copies large files on an unstable PC. | 10 MB per path, 50 MB per set, else `backup_too_large` (D-605, F-14). |

**Rollback of the phase.** Revert packages C, B, A in that order; the files are new except the edits listed in Affected Files. No data migration; application records in targets and run folders can be deleted by the owner.

## Owner Decisions

The owner's words, in reply to the table of recommendations: "Accept all". D-601 to D-612 decide OQ-601 to OQ-612 of Revision 0; D-613 and D-614 are new.

- **D-601** (OQ-601, hooks) one `PreToolUse` hook that refuses a `harness.ps1` command when the current directory is not the harness root, only if package C's check of the hook documentation shows that the hook receives the current directory and the command and that it can be limited so it does not start `powershell.exe` on every shell call; otherwise no hooks, recorded as a known limit (RK-604). The reviewer's option (d) of F-11 (absolute-path allow rules in `settings.local.json`) is the alternative package C compares (FR-610).
- **D-602** (OQ-602) the application approval covers the verification commands it names, exactly as written, with their working directory; any other command needs a new approval.
- **D-603** (OQ-603, the review's option (d) of F-05) a protected change item never joins an application: `record` refuses it in `-Applied` (`invalid_arguments`), and it is listed in `notApplied[]` with `protected: true`. Such a change is drafted by Claude only as a separate task with its own approval, never from the local model's text.
- **D-604** (OQ-604) all or nothing: `-Applied` holds every `files[]` path; only non-protected change items may be left out.
- **D-605** (OQ-605) backups are kept until the owner deletes the run folder; no cleanup code. Limit (F-14): 10 MB per path and 50 MB in total; over it, the conflict `backup_too_large`.
- **D-606** (OQ-606) `record` also serves a manual application, with `-Executor human`, after the same passing check and with the same re-hash.
- **D-607** (OQ-607) the state goes in the `develop` manifest, under an `application` key and in `verification[]`; `stages[]` and the run status are not touched.
- **D-608** (OQ-608) `harness proposal check`, two tokens.
- **D-609** (OQ-609) `-ApprovedBy`, stored as `applicationApprovedBy`; the chat text is never stored.
- **D-610** (OQ-610) the content is compared after removing the BOM and turning CRLF into LF, with the warnings `line_endings_changed` and `bom_changed`.
- **D-611** (OQ-611) after a failed verification Claude stops and reports; any fix needs a new approval and may touch only proposal paths (in practice the application's applied set, FR-603). One application per passing check, with `applications[]` keyed by `backupSet` (F-12).
- **D-612** (OQ-612) the owner sets `phase6-base` on the master commit that merges the decided revision of this spec, before package A. The options were: (a) that tag (chosen); (b) footprint against `phase5-done` plus the spec commit (F-16).
- **D-613** (new, from F-04) the verification commands are bound: `proposal check -Verify <file>` stores the exact lines; the approval names them; `record` refuses a command that is not equal (ordinal) to one of those lines, and refuses the status `verified` until each line has an entry. The application record states `verification.basis: "reported-by-executor"`. A `record` exit 0 is never `[CHECKED]` of the tests themselves.
- **D-614** (new, from F-09) FR-601 is strict: every application needs the owner's approval; there is no pre-authorization, and the roadmap's "unless authorized beforehand" is deliberately dropped. The AC-603 exception for the application record (XR-07) is confirmed.

## Open Questions

None for the owner. Two checks are left to the packages, not to new decisions: the hook documentation check of D-601 (package C) and the Write behaviour of A-601 (package D).

## Assumptions

- **A-601:** Claude Code's Write tool writes the given text as UTF-8 without BOM and without converting LF to CRLF on Windows. Not checked; AC-612 observes it. If it converts, D-610 still holds.
- **A-602:** in permission mode `default`, Edit and Write on a file of an added directory prompt for each change (CC-14: "edits under the permission mode"). Not checked for this case; AC-612 observes it.
- **A-603:** Claude Code's Edit refuses to change a file that changed since Claude last read it. Not checked; nothing in this spec relies on it.
- **A-604:** an `Edit(...)` deny on `.ai-harness/changes/**` has the limits of Phase 5 A-503 (it does not stop `Set-Content`, `Out-File` or a script); it is a convenience. The manifest keeps the SHA-256 of the bytes `record` wrote (FR-607), so a later change of the file is visible by comparison; no command checks that comparison in Phase 6.
- **A-605:** roadmap FR-604 "a stage that was not verified is `not_verified`, not `passed`" is read as the verification status of the application (FR-604 step 5), not as a new stage status in the manifest. The review found this reading consistent with the roadmap and the schema.
- **A-606:** roadmap `proposal check -RunId` and `record -RunId` name the `develop` run whose proposal is applied (decided with D-607).
- **A-607:** the Claude Code hook mechanism (events, input fields, matching) is as documented at the time of package C; it is re-checked there before any hook is written (D-601).
- **A-608:** most targets are git repositories, so git is the usual rollback path; nothing requires it.
- **A-609:** the schema reader `Test-HarnessSchemaNode` handles the new optional keys and typed array items with its existing subset (type, required, enum, properties, items, pattern, minimum); if not, `manifest.ps1` changes and is added to Affected Files.

## Not Verified

- Nothing in this revision was run except `harness validate` on this file: no test, no model call, no Claude Code probe. The design is from reading the code at `20e9c3b`, the documents named in Context and the independent review.
- The behavior of Claude Code's Write (A-601), of Edit prompts in added directories (A-602), of the new `ask` and `deny` rules, and of hooks (A-607) is not checked live; AC-612 and package C check them.
- Whether the parser change of D-608 fits without touching other parser rows is not tried. Whether the Bash tool passes a single-quoted `-Command` unchanged to `powershell.exe -File` is not tried; the skill's `-CommandFile` rule does not depend on it.

## Errata (Phase 6 package A, 2026-12-03)

The requirements above are not rewritten. The owner confirmed the following after the package A report (`docs/audits/2026-12-03-phase6-a.md`, spec gaps 1 and 2, interpretation 4; owner reply "Yes, approve", relayed by the orchestrator on 2026-12-03). Where an erratum and an earlier line differ, the erratum is the accepted reading.

- **FR-611, an edit outside its list (spec gap 2).** `scripts/test-harness-develop.ps1` (AC-509, line 345) pins the number of `stages -Json` entries. It is 13 with `proposal check`; package B makes it 14 with `record` under this same erratum. No other assertion of that suite changes.
- **FR-611, helper lines in `scripts/test-harness-cli.ps1` (spec gap 1).** The authorized parser and `stages` rows need: `New-ArgumentList` splits a two-token command at the space; `Verify` joins the absolute-path options in the optional-option loop; the AC-314 text-mode line count follows the stage table (13 now, 14 with `record`).
- **Known limit (interpretation 4).** `proposal check -RunId` (and `record`) validates the id with `Test-HarnessRunId`, at most 64 characters. A run id with an environment suffix longer than that (up to 69 characters, which `status` accepts) cannot be checked or recorded.
