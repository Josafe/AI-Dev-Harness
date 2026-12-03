# AI Development Harness

Reusable AI-assisted software development environment.

## Purpose

This project provides a controlled environment for coordinating AI agents during software development.

It is designed around:

* Specification-Driven Development (SDD)
* Agent specialization
* Automated verification
* Git-based workflows
* Human approval
* Local and cloud AI models

## Architecture

The harness separates:

* orchestration
* specification
* architecture
* implementation
* testing
* review

The system is intentionally project-agnostic.

## Planned Components

* Agent definitions
* Shared development rules
* SDD workflows
* Agent orchestration
* Local model integration
* Cloud model integration
* Automated verification
* Git/GitHub integration

## Requirements

* Windows with Windows PowerShell 5.1 (`powershell.exe`, included in Windows). The scripts are written for it, and `scripts\test-all.ps1` stops if it is missing.
* Ollama, for agent runs and live test suites. The server URL and the models are set in `.ai/config.json`.

## Agents

Agent definitions are in `.ai/agents/`, and every agent follows `.ai/rules/agent-contract.md`. Run an agent from the repository root:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\run-agent.ps1 -Agent developer -Task "<task>"
```

`-Model` (or the `AI_HARNESS_MODEL` environment variable) overrides the model configured for the agent.

The `developer` agent (`.ai/agents/developer.md`) returns an implementation proposal: complete file contents, changes to existing files, assumptions, risks, open questions and suggested verification. It does not write files or run commands; the proposal must be reviewed and applied separately.

## Unified CLI

`scripts\harness.ps1` is one entry point over the specification workflow. It runs in Windows PowerShell 5.1 and parses its own arguments, so a bad input is always the same message and exit code. The legacy scripts (`specify.ps1`, `review-spec.ps1`, `revise-spec.ps1`, `run-agent.ps1`, `validate-spec.ps1`, `scan-repository.ps1`, `build-context.ps1`, `benchmark-models.ps1`) keep their parameters, exit codes and output files.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\harness.ps1 <command> [options]
```

An option is `-Name value` (the next element, whatever it starts with). `-Json`, `-Overwrite` and `-LoadCheck` are switches. Option names are case-insensitive and must be complete. An unknown command or option, an option of another command, a missing value or required option, a duplicate or a leftover word exits 2 with the first output line `ERROR: invalid_arguments: <text>`; no run directory and no manifest are created.

### Commands

| Command | Required | Optional | What it does |
|---|---|---|---|
| `specify` | `-TargetPath -Name`, one of `-Task` / `-TaskFile` | `-Mode -Include -Model -Profile -RunId -Overwrite -LoadCheck` | The `specify.ps1` workflow: spec, validation, review, up to three revisions. |
| `review` | `-TargetPath -Name`, one of `-Task` / `-TaskFile` | `-Revision -Mode -Model -Profile -RunId -Overwrite` | One review of `<Name>.md` (`-Revision 0`) or `<Name>.revised-vN.md`. |
| `revise` | `-TargetPath -Name -Revision`, one of `-Task` / `-TaskFile` | `-Mode -Model -Profile -RunId -Overwrite` | One revision (N at least 1) from revision N-1 and its review, then validation. |
| `scan` | `-TargetPath` | `-RunId` | Scans the target into `runs\<id>\inputs\scan.json`. |
| `context` | `-TargetPath -Include` | `-RunId` | Scan plus `build-context.ps1` into `runs\<id>\inputs\context.txt`. |
| `validate` | `-SpecFile` | `-Mode` | Runs `validate-spec.ps1`; no run is created. |
| `status` | `-RunId` | `-Json` | Prints one run: derived status, exit code, stages, warnings, error. |
| `list` | none | `-Last -Json` | Lists runs, newest first, with the derived status. |
| `stages` | none | `-Json` | Lists the commands and stages, with `supported`, the agent and a reason. |
| `config` | none | `-Agent -Model -Profile -Json` | Prints the resolved model settings of every agent file; sends no request. |
| `doctor` | none | `-Json -LoadCheck` | Checks the registry, the Ollama server and the installed models; prints free VRAM and `ollama ps` when available. |
| `approve` | `-TargetPath -Name -Revision -ApprovedBy` | `-Mode -RunId -Overwrite` | Records the human approval of one revision of a spec: `<target>\.ai-harness\approvals\<Name>.approval.json`. |
| `develop` | `-TargetPath -Name`, one of `-Task` / `-TaskFile` | `-Include -Model -Profile -RunId` | Asks the `developer` agent for a proposal for the approved spec; writes it under `runs\<id>\proposal\` only. See "Developer proposals". |
| `proposal check` | `-TargetPath -RunId` (the `develop` run) | `-Verify` or `-RestoredFrom` | Before an application: checks that the target files are still the ones the proposal was made for, stores the approved verification lines and backs the files up under `runs\<id>\backup\<n>\`. With `-RestoredFrom <n>`: confirms a rollback. See "Applying a proposal". |
| `record` | `-TargetPath -RunId -Applied -ApprovedBy`, and a command with `-ExitCode` (`-Command` or `-CommandFile`) or `-NotVerified` | `-WorkingDirectory -Executor` | After an application: writes `<target>\.ai-harness\changes\<RunId>.json` and the `verification[]` entries of the manifest. It stores what Claude reports and runs nothing. |
| `architecture`, `plan`, `qa`, `code-review` | none | `-TargetPath -RunId` | Unsupported: no local agent implements them (exit 4). |

Value rules:

* `-Mode` is `requirements`, `baseline` or `documentation` (default `requirements`). `-Revision` is a number (default 0 for `review`). `-Last` is a positive integer. `-Model` and `-Profile` cannot be used together.
* Exactly one of `-Task` (text) or `-TaskFile` (a UTF-8 file) is given.
* `-TargetPath` must be an existing folder that is not a reparse point (junction or symbolic link) and does not equal or contain the harness root. Relative paths are resolved against the PowerShell location, 8.3 short names are expanded.
* `-Name` starts with a letter or digit and holds letters, digits, dots, underscores and hyphens. It is at most 64 characters (a longer name is `invalid_arguments`). It cannot end in `.review`, `.revised-v<number>` or a dot, cannot contain `.revised-v<number>.`, and the text before the first dot is not a Windows device name (`CON`, `NUL`, `COM1`, ...; `con` and `nul.txt` are refused, `console` and `com1x` are accepted).
* `-RunId` is 1 to 64 characters, starts with a letter or digit and holds letters, digits, `_`, `-` and dots (not a trailing dot); the text before the first dot is not a device name. For `proposal check` and `record` it names the existing `develop` run, not a new run.

### Exit codes, categories and output lines

| Exit code | Meaning |
|---|---|
| 0 | Success. |
| 1 | The workflow failed: a validation failed, a review verdict is FAIL, or the review still fails after the third revision. |
| 2 | Error: invalid arguments, an unreadable registry, an unreachable server, a stage that failed, an artifact in use or already present. |
| 3 | The validator needs human input. |
| 4 | Unsupported stage. |

`manifest.exitCode` equals the process exit code. A failure has one category in `error.category`: `invalid_arguments`, `registry_invalid`, `agent_not_found`, `ollama_unreachable`, `model_not_installed`, `model_load_failed`, `context_budget_exceeded`, `context_invalid`, `timeout`, `http_error`, `empty_output`, `invalid_output_format`, `validation_failed`, `review_failed`, `max_revisions_reached`, `needs_human_input`, `unsupported_stage`, `artifact_exists`, `artifact_in_use`, `stage_failed` or `internal_error`.

A command that makes a run (`specify`, `review`, `revise`, `scan`, `context`, `approve`, `develop` and the four unsupported commands) prints:

* `RUN_ID: <id>` as its first line, once the arguments are valid and the run directory is claimed;
* `ERROR: <category>: <text>` just before the last line, only when the exit code is not 0;
* `MANIFEST: <absolute path of manifest.json>` as its last line, on success and on every failure after the claim.

A failure before the claim (a bad argument, a taken `-RunId`) prints only the `ERROR:` line. `status`, `list`, `stages`, `config` and `doctor` with `-Json` print exactly one JSON line on success; on a failure they print one `ERROR: <token>: <text>` line, never JSON, and exit 2. `doctor` exits 0 when everything is well, 1 when a model is missing or fails the load check, 2 for an invalid registry or an unreachable server.

### Unattended use

`harness.ps1` never prompts and never reads standard input, so it is safe to start from a script, a scheduler or a background task. It is one short foreground process; there is no job, queue or `cancel` command. A run that is killed is started again.

### Where files go

```text
<target>\.ai-harness\specs\   <Name>.md, <Name>.review.md, <Name>.revised-vN.md, <Name>.revised-vN.review.md
<harness>\runs\<id>\          .claim, manifest.json, inputs\task.md, inputs\scan.json, inputs\context.txt, replaced\
<harness>\logs\               model-calls.jsonl, model-calls.csv
```

* The run id is `-RunId`, else a valid `AI_HARNESS_RUN_ID`, else `<UTC yyyyMMddTHHmmssZ>-<8 hex>`. If the directory of an `AI_HARNESS_RUN_ID` already exists, a 4-hex suffix is added and the run records the warning `run_id_env_reused`. The CLI sets `AI_HARNESS_RUN_ID` to the final id while it runs, so the `run_id` column of the telemetry equals the run id, and restores the old value afterwards.
* `manifest.json` is rewritten atomically at every stage event, so it can be read while the run is still going. It holds the status, the stages with their hashes, warnings and errors, the artifacts and the hashes of the task and the configuration. The task text is stored only in `inputs\task.md`, not in the manifest or the telemetry.
* A command changes nothing in the target outside `.ai-harness\`, and nothing in the harness root outside `runs\<id>\` and `logs\`. `status`, `list`, `stages`, `config`, `doctor` (without `-LoadCheck`) and `validate` change no file. The legacy `specify.ps1` still writes to `<harness>\specs\` and `logs\` only.
* `runs\` is listed in `.gitignore`.

### Existing specifications and `-Overwrite`

`specify` stops with `artifact_exists` (exit 2, no model call) when `<Name>.md`, `.review.md`, `.revised-vN.md` or `.revised-vN.review.md` already exists in `<target>\.ai-harness\specs\`. With `-Overwrite` the whole family is first moved to `runs\<id>\replaced\` and listed in the manifest with the role `replaced`. `review` and `revise` stop the same way when their output file exists; with `-Overwrite` only that file is moved. A missing input file of `review` or `revise` is `invalid_arguments`.

### `status` and `list`

`status -RunId <id>` and `list [-Last N]` read the manifests and write nothing. A manifest that is recorded as `running` is reported as `abandoned` when its process no longer exists (or its start time differs by more than 2 seconds from the recorded one). A manifest that cannot be read or does not match the schema is listed as `unreadable` by `list` and is `manifest_invalid` for `status`. If the start time of the recorded process cannot be read (another user's process), the run stays `running` and `status` prints `liveness_unverified: true` (`-Json`: `"livenessUnverified": true`). An unknown run id is `invalid_arguments`.

### Concurrent runs and the artifact lock

* `specify`, `review`, `revise`, `approve`, `develop`, `proposal check` and `record` take a lock on the specification name in the target (a named mutex derived from the resolved target path and the name, so relative, absolute, trailing-backslash and 8.3 spellings give the same lock). If another run holds it, the command exits 2 with `artifact_in_use` and touches nothing. The lock is released when the process ends, also when it is killed. `scan`, `context` and the read-only commands take no lock.
* When a run starts while another run recorded as `running`, with a live process and the same Ollama URL, exists (the 50 newest run folders are checked), the new run records the warning `concurrent_run_detected`. Nothing is queued or refused.
* The telemetry files are appended under a named mutex, so concurrent runs do not interleave records.

### Repository context: `-Include`

`specify -Include "<paths>"` and `context -Include "<paths>"` add files of the target to the prompts of the spec agent, the reviewer and the reviser. The `scan` and `context` stages run first, then the file `runs\<id>\inputs\context.txt` is passed to each agent stage, and the manifest records its hash and the path, SHA-256 and size of each file.

* `-Include` is ONE string: relative paths separated by commas, relative to `-TargetPath`. Entries are not trimmed (`a.md, b.md` is rejected because ` b.md` is not a file of the scan). A comma cannot be part of a path. An empty entry (a leading, trailing or doubled comma) is refused.
* The rules of `build-context.ps1` decide: no absolute, drive-qualified or rooted path, no `..`, no duplicates, only files that the scan lists, no sensitive names (such as `.env` or `.pem`), only the allowed extensions, no reparse points, at most 24000 characters in total and 20000 bytes per file. Any rejection is `context_invalid` (exit 2) and no model is called.
* The scan leaves out a top-level `.ai-harness\` folder (a folder of that name deeper in the tree is still scanned). A target that equals or contains the harness root is refused, so `runs\` is never scanned.
* Without `-Include` no context stage runs and the prompts are the ones of the legacy scripts.

### Developer proposals

`develop` turns an approved specification into a proposal: the answer of the `developer` agent, parsed and checked, never applied by the harness (applying is the procedure in "Applying a proposal"). It is an untrusted draft.

1. A human approves one revision: `approve -TargetPath <t> -Name <n> -Revision <N> -ApprovedBy <label>`. This writes the approval record (the SHA-256 of that revision file) and needs `validate-spec.ps1` to pass; an existing record is `artifact_exists` unless `-Overwrite`.
2. `develop -TargetPath <t> -Name <n> -Task <text>` first checks the record (`approval-check`): it exists, matches the file's current hash and was written by an `approve` run of this harness. A missing, stale or unbound record is `needs_human_input` (exit 3) before any model call. Then it runs `develop-generate` (the agent; the request is refused before sending when the prompt does not fit the context window) and `proposal-parse`.
3. Outcome of `proposal-parse`: parse errors exit 1 (`invalid_output_format`); validation errors exit 1 (`validation_failed`); open questions exit 3 (`needs_human_input`); otherwise exit 0.

The proposal is in `runs\<id>\proposal\`: `raw.md` (the answer), `proposal.json` (status `valid`, `invalid` or `needs_input`, the files with content and SHA-256, changes, assumptions, risks, open questions, suggested verification, errors) and `files\NN.txt` (one file per proposed file). `develop` writes nothing in the target, and nothing in this folder is run: suggested verification is stored as text with `executed: false`. A proposal has at most 5 files; a path outside the target, a protected tooling path (such as `.claude` or `AGENTS.md`), a placeholder line or a stale file is a validation error.

### Applying a proposal

Phase 6. The harness never applies a change, never runs a command of the target and never runs git. Claude Code applies a `valid` proposal with its own Edit and Write tools, only with your approval each time (nothing is pre-authorized), in a session in permission mode `default`, started from the main checkout with Worktree off. The steps (the skill `/harness` has the detail):

1. **Preview check.** `proposal check -TargetPath <t> -RunId <develop run id>`: exit 0 means no conflict (`stale`, `missing`, `exists`, `path_rule`, `backup_too_large`, ...). On exit 1 nothing is applied; the remedy is a new `develop` run.
2. **Reviews and approval.** Claude reviews the proposal and the check result, and `harness-reviewer` does too. Claude then asks in one message: run id, permission mode (you confirm `default`), every file with its action (all or nothing), the change items it will implement and the protected ones it will not, and the exact verification lines. Your own message approves that run id.
3. **The check that counts.** Directly before the first Write, `proposal check ... -Verify <file>` (one `<working directory>|<command>` line per approved command, at most 10) stores the lines and makes the backup set.
4. **Apply and verify.** Claude writes the approved paths and runs only the approved lines, each in a subshell so the shell stays in the harness root.
5. **Record.** `record -TargetPath <t> -RunId <develop run id> -Applied <paths> -ApprovedBy <label>` once per command (`-Command` or `-CommandFile`, with `-ExitCode`), or once with `-NotVerified`. The record `<target>\.ai-harness\changes\<RunId>.json` keeps what was applied, what was not (protected change items are never applied) and the verification entries, with the basis `reported-by-executor`: a `record` exit 0 is not a verified test run.

Exit codes of both commands: 0 success; 1 a conflict (`proposal check`) or a failed verification (`record`); 2 error (arguments, a changed proposal, a failed backup or write, a lock held); 3 human input needed (approval missing or stale, verification incomplete or `-NotVerified`).

Backups are in `runs\<id>\backup\<n>\` (`F<NN>.bin` per file, `C<NN>.bin` per change item, `index.json` with the paths and SHA-256) and stay until you delete the run folder. `runs\` is not tracked by git.

**Rollback.** No harness command restores anything. In this order: (1) with git, you run `git status` and `git diff` and restore with `git restore -- <path>`, or delete created files; Claude runs only read-only git commands. `git status` is the only full view of the target: `record` sees only the proposal's paths. (2) From the backup: copy each `backupFile` of `index.json` over its path (`Copy-Item -LiteralPath`), and delete each path with `existed` false. (3) Confirm with `proposal check -TargetPath <t> -RunId <develop run id> -RestoredFrom <n>`: exit 0 means every path of that set has its old SHA-256 and every created file is gone; it says nothing about other files.

### Retention of `runs\`

Nothing deletes `runs\`. Each run folder keeps its task text in `inputs\task.md`, and the manifests hold absolute paths of your machine. Delete old run folders yourself when you no longer need them, and do not share or commit them (they are ignored by Git).

## Claude Code

Claude Code orchestrates the harness: it selects the context, runs the CLI, reads the manifest, reviews the output and reports it. The local Ollama agents only return text. Everything they produce, and every piece of target content Claude quotes, is an untrusted draft.

Four files configure it:

| File | Purpose |
|---|---|
| `CLAUDE.md` | Rules loaded in every session of the harness (it imports `AGENTS.md`). |
| `.claude/settings.json` | Permission rules: allow, ask, deny. |
| `.claude/skills/harness/SKILL.md` | The `/harness` skill: the specification workflow in eight steps. |
| `.claude/agents/harness-reviewer.md` | The `harness-reviewer` subagent: an independent, read-only review (Read, Grep, Glob; model Sonnet). |

### Starting a session

The files are active only in a session that starts in the harness root (or a worktree of it). The target is added as a directory and reaches the CLI as `-TargetPath <absolute path>`. Do not start in the target and add the harness: the harness settings and `CLAUDE.md` would not load.

* **CLI:** run `claude --add-dir <target>` in the harness root. Claude Code then loads the target's skills and subagents (untrusted; the skill lists them) but not its `CLAUDE.md` or its permission rules. For a target whose `.claude/` content you do not trust, put the target in `permissions.additionalDirectories` of the untracked `.claude/settings.local.json` instead: it gets file access and loads no configuration.
* **Desktop app (Code tab):** create a local session on the harness folder, then add the target with "+" next to the prompt box, then "Add folder". Keep Worktree off for any session that runs `specify`, `review`, `revise`, `scan`, `context`, `approve`, `develop`, `proposal check` or `record`: in a worktree, `runs\` (with the backups) and `logs\` are written inside the worktree and lost when it is removed (D-416). Worktree on is fine for sessions that only edit the harness. For an untrusted target, use `permissions.additionalDirectories` as in the CLI.

Every harness command runs from the harness root, in this one spelling (forward slashes, so it works from Bash and from PowerShell). Claude never changes the shell's directory before one:

```text
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/harness.ps1 <command> [options]
```

### The `/harness` skill

`/harness <task text>` is started only by you (`disable-model-invocation: true`). It follows eight steps: **Clarify**, **Select context**, **Run**, **Read the manifest**, **Review**, **Report**, **Verify**, **Ask**. Long stages (`specify`, `review`, `revise`) run in the background with a `-RunId` that Claude chooses, so the manifest path is known before the end. The same eight steps run the developer proposal workflow (`approve`, `develop`): Claude checks the approval record, runs `develop` in the background, reviews `proposal.json` and the files, and reports the status and error codes. It runs `approve` only when your own message approves that spec name and revision. Applying a proposal follows the section "Applying a proposal" and needs your approval each time: the skill asks before any edit, before applying anything and before another workflow run. While it is active, Edit, Write and NotebookEdit are removed until your next message; the text of step 8 is the control for the rest of the workflow.

### Permissions

Each command rule exists for the Bash tool and for the PowerShell tool.

| Decision | Rules |
|---|---|
| allow (no prompt) | `status`, `list`, `stages`, `config`, `validate`, `doctor`, `doctor -Json` |
| ask | `specify`, `review`, `revise`, `scan`, `context`, `architecture`, `plan`, `qa`, `code-review`, `develop`, `approve`, `proposal check`, `record`; `git push` |
| deny | reading `.env*`, `*.pem`, `*.key`, `.credentials.json`, `*.p12`, `*.pfx`, `*.ppk`, `id_rsa*`, `id_ed25519*`, `credentials`, `credentials.*`, `secrets`, `secrets.*`, `.npmrc`, `.pypirc`, `.netrc` (as `**/` and `//**/`); editing `runs/`, `logs/`, `.ai-harness/approvals/` and `.ai-harness/changes/` (Claude's own file tools cannot write an approval or an application record) |

The ask rules give a prompt only in permission mode `default`; in `auto` a classifier decides and no prompt appears. Workflow runs that need the prompts must use `default` (CLI: `--permission-mode default`; desktop app: the mode picker).

A `PreToolUse` hook (`scripts/hooks/check-harness-cwd.ps1`, entry `hooks` in `.claude/settings.json`) refuses a Bash or PowerShell command that names `harness.ps1` when the shell is not in the harness root, or when the command changes the directory first (D-601, RK-408). The root of a git worktree of the same repository (same `git rev-parse --git-common-dir`) counts as the harness root, because a desktop-app worktree session has `CLAUDE_PROJECT_DIR` set to the main checkout; a target is another repository and stays refused, and if git is missing or fails the refusal stands. The `if` filter of the entry starts the hook only for such commands. It is a second line: it reads the command text only, and it lets the call through when it cannot judge (no input, no directory).

`doctor -LoadCheck` prompts, because it loads models. Deny rules are a second line of defense, not a boundary: the text of `CLAUDE.md` and of the skill is the first.

What is known about the allow rules, by source (Claude Code 2.1.333; details in the Phase 4 spec, CC-09, CC-10 and the follow-up report `docs/audits/2026-12-02-phase4-followups.md`):

* **Observed live:** a read-only command with a redirection (`> out.txt`) prompts; `$(...)` in an argument prompts in the Bash tool; in the PowerShell tool every `powershell.exe ... harness.ps1` command prompts, even an allowed one, because a nested PowerShell process cannot be validated. So run harness commands with the Bash tool when it is available (QA-07).
* **Documented:** a compound command is split on `;` and `|`, and every part must be allowed.
* **Everything else** (for example a backtick) is only the offline checker's conservative model: it never gives allow to a command with `>`, `<`, `$(`, `@(`, a backtick or `;`.

### Labels and "verified"

| Label | Applies to |
|---|---|
| `[UNTRUSTED DRAFT]` | Text a local model produced (spec, review, revision, a PASS or FAIL verdict) and quoted target content. |
| `[CHECKED: <command> -> exit <n>]` | A deterministic harness command Claude ran in the session, stating only what it checks. |
| `[CLAUDE REVIEW]` / `[HARNESS-REVIEWER]` | Claude's own review and the subagent's: opinions, not verification. |

"Verified" appears only with a `[CHECKED: ...]` label. A local review PASS or an exit 0 of `specify` does not verify a spec's content.

### Promotion to a user-level skill

Phase 4 does not promote the skill to `~/.claude/skills/`. The promotion needs at least 3 complete workflows on at least 2 target projects, at least 1 failure that the skill reported correctly (exit code, category and message as recorded), no write outside the folders the harness may write, and the owner's explicit approval. The evidence is a report `docs/audits/<date>-phase4-promotion.md` with one row per workflow: run id, target (a short label, not a path), command, exit code, the skill's report of a failure, and the footprint check (`git status --porcelain` of the target outside `.ai-harness\` and of the harness outside `runs\` and `logs\`, equal before and after).

### Offline checker

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\test-claude-integration.ps1
```

It checks the four files without Claude Code, network or Ollama: the frontmatter, the skill's steps and commands, the subagent's tool list, the permission decisions (with a model of the documented matching rules, not Claude Code itself), the README section, and the Phase 4 footprint against the tag `phase4-base`. `scripts\test-all.ps1` runs it too. The live checks (what Claude Code really allows and loads) are manual.

## Usage report

`scripts\usage-report.ps1` answers one question: how much of the work do the local Ollama models do, compared with Claude Code, in tokens and at cloud prices? It only reads local files, changes nothing, uses no network and prints counts, model names, dates, versions, session ids, run ids and short project labels, never message content, a working directory, a branch or a path. The only other program it runs is the read-only `git` of `-ByPhase`. Specification: `specs/harness-usage-report.md`.

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\usage-report.ps1
```

| Option | Meaning |
|---|---|
| `-Since`, `-Until` | UTC date (`2026-03-01`) or time (`2026-03-01T12:00:00Z`). `-Since` is inclusive, `-Until` exclusive. Default: all time. |
| `-GroupBy day\|week\|month` | One block per UTC period; a week starts on Monday. Default `none`. |
| `-ByPhase` | One block per phase of the config (below). With `-GroupBy`, the phases win. |
| `-BySession` | One row per Claude session id and kind (main or subagent) and one per local run id: a short id, the project label (`harness`, `worktree:<name>`) and counts and cost only. The text shows the 20 most expensive per source; `-Json` has all. |
| `-IncludeProject <path>` | Add the Claude transcripts of another project (repeatable). By default only the harness and its worktrees are read. |
| `-Json`, `-OutFile <path>` | One JSON document instead of text; write it to a new file under `runs\` (never overwrites). |
| `-HarnessRoot`, `-ClaudeDir`, `-Config` | Other root, transcripts folder or config. |

Run it from the main checkout: the local model logs live in `logs\model-calls.jsonl` of each checkout, and a worktree has its own `logs\` (and none after it is removed), so a report from a worktree sees only that worktree's local calls. A record is de-duplicated first (one Claude message is written several times) and a window or period is decided by the time of its first record.

### What the shares mean

* **Share of output tokens** (headline): the new text each side wrote. Closest to "who did the work".
* **Share of cost** (headline): each kind of token times its price. Claude's cost is what its tokens would cost at API list price; the local figure is the same local tokens priced as the reference model (`referenceModel` in the config).
* **Share of all tokens**: shown, but not a headline. Claude re-reads its whole context every turn (cache reads), which dwarfs every other count, so this share mostly measures how long Claude's conversations are.

### Caveats

* It is a list price, not a bill: a subscription costs something else, and the local equivalent ignores quality (a small local model's token is not worth a large model's token). Nothing is said about electricity or your time.
* The phase windows are approximate: a git tag date is the day the tag was set, not the day the work was done, and work overlaps phases. Records before the first tag belong to the first phase, records after the last to `after:<last phase>`.
* Local numbers are lower bounds: logs of removed worktrees are lost, and Ollama may reuse its prompt cache (fewer input tokens counted).
* A price missing from the table is `n/a`, never 0, and its row is left out of the totals (the report counts them).

### Config and price table

`.ai\usage-report.json` is tracked and holds everything that is not code: `prices` (`source_url`, `retrieved`, `currency`, and `models[]` with `match`, an exact model name or a prefix ending in `*`, and per million tokens `input`, `output`, `cache_write_5m`, `cache_write_1h`, `cache_read`), `referenceModel` (an entry of `prices.models` that prices the local tokens), `phases[]` (ordered; `name` and a `tag`, or an `at` UTC time that overrides the tag), `excludeKeys` (Claude project folders that are never opened), `excludeLocalModels` and `knownVersions` (a transcript version outside the list is a warning, not an error).

To keep the prices right: open the pricing page named in `source_url`, copy the per-million-token rates of every model you use into `prices.models`, and set `prices.retrieved` to the day you read it. The report prints that source and date in its header. When a new model appears, a warning names it and its cost stays `n/a` until you add a row.

## Tests

Run all regression suites from the repository root:

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\test-all.ps1
```

* `scripts\test-all.ps1` runs every `scripts\test-*.ps1` suite in its own Windows PowerShell 5.1 process and fails any suite that modifies the repository.
* Suites that call a real model through Ollama are reported as `SKIPPED` unless you add `-IncludeLive`. With `-IncludeLive`, they fail if Ollama or the required model is unavailable.
* The exit code is 0 only when no suite failed and at least one passed. `STATUS: PASS WITH SKIPS` means that some tests were skipped and are not verified by that run.

## Status

Early development.

## License

All rights reserved. The repository is public for viewing only; using, copying, modifying or redistributing any part of it needs written permission. See [LICENSE](LICENSE).
