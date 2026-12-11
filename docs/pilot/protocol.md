# Pilot protocol

Phase 8 (FR-813, D-812). How the owner's pilot, and later projects, produce evidence that can be compared: what a complete workflow is, what each workflow records, how a failure is reported, and which runs count for the promotion criteria of FR-405. The harness stays project-agnostic: this file names no project, client or business, and neither does the report.

Companion file: `docs/pilot/report-template.md` (one row per workflow). The promotion evidence it follows is the README's "Promotion to a user-level skill".

## What counts

* **Only runs on real projects count for FR-405** (D-812): the owner's pilot project and a second real project. The throwaway targets of the Phase 8 live checks and every test target do not count, even when they ran a complete workflow.
* **The criteria** (README, "Promotion to a user-level skill"): at least 3 complete workflows on at least 2 real projects; at least 1 failure that the skill reported correctly (exit code, category and message as recorded); no write outside the folders the harness may write; and the owner's explicit approval.
* **There is no promotion before or during the pilot.** The promotion is a separate owner decision, taken after the pilot from the finished report. This protocol never promotes anything and neither does the report.

## A complete workflow

A workflow is complete when every step below ran in this order on one real project and left its record:

1. **Spec.** `specify` (and `review` and `revise` as needed), or a spec the owner wrote by hand in `<target>\.ai-harness\specs\`. A local or remote PASS verifies nothing: the owner reads the spec.
2. **`approve`** of the spec revision the owner read, on the owner's own message (quoted).
3. **`develop`** from the approved spec. The proposal in `runs\<id>\proposal\` is an `[UNTRUSTED DRAFT]`.
4. **`proposal check`**, first the preview, then `-Verify` directly before the apply, with exit 0.
5. **The apply**, only the paths the owner approved for that `develop` run id, in permission mode `default`.
6. **`record`**, with one verification entry (`-CommandFile` or `-Command` with `-ExitCode`) or with `-NotVerified`. A `record` exit 0 reports what the executor said; it is not a test run. `record -NotVerified` exits 3 (`needs_human_input`, message "application not verified") by design: the application is recorded as not verified. That exit 3 is the expected result of a workflow recorded with `-NotVerified`, not a failure of the workflow; report it as recorded.

A run that stops earlier is not a complete workflow. It is still recorded, as a failure or an incomplete row, and it is never left out.

## What each workflow records

One row per workflow in the report. Fill it from the files the harness wrote, never from memory.

| Item | Where it comes from |
|---|---|
| Target label | A short label the owner picks per project (for example `project-1`, `project-2`). Never a client name, a business name or a path. |
| Run ids | The `RUN_ID` of every command of the workflow. For `proposal check` and `record` the id is the one of the `develop` run. |
| Exit code, category, message | The command's exit code and, on a failure, `ERROR: <category>: <text>`, exactly as `status -RunId <id> -Json` or `runs\<id>\manifest.json` records them. |
| Warnings | Every warning of the manifest, as recorded (for example `dependency_file_changed`, `build_config_changed`, `prompt_truncated_suspected`). |
| Local or remote | Whether any step ran on a remote provider (the manifest's step records). A remote step needs the opt-in file; nothing about it is copied into the report. |
| Share of the proposal changed | Of the files of `proposal.json`: how many were applied as proposed, how many Claude or the owner edited before the apply, how many were dropped, how many were added by hand. Optionally the changed lines of each edited file, counted with a read-only comparison of the proposed file and the applied file. State who made the change (Claude or the owner). |
| Time per stage | The `startedAtUtc` and `endedAtUtc` of each run's manifest, the `proposal check` and `record` timestamps in the application section, and the owner's own time for the spec and proposal review. Say which figures are the owner's estimate. |
| Verification | The approved line as recorded, the exit code given to `record`, or `-NotVerified` and why. The "test only" answer of the owner is recorded as given. |
| Footprint check | `git status --porcelain` of the target outside `.ai-harness\` and of the harness outside `runs\` and `logs\`, before the first command and after `record`. The harness part must be equal. The target part must differ exactly by the approved paths and nothing else. Anything else is a failure to report. |

## How a failure is reported

* Report the failure **exactly as recorded**: exit code, `error` category and message, and the warnings, copied from `status -RunId <id> -Json` or the manifest. Do not soften it, shorten it or reword it.
* Exit codes: 0 success; 1 workflow failure (validation or review failed, a conflict, a failed verification); 2 error (arguments, registry, provider, stage, artifact in use or present); 3 the validator needs human input (approval missing or stale, verification incomplete, or `record -NotVerified`); 4 unsupported stage; 5 spend limit reached.
* A failure with no manifest (it happened before the run was claimed) has only the `ERROR:` line: report that line.
* Say what the skill told the owner about it. A failure counts as "reported correctly" for FR-405 only when the skill's message carries the same exit code, category and message as the record.
* Then say what the owner did: retried with a new run id, changed the spec, did it by hand, or stopped. A failed run is never deleted from the report.
* Anything a model produced is an `[UNTRUSTED DRAFT]` in the report; a check Claude ran is labelled `[CHECKED: <command> -> exit <n>]`; "verified" appears only with that label.

## Before each session

Run this list before the first workflow command of a session. It comes from the lessons of the live checks.

1. **Ollama.** Ollama is running, then run `doctor` (read-only) and read its result. A model that is not installed or an unreachable server is a setup failure, not a pilot result.
2. **Context size through `openai-compatible`.** If a profile reaches Ollama through an `openai-compatible` provider, the environment variable `OLLAMA_CONTEXT_LENGTH` must be at least the profile's `contextWindow` (restart Ollama after setting it, and restart the desktop app to make it see a new variable). That type sends no context size, and Ollama otherwise cuts a longer prompt to its server default without an error.
3. **The `prompt_truncated_suspected` warning.** It means a provider step reported fewer than half the input tokens the harness estimated, so the model may have seen a cut prompt. The status does not change. Do not trust the output of that step: read the warning in the run's warnings, fix the cause (usually the item above, or a prompt larger than the real context), and rerun with a new run id. Report the run and the warning as recorded.
4. **Permission mode and Worktree.** The session's permission mode is `default` (the ask rules prompt only there; check it again when a prompt does not appear), and Worktree is off for any session that runs a workflow command, because `runs\` and `logs\` would be written inside a worktree and lost with it.
5. **The opt-in entry lists every part each remote step sends.** A remote step is refused before any request when a part of its prompt is not listed. The generator and the reviewer send different parts: the reviewer's prompt adds the part `specification`, which a generator-only entry lacks. Read each remote step's parts in the stage's request record, and have the owner list them all, with an expiry as short as the session. The session never reads the opt-in file or any key.
6. **The "test only" question.** Before the first apply, tell the owner what the approval request will ask: it asks about the **environment** the verification line runs in (test or sandbox services and credentials only, never a live key), not for data, a password or a key. Without the owner's explicit "test only" answer the workflow is recorded with `-NotVerified` and no line is run.
7. **Temporary `.ai/config.json` edits.** The owner makes every edit (profiles, providers, `spend`) and reverts it before any commit: check `git status --porcelain` of the harness for `.ai/config.json` at the end of the session. Claude never edits that file.
8. **Footprint baseline.** Take `git status --porcelain` of the target and of the harness now, before the first command, so the footprint check has its "before".

## Closing a session

* Fill the rows of the report template from the run files, then compare the footprint with the baseline.
* For a client's project, delete that project's run folders when the work ends, as the README's "Real projects" says; the report keeps only the target label and the recorded figures.
* Write nothing about the pilot in this protocol. The report is a separate file, and the promotion is the owner's decision after it.
