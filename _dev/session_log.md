# TUCSON — Session Log

Note: this file previously contained an unrelated Citadel Exigence/Palisade session history (169KB), copied into this repo by mistake — see `DECISIONS.md` 25/08/26. Reset to a clean TUCSON-only log. Prior content lives in the Citadel repo if needed.

---

25/08/26 09:xx [FEAT] () `dev-pro-large` Step 0 kickoff. Found repo pre-populated with a TUCSON draft (`AGENTS.md`, `tucson_engine/prompts/context_stack/{L0_doctrine,L1_strategy}.md`, `tucson_app/` Flutter scaffold) alongside stale, unrelated Citadel Exigence/Palisade content in `CURRENT_TASK.md`, `PROMPT.md`, `DECISIONS_NEEDED.md`, and both `_dev` logs. Flagged both to operator: (1) draft architecture specified a deterministic scheduler, contradicting the kickoff brief's "no solver" instruction — operator confirmed no solver; (2) stale files — operator confirmed overwrite with TUCSON content, keep structure as template. Resolved and logged both in `DECISIONS.md`. Updated `AGENTS.md` §2/§4/§8 to remove the deterministic-scheduler architecture and align build order to the 0–9 numbering from the kickoff brief. Rewrote `PROMPT.md`, `CURRENT_TASK.md`, `DECISIONS_NEEDED.md` for TUCSON; reset both `_dev` logs. Next: write `_dev/ARCHITECTURE.md` (Step 0 deliverable) and stop for approval.
- M AGENTS.md
- A DECISIONS.md
- M PROMPT.md
- M CURRENT_TASK.md
- M DECISIONS_NEEDED.md
- M _dev/session_log.md
- M _dev/test_status.md

25/08/26 09:xx [FEAT] () `dev-pro-large` Second Step 0 revision round on operator feedback: (1) dropped Terraform for TUCSON entirely — gcloud shell scripts under `infra/` instead, idempotent and versioned; (2) confirmed the Notion workspace scaffold already exists as a live page tree under Mission Control > MCV6 > TUCSON — Step 2 reads it directly, nothing to draft; (3) dropped Opus tier — Haiku + Sonnet only; (4) replaced the fixed intent classifier with a scope-escalation graph (`triage` on Haiku attempts small-scope/few-hour resolution, escalates to Sonnet for intraday/48h or multi-day/week reconciliation when a conflict or complexity is detected) — matches how the operator's messages actually vary (by scope, not by clean intent category). Logged all four as dated entries in `DECISIONS.md`. Updated `AGENTS.md` (model table, graph shape, hard rules, build order) and `_dev/ARCHITECTURE.md` (§1, §2, §4, §5, §6, §7, checklist) to match; closed `DECISIONS_NEEDED.md` items #1 (Notion scaffold) and the former #3 (Terraform state, now moot), leaving only MCP transport choice open. Verified `project-tucson` actually exists on the correct account (`siddharth.chitikela@gmail.com`, previously the wrong account was active) with Firebase core APIs already enabled. Still awaiting operator approval to start Step 1 — no application code written.
- M AGENTS.md
- M DECISIONS.md
- M DECISIONS_NEEDED.md
- M CURRENT_TASK.md
- M PROMPT.md
- M _dev/ARCHITECTURE.md
- M _dev/session_log.md

25/08/26 12:xx [FEAT] () `dev-pro-large` Step 1 (Skeleton) complete. Built tucson_engine: FastAPI app, custom FirestoreSaver (BaseCheckpointSaver, sync+async, matching InMemorySaver's on-disk shape), hello-graph, Firebase ID-token auth + single-operator Firestore allowlist. Wrote infra/00_enable_apis.sh, 01_iam.sh, 03_firestore_indexes.sh, 05_deploy_cloud_run.sh (no Terraform). Hit and fixed three real bugs against live Firestore on project-tucson: (1) google-cloud-firestore 2.29.0 + google-api-core 2.35.0 percent-encodes the literal database id "(default)" for gRPC transport, which the server rejects — worked around in gcp.py by pre-seeding the client's cached database string; (2) a filter+order_by query on the writes collection group needed a composite index, provisioned via infra/03_firestore_indexes.sh; (3) delete_thread silently no-op'd because the namespace document was never explicitly .set(), so Firestore never listed it as a child of the thread doc ("phantom document") — fixed by marking the namespace doc in put/aput. 8/8 tests passing against real Firestore (no mocks). project-tucson had no billing account; operator linked Rv Sauron Generic after unlinking gen-lang-client-0183000690 to clear its project quota. Deployed to Cloud Run (tucson-engine-run service account, least-privilege IAM): https://tucson-engine-ejvokr4jba-uc.a.run.app — /health returns 200, /chat correctly 401s without a token, clean startup logs. Full authenticated round-trip against the deployed service is a deliberate open gap (no Firebase sign-in provider or UI yet) — see CURRENT_TASK.md.
- A tucson_engine/src/tucson_engine/checkpointer/firestore_checkpointer.py
- A tucson_engine/src/tucson_engine/gcp.py
- A tucson_engine/src/tucson_engine/graph/build.py
- A tucson_engine/src/tucson_engine/graph/state.py
- A tucson_engine/src/tucson_engine/graph/nodes/hello.py
- A tucson_engine/src/tucson_engine/auth/firebase.py
- A tucson_engine/src/tucson_engine/main.py
- A tucson_engine/src/tucson_engine/config.py
- A tucson_engine/tests/test_checkpointer.py
- A tucson_engine/tests/test_health.py
- A tucson_engine/tests/conftest.py
- A tucson_engine/Dockerfile
- A tucson_engine/pyproject.toml
- A infra/00_enable_apis.sh
- A infra/01_iam.sh
- A infra/03_firestore_indexes.sh
- A infra/05_deploy_cloud_run.sh
- A infra/lib/common.sh
- M CURRENT_TASK.md
- M _dev/test_status.md
