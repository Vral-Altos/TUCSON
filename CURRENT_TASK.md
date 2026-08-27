Note: this file previously held unrelated Citadel Exigence/Palisade task tracking, copied into this repo by mistake (see DECISIONS.md, 25/08/26). Reset for TUCSON.

---

# CURRENT TASK

## Release · Feature · Task
**Step 1 — Skeleton. COMPLETE (25/08/26).** Cloud Run + LangGraph hello-graph + custom Firestore checkpointer + Firebase Auth, deploy loop proven end-to-end.
**Step 2 — Read-only Calendar API + Notion MCP. COMPLETE (27/08/26).** Shared OAuth token management, Calendar API v3 client, scoped Notion MCP client, and literal `/status` graph path are implemented and live-verified.

## Status
- `tucson_engine/` built: FastAPI app, `FirestoreSaver` (custom `BaseCheckpointSaver`, sync+async), hello-graph, Firebase ID-token auth + single-operator Firestore allowlist gate.
- Deployed live: `https://tucson-engine-ejvokr4jba-uc.a.run.app`. `/health` → 200; `/chat` without a token → 401 (auth gate confirmed live); local end-to-end run (fresh graph instance per turn, same thread_id) proved state persists via Firestore, not memory.
- 8/8 tests passing against real Firestore on `project-tucson` (no mocks). Caught and fixed 3 real bugs — see `_dev/test_status.md` and `tucson_engine/src/tucson_engine/gcp.py` docstring.
- Infra: `project-tucson` had no billing account linked — operator chose `Rv Sauron Generic`, which was at its project quota, so `gen-lang-client-0183000690` was unlinked (operator's choice) to make room. APIs enabled, `tucson-engine-run` service account created with least-privilege roles, all via `infra/00_enable_apis.sh` / `01_iam.sh` / `05_deploy_cloud_run.sh` (no Terraform, per DECISIONS.md).
- **Known gap, deliberate:** the deployed `/chat` endpoint's authenticated path (real Firebase ID token → graph invocation on Cloud Run, using the `tucson-engine-run` service account rather than my owner credentials) is unverified live — no Firebase Auth sign-in provider configured yet and no UI to obtain a real token. Local tests used owner credentials, not the service account's `roles/datastore.user` binding. Close out once Step 2 or Step 8 has a real way to sign in.

## Definition of done — Step 1
- [x] Cloud Run + LangGraph hello-graph + custom Firestore checkpointer + Firebase Auth
- [x] Deploy loop proven end-to-end (source → Cloud Build → Cloud Run, live URL responding)
- [x] Firestore checkpointer conformance tests passing against real Firestore
- [ ] Full authenticated round-trip against the deployed service (deferred — see gap above)

## Status — Step 2
- **Calendar API v3 is live-verified for the consumer account.** The hosted Calendar MCP Preview service is incompatible with the operator's non-Workspace account, so the operator approved a direct Calendar API v3 adapter. Through committed `CalendarClient` code, it lists 16 calendars and completes a bounded event query with the current refresh-token secret. `calendar-json.googleapis.com` is enabled through `infra/00_enable_apis.sh`; the unsupported `calendarmcp.googleapis.com` service is disabled by `infra/06_disable_calendar_mcp.sh`.
- **Notion OAuth and client are live-verified.** The hardened setup script persisted a valid new DCR grant. Through committed `NotionClient` code, `tools/list` returns all 28 tools, `notion-fetch` retrieves the TUCSON root, and the first refresh-token redemption persisted a replacement then destroyed every superseded secret version, leaving exactly one enabled version. Do not copy credentials into chat or a file; use the setup script only.
- **OAuth runtime IAM is complete.** `infra/01_iam.sh` now grants `tucson-engine-run` `roles/secretmanager.secretVersionManager` in addition to its existing accessor binding. This is required for `_oauth_tokens.py` to persist a rotated token then destroy old versions on Cloud Run, and it has been applied live.
- **Notion allowlist is exercised live and fails closed.** Raw MCP text is scanned for page IDs, except Notion's non-readable `<ancestor-path>` metadata. The exact allowlist contains the TUCSON root and its existing `Sauron Blueprint` child. Fetching that child is correctly rejected because its content links to four external workspace pages. This is the expected safe behavior; parent pages remain forbidden fetch targets.
- **Part B schema is now known.** The root page specifies `Milestones`, `Task Inbox`, `Schedule Versions`, `Override Log`, `Learned Preferences`, `Decision Log`, `Session Log`, and generated `Project Digest`; only `Sauron Blueprint` currently exists. The databases/pages needed for project-status data have not yet been created, so Notion returns a real empty state until Step 3 provisions and populates them.
- **Notion grant is workspace-level, not page-scoped** (Notion's consent UI had no per-page picker) — the app-level allowlist is the sole enforcement boundary, not defense-in-depth. See DECISIONS.md 25/08/26. The Step 2 allowlist test is load-bearing.
- **Implementation now exists.** Added `tucson_engine/src/tucson_engine/mcp/` with:
  - `_oauth_tokens.py` — shared refresh-token lifecycle using Secret Manager REST + ADC: read current refresh token, redeem, synchronously persist any rotated refresh token, destroy superseded versions, cache the access token in memory.
  - `_streamable_http.py` — minimal MCP-over-HTTP transport for Notion's SSE-framed responses with optional `Mcp-Session-Id` echoing.
  - `calendar_client.py` — wrappers for `list_events`, `get_event`, `list_calendars`, and `search_events`.
  - `notion_client.py` — wrappers for `notion-fetch` / `notion-search`, plus a conservative TUCSON allowlist boundary that blocks out-of-scope requests before network I/O and rejects out-of-scope identifiers in responses.
- **Real integration facts:** Calendar API v3 provides calendar-list and events resources through a stable REST interface; `CalendarClient` preserves the graph-facing operations `list_calendars`, `list_events`, `get_event`, and `search_events`. Notion MCP exposes 28 tools; its read tools are `notion-search` and `notion-fetch`, responses can be SSE-framed, and the transport handles optional sessions. TUCSON root ID is `3c680c8d-827a-8069-915e-f72b3990b121`; only nested `Sauron Blueprint` (`3c680c8d-827a-8078-a1b9-fafda657d6b8`) exists. Part B has been read and defines the future Notion stores.
- **`/status` is live end-to-end.** Its Step 2 graph routes the literal command through a bounded 14-day Calendar read and a scoped Notion-root reachability check, then answers with live calendar items and the explicit project-data empty state. It discards raw Notion content and performs no writes. Other messages report that scheduling, capture, and undo are not built yet; they are not sent through the former skeleton greeting.
- `creds/gcp_webclient_1.json` (OAuth web client) and `.env` are gitignored — added `.gitignore` this session.
- **Verification:** inside `tucson_engine/.venv`, `python -m pytest` passes `19/19`, including OAuth rotation/setup, Notion raw-payload allowlist coverage, and status graph routing. A live `/status` invocation through committed Calendar and Notion clients completed without exposing source content.

## Next task
1. Begin Step 3: provision the scoped Notion project stores and build the nightly L2 digest job from `Milestones` into `Project Digest`.
