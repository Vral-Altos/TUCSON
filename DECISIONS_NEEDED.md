Note: this file previously held unrelated Citadel Exigence/Palisade content, copied into this repo by mistake (see DECISIONS.md, 25/08/26). Reset for TUCSON.

---

# DECISIONS NEEDED — TUCSON

Open questions the spec doesn't cover. Each has options and a recommendation; work continues on unblocked items while these are open.

## Resolved (moved here from open items — see DECISIONS.md for full entries)
- ~~Notion workspace scaffold missing~~ (25/08/26) — resolved: exists as a live Notion page structure under `Mission Control > MCV6 > TUCSON`. Step 2 reads it directly. Root page ID confirmed live: `3c680c8d-827a-8069-915e-f72b3990b121` (title "TUCSON", parent "MCV6", grandparent "Mission Control").
- ~~Terraform state backend~~ (25/08/26) — moot: TUCSON doesn't use Terraform.
- ~~MCP transport for Calendar/Notion~~ (25/08/26) — resolved: official public servers for both (`mcp.notion.com`, `calendarmcp.googleapis.com`). See DECISIONS.md for the OAuth/refresh-token model and the Developer Preview risk note.
- ~~Operator OAuth consent for Notion + Calendar MCP (first attempt)~~ (26/08/26) — Calendar succeeded and remains valid. Notion succeeded initially but was subsequently revoked — see reopened item #1 below.

## 1. Operator action needed: re-run Notion OAuth consent (grant revoked)

**What happened:** the first Notion OAuth run (26/08/26) succeeded and authorized against the "Mission Control" workspace. While probing the live server afterward (to confirm tool names and find the real TUCSON page ID before writing `notion_client.py`), ad hoc scripts redeemed the refresh token multiple times without persisting the newly-rotated token each time (Notion rotates on every redemption; Calendar doesn't). Reusing a stale token triggered Notion's reuse-detection and revoked the whole grant. Full root cause and the fix for `mcp/notion_client.py` (synchronous write-back + version cleanup on every rotation) are in DECISIONS.md, 26/08/26, "MCP OAuth token lifecycle".

**Blocks:** Notion MCP work specifically (`mcp/notion_client.py`, live Notion testing). Calendar is unaffected and can proceed independently.

**What's needed from the operator:** re-run `python3 scripts/oauth_setup_notion.py` (same as before — one browser click-through). Note: the workspace-level-grant behavior (no per-page picker) will happen again; this is expected, already accepted (see DECISIONS.md 25/08/26 "Notion OAuth grant is workspace-level").

**Recommendation:** once re-run, do not probe the live server ad hoc again outside of committed, correctly-written client code — `mcp/notion_client.py` should be built with the rotation-safe token logic (DECISIONS.md 26/08/26) *before* any further live calls, so this doesn't repeat a third time.
