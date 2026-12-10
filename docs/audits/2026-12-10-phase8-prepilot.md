# Phase 8 pre-pilot fixes

Date: 2026-12-11 (the owner decision is of 2026-12-10). Package of the four "should fix before the pilot" findings of `docs/audits/2026-12-10-phase8-final-qa.md` (findings 1, 7, 3 and 6; open points 1 and 3 of its table). Branch `claude/phase8-prepilot-97ac66`, from master `1836159` (tag `phase8-done`). Author: a Claude Code session.

The owner's approval is quoted from the brief of this package: on 2026-12-10 the owner wrote "corregeix les vulnerabilitats i afegeix les claus privades a l'escaneig de secrets". It approves all four items; item 2 is an owner decision in the same way as O-C1 (the secret-format list is pinned, XR-04).

Labels: `[CHECKED: <command> -> exit <n>]` is a command run in this session. No workflow command that calls a model was run. `.ai/config.json`, `CLAUDE.md`, `AGENTS.md` and `.claude/` were not touched; the opt-in file was not read, written or named. No git command other than `add`, `commit`, `status`, `diff`, `log`, `grep` and `ls-files`.

## Summary

| # | Item | Result | Commit |
|---|---|---|---|
| 1 | FR-810 flags on `changes[]` items | Done | `0b87e0c` |
| 2 | EC, DSA and PGP private-key headers (owner decision 2026-12-10) | Done | `6f18a45` |
| 3 | README pointer to `docs/pilot/` | Done | `d1b609a` |
| 4 | The owner's user folder in two audit reports | Done | `bb30281` |

## Item 1: flags on change items

- `Test-HarnessProposal` (`scripts/lib/proposal.ps1`) now runs `Get-HarnessProposalFlagCode` over the paths of `files[]` and of `changes[]`. A path named by a file and by a change item is flagged once (key: the upper-cased path); the existing "replace of `package.json`" case, which names the path in both lists, keeps its single warning. The status of a proposal does not depend on the flag.
- `proposal check` (`scripts/lib/cli.ps1`) repeats the flag for every item kind, once per path, so the approval request names the change item too. The manifest warnings come from the proposal's warnings, so they follow without a change.
- Cases: `test-proposal.ps1` (a change item on `package.json` warns once with its path; nested `yarn.lock` and `Dockerfile` change items warn; an ordinary file does not; the status equals the status of the control; one path in a file and a change item gives one flag) and `test-harness-develop.ps1` AC-807 (through `develop`: `proposal.json`, the manifest, the stage warning, the console line and the `proposal check` line `WARNING: dependency_file_changed package.json`, exactly once; the control with a change on an ordinary file has none).
- Mutation proof: in `proposal.ps1` the loop `foreach ($entry in @($Proposal.files) + @($Proposal.changes))` was reduced to `@($Proposal.files)`. `test-proposal.ps1` then exits 1, Passed 117, Failed 1: the new case. The file was restored from a copy taken before the mutation; its SHA-256 afterwards equals the copy's: `20f64743...04cb5a`. (Note: before the mutation a stray no-op `sed` call of this session rewrote the file once, so the "before" hash of that call differs from the copy's; the copy is the committed content and `git diff` shows only the intended change.)

## Item 2: private-key headers (owner decision 2026-12-10)

- The format `pem-private-key` (same id, so the pin and the fixture-id check hold) now matches the traditional EC and DSA headers next to the RSA, OPENSSH, ENCRYPTED and plain ones, and the PGP private key block header. The pattern is written as one group, so that the file does not contain a full header text and the static "no committed file holds a full match" case holds.
- `tests/lib/secret-fixtures.ps1`: `New-FakeSecretFixture` takes `-Variant` (RSA, EC, DSA, PGP; every header built from split literals at run time) and `Get-FakePemVariants` lists the three new ones; the look-alike text gets a PGP public key block header next to the existing PUBLIC KEY one. No literal secret-shaped string is committed.
- Cases in `test-file-policy.ps1`: each new header is caught alone at its line; a PUBLIC KEY header, an EC public key header, a PGP public key block header and a PGP message header are not; through `context -Include` each new header gives exit 2 `context_invalid`, `secret_detected`, the path, the line and the id `pem-private-key`, with no canary in the console, the manifest, `runs\<id>\` or `logs\`.
- The final QA report quoted two full header texts (finding 7). The static case found them, so they are written there as `BEGIN ... PRIVATE KEY` with a note that the five dashes are left out. This is the only change to that report.
- Mutation proof (extra): the old pattern put back makes `test-file-policy.ps1` exit 1, Passed 23, Failed 2 (both new cases); restored, SHA-256 `71a15a4e...e0fa9` before and after.
- Not added, as before: npm, Google and SendGrid keys (RK-802, Revision 2).

## Item 3: README

`README.md` "Real projects" has a new bullet "The pilot protocol" that names `docs/pilot/protocol.md` and `docs/pilot/report-template.md`. The secret-scan bullet now says "a PEM or PGP private-key header". Not done: the same pointer in the skill or `CLAUDE.md` (they are protected by the brief; the owner decides).

## Item 4: the owner's user folder

One line in `docs/audits/2026-12-08-phase7-f.md` and five lines in `docs/audits/2026-12-10-phase8-f.md` now start the path with `%USERPROFILE%`; `git diff` shows 6 lines changed and nothing else. `git grep -i` for the folder name over the tracked files afterwards finds only the owner's name, not a folder path: `LICENSE` lines 1 and 21 (copyright holder and profile address) and `docs/audits/2026-11-20-phase1-final-qa.md` line 13 (a pull-request merge subject that holds the owner's account name). Neither is a user folder; both are left unchanged. Report them to the owner if the name itself must go.

## Tests

All from the worktree root, one at a time, Windows PowerShell 5.1, offline.

| Command | Exit | Result |
|---|---|---|
| `scripts/test-proposal.ps1` (after item 1) | 0 | Passed 118, Failed 0 (117 before the new case) |
| `scripts/test-harness-develop.ps1 -Only AC-807` | 0 | Passed 13, Failed 0 |
| `scripts/test-file-policy.ps1` (after item 2) | 0 | Passed 25, Failed 0 (23 before) |
| `scripts/test-harness-develop.ps1 -Only AC-805` | 0 | Passed 12, Failed 0 |
| `scripts/test-claude-integration.ps1` (after item 3) | 0 | Passed 39, Failed 0 |
| `scripts/test-pilot-docs.ps1` (after item 3) | 0 | Passed 15, Failed 0; skipped: NFR-803 forbidden words |
| `scripts/test-all.ps1` (once, at the end, in the background, nothing written in the worktree) | 0 | 41 suites discovered, 40 executed: 38 PASS, 2 PASS WITH SKIPS (`test-harness-develop.ps1`: symbolic-link record; `test-pilot-docs.ps1`: forbidden words), 0 FAIL; `test-spec-integration.ps1` not executed (live); `STATUS: PASS WITH SKIPS`, `FAILED_SUITES: none`; tripwire clean (483 entries before and after) |

## Open points

1. The pilot protocol is still not linked from `CLAUDE.md` or the skill (the brief asked for the README only).
2. `LICENSE` and the phase 1 QA report hold the owner's account name (item 4).
3. Open points 2, 4, 5, 8 and 10 of the final QA stay for the spec Revision 2; findings 9 and 11 stay owner actions.
