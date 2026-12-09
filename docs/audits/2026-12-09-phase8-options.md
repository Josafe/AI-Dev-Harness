# Phase 8 options: pilot readiness (summary for the owner)

**Update 2026-12-09:** the owner took every decision as recommended ("Sí, totes"); OQ-801 to OQ-814 are decisions D-801 to D-814 in Revision 1 of the spec (`specs/harness-phase-8-pilot-readiness.md`). The tables below are the options as offered, kept for the record.

Date: 2026-12-09. Spec: `specs/harness-phase-8-pilot-readiness.md`, Revision 0 (commit `74f8eef`), drafted from master `cea7e69`. `[CHECKED: harness.ps1 validate -SpecFile specs/harness-phase-8-pilot-readiness.md -> exit 0]` (section names and `Source:` values only, not content). Everything else here is `[CLAUDE REVIEW]`: a proposal, not a decision.

## What Phase 8 is for

Make the harness ready and safe for your January pilot (your own small web project), then for client web projects, **without** putting any project, client or stack workflow into the harness. Gaps found by reading the code (facts in the spec's Context):

- The file policy is copied in 3 scripts and lacks common web types (`.mjs`, `.svelte`, `.astro`, templates...) and some sensitive names (`wp-config.php`, `*.sqlite`, `*.tfvars`...).
- Context (24,000 chars) and proposal limits (5 files, 20 KB each) are fixed. With the shipped 16k-token `deep` profile, the real room for context in `develop` is only about 10-16k chars (an estimate): your `contextWindow` matters more than the harness limits.
- Nothing scans context file contents for secrets, and nothing flags a proposal that changes `package.json`, `requirements.txt` or test config.
- Verification is stack-agnostic text (Node and Python work as-is), but nothing stops a verification run from hitting **live** payment, e-mail or shipping APIs.
- Phase 7 QA leftovers: M-1 (HTTP provider types never called live), m-2 (README gaps), m-3 ("Ollama" printed for remote steps), m-4 (hook filter case untested; no Read deny for the opt-in file).
- All 20 recorded runs used throwaway test targets; FR-405 has no evidence from a real project yet.

## Included and excluded

| Included (`[M]` unless noted) | Excluded, and why |
|---|---|
| Phase 7 leftovers m-2, m-3, m-4; M-1 as you decide; m-1 test breadth `[O]` | Project-specific code, prompts or templates: harness must stay project-agnostic |
| One shared file policy, web types, more sensitive names and excluded folders | Harness running tests, installs or servers: Phase 6 rule unchanged |
| Secret-content scan of context files (refuse, never print the secret) | Changing agent prompts: measure in the pilot first (R-04) |
| `limits` section in the registry (defaults unchanged) | Delete or patch actions in proposals; streaming; new providers; GUI |
| Flags for dependency and build files; approval request asks "test services only?" | Containers or sandboxes run by the harness (README suggests owner options) |
| README part "Real projects" (data, retention, sandbox keys, slicing) | Promoting the skill to user level (decide after the pilot) |
| Live checks: HTTP types, Node and Python end to end on throwaway targets | |
| Pilot protocol and report template (FR-405 evidence) | |
| `[O]` after the pilot: budget preview, `project.json` per target, `proposal diff`, `list -TargetPath` | |

## Decisions for you (details and options in the spec, "Owner Decisions")

| ID | Question | Recommendation |
|---|---|---|
| OQ-801 | Scope and timing | Packages A to G, then pilot; fall back to the minimal path (A, E docs, F, G) if not done by end of December. Record Phase 8 in the roadmap first |
| OQ-802 | Remote providers with client code | Own pilot: allowed with opt-in. Clients: local only unless the client agreed in writing (kept by you, outside the harness) |
| OQ-803 | Live check of HTTP types (M-1) | Loopback `openai-compatible` now (free); `anthropic` before its first real use |
| OQ-804 | Hook filter case (m-4) | Probe first; if case-sensitive, match inside the hook; add the Read deny rule anyway |
| OQ-805 | File policy lists | Add the listed web types, sensitive names, excluded folders; `.env.example` stays blocked |
| OQ-806 | Secret scan | Refuse before any model call, local or remote, no override |
| OQ-807 | Limits | `limits` registry section, bounded; you try `contextWindow` 32768 for `deep` with `doctor -LoadCheck` |
| OQ-808 | Dependency changes | Flag them; installing is always your own step, never an approved verification line |
| OQ-809 | Verification and live services | Ask for an explicit "test only"; otherwise record `-NotVerified` |
| OQ-810 | Per-target `project.json` | After the pilot, if needed |
| OQ-811 | Client data (`.ai-harness\`, `runs\`) | Do not commit `.ai-harness\` in client repos unless asked; delete a client's run folders at the end |
| OQ-812 | FR-405 promotion | No promotion during the pilot; count only real-project runs; maybe never promote |
| OQ-813 | Proposal diff | `[O]`; use read-only `git diff --no-index` meanwhile |
| OQ-814 | Agent prompts | No change in Phase 8 |

## Packages (one Pro-plan session each, estimates)

| Step | Package | Size | Live? |
|---|---|---|---|
| 0 | Your decisions, Revision 1, `phase7-done` + polish merge, tag `phase8-base` | short | no |
| A | Phase 7 leftovers (README, console text, Read deny) | small | no |
| B | Shared file policy, web types, sensitive names | medium | no |
| C | Secret scan | medium | no |
| D | `limits` in the registry | medium | no |
| E | Dependency flags, approval request, "Real projects", `CLAUDE.md` rule | medium | no |
| F | Live checks with you present | medium | **yes** |
| G | Pilot protocol and template | small | no |
| QA | Independent final QA, tag `phase8-done` | medium | no |

About 9 sessions. C and D can swap order.

## Suggested order relative to the January pilot

1. **Week of 9 Dec:** decide OQ-801 to OQ-814; Revision 1; close Phase 7 (tag, polish merge); package A.
2. **Weeks of 14 and 21 Dec:** B, C, D, E.
3. **Late December / first days of January:** F (live, needs you), G, final QA.
4. **January:** pilot on your own project with the protocol; local models only unless OQ-802 says otherwise; fill the report.
5. **After the pilot:** decide the `[O]` items, prompt work and the promotion from the evidence; only then the first client project.

If time runs short, the minimal path (A, E as docs and approval request only, F, G) gives the safety-critical parts (live-service question, dependency rule, data guidance, live checks) before the pilot; B, C and D can follow before the first client project.
