# Phase 5 spec, Revision 1: notes for the owner

Spec: `specs/harness-phase-5-developer-proposals.md` (Revision 1, draft for review). Base: master `0fb33a5`. No code, prompt or fixture changed. `[CHECKED: harness validate -SpecFile specs/harness-phase-5-developer-proposals.md -> exit 0]`: section names and Source values only.

## In one paragraph
`harness develop` sends the local developer model (qwen3.6:35b) an approved spec, a task and a few target files. Its Markdown answer (`FILE:` blocks plus fixed sections) is parsed by deterministic code into `runs\<id>\proposal\proposal.json` with the status valid, invalid or needs_input. Claude and `harness-reviewer` review it. Nothing is applied: that is Phase 6.

## Open questions (one sentence each, with the recommendation)
- OQ-501 Should the model send whole files or diffs? Whole files only: easier to check, and local models get diff line numbers wrong.
- OQ-502 How big may a proposal be? At most 5 files, 20,000 bytes each, 24,000 characters in total (the existing context limits); a raw answer of at most 64,000 characters.
- OQ-503 How do we know if a file is new or replaced? From the target (does it exist?), cross-checked with the model's own list of changed files, to catch a mistyped path.
- OQ-504 What makes a spec "approved"? A new `approve` command writes a small record with the spec's hash; you run it yourself (or tell Claude to); `develop` refuses without it or if the spec changed since.
- OQ-505 Which model drafts code? Keep 35b with thinking for the evaluation, decide after seeing its speed and parse rate.
- OQ-506 Retry automatically when the answer cannot be parsed? No: one run is one model call; you or Claude start another run if wanted.
- OQ-507 Where are proposals stored? Only in the run folder, with each file also saved as `files\01.txt` etc.; no thinking text; nothing in the target.
- OQ-508 Change the developer prompt? No: add the spec through a new prompt builder with its own golden test; `developer.md` stays as is until the evaluation shows a need.
- OQ-509 What if spec plus files do not fit the context window? Refuse before calling the model (`context_budget_exceeded`) for `develop` only, because Ollama silently cuts an overlong prompt.
- OQ-510 What if the model asks questions? Status needs_input (exit 3), files kept for review.
- OQ-511 How forgiving is the parser? Accept a few known heading decorations as warnings; strict on fences, order and paths; reject hidden bidi characters.
- OQ-512 How do we measure the developer's share? No new code: the usage report's per-run rows and a time window.
- OQ-513 Use Ollama's JSON output mode? Not yet (roadmap optional); reconsider if the parse rate is low.
- OQ-514 How is the model called? A new stage script like `run-agent.ps1` (testable with mocks); `develop` takes the same per-spec lock as `review`.
- OQ-515 New skill or the same? The same `/harness` skill, still exactly eight steps.
- OQ-516 What if you ask Claude to apply a valid proposal now? Claude declines inside the workflow (Phase 6) and points you to the saved files.
- OQ-517 Baseline? You set a tag `phase5-base` on the Revision 2 commit before package A.
- OQ-518 How big is the evaluation and how do we read it? 5 runs on 3 tiny specs; 4-5 parsed = keep the format, 0-2 = rethink format or prompt, 3 = run 5 more.

## Verified in code vs assumed
- Verified (read at `0fb33a5`): `develop` exits 4 and tests pin it; the `ask` rule for `develop` already exists; developer = deep profile, 16,384 window, 6,144 reserved, thinking on, `budgetMode` defaults to warn; `developer.md` already defines `FILE:` blocks and the five sections; the engine reads only `response`, records `thinking_chars`, flags `output_truncated` and prompt truncation; `build-context.ps1` never truncates a file, and the CLI records each file's hash, which proves "the full file was in context"; the schema already has every error category needed; the usage report groups local rows by model, not agent.
- Computed: about 20,000 characters are left for task + spec + context once the fixed prompt parts are counted; so specs must be small, task-sized ones.
- From older audits, not re-measured: the truncation size threshold (between 9,237 and 19,142 tokens), the thinking share (40-80%), the developer's largest answer (2,619 tokens).
- Assumed: the 35b model follows the format often enough (A-501); answers come in `response` (A-502); an `Edit` deny also blocks Write (A-503); generation stops at the window with `done_reason` length (A-504). The call duration (5-13 minutes vs 46.7 tokens/s in one old sample) is unsettled.

## Proposed packages
- A (O/O): parser and validator library, fixtures, `test-proposal.ps1`. Offline.
- B (S/O, parallel with A): new prompt builder and goldens, `propose-change.ps1` with the enforced budget. Offline.
- C (O/O): CLI `approve` and `develop`, manifest keys, outcome table, `test-harness-develop.ps1`. Offline.
- D (S/O): `CLAUDE.md`, settings (`approve` ask, approvals edit deny), skill, reviewer, README, checker edits. Offline.
- E (you with Opus): live evaluation on a throwaway TEMP target, about 5 developer calls. Needs Ollama.
- Final QA by an independent session, then your tag `phase5-done`.
