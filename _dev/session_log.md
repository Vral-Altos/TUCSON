# TUCSON — Session Log

Note: this file previously contained an unrelated Citadel Exigence/Palisade session history (169KB), copied into this repo by mistake — see `DECISIONS.md` 25/08/26. Reset to a clean TUCSON-only log. Prior content lives in the Citadel repo if needed.

---

26/08/26 08:xx [FEAT] () `dev-pro-large` Step 2 kickoff: MCP OAuth setup. Decided (per operator) to use the official public MCP servers for both Calendar and Notion rather than direct API clients — logged in DECISIONS.md. Wrote `scripts/oauth_setup_calendar.py` (standard Google OAuth2 + PKCE against the pre-created web client in `creds/gcp_webclient_1.json`) and `scripts/oauth_setup_notion.py` (full MCP Authorization spec flow: protected-resource discovery, authorization-server metadata, Dynamic Client Registration, PKCE, token exchange — no manual Notion app registration needed). Added `.gitignore` (creds/, .env, .DS_Store, standard build artifacts — neither had been committed). Operator hit a 403 running the Notion script; root-caused via curl to Notion's edge blocking the literal `Python-urllib/3.x` default User-Agent before any auth logic runs (confirmed: same request 403s with that UA, 200s with any other) — fixed by adding a normal UA header to all outbound requests in the script, and corrected the `resource` parameter to use the server's own declared canonical URI (`https://mcp.notion.com`) instead of a guessed one. Both OAuth flows completed live: Calendar refresh token and client secret in Secret Manager (`gcp_refresh_token_1`, `tucson-calendar-oauth-client-secret`); Notion refresh token and client_id in Secret Manager (`tucson-notion-mcp-refresh-token`, `tucson-notion-mcp-client-id`) — authorized against the correct "Mission Control" workspace. Notable finding: Notion's consent UI only offered a workspace-level grant, no per-page picker, so the OAuth token itself is not scoped to `Mission Control > MCV6 > TUCSON` — the operator accepted this, meaning the Step 2 allowlist (page/database ID check in the tool-adapter layer) is now the sole enforcement boundary rather than defense-in-depth. Logged in DECISIONS.md and AGENTS.md §4A. DECISIONS_NEEDED.md #1 closed — Step 2 is unblocked. Next: build `mcp/calendar_client.py` and `mcp/notion_client.py`.
- A .gitignore
- A scripts/_oauth_common.py
- A scripts/oauth_setup_calendar.py
- A scripts/oauth_setup_notion.py
- M DECISIONS.md
- M DECISIONS_NEEDED.md
- M AGENTS.md
- M CURRENT_TASK.md
- M _dev/session_log.md

---

26/08/26 08:xx [FEAT] () `dev-pro-large` Step 2 continued: live probing + a self-inflicted token revocation. Before writing `mcp/notion_client.py`, ran ad hoc scripts (scratchpad, not committed) against the live Notion MCP server to confirm real tool names and find the actual `Mission Control > MCV6 > TUCSON` page ID rather than guessing. Confirmed: 28 tools available (`notion-search`, `notion-fetch`, `notion-create-pages`, etc. — matches the `mcp__claude_ai_Notion__*` tool family exactly, same underlying server), session mechanics (`initialize` → `Mcp-Session-Id` header → subsequent calls), SSE-framed responses. Found TUCSON root page (`3c680c8d-827a-8069-915e-f72b3990b121`, under MCV6 under Mission Control) via `notion-search`, began reading it via `notion-fetch` — got through "PART A" (Sauron Blueprint content mirrored into Notion for the agent's context) but was cut off mid-"PART B" (TUCSON's own workspace scaffold — the part that actually matters for schema design) when the refresh token died.

Root cause: each probe script redeemed the refresh token for an access token but discarded the newly-rotated `refresh_token` field instead of persisting it (Notion rotates on every redemption; Calendar doesn't — confirmed by testing both). A later probe reused the now-stale stored value, and Notion's reuse-detection revoked the entire grant (`invalid_grant: OAuth grant revoked`). Reported this to the operator immediately and accurately rather than glossing over it.

Operator asked two sharp follow-up questions that shaped the actual design: (1) why not mint refresh tokens from the client secret directly — clarified neither server supports a service-account/client-credentials grant, so the client secret can only redeem an existing refresh token, never originate one; (2) Secret Manager write cost — addressed by bounding write frequency to rotation events (not requests, bounded by the 8h access-token lifetime × cold-start rate) and destroying superseded versions immediately, keeping the secret's active-version count near-constant and inside the free tier. Logged the full pattern as a decision (DECISIONS.md 26/08/26 "MCP OAuth token lifecycle") and as new architecture (`_dev/ARCHITECTURE.md` §3A) before writing any client code, specifically so `mcp/_oauth_tokens.py` gets built correctly the first time instead of repeating the bug in committed code.

Operator then asked to pause and do a full documentation pass + comprehensive handoff doc before continuing — this entry, plus updates to AGENTS.md (stale scaffold-doc reference, HANDOFF.md pointer), DECISIONS.md, DECISIONS_NEEDED.md (reopened item #1: operator needs to re-run `oauth_setup_notion.py`), CURRENT_TASK.md, and a new root-level `HANDOFF.md`, are that pass. No `mcp/` client code has been written yet — that's still the next task, gated on the operator's Notion re-auth.
- M AGENTS.md
- M DECISIONS.md
- M DECISIONS_NEEDED.md
- M CURRENT_TASK.md
- M _dev/ARCHITECTURE.md
- M _dev/session_log.md
- A HANDOFF.md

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

26/08/26 17:22 [FEAT] () `dev-pro-large` Step 2 resumed from the handoff and carried through to working code. Re-ran the Notion consent flow indirectly via the operator: a fresh grant was minted on Wednesday, August 26, 2026, but only the new `client_id` reached chat in full, so I stored that immediately as Secret Manager version `2` for `tucson-notion-mcp-client-id` while leaving `tucson-notion-mcp-refresh-token` untouched until the full new refresh token is available. Built `tucson_engine/src/tucson_engine/mcp/`: `_oauth_tokens.py` implements the rotation-safe Secret Manager lifecycle over ADC + Secret Manager REST; `_streamable_http.py` handles plain JSON responses plus SSE framing and optional `Mcp-Session-Id`; `calendar_client.py` wraps the Google Calendar hosted MCP server; `notion_client.py` wraps Notion with a conservative TUCSON allowlist boundary. Live probing also corrected one stale Calendar assumption from earlier docs: the published endpoint is now `https://calendarmcp.googleapis.com/mcp/v1` (Google docs updated 24/08/26), not `/mcp`, and the existing token is underscoped for Step 2 — `list_calendars` returns `403 Request had insufficient authentication scopes.` under the old `calendar.events`-only grant. Google documents the minimum scope set for read + write Calendar MCP use as `calendar.readonly`, `calendar.events`, and `calendar.calendars` (docs updated 18/08/26), so `scripts/oauth_setup_calendar.py` was updated accordingly and DECISIONS_NEEDED.md now asks for one more Calendar re-consent. Created `tests/test_oauth_tokens.py` and `tests/test_notion_allowlist.py`; then created `tucson_engine/.venv`, installed the project editable, and ran the full Python suite there: `python -m pytest` → 12/12 passing, including the pre-existing live Firestore tests. Current blockers are external-state only: the fresh Notion refresh token still needs to be written to Secret Manager, and Calendar needs one broader-scope re-consent before live Step 2 verification can finish.
- A tucson_engine/src/tucson_engine/mcp/__init__.py
- A tucson_engine/src/tucson_engine/mcp/_oauth_tokens.py
- A tucson_engine/src/tucson_engine/mcp/_streamable_http.py
- A tucson_engine/src/tucson_engine/mcp/calendar_client.py
- A tucson_engine/src/tucson_engine/mcp/notion_client.py
- A tucson_engine/tests/test_oauth_tokens.py
- A tucson_engine/tests/test_notion_allowlist.py
- M scripts/oauth_setup_calendar.py
- M scripts/oauth_setup_notion.py
- M CURRENT_TASK.md
- M DECISIONS.md
- M DECISIONS_NEEDED.md
- M _dev/ARCHITECTURE.md
- M _dev/test_status.md

---

26/08/26 19:07 [FIX] () `Codex` Recovered the Step 2 Notion credential handoff after the operator supplied `delete.env`: stored its parsed token as Secret Manager version `2`, removed the world-readable local file immediately, and exercised the committed client. Notion rejected that value with `invalid_grant: Invalid token format`; structural checks confirmed it does not match the valid three-part Notion refresh-token form, so a clean re-consent remains required. Fixed the operational cause by changing `scripts/oauth_setup_notion.py` to write the DCR client ID and refresh token directly to the existing Secret Manager secrets through stdin, without printing bearer credentials; added a regression test for this handoff. Also identified that `_oauth_tokens.py` needs runtime add/list/destroy permissions, extended the committed idempotent `infra/01_iam.sh` with the narrow `roles/secretmanager.secretVersionManager` binding, and applied it to `tucson-engine-run`. Local ADC belongs to a separate Google account without Secret Manager access, so live client testing used an ephemeral active-`gcloud` credential harness; the malformed Notion token correctly failed before MCP initialization. Full test suite: 13/13 passing.
- M infra/01_iam.sh
- M scripts/oauth_setup_notion.py
- A tucson_engine/tests/test_oauth_setup_notion.py
- M CURRENT_TASK.md
- M DECISIONS.md
- M DECISIONS_NEEDED.md
- M CURRENT_RELEASE.md
- M _dev/session_log.md
- M _dev/test_status.md

---

26/08/26 19:28 [FIX] () `Codex` Completed live Notion verification after the operator re-ran the hardened OAuth setup script. The new credential had the expected three-part shape; committed `NotionClient` listed 28 hosted tools, fetched the TUCSON root, and rotated the refresh secret safely, destroying all superseded versions and leaving exactly one enabled version. Read Part B of the live root: it defines Milestones, Task Inbox, Schedule Versions, Override Log, Learned Preferences, Decision Log, Session Log, and Project Digest, but only Sauron Blueprint exists today. Live output also caught a load-bearing scope bug: raw MCP text was not scanned for IDs. Hardened the adapter to scan raw text while excluding non-readable `<ancestor-path>` metadata, added the root's only child to the exact allowlist, and added regression tests. Root retrieval remains allowed; Sauron Blueprint correctly fails closed because its content links to four out-of-scope pages. Full suite: 15/15 passing. Calendar broader-scope re-consent is the sole remaining external blocker for Step 2 live verification.
- M tucson_engine/src/tucson_engine/mcp/notion_client.py
- M tucson_engine/tests/test_notion_allowlist.py
- M CURRENT_TASK.md
- M DECISIONS.md
- M DECISIONS_NEEDED.md
- M CURRENT_RELEASE.md
- M _dev/session_log.md
- M _dev/test_status.md

---

26/08/26 22:44 [FIX] () `Codex` Stored the operator's new broader-scope Calendar refresh token as Secret Manager version `2`, then verified through committed `CalendarClient` code that it redeems, initializes the hosted server, and discovers the read toolset. `list_calendars` is now blocked by the server's explicit project-level Developer Preview entitlement error, not OAuth scopes: project `407875560717` must be registered in the Google Workspace Developer Preview Program. Verified both Calendar MCP API enablement and Google's current official enrollment guidance; the old secret version was destroyed only after the new credential's live token redemption succeeded. Refactored the Calendar and Notion setup scripts onto `scripts/_oauth_common.py::store_secret_version`, so every future setup flow uses a single stdin-only Secret Manager handoff and prints no bearer token. Full suite remains 15/15 passing. Next external action is Preview enrollment and confirmation; do not re-run Calendar OAuth.
- M scripts/_oauth_common.py
- M scripts/oauth_setup_calendar.py
- M scripts/oauth_setup_notion.py
- M tucson_engine/tests/test_oauth_setup_notion.py
- M CURRENT_TASK.md
- M DECISIONS_NEEDED.md
- M CURRENT_RELEASE.md
- M HANDOFF.md
- M _dev/ARCHITECTURE.md
- M _dev/session_log.md
- M _dev/test_status.md

---

27/08/26 09:15 [FIX] () `Codex` Replaced the Calendar MCP Preview integration with direct Google Calendar API v3 after confirming the operator's consumer Gmail account cannot enroll in the Workspace-only Preview program. `CalendarClient` keeps the graph-facing read surface while issuing authenticated REST calls through the existing shared OAuth lifecycle. Enabled `calendar-json.googleapis.com` using the committed provisioning script, added an idempotent script that disables the obsolete Preview service, and changed future consent to the direct API scope set. Live verification refreshed the Secret Manager token, listed 16 calendars, and completed a bounded event query without exposing calendar data. Full test suite: 16/16 passing; the next Step 2 task is the `status_query` graph path.
- M tucson_engine/src/tucson_engine/mcp/calendar_client.py
- A tucson_engine/tests/test_calendar_client.py
- M infra/00_enable_apis.sh
- A infra/06_disable_calendar_mcp.sh
- M scripts/oauth_setup_calendar.py
- M DECISIONS.md
- M HANDOFF.md

---

27/08/26 09:30 [FEAT] () `Codex` Completed Step 2 with a deliberately narrow literal `/status` graph. `route_request` refuses unsupported messages rather than pretending the skeleton is a scheduler; valid status commands fetch a bounded 14-day Calendar window and verify the allowlist-scoped Notion root, discard raw Notion content, and return the real no-project-data state until Step 3 creates Milestones and Project Digest. The path is read-only and keeps its turn count through the LangGraph checkpointer. Live invocation through the committed Calendar and Notion clients succeeded without printing source content. Full suite: 19/19 passing.
- A tucson_engine/src/tucson_engine/graph/nodes/status.py
- M tucson_engine/src/tucson_engine/graph/build.py
- M tucson_engine/src/tucson_engine/graph/state.py
- M tucson_engine/src/tucson_engine/main.py
- M CURRENT_TASK.md
- M _dev/session_log.md
