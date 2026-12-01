# Phase 3 open-question close-out (OQ-315 to OQ-318)

Owner decision 2026-12-02: adopt the recommendations of the final control (section 6). Branch `claude/p3-oq-closeout-407acd`, base master `d0a036d`. No live model run.

## What changed

| OQ | Decision | Change |
|---|---|---|
| OQ-315 | `-Name` at most 64 characters | `Test-HarnessCliInvocation` in `scripts/lib/cli.ps1` refuses a longer name before the run claim: exit 2, `ERROR: invalid_arguments: '-Name' is longer than 64 characters.` (same category, exit code and protocol as the name rule). FR-319, AC-328 and the README `-Name` rule state the limit. |
| OQ-318 | Reword the two hints | `http_5xx` and `transport_reset` now end with "Check that Ollama is running, then look at the Ollama log." The GPU/CUDA and restart advice is gone (`model_load_failed` has its own category, OQ-323). |
| OQ-316 | Decision only | `prompt_truncation_detected` stays warning-only; revisit at the next calibration or the first live run where it fires. |
| OQ-317 | Decision only | No engine model-switch policy; `doctor` reports `ollama ps` (FR-318). The stale "FR-317 no-retry rule" now reads "bounded retry of `model_load_failed` (OQ-323, FR-317)". |

The spec marks all four decided; the summary line and the Status line say no Phase 3 question is open. The Phase 2 spec quote of the hint (FR-211) is updated with a one-line note.

## Tests and goldens that pinned the old hint text (updated on purpose)
- `scripts/test-agent-errors.ps1`: two FR-211 cases (the "mention restarting" case is inverted; the "still mentions GPU or CUDA" assert now checks "Check that Ollama is running").
- `scripts/test-engine-signals.ps1`: AC-332 "not reworded (RN-16)" case now pins the new text; RN-16 retired in the case title.
- `scripts/test-engine-callsites-{run-agent,review-spec,revise-spec}.ps1`: the printed-hint phrase "GPU or CUDA" became "Check that Ollama is running". Case names unchanged, so the AC-323 parity holds.
- No golden file pinned the text. New cases: `test-harness-cli.ps1` (64 accepted, 65 refused with the limit in the message; a 65-character error case through the real script, exit 2, `runs\` empty).

## Files
`scripts/lib/cli.ps1`, `scripts/lib/agent-exec.ps1`, the five suites above plus `test-harness-cli.ps1`, `scripts/test-harness-unattended.ps1` (AC-325 allowlist: `test-agent-errors` added to the M row, because it is a Phase 2 suite now in Affected Files), `README.md`, both specs, this report.

## Verification
- Suites: `test-agent-errors` 43, `test-engine-signals` 41, `test-harness-cli` 178 (was 176 before this package), all PASS. AC-323 name check: 170 of 170.
- One final `test-all` (no edits during it): 30 suites run, 30 PASS, 0 FAIL; `test-spec-integration.ps1` skipped (needs Ollama).
- Mutation (key rule): the limit 64 became 65 (equal to `-gt 65`). Killed by 2 cases (the 64/65 case and the 65-character error case). Reverted; the tree matches the commit.

## Not done
No live check, no push or merge. `docs/phase3-context.md` is unchanged (it quotes neither the name rule nor the hints). Not checked: how the manifest `error.hint` looks for these two categories in a real failed run.

## Concept in plain words
- **Why a length limit on an input.** Like a feature range in a data pipeline: the name becomes part of file paths, and Windows paths break at about 260 characters. A name that is too long would fail late, after the run was claimed. Checking at the door fails early and clearly.
- **Why a hint must match the real cause.** The hint is the only advice a user sees when a call fails. An old hint blamed the GPU and told people to restart a server that was not the problem. Wrong advice costs time, like an error message pointing at the wrong column. The fix is a new category and an honest, generic next step.
