# Usage report: spec notes (Revision 1)

Spec: `specs/harness-usage-report.md`. Spec only, no code. Each OQ below is one decision for you; the recommendation is what the spec text assumes.

## What the report does, in plain words
It reads two logs the machine already keeps: the harness's own record of every local model call, and Claude Code's session files. It adds up tokens (the chunks of text a model reads and writes) per model, then says what share the local models did, and what it would cost at cloud prices.

## Two things I found that change how to read the numbers
- Claude re-reads its whole conversation on every step ("cache reads"). These tokens are huge in number and cheap, so "share of all tokens" makes local look tiny. That is why I propose two headline shares: output tokens and cost.
- Claude's session files write the same message more than once. Adding every line double-counts, so the report must drop duplicates. A test will prove it.

## The questions
- **OQ-U01 Form:** a separate script (`scripts/usage-report.ps1`), not a new `harness usage` command. A new command would change the Phase 3 CLI contract. Recommended: separate script.
- **OQ-U02 Scope:** count only this harness's sessions (and its worktrees) by default; add other projects only when you ask. Keeps private projects out. Recommended: yes.
- **OQ-U03 Periods and phases:** date range, grouping by day/week/month, and a per-phase view from the git tags. Tag dates are approximate (phase3-done, phase4-base, phase4-done are the same day). Recommended: yes, labeled approximate.
- **OQ-U04 Output:** a text table plus `-Json` now; a web page later. Recommended: later for the page.
- **OQ-U05 What a "token" is:** thinking tokens are shown but not added twice; cache tokens get their own columns. Headline shares: output tokens and cost. Recommended: as written.
- **OQ-U06 Prices and reference model:** you fill the price table from the official pricing page (the spec ships it empty, with source URL and date fields), and you pick the cloud model used to price the local tokens. If you use a subscription, the cost is a list-price estimate, not your bill. Recommended: you choose the model you would otherwise have used for that drafting.
- **OQ-U07 Electricity and time:** out of scope; only local wall time is shown. Recommended: out.
- **OQ-U08 Odd local records:** failed calls count as calls with no tokens; test models (`synthetic-test`) are excluded and reported. Recommended: yes.
- **OQ-U09 Packages:** two. A: reading, de-duplication, totals, prices, text and JSON (already gives the baseline). B: periods, phases, README. Recommended: two.

## Decided
The owner accepted all nine recommendations (2026-12-02); the spec is now Revision 2 with D-U01 to D-U09. Still open for the owner: fill the prices and the reference model in `.ai/usage-report.json` (package A creates it as a template), or leave them empty (costs then show "n/a", never 0).

## Not checked
No code was run. The duplicate pattern was seen in one sample session; the real frequency is measured in AC-U11. Local log count is 122 now (117 in the brief; the log grows).
