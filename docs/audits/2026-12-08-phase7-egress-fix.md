# Phase 7 egress parts fix (2026-12-08)

Fixes the one audit defect that the live check of package F (AC-714) found: on the CLI path, the FR-714 egress record's `parts[]` held no real sizes or hashes.

## Defect

In the live run `p7f-develop-1`, every `egress[].parts[]` entry had `chars` 0 and `sha256` `e3b0c442...`, which is the hash of the empty string. `template` also appeared several times. `bytes`, `promptSha256` and `contextFiles` were correct.

## Cause

The agent scripts (`propose-change.ps1`, `run-agent.ps1`, `review-spec.ps1`, `revise-spec.ps1`) pass `$built.parts` to `Complete-AgentStep`, which passes it on to `New-ProviderEgressEntry` (`scripts/lib/providers.ps1`). `$built.parts` is the builders' **breakdown** `{name, kind, chars}`. It holds no text. `New-ProviderEgressEntry` read `.Text` (always empty) and made one entry per piece. As a result:

- every part got 0 chars and the empty-string hash;
- every template filler piece became its own `template` entry.

The offline tests did not catch it:

- `test-providers.ps1` passes parts with text, or asserts only `isolation`.
- `test-escalation.ps1` checked only the hash *pattern*, which the empty-string hash also matches.

## Fix

The change is in `New-ProviderEgressEntry` only. No caller, builder or schema changes.

- **Where the text comes from.** The breakdown covers `System + Prompt` in order, because that is how `New-AgentPrompt` builds it. So each breakdown part's text is its slice of that string. A part that carries `Text` gives its text directly, as before.
- **Parts are merged by name.** Parts with the same name are merged, in the order they were first sent: `chars` is the length of the name's text and `sha256` is the hash of that text. `template` now appears once.
- **Only names that hold text are listed.** This matches what `Get-ProviderPromptPartNames` names for the opt-in. That function is not changed, so the opt-in check is unchanged.
- **Mismatch case.** If a breakdown does not cover `System + Prompt` exactly, no part is listed, rather than a wrong hash. Real callers cannot produce this case.
- **No content.** The record holds names, sizes and hashes only.

## Tests

`scripts/test-escalation.ps1`, the D-727 `claude-cli` case through the CLI, was extended:

- **Fixture prompt.** For this case only, the temp harness's `AGENTS.md`, `.ai\rules\agent-contract.md` and `.ai\agents\developer.md` hold literal texts, and are restored afterwards. A fresh approved target holds the spec fixture with LF line ends, so the expected values do not depend on the checkout's line endings.
- **Literal assertions.** `parts[]` is asserted against literal `name|chars|sha256` values: `template` 511, `project-instructions` 31, `agent-contract` 25, `agent-role` 25, `approved-specification` 619, `task` 26. The part keys are asserted to be `name,chars,sha256`.
- **No content.** The case asserts that the manifest does not contain the fixture texts or the task.
- **How the literals were computed.** In a scratch script, from the hand-written template strings, separately from the fixed code. The sizes add up to the length of system plus prompt (1237 = 1237).
- **Existing assertions.** None were edited. Only the case's setup changed: it uses a fresh target instead of `Get-ApprovedTarget`.

| Run | Exit | Result |
|---|---|---|
| `test-escalation.ps1 -Only D-727` | 0 | 11 PASS, 0 FAIL |
| `test-escalation.ps1` | 0 | 87 PASS, 0 FAIL |
| `test-providers.ps1` | 0 | 145 PASS, 0 FAIL |
| `test-all.ps1` (final run) | 0 | 38 suites run: 37 PASS, 1 PASS WITH SKIPS (`test-harness-develop.ps1`: symbolic-link record, no privilege), 0 FAIL; 1 not run (`test-spec-integration.ps1`, needs a live Ollama) |

## Mutation proof

- **Mutation.** The slice line `$partText = $sent.Substring($offset, [int]$length)` was replaced with `$partText = [string]$part.Text`. This puts back passing the breakdown without text.
- **Result.** `test-escalation.ps1 -Only D-727` exited 1, with the D-727 case FAIL on `egress parts (name|chars|sha256)`.
- **Revert.** The file was restored from a copy and its hash was checked: `37299abe...0d56c9d` before and after, mutant `73ce60af...3c0f5f`.

## Not covered

- The live run's manifest was not re-created; the live check is not repeated here.
- The "Sending task to Ollama" wording is out of scope.
