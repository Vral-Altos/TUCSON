# TUCSON — Test Status

Note: this file previously contained an unrelated Citadel Exigence/Palisade test status history (110KB), copied into this repo by mistake — see `DECISIONS.md` 25/08/26. Reset to a clean TUCSON-only tracker.

---

Step 1 (Skeleton) complete. `tucson_engine/tests/` — 8/8 passing against real Firestore on project-tucson (no mocks; caught 3 real bugs: a Firestore client library database-id encoding bug worked around in `gcp.py`, a missing composite index now provisioned via `infra/03_firestore_indexes.sh`, and a "phantom namespace document" bug in `delete_thread` now fixed).

- [x] `tucson_engine` — Python (pytest): Firestore checkpointer conformance (Step 1) — `tests/test_checkpointer.py`, 6/6 passing
- [x] `tucson_engine` — health/auth-gate smoke test (Step 1) — `tests/test_health.py`, 2/2 passing
- [ ] `tucson_engine` — Notion allowlist boundary test: out-of-scope page access fails loudly (Step 2)
- [ ] `tucson_engine` — Scheduler fixtures: tier-5 rejection, conditional tier-4, shift-day restriction, contiguity, early-sleep caffeine degradation (Step 4)
- [ ] `tucson_engine` — Propose/approve/commit: idempotency key reuse, all-or-nothing multi-event commit (Step 5)
- [ ] `tucson_app` — `flutter analyze` clean (ongoing from Step 8)
- [ ] `infra` — `terraform validate` clean (ongoing from Step 1)
