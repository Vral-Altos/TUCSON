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

## 25/08/26 — MCP transport: official public servers for both Calendar and Notion

**Context:** `DECISIONS_NEEDED.md` #1 (formerly #2) left MCP transport for Calendar/Notion open, noting no trustworthy official server existed for Calendar. Operator instructed: use the official public servers for both.

**What's actually available (verified 25/08/26):**
- **Notion** — hosted remote MCP server at `https://mcp.notion.com/mcp`, Streamable HTTP, OAuth 2.0. Notion is prioritizing this over the local open-source server (`makenotion/notion-mcp-server`) — only the remote one gets active support.
- **Google Calendar** — `https://calendarmcp.googleapis.com/mcp/v1`, part of the Google Workspace **Developer Preview Program**. Exposes `list_events`, `get_event`, `list_calendars`, `suggest_time`, `create_event`, `update_event`, `delete_event`, `respond_to_event`, `search_events` — matches TUCSON's needs directly. Confirmed `project-tucson` already has Developer Preview access: `gcloud services enable calendarmcp.googleapis.com` succeeded cleanly, no allowlist error.

**Neither server supports service-account (machine-to-machine) auth — both are OAuth 2.0 only.** This is fine for TUCSON specifically: single operator, so the model is a **one-time interactive OAuth consent by the operator** (standard "offline access" flow) producing a long-lived refresh token, stored in Secret Manager, which `tucson_engine` then uses to mint short-lived access tokens for every subsequent automated call — no further browser interaction needed after initial setup. This is NOT the same as claiming unattended/service-account access works; it doesn't, and doesn't need to for a single-user system.

**Risk flagged, not blocking:** Calendar MCP is Developer Preview — could change shape or be pulled with less notice than a GA API. Accepted given it's the operator's explicit instruction and access is already confirmed; if it becomes unstable, `mcp/calendar_client.py` sits behind the same module boundary as everything else (`_dev/ARCHITECTURE.md` §3), so swapping to the plain Calendar API v3 client library later is a contained change, not a redesign.

**Action required from operator (cannot be done by the agent):** completing the interactive OAuth consent screen in a browser for both Notion and Google Calendar, to produce the initial refresh tokens. Everything downstream (client code, Secret Manager storage, allowlist enforcement) proceeds once those exist.

**DECISIONS_NEEDED.md #1 closed.**

---

## 25/08/26 — Notion OAuth grant is workspace-level, not page-scoped; allowlist is the sole enforcement boundary

**Context:** `AGENTS.md` §4A and the MCP transport decision above assumed a two-layer Notion boundary: Notion's own page-sharing picker limits what the OAuth token can see, plus an app-level allowlist as defense-in-depth. Operator ran the Notion OAuth consent flow (`scripts/oauth_setup_notion.py`, against the real `mcp.notion.com` DCR/PKCE flow) and reported the consent UI only offered a workspace-level grant ("Mission Control") — no per-page picker. Operator accepted this ("that's ok though").

**Decision:** The Notion MCP token has read/write reach over the entire "Mission Control" workspace, not just `Mission Control > MCV6 > TUCSON`. The app-level allowlist (page/database ID allowlist enforced in the Notion tool-adapter layer, Step 2) is now the **only** enforced scoping boundary — not defense-in-depth on top of a Notion-side limit. This raises the bar on that allowlist: a bug there is not "TUCSON reads a neighboring page it shouldn't," it's "TUCSON can read/write anywhere in Mission Control." The Step 2 test verifying the allowlist blocks an out-of-scope page (`_dev/test_status.md`) is now load-bearing, not a nice-to-have.

**Rejected alternative:** re-run consent looking for a narrower grant option, or build a separate internal-integration-per-page setup instead of the hosted MCP server. Operator judged the app-level allowlist sufficient and didn't want to burn more setup time on this — consistent with BAC's evidence-over-activity bias, but flagging here so the allowlist test gets real scrutiny in Step 2, not a token pass.

**Files updated:** none yet — `AGENTS.md` §4A should get a one-line correction next time it's touched to stop implying Notion-side scoping exists.

---

## 26/08/26 — MCP OAuth token lifecycle: synchronous write-back on rotation, immediate old-version cleanup

**Context:** While probing the live Notion MCP server (to confirm tool names and find the real `Mission Control > MCV6 > TUCSON` page ID before writing `notion_client.py`), several ad hoc scripts redeemed the stored refresh token for an access token but only captured `access_token` from the response, discarding the `refresh_token` field. Notion rotates its refresh token on every redemption (Calendar's does not — confirmed by testing both). Reusing the now-stale value on a later probe triggered Notion's reuse-detection and **revoked the entire grant**: `invalid_grant: OAuth grant revoked`. `tucson-notion-mcp-refresh-token` in Secret Manager is now dead; operator must re-run `scripts/oauth_setup_notion.py` (see DECISIONS_NEEDED.md #1, reopened).

Operator then asked why not just store the client secret and mint tokens from that — clarified: a client secret cannot mint a *refresh* token on its own (no `client_credentials`/service-account grant is supported by either server — see 25/08/26 "MCP transport" entry); it can only redeem an *existing* refresh token for an access token. The refresh token itself has no substitute source other than a human consent click, so it's the one value that must survive Cloud Run's scale-to-zero cold starts.

Operator also flagged Secret Manager write cost as a concern given writing on every rotation.

**Decision:** `mcp/_oauth_tokens.py` (shared by both clients) implements:
1. Read refresh token from Secret Manager on cold start / when the cached access token is expired or absent.
2. Redeem for an access token.
3. If the response contains a new `refresh_token`, write it as a new Secret Manager version **synchronously, immediately, before using the access token for anything** — never deferred/batched (a non-graceful Cloud Run teardown between caching and flushing would lose the token permanently, reproducing the exact failure above).
4. Destroy the previous secret version right after the new one is live, so the secret holds ~1 active version at all times.
5. Cache the access token in memory for the process lifetime; only repeat 1–4 on expiry/cold start.

This keeps write frequency bounded by the access token's 8h lifetime × cold-start frequency (not request volume) and keeps active-version count near-constant, both of which keep this inside Secret Manager's free tier for single-operator usage — addressing the cost concern without accepting the token-loss risk of deferring writes.

**Rejected alternative:** cache the rotated refresh token in memory and flush to Secret Manager periodically or on shutdown, to reduce write count. Rejected — Cloud Run gives no strong guarantee of a clean shutdown window on a scale-to-zero instance, and the cost of losing the token (full manual re-auth) vastly exceeds the cost of a synchronous write (fractions of a cent, low frequency).

**Files updated:** `_dev/ARCHITECTURE.md` §3A (new), repo layout (`mcp/_oauth_tokens.py` added).

---

## 26/08/26 — Google Calendar MCP uses `/mcp/v1`, and Step 2 needs broader OAuth scopes than the original setup

**Context:** The earlier Step 2 notes and handoff material treated the Google Calendar MCP endpoint as `https://calendarmcp.googleapis.com/mcp`, and `scripts/oauth_setup_calendar.py` only requested `https://www.googleapis.com/auth/calendar.events`, based on the earlier assumption that event-level write access covered the needed tools. On Wednesday, August 26, 2026, live probing and current Google documentation showed two things:

- Google now publishes the Calendar MCP endpoint as `https://calendarmcp.googleapis.com/mcp/v1` (`Supported products | Google Cloud MCP servers`, last updated August 24, 2026).
- Google documents the minimum scope set for read + write Calendar MCP usage as `calendar.readonly`, `calendar.events`, and `calendar.calendars` (`Google Calendar connector overview`, last updated August 18, 2026). Live probing confirmed the old token is underscoped: `list_calendars` returns `403 Request had insufficient authentication scopes.` under the existing `calendar.events`-only grant.

**Decision:** TUCSON's Calendar MCP client targets `https://calendarmcp.googleapis.com/mcp/v1`, not `/mcp`. `scripts/oauth_setup_calendar.py` now requests the broader documented scope set (`calendar.readonly`, `calendar.events`, `calendar.calendars`) instead of only `calendar.events`. The existing token in `gcp_refresh_token_1` remains usable for some event-level calls, but it is not sufficient to declare Step 2 Calendar read-only support complete. The operator must re-consent Calendar once more with the updated scope set before `list_calendars` can be considered verified.

**Rejected alternative:** silently narrow the Step 2 client to avoid `list_calendars` and keep the old scope. Rejected because `AGENTS.md` and the Step 2 task both explicitly include `list_calendars`, and hiding the scope gap would only defer a real integration failure into later scheduling/status work.

**Files updated:** `scripts/oauth_setup_calendar.py`, `CURRENT_TASK.md`, `DECISIONS_NEEDED.md`.

---

## 27/08/26 — Use direct Google Calendar API v3 for the consumer account

**Context:** The Calendar MCP Preview server accepted the OAuth grant but rejected tool execution because the Google Cloud project must be enrolled in the Google Workspace Developer Preview Program. The operator uses a consumer Gmail account and has no Workspace tenancy, so that enrollment path is unavailable. The OAuth token itself successfully refreshes and has the Calendar API permissions needed by TUCSON.

**Decision:** Replace the Calendar MCP transport with direct Google Calendar API v3 calls behind the existing `mcp/calendar_client.py` module boundary. Keep Notion on its official hosted MCP server. Enable `calendar-json.googleapis.com` in `infra/00_enable_apis.sh` and retire the unused preview service through the idempotent `infra/06_disable_calendar_mcp.sh`. The direct adapter preserves the graph-facing read operations (`list_calendars`, `list_events`, `get_event`, `search_events`); future writes remain reachable only through `commit_calendar` after the existing approval interrupt.

**Verification:** The committed adapter refreshed the Secret Manager credential, listed 16 calendars, and completed a bounded event query. No calendar data was printed or committed.

**Rejected alternative:** wait for or purchase a Workspace/Preview enrollment solely to use the hosted MCP service. Rejected because Calendar API v3 is a stable, supported direct API for the operator's existing account and the adapter boundary contains the implementation change.

**Files updated:** `mcp/calendar_client.py`, `infra/00_enable_apis.sh`, `infra/06_disable_calendar_mcp.sh`, `scripts/oauth_setup_calendar.py`.

---

## 26/08/26 — Notion OAuth setup persists credentials directly, and the runtime manages Secret Manager versions

**Context:** A second Notion consent result was copied into a temporary local file and parsed into Secret Manager. The resulting refresh token was rejected by Notion as `invalid_grant: Invalid token format`; its structural shape also differed from the valid Notion token format. Copying bearer credentials through terminal output, chat, or temporary files is both fragile and unnecessary.

**Decision:** `scripts/oauth_setup_notion.py` writes its new DCR `client_id` and `refresh_token` directly to their existing Secret Manager secrets through `gcloud ... --data-file=-`, with the credential passed only on subprocess stdin. It prints secret-version metadata only. The user must re-run this hardened script once to establish a valid Notion grant. Separately, `infra/01_iam.sh` grants the Cloud Run runtime `roles/secretmanager.secretVersionManager`, which supplies the add/list/destroy permissions the existing rotation-safe token provider needs; this version-scoped role is narrower than a broad secret-admin role.

**Rejected alternative:** manually paste the credentials into a shell command or a disposable file. Rejected because it already produced an invalid refresh token and unnecessarily exposes bearer credentials.

**Files updated:** `scripts/oauth_setup_notion.py`, `infra/01_iam.sh`, `tucson_engine/tests/test_oauth_setup_notion.py`.

---

## 26/08/26 — Notion raw tool text is part of the allowlist boundary

**Context:** Live retrieval of the TUCSON root showed that `notion-fetch` can return XML-like text rather than structured JSON. The initial response-ID scanner only inspected dictionary ID fields, so a page ID embedded in raw tool text could have bypassed the adapter boundary. Notion also embeds ancestor page URLs inside an `<ancestor-path>` metadata block; those parents are not fetched or readable content.

**Decision:** Scan every raw MCP text payload for Notion IDs and reject any that are not explicitly allowlisted. Exclude only `<ancestor-path>` metadata from this response scan; parent pages remain forbidden request targets. The initial exact allowlist contains the TUCSON root and its one existing child, `Sauron Blueprint`. A live fetch of that child was rejected because it links to external workspace pages, proving the adapter fails closed instead of exposing linked content.

**Rejected alternative:** allow the TUCSON root to imply any descendant, or allow parent IDs to make root fetches succeed. Both would let the client fetch pages outside the explicit boundary, violating AGENTS.md §4A.

**Files updated:** `tucson_engine/src/tucson_engine/mcp/notion_client.py`, `tucson_engine/tests/test_notion_allowlist.py`.

---

## 25/08/26 — Stale Citadel-project files in the TUCSON repo

**Context:** `CURRENT_TASK.md`, `PROMPT.md`, `DECISIONS_NEEDED.md`, `_dev/session_log.md`, `_dev/test_status.md` all contained content about a different project (Citadel Exigence/Palisade IAM), not TUCSON. No TUCSON git history existed (`git log` was empty), so this was very likely files copied into the wrong folder during setup, not intentional cross-reference.

**Decision:** Do not move the files out. Keep them as a structural template (turn-workflow format, DoD-checklist style, session-log dating convention) but overwrite their *content* with TUCSON-specific material. Prior Citadel content is fully superseded in this repo — if it's needed again, it lives in the Citadel repo, not here.

---

## 25/08/26 — Companion docs treated as authoritative under their existing names

**Context:** The kickoff brief named three companion docs (`tucson_system_prompt.md`, `tucson_context_pack.md`, `tucson_notion_workspace_scaffold.md`) to be read before design work. The repo already had two matching docs under different names/paths: `tucson_engine/prompts/context_stack/L0_doctrine.md` and `L1_strategy.md`. No file matching the third (Notion workspace scaffold) exists anywhere.

**Decision:** Treat `L0_doctrine.md` / `L1_strategy.md` as the authoritative L0/L1 docs as-is (after the scheduler-decision edit to `AGENTS.md`, which references but does not require editing them). Do not rename or move them — `tucson_engine/prompts/context_stack/` is the correct home for prompt-stack files. The missing Notion workspace scaffold doc is logged in `DECISIONS_NEEDED.md`; it blocks detailed Notion database schema design (Step 3) but not the Step 0 architecture plan.
