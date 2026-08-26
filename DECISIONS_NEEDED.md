Note: this file previously held unrelated Citadel Exigence/Palisade content, copied into this repo by mistake (see DECISIONS.md, 25/08/26). Reset for TUCSON.

---

# DECISIONS NEEDED — TUCSON

Open questions the spec doesn't cover. Each has options and a recommendation; work continues on unblocked items while these are open.

## Resolved (moved here from open items — see DECISIONS.md for full entries)
- ~~Notion workspace scaffold missing~~ (25/08/26) — resolved: exists as a live Notion page structure under `Mission Control > MCV6 > TUCSON`. Step 2 reads it directly. Root page ID confirmed live: `3c680c8d-827a-8069-915e-f72b3990b121` (title "TUCSON", parent "MCV6", grandparent "Mission Control").
- ~~Terraform state backend~~ (25/08/26) — moot: TUCSON doesn't use Terraform.
- ~~MCP transport for Calendar/Notion~~ (25/08/26) — resolved: official public servers for both (`mcp.notion.com`, `calendarmcp.googleapis.com`). See DECISIONS.md for the OAuth/refresh-token model and the Developer Preview risk note.
- ~~Operator OAuth consent for Notion + Calendar MCP (first attempt)~~ (26/08/26) — the first Calendar grant redeemed successfully but is now known to be underscoped for `list_calendars`; the first Notion grant was revoked; see open items below.

## 1. Operator action needed: write the fresh Notion refresh token into Secret Manager

**What happened:** the first Notion OAuth grant from earlier on 26/08/26 was revoked by stale-token reuse (see DECISIONS.md 26/08/26 "MCP OAuth token lifecycle"). The operator then re-ran `python3 scripts/oauth_setup_notion.py` later on Wednesday, August 26, 2026 and successfully minted a fresh grant again. The new DCR-issued `client_id` was complete in chat and has already been written to Secret Manager as version `2` of `tucson-notion-mcp-client-id`. The fresh `refresh_token` was only pasted to chat in truncated form, so `tucson-notion-mcp-refresh-token` still holds the revoked old value.

**Blocks:** live Notion MCP verification through committed code. `notion_client.py` is now implemented and tested locally, but any real hosted-server call will still fail until the refresh token secret is updated.

**What's needed from the operator:** either:
1. add the full fresh `refresh_token` from the successful 26/08/26 run as a new Secret Manager version for `tucson-notion-mcp-refresh-token`, or
2. re-run `python3 scripts/oauth_setup_notion.py` and immediately write the new `refresh_token` (and, if the `client_id` changes again, the new `client_id`) into Secret Manager before any other probe or code path redeems it.

**Recommendation:** do not probe the live Notion server ad hoc outside of committed code again. The rotation-safe token logic now exists in `mcp/_oauth_tokens.py`; use that path once the secret is live.

## 2. Operator action needed: re-run Calendar OAuth consent with the broader Step 2 scope set

**What happened:** the original Calendar OAuth grant from earlier on 26/08/26 still redeems successfully, but live probing on Wednesday, August 26, 2026 showed that `list_calendars` returns `403 Request had insufficient authentication scopes.` Google now publishes the Calendar MCP endpoint as `https://calendarmcp.googleapis.com/mcp/v1` (updated August 24, 2026) and documents the minimum scope set for read + write access as:

- `https://www.googleapis.com/auth/calendar.readonly`
- `https://www.googleapis.com/auth/calendar.events`
- `https://www.googleapis.com/auth/calendar.calendars`

The old script only requested `calendar.events`; it has now been fixed.

**Blocks:** live verification of the full read-only Calendar toolset required by Step 2, specifically `list_calendars`.

**What's needed from the operator:** re-run `python3 scripts/oauth_setup_calendar.py` and write the refreshed token back into `gcp_refresh_token_1`. The client secret secret (`tucson-calendar-oauth-client-secret`) stays valid; only the refresh token needs rotating unless the OAuth client itself is changed.

**Recommendation:** use the updated script in this repo, not an older terminal command or copied scope list.
