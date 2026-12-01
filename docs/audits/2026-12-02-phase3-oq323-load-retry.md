# Phase 3 follow-up: OQ-323, bounded retry of `model_load_failed`

**Date:** 2026-12-01 (report dated 2026-12-02 like the close-out). **Branch:** `claude/oq323-load-retry-49722f`, from master `1f67897`. **Roles:** Developer and QA (one session); the reviewer is the orchestrator. Nothing pushed, merged or tagged.

## Executive summary

**What changed.** The owner decision OQ-323 is implemented. When a model load fails (`model_load_failed`), the engine now tries the same request up to **3 times in total**, waiting **5 s** and then **15 s**, and then stops with `model_load_failed` and the new hint: "The model could not be loaded by the Ollama server after 3 attempts. Rebooting the machine usually clears this fault." It never loops.

- Where: the warm-up and the generation of `Invoke-AgentModel` (so `run-agent`, `review-spec`, `revise-spec` and every `harness specify/review/revise` stage), and `Test-OllamaModelLoad` (so `doctor -LoadCheck` and the `specify -LoadCheck` stage). `cli.ps1` needed no change.
- Unchanged: `http_5xx` and `transport_reset` keep `ollama.maxAttempts` / `retryBackoffSec`; every other category is not retried; exit codes, telemetry columns, manifest mapping and the manifest `retryable` flag are as before. `attempts` / `engineAttempts` show the real count (3). `OnRetry` prints "Retrying (attempt 2 of 3) after model_load_failed, waiting 5 s." and "... 3 of 3 ... 15 s.".
- **Design choice (settled): constants in the engine**, as recommended: a pure function `Get-AgentLoadRetrySchedule` returns `{ maxAttempts = 3; delaysSec = @(5, 15) }`. No registry key, no schema change, one place to edit.

**Commits** (on the branch, after `1f67897`): `c2e4fd6` feat(engine), `8e8e3d0` test(engine,cli), `0188ca4` docs(specs), `8734904` NFR-203 static-check fix, Affected Files row and this report, then one commit for the AC-325 roadmap row (spec and test allowlist) and the final results.

**Files.** `scripts/lib/agent-exec.ps1` (engine); `tests/lib/engine-fake-host.ps1` (opt-in fake `Start-Sleep`, `-FakeSleep`); `scripts/test-engine-signals.ps1`, `test-harness-cli.ps1`, `test-harness-e2e.ps1`, `test-agent-prompts.ps1`, `test-agent-exec.ps1`, `test-harness-unattended.ps1` (tests); `specs/harness-phase-3-unified-cli.md`, `specs/harness-phase-2-shared-engine.md` (one note), `docs/phase3-context.md` (one line); this report.

**Tests (offline, fake host, no real sleep).**

| Run | Result |
|---|---|
| `test-engine-signals.ps1` | 41 PASS, 0 FAIL (3 new cases; 14 changed: 5 in-process, 9 child-process) |
| `test-harness-cli.ps1` | 176 PASS, 0 FAIL (1 new case, 3 changed) |
| `test-harness-e2e.ps1` | 112 PASS in `test-all` (3 changed) |
| `test-agent-exec.ps1` | 113 PASS (NFR-203 sleep count 1 to 2, see section 2) |
| `test-agent-prompts.ps1` | 27 PASS (pinned function list +1) |
| First `test-all.ps1` | 27 PASS, 3 FAIL of 30 run, 1 skipped: (a) `test-agent-exec` NFR-203 counted 2 `Start-Sleep` (fixed, deliberate); (b) `test-engine-callsites-review-spec` 58/58 PASS but tripwire, because I wrote this report during the run (my error, no code issue); (c) `test-harness-unattended` AC-325, pre-existing on master, see below |
| AC-323 name check `compare-engine-case-names.ps1 -RunSuites` | PASS, 170 of 170 (call-site suites untouched) |
| Final `test-all.ps1` (re-run at `8734904`, tree idle) | 31 discovered, 30 run: 29 PASS, 1 FAIL (`test-harness-unattended.ps1`, only AC-325 on `docs/roadmap/modernization-roadmap.md`), 1 skipped (`test-spec-integration.ps1`, live); tripwire clean |
| AC-325 fix verified alone (no third full run, orchestrator's instruction) | `test-harness-unattended.ps1`: 63 PASS, 0 FAIL (both AC-325 cases PASS); AC-323 name check: not re-run: the checker reads no spec and the three call-site suites are unchanged since its PASS (170 of 170) at `0188ca4` |

**Mutations** (temporary edit of `agent-exec.ps1`, suite `test-engine-signals.ps1`, sha256 of the file checked after each revert: `a46a97ab0c5ffe0d...`).

| # | Mutation | Result |
|---|---|---|
| M1 | cap raised to 4 (`maxAttempts = 4`) | killed, 16 cases fail |
| M2 | cap removed (`maxAttempts = 1000`) | killed, 16 cases fail |
| M3 | schedule also given to `http_5xx` in the engine loop | killed, 2 cases fail |
| M4 | waits zeroed (`@(0, 0)`) | killed, 17 cases fail |
| M5 | waits swapped (`@(15, 5)`) | killed, 17 cases fail |
| M6 | load-check loop makes one extra attempt (`-lt` to `-le`) | killed, 1 case fails |

**Known limitations / assumptions** (details in section 3).

- A-1 `retryable` stays `false` for `model_load_failed` (it names the FR-212 set; when the failure reaches a caller the retries are exhausted). RECOMMENDATION: keep.
- A-2 The attempt number counts every attempt of one request. A mixed sequence (a plain 5xx, then load failures) stops at 3 in total; with `maxAttempts` above 3 a load failure at attempt 4 or later is not repeated, and the hint's "after 3 attempts" is then approximate. RECOMMENDATION: accept (rare, bounded).
- A-3 In the load check only `model_load_failed` is repeated; a plain 5xx stays one attempt (as AC-333 had it).
- Worst case is longer: for the 35b model, 3 loads of about 35 s plus 20 s of waits, about 2 minutes per call before the reboot hint. `doctor` prints nothing while it waits (no `OnRetry` there; JSON output must stay one line).
- **AC-325 (pre-existing on master, resolved here):** the full runs failed AC-325 because `git diff phase2-calibrated` lists `docs/roadmap/modernization-roadmap.md`, changed by the owner-approved OQ-322 commit `893e0dc` (`git diff --name-status phase2-calibrated 1f67897` shows it). On the orchestrator's instruction, Affected Files now lists the roadmap (changed by OQ-322 after the tag) and the "Not modified" line no longer names it. AC-325 does not read the spec: `test-harness-unattended.ps1` keeps a hard-coded copy of Affected Files (`$allowedPatterns`), so **that test file changed too** (one row, status `M`), in the same commit, to keep the two in sync. Verified by running that suite alone (table above), not by a third full run.
- Not verified: anything against a real Ollama (the owner's live check below).

## 1. What the engine does now

`Invoke-AgentModel`, inner `$sendWithRetry`: on a failed attempt it classifies the failure; if the category is `model_load_failed` the limit is `Get-AgentLoadRetrySchedule().maxAttempts` (3) and the wait before attempt k+1 is `delaysSec[k-1]` (5, 15); otherwise the FR-212 rule is unchanged (`retryable` set, `ollama.maxAttempts`, `Get-AgentRetryDelaySec`). `OnRetry` gets the limit of the category (3 here) as its second argument, so the existing "Retrying (attempt n of m)" lines of the three scripts read "of 3". The warm-up uses the same `$sendWithRetry`, so it gets the same schedule; a warm-up that recovers reports `warmup.attempts` 2 or 3 and goes on to the generation.

`Test-OllamaModelLoad` gained a loop and an optional `-Sleep` (same contained-hook rule as the engine): it repeats only `model_load_failed`, up to 3 attempts with the same waits. Its result members are unchanged (`loaded, category, hint, durationMs`; `durationMs` includes the waits).

The hint table holds the new text as a literal, like the other hints.

## 2. Tests changed deliberately (old assertions that pinned "never retried" or the old hint)

| Suite | Case (new name) | Old assertion | New assertion |
|---|---|---|---|
| test-engine-signals | AC-332 (OQ-323) the three load failures, every attempt failing | 1 attempt, no sleep, no OnRetry, hint "Restarting the Ollama server" | 3 attempts, sleeps 5,15, OnRetry `2/3, 3/3`, a 4th step answering OK is never reached, exact new hint, record attempts 3 |
| test-engine-signals | AC-332 the discriminator | marker past 500 chars: 1 request | 3 requests, sleeps 5,15; plus `transport_reset` 2 requests, sleep 5 |
| test-engine-signals | AC-332 the classifier by itself | old hint literal | new hint literal; schedule is 3 and 5,15 |
| test-engine-signals | AC-332 (OQ-323) warm-up | 1 warm-up request | 3 warm-up requests, sleeps 5,15; plus fail-then-OK goes on to the generation |
| test-engine-signals | AC-333 (OQ-323) a 500 CUDA error body every time | 1 request, old hint | 3 requests (4th never reached), sleeps 5,15, new hint; plain 500 and 400 stay 1 request, no sleep |
| test-engine-signals | AC-332 (OQ-323) `<script>` HTTP load failure, 9 child-process cases | 1 request, no "Retrying" line | 3 requests, waits 5,15, the two exact "Retrying" lines, no "attempt 4", hint "after 3 attempts", telemetry attempts 3, same exit code |
| test-harness-cli | AC-333 (OQ-323) doctor -LoadCheck exhausted | 2 requests (1 per pair), old message | 6 requests (3 per pair, in model order), waits 5,15,5,15, new message, exit 1 |
| test-harness-cli | AC-333 doctor -LoadCheck plain 500 | 2 requests | 2 requests and no wait |
| test-harness-cli | AC-333 doctor text mode | (would really sleep) | `-FakeSleep` added; assertions unchanged |
| test-harness-e2e | AC-311 (OQ-323) specify -LoadCheck failing | 1 load request, hint "Restarting" | 3 requests, waits 5,15, hint "after 3 attempts", exit 2 |
| test-harness-e2e | AC-321 (OQ-323) runner CUDA error | 1 generate request | 3 requests, waits 5,15, `engineAttempts` 3, exit 2 |
| test-harness-e2e | AC-310/AC-311 mapping of `model_load_failed` | hint "Restarting", "rebooting" | hint "after 3 attempts", "Rebooting" |
| test-agent-prompts | NFR-203 function list | 14 functions | 15 (adds `Get-AgentLoadRetrySchedule`) |
| test-harness-unattended | AC-325 `$allowedPatterns` (copy of Affected Files) | no roadmap row | `^docs/roadmap/modernization-roadmap\.md$`, status `M` (OQ-322, after the tag) |
| test-agent-exec | NFR-203 static: one Invoke-RestMethod ... no sleep outside the default of -Sleep | 1 `Start-Sleep`, inside `Invoke-AgentModel` | 2, one inside `Invoke-AgentModel` and one inside `Test-OllamaModelLoad` (each the default of its `-Sleep`) |

New cases: engine fail, fail, succeed; schedule independent of `ollama.maxAttempts` (1) plus the mixed sequence; load check fail, fail, succeed (library); doctor fail, fail, succeed (exit 0, 4 requests).

How the tests avoid real sleeps: in-process cases pass `-Sleep` (a recorder); child-process cases use the new opt-in `-FakeSleep` of the fake host, which defines a global `Start-Sleep` recorder in the child (the engine is the only caller of `Start-Sleep`; the telemetry and manifest locks use `Thread.Sleep`), with a guard that exits 97 if the fake is not active. Without `-FakeSleep` nothing changes for the other suites.

## 3. Assumptions and doubts (for the reviewer)

- **A-1 `retryable`.** Phase 2 FR-211/FR-212 define `retryable` as "repeated under `ollama.maxAttempts`", and `New-HarnessCliError` derives the manifest flag from the category the same way. Keeping `false` means no change to FR-211, the manifest or Phase 2 tests, and it tells a caller the truth: the engine already retried, retrying again will not help, reboot. The alternative (`true`) would change FR-211, `test-agent-errors.ps1`, the manifest flag and two e2e assertions. RECOMMENDATION: keep `false`.
- **A-2 Mixed sequences.** One attempt counter per request (the simplest bounded rule). Proved by the mixed case: 5xx (wait 5, the FR-212 backoff), load failure (wait 15), load failure, stop at 3.
- **A-3 Load check and plain 5xx.** OQ-323 asks the load check to follow the rule for `model_load_failed`; it says nothing about other categories there, so they keep AC-333's one attempt.
- **AC text.** FR-317 is rewritten; AC-332 and AC-333 got a short "Changed by OQ-323" note each, because their attempt counts are direct consequences of FR-317. No other requirement was touched. The Goal line of the spec ("a load failure that is not retried") is Phase 3 history and was left as is; the Status line points to this report.

## 4. Concept in plain words

A model that fails to load is often a passing problem: GPU memory is still being freed by the previous model, or the server is busy for a moment. The live run of 2026-12-01 showed exactly this: the load failed, and the same load seconds later worked. So trying again is worth it. But trying again at once usually hits the same busy moment, so the engine waits a little (5 s), then longer (15 s): the growing wait gives the machine time to settle, like backoff in any network client. It must also stop: if the GPU driver is really broken, more tries only waste minutes and hide the fault. After 3 attempts the engine gives up and says plainly what helps (a reboot). A bounded retry turns a flaky step into a reliable one, while a fault that needs a human still reaches the human quickly.

## 5. Live check for the owner

From the harness root, with Ollama running (it loads `qwen3.5:9b` and `qwen3.6:35b` once per pair; a retry prints nothing while it waits, so a slow run is not a hang):

```powershell
powershell -NoProfile -ExecutionPolicy Bypass -File .\scripts\harness.ps1 doctor -LoadCheck
```

Expected: every `load check (...): loaded in N ms` line and `Result: OK (exit 0)`. If a load fails three times: `FAILED model_load_failed`, `Result: FAIL (exit 1)` and the new hint in the finding. Add `-Json` to see `durationMs` per pair (it includes any waits).
