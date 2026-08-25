Note: this file previously held unrelated Citadel Exigence/Palisade content, copied into this repo by mistake (see DECISIONS.md, 25/08/26). Reset for TUCSON.

---

# DECISIONS NEEDED — TUCSON

Open questions the spec doesn't cover. Each has options and a recommendation; work continues on unblocked items while these are open.

## Resolved (moved here from open items on 25/08/26 — see DECISIONS.md for full entries)
- ~~Notion workspace scaffold missing~~ — resolved: it already exists as a live Notion page structure under `Mission Control > MCV6 > TUCSON`. Step 2 reads it directly via the Notion MCP client rather than working from a local spec doc.
- ~~Terraform state backend~~ — moot: TUCSON doesn't use Terraform (see DECISIONS.md 25/08/26, "No Terraform; gcloud commands directly").

## 1. MCP transport for Google Calendar and Notion
"Tools via MCP" is decided stack, but *how* — subprocess MCP servers vs. direct API wrapped as LangChain/LangGraph tools with an MCP-compatible interface — isn't specified.

**Options:**
- (a) Use Notion's official MCP server (exists) as a subprocess/sidecar; write a custom minimal MCP-compliant server for Google Calendar (no trustworthy official one for server-side/service-account use as of this writing).
- (b) Skip MCP transport entirely, call both APIs directly via typed Python clients, and only keep "MCP" as the *permission/allowlist boundary concept*, not the literal protocol.

**Recommendation:** (a) for Notion (official server exists, gets us the allowlist boundary practically free at the tool layer), (b)-style direct typed client for Calendar unless a Google-maintained MCP server surfaces — evaluate concretely in Step 2, don't decide today. Flagging now so Step 2 doesn't stall on it.
