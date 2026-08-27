# TUCSON — Project Summary & Development Brief
*(For AGENTS.md. Read in full before any work. Companion files, treated as authoritative: `tucson_engine/prompts/context_stack/L0_doctrine.md` (= "tucson_system_prompt.md" in operator shorthand) and `tucson_engine/prompts/context_stack/L1_strategy.md` (= "tucson_context_pack.md"). The third referenced doc, "tucson_notion_workspace_scaffold.md", was never a local file — it's the live Notion page tree rooted at `Mission Control > MCV6 > TUCSON`, read directly via the Notion MCP client — see DECISIONS.md 25/08/26 "Notion workspace scaffold already exists in Notion". Starting a new session? Read `HANDOFF.md` at repo root first.)*

## 1. What TUCSON is

**TUCSON** — *The Ultimate Constrained-Schedule OptimisiNator*. A single-user, personal scheduling agent that plans and continuously re-plans the operator's calendar against a dense, shifting constraint set, driven entirely through a mobile chat interface.

**Three objectives, in priority order:**
1. Plan rigorously around many constraints, goals, and constant surprises.
2. Remove the administrative overhead of maintaining a complex productivity system — the chat *is* the interface.
3. Cut time spent planning by having the agent propose schedules and rearrangements.

**Success test:** the operator sends a one-line message ("gym moved to 8", "AEC bug came in, need 3 hours today") and receives a correct, constraint-respecting calendar change he approves with one tap and does not audit. If he has to check the agent's work, TUCSON has failed its purpose.

**Explicit non-goals:** not a team tool; not a habit tracker; not a task manager (Notion remains the task/milestone system of record); not an autonomous actor (no calendar write without explicit approval).

## 2. Architecture

```
Flutter PWA (mobile-first chat)
        │  HTTPS + Firebase Auth (single user)
        ▼
Cloud Run  ── LangGraph agent (Python)
        ├── Google Calendar API v3 (read/write, write gated by approval)
        ├── MCP: Notion            (allowlist-scoped to Mission Control > MCV6 > TUCSON — see §4A)
        ├── LLM-driven LETR scheduler (behind a Scheduler interface — see §4)
        └── Firestore (checkpointer, digests, preference log, audit log, version store)
Cloud Scheduler ── nightly digest job ONLY (no automatic re-plan; re-plans are always manually triggered)
Secret Manager  ── API keys, OAuth credentials
```

**Language decision (CONFIRM BEFORE BUILDING):** LangGraph exists for Python and JS only — there is no Dart implementation. Default plan is **Python engine + Flutter PWA UI**. If the operator prefers one language end-to-end, substitute LangGraph.js. Do not attempt a Dart LangGraph port.

**Checkpointer:** LangGraph's first-party checkpointers assume Postgres/Redis. Cloud SQL is always-on and violates the cheap-first rule. Implement a **custom Firestore checkpointer**. Flag cost before introducing any always-on resource.

## 3. Model routing

**REVISED 25/08/26 — see DECISIONS.md.** Two tiers only, no Opus.

| Tier | Model | Used for |
|---|---|---|
| Cheap | Claude Haiku 4.5 | Message triage, small-scope resolution (few-hour window, no conflict), quick-capture parsing, digest compaction |
| Default | Claude Sonnet 5 | Everything Haiku escalates: intraday/48h reconciliation, multi-day/multi-week re-plans, trade-off explanation, conflict negotiation, status queries needing judgment |

There is no heavy/manual-trigger tier. Sonnet handles the full range from a 48-hour reconciliation to a multi-week re-plan — the graph doesn't pre-classify which; Sonnet determines the actual reconciliation scope once escalated (see §6).

**Cost rules (non-negotiable):**
- Every request is structured `[cached: L0 doctrine + L1 strategy + L2 digest] [fresh: calendar window + conversation tail]`. Cache reads are ~0.1× base input price; an uncached doctrine re-read on every turn is the single largest avoidable cost.
- Nightly digest and any non-interactive batch job use the Batch API (50% discount).
- Never send raw Notion pages into context. Only the compiled digest (§5).
- Log token spend per turn to Firestore; surface monthly cost in the UI.

## 4. The load-bearing design decision

**REVERSED 25/08/26 — see DECISIONS.md.** Superseded: an earlier draft of this doc specified a deterministic constraint-solver split. The operator overruled this explicitly: there is no constraint solver.

**There is no constraint solver. The LLM (Sonnet 5) performs LETR scheduling directly** — flexibility over rigidity is the deliberate trade-off, even though it means the operator occasionally double-checks arithmetic that a solver would have gotten right by construction. Correctness comes from the doctrine (L0), the explanation contract (§6B in L0_doctrine.md), and the diff-based approval gate, not from a solver.

**Scheduler interface.** All LETR placement logic lives behind a single `Scheduler` interface (propose candidates → LLM ranks/explains → propose to operator) so a deterministic or hybrid solver could be slotted in later without touching the graph, MCP adapters, or UI. Do not build the solver now. Do not let LLM-scheduling logic leak into graph nodes outside this interface.

If no feasible arrangement exists under the hard constraints (Tier 1 events, sleep floor, shift rota), the LLM must say so explicitly and present the choice (drop/defer/shorten/renegotiate) — never silently overrun a constraint.

### 4A. Notion scoping — hard security boundary
TUCSON's Notion access is rooted at `Mission Control > MCV6 > TUCSON` and its nested sub-pages only. **The OAuth grant itself is workspace-level, not page-scoped** (Notion's consent UI offered no per-page picker — see DECISIONS.md, 25/08/26) — so this is not defense-in-depth on top of a Notion-side limit, it is the *only* enforced boundary. Enforce with an **allowlist of page/database IDs, checked in the tool-adapter layer on every call** — never by prompting alone. A request that would escape the subtree must fail loudly and be logged (not silently refused). Unit-test this explicitly (Step 2 DoD) — this test is load-bearing, not a nice-to-have.

## 5. Knowledge & memory layers

| Layer | Contents | Volatility | Delivery |
|---|---|---|---|
| L0 Doctrine | Scheduling process, LETR, energy tiers, caffeine model, rota pattern, rules of engagement | Immutable | System prompt, cached |
| L1 Strategy | Sauron blueprint, phases, standing order, priorities | Weeks–months | Cached block, refreshed daily from Notion |
| L2 Project state | Per-project milestones, deliverables, current status | Days | **Compiled nightly** into a compact digest; never raw pages |
| L3 Live state | Calendar ±14 days, today's actuals | Minutes | Fetched per turn via Calendar API v3 |
| L4 Episodic | Rolling situation log: recent changes, deferrals, what slipped and why | Per turn | Appended; last N summarised |
| L5 Preferences | Every accepted/rejected proposal, distilled periodically into learned rules | Continuous | Cached block |

**L5 is not optional.** It is what stops TUCSON being annoying after a month. Every proposal outcome (accepted / edited / rejected + reason) is logged; a weekly job distils recurring patterns into explicit preference rules appended to the cached context.

## 6. Graph shape

**REVISED 25/08/26 — see DECISIONS.md.** Fixed intent classification replaced with a scope-escalation model: the operator's messages don't sort cleanly into intent categories, but they do vary in *scope* — a small change spanning a few hours, escalating to an intraday/48-hour reconciliation, escalating further to a multi-day/multi-week re-plan. The escalation trigger is whether Haiku detects a conflict or complexity beyond the immediate window. `quick_capture`, `status_query`, and `undo_request` stay literal-command routes (not scope questions).

```
ingest
  → triage (Haiku) — parses the message; routes literal commands directly;
                      for anything schedule-affecting, attempts small-scope
                      resolution against the immediate few-hour window
  → route:
      quick_capture → append to Notion inbox, confirm, END
      status_query  → load_context → answer, END
      undo_request  → resolve_target_version → propose (as a revert diff)
      small_scope   → propose                          (Haiku-authored diff,
                                                          few-hour window, no
                                                          detected conflict —
                                                          still goes through
                                                          the full diff/reason
                                                          contract)
      escalate      → load_context → sonnet_reconcile  (Sonnet determines the
                                                          actual reconciliation
                                                          scope itself — intraday/
                                                          48h vs. multi-day/weeks —
                                                          rather than the graph
                                                          pre-classifying it)
                     → rank_explain → propose
  → propose → INTERRUPT (human approval) → commit_calendar → log_decision → END
```

**Escalation trigger (Haiku's job in `triage`):** does the change touch a Tier-1 fixed event beyond the immediate window, cascade into a deadline/milestone, or require moving more than one other block? If yes → `escalate`. If the message is unambiguous and resolves within a few hours with no downstream effect → `small_scope`. When genuinely uncertain, escalate — a wrongly-escalated small change costs one extra Sonnet call; a wrongly-resolved-small conflict costs operator trust, which is the thing TUCSON exists to protect.

**Hard rules:**
- No calendar write occurs outside `commit_calendar`, and `commit_calendar` is unreachable without passing the approval interrupt.
- Every write carries an idempotency key derived from (threadId, proposalId).
- Every commit and every rejection writes to the decision log.
- All failures degrade to a plain-language explanation plus the unmodified calendar. Never partially apply a multi-event rearrangement — all or nothing.

## 7. UI requirements

Flutter PWA, mobile-first, installable, offline-tolerant for reading. Desktop deferred.

- Chat with streaming responses; optimistic send; works one-handed.
- **Rich in-chat widgets:** proposed-change diff card (before/after with approve/edit/reject), day timeline, week strip, event card, project/milestone chip, code and link rendering, markdown.
- Approve/reject must be reachable in one tap from the notification or chat.
- Quick-capture affordance: send without opening a plan (fire-and-forget).
- Perceived latency target: first token < 1.5s; classification-only replies < 1s.
- No mock data anywhere — live state or an explicit empty state (carries over from Citadel's hard rule).

## 8. Build order

0. **Scaffold plan:** repo layout, module boundaries, gcloud provisioning scripts, LangGraph node graph → `_dev/ARCHITECTURE.md`. Stop for approval before any app code.
1. **Skeleton:** Cloud Run + LangGraph hello-graph + custom Firestore checkpointer + Firebase Auth. Prove the deploy loop end-to-end.
2. **Read-only:** Calendar API v3 + scoped Notion MCP wired (schema read live from the existing Notion workspace, not a local spec); `status_query` works end-to-end. No writes yet. Verify the Notion allowlist blocks an out-of-scope page in a test.
3. **Digest job:** nightly L2 compilation from the Milestones DB into the Project Digest page; verify the agent answers project-state questions from digest alone.
4. **Scheduling core:** LLM-driven LETR placement behind the `Scheduler` interface (§4). Unit-tested against handwritten fixtures: tier-5 rejection, conditional tier-4, shift-day restriction, contiguity for focus work, early-sleep caffeine degradation.
5. **Propose/approve/commit loop:** interrupt, diff generation with reasons, versioned snapshot, idempotent commit, decision log.
6. **Override detection + learning (L5):** calendar-drift detection, Override Log writes, rule distillation, Learned Preferences injection.
7. **Rollback:** plain-language undo/revert against the version store.
8. **UI:** Flutter PWA — chat, streaming, diff card with approve/edit/reject, day timeline, week strip, quick-capture. No mock data.

Do not build 4 before 3. Do not build the UI before 5–7 are correct in tests. No Step 9 — Opus tier removed 25/08/26 (see DECISIONS.md); Sonnet covers the full escalation range.

## 9. Definition of done (v1)

- [ ] A week can be planned, disrupted three times, and re-planned without manual calendar editing
- [ ] Zero calendar writes without approval, proven by log audit
- [ ] Duplicate message delivery provably creates one calendar change
- [ ] Scheduler never proposes deep work in a 1300–1600 window unless the operator has logged a nap or exercise
- [ ] Shift days correctly restrict proposals to interruptible/AI-driven work only
- [ ] Infeasible requests surface the binding constraint and a choice, never a silent overrun
- [ ] Monthly API cost visible and under the operator's stated ceiling
- [ ] flutter analyze clean; scheduler unit tests green; no always-on GCP resources

## Workflows and Memory

The project is set up with a few Markdown files for long-horizon planning, situation tracking, efficient context management and surgical-precision code changes. Adhere to the following workflows, conventions, and routines.


### Workflow Each Turn

1. Read CURRENT_TASK.md first. This tells you exactly what to do.
2. Read DECISIONS.md or DECISIONS_NEEDED.md if you hit an architecture question — it may already be answered. Likewise, if a decision has been answered by the user, document it properly in DECISIONS.md for future refrence.
3. Work through the task. When done:
- Verify every checkbox in the 'Definition of done' section of CURRENT_TASK.md
- Update CURRENT_TASK.md: mark done items, write what you did, set next task
- Append a one-paragraph summary to `_dev/session_log.md` with timestamp in the format:
```
DD/MM/YY HH:mm [FEAT/FIX] (<short commit hash if any commits made>) `<agent name or "dev-pro-large" if own self>` Concise but all-encompassing description/summary
... a list of core file changes (not tests or other minor stuff) in the form:
- <"A"/"M"/"D"> <filepath>
where "A" is for addition, "M" is for modification and "D" is for deletion
```
- Update _dev/test_status.md if any test status changed
- Commit working code only. Do not commit if build or tests fail.
- use `cd cortado_platform` or `cd citadel_core/<submodule name>` for every git command since each submodule is initialised with its own git. Citadel platform has its own git repo too.
4. If you need more context, refer to the `docs` folder for the technical blueprint of the system. Or search for documentation online. Never use third-party APIs in the codebase without grounding evidence of its actual existence. Prompt the user for guidance when not confident. Provide enough context in the prompt to the user so the user does not have to search through the logs, feature file, diffs, etc to answer.
5. If you cannot complete the task despite user prompts for guidance, write why in CURRENT_TASK.md and stop cleanly, with enough context to pick up later on without having to re-analyse for context gathering later.

Do not invent architecture. If you hit a decision the spec doesn't cover, write it to DECISIONS_NEEDED.md and continue with unblocked work.



# Development/Technical Guidelines

## Hard rules — always follow these
1. NEVER hardcode or hardwire mock data. any element that will output or display live data SHOULD be wired to either show live data from an actual source or display a "no db configured", "no connection", or "no data" message. Ensure fake data is not auto populated, and even for tests or debug mode, pull from the emulator or show a "no data" message.
3. `flutter analyze` must return zero warnings before committing Dart code.
4. **REVISED 25/08/26 (see DECISIONS.md) — no Terraform for TUCSON.** GCP resources are provisioned via versioned gcloud shell scripts under `infra/`, never typed inline in a terminal and never run ad hoc. Each script must be idempotent (safe to re-run without erroring or duplicating resources) and must not contain secret values. This is a TUCSON-specific exception — do not backport to other repos.
5. `gcloud` commands for resource creation/deletion are fine for TUCSON (see rule 4) as long as they live in a committed script, not typed directly.
6. Never add API keys or secrets to any file. They live in the `.env` and GCP Secret Manager (in prod).
7. Generated files (gen/, lib/src/gen/) and build files are in .gitignore — never commit them.
   Do NOT add real auth early on. wait until all features are tested to be working stable.
10. All GCP resources must have labels (`project=tucson`, `managed_by=gcloud-script`), applied via `--labels` on the provisioning script's create command.
11. Do NOT parallel-run or dual-run old and new implementations of a feature.
    Backward compatibility is for cases where there is genuinely no way around
    it, not a default migration strategy. When a change would otherwise need a
    compatibility period because several surfaces consume the old shape, build
    the **common mechanism those surfaces share** and move them all onto it,
    rather than emitting both shapes and migrating piecemeal.

## Language notes
- Dart: use freezed for all data classes, Riverpod for state management. Use MCP for static analysis

## GCP project
- Project ID: project-tucson (already logged in, you may use Gcloud CLI)
- Default zone: us-central1-a
- Default region: us-central1

## Before finishing any task
1. Run the relevant build/lint check (see rule #1–4 above)
2. Write or update the test for the code you changed
3. `git add -p` to review your own diff before committing
4. Commit with message format: `feat(component): description` or `fix(component): description`
5. Update CURRENT_RELEASE.md with the next task to work on
6. Log into `_dev/session_log.md`

## If you hit an architecture decision the task spec doesn't cover
Stop, write the question to DECISIONS_NEEDED.md, and continue with
the next unblocked task. Do not invent architecture — flag it. At the end, prompt the user with the particular decisions needed.
