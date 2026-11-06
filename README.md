# TUCSON (Vral Altos)

The operator's scheduling agent. The agent itself is `agents/consul/tucson/`
(Claude Code: doctrine in `CLAUDE.md`, strategy pack in `state/profile.md`).
This repo holds its MCP server.

`server/` — `tucson_mcp`, stdio MCP server (Dart):

- **Google Calendar API v3**: read; `calendar_propose` → `calendar_commit`
  (only after the operator approves; all or nothing; refused if an event
  changed since); every commit is a version; `calendar_rollback` restores
  exactly.
- **Notion REST API** via a public OAuth connection (any workspace; one
  grant per workspace, single-use refresh tokens stored before use): reads
  what each workspace shares; writes only beneath that workspace's write
  root (the TUCSON root in Mission Control; others read-only by default).
- **Learning log**: overrides and learned preferences.
- State lives in the platform Firestore (`tucson_proposals`,
  `tucson_versions`, `tucson_overrides`, `tucson_preferences`); credentials
  live in Secret Manager `tucson-credentials` (Terraform in `Vral_Altos/infra`).

One-time setup (operator):

    server/build/tucson_mcp login-calendar   # secret: GCP_DESKTOP_CLIENT_SECRET in .env
    server/build/tucson_mcp login-notion       # once per workspace; secret from
                                              # NOTION_CONNECTOR_SECRET (Vral_Altos/.env)
    server/build/tucson_mcp notion-root <workspace> [page-id]   # optional
    server/build/tucson_mcp check

Build: `cd server && dart compile exe bin/tucson_mcp.dart -o build/tucson_mcp`.
Tests: `dart test` (Firestore emulator; local stand-ins for the Google and
Notion APIs).

Supersedes the standalone `Repositories/TUCSON` engine (FastAPI + LangGraph
on `project-tucson`, which is pending deletion).
