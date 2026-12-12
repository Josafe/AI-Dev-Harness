# Specification

**Title:** Harness modernization, Phase 8: pilot readiness (making the harness safe and usable for a first real web project, while it stays project-agnostic)
**Status:** Revision 3 (2026-12-12): one owner decision from the pilot, D-819 (`contextWindow` 40960 for `deep` and `review`, superseding the 32768 of D-818), and the text and test pins that named 32768; nothing else changes. Revision 2 (2026-12-11), the record of what Phase 8 decided and left open. Phase 8 is done: tag `phase8-done` on `1836159`, and the pre-pilot fixes are merged on master `f521d0a`. Revision 2 adds no requirement and changes no scope: it records facts and owner decisions (D-815 to D-818 below), corrects the text that the packages made stale (each correction is marked "Revision 2"), and lists what stays open ("Deferred and Still Open"). The owner's pilot on a real web project (January 2027) starts from this spec. Revision 1 (2026-12-09), owner decisions recorded: the owner accepted the recommendation of every open question of Revision 0 ("Sí, totes"): D-801 to D-814 below. Phase 7 is closed: tag `phase7-done` on `3a4f864`. Revision 1 added no requirement; it turned the open questions into decisions and recorded what the Phase 7 polish (`3f11145`) already did. It became the base of the packages when the owner merged it and tagged `phase8-base` on `3007b49` (Execution Order, step 0). One-page summary: `docs/audits/2026-12-09-phase8-options.md`.
**Revisions:** Revision 0: the draft, written by a side session from the code at `cea7e69`, the roadmap, the Phase 7 spec's structure and the Phase 7 final QA. Revision 1 (2026-12-09), owner decisions recorded: OQ-801 to OQ-814 became D-801 to D-814 with the same numbers and the recommended option as written; the requirements that depended on an open question name the decision; FR-801 and FR-803 are checked against master `3f11145` and the parts the Phase 7 polish already did are marked; Phase 8 is recorded in `docs/roadmap/modernization-roadmap.md` (D-801). Revision 2 (2026-12-11), written by a side session after Phase 8 closed, from this spec, every package report `docs/audits/2026-12-09-phase8-*.md` and `docs/audits/2026-12-10-phase8-*.md` (including the final QA and the pre-pilot report) and the code of master `f521d0a`: the four owner decisions of 2026-12-09 to 2026-12-11 recorded as D-815 to D-818; "Phase 8 Record" (what the packages added beyond the text above); the stale text corrected in place (Context, FR-802, FR-807, FR-808, FR-810, FR-811, FR-812, FR-813, AC-801, AC-809, AC-810, NFR-807, Affected Files, Execution Order, Open Questions, Assumptions, Not Verified); "Deferred and Still Open". No FR, NFR, AC or risk is added or removed; the Traceability Matrix is unchanged. Revision 3 (2026-12-12), written by a side session during the pilot, from the owner's pilot report (kept outside the repository, findings 14 and 20) and master `ea53fb4`: D-819 recorded; D-818 marked superseded for the window value; the Context budget figures, Affected Files, D-807, Open Questions, "Deferred and Still Open" (item 13 and the new item 21) and Not Verified updated, each marked "Revision 3"; the three suites that pin the shipped window moved to 40960 (report `docs/audits/2026-12-12-phase8-rev3.md`). No FR, NFR, AC or risk is added or removed; the Traceability Matrix is unchanged.
**Applies to:** AI-Dev-Harness master `f521d0a` (Phase 8 packages A to G, the small package, the final QA and the pre-pilot fixes merged; tag `phase8-done` on `1836159`), plus the owner's config commit `d88b4f2` (D-818) which this revision started from. Revision 3 applies to master `ea53fb4` plus the owner's edit of `.ai/config.json` for D-819. Phase 7 is closed: tag `phase7-done` on `3a4f864`. Revision 0 was written from `cea7e69`, before the Phase 7 polish merge; the facts of Context are those of `cea7e69` except where a line says that the polish or a later package changed them (Revision 1 and Revision 2 notes). The Phase 7 final QA is `docs/audits/2026-12-09-phase7-final-qa.md`; the polish report is `docs/audits/2026-12-09-phase7-polish.md`; the Phase 8 reports are listed in "Phase 8 Record".
**IDs:** `FR-8nn`, `NFR-8nn`, `AC-8nn`, `D-8nn` (owner decisions of Phase 8: D-801 to D-814 recorded in Revision 1, where they were the open questions `OQ-8nn` of Revision 0 with the same number; D-815 to D-818 recorded in Revision 2; D-819 recorded in Revision 3), `RK-8nn`, `A-8nn`. Package reports name their own open points `O-<package><n>` (for example O-C1) and the live package its findings `F-n`; they are the reports', not IDs of this spec. XR-nn, O-nn, R-nn and Q-nn are `docs/roadmap/modernization-roadmap.md`; "Phase 4 FR-4nn" is `specs/harness-phase-4-claude-code-integration.md`; "Phase 5 FR-5nn" and "D-5nn" are `specs/harness-phase-5-developer-proposals.md`; "Phase 6 FR-6nn" and "D-6nn" are `specs/harness-phase-6-controlled-application.md`; "Phase 7 FR-7nn" and "D-7nn" are `specs/harness-phase-7-providers-and-escalation.md`; "M-n" and "m-n" are findings of the Phase 7 final QA.

**How to read the labels.** In this spec **FACT** means read in the code or files at `cea7e69` (or the run folders listed in Context) by this session; **USER** means asked for in the owner's brief for Phase 8; **PROJECT** means it follows from `AGENTS.md` or the roadmap; **ASSUMPTION** means proposed by the Revision 0 draft; such a requirement is binding through the owner decision it names (all accepted in Revision 1), and its `Source:` label stays ASSUMPTION because the label records where the requirement came from. Recommendations are marked "Recommendation" and are never requirements. **Revision 2:** a fact marked "report" was read in a package report of `docs/audits/` and not re-run by the Revision 2 session; a fact marked "code" was read in the files of master `f521d0a` by that session.

## Goal

The backlog item after Phase 7 is "a real-project use of the harness". The owner plans to use the harness from January 2027 on real web projects for small local businesses (bookings, orders, shipping and invoicing integrations), after a pilot on a project of their own (for example a small booking web app in a common web stack). Phase 8 makes the harness ready and safe for that pilot, and prepares the evidence that decides what comes after it.

Phase 8 does four things:

1. **Closes the Phase 7 leftovers** that matter for real use: the README gaps (m-2), the console text at the moment data leaves the machine (m-3), the hook filter of the opt-in file (m-4), and the live check of the HTTP provider types (M-1), each as decided in D-803 and D-804. The README gaps and the console text were already done in the Phase 7 polish (`3f11145`; see FR-801).
2. **Fits the context and proposal rules to multi-file web projects**, without weakening any guard: one shared file policy (the XR-04 item deferred since Phase 3), the common web file types, more sensitive names and excluded folders, a scan of context file contents for secrets, and limits the owner can raise in the registry.
3. **Makes the apply flow safe for projects with real integrations**: proposals that change dependency or build files are flagged, and the approval request makes the owner confirm that verification runs against test or sandbox services, never live ones.
4. **Defines the pilot**: what is recorded, how a failure is reported, and how the FR-405 criteria for promoting the `/harness` skill are counted.

**The harness stays project-agnostic** (`AGENTS.md`, Purpose). Nothing in Phase 8 names a target, a client, a business domain or a stack-specific workflow. Generic lists of file types and dependency file names are allowed (NFR-803).

**Out of scope `[X]` for Phase 8:** any project-specific code, template, prompt or config (bookings, orders, shipping, invoicing, a given framework's scaffolding); the harness running a verification command, installing dependencies or starting a target's server (Phase 6 FR-601 is unchanged); containers or sandboxes managed by the harness; changes to the agent prompts in `.ai/agents/` (deferred until the pilot has measured them, RK-805); a `delete` action or partial-edit (patch) proposals; new provider types, streaming, embeddings or automatic context selection (roadmap `[X]`/`[O]` as before); a GUI; a PowerShell 7 port; promoting the skill to user level (a decision after the pilot, D-812).

## Context

**Verified in code at `cea7e69`** (FACT, read for this draft):

- **Three copies of the file policy.** The excluded directories, the sensitive-name patterns and the extension allowlist exist in `scripts/scan-repository.ps1` (lines 65 to 94: directories and sensitive patterns), `scripts/build-context.ps1` (lines 57 to 78: extensions, three special names, sensitive patterns) and `scripts/lib/proposal.ps1` (lines 73 to 94, plus the protected paths of D-520 at lines 96 to 98). A comment at `proposal.ps1` line 74 says `test-proposal.ps1` checks that the lists are equal. XR-04's "one shared policy" is still deferred (D-302).
- **The lists today.** Excluded directories: `.git`, `node_modules`, `vendor`, `dist`, `build`, `coverage`, `.next`, `.nuxt`, `.output`, `.venv`, `venv`, `__pycache__`, `bin`, `obj`, `logs`, `.aws`, `.ssh`, `.kube`, `.azure`. Sensitive names: `.env` and `.env.*`, `*.pem|key|p12|pfx|ppk`, `id_rsa*`, `id_ed25519*`, `*.bak|backup|tmp|swp`, `credentials*`, `secrets*`, `.npmrc`, `.pypirc`, `.netrc`. Allowed extensions: `.md .txt .json .yaml .yml .toml .xml .html .css .scss .js .jsx .ts .tsx .vue .php .py .ps1 .sh .sql .go .rs .java .cs .c .cpp .h .hpp .rb .swift .kt .dart`, plus the names `.gitignore`, `Dockerfile`, `Makefile`. Missing for common web stacks, among others: `.mjs`, `.cjs`, `.mts`, `.cts`, `.svelte`, `.astro`, `.htm`, server-side template types (`.ejs`, `.hbs`, `.njk`, `.jinja`, `.j2`, `.twig`), `.graphql`, `.prisma`, `.ini`, `.cfg`, and the names `Procfile`, `.dockerignore`, `.editorconfig`, `.nvmrc`.
- **Context limits.** `build-context.ps1` takes `-MaxTotalChars` (default 24000) and `-MaxFileBytes` (default 20000); the CLI always uses the defaults (`cli.ps1` line 3145). No registry key changes them. XR-03's derived budget `C - R - S` is not built (D-302). **Revision 2:** package D added the optional registry section `limits` (FR-808); the CLI passes `-MaxTotalChars` and `-MaxFileBytes` to `build-context.ps1` only when a value differs from the default, so a registry without the section makes the call of before (code: `scripts/lib/cli.ps1`, `Get-HarnessCliEffectiveLimits`). The `context` command, which never loaded `.ai\config.json`, now reads the registry when the file exists: a config that exists but does not load stops `context` with `registry_invalid` (exit 2, stages skipped); without a config file it keeps the defaults (report package D, O-D2).
- **Proposal limits** (`proposal.ps1` line 36, D-502): at most 5 files, 20000 bytes per file, 24000 characters in total, 64000 raw characters. Actions are `create` and `replace` only, and `replace` needs the full current file in the context (FR-502). So a file larger than 20000 bytes can never be replaced by a proposal.
- **The prompt budget of the shipped config** (`.ai/config.json`): every profile has `contextWindow` 16384; `reservedOutputTokens` is 4096 for `fast` and 6144 for the other two; `defaults.charsPerToken` is absent, so 3.5 applies. The developer prompt always carries `.ai/agents/developer.md` (5,918 bytes), `.ai/rules/agent-contract.md` (3,445 bytes) and the harness's own `AGENTS.md` (4,463 bytes, sent as `project-instructions` by `propose-change.ps1` line 84 and `run-agent.ps1` line 45 for every target; roadmap Q-06). **Revision 2, correction:** `defaults.charsPerToken` is **present and 4.0** in the shipped `.ai/config.json` (line 16; the "absent, so 3.5" above was wrong or went stale; package D, O-D3), and `safetyMarginRatio` is 0.10. The fixed parts of a `develop` prompt measured in characters from the golden prompts are 14,369 (the three files at 5,918, 3,435 and 4,447 characters, the template 511 and the context framing 58), not 13,826 bytes. With `deep` at `contextWindow` 16384 the room is `(16384 - 6144 - 1639) x 4.0` = 34,404 characters, not 35,840, so about 14,700 characters of repository context fit after a 5,000-character spec and a 300-character task (package D, "Numbers that matter"; an estimate from the engine's formula, not a measurement). **Since D-818 (2026-12-11) `deep` and `review` have `contextWindow` 32768** (`reservedOutputTokens` 6144 unchanged): room `(32768 - 6144 - 3277) x 4.0` = 93,388 characters and about 73,700 characters of repository context under the same spec and task (same estimate); `fast` stays 16384. `limits.context` raised above about 14,700 characters changes nothing on a 16384 window, because the budget refuses first (XR-03); on 32768 it is useful up to about 70,000. **Revision 3: since D-819 (2026-12-12) `deep` and `review` have `contextWindow` 40960** (`reservedOutputTokens` 6144 unchanged): room `(40960 - 6144 - 4096) x 4.0` = 122,880 characters and about 103,200 characters of repository context under the same spec and task (same estimate). The pilot showed that this room is not the whole story: the model's thinking is part of its output and is not covered by `reservedOutputTokens` or the budget check, so a `develop` prompt well inside the room can still be cut (D-819; "Deferred and Still Open", item 21).
- **Verification is text to the harness.** `proposal check -Verify <file>` reads lines `<workingDirectory>|<command>` (at most 10 lines, 16 KB; `application.ps1` lines 48 to 178): the working directory must be `.` or an existing relative directory of the target, and each command 1 to 1,000 characters with no control or bidi character. The harness never runs them (NFR-603); Claude Code runs the approved lines in a subshell, and `record` stores what was reported (`reported-by-executor`). Nothing in the harness depends on the target's language: a Node line (`npm test`) and a Python line (`python -m pytest`) are handled the same way.
- **Proposal path rules** (`proposal.ps1` lines 603 to 648): excluded directories, the target's `.ai-harness\`, sensitive names, protected tooling paths (`.claude`, `.github`, `.vscode`, `.devcontainer`, `.husky`, `CLAUDE.md`, `CLAUDE.local.md`, `AGENTS.md`, `.mcp.json`, `.gitattributes`, `.gitmodules`) and the extension allowlist. Dependency files (`package.json`, `requirements.txt`, `pyproject.toml`, `composer.json` and the like) are ordinary files: a proposal may change them, and nothing flags it. **Revision 2:** a proposal may still change them, but `dependency_file_changed` and `build_config_changed` now flag them (FR-810), for `FILE:` blocks and for `CHANGES TO EXISTING FILES` items alike. The sensitive-name, excluded-directory and extension lists of this bullet now come from `scripts/lib/file-policy.ps1` and have grown (FR-804 to FR-806); the protected paths are unchanged.
- **The opt-in file's protection.** `.claude/settings.json` has an Edit `deny` rule for the opt-in file and a `PreToolUse` hook whose Bash `if` filters list five case spellings of the file's key word (lines 118 to 142) and whose PowerShell filter lists one. No `Read` deny rule covers the opt-in file (m-4 notes the Read tool is not covered). **Revision 2:** all three parts of this bullet changed. A `Read` deny rule for the opt-in file was added (package A), with 24 more `Read` rules for the twelve FR-806 sensitive names (`**/` and `//**/` forms; package A2, O-B4), so `deny` holds 64 rules. The key-word `if` filters are gone (package F2, D-804): the `PreToolUse` entry (matcher `Bash|PowerShell`) holds one handler with no `if` filter, and `scripts/hooks/check-harness-cwd.ps1` decides ignoring case. Package F's live probe had shown the Bash `if` filter to be case-sensitive (Claude Code 2.1.341). The cost is one `powershell.exe` start per Bash or PowerShell call, about 345 ms on the owner's PC (report F2). The final QA re-probed in a session that loaded the new settings: the control and the mixed-case probe were blocked in Bash, and the mixed-case probe in PowerShell (report final QA).
- **The console text.** `propose-change.ps1` lines 197 and 273 and `run-agent.ps1` lines 153 and 226 print "Sending task to Ollama..." and "=== END OLLAMA ERROR ===" for every provider (m-3). **Revision 1:** the Phase 7 polish (`3f11145`) changed this: both scripts now print the lines of `Get-AgentStepConsoleLines` (`scripts/lib/providers.ps1`), which name the provider, its type and its location for a step that is not the implicit `ollama` provider (FR-801).
- **Claude Code files.** `CLAUDE.md` is 7,471 bytes (limit 8,192: 721 bytes left). **Revision 2:** with the rule of FR-811 item 3 it is 7,551 bytes (641 left; code, checked on `d88b4f2`). `.claude/skills/harness/SKILL.md` is 20,370 bytes; its step 8 and "Applying a proposal" part fix the content of the approval request (D-614).
- **Retention.** Nothing deletes `runs\`; each run keeps `inputs\task.md`, `inputs\context.txt` (the target's file contents), the proposal files and the backups (README "Retention of `runs\`").
- **Run history** (the main checkout's `runs\`, read by folder name and manifest fields only): 20 runs, all on throwaway targets made for the phase tests (`p3-live-target`, `p4-target`, `p5-target`, `p6-target`, `p7f-target`); 10 `develop` runs (one of them an early unsupported-stage run with no target), one proposal applied and recorded (`p6d-dev`, Phase 6 package D); the largest live proposal seen has 2 files (`p5eval-1`, Python). No run used a real project. No promotion report `docs/audits/*promotion*` exists.

**Phase 7 final QA findings that Phase 8 takes up** (FACT, from the report): M-1 (the `anthropic` and `openai-compatible` transports never reached a real server; only `claude-cli` ran live), m-1 (AC-707 test breadth), m-2 (README gaps), m-3 (console text), m-4 (the hook filter's case sensitivity was never checked; the Read tool is not covered). m-5 to m-7 need no work (recorded for completeness, accepted deviations, or no consequence). **Revision 1:** the Phase 7 polish (`3f11145`, report `docs/audits/2026-12-09-phase7-polish.md`) already did m-1 (FR-803), m-2 and m-3 (FR-801) and also m-5 (literal AC-708 values); M-1 and m-4 remain for Phase 8.

**Roadmap position** (FACT, `docs/roadmap/modernization-roadmap.md`): FR-405 (line 541) promotes the skill to user level only after at least 3 complete workflows on at least 2 target projects, at least 1 correctly reported failure, no writes outside the allowed folders and explicit approval; O-17 (those criteria) and O-06 (commit or ignore `<target>\.ai-harness\`) are still open; "secret-content scanning" and "run cleanup" are `[O]`; XR-04 says the shared sensitive-file policy "may be extended but never weakened". The roadmap names no Phase 8; Revision 1 records Phase 8 in the roadmap, as D-801 decided (an entry in section 5 and the scope table).

**Estimate, not a fact** (`[CLAUDE REVIEW]`, from the file sizes above): with the shipped `deep` profile the prompt has about (16384 - 6144) x 3.5 = 35,840 characters. The three fixed instruction files take 13,826 bytes, so a full 24,000-character context and an approved spec of several KB do not fit together; the practical context for `develop` is roughly 10,000 to 16,000 characters, a handful of small files. Raising the harness limits alone does not help: the owner's `contextWindow` decides (D-807: the owner tries a larger one for `deep`).

## Functional Requirements

### FR-801 - README and console fixes from the Phase 7 QA

**Source:** FACT
**Basis:** Phase 7 final QA m-2 and m-3
**Scope:** `[M]`
**Status (Revision 1):** items 1 and 2 were done in the Phase 7 polish (`3f11145`), checked in master's `README.md` and in `Get-AgentStepConsoleLines` of master's `scripts/lib/providers.ps1`. What is left of this requirement is the checks of AC-801 (below). Package A is smaller for this reason.

1. The README's Commands table and switch sentence list `-NoEscalation`; the failure-category list of "Exit codes, categories and output lines" lists the ten Phase 7 run categories; the "Usage report" part mentions the remote source of Phase 7 FR-712. The Phase 7 spec's `Status:` line is left to the owner (it is a spec of a closed phase). **Done in the Phase 7 polish (`3f11145`):** the switch sentence lists `-NoEscalation` (and `-NotVerified`, which it also lacked); the `specify`, `revise` and `develop` rows list `-NoEscalation`; the category list names the ten Phase 7 categories; "Usage report" has the paragraph "Remote via harness (Phase 7)". The Phase 7 spec's `Status:` line was left alone: the polish appended a dated "Status Notes" section to that spec.
2. The console lines of `propose-change.ps1` and `run-agent.ps1` that say "Ollama" name the provider type and location of the step instead (for example "Sending task to provider 'x' (anthropic, remote)..."), using only the registry's provider name, type and `location`; never a URL, a key name or a key. The manifest, the egress record and the `ERROR:` lines are unchanged. **Done in the Phase 7 polish (`3f11145`):** the function `Get-AgentStepConsoleLines` returns the sending line (`Sending task to <name> (<type>, <location>)...`) and the two lines that frame an error (`=== PROVIDER ERROR ===`, `=== END PROVIDER ERROR ===`); the implicit `ollama` provider keeps its legacy lines byte for byte (Phase 7 FR-718); `propose-change.ps1` and `run-agent.ps1` print these lines. The polish also changed the opening frame line, which this item did not name. Two cases of `test-escalation.ps1` ("m-3") check the output of a remote `develop` step.

### FR-802 - The opt-in file's guard: filter case and the Read tool

**Source:** FACT
**Basis:** Phase 7 D-705, D-719; final QA m-4; D-804
**Scope:** `[M]`
**Status (Revision 2):** items 1 and 2 done and checked. Item 1: package A (the `Read` deny rule with the `Edit` rule's path form; README lists it). Item 2: the probe (package F) showed the Bash `if` filter case-sensitive, so package F2 made the D-804 change (one handler, no `if` filter; see Context, "The opt-in file's protection") and the final QA's live re-probe confirmed it. Item 3 unchanged. **Not verified live, by rule:** that the `Read` deny rules really stop Claude Code's Read tool on the opt-in file and on the new sensitive names; the offline checker models the documented rules (see "Deferred and Still Open").

1. A `Read` deny rule covers the opt-in file, with the same path form as the existing Edit deny rule. The README's Permissions table lists it.
2. The case sensitivity of Claude Code's Bash `if` filter is established by a live probe (FR-812 item 3) that names only a harmless token, never the file. If the filter is case-sensitive, the guard is changed as D-804 decided (drop the key-word `if` filters and let the hook match case-insensitively on every Bash and PowerShell call); if it is not, the README records the result and the five spellings may stay.
3. `CLAUDE.md` keeps its rule "never read, write or name the opt-in file" unchanged.

### FR-803 - Canary breadth of AC-707

**Source:** FACT
**Basis:** Phase 7 final QA m-1
**Scope:** `[O]`
**Status (Revision 1):** done in the Phase 7 polish (`3f11145`, commit `aab1891`); nothing is left for package A.

The Phase 7 canary case also searches the outputs of `status -Json` and `doctor`, for the plain and the Base64 form of the canary.

**Done in the Phase 7 polish (`3f11145`), checked in master's `scripts/test-escalation.ps1`:** in the real-children case, the generated key is searched, in plain text and in Base64, in `status -Json`, the `status` text, `doctor -Json`, the `doctor` text, the manifest and every file under the run folder; both JSON outputs are asserted non-empty. **Limits of what was done** (not part of FR-803's text): the Base64 form searched is the one aligned at the start of the key (as in `test-providers.ps1`); the other half of QA m-1, a sweep of the temp target, `ApplicationData`, `LocalApplicationData` and the console as one pass, was not added.

### FR-804 - One shared file policy

**Source:** PROJECT
**Basis:** XR-04 (deferred by D-302); the three copies listed in Context
**Scope:** `[M]`

1. A new library file `scripts/lib/file-policy.ps1` holds the one definition of: the excluded directories, the sensitive-name patterns, the allowed extensions and special names, and the protected tooling paths of D-520. It holds data and pure functions only (no file access, no process start), in the style of NFR-503.
2. `scan-repository.ps1`, `build-context.ps1` and `proposal.ps1` take the lists from it; no other copy remains. The existing equality check of `test-proposal.ps1` is replaced by a static test that no list literal is left in the three files.
3. The policy can be extended but never weakened (XR-04): a later edit that removes an excluded directory, a sensitive pattern or a protected path fails a test that pins the Phase 8 minimum lists.

### FR-805 - Common web file types

**Source:** USER
**Basis:** the brief (context selection for a multi-file web project); D-805
**Scope:** `[M]`

The allowed extensions and special names of FR-804 gain the common web types, as D-805 decided (option (a)). The set: `.mjs`, `.cjs`, `.mts`, `.cts`, `.svelte`, `.astro`, `.htm`, `.ejs`, `.hbs`, `.njk`, `.jinja`, `.j2`, `.twig`, `.graphql`, `.gql`, `.prisma`, `.ini`, `.cfg`; and the names `Procfile`, `.dockerignore`, `.editorconfig`, `.nvmrc`, `.python-version`. Every other guard still applies to them (NUL bytes, size, reparse points, sensitive names). Lock files and data files (`.lock`, `.csv`, `.sqlite`, `.db`) are not added.

### FR-806 - More sensitive names and excluded folders

**Source:** ASSUMPTION
**Basis:** XR-04; client web projects hold credentials and personal data in well-known places; D-805
**Scope:** `[M]`

1. Sensitive-name patterns gain, as D-805 decided: `wp-config.php`, `.htpasswd`, `*.keystore`, `*.jks`, `*.p8`, `*.tfvars`, `*.tfstate`, `service-account*.json`, `*.sqlite`, `*.sqlite3`, `*.db`, `*.dump`. A sensitive file is left out of the scan, refused by the context stage and refused as a proposal path, as today.
2. Excluded directories gain: `.svelte-kit`, `.turbo`, `.cache`, `.parcel-cache`, `.pytest_cache`, `.mypy_cache`, `.tox`, `.terraform`, `target`. Folders that hold user uploads or personal data in common frameworks (for example `uploads`, `media`, `storage`) are not excluded by name, because the same names hold source in other projects; the README tells the owner to leave them out of `-Include` (FR-811).
3. `.env.example` and `.env.sample` stay sensitive (they match `.env.*`); the task text names the variables a change needs (D-805).

### FR-807 - Secret scan of context file contents

**Source:** ASSUMPTION
**Basis:** roadmap `[O]` "secret-content scanning"; Phase 7 RK-705; client projects with payment and shipping integrations; D-806
**Scope:** `[M]` (D-806: refuse before any model call, local or remote)

1. Before any model call, the context stage reads each selected file's text and searches it for a fixed list of high-confidence secret formats, defined once in `file-policy.ps1`: a PEM private-key header, and the documented token prefixes of common cloud, payment, source-hosting and AI providers (the package lists each format with its source and date; A-802).
   **Revision 2:** the list holds 13 formats, each `{ id; pattern }` in `Get-HarnessFilePolicySecretFormats` (code): nine formats whose prefix or label a provider documents (`pem-private-key`, `aws-access-key-id`, `github-token`, `github-fine-grained-pat`, `gitlab-access-token`, `stripe-secret-key`, `stripe-webhook-secret`, `anthropic-admin-key`, `slack-token`; package C lists each with its source of 2026-12-09), and four **observed, not documented** forms added by the owner's decision D-815 (`anthropic-api-key`, `openai-project-key`, `openai-service-account-key`, `openai-admin-key`). `pem-private-key` also matches the traditional EC and DSA headers and the PGP private key block header (D-816). Most minimum token lengths (20 to 36 characters after the prefix) are the packages' own conservative bounds, not documented values (O-C2). Not in the list, and not found: npm tokens, Google API keys (`AIza`) and SendGrid keys (no documented shape), and a secret that is split, encoded or in another format (RK-802).
2. A match refuses the run before any model call: `context_invalid`, detail `secret_detected`, exit 2. The message names the file, the line number and the format's id, never the matched text or the line (NFR-806). It is refused whether a step of the run is `local` or `remote` (D-806). **Revision 2:** the "detail" is the first word of the error message (`secret_detected: <path> line <n> matches the secret format '<id>'; ...`), as `price_missing` is for Phase 7; the manifest's error object has no `detail` field and `run-manifest.schema.json` is unchanged (O-C3). The scan runs in `build-context.ps1`, which has no provider input, so it cannot tell `local` from `remote` and refuses both by construction; no test runs a remote step (O-C4).
3. There is no override switch. The owner removes the secret from the file or leaves the file out of `-Include`.
4. Generic patterns (for example `password = "..."`) are not searched: their false positives would make the scan ignored.

### FR-808 - Limits the owner can raise

**Source:** USER
**Basis:** the brief (context limits for a multi-file project; proposals with several files); D-502; D-807
**Scope:** `[M]`

1. Registry v2 gains an optional section `limits` with `context {maxTotalChars, maxFileBytes}` and `proposal {maxFiles, maxFileBytes, maxTotalChars}`. Without the section every limit is today's (24000, 20000, 5, 20000, 24000) and every existing golden is unchanged (NFR-802).
2. Each value is an integer in a bounded range (maxima: `context.maxTotalChars` 120000, `context.maxFileBytes` 60000, `proposal.maxFiles` 10, `proposal.maxFileBytes` 60000, `proposal.maxTotalChars` 120000; minimum 1); a value outside it is `registry_invalid` with the key's path. `proposal.maxFileBytes` may not be larger than `context.maxFileBytes` (a file that cannot be in the context cannot be replaced), else `registry_invalid` (`limits_inconsistent`).
3. The context stage passes the effective limits to `build-context.ps1`; `proposal-parse` uses the effective proposal limits; the manifest records both sets under the stage (`limits`), and `config -Json` shows them. **Revision 2:** "under the stage" is built as the same `limits` object on the two stages that apply a limit, `context` (when it runs) and `proposal-parse`, so every `develop` manifest shows it on `proposal-parse` (O-D6); the schema's `maximum` is documentation only, the registry enforces the bounds (O-D5); `maxRawChars` stays 64,000 and is not a registry key, so a `proposal.maxTotalChars` near its maximum is never reached (O-D1); an explicit JSON `null` or `[]` for `limits` counts as an absent section (O-D8). The context stage is one function (`Invoke-HarnessCliIncludeStages`) shared by `context`, `specify -Include` and `develop -Include`, so all three use the effective context limits.
4. The context-window budget of the engine (XR-03) still decides whether a prompt is sent: raising a limit never bypasses it.

### FR-809 - Budget preview for a context

**Source:** ASSUMPTION
**Basis:** the Context estimate; D-807
**Scope:** `[O]` (D-807: it stays optional; built only if the owner asks for it in package D)

**Status (Revision 2):** not built, deferred (D-807). With the shipped config the owner learns that a context does not fit only from the `develop` refusal (`context_budget_exceeded`, exit 2, nothing sent; O-D7).

`context -TargetPath <t> -Include <paths>` also reports, per agent that would receive the context (`spec`, `spec-reviewer`, `spec-reviser`, `developer`), the estimated prompt characters against the profile's room, using the engine's own estimate, so Claude can choose a context that fits before a long run. It adds a manifest key and a console line; it calls no model.

### FR-810 - Flags for dependency and build files in a proposal

**Source:** ASSUMPTION
**Basis:** the brief (ergonomics of proposals and the apply flow); Phase 5 FR-502; D-808
**Scope:** `[M]`

1. `file-policy.ps1` holds a generic list of dependency manifest and lock file names (`package.json`, `package-lock.json`, `pnpm-lock.yaml`, `yarn.lock`, `requirements*.txt`, `pyproject.toml`, `poetry.lock`, `Pipfile`, `Pipfile.lock`, `composer.json`, `composer.lock`, `Gemfile`, `Gemfile.lock`, `go.mod`, `go.sum`, `Cargo.toml`, `Cargo.lock`) and of build and test configuration names (`Makefile`, `Dockerfile`, `docker-compose*.yml`, `conftest.py`, `pytest.ini`, `setup.cfg`, `tox.ini`, `jest.config.*`, `vitest.config.*`, `vite.config.*`, `webpack.config.*`).
2. `proposal-parse` adds the warning `dependency_file_changed` for each proposed file that matches the first list, and `build_config_changed` for the second. The status of the proposal does not change (a `valid` proposal stays `valid`). The warnings are in `proposal.json` and the manifest. **Revision 2:** package E read "each proposed file" as each `FILE:` block (`files[]`) only; the final QA found that a proposal with `FILE: None` and a change item such as "`package.json`: add the dependency ..." (the case of a manifest too large for the context, see Edge Cases) got no warning. The pre-pilot package fixed it (`0b87e0c`): `Test-HarnessProposal` runs the same function over the paths of `files[]` and of `changes[]`, once per path (a path named by both lists warns once), and `proposal check` repeats the flag once per path for every item kind. Flags still go by file name at any depth (`web/package.json` counts); a manifest under another name is not flagged, and the two lists are not pinned against removal (O-E2, O-E3).
3. `proposal check` repeats them in its output, so the approval request can name them.

### FR-811 - Real-project guidance and the approval request

**Source:** USER
**Basis:** the brief (secrets in targets, data protection of client code, the apply flow); Phase 6 D-614; D-802, D-808, D-809, D-811
**Scope:** `[M]`

1. **The approval request** of the skill (`/harness`, "Applying a proposal") also states, for the owner to answer in the same approval message: (a) every `dependency_file_changed` and `build_config_changed` warning; (b) that installing or updating dependencies is the owner's own step and is never one of the approved verification lines (D-808); (c) a question whether the target's environment for these verification lines uses only test or sandbox services and credentials (payment, e-mail, shipping, invoicing or any external API). Without the owner's explicit "test only" answer, Claude proposes the application with `-NotVerified` instead of running the lines (D-809).
2. **A README part "Real projects"** states: the default is that no target content leaves the machine (no opt-in, no remote profile); the remote policy for client code decided in D-802 (own pilot project: remote allowed with the opt-in; a client's project: local only unless the client has agreed in writing that its code may be sent to that provider, an agreement the owner keeps outside the harness); what `runs\` keeps and that the owner deletes a client's run folders at the end of the work (D-811); the choice about `<target>\.ai-harness\` in a client repository (D-811: not committed unless the client wants it; the owner adds it to the target's `.git/info/exclude`); the use of sandbox credentials; how to slice a feature into specs whose proposals fit the limits (one spec per slice, a few files each); how to give the agents the target's own conventions (its README or contributing file through `-Include`); and that the harness's `AGENTS.md` is sent to the agents as generic engineering rules (Q-06).
3. **`CLAUDE.md`** gains at most one rule, if the 721 bytes allow it: "Never run a verification line against live external services; ask the owner." Everything else goes to the skill and the README (NFR-807). **Revision 2:** done (package E); `CLAUDE.md` is 7,551 bytes, 641 under the limit. The "test only" answer of the owner is not checked by anything (O-E1, RK-801); in package F the owner first took the question for a request for data and answered once it was explained as a question about the environment, which is why the protocol's "Before each session" explains it in advance (FR-813).

### FR-812 - Live checks before the pilot

**Source:** USER
**Basis:** the brief (M-1, m-4; Node or Python verification); Phase 7 AC-714; D-803, D-804
**Scope:** `[M]`
**Status (Revision 2):** done in package F (2026-12-10, report `docs/audits/2026-12-10-phase8-f.md`), with the owner present, mode `default`, Worktree off. Differences from the text below, all recorded in that report: (1) the owner decided D-803 (a), so both HTTP types were checked live (D-817); (2) the throwaway targets were made in a folder of the owner's user profile, not in `TEMP`, because the desktop app virtualizes what Claude writes under `%LOCALAPPDATA%` and the owner's shell could not see or delete targets made in `%TEMP%`; (3) the Python runner was `python -m unittest discover -s tests -t .` (pytest was not installed and installing is the owner's step, D-808) and the Node runner was `npm test`; (4) every run used `-Profile`, so no chain applied and no remote step reached the Node and Python targets (the remote call was made on a third target, `http`); (5) the `openai-compatible` call found that Ollama's `/v1` endpoint ignores `contextWindow` and cuts the prompt without an error (F-1; fixed as the `prompt_truncated_suspected` warning, see "Phase 8 Record"); (6) item 3 found the Bash `if` filter case-sensitive (F-2; fixed in package F2). A-801 and A-803 are answered in "Assumptions". The targets were deleted by the owner afterwards.

One package with the owner present, in permission mode `default`, Worktree off:

1. **HTTP provider types (M-1)**, as D-803 decided (option (b)): one `openai-compatible` call to a loopback server (for example Ollama's OpenAI-compatible endpoint, A-801), which is `local`, costs nothing and needs no opt-in. The `anthropic` type is checked live before its first real use: one call with a run limit of 0.05 USD and a throwaway target. D-803 accepts option (a) instead (both checks in this package) if the owner plans to use `anthropic` in the pilot; the owner's message does not say so, and the package asks before it starts. The owner sets the key and the opt-in; the session never reads either.
2. **End-to-end on two throwaway targets made in `TEMP`** (not stored in the harness): one Node project and one Python project of a few files each, with a test runner. Each runs `specify`, `approve`, `develop`, `proposal check`, the apply with one approved verification line (`npm test`, `python -m pytest`), and `record`, with the footprint check of the README ("Promotion to a user-level skill"). Each target is deleted afterwards.
3. **Hook filter probe (m-4)**: a command that names only a harmless token in mixed case under the filter's pattern, to see whether the hook starts. The result goes to the package report and the README.

### FR-813 - Pilot protocol and the FR-405 evidence

**Source:** USER
**Basis:** the brief (the pilot; FR-405 criteria); roadmap O-17; D-812
**Scope:** `[M]`

1. A document `docs/pilot/protocol.md` defines, for the owner's pilot and later projects: what a "complete workflow" is (`specify` or an owner-written spec, `approve`, `develop`, `proposal check`, the apply, and `record` with a verification entry or `-NotVerified`); what each workflow records (run ids, exit codes, categories, warnings, the share of the proposal Claude or the owner had to change, the time per stage, the footprint check); and how a failure is reported (exit code, category and message as recorded).
2. A template `docs/pilot/report-template.md` has one row per workflow, with a target label (never a client name or path) and the columns of the README's promotion evidence.
3. The protocol states which runs count for FR-405 (D-812: only runs on real projects, the pilot and a second project; the phase test targets do not) and that the promotion itself is a separate owner decision after the pilot; there is no promotion before or during the pilot.
4. Neither file contains anything about a specific project, client or business.

**Status (Revision 2):** done in package G (2026-12-10) and extended after it. `docs/pilot/protocol.md` also holds a "Before each session" checklist of eight items taken from the live package (Ollama and `doctor`, `OLLAMA_CONTEXT_LENGTH` for `openai-compatible`, the `prompt_truncated_suspected` warning, mode `default` and Worktree off, an opt-in entry that lists every part including the reviewer's `specification`, the "test only" question explained as a question about the environment, temporary `.ai/config.json` edits reverted before any commit, the footprint baseline). The README links `docs/pilot/` from "Real projects" (pre-pilot, `d1b609a`); the skill and `CLAUDE.md` do not (they are protected; the owner decides). Revision 2 adds to the protocol that `record -NotVerified` exits 3 (`needs_human_input`, message "application not verified") by design and is not a failure of the workflow (code: `scripts/lib/cli.ps1`; case "AC-606 D-611 ... record -NotVerified" of `test-harness-apply.ps1`); `scripts/test-pilot-docs.ps1` pins the sentence. "Share of the proposal changed" is defined as counts of files with an optional line count, not one percentage (open point of package G).

### FR-814 - Per-target project file

**Source:** USER
**Basis:** the brief (per-project config); D-810
**Scope:** `[O]`, deferred until after the pilot (D-810: built after the pilot, if the pilot shows the need)

**Status (Revision 2):** not built, deferred until after the pilot (D-810).

An optional owner-written file `<target>\.ai-harness\project.json` may only narrow or suggest, never widen: `exclude[]` (more path patterns left out of the scan), `remote: "never"` (no `remote` step for this target, whatever the opt-in says), and `verify[]` (lines in the `-Verify` form that the skill offers in the approval request, labelled `[UNTRUSTED DRAFT]` like the model's suggestions, still needing the owner's approval of each line). An unknown key is a warning; a key that would widen a rule is refused. Proposals cannot write it (`.ai-harness\` is already excluded).

### FR-815 - A read-only diff of a proposal

**Source:** ASSUMPTION
**Basis:** the brief (ergonomics of multi-file proposals); D-813
**Scope:** `[O]`, deferred until after the pilot (D-813)

**Status (Revision 2):** not built, deferred until after the pilot (D-813); the skill uses `git diff --no-index`.

`proposal diff -TargetPath <t> -RunId <id>` prints, for each `replace` file, a line diff of the current file against the proposed one, and for each `create` file its line count. It reads only, writes nothing and runs no git. Until it exists, the skill uses the read-only `git diff --no-index -- <current> <proposed>` (D-813).

### FR-816 - Listing and deleting a target's runs

**Source:** ASSUMPTION
**Basis:** roadmap `[O]` "run cleanup"; client data in `runs\`; D-811
**Scope:** `[O]` (D-811: it stays optional; the owner deletes a client's run folders by hand until then)

**Status (Revision 2):** not built (D-811); the owner deletes a client's run folders by hand.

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

No harness code, config, prompt, test or document names a target project, a client or a business domain, or holds a workflow for one stack. Generic lists of file types, dependency file names and secret formats are allowed. Test fixtures are generic and made in `TEMP`. A static test searches the Phase 8 files for a list of forbidden words given by the owner (for example the pilot project's name), if the owner gives one (A-804). **Revision 2:** the test exists but covers only the two pilot documents, takes the list from a file outside the repository (`-ForbiddenWordsFile` or the environment variable `AI_HARNESS_FORBIDDEN_WORDS_FILE`), and is skipped, reported as not verified, while no list is given; none has been given, so the word half of NFR-803 has never run (see "Deferred and Still Open").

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
**Basis:** `CLAUDE.md` is 7,471 bytes at `cea7e69`; the limit is 8,192 (**Revision 2:** 7,551 bytes since the rule of FR-811 item 3, 641 left)

`CLAUDE.md` stays at or below 8,192 bytes; details go to the README and the skill.

## Acceptance Criteria

"Suite" names the suite of FR-817. A mutation proof is a temporary edit, the suite run, and a hash-checked revert.

### AC-801 - README and console fixes

**Source:** FACT
**Basis:** FR-801

Verifies: FR-801

**Status (Revision 1):** the behaviour is met by the Phase 7 polish (`3f11145`): the README holds the items; a fake-transport remote `develop` step prints the provider name, type and `remote` (cases "m-3" of `test-escalation.ps1`). Not in master, so left for package A: a static check of the README items (the Commands table, the category list, "Usage report"); a static check that neither script prints a fixed "Ollama" sending line; and a fake-transport remote run through `run-agent.ps1` (the polish covers the console text only through `propose-change.ps1`, because `run-agent.ps1` refuses a remote profile before the sending line).

**Status (Revision 2):** met (package A, then A2 and F2; final QA: `test-escalation.ps1 -Only AC-801` 13 passed). Corrections to the Revision 1 note: (1) the claim that `run-agent.ps1` "refuses a remote profile before the sending line" is not exact: called directly (no `-ResultFile`) it prints the sending line and then refuses with `egress_not_allowed`; called through the CLI, which passes `-ResultFile`, its step has the run's target and the remote step runs, which is the path the new case uses (package A, O-A2); (2) "no URL" was not met as worded until package A2 (O-A1): the legacy `Server: <ollama url>` line was printed for remote steps too; both scripts now print it only for the implicit `ollama` provider (a step whose provider has type `ollama` and another name is not implicit and would still print the registry's Ollama URL; the registry has no such profile, O-A4); (3) the review step's error header was still "=== OLLAMA ERROR ===" for any provider; package F2 fixed it in `review-spec.ps1` (F-4), and Revision 2 fixed the last place: `revise-spec.ps1` threw "Ollama request failed: ..." for any provider and now says "Provider request failed: ..." for a provider that is not the implicit `ollama` (the Ollama text is byte for byte as before; offline static test in `test-providers.ps1`). Its "Sending specification to reviser..." and `review-spec.ps1`'s "Sending specification to reviewer..." lines still do not name the provider (cosmetic).

A static check finds `-NoEscalation` in the Commands table, the ten Phase 7 categories in the category list and the remote source in "Usage report"; no line of `propose-change.ps1` or `run-agent.ps1` prints "Ollama" for a step whose provider is not of type `ollama`; a fake-transport run with an `anthropic` profile prints the provider name, type and `remote`, and no URL or key name.

### AC-802 - The opt-in guard

**Source:** FACT
**Basis:** FR-802

Verifies: FR-802

`.claude/settings.json` holds a `Read` deny rule for the opt-in file, checked by the offline Claude Code checker; the README lists it; the probe result of FR-812 item 3 is recorded in the live package report, with the change D-804 requires when the filter is case-sensitive.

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

For each listed format, a fixture file with a fake value of that format makes `context` and `develop -Include` exit 2 `context_invalid` with detail `secret_detected`, the file's path, line and format id; the fake transport records no call. A canary search of the console, the manifest, `runs\<id>\` and `logs\` finds neither the fake value nor its line. A file with look-alike text (a prefix without the full format) passes. With D-806 (b), a local-only run gives the warning instead. Mutation: disabling one format fails its case.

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

The package report records, for each call of item 1 that D-803 requires in this package: the run id, provider type, exit code, the egress record's presence for a `remote` call, and the spend counted; for each throwaway target of item 2: every run id and exit code, the approved verification line, its exit code as reported to `record`, the record's status, and an equal footprint before and after; for item 3: the probe command (without the file's name) and whether the hook started.

**Status (Revision 2):** met (package F report; the final QA read the run manifests and confirmed each exit code). "Equal footprint" was read as: the harness equal outside `runs\` and `logs\`, and each target different exactly by the approved paths. For the `anthropic` run the call succeeded and the answer passed validation, but the run exits 2 because the opt-in entry listed only the generator's parts and the reviewer's `specification` part was refused (`egress_not_allowed: optin_part_not_listed:specification`), agreed beforehand. The probe command was `( cd . && echo HaRnEsS.pS1 )` under a handler `if` of the form `Bash(*harness.ps1*)`; the hook did not start (case-sensitive), and after package F2 it is blocked in Bash and PowerShell.

### AC-810 - Pilot protocol

**Source:** USER
**Basis:** FR-813, NFR-803

Verifies: FR-813, NFR-803

`docs/pilot/protocol.md` and `docs/pilot/report-template.md` exist with the items of FR-813; a static check finds no path, client name or forbidden word (NFR-803) in them.

**Status (Revision 2):** partly met. Both files exist with the items of FR-813 and `scripts/test-pilot-docs.ps1` finds no drive, user or UNC path in them (mutation-proved). The forbidden-word half is **not verified**: the owner has not given a list (A-804), so the suite skips that part and `test-all` reports PASS WITH SKIPS.

### AC-811 - Optional items

**Source:** ASSUMPTION
**Basis:** FR-803, FR-809, FR-814, FR-815, FR-816

Verifies: FR-803, FR-809, FR-814, FR-815, FR-816

Only for the optional items the owner keeps (FR-814 and FR-815 are deferred until after the pilot, D-810 and D-813). Already met: the extended canary search finds no key in `status -Json` or `doctor` (FR-803, Phase 7 polish `3f11145`). For the others: the budget preview's numbers equal the engine's estimate for the same prompt parts; a `project.json` with a widening key is refused and `remote: "never"` refuses a remote step; `proposal diff` writes nothing (tripwire) and shows the expected lines for a fixture; `list -TargetPath` lists only that target's runs.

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
| `scripts/propose-change.ps1`, `scripts/run-agent.ps1` | console text: done in the Phase 7 polish (`3f11145`); package A adds only the checks of AC-801 | FR-801 | A |
| `.claude/settings.json`, `scripts/hooks/check-harness-cwd.ps1` | the Read deny rule; the filter change if D-804 needs it | FR-802 | A, F |
| `CLAUDE.md`, `.claude/skills/harness/SKILL.md`, `README.md` | the approval request, "Real projects", the README fixes | FR-801, FR-802, FR-811 | A, E |
| `docs/roadmap/modernization-roadmap.md` | the Phase 8 entry (Revision 1, D-801) | all | Rev 1 |
| `docs/pilot/protocol.md`, `docs/pilot/report-template.md` (new) | the pilot protocol | FR-813 | G |
| `scripts/test-file-policy.ps1` (new); the FR-817 edits | tests | FR-817 | all |
| This spec, `docs/audits/*phase8*` | traceability | all | all |

**Revision 2: files that the packages changed and this table did not list** (all named in a package report; none changes a requirement): `scripts/lib/providers.ps1` (F2: `Test-ProviderPromptTruncatedSuspected` and one call line in `Invoke-AgentProviderModel`; owner-approved), `scripts/review-spec.ps1` (F2: error header from `Get-AgentStepConsoleLines`), `scripts/revise-spec.ps1` (Revision 2: provider-neutral failed-request label), `scripts/lib/cli.ps1` (also: the `prompt_truncated_suspected` console line, the `auth_failed` hint of non-Ollama steps from the step's provider name and variable name, the flags on change items), `scripts/lib/config.ps1` and `scripts/lib/run-manifest.schema.json` (D: `limits`), `tests/lib/secret-fixtures.ps1` (new, C and A2: runtime fake secrets), `scripts/test-pilot-docs.ps1` (new, G: the AC-810 check), `scripts/test-harness-scan-context.ps1` (B, O-B1: a copy of `lib\file-policy.ps1` into two fake harness folders; an edit FR-817 item 2 did not name), `scripts/test-registry.ps1`, `scripts/test-providers.ps1`, `scripts/test-escalation.ps1`, `scripts/test-claude-integration.ps1`, `scripts/test-harness-develop.ps1`, `scripts/test-proposal.ps1` (new cases and the authorized edits), `README.md` (also D, for the `limits` part and two sentences that stated the fixed limits; A2 and F2 for the deny rules, the hook and the Ollama `/v1` note; pre-pilot for the link to `docs/pilot/`), `.claude/settings.json` (also A2: 24 more `Read` deny rules; F2: the hook entry), `docs/pilot/protocol.md` (also: the exit 3 of `record -NotVerified`), and two audit reports whose lines held a user folder (pre-pilot, now `%USERPROFILE%`).

Not modified: `.ai/config.json` (the owner's; a larger `contextWindow` or a `limits` section is the owner's edit; the owner raised `deep` and `review` to 32768 in `d88b4f2`, D-818, and to 40960 for D-819, Revision 3), `.ai/agents/*` and `.ai/rules/*` (no prompt change in Phase 8), `AGENTS.md`, `scripts/lib/application.ps1`, the existing goldens (NFR-802). **Revision 2 correction:** `scripts/lib/providers.ps1` was listed here as "already changed by the Phase 7 polish" and so as not modified in Phase 8; package F2 changed it (above).

## Execution Order

One package per session, each sized for one Pro-plan session. After each: its suites, `scripts\test-all.ps1` offline once as the final run, the mutation proofs its criteria name, a report `docs/audits/<date>-phase8-<pkg>.md`, a commit after each step, then **stop for review**. Nothing is pushed; the owner integrates.

| Step | Package | Needs | Live? | Exit check | Size |
|---|---|---|---|---|---|
| 0 | Owner decisions D-801 to D-814 (recorded in Revision 1); `phase7-done` tagged (`3a4f864`) and the polish merged (`3f11145`): both done; the owner merges Revision 1 and tags `phase8-base` | Rev 0 | no | recorded | short |
| 1 | **A** Phase 7 leftovers: the Read deny rule, and the checks of AC-801 (the README fixes, the console text and FR-803 were done in the Phase 7 polish, `3f11145`) | 0 | no | AC-801, AC-802 (offline part) | small |
| 2 | **B** one file policy, web types, sensitive names, excluded folders | A | no | AC-803, AC-804 | medium |
| 3 | **C** secret scan of context files | B | no | AC-805 | medium |
| 4 | **D** `limits` in the registry, effective limits in the manifest (and FR-809 if the owner asks for it, D-807) | B | no | AC-806 | medium |
| 5 | **E** dependency and build flags, the approval request, "Real projects", the `CLAUDE.md` rule | B, D | no | AC-807, AC-808 | medium |
| 6 | **F** live checks with the owner: HTTP types as decided, two throwaway targets end to end, the hook probe and its fix | E | **yes** | AC-809, AC-802 (live part) | medium |
| 7 | **G** pilot protocol and report template | F | no | AC-810 | small |
| 8 | Final QA by an independent session; tag `phase8-done` (owner) | all | no | AC-801 to AC-812 | medium |
| after the pilot | the `[O]` items the owner keeps (FR-814 to FR-816), each in its own package | 8 | no | AC-811 | small each |

**Revision 2: what was done** (merge commits of master, first-parent): Revision 1 `3007b49` (`phase8-base`); A `1c4be96`; B `6a7c2eb`; C `f198966`; the small package of three owner-approved points, A2 (O-A1, O-B4, O-C1) `628aa3e`; D `2d5afa4`; E `14e6179`; F, report `6cc0778`; F2 `0610d0b`; G `4d1b97a`; the final QA `1836159` (tag `phase8-done`); the pre-pilot fixes `f521d0a`. The minimal path of D-801 was not needed: every package ran in the order of the table; the small package (A2) and the pre-pilot package are not rows of it, they came from the owner's decisions on open points of the reports (D-815, D-816). All FR and AC of the table are met except what "Deferred and Still Open" lists; the final QA's verdict is "no blocker" (AC-810 partly met).

C and D both need only B, so they can run in either order. The minimal path of D-801 (packages A, E as documentation and approval request only, F, G) is the fallback if Phase 8 is not closed by the end of December.

## Edge Cases

- **A web file type is added that a target uses for data** (for example a large `.json` fixture with personal data). Selecting context stays Claude's explicit choice with a reason per file (skill step 2); the scan lists names only; FR-811 tells the owner to keep data files out.
- **A test file holds a fake key in a real format** (for example a payment test key). The secret scan refuses it whatever its purpose: test-mode keys of real providers are still credentials. The owner leaves the file out or the task describes it (FR-807 item 3).
- **A secret is split across lines or encoded.** Not found; the scan covers known single-line formats only (RK-802).
- **A proposal replaces `package.json` but the lock file is too large for the context.** The proposal cannot update the lock file; `dependency_file_changed` warns; installing is the owner's step, which updates the lock file outside the proposal (FR-811 item 1).
- **A raised `context.maxFileBytes` admits a file that the engine budget then refuses.** The run fails before sending, as today; the preview (FR-809) helps avoid it.
- **`proposal.maxFileBytes` larger than `context.maxFileBytes`.** `registry_invalid` (`limits_inconsistent`).
- **The owner answers "test only" but the target's environment uses a live key.** The harness cannot see it (it never reads `.env`); the owner's answer is the control, and the risk stays with the owner (RK-801).
- **A verification line needs a running service** (a database, a dev server). Starting it is the owner's step, outside the approved lines, like installing dependencies.
- **The hook filter is case-sensitive and a command spells the key word in an unlisted case.** Until the fix of D-804, the guard is `CLAUDE.md`'s rule and the deny rules; after it, the hook matches case-insensitively. **Revision 2:** the filter was case-sensitive (package F); the fix is made (package F2) and re-probed live (final QA). This case no longer exists.
- **The pilot project's name appears in a harness file.** The NFR-803 check fails, if the owner gave a word list (A-804).
- **A client repository already ships a `.ai-harness\` folder or a `project.json`.** The harness treats it as target content: specs in it are untrusted, and `project.json` (if FR-814 is built) can only narrow or suggest.

## Dependencies

- Phase 7 closed: `phase7-done` tagged on `3a4f864` and the polish merged (`3f11145`), both done; Revision 1 of this spec merged and `phase8-base` tagged (owner).
- Windows PowerShell 5.1.
- Package F only: Ollama with a local model; for the `openai-compatible` check, a loopback server with an OpenAI-compatible endpoint; for an `anthropic` check, the owner's key in an environment variable and an opt-in entry for a throwaway target (both set by the owner); Node.js with npm, and Python with pytest, on the owner's machine (A-803).
- The owner's pilot project, outside the harness, for the protocol's first use after Phase 8.

## Risks and Rollback

| ID | Risk | Mitigation |
|---|---|---|
| RK-801 | Verification runs against live external services (real payments, e-mails to customers, shipments, invoices) because the target's environment holds live keys. | FR-811 item 1 (c): the owner's explicit "test only" answer, else `-NotVerified`; the README part; the harness never reads `.env`. Residual: the owner's answer is not checked. |
| RK-802 | A secret in a format the scan does not know reaches a model. | Sensitive names (FR-806), the explicit `-Include` choice, local-only by default, the opt-in's parts for remote steps (Phase 7 FR-713); the scan is a second line, not a guarantee. |
| RK-803 | Verification executes model-written code (the tests themselves) with the owner's user rights. | Inherent to Phase 6; the reviews and the owner's approval of each run; the README suggests a separate Windows user, Windows Sandbox or a dev container for client code, run by the owner (not by the harness). |
| RK-804 | Client code or personal data leaves the machine or stays in `runs\` after the work. | No egress without the opt-in (Phase 7); D-802's policy; FR-811's retention guidance; FR-816 (optional). |
| RK-805 | The local models are too weak for real web features, and Phase 8 does not change the prompts. | The pilot measures it (FR-813: share of each proposal changed by hand); prompt work is a later phase with its own goldens (roadmap R-04). |
| RK-806 | Raising the limits makes runs much slower on the local GPU (larger `num_ctx`). | Limits change nothing unless the owner raises them; `doctor -LoadCheck` after a `contextWindow` change; the preview (FR-809). |
| RK-807 | The new sensitive names refuse a file that a project needs in the context (for example a `*.db` named file that is text). | Extension of the policy only; the owner describes such a file in the task; no override, by design (XR-04). |
| RK-808 | Phase 8 slips into January and delays the pilot. | D-801's minimal path; every package stops for review; the `[O]` items wait for the pilot. |

**Rollback of the phase.** Revert packages G to A in reverse order; remove `limits` from the owner's config if added. No data migration; reports and pilot documents can stay.

## Phase 8 Record

**Revision 2.** What the packages did beyond the text of Revision 1, as facts. Sources: the package reports in `docs/audits/` (`2026-12-09-phase8-a.md`, `-a2.md`, `-b.md`, `-c.md`, `-d.md`, `-e.md`; `2026-12-10-phase8-f.md`, `-f2.md`, `-g.md`, `-final-qa.md`, `-prepilot.md`; this revision's own report is `2026-12-11-phase8-rev2.md`) and the code of master. No row is a requirement; none changes a scope.

| # | What | Where it came from | Fact |
|---|---|---|---|
| 1 | **Warning `prompt_truncated_suspected`.** `Invoke-AgentProviderModel` (`scripts/lib/providers.ps1`) adds it for `openai-compatible`, `anthropic` and `claude-cli` when the reported input tokens are below **0.5** of the engine's own estimate (`ceil(prompt characters / charsPerToken)` of the profile). The reported count is `inputTokens` plus the cache read and cache write tokens (Anthropic counts cached tokens apart). No count, a count of 0 or no estimate gives no warning. It changes no status and no category; the CLI prints `WARNING: prompt_truncated_suspected: <stage>` and copies it to the stage and run warnings. The Ollama paths keep their FR-316 checks. | Package F, F-1; package F2, item 2 | **Why 0.5.** FR-316 measured healthy text at 3.9 to 5.4 characters per token. With the shipped `charsPerToken` 4.0 a whole prompt reports at least 4.0 / 5.4 = 0.74 of the estimate; a profile at 3.0 reports at least 0.56; an example ratio of 0.6 would warn on a healthy prompt for any profile at 3.2 or lower with a 5.4-characters-per-token tokenizer (the live `qwen3.5:9b` run: 5413 tokens for 29,342 characters). The live cut of package F reported 2050 of an estimate of 7336 (0.28). **Limit:** Ollama's `/v1` endpoint keeps about half its default window when it cuts (2050 of 4096), so a cut is caught only for a prompt estimated above about 4,100 tokens (about 16,400 characters at 4.0); a smaller prompt cut to more than half its size is not (see "Deferred and Still Open"). The README step (`OLLAMA_CONTEXT_LENGTH` at least the profile's `contextWindow`, then restart Ollama) is the real fix. |
| 2 | **The hook without `if` filters** (D-804 done). One handler, matcher `Bash\|PowerShell`, no `if`; the script decides ignoring case. | Package F (probe), F2, final QA (re-probe) | About **345 ms** per Bash or PowerShell call (three runs: 350, 345, 344 ms); before, a start only for commands that matched a filter. Accepted by D-804; a lighter starter would be a separate decision. |
| 3 | **Flags on change items** (FR-810). | Final QA finding 1; pre-pilot item 1 (`0b87e0c`) | `dependency_file_changed` and `build_config_changed` are raised for `files[]` and `changes[]` paths, once per path; `proposal check` repeats them. |
| 4 | **Targets in the user profile, not `%TEMP%`.** | Package F deviation 1 | The desktop app virtualizes what Claude writes under `%LOCALAPPDATA%`: files land in a private copy that the owner's shell cannot see or delete. A throwaway target that the owner must inspect or delete therefore goes in a folder of the user profile (package F did so). The same holds for any folder Claude makes directly in `%APPDATA%` or `%LOCALAPPDATA%`. |
| 5 | **Read deny rules.** One for the opt-in file; 24 for the twelve FR-806 names. | Package A; package A2 (O-B4) | `deny` holds 64 rules (it held 39 before Phase 8, 40 after package A). |
| 6 | **Console and error texts for non-Ollama providers.** `Server:` only for the implicit `ollama` step; `Provider request failed` in `review-spec.ps1` and `revise-spec.ps1`; the `auth_failed` hint in the manifest names the provider and the variable (`The provider anthropic-api refused the key in HARNESS_ANTHROPIC_KEY.`), never the value. | Package A2 (O-A1); F2 (F-3, F-4); Revision 2 | `Get-HarnessCliStepFailure` returns the hint for a failed step whose type is not `ollama`. |
| 7 | **Secret formats.** 13 formats; the PEM format covers the EC, DSA and PGP private-key headers. | Packages C, A2 (D-815); pre-pilot item 2 (D-816, `6f18a45`) | Fixtures are built at run time from split literals (`tests/lib/secret-fixtures.ps1`); a static case proves that no tracked file holds a full match. |
| 8 | **`limits` and the `context` command.** | Package D | See FR-808 and the Context bullet "Context limits". `doctor -LoadCheck` after a `contextWindow` change is the owner's step (RK-806; D-818 is that trial). |
| 9 | **New suites.** `scripts/test-file-policy.ps1` (B, C, E; 25 cases after the pre-pilot package) and `scripts/test-pilot-docs.ps1` (G; 16 cases after Revision 2, one skipped without a word list); cases added to `test-registry`, `test-proposal`, `test-harness-scan-context`, `test-harness-develop`, `test-providers`, `test-escalation`, `test-claude-integration`. `test-all.ps1` discovers the new suites. | Package reports | Final QA: `test-all` 41 suites discovered, 40 executed, 0 failed (`STATUS: PASS WITH SKIPS`); `test-spec-integration.ps1` is live and not run. |
| 10 | **Final QA mutation proofs.** Five (M1 to M4 and M2b): a format disabled, a sensitive name renamed, a protected name removed, a limit maximum raised, a dependency pattern renamed; each failed the suite that names it and was restored with an equal SHA-256. | Final QA | |
| 11 | **Owner's user folder in two reports.** Replaced by `%USERPROFILE%` in `docs/audits/2026-12-08-phase7-f.md` and `2026-12-10-phase8-f.md` (6 lines). | Final QA finding 6 (N-1); pre-pilot item 4 (`bb30281`) | Two tracked files still hold the owner's account name (a license line and a pull-request subject); not a folder, left unchanged; the pre-pilot report names them. |
| 12 | **Findings of the live package not addressed by a package:** F-5 (a rejected request is counted at the estimate, by design, FR-711), F-6 (the session's permission mode was found switched to `auto` once during setup; workflow commands waited until `default` was back), F-7 (the key setup was the hardest owner step; the README part on keys has no exact PowerShell steps), F-8 (local models needed a revision for each spec and their suggested verification lines did not match the runners; the independent review caught each), F-9 (no test pins one precedence rule of the throwaway Python target). | Package F; final QA finding 10 | F-8 is what the pilot measures (RK-805). |

## Owner Decisions

Decided on 2026-12-09. In Revision 0 these were the open questions OQ-801 to OQ-814, each with options and a recommendation. The owner answered "Sí, totes": the recommendation of every one is accepted. Each entry below is the recommended option as Revision 0 wrote it; the options not chosen are listed so that the choice stays traceable. A decision adds no requirement beyond the one the FR it names already states.

- **D-801 Scope and timing of Phase 8.** Decided: (b) Pilot-critical: packages A to G, then the pilot; `[O]` items after it. Fall back to (a) if Phase 8 is not closed by the end of December: the minimal path, packages A, E (documentation and approval request only, no flags), F, G, with the pilot from early January and the rest after the pilot. Also: Phase 8 is recorded in the roadmap (its scope table) before package A, as D-708 did for Phase 7 (done in Revision 1: `docs/roadmap/modernization-roadmap.md`). Not chosen: (c) Full, also FR-814 to FR-816 before the pilot.
- **D-802 Remote providers with client code.** Decided: (a) Pilot on the owner's own project: remote allowed with the opt-in; client projects: local only unless the client has agreed in writing that its code may be sent to that provider, an agreement the owner keeps outside the harness. This is a business and data-protection choice, not a technical one; this spec gives no legal advice. Not chosen: (b) local only everywhere; (c) remote allowed for any target with the opt-in.
- **D-803 The live check of the HTTP types (M-1).** Decided: (b) Only the loopback `openai-compatible` check now; `anthropic` before its first real use. The recommendation was (b), or (a) (both checks, `anthropic` with a 0.05 USD run limit) if the owner plans to use `anthropic` in the pilot; the owner's message does not say that the pilot uses `anthropic`, so package F does (b) and asks the owner before it starts (Open Questions). Not chosen: (c) none; the README keeps "only `claude-cli` verified live". **Revision 2:** resolved to (a) by D-817.
- **D-804 The hook filter (m-4).** Decided: (a) Probe first (FR-812 item 3); if case-sensitive, drop the key-word `if` filters and let the hook match case-insensitively on every Bash and PowerShell call (one PowerShell start per shell command); plus the Read deny rule in any case. Not chosen: (b) make that change now without the probe; (c) keep the five spellings and document the gap. **Revision 2:** done as decided: the probe found the filter case-sensitive (package F), the change was made in package F2, and the final QA re-probed it live (see "Phase 8 Record", row 2, for the cost).
- **D-805 The file policy lists.** Decided: (a) Add the recommended web types (FR-805), sensitive names and excluded folders (FR-806) to the built-in policy; `.env.example` stays sensitive. Not chosen: (b) the same, and let `.env.example` and `.env.sample` through (a weakening of XR-04); (c) only per-target additions through FR-814.
- **D-806 The secret scan.** Decided: (a) `[M]`: refuse before any model call, local or remote, with no override. A credential is never needed in a prompt, and the scan reports where it is without showing it. Not chosen: (b) `[M]`, refuse only when a remote step is possible, a warning for local-only runs; (c) stays `[O]`.
- **D-807 The limits.** Decided: (a) A `limits` section in the registry with the bounded ranges of FR-808, defaults unchanged; the owner separately tries a larger `contextWindow` for `deep` (for example 32768) with `doctor -LoadCheck` before the pilot; FR-809 (the preview) stays `[O]`. Not chosen: (b) derive the limits from each profile's window (the XR-03 budget), a larger change; (c) unchanged limits. **Revision 2:** the `limits` section is built (package D); the `contextWindow` trial is done and decided in D-818. **Revision 3:** the pilot moved it to 40960 (D-819).
- **D-808 Dependency changes.** Decided: (a) Flags (FR-810), and installing or updating dependencies is always the owner's own step, never an approved verification line: an install downloads and runs third-party code and changes files outside the proposal. Not chosen: (b) flags, and an install line may be approved like any other, marked in the request; (c) no flags.
- **D-809 Verification against external services.** Decided: (a) The approval request asks for an explicit "test only" answer; without it, `-NotVerified` (FR-811). Not chosen: (b) README guidance only.
- **D-810 The per-target project file (FR-814).** Decided: (a) `[O]`, after the pilot, if the pilot shows the need: deferred. Not chosen: (b) `[M]` in Phase 8 (one more package).
- **D-811 Client data kept by the harness and in the target (roadmap O-06).** Decided: (a) Client repositories: `<target>\.ai-harness\` is not committed unless the client wants it (the owner adds it to the target's `.git/info/exclude`, a local file); the owner deletes a client's run folders when the work ends; FR-816 stays `[O]`. The owner's own projects decide per project. Not chosen: (b) commit `specs\` and `changes\` to every repository; keep runs.
- **D-812 FR-405 and the promotion of the skill.** Decided: (a) No promotion before or during the pilot. A "complete workflow" is the one of FR-813 item 1. Only runs on real projects count (the pilot and a second project); the phase test targets do not. The promotion is decided after that evidence. Keep (c), dropping the promotion, in mind: a user-level skill runs without the harness's `CLAUDE.md`, settings and hook (README "Starting a session"), so the promotion may never be worth it. Not chosen: (b) count the phase test targets (five so far) and decide now; (c) drop the promotion now.
- **D-813 The proposal diff (FR-815).** Decided: (a) `[O]`: deferred; meanwhile the skill uses the read-only `git diff --no-index` on the current file and `files\NN.txt`. Not chosen: (b) `[M]` in package E.
- **D-814 Agent prompts.** Decided: (a) No change in Phase 8; the pilot measures the models; a later phase changes prompts with new goldens. A prompt change without measurements risks R-04, and must stay project-agnostic anyway. Not chosen: (b) adapt `developer.md` for web projects now.

**Deferred until after the pilot** (`[O]`): FR-814 (D-810), FR-815 (D-813), and FR-816 and FR-809 stay optional (D-811, D-807). Each is its own package after the Phase 8 final QA (Execution Order).

### Decisions recorded in Revision 2

Four decisions the owner made after Revision 1, in chat or in a brief, recorded here with their date and source. Each adds no requirement beyond the FR it names; it amends the text of the FR or assumption it names.

- **D-815 Anthropic and OpenAI key formats in the secret scan (O-C1).** Decided 2026-12-09: add the forms observed in practice although no provider documents them: `anthropic-api-key` (`sk-ant-api`, two digits, `-`, at least 20 of `[A-Za-z0-9_-]`), `openai-project-key` (`sk-proj-`), `openai-service-account-key` (`sk-svcacct-`) and `openai-admin-key` (`sk-admin-`), the last three with at least 20 token characters; each has a lookbehind against a longer word, and there is no bare `sk-` pattern. These are the most likely secrets of an AI project, which package C had left out because their shape is not documented. **Source:** USER (the owner's decision O-C1 of package C, implemented in package A2, `docs/audits/2026-12-09-phase8-a2.md`). **Amends** FR-807 item 1 and A-802: "documented" no longer holds for these four, whose shape is observed. The 20-character minimum is the package's bound (O-C2).
- **D-816 PEM EC, DSA and PGP private-key headers in the secret scan.** Decided 2026-12-10, with the three other "should fix before the pilot" findings of the final QA (findings 1, 7, 3 and 6): the format `pem-private-key` (same id, so the pin and the fixture-id check hold) also matches the traditional EC and DSA private-key headers and the PGP private key block header. Public-key headers and PGP message headers are not matched. The owner's words, quoted by the pre-pilot report: "corregeix les vulnerabilitats i afegeix les claus privades a l'escaneig de secrets". **Source:** USER (`docs/audits/2026-12-10-phase8-prepilot.md`, item 2, `6f18a45`). **Amends** FR-807 item 1 as D-815 does; an owner decision because the format list is pinned against removal (XR-04 allows extending).
- **D-817 The pilot uses the Anthropic API: both HTTP types checked live (D-803 (a)).** Decided 2026-12-09: the condition of D-803 is met, so package F checked both types, not only the loopback `openai-compatible`. Done 2026-12-10: `openai-compatible` against Ollama's `/v1` endpoint (`p8f-oai-2`, exit 0, after the context fix of F-1) and `anthropic` (`p8f-anth-2`: the call succeeded, 8873 input and 360 output tokens, 0.0010673 USD counted from the price table, an egress record; the run exits 2 because the reviewer's part `specification` was not in the opt-in entry, as agreed beforehand). The key and the opt-in entry were removed afterwards, so the first real use of `anthropic` in the pilot needs a new key and a new opt-in entry, both the owner's. **Source:** USER (decision) and FACT (report `docs/audits/2026-12-10-phase8-f.md`). **Amends** FR-812 item 1 and D-803 (status).
- **D-818 `contextWindow` 32768 for `deep` and `review` in the pilot.** Decided 2026-12-11: `deep` and `review` use `contextWindow` 32768; `fast` stays at 16384. `deep` and `review` use the same model, so equal sizes avoid a reload between steps (a different `num_ctx` reloads it); `fast` uses another, small model. The owner measured it with `doctor -LoadCheck` (exit 0): the 35B model loads in 38.6 s; output speed 30.2 tokens/s against 33.0 at 16384; memory 22 GB, split 61% CPU and 39% GPU. `reservedOutputTokens` is unchanged (6144), so the prompt room of `deep` goes from 34,404 to 93,388 characters (estimate, Context). The change is the owner's edit of `.ai/config.json`, committed as `d88b4f2`; Revision 2 records it and does not touch the file. **Source:** USER (the decision and the measurements are the owner's, relayed in the brief of Revision 2; this revision did not re-run `doctor -LoadCheck`). **Amends** D-807: this is the trial it asked for. **Consequence, handled in Revision 2:** three suites pinned the shipped config's window at 16384 (`test-providers.ps1` AC-701, `test-registry-callsites.ps1` AC-113, `test-shipped-config.ps1` AC-215); their pins were moved to 32768 once the owner confirmed it as final ("Deferred and Still Open", item 13). **Revision 3: superseded by D-819 for the window value** (40960); the reason for equal sizes on `deep` and `review` still holds.
- **D-819 `contextWindow` 40960 for `deep` and `review` (supersedes the 32768 of D-818).** Decided 2026-12-12, during the pilot: `deep` and `review` use `contextWindow` 40960; `fast` stays at 16384; `reservedOutputTokens` stays 6144 on both. **Why `deep`:** on a whole-file `develop` the model spends most of the window on thinking, and 32768 was not enough. Pilot workflow 3 (pilot report, finding 14): at 32768 the first `develop` run used 31613 of 32768 tokens (38973 thinking characters) and the second hit the limit with 65800 thinking characters and wrote only 751 characters (`output_truncated`); at 40960 the third run (`cc-20261211-wf3-develop3`) passed with 29366 tokens. Pilot workflow 4 (finding 20): a one-file `develop` with a prompt of 9807 tokens produced 25529 output tokens (73351 thinking characters), 35336 in total, which does not fit 32768; it passed at 40960. **Why `review` too:** the owner's answer in this revision's session ("Tots dos a 40960"), for the reason D-818 gave: `review` and `deep` use the same model, and a different `num_ctx` reloads it between steps; the pilot evidence above is about `develop` (`deep`) only. **Cost** (pilot report, not re-measured): at 40960 `qwen3.6:35b` ran 62% on the CPU with 1394 MiB of VRAM free (61% CPU at 32768 under D-818); `develop` took 6 min 15 s (workflow 3) and 8 min 52 s (workflow 4). `doctor -LoadCheck` was not run at 40960 for this revision. **What it does not fix:** `reservedOutputTokens` (6144) and the prompt budget check do not count thinking, so a prompt that fits the budget can still be cut with `output_truncated`; 40960 gave room for the two observed cases, not a guarantee ("Deferred and Still Open", item 21). The change is the owner's edit of `.ai/config.json`; Revision 3 does not touch the file. **Source:** USER (the decision; the evidence is the owner's pilot report, findings 14 and 20, kept outside the repository). **Supersedes** D-818 for the window value; **amends** D-807 as D-818 did. **Consequence, handled in Revision 3:** the three suites that pin the shipped window (`test-providers.ps1` AC-701, `test-registry-callsites.ps1` AC-113, `test-shipped-config.ps1` AC-215) moved from 32768 to 40960 as FR-817 authorized test edits ("Deferred and Still Open", item 13).

## Open Questions

**Revision 2:** no question is waiting for a decision: D-801 to D-818 in "Owner Decisions" are decided (Revision 3: D-819 too). The three checks that Revision 1 left to the packages are closed:

- The exact list of secret formats and their sources (A-802): done in package C (nine documented formats, each with its source of 2026-12-09), extended by D-815 and D-816 (13 formats).
- Whether the throwaway Node and Python targets of package F run under the Bash tool on Windows as expected (A-803): yes, with the Bash tool, in a subshell, `npm test` (Node) and `python -m unittest discover -s tests -t .` (Python) exited 0 (package F).
- Whether the owner plans to use the `anthropic` type in the pilot (the condition of D-803): yes, decided as D-817.

### Deferred and Still Open

**Revision 2.** What Phase 8 did not do or could not verify. None blocks the pilot (the final QA found no blocker). Four kinds (Revision 3 adds a fifth, "Found in the pilot").

**Deferred by a decision** (each its own package after the pilot, if the pilot shows the need):

1. FR-809, the budget preview for a context (D-807): not built; without it a context that does not fit is seen only as the `develop` refusal.
2. FR-814, the per-target `project.json` (D-810).
3. FR-815, `proposal diff` (D-813); the skill uses the read-only `git diff --no-index`.
4. FR-816, listing and deleting a target's runs (D-811); the owner deletes a client's run folders by hand.

**Open points of the secret scan and of the live checks** (the reports' own numbers, not IDs of this spec):

5. **O-C2, length bounds.** Most minimum token lengths are the packages' conservative bounds, not documented values; a token shorter than the bound passes. The four formats of D-815 use a bound of 20 that no provider states.
6. **O-C3, the detail is a message prefix.** `secret_detected` is the first word of `error.message`; the manifest's error object has no `detail` field and the schema has no enum for it. An `error.detail` field would also touch Phase 7's `price_missing`. The owner decides whether it is wanted.
7. **O-C4, the remote case is untested.** D-806 holds by construction (the scan has no provider input), but no test runs a registry with a remote step: that needs the opt-in file, which the packages must not touch.
8. **Formats not in the list** (RK-802, accepted): npm tokens, Google API keys (`AIza`) and SendGrid keys (no documented shape; left out by package C and not added by the pre-pilot package); a secret that is split across lines, encoded or in another format. A key in a `.pem` or `.key` file is refused by name anyway; a pasted key in a `.js`, `.json` or `.md` file is found only if its format is in the list.
9. **The 0.5 ratio of `prompt_truncated_suspected` misses a cut above half.** A server that keeps more than half of the estimated prompt is not detected, and Ollama's default cut (about 2050 of 4096 tokens) is seen only for a prompt estimated above about 4,100 tokens (about 16,400 characters at `charsPerToken` 4.0). The README step `OLLAMA_CONTEXT_LENGTH` is the real fix; a lower ratio would warn on healthy prompts (Phase 8 Record, row 1).
10. **Whether the `Read` deny rules stop Claude Code's Read tool is not verified live.** The offline checker models the documented rules (`Read` also covers `Edit` and `Write`, never the reverse). A live test on the opt-in file would mean reading or naming it, which the rules forbid. Recommendation, not a requirement: check the new sensitive names with a throwaway file in a session the owner runs.
11. **The `anthropic` type was checked live once** (D-817). Its key and opt-in entry were removed; a new key needs the owner's setup (F-7: the key steps are not written out in the README).

**Open for the owner before the pilot** (final QA findings 9 and 11; the rest of that list was done):

12. **The forbidden-word list (A-804).** The NFR-803 word check has never run: AC-810 is partly met. The owner writes the list (the pilot project's and clients' names) in a file outside the repository and runs `scripts/test-pilot-docs.ps1 -ForbiddenWordsFile <file>`. The check covers the two pilot documents only; widening it to "the Phase 8 files" is the owner's decision.
13. **The shipped config and the test pins (closed).** On `d88b4f2` three suites that pin the shipped config to the 16384 baseline failed: `test-providers.ps1` (AC-701, the golden), `test-registry-callsites.ps1` (AC-113) and `test-shipped-config.ps1` (the two AC-215 baseline comparisons). After the owner confirmed 32768 as final (2026-12-11) the pins were moved as FR-817 authorized test edits (commit `45eae40`, listed in the Revision 2 report): literal 32768 for `deep` and `review`, `fast` at 16384, the `shipped` golden manifest regenerated (the `v1` one unchanged). `test-all` is then green (40 executed, 0 failed, `PASS WITH SKIPS`). `.ai/config.json` was not edited. **Revision 3:** after D-819 the same three pins moved from 32768 to 40960 for `deep` and `review` (`fast` at 16384), again as FR-817 authorized test edits, and the `shipped` golden manifest was regenerated again (the `v1` one unchanged); listed in `docs/audits/2026-12-12-phase8-rev3.md`. The owner made the `.ai/config.json` edit; Claude did not.
14. **Operator practice that the protocol states** (FR-813): mode `default` and Worktree off for every workflow session (F-6); a temporary `.ai/config.json` edit reverted before any commit; `OLLAMA_CONTEXT_LENGTH` set if `openai-compatible` is used.

**Cosmetic or small, no consequence for the pilot:**

15. The skill and `CLAUDE.md` do not point to `docs/pilot/` (the README does); both are protected, the owner decides. The roadmap entry for Phase 8 (`docs/roadmap/modernization-roadmap.md`) still says "Revision 1".
16. The "Sending specification to reviewer..." and "...to reviser..." lines name no provider (`run-agent.ps1` and `propose-change.ps1` do).
17. A step whose provider has type `ollama` under another name is not the implicit provider but still prints the registry's Ollama URL (O-A4); the registry has no such profile.
18. The static AC-803 test finds list copies (array literals); a policy name written as a lone constant is not found (O-B3). The two lists of FR-810 are not pinned against removal (O-E3).
19. The "test only" answer is not checked by anything (O-E1, RK-801); the live behaviour of the skill (that Claude asks, and skips the lines without the answer) was exercised in package F with the owner present, not by a test.
20. F-8 of the live package (the local models' quality on real specs) is what the pilot measures (RK-805); the prompts are unchanged by decision (D-814).

**Found in the pilot** (Revision 3):

21. **Thinking is not covered by the prompt budget** (pilot report, findings 14 and 20; D-819). `reservedOutputTokens` (6144) and the budget check reserve room for the answer, but a thinking model's output also holds its thinking, which on a one-file `develop` was most of 25529 output tokens (73351 thinking characters) for a 9807-token prompt. A prompt that passes the budget can therefore end in `output_truncated`. D-819 raised the window so the two observed cases fit; whether the budget should account for thinking (for example a larger `reservedOutputTokens` on thinking profiles, or a separate thinking reserve) is open and is the owner's decision after the pilot.

## Assumptions

- **A-801:** Ollama serves an OpenAI-compatible chat completions endpoint on its loopback URL that accepts the Phase 7 `openai-compatible` request (a named `apiKeyEnv` is still required by D-718; the server ignores the key). Not checked in this draft; package F checks it, and if the endpoint fails, D-803's check uses another loopback server, or the README keeps "only `claude-cli` verified live". **Revision 2 (checked, package F):** holds with one caveat. The endpoint accepts the request, but ignores the profile's `contextWindow` (the type sends no `num_ctx`) and cuts the prompt to the server's default (4096 tokens, 2050 kept) with no error, until the owner sets `OLLAMA_CONTEXT_LENGTH` and restarts Ollama. The README says so and the harness warns (`prompt_truncated_suspected`).
- **A-802:** the token formats of common providers have stable, documented prefixes and lengths that give few false positives. Package C reads each provider's documentation of that day and lists the source per format. **Revision 2 (amended):** true for nine formats of the list; for most of them the documentation gives the prefix but not the length, so the minimum run is the package's own bound (O-C2). Four more formats are not documented but observed, added by the owner's decision D-815, and the PEM format was widened by D-816. "Documented" no longer describes the whole list.
- **A-803:** `npm test` and `python -m pytest` run from Claude Code's Bash tool on Windows in a subshell `( cd <dir> && <line> )`, with the owner's PATH. Not checked. **Revision 2 (checked, package F):** `npm test` and `python -m unittest discover -s tests -t .` ran in a subshell and exited 0 (8 of 8 and 12 of 12 tests). `pytest` was not installed and was not tried.
- **A-804:** the owner can give a short list of forbidden words (the pilot project's and clients' names) for the NFR-803 check; without it, that part of the check is skipped and the report says so. **Revision 2:** no list has been given; the part is skipped and reported (AC-810 partly met, "Deferred and Still Open", item 12).
- **A-805:** one package per Pro-plan session holds for packages of the sizes in "Execution Order" (an Opus package used about 60% of a 5-hour window in earlier phases). Packages B, C, D and E are estimates.
- **A-806:** small local businesses' web projects are of the size where a feature slice touches a few files; a slice larger than the limits is split into several specs.

## Not Verified

- Revision 0: no test, no model call, no `claude` call and no network call ran. The validation command of the brief was run on this file; its result is in the session's report, not here.
- The context-budget estimate in Context is arithmetic on file sizes, not a run of the engine's budget check.
- Revision 1: no test, no model call, no `claude` call and no network call ran. FR-801 and FR-803 were checked by reading master `3f11145` through git (the diff of `README.md`, `scripts/lib/providers.ps1`, `scripts/propose-change.ps1`, `scripts/run-agent.ps1` and `scripts/test-escalation.ps1` against `cea7e69`, and the polish report); the polish's own test results are the report's, not re-run here. The Phase 7 polish was merged after Revision 0 and no other file named in Context was checked against it.
- The run history in Context was read from manifest fields of the main checkout's `runs\` only; target folders and application records were not read.
- External facts (Ollama's OpenAI-compatible endpoint, secret formats, Node and Python behaviour on Windows) are assumptions A-801 to A-803 (Revision 2: A-801 and A-803 were checked live in package F; A-802 is amended).
- Revision 2: no workflow command that calls a model, no `claude` call and no network call ran. The facts of Phase 8 Record, the decisions D-815 to D-818 and the Context corrections come from the package reports (marked "report") and from reading the code of master `f521d0a` (marked "code"); the reports' test results, mutation proofs, live runs and the owner's `doctor -LoadCheck` measurements (D-818) were not re-run. What this session ran: `harness.ps1 validate -SpecFile` on this file; the suites named in `docs/audits/2026-12-11-phase8-rev2.md` for the two small fixes; `test-all` once at the end (its result is in that report, not here).
- Revision 2: not verified live and not re-checked: that the `Read` deny rules stop the Read tool; the owner's answers to the "test only" question; the hook cost of about 345 ms (report F2) on another PC; `test-spec-integration.ps1` (live, needs a model).
- Revision 3: no workflow command, no model call, no `doctor -LoadCheck` and no network call ran (the owner's PC was running a pilot workflow). The figures of D-819 come from the owner's pilot report and were not re-measured; the room figures in Context are arithmetic from the engine's formula. What this session ran is in `docs/audits/2026-12-12-phase8-rev3.md`.
