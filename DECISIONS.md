# DECISIONS — TUCSON

Resolved architecture/scope decisions, dated. Check here before making an architecture call; if a question has already been answered, use the answer here rather than re-deriving it.

---

## 25/08/26 — No constraint solver; LLM does LETR scheduling directly

**Context:** `AGENTS.md` (pre-existing draft) and `L0_doctrine.md` implied/specified a deterministic-scheduler + LLM split: code enumerates feasible candidates under hard constraints, LLM ranks and explains. The operator's Step 0 kickoff brief stated the opposite: "There is no constraint solver. The LLM does LETR scheduling directly — I want flexibility over rigidity."

**Decision:** No solver. Sonnet 5 performs LETR placement directly. All placement logic sits behind a single `Scheduler` interface so a deterministic or hybrid solver can be slotted in later without touching the graph, MCP adapters, or UI. Correctness is enforced by doctrine (L0), the mandatory diff/reason explanation contract, and the human-approval gate — not by a solver.

**Rejected alternative:** keep the deterministic scheduler (safer against arithmetic errors, but rigid and a larger Step 4 build). Operator explicitly traded reliability-by-construction for flexibility, accepting that occasional arithmetic needs a human catch — mitigated by the explanation contract (§6B, L0_doctrine.md) making every block's reasoning auditable at a glance.

**Files updated:** `AGENTS.md` §2, §4, §8.

---

## 25/08/26 — No Terraform; gcloud commands directly

**Context:** `AGENTS.md`'s hard rules (inherited from the Citadel repo convention) mandated Terraform for all GCP resources, gcloud `create`/`delete` forbidden. `_dev/ARCHITECTURE.md`'s first draft specified a full `infra/` Terraform module tree. Operator explicitly overrode this for TUCSON: "don't use terraform, run gcloud commands directly."

**Decision:** TUCSON infra is provisioned via versioned **gcloud shell scripts** under `infra/`, not Terraform. Scripts must be idempotent (safe to re-run) and never contain inline secret values. This is a TUCSON-specific exception to the Citadel convention — do not backport to Citadel, and do not assume it generalizes to other repos.

**Rejected alternative:** keep Terraform for state tracking / drift detection. Operator judged it overkill for a single-project, single-environment, solo-operator system — reversible if the project's infra footprint grows enough to need drift detection later.

**Files updated:** `AGENTS.md` hard rules, `_dev/ARCHITECTURE.md` §2/§6.

---

## 25/08/26 — Notion workspace scaffold already exists in Notion

**Context:** `DECISIONS_NEEDED.md` #1 flagged that no local `tucson_notion_workspace_scaffold.md` existed and proposed drafting one. Operator clarified the scaffold already exists as an actual Notion page structure (not a local doc) — TUCSON should read it live via the Notion MCP client in Step 2, not have it re-authored as a markdown spec first.

**Decision:** Resolved — no doc to draft. Step 2 reads the existing `Mission Control > MCV6 > TUCSON` Notion structure directly to derive the schema/allowlist, rather than working from a pre-written spec.

**DECISIONS_NEEDED.md #1 closed.**

---

## 25/08/26 — Two-tier model routing (Haiku + Sonnet only); scope-escalation graph replaces fixed intent classifier

**Context:** The original brief specified three tiers (Haiku/Sonnet/Opus) and a graph that routed on a fixed intent classification (`quick_capture` / `reschedule_request` / `status_query` / `plan_day` / `plan_week` / `negotiate_event`). Operator corrected both: only Haiku + Sonnet are needed — no Opus tier, no manual deep re-plan step. And in practice the operator's messages don't classify cleanly into those fixed intents; what actually varies is **scope**: a small change spanning a few hours, escalating to an intraday/48-hour reconciliation, escalating further to a multi-day/multi-week re-plan. The escalation trigger is whether the model detects a conflict or a need for complex re-planning — Haiku handles the small-scope case; anything requiring real reconciliation escalates to Sonnet, which then determines how far the reconciliation has to reach.

**Decision:**
- Drop Opus tier entirely. Sonnet is now also the model for what was previously "Opus manual deep re-plan" — there is no separate heavy tier.
- Replace the fixed-intent router with a **scope-escalation graph**: Haiku triages every message, attempts small-scope (few-hour window) resolution directly, and escalates to Sonnet when it detects a conflict or complexity beyond that window. Sonnet, once escalated, determines the actual reconciliation scope (intraday/48h vs. multi-day/weeks) itself rather than the graph pre-classifying it.
- `quick_capture`, `status_query`, and `undo_request` remain distinct literal-command routes (they aren't scope questions) — only the *scheduling* branch changes from fixed-intent to scope-escalation.

**Rejected alternative:** keep the fixed-intent classifier and add scope as a parameter within `reschedule_request`. Rejected because the operator's actual phrasing doesn't map cleanly to intent categories — scope/conflict-detection is the real branching variable, so it should drive the graph directly rather than being bolted onto an intent label that doesn't fit.

**Files updated:** `AGENTS.md` §3 (model table), §6 (graph shape), §8 (build order — Step 9 Opus removed); `_dev/ARCHITECTURE.md` §4.

---

## 25/08/26 — Stale Citadel-project files in the TUCSON repo

**Context:** `CURRENT_TASK.md`, `PROMPT.md`, `DECISIONS_NEEDED.md`, `_dev/session_log.md`, `_dev/test_status.md` all contained content about a different project (Citadel Exigence/Palisade IAM), not TUCSON. No TUCSON git history existed (`git log` was empty), so this was very likely files copied into the wrong folder during setup, not intentional cross-reference.

**Decision:** Do not move the files out. Keep them as a structural template (turn-workflow format, DoD-checklist style, session-log dating convention) but overwrite their *content* with TUCSON-specific material. Prior Citadel content is fully superseded in this repo — if it's needed again, it lives in the Citadel repo, not here.

---

## 25/08/26 — Companion docs treated as authoritative under their existing names

**Context:** The kickoff brief named three companion docs (`tucson_system_prompt.md`, `tucson_context_pack.md`, `tucson_notion_workspace_scaffold.md`) to be read before design work. The repo already had two matching docs under different names/paths: `tucson_engine/prompts/context_stack/L0_doctrine.md` and `L1_strategy.md`. No file matching the third (Notion workspace scaffold) exists anywhere.

**Decision:** Treat `L0_doctrine.md` / `L1_strategy.md` as the authoritative L0/L1 docs as-is (after the scheduler-decision edit to `AGENTS.md`, which references but does not require editing them). Do not rename or move them — `tucson_engine/prompts/context_stack/` is the correct home for prompt-stack files. The missing Notion workspace scaffold doc is logged in `DECISIONS_NEEDED.md`; it blocks detailed Notion database schema design (Step 3) but not the Step 0 architecture plan.
