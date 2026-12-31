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
import 'src/ifs.dart';
import 'src/plan.dart';
import 'src/plan_model.dart';
import 'src/proposals.dart';
import 'src/reconcile.dart';
import 'src/reminder_store.dart';
import 'src/rollouts.dart';
import 'src/schedule.dart';
import 'src/sessions.dart';

export 'src/backup.dart';
export 'src/calendar_api.dart';
export 'src/calendar_mirror.dart';
export 'src/credentials.dart';
export 'src/ifs.dart';
export 'src/move.dart';
export 'src/plan.dart';
export 'src/plan_model.dart';
export 'src/proposals.dart';
export 'src/reactions.dart';
export 'src/reconcile.dart';
export 'src/reminder_store.dart';
export 'src/reminders.dart';
export 'src/rollouts.dart';
export 'src/schedule.dart';
export 'src/sessions.dart';
export 'src/updates.dart';

base class TucsonServer extends MCPServer with ToolsSupport {
  TucsonServer(
    super.channel, {
    required this.calendar,
    required this.db,
    this.telemetry,
    DateTime Function()? clock,
    Map<String, String>? environment,
  }) : _clock = clock ?? DateTime.now,
       environment = environment ?? Platform.environment,
       schedule = Schedule(calendar, db, clock: clock),
       plan = PlanStore(db, clock: clock),
       mirror = CalendarMirror(calendar, db, clock: clock),
       proposals = Proposals(db, Schedule(calendar, db, clock: clock), CalendarMirror(calendar, db, clock: clock), clock: clock),
       super.fromStreamChannel(
         implementation: Implementation(name: 'tucson', version: '0.1.0'),
         instructions:
             "The operator's Google Calendar, for TUCSON (Notion is on va-mesh's notion_* tools). Change the "
             'schedule with calendar_propose, without asking: it is applied at once, or drawn on his canvas when he '
             'has TUCSON open (and goes through by itself after he leaves). Only what is his alone to allow (other '
             "people's events, whole series, invitations) waits for him. "
             'Every change is a version: calendar_versions and calendar_rollback. '
          "The operator's plan (goals → Sessions, dependencies, conditional branches; only Milestones, Deliverables, Sessions "
          'and Events have a time, a Task has a due date) is in plan_overview; follow taken branches, treat contingent items '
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
          'Changes the schedule: Google Calendar and the plan together, all or nothing, as one version. Checked against '
          'the live calendar, then: applied at once when he does not have TUCSON open (status applied, versionId); when '
          'he does, drawn on his canvas with your reasons (status waiting): he allows, rejects or advises, or it goes '
          'through by itself two minutes after he leaves. Never ask first, and never wait for it. What is his alone to '
          "allow (an event with other people or someone else's, deleting a whole series, inviting people) makes the "
          'whole proposal wait for him: put it in one of its own. When he advised on a proposal, send the better one '
          'with revises.',
          {
            'summary': Schema.string(description: 'One line: what changes.'),
            'reason': Schema.string(description: 'Why, tied to a constraint, deadline, priority or energy tier.'),
            'trigger': Schema.string(description: "The operator's message that prompted it."),
            'revises': Schema.string(description: 'The proposalId this one replaces (he advised on it).'),
            'changes': Schema.list(
              description: 'Applied together, in order, all or nothing.',
              items: Schema.object(properties: {
                'action': Schema.string(description: 'create | update | delete (a calendar event) | plan_create | plan_update | plan_delete (a node that is only in the plan).'),
                'nodeId': Schema.string(description: 'For plan_update and plan_delete.'),
                'node': Schema.object(description: 'For plan_create and plan_update: the fields of plan_create_node / plan_update_node (startAt, endAt, dueAt, title, kind, parentId, clear, …).'),
                'calendarId': Schema.string(description: 'Default primary.'),
                'eventId': Schema.string(description: 'For update and delete.'),
                'event': Schema.object(
                  description: 'Calendar API event fields. create: summary, start, end (and optional description, '
                      'location, colorId, transparency, reminders). For the time of a Session, Milestone or Deliverable, add '
                      '"extendedProperties": {"private": {"tucsonNode": "<node id>"}}: that node holds it (never a Task: give the '
                      'time to a Session of it). '
                      'update: only the fields to change. '
                      'Times as {"dateTime": "...+08:00", "timeZone": "Asia/Singapore"} or {"date": "YYYY-MM-DD"}.',
                ),
                'why': Schema.string(description: 'The reason for this one, in a few words: he sees it on the canvas.'),
              }, required: ['action']),
            ),
          }, required: ['summary', 'reason', 'changes']): _propose,
      _tool('calendar_commit',
          'Applies a waiting proposal now, because he said yes to it in this conversation. Rarely needed: proposals go '
          'through by themselves (calendar_propose). One that is his alone to allow needs his own words, quoted; Full '
          'Permissions do not cover it. Refuses if any event changed since the proposal.',
          {
            'proposalId': Schema.string(),
            'approval': Schema.string(description: "The operator's approving words, quoted."),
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
      _tool('plan_overview',
          "The operator's plan from the TUCSON app, interpreted: every open node (goal, subgoal, strategy, project, milestone, "
          'deliverable, stratagem, task, session, event, decision, note) with its times and flags — offPlan (only behind a rejected '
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
          'Adds a node to the plan. It must hang from a level above that may hold it: subgoal (goal), strategy (subgoal, goal), '
          'project (strategy, subgoal, goal), milestone (project), deliverable (milestone, project), stratagem (deliverable, '
          'milestone), task (stratagem, deliverable, milestone), session (task). Give parentId; only a goal, an event, a decision, a '
          'note, and a task with an area or a recurrence need none. A time (startAt) only for a milestone, deliverable, session or '
          'event; everything else has dueAt. Goes on the named canvas (default: the first Flow canvas), next to its parent '
          'when parentId is given (and linked from it: kind inferred — broader → narrower is a breakdown, out of a '
          'decision a branch, else a dependency — or linkKind), or at x/y.',
          {
            'kind': Schema.string(description: '${NodeKind.values.map((k) => k.name).join(' | ')}. Default task.'),
            'title': Schema.string(),
            'calendarId': Schema.string(description: 'With rollouts: the calendar its event goes in once one of them is taken.'),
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
          "calendar's title and times (move it with calendar_propose). kind: an Event that is work becomes a session (with "
          'parentId: of that Task, or of a new Task under that Milestone or Deliverable) and keeps its time and Google event. '
          'parentId: hangs it there instead. outcome: what came of a Session.',
          {
            'id': Schema.string(),
            'kind': Schema.string(),
            'parentId': Schema.string(description: 'Its new parent in the breakdown.'),
            'status': Schema.string(),
            'title': Schema.string(),
            'priority': Schema.int(),
            'notes': Schema.string(),
            'startAt': Schema.string(),
            'endAt': Schema.string(),
            'dueAt': Schema.string(),
            ..._planningFields,
            'outcome': Schema.object(description: 'A session\'s: {result: done | partly | failed | blocked, text, refs: [soc:…, forge:…, a URL]}. done closes it.'),
            'clear': Schema.list(items: Schema.string(), description: 'Fields to clear: startAt, endAt, dueAt, or a planning field.'),
            'reason': Schema.string(),
          }, required: ['id']): (a) {
        final edit = plan.updateNode(_str(a, 'id'), a);
        return a['rollouts'] is List ? _following(edit) : edit;
      },
      _tool('uso_get',
          'The Unified Standing Order, computed from the plan: pinboard (pinned by hand), then threads of work side by side (one a project, '
          'by priority, and one an area for work outside projects; merged and named as he set them), each with its open Deliverables and '
          'their Tasks for the next horizonDays in sequence order (dependencies first; blocked and after say what waits), then everyday '
          'and recurring work. Order only: no times, and never Sessions (schedule_queue has those without a time).',
          {'horizonDays': Schema.int(description: 'Default 21.')}, readOnly: true): (a) => plan.uso(horizonDays: _int(a, 'horizonDays', 21, 120)),
      _tool('uso_threads',
          'Merges, names, orders and hides the threads of the Standing Order: these come first, in this order; every other project and area is a '
          'thread of its own after them. Replaces the setting ([]: none).',
          {
            'threads': Schema.list(items: Schema.object(properties: {
              'name': Schema.string(description: "Empty: its first member's name."),
              'members': Schema.list(items: Schema.string(), description: 'project:<node id> | area:<area>; several: one thread.'),
              'hidden': Schema.bool(description: 'He put the column away: keep it so.'),
            })),
            'reason': Schema.string(),
          }, required: ['threads']): (a) => plan.usoThreads(a['threads'] is List ? a['threads'] as List : const [], reason: '${a['reason'] ?? ''}'),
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
          'priority); pinboard: true reorders the pinboard instead. Project priorities stay as the operator set them. A new '
          'order changes no time: where Sessions have theirs already, exchanging them is proposed to him.',
          {
            'ids': Schema.list(items: Schema.string()),
            'pinboard': Schema.bool(),
            'reason': Schema.string(),
          }, required: ['ids']): (a) => plan.usoReorder(_ids(a, 'ids'), pinboard: a['pinboard'] == true, reason: '${a['reason'] ?? ''}'),
      _tool('plan_frontload',
          'Frontloading (Planning Protocol 3), applied atomically and logged as one change: for each task, its '
          'objectives, context (LETR), estimate and area; and Sessions (one for a simple Task, several of at most 2 h for a complex one) — '
          'date-agnostic work units (no start or end) with estMinutes, objectives and context, linked from the task '
          'and from any other tasks they serve. What to write is your judgement; this only applies it.',
          {
            'items': Schema.list(
              items: Schema.object(properties: {
                'taskId': Schema.string(),
                ..._planningFields,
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
      _tool('plan_add_sessions',
          'The last step of processing: gives Tasks that have none their Sessions, without a time: one for a simple Task, several smaller '
          "ones by its estimate for a longer one. Those of software work are Ironforge's. For Sessions with objectives of their own: plan_frontload.",
          {
            'taskIds': Schema.list(items: Schema.string()),
            'minutes': Schema.int(description: "Instead of each Task's estMinutes."),
            'reason': Schema.string(),
          }, required: ['taskIds']): (a) => plan.addSessions(_ids(a, 'taskIds'), minutes: (a['minutes'] as num?)?.toInt(), reason: '${a['reason'] ?? ''}'),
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
      _tool('rollout_list',
          'The Rollouts: possible sequences of events, each with its preconditions, status (possible, taken, rejected), its '
          'own nodes, the Default ones it leaves out, and overlaps within its sequence. What is in no Rollout is Default: '
          'the same in all of them.', {}, readOnly: true): (_) => rollouts.list(),
      _tool('rollout_create',
          'Adds a possible sequence of events, told apart by its preconditions. Give it nodes with rollout_update add, or '
          'rollouts on plan_create_node (with calendarId: where its events go once it is taken). Until then they stay out '
          'of Google Calendar.',
          {
            'name': Schema.string(),
            'conditions': Schema.list(items: Schema.string(), description: 'What must be true for it ("leave approved").'),
            'alternativeTo': Schema.string(description: 'A Rollout (id or name) it excludes: taking one rejects the other.'),
            'copy': Schema.bool(description: "Start from copies of that Rollout's events."),
            'branchLinkId': Schema.string(description: 'The branch it goes with: then the branch\'s outcome is its status.'),
            'notes': Schema.string(),
            'contingency': Schema.string(description: 'The SOC contingency it comes from, soc:<block id> (empty: none).'),
            'reason': Schema.string(),
          }, required: ['name', 'conditions']): (a) => rollouts.create(a),
      _tool('rollout_update', 'Changes a Rollout: name, conditions, notes, order, what is in it and which Default events it leaves out.', {
        'rollout': Schema.string(description: 'Id or name.'),
        'name': Schema.string(),
        'conditions': Schema.list(items: Schema.string()),
        'notes': Schema.string(),
        'contingency': Schema.string(description: 'The SOC contingency it comes from, soc:<block id> (empty: none).'),
        'order': Schema.num(),
        'alternativeTo': Schema.string(),
        'branchLinkId': Schema.string(),
        'add': Schema.list(items: Schema.string(), description: 'Node ids to put in it (a Default one then is only in it).'),
        'remove': Schema.list(items: Schema.string(), description: 'Node ids to take out (in no Rollout left: Default).'),
        'leaveOut': Schema.list(items: Schema.string(), description: 'Default node ids that do not happen in it.'),
        'putBack': Schema.list(items: Schema.string()),
        'reason': Schema.string(),
      }, required: ['rollout']): (a) => _thenMirror(rollouts.update(_str(a, 'rollout'), a)),
      _tool('rollout_delete', 'Deletes a Rollout with what is only in it (a taken one leaves its events as Default).', {
        'rollout': Schema.string(description: 'Id or name.'),
        'reason': Schema.string(),
      }, required: ['rollout']): (a) => _thenMirror(rollouts.delete(_str(a, 'rollout'), reason: '${a['reason'] ?? ''}')),
      _tool('rollout_resolve',
          'Records what happened: taken (its events go into Google Calendar, its alternatives and what it leaves out come '
          'off the plan), rejected, or possible again.',
          {
            'rollout': Schema.string(description: 'Id or name.'),
            'status': Schema.string(description: 'taken | rejected | possible'),
            'reason': Schema.string(),
          }, required: ['rollout', 'status']): (a) {
        final status = RolloutStatus.values.where((s) => s.name == a['status']).firstOrNull ?? (throw const FormatException('status: taken | rejected | possible'));
        return _thenMirror(rollouts.resolve(_str(a, 'rollout'), status, reason: '${a['reason'] ?? ''}'));
      },
      _tool('processing_list',
          'T-processing: what is still to be broken down, level by level, as the operator sees it: what he put there, your questions, and '
          'what the audit finds now (noParent; noChildren: nothing of the next level under it; wrongLevel; looksLikeWork: an Event that '
          'reads like work; doesNotAddUp: estimates or dates that do not fit), each with a suggestion. It never sets a time: '
          'schedule_queue has what waits for one.',
          {
            'snoozed': Schema.bool(description: 'Also what is snoozed.'),
            'limit': Schema.int(description: 'Default 100.'),
          }, readOnly: true): (a) => plan.processing(snoozed: a['snoozed'] == true, limit: _int(a, 'limit', 100, 500)),
      _tool('processing_add',
          'Files nodes on the Processing list for the operator, with what you would do. This is where a question goes '
          'when you are not sure; what you are sure of, do. Refused when he answered it already.',
          {
            'nodeIds': Schema.list(items: Schema.string()),
            'reason': Schema.string(description: '${ProcessingReason.values.where((r) => r != ProcessingReason.unscheduled).map((r) => r.name).join(' | ')}. Default added.'),
            'detail': Schema.string(description: 'One line on why, for him.'),
            'suggestion': Schema.object(description: 'One tap accepts it.', properties: {
              'action': Schema.string(description: 'parent | convert | merge | drop | breakdown | unlink | done'),
              'text': Schema.string(description: 'What he reads: "Put under Milestone …".'),
              'params': Schema.object(description: 'parent: parentId. convert: kind, parentId. merge: keepId, dropId. '
                  'breakdown: children [{title, kind, estMinutes}], what you would put beneath it: he changes, accepts or rejects each.'),
            }),
            'why': Schema.string(),
          }, required: ['nodeIds']): (a) => plan.addProcessing(_ids(a, 'nodeIds'), a),
      _tool('processing_answer',
          'Takes nodes off the Processing list after the operator answered (or you dealt with it): done (dealt with, or '
          'fine as it is), event (it really is an event: remembered for its name or series), snooze (until).',
          {
            'nodeIds': Schema.list(items: Schema.string()),
            'answer': Schema.string(description: 'done | event | snooze'),
            'note': Schema.string(description: 'His answer in words.'),
            'until': Schema.string(description: 'For snooze: ISO 8601.'),
            'reason': Schema.string(),
          }, required: ['nodeIds', 'answer']): (a) => plan.answerProcessing(_ids(a, 'nodeIds'), a),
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
          'Fits his unscheduled Sessions (never a Task, nor an Ironforge Session: ifs_plan) into free time in their contexts (context_list: '
          "context.block by name, else energyTier), in the Standing Order's order, dependencies first, before their due dates while there is "
          'room (late says when there was not), on off-shift days only (shift days come '
          'from the calendar), around events with a buffer. Sessions already on the calendar are kept (minimum '
          'disruption; running it again changes nothing); so are those he took off or turned down in the last day. '
          'Returns what it placed and why the rest were not; the placements go through calendar_propose\'s way '
          '(applied at once, or on his canvas). It also runs daily at 06:30 SGT on the cloud runner.',
          {
            'from': Schema.string(description: 'ISO 8601; default now.'),
            'days': Schema.int(description: 'How far ahead from `from`, 1-28. Default 7.'),
            'dryRun': Schema.bool(description: 'Only say where they would go. Default false.'),
            'trigger': Schema.string(description: 'What prompted it (e.g. "after shift", "USO updated").'),
          }): _scheduleSessions,
      _tool('schedule_queue', 'What waits for a time: Sessions, and what was taken off the calendar.', {}, readOnly: true): (_) => plan.queue(),
      _tool('ifs_plan',
          "Plans Ironforge's Sessions (executor ironforge): a start and length in a lane of their own, no Google event, none of his time. In the "
          "Standing Order's order, spread over the days and, where there is not enough, over the weeks by the room in the Claude accounts "
          '(weeks: roomUsd and plannedUsd, at API prices); never more than there is. guess: too few finished sessions to know what it uses; guessedCapUsd: what an account\'s week holds is a first figure. '
          'Runs by itself daily and when there are new ones. A planned start is not a start: Ironforge begins only under a signed Deliverable.',
          {'dryRun': Schema.bool(description: 'Only say what it would plan. Default false.')}): (a) => ifs.run(dryRun: a['dryRun'] == true),
      _tool('tucson_reminder_settings',
          "The operator's push-reminder settings: per calendar TUCSON's default reminders (null: none set), the Session and deadline "
          "defaults, and the presets. Only what he set in TUCSON is pushed: a node's own reminders, or these defaults; Google "
          "Calendar's own popups are Google's.",
          {}, readOnly: true): (_) => _reminderSettings(),
      _tool('tucson_set_reminder_settings',
          'Changes the reminder settings (only what is given; only on the operator\'s say-so). Reminders in the '
          'short forms of plan_update_node.reminders.',
          {
            'calendars': Schema.object(description: 'Calendar id → TUCSON default reminders (a list; [] = none; null = unset).'),
            'sessions': Schema.list(items: Schema.string(), description: 'Default for unplaced Sessions.'),
            'deadlines': Schema.list(items: Schema.string(), description: 'Default for anything due (e.g. 1d@09:00 due, 0d@09:00 due).'),
            'presets': Schema.list(
              items: Schema.object(properties: {'name': Schema.string(), 'reminders': Schema.list(items: Schema.string())}),
              description: 'Replaces the presets.',
            ),
          }): _setReminderSettings,
      _tool('context_list',
          'The contexts (LETR: location, energy tier 1–5, uninterrupted time, resources) with their rules, the shared settings, and what '
          'they come to between from and to: each stretch of time with its context, energy, what changed it and why.',
          {
            'from': Schema.string(description: 'ISO 8601; default now.'),
            'to': Schema.string(description: 'Default two days on; at most 60.'),
          }, readOnly: true): (a) => plan.contexts(from: _isoTime(a, 'from'), to: _isoTime(a, 'to')),
      _tool('context_save',
          'Adds a context, or changes the one named in context (only what is given). With a tier it says what the time is; with a '
          'tierDelta it changes what others say (coffee: -1). Where they overlap, priority decides; tierDeltas add up within ±2. '
          'Work these out from his calendar and overrides yourself: marked as yours, with your reason; he can edit or revert them.',
          {
            'context': Schema.string(description: 'Id or name of the one to change; leave out for a new one.'),
            'name': Schema.string(),
            'color': Schema.string(description: '#rrggbb (default by tier).'),
            'priority': Schema.int(description: 'Higher decides. The usual hours have 10, "on shift" 20.'),
            'location': Schema.string(),
            'tier': Schema.int(description: 'Energy 1 (peak) … 5 (trough).'),
            'tierDelta': Schema.int(description: '-2 … 2; negative is better.'),
            'minBlockMinutes': Schema.int(description: 'The uninterrupted stretch to count on.'),
            'interruptible': Schema.bool(description: 'Interruptible work only.'),
            'resources': Schema.list(items: Schema.string()),
            'rules': Schema.list(items: _contextRule, description: 'When it holds (replaces its rules).'),
            'addRules': Schema.list(items: _contextRule, description: 'Added to its rules: a range for one day.'),
            'addExcept': Schema.list(items: Schema.object(properties: {'from': Schema.string(), 'to': Schema.string()}), description: 'Stretches (ISO 8601) it does not hold for.'),
            'advisory': Schema.bool(description: 'Shown, but schedule_sessions does not go by it.'),
            'enabled': Schema.bool(),
            'notes': Schema.string(),
            'clear': Schema.list(items: Schema.string(), description: 'Fields to empty: location, tier, tierDelta, minBlockMinutes, interruptible, except …'),
            'reason': Schema.string(description: 'What it rests on: the pattern you saw, his words.'),
          }, required: ['reason']): (a) => plan.saveContext(a),
      _tool('context_delete', 'Deletes a context.', {
        'context': Schema.string(description: 'Id or name.'),
        'reason': Schema.string(),
      }, required: ['context', 'reason']): (a) => plan.deleteContext(_str(a, 'context'), reason: '${a['reason'] ?? ''}'),
      _tool('context_settings', 'Changes what all contexts and schedule_sessions share (only what is given).', {
        'shiftTitlePrefix': Schema.string(description: 'What marks a shift day (default "Shift").'),
        'shiftCalendarId': Schema.string(),
        'offDay1Start': Schema.string(description: 'HH:MM: the usual hours start no earlier on off-shift day 1.'),
        'bufferMinutes': Schema.int(description: 'Kept free around events.'),
        'areaCalendars': Schema.object(description: 'Area → the calendar its Sessions go in.'),
        'defaultCalendar': Schema.string(),
        'reason': Schema.string(),
      }, required: ['reason']): (a) => plan.saveContextSettings(a),
      _tool('calendar_sync',
          'Mirrors the calendars shown in Google Calendar (14 days back, 90 ahead) into the plan now (it also runs '
          'every 30 minutes and after each commit). One object is one node: an event made for a Session, Milestone or Deliverable '
          '(extendedProperties.private.tucsonNode) is that node\'s own; the rest are Event nodes. An open one whose event was deleted '
          'in Google waits for a time again (schedule_queue).',
          {}): (_) => mirror.sync(),
      _tool('calendar_reconcile',
          'Finds what is in the plan twice (an Event that is a Session\'s, two Events for one thing) and '
          'makes each pair one object: sure pairs are merged and a second Google event deleted, doubtful ones go on '
          'the Processing list. Default a dry run: read it first. Undo: plan_revert the planChanges and '
          'calendar_rollback the calendarVersions. It also runs by itself after the calendar changes.',
          {
            'apply': Schema.bool(description: 'Merge. Default false (dry run).'),
            'all': Schema.bool(description: 'The whole plan, not only the last two weeks and what is to come.'),
          }): (a) => Reconcile(db, plan, schedule, calendar, clock: _clock).run(apply: a['apply'] == true, all: a['all'] == true),
    };
    tools.forEach((tool, handler) => registerTool(tool, _wrap(tool.name, handler)));
  }

  final CalendarApi calendar;
  final Firestore db;
  final Schedule schedule;
  final PlanStore plan;
  final CalendarMirror mirror;
  final Proposals proposals;
  late final SessionScheduler sessions = SessionScheduler(db, plan, proposals, clock: _clock);
  late final IfsScheduler ifs = IfsScheduler(db, plan, clock: _clock);
  late final rollouts = RolloutService(plan, schedule, calendar, clock: _clock);
  final Telemetry? telemetry;
  final DateTime Function() _clock;

  Future<Map<String, Object?>> _reminderSettings() async {
    final store = ReminderStore(db);
    final (s, status) = await (store.settings(), db.get(CalendarMirror.statusPath)).wait;
    List<String> shorts(List<Reminder> l) => [for (final r in l) r.short];
    return {
      'calendars': [
        for (final c in (status?.data['calendarList'] as List? ?? const []))
          if (c is Map)
            {
              'id': c['id'],
              'name': c['name'],
              'tucsonDefault': s.calendars[c['id']] == null ? null : shorts(s.calendars[c['id']]!),
            },
      ],
      'sessions': shorts(s.sessions),
      'deadlines': shorts(s.deadlines),
      'presets': [for (final p in s.presets) {'name': p.name, 'reminders': shorts(p.reminders)}],
    };
  }

  Future<Map<String, Object?>> _setReminderSettings(Map<String, Object?> a) async {
    final store = ReminderStore(db);
    var s = await store.settings();
    List<Reminder> list(Object? v, String what) =>
        v is List ? Reminder.parseList(v) : throw FormatException('$what: a list of reminders');
    if (a['calendars'] case final Map m) {
      final cals = {...s.calendars};
      for (final e in m.entries) {
        if (e.value == null) {
          cals.remove('${e.key}');
        } else {
          cals['${e.key}'] = list(e.value, 'calendars.${e.key}');
        }
      }
      s = s.copyWith(calendars: cals);
    }
    if (a.containsKey('sessions')) s = s.copyWith(sessions: list(a['sessions'], 'sessions'));
    if (a.containsKey('deadlines')) s = s.copyWith(deadlines: list(a['deadlines'], 'deadlines'));
    if (a['presets'] case final List ps) {
      s = s.copyWith(presets: [
        for (final p in ps)
          if (p is Map && p['name'] is String && (p['name'] as String).trim().isNotEmpty)
            ReminderPreset(name: (p['name'] as String).trim(), reminders: list(p['reminders'] ?? const [], 'presets.reminders')),
      ]);
    }
    await store.save(s);
    final moved = await store.restampIfChanged(s, _clock().toUtc());
    return {...await _reminderSettings(), 'nodesRestamped': moved};
  }

  static Schema get _contextRule => Schema.object(properties: {
    'type': Schema.string(description: 'window (hours on days) | event (around events, or after another context) | range (once).'),
    'days': Schema.list(items: Schema.string(), description: 'shift | off1 | off2, mon … sun; none: every day.'),
    'start': Schema.string(description: 'window: HH:MM.'),
    'end': Schema.string(description: 'window: HH:MM (at or before start: the next day).'),
    'match': Schema.string(description: 'event: words of the titles meant, comma-separated ("coffee, espresso").'),
    'calendarId': Schema.string(),
    'after': Schema.string(description: 'event: another context (id or name) instead of match.'),
    'fromStart': Schema.bool(description: "event: counted from its start (default: its end)."),
    'fromMinutes': Schema.int(),
    'toMinutes': Schema.int(),
    'from': Schema.string(description: 'range: ISO 8601.'),
    'to': Schema.string(description: 'range: ISO 8601.'),
    'conditions': Schema.list(description: 'All must hold.', items: Schema.object(properties: {
      'match': Schema.string(description: 'Events meant: "nap, exercise".'),
      'sameDay': Schema.bool(description: 'false: one that ended earlier that day. true: one that starts that day between startFrom and startTo.'),
      'startFrom': Schema.string(description: 'HH:MM.'),
      'startTo': Schema.string(description: 'HH:MM.'),
      'not': Schema.bool(description: 'It must not have.'),
    })),
  });

  static DateTime? _isoTime(Map<String, Object?> a, String key) =>
      a[key] == null ? null : DateTime.tryParse('${a[key]}') ?? (throw FormatException('$key is not an ISO 8601 time'));

  /// The planning fields (USO and Sessions) any node can carry.
  static Map<String, Schema> get _planningFields => {
    'rollouts': Schema.list(items: Schema.string(), description: 'The Rollouts (ids or names) it is in; none or []: Default, in all of them.'),
    'form': Schema.string(description: "A deliverable's: deliverable (default) | feature | deadline."),
    'soc': Schema.string(description: 'The SOC block with its text for people (reasoning, specification): soc:<block id>.'),
    'area': Schema.string(description: "Work outside projects: ${Areas.all.skip(1).join(' | ')} | … (project work is its project's)."),
    'software': Schema.bool(description: "On a project, milestone, deliverable or task: Sessions made under it are Ironforge's (true) or his (false)."),
    'executor': Schema.string(
      description: 'A session only. ironforge: an Ironforge Session (IFS): agents do it, at a planned start in a lane of its own, without a '
          "Google event. none: his. Sessions of software work are Ironforge's unless you say none.",
    ),
    'sequence': Schema.num(description: 'Order within its project or area in the USO (lower first).'),
    'recurrence': Schema.string(description: 'daily | weekdays | an RRULE (FREQ=WEEKLY;BYDAY=MO,TH) | none.'),
    'estMinutes': Schema.int(description: 'Estimated length (a Session\'s is required).'),
    'objectives': Schema.string(description: 'Outline and objective: what done means.'),
    'context': Schema.object(
      description: 'LETR: what it needs.',
      properties: {
        'block': Schema.string(description: 'One of his contexts, by name (context_list).'),
        'location': Schema.string(),
        'energyTier': Schema.int(description: '1 (peak) … 4 (lowest).'),
        'minBlockMinutes': Schema.int(description: 'Shortest uninterrupted stretch it needs.'),
        'resources': Schema.list(items: Schema.string(), description: 'Docs, repos, tools.'),
      },
    ),
    'reminders': Schema.list(
      items: Schema.string(),
      description: "Push reminders (TUCSON's own; replaces the node's list; [] = none, clear: [reminders] = the "
          'defaults again). Short forms: 15m, 2h, 1d, 6w, 1h30m before the start; add " end" or " due" for another '
          'anchor (10m end, 1d due); start / end = at it; 1d@09:00 = the day before at 09:00 (0d@ on the day; '
          'SGT); 2026-12-20T14:00 = at that time (SGT); a message after ": " (1d@20:00: pack). At most 20.',
    ),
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
      if (await PlanModel.refusal(db) case final why?) throw ScheduleError(why);
      result = _json(await handler(request.arguments ?? const {}));
    } on ScheduleError catch (e) {
      result = _error({'error': e.message, 'details': ?e.details});
    } on NotConnected catch (e) {
      result = _error({'error': e.message});
    } on ApiException catch (e) {
      result = _error({'error': e.message});
    } on CascadeError catch (e) {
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
    return _following(plan.resolve(_str(a, 'linkId'), outcome, reason: '${a['reason'] ?? ''}'));
  }

  /// Google Calendar follows when an edit changed which Rollout something is in.
  Future<Object?> _following(Future<Map<String, Object?>> edit) async {
    final r = await edit;
    final calendar = await rollouts.follow(why: 'A plan edit');
    return {...r, 'calendar': ?calendar};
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
    final all = [for (final c in changes) Change.fromJson((c as Map).cast<String, dynamic>())];
    return proposals.submit(
      summary: _str(a, 'summary'),
      reason: _str(a, 'reason'),
      trigger: a['trigger'] as String?,
      revises: a['revises'] as String?,
      changes: [for (final c in all) await _named(c)],
    );
  }

  /// An event for a Task or Session is that node on the calendar: it has the
  /// node's name.
  Future<Change> _named(Change c) async {
    final id = ((c.event['extendedProperties'] as Map?)?['private'] as Map?)?['tucsonNode'];
    if (c.action != 'create' || id is! String || id.isEmpty) return c;
    final d = await db.get('${PlanCollections.nodes}/$id');
    if (d == null) throw FormatException('tucsonNode: no node $id in the plan');
    final n = PlanNode.fromFields(id, d.data);
    if (n.isAgentWork) throw FormatException('"${n.title}" is an Ironforge Session: it has no event in his calendar (ifs_plan)');
    if (!n.kind.canHoldEvent) {
      throw FormatException('"${n.title}" is a ${n.label}: only a session, milestone, deliverable or event has a time. '
          'Make a Session of it (plan_add_sessions) and give that the time');
    }
    if (n.kind == NodeKind.event || n.isFromCalendar) return c;
    return Change(action: c.action, calendarId: c.calendarId, event: {...c.event, 'summary': n.title}, why: c.why);
  }

  Future<Object?> _commit(Map<String, Object?> a) async {
    final id = _str(a, 'proposalId');
    final p = (await db.get('${TucsonCollections.proposals}/$id'))?.data;
    if (p == null) throw ScheduleError('No proposal "$id".');
    if (p['status'] == 'committed') return {'versionId': p['versionId'], 'note': 'It was applied already.'};
    final said = (a['approval'] is String ? a['approval'] as String : '').trim();
    final quoted = said.isNotEmpty && !said.toLowerCase().startsWith('full permissions');
    if (!quoted && p['manual'] != null) {
      throw ScheduleError('Only he can allow this: quote his words, or leave it on his canvas.', p['manual']);
    }
    final approval = await _approval(a);
    if (!quoted && await proposals.onScreen()) {
      return {'status': 'waiting', 'note': 'It is on his canvas and goes through by itself after he leaves.'};
    }
    return proposals.apply(id, approval: approval);
  }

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

  /// Where the context blocks were before `tucson_contexts` (kept as a record).
  static const _oldBlocks = 'context_blocks';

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
    if (id.contains('/') || id == _oldBlocks || await db.get('${TucsonCollections.preferences}/$id') == null) {
      throw ScheduleError('No preference "$id".');
    }
    await db.set('${TucsonCollections.preferences}/$id', data, mask: data.keys.toList());
    return {'id': id};
  }

  Future<Object?> _preferences(Map<String, Object?> a) async => [
    for (final d in await db.list(TucsonCollections.preferences))
      if (d.id != _oldBlocks && (a['includeRetired'] == true || d.data['status'] != 'retired')) {'id': d.id, ...d.data},
  ];

  Future<Object?> _scheduleSessions(Map<String, Object?> a) async {
    final from = a['from'] is String ? DateTime.parse(a['from'] as String) : _clock();
    final days = _int(a, 'days', 7, 28);
    return sessions.run(from: from, to: from.add(Duration(days: days)), dryRun: a['dryRun'] == true, trigger: '${a['trigger'] ?? ''}');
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
