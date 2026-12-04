/// TUCSON's MCP server: the operator's Google Calendar (read, propose,
/// commit, rollback), Notion (read what is shared; write only beneath the
/// TUCSON root), TUCSON's override/preference log and the operator's plan
/// (the TUCSON app's Flow and Timescale canvases), for the TUCSON agent on
/// the Mac and in the cloud. Stdio only; opens no port.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dart_mcp/server.dart';
import 'package:plan_core/plan_core.dart' hide Change, DocWrite;
import 'package:service_mesh/service_mesh.dart';

import 'src/calendar_api.dart';
import 'src/calendar_mirror.dart';
import 'src/notion_api.dart';
import 'src/plan.dart';
import 'src/schedule.dart';
import 'src/sessions.dart';

export 'src/calendar_api.dart';
export 'src/calendar_mirror.dart';
export 'src/credentials.dart';
export 'src/notion_api.dart';
export 'src/plan.dart';
export 'src/reminders.dart';
export 'src/schedule.dart';
export 'src/sessions.dart';

base class TucsonServer extends MCPServer with ToolsSupport {
  TucsonServer(
    super.channel, {
    required this.calendar,
    required this.notion,
    required this.db,
    this.telemetry,
    DateTime Function()? clock,
    Map<String, String>? environment,
  }) : _clock = clock ?? DateTime.now,
       environment = environment ?? Platform.environment,
       schedule = Schedule(calendar, db, clock: clock),
       plan = PlanStore(db, clock: clock),
       mirror = CalendarMirror(calendar, db, clock: clock),
       sessions = SessionScheduler(db, PlanStore(db, clock: clock), Schedule(calendar, db, clock: clock), calendar, clock: clock),
       super.fromStreamChannel(
         implementation: Implementation(name: 'tucson', version: '0.1.0'),
         instructions:
             "The operator's Google Calendar and Notion, for TUCSON. Calendar "
             'writes go through calendar_propose (validated, stored, nothing '
             'written) then calendar_commit only after the operator approves. '
             'Every commit is a version: calendar_versions and calendar_rollback. '
          "The operator's plan (goals → subtasks, dependencies, conditional branches, scheduled blocks; calendar "
          'events mirrored in as Event nodes) is in plan_overview; follow taken branches, treat contingent items '
          'as possible, ignore off-plan ones. Edit the plan with the plan_* tools on your own judgement: every '
          'edit is logged (plan_changes) and revertible (plan_revert).',
       ) {
    final tools = <Tool, Future<Object?> Function(Map<String, Object?>)>{
      _tool('calendar_list_calendars', 'The calendars of the operator\'s account (id, name, time zone, access).',
          {}, readOnly: true): _listCalendars,
      _tool('calendar_list_events',
          'Events between timeMin and timeMax (ISO 8601 with offset), recurring events expanded, in start order.',
          {
            'timeMin': Schema.string(description: 'Start of the window, e.g. 2026-11-06T00:00:00+08:00.'),
            'timeMax': Schema.string(description: 'End of the window.'),
            'calendarIds': Schema.list(items: Schema.string(), description: 'Default: ["primary"].'),
            'query': Schema.string(description: 'Free-text filter.'),
          }, required: ['timeMin', 'timeMax'], readOnly: true): _listEvents,
      _tool('calendar_get_event', 'One event in full.', {
        'calendarId': Schema.string(description: 'Default primary.'),
        'eventId': Schema.string(),
      }, required: ['eventId'], readOnly: true): _getEvent,
      _tool('calendar_changes_since',
          'Events created, edited or deleted since a time, each marked byTucson (written by a TUCSON commit) or not '
          '(the operator, or someone else). Use it to notice manual overrides (§6C).',
          {
            'since': Schema.string(description: 'ISO 8601 time.'),
            'calendarIds': Schema.list(items: Schema.string(), description: 'Default: ["primary"].'),
          }, required: ['since'], readOnly: true): _changesSince,
      _tool('calendar_propose',
          'Validates a set of changes against the live calendar and stores them as one pending proposal. Writes '
          'NOTHING to the calendar. Returns the proposalId and a diff. Show the operator the diff, why, and the cost; '
          'commit only after they approve.',
          {
            'summary': Schema.string(description: 'One line: what changes.'),
            'reason': Schema.string(description: 'Why, tied to a constraint, deadline, priority or energy tier.'),
            'trigger': Schema.string(description: "The operator's message that prompted it."),
            'changes': Schema.list(
              description: 'Applied together, in order, all or nothing.',
              items: Schema.object(properties: {
                'action': Schema.string(description: 'create | update | delete'),
                'calendarId': Schema.string(description: 'Default primary.'),
                'eventId': Schema.string(description: 'For update and delete.'),
                'event': Schema.object(
                  description: 'Calendar API event fields. create: summary, start, end (and optional description, '
                      'location, colorId, transparency, reminders). For a block made for a plan node, add '
                      '"extendedProperties": {"private": {"tucsonNode": "<node id>"}} so the plan links them. '
                      'update: only the fields to change. '
                      'Times as {"dateTime": "...+08:00", "timeZone": "Asia/Singapore"} or {"date": "YYYY-MM-DD"}.',
                ),
                'why': Schema.string(description: 'The reason for this block.'),
              }, required: ['action']),
            ),
          }, required: ['summary', 'reason', 'changes']): _propose,
      _tool('calendar_commit',
          'Applies an approved proposal, all or nothing, and records it as a version. Only call it after the operator '
          'explicitly approved this proposal — or, in a conversation with Full Permissions Granted, right away (the '
          'server checks the switch). Refuses if any event changed since the proposal.',
          {
            'proposalId': Schema.string(),
            'approval': Schema.string(description: "The operator's approving words, quoted; omit under Full Permissions."),
          }, required: ['proposalId']): _commit,
      _tool('calendar_versions', 'Committed schedule versions, newest first: what each changed and why.', {
        'limit': Schema.int(description: 'Default 20.'),
      }, readOnly: true): _versions,
      _tool('calendar_rollback',
          'Restores the calendar to exactly how it was before a version ("undo the last change"). Roll back several '
          'versions newest first. The rollback is itself a version. Refuses when the events were changed since, '
          'unless force (only with the operator\'s say-so).',
          {
            'versionId': Schema.string(),
            'reason': Schema.string(description: "Why, in the operator's words."),
            'force': Schema.bool(description: 'Overwrite later changes. Default false.'),
          }, required: ['versionId', 'reason']): _rollback,
      _tool('tucson_log_override',
          'Records an override (§6C): the situation, what TUCSON proposed, what the operator did instead, and the '
          'rationale (stated by them, or inferred).',
          {
            'situation': Schema.string(),
            'proposed': Schema.string(),
            'actual': Schema.string(),
            'rationale': Schema.string(),
            'rationaleSource': Schema.string(description: 'stated | inferred'),
            'proposalId': Schema.string(),
          }, required: ['situation', 'proposed', 'actual', 'rationale', 'rationaleSource']): _logOverride,
      _tool('tucson_overrides', 'Recorded overrides, newest first.', {
        'limit': Schema.int(description: 'Default 50.'),
      }, readOnly: true): _overrides,
      _tool('tucson_set_preference',
          'Adds or updates a learned scheduling rule. candidate = one data point; confirmed = the operator agreed; '
          'retired = no longer holds.',
          {
            'id': Schema.string(description: 'Existing rule id to update; omit for a new rule.'),
            'rule': Schema.string(),
            'evidence': Schema.string(description: 'Override ids or what supports it.'),
            'status': Schema.string(description: 'candidate | confirmed | retired'),
          }, required: ['rule', 'status']): _setPreference,
      _tool('tucson_preferences', 'Learned scheduling rules (not retired unless asked).', {
        'includeRetired': Schema.bool(),
      }, readOnly: true): _preferences,
      _tool('notion_workspaces',
          'The Notion workspaces that granted TUCSON\'s connection, and each one\'s write root (none = read-only).',
          {}, readOnly: true): _notionWorkspaces,
      _tool('notion_search',
          'Searches the Notion pages and databases TUCSON can see, in every connected workspace unless one is named.', {
        'query': Schema.string(description: 'Text to match in titles; empty lists everything visible.'),
        'workspace': Schema.string(description: 'Workspace name or id (optional).'),
        'type': Schema.string(description: 'page | database (optional).'),
        'limit': Schema.int(description: 'Default 20.'),
      }, readOnly: true): _notionSearch,
      _tool('notion_read',
          'A page (properties and content as text, with child pages listed) or a database (its schema).', {
        'id': Schema.string(description: 'Page or database id.'),
      }, required: ['id'], readOnly: true): _notionRead,
      _tool('notion_query_database', 'Rows of a Notion database, properties as plain values.', {
        'databaseId': Schema.string(),
        'filter': Schema.object(description: 'Notion API filter object (optional).'),
        'sorts': Schema.list(items: Schema.object(), description: 'Notion API sorts (optional).'),
        'limit': Schema.int(description: 'Default 100.'),
      }, required: ['databaseId'], readOnly: true): _notionQuery,
      _tool('notion_create_page',
          'Creates a page under a page or database beneath its workspace\'s write root (refused elsewhere).', {
        'parentId': Schema.string(),
        'title': Schema.string(),
        'content': Schema.string(description: 'Text; # headings, - bullets, [ ] to-dos.'),
        'properties': Schema.object(description: 'Extra Notion API properties for a database row.'),
      }, required: ['parentId', 'title']): _notionCreate,
      _tool('notion_append', 'Appends text to a page beneath its workspace\'s write root (refused elsewhere).', {
        'pageId': Schema.string(),
        'content': Schema.string(description: 'Text; # headings, - bullets, [ ] to-dos.'),
      }, required: ['pageId', 'content']): _notionAppend,
      _tool('notion_update_properties',
          'Updates properties of a page beneath its workspace\'s write root (refused elsewhere). Notion API property values.', {
        'pageId': Schema.string(),
        'properties': Schema.object(),
      }, required: ['pageId', 'properties']): _notionUpdate,
      _tool('plan_overview',
          "The operator's plan from the TUCSON app, interpreted: every open node (goal, project, milestone, feature, "
          'task, subtask, session, event, decision, note) with its times and flags — offPlan (only behind a rejected '
          'branch: that scenario did not happen), contingent (behind a pending branch: may happen), blocked (an '
          'unfinished dependency first), overdue, slipped, openDecision — the links (breakdown, dependency, branch '
          'with its condition and outcome; conflict when scheduled out of order), the open decisions and the next '
          'actions. Follow taken branches; plan around contingent ones; ignore off-plan ones. Calendar events are '
          'summarised (count, next 48 h) unless includeEvents; long results are paged (nextCursor).',
          {
            'canvas': Schema.string(description: 'Only what is on this canvas (name or id).'),
            'includeClosed': Schema.bool(description: 'Include done and dropped nodes. Default false.'),
            'includeEvents': Schema.bool(
                description: 'Include the calendar events (mirrored Event nodes) between from and to. Default false: '
                    'only their count and the next 48 hours (events.next48h); calendar_list_events reads the calendar.'),
            'from': Schema.string(description: 'ISO 8601, with includeEvents. Default now.'),
            'to': Schema.string(description: 'ISO 8601, with includeEvents. Default 7 days after from.'),
            'limit': Schema.int(description: 'Nodes per page, 1-500. Default 150.'),
            'cursor': Schema.string(description: 'nextCursor from the previous page.'),
          }, readOnly: true): (a) {
            final from = a['from'] is String ? DateTime.parse(a['from'] as String) : null;
            return plan.overview(
              canvas: a['canvas'] as String?,
              includeClosed: a['includeClosed'] == true,
              includeEvents: a['includeEvents'] == true,
              from: from,
              to: a['to'] is String ? DateTime.parse(a['to'] as String) : from?.add(const Duration(days: 7)),
              limit: _int(a, 'limit', 150, 500),
              cursor: a['cursor'] as String?,
            );
          },
      _tool('plan_next_actions',
          'What can be worked on now: open, on the plan, unblocked and actionable; overdue first, then by due date, '
          'start and priority. Each says if it is contingent.',
          {'limit': Schema.int(description: 'Default 20.')}, readOnly: true): (a) => plan.nextActions(limit: _int(a, 'limit', 20, 100)),
      _tool('plan_create_node',
          'Adds a node to the plan. Goes on the named canvas (default: the first Flow canvas), next to its parent '
          'when parentId is given (and linked from it: kind inferred — broader → narrower is a breakdown, out of a '
          'decision a branch, else a dependency — or linkKind), or at x/y.',
          {
            'kind': Schema.string(description: 'goal | project | milestone | feature | task | subtask | session | event | decision | note. Default task.'),
            'title': Schema.string(),
            'notes': Schema.string(),
            'status': Schema.string(description: 'planned | active | done | dropped'),
            'priority': Schema.int(description: '0-3'),
            'startAt': Schema.string(description: 'ISO 8601 with offset.'),
            'endAt': Schema.string(),
            'dueAt': Schema.string(),
            'parentId': Schema.string(),
            'linkKind': Schema.string(description: 'breakdown | dependency | branch'),
            'condition': Schema.string(description: 'For a branch from the parent.'),
            'canvas': Schema.string(description: 'Canvas name or id.'),
            'x': Schema.num(),
            'y': Schema.num(),
            ..._planningFields,
            'reason': Schema.string(description: 'Why (shown to the operator with the change).'),
          }, required: ['title']): plan.createNode,
      _tool('plan_update_node',
          'Changes a node: kind, title, status (planned, active, done, dropped), priority (0-3), notes, startAt / '
          'endAt / dueAt (ISO 8601 with offset), or clear: [startAt, endAt, dueAt]. A calendar event keeps the '
          "calendar's title and times (move it with calendar_propose).",
          {
            'id': Schema.string(),
            'kind': Schema.string(),
            'status': Schema.string(),
            'title': Schema.string(),
            'priority': Schema.int(),
            'notes': Schema.string(),
            'startAt': Schema.string(),
            'endAt': Schema.string(),
            'dueAt': Schema.string(),
            ..._planningFields,
            'clear': Schema.list(items: Schema.string(), description: 'Fields to clear: startAt, endAt, dueAt, or a planning field.'),
            'reason': Schema.string(),
          }, required: ['id']): (a) => plan.updateNode(_str(a, 'id'), a),
      _tool('uso_get',
          'The Unified Standing Order (Planning Protocol 2), generated from the plan: pinboard (pinned by hand), then '
          'open projects by priority, each with its open tasks, subtasks and Sessions for the next horizonDays in '
          'sequence order (dependencies first; blocked and after say what waits), then non-project work by area, then '
          'daily/recurring work. No time blocks or deadlines are set by it.',
          {'horizonDays': Schema.int(description: 'Default 21.')}, readOnly: true): (a) => plan.uso(horizonDays: _int(a, 'horizonDays', 21, 120)),
      _tool('uso_pin', 'Pins nodes (or notes) to the USO pinboard, after what is pinned.', {
        'ids': Schema.list(items: Schema.string()),
        'reason': Schema.string(),
      }, required: ['ids']): (a) => plan.usoPin(_ids(a, 'ids'), pin: true, reason: '${a['reason'] ?? ''}'),
      _tool('uso_unpin', 'Takes nodes off the USO pinboard.', {
        'ids': Schema.list(items: Schema.string()),
        'reason': Schema.string(),
      }, required: ['ids']): (a) => plan.usoPin(_ids(a, 'ids'), pin: false, reason: '${a['reason'] ?? ''}'),
      _tool('uso_reorder',
          'Sets the USO order: ids get sequence 1, 2, 3… (one project\'s or area\'s work, or projects among the same '
          'priority); pinboard: true reorders the pinboard instead. Project priorities stay as the operator set them.',
          {
            'ids': Schema.list(items: Schema.string()),
            'pinboard': Schema.bool(),
            'reason': Schema.string(),
          }, required: ['ids']): (a) => plan.usoReorder(_ids(a, 'ids'), pinboard: a['pinboard'] == true, reason: '${a['reason'] ?? ''}'),
      _tool('plan_frontload',
          'Frontloading (Planning Protocol 3), applied atomically and logged as one change: for each task, its '
          'objectives, context (LETR), estimate and area; subtasks (breakdown from the task); and Sessions — '
          'date-agnostic work units (no start or end) with estMinutes, objectives and context, linked from the task '
          'and from any other tasks they serve. What to write is your judgement; this only applies it.',
          {
            'items': Schema.list(
              items: Schema.object(properties: {
                'taskId': Schema.string(),
                ..._planningFields,
                'subtasks': Schema.list(items: Schema.object(properties: {'title': Schema.string(), 'notes': Schema.string(), ..._planningFields})),
                'sessions': Schema.list(items: Schema.object(properties: {
                  'title': Schema.string(),
                  'notes': Schema.string(),
                  'tasks': Schema.list(items: Schema.string(), description: 'Other tasks it serves.'),
                  ..._planningFields,
                })),
              }),
            ),
            'reason': Schema.string(),
          }, required: ['items']): (a) => plan.frontload([for (final i in (a['items'] as List? ?? const [])) (i as Map).cast<String, Object?>()],
              reason: '${a['reason'] ?? ''}'),
      _tool('plan_delete_nodes', 'Deletes nodes everywhere, with their links and placements (not calendar events).', {
        'ids': Schema.list(items: Schema.string()),
        'reason': Schema.string(),
      }, required: ['ids']): (a) => plan.deleteNodes(_ids(a, 'ids'), reason: '${a['reason'] ?? ''}'),
      _tool('plan_create_link', 'Links two nodes (kind inferred unless given; a branch can carry a condition).', {
        'from': Schema.string(),
        'to': Schema.string(),
        'kind': Schema.string(description: 'breakdown | dependency | branch'),
        'condition': Schema.string(),
        'reason': Schema.string(),
      }, required: ['from', 'to']): plan.createLink,
      _tool('plan_update_link',
          "Changes a link's kind or condition, or a branch's outcome: taken (this scenario is the plan; its pending "
          'alternatives are rejected), rejected, or pending.',
          {
            'id': Schema.string(),
            'kind': Schema.string(),
            'condition': Schema.string(),
            'outcome': Schema.string(),
            'reason': Schema.string(),
          }, required: ['id']): (a) => plan.updateLink(_str(a, 'id'), a),
      _tool('plan_resolve_branch',
          'Records which scenario happened: taken (its pending alternatives are rejected), rejected, or pending '
          'again. Returns what fell off or came back onto the plan.',
          {
            'linkId': Schema.string(description: 'A branch link id from plan_overview.'),
            'outcome': Schema.string(description: 'taken | rejected | pending'),
            'reason': Schema.string(),
          }, required: ['linkId', 'outcome']): _resolveBranch,
      _tool('plan_delete_links', 'Deletes links.', {
        'ids': Schema.list(items: Schema.string()),
        'reason': Schema.string(),
      }, required: ['ids']): (a) => plan.deleteLinks(_ids(a, 'ids'), reason: '${a['reason'] ?? ''}'),
      _tool('plan_create_canvas', 'Adds a canvas (tab): flow (free 2-D) or timescale (x is time).', {
        'name': Schema.string(),
        'kind': Schema.string(description: 'flow | timescale'),
        'reason': Schema.string(),
      }, required: ['name', 'kind']): (a) => plan.createCanvas(_str(a, 'name'),
          CanvasKind.values.where((k) => k.name == a['kind']).firstOrNull ?? (throw const FormatException('kind: flow | timescale')),
          reason: '${a['reason'] ?? ''}'),
      _tool('plan_update_canvas', 'Renames a canvas, or sets whether a timescale shows every timed node.', {
        'canvas': Schema.string(description: 'Name or id.'),
        'name': Schema.string(),
        'showAllTimed': Schema.bool(),
        'reason': Schema.string(),
      }, required: ['canvas']): (a) => plan.updateCanvas(_str(a, 'canvas'), a),
      _tool('plan_delete_canvas', 'Deletes a canvas and its placements; its nodes stay in the plan.', {
        'canvas': Schema.string(),
        'reason': Schema.string(),
      }, required: ['canvas']): (a) => plan.deleteCanvas(_str(a, 'canvas'), reason: '${a['reason'] ?? ''}'),
      _tool('plan_place',
          'Puts nodes on a canvas (or moves them there). Without x/y each goes beside its parent there, or below '
          'the rest; on a timescale x is a time (ms since epoch) for untimed nodes. w/h size a card (Flow, or '
          'untimed on a timescale; 140–720 × 44–480 px); a card keeps its size otherwise.',
          {
            'canvas': Schema.string(),
            'nodeIds': Schema.list(items: Schema.string()),
            'x': Schema.num(),
            'y': Schema.num(),
            'w': Schema.num(),
            'h': Schema.num(),
            'reason': Schema.string(),
          }, required: ['canvas', 'nodeIds']): (a) => plan.place(_str(a, 'canvas'), _ids(a, 'nodeIds'),
          x: (a['x'] as num?)?.toDouble(), y: (a['y'] as num?)?.toDouble(),
          w: (a['w'] as num?)?.toDouble(), h: (a['h'] as num?)?.toDouble(), reason: '${a['reason'] ?? ''}'),
      _tool('plan_unplace', 'Takes nodes off a canvas (they stay in the plan).', {
        'canvas': Schema.string(),
        'nodeIds': Schema.list(items: Schema.string()),
        'reason': Schema.string(),
      }, required: ['canvas', 'nodeIds']): (a) => plan.unplace(_str(a, 'canvas'), _ids(a, 'nodeIds'), reason: '${a['reason'] ?? ''}'),
      _tool('plan_changes', 'Your recent edits to the plan, newest first (the operator sees and can revert them too).', {
        'limit': Schema.int(description: 'Default 20.'),
        'includeReverted': Schema.bool(),
      }, readOnly: true): (a) => plan.changes(limit: _int(a, 'limit', 20, 200), includeReverted: a['includeReverted'] == true),
      _tool('plan_revert',
          'Undoes one of your plan edits exactly. Refuses if those documents changed since, unless force.',
          {
            'changeId': Schema.string(),
            'force': Schema.bool(),
            'reason': Schema.string(),
          }, required: ['changeId']): (a) => plan.revert(_str(a, 'changeId'), force: a['force'] == true, reason: '${a['reason'] ?? ''}'),
      _tool('schedule_sessions',
          'Fits unscheduled Sessions into free time in their context blocks (tucson_context_blocks), in Standing '
          'Order priority (project order, sequence, dependencies first), on off-shift days only (shift days come '
          'from the calendar), around events with a buffer. Sessions already on the calendar are kept (minimum '
          'disruption; running it again changes nothing). Returns what it placed and why the rest were not, as '
          'one calendar proposal; commit: true commits it at once (Full Permissions, or quote the approval) and '
          'links each Session to its event (scheduledEventId). It also runs daily at 06:30 SGT on the cloud runner.',
          {
            'from': Schema.string(description: 'ISO 8601; default now.'),
            'days': Schema.int(description: 'How far ahead from `from`, 1-28. Default 7.'),
            'commit': Schema.bool(description: 'Commit the proposal now. Default false (propose only).'),
            'approval': Schema.string(description: "The operator's approving words, quoted; omit under Full Permissions."),
            'trigger': Schema.string(description: 'What prompted it (e.g. "after shift", "USO updated").'),
          }): _scheduleSessions,
      _tool('tucson_context_blocks',
          "The operator's context blocks (doctrine §4–5 as data): name, energy tier, local window, rota days "
          '(shift | off1 | off2), the shift marker, the day-1 start, the buffer and which calendar each area\'s '
          'Sessions go in.',
          {}, readOnly: true): (_) async => (await sessions.blocks())?.toFields() ?? {'blocks': null, 'note': 'Not defined yet.'},
      _tool('tucson_set_context_blocks',
          "Replaces the context blocks (only when the operator defines or changes them). Times are local HH:MM.",
          {
            'blocks': Schema.list(items: Schema.object(properties: {
              'name': Schema.string(),
              'tier': Schema.int(description: '1 (peak) … 5 (trough).'),
              'start': Schema.string(description: 'HH:MM local.'),
              'end': Schema.string(description: 'HH:MM local.'),
              'days': Schema.list(items: Schema.string(), description: 'shift | off1 | off2. Default off1, off2.'),
              'note': Schema.string(),
            }, required: ['name', 'start', 'end'])),
            'shiftTitlePrefix': Schema.string(description: 'Default "Shift".'),
            'shiftCalendarId': Schema.string(),
            'offDay1Start': Schema.string(description: 'HH:MM: nothing earlier on off-shift day 1.'),
            'bufferMinutes': Schema.int(),
            'areaCalendars': Schema.object(description: 'area → calendar id.'),
            'defaultCalendar': Schema.string(),
            'utcOffsetMinutes': Schema.int(description: 'Default 480 (Singapore).'),
            'reason': Schema.string(),
          }, required: ['blocks', 'reason']): (a) => sessions.setBlocks(a, reason: '${a['reason'] ?? ''}'),
      _tool('calendar_sync',
          'Mirrors the calendars shown in Google Calendar (14 days back, 90 ahead) into the plan as Event nodes now '
          '(it also runs every 30 minutes and after each commit).',
          {}): (_) => mirror.sync(),
    };
    tools.forEach((tool, handler) => registerTool(tool, _wrap(tool.name, handler)));
  }

  final CalendarApi calendar;
  final NotionApi notion;
  final Firestore db;
  final Schedule schedule;
  final PlanStore plan;
  final CalendarMirror mirror;
  final SessionScheduler sessions;
  final Telemetry? telemetry;
  final DateTime Function() _clock;

  /// The planning fields (USO and Sessions) any node can carry.
  static Map<String, Schema> get _planningFields => {
    'area': Schema.string(description: 'Non-project work: admin | personal | recreational | … (project work is its project\'s).'),
    'sequence': Schema.num(description: 'Order within its project or area in the USO (lower first).'),
    'recurrence': Schema.string(description: 'daily | weekdays | an RRULE (FREQ=WEEKLY;BYDAY=MO,TH) | none.'),
    'estMinutes': Schema.int(description: 'Estimated length (a Session\'s is required).'),
    'objectives': Schema.string(description: 'Outline and objective: what done means.'),
    'context': Schema.object(
      description: 'LETR: what it needs.',
      properties: {
        'block': Schema.string(description: "The operator's context block (from his definitions in tucson_preferences)."),
        'location': Schema.string(),
        'energyTier': Schema.int(description: '1 (peak) … 4 (lowest).'),
        'minBlockMinutes': Schema.int(description: 'Shortest uninterrupted stretch it needs.'),
        'resources': Schema.list(items: Schema.string(), description: 'Docs, repos, tools.'),
      },
    ),
    'scheduledEventId': Schema.string(description: "A Session placed on the calendar: its Event node's id."),
  };

  static Tool _tool(String name, String description, Map<String, Schema> properties,
          {List<String>? required, bool readOnly = false}) =>
      Tool(
        name: name,
        description: description,
        inputSchema: Schema.object(properties: properties, required: required),
        annotations: ToolAnnotations(readOnlyHint: readOnly, destructiveHint: !readOnly),
      );

  /// Turns results and known failures into tool results; logs each call.
  Future<CallToolResult> Function(CallToolRequest) _wrap(
    String tool,
    Future<Object?> Function(Map<String, Object?>) handler,
  ) => (request) async {
    final started = DateTime.now();
    CallToolResult result;
    try {
      result = _json(await handler(request.arguments ?? const {}));
    } on ScheduleError catch (e) {
      result = _error({'error': e.message, 'details': ?e.details});
    } on NotConnected catch (e) {
      result = _error({'error': e.message});
    } on ApiException catch (e) {
      result = _error({'error': e.message});
    } on FormatException catch (e) {
      result = _error({'error': 'Bad input: ${e.message}'});
    } catch (e) {
      telemetry?.error('tools', '$tool failed', {'tool': tool, 'error': '$e'});
      telemetry?.count('tool_errors');
      await telemetry?.flush();
      rethrow;
    }
    final failed = result.isError ?? false;
    telemetry?.log(failed ? Severity.warning : Severity.info, 'tools', '$tool${failed ? ' returned an error' : ''}', {
      'tool': tool,
      'durationMs': DateTime.now().difference(started).inMilliseconds,
    });
    telemetry?.count('tool_calls');
    await telemetry?.flush();
    return result;
  };

  static String _str(Map<String, Object?> a, String key, {String? or}) {
    final v = a[key];
    if (v is String && v.isNotEmpty) return v;
    if (or != null) return or;
    throw FormatException('$key is required');
  }

  static DateTime _time(Map<String, Object?> a, String key) {
    final t = DateTime.tryParse(_str(a, key));
    if (t == null) throw FormatException('$key is not an ISO 8601 time');
    return t;
  }

  static List<String> _calendars(Map<String, Object?> a) {
    final ids = [for (final x in (a['calendarIds'] as List? ?? const [])) '$x'];
    return ids.isEmpty ? const ['primary'] : ids;
  }

  static int _int(Map<String, Object?> a, String key, int fallback, int max) =>
      ((a[key] as num?)?.toInt() ?? fallback).clamp(1, max);

  static Map<String, Object?> _brief(Map<String, dynamic> e) => {
    'id': e['id'],
    'summary': e['summary'],
    'start': e['start'],
    'end': e['end'],
    'status': ?(e['status'] == 'confirmed' ? null : e['status']),
    'location': ?e['location'],
    'description': ?e['description'],
    'transparency': ?e['transparency'],
    'recurringEventId': ?e['recurringEventId'],
    'colorId': ?e['colorId'],
  };

  // ---- Calendar

  Future<Object?> _resolveBranch(Map<String, Object?> a) {
    final outcome = BranchOutcome.values.where((o) => o.name == a['outcome']).firstOrNull;
    if (outcome == null) throw const FormatException('outcome must be taken, rejected or pending');
    return plan.resolve(_str(a, 'linkId'), outcome, reason: '${a['reason'] ?? ''}');
  }

  static List<String> _ids(Map<String, Object?> a, String key) {
    final ids = [for (final x in (a[key] as List? ?? const [])) '$x'];
    if (ids.isEmpty) throw FormatException('$key is required');
    return ids;
  }

  /// After the calendar changed: refresh the plan's mirror (best effort).
  Future<Object?> _thenMirror(Future<Object?> write) async {
    final result = await write;
    try {
      await mirror.sync();
    } catch (e) {
      telemetry?.warning('calendar', 'Mirror after a calendar write failed', {'error': '$e'});
    }
    return result;
  }

  Future<Object?> _listCalendars(Map<String, Object?> a) async => [
    for (final c in await calendar.listCalendars())
      {
        'id': c['id'],
        'name': c['summaryOverride'] ?? c['summary'],
        'timeZone': c['timeZone'],
        'accessRole': c['accessRole'],
        'primary': c['primary'] == true,
      },
  ];

  Future<Object?> _listEvents(Map<String, Object?> a) async {
    final min = _time(a, 'timeMin');
    final max = _time(a, 'timeMax');
    if (!max.isAfter(min)) throw const FormatException('timeMax must be after timeMin');
    if (max.difference(min) > const Duration(days: 62)) {
      throw const FormatException('the window is at most 62 days');
    }
    return {
      for (final id in _calendars(a))
        id: [
          for (final e in await calendar.listEvents(id, timeMin: min, timeMax: max, query: a['query'] as String?))
            _brief(e),
        ],
    };
  }

  Future<Object?> _getEvent(Map<String, Object?> a) async {
    final id = _str(a, 'calendarId', or: 'primary');
    final e = await calendar.getEvent(id, _str(a, 'eventId'));
    if (e == null) throw ScheduleError('No event ${a['eventId']} on $id.');
    return e;
  }

  Future<Object?> _changesSince(Map<String, Object?> a) async {
    final since = _time(a, 'since');
    final own = await schedule.ownWrites();
    return {
      for (final id in _calendars(a))
        id: [
          for (final e in await calendar.listEvents(id, updatedMin: since, showDeleted: true))
            {
              ..._brief(e),
              'updated': e['updated'],
              'byTucson': own.etags.contains(e['etag']) ||
                  (e['status'] == 'cancelled' && own.deleted.contains(e['id'])),
            },
        ],
    };
  }

  Future<Object?> _propose(Map<String, Object?> a) async {
    final changes = a['changes'];
    if (changes is! List) throw const FormatException('changes must be a list');
    return schedule.propose(
      summary: _str(a, 'summary'),
      reason: _str(a, 'reason'),
      trigger: a['trigger'] as String?,
      changes: [for (final c in changes) Change.fromJson((c as Map).cast<String, dynamic>())],
    );
  }

  Future<Object?> _commit(Map<String, Object?> a) async =>
      _thenMirror(schedule.commit(_str(a, 'proposalId'), approval: await _approval(a)));

  /// This process's environment (`VA_MESSAGE_ID`: the turn that started it).
  final Map<String, String> environment;

  /// The approval to record: the operator's quoted words, or — in a turn with
  /// Full Permissions Granted, which this server checks itself — the grant.
  Future<String> _approval(Map<String, Object?> a) async {
    final said = (a['approval'] is String ? a['approval'] as String : '').trim();
    final granted = await FullPermissions.grantedThread(db, environment: environment);
    if (granted != null) {
      final grant = FullPermissions.approval(granted);
      return said.isEmpty || said.toLowerCase().startsWith('full permissions') ? grant : '$said ($grant)';
    }
    if (said.isEmpty || said.toLowerCase().startsWith('full permissions')) {
      throw const FormatException('approval: quote the operator approving this (this conversation does not have '
          'Full Permissions Granted).');
    }
    return said;
  }


  Future<Object?> _versions(Map<String, Object?> a) => schedule.versions(limit: _int(a, 'limit', 20, 200));

  Future<Object?> _rollback(Map<String, Object?> a) =>
      _thenMirror(schedule.rollback(_str(a, 'versionId'), reason: _str(a, 'reason'), force: a['force'] == true));

  // ---- The override and preference log

  Future<Object?> _logOverride(Map<String, Object?> a) async {
    final source = _str(a, 'rationaleSource');
    if (source != 'stated' && source != 'inferred') throw const FormatException('rationaleSource: stated | inferred');
    final doc = await db.add(TucsonCollections.overrides, {
      'situation': _str(a, 'situation'),
      'proposed': _str(a, 'proposed'),
      'actual': _str(a, 'actual'),
      'rationale': _str(a, 'rationale'),
      'rationaleSource': source,
      'proposalId': ?a['proposalId'] as String?,
      'at': _clock(),
    });
    return {'overrideId': doc.id};
  }

  Future<Object?> _overrides(Map<String, Object?> a) async {
    final docs = await db.list(TucsonCollections.overrides);
    docs.sort((x, y) => (y.data['at'] as DateTime).compareTo(x.data['at'] as DateTime));
    return [for (final d in docs.take(_int(a, 'limit', 50, 500))) {'id': d.id, ...d.data}];
  }

  Future<Object?> _setPreference(Map<String, Object?> a) async {
    final status = _str(a, 'status');
    if (!const {'candidate', 'confirmed', 'retired'}.contains(status)) {
      throw const FormatException('status: candidate | confirmed | retired');
    }
    final data = {
      'rule': _str(a, 'rule'),
      'status': status,
      'evidence': ?a['evidence'] as String?,
      'updatedAt': _clock(),
    };
    final id = a['id'] as String?;
    if (id == null) return {'id': (await db.add(TucsonCollections.preferences, data)).id};
    if (id.contains('/') || id == ContextBlocks.docId || await db.get('${TucsonCollections.preferences}/$id') == null) {
      throw ScheduleError('No preference "$id".');
    }
    await db.set('${TucsonCollections.preferences}/$id', data, mask: data.keys.toList());
    return {'id': id};
  }

  Future<Object?> _preferences(Map<String, Object?> a) async => [
    for (final d in await db.list(TucsonCollections.preferences))
      if (d.id != ContextBlocks.docId && (a['includeRetired'] == true || d.data['status'] != 'retired')) {'id': d.id, ...d.data},
  ];

  Future<Object?> _scheduleSessions(Map<String, Object?> a) async {
    final from = a['from'] is String ? DateTime.parse(a['from'] as String) : _clock();
    final days = _int(a, 'days', 7, 28);
    final approval = a['commit'] == true ? await _approval(a) : null;
    final run = sessions.run(from: from, to: from.add(Duration(days: days)), approval: approval, trigger: '${a['trigger'] ?? ''}');
    return approval == null ? run : _thenMirror(run);
  }

  // ---- Notion

  Future<Object?> _notionWorkspaces(Map<String, Object?> a) async {
    final all = await notion.workspaces();
    if (all.isEmpty) throw NotConnected(NotionApi.notConnected);
    return [for (final w in all) {'id': w.id, 'name': w.name, 'writeRoot': w.root}];
  }

  Future<Object?> _notionSearch(Map<String, Object?> a) async {
    final only = a['workspace'] is String ? await notion.workspace(a['workspace'] as String) : null;
    return [
      for (final r in await notion.search(a['query'] as String? ?? '',
          type: a['type'] as String?, limit: _int(a, 'limit', 20, 100), only: only))
        {
          'id': r.hit['id'],
          'type': r.hit['object'],
          'title': pageTitle(r.hit),
          'workspace': r.ws.name,
          'url': r.hit['url'],
          'lastEdited': r.hit['last_edited_time'],
        },
    ];
  }

  Future<Object?> _notionRead(Map<String, Object?> a) async {
    final id = _str(a, 'id');
    final ws = await notion.locate(id);
    Map<String, dynamic> page;
    try {
      page = await notion.page(ws, id);
    } on ApiException catch (e) {
      if (e.status != 400 && e.status != 404) rethrow;
      final db = await notion.database(ws, id);
      return {
        'type': 'database',
        'id': db['id'],
        'title': pageTitle(db),
        'workspace': ws.name,
        'url': db['url'],
        'properties': {
          for (final e in ((db['properties'] as Map?) ?? const {}).entries) e.key: (e.value as Map)['type'],
        },
      };
    }
    final lines = <String>[];
    Future<void> walk(String blockId, String indent, int depth) async {
      for (final b in await notion.children(ws, blockId)) {
        lines.add('$indent${blockLine(b)}');
        // A table's rows are its children: always read them, however deep.
        final deeper = depth < 2 || b['type'] == 'table';
        if (b['has_children'] == true && deeper && b['type'] != 'child_page' && b['type'] != 'child_database') {
          await walk(b['id'] as String, '$indent  ', depth + 1);
        }
        if (lines.length > 1500) return;
      }
    }
    await walk(id, '', 0);
    return {
      'type': 'page',
      'id': page['id'],
      'title': pageTitle(page),
      'workspace': ws.name,
      'url': page['url'],
      'lastEdited': page['last_edited_time'],
      'properties': {
        for (final e in ((page['properties'] as Map?) ?? const {}).entries)
          e.key: propertyValue((e.value as Map).cast<String, dynamic>()),
      },
      'content': lines.join('\n'),
      'writable': await notion.underRoot(ws, id),
    };
  }

  Future<Object?> _notionQuery(Map<String, Object?> a) async {
    final id = _str(a, 'databaseId');
    final ws = await notion.locate(id);
    return [
      for (final r in await notion.queryDatabase(ws, id,
          filter: a['filter'], sorts: a['sorts'], limit: _int(a, 'limit', 100, 1000)))
        {
          'id': r['id'],
          'url': r['url'],
          'lastEdited': r['last_edited_time'],
          for (final e in ((r['properties'] as Map?) ?? const {}).entries)
            e.key as String: propertyValue((e.value as Map).cast<String, dynamic>()),
        },
    ];
  }

  /// The workspace holding [id], when [id] is beneath its write root.
  Future<NotionWorkspace> _writable(String id) async {
    final ws = await notion.locate(id);
    if (!await notion.underRoot(ws, id)) {
      throw ScheduleError(ws.root == null
          ? 'Refused: workspace ${ws.name} is read-only for TUCSON (no write root).'
          : 'Refused: $id is not beneath the write root of ${ws.name}. TUCSON writes only there.');
    }
    return ws;
  }

  Future<Object?> _notionCreate(Map<String, Object?> a) async {
    final parentId = _str(a, 'parentId');
    final ws = await _writable(parentId);
    final title = [
      {'type': 'text', 'text': {'content': _str(a, 'title')}},
    ];
    final extra = (a['properties'] as Map?)?.cast<String, dynamic>() ?? const {};
    Map<String, dynamic> body;
    try {
      final db = await notion.database(ws, parentId);
      final titleProp = ((db['properties'] as Map).entries
          .firstWhere((e) => (e.value as Map)['type'] == 'title')).key as String;
      body = {
        'parent': {'database_id': parentId},
        'properties': {...extra, titleProp: {'title': title}},
      };
    } on ApiException {
      body = {
        'parent': {'page_id': parentId},
        'properties': {'title': {'title': title}},
      };
    }
    final content = a['content'] as String?;
    if (content != null) body['children'] = textToBlocks(content).take(100).toList();
    final page = await notion.createPage(ws, body);
    return {'id': page['id'], 'url': page['url'], 'workspace': ws.name};
  }

  Future<Object?> _notionAppend(Map<String, Object?> a) async {
    final id = _str(a, 'pageId');
    final ws = await _writable(id);
    final blocks = textToBlocks(_str(a, 'content'));
    for (var i = 0; i < blocks.length; i += 100) {
      await notion.appendChildren(ws, id, blocks.sublist(i, i + 100 > blocks.length ? blocks.length : i + 100));
    }
    return {'appended': blocks.length};
  }

  Future<Object?> _notionUpdate(Map<String, Object?> a) async {
    final id = _str(a, 'pageId');
    final props = a['properties'];
    if (props is! Map) throw const FormatException('properties must be an object');
    final ws = await _writable(id);
    final page = await notion.updatePage(ws, id, props.cast<String, dynamic>());
    return {'id': page['id'], 'lastEdited': page['last_edited_time']};
  }

  static CallToolResult _json(Object? value) => CallToolResult(content: [
    TextContent(text: const JsonEncoder.withIndent(' ').convert(_plain(value))),
  ]);

  static CallToolResult _error(Object value) => CallToolResult(
    content: [TextContent(text: const JsonEncoder.withIndent(' ').convert(_plain(value)))],
    isError: true,
  );

  static Object? _plain(Object? v) => switch (v) {
    DateTime t => t.toUtc().toIso8601String(),
    Map m => {for (final e in m.entries) '${e.key}': _plain(e.value)},
    Iterable l => [for (final x in l) _plain(x)],
    _ => v,
  };
}
