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

- **Google Calendar API v3**: read; `calendar_propose` changes the calendar and
  the plan together (all or nothing; refused if something changed since); every
  change is a version; `calendar_rollback` restores exactly.
- **Autonomy** (`server/lib/src/proposals.dart`): the server, not the prompt,
  decides how a proposal goes through. TUCSON's app is not on screen
  (`tucson_presence/app`, a beat a minute): applied at once. It is: drawn on
  the canvas (`tucson_proposals`, `onCanvas`), where the operator allows,
  rejects (whole or in part) or advises in a transaction on the pending
  proposal; unanswered, it is applied two minutes after the last beat. Events
  with other people in them or someone else's, deleting a whole series and
  invitations (`manual`) wait for the operator. A document in
  `tucson_proposal_events` wakes the runner (Eventarc → `/tick` → `tucson_mcp
  proposals`), which also asks for its own next look (Cloud Tasks) and runs on
  each sweep. What was turned down becomes an override.
- **Quiet reactions** (`reactions.dart`; `tucson_mcp react`, each sweep): only
  what the plan's changes ask of TUCSON. A Session's outcome gives the agent
  one turn; a new order in the Standing Order makes a proposal that waits for
  the operator; new Ironforge Sessions are planned; a clash in the calendar,
  once settled, gets at most three turns a day. No digest, no morning turn, no
  push. What it has to say goes to `agent_updates` (`updates.dart`).
- **Notion**: the connection (`login-notion`; one grant per workspace,
  single-use refresh tokens stored before use) is shared by every agent:
  the `notion_*` tools are on va-mesh (`meshes/agent_mesh`), each agent
  limited to its Notion scope (Firestore `notion_scopes/{agent}`, edited in
  Genie). TUCSON reads everything shared and writes beneath the TUCSON root.
- **Learning log**: overrides and learned preferences.
- **The plan** (the app's data): `plan_overview` (interpreted; mirrored
  events summarised as a count and the next 48 h unless `includeEvents` with
  `from`/`to`; paged by `limit`/`cursor`),
  `plan_next_actions`; create / update / delete of nodes, links, canvases
  and placements on TUCSON's own judgement, each one atomic change logged in
  `tucson_plan_changes` (`plan_changes`, `plan_revert`).
- **The levels** (`plan_core` `Cascade`, `PlanRules`): goal → subgoal →
  strategy → project → milestone → deliverable (form: deliverable, feature or
  deadline) → stratagem → task → session; events, decisions and notes stand
  alone. Only Milestones, Deliverables, Sessions and Events have a time; a
  Task has a due date, and its Sessions the time. App, server and proposals
  ask `PlanRules`; the database's rules say it again. `soc` refers to the SOC
  block with a node's text for people.
- **The Standing Order** (`plan_core` `Uso`): Deliverables and Tasks, never
  Sessions, in threads of work (one a project, one an area; merged, named,
  ordered and hidden in `tucson_plan_settings/threads`; drags are `OrderEdits`), with the pinboard and recurring
  work: `uso_get`, `uso_threads`, `uso_pin`, `uso_unpin`, `uso_reorder`.
- **Breaking down**: `plan_frontload` (Sessions, objectives and context for
  Tasks as one change), `plan_add_sessions` (by a Task's estimate). Neither
  sets a time; `schedule_queue` lists what waits for one.
- **Ironforge Sessions** (`executor: ironforge`; `server/lib/src/ifs.dart`;
  `ifs_plan`): the default for software work (`software` on the nearest node
  above). A planned start and length in a lane of their own, no Google event,
  none of the operator's time; spread over the days and weeks by the room in
  the Claude accounts, never more than there is. The last run is in
  `tucson_plan_sync/ifs`.
- **Session scheduler** (`server/lib/src/sessions.dart`): `schedule_sessions`
  fits unscheduled Sessions, in Standing Order priority with dependencies
  first, into free time in their contexts, around events with a
  buffer, as one proposal (above; `dryRun` only looks); each
  Session then holds its own times and Google event. Placed Sessions are kept, so it is idempotent. The runner's sweep runs
  `tucson_mcp schedule-sessions --daily` (once a day from 06:30 SGT; last
  run in `tucson_plan_sync/sessions`). What the operator took off or turned
  down in the last day is left alone.
- **Contexts** (`plan_core` `ContextResolver`, `tucson_contexts`;
  `context_list`, `context_save`, `context_delete`, `context_settings`): LETR
  properties over time, from fixed hours, events, other contexts or by hand;
  the scheduler and the app's timescale read the same answer.
  `tucson_mcp seed-contexts` made the first ones from the old context blocks
  and the doctrine.
- **One object, one node**: a Session, Milestone or Deliverable holds its own Google
  event (`calendarId`/`eventId`), as an Event does; there is no second node.
- **Calendar mirror**: Google Calendar → the node that holds the event, else a
  new Event node (`CalendarMirror`;
  `tucson_mcp sync-calendar`, run by the cloud runner's sweep through
  `VA_SWEEP_COMMANDS`; `calendar_sync`; after each commit/rollback). Nodes
  are matched by calendar and event id (so events made or moved in the app
  stay the same node); the status document lists the calendars for the
  app's pickers (`calendarList`).
- **Rollouts** (`plan_core` `Rollouts`; `rollout_list`, `rollout_create`,
  `rollout_update`, `rollout_delete`, `rollout_resolve`): possible sequences
  of events with preconditions. A possible one's events stay out of Google
  Calendar, reminders and the scheduler; `sync-calendar` follows
  what was taken or rejected in the app.
- **Processing** (`plan_core` `PlanAudit`, `PlanProcessing`): what is to be
  broken down or does not add up, level by level, with a suggestion
  (`processing_list`, `processing_add`, `processing_answer`); `Breakdown`
  is the cascade the app's T-Processing works through. It never sets a time.
- **Reconciler** (`plan_core` `Reconciler`, `server/lib/src/reconcile.dart`;
  `calendar_reconcile`, `tucson_mcp reconcile [--apply] [--all]`): finds the
  same thing twice (by id, then by name, time and project), makes it one, and
  asks about the doubtful ones on the Processing list. Runs by itself after a
  sync once it has been applied by hand. Repeats and numbered parts are never
  duplicates.
- **Backup**: `tucson_mcp backup DIR` (the plan's collections and a year of
  Google events; private, keep out of git). `tucson_mcp restore DIR [--apply]`
  puts the plan back, `compare DIR DIR` compares the calendars of two.
- **The stored model** (`tucson_plan_sync/model`, `PlanNode.model`): the
  server works only on a plan of its own model, and the database's rules
  refuse older apps. `tucson_mcp move [--apply DIR]` moved it to model 6.
- State lives in the platform Firestore (`tucson_proposals`,
  `tucson_proposal_events`, `tucson_presence`, `tucson_versions`, `tucson_overrides`, `tucson_preferences`, and the plan's
  `tucson_plan_*`); credentials
  live in Secret Manager `tucson-credentials` (Terraform in `Vral_Altos/infra`).

One-time setup (operator):

    server/build/tucson_mcp login-calendar   # secret: GCP_DESKTOP_CLIENT_SECRET in .env
    server/build/tucson_mcp login-notion       # once per workspace; secret from
                                              # NOTION_CONNECTOR_SECRET (Vral_Altos/.env)
    server/build/tucson_mcp check

Build: `cd plan_core && dart run build_runner build -d`, then
`cd server && dart compile exe bin/tucson_mcp.dart -o build/tucson_mcp`.
Tests: `dart test` (Firestore emulator; a local stand-in for the Google
APIs).

Supersedes the standalone `Repositories/TUCSON` engine (FastAPI + LangGraph
on `project-tucson`, which is pending deletion).
