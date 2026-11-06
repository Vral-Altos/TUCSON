# TUCSON (Vral Altos)

The operator's scheduling agent. The agent itself is `agents/consul/tucson/`
(Claude Code: doctrine in `CLAUDE.md`, strategy pack in `state/profile.md`).
This repo holds its MCP server.

`server/` — `tucson_mcp`, stdio MCP server (Dart):

- **Google Calendar API v3**: read; `calendar_propose` → `calendar_commit`
  (only after the operator approves; all or nothing; refused if an event
  changed since); every commit is a version; `calendar_rollback` restores
  exactly.
- **Notion REST API** (internal integration): reads what is shared; writes
  only on the TUCSON root page and beneath it.
- **Learning log**: overrides and learned preferences.
- State lives in the platform Firestore (`tucson_proposals`,
  `tucson_versions`, `tucson_overrides`, `tucson_preferences`); credentials
  live in Secret Manager `tucson-credentials` (Terraform in `Vral_Altos/infra`).

One-time setup (operator):

    server/build/tucson_mcp login-calendar --client <downloaded-client.json>
    server/build/tucson_mcp set-notion        # paste the integration token
    server/build/tucson_mcp check

Build: `cd server && dart compile exe bin/tucson_mcp.dart -o build/tucson_mcp`.
Tests: `dart test` (Firestore emulator; local stand-ins for the Google and
Notion APIs).

Supersedes the standalone `Repositories/TUCSON` engine (FastAPI + LangGraph
on `project-tucson`, which is pending deletion).
