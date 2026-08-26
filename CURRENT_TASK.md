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
- OAuth complete for both MCP servers (26/08/26): Calendar via `scripts/oauth_setup_calendar.py`, Notion via `scripts/oauth_setup_notion.py`. Refresh tokens + client credentials in Secret Manager: `gcp_refresh_token_1` (Calendar refresh token), `tucson-calendar-oauth-client-secret`, `tucson-notion-mcp-refresh-token`, `tucson-notion-mcp-client-id`.
- **Notion grant is workspace-level, not page-scoped** (Notion's consent UI had no per-page picker) — the app-level allowlist is now the sole enforcement boundary, not defense-in-depth. See DECISIONS.md 25/08/26. The Step 2 allowlist test is load-bearing.
- `creds/gcp_webclient_1.json` (OAuth web client) and `.env` are gitignored — added `.gitignore` this session.

## Next task
Build `mcp/calendar_client.py` and `mcp/notion_client.py` (module boundary per `_dev/ARCHITECTURE.md` §3): wire read-only Calendar + scoped Notion MCP, get `status_query` working end-to-end, no writes yet. Verify the Notion allowlist blocks an out-of-scope page in a test. Read the live Notion page tree under `Mission Control > MCV6 > TUCSON` to derive the schema — don't invent structure.
