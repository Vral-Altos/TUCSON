# TUCSON — Test Status

Note: this file previously contained an unrelated Citadel Exigence/Palisade test status history (110KB), copied into this repo by mistake — see `DECISIONS.md` 25/08/26. Reset to a clean TUCSON-only tracker.

---

Step 1 (Skeleton) remains complete. Step 2 is complete. As of 27/08/26, `tucson_engine/tests/` is **19/19 passing** in `tucson_engine/.venv`, including the Step 1 live Firestore suite and Step 2 integration-boundary and status-graph tests. The Calendar API v3 adapter was live-verified against the operator's account: it listed 16 calendars and completed a bounded event query; the committed `/status` graph also completed a live read through both Calendar and scoped Notion without printing source content.

- [x] `tucson_engine` — Python (pytest): Firestore checkpointer conformance (Step 1) — `tests/test_checkpointer.py`, 6/6 passing
- [x] `tucson_engine` — health/auth-gate smoke test (Step 1) — `tests/test_health.py`, 2/2 passing
- [x] `tucson_engine` — Notion allowlist boundary test: request, structured response, raw text, and ancestor metadata handling (Step 2) — `tests/test_notion_allowlist.py`, 4/4 passing
- [x] `tucson_engine` — Shared OAuth token lifecycle: rotation persisted before reuse, no-op when not rotated (Step 2) — `tests/test_oauth_tokens.py`, 2/2 passing
- [x] `scripts/_oauth_common.py` — Calendar and Notion setup credentials are passed only via stdin to a new Secret Manager version (Step 2) — `tests/test_oauth_setup_notion.py`, 1/1 passing
- [x] `tucson_engine` — Calendar API URL generation encodes calendar IDs, timestamps, and boolean query parameters (Step 2) — `tests/test_calendar_client.py`, 1/1 passing
- [x] `tucson_engine` — Literal status routing, explicit empty-state answer, bounded Calendar read, scoped Notion reachability check, and checkpointed turn state (Step 2) — `tests/test_status_query.py`, 3/3 passing
- [ ] `tucson_engine` — Scheduler fixtures: tier-5 rejection, conditional tier-4, shift-day restriction, contiguity, early-sleep caffeine degradation (Step 4)
- [ ] `tucson_engine` — Propose/approve/commit: idempotency key reuse, all-or-nothing multi-event commit (Step 5)
- [ ] `tucson_app` — `flutter analyze` clean (ongoing from Step 8)
