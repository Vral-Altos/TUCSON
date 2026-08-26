Note: this file previously held unrelated Citadel Exigence/Palisade task tracking, copied into this repo by mistake (see DECISIONS.md, 25/08/26). Reset for TUCSON.

---

# CURRENT TASK

## Release · Feature · Task
**Step 1 — Skeleton. COMPLETE (25/08/26).** Cloud Run + LangGraph hello-graph + custom Firestore checkpointer + Firebase Auth, deploy loop proven end-to-end.
**Step 2 — Read-only Calendar + Notion MCP. IN PROGRESS (26/08/26).** Shared OAuth token management, hosted-MCP transport, Calendar client, Notion client, and Step 2 boundary tests are now implemented. Live verification is still blocked by two operator-state issues: a newly stored Notion token is malformed and needs one clean re-consent with the hardened script, and the existing Calendar token is missing scopes needed for `list_calendars`.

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
- **Calendar OAuth: partially valid, but underscoped for Step 2.** The existing token in `gcp_refresh_token_1` still redeems successfully, and the official Google Calendar MCP endpoint is now confirmed live as `https://calendarmcp.googleapis.com/mcp/v1` (Google docs updated 24/08/26; live probed 26/08/26). However, the current token only has the earlier `calendar.events` consent, and live `list_calendars` calls now fail with `403 Request had insufficient authentication scopes.` Google documents the minimum scope set for read + write access as `calendar.readonly`, `calendar.events`, and `calendar.calendars` (docs updated 18/08/26). `scripts/oauth_setup_calendar.py` now requests that broader set, but **operator action is needed to re-run it** and write the refreshed token back into `gcp_refresh_token_1`. Client ID (not secret): `407875560717-6ofvjcvi4rmgmfq8m0vlur35dl9ms58p.apps.googleusercontent.com`.
- **Notion OAuth: re-consent is required once more, now through the hardened setup script.** The token read from the now-deleted `delete.env` was stored as version `2` of `tucson-notion-mcp-refresh-token`, but its 103-character opaque shape is invalid for Notion's token endpoint (`invalid_grant: Invalid token format`). `scripts/oauth_setup_notion.py` now writes the DCR `client_id` and `refresh_token` directly to their existing Secret Manager secrets through stdin, and no longer prints token material. **Operator action needed:** run `python3 scripts/oauth_setup_notion.py` once more; it will persist both values itself. Do not copy credentials into chat or a file. Do not probe the live Notion server ad hoc; use the committed `mcp/notion_client.py` path once the script finishes.
- **OAuth runtime IAM is complete.** `infra/01_iam.sh` now grants `tucson-engine-run` `roles/secretmanager.secretVersionManager` in addition to its existing accessor binding. This is required for `_oauth_tokens.py` to persist a rotated token then destroy old versions on Cloud Run, and it has been applied live.
- **Notion grant is workspace-level, not page-scoped** (Notion's consent UI had no per-page picker) — the app-level allowlist is the sole enforcement boundary, not defense-in-depth. See DECISIONS.md 25/08/26. The Step 2 allowlist test is load-bearing.
- **Implementation now exists.** Added `tucson_engine/src/tucson_engine/mcp/` with:
  - `_oauth_tokens.py` — shared refresh-token lifecycle using Secret Manager REST + ADC: read current refresh token, redeem, synchronously persist any rotated refresh token, destroy superseded versions, cache the access token in memory.
  - `_streamable_http.py` — minimal MCP-over-HTTP transport that handles both plain JSON responses (Google Calendar on 26/08/26) and SSE-framed responses with optional `Mcp-Session-Id` echoing (Notion).
  - `calendar_client.py` — wrappers for `list_events`, `get_event`, `list_calendars`, and `search_events`.
  - `notion_client.py` — wrappers for `notion-fetch` / `notion-search`, plus a conservative TUCSON allowlist boundary that blocks out-of-scope requests before network I/O and rejects out-of-scope identifiers in responses.
- **Real facts learned from probing, still valid:** Notion MCP server confirmed working — 28 tools available, `/mcp` may return `Mcp-Session-Id` after `initialize`, and responses can be SSE (`text/event-stream`) framed; `notion-search` and `notion-fetch` are the read tools needed for Step 2. Google Calendar MCP on 26/08/26 is already stateless on `https://calendarmcp.googleapis.com/mcp/v1`: `initialize` returns plain JSON, no session ID, and the tool catalog includes `list_events`, `get_event`, `list_calendars`, `suggest_time`, `create_event`, `update_event`, `delete_event`, `respond_to_event`, and `search_events`. TUCSON root page ID: `3c680c8d-827a-8069-915e-f72b3990b121` (parent "MCV6" `38d80c8d-827a-8046-ae44-ccaa5b248c37`, grandparent "Mission Control" `bb4f82f15b7a41339fc5b892e74b76eb`). The page's own content includes an operator-authored scope instruction confirming the TUCSON-subtree-only boundary, plus a "PART B — TUCSON'S OWN WORKSPACE SCAFFOLD" section (not yet fully read — was mid-read when the token was revoked) that should define the actual schema for `notion_client.py` to target.
- `creds/gcp_webclient_1.json` (OAuth web client) and `.env` are gitignored — added `.gitignore` this session.
- **Verification:** inside `tucson_engine/.venv`, `python -m pytest` now passes `12/12`, including the new `tests/test_oauth_tokens.py` and `tests/test_notion_allowlist.py`.

## Next task
1. Operator action: run `python3 scripts/oauth_setup_notion.py`. The hardened script writes the fresh DCR `client_id` and `refresh_token` directly to Secret Manager without printing either token.
2. Operator action: re-run `python3 scripts/oauth_setup_calendar.py` with the updated broader-scope request (`calendar.readonly`, `calendar.events`, `calendar.calendars`) and write the refreshed token back into `gcp_refresh_token_1`.
3. With both secrets live, verify `CalendarClient` and `NotionClient` against the hosted servers only through committed code, not ad hoc probes.
4. Finish reading the Notion "PART B" workspace scaffold section to derive the actual schema for `status_query`, then wire the Step 2 graph path end-to-end.
