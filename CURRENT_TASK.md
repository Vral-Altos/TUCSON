Note: this file previously held unrelated Citadel Exigence/Palisade task tracking, copied into this repo by mistake (see DECISIONS.md, 25/08/26). Reset for TUCSON.

---

# CURRENT TASK

## Release · Feature · Task
**Step 1 — Skeleton. COMPLETE (25/08/26).** Cloud Run + LangGraph hello-graph + custom Firestore checkpointer + Firebase Auth, deploy loop proven end-to-end.
**Step 2 — Read-only Calendar + Notion MCP. IN PROGRESS (26/08/26).** OAuth unblocked — both refresh tokens live in Secret Manager. Building `mcp/calendar_client.py` and `mcp/notion_client.py` next.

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
- **Calendar OAuth: done, valid.** Refresh token + client secret in Secret Manager: `gcp_refresh_token_1`, `tucson-calendar-oauth-client-secret`. Client ID (not secret): `407875560717-6ofvjcvi4rmgmfq8m0vlur35dl9ms58p.apps.googleusercontent.com`.
- **Notion OAuth: REVOKED, needs re-run.** First run succeeded, but ad hoc live-probing afterward (done to discover tool names/page IDs before writing client code) burned through Notion's rotating refresh token without persisting the new value each time, and Notion's reuse-detection revoked the grant. `tucson-notion-mcp-refresh-token` in Secret Manager (version 1) is dead. **Operator action needed: re-run `python3 scripts/oauth_setup_notion.py`** — see DECISIONS_NEEDED.md #1. Do not probe the live Notion server ad hoc again; build `mcp/notion_client.py` with the rotation-safe token logic first (DECISIONS.md 26/08/26 "MCP OAuth token lifecycle").
- **Notion grant is workspace-level, not page-scoped** (Notion's consent UI had no per-page picker) — the app-level allowlist is the sole enforcement boundary, not defense-in-depth. See DECISIONS.md 25/08/26. The Step 2 allowlist test is load-bearing.
- **Real facts learned from probing, still valid** (page/tool structure doesn't get revoked, only the token did): Notion MCP server confirmed working — 28 tools available, session-based (`Mcp-Session-Id` header after `initialize`), responses are SSE (`text/event-stream`) framed, `notion-search` and `notion-fetch` are the read tools needed for Step 2. TUCSON root page ID: `3c680c8d-827a-8069-915e-f72b3990b121` (parent "MCV6" `38d80c8d-827a-8046-ae44-ccaa5b248c37`, grandparent "Mission Control" `bb4f82f15b7a41339fc5b892e74b76eb`). The page's own content includes an operator-authored scope instruction confirming the TUCSON-subtree-only boundary, plus a "PART B — TUCSON'S OWN WORKSPACE SCAFFOLD" section (not yet fully read — was mid-read when the token was revoked) that should define the actual schema for `notion_client.py` to target.
- `creds/gcp_webclient_1.json` (OAuth web client) and `.env` are gitignored — added `.gitignore` this session.
- Design finalized but **not yet implemented**: `mcp/_oauth_tokens.py` shared token lifecycle (read refresh token from Secret Manager → redeem → synchronously persist any newly-rotated refresh token + destroy old version → cache access token in memory for process lifetime). See `_dev/ARCHITECTURE.md` §3A.

## Next task
1. Operator re-runs `python3 scripts/oauth_setup_notion.py`.
2. Build `mcp/_oauth_tokens.py` (shared rotation-safe token lifecycle — §3A), then `mcp/calendar_client.py` and `mcp/notion_client.py` (module boundary per `_dev/ARCHITECTURE.md` §3): read-only Calendar + scoped Notion MCP, `status_query` working end-to-end, no writes yet.
3. Finish reading the Notion "PART B" workspace scaffold section to derive the actual schema (don't invent structure).
4. Verify the Notion allowlist blocks an out-of-scope page — this test is load-bearing (see workspace-level-grant note above), not a nice-to-have.
