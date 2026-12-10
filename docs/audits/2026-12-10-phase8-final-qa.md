# Phase 8 final QA

Date: 2026-12-10. Independent QA of Phase 8 on master `4d1b97a` (tag base `phase8-base` = `3007b49`), run in the worktree branch `claude/phase8-final-qa-3b6d9c`, which starts at `4d1b97a`. Spec: `specs/harness-phase-8-pilot-readiness.md` Revision 1, "Execution Order" step 8. Author: a Claude Code session that wrote none of the Phase 8 work. The package reports were read first; every verdict below rests on code read in this session, suites run in this session, mutations made in this session, or manifests read from the run folders, not on a package report alone.

Labels: `[CHECKED: <command> -> exit <n>]` is a command run in this session. `[CLAUDE REVIEW]` is an opinion of this session, not verification. The opt-in file is never named, read or written here. No workflow command that calls a model was run. No product code, test, `.ai/config.json`, `CLAUDE.md`, `AGENTS.md`, `.claude/`, manifest or telemetry was edited; the only temporary edits are the four mutations below, each restored with an equal SHA-256.

## Summary

- AC-801 to AC-809, AC-811 and AC-812: met. AC-810: partly met (the forbidden-word half of NFR-803 is not verified: no list was given, A-804).
- No blocker for tagging `phase8-done`. No blocker for the pilot either, but five items should be fixed or done before the pilot (section "Before the January pilot").
- The live hook probe now blocks both the control and the mixed-case probe (Claude Code 2.1.341). F-2 is fixed.
- Test result: all per-AC suites pass; `test-all` exits 0 (STATUS: PASS WITH SKIPS, 0 failed suites, 40 of 41 executed).
- Findings new in this QA (not in any package report): the FR-810 flags miss `CHANGES TO EXISTING FILES` items (probe run); the PEM format list misses `EC`, `DSA` and `PGP` private-key headers; the package F report holds the owner's Windows user folder in five lines.

## AC-801 to AC-812

| AC | Verdict | Evidence |
|---|---|---|
| AC-801 README and console | **Met** | `test-escalation.ps1`: [CHECKED: `scripts/test-escalation.ps1 -Only AC-801` -> exit 0] 13 passed; full suite [CHECKED: `scripts/test-escalation.ps1` -> exit 0] 92 passed. It holds the static README checks (`-NoEscalation` in the Commands table, the ten Phase 7 categories, the remote source in "Usage report"), the AST check that `propose-change.ps1` and `run-agent.ps1` print no fixed Ollama line for a non-ollama step, and a fake-transport `anthropic` run through the real `run-agent.ps1`. Package A2 closed O-A1: both scripts print `Server:` only for the implicit ollama step; the case asserts no `Server:` line and no `scheme://` text for the remote step. The review step's header was fixed in F2 (`review-spec.ps1`). Residual: `revise-spec.ps1:196` still throws "Ollama request failed" (open point 2). |
| AC-802 opt-in guard | **Met** (offline and live) | `.claude/settings.json:120-121` hold the `Edit` and the `Read` deny rule with the same path form; README lines 301 and 305 to 307 list them and the m-4 result. [CHECKED: `scripts/test-claude-integration.ps1` -> exit 0] 39 passed. The hook entry (`settings.json:125-136`) has one handler and no `if` filter; `scripts/hooks/check-harness-cwd.ps1` matches ignoring case. Live re-probe in this session: both probes blocked (section "Hook probe"). Not tested live, by rule: that the `Read` deny rule stops the Read tool on the opt-in file (it would mean reading or naming the file). |
| AC-803 one policy | **Met** | `scripts/lib/file-policy.ps1` holds the lists; the diffs of `scan-repository.ps1` and `build-context.ps1` replace the literals with calls; `proposal.ps1` calls the functions at its path rules. [CHECKED: `scripts/test-proposal.ps1` -> exit 0] 117 passed (static test, with a self-test on a temp copy); [CHECKED: `scripts/test-file-policy.ps1` -> exit 0] 23 passed (purity, pins). Mutations M2a and M2b below fail the pin. |
| AC-804 web types, sensitive names | **Met** | `test-file-policy.ps1` builds a temp target with the 18 new extensions, 5 new special names, the 14 sensitive names and the 9 new excluded folders and runs the real scan, `context -Include`, `build-context.ps1` and the proposal validator; the NUL file is refused. Mutation M2a (one sensitive pattern disabled) fails six cases across the scan, context, builder and proposal paths. The lists in `file-policy.ps1:33-81` equal the lists of FR-805 and FR-806 word for word (read in this session). |
| AC-805 secret scan | **Met**, with a coverage gap | `build-context.ps1` (diff above) searches each selected file's text, throws `secret_detected: <path> line <n> matches the secret format '<id>'` and writes no context. The message holds no matched text. `test-file-policy.ps1` (one `context -Include` case per format, canary search of the console, the manifest, `runs\<id>\` and `logs\`, the look-alike file) and `test-harness-develop.ps1` ([CHECKED: -> exit 0] 62 passed, 1 internal skip: symbolic link, no privilege) assert exit 2, no developer call and no `Invoke-RestMethod` call. Mutation M1 (one format disabled) fails three cases. Gap: see open point 7 (`EC`, `DSA` and `PGP` headers, npm, Google and SendGrid keys are not detected; the last three were left out on purpose in package C). D-806 (b) is not used, so that clause does not apply. |
| AC-806 limits | **Met** | `config.ps1` (diff above): defaults 24000/20000/5/20000/24000, maxima 120000/60000/10/60000/120000, `limits_inconsistent`. [CHECKED: `scripts/test-registry.ps1` -> exit 0] 96 passed; [CHECKED: `scripts/test-harness-scan-context.ps1` -> exit 0] 62 passed (a 30,000-character context passes with a raised limit and is refused by default); `test-harness-develop.ps1` (7-file proposal; the 8192-window case refuses before sending with 0 requests); [CHECKED: `scripts/test-providers.ps1` -> exit 0] 149 passed (the Phase 7 golden `tests\golden\phase7-develop-manifest.json` is unchanged in `git diff phase8-base master` and still matches; only the optional `limits` key is dropped by the normalization). Mutation M3 (a maximum raised 100 times) fails the out-of-range case. |
| AC-807 flags | **Met as worded; partly met as FR-810 intends** | `proposal.ps1` (`Get-HarnessProposalFlagCode`, `Test-HarnessProposal`), `cli.ps1` (manifest warnings, `proposal check` lines). Cases: `test-proposal.ps1` (117) and `test-harness-develop.ps1` AC-807 (`package.json`, `requirements.txt`, `pyproject.toml`, `vite.config.ts`; status stays `valid`; the control has none). Mutation M4 fails the case. The gap in `changes[]`: open point 1. |
| AC-808 skill, README, CLAUDE.md | **Met** | `SKILL.md` step 8 holds items (a), (b), (c) and the `-NotVerified` fallback (diff above); README `## Real projects` (line 339) covers every FR-811 item 2 topic; `CLAUDE.md` is 7,551 bytes (limit 8,192) and holds the rule. [CHECKED: `scripts/test-claude-integration.ps1` -> exit 0] 39 passed, with mutations of each item. |
| AC-809 live checks | **Met** (judged from the report and the run files) | Manifests read from the main checkout's `runs\`, read only: `p8f-oai-1` exit 1 `validation_failed` (the 4096-token cut), `p8f-oai-2` exit 0, `p8f-anth-1` exit 2 `auth_failed`, `p8f-anth-2` exit 2 `egress_not_allowed` (reviewer part not listed, by design, agreed beforehand), `p8f-node-dev-1` and `p8f-py-dev-1` exit 0, the four spec runs exit 0: all equal the report. The report records provider type, egress record, spend (0.0010673 USD counted, equal to the price-table arithmetic), both verification lines with exit 0, `recorded_verified`, and the footprint (harness equal; each target differs exactly by the approved paths). Deviations (targets outside `TEMP`; no chain applied, so no remote step ran on the Node and Python targets) are stated in the report and acceptable. The Ollama `/v1` truncation (F-1) was found live and fixed in F2. Item 3 of the AC (the probe) is met and now re-checked, with the D-804 change made. |
| AC-810 pilot protocol | **Partly met** | `docs/pilot/protocol.md` and `report-template.md` hold the FR-813 items (read in this session). [CHECKED: `scripts/test-pilot-docs.ps1` -> exit 0] 15 passed, 1 skipped: `SKIPPED_TESTS: NFR-803-forbidden-words`. The no-path half is verified; the forbidden-word half is not (the owner has not given a list, A-804). |
| AC-811 optional items | **Met for what was kept** | Done: FR-803 (the Phase 7 polish `3f11145`; its cases pass in `test-escalation.ps1`). Deferred, by decision, none built: FR-809 (D-807), FR-814 (D-810), FR-815 (D-813), FR-816 (D-811). `git diff --name-only` shows no file for them. |
| AC-812 footprint, regression | **Met** | [CHECKED: `scripts/test-all.ps1` -> exit 0] (counts below). `git diff --stat phase8-base master`: 37 files, all in "Affected Files" or named in a package report as an authorized or noted edit (`review-spec.ps1` and `providers.ps1` in F2, `test-harness-scan-context.ps1` in O-B1, `README.md` in D). No golden, `.ai/config.json`, `AGENTS.md`, `.ai/agents/*` or `.ai/rules/*` changed. The target-write tripwires are those of the suites (AC-502 in `test-harness-develop.ps1`, the `Invoke-RestMethod` shadows); this session did not write a separate tripwire. |

## Tests

All from the worktree root, one at a time, Windows PowerShell 5.1, offline. The first group ran serially in one background script; nothing was run in parallel.

| Command | Exit | Result |
|---|---|---|
| `scripts/test-escalation.ps1 -Only AC-801` | 0 | Passed 13, Failed 0 |
| `scripts/test-claude-integration.ps1` | 0 | Passed 39, Failed 0 |
| `scripts/test-file-policy.ps1` | 0 | Passed 23, Failed 0 |
| `scripts/test-registry.ps1` | 0 | Passed 96, Failed 0 |
| `scripts/test-proposal.ps1` | 0 | Passed 117, Failed 0 |
| `scripts/test-harness-scan-context.ps1` | 0 | Passed 62, Failed 0 |
| `scripts/test-harness-develop.ps1` | 0 | Passed 62, Failed 0; skipped: symbolic-link record (no privilege) |
| `scripts/test-pilot-docs.ps1` | 0 | Passed 15, Failed 0; skipped: NFR-803 forbidden words |
| `scripts/test-providers.ps1` | 0 | Passed 149, Failed 0 |
| `scripts/test-escalation.ps1` | 0 | Passed 92, Failed 0 |
| `scripts/test-syntax.ps1` | 0 | STATUS: PASS |
| `scripts/test-all.ps1` (once, at the end, in the background, nothing written in the worktree) | 0 | 41 suites discovered, 40 executed: 38 PASS, 2 PASS WITH SKIPS (`test-harness-develop.ps1`: symbolic-link record, no privilege; `test-pilot-docs.ps1`: forbidden words), 0 FAIL; `test-spec-integration.ps1` not executed (live, needs Ollama). `STATUS: PASS WITH SKIPS`, `FAILED_SUITES: none`; the repository tripwire was clean (482 entries before and after); 1,090 s |

## Mutation proofs

A scratch script outside the repository read the file's bytes, replaced one text that occurs exactly once, ran one suite, wrote the original bytes back and compared SHA-256. `git status` was clean after each.

| # | Rule | Mutation | Suite | Result | SHA-256 before = after |
|---|---|---|---|---|---|
| M1 | Secret scan (AC-805) | `github-token` pattern in `file-policy.ps1` set to `(?!)` | `test-file-policy.ps1` | exit 1, Passed 20, Failed 3: "every format has a runtime fake value", "context -Include: a file with a fake value of each format", "a clean file first does not hide a secret" | `C74EAF9C...BEE7B12`, equal |
| M2a | Sensitive names (AC-804) | `wp-config.php` pattern renamed | `test-file-policy.ps1` | exit 1, Passed 17, Failed 6 (two AC-803 pins; AC-804 scan, context, builder and proposal-path cases) | `C74EAF9C...BEE7B12`, equal |
| M2b | Protected names (AC-803/D-520) | `AGENTS.md` removed from the protected names | `test-file-policy.ps1` | exit 1, Passed 22, Failed 1: the AC-803 pin | `C74EAF9C...BEE7B12`, equal |
| M3 | Limits maximum (AC-806) | `context.maxTotalChars` maximum 120000 changed to 12000000 in `config.ps1` | `test-registry.ps1` | exit 1, Passed 95, Failed 1: "limits.context.maxTotalChars out of range is registry_invalid" | `7D3E8BD6...08A54F`, equal |
| M4 | Dependency flag (AC-807) | `pyproject.toml` pattern renamed in `file-policy.ps1` | `test-proposal.ps1` | exit 1, Passed 116, Failed 1: the AC-807 case | `C74EAF9C...BEE7B12`, equal |

A fifth run of M1 against `test-harness-develop.ps1 -Only AC-805` was not made (a quoting error of the scratch call); package C recorded that proof, and M1 above already fails the `context -Include` case.

## Hook probe (AC-802 live part, F-2)

Claude Code 2.1.341 (the running process, `claude.exe` in the desktop app's `claude-code\2.1.341` folder; `claude --version` on the PATH printed 2.1.334, an older CLI, not the running one). Desktop app, a worktree session that started after the F2 merge, so it loaded the new `.claude/settings.json` (one handler, no `if` filter, matcher `Bash|PowerShell`). The tokens are `harness.ps1`, never the opt-in key word.

| Tool | Command | Result |
|---|---|---|
| Bash | `( cd . && echo harness.ps1 )` (control) | **Blocked** by the hook: "Blocked by the harness hook: the command line changes the directory in a command that runs harness.ps1. ..." |
| Bash | `( cd . && echo HaRnEsS.pS1 )` (probe) | **Blocked**, same message. Package F's probe ran this command and the hook did not start (2026-12-10 ~10:55Z, before F2). |
| PowerShell | `Set-Location .; Write-Output HaRnEsS.pS1` | **Blocked**, same message (package F did not probe the PowerShell filters) |

[CLAUDE REVIEW] F-2 is fixed: the hook now starts on every Bash and PowerShell call and matches ignoring case. AC-802 holds. Cost: one `powershell.exe` start per shell call (package F2 measured about 345 ms); the Bash calls of this session showed no delay that mattered.

## NFR-803 scan

`git grep` over the 37 files that Phase 8 changed (and, for the owner's name, over the whole tree):

- No harness code, config, prompt, test or document names a project, client or business. `docs/pilot/*` and `file-policy.ps1` are clean. The words "bookings, orders" appear only in the spec's Goal and out-of-scope lines, as generic examples (they are the owner's own description of the pilot's kind; the spec is not a harness file).
- **Finding N-1: the owner's Windows user folder is in `docs/audits/2026-12-10-phase8-f.md`, lines 15, 16, 110, 129 and 134** (`C:\Users\<user>\p8f-targets`). Pre-existing, outside Phase 8: `docs/audits/2026-12-08-phase7-f.md:21` (the `claude.exe` path). `LICENSE` holds the owner's name as the copyright holder (intended). No e-mail address is in any tracked file.
- Test files hold only generic paths (`C:\work\harness`, `C:\Users\x`, `D:\other\target`): fine.
- The forbidden-word half (A-804): not run, no list given.

## Open points left by the packages

| # | Point | Classification | Reason |
|---|---|---|---|
| 1 | **FR-810 flags `files[]` only, not `changes[]`.** A proposal with `FILE: None` and the change item "`package.json`: add the dependency express" (the case of a manifest or lock file too large for the context, which the spec's Edge Cases name) gets no warning. A scratch probe in this session ran `ConvertFrom-HarnessProposalText` and `Test-HarnessProposal` on that text: 0 files, 2 change items, no warning code (`Get-HarnessProposalFlagCode package.json` itself returns `dependency_file_changed`). Claude applies change items by hand, so the approval request would not name the dependency change. | **Should fix before the pilot** (small: use the same function for `changes[]` in `Test-HarnessProposal` and in `proposal check`, once per path). Not a blocker: AC-807 as worded is met, the skill's approval request names every `files[]` and change item path anyway, and installs stay the owner's step. It is a gap against FR-810's intent ("proposed file" is ambiguous; package E read it as `files[]`). | |
| 2 | `revise-spec.ps1:196` throws "Ollama request failed: ..." for any provider; its "Sending specification to reviser..." line does not name the provider. | **Record in spec Revision 2**, or fix with the next small package. Cosmetic: the category and hint are right. | |
| 3 | The README does not link `docs/pilot/` (`grep` finds no "pilot" in `README.md`, `CLAUDE.md` or the skill). | **Should fix before the pilot**: one line in the README (and the skill, if the owner wants Claude to follow the protocol). Without it the protocol is not found from the entry document. | |
| 4 | The spec lists `providers.ps1` as "Not modified"; F2 changed it (one function, one call line, owner-approved). Also not in the table: `review-spec.ps1` (F2), `test-harness-scan-context.ps1` (B, O-B1), `test-registry.ps1`, `test-providers.ps1`, `README.md` for D. | **Record in Revision 2.** No code consequence. | |
| 5 | The spec's `charsPerToken` note is stale: the shipped `.ai/config.json` sets `defaults.charsPerToken` 4.0 (line 16), so the estimate is 34,404 characters, not 35,840; the fixed prompt parts are 14,369, not 13,826. Also stale: `CLAUDE.md` "7,471 bytes (721 left)" is now 7,551 (641 left); A-802 says the formats are "documented" while O-C1 added four observed forms. | **Record in Revision 2** (O-D1 to O-D8 of package D, O-A3). No code consequence. | |

### Findings new in this QA

| # | Finding | Classification |
|---|---|---|
| 6 | Package F report holds the owner's user folder (N-1 above). | **Should fix before the pilot**: replace with `<user>` in the five lines of `2026-12-10-phase8-f.md` (the owner edits it, or authorizes it). Not a blocker. |
| 7 | The `pem-private-key` format matches `PRIVATE KEY`, `RSA`, `OPENSSH` and `ENCRYPTED` headers only. A probe in this session on the pattern list: `BEGIN EC PRIVATE KEY` (with its five dashes on each side) (the default output of `openssl ecparam -genkey`), the `DSA` header and `BEGIN PGP PRIVATE KEY BLOCK` (with its five dashes on each side) are **not detected**; npm, Google (`AIza`) and SendGrid keys are not either (package C listed them as undocumented and left them out). A key in a `.pem` or `.key` file is refused by name anyway; a pasted key in `.js`, `.json` or `.md` is not. | **Should fix before the pilot** for the EC, DSA and PGP headers (one pattern; XR-04 allows extending; needs an owner decision as O-C1 did, because the format list is pinned). The other keys: **record in Revision 2** (RK-802 accepted). |
| 8 | `docs/pilot/protocol.md` says a complete workflow ends with `record` with a verification entry or `-NotVerified`, but does not say that `record -NotVerified` exits 3 (README line 188), so an operator may take a normal `-NotVerified` workflow for a failure. | Nit: **record in Revision 2** or add one sentence with finding 3. |
| 9 | The forbidden-word list (A-804) has not been given; NFR-803's word check has never run. | **Owner action before the pilot**: write the list (the pilot project's and clients' names) outside the repository and run `scripts/test-pilot-docs.ps1 -ForbiddenWordsFile <file>`. |
| 10 | F-5 to F-9 of package F are not addressed and not claimed: F-7 (the README part on keys has no exact PowerShell steps), F-8 (local models needed a revision for each spec; the model's verification lines did not match the runners), F-9 (no test pins one rule). The `prompt_truncated_suspected` ratio 0.5 catches a cut only for a prompt estimated above about 4,100 tokens. | **Record**; F-8 is what the pilot measures (RK-805). |
| 11 | The owner's `contextWindow` trial (D-807) was not run: with the shipped `deep` profile (16384) the real context ceiling is about 14,700 characters, so a raised `limits.context` changes nothing until the window is raised (package D, "Numbers that matter"). | **Owner action before the pilot**: raise `contextWindow` for `deep` (for example 32768) and run `doctor -LoadCheck`; keep `OLLAMA_CONTEXT_LENGTH` if `openai-compatible` is used. |

## Recommendation

**The owner may tag `phase8-done` on master `4d1b97a`.** Every AC is met, except AC-810, which is met offline with its forbidden-word half not verified (a decision of the owner's, not a defect). All suites and `test-all` pass offline; four mutations of the key rules were detected and restored; the hook now blocks the mixed-case probe in both shells. No blocker was found.

**Before the January pilot** (none blocks the tag):

1. Fix finding 1 (flags for `changes[]`), finding 7 (the `EC`, `DSA` and `PGP` headers; owner decision first), finding 3 (README link to `docs/pilot/`) and finding 6 (the user folder in the package F report) in one small package, with its own tests.
2. Owner actions: the forbidden-word list (finding 9); the `contextWindow` trial (finding 11); decide on the `anthropic` type before its first real use (D-803: it was checked live once, on 2026-12-10; its key and the opt-in entry were removed afterwards); keep mode `default` and Worktree off for every workflow session (CLAUDE.md, F-6 of package F).
3. Record in a spec Revision 2: points 2, 4, 5, 8 and 10, and the amended text of A-802.
4. Run `scripts/test-all.ps1` once after that small package.

Not verified by this QA: the live effect of the `Read` deny rules on the Read tool for the sensitive names (the offline checker models the documented rules); a live `anthropic` or `openai-compatible` call (read from the report and the run manifests only); the owner's answers to the "test only" question; `test-spec-integration.ps1` (live, needs a model, not run).
