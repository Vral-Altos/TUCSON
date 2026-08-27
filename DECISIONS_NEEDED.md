Note: this file previously held unrelated Citadel Exigence/Palisade content, copied into this repo by mistake (see DECISIONS.md, 25/08/26). Reset for TUCSON.

---

# DECISIONS NEEDED — TUCSON

Open questions the spec doesn't cover. Each has options and a recommendation; work continues on unblocked items while these are open.

## Resolved (moved here from open items — see DECISIONS.md for full entries)
- ~~Notion workspace scaffold missing~~ (25/08/26) — resolved: exists as a live Notion page structure under `Mission Control > MCV6 > TUCSON`. Step 2 reads it directly. Root page ID confirmed live: `3c680c8d-827a-8069-915e-f72b3990b121` (title "TUCSON", parent "MCV6", grandparent "Mission Control").
- ~~Terraform state backend~~ (25/08/26) — moot: TUCSON doesn't use Terraform.
- ~~MCP transport for Calendar/Notion~~ (25/08/26) — superseded 27/08/26: Notion remains on its official hosted MCP server; Calendar uses direct Calendar API v3 because the MCP Preview requires Workspace Developer Preview enrollment unavailable to the consumer account.
- ~~Operator OAuth consent for Notion + Calendar MCP (first attempt)~~ (26/08/26) — superseded by the direct Calendar API v3 integration and the completed Notion re-consent; both current credentials are verified live.
- ~~Notion re-consent after refresh-token revocation~~ (26/08/26) — resolved: the hardened setup script persisted a valid grant and the committed client completed a live read plus rotation-safe version cleanup. The Notion scaffold schema is now read from the root page; its planned project databases do not yet exist.
