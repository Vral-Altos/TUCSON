Note: this file previously held unrelated Citadel Exigence/Palisade content, copied into this repo by mistake (see DECISIONS.md, 25/08/26). Reset for TUCSON.

---

# DECISIONS NEEDED — TUCSON

Open questions the spec doesn't cover. Each has options and a recommendation; work continues on unblocked items while these are open.

## Resolved (moved here from open items — see DECISIONS.md for full entries)
- ~~Notion workspace scaffold missing~~ (25/08/26) — resolved: exists as a live Notion page structure under `Mission Control > MCV6 > TUCSON`. Step 2 reads it directly. Root page ID confirmed live: `3c680c8d-827a-8069-915e-f72b3990b121` (title "TUCSON", parent "MCV6", grandparent "Mission Control").
- ~~Terraform state backend~~ (25/08/26) — moot: TUCSON doesn't use Terraform.
- ~~MCP transport for Calendar/Notion~~ (25/08/26) — resolved: official public servers for both (`mcp.notion.com`, `calendarmcp.googleapis.com`). See DECISIONS.md for the OAuth/refresh-token model and the Developer Preview risk note.
- ~~Operator OAuth consent for Notion + Calendar MCP (first attempt)~~ (26/08/26) — the first Calendar grant redeemed successfully but is now known to be underscoped for `list_calendars`; the first Notion grant was revoked; see open items below.
- ~~Notion re-consent after refresh-token revocation~~ (26/08/26) — resolved: the hardened setup script persisted a valid grant and the committed client completed a live read plus rotation-safe version cleanup. The Notion scaffold schema is now read from the root page; its planned project databases do not yet exist.

## 1. Operator action needed: enroll `project-tucson` in Google Workspace Developer Preview

**What happened:** the original Calendar grant was underscoped, but the operator completed a new consent run on 26/08/26 with all three documented scopes:

- `https://www.googleapis.com/auth/calendar.readonly`
- `https://www.googleapis.com/auth/calendar.events`
- `https://www.googleapis.com/auth/calendar.calendars`

The refreshed token is Secret Manager version `2`; `CalendarClient` successfully redeems it, initializes the hosted MCP server, and lists tools. Its live `list_calendars` call now fails with the server's explicit project-level entitlement error: project number `407875560717` is not enrolled in the Google Workspace Developer Preview Program. The Calendar MCP API is enabled, but API enablement does not replace preview enrollment.

**Blocks:** live verification of the full read-only Calendar toolset required by Step 2, specifically `list_calendars`.

**What's needed from the operator:** apply at `https://developers.google.com/workspace/preview` using the Google Workspace account and `project-tucson` / project number `407875560717`. Google verifies the account, adds it to the program group, then registers the Cloud project; its official guidance says the confirmation process can take a couple of days.

**Recommendation:** do not re-run OAuth again. The token is valid and stored. Wait for the preview-registration confirmation, then re-run the committed `CalendarClient.list_calendars` check.
