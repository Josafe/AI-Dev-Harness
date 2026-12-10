# Pilot report template

Copy this file to the report of a pilot (the place and name are the owner's choice) and fill one row per workflow, following `docs/pilot/protocol.md`. Only runs on real projects count for FR-405 (D-812). Use a short target label such as `project-1`; never a client name, a business name or a path. Quote exit codes, categories, messages and warnings exactly as recorded. Text a model produced is an `[UNTRUSTED DRAFT]`; a check Claude ran is `[CHECKED: <command> -> exit <n>]`.

The first columns are those of the README's promotion evidence ("Promotion to a user-level skill"); the later columns are the records of the protocol.

## Workflows

| # | Target label | Run ids | Command | Exit code | Complete? | Failure as recorded (exit code, category, message) | Skill's report of the failure | Footprint check | Remote steps | Warnings | Share of the proposal changed (files as proposed / edited / dropped / added by hand) | Who changed it (Claude or owner) | Time per stage | Verification (line, exit code, or `-NotVerified`) |
|---|---|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 1 | | | | | yes / no | | | harness equal: yes / no; target differs only by the approved paths: yes / no | none / yes | | | | | |
| 2 | | | | | | | | | | | | | | |
| 3 | | | | | | | | | | | | | | |

One row is one workflow. A workflow that failed before the end gets a row too, with Complete? `no`. A command with its own run id gets its own line in "Run ids" (`specify`, `approve`, `develop`, `proposal check`, `record`).

## Column notes

* **Command:** the harness command of the row, as typed, without the target path.
* **Complete?** `yes` only when `approve`, `develop`, `proposal check`, the apply and `record` all ran.
* **Failure as recorded:** copied from `status -RunId <id> -Json`, or the `ERROR:` line when there is no manifest. Empty when there was none.
* **Skill's report of the failure:** what the skill told the owner; correct only when it carries the same exit code, category and message as the record.
* **Footprint check:** `git status --porcelain` of the target outside `.ai-harness\` and of the harness outside `runs\` and `logs\`, before and after.
* **Time per stage:** from the manifests' timestamps, and the owner's own review time marked as an estimate.

## Summary for FR-405 (filled after the last row)

| Criterion | Value |
|---|---|
| Complete workflows on real projects (at least 3) | |
| Real projects (at least 2) | |
| Failures the skill reported correctly (at least 1) | |
| Writes outside the folders the harness may write (must be none) | |

The promotion is a separate decision of the owner, taken after the pilot. This report does not promote anything.
