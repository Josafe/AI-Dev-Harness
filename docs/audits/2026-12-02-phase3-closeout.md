# Phase 3 close-out (follow-ups of the independent final control)

## Executive summary

**Result: the follow-ups are done; the owner can merge, approve and tag `phase3-done`.** Branch `claude/phase3-closeout-a00155`, starting from `4543233` (the final control report). Six commits, nothing pushed, merged, tagged or amended. One full `scripts\test-all.ps1` on an idle, clean tree: **31 discovered, 30 executed, 30 PASS, 0 FAIL, 1 skipped (`test-spec-integration.ps1`, live)**, `STATUS: PASS WITH SKIPS`, exit 0, tripwire clean in every suite (329 entries before and after), `git status --porcelain` empty afterwards. No second run was needed: no expected value changed. AC-323 (`tests\lib\compare-engine-case-names.ps1 -RunSuites`): `[PASS]: 170 (expected 170)`, `STATUS: PASS`, exit 0.

**What changed** (11 new cases; suite counts 105 to 112 `harness-e2e`, 70 to 73 `harness-review-status`, 25 to 26 `harness-concurrency`; the other suites keep their counts):
- **m-7, README** (`a4d5fc5`): the `-Name` rule now says the text before the first dot is not a Windows device name (`con` and `nul.txt` refused, `console` and `com1x` accepted), as the `-RunId` bullet does.
- **m-3, `liveness_unverified`** (`7d5702b`): `status` prints the flag `Get-HarnessRunStatus` already computes: text line `liveness_unverified: true` (only when true), `-Json` key `livenessUnverified` (always, a boolean). One test shadows `Get-HarnessProcessInfo` (pid exists, start time unreadable). README sentence added.
- **m-1, protocol on internal-error paths** (`08c5958`): after `RUN_ID:` every exit leaves a valid manifest (`failed`, `internal_error`, exit 2) and prints `MANIFEST:` last. New `Complete-HarnessCliInternalError` (writes a minimal fallback manifest, `New-HarnessCliFallbackManifest`, when the throw came before the manifest was set) is used by `specify`, `review`, `revise`, `scan`, `context`. The unsupported-stage handler now has the same `try` shape as `specify`. 8 cases inject the failures in process (shadowed `Write-HarnessManifest`, `New-HarnessCliManifest`, a wrapped `New-HarnessRunClaim` that turns `inputs` into a file so the `task.md` write fails); a ninth pins the known limitation below.
- **m-2, lock release** (`4162929`): an in-process `specify`, then a child-process `specify` on the same target and name while the test process lives: exit 0. The test keeps a second handle on the mutex (see Details 4: without it the mutant survives, because the garbage collector closes the leaked handle).
- **m-5, partial `-Overwrite`** (`c39055a`): `Move-HarnessCliSpecFamily -OnMoved` lists each file as `replaced` as soon as its move is complete (`specify`, `review`, `revise`). One test locks the second family file: the first stays listed with its SHA-256, exit 2 `internal_error`.
- **I-1, spec** (`88f0ada`): Status line says revision 2 is implemented by A1-A4 and B1-B9 and that approval is recorded by the `phase3-done` tag (no date). OQ-301, 305, 308, 310, 314, 319, 320, 321 and the three B9 decisions are marked **decided (implemented as recommended)**; OQ-315, 316, 317, 318, 322 stay **open**; **OQ-323** added and then recorded as decided by the owner (bounded retry, its own package after the tag; see Open owner decisions). The hint was not changed. `docs/roadmap/` was not touched.

**Mutations** (temporary edit, bytes restored, SHA-256 before = after; details in 5): M3a/M3b (status drops the text line / the JSON key): 1 FAIL each. M1a (no fallback manifest): 5 FAIL `e2e` + 2 FAIL `review-status`. M1b (unsupported handler no longer completes): 2 FAIL. M2 (`Exit-HarnessArtifactLock` a no-op): 1 FAIL (the new m-2 case), 25 pass. M5 (`-OnMoved` never called): 2 FAIL. All killed.

**Live evidence** (the owner's run on master `28f1463`; files checked by the orchestrator):
- `specify` `p3-live-001`: exit 0 after 2 revisions; 9 stages in order; 6 agent stages with one engine attempt each, models equal to their profiles (`spec` qwen3.5:9b; reviewer and reviser qwen3.6:35b); 6 telemetry records, `call_id` = stage `callId`; no warnings; `prompt_eval_count` about 5.2-5.9k tokens for 27-30k characters; artifact SHA-256 = disk, trust `untrusted-draft`; the task marker only in `runs\<id>\inputs\task.md`, never in `logs\`; reviews 50-253 s each, whole run about 13 min.
- `specify -Include README.md` `p3-live-002`: exit 0, 0 revisions; `scan` and `context` stages succeeded, context SHA-256 matches, `context.files` is `README.md`.
- `doctor -LoadCheck`: one `model_load_failed` on the first try, then OK (OQ-323).

**Known limitations** (not fixed; one line each, full text in 3):
- m-4 claim-to-first-manifest window (a run killed there stays `unreadable`); m-6 AC-321 `specify.ps1` clause proven with mock stages; m-8 `test-all` heartbeat lines depend on time; m-9 a telemetry read can wait about twice its deadline; m-10 a possible double BOM when two writers create the JSONL at once (spec accepts it).
- New: if the last manifest write fails too, `MANIFEST:` is still printed but the file is missing or stays at its last checkpoint (now also for unsupported stages); the fallback manifest has no git, registry or process start data; a copy left in `replaced\` by a cross-volume move whose delete fails is not listed.

**Open owner decisions** (recommendation first):
- OQ-318 reword the `http_5xx` and `transport_reset` hints: accept, as one small Phase 2 text change after the tag (pinned by tests).
- OQ-323 **decided by the owner, not implemented here** (its own package after the tag): on `model_load_failed` the engine retries the load a bounded number of times (proposal: 3 attempts in total, waits of about 5 s and 15 s, this category only); if all fail it stops, never loops, and fails with a hint that says the retries were exhausted and the machine should be rebooted; `doctor -LoadCheck` follows the same rule. It supersedes the A4 rule "never retried" (FR-317) once it lands; the spec records this, and every current test is unchanged. This replaces my earlier recommendation (reword the hint).
- OQ-322 roadmap: paste the text below in a separate commit, before the tag if possible.
- OQ-315 `-Name` limit 64: adopt as a follow-up (m-1 now keeps the protocol when a long name hits MAX_PATH, but the run still fails). OQ-316: keep warning-only (it did not fire in `p3-live-001`). OQ-317: no engine policy.

**Proposed roadmap text (OQ-322)** is in section 6, ready to paste (XR-06, XR-03, XR-04, Phase 3 AC-302; D-302, D-303).

**Not verified:** anything against a live Ollama in this session (the live evidence is the owner's); volumes without 8.3 names; another Windows user or an elevated mutex holder; the real I/O failures behind m-1 (injected in process only).

---
## 1. Scope and commits

Files changed (all in Affected Files): `README.md`, `scripts/lib/cli.ps1`, `scripts/test-harness-e2e.ps1`, `scripts/test-harness-review-status.ps1`, `scripts/test-harness-concurrency.ps1`, `specs/harness-phase-3-unified-cli.md`, and this report. Final `cli.ps1` SHA-256 `5D04A03A3EA214D95E84D73CE20E4D00D3B6C28C78838621060FD9CE563A4A8F`.

| Commit | Step |
|---|---|
| `a4d5fc5` | m-7 README |
| `7d5702b` | m-3 `status` and `liveness_unverified` |
| `08c5958` | m-1 protocol on internal-error paths |
| `4162929` | m-2 lock release test |
| `c39055a` | m-5 partial `-Overwrite` |
| `88f0ada` | I-1 spec Status, Open Questions, OQ-323 |

## 2. Design notes

- **m-3.** `Invoke-HarnessCommandStatus` adds `livenessUnverified = [bool]` to the `-Json` document (always present, additive) and prints `liveness_unverified: true` after the `status:` line only when it is true. The test shadows `Get-HarnessProcessInfo` inside a `& { }` block (dynamic scope), as `test-harness-manifest.ps1` does for FR-309.
- **m-1.** `Complete-HarnessCliInternalError -Run -Workflow -RunError`: if `$Run.Manifest` is null it sets it to `New-HarnessCliFallbackManifest` (the skeleton of `New-HarnessCliManifest` without git, registry or process-start reads, so it depends on nothing that could have failed), then calls `Complete-HarnessCliSpecifyRun` (validation, `Save`, atomic write). The four `catch` blocks (specify, review/revise, scan/context) call it inside their own `try`; if it throws, the error line shows that later error, as before. The unsupported handler builds its manifest inside a `try`; any throw (invalid manifest included) goes to the same helper with exit 2, then prints `ERROR: internal_error`, then `MANIFEST:`. The exit code is 4 only when the unsupported manifest was written.
- **m-5.** `Move-HarnessCliSpecFamily` has an optional `-OnMoved` script block, called with each `{ name, path, sha256 }` record right after its move. The two callers pass a closure that adds the `replaced` artifact to `$Run.Replaced`; the failing run's final `Save-HarnessCliRun` therefore lists what moved. The small change fitted, so m-5 is fixed, not a limitation.

## 3. Known limitations (what was not fixed)

- **m-4.** `New-HarnessCliManifest` runs `git rev-parse` (10 s) and `git status` (20 s) before the first `Save-HarnessCliRun`; until then the run folder holds only `.claim` (and `inputs\task.md`): `status` says `manifest_invalid`, `list` says `unreadable`, FR-310 does not see the run, and a run killed there stays `unreadable`. Fixing it means writing a first manifest before the git calls (a design change).
- **m-6.** AC-321's clause "`specify.ps1` in process ... same lines as at `phase2-calibrated`" is proven with mock stages (`test-harness-workflow.ps1`, the `specify-output-*.txt` fixtures); the real scripts run legacy `specify.ps1` only in AC-306, which checks files, not printed lines. A traceability gap, not a defect.
- **m-8.** `test-all` prints `... still running: <suite> (60 s)` lines near the 60 s mark; a strict AC-324 log comparison must drop them as times.
- **m-9.** `Read-HarnessModelTelemetry` waits up to `-LockWaitMs` for the mutex and then retries `IOException` for up to another `-LockWaitMs` (about twice the deadline; up to about 40 s per agent stage). FR-311(c) binds only the writer.
- **m-10.** Two writers creating a new JSONL at the same moment, with the lock unavailable, can both see length 0 and both write a BOM. The spec accepts record loss on that path.
- **From step 3: the last write fails too.** If `Write-HarnessManifest` fails again inside `Complete-HarnessCliInternalError`, the manifest stays at its last checkpoint (`running`, `exitCode` null; `status` later shows `abandoned`) or does not exist (a throw before the first write). `MANIFEST: <path>` is still printed last, after `ERROR: internal_error`. This is the previous behaviour of `specify`, `review`, `revise`, `scan` and `context`, and is now also the behaviour of the unsupported-stage handler (before: no `MANIFEST:` line). Pinned by the case "known limitation" in `test-harness-e2e.ps1`.
- **From step 3: fallback manifest content.** It has `harness.gitCommit`, `gitDirty`, `registrySchemaVersion`, `registrySha256`, `ollamaUrl` and `process.processStartUtc` as null, no `request` data and no stages.
- **From step 5: residual.** A cross-volume move is copy then delete: if the delete fails, the copy sits in `replaced\` and the original in the specs folder; it is not listed (only completed moves are). The family folder and the target are normally on one volume.
- **Test note.** The m-2 test cannot be proven by a child run alone: see 4.

## 4. m-2 and the garbage collector

The first version of the m-2 test (in-process run, then a child run) **survived** the mutation "`Exit-HarnessArtifactLock` returns at once". Cause: the mutated run leaves its `Mutex` object unreachable, and a garbage collection before the child starts finalizes the handle, which destroys the kernel mutex, so the child acquires a fresh one. The shipped test therefore opens a second handle (`keeper`) on the same name before the first run. The kernel mutex then outlives the finalized handle and stays owned by the test thread, so an unreleased lock refuses the child (exit 2 `artifact_in_use`), deterministically. The same reasoning explains why the final control's probe M-B' survived every existing suite.

## 5. Mutation table

Each row: temporary edit of `scripts/lib/cli.ps1` (bytes restored in a `finally`, SHA-256 compared; `git status` clean afterwards). Helper outside the repository.

| # | Rule | Edit | Suite | Result | SHA-256 before = after |
|---|---|---|---|---|---|
| M3a | m-3 text line | the `liveness_unverified: true` output line replaced by a comment | review-status | 1 FAIL (the m-3 case), 70 pass | `29941B8CCDDFE7740D6C545C8F5F22888D853B965245B9E1F403FC358F9D566B` yes |
| M3b | m-3 JSON key | the `livenessUnverified` member of the status document replaced by another key | review-status | 1 FAIL, 70 pass | same, yes |
| M1a | m-1 fallback manifest | `$Run.Manifest = New-HarnessCliFallbackManifest ...` replaced by a comment | e2e; review-status | 5 FAIL (unsupported x2, specify, scan, task write), 106 pass; 2 FAIL (review, revise), 71 pass | `433F077D11B74B9A0A115379A9B8E03A3401F2CADBE266A7F47ED7A77008CE7E` yes |
| M1b | m-1 unsupported handler | its `catch` no longer calls `Complete-HarnessCliInternalError` | e2e | 2 FAIL (the two unsupported cases), 109 pass | same, yes |
| M2 | m-2 lock release | `Exit-HarnessArtifactLock` body started with `return;` | concurrency | 1 FAIL (the m-2 case), 25 pass (the RN-11 AST case still passes) | same, yes |
| M5 | m-5 | `if ($null -ne $OnMoved) { & $OnMoved $record }` replaced by a comment | e2e | 2 FAIL (the existing AC-328 `-Overwrite` case and the m-5 case), 110 pass | `5D04A03A3EA214D95E84D73CE20E4D00D3B6C28C78838621060FD9CE563A4A8F` yes |

Unmutated runs before each commit: `harness-review-status` 71 then 73, `harness-e2e` 111 then 112, `harness-concurrency` 26.

## 6. Proposed roadmap text (OQ-322; not applied, `docs/roadmap/` is untouched)

Each block replaces the roadmap text with the same heading (`docs/roadmap/modernization-roadmap.md`: XR-03 line 217, XR-04 line 233, XR-06 line 266, Phase 3 AC-302 line 503).

**XR-06 (replace the whole section):**

```markdown
### XR-06 Execution model and liveness [M from Phase 3] (D-302)

- **Foreground runs, no daemon.** `harness` is a short-lived foreground process. It writes `runs/<id>/manifest.json` at every stage event (atomic replace), prints `RUN_ID: <id>` first and `MANIFEST: <absolute path>` last, and never asks for input, so it works unattended inside Claude Code's `run_in_background`; the caller passes `-RunId` to know the result path. A killed run is started again; there is no `-Resume` (D-301).
- **Liveness instead of heartbeats.**
  - A blocking PS 5.1 HTTP call cannot emit a heartbeat (a FACT about PowerShell's single pipeline thread).
  - `status` and `list` check that the recorded PID is alive **and** that its start time matches (2 s tolerance). A `running` run whose process is gone is shown as `abandoned`.
  - If the start time cannot be read (another user's process), the run stays `running` and `status` prints `liveness_unverified`.
- **Concurrency.** A run that starts while a live `running` run has the same Ollama URL (the 50 newest runs are checked) records the warning `concurrent_run_detected`. Two runs of the same target and name cannot overlap: the second exits 2 `artifact_in_use` (a named mutex per target and name, released when the run ends).
- **Deferred `[O]`, no phase assigned (D-302):** `-Background`, `harness cancel`, `runs/<id>/console.log`, a heartbeat (needs streaming) and queueing.
```

**XR-03 (replace the two bullets "Truncation warning" and "Context-file budgets"):**

```markdown
- **Truncation warning.** After a successful call the engine adds `prompt_truncation_detected` when `prompt_chars > 7 * prompt_eval_count` (the constant 7 lives in the engine; healthy prompts measured 3.9 to 5.4 characters per token), and keeps `possible_prompt_truncation` (`prompt_eval_count >= C - R`) as a weak signal. The scripts print both lines, telemetry and the manifest record them, and the stage outcome is unchanged. FACT (WP-2E): at `num_ctx` 16,384 Ollama cut a 19,142-token prompt to 8,194 tokens with HTTP 200 and reported the cut count.
- **Context-file budgets (deferred, D-302).** `context` and `specify -Include` use the fixed limits of `build-context.ps1` (default 24000 total and 20000 per file characters). The budget `C - R - S - (fixed prompt size)` is not built; it stays `[O]`.
```

**XR-04 (append after the "New rules" list, and mark what is deferred):**

```markdown
- **Built in Phase 3.** `-Include` is one comma-separated string; the guards of `build-context.ps1` decide acceptance (listed in the scan, no absolute or rooted path, no `..`, no duplicate, sensitive names, extension allowlist, size limits, no reparse point, no NUL byte), and a rejection is `context_invalid` before any model call. A top-level `.ai-harness\` is excluded from scans. A target that equals or contains the harness root is refused. The manifest records the context SHA-256 and each file's path, SHA-256 and size, and `contextSha256` on every stage that got the context.
- **Deferred (D-302):** the shared sensitive-file policy (the patterns stay duplicated in `scan-repository.ps1` and `build-context.ps1`).
```

**Phase 3 AC-302 (replace):**

```markdown
- **AC-302:** a foreground run records `running` in its manifest at every checkpoint and `succeeded` at the end; `status` shows `running` while the process lives and `abandoned` after the process is killed externally (the PID is gone, or its start time differs by more than 2 s); a start time that cannot be read shows `running` with `liveness_unverified`. `-Background` and `cancel` are deferred (D-302).
```

Other roadmap lines that still mention `-Background`, `cancel` or `console.log` (Phase 3 FR-301, FR-302, FR-305), and D-303 (`develop` and the other four stages exit 4, legacy `specify.ps1` writes no manifest; the roadmap AC-303 already says exit 4): the owner may want to align them in the same commit. This report does not propose text for them (outside the four items asked).

## 7. Test results

| Run | Result |
|---|---|
| `scripts\test-all.ps1` (one, idle clean tree, at commit `88f0ada`, before this report existed) | 31 discovered, 30 executed, 30 PASS, 0 PASS WITH SKIPS, 0 FAIL, 1 skipped; `STATUS: PASS WITH SKIPS`; exit 0; tripwire clean (329 before and after) in all 30 |
| Suite counts that changed | `test-harness-e2e` 112, `test-harness-review-status` 73, `test-harness-concurrency` 26 |
| Suite counts equal to the final control | the other 27 executed suites (for example `harness-cli` 175, `harness-manifest` 31, `harness-unattended` 63) |
| `tests\lib\compare-engine-case-names.ps1 -RunSuites` | fixture 152 names (143 cases, 9 guard proofs), 3 suites, `[PASS]: 170 (expected 170)`, `STATUS: PASS`, exit 0, 97 s |

After the report was committed (`57a614a`), `test-harness-unattended.ps1` was run once more, because it holds AC-325, the footprint check that allows `docs/audits/*phase3*`: 63 passed, 0 failed, `STATUS: PASS`. The report is the only change after the full run, and no code changed.

## 8. Live evidence (recorded from the owner's run on master `28f1463`)

As in the summary. Items taken from the owner's output and the orchestrator's check of the files; this session did not run Ollama. Open consequence: OQ-323 (the `model_load_failed` hint "Retrying at once does not help ... rebooting the machine does" was not true in this run: the next load of `qwen3.6:35b` succeeded in 34.9 s without a reboot, and a second `doctor` passed).
