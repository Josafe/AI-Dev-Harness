# Phase 5: final QA (Execution Order step 5)

Independent QA session. It built nothing in Phase 5 and fixed nothing. Branch `claude/p5-final-qa-e6a0cc`, from master `d12a66f`; baseline tag `phase5-base` (annotated, commit `1073650`). Spec `specs/harness-phase-5-developer-proposals.md` Revision 2 (D-501 to D-521). Run on 2026-12-02 with Windows PowerShell 5.1. No workflow command, no live model call. The package reports A to E were read as claims; the code and the suites were checked here. Every judgement is `[CLAUDE REVIEW]`; "verified" only where a `[CHECKED: ...]` command is named.

## Executive summary

**Verdict: READY WITH MINOR FOLLOW-UPS.** No blocker and no observed failure. Three owner confirmations are needed before the tag (open points 1 to 3: two FR-511 spec gaps and the AC-512 suite count) and one acceptance (point 5a: the AC-511 footprint). If the owner confirms them, master can take this report and the tag `phase5-done`.

**Owner decision (2026-12-02, after the first commit of this report).** The owner's own message: "Yes, confirm 1-3". So open points 1 and 2 (the FR-511 spec-gap edits of the four suites) and point 3 (three new suites, not two) are confirmed, and AC-512 is PASS. The spec text (FR-511, AC-512, Affected Files) is not changed here; its erratum is a follow-up.

**Owner decision (2026-12-02, later).** The owner's own message: "Yes, accept 5a". The cumulative footprint check of the E evaluation is accepted as AC-511 evidence; the next live evaluation takes a per-run check. AC-511 is PASS on that acceptance. Not decided, and in my reading not blocking the tag: point 4 and points 5b to 5f (5b, the inferred approval prompts, has the same recommendation as point 4 D4).

**Findings**

| ID | Severity | Finding |
|---|---|---|
| QA-01 | minor (spec gap) | AC-512 says "two more suites"; there are three. `scripts/test-propose-change.ps1` (package B) is named neither in FR-511 nor in Affected Files. It holds AC-506 (stage part) and AC-507, which no other suite has. Flagged by B, C and D. |
| QA-02 | minor (spec gap) | Four existing suites were edited outside the FR-511 list: `test-harness-e2e.ps1`, `test-harness-unattended.ps1` ("Spec gap FR-511": `develop` -> `plan` as the unsupported example) and `test-harness-concurrency.ps1`, `test-harness-scan-context.ps1` ("Spec gap FR-511 (2)": the RN-11 lock-site pins add `approve` and `develop`). The orchestrator approved them pending the owner. By my reading each edit is the smallest one that keeps the original assertion's intent (see "AC-512 details"). |
| QA-03 | minor (evidence gap) | AC-511 "the footprint check equal for every run": the E evaluation has one cumulative check (before 17:54Z, after 18:25Z: SAME), not one per run. It cannot be repaired afterwards. "Claude asked before every `develop` and `approve`" is inferred (ask rules + mode `default`), not logged. |
| QA-04 | minor (test design) | AC-504 traversal case: the canary sits at `<temp>\outside.md`, which is `../../outside.md` from the target root, but the spec resolves `specFile` relative to `<t>\.ai-harness`, where `../../outside.md` is `<temp>\targets\outside.md`. A mutant that reads `specFile` relative to `.ai-harness` never touches the canary; my M5 was still caught, by the message assertion (`Approval record invalid:` expected, `Approval stale:` got). Suggest a second canary at `<t>\..\outside.md`. |
| QA-05 | nit | Removing FR-502 rule 2 is caught only by the pure-helper case and the `too_long` case, because rule 1 already rejects every traversal form (A, interpretation 8). Defense in depth by design; not a defect. |
| QA-06 | nit | AC-501 lists `.AI-HARNESS/approvals/x.approval.json` among the protected paths; the validator gives `path_excluded` (rule 3, first segment). Rejected either way (A, interpretation 1). |
| QA-07 | nit | Affected Files names `scripts/test-agent-exec.ps1` (pinned lists); it is unchanged, and it pins no function list of `agent-exec.ps1`, so no edit was needed. |

**Acceptance criteria** (evidence in "AC details")

| AC | Verdict | AC | Verdict |
|---|---|---|---|
| AC-501 | PASS | AC-507 | PASS |
| AC-502 | PASS | AC-508 | PASS |
| AC-503 | PASS | AC-509 | PASS |
| AC-504 | PASS (1 SKIP: symlink record) | AC-510 | PASS |
| AC-505 | PASS | AC-511 | PASS (QA-03 footprint accepted by the owner) |
| AC-506 | PASS | AC-512 | PASS (QA-01, QA-02 confirmed by the owner) |

**Tests**

- `[CHECKED: powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/test-all.ps1 -> exit 0]`, run once, offline, as the final run, at `d12a66f` with a clean tree and nothing edited during it (19:32:45 to 19:45:12 local, 12.5 min):
  - 36 suites discovered, 35 executed: 34 PASS, 1 PASS WITH SKIPS, 0 FAIL; tripwire clean for all 35 (432 entries before and after);
  - PASS WITH SKIPS: `test-harness-develop.ps1` (55 passed, 0 failed; `SKIPPED_TESTS`: the symbolic-link record, no privilege to create links: NOT VERIFIED);
  - 1 SKIPPED: `test-spec-integration.ps1` (live, needs Ollama: NOT VERIFIED);
  - final line `STATUS: PASS WITH SKIPS`; `FAILED_SUITES: none`.
  - Skip count: 1 internally skipped assertion, 1 skipped suite.
- Phase 5 suites in that run: `test-proposal.ps1` 114/0 with no skip (the junction case and the 259-character case ran), `test-propose-change.ps1` 49/0, `test-harness-develop.ps1` 55/0 + 1 SKIP. `test-claude-integration.ps1`, `test-harness-cli.ps1` and the four suites of QA-02 PASS.
- Suite count: `phase5-base` has 34 `scripts/test-*.ps1` files (33 suites besides `test-all.ps1`); now 37 (36). **Three more**, not the two of AC-512 (QA-01).
- Mutation runs, each `[CHECKED: ... -> exit n]` as in the table below (`powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/test-proposal.ps1` and `... scripts/test-harness-develop.ps1 -Only specFile`).

**Mutations** (temporary edit of the real file, suite run, revert by byte copy, SHA-256 equal to the original, `git status` clean; none committed). The suites hold no built-in mutation for these rules, so I re-ran them rather than rely on the package reports.

| Id | Mutation | Suite | Result |
|---|---|---|---|
| - | none (baseline) | `test-proposal.ps1` | exit 0, 114 passed, 0 failed |
| M1 | fence-first removed: a `FILE:` or heading line ends a fence (`Find-HarnessProposalFenceClose`) | `test-proposal.ps1` | caught: exit 1, 3 FAIL (nested structure, unclosed fence, early close) |
| M2 | early-close rule off (`if (-not $innerClosed)` -> `if ($false)`) | `test-proposal.ps1` | caught: exit 1, 1 FAIL (fence-closed-early fixture) |
| M3 | ASCII path rule off (rule 1, `non_ascii`) | `test-proposal.ps1` | caught: exit 1, 9 FAIL (homoglyph fixture and [char] case, decomposed accent, superscript COM1, U+2028, fullwidth, ZWSP, tab, bidi detail) |
| M4 | traversal rule 2 off (`Test-HarnessProposalPathInside` returns null) | `test-proposal.ps1` | caught: exit 1, 2 FAIL (rule 2 pure helper; the 259-character `too_long` path); see QA-05 |
| - | none (baseline) | `test-harness-develop.ps1 -Only specFile` | exit 0, 12 passed (incl. the guard cases) |
| M5 | approval check reads the record's `specFile` as the path (step 3 equality removed; path = `<t>\.ai-harness\` + `specFile`) | `test-harness-develop.ps1 -Only specFile` | caught: exit 1, 2 FAIL (`../../outside.md`, absolute `specFile`); see QA-04 |

M5 is the AC-504 mutation that no package report ran. Reverts: `lib\proposal.ps1` `aba2fe42...5f63`, `lib\cli.ps1` `574aaed6...4054`, both equal to the originals.

**Proposed tag** (owner, after this branch is merged into master and the open points are settled):

```powershell
git tag -a phase5-done -m "Phase 5 developer proposals: final QA docs/audits/2026-12-02-phase5-final-qa.md" master
```

## Open points for the owner (each with my recommendation)

1. **Spec gap FR-511** (QA-02, package C): `test-harness-e2e.ps1` (AC-313 exit-4 protocol case, m-1 case) and `test-harness-unattended.ps1` (`$unsupported`) use `plan` instead of `develop`. Recommendation: confirm. `develop` is now supported, so it cannot be the exit-4 example; `plan` is still unsupported and the asserted exit code, protocol and byte-identical checks are unchanged.
2. **Spec gap FR-511 (2)** (QA-02, package C): the RN-11 static pins in `test-harness-concurrency.ps1` (Enter callers + `Invoke-HarnessCliApproveRun`, `Invoke-HarnessCliDevelopRun`; Exit caller + `Invoke-HarnessCliPhase5Command`) and `test-harness-scan-context.ps1` (Enter calls 2 -> 4). Recommendation: confirm. FR-503 and OQ-514 require the lock for both commands; the other checks of those cases (the `-Name $name` form, every Exit in a `finally`, scan and context without the lock) are kept.
3. **AC-512 suite count** (QA-01): three new suites (`test-proposal`, `test-propose-change`, `test-harness-develop`), not two. Recommendation: accept three and record it as a spec erratum (AC-512 "three more"; FR-511 and Affected Files name `test-propose-change.ps1`). Folding B's 49 cases into another suite would be churn with no gain.
4. **Interpretations** (C 1 to 9, D 1 to 4). Recommendation: accept all.
   - C6, the new manifest key `budget.estTokens`: it is the CLI's own `Test-AgentContextBudget` total that AC-506 compares with `est_prompt_tokens`; optional in the schema, so older readers ignore it. Accept.
   - C1 (`specFile` with `/`, artifact paths with `\`), C2 (revision above 999 is `invalid_arguments`), C3 (`-Overwrite` moves the old record only after spec-validate), C4 (reparse `approvals` folder: `invalid_arguments` for approve, exit 3 for develop), C5 (`runId` checked before it names a folder), C7 (no ` at line` without a line), C8 (console prints a path only when it passed every rule), C9 (stage script lines before the CLI `ERROR:` line): consistent with the spec and the code I read.
   - D1 (README, checklist, skill wording) and D2 (the negative "develop not unsupported" assertions are inside FR-511's phrase lists): accept. D3: the AC-510 mutations are hand-run; the AC-407 ninth-step mutation also has an in-suite case; adding an in-suite `allow approve *` case is optional.
   - D4 (live behaviour of the new `ask` and `deny` rules): still open. E gives only indirect evidence (mode `default`, the commands match `ask` rules, the owner reported no missing prompt); the `Edit` deny on `approvals\` was not exercised live. Recommendation: accept for the tag; a 2-minute live probe in a `default`-mode session (one `approve` prompt, one Edit refused under `approvals\`) when convenient.
5. **The E report's own open points.**
   - a. Cumulative footprint (QA-03). Recommendation: accept for this phase (target equal over the whole evaluation, `gitDirty` false in every manifest, the offline AC-502 tripwires cover every `develop` outcome per run), and take a per-run check in the next live evaluation.
   - b. Prompts inferred, not logged. Recommendation: accept, same probe as point 4 D4.
   - c. Keep the Markdown format (5 of 5 parsed, D-518). Recommendation: keep it; n = 5 of three tasks is indicative only.
   - d. The hard-coded 50 in p5eval-5 (`needs_input`, but `_MAX_LENGTH = 50` in the draft). Recommendation: a `harness-reviewer` checklist item now (a value named in an open question must not appear as a constant in a file); a `developer.md` line only with its own decision and golden (D-508).
   - e. FR-509 window share 18.0% (answer-only estimate about 9.1%) against the baseline 1.8% / 1.3%. Recommendation: record it as the share of an evaluation window, not a steady state; measure again after some real `develop` use.
   - f. Small follow-ups: in Bash, quote `-TargetPath` and use forward slashes (one line in README or the skill); the "sis propostes" counting slip needs nothing. Recommendation: a small docs follow-up after the tag.

## Concept in plain words

A final QA is the held-out test set of a phase: the people who built a feature also wrote its tests, so their tests share their blind spots. Here that showed twice. The suites "knew" the rules worked because each package said so; re-running the mutations (break a rule on purpose, see a test go red) is the check that the tests really watch the rule. And QA-04 is a blind spot of that kind: the traversal test puts its trap file in a place a realistic bug would never look, so the test still catches the bug, but by a different assertion than the one meant for it.

## AC details

- **AC-501 PASS.** `test-proposal.ps1` (in test-all): the literal fixture table, the path table, 200 generated inputs, the junction case (ran; see the suite output in test-all). M1 to M4 above are the four mutations the AC names. QA-05, QA-06.
- **AC-502 PASS.** Parser part: `test-proposal.ps1` tripwire after every fixture through the validator (A's M9, "validator creates the parent folder", is A's claim, not re-run). CLI part: `test-harness-develop.ps1` asserts on every develop case the SHA-256 and file list of the target including `.ai-harness\specs`, `.ai-harness\approvals` and `.git\index`, and that the harness changes only under `runs\` and `logs\` (code read, lines 241 to 256). `approve` changes only its record (case at line 405).
- **AC-503 PASS.** Static scans: `lib\proposal.ps1` (`test-proposal.ps1`), the builder and `propose-change.ps1` (`test-propose-change.ps1`), the develop and approve functions (`test-harness-develop.ps1`). My grep of `proposal.ps1` and `propose-change.ps1` finds none of the NFR-503 constructs; the only dot-sources are the stage script's own libraries. Canary fixture through the validator and through `develop`.
- **AC-504 PASS, 1 SKIP.** Code read: `Test-HarnessCliApproval` (`scripts/lib/cli.ps1` lines 2721 to 2820) follows FR-505 steps 1 to 5 in order; the spec path is derived from `-Name` and `revision`, `specFile` is only compared; binding checks workflow, status, canonical target, name, revision, `specSha256` and the `approval` artifact hash; `runId` passes `Test-HarnessRunId` first. Suite: every case of the AC, each exit 3 with the stage never called. SKIP: the symbolic-link record (no privilege to create links); never PASS. M5 above; QA-04.
- **AC-505 PASS.** Suite: the outcome table rows, fixed `ERROR:` wording, the stages, `request.approval`, `proposal` counts, artifacts with `untrusted-draft`, the FR-507 files, `inputs\spec.md`, the model-failure rows with `proposal-parse` skipped, `artifact_in_use`, one run end to end through `propose-change.ps1` and the fake host.
- **AC-506 PASS.** `test-propose-change.ps1` (stage: zero `/api/generate`, one record `model_called` false, boundary 800/801) and `test-harness-develop.ps1` (end to end: `budget.parts[]`, `estTokens` = `est_prompt_tokens`, registry unchanged). The warn mode of the other workflows: existing suites stay green in test-all. The "no enforce copy" mutation is B's M2 and C's M3 (claims, not re-run: not one of the key rules of this QA).
- **AC-507 PASS.** Four new goldens, no existing golden changed (`git diff --name-status phase5-base -- tests/golden` lists only the four `A` lines); `test-agent-prompts.ps1` changed only its pinned function list and golden file list; `New-DeveloperProposalPrompt` read: parts as FR-506, `data` for spec, context, task.
- **AC-508 PASS.** `suggestedVerification[]` items are built only with `executed = $false`, `trust = 'untrusted-draft'` (`proposal.ps1` line 535); the develop suite asserts `verification[]` empty and no `verified-by-command` in every develop manifest; the verification-claims fixture.
- **AC-509 PASS.** `test-harness-develop.ps1` AC-509 cases and the AC-312 edits of `test-harness-cli.ps1` (the parser table rows of FR-503 and FR-505, `stages` with `develop` supported, agent `developer`, reason null, `approve` supported; four unsupported).
- **AC-510 PASS.** `test-claude-integration.ps1` (in test-all). My read: `settings.json` adds exactly `ask` `approve *` in both tools and the two `Edit` denies; allow unchanged. `CLAUDE.md` 56 lines, 6034 bytes; the skill still three `##` sections with eight steps, description names `approve` and `develop`; the reviewer keeps `tools: Read, Grep, Glob`. D's two mutations are claims (not key rules here).
- **AC-511 PASS (owner-accepted, 5a, 2026-12-02).** The E report has the per-run table (3 approve, 5 develop), the parse success rate with counts (5 of 5; valid rate 5 of 5), the FR-509 numbers against the baseline, and the checklist. Gaps: footprint is one cumulative check (QA-03); "Claude asked" is inferred. Owner decision (point 5a, 5b).
- **AC-512 PASS (owner-confirmed).** See the next section. Diff: zero unexplained changes; five paths outside Affected Files, each explained and confirmed by the owner on 2026-12-02 (points 1 to 3). Suite count: three more, not two (QA-01). test-all: see Tests.

## AC-512 details: `git diff --name-status phase5-base` (55 paths: 39 added, 16 modified)

`[CHECKED: git diff --name-status phase5-base -> exit 0]` against `d12a66f`. Classification:

| Class | Paths |
|---|---|
| expected (Affected Files, package A) | `scripts/lib/proposal.ps1`, `scripts/test-proposal.ps1`, 24 `tests/fixtures/proposals/*.md` |
| expected (package B) | `scripts/lib/agent-exec.ps1` (one new function), `scripts/propose-change.ps1`, 4 `tests/golden/develop-*.txt`, `scripts/test-agent-prompts.ps1` (pinned list, golden list) |
| expected (package C) | `scripts/lib/cli.ps1`, `scripts/lib/workflow.ps1`, `scripts/lib/run-manifest.schema.json` (optional keys), `scripts/test-harness-develop.ps1`, `scripts/test-harness-cli.ps1` (AC-312 edits) |
| expected (package D) | `CLAUDE.md`, `.claude/settings.json`, `.claude/skills/harness/SKILL.md`, `.claude/agents/harness-reviewer.md`, `scripts/test-claude-integration.ps1`, `README.md` (hunks only in "Unified CLI", "Developer proposals", "Claude Code") |
| expected (`docs/audits/*phase5*`, one report per package) | the A, B, C, D and E reports (the brief lists E as outside; the row's pattern covers it either way) |
| owner-authorized (2026-12-02, commit `d12a66f`, not Phase 5) | `LICENSE` (new), `README.md` `## License` section at the end (4 lines) |
| owner-confirmed spec gaps (open points 1 to 3, confirmed 2026-12-02) | `scripts/test-propose-change.ps1` (new, B), `scripts/test-harness-e2e.ps1`, `scripts/test-harness-unattended.ps1`, `scripts/test-harness-concurrency.ps1`, `scripts/test-harness-scan-context.ps1` |
| unexplained | none |

Not modified, as the spec requires (`git diff --name-status phase5-base -- .ai AGENTS.md scripts/lib/config.ps1 scripts/lib/manifest.ps1 scripts/lib/telemetry.ps1 scripts/usage-report.ps1 specs docs/roadmap tests/golden` lists only the four new goldens): `.ai/*`, `AGENTS.md`, `config.ps1`, `manifest.ps1`, `telemetry.ps1`, `usage-report.ps1`, the spec, the roadmap, existing goldens. Legacy scripts: no path in the diff.

The four edited suites, diff read line by line: e2e 8 lines (case title, `develop` -> `plan` twice, expected workflow `plan`); unattended 1 line (`develop` removed from `$unsupported`); concurrency 4 lines (two expected caller lists extended); scan-context 1 line (`Enter calls` 2 -> 4). No other assertion or expected value changed.

## Review notes (no finding)

- The parser follows FR-501 in the order the spec gives: fence first, then headings, then `FILE:` lines; content between a `FILE:` fence is never reparsed; `output_too_large` returns before any parse.
- Error and warning `detail` and `path` go through `ConvertTo-HarnessProposalSafeText` (printable ASCII, `?` otherwise); `files[].path` in `proposal.json` stays raw, and the CLI prints a path only when it passed every rule (C8). Consistent with NFR-503.
- The lock: both new Enter calls are inside the `try` of `Invoke-HarnessCliPhase5Command`, whose `finally` exits the lock (C report; the concurrency suite asserts every Exit in a `finally`).

## Suggested follow-ups (not done here)

1. QA-04: add a canary at `<t>\..\outside.md` to the AC-504 traversal case.
2. Spec erratum for QA-01 and QA-02 (FR-511, AC-512, Affected Files), if the owner confirms.
3. The E follow-ups: the `-TargetPath` quoting line; the reviewer checklist item of point 5d.
4. A short live probe of the new `ask` and `deny` rules (point 4, D4).
