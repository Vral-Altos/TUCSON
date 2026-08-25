Note: this file previously held an unrelated Citadel Exigence/Palisade prompt, copied into this repo by mistake (see DECISIONS.md, 25/08/26). Content below is TUCSON's actual kickoff brief.

**Amended 25/08/26, same day, after Step 0 review** — see DECISIONS.md for full entries: no Terraform (gcloud scripts instead); Notion workspace scaffold already exists in Notion (not a doc to draft); two-tier model routing (Haiku + Sonnet only, no Opus) with a scope-escalation graph replacing the fixed intent classifier below. This file is left as the original ask for record; `AGENTS.md` and `_dev/ARCHITECTURE.md` reflect the current, amended design.

---

# TUCSON — Kickoff Brief (25/08/26)

TUCSON (*The Ultimate Constrained-Schedule OptimisiNator*) is a single-user personal scheduling agent. Short informal messages from phone ("gym moved to 8", "AEC bug came in") drive planning/re-planning of Google Calendar against a dense constraint set — energy tiers, the NS 24h-on/48h-off rota, caffeine timing, project priorities, shifting deadlines.

**Success test:** operator reads a proposal once, taps approve, moves on. Auditing the agent's arithmetic or re-explaining context it already has = failure.

**Non-goals:** not a team tool, not a habit tracker, not a task manager (Notion is system of record), not autonomous (no calendar write without explicit approval).

## Stack (decided, do not relitigate)
- Engine: Python + LangGraph on Cloud Run (scale-to-zero).
- UI: Flutter PWA, mobile-first, installable. Desktop deferred.
- State: Firestore. Custom Firestore checkpointer (LangGraph's first-party ones assume Postgres/Redis; Cloud SQL is always-on, violates cheap-first).
- Tools via MCP: Google Calendar (read/write, writes gated by approval); Notion (allowlist-scoped, see below).
- Auth: Firebase Auth, single user.
- Secrets: GCP Secret Manager. Infra as Terraform. Tag everything.
- Triggers: Cloud Scheduler for nightly project-digest compaction only. No automatic nightly re-plan.

## Models
| Tier | Model | Used for |
|---|---|---|
| Cheap | claude-haiku-4-5 | Intent classification, quick-capture parsing, change detection |
| Default | claude-sonnet-5 | Everything touching the calendar: LETR scheduling, rescheduling judgment, trade-off explanation, day plans |
| Heavy | claude-opus-5 | Manual-trigger deep re-plans only (~1-2x/month) |

No constraint solver — see DECISIONS.md 25/08/26. LLM does LETR scheduling directly, behind a `Scheduler` interface for future pluggability.

## Cost discipline
- `[cached: doctrine + blueprint + learned preferences + project digest] [fresh: calendar window + conversation tail]`, explicit `cache_control` breakpoints.
- Never send raw Notion pages into context, only the compiled digest.
- Batch API for the nightly digest job.
- Log per-turn token spend/cost to Firestore; monthly total in UI. Target <~US$20/month.

## Notion scoping — hard security boundary
Operates inside `Mission Control > MCV6 > TUCSON` and nested sub-pages only. Enforced at the tool-adapter layer via an allowlist of page IDs, checked on every call — not by prompting. Out-of-scope requests fail loudly and are logged.

## Four behaviours that matter most (acceptance criteria)
1. Every change is explained — diff against previous state, every changed block has an attributable reason.
2. Overrides are learned from — notice, infer/ask, record rationale to Override Log, two same-shape overrides become a stated-back rule in Learned Preferences.
3. Everything is versioned and rollback-able — snapshot before every commit, ≥20 committed versions retained, plain-language undo/revert, never delete history.
4. Approval gates every write — no mutation outside commit node, interrupt-gated, idempotency key per (threadId, proposalId), multi-event rearrangements all-or-nothing.

## NS work-day scheduling policy
NS work must happen on NS days. Project work on a shift day is last resort, and when placed there must be simple/passive/interruptible/non-focus, explicitly flagged. Anything needing real focus on a shift day is suggested, not scheduled.

## Companion documents
- `tucson_engine/prompts/context_stack/L0_doctrine.md` — L0 doctrine (role, three-tier waterfall, energy tiers, caffeine model, rota rules, rules of engagement, output contract).
- `tucson_engine/prompts/context_stack/L1_strategy.md` — L1 strategy (operator background, Sauron blueprint, standing order, per-project state).
- `tucson_notion_workspace_scaffold.md` — Notion structure TUCSON owns. **Does not exist yet** — see DECISIONS_NEEDED.md.

## Build order (do not reorder)
0. Scaffold plan → `_dev/ARCHITECTURE.md`, stop for approval.
1. Skeleton: Cloud Run + LangGraph hello-graph + Firestore checkpointer + Firebase Auth.
2. Read-only: Calendar + scoped Notion MCP, `status_query` end-to-end, no writes. Verify allowlist blocks out-of-scope page.
3. Digest job: nightly L2 compilation, verify agent answers from digest alone.
4. Scheduling core: LLM-driven LETR behind `Scheduler` interface. Fixtures: tier-5 rejection, conditional tier-4, shift-day restriction, contiguity, early-sleep caffeine degradation.
5. Propose/approve/commit loop: interrupt, diff+reasons, versioned snapshot, idempotent commit, decision log.
6. Override detection + learning.
7. Rollback.
8. Flutter PWA: chat, streaming, diff card, day timeline, week strip, quick-capture. No mock data.
9. Opus manual deep re-plan. Last.

Do not build 4 before 3. Do not build UI before 5-7 are correct in tests.

## Working conventions
`AGENTS.md`, `CURRENT_TASK.md`, `DECISIONS.md`, `DECISIONS_NEEDED.md`, `_dev/features/NN-MM-slug.md` — same layered-context convention as the Citadel repo. Read `CURRENT_TASK.md` first each turn; check `DECISIONS.md` before an architecture call; on completion verify DoD, update `CURRENT_TASK.md`, append to `_dev/session_log.md`, commit working code only.

**Do not invent architecture.** Decisions the spec doesn't cover go to `DECISIONS_NEEDED.md` with options + recommendation; continue with unblocked work.
