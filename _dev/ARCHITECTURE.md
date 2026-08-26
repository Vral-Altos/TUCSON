# TUCSON — Architecture (Step 0 Scaffold Plan)

Status: **APPROVED (25/08/26) and largely built.** This doc is the frozen Step 0 plan — for live state (what's actually done, deployed, and next) see `CURRENT_TASK.md` and `_dev/session_log.md`, or `HANDOFF.md` at repo root for a full session-transition snapshot. Step 1 (skeleton: Cloud Run + LangGraph + Firestore checkpointer + Firebase Auth) is complete and deployed. Step 2 (read-only Calendar + Notion MCP) is in progress: Notion is verified live, including rotation-safe secret cleanup and raw-payload allowlist enforcement; Calendar OAuth and transport are verified, but Google Workspace Developer Preview project enrollment is still required for hosted tool calls.

Read alongside: `AGENTS.md` (spec), `DECISIONS.md` (all dated entries — this is the append-only decision log, check it before making any architecture call), `DECISIONS_NEEDED.md` (open items, if any).

---

## 1. GCP / Firebase setup — answering "where do things go"

**Project:** `project-tucson` (number `407875560717`), account `siddharth.chitikela@gmail.com`. Already exists; already has Firebase's core APIs enabled (`firebase.googleapis.com`, `firestore.googleapis.com`, `identitytoolkit.googleapis.com`, `fcm.googleapis.com`) — Firebase has already been added to this project via console or a prior session. **Not yet enabled:** `run.googleapis.com`, `secretmanager.googleapis.com`, `cloudscheduler.googleapis.com`, `artifactregistry.googleapis.com`, `cloudbuild.googleapis.com`. Enabling these is a Step 1 action via `infra/00_enable_apis.sh` (§2 below), not done during planning.

**One Firebase project, one GCP project.** Single user, single environment — no dev/staging/prod split. If that changes later it's a new decision, not assumed now.

**Where to run `flutterfire configure` / `firebase init`:** from `tucson_app/`, targeting `project-tucson`, once Step 1 reaches the auth wiring. Not run yet.

**Firebase Auth:** email/password or Google sign-in restricted to the single operator email (`siddharth.chitikela@gmail.com`) via a Firestore-backed allowlist checked in the Cloud Run request middleware — Firebase Auth alone doesn't restrict signups to one user, so this check is mandatory, not optional, or anyone can register.

---

## 2. Repo layout

```
TUCSON/                                  (this repo — monorepo, matches Citadel convention)
├── AGENTS.md  CURRENT_TASK.md  DECISIONS.md  DECISIONS_NEEDED.md  PROMPT.md
├── _dev/
│   ├── ARCHITECTURE.md                  (this file)
│   ├── session_log.md
│   ├── test_status.md
│   └── features/NN-MM-slug.md           (per-feature specs, created as needed)
│
├── tucson_engine/                       (Python — LangGraph agent, Cloud Run service)
│   ├── pyproject.toml
│   ├── Dockerfile
│   ├── src/tucson_engine/
│   │   ├── main.py                      FastAPI app — Cloud Run entrypoint, mounts /chat, /health
│   │   ├── config.py                    env/settings (project ID, model IDs, cost ceiling)
│   │   ├── auth/
│   │   │   └── firebase.py              ID-token verification + single-operator allowlist check
│   │   ├── graph/
│   │   │   ├── build.py                 assembles the StateGraph (§4 below)
│   │   │   ├── state.py                 TypedDict/pydantic graph state schema
│   │   │   └── nodes/                   one module per node: ingest, triage,
│   │   │       ...                      load_context, sonnet_reconcile, rank_explain,
│   │   │                                propose, commit_calendar, log_decision,
│   │   │                                resolve_target_version, etc.
│   │   ├── checkpointer/
│   │   │   └── firestore_checkpointer.py   custom BaseCheckpointSaver impl (Step 1)
│   │   ├── scheduler/
│   │   │   ├── interface.py             `Scheduler` ABC — propose_candidates(state) -> [Candidate]
│   │   │   └── llm_scheduler.py         Sonnet-5-driven LETR implementation (Step 4;
│   │   │                                 the only implementation of the interface for v1 —
│   │   │                                 no solver, see DECISIONS.md 25/08/26)
│   │   ├── mcp/
│   │   │   ├── calendar_client.py       Google Calendar tool client (official MCP server —
│   │   │   │                            DECISIONS.md 25/08/26 "MCP transport")
│   │   │   ├── notion_client.py         Notion tool client + allowlist enforcement (§4A, AGENTS.md;
│   │   │   │                            DECISIONS.md 25/08/26 "MCP transport" + "Notion OAuth
│   │   │   │                            grant is workspace-level")
│   │   │   └── _oauth_tokens.py         shared refresh-token lifecycle — see §3A below
│   │   ├── models/
│   │   │   └── router.py                model-tier selection (haiku/sonnet only) per node
│   │   ├── prompts/
│   │   │   └── context_stack/           EXISTING — L0_doctrine.md, L1_strategy.md.
│   │   │                                 Notion workspace schema is read live from the
│   │   │                                 existing Notion page tree in Step 2, not a local doc.
│   │   ├── cost/
│   │   │   └── ledger.py                per-turn token/cost logging to Firestore
│   │   └── versioning/
│   │       └── store.py                 calendar snapshot + rollback (Step 7)
│   └── tests/
│       ├── test_checkpointer.py
│       ├── test_notion_allowlist.py
│       ├── test_scheduler_fixtures.py   tier-5 rejection, conditional tier-4, shift-day,
│       │                                 contiguity, early-sleep caffeine degradation
│       └── test_commit_idempotency.py
│
├── tucson_app/                          (Flutter — EXISTING default scaffold, untouched beyond
│   │                                      `flutter create`. Real structure added at Step 8.)
│   └── lib/
│       ├── main.dart
│       ├── features/                    chat/, diff_card/, day_timeline/, week_strip/,
│       │                                 quick_capture/  (Step 8 — freezed + Riverpod)
│       └── core/                        api client, auth, theming
│
└── infra/                               (gcloud shell scripts — no Terraform, see DECISIONS.md
    │                                      25/08/26. Idempotent, versioned, no inline secrets.)
    ├── 00_enable_apis.sh                 run/secretmanager/cloudscheduler/artifactregistry/
    │                                      cloudbuild — `gcloud services enable`, safe to re-run
    ├── 01_iam.sh                         Cloud Run service account + least-privilege bindings
    ├── 02_secrets.sh                     `gcloud secrets create` (no-op if exists); values added
    │                                      separately via `gcloud secrets versions add`, never
    │                                      committed
    ├── 03_firestore_indexes.sh           composite indexes (Firestore Native mode already
    │                                      exists on project-tucson via Firebase — not recreated)
    ├── 04_cloud_scheduler.sh             nightly digest job only — no re-plan job
    ├── 05_deploy_cloud_run.sh            `gcloud run deploy tucson-engine ...`, min-instances=0,
    │                                      max-instances capped low, labels applied via --labels
    └── lib/common.sh                     shared vars (PROJECT_ID=project-tucson, REGION=
                                            us-central1), sourced by every numbered script

Scripts are numbered for read/run order but each checks current state before acting (idempotent) — running `05` alone after a fresh clone should fail loudly if `00`–`02` haven't run, not silently half-provision.

**Why one `infra/` at repo root, not per-package:** single environment, single GCP project — no benefit to splitting per package, and splitting would let Cloud Run config and Firestore indexes drift out of sync (both are read by `tucson_engine`).

---

## 3. Module boundaries — the rule each one enforces

| Module | Owns | Must never |
|---|---|---|
| `graph/` | Node wiring, control flow, the interrupt | Contain scheduling logic or MCP calls directly — calls `scheduler/` and `mcp/` |
| `scheduler/` | LETR placement, candidate generation/ranking | Touch Firestore, MCP, or the graph state directly — takes/returns plain data (Candidate, Constraint) so a future solver can implement the same `interface.py` |
| `mcp/` | Calendar + Notion I/O, Notion allowlist enforcement | Be called from anywhere except `graph/nodes/` — no direct scheduler→MCP calls |
| `checkpointer/` | LangGraph state persistence | Know about scheduling or calendar semantics — it's a generic `BaseCheckpointSaver` |
| `versioning/` | Calendar snapshots, rollback | Be reachable from anywhere but `commit_calendar`/`log_decision` nodes and the explicit rollback intent route |
| `cost/` | Token/cost logging | Block a request on write failure — cost logging is best-effort, never gates a user-facing response |

This mirrors AGENTS.md §4's requirement that scheduling logic sit behind `Scheduler` and never leak into graph nodes, and Behaviour 4 (approval gates every write) by making `commit_calendar` the only caller of any Calendar-writing MCP method.

### 3A. MCP OAuth token lifecycle (added 26/08/26, see DECISIONS.md)

Both MCP servers are OAuth-only (no service-account grant) — see DECISIONS.md 25/08/26 "MCP transport". `mcp/calendar_client.py` and `mcp/notion_client.py` both need a live access token per call, minted from a durable refresh token. This is trickier than typical because:

- **Cloud Run is scale-to-zero** (`min-instances=0`) — nothing survives in memory between cold starts, so the refresh token has to be re-read from Secret Manager on every cold start, not cached process-lifetime-only from setup.
- **Notion rotates its refresh token on every redemption** (Calendar's does not). A discovered-the-hard-way bug: an ad hoc probe script redeemed the Notion refresh token multiple times without persisting the newly-issued token each time; reusing the now-stale value on a later call triggered Notion's reuse-detection and **revoked the entire grant** (`invalid_grant: OAuth grant revoked`). This is why the pattern below is not optional.

**Required pattern, shared by both clients via `mcp/_oauth_tokens.py`:**
1. Read the current refresh token from Secret Manager (`gcp_refresh_token_1` for Calendar, `tucson-notion-mcp-refresh-token` for Notion).
2. Redeem it at the token endpoint for an access token.
3. **If the response includes a new `refresh_token` value, write it as a new Secret Manager version synchronously, before doing anything else with the access token** — not deferred, not batched, not cached-then-flushed-later (a non-graceful Cloud Run teardown between "cache" and "flush" loses the token permanently, same failure as above).
4. Destroy the previous secret version immediately after the new one is confirmed live, so the secret holds ~1 active version at all times — keeps this inside Secret Manager's free tier for a single-operator usage pattern (a few redemptions/day, bounded by the 8h access-token lifetime and cold-start frequency, not by request volume) rather than accumulating a billed version per rotation.
5. Cache the access token in memory for the life of the process; only repeat steps 1–4 when it's expired or absent (cold start).

This is generic OAuth-client logic, not Calendar- or Notion-specific — hence one shared module rather than duplicating it in both clients.

`tucson-engine-run` therefore needs `roles/secretmanager.secretVersionManager` as well as `roles/secretmanager.secretAccessor`; `infra/01_iam.sh` applies both. The Notion adapter scans raw tool text for page IDs in addition to structured fields, excluding only Notion's non-readable `<ancestor-path>` metadata, so the application allowlist remains the hard subtree boundary even for text-form responses.

---

## 4. LangGraph node graph

**REVISED 25/08/26 (see DECISIONS.md) — no Opus, and no fixed intent classifier.** The operator's messages don't sort cleanly into intent categories; what varies is *scope*. Haiku triages every message: literal commands (`quick_capture`, `status_query`, `undo_request`) route directly; anything schedule-affecting gets a small-scope resolution attempt against the immediate few-hour window, and escalates to Sonnet when Haiku detects a conflict or complexity beyond that window (a Tier-1 event touched beyond the window, a cascading deadline/milestone effect, or more than one other block needing to move). Sonnet, once escalated, determines the actual reconciliation scope itself — intraday/48h vs. multi-day/multi-week — rather than the graph pre-classifying it. Matches `AGENTS.md` §6 exactly; restated here as the module-to-node map:

```
ingest
  → triage (Haiku — models/router.py picks tier; parses message, checks L3
             calendar window for the immediate few-hour scope)
  → route:
      quick_capture → notion_client.append_inbox → confirm → END
      status_query  → load_context → answer → END
      undo_request  → versioning.store.resolve_target → propose (as a revert diff)
      small_scope   → propose          (Haiku-authored diff — no conflict detected
                                         within the few-hour window; still goes
                                         through the full diff/reason contract)
      escalate      → load_context → sonnet_reconcile (Sonnet — llm_scheduler.
                                       propose_candidates; determines intraday/48h
                                       vs. multi-day/weeks scope itself)
                     → rank_explain → propose
  → propose → INTERRUPT (human approval)
      → approved → commit_calendar (versioning.snapshot → mcp.calendar_client.write
                    → idempotency check via cost/ledger + versioning key)
                 → log_decision (Notion decision log + override-learning check)
                 → END
      → rejected/edited → log_decision (records override) → back to propose or END
```

**Why escalate rather than misjudge:** a wrongly-escalated small change costs one extra Sonnet call (a few cents); a wrongly-resolved conflict costs operator trust in a proposal they were meant to approve without auditing. Bias `triage` toward escalation when uncertain.

**`load_context` assembly (cache_control breakpoints, per the cost-discipline rule):**
```
[cached, breakpoint 1] L0 doctrine (L0_doctrine.md, static)
[cached, breakpoint 2] L1 strategy (L1_strategy.md, refreshed daily from Notion)
[cached, breakpoint 3] L5 learned preferences (Firestore, refreshed on distillation)
[cached, breakpoint 4] L2 project digest (Firestore, refreshed nightly by the digest job)
[fresh] L3 calendar window (±14 days, fetched per turn via mcp/calendar_client)
[fresh] L4 conversation tail / episodic log
```
Node `load_context` is the only place that assembles this — no other node touches L0–L5 sources directly.

---

## 5. Firestore data model (collections, high level — full schema is a Step 1/3 task, not Step 0)

| Collection | Written by | Purpose |
|---|---|---|
| `checkpoints/{thread_id}/...` | `checkpointer/` | LangGraph state (custom `BaseCheckpointSaver`) |
| `calendar_versions/{version_id}` | `versioning/store.py` | Pre-commit snapshots, ≥20 retained + full current episode |
| `decision_log/{decision_id}` | graph `log_decision` node | Every commit and rejection, with reason |
| `override_log/{override_id}` | graph `log_decision` node | Manual edits / rejections, rationale, distillation status |
| `learned_preferences/{rule_id}` | weekly distillation job | Confirmed rules injected into L5 cache block |
| `project_digest/current` | nightly Cloud Scheduler job | Compiled L2 digest (never raw Notion pages) |
| `cost_ledger/{turn_id}` | `cost/ledger.py` | Per-turn token/cost, aggregated for the UI's monthly total |
| `allowed_operators/{uid}` | manual (one doc) | The single-operator auth allowlist |

Firestore Native mode already exists on `project-tucson` (Firebase enabled it) — `infra/03_firestore_indexes.sh` adds composite indexes only, does not (re)create the database.

---

## 6. gcloud provisioning notes

- **No Terraform for TUCSON** (see DECISIONS.md 25/08/26) — everything in §2's `infra/` tree is a gcloud shell script, idempotent, versioned, no inline secrets.
- **Region:** `us-central1` (matches `AGENTS.md`'s existing GCP defaults).
- **Cloud Run:** `min-instances=0` (scale-to-zero, hard requirement), `max-instances` capped low (e.g. 2 — single user, no need for concurrency headroom, caps runaway cost).
- **No Cloud SQL, no BigQuery, no always-on compute** — enforced by simply never writing those resources into any script; flagged here as a repo-level invariant to check on every `infra/` change.
- **Secret values** are never in a committed script — `02_secrets.sh` runs `gcloud secrets create` (metadata only, no-op if it exists); values are added separately via `gcloud secrets versions add`, run manually and never logged.
- **Labels:** every `gcloud ... create`/`deploy` command in `infra/` passes `--labels=project=tucson,managed_by=gcloud-script`, per the hard labeling rule.
- **Idempotency pattern:** each script checks current state first (`gcloud ... describe` / `list` / `--format` grep) and skips or updates rather than erroring on "already exists" — this is what makes re-running the whole `infra/` tree after a fresh clone safe.

---

## 7. What Step 0 does *not* decide (deferred, tracked in DECISIONS_NEEDED.md)

- MCP transport specifics for Calendar/Notion (#1) — resolved when Step 2 actually wires the clients.

---

## Approval checklist

- [ ] Repo layout (§2) approved
- [ ] Module boundary rules (§3) approved
- [ ] Node graph / cache breakpoint structure (§4) approved
- [ ] Firestore collection list (§5) approved as a starting point (schema detail deferred)
- [ ] gcloud provisioning approach and defaults (§6) approved
- [ ] Proceed to Step 1 (Skeleton)
