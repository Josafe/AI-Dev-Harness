# Phase 3 final control (independent Opus gate before `phase3-done`)

## Executive summary

**Verdict: READY WITH MINOR FOLLOW-UPS.** No blocking defect was found. One important finding is about documents only: the spec still says "Not approved" and lists every Open Question as undecided. The owner can fix that in the approval commit. Ten minor findings follow: rare internal-error paths that break the output protocol, test gaps and README wording. None of them changes a result of a normal run.

**Scope.** Master `28f1463`, read-only review in worktree `phase3-final-control-da9ee5`. I implemented none of Phase 3. No production code, test or spec was changed. Every temporary mutation was reverted, and its SHA-256 equals the hash before the edit. The only file this control adds is this report.

**1. Determinism (AC-324): PASS.** `scripts\test-all.ps1` ran twice in a row on an idle, clean tree (11:16:50 to 11:27:20 and 11:27:38 to 11:37:19). Both runs: 31 discovered, 30 executed, 30 PASS, 0 PASS WITH SKIPS, 0 FAIL, 1 skipped (`test-spec-integration.ps1`, live), `STATUS: PASS WITH SKIPS`, exit 0. The tripwire was clean in all 30 suites (328 entries before and after). Each suite has the same count in both runs (table in section 3). After the `N,N s` timings are removed, the two logs differ only in two heartbeat lines of run 1 (`... still running: test-harness-e2e.ps1 (60 s)` and the same for `test-harness-manifest.ps1`). Those lines depend on time, so they count as times (finding m-8). `git status --porcelain` was empty after each run.

**2. AC-323: PASS.** `tests\lib\compare-engine-case-names.ps1 -RunSuites`: fixture 152 names (143 cases, 9 guard proofs), 3 suites, `[PASS]: 170 (expected 170)`, `STATUS: PASS`, exit 0, 99 s.

**3. Traceability: consistent.** The Traceability Matrix equals the inverse of the 33 `Verifies:` lines exactly (23 requirement rows, derived by script). I sampled 23 ACs, all 13 Opus-rated ones included. Every checklist row names a suite whose case really asserts the AC (section 4). One clause is weaker than the AC text: AC-321's "specify.ps1 in process ... same lines as at phase2-calibrated" is proven with mock stages only (m-6).

**4. Spot mutations (my own; none repeats a package mutation).** Three were required, and all three are killed. My extra probe (M-B') survives:
- M-A, FR-308 table: revised validation exit 3 no longer maps to CLI 1 `validation_failed`. Result: 1 FAIL (`test-harness-e2e`, AC-311 row). Killed.
- M-B, FR-311(d): `Exit-HarnessArtifactLock` removed from the `finally` of the `specify` handler. Result: 1 FAIL, the RN-11 static AST case. Killed, but only by the static case.
- M-B' (probe): `Exit-HarnessArtifactLock` made a no-op, so the lock is never released inside the process. Result: **0 FAIL** in `concurrency`, `e2e`, `review-status` and `unattended`, which is a test gap (m-2). The shipped CLI is not affected, because the OS releases the mutex when the process ends and an abandoned mutex counts as acquired.
- M-C, FR-305: an in-place `File.WriteAllBytes` instead of temp file plus `File.Replace`/`Move`. Result: 2 FAIL (the locked-manifest case, and the 200-rewrite stress, where a reader saw 12 partial or invalid reads). Killed.

**5. Scope and footprint: PASS.** `git diff --name-status phase2-calibrated..HEAD` touches 123 paths. Each one is in Affected Files, `docs/audits/*phase3*` or `docs/phase3-context.md`. Only one script was deleted: `test-engine-callsites.ps1`. `tests/golden/` holds 29 files, and the bytes on disk equal the tag's blobs. `.ai/`, `AGENTS.md`, `docs/roadmap/`, `docs/handoff/`, `validate-spec.ps1`, `build-context.ps1`, `benchmark-models.ps1` and `test-all.ps1` are unchanged against the tag. Phase 0 to 2 fixtures were not modified (only added files). The suites that were not changed keep the Phase 2 counts quoted by B9.

**6. Code review (`cli.ps1`, `manifest.ps1`, `telemetry.ps1`).** I checked the following and found them correct:
- The claim (`CreateDirectory` plus `.claim` `CreateNew`).
- The atomic write (temp file in the same folder, `Flush(true)`, `Replace`/`Move`, 50 retries).
- The reader retries, and the mutex handling (`AbandonedMutexException` counts as acquired, release in `finally`).
- One deadline per telemetry write, and `AI_HARNESS_RUN_ID` restored in every `finally`.
- The `-RunId` grammar checked before any path join, so there is no traversal.

The findings are all on rare paths: a throw before the first manifest write, or in the unsupported handler's write, ends without a valid `MANIFEST:` (m-1). There is also a claim-to-manifest window of up to 30 s (m-4), a partial `-Overwrite` move that is not listed (m-5), and `liveness_unverified` not printed (m-3).

**7. README:** six statements checked against the code, five correct. The `-Name` device-name rule is worded wrongly (m-7).

**Findings.** Blocking: none. Important: I-1 (spec status and OQs not recorded as decided). Minor: m-1 to m-10. All are in section 2, with evidence.

**Open owner decisions** (section 6): OQ-318, accept as a separate Phase 2 text change after the tag; OQ-322, a roadmap commit, preferably before the tag. Also record OQ-301 to OQ-321 as decided, the way they were implemented, and adopt OQ-315 (64 characters) as a follow-up.

**Not verified.** Anything against a live Ollama (the live suite is skipped; section 8 is the owner's check). Volumes without 8.3 names. Another Windows user or an elevated holder of a mutex. The m-1 paths: they need an injected I/O failure, which I did not run because the CLI root is the repository (lines cited instead).

---
## 1. Method

- Read only `AGENTS.md`, `docs/phase3-context.md`, the summaries of the `docs/audits/*phase3*.md` reports (all of the B9 close-out checklist), and the spec sections named in the task. Code was opened only where a check needed it.
- `test-all` was started from Git Bash as `powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/test-all.ps1`, with output captured to a file outside the repository and nothing else running in the tree. The comparison removed only `N,N s` timings.
- Mutations were done with a helper outside the repository. It works in five steps:
  1. Read the file bytes and require the anchor text exactly once (or a named occurrence).
  2. Write the mutated bytes.
  3. Run one suite, `powershell.exe -NoProfile -NonInteractive -File`.
  4. Write the original bytes back in a `finally`.
  5. Compare the SHA-256 with the value from before the edit.

  `git status --porcelain` was empty after each mutation.

## 2. Findings (ranked)

### Blocking

None.

### Important

**I-1. The spec does not record its approval or the owner's decisions.**
- What the files say: `specs/harness-phase-3-unified-cli.md` line 4 reads "Status: Draft, revision 2 ... Not approved". Open Questions (line 630) says "Each has a RECOMMENDATION; none is decided."
- Why that conflicts: Phase 3 was implemented against D-301 to D-314, against the recommendations of OQ-301, 305, 308, 310, 314, 319, 320 and 321, and against the three B9 decisions the owner made. Phase 2's spec records its approval in its Status line (`specs/harness-phase-2-shared-engine.md` line 4: "Approved for implementation by the human owner on 2026-11-22").
- Why it matters: AGENTS.md says specifications are the source of truth (principle 1), and that traceability and human approval are required (principles 8 and 9). Tagging `phase3-done` on a spec that says "Not approved" leaves no record of what was approved.
- Fix: documents only, no code. In the approval commit, record the approval, and the revision as implemented, in the Status line. Mark each OQ as decided with its outcome, or as still open (OQ-315, 316, 317, 318, 322).

### Minor

**m-1. A few internal-error paths break the FR-308 protocol after `RUN_ID:`.** FR-308 and AC-313 say: after the claim, the last line is `MANIFEST:` and the manifest exists, validates and holds the exit code. Every path below needs an I/O failure or a bug. No test covers them.

(a) Unsupported commands (`lib/cli.ps1`):
- Lines 1307-1312 (manifest not valid) and 1313-1318 (`Write-HarnessManifest` throws) print `ERROR: internal_error:` after `RUN_ID:` and return with exit 2. No `MANIFEST:` line is printed, and the run folder holds only `.claim`.
- `New-HarnessCliManifest` (line 1287) is outside any `try`. If it throws, the `catch` of `Invoke-HarnessCli` (2604-2607) prints the error and nothing else.

(b) `specify`, `review`, `revise`, `scan`, `context`:
- A throw before `$Run.Manifest` is set skips the completion. That covers the `inputs\task.md` write (1686, 1983) and `New-HarnessCliManifest` (1688, 1985, 2443). The skipped completion is in the handlers' `catch` (`if ($null -ne ...Manifest)`, 1915, 2170, 2516).
- The handler then prints `ERROR: internal_error:` and `MANIFEST: <path>` (1932, 2187, 2531) for a file that does not exist. A long `-Name` under a deep target, which exceeds MAX_PATH, is one realistic trigger (see OQ-315).

(c) If the final `Complete-HarnessCliSpecifyRun` in the `catch` fails too, for example because `Write-HarnessManifest` used up its 50 retries:
- The manifest stays at its last checkpoint: `running`, `exitCode` null.
- The process exits 2, and `status` later shows `abandoned`, not the error.

Suggested follow-up: write a minimal `failed`/`internal_error` manifest in these branches (the unsupported handler can use the same `try` shape as `specify`). Add one test that shadows `Write-HarnessManifest` or the task write, in a temporary harness copy.

**m-2. Releasing the artifact lock is proven only statically.**
- M-B' turned `Exit-HarnessArtifactLock` into a no-op, so a run never releases its lock inside the process. The change survived `test-harness-concurrency` (25/25), `test-harness-e2e` (105/105), `test-harness-review-status` (70/70) and `test-harness-unattended` (63/63).
- Only the AST case "RN-11 static ... released in the finally of both handlers" (`test-harness-concurrency.ps1` line 655) would catch the call being removed (M-B).
- For the shipped CLI, which runs as one process per run, the OS releases the mutex when the process ends, so the practical effect is nil. A host that calls `Invoke-HarnessCli` more than once in one process would block other processes until it exits; on its own thread, a recursive acquire hides the problem.
- Suggested test: an in-process run, then a child-process run on the same target and name while the test process is still alive. It must succeed.

**m-3. The spec edge case `liveness_unverified` is not printed.**
- Spec Edge Cases (line 607) says `status` shows `running` "with `liveness_unverified` in its output" when the start time is unreadable.
- `Get-HarnessRunStatus` computes `livenessUnverified` (`lib/manifest.ps1` lines 633 and 638). `Invoke-HarnessCommandStatus` (`lib/cli.ps1` 2245-2274) drops it, in both text and `-Json` output.
- No AC names it and no test covers it.

**m-4. Window between the claim and the first manifest.**
- `New-HarnessCliManifest` runs `git rev-parse HEAD` (timeout 10 s) and `git status --porcelain` (timeout 20 s; `lib/cli.ps1` 543, 548) before the first `Save-HarnessCliRun` (1718).
- In that window the run folder holds only `.claim` (plus `inputs\task.md`). During it, `status` gives `manifest_invalid`, `list` shows `unreadable`, and FR-310 detection does not see the run.
- A run killed in this window stays `unreadable` for ever.
- On this repository the window is short. The 30 s worst case is a git hang.

**m-5. A partial `-Overwrite` move is not listed in the manifest.**
- `Move-HarnessCliSpecFamily` (`lib/cli.ps1` 714-731) moves files one by one. If the second move throws (for example, a file open in an editor), the `foreach` that adds `replaced` artifacts (1771-1773, 2051-2053) never runs.
- The file already moved sits in `runs\<id>\replaced\`, with its bytes kept, but it is missing from `artifacts[]`. The run ends `internal_error`.

**m-6. One AC-321 clause is proven only with mock stages.**
- AC-321 says that on the fake host with the real scripts, "`specify.ps1` in process with output captured prints the same lines as at `phase2-calibrated`".
- The suites prove frozen `specify.ps1` stdout with mock stages only (`test-harness-workflow.ps1` 419-424, the `specify-output-*.txt` fixtures). The real scripts run legacy `specify.ps1` on the fake host only in AC-306 (`test-harness-unattended.ps1` 433), which checks the files written, not the lines printed.
- The B4 report counts the clause as covered by the B2 suite. It is a traceability gap, not a defect.

**m-7. The README states the `-Name` device-name rule wrongly.**
- README line 91: "cannot start with a Windows device name (`CON`, `NUL`, `COM1`, ...)".
- The code (`Test-HarnessCliName`, `lib/cli.ps1` 260-261) checks only the part before the first dot. A read-only in-process repro shows `console`, `CONTEXT` and `com1x` accepted, and `con`, `nul.txt` refused.
- The code matches FR-319 and AC-328; only the README wording is wrong. Suggested wording: "the part before the first dot is not a Windows device name", as the `-RunId` bullet says.

**m-8. `test-all` prints heartbeat lines that depend on time.**
- `... still running: <suite> (60 s)` appears in run 1 only (`e2e` 66.8 s and `manifest` 63.9 s, close to the 60 s mark).
- Under AC-324 ("equal once times are removed") these lines are time. A strict log comparison must drop them; this report did.

**m-9 (nit). A telemetry read can wait about twice the deadline.**
- `Read-HarnessModelTelemetry` (`lib/telemetry.ps1` 174-218) waits up to `-LockWaitMs` (10 s) for the mutex. It then retries `IOException` for up to another `-LockWaitMs`, because the retry stopwatch starts after the wait.
- Per agent stage that is two reads, so up to about 40 s in the worst case. FR-311(c) "one deadline" binds only the writer, so this is not a requirement violation.

**m-10 (nit). Possible double BOM.** With the lock unavailable, two writers creating a new JSONL at the same moment can both see `Length 0` and both write a BOM (`lib/telemetry.ps1` 133). The spec accepts record loss on that path (Edge Cases), so this is a note only.

## 3. The two `test-all` runs side by side

| # | Suite | Run 1 | Run 2 | Passed (both) | Tripwire (both) |
|---|---|---|---|---|---|
| 1 | test-syntax | PASS | PASS | 83 files, 0 errors | clean |
| 2 | test-agent-budget | PASS | PASS | 41 | clean |
| 3 | test-agent-errors | PASS | PASS | 43 | clean |
| 4 | test-agent-exec | PASS | PASS | 113 | clean |
| 5 | test-agent-prompts | PASS | PASS | 27 | clean |
| 6 | test-agent-telemetry-v2 | PASS | PASS | 43 | clean |
| 7 | test-agent-telemetry | PASS | PASS | 23 | clean |
| 8 | test-build-context | PASS | PASS | 15 | clean |
| 9 | test-engine-callsites-review-spec | PASS | PASS | 58 | clean |
| 10 | test-engine-callsites-revise-spec | PASS | PASS | 52 | clean |
| 11 | test-engine-callsites-run-agent | PASS | PASS | 60 | clean |
| 12 | test-engine-signals | PASS | PASS | 38 | clean |
| 13 | test-harness-cli | PASS | PASS | 175 | clean |
| 14 | test-harness-concurrency | PASS | PASS | 25 | clean |
| 15 | test-harness-context | PASS | PASS | 25 | clean |
| 16 | test-harness-e2e | PASS | PASS | 105 | clean |
| 17 | test-harness-manifest | PASS | PASS | 31 | clean |
| 18 | test-harness-review-status | PASS | PASS | 70 | clean |
| 19 | test-harness-scan-context | PASS | PASS | 59 | clean |
| 20 | test-harness-unattended | PASS | PASS | 63 | clean |
| 21 | test-harness-workflow | PASS | PASS | 51 | clean |
| 22 | test-mode-propagation | PASS | PASS | 11 | clean |
| 23 | test-registry-callsites | PASS | PASS | 56 | clean |
| 24 | test-registry-engine | PASS | PASS | 63 | clean |
| 25 | test-registry | PASS | PASS | 86 | clean |
| 26 | test-run-agent | PASS | PASS | 5 | clean |
| 27 | test-scan-repository | PASS | PASS | 26 | clean |
| 28 | test-shipped-config | PASS | PASS | 7 | clean |
| 29 | test-spec | PASS | PASS | 17 | clean |
| 30 | test-validate-spec | PASS | PASS | 54 | clean |
| 31 | test-spec-integration | SKIPPED | SKIPPED | not executed (live) | n/a |

Summary line in both runs: `Suites discovered: 31 | Executed: 30 | Passed: 30 | Passed with skips: 0 | Failed: 0 | Skipped: 1`, `FAILED_SUITES: none`, `STATUS: PASS WITH SKIPS`, exit 0. Tripwire: 328 entries before and after each suite. Log diff after timing normalization: only the two heartbeat lines of m-8. The run lengths were 10 min 30 s and 9 min 41 s.

## 4. AC-323, mutations, traceability sample

**AC-323.** `powershell.exe -NoProfile -NonInteractive -File tests\lib\compare-engine-case-names.ps1 -RunSuites`. It ran `test-engine-callsites-run-agent.ps1` (34 s), `-review-spec.ps1` (35 s) and `-revise-spec.ps1` (30 s). Fixture: 152 names. `[PASS]`: 170 (expected 170). `STATUS: PASS`, exit 0.

**Mutation table** (SHA-256 before and after restore are equal in every row; `git status` empty after each):

| # | Rule | File and edit | Suite(s) | Result | SHA-256 before = after |
|---|---|---|---|---|---|
| M-A | FR-308 outcome table: revised validation exit 1 **or 3** is CLI 1 `validation_failed` | `lib/workflow.ps1` 733: `-eq 1 -or $revisedExitCode -eq 3` became `-eq 1` | harness-e2e | **1 FAIL** (AC-311 "revised validation exit 3"); 104 pass | `71F4DC980CC3CBF123F38DCC218E00C8AB657FEC5208ED8C0CD452BC50AAEBA4` |
| M-B | FR-311(d): lock released in `finally` | `lib/cli.ps1` 1923: the `Exit-HarnessArtifactLock` call of the `specify` handler removed | harness-concurrency | **1 FAIL** (RN-11 static AST case); 24 pass | `2986F221D4CAE86D72ADC683AF9239EA2D66437407124AEDE8997F1C7269D457` |
| M-B' (probe) | the lock is really released at the end of a run | `lib/cli.ps1` 789: the `ReleaseMutex`/`Dispose` body of `Exit-HarnessArtifactLock` became `return` | concurrency, e2e, review-status, unattended | **0 FAIL** (25, 105, 70, 63 pass): survives, see m-2 | same as M-B |
| M-C | FR-305 atomic manifest write | `lib/manifest.ps1` 289-290: `Replace`/`Move` became an in-place `File.WriteAllBytes($Path, $bytes)` and a delete of the temp file | harness-manifest | **2 FAIL** (locked manifest; 200-rewrite stress: `reader2 unreadable, partial or invalid reads: expected 0, got 12`); 29 pass | `606BE80D9BF6EA56E44ECF40A0C648A65C58102A2D3A7E9ECFC1295FE085A18D` |

Earlier package mutations I did not repeat:
- B1 used `Copy` over the manifest.
- B4 used MANIFEST order, `dependency failed`, `artifact_exists` and the env restore.
- B5 used `review_failed`, `revise` validation, `artifact_exists`, status and sort.
- B6 used Acquired forced, the key, abandoned and the telemetry deadline/CSV/AppendData/retry.

**Traceability sample** (case found in the cited suite, and the case body asserts the AC text; "line" is the `Test-Case`/`Invoke-Case` line):

| AC | Opus | Checklist row | Case(s) found | Assertion matches AC? |
|---|---|---|---|---|
| AC-301 | | harness-cli | `test-harness-cli.ps1` 232 (no param block, AST), 243 (literal table), 401 (argument errors: exit 2, one ERROR line, runs empty), 438 (relative path, `C:\x` = `C:\x\`) | yes |
| AC-303 | O | harness-workflow, harness-e2e | `test-harness-e2e.ps1` 355: 13 scenarios, calls equal `specify-calls-*`, CLI exits `0 0 1 3 1 2 2 2 1 2 2 2 2` literal; workflow 419 (legacy stdout fixtures) | yes |
| AC-305 | O | harness-e2e, harness-manifest | e2e 371, 391, 407, 421 (id grammar, exact files, env set and restored, `.gitignore`) | yes (`.gitignore` has `/runs/`, a recorded B1 decision) |
| AC-307 | O | harness-e2e, review-status | e2e 430 (child pid, six stages, hashes, trust, verification empty), 1004 (value sets over every manifest) | yes |
| AC-308 | O | harness-manifest, harness-e2e | manifest 622, 672, 702 (200 rewrites, readers), 792 (200 KB < 5 s); e2e 464 (checkpoint seen by a running stage) | yes (M-C kills 702 and 672) |
| AC-309 | | harness-manifest | manifest 373-592 (missing key, type, enum, pattern, schemaVersion 2, invariants, literal XR-08 lists, temp schema copy) | yes |
| AC-310 | O | harness-e2e | e2e 505, 535, 566 (12 categories), 581, 593, 613 (BOM, 31-column header) | yes |
| AC-311 | O | harness-e2e | e2e 652 (17-row matrix), 665, 676, 689, 698, 704 (`-LoadCheck`) | yes (M-A kills a row) |
| AC-312 | | harness-cli | cli 494, 579, 615, 634 | yes |
| AC-313 | O | harness-e2e | e2e 734, 740 (exits 0 to 4, child processes), 748, 757, 768; `Assert-Protocol` (e2e 259-279) checks RUN_ID first, MANIFEST last, ERROR just before, manifest exists, valid, exitCode | yes, for normal paths (m-1 is outside) |
| AC-315 | | review-status | review-status 944, 968, 982 (running then abandoned after a kill), 1041, 1066, 1090, 1125 | yes, but the edge case `liveness_unverified` is not tested (m-3) |
| AC-316 | O | harness-concurrency | concurrency 450 (two names), 494 (one key, spellings, 8.3), 537 (abandoned with the parent holding a handle), 570 (refused `Global\`), 604 (FR-310) | yes |
| AC-317 | O | agent-telemetry-v2 | `test-agent-telemetry-v2.ps1` 923 (4 x 40), 948, 973 (BOM bytes), 997 (`-LockWaitMs` 300), 1019 (abandoned) | yes |
| AC-320 | | harness-scan-context | scan-context 328-452, 667, 690, 802 | yes |
| AC-321 | O | harness-e2e, scan-context | e2e 785, 827, 844, 860, 876; scan-context 723, 733 | mostly; the `specify.ps1` in-process clause uses mock stages only (m-6) |
| AC-322 | | engine-callsites-run-agent | run-agent suite 525 | yes |
| AC-327 | O | harness-e2e | e2e 785 (block 812-826: marker only in `inputs\task.md`, not in any other run file, JSONL or CSV) | yes |
| AC-328 | O | harness-e2e | e2e 897 (9 bad names), 909, 917 (four family files), 935, 947 (`-Overwrite`), 971 (junctions) | yes |
| AC-329 | | harness-manifest | manifest 239-348 (bad ids, 64 chars, 4 x 200 claims, env rules) | yes |
| AC-330 | | harness-workflow | workflow 477-641 (success stream, `LASTEXITCODE` 7, throws, hooks, real scan and build-context) | yes |
| AC-331 / 332 | | engine-signals | signals 145-203 (literal rows), 217-289 (three load failures, discriminator, hints not reworded, warm-up) | yes |
| AC-333 | | engine-signals, harness-cli | cli 819-1075 (exit 0/1/2, routes, nvidia-smi, `-LoadCheck` bodies) | yes |
| AC-334 | O | review-status | review-status 388-900 (PASS and FAIL, revision rounds, `artifact_exists`, `-Overwrite`, real scripts) | yes |

`Verifies:` against the Traceability Matrix: I derived the inverse of the 33 `Verifies:` lines by script and compared it with the 23-row table. The two are **identical**. FR-312 and AC-318 are cut (D-301) and appear in neither.

## 5. Scope, footprint, README

- `git diff --name-status phase2-calibrated..HEAD` lists 123 entries.
  - Status A: 20 `docs/audits/*phase3*` files, `docs/phase3-context.md`, the five new libraries/entry point, 13 new suites, the spec, 55 new fixture files, 2 `tests/lib` helpers, 12 mocks.
  - Status D: `scripts/test-engine-callsites.ps1`.
  - Status M: `.gitignore`, `README.md`, `lib/agent-exec.ps1`, `lib/telemetry.ps1`, `review-spec.ps1`, `revise-spec.ps1`, `run-agent.ps1`, `scan-repository.ps1`, `specify.ps1`, `test-agent-exec.ps1`, `test-agent-prompts.ps1`, `test-agent-telemetry-v2.ps1`, `specs/harness-phase-2-shared-engine.md`.

  Each entry matches a row of Affected Files (rows 1 to 5), and nothing outside them is touched.
- Not modified: `.ai/`, `AGENTS.md`, `tests/golden/`, `docs/roadmap/`, `docs/handoff/`, `validate-spec.ps1`, `build-context.ps1`, `benchmark-models.ps1`, `test-all.ps1` (`git diff --quiet phase2-calibrated -- <path>`). The 29 golden files on disk equal the tag's blobs (`sha256sum` of each file against `git show phase2-calibrated:<file>`). The Phase 0 to 2 fixtures have no `M` entry.
- README spot checks against the code:
  1. "`-Mode` default `requirements`, `-Revision` default 0 for `review`": `Test-HarnessCliInvocation` 346-357. Correct.
  2. "Option names case-insensitive and complete": 431-434 (`OrdinalIgnoreCase` equality, no prefixes). Correct.
  3. "A failure before the claim prints only the `ERROR:` line": 1855-1882, 2108-2135. Correct.
  4. "`doctor` exits 0 / 1 (missing or load failure) / 2 (registry, unreachable)": 1141-1142, 1176-1185, 1224-1225. Correct.
  5. "50 newest run folders ... `concurrent_run_detected`, nothing refused": 811-848. Correct.
  6. "`-Name` cannot start with a Windows device name": wrong wording (m-7).

## 6. Open owner decisions and recommendations

| OQ | State | Recommendation |
|---|---|---|
| **OQ-318** reword the `http_5xx` and `transport_reset` hints | open | Accept the reword, but as a separate, small Phase 2 text change after `phase3-done`. Phase 2 tests and A4's AC-332 case "hints of http_5xx and transport_reset are not reworded (RN-16)" pin the current text, so the change needs its own test update and review. Not blocking. |
| **OQ-322** roadmap text for D-302 and D-303 (XR-06, XR-03, XR-04, Phase 3 AC-302) | open | Make the roadmap commit before the tag, so the tagged tree describes what shipped. Not blocking. |
| OQ-315 `-Name` length limit | open, not in FR-319 | Adopt 64 characters as a Phase 3 follow-up. With m-1(b), a long name under a deep target is a realistic MAX_PATH trigger for `internal_error` after the claim. |
| OQ-316 effect of `prompt_truncation_detected` | open | Keep it warning-only. Revisit after the owner's live run (section 8 step 3 records whether it fires). |
| OQ-317 model-switch policy | open | As recommended: no engine policy; `doctor` reports `ollama ps`. |
| OQ-321 `-LoadCheck` default | implemented off | Keep off; record it as decided. |
| OQ-301, 305, 308, 310, 314, 319, 320 | implemented as recommended (tests pin them) | Record them as decided in the spec (I-1). |
| B9 OQs (AC-323 checker, Affected Files row, two runs) | decided or done | The two `test-all` runs are done here (section 3). |

## 7. Commands used (for reproduction)

```text
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts/test-all.ps1            (twice; logs kept outside the repo)
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File tests/lib/compare-engine-case-names.ps1 -RunSuites
git diff --name-status phase2-calibrated..HEAD
git diff --quiet phase2-calibrated -- tests/golden .ai AGENTS.md docs/roadmap docs/handoff ...
mutation helper: anchor text, mutated bytes, one suite, original bytes restored in finally, SHA-256 compared
```

## 8. Owner's live Ollama check (not run by this control)

Run from the harness root in Windows PowerShell 5.1, with Ollama started and the models of `.ai\config.json` installed. Nothing here is verified by this control.

**0. A small sample target outside the harness root** (the CLI refuses a target that equals or contains the harness root):

```powershell
$t = Join-Path $env:TEMP 'p3-live-target'
New-Item -ItemType Directory -Force -Path $t | Out-Null
Set-Content -Path (Join-Path $t 'README.md') -Encoding UTF8 -Value "# Adder`r`nA command-line tool that adds two integers and prints the sum."
```

**1. Preflight** (expected exit 0; 1 means a model is missing or does not load; 2 means registry invalid or Ollama unreachable):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\harness.ps1 doctor -Json
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\harness.ps1 doctor -LoadCheck
```

Look at: `ollama.reachable` true, `version` set, every model `installed`, each load check `loaded` with a duration (cold 9b about 11 to 13 s, 35b about 36 s per OQ-317), `findings` empty.

**2. One specify run with a known id** (P3LIVE-7731 is a task marker for the AC-327 check):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\harness.ps1 specify -TargetPath $t -Name adder -RunId p3-live-001 -Task "P3LIVE-7731 Specify a command-line tool that adds two integers given as arguments and prints the sum; invalid input prints an error and exits 1."
$LASTEXITCODE
```

Expected exit codes: **0** (review PASS, possibly after revisions), **1** (`max_revisions_reached` or `validation_failed`: a model outcome, not a harness defect), **3** (`needs_human_input` from the validator). **2** is an error: read the `ERROR:` line and `error.category`/`error.engineCategory` in the manifest. **4** must never appear for `specify`. The stdout must start with `RUN_ID: p3-live-001` and end with `MANIFEST: <harness>\runs\p3-live-001\manifest.json`; on a nonzero exit the line before it is `ERROR: <category>: ...`.

**3. The manifest** (`runs\p3-live-001\manifest.json`, also `harness.ps1 status -RunId p3-live-001 -Json`):

```powershell
. .\scripts\lib\manifest.ps1
$text = Read-HarnessManifestText -Path (Join-Path (Get-Location) 'runs\p3-live-001\manifest.json')
$m = ConvertFrom-Json -InputObject $text
(Test-HarnessManifest -Manifest $text).valid   # True
$m.status; $m.exitCode                                    # succeeded/0, or failed/1|2, needs_input/3; exitCode = $LASTEXITCODE
$m.stages | Format-Table id, attempt, status, exitCode, durationMs, callId, engineAttempts, verdict
$m.stages | Where-Object kind -eq 'agent' | ForEach-Object { $_.resolution; $_.budget; $_.warnings }
$m.artifacts | Format-Table role, path, sha256, trust
$m.warnings; $m.error
```

Check: stages in order `spec-generate`, `spec-validate`, `spec-review` (attempt 1), and per FAIL `spec-revise`/`revised-validate`/`spec-review` (attempt n+1); planned stages after a failure are `skipped` with `dependency failed: <id>`; every agent stage has a `callId`, `engineAttempts` (1 normally), `resolution.model` equal to the profile's model (`spec` fast, `spec-reviewer` review, `spec-reviser` deep), `budget.withinBudget`; no `telemetry_record_missing`; the warning `prompt_truncation_detected` must NOT appear for this small task (if it does, a `WARNING: prompt_truncation_detected:` line was printed: record it for OQ-316); each artifact `sha256` equals `(Get-FileHash <target>\<path>).Hash.ToLower()`; `trust` is `untrusted-draft`; `process.pid` is the finished harness process, so `harness.ps1 status -RunId p3-live-001` shows `status` equal to `recordedStatus` (not `abandoned`).

**4. Telemetry** (`logs\model-calls.jsonl`):

```powershell
$records = Get-Content logs\model-calls.jsonl | Where-Object { $_ } | ForEach-Object { $_ | ConvertFrom-Json } | Where-Object run_id -eq 'p3-live-001'
$records | Format-Table agent, model, status, call_id, attempts, error_category, prompt_chars, prompt_eval_count, duration_ms, warnings
Select-String -Path logs\model-calls.jsonl, logs\model-calls.csv -SimpleMatch 'P3LIVE-7731'   # no output (AC-327)
Select-String -Path runs\p3-live-001\* -Recurse -SimpleMatch 'P3LIVE-7731' -ErrorAction SilentlyContinue   # only inputs\task.md
```

Check: exactly one record per agent stage, in stage order; each `call_id` equals the stage `callId`; `attempts` equals `engineAttempts`; `error_category` empty on success; `prompt_eval_count` roughly `prompt_chars / 3` to `/ 5` (a value far below is the truncation signal of FR-316). The CSV has the same rows.

**5. Two more runs** (protocol and overwrite on a real model):

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\harness.ps1 specify -TargetPath $t -Name adder -Task "same task" ; $LASTEXITCODE   # after step 2 wrote adder.md: 2, ERROR: artifact_exists, no model call, every stage skipped "not reached: artifact_exists"
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\harness.ps1 specify -TargetPath $t -Name adder-ctx -Include "README.md" -RunId p3-live-002 -Task "P3LIVE-7731 Same tool; respect the README." ; $LASTEXITCODE
```

The second: stages `scan`, `context` first (succeeded), `manifest.context.sha256` equals `Get-FileHash runs\p3-live-002\inputs\context.txt`, every agent stage has that `contextSha256`, `manifest.context.files[0].path` is `README.md`. Then `harness.ps1 list -Last 3` shows the three runs newest first.

**6. Optional:** `scripts\test-all.ps1 -IncludeLive` (the live suite `test-spec-integration.ps1`), then `git status --porcelain` must show nothing new outside `runs\` and `logs\` (both ignored by Git), and delete `$t` and the `runs\p3-live-*` folders when done.
