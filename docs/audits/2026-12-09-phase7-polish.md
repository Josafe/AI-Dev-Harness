# Phase 7 polish (2026-12-09)

Cleans up the minor findings of the independent final QA (`docs/audits/2026-12-09-phase7-final-qa.md`, branch `claude/phase7-final-qa-8c67cf`) and two observations of the live check. Branch `claude/phase7-polish-c62e08`, base `cea7e69`. Nothing is merged, pushed or tagged.

## What changed

| Item | Commit | Result |
|---|---|---|
| m-3 console wording | `d24212e` | A remote step prints `Sending task to <provider> (<type>, <location>)...` and frames an error with `=== PROVIDER ERROR ===` / `=== END PROVIDER ERROR ===`. |
| m-2 spec status | `e47a4a6` | A dated "Status Notes" section is appended to the Phase 7 spec. |
| m-2 README, MSIX note | `233660d` | See below. |
| m-1 AC-707 breadth | `aab1891` | See below. |
| m-5 literal hashes | `7127010` | See below. |

### m-3, the console wording

- A new function `Get-AgentStepConsoleLines` (`scripts/lib/providers.ps1`) returns the three console lines of a legacy script from the step: the sending line and the two lines that frame an error.
- For the implicit `ollama` provider (and a step without a provider) it returns the old strings, so the Ollama output is byte-identical (FR-718). The assertions of `test-run-agent.ps1`, `test-engine-callsites-run-agent.ps1` and `test-propose-change.ps1` that name `Sending task to Ollama...` and `=== END OLLAMA ERROR ===` are unchanged and pass.
- `propose-change.ps1` and `run-agent.ps1` call it once before the call and print its lines. No other output changes.
- I also changed the opening frame line (`=== OLLAMA ERROR ===`) for a remote step, not only the closing one the task named, so the frame is not half Ollama. The golden manifests do not hold console text.
- Two tests in `test-escalation.ps1`: a successful remote `develop` step prints exactly `Sending task to claude-api (anthropic, remote)...` and no line says `Sending task to Ollama` or `OLLAMA ERROR`; a failed remote step prints both `PROVIDER ERROR` frame lines and no Ollama line.
- Covered only through `propose-change.ps1` (`develop`). `run-agent.ps1` uses the same function and the same three-line edit, but no suite runs a remote step through it (the existing direct-call case refuses the remote profile before the sending line).

### m-2, the README

- `-NoEscalation` is in the optional column of `specify`, `revise` and `develop`, as `cli.ps1` allows it, and in the switch sentence. The same sentence did not list `-NotVerified` either, a switch in `cli.ps1`; I added it.
- The ten Phase 7 categories are in "Exit codes, categories and output lines" (`provider_unreachable` is the `ollama_unreachable` of a non-Ollama provider, from `ConvertTo-HarnessCliCategory`).
- "Usage report" has a paragraph on "remote via harness" (FR-712), written from the spec and from the report's own output lines.
- The spec has no append-only rule that I found (the only "append-only" is the spend ledger). Earlier owner decisions were appended to it, and I kept to that: the `Status:` line is not touched; a "Status Notes" section is added at the end. `harness.ps1 validate` on the spec: PASS.

### The `claude-cli` MSIX note

A paragraph at the end of "The `claude-cli` provider and its isolation": under the Claude desktop app (an MSIX package) writes under `%LOCALAPPDATA%` go to `%LOCALAPPDATA%\Packages\Claude_<id>\LocalCache\Local\...`, so the call folders and `isolation.callFolder` are not where the owner's shell sees them; reads fall through, so the opt-in in Roaming is read as usual. It says "observed on 2026-12-09", from the task text; I did not observe it myself.

### m-1, AC-707 breadth

In the real-children case of `test-escalation.ps1` (the one with the generated key `fake-<guid>`), after the existing checks: the key, in plain text and in Base64 (of its UTF-8 bytes), is searched in `status -Json`, the `status` text, `doctor -Json`, the `doctor` text, the manifest and every file under the run folder. Both `-Json` outputs are also asserted non-empty, so an empty string cannot pass.

- `doctor` exits 1 in that case (the fake lists another model, a missing model), so the test accepts 0 or 1; 2 would be a broken registry.
- The first full `test-all` run failed `AC-712 doctor ...` (exit 1): `doctor` caches `/api/tags` per process (`$script:AgentExecState.Tags`), and the new `doctor` call of this case, made with other tags, left its answer for the later case. The new call now ends with `Reset-AgentExecState` (commit `fix(phase7-polish)`, after the m-1 commit). The suite passes whole (89 cases).
- Only the Base64 form aligned at the start of the key is searched, as in `test-providers.ps1`. A Base64 of text that holds the key at another offset is not covered.
- The sweep of the temp target, `ApplicationData`, `LocalApplicationData` and the console as one pass (the other half of the QA's m-1) is not added: out of the task's list.

### m-5, literal AC-708 values

The same case now asserts `systemSha256` `f17c202d...c325bc`, `promptSha256` `40de4581...18bca` and `bytes` 1668 as literals, next to the old comparison with the body the fake received. I printed them from two runs with different temp roots and run ids: identical both times. They depend on the fixture inputs, the minimal spec, the task and the developer prompt template, so they change when one of these does (as the `parts[]` hashes already do).

## Tests

All commands from the harness root of the worktree, offline.

- `test-escalation.ps1 -Only m-3`: 2 new cases PASS (12 with the guards).
- `test-escalation.ps1 -Only "AC-706/AC-708 real children"`: PASS (11 with the guards) with the m-1 and m-5 additions.
- `test-escalation.ps1 -Only AC-711`: PASS (the README part of the standalone flow).
- `test-engine-callsites-run-agent.ps1` 60, `test-propose-change.ps1` 49, `test-run-agent.ps1` 5, `test-providers.ps1` 145, `test-claude-integration.ps1` 34, `test-harness-cli.ps1` 197, `test-usage-report.ps1` 60: all PASS, 0 failed.
- `harness.ps1 validate -SpecFile specs/harness-phase-7-providers-and-escalation.md`: PASS.
- Full run: see the last section.

## Not done and not verified

- **No mutation proof.** I wanted to check that the m-3 tests fail with the old strings (a one-line mutation of the helper), but the way I tried to restore the file was refused by the permission classifier, so I did not mutate. The assertions name the exact new lines, so the old output cannot satisfy them, but this is reasoning, not a run.
- No live call of any kind; the HTTP types are still offline only (M-1 of the QA, out of scope).
- m-4 (the hook `if` filter in `.claude/settings.json`) is left to the owner, as asked.
- I did not touch `.ai/config.json`, the opt-in file, any key, `claude`, Ollama or the network.

## Full run

`scripts/test-all.ps1` at commit `14a2c0b`, the last run, in the background with nothing written meanwhile: 39 suites found, 38 executed, 37 PASS, 1 PASS WITH SKIPS (`test-harness-develop.ps1`, the symbolic-link case, no privilege), 0 FAIL, 1 skipped (`test-spec-integration.ps1`, live Ollama only). `STATUS: PASS WITH SKIPS`, exit 0. The run before the doctor cache fix had 1 FAIL (see m-1).
