# TUCSON (Vral Altos)

The operator's scheduling agent and planning canvas. The agent itself is
`agents/consul/tucson/` (Claude Code: doctrine in `CLAUDE.md`, strategy pack
in `state/profile.md`). This repo holds:

- `app/` — **the TUCSON app** (https://tucson.vraltos.dev): Flow and
  Timescale canvases for goals, projects, milestones, tasks, dependencies,
  conditional scenarios and time blocks. See `app/README.md`.
- `plan_core/` — the plan's models and their meaning (off plan, contingent,
  blocked, overdue, open decisions, next actions), quick-entry parsing and
  timescale maths; shared by the app and the server.
- `server/` — TUCSON's MCP server (below).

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
- **The plan** (the app's data): `plan_overview` (interpreted; mirrored
  events summarised as a count and the next 48 h unless `includeEvents` with
  `from`/`to`; paged by `limit`/`cursor`),
  `plan_next_actions`; create / update / delete of nodes, links, canvases
  and placements on TUCSON's own judgement, each one atomic change logged in
  `tucson_plan_changes` (`plan_changes`, `plan_revert`).
- **The Standing Order** (`plan_core` `Uso`): generated from the plan's
  planning fields (`area`, `sequence`, `recurrence`, `pin`, `estMinutes`,
  `objectives`, `context`, `scheduledEventId`): `uso_get`, `uso_pin`,
  `uso_unpin`, `uso_reorder`, and `plan_frontload` (subtasks, Sessions,
  objectives and context for tasks as one change).
- **Session scheduler** (`server/lib/src/sessions.dart`): `schedule_sessions`
  fits unscheduled Sessions, in Standing Order priority with dependencies
  first, into free time in their context blocks on off-shift days (shift
  days: "Shift…" events in the configured calendar), around events with a
  buffer, as one calendar proposal; `commit: true` commits and links them
  (`scheduledEventId`). Placed Sessions are kept, so it is idempotent. The
  blocks are data in `tucson_preferences/context_blocks`
  (`tucson_context_blocks`, `tucson_set_context_blocks`, or
  `tucson_mcp set-context-blocks FILE`). The runner's sweep runs
  `tucson_mcp schedule-sessions --daily` (once a day from 06:30 SGT, under
  the operator's confirmed standing preference; without it, proposes only;
  last run in `tucson_plan_sync/sessions`).
- **Calendar mirror**: Google Calendar → Event nodes (`CalendarMirror`;
  `tucson_mcp sync-calendar`, run by the cloud runner's sweep through
  `VA_SWEEP_COMMANDS`; `calendar_sync`; after each commit/rollback). Nodes
  are matched by calendar and event id (so events made or moved in the app
  stay the same node); the status document lists the calendars for the
  app's pickers (`calendarList`).
- State lives in the platform Firestore (`tucson_proposals`,
  `tucson_versions`, `tucson_overrides`, `tucson_preferences`, and the plan's
  `tucson_plan_*`); credentials
  live in Secret Manager `tucson-credentials` (Terraform in `Vral_Altos/infra`).

One-time setup (operator):

    server/build/tucson_mcp login-calendar   # secret: GCP_DESKTOP_CLIENT_SECRET in .env
    server/build/tucson_mcp login-notion       # once per workspace; secret from
                                              # NOTION_CONNECTOR_SECRET (Vral_Altos/.env)
    server/build/tucson_mcp notion-root <workspace> [page-id]   # optional
    server/build/tucson_mcp check

Build: `cd plan_core && dart run build_runner build -d`, then
`cd server && dart compile exe bin/tucson_mcp.dart -o build/tucson_mcp`.
Tests: `dart test` (Firestore emulator; local stand-ins for the Google and
Notion APIs).

Supersedes the standalone `Repositories/TUCSON` engine (FastAPI + LangGraph
on `project-tucson`, which is pending deletion).
