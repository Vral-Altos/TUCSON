# TUCSON — Session Handoff

**Written:** 26/08/26. **Purpose:** read this first in a fresh session (new machine, new window, context lost) to get fully oriented without re-deriving anything below. This is a snapshot, not a living doc — for ongoing state, prefer `CURRENT_TASK.md` (may be more current than this file if work continued after it was written) and `_dev/session_log.md` (dated, chronological). For the spec, read `AGENTS.md` in full. For why any architecture decision was made, check `DECISIONS.md` before re-deriving it — it's an append-only log, always check it first.

---

## Update — 26/08/26 19:28

This update supersedes the historical pre-implementation state described below: Step 2's `mcp/` package is built; Notion OAuth and the committed client are live-verified; the refresh-token rotation path leaves exactly one enabled secret version; and raw text payloads are checked by the Notion allowlist. The TUCSON root's Part B has been read: it specifies the future project stores, but only `Sauron Blueprint` currently exists. The only external Step 2 blocker is Calendar's broader-scope re-consent for `list_calendars`.

**Update — 26/08/26 22:44:** Calendar's broader-scope re-consent is complete and Secret Manager holds the new token. `CalendarClient` redeems it and discovers tools, but the hosted server rejects `list_calendars` until project `407875560717` is registered in the Google Workspace Developer Preview Program. This project-level enrollment is now the sole external Step 2 blocker.

**Update — 27/08/26:** The operator confirmed they use a consumer Gmail account and cannot enroll in the Workspace-only Preview. Calendar MCP was replaced with a direct Calendar API v3 adapter, live-verified by listing 16 calendars and completing a bounded event query. `calendar-json.googleapis.com` is enabled through `infra/00_enable_apis.sh`; Calendar MCP is retired through `infra/06_disable_calendar_mcp.sh`. There is no remaining external Step 2 blocker: wire `status_query` next.

**Update — 27/08/26 (later):** Step 2 is complete. The literal `/status` path is live through the committed Calendar API and scoped Notion clients: it reads a bounded 14-day Calendar window, verifies the TUCSON root is reachable, discards raw Notion content, and reports the real empty project-data state until Step 3 provisions `Milestones` and `Project Digest`. Scheduling, capture, and undo remain explicitly unavailable; there is no fallback skeleton response.

---

## 1. What TUCSON is, in one paragraph

A single-user personal scheduling agent: the operator sends a short chat message ("gym moved to 8"), TUCSON proposes a constraint-respecting Google Calendar change, the operator approves with one tap and never audits the arithmetic. Stack: Flutter PWA → Cloud Run (FastAPI + LangGraph, Python) → Google Calendar API v3 + Notion MCP (OAuth) + Firestore (checkpointer/state) + Secret Manager (credentials). No constraint solver — an LLM (Sonnet 5) does scheduling directly, gated by a mandatory diff/reason explanation and a human-approval interrupt before any write. Full detail: `AGENTS.md`.

## 2. Where things stand right now

- **Step 0 (scaffold plan):** approved, done. See `_dev/ARCHITECTURE.md` (frozen design doc — check `CURRENT_TASK.md` for live status, not this doc's own stale status lines).
- **Step 1 (skeleton):** complete and deployed. Cloud Run + LangGraph hello-graph + custom Firestore checkpointer (`BaseCheckpointSaver`) + Firebase Auth, all tested against real infra (no mocks — this repo's convention).
- **Step 2 (read-only Calendar API + Notion MCP):** complete. Both adapters and literal `/status` are verified live.

**Deployed service:** `https://tucson-engine-ejvokr4jba-uc.a.run.app` — `/health` returns 200, `/chat` requires a Firebase ID token (401 without one, confirmed live). No UI exists yet to obtain a real token, so the fully-authenticated round-trip against the deployed service is still unverified — deliberate, known gap, not urgent.

**Git:** `main` branch, HEAD is `aef86e7` ("Step 2 kickoff: operator OAuth setup...") at the time this doc was written, plus this handoff pass's doc updates on top (check `git log` — this file doesn't get updated after commit, the repo does). No PRs/branches — solo repo, commits go straight to main.

## 3. GCP / infra facts (so you don't have to rediscover them)

- **Project:** `project-tucson`, number `407875560717`, account `siddharth.chitikela@gmail.com`.
- **Billing:** linked to "Rv Sauron Generic" (`013BA6-4DC381-53DA60`). Getting here required unlinking `gen-lang-client-0183000690` to clear a project-quota limit on that billing account — operator's call, already done, don't need to revisit.
- **No Terraform.** All infra is versioned, idempotent gcloud shell scripts under `infra/` — a TUCSON-specific exception to the Citadel-repo convention, do not backport or assume it generalizes.
- **Cloud Run service account:** `tucson-engine-run`, least-privilege (`datastore.user`, `secretmanager.secretAccessor`, `secretmanager.secretVersionManager`, `logging.logWriter`, `monitoring.metricWriter`).
- **Firestore:** Native mode, database id literally `"(default)"`. There's a real google-cloud-firestore/google-api-core client library bug around that literal string (percent-encoding mismatch between REST and gRPC transports) — worked around in `tucson_engine/src/tucson_engine/gcp.py`, already fixed, don't need to re-solve.

## 4. Secret Manager — current contents and what's live vs. dead

| Secret | Holds | Status |
|---|---|---|
| `gcp_refresh_token_1` | Calendar OAuth refresh token | **Live, valid.** (Operator-chosen name, not the `tucson-calendar-*` convention used elsewhere — keep it, don't rename.) |
| `tucson-calendar-oauth-client-secret` | Calendar OAuth client secret | Live, valid. |
| `tucson-notion-mcp-refresh-token` | Notion OAuth refresh token | Live; the committed client has redeemed, persisted, and retired superseded versions successfully. |
| `tucson-notion-mcp-client-id` | Notion OAuth client_id (public client, DCR-issued, no secret) | Live; re-created with the current consent run. |

Calendar OAuth client (not secret, safe to note here): `client_id = 407875560717-6ofvjcvi4rmgmfq8m0vlur35dl9ms58p.apps.googleusercontent.com`. Full client JSON lives at `creds/gcp_webclient_1.json` — **gitignored, never committed, never existed in git history.**

## 5. Historical Notion token revocation — resolved

Sequence of events, fully logged in `DECISIONS.md` (26/08/26, "MCP OAuth token lifecycle") and `DECISIONS_NEEDED.md` (#1, reopened):

1. First Notion OAuth run succeeded (`scripts/oauth_setup_notion.py`), authorized against the "Mission Control" workspace, token stored.
2. Before writing `mcp/notion_client.py`, ran throwaway probe scripts (not committed, lived in the scratchpad) against the live server to discover real tool names and the actual TUCSON page ID rather than guessing at them.
3. Notion rotates its refresh token on *every* redemption (single-use). The probe scripts redeemed it several times but only ever captured `access_token` from the response, silently discarding each newly-issued `refresh_token`.
4. A later probe reused the now-stale value from Secret Manager. Notion's reuse-detection treated this as token theft and revoked the entire grant: `invalid_grant: OAuth grant revoked`.

**Resolution:** the operator re-ran the hardened setup script. It writes the DCR client ID and refresh token directly to Secret Manager through stdin and prints no bearer credentials. The committed `NotionClient` completed a root fetch and refresh-token rotation successfully; Secret Manager holds one enabled current token version.

**Do not repeat the mistake.** Never redeem a refresh token ad hoc. `mcp/_oauth_tokens.py` implements synchronous writeback before access-token use and destroys superseded versions; all hosted calls must go through the committed client.

## 6. What was learned from probing (still valid — only the token died, not these facts)

- Notion's official MCP server (`https://mcp.notion.com/mcp`) exposes **28 tools**. The read tools relevant to Step 2 are `notion-search` and `notion-fetch`. (Full list matches the `mcp__claude_ai_Notion__*` tool family available in Claude Code itself — same underlying server, so those deferred tool schemas are a legitimate reference for exact call shapes if useful.)
- Protocol mechanics: `initialize` → server returns an `Mcp-Session-Id` response header → include that header on all subsequent calls. Responses are SSE-framed (`Content-Type: text/event-stream`) even for single-shot JSON-RPC responses — parse the `data:` line, don't expect plain JSON.
- **Notion's edge (Cloudflare, presumably) 403s the literal default `Python-urllib/3.x` User-Agent before any auth logic runs.** Confirmed via curl: identical request 403s with that UA string, 200s with any other (including curl's own default). Any code hitting `mcp.notion.com` needs a normal-looking `User-Agent` header. Already fixed in `scripts/oauth_setup_notion.py`; **remember to set this in `mcp/notion_client.py` too** — easy to forget and get a confusing 403 that looks auth-related but isn't.
- The canonical `resource` parameter Notion's own metadata declares is `https://mcp.notion.com` (no `/mcp` path) — use the value from the fetched protected-resource metadata, don't hardcode a guess.
- **TUCSON's Notion page tree**, found via `notion-search`:
  - `Mission Control` — `bb4f82f15b7a41339fc5b892e74b76eb`
    - `MCV6` — `38d80c8d-827a-8046-ae44-ccaa5b248c37`
      - `TUCSON` — `3c680c8d-827a-8069-915e-f72b3990b121` ← the allowlist root
- The TUCSON root's Part B has now been read. It defines `Milestones`, `Task Inbox`, `Schedule Versions`, `Override Log`, `Learned Preferences`, `Decision Log`, `Session Log`, and generated `Project Digest`; only `Sauron Blueprint` exists at present. The adapter allowlists the root and this child exactly. Raw tool text is also checked for out-of-scope IDs; non-readable ancestor metadata is the sole exception. The Blueprint's external links are blocked, as required.

## 7. Notion OAuth grant is workspace-level, not page-scoped — accept and design around this

Notion's consent UI offered no per-page picker — the OAuth token has read/write reach over the entire "Mission Control" workspace, not just the TUCSON subtree. Operator explicitly accepted this rather than hunting for a narrower grant mechanism. Consequence: **the app-level allowlist in `notion_client.py` is the only enforced scoping boundary, not defense-in-depth on top of a Notion-side limit.** A bug in that allowlist is not "reads a neighboring page" — it's "can read/write anywhere in Mission Control." The Step 2 DoD item "verify the Notion allowlist blocks an out-of-scope page" is load-bearing and must not be skipped or stubbed. Full context: `DECISIONS.md` 25/08/26 "Notion OAuth grant is workspace-level"; `AGENTS.md` §4A.

## 8. The actual next task, in order

1. **Begin Step 3:** provision the scoped Notion project stores, then compile `Milestones` into a nightly `Project Digest`.

## 9. Things NOT to redo / relitigate

These were deliberated and decided — check `DECISIONS.md` for full reasoning before reopening any of them:
- No constraint solver (LLM does LETR directly).
- No Terraform for TUCSON (gcloud scripts only).
- Notion workspace scaffold has no local file — it's read live from Notion.
- Two-tier model routing (Haiku + Sonnet, no Opus) with a scope-escalation graph, not a fixed intent classifier.
- Calendar API v3 is the supported integration for the consumer account; Notion remains on its official hosted MCP server.
- Notion's workspace-level OAuth grant is accepted, not something to keep trying to narrow.
- MCP OAuth token lifecycle pattern (§8.2) — build it as specified, don't redesign around the Secret Manager cost concern again, it's already addressed.

## 10. Companion docs, for depth

- `AGENTS.md` — the spec, read in full before any work.
- `DECISIONS.md` — append-only decision log, dated. Check before any architecture call.
- `DECISIONS_NEEDED.md` — resolved questions and any future architecture decisions that cannot be derived from the spec.
- `CURRENT_TASK.md` — the live status tracker, may be more current than this handoff if work continued after this was written.
- `_dev/session_log.md` — full dated narrative history, most detail, use when you need "what exactly happened and why" for something this handoff summarized.
- `_dev/ARCHITECTURE.md` — the frozen Step 0 design doc plus living architecture additions (like §3A, the token lifecycle pattern) added as real decisions land.
- `_dev/test_status.md` — test coverage tracker.
- `tucson_engine/prompts/context_stack/{L0_doctrine,L1_strategy}.md` — the agent's own system-prompt-equivalent docs (authoritative, referenced by AGENTS.md).
