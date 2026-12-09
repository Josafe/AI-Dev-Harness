# Specification

**Title:** Harness modernization, Phase 8: pilot readiness (making the harness safe and usable for a first real web project, while it stays project-agnostic)
**Status:** Revision 0 (2026-12-09), draft for the owner. Owner decisions OQ-801 to OQ-814 are open; nothing here is binding until the owner decides them and approves a Revision 1. One-page summary: `docs/audits/2026-12-09-phase8-options.md`.
**Revisions:** Revision 0 (this): the draft, written by a side session from the code at `cea7e69`, the roadmap, the Phase 7 spec's structure and the Phase 7 final QA.
**Applies to:** AI-Dev-Harness master `cea7e69` (Phase 7 packages A to F and the egress fix merged). The Phase 7 final QA (`docs/audits/2026-12-09-phase7-final-qa.md` on branch `claude/phase7-final-qa-8c67cf`, commit `00da0ec`) says READY for `phase7-done`; the tag does not exist yet. A Phase 7 polish branch is reported pending merge by the session that started this one; this draft did not read it.
**IDs:** `FR-8nn`, `NFR-8nn`, `AC-8nn`, `OQ-8nn` (open owner decisions; they become `D-8nn` in Revision 1), `RK-8nn`, `A-8nn`. XR-nn, O-nn, R-nn and Q-nn are `docs/roadmap/modernization-roadmap.md`; "Phase 4 FR-4nn" is `specs/harness-phase-4-claude-code-integration.md`; "Phase 5 FR-5nn" and "D-5nn" are `specs/harness-phase-5-developer-proposals.md`; "Phase 6 FR-6nn" and "D-6nn" are `specs/harness-phase-6-controlled-application.md`; "Phase 7 FR-7nn" and "D-7nn" are `specs/harness-phase-7-providers-and-escalation.md`; "M-n" and "m-n" are findings of the Phase 7 final QA.

**How to read the labels.** In this spec **FACT** means read in the code or files at `cea7e69` (or the run folders listed in Context) by this session; **USER** means asked for in the owner's brief for Phase 8; **PROJECT** means it follows from `AGENTS.md` or the roadmap; **ASSUMPTION** means proposed by this draft and not approved: such a requirement becomes binding only through the owner decision it names. Recommendations are marked "Recommendation" and are never requirements.

## Goal

The backlog item after Phase 7 is "a real-project use of the harness". The owner plans to use the harness from January 2027 on real web projects for small local businesses (bookings, orders, shipping and invoicing integrations), after a pilot on a project of their own (for example a small booking web app in a common web stack). Phase 8 makes the harness ready and safe for that pilot, and prepares the evidence that decides what comes after it.

Phase 8 does four things:

1. **Closes the Phase 7 leftovers** that matter for real use: the README gaps (m-2), the console text at the moment data leaves the machine (m-3), the hook filter of the opt-in file (m-4), and the live check of the HTTP provider types (M-1), each as the owner decides.
2. **Fits the context and proposal rules to multi-file web projects**, without weakening any guard: one shared file policy (the XR-04 item deferred since Phase 3), the common web file types, more sensitive names and excluded folders, a scan of context file contents for secrets, and limits the owner can raise in the registry.
3. **Makes the apply flow safe for projects with real integrations**: proposals that change dependency or build files are flagged, and the approval request makes the owner confirm that verification runs against test or sandbox services, never live ones.
4. **Defines the pilot**: what is recorded, how a failure is reported, and how the FR-405 criteria for promoting the `/harness` skill are counted.

**The harness stays project-agnostic** (`AGENTS.md`, Purpose). Nothing in Phase 8 names a target, a client, a business domain or a stack-specific workflow. Generic lists of file types and dependency file names are allowed (NFR-803).

**Out of scope `[X]` for Phase 8:** any project-specific code, template, prompt or config (bookings, orders, shipping, invoicing, a given framework's scaffolding); the harness running a verification command, installing dependencies or starting a target's server (Phase 6 FR-601 is unchanged); containers or sandboxes managed by the harness; changes to the agent prompts in `.ai/agents/` (deferred until the pilot has measured them, RK-805); a `delete` action or partial-edit (patch) proposals; new provider types, streaming, embeddings or automatic context selection (roadmap `[X]`/`[O]` as before); a GUI; a PowerShell 7 port; promoting the skill to user level (a decision after the pilot, OQ-812).

## Context

**Verified in code at `cea7e69`** (FACT, read for this draft):

- **Three copies of the file policy.** The excluded directories, the sensitive-name patterns and the extension allowlist exist in `scripts/scan-repository.ps1` (lines 65 to 94: directories and sensitive patterns), `scripts/build-context.ps1` (lines 57 to 78: extensions, three special names, sensitive patterns) and `scripts/lib/proposal.ps1` (lines 73 to 94, plus the protected paths of D-520 at lines 96 to 98). A comment at `proposal.ps1` line 74 says `test-proposal.ps1` checks that the lists are equal. XR-04's "one shared policy" is still deferred (D-302).
- **The lists today.** Excluded directories: `.git`, `node_modules`, `vendor`, `dist`, `build`, `coverage`, `.next`, `.nuxt`, `.output`, `.venv`, `venv`, `__pycache__`, `bin`, `obj`, `logs`, `.aws`, `.ssh`, `.kube`, `.azure`. Sensitive names: `.env` and `.env.*`, `*.pem|key|p12|pfx|ppk`, `id_rsa*`, `id_ed25519*`, `*.bak|backup|tmp|swp`, `credentials*`, `secrets*`, `.npmrc`, `.pypirc`, `.netrc`. Allowed extensions: `.md .txt .json .yaml .yml .toml .xml .html .css .scss .js .jsx .ts .tsx .vue .php .py .ps1 .sh .sql .go .rs .java .cs .c .cpp .h .hpp .rb .swift .kt .dart`, plus the names `.gitignore`, `Dockerfile`, `Makefile`. Missing for common web stacks, among others: `.mjs`, `.cjs`, `.mts`, `.cts`, `.svelte`, `.astro`, `.htm`, server-side template types (`.ejs`, `.hbs`, `.njk`, `.jinja`, `.j2`, `.twig`), `.graphql`, `.prisma`, `.ini`, `.cfg`, and the names `Procfile`, `.dockerignore`, `.editorconfig`, `.nvmrc`.
- **Context limits.** `build-context.ps1` takes `-MaxTotalChars` (default 24000) and `-MaxFileBytes` (default 20000); the CLI always uses the defaults (`cli.ps1` line 3145). No registry key changes them. XR-03's derived budget `C - R - S` is not built (D-302).
- **Proposal limits** (`proposal.ps1` line 36, D-502): at most 5 files, 20000 bytes per file, 24000 characters in total, 64000 raw characters. Actions are `create` and `replace` only, and `replace` needs the full current file in the context (FR-502). So a file larger than 20000 bytes can never be replaced by a proposal.
- **The prompt budget of the shipped config** (`.ai/config.json`): every profile has `contextWindow` 16384; `reservedOutputTokens` is 4096 for `fast` and 6144 for the other two; `defaults.charsPerToken` is absent, so 3.5 applies. The developer prompt always carries `.ai/agents/developer.md` (5,918 bytes), `.ai/rules/agent-contract.md` (3,445 bytes) and the harness's own `AGENTS.md` (4,463 bytes, sent as `project-instructions` by `propose-change.ps1` line 84 and `run-agent.ps1` line 45 for every target; roadmap Q-06).
- **Verification is text to the harness.** `proposal check -Verify <file>` reads lines `<workingDirectory>|<command>` (at most 10 lines, 16 KB; `application.ps1` lines 48 to 178): the working directory must be `.` or an existing relative directory of the target, and each command 1 to 1,000 characters with no control or bidi character. The harness never runs them (NFR-603); Claude Code runs the approved lines in a subshell, and `record` stores what was reported (`reported-by-executor`). Nothing in the harness depends on the target's language: a Node line (`npm test`) and a Python line (`python -m pytest`) are handled the same way.
- **Proposal path rules** (`proposal.ps1` lines 603 to 648): excluded directories, the target's `.ai-harness\`, sensitive names, protected tooling paths (`.claude`, `.github`, `.vscode`, `.devcontainer`, `.husky`, `CLAUDE.md`, `CLAUDE.local.md`, `AGENTS.md`, `.mcp.json`, `.gitattributes`, `.gitmodules`) and the extension allowlist. Dependency files (`package.json`, `requirements.txt`, `pyproject.toml`, `composer.json` and the like) are ordinary files: a proposal may change them, and nothing flags it.
- **The opt-in file's protection.** `.claude/settings.json` has an Edit `deny` rule for the opt-in file and a `PreToolUse` hook whose Bash `if` filters list five case spellings of the file's key word (lines 118 to 142) and whose PowerShell filter lists one. No `Read` deny rule covers the opt-in file (m-4 notes the Read tool is not covered).
- **The console text.** `propose-change.ps1` lines 197 and 273 and `run-agent.ps1` lines 153 and 226 print "Sending task to Ollama..." and "=== END OLLAMA ERROR ===" for every provider (m-3).
- **Claude Code files.** `CLAUDE.md` is 7,471 bytes (limit 8,192: 721 bytes left). `.claude/skills/harness/SKILL.md` is 20,370 bytes; its step 8 and "Applying a proposal" part fix the content of the approval request (D-614).
- **Retention.** Nothing deletes `runs\`; each run keeps `inputs\task.md`, `inputs\context.txt` (the target's file contents), the proposal files and the backups (README "Retention of `runs\`").
- **Run history** (the main checkout's `runs\`, read by folder name and manifest fields only): 20 runs, all on throwaway targets made for the phase tests (`p3-live-target`, `p4-target`, `p5-target`, `p6-target`, `p7f-target`); 10 `develop` runs (one of them an early unsupported-stage run with no target), one proposal applied and recorded (`p6d-dev`, Phase 6 package D); the largest live proposal seen has 2 files (`p5eval-1`, Python). No run used a real project. No promotion report `docs/audits/*promotion*` exists.

**Phase 7 final QA findings that Phase 8 takes up** (FACT, from the report): M-1 (the `anthropic` and `openai-compatible` transports never reached a real server; only `claude-cli` ran live), m-1 (AC-707 test breadth), m-2 (README gaps), m-3 (console text), m-4 (the hook filter's case sensitivity was never checked; the Read tool is not covered). m-5 to m-7 need no work (recorded for completeness, accepted deviations, or no consequence).

**Roadmap position** (FACT, `docs/roadmap/modernization-roadmap.md`): FR-405 (line 541) promotes the skill to user level only after at least 3 complete workflows on at least 2 target projects, at least 1 correctly reported failure, no writes outside the allowed folders and explicit approval; O-17 (those criteria) and O-06 (commit or ignore `<target>\.ai-harness\`) are still open; "secret-content scanning" and "run cleanup" are `[O]`; XR-04 says the shared sensitive-file policy "may be extended but never weakened". The roadmap names no Phase 8; this spec does not edit the roadmap (OQ-801 asks the owner to record the phase there).

**Estimate, not a fact** (`[CLAUDE REVIEW]`, from the file sizes above): with the shipped `deep` profile the prompt has about (16384 - 6144) x 3.5 = 35,840 characters. The three fixed instruction files take 13,826 bytes, so a full 24,000-character context and an approved spec of several KB do not fit together; the practical context for `develop` is roughly 10,000 to 16,000 characters, a handful of small files. Raising the harness limits alone does not help: the owner's `contextWindow` decides (OQ-807).

## Functional Requirements

### FR-801 - README and console fixes from the Phase 7 QA

**Source:** FACT
**Basis:** Phase 7 final QA m-2 and m-3
**Scope:** `[M]`

1. The README's Commands table and switch sentence list `-NoEscalation`; the failure-category list of "Exit codes, categories and output lines" lists the ten Phase 7 run categories; the "Usage report" part mentions the remote source of Phase 7 FR-712. The Phase 7 spec's `Status:` line is left to the owner (it is a spec of a closed phase).
2. The console lines of `propose-change.ps1` and `run-agent.ps1` that say "Ollama" name the provider type and location of the step instead (for example "Sending task to provider 'x' (anthropic, remote)..."), using only the registry's provider name, type and `location`; never a URL, a key name or a key. The manifest, the egress record and the `ERROR:` lines are unchanged.

### FR-802 - The opt-in file's guard: filter case and the Read tool

**Source:** FACT
**Basis:** Phase 7 D-705, D-719; final QA m-4; OQ-804
**Scope:** `[M]`

1. A `Read` deny rule covers the opt-in file, with the same path form as the existing Edit deny rule. The README's Permissions table lists it.
2. The case sensitivity of Claude Code's Bash `if` filter is established by a live probe (FR-812 item 3) that names only a harmless token, never the file. If the filter is case-sensitive, the guard is changed as OQ-804 decides; if it is not, the README records the result and the five spellings may stay.
3. `CLAUDE.md` keeps its rule "never read, write or name the opt-in file" unchanged.

### FR-803 - Canary breadth of AC-707

**Source:** FACT
**Basis:** Phase 7 final QA m-1
**Scope:** `[O]`

The Phase 7 canary case also searches the outputs of `status -Json` and `doctor`, for the plain and the Base64 form of the canary.

### FR-804 - One shared file policy

**Source:** PROJECT
**Basis:** XR-04 (deferred by D-302); the three copies listed in Context
**Scope:** `[M]`

1. A new library file `scripts/lib/file-policy.ps1` holds the one definition of: the excluded directories, the sensitive-name patterns, the allowed extensions and special names, and the protected tooling paths of D-520. It holds data and pure functions only (no file access, no process start), in the style of NFR-503.
2. `scan-repository.ps1`, `build-context.ps1` and `proposal.ps1` take the lists from it; no other copy remains. The existing equality check of `test-proposal.ps1` is replaced by a static test that no list literal is left in the three files.
3. The policy can be extended but never weakened (XR-04): a later edit that removes an excluded directory, a sensitive pattern or a protected path fails a test that pins the Phase 8 minimum lists.

### FR-805 - Common web file types

**Source:** USER
**Basis:** the brief (context selection for a multi-file web project); OQ-805
**Scope:** `[M]`

The allowed extensions and special names of FR-804 gain the common web types, as OQ-805 decides. Recommended set: `.mjs`, `.cjs`, `.mts`, `.cts`, `.svelte`, `.astro`, `.htm`, `.ejs`, `.hbs`, `.njk`, `.jinja`, `.j2`, `.twig`, `.graphql`, `.gql`, `.prisma`, `.ini`, `.cfg`; and the names `Procfile`, `.dockerignore`, `.editorconfig`, `.nvmrc`, `.python-version`. Every other guard still applies to them (NUL bytes, size, reparse points, sensitive names). Lock files and data files (`.lock`, `.csv`, `.sqlite`, `.db`) are not added.

### FR-806 - More sensitive names and excluded folders

**Source:** ASSUMPTION
**Basis:** XR-04; client web projects hold credentials and personal data in well-known places; OQ-805
**Scope:** `[M]`

1. Sensitive-name patterns gain, as OQ-805 decides (recommended): `wp-config.php`, `.htpasswd`, `*.keystore`, `*.jks`, `*.p8`, `*.tfvars`, `*.tfstate`, `service-account*.json`, `*.sqlite`, `*.sqlite3`, `*.db`, `*.dump`. A sensitive file is left out of the scan, refused by the context stage and refused as a proposal path, as today.
2. Excluded directories gain (recommended): `.svelte-kit`, `.turbo`, `.cache`, `.parcel-cache`, `.pytest_cache`, `.mypy_cache`, `.tox`, `.terraform`, `target`. Folders that hold user uploads or personal data in common frameworks (for example `uploads`, `media`, `storage`) are not excluded by name, because the same names hold source in other projects; the README tells the owner to leave them out of `-Include` (FR-811).
3. `.env.example` and `.env.sample` stay sensitive (they match `.env.*`); the task text names the variables a change needs (OQ-805).

### FR-807 - Secret scan of context file contents

**Source:** ASSUMPTION
**Basis:** roadmap `[O]` "secret-content scanning"; Phase 7 RK-705; client projects with payment and shipping integrations; OQ-806
**Scope:** `[M]` if OQ-806 (a) or (b); `[O]` if (c)

1. Before any model call, the context stage reads each selected file's text and searches it for a fixed list of high-confidence secret formats, defined once in `file-policy.ps1`: a PEM private-key header, and the documented token prefixes of common cloud, payment, source-hosting and AI providers (the package lists each format with its source and date; A-802).
2. A match refuses the run before any model call: `context_invalid`, detail `secret_detected`, exit 2. The message names the file, the line number and the format's id, never the matched text or the line (NFR-806). With OQ-806 (b), a match is refused only when a step of the run may reach a `remote` provider, and is the warning `secret_in_context` otherwise.
3. There is no override switch. The owner removes the secret from the file or leaves the file out of `-Include`.
4. Generic patterns (for example `password = "..."`) are not searched: their false positives would make the scan ignored.

### FR-808 - Limits the owner can raise

**Source:** USER
**Basis:** the brief (context limits for a multi-file project; proposals with several files); D-502; OQ-807
**Scope:** `[M]`

1. Registry v2 gains an optional section `limits` with `context {maxTotalChars, maxFileBytes}` and `proposal {maxFiles, maxFileBytes, maxTotalChars}`. Without the section every limit is today's (24000, 20000, 5, 20000, 24000) and every existing golden is unchanged (NFR-802).
2. Each value is an integer in a bounded range (recommended maxima: `context.maxTotalChars` 120000, `context.maxFileBytes` 60000, `proposal.maxFiles` 10, `proposal.maxFileBytes` 60000, `proposal.maxTotalChars` 120000; minimum 1); a value outside it is `registry_invalid` with the key's path. `proposal.maxFileBytes` may not be larger than `context.maxFileBytes` (a file that cannot be in the context cannot be replaced), else `registry_invalid` (`limits_inconsistent`).
3. The context stage passes the effective limits to `build-context.ps1`; `proposal-parse` uses the effective proposal limits; the manifest records both sets under the stage (`limits`), and `config -Json` shows them.
4. The context-window budget of the engine (XR-03) still decides whether a prompt is sent: raising a limit never bypasses it.

### FR-809 - Budget preview for a context

**Source:** ASSUMPTION
**Basis:** the Context estimate; OQ-807
**Scope:** `[O]`

`context -TargetPath <t> -Include <paths>` also reports, per agent that would receive the context (`spec`, `spec-reviewer`, `spec-reviser`, `developer`), the estimated prompt characters against the profile's room, using the engine's own estimate, so Claude can choose a context that fits before a long run. It adds a manifest key and a console line; it calls no model.

### FR-810 - Flags for dependency and build files in a proposal

**Source:** ASSUMPTION
**Basis:** the brief (ergonomics of proposals and the apply flow); Phase 5 FR-502; OQ-808
**Scope:** `[M]`

1. `file-policy.ps1` holds a generic list of dependency manifest and lock file names (recommended: `package.json`, `package-lock.json`, `pnpm-lock.yaml`, `yarn.lock`, `requirements*.txt`, `pyproject.toml`, `poetry.lock`, `Pipfile`, `Pipfile.lock`, `composer.json`, `composer.lock`, `Gemfile`, `Gemfile.lock`, `go.mod`, `go.sum`, `Cargo.toml`, `Cargo.lock`) and of build and test configuration names (recommended: `Makefile`, `Dockerfile`, `docker-compose*.yml`, `conftest.py`, `pytest.ini`, `setup.cfg`, `tox.ini`, `jest.config.*`, `vitest.config.*`, `vite.config.*`, `webpack.config.*`).
2. `proposal-parse` adds the warning `dependency_file_changed` for each proposed file that matches the first list, and `build_config_changed` for the second. The status of the proposal does not change (a `valid` proposal stays `valid`). The warnings are in `proposal.json` and the manifest.
3. `proposal check` repeats them in its output, so the approval request can name them.

### FR-811 - Real-project guidance and the approval request

**Source:** USER
**Basis:** the brief (secrets in targets, data protection of client code, the apply flow); Phase 6 D-614; OQ-802, OQ-808, OQ-809, OQ-811
**Scope:** `[M]`

1. **The approval request** of the skill (`/harness`, "Applying a proposal") also states, for the owner to answer in the same approval message: (a) every `dependency_file_changed` and `build_config_changed` warning; (b) that installing or updating dependencies is the owner's own step and is never one of the approved verification lines (OQ-808); (c) a question whether the target's environment for these verification lines uses only test or sandbox services and credentials (payment, e-mail, shipping, invoicing or any external API). Without the owner's explicit "test only" answer, Claude proposes the application with `-NotVerified` instead of running the lines (OQ-809).
2. **A README part "Real projects"** states: the default is that no target content leaves the machine (no opt-in, no remote profile); the recommended remote policy for client code (OQ-802); what `runs\` keeps and that the owner deletes a client's run folders at the end of the work (OQ-811); the choice about `<target>\.ai-harness\` in a client repository (OQ-811); the use of sandbox credentials; how to slice a feature into specs whose proposals fit the limits (one spec per slice, a few files each); how to give the agents the target's own conventions (its README or contributing file through `-Include`); and that the harness's `AGENTS.md` is sent to the agents as generic engineering rules (Q-06).
3. **`CLAUDE.md`** gains at most one rule, if the 721 bytes allow it: "Never run a verification line against live external services; ask the owner." Everything else goes to the skill and the README (NFR-807).

### FR-812 - Live checks before the pilot

**Source:** USER
**Basis:** the brief (M-1, m-4; Node or Python verification); Phase 7 AC-714; OQ-803, OQ-804
**Scope:** `[M]`

One package with the owner present, in permission mode `default`, Worktree off:

1. **HTTP provider types (M-1)**, as OQ-803 decides. Recommended: one `openai-compatible` call to a loopback server (for example Ollama's OpenAI-compatible endpoint, A-801), which is `local`, costs nothing and needs no opt-in; and one `anthropic` call with a run limit of 0.05 USD and a throwaway target, only if the owner plans to use that type. The owner sets the key and the opt-in; the session never reads either.
2. **End-to-end on two throwaway targets made in `TEMP`** (not stored in the harness): one Node project and one Python project of a few files each, with a test runner. Each runs `specify`, `approve`, `develop`, `proposal check`, the apply with one approved verification line (`npm test`, `python -m pytest`), and `record`, with the footprint check of the README ("Promotion to a user-level skill"). Each target is deleted afterwards.
3. **Hook filter probe (m-4)**: a command that names only a harmless token in mixed case under the filter's pattern, to see whether the hook starts. The result goes to the package report and the README.

### FR-813 - Pilot protocol and the FR-405 evidence

**Source:** USER
**Basis:** the brief (the pilot; FR-405 criteria); roadmap O-17; OQ-812
**Scope:** `[M]`

1. A document `docs/pilot/protocol.md` defines, for the owner's pilot and later projects: what a "complete workflow" is (recommended: `specify` or an owner-written spec, `approve`, `develop`, `proposal check`, the apply, and `record` with a verification entry or `-NotVerified`); what each workflow records (run ids, exit codes, categories, warnings, the share of the proposal Claude or the owner had to change, the time per stage, the footprint check); and how a failure is reported (exit code, category and message as recorded).
2. A template `docs/pilot/report-template.md` has one row per workflow, with a target label (never a client name or path) and the columns of the README's promotion evidence.
3. The protocol states which runs count for FR-405 (OQ-812) and that the promotion itself is a separate owner decision after the pilot.
4. Neither file contains anything about a specific project, client or business.

### FR-814 - Per-target project file

**Source:** USER
**Basis:** the brief (per-project config); OQ-810
**Scope:** `[O]`

An optional owner-written file `<target>\.ai-harness\project.json` may only narrow or suggest, never widen: `exclude[]` (more path patterns left out of the scan), `remote: "never"` (no `remote` step for this target, whatever the opt-in says), and `verify[]` (lines in the `-Verify` form that the skill offers in the approval request, labelled `[UNTRUSTED DRAFT]` like the model's suggestions, still needing the owner's approval of each line). An unknown key is a warning; a key that would widen a rule is refused. Proposals cannot write it (`.ai-harness\` is already excluded).

### FR-815 - A read-only diff of a proposal

**Source:** ASSUMPTION
**Basis:** the brief (ergonomics of multi-file proposals); OQ-813
**Scope:** `[O]`

`proposal diff -TargetPath <t> -RunId <id>` prints, for each `replace` file, a line diff of the current file against the proposed one, and for each `create` file its line count. It reads only, writes nothing and runs no git. Until it exists, the skill may use the read-only `git diff --no-index -- <current> <proposed>` (OQ-813).

### FR-816 - Listing and deleting a target's runs

**Source:** ASSUMPTION
**Basis:** roadmap `[O]` "run cleanup"; client data in `runs\`; OQ-811
**Scope:** `[O]`

`list -TargetPath <t>` filters the run list by target. Deleting run folders stays the owner's manual step (README), unless the owner later decides on a `prune` command.

### FR-817 - Tests and authorized edits

**Source:** PROJECT
**Basis:** `AGENTS.md` principle 4; the Phase 7 practice (FR-718)
**Scope:** `[M]`

1. New suites: `scripts/test-file-policy.ps1` (FR-804 to FR-807, FR-810) and cases added to `test-harness-context.ps1`, `test-proposal.ps1`, `test-registry.ps1` and `test-claude-integration.ps1`. `test-all.ps1` runs them.
2. Authorized edits of existing tests, each named in its package report: the list-equality check of `test-proposal.ps1` (FR-804 item 2); the scan and context cases whose fixture files gain a new sensitive name (FR-806); the static checks of the console text (FR-801); the Claude Code file checks for the new rule and deny entry (FR-802, FR-811).
3. No existing golden changes, except where a package report shows the change and its reason.

## Non-Functional Requirements

### NFR-801 - Platform and no new dependency

**Source:** PROJECT
**Basis:** roadmap scope (`[X]` PowerShell 7 or cross-platform port); Phase 7 NFR-701

Windows PowerShell 5.1, no new module and no new runtime. The harness itself never needs Node or Python; only the throwaway targets of FR-812 do.

### NFR-802 - Backward compatibility

**Source:** PROJECT
**Basis:** XR-01; Phase 7 NFR-704

A registry without `limits` and a target without the new file types behave as at `cea7e69`: same prompts, same requests, same manifests apart from new optional keys. The only intended narrowing is FR-806 and FR-807: a file that matches a new sensitive name or holds a secret is refused where it was accepted before.

### NFR-803 - Project-agnostic

**Source:** PROJECT
**Basis:** `AGENTS.md` (Purpose); the brief

No harness code, config, prompt, test or document names a target project, a client or a business domain, or holds a workflow for one stack. Generic lists of file types, dependency file names and secret formats are allowed. Test fixtures are generic and made in `TEMP`. A static test searches the Phase 8 files for a list of forbidden words given by the owner (for example the pilot project's name), if the owner gives one (A-804).

### NFR-804 - Offline tests

**Source:** PROJECT
**Basis:** Phase 7 NFR-705

Every package except the live one (FR-812) runs offline: no model, no network, no real `claude`, no real key, and the opt-in file is never read.

### NFR-805 - Write boundaries unchanged

**Source:** PROJECT
**Basis:** Phase 6 FR-601, NFR-603; Phase 7 NFR-706

The harness writes only `runs\`, `logs\` and `<target>\.ai-harness\`; it never runs a target command, git, a package manager or an installer. Claude applies and verifies only as Phase 6 says.

### NFR-806 - No secret in any output

**Source:** PROJECT
**Basis:** Phase 7 NFR-702; FR-807

The secret scan never prints, logs, stores or puts in a manifest the matched text, the line, or a hash of either. Only the file's relative path, the line number and the format id appear.

### NFR-807 - `CLAUDE.md` size

**Source:** FACT
**Basis:** `CLAUDE.md` is 7,471 bytes at `cea7e69`; the limit is 8,192

`CLAUDE.md` stays at or below 8,192 bytes; details go to the README and the skill.

## Acceptance Criteria

"Suite" names the suite of FR-817. A mutation proof is a temporary edit, the suite run, and a hash-checked revert.

### AC-801 - README and console fixes

**Source:** FACT
**Basis:** FR-801

Verifies: FR-801

A static check finds `-NoEscalation` in the Commands table, the ten Phase 7 categories in the category list and the remote source in "Usage report"; no line of `propose-change.ps1` or `run-agent.ps1` prints "Ollama" for a step whose provider is not of type `ollama`; a fake-transport run with an `anthropic` profile prints the provider name, type and `remote`, and no URL or key name.

### AC-802 - The opt-in guard

**Source:** FACT
**Basis:** FR-802

Verifies: FR-802

`.claude/settings.json` holds a `Read` deny rule for the opt-in file, checked by the offline Claude Code checker; the README lists it; the probe result of FR-812 item 3 is recorded in the live package report, with the change OQ-804 requires when the filter is case-sensitive.

### AC-803 - One policy

**Source:** PROJECT
**Basis:** FR-804

Verifies: FR-804

A static test finds no list literal of excluded directories, sensitive patterns, extensions or protected paths in `scan-repository.ps1`, `build-context.ps1` or `proposal.ps1`; a test pins the Phase 8 minimum lists. Mutations: removing one sensitive pattern from `file-policy.ps1` fails the pin; restoring a local copy in `build-context.ps1` fails the static test.

### AC-804 - Web file types and sensitive names

**Source:** USER
**Basis:** FR-805, FR-806

Verifies: FR-805, FR-806

A temp target holds one file of each new extension and special name, one file of each new sensitive name, and one file in each new excluded folder. The scan lists the first group and none of the others; `context -Include` accepts each of the first group and refuses each sensitive name with `context_invalid`; `proposal-parse` accepts the first group as paths and refuses the sensitive ones with `path_excluded`. A new-type file with a NUL byte is still refused.

### AC-805 - Secret scan

**Source:** ASSUMPTION
**Basis:** FR-807, NFR-806

Verifies: FR-807, NFR-806

For each listed format, a fixture file with a fake value of that format makes `context` and `develop -Include` exit 2 `context_invalid` with detail `secret_detected`, the file's path, line and format id; the fake transport records no call. A canary search of the console, the manifest, `runs\<id>\` and `logs\` finds neither the fake value nor its line. A file with look-alike text (a prefix without the full format) passes. With OQ-806 (b), a local-only run gives the warning instead. Mutation: disabling one format fails its case.

### AC-806 - Limits

**Source:** USER
**Basis:** FR-808, NFR-802

Verifies: FR-808, NFR-802

With the shipped config, the Phase 7 golden `tests\golden\phase7-develop-manifest.json` still matches after the Phase 7 normalization, apart from the new optional `limits` keys. A config with `limits` lets a 30,000-character context and a 7-file proposal pass where the defaults refuse them; each out-of-range value and `limits_inconsistent` are `registry_invalid` with the key's path; the manifest and `config -Json` show the effective values; a context that passes the raised limit but not the engine budget is still refused before sending.

### AC-807 - Dependency and build flags

**Source:** ASSUMPTION
**Basis:** FR-810

Verifies: FR-810

Fixture proposals that create or replace `package.json`, `requirements.txt`, `pyproject.toml` and `vite.config.ts` give the matching warning in `proposal.json`, the manifest and `proposal check`; their status is the same as without the flag; a proposal with none of them has no such warning.

### AC-808 - Skill, README and `CLAUDE.md`

**Source:** USER
**Basis:** FR-811, NFR-807

Verifies: FR-811, NFR-807

The offline Claude Code checker finds in the skill's approval request the three items of FR-811 item 1 and the `-NotVerified` fallback; the README has the part "Real projects" with each topic of FR-811 item 2; `CLAUDE.md` is at most 8,192 bytes.

### AC-809 - Live checks (manual)

**Source:** USER
**Basis:** FR-812

Verifies: FR-812, FR-802

The package report records, for each call of item 1 that OQ-803 kept: the run id, provider type, exit code, the egress record's presence for a `remote` call, and the spend counted; for each throwaway target of item 2: every run id and exit code, the approved verification line, its exit code as reported to `record`, the record's status, and an equal footprint before and after; for item 3: the probe command (without the file's name) and whether the hook started.

### AC-810 - Pilot protocol

**Source:** USER
**Basis:** FR-813, NFR-803

Verifies: FR-813, NFR-803

`docs/pilot/protocol.md` and `docs/pilot/report-template.md` exist with the items of FR-813; a static check finds no path, client name or forbidden word (NFR-803) in them.

### AC-811 - Optional items

**Source:** ASSUMPTION
**Basis:** FR-803, FR-809, FR-814, FR-815, FR-816

Verifies: FR-803, FR-809, FR-814, FR-815, FR-816

Only for the optional items the owner keeps: the extended canary search finds no key in `status -Json` or `doctor`; the budget preview's numbers equal the engine's estimate for the same prompt parts; a `project.json` with a widening key is refused and `remote: "never"` refuses a remote step; `proposal diff` writes nothing (tripwire) and shows the expected lines for a fixture; `list -TargetPath` lists only that target's runs.

### AC-812 - Footprint and regression

**Source:** PROJECT
**Basis:** NFR-801, NFR-804, NFR-805, FR-817

Verifies: FR-817, NFR-801, NFR-804, NFR-805

`scripts\test-all.ps1` passes offline after each package; no file outside "Affected Files" changed (`git diff --stat` against `phase8-base`); a tripwire shows that no Phase 8 command writes in the target outside `.ai-harness\` and that none starts a process.

## Traceability Matrix

Inverse of the `Verifies:` lines; the two must stay identical.

| Requirement | Acceptance criteria |
|---|---|
| FR-801 | AC-801 |
| FR-802 | AC-802, AC-809 |
| FR-803 | AC-811 |
| FR-804 | AC-803 |
| FR-805 | AC-804 |
| FR-806 | AC-804 |
| FR-807 | AC-805 |
| FR-808 | AC-806 |
| FR-809 | AC-811 |
| FR-810 | AC-807 |
| FR-811 | AC-808 |
| FR-812 | AC-809 |
| FR-813 | AC-810 |
| FR-814 | AC-811 |
| FR-815 | AC-811 |
| FR-816 | AC-811 |
| FR-817 | AC-812 |
| NFR-801 | AC-812 |
| NFR-802 | AC-806 |
| NFR-803 | AC-810 |
| NFR-804 | AC-812 |
| NFR-805 | AC-812 |
| NFR-806 | AC-805 |
| NFR-807 | AC-808 |

## Affected Files

| File | Change | Requirements | Package |
|---|---|---|---|
| `scripts/lib/file-policy.ps1` (new) | the one file policy, web types, sensitive names, excluded folders, secret formats, dependency and build names | FR-804 to FR-807, FR-810 | B, C, E |
| `scripts/scan-repository.ps1`, `scripts/build-context.ps1`, `scripts/lib/proposal.ps1` | use the policy; the secret scan; the flags | FR-804 to FR-807, FR-810 | B, C, E |
| `scripts/lib/config.ps1`, `scripts/lib/cli.ps1`, `scripts/lib/run-manifest.schema.json` | `limits`; effective limits in the manifest and `config`; the `secret_detected` detail | FR-807, FR-808 | C, D |
| `scripts/propose-change.ps1`, `scripts/run-agent.ps1` | console text | FR-801 | A |
| `.claude/settings.json`, `scripts/hooks/check-harness-cwd.ps1` | the Read deny rule; the filter change if OQ-804 needs it | FR-802 | A, F |
| `CLAUDE.md`, `.claude/skills/harness/SKILL.md`, `README.md` | the approval request, "Real projects", the README fixes | FR-801, FR-802, FR-811 | A, E |
| `docs/pilot/protocol.md`, `docs/pilot/report-template.md` (new) | the pilot protocol | FR-813 | G |
| `scripts/test-file-policy.ps1` (new); the FR-817 edits | tests | FR-817 | all |
| This spec, `docs/audits/*phase8*` | traceability | all | all |

Not modified: `.ai/config.json` (the owner's; a larger `contextWindow` or a `limits` section is the owner's edit), `.ai/agents/*` and `.ai/rules/*` (no prompt change in Phase 8), `AGENTS.md`, `docs/roadmap/modernization-roadmap.md` (the owner's edit, OQ-801), `scripts/lib/providers.ps1`, `scripts/lib/application.ps1`, the existing goldens (NFR-802).

## Execution Order

One package per session, each sized for one Pro-plan session. After each: its suites, `scripts\test-all.ps1` offline once as the final run, the mutation proofs its criteria name, a report `docs/audits/<date>-phase8-<pkg>.md`, a commit after each step, then **stop for review**. Nothing is pushed; the owner integrates.

| Step | Package | Needs | Live? | Exit check | Size |
|---|---|---|---|---|---|
| 0 | Owner decisions OQ-801 to OQ-814; Revision 1; `phase7-done` tagged and the polish branch merged; the owner merges Revision 1 and tags `phase8-base` | Rev 0 | no | recorded | short |
| 1 | **A** Phase 7 leftovers: README fixes, console text, the Read deny rule (and FR-803 if kept) | 0 | no | AC-801, AC-802 (offline part) | small |
| 2 | **B** one file policy, web types, sensitive names, excluded folders | A | no | AC-803, AC-804 | medium |
| 3 | **C** secret scan of context files | B | no | AC-805 | medium |
| 4 | **D** `limits` in the registry, effective limits in the manifest (and FR-809 if kept) | B | no | AC-806 | medium |
| 5 | **E** dependency and build flags, the approval request, "Real projects", the `CLAUDE.md` rule | B, D | no | AC-807, AC-808 | medium |
| 6 | **F** live checks with the owner: HTTP types as decided, two throwaway targets end to end, the hook probe and its fix | E | **yes** | AC-809, AC-802 (live part) | medium |
| 7 | **G** pilot protocol and report template | F | no | AC-810 | small |
| 8 | Final QA by an independent session; tag `phase8-done` (owner) | all | no | AC-801 to AC-812 | medium |
| after the pilot | the `[O]` items the owner keeps (FR-814 to FR-816), each in its own package | 8 | no | AC-811 | small each |

C and D both need only B, so they can run in either order. A minimal path for an early pilot is in OQ-801.

## Edge Cases

- **A web file type is added that a target uses for data** (for example a large `.json` fixture with personal data). Selecting context stays Claude's explicit choice with a reason per file (skill step 2); the scan lists names only; FR-811 tells the owner to keep data files out.
- **A test file holds a fake key in a real format** (for example a payment test key). The secret scan refuses it whatever its purpose: test-mode keys of real providers are still credentials. The owner leaves the file out or the task describes it (FR-807 item 3).
- **A secret is split across lines or encoded.** Not found; the scan covers known single-line formats only (RK-802).
- **A proposal replaces `package.json` but the lock file is too large for the context.** The proposal cannot update the lock file; `dependency_file_changed` warns; installing is the owner's step, which updates the lock file outside the proposal (FR-811 item 1).
- **A raised `context.maxFileBytes` admits a file that the engine budget then refuses.** The run fails before sending, as today; the preview (FR-809) helps avoid it.
- **`proposal.maxFileBytes` larger than `context.maxFileBytes`.** `registry_invalid` (`limits_inconsistent`).
- **The owner answers "test only" but the target's environment uses a live key.** The harness cannot see it (it never reads `.env`); the owner's answer is the control, and the risk stays with the owner (RK-801).
- **A verification line needs a running service** (a database, a dev server). Starting it is the owner's step, outside the approved lines, like installing dependencies.
- **The hook filter is case-sensitive and a command spells the key word in an unlisted case.** Until the fix of OQ-804, the guard is `CLAUDE.md`'s rule and the deny rules; after it, the hook matches case-insensitively.
- **The pilot project's name appears in a harness file.** The NFR-803 check fails, if the owner gave a word list (A-804).
- **A client repository already ships a `.ai-harness\` folder or a `project.json`.** The harness treats it as target content: specs in it are untrusted, and `project.json` (if FR-814 is built) can only narrow or suggest.

## Dependencies

- Phase 7 closed: `phase7-done` tagged, the polish branch merged (reported pending; not read here); Revision 1 of this spec merged and `phase8-base` tagged.
- Windows PowerShell 5.1.
- Package F only: Ollama with a local model; for the `openai-compatible` check, a loopback server with an OpenAI-compatible endpoint; for an `anthropic` check, the owner's key in an environment variable and an opt-in entry for a throwaway target (both set by the owner); Node.js with npm, and Python with pytest, on the owner's machine (A-803).
- The owner's pilot project, outside the harness, for the protocol's first use after Phase 8.

## Risks and Rollback

| ID | Risk | Mitigation |
|---|---|---|
| RK-801 | Verification runs against live external services (real payments, e-mails to customers, shipments, invoices) because the target's environment holds live keys. | FR-811 item 1 (c): the owner's explicit "test only" answer, else `-NotVerified`; the README part; the harness never reads `.env`. Residual: the owner's answer is not checked. |
| RK-802 | A secret in a format the scan does not know reaches a model. | Sensitive names (FR-806), the explicit `-Include` choice, local-only by default, the opt-in's parts for remote steps (Phase 7 FR-713); the scan is a second line, not a guarantee. |
| RK-803 | Verification executes model-written code (the tests themselves) with the owner's user rights. | Inherent to Phase 6; the reviews and the owner's approval of each run; the README suggests a separate Windows user, Windows Sandbox or a dev container for client code, run by the owner (not by the harness). |
| RK-804 | Client code or personal data leaves the machine or stays in `runs\` after the work. | No egress without the opt-in (Phase 7); OQ-802's policy; FR-811's retention guidance; FR-816 (optional). |
| RK-805 | The local models are too weak for real web features, and Phase 8 does not change the prompts. | The pilot measures it (FR-813: share of each proposal changed by hand); prompt work is a later phase with its own goldens (roadmap R-04). |
| RK-806 | Raising the limits makes runs much slower on the local GPU (larger `num_ctx`). | Limits change nothing unless the owner raises them; `doctor -LoadCheck` after a `contextWindow` change; the preview (FR-809). |
| RK-807 | The new sensitive names refuse a file that a project needs in the context (for example a `*.db` named file that is text). | Extension of the policy only; the owner describes such a file in the task; no override, by design (XR-04). |
| RK-808 | Phase 8 slips into January and delays the pilot. | OQ-801's minimal path; every package stops for review; the `[O]` items wait for the pilot. |

**Rollback of the phase.** Revert packages G to A in reverse order; remove `limits` from the owner's config if added. No data migration; reports and pilot documents can stay.

## Owner Decisions

Open in Revision 0. Each has options and a recommendation; the owner's answers become D-801 onward in Revision 1.

- **OQ-801 Scope and timing of Phase 8.** (a) Minimal: packages A, E (documentation and approval request only, no flags), F, G; pilot from early January; the rest after the pilot. (b) Pilot-critical: packages A to G, then the pilot; `[O]` items after it. (c) Full: also FR-814 to FR-816 before the pilot. **Recommendation: (b)**; fall back to (a) if Phase 8 is not closed by the end of December. Also: the owner records Phase 8 in the roadmap (its scope table) before package A, as D-708 did for Phase 7.
- **OQ-802 Remote providers with client code.** (a) Pilot on the owner's own project: remote allowed with the opt-in; client projects: local only unless the client has agreed in writing that its code may be sent to that provider, an agreement the owner keeps outside the harness. (b) Local only everywhere, Phase 8 and the pilot included. (c) Remote allowed for any target with the opt-in. **Recommendation: (a).** This is a business and data-protection choice, not a technical one; this draft gives no legal advice.
- **OQ-803 The live check of the HTTP types (M-1).** (a) Both: `openai-compatible` against a loopback server (free, local) and `anthropic` with a 0.05 USD run limit. (b) Only the loopback `openai-compatible` check now; `anthropic` before its first real use. (c) None; the README keeps "only `claude-cli` verified live". **Recommendation: (b)**, or (a) if the owner plans to use `anthropic` in the pilot.
- **OQ-804 The hook filter (m-4).** (a) Probe first (FR-812 item 3); if case-sensitive, drop the key-word `if` filters and let the hook match case-insensitively on every Bash and PowerShell call (one PowerShell start per shell command). (b) Make that change now without the probe. (c) Keep the five spellings and document the gap. **Recommendation: (a)**, plus the Read deny rule in any case.
- **OQ-805 The file policy lists.** (a) Add the recommended web types (FR-805), sensitive names and excluded folders (FR-806) to the built-in policy; `.env.example` stays sensitive. (b) The same, and let `.env.example` and `.env.sample` through (a weakening of XR-04). (c) Only per-target additions through FR-814. **Recommendation: (a).**
- **OQ-806 The secret scan.** (a) `[M]`: refuse before any model call, local or remote, with no override. (b) `[M]`: refuse only when a remote step is possible; a warning for local-only runs. (c) Stays `[O]`. **Recommendation: (a)**: a credential is never needed in a prompt, and the scan reports where it is without showing it.
- **OQ-807 The limits.** (a) A `limits` section in the registry with the bounded ranges of FR-808, defaults unchanged; the owner separately tries a larger `contextWindow` for `deep` (for example 32768) with `doctor -LoadCheck` before the pilot. (b) Derive the limits from each profile's window (the XR-03 budget), a larger change. (c) Unchanged limits. **Recommendation: (a)**, with FR-809 (the preview) as `[O]`.
- **OQ-808 Dependency changes.** (a) Flags (FR-810), and installing or updating dependencies is always the owner's own step, never an approved verification line. (b) Flags, and an install line may be approved like any other, marked in the request. (c) No flags. **Recommendation: (a)**: an install downloads and runs third-party code and changes files outside the proposal.
- **OQ-809 Verification against external services.** (a) The approval request asks for an explicit "test only" answer; without it, `-NotVerified` (FR-811). (b) README guidance only. **Recommendation: (a).**
- **OQ-810 The per-target project file (FR-814).** (a) `[O]`, after the pilot, if the pilot shows the need. (b) `[M]` in Phase 8 (one more package). **Recommendation: (a).**
- **OQ-811 Client data kept by the harness and in the target (roadmap O-06).** (a) Client repositories: `<target>\.ai-harness\` is not committed unless the client wants it (the owner adds it to the target's `.git/info/exclude`, a local file); the owner deletes a client's run folders when the work ends; FR-816 stays `[O]`. (b) Commit `specs\` and `changes\` to every repository; keep runs. **Recommendation: (a)** for client repositories; the owner's own projects decide per project.
- **OQ-812 FR-405 and the promotion of the skill.** (a) No promotion before or during the pilot. A "complete workflow" is the one of FR-813 item 1. Only runs on real projects count (the pilot and a second project); the phase test targets do not. The promotion is decided after that evidence. (b) Count the phase test targets (five so far) and decide now. (c) Drop the promotion: sessions always start in the harness root, where the settings and the hook load. **Recommendation: (a)**, and keep (c) in mind: a user-level skill runs without the harness's `CLAUDE.md`, settings and hook (README "Starting a session"), so the promotion may never be worth it.
- **OQ-813 The proposal diff (FR-815).** (a) `[O]`; meanwhile the skill uses the read-only `git diff --no-index` on the current file and `files\NN.txt`. (b) `[M]` in package E. **Recommendation: (a).**
- **OQ-814 Agent prompts.** (a) No change in Phase 8; the pilot measures the models; a later phase changes prompts with new goldens. (b) Adapt `developer.md` for web projects now. **Recommendation: (a)**: a prompt change without measurements risks R-04, and must stay project-agnostic anyway.

## Open Questions

The owner's questions are OQ-801 to OQ-814 in "Owner Decisions". No other question is open for the owner. Checks left to the packages, not to new decisions:

- The exact list of secret formats and their sources (A-802), package C.
- Whether the throwaway Node and Python targets of package F run under the Bash tool on Windows as expected (A-803).

## Assumptions

- **A-801:** Ollama serves an OpenAI-compatible chat completions endpoint on its loopback URL that accepts the Phase 7 `openai-compatible` request (a named `apiKeyEnv` is still required by D-718; the server ignores the key). Not checked in this draft; package F checks it, and OQ-803 (b) falls back to another loopback server or to (c).
- **A-802:** the token formats of common providers have stable, documented prefixes and lengths that give few false positives. Package C reads each provider's documentation of that day and lists the source per format.
- **A-803:** `npm test` and `python -m pytest` run from Claude Code's Bash tool on Windows in a subshell `( cd <dir> && <line> )`, with the owner's PATH. Not checked.
- **A-804:** the owner can give a short list of forbidden words (the pilot project's and clients' names) for the NFR-803 check; without it, that part of the check is skipped and the report says so.
- **A-805:** one package per Pro-plan session holds for packages of the sizes in "Execution Order" (an Opus package used about 60% of a 5-hour window in earlier phases). Packages B, C, D and E are estimates.
- **A-806:** small local businesses' web projects are of the size where a feature slice touches a few files; a slice larger than the limits is split into several specs.

## Not Verified

- Revision 0: no test, no model call, no `claude` call and no network call ran. The validation command of the brief was run on this file; its result is in the session's report, not here.
- The context-budget estimate in Context is arithmetic on file sizes, not a run of the engine's budget check.
- The polish branch of Phase 7 was not read; a change there to the files named above would need a Revision 1 check.
- The run history in Context was read from manifest fields of the main checkout's `runs\` only; target folders and application records were not read.
- External facts (Ollama's OpenAI-compatible endpoint, secret formats, Node and Python behaviour on Windows) are assumptions A-801 to A-803.
