Note: this file previously held unrelated Citadel Exigence/Palisade content, copied into this repo by mistake (see DECISIONS.md, 25/08/26). Reset for TUCSON.

---

# DECISIONS NEEDED — TUCSON

Open questions the spec doesn't cover. Each has options and a recommendation; work continues on unblocked items while these are open.

## Resolved (moved here from open items — see DECISIONS.md for full entries)
- ~~Notion workspace scaffold missing~~ (25/08/26) — resolved: exists as a live Notion page structure under `Mission Control > MCV6 > TUCSON`. Step 2 reads it directly.
- ~~Terraform state backend~~ (25/08/26) — moot: TUCSON doesn't use Terraform.
- ~~MCP transport for Calendar/Notion~~ (25/08/26) — resolved: official public servers for both (`mcp.notion.com`, `calendarmcp.googleapis.com`). See DECISIONS.md for the OAuth/refresh-token model and the Developer Preview risk note.
- ~~Operator OAuth consent for Notion + Calendar MCP~~ (26/08/26) — resolved: both completed. Calendar via `scripts/oauth_setup_calendar.py`; Notion via `scripts/oauth_setup_notion.py` (had to fix a 403 caused by Notion's edge blocking the default urllib User-Agent — see script header comment). Tokens in Secret Manager: `gcp_refresh_token_1` (Calendar refresh token, operator-created name), `tucson-calendar-oauth-client-secret`, `tucson-notion-mcp-refresh-token`, `tucson-notion-mcp-client-id`. Notion's OAuth grant turned out to be workspace-level, not page-scoped — see DECISIONS.md 25/08/26 "Notion OAuth grant is workspace-level" entry; this makes the Step 2 allowlist test load-bearing, not defense-in-depth.

No open items — Step 2 is unblocked.
