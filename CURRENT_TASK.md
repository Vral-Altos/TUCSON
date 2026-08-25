Note: this file previously held unrelated Citadel Exigence/Palisade task tracking, copied into this repo by mistake (see DECISIONS.md, 25/08/26). Reset for TUCSON.

---

# CURRENT TASK

## Release · Feature · Task
**Step 1 — Skeleton. COMPLETE (25/08/26).** Cloud Run + LangGraph hello-graph + custom Firestore checkpointer + Firebase Auth, deploy loop proven end-to-end. Next: Step 2 (read-only Calendar + Notion MCP).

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

## Next task
Step 2 — Read-only: Calendar + scoped Notion MCP wired; `status_query` works end-to-end, no writes yet. Verify the Notion allowlist blocks an out-of-scope page in a test. Draft the Notion workspace scaffold doc per DECISIONS_NEEDED.md #1 first (read the live Notion page tree, don't invent structure).
