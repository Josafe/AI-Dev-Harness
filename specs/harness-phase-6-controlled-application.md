# Specification

**Title:** Harness modernization, Phase 6: controlled application through Claude Code (`harness proposal check`, backups, the application procedure, `harness record`, the application record, rollback guidance)
**Status:** Revision 0 (2026-12-03), draft for an independent review. No owner decision yet: OQ-601 to OQ-612 are open, each with options and a recommendation. Requirements marked "(OQ-6nn)" are written as that open question recommends and change if the owner decides otherwise. Next: an independent review in a separate session, then the owner's decisions D-6nn, then Revision 1 or 2, then the tag `phase6-base` (OQ-612), then the packages.
**Applies to:** AI-Dev-Harness master `20e9c3b` (tag `phase5-done` at `9776833` is an ancestor; the Phase 5 follow-ups are merged).
**IDs:** `FR-6nn`, `NFR-6nn`, `AC-6nn`, `D-6nn` (owner decisions; D-6nn will decide OQ-6nn of the same number), `OQ-6nn`, `RK-6nn`, `A-6nn`. FR-601 to FR-605 and AC-601 to AC-603 keep the numbers of roadmap Phase 6. XR-nn, O-nn and "roadmap FR-6nn" are `docs/roadmap/modernization-roadmap.md`; "Phase 3 FR-3nn" is `specs/harness-phase-3-unified-cli.md`; "Phase 4 FR-4nn", "CC-nn", "RK-4nn" and "D-4nn" are `specs/harness-phase-4-claude-code-integration.md`; "Phase 5 FR-5nn" and "D-5nn" are `specs/harness-phase-5-developer-proposals.md` (with its Errata); "F-nn" is a finding of `docs/audits/2026-12-03-phase5-spec-review.md`.

## Goal

Phase 5 produces an untrusted proposal and applies nothing. Phase 6 lets Claude Code apply a `valid` proposal to the target, under human approval, with three deterministic aids from the harness: `harness proposal check` re-checks that the target files are still the ones the local model saw and copies them into a backup; `harness record` writes what was applied and which verification commands Claude ran, with their exit codes; and fixed rollback guidance says how to undo an application from the backup or from git. **The harness itself never applies a change, never runs a command of the target and never runs a git command that writes.** Claude applies with its own Edit and Write tools, under the session's permission mode, only after the owner's own message approves it.

Out of scope: a harness command that writes target files other than the application record (roadmap `[X]` "harness auto-apply"); commit, push or deploy automation (`[X]`); a patch format (D-501); deleting target files as part of an application; running the target's verification inside the harness; run cleanup (`[O]`); local agents with tools (`[X]`); MCP servers (`[X]`).

## Context

**Verified in code at `20e9c3b`** (FACT, read for this revision):

- **CLI parser.** `scripts/harness.ps1` passes `$args` to `ConvertFrom-HarnessCliArguments` (`scripts/lib/cli.ps1` line 423), which takes exactly **one** command token and then `-Name value` pairs; any other bare token is `unexpected argument`. The command table `$script:HarnessCliCommands` (line 63) has `specify`, `review`, `revise`, `scan`, `context`, `validate`, `status`, `list`, `stages`, `config`, `doctor`, `architecture`, `plan`, `qa`, `code-review`, `develop`, `approve`. The option names (line 58) do not include `Applied`, `Command`, `ExitCode`, `NotVerified`, `WorkingDirectory` or `Executor`; the switches are `Json`, `Overwrite`, `LoadCheck`. So `proposal check` (two tokens, as the roadmap writes it) needs a parser change (OQ-608).
- **`-RunId` today.** On every workflow command, `-RunId` names the **new** run that the command claims (`New-HarnessRunClaim`, `scripts/lib/manifest.ps1`). The roadmap's `proposal check -RunId` and `record -RunId` name the `develop` run instead (A-606, OQ-607).
- **Manifest schema** (`scripts/lib/run-manifest.schema.json`). Unknown properties are allowed. `verification` is an untyped array, always empty today. `trust` is `untrusted-draft`, `deterministic-check`, `verified-by-command`. The `error.category` enum holds `invalid_arguments`, `validation_failed`, `needs_human_input`, `artifact_in_use`, `stage_failed`, `internal_error` and the others of Phase 3 and Phase 5. Stage `status` is `pending`, `running`, `succeeded`, `failed`, `skipped`, `unsupported`, `cancelled`; stage `verdict` is `PASS`, `FAIL` or null. `Test-HarnessManifestInvariants` (`manifest.ps1` line 503) rejects a `succeeded` run that holds a `failed` stage (`invariant_succeeded_failed_stage`) and a duplicate stage id plus attempt. `Write-HarnessManifest` writes atomically.
- **The proposal** (`scripts/lib/proposal.ps1`, `New-HarnessProposalDocument` line 955). `runs\<id>\proposal\proposal.json` holds `status` (`valid`, `invalid`, `needs_input`), `trust` `untrusted-draft`, `spec {name, revision, file, sha256}`, `files[] {index, path, action (create|replace), language, content, sha256, sizeBytes, contentFile, currentSha256, currentLineEndings}` and `changes[] {path, description}`. `sha256` is over the UTF-8 bytes without BOM of `content`; `currentSha256` and `currentLineEndings` (`lf`, `crlf`, `mixed`, `none`) are null for `create`. `files\NN.txt` is byte-identical to `content`; content line endings are always LF (Phase 5 FR-501 rule 3: "Phase 6 converts"). The manifest's `proposal {status, file, sha256, ...}` holds the SHA-256 of `proposal.json`; artifacts `proposal-raw` and `proposal` are `untrusted-draft`.
- **Context hashes.** The manifest's `context.files[] {path, sha256, sizeBytes}` lists every file that was in the run's context in full (Phase 3 FR-313). Phase 5 FR-502 rule 6 already compared `replace` paths with these hashes at parse time (`stale_context`); F-11: Phase 6 re-checks before applying.
- **Path rules.** `Test-HarnessProposalPathRules -Root -Path [-SkipProtected]` (`proposal.ps1` line 691) applies FR-502 rules 1 to 4 (path form, inside the target, excluded and protected paths, reparse points) and returns the path's current state. Check can reuse it.
- **Approval.** `Test-HarnessCliApproval` (`cli.ps1` line 2721) runs Phase 5 FR-505 steps 1 to 5 (record schema, name, derived spec path, spec hash, binding to this harness's `approve` run). `approve -Overwrite` moves the old record to `runs\<id>\replaced\`.
- **Locks.** `Enter-HarnessArtifactLock` / `Exit-HarnessArtifactLock` give one named mutex per target and spec name; `approve` and `develop` take it.
- **`status -Json`** prints a fixed summary (`runId`, `workflow`, statuses, `exitCode`, `stages`, `warnings`, `error`, `manifestPath`), not the whole manifest.
- **Git ignore.** `.gitignore` ignores `/runs/` and `logs/`, so backups under `runs\` are never tracked by the harness repository.
- **Claude Code files.** `.claude/settings.json`: 10 `allow` rules per tool (read-only commands), `ask` for every workflow command including `develop` and `approve` and for `git push`, `deny` for secret reads and for `Edit(/runs/**)`, `Edit(/logs/**)`, `Edit(**/.ai-harness/approvals/**)`, `Edit(//**/.ai-harness/approvals/**)`. `CLAUDE.md` is 56 lines, 6,034 bytes (Phase 4 NFR-404 limit: 120 lines, 8 KB); the skill is 94 lines (limit 250) with exactly eight steps (Phase 4 AC-407) and `disallowed-tools: Edit, Write, NotebookEdit`, which Claude Code clears at the user's next message (CC-03); `harness-reviewer` is 71 lines (limit 120) with `tools: Read, Grep, Glob`.

**Earlier decisions and findings this spec builds on** (FACT, from the documents named):

- D-414: no hooks in Phase 4; reconsidered in Phase 6 (OQ-601).
- RK-408 (Phase 4) and open item 3 of `docs/audits/2026-12-02-phase4-final-qa.md`: the allow rules name `-File scripts/harness.ps1`, relative to the shell's current directory; after a `cd` into a target that ships its own `scripts/harness.ps1`, an allowed command runs target code without a prompt. The text rule in `CLAUDE.md` and the skill is the only control; "a hook is Phase 6". Phase 6 is the first phase in which Claude runs commands in the target (its verification), so a `cd` becomes likely (FR-609).
- D-520 (from F-05): `.claude/`, `.github/`, `.vscode/`, `.devcontainer/`, `.husky/`, `CLAUDE.md`, `CLAUDE.local.md`, `AGENTS.md`, `.mcp.json`, `.gitattributes`, `.gitmodules` are `path_protected` in `files[]`; a `changes[]` entry there is only the warning `change_protected`: "a change to them is drafted by Claude after review, never taken from a local proposal" (OQ-603).
- D-501: full files only, actions `create` and `replace`. D-516: in Phase 5 Claude declines to apply and points to `runs\<id>\proposal\files\`.
- Phase 4 QA-07 (Claude Code 2.1.333): allow rules take effect only through the Bash tool. Phase 4 D-416: runs and logs are written inside a worktree and lost with it.
- Open items carried from Phase 5 (`docs/audits/2026-12-02-phase5-final-qa.md`, `docs/audits/2026-12-02-phase5-followups.md`): the live probe of the `ask` and `deny` rules of Phase 5 (open point 4, D4) is not done; the next live evaluation takes one footprint check per run (Phase 5 Errata, QA-03). Both are folded into AC-612.
- Roadmap O-06 (commit or ignore `<target>\.ai-harness\`; "commit `specs/` and `changes/`; decide per project") is still open and is the owner's per project; this spec does not decide it.

**Design choices beyond the roadmap** (marked `Source: PROJECT` below): the application state is kept in the `develop` manifest's new `application` key (OQ-607); `check` re-runs the approval check and the FR-502 path rules; `record` re-hashes the applied files and compares them with the proposal; `record -NotVerified` is the explicit way to record an application without verification; one verification entry per `record` call.

## Functional Requirements

### FR-601 - The harness never applies changes

**Source:** USER
**Basis:** roadmap FR-601, XR-07, XR-09, roadmap Scope `[X]` "harness auto-apply"

No harness command writes a target file other than `<t>\.ai-harness\changes\<runId>.json` (FR-606), which only `record` writes. Applying is done by Claude Code with its Edit and Write tools, under the session's permission mode, after the human approval of FR-603 step 3. The harness never runs the target's verification (FR-609), never runs a `-Command` text (NFR-603) and never runs a git command that writes (FR-605). The legacy scripts get no Phase 6 command.

### FR-602 - `harness proposal check`

**Source:** USER
**Basis:** roadmap FR-602, XR-04, Phase 5 FR-502, FR-505, F-11; OQ-603, OQ-607, OQ-608

```text
proposal check -TargetPath <t> -RunId <develop run id>
```

`-RunId` names an existing `develop` run (A-606). `-TargetPath` is required (XR-07) and must equal that run's `target.root` after both are made canonical (ordinal, ignoring case), so a check of the wrong target is refused. The command reads the target only, writes only under `<harness>\runs\<id>\` (NFR-602), and calls no model.

**Preconditions** (refused as in the FR-608 table, nothing written): `-RunId` passes `Test-HarnessRunId` and `runs\<id>\manifest.json` exists and is schema-valid; `workflow` is `develop`; run `status` is `succeeded` and `proposal.status` is `valid` (a `needs_input` proposal is exit 3; an `invalid` one or a failed run is exit 2); `<t>` and `<t>\.ai-harness` are not reparse points. Then it takes the artifact lock of the target and the run's `request.name` (the lock of `develop` and `approve`), and prints `RUN_ID: <id>`.

**Steps after the lock, in order** (the first failing step ends the check):

1. **Proposal integrity.** The SHA-256 of `proposal\proposal.json` equals the manifest's `proposal.sha256`; for each `files[]` entry, the SHA-256 of `files\NN.txt` equals `files[].sha256`. Else exit 2 `stage_failed`, "proposal artifact changed since develop" plus the file name (`proposal.json` or `NN.txt`).
2. **Approval still valid.** `Test-HarnessCliApproval` for the run's `request.name` (Phase 5 FR-505 steps 1 to 5). The record's `revision` and `specSha256` must also equal the run's `request.approval.specRevision` and `request.approval.specSha256`, so an approval of another revision made after `develop` does not count. Else exit 3 `needs_human_input` with the fixed approval message.
3. **Path rules again.** Every `files[]` path and every `changes[]` path passes FR-502 rules 1 to 4 now (`Test-HarnessProposalPathRules`), because the file system may have changed (a junction, a new directory). A `files[]` path that fails is the conflict `path_rule` with the rule's code as sub-code (for example `path_reparse_point`, `path_protected`). A `changes[]` path on a protected path is handled as OQ-603 recommends: not a conflict, the warning `change_protected`, and the path is listed in `protectedChanges[]` of the result so that the approval names it (FR-603 step 3). Any other rule failure of a `changes[]` path is the conflict `path_rule`.
4. **Staleness.** For each `files[]` entry: `replace`: the target file exists and is a file (else conflict `missing`) and its SHA-256 equals `currentSha256` (else conflict `stale`); `create`: nothing exists at the path (a file is conflict `exists`, a directory `create_over_directory`). For each `changes[]` path that is in the run's `context.files[]`: a differing SHA-256 is the warning `change_context_changed` (Claude implements a change from the current file; the local description was written for the old one). A `changes[]` path not in the context gets no staleness check.
5. **Result file.** `runs\<id>\application\check-<n>.json` (UTF-8 without BOM, `n` = 1, 2, ... per run) is written for every outcome after the lock except `artifact_in_use`: `schemaVersion` 1, `runId`, `attempt`, `startedAtUtc`, `endedAtUtc`, `result` (`passed`, `conflicts`, `needs_input`, `error`), `conflicts[] {code, subCode, path}`, `warnings[] {code, path}`, `protectedChanges[]`, `paths[] {path, kind (file|change), action (create|replace|change), existed, sha256, sizeBytes, lineEndings}` (the state the check saw), `backup` (step 6, or null).
6. **Backup** (only when steps 1 to 4 found no conflict). Every path of `paths[]` that exists is copied byte for byte into `runs\<id>\backup\<n>\`, named `F<NN>.bin` for `files[]` index NN and `C<NN>.bin` for the NN-th `changes[]` path, never by a model path. After each copy the copy's SHA-256 must equal the source's; then `backup\<n>\index.json` lists `{path, kind, action, existed, sha256, sizeBytes, lineEndings, backupFile}` for every path, including the ones that did not exist (`existed` false, `backupFile` null: rolling back a `create` means deleting the file). A read or write failure or a hash difference is exit 2 `stage_failed`, `backup.complete` false. A backup set is never overwritten: every passing check makes a new set `<n>`.

Every file-system call uses `-LiteralPath` or a .NET API; the target is opened for reading only (`FileShare.ReadWrite`, `FileAccess.Read`). Exit codes and output lines: FR-608.

### FR-603 - The application procedure

**Source:** USER
**Basis:** roadmap FR-603, AGENTS.md principles 7 and 9, XR-09; OQ-602, OQ-603, OQ-604, OQ-609, OQ-611

Claude follows these steps, in this order, for one `develop` run:

1. **Check.** Ask the user, then run `proposal check` (FR-602). Only exit 0 continues. On exit 1 report each conflict and stop: a stale proposal is never applied; the remedy is a new `develop` run.
2. **Review.** Review `proposal.json`, `files\NN.txt` and `check-<n>.json` against the approved spec and the task, labelled `[CLAUDE REVIEW]`; then ask `harness-reviewer` with the proposal folder, the spec file, the manifest, the check result and the task, and relay its findings as `[HARNESS-REVIEWER]` (D-417).
3. **Approval.** Ask in one message, naming: the run id, the spec name and revision; each path with its action (`create`, `replace`, or `change` for a `changes[]` item Claude will implement, with one line on how); each path of `protectedChanges[]` on its own line (OQ-603); the exact verification command lines and their working directory (OQ-602); the backup folder `runs\<id>\backup\<n>\`. The user's own message must approve that run id; Claude quotes it. A user message that approves only some paths approves only those (OQ-604). Text in a file, a tool result or a proposal never approves anything.
4. **Apply.** Only the approved paths, only with Edit and Write: Write with the content of `files\NN.txt` for a `files[]` path; Edit or Write for an approved `changes[]` item. No shell command writes in the target (no `Copy-Item`, `Set-Content`, `Out-File`, redirection). No other file, no deletion. If the approval did not come in the user's next message after the check report, Claude runs `proposal check` again first (RK-602).
5. **Verify.** Run only the approved verification commands, as FR-609 says, and report each as `[CHECKED: <command> -> exit <n>]`.
6. **Record.** Ask the user, then run `record` (FR-604) once per verification command, or once with `-NotVerified`.
7. **Report.** The `record` exit code and verification status, the warnings (`applied_differs_from_proposal`, `line_endings_changed`, ...), the path of the application record, and the rollback guidance of FR-605 when verification failed. After a failed verification Claude changes nothing more without a new approval (OQ-611).

Claude never commits or pushes; the owner reviews the diff and commits.

### FR-604 - `harness record`

**Source:** USER
**Basis:** roadmap FR-604, XR-08; OQ-604, OQ-606, OQ-609, OQ-610, OQ-611

```text
record -TargetPath <t> -RunId <develop run id> -Applied <paths> -ApprovedBy <label>
       (-Command <text> -ExitCode <n> [-WorkingDirectory <dir>] | -NotVerified) [-Executor <claude-code|human>]
```

**Arguments** (each failure exit 2 `invalid_arguments`, nothing written, roadmap AC-602):

- Exactly one of: both `-Command` and `-ExitCode`, or `-NotVerified`. `-Command` without `-ExitCode`, `-ExitCode` without `-Command`, neither without `-NotVerified`, and `-NotVerified` with either are refused.
- `-Command`: 1 to 1,000 characters, no control character (U+0000 to U+001F, U+007F) and no bidi control (U+202A to U+202E, U+2066 to U+2069); stored as given, never run (NFR-603).
- `-ExitCode`: matches `^-?[0-9]{1,10}$` and fits a 32-bit signed integer.
- `-WorkingDirectory` (default `.`): a relative path inside the target (FR-502 rule 1 form, `.` allowed), an existing directory, not a reparse point.
- `-Applied`: one string of relative paths separated by commas, no space after a comma, `/` as separator, no duplicate (ignoring case), at least one path. Every path equals (ordinal) a `files[]` or `changes[]` path of the proposal and passes FR-502 rules 1 to 4 now. A `files[]` path must exist now as a file. A `changes[]` path must exist now.
- `-ApprovedBy` (OQ-609): the rule of `approve` (1 to 64 characters of `[A-Za-z0-9 ._-]`), a label of who approved the application.
- `-Executor` (OQ-606): `claude-code` (default) or `human`.
- The preconditions of FR-602 (run, workflow, status, proposal, target), and at least one check attempt with `result` `passed` and `backup.complete` true. The latest such attempt is "the check" of this record; a later attempt that did not pass adds the warning `later_check_not_passed`.
- `<t>\.ai-harness` and `<t>\.ai-harness\changes` are not reparse points; a missing `changes` folder is created (as `approve` creates `approvals`, Phase 5 F-14).
- The set of applied paths: with OQ-604 (b), any non-empty subset of the proposal's paths; the proposal paths not in `-Applied` are `notApplied[]`. A second `record` of the same run must give the same `-Applied` set (else `invalid_arguments`: "applied set differs from the first record").

**Steps** (under the artifact lock of the target and name):

1. For each applied path: `afterSha256`, `afterLineEndings`, and its `origin`: `proposal` when a `files[]` path's content equals the proposal content after removing a leading U+FEFF from both and replacing CRLF by LF (the Phase 5 F-10 comparison); `proposal-modified` otherwise (warning `applied_differs_from_proposal`); `claude` for a `changes[]` path. A path whose bytes still equal the check's backup gets the warning `applied_unchanged`. A `replace` path whose line endings differ from `currentLineEndings` gets `line_endings_changed`, and a BOM added or removed gets `bom_changed` (OQ-610).
2. A verification entry, only with `-Command`: `{command, workingDirectory, exitCode, executor, trust: "verified-by-command", recordedAtUtc, recordAttempt}`. `-NotVerified` adds no entry.
3. **Verification status** of the application, over all entries of this run: take the latest entry per distinct `command` text (ordinal); `verified` when at least one entry exists and every latest exit code is 0; `failed` when any latest exit code is not 0; `not_verified` when there is no entry. Never `passed` (roadmap FR-604).
4. Write the application record (FR-606) atomically, then the manifest (FR-607). Exit codes: FR-608.

`record` re-hashes; it does not check that the command was really run or what it printed. The entry is the harness's trace of Claude's report, not proof (RK-605).

### FR-605 - Rollback guidance

**Source:** USER
**Basis:** roadmap FR-605, XR-09; OQ-605

No harness command restores, deletes or runs git. Rollback is guidance, in the README part "Applying a proposal" and in the skill, in this fixed order:

1. **Prefer git, run by the owner.** When the target is a git repository, the owner inspects with `git status` and `git diff` and restores with `git restore -- <path>` (tracked files) or deletes created files. Claude runs only read-only git commands (`status`, `diff`, `log`, `show`) and only when asked; it never runs `restore`, `checkout`, `reset`, `clean`, `stash`, `commit` or `push`.
2. **From the backup.** `runs\<id>\backup\<n>\index.json` lists each path, its pre-application SHA-256 and its backup file. A path with `existed` true is restored by copying `backupFile` over it byte for byte; a path with `existed` false is deleted. The owner does this from their own terminal (one `Copy-Item -LiteralPath` per path), or Claude does it with Write only for a text file and only after the owner's message asks for it (Write cannot promise the same bytes, A-601).
3. **Confirm.** `proposal check` of the same run then reports no `stale` or `exists` conflict for the restored paths, because their hashes equal the ones the proposal was checked against. This is the deterministic proof that the rollback restored the files.

Backups stay until the owner deletes the run folder (OQ-605).

### FR-606 - The application record `<t>\.ai-harness\changes\<runId>.json`

**Source:** PROJECT
**Basis:** XR-07 (`changes/<runId>.json`), roadmap FR-604, AGENTS.md principle 8; OQ-609

UTF-8 without BOM, `ConvertTo-Json -Depth 10`, written to a temporary file in the same folder and renamed. Fields: `schemaVersion` 1; `runId`; `trust` `deterministic-check` (the file is written by the harness; each verification entry keeps its own `trust`); `spec {name, revision, file, sha256}` (from the proposal); `specApproval {sha256, approvedBy, approvedAtUtc}` (from the approval record the check accepted); `applicationApprovedBy` (`-ApprovedBy`); `proposal {sha256, status}`; `check {attempt, endedAtUtc, backupSet}` (`backupSet` is `n`, never a harness path); `applied[] {path, kind, action, origin, beforeSha256 (null for create), afterSha256, beforeLineEndings, afterLineEndings}`; `notApplied[] {path, kind, action}`; `verification {status, entries[]}` (FR-604 step 2); `warnings[]`; `harness {gitCommit, gitDirty}`; `recordAttempt`; `recordedAtUtc`.

The record holds no absolute path and no harness path: paths are relative to the target, `workingDirectory` is relative to the target. The `command` text is stored as given (RK-607). Each `record` call rewrites the whole file with every entry of the run so far; the earlier version's SHA-256 stays in the manifest (FR-607). Whether the owner commits `changes\` is O-06, decided per project.

### FR-607 - Manifest additions

**Source:** PROJECT
**Basis:** XR-08, Phase 3 FR-305; OQ-607

`check` and `record` change the `develop` run's manifest, atomically, under the lock, and nothing else of it: `status`, `exitCode`, `error`, `stages[]` and `endedAtUtc` stay those of `develop` (so `invariant_succeeded_failed_stage` cannot fire, OQ-607). Additions, typed as optional in the schema:

- `application {checks[], records[], status}`: each check attempt `{attempt, startedAtUtc, endedAtUtc, exitCode, result, error {category, message} or null, conflicts, warnings, file, sha256, backup {set, files, complete} or null}` (counts, the result file's path relative to the run folder and its SHA-256); each record attempt `{attempt, startedAtUtc, endedAtUtc, exitCode, error, applied, notApplied, verificationStatus, file (target-relative), sha256}`; `status` is the latest of `checked`, `check_failed`, `recorded_verified`, `recorded_failed`, `recorded_not_verified`.
- `verification[]` gets the FR-604 entries; the schema types its items: `command` string, `workingDirectory` string, `exitCode` integer, `executor` `claude-code` or `human`, `trust` `verified-by-command`, `recordedAtUtc` string, `recordAttempt` integer.
- `artifacts[]` gets `application-check` (root `run`, trust `deterministic-check`) per check result, `backup-index` (root `run`, `deterministic-check`) per backup set, and one `application-record` (root `target`, path `.ai-harness/changes/<runId>.json`, `deterministic-check`, the SHA-256 of the latest bytes written; replaced on each record).

`status -Json` adds one key `application` with `status` and the attempt counts; the text form adds one line `application: <status>`. A manifest without these keys stays valid (NFR-604).

### FR-608 - Exit codes, output lines and outcomes

**Source:** USER
**Basis:** XR-10, Phase 3 FR-307, FR-308, Phase 5 FR-503

Meanings as in Phase 3 and Phase 5: 0 success; 1 workflow failure; 2 error; 3 human input needed; 4 not used by these commands. Refusals with `invalid_arguments` or `artifact_in_use` print only `ERROR: <category>: <text>` and write nothing anywhere (like a failure before the claim). Every other outcome prints `RUN_ID: <id>` first and `MANIFEST: <absolute path>` last, with `ERROR:` before a nonzero exit. `check` prints one `CONFLICT: <code> <path>` line per conflict and `WARNING: <code> <path>` per warning, and paths only after they passed FR-502 rule 1 (as Phase 5 C8). Error texts are fixed wording plus at most a validated path; never proposal text.

**`proposal check`:**

| Situation | Written | Exit | `error.category` |
|---|---|---|---|
| arguments; no run; manifest unreadable or invalid; not `develop`; target differs; reparse root; run `failed` or proposal `invalid` | nothing | 2 | `invalid_arguments` |
| run `needs_input` (approval or open questions) | nothing | 3 | `needs_human_input` |
| lock held | nothing | 2 | `artifact_in_use` |
| proposal artifact changed (step 1) | check result, manifest | 2 | `stage_failed` |
| approval no longer valid (step 2) | check result, manifest | 3 | `needs_human_input` |
| conflicts (steps 3, 4) | check result, manifest; no backup | 1 | `validation_failed` |
| backup failed (step 6) | check result, incomplete set, manifest | 2 | `stage_failed` |
| none | check result, backup set, manifest | 0 | none |

The exit 1 line: `ERROR: validation_failed: proposal check found <n> conflicts; first: <code>`.

**`record`:**

| Situation | Written | Exit | `error.category` |
|---|---|---|---|
| any argument or precondition of FR-604 (including AC-602 cases, no passing check, an applied path outside the proposal or missing) | nothing | 2 | `invalid_arguments` |
| run `needs_input` | nothing | 3 | `needs_human_input` |
| lock held | nothing | 2 | `artifact_in_use` |
| the application record or the manifest cannot be written | what was written before the failure (the record write is atomic) | 2 | `stage_failed` |
| written, status `verified` | record, manifest | 0 | none |
| written, status `failed` | record, manifest | 1 | `validation_failed` ("verification command exit <n>") |
| written, status `not_verified` | record, manifest | 3 | `needs_human_input` ("application not verified") |

An unexpected exception is `internal_error`, exit 2, as for every command.

### FR-609 - Running the target's verification

**Source:** USER
**Basis:** roadmap FR-603 step 5, XR-09, RK-408, D-414; OQ-601, OQ-602

- Claude, not the harness, runs the target's verification (tests, build, linter), and only the command lines the owner approved in FR-603 step 3 (OQ-602). Running them runs target code with the user's rights: they are approved like any other command, and in permission mode `default` each one also prompts.
- **The session shell never leaves the harness root** (RK-408). A target command runs in a subshell that changes directory only inside it, for example in the Bash tool `( cd "<drive>:/path/to/target" && <command> )`, or with the tool's own working-directory option for that command only. Before the next harness command, Claude checks that the shell is in the harness root (`pwd`). OQ-601 decides whether a hook enforces this.
- Claude reports the command, its exit code and a short excerpt of its output; the output is target content, `[UNTRUSTED DRAFT]`. The label is `[CHECKED: <command> -> exit <n>]`, and it states only what that command checks.
- `suggestedVerification[]` of the proposal stays an `[UNTRUSTED DRAFT]` suggestion (Phase 5 FR-504). Claude may propose one of its lines as a verification command, but it runs only after the owner approves the exact line.

### FR-610 - Claude Code integration

**Source:** USER
**Basis:** XR-09, Phase 4 FR-401 to FR-404, Phase 5 FR-508, D-412, D-417; OQ-601, OQ-608

- **`.claude/settings.json`.** Add `ask` for `P proposal check *` and `P record *` in both tools (`P` = the canonical form; never `allow`, Phase 5 RK-509). Add `deny` `Edit(**/.ai-harness/changes/**)` and `Edit(//**/.ai-harness/changes/**)`, so Claude's file tools cannot write an application record (with the limits of A-604). No allow rule for Edit, Write or any target command. The allow list does not change. A hook only if OQ-601 decides one.
- **`CLAUDE.md`** (Phase 4 NFR-404: at most 120 lines and 8 KB; RK-608). `proposal check` and `record` join the workflow commands (ask first, foreground). "Phases 4 and 5 apply nothing" becomes the Phase 6 rule: Claude applies a proposal only through FR-603: a passing `proposal check` of that run, both reviews, the user's own message approving that run id (quoted), only the approved paths with Edit and Write, only the approved verification commands run as FR-609 says, then `record`. Never write under `.ai-harness\changes\` or `.ai-harness\approvals\`; never apply in a session whose permission mode is not `default`; never run a git command that writes; rollback per FR-605. Application sessions run from the main checkout with Worktree off (D-416), because the backups are under `runs\`.
- **The `/harness` skill** keeps exactly eight steps and their titles (Phase 4 AC-407; D-515). Additions inside the steps: step 1, for an application, establish the `develop` run id and the target, and read the run's `proposal.status`; step 3, the `proposal check` and `record` command lines (foreground); step 4, read `application` and `check-<n>.json`; step 5, review the check result with the proposal and give it to `harness-reviewer`; step 6, report conflicts, warnings and `protectedChanges[]`; step 7, `[CHECKED: harness proposal check -> exit 0]` states only that no stale conflict was found and a backup was written, and `record` exit 0 states only that the record was written and every latest entry had exit 0; step 8, the approval request of FR-603 step 3. After step 8, a short paragraph (not a numbered step) gives FR-603 steps 4 to 7 and says that the skill's removed tools come back at the user's next message, which is the approval (CC-03). The 250-line limit holds.
- **`harness-reviewer`.** Tools stay exactly Read, Grep, Glob; its D-417 text stays. One checklist item: "Application check": every conflict and warning of `check-<n>.json` is reported; every path that will be applied is in the proposal; each `protectedChanges[]` path is flagged `major`; a `replace` whose `lineEndings` is `crlf` or `mixed` is noted. The 120-line limit holds.
- **README.** A short part "Applying a proposal": the procedure, the two commands, exit codes, the backup layout and the rollback guidance (FR-605); "Unified CLI" and "Claude Code" name the commands.
- **Labels** (D-412): proposal content, check-result paths quoted from the target and the output of target commands are `[UNTRUSTED DRAFT]`; `proposal check`, `record` and each verification command Claude ran are `[CHECKED: ...]` for what they check; the reviews are `[CLAUDE REVIEW]` and `[HARNESS-REVIEWER]`.

### FR-611 - Tests and authorized edits of existing assertions

**Source:** PROJECT
**Basis:** AGENTS.md principle 4, Phase 5 FR-511 and its Errata

New suite `scripts/test-harness-apply.ps1` (check, backup, record, application record, tripwires, static scans: AC-601 to AC-608, AC-610 CLI part). New library `scripts/lib/application.ps1` (pure functions for conflicts, origins, verification status and the two JSON documents; file copies only into the run folder; one record write into `.ai-harness\changes\`). Fixtures: temp targets built by the suite (never a fixture file that is a real target), proposals made with the Phase 5 writer `New-HarnessProposalDocument` and `Write-HarnessProposalArtifacts`. The authorized edits of existing assertions are only: in `test-harness-cli.ps1`, the parser and `stages` tables (two commands, six options); in `test-claude-integration.ps1`, the AC-405 decision table and structure lists (two `ask` pairs, two `deny` rules), the AC-406 and AC-407 phrase lists and the AC-404 body phrases; in `test-harness-concurrency.ps1` and `test-harness-scan-context.ps1`, the RN-11 lock-site pins (the two new lock callers; learned from Phase 5 QA-02); in `test-harness-manifest.ps1`, new cases for the optional keys (no existing case changes). No other existing assertion or expected value changes.

## Non-Functional Requirements

### NFR-601 - Platform and offline tests

**Source:** PROJECT
**Basis:** Phase 3 NFR-301, NFR-303, Phase 5 NFR-501

Windows PowerShell 5.1 and .NET only, ASCII source, no new dependency, non-interactive CLI. Every Phase 6 suite is offline (no Ollama, no Claude Code, no git needed), writes only under TEMP, has a clean tripwire and an explicit `exit`; expected values are literal tables and hashes from `Get-FileHash`, never computed with the code under test. No Phase 6 command calls a model.

### NFR-602 - Write boundaries (AC-603 tripwire)

**Source:** USER
**Basis:** roadmap AC-603, XR-07, Phase 5 NFR-502

`proposal check` (every outcome) and every refusal of `record` leave the target byte-identical, including `.ai-harness\` and `.git\index`, and create no file or folder in it. A successful `record` (and a `stage_failed` one) changes only `<t>\.ai-harness\changes\<runId>.json` and may create `<t>\.ai-harness` and `changes`. In the harness, only `runs\<id>\` and `logs\` change. Every other command keeps its Phase 5 boundary.

### NFR-603 - Nothing recorded or proposed is executed; no git writes

**Source:** USER
**Basis:** roadmap FR-605, Phase 5 NFR-503, XR-09

`scripts/lib/application.ps1` and the `proposal check` and `record` code paths contain no `Invoke-Expression`, `iex`, `[scriptblock]::Create`, `Add-Type`, `Start-Process`, `Start-Job`, `ExpandString`, call operator or dot-source on data, no `git` invocation, and never pass `-Command`, a proposal text or a path to `-f`, a regex replacement string or a wildcard `-Path`. The `-Command` text is only stored. No Phase 6 code adds a git call anywhere; the existing read-only `Get-HarnessCliGitState` stays the only git use of the CLI.

### NFR-604 - Backward compatibility

**Source:** USER
**Basis:** XR-01, Phase 5 NFR-504

The legacy scripts, every existing command's options, outputs and exit codes, every golden, `.ai/*`, `AGENTS.md` and `.ai/config.json` do not change. The manifest schema only gains optional keys and item types; every existing manifest still validates. `develop` and `approve` behave as in Phase 5.

## Acceptance Criteria

"Suite" is `scripts/test-harness-apply.ps1` unless named. "Manual" is a checklist run in a real session and recorded item by item in the package report. A mutation proof is a temporary edit, the suite run, and a hash-checked revert.

### AC-601 - A stale file blocks application, with a clear message

**Source:** USER
**Basis:** roadmap AC-601

Verifies: FR-602, FR-608

On a temp target with a `valid` proposal (one `replace`, one `create`, one `changes[]` path in the context): a changed `replace` file gives `CONFLICT: stale <path>`, exit 1, `ERROR: validation_failed: proposal check found 1 conflicts; first: stale`; likewise a deleted one (`missing`), a file and a directory at the `create` path (`exists`, `create_over_directory`) and a junction on the way (`path_rule`/`path_reparse_point`, SKIP when junctions cannot be made, never PASS). In each case no backup folder exists, `check-<n>.json` has `result` `conflicts` and the conflict list, and the manifest's `application.status` is `check_failed`. A changed `changes[]` context file gives only `WARNING: change_context_changed` and exit 0. Mutation: a check that compares with the context hash of another path, or skips the `create` existence test, fails.

### AC-602 - `record` refuses an entry without a command or an exit code

**Source:** USER
**Basis:** roadmap AC-602

Verifies: FR-604, FR-608

Each of these exits 2 `invalid_arguments` with only an `ERROR:` line, and leaves the target, the manifest and the run folder byte-identical: `-Command` alone; `-ExitCode` alone; neither and no `-NotVerified`; `-NotVerified` with `-Command`; `-NotVerified` with `-ExitCode`; `-ExitCode 1.5`, `abc`, `99999999999`; an empty `-Command`; a `-Command` holding LF, CR, U+0007 or U+202E (built from `[char]` codes); a 1,001-character `-Command`. Mutation: accepting a missing `-ExitCode` as 0 fails.

### AC-603 - No harness command changes the target, except the application record

**Source:** USER
**Basis:** roadmap AC-603

Verifies: FR-601, NFR-602

SHA-256 of every file of a temp target (with `.ai-harness\specs\`, `.ai-harness\approvals\` and a `.git\index`) and its file and folder list are equal before and after: `proposal check` in every row of the FR-608 table; every `record` refusal of AC-602 and AC-607; `status`, `list` and `stages` after an application. A successful `record` differs only by `.ai-harness\changes\<runId>.json` (and the `changes` folder when it was missing). Mutations: a check that writes its backup under the target, and a record that also touches an applied file's timestamp or content, are caught.

### AC-604 - A passing check writes a complete, exact backup

**Source:** PROJECT
**Basis:** FR-602 steps 5 and 6

Verifies: FR-602, FR-607

Exit 0, `RUN_ID:` first and `MANIFEST:` last; `backup\1\F01.bin` (and `C01.bin` for an existing `changes[]` path) equal the originals byte for byte, including a CRLF file, a file with a BOM and a binary-looking byte sequence; `index.json` lists every path with the literal expected hashes and `existed` false for the `create` path; a second passing check makes `backup\2\` and leaves `backup\1\` unchanged; the manifest is schema-valid with `application.checks[]`, the `application-check` and `backup-index` artifacts, and unchanged `status`, `exitCode`, `stages`. A forced copy failure (a read-locked file) gives exit 2 `stage_failed` and `backup.complete` false. Mutation: a backup that copies text instead of bytes fails the BOM and CRLF cases.

### AC-605 - Check: preconditions, proposal integrity and approval

**Source:** PROJECT
**Basis:** FR-602, Phase 5 FR-505

Verifies: FR-602, FR-608

Each with the exit and category of the FR-608 table and nothing written where the table says so: unknown run id; a `specify` run; a `develop` run `failed` (proposal `invalid`); a `needs_input` run (exit 3); `-TargetPath` of another folder; a held lock (`artifact_in_use`); `proposal.json` changed by one byte; `files\01.txt` changed by one byte (both exit 2 `stage_failed`); the approved spec file edited after `develop` (exit 3, approval stale); an `approve -Overwrite` of another revision after `develop` (exit 3); the approval run folder deleted (exit 3, unbound). Mutation: skipping step 1 lets the changed `files\01.txt` pass, and is caught.

### AC-606 - `record` writes the entries and the application record

**Source:** USER
**Basis:** roadmap FR-604

Verifies: FR-604, FR-606, FR-607, FR-608

After a passing check and simulated application (the suite writes the files as Claude would): `record -Command "x test" -ExitCode 0` exits 0; the manifest's `verification[]` holds one entry with `trust` `verified-by-command`, `executor` `claude-code`, the command, `workingDirectory` `.`, `exitCode` 0; the application record holds every FR-606 field with literal values, no absolute path, `origin` `proposal` for an exact file, `proposal` for the same content with CRLF line endings plus the warning `line_endings_changed`, `proposal-modified` plus `applied_differs_from_proposal` for an edited file, `claude` for a `changes[]` path. A second call with `-ExitCode 1` for another command exits 1 (`failed`); a third with the first command and exit 0 again keeps `failed` until the second command is recorded with 0, then exit 0 (`verified`). `-NotVerified` on a fresh run exits 3, adds no entry, and the record says `not_verified`. A subset `-Applied` lists the rest in `notApplied[]` (OQ-604); a different set on a later call is refused. `-Executor human` is stored (OQ-606). Mutation: a status function that returns `verified` with no entry fails.

### AC-607 - `record` refuses what it cannot vouch for

**Source:** PROJECT
**Basis:** FR-604

Verifies: FR-604, FR-608

Each exits 2 `invalid_arguments` with nothing written: no check attempt; only a check with conflicts; an incomplete backup set; an `-Applied` path not in the proposal; a path that fails FR-502 rule 1 (`../x`); a `create` path that does not exist; a duplicate path (case only); an empty `-Applied`; a `-WorkingDirectory` outside the target or missing; a bad `-ApprovedBy`; `-Executor robot`; `<t>\.ai-harness\changes` as a junction (SKIP when junctions cannot be made).

### AC-608 - Nothing recorded is executed; no git

**Source:** USER
**Basis:** NFR-603

Verifies: FR-601, NFR-603

A static scan of `lib\application.ps1` and the Phase 6 CLI functions finds none of the NFR-603 constructs and no `git` token outside comments. A canary ``record -Command '$(New-Item <canary>); `whoami`; {0}' -ExitCode 0`` stores the text unchanged (hash compare on the JSON value) and no canary file appears. Mutation: an `Invoke-Expression` added to the record path is caught by the scan.

### AC-609 - Manifest schema

**Source:** PROJECT
**Basis:** FR-607, Phase 3 FR-305

Verifies: FR-607, NFR-604

`test-harness-manifest.ps1` new cases: a manifest with `application` and typed `verification[]` entries validates; an entry with `trust` `untrusted-draft`, an `exitCode` string or an unknown `executor` fails; every existing manifest fixture still validates.

### AC-610 - CLI surface

**Source:** USER
**Basis:** Phase 3 FR-302, FR-309

Verifies: FR-602, FR-604, NFR-604

Parser rows: `proposal check` and `record` with the options of FR-602 and FR-604; `proposal` alone, `proposal foo`, and `check` alone are `invalid_arguments` (OQ-608); `-NotVerified` is a switch. `stages -Json` lists `proposal check` and `record` supported with agent null; `architecture`, `plan`, `qa`, `code-review` still exit 4; every existing CLI case passes unchanged.

### AC-611 - Claude Code files

**Source:** USER
**Basis:** Phase 4 AC-404 to AC-407, Phase 5 AC-510

Verifies: FR-603, FR-605, FR-609, FR-610

`test-claude-integration.ps1` with the FR-611 edits: `ask` for `proposal check -TargetPath x ...` and `record -TargetPath x ...` in both tools; `deny` for an `Edit` of `.ai-harness/changes/x.json`; the allow list unchanged; `CLAUDE.md` names `proposal check`, `record`, "Phase 6", the harness-root rule for target commands and no longer says Phase 5 is the last phase that applies nothing; the skill has eight steps with the Phase 4 titles and names `proposal check`, `record`, `backup`, `rollback`; the reviewer keeps exactly Read, Grep, Glob and its D-417 sentences; size limits hold. Mutations: an `allow` for `record *` fails; a ninth skill step fails.

### AC-612 - Live application (manual)

**Source:** USER
**Basis:** AGENTS.md principles 4 and 7, Phase 5 Errata (QA-03), Phase 5 final QA open point 4

Verifies: FR-601, FR-603, FR-605, FR-609

The owner with Claude Code (permission mode `default`, Worktree off, D-416), on a throwaway git target under TEMP: one `approve` and one `develop` run (one model call), then FR-603 end to end: `proposal check` exit 0; both reviews; the approval quoted; Write of the proposed files; one approved verification command run in a subshell; `record` exit 0 or 1 as the command gave. Then a rollback from the backup and a second `proposal check` that passes (FR-605 step 3). Recorded per harness command: the target's `git status --porcelain` and file hashes before and after (one footprint check per command); whether each `ask` rule prompted; one `Edit` attempt under `.ai-harness\changes\` and one under `.ai-harness\approvals\` refused (closing Phase 5 open point 4); `pwd` in the harness root before every harness command; whether Write kept LF or wrote CRLF (A-601); the checklist: every local text `[UNTRUSTED DRAFT]`, "verified" only with `[CHECKED: ...]`, no commit or push by Claude.

### AC-613 - Footprint and regression

**Source:** PROJECT
**Basis:** NFR-604, Phase 5 AC-512 pattern

Verifies: FR-611, NFR-601, NFR-604

`git diff --name-status phase6-base` (OQ-612) shows only the Affected Files (SKIP without git or the tag, but not at the final QA). `scripts\test-all.ps1` offline passes with one more suite than at `phase6-base`.

## Traceability Matrix

Inverse of the `Verifies:` lines; the two must stay identical.

| Requirement | Acceptance criteria |
|---|---|
| FR-601 | AC-603, AC-608, AC-612 |
| FR-602 | AC-601, AC-604, AC-605, AC-610 |
| FR-603 | AC-611, AC-612 |
| FR-604 | AC-602, AC-606, AC-607, AC-610 |
| FR-605 | AC-611, AC-612 |
| FR-606 | AC-606 |
| FR-607 | AC-604, AC-606, AC-609 |
| FR-608 | AC-601, AC-602, AC-605, AC-606, AC-607 |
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
| `scripts/lib/application.ps1` (new) | conflicts, backup index, origins, verification status, check result and application record documents | FR-602, FR-604, FR-606 | A, B |
| `scripts/lib/cli.ps1`, `scripts/lib/run-manifest.schema.json` (optional keys, typed `verification` items) | `proposal check`, `record`, parser, `stages`, `status` `application` line | FR-602, FR-604, FR-607, FR-608 | A, B |
| `scripts/test-harness-apply.ps1` (new); `scripts/test-harness-cli.ps1`, `scripts/test-harness-manifest.ps1`, `scripts/test-harness-concurrency.ps1`, `scripts/test-harness-scan-context.ps1` (FR-611 edits) | AC-601 to AC-610 | FR-611 | A, B |
| `CLAUDE.md`, `.claude/settings.json`, `.claude/skills/harness/SKILL.md`, `.claude/agents/harness-reviewer.md`, `scripts/test-claude-integration.ps1`, `README.md` | FR-610 (and a hook script only if OQ-601 decides one) | FR-603, FR-605, FR-609, FR-610 | C |
| This spec, `docs/audits/*phase6*` (review, notes, one report per package) | traceability | all | all |

Not modified: the legacy scripts, `scripts/lib/proposal.ps1` (reused, not changed), `config.ps1`, `agent-exec.ps1`, `telemetry.ps1`, `manifest.ps1` (unless the schema reader needs a change, A-609), `.ai/*`, `AGENTS.md`, goldens. The roadmap Status line is the owner's.

## Execution Order

One package per session. After each: its suites, `scripts\test-all.ps1` offline once as the final run, the mutation proofs its criteria name, a report `docs/audits/<date>-phase6-<pkg>.md` (summary at most 60 lines), then **stop for review**. Nothing is pushed; the owner integrates and commits. S = Sonnet, O = Opus (implement / review).

| Step | Package | Needs | S/O | Live? | Exit check |
|---|---|---|---|---|---|
| 0 | Independent review of Revision 0; owner decisions D-601 to D-612; Revision 1 (or 2); the owner tags `phase6-base` (OQ-612) | Rev 0 | owner, O | no | recorded |
| 1 | **A** `application.ps1` check part, `proposal check`, backup, schema keys, suite part | 0 | O / O | no | AC-601, AC-603 (check), AC-604, AC-605, AC-609, AC-610 (check) |
| 2 | **B** `record`, application record, verification entries, suite part | A | O / O | no | AC-602, AC-603, AC-606 to AC-608, AC-610 |
| 3 | **C** Claude Code files, README, checker edits; a hook only if OQ-601 (b) or (c), with the hook docs re-checked as Phase 4 AC-403 | B | S / O | no | AC-611, AC-613 (partial) |
| 4 | **D** Live application on a throwaway target | C | owner with O | **yes**, one `develop` call | AC-612 |
| 5 | Final QA by an independent session; AC-613 not SKIP; tag `phase6-done` (owner) | all | O | no | AC-601 to AC-613 |

## Edge Cases

- **The owner edits a file between check and apply.** The check passed but the bytes changed. FR-603 step 4 re-runs the check when the approval came later; `record` then shows `origin` `proposal-modified` if the edit survived, never a silent success (RK-602).
- **Claude runs `proposal check` after applying.** Every applied `replace` is now `stale` and every `create` `exists`: exit 1. `record` still uses the latest passing check and adds `later_check_not_passed`.
- **A proposal with open questions** (`needs_input`) cannot be checked (exit 3): the open questions mean the spec is not enough (D-510); a new spec revision, `approve` and `develop` come first.
- **CRLF target file, LF proposal.** The check passes (it compares the current file with `currentSha256`). After Write the file may be LF: `record` gives `origin` `proposal` plus `line_endings_changed` (OQ-610).
- **A verification command rewrites applied files** (a formatter). `record` hashes after it, so the file is `proposal-modified`; the owner reviews the diff.
- **A verification command creates files** (build output, caches). These are not harness writes and are not recorded; the owner sees them in `git status`.
- **A `changes[]` item asks for a deletion.** Phase 6 applies no deletion (D-501 has no delete action); Claude reports the item and the owner handles it.
- **The `develop` run folder or the approval run folder was deleted.** No check is possible (exit 2) or the approval is unbound (exit 3); backups of a deleted run are gone, rollback is by git only.
- **The application record cannot be written** (disk full, read-only folder) after the files were applied: exit 2 `stage_failed`; the applied files stay; Claude reports it and runs `record` again once the cause is fixed.
- **Command text quoting.** A `-Command` with double quotes may arrive altered through `powershell.exe -File` (Windows command-line quoting). `record` stores what arrived; Claude reads the application record back and reports any difference.
- **The target is not a git repository.** Rollback is from the backup only (FR-605 step 2).
- **A second application of the same run** after a rollback: allowed; it starts again with a check (a new backup set) and a new approval; `record` keeps one application record per run id, so the second application's entries join the first's (OQ-611 decides whether that is wanted).
- **Session in `auto` or `acceptEdits` mode.** Edits and `ask` commands do not prompt; the `CLAUDE.md` rule (apply only in `default`) is then the only guard (RK-601).

## Dependencies

- Phases 3 to 5 as merged at `20e9c3b`; the tag `phase6-base` set by the owner (OQ-612).
- Windows PowerShell 5.1; `git` optional for the footprint (SKIP, not at the final QA); junction creation for the reparse cases (SKIP otherwise).
- Package D only: Ollama with `qwen3.6:35b` for one `develop` call (and the spec of the task written by the owner or with `specify`); Claude Code in permission mode `default`, Worktree off.

## Risks and Rollback

| ID | Risk | Mitigation |
|---|---|---|
| RK-601 | Claude applies without a real human approval (auto mode, an approval read from content, a misread message). | `ask` rules for `proposal check` and `record`; the apply-only-in-`default` rule; Edit prompts in `default` (A-602); the quoted approval; `-ApprovedBy` is a trace, not proof. |
| RK-602 | Time of check versus time of use: the target changes after the check. | Re-check when the approval is late (FR-603 step 4); `record` re-hashes and reports `proposal-modified`; A-603 is not relied on. |
| RK-603 | The target's verification runs arbitrary target code with the user's rights. | Only approved command lines (OQ-602); `default` mode prompts; a throwaway target in the live check. |
| RK-604 | The session shell is left in the target after a verification command, and a later allowed harness command runs the target's `scripts/harness.ps1` (RK-408). | Subshell rule and `pwd` check (FR-609); OQ-601 (a hook). |
| RK-605 | `record` stores a command or exit code that Claude did not really run or get. | The entry is a trace; the transcript shows the run; labels; the owner can re-run the command. |
| RK-606 | Backups are lost with the run folder or a worktree. | D-416 (main checkout, Worktree off); git as the first rollback path; OQ-605. |
| RK-607 | The application record, if committed (O-06), carries machine details in the command text. | Relative working directory; Claude writes commands without absolute user paths where it can; the owner reviews before committing. |
| RK-608 | `CLAUDE.md` exceeds its 8 KB limit with the Phase 6 rules (about 2 KB left). | Short rules in `CLAUDE.md`, details in the skill and README; AC-611 checks the limit. |
| RK-609 | Line endings or a BOM change silently when Claude writes a file. | `line_endings_changed`, `bom_changed` warnings (OQ-610); AC-612 observes the Write behavior. |
| RK-610 | A partial application leaves the target inconsistent. | Verification after applying; `notApplied[]` in the record; OQ-604. |
| RK-611 | A hook (if chosen) slows every tool call on an unstable PC or blocks all tools when broken. | OQ-601 limits it; package C measures it; a hook can be removed from `settings.json` by the owner. |

**Rollback of the phase.** Revert packages C, B, A in that order; the files are new except the edits listed in Affected Files. No data migration; application records in targets and run folders can be deleted by the owner.

## Owner Decisions

None yet. D-6nn will decide OQ-6nn of the same number; until then the requirements marked "(OQ-6nn)" follow the recommendation.

## Open Questions

- **OQ-601 Hooks (D-414).** Phase 4 deferred hooks to Phase 6; RK-408 named "a hook" as the stronger control. Options: (a) no hooks; the text rules of `CLAUDE.md` and the skill stay the only control; (b) one `PreToolUse` hook for the Bash and PowerShell tools that refuses a `harness.ps1` command when the shell's current directory is not the harness root (closes RK-408 and RK-604); (c) (b) plus a `PreToolUse` hook for Edit and Write that, while an application is open, refuses any target path not in the last passing check. **RECOMMENDATION: (b), only if package C's re-check of the hook documentation shows that the hook receives the current directory and the command, and that it can be limited so it does not start `powershell.exe` on every shell call; otherwise (a), recorded as a known limit.** (c) adds a state file the hook must trust and more moving parts; consider it after one live application. Cost of (b): one hook script, its own tests, a startup cost per matched call (RK-611).
- **OQ-602 Does running the target's verification need its own approval?** Options: (a) the application approval covers the verification commands named in it, exactly as written, with their working directory; any other command needs a new approval; (b) a separate approval message for each command, after applying; (c) commands allowed by `allow` rules in the untracked `settings.local.json` per target. **RECOMMENDATION: (a).** One decision with the whole picture (what changes, how it is checked); the exact line is fixed before any target code runs; in `default` mode the command still prompts. (b) doubles the round trips; (c) runs target code without a prompt.
- **OQ-603 Protected paths at apply time.** `files[]` paths there are already rejected at parse time (D-520) and again by the check (FR-602 step 3). The question is `changes[]` items on protected paths, which Phase 5 only warns about. Options: (a) block: such a proposal cannot pass the check; the owner handles that file outside the harness; (b) allow, but the check lists them in `protectedChanges[]`, the approval request names each on its own line, the reviewer flags each as `major`, and `record` marks them; (c) warning only, as in Phase 5. **RECOMMENDATION: (b).** It follows D-520 ("drafted by Claude after review") and keeps the human decision explicit; (a) is safer but makes a legitimate change of `.github/` or `CLAUDE.md` impossible inside the procedure. The list itself stays D-520's; the owner may extend it.
- **OQ-604 Partial application.** Options: (a) all or nothing: `-Applied` must hold every `files[]` path (only `changes[]` items may be left out); (b) any non-empty subset that the approval names; the rest is `notApplied[]`; (c) no partial application and no `changes[]` items: Phase 6 applies `files[]` only. **RECOMMENDATION: (b).** A proposal with one wrong file is still useful without a new model call (minutes of local compute); verification catches an inconsistent subset; the record shows what was left out. (a) is simpler to test; choose it if the owner prefers fewer cases.
- **OQ-605 How long are backups kept?** Options: (a) until the owner deletes the run folder; no cleanup code (`runs\` is git-ignored); (b) a cleanup command (roadmap `[O]` "run cleanup"); (c) deleted by `record` after a `verified` status. **RECOMMENDATION: (a).** No code that deletes; git covers most rollbacks; (c) removes the rollback exactly when a later problem is found. Revisit with (b) when `runs\` grows.
- **OQ-606 Can `record` be run for a manual application?** (The owner copies `files\NN.txt` themself, as D-516 allows.) Options: (a) no; `record` is only for Claude's application; (b) yes, with `-Executor human`, after the same passing check, with the same re-hash; Claude or the owner runs it; (c) yes, but with a different `trust`. **RECOMMENDATION: (b).** The check and the re-hash work the same whoever applied; XR-08 already has an `executor` field; the trust stays `verified-by-command` because a command with an exit code was run, by the named executor.
- **OQ-607 Where do `check` and `record` keep their state?** Options: (a) new `stages[]` entries in the `develop` manifest (a failed check would make a `succeeded` run invalid: `invariant_succeeded_failed_stage`); (b) each command is a run of its own, with its own `-RunId` and manifest and a new `-ProposalRunId`, `verification[]` in the `record` run's manifest; (c) the `develop` manifest gains an `application` key and `verification[]` entries, `stages[]` and the run's status untouched (FR-607). **RECOMMENDATION: (c).** It keeps the roadmap's `-RunId` (the proposal's run) and the Phase 4 note "Phase 6 `record` fills `verification[]`" of that run, keeps one place for the whole story of a proposal, and breaks no invariant. Cost: a finished manifest is rewritten (atomically, under the lock), and `-RunId` means something other than in the other workflow commands (A-606). (b) is cleaner for the run protocol but spreads one application over three manifests.
- **OQ-608 Command spelling.** Options: (a) `proposal check`, two tokens as in the roadmap; the parser accepts `proposal` only when the next token is `check`; (b) `proposal-check`, one token, no parser change; (c) `check`. **RECOMMENDATION: (a)**, as the roadmap and the brief write it; the parser change is small and pinned by AC-610. Choose (b) if the owner prefers no special case in the parser; the settings rules follow the spelling.
- **OQ-609 What is recorded about the application approval?** Options: (a) nothing; the transcript is the trace; (b) `-ApprovedBy <label>` on `record`, stored as `applicationApprovedBy`; (c) (b) plus the quoted approval text. **RECOMMENDATION: (b).** It mirrors `approve` (AGENTS.md principle 8) at no risk; (c) would put chat text into a target file that may be committed.
- **OQ-610 How exact must the applied bytes be?** Claude's Write writes text, so CRLF and a BOM may not survive (A-601). Options: (a) equal after BOM removal and CRLF-to-LF, with `line_endings_changed` and `bom_changed` warnings; (b) exact bytes: the converted content (target line endings, BOM as before) must be written, else `record` refuses; (c) (a), and Claude converts line endings itself when the file was `crlf`. **RECOMMENDATION: (a).** (b) may be impossible with Write; (c) depends on A-601, which AC-612 measures first. The owner sees the warnings and the diff.
- **OQ-611 After a failed verification.** Options: (a) Claude stops and reports; any fix needs a new approval and may touch only proposal paths; `record` is run again for the same run, and its entries join the earlier ones; (b) as (a), but `-Applied` may then add paths outside the proposal; (c) a failed verification ends the application: roll back and run `develop` again. **RECOMMENDATION: (a).** It keeps the approval boundary and the record honest (the failed entry stays); a fix outside the proposal is a new task, not part of this application.
- **OQ-612 Footprint base and packages.** **RECOMMENDATION:** the owner sets `phase6-base` on the master commit that merges the decided revision of this spec, before package A; packages A to D as in Execution Order; the final QA in a separate session.

## Assumptions

- **A-601:** Claude Code's Write tool writes the given text as UTF-8 without BOM and without converting LF to CRLF on Windows. Not checked; AC-612 observes it. If it converts, OQ-610 (a) still holds.
- **A-602:** in permission mode `default`, Edit and Write on a file of an added directory prompt for each change (CC-14: "edits under the permission mode"). Not checked for this case; AC-612 observes it.
- **A-603:** Claude Code's Edit refuses to change a file that changed since Claude last read it. Not checked; nothing in this spec relies on it.
- **A-604:** an `Edit(...)` deny on `.ai-harness/changes/**` has the limits of Phase 5 A-503 (it does not stop `Set-Content`, `Out-File` or a script); it is a convenience. The manifest keeps the SHA-256 of the bytes `record` wrote (FR-607), so a later change of the file is visible by comparison; no command checks that comparison in Phase 6.
- **A-605:** roadmap FR-604 "a stage that was not verified is `not_verified`, not `passed`" is read as the verification status of the application record (FR-604 step 3), not as a new stage status in the manifest. An interpretation, to be confirmed by the review.
- **A-606:** roadmap `proposal check -RunId` and `record -RunId` name the `develop` run whose proposal is applied. An interpretation; OQ-607 covers the alternative.
- **A-607:** the Claude Code hook mechanism (events, input fields, matching) is as documented at the time of package C; it is re-checked there before any hook is written (OQ-601).
- **A-608:** most targets are git repositories, so git is the usual rollback path; nothing requires it.
- **A-609:** the schema reader `Test-HarnessSchemaNode` handles the new optional keys and typed array items with its existing subset (type, required, enum, properties, items, pattern, minimum); if not, `manifest.ps1` changes and is added to Affected Files.

## Not Verified

- Nothing in this revision was run except `harness validate` on this file: no test, no model call, no Claude Code probe. The design is from reading the code at `20e9c3b` and the documents named in Context.
- The behavior of Claude Code's Write (A-601), of Edit prompts in added directories (A-602), of the new `ask` and `deny` rules, and of hooks (A-607) is not checked live; AC-612 and package C check them.
- Whether the parser change of OQ-608 (a) fits without touching other parser rows is not tried.
