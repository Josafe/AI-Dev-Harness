# Token savings study: which stages local models can take over from a paid model

Date: 2026-12-11. Master `d2b0aba`. Written by a side session of the pilot; updated the same day with pilot workflow 2. No model was run, no workflow command was run, and nothing under `runs\`, `logs\` or the Portfolio was written: the only command was the read-only `scripts/usage-report.ps1`, plus file reads. Nothing committed.

## Labels

| Label | Meaning |
|---|---|
| **FACT** | A number read from a file or printed by a read-only command; the source is given each time. |
| **ESTIMATE** | My arithmetic on FACT numbers, with the formula. Not a measurement. |
| **ASSUMPTION** | A premise the estimate depends on. It may be wrong. |
| `[CLAUDE REVIEW]` | My judgement (for example a difficulty class). An opinion, not verification. |
| `[UNTRUSTED DRAFT]` | A verdict or text produced by a model, local or Claude. |
| `[CHECKED: <command> -> exit <n>]` | A deterministic command run in this session; it checks only what it prints. |

## 1. Short answer

Two pilot workflows on a real project (Portfolio, label `portfolio`): workflow 1 (`cc-20261211-wf1-*`) and workflow 2 (`cc-20261211-wf2-*`). The figures below count from the `specify` run to the end of the session's work on the workflow; setup is shown apart in section 3.1.

- **Paid tokens in a workflow are mostly Claude Code's, not the model stages'.** Claude Code cost **$5.62** in workflow 1 and **$7.31** in workflow 2 at API list price (FACT). The local model calls would have cost **$0.22** and **$0.31** at Sonnet 5.5 list price (FACT, the usage report's reference model).
- **Upper bound of the saving** (every local output kept, the same token counts on the paid model), both workflows together: **4.0%** of the paid cost at the Sonnet price, **7.6%** at the Opus price, **0.2%** at the Haiku price; **19.3%** of the output tokens (ESTIMATE, section 5). Per workflow: 3.8% and 4.1% at the Sonnet price.
- **What the workflows kept** was the code proposal, with one file edited by Claude in each. Both local specifications were rewritten by hand after Claude's review. The part kept is worth **1.9%** (workflow 1) and **3.0%** (workflow 2) of the paid cost at the Sonnet price (ESTIMATE).
- **A wrong local spec costs more than it saves.** The Claude windows of spec review and rewrite cost **$1.30** and **$1.68**, against **$0.07** and **$0.08** for the local spec and review calls at the Sonnet price (FACT for each number).
- **By stage:** the deterministic stages (`scan`, `context`, `validate`, `approve`, `proposal check`, `record`) use no model and cost no tokens. `develop` on small, well-specified changes is the stage the local model did best: 5 of 5 applied proposals passed their tests, though Claude edited one file in each pilot workflow. Spec generation and local review are the weakest: in 4 of 4 specs that Claude or `harness-reviewer` checked, the local review's PASS was contradicted. Claude Code's own work (orchestration, review, apply) stays paid: no data shows a local model can do it, and the rules forbid relying on a local verdict.
- **Sample size.** Two workflows on one project, plus evaluation windows on throwaway targets. Treat every percentage as a measurement of these runs, not a rate.

## 2. Sources

| Source | What it gave |
|---|---|
| `logs\model-calls.jsonl` (read with PowerShell, no writes) | Tokens per local call: `input_tokens` or `prompt_eval_count`, `output_tokens` or `eval_count`, `thinking_chars`, `duration_ms`, `profile`, `status`, `warnings` |
| `runs\<id>\manifest.json`, all 39 runs | Stages, kind (`deterministic` or `agent`), model, verdict, `engineAttempts`, warnings, `escalation`, `spend.countedUsd` |
| `scripts/usage-report.ps1` | Claude Code tokens and list-price cost per session and time window, local tokens priced at the reference model (`.ai\usage-report.json`: `claude-sonnet-5-5`, prices retrieved 2026-12-01) |
| The Claude Code transcripts of the two workflow sessions | Only the times of messages and tool calls, to cut the windows of section 3.1; no content is quoted |
| `.ai/config.json` (read only) | Profiles: `fast` = `qwen3.5:9b` (window 16,384), `deep` and `review` = `qwen3.6:35b` (window 32,768); agents `spec` fast, `spec-reviewer` review, `spec-reviser` deep, `developer` deep |
| The pilot report (outside this repository) | Timelines of workflows 1 and 2, what Claude changed, findings 1 to 9 |
| `docs/audits/2026-11-19-model-validation.md`, `-2.md` | Quality of each model per agent on fixtures |
| `docs/audits/2026-11-25-phase2-calibration.md` | Prompt sizes and output ranges per agent |
| `docs/audits/2026-12-02-phase5-e.md`, `2026-12-03-phase6-d.md`, `2026-12-10-phase8-f.md` | Quality of `develop` and `specify` on throwaway targets, with Claude and `harness-reviewer` verdicts |

Commands run here (read-only, no model call):

- `[CHECKED: scripts/usage-report.ps1 -IncludeProject <Portfolio> -> exit 0]` (whole history)
- `[CHECKED: scripts/usage-report.ps1 -Since 2026-12-11T08:00:00Z -Until 2026-12-11T08:56:00Z -BySession -> exit 0]` (workflow 1)
- `[CHECKED: scripts/usage-report.ps1 -Since <t1> -Until <t2> -BySession -Json -> exit 0]`, once for each of the seven windows of workflow 2 in section 3.1
- The same script with `-Json` for the six windows of workflow 1 and for the phase 5 and phase 6 evaluation windows. Their reports printed with no `ERROR:` line, but I did not capture their exit codes, so they carry no `[CHECKED]` label.

## 3. Where the paid tokens go

### 3.1 The two pilot workflows, by phase

Windows are cut at the times of the pilot report and of the session transcripts; a message counts in the window of its first appearance, so the edges are approximate. FACT from `usage-report.ps1 -BySession -Json` per window, for the workflow's Claude session only (main conversation plus its `harness-reviewer` subagents); the rows of each workflow add up to the session total.

**Workflow 1.** Session `44906bd5` (Opus 5.5 main, Sonnet 5.5 `harness-reviewer` subagent), 2026-12-11.

| Phase (UTC) | Claude calls | Claude output | Claude cache read | Claude cost | Local calls in the window |
|---|---|---|---|---|---|
| Setup: task file, `-Include` choice (08:07–08:18:58) | 25 | 13,370 | 2,421,446 | $1.43 | none |
| `specify` running (to 08:21:53) | 1 | 173 | 128,511 | $0.03 | spec + review: out 3,650, $0.07 equivalent |
| Review of the local spec, rewrite by hand, two reviews, `validate` (to 08:29:31) | 24 | 24,289 | 2,784,888 | $1.30 | none |
| `approve`, `develop` (failed), `develop2` (to 08:37:50) | 12 | 6,208 | 1,995,455 | $0.62 | develop: out 2,490, $0.04; develop2: out 9,189, $0.11 |
| Proposal review, approval, `-Verify` check, apply, `npm test`, `record` (to 08:43:14) | 33 | 27,124 | 5,959,260 | $2.03 | none |
| After: commit help, `.gitignore`, report (to 08:56) | 25 | 16,913 | 5,695,725 | $1.63 | none |
| **From `specify` to the end** | **95** | **74,707** | **16,563,839** | **$5.62** | **4 calls: in 33,870, out 15,329, $0.22 equivalent** |
| With setup | 120 | 88,077 | 18,985,285 | $7.05 | the same |

**Workflow 2.** Session `331e2eaf` (Opus 5.5 main, Sonnet 5.5 `harness-reviewer` subagent, three reviews), 2026-12-11. The session was still open when I read its transcript at about 14:45 UTC; its last record then was 14:27:09 UTC, and the last window ends at 14:27:30.

| Phase (UTC) | Claude calls | Claude output | Claude cache read | Claude cost | Local calls in the window |
|---|---|---|---|---|---|
| Before `specify` (08:58:00–09:57:31): setup, `doctor`, the `test-all` count, and the request that started this study | 46 | 27,109 | 5,662,670 | $2.50 | none |
| `specify` running (to 10:01:46) | 6 | 1,625 | 987,344 | $0.30 | spec + review: in 21,509, out 4,052, $0.08 equivalent |
| Review of the local spec (`harness-reviewer`), rewrite by hand, second review, `validate` (to 10:09:45) | 23 (5 subagent) | 37,632 | 3,431,509 | $1.68 (subagent $0.36) | none |
| `approve`, `develop` (to 10:26:45) | 7 | 2,874 | 1,454,651 | $0.40 | develop: in 9,977, out 20,746, $0.23 equivalent |
| Proposal review, Claude's corrected `data/projects.ts`, `harness-reviewer`, preview check (to 13:34:18) | 22 (5 subagent) | 27,225 | 3,982,950 | $3.06 (subagent $0.27) | none |
| `-Verify` check, apply, `npm test`, `record` (to 14:05:45) | 11 | 12,566 | 2,899,426 | $0.99 | none |
| After: pilot report, message to this study (to 14:27:30) | 10 | 10,900 | 2,813,456 | $0.88 | none |
| **From `specify` to the end** | **79** | **92,822** | **15,569,336** | **$7.31** | **3 calls: in 31,486, out 24,798, $0.31 equivalent** |
| With the window before `specify` | 125 | 119,931 | 21,232,006 | $9.81 | the same |

The window before `specify` of workflow 2 mixes setup with the `test-all` count (outside the workflow; `test-all` itself calls no model) and with the request that started this study; time windows cannot separate them. That is why the comparable figure for both workflows is "from `specify` to the end".

What drives the Claude cost (ESTIMATE, workflow 1 main session at the Opus prices of `.ai\usage-report.json`): cache reads 18,877,635 × $0.20/MTok = $3.78 (57% of the main session's $6.58), output 67,507 × $20/MTok = $1.35 (21%), and the rest is cache writes. Every Claude turn re-reads its context, so the number of turns, not the size of a draft, sets most of the bill.

### 3.2 All measured windows

| Window | What happened | Local | Claude (the workflow's or evaluation's session only) | Local share of output | Local cost share (Sonnet equivalent) |
|---|---|---|---|---|---|
| Phase 5 E, 2026-12-02 17:56–18:24 | 5 `develop` drafts reviewed, none applied | 5 calls, out 10,202, $0.14 | Sonnet, 60 calls, out 46,461, $1.47 | 18.0% | 8.6% |
| Phase 6 D, 2026-12-03 10:40–11:20 | 1 `develop` applied, verified, restore tested | 1 call, out 1,877, $0.03 | Sonnet, 50 calls, out 35,281, $1.16 (session `00be189b`) | 5.1% (ESTIMATE) | 2.2% (ESTIMATE) |
| Pilot workflow 1, from `specify` | full workflow on a real project | 4 calls, out 15,329, $0.22 | Opus + Sonnet, 95 calls, out 74,707, $5.62 | 17.0% (ESTIMATE) | 3.8% (ESTIMATE) |
| Pilot workflow 2, from `specify` | full workflow on a real project | 3 calls, out 24,798, $0.31 | Opus + Sonnet, 79 calls, out 92,822, $7.31 | 21.1% (ESTIMATE) | 4.1% (ESTIMATE) |
| Both pilot workflows | | 7 calls, out 40,127, $0.53 | 174 calls, out 167,529, $12.93 | 19.3% (ESTIMATE) | 4.0% (ESTIMATE) |

Phase 5 E figures are the script's own headline shares (FACT). For the other rows the script's window also held other Claude sessions, so I recomputed the shares from the named session alone. With setup, workflow 1's shares are 14.8% and 3.0%; workflow 2's, with the mixed window before `specify`, 17.1% and 3.1%.

### 3.3 Whole history (context, not a workflow measurement)

FACT from the whole-history report, read for the first version of this study (morning of 2026-12-11): local models 144 calls, out 182,586 tokens, $3.04 equivalent; Claude Code 8,916 calls, out 11,787,666 tokens, $711.27 list price. Local share of output: 1.5%. Most of that Claude work built the harness itself, so it says nothing about the cost of using the harness.

### 3.4 Remote steps the harness itself paid

FACT from `spend.countedUsd` of the manifests: five runs used a remote step (`p7f-develop-1..3`, `p8f-anth-1..2`, all `claude-haiku-5-5`), $0.0114 in total. Example: `p8f-anth-2` spec generation took 8,873 input and 360 output tokens for $0.0011. No pilot run used a remote step (`escalation.enabled` false, `spend.countedUsd` 0 in every `wf1` and `wf2` manifest).

## 4. Per stage

Token columns: FACT from `logs\model-calls.jsonl`, successful calls with profile `fast`, `deep` or `review` on the shipped models (from 2026-11-25 on, workflows 1 and 2 included; the `openai-compatible` test calls and the 2026-11-19 validation calls are left out). "Thinking" is `thinking_chars / 4` (ESTIMATE, the charsPerToken of the config); it is part of the output count. Difficulty is `[CLAUDE REVIEW]`: **simple** = deterministic, no model needed; **standard** = bounded generation from an explicit, approved input whose result a test or a parser can check; **hard** = judging what is missing, ambiguous or wrong.

| Stage | Kind | Difficulty | Local calls measured | Tokens (in / out; thinking est.) | Mean time per call | Does the local model do it well? (data) | Possible saving of paid tokens |
|---|---|---|---|---|---|---|---|
| `scan`, `context` | deterministic | simple | none needed | 0 | under 1 s (wf1: 99 ms and 51 ms) | n/a | none to make: already free. Pilot finding 1 (`.gitignore` not honoured) is a correctness issue, not a token one |
| `spec-generate` (`specify`, `qwen3.5:9b`) | agent | hard | 8 calls | 52,253 / 7,790; ~4,100 | 29 s | **No.** 4 of 4 specs that Claude or `harness-reviewer` checked needed changes: `p8f-node-spec-1`, `p8f-py-spec-1` (missing test requirement, wrong Source labels, wrong example values; `phase8-f` F-8), wf1 (an over-generalized edge case, a missing rule, untestable ACs) and wf2 (the required technology roles missing, a label that lost its qualifier, the ca/es text and a field shape left undecided). Both pilot specs were rewritten by hand. wf2 ran over its budget (`budget_exceeded`: 11,977 estimated tokens, 10,649 available on `fast`). Fixtures: 5 of 5 specs labelled invented design choices as `USER` (`model-validation-2`, C). Structure: every spec from the shipped Ollama profiles passed `validate` | Tokens: yes. In practice: none in either pilot workflow, the draft was replaced |
| `spec-validate`, `revised-validate` | deterministic | simple | none needed | 0 | under 1 s | n/a | none to make |
| `spec-review` (`qwen3.6:35b`, review) | agent | hard | 11 calls (1 more failed, `http_5xx`) | 68,021 / 34,344; ~28,700 | 122 s | **No, as a quality signal.** On known-bad fixtures it gave FAIL 3 of 3 (`model-validation-2`, A and C). On live specs, 4 of 4 local PASS verdicts `[UNTRUSTED DRAFT]` were contradicted by the independent review (the same four specs as above). It needed a second engine attempt in 2 runs (`cc-20261211-wf1-specify`, after `model_load_failed`; `p8f-node-spec-1`, cause not recorded in the manifest) | None found: Claude's review is required anyway (CLAUDE.md, pilot findings 2 and 7), so the local review adds tokens and time without removing a paid step |
| `spec-revise` (`qwen3.6:35b`, deep) | agent | standard when given explicit findings | 6 calls | 35,048 / 20,976; ~17,400 | 95 s | **Partly.** `p8f-node-rev-1` added the test requirement; `p8f-py-rev-2` added tests and the class name, but the owner's precedence rule did not reach the spec. The single 35b fixture revision was correct (`model-validation-2`, D). It cannot take Claude's findings when the local review passes (pilot findings 3 and 7), which is why both pilot specs were revised by hand | Some, if Claude's findings could be passed to it; not measured |
| `approve` | deterministic | simple | none needed | 0 | under 1 s | n/a | none to make |
| `develop-generate` (`qwen3.6:35b`, deep) | agent | standard (every measured task was small: one function plus tests, or data entries plus tests) | 11 calls | 55,161 / 47,454; ~26,700 | 109 s (wf2: 425 s) | **Mostly yes, on small tasks.** Parsed 10 of 11 (wf1 `develop` failed on `stray_fence`). Phase 5 E: `harness-reviewer` PASS on 4 of 5 `[UNTRUSTED DRAFT]`; the fifth asked an open question and also hard-coded the guessed value. Applied: 5 of 5 passed their verification: `p6d-dev`; `p8f-node-dev-1` (8 tests) and `p8f-py-dev-1` (12 tests), both written exactly as proposed; wf1 `develop2` (7 tests), 1 of 2 files edited by Claude and the `package.json` change done by hand; wf2 (11 tests), 2 of 3 files as proposed and `data/projects.ts` edited by Claude (57 lines removed, 129 added against the proposal: the reformatting of five untouched projects undone, two words fixed), the new feature text and the test code kept. Because it proposes whole files it can change content it was told to keep (pilot finding 9). Its suggested verification lines were wrong in 2 of 2 (`phase8-f`) | The best candidate. The kept proposals are worth $0.11 (wf1) and $0.23 (wf2) at the Sonnet price: 1.9% and 3.0% of each workflow's paid cost |
| `proposal-parse`, `proposal check`, `record` | deterministic | simple | none needed | 0 | under 1 s | n/a | none to make |
| Claude Code: orchestration, reviews, apply | Claude | hard | 95 (wf1) and 79 (wf2) calls | out 74,707 and 92,822; cache read ~16.6 M and ~15.6 M | n/a | No local data: never tried, and not allowed (a local PASS is not verification) | None today. This is where the money goes (section 3.1) |

## 5. Savings: what the numbers support

Prices per million tokens from `.ai\usage-report.json` (input / output): Haiku 5.5 $0.10 / $0.50, Sonnet 5.5 $2 / $10, Opus 5.5 $4 / $20. Claude cost counts from `specify` to the end (section 3.1).

**Upper bound** (ESTIMATE). ASSUMPTION: a paid model would use the same input and output tokens as the local one and its output would be kept. Neither holds exactly: thinking length differs by model, and the one remote spec call measured (`p8f-anth-2`, Haiku) wrote 360 output tokens where the local `qwen3.5:9b` wrote 384 to 1,640 (section 4).

| Paid model doing the model stages | wf1: 4 calls (in 33,870, out 15,329) | wf2: 3 calls (in 31,486, out 24,798) | Share of (Claude + those calls): wf1 / wf2 / both |
|---|---|---|---|
| Haiku 5.5 | $0.011 | $0.016 | 0.20% / 0.21% / 0.21% |
| Sonnet 5.5 (the usage report's reference) | $0.221 | $0.311 | 3.8% / 4.1% / 4.0% |
| Opus 5.5 | $0.442 | $0.622 | 7.3% / 7.8% / 7.6% |

In output tokens alone: wf1 15,329 of 90,036 = 17.0%; wf2 24,798 of 117,620 = 21.1%; both 40,127 of 207,656 = **19.3%**.

**What the workflows kept** (ESTIMATE, Sonnet price). The spec and review calls (wf1 $0.072, wf2 $0.084) were replaced by Claude's rewrites. The failed wf1 `develop` ($0.041) produced nothing usable; a paid model might also have failed, so I count it as neither saved nor lost. The code proposals were kept with one file edited by Claude in each: wf1 `develop2` $0.108 (**1.9%** of $5.62 plus it), wf2 `develop` $0.227 (**3.0%** of $7.31 plus it); both together $0.335 of $13.27, **2.5%**.

**Cost of a wrong local draft** (FACT for each number): the spec review-and-rewrite windows cost $1.30 (wf1) and $1.68 (wf2) of Claude, against $0.07 and $0.08 for the local spec and review calls at the Sonnet price. Those windows also held reviews that the rules require for any spec, local or not, so not all of that is rework; the data does not separate the two. In wf2 the proposal-review window ($3.06) also held Claude's correction of `data/projects.ts`.

**Time** is what the local path costs instead of money (FACT): the local calls took 415 s of wall time in wf1 and 555 s in wf2 (of which 425 s was `develop`, with an estimated 12,800 of its 20,746 output tokens spent on thinking). Electricity was not measured.

**What would move the share** `[CLAUDE REVIEW]`, recommendations only, nothing changed:
- The share is capped by Claude's turn count, not by the drafts. Fewer Claude turns per workflow (shorter reviews, fewer back-and-forth messages) would save more paid tokens than moving another stage to a local model.
- Keep `develop` local for small, well-specified changes; the data supports it. Its whole-file proposals still need a review of the diff against the current file (pilot finding 9), and that review is paid.
- Do not count a local spec-review verdict as a saving: it removes no paid step.
- `model-validation-2` recommended `qwen3.6:35b` for `spec` (more minimal, with open questions, n = 2), and wf2 overflowed the `fast` budget. Neither change was tested on a real project; both would be owner decisions on `.ai/config.json`.

## 6. Limitations

1. **Two real workflows, one project.** Both pilot workflows changed the same Portfolio data files with small tasks; the evaluation windows used throwaway targets and tiny tasks. There is no data on larger code changes or other projects.
2. **Missing data, not estimated:** the Claude tokens a paid model would need to *review* its own drafts compared with local drafts; the quality a paid model would have reached on the same stages (only one remote spec call, on a toy target, with no independent review); the owner's review time; electricity.
3. **List prices, not bills.** The usage report prices Claude Code at API list price. On a subscription plan the real constraint is the usage limit, not dollars; the shares still compare like with like.
4. **Thinking tokens.** Local output counts include reasoning (`eval_count`); thinking is estimated from characters at 4.0 per token.
5. **Window edges** in section 3.1 are cut by time, so a message near an edge can fall into the next phase. The window before `specify` of wf2 mixes setup, the `test-all` count and the start of this study. Session totals are exact.
6. **Workflow 2's session was still open** when it was read (about 14:45 UTC, last record 14:27:09 UTC). Anything it did later is not counted.
7. **Independent reviews are opinions.** "Needed changes" and "PASS" verdicts in section 4 are Claude and `harness-reviewer` judgements recorded in the audits and the pilot report; only the test runs (`npm test`, `unittest`, `node --test`) are checks.
8. **Telemetry gaps:** calls made before schema 2 have no `profile`, and the reviewer and reviser wrote no telemetry before Phase 2, so the 2026-11-19 validation calls are not in the per-stage token table.

## 7. Proposed text for the portfolio and the GitHub README (not written anywhere)

The figures are measurements of two workflows on one project, so the text says so. Publishing it is a later pilot workflow.

> **Local models in the loop.** The harness runs its drafting stages (specification, local review, code proposal) on local models through Ollama (`qwen3.5:9b` and `qwen3.6:35b`) and keeps Claude Code for orchestration, review and applying changes. In two pilot workflows on this site, the local models wrote 19% of the output tokens. At API list prices, that work would have cost about 4% of the two workflows' Claude cost ($0.53 of $12.93). Both local code proposals passed the project's tests after Claude edited one file in each; both local specifications had to be rewritten after review. A local review verdict is never treated as verification.

Shorter variant for the README:

> In two measured workflows, local models produced 19% of the output tokens, worth about 4% of the paid cost at list price. Most of the paid cost is Claude Code's orchestration and review, which the harness does not hand to local models.

## 8. Resum per al propietari (català)

- **On van els diners.** Als workflows 1 i 2 del pilot, Claude Code va costar **5,62 $** i **7,31 $** (preu de llista de l'API, des del `specify` fins al final). Les crides als models locals haurien costat **0,22 $** i **0,31 $** si les hagués fet Sonnet. La major part del cost de Claude són les relectures de context (cada torn torna a llegir la conversa), no els textos que escriuen els models.
- **Quant es pot estalviar.** Com a màxim, si tot el que fan els models locals fos bo: un **4%** del cost (preu de Sonnet), un **7,6%** (preu d'Opus) o un **19%** dels tokens de sortida, sumant els dos workflows. Del que realment es va aprofitar (les propostes de codi), l'estalvi és d'un **1,9%** al workflow 1 i d'un **3%** al workflow 2.
- **Què fan bé els models locals.** Generar codi per a canvis petits i ben especificats: 5 de 5 propostes aplicades van passar els tests. Però als dos workflows Claude va haver de corregir un fitxer de la proposta (al 2, el model havia reformatat projectes que no havia de tocar).
- **Què fan malament.** Escriure i revisar especificacions: en 4 de 4 casos revisats per Claude, el PASS del revisor local era incorrecte, i les dues specs del pilot es van reescriure a mà. Arreglar-les va costar a Claude 1,30 $ i 1,68 $; la feina local valia 0,07 $ i 0,08 $.
- **Etapes simples** (`scan`, `context`, `validate`, `approve`, `proposal check`, `record`): no fan servir cap model; ja són gratis.
- **Límit important.** Són dos workflows sobre el mateix projecte i amb tasques petites. Les xifres són mesures reals, però no una mitjana general. El text proposat per al portfolio ho diu així.
