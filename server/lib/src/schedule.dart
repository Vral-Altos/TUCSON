import 'dart:convert';
import 'dart:math';

import 'package:plan_core/plan_core.dart' show CascadeError, PlanCollections, PlanNode;
import 'package:service_mesh/service_mesh.dart';

import 'calendar_api.dart';
import 'calendar_mirror.dart' show operatorOffset;
import 'plan.dart';
import 'reconcile.dart';

/// Platform database collections TUCSON owns.
abstract final class TucsonCollections {
  static const proposals = 'tucson_proposals';
  static const versions = 'tucson_versions';

  /// Something happened to a proposal (made, answered): each new document
  /// wakes the runner (`infra` trigger → `/tick` → `tucson_mcp proposals`).
  static const proposalEvents = 'tucson_proposal_events';

  /// The app's heartbeat while it is on screen (`app`: {at}).
  static const presence = 'tucson_presence';
  static const overrides = 'tucson_overrides';
  static const preferences = 'tucson_preferences';
}

/// Fields Calendar sets itself; dropped before writing a snapshot back.
/// `sequence` only moves forward: an old snapshot's value is refused (400).
const _readOnly = {
  'kind', 'etag', 'htmlLink', 'created', 'updated', 'creator', 'organizer',
  'hangoutLink', 'privateCopy', 'locked', 'sequence',
};

Map<String, dynamic> writable(Map<String, dynamic> event, {bool forInsert = false}) => {
  for (final e in event.entries)
    if (!_readOnly.contains(e.key) && !(forInsert && (e.key == 'id' || e.key == 'iCalUID' ||
        e.key == 'recurringEventId' || e.key == 'originalStartTime')))
      e.key: e.value,
};

/// Whether two snapshots of an event say the same thing, ignoring what
/// Calendar sets itself (so an event put back exactly by a rollback is not a
/// later edit).
bool _sameContent(Map<String, dynamic> a, Map<String, dynamic> b) =>
    _canonical(writable(a)) == _canonical(writable(b));

String _canonical(Object? v) => switch (v) {
      Map() => '{${(v.keys.map((k) => '$k').toList()..sort()).map((k) => '${jsonEncode(k)}:${_canonical(v[k])}').join(',')}}',
      List() => '[${v.map(_canonical).join(',')}]',
      _ => jsonEncode(v),
    };

/// One change of a proposal, as the agent sends it.
class Change {
  Change({
    required this.action,
    required this.calendarId,
    this.eventId,
    this.event = const {},
    this.nodeId,
    this.node = const {},
    this.why,
  });

  factory Change.fromJson(Map<String, dynamic> j) => Change(
    action: j['action'] as String? ?? '',
    calendarId: j['calendarId'] as String? ?? 'primary',
    eventId: j['eventId'] as String?,
    event: (j['event'] as Map?)?.cast<String, dynamic>() ?? const {},
    nodeId: j['nodeId'] as String?,
    node: (j['node'] as Map?)?.cast<String, dynamic>() ?? const {},
    why: j['why'] as String?,
  );

  /// create | update | delete (a calendar event) or plan_create |
  /// plan_update | plan_delete (a node of the plan).
  final String action;
  final String calendarId;
  final String? eventId;

  /// The new event (create) or the fields to change (update).
  final Map<String, dynamic> event;

  /// The plan node of a plan_update or plan_delete.
  final String? nodeId;

  /// Its fields, as plan_create_node and plan_update_node take them.
  final Map<String, dynamic> node;
  final String? why;

  bool get isPlan => action.startsWith('plan_');
}

/// When an event starts or ends, from `{dateTime}` or `{date}`.
DateTime? eventTime(Object? t) {
  if (t is! Map) return null;
  final v = (t['dateTime'] ?? t['date']) as String?;
  return v == null ? null : DateTime.tryParse(v);
}

/// The same as an instant: whole days are the operator's days.
DateTime? eventInstant(Object? t) {
  if (t is! Map) return null;
  if (t['date'] case final String day) return DateTime.tryParse('${day}T00:00:00$operatorOffset')?.toUtc();
  return eventTime(t)?.toUtc();
}

/// An event as a version keeps it.
Map<String, dynamic> decodeEvent(Object? json) => (jsonDecode(json as String) as Map).cast<String, dynamic>();

/// One-line description of an event for a diff.
String describe(Map<String, dynamic>? e) {
  if (e == null) return '(none)';
  String time(Object? t) => t is Map ? '${t['dateTime'] ?? t['date']}' : '?';
  return '"${e['summary'] ?? '(untitled)'}" ${time(e['start'])} → ${time(e['end'])}';
}

/// Raised for a request the agent must fix or re-plan; never partially
/// applied.
class ScheduleError implements Exception {
  ScheduleError(this.message, [this.details]);
  final String message;
  final Object? details;
  @override
  String toString() => message;
}

/// Propose → commit → rollback for calendar changes (TUCSON doctrine §6,
/// §6D). Every commit snapshots what it touches, applies all or nothing,
/// and is a version that can be restored exactly.
class Schedule {
  Schedule(this.calendar, this.db, {DateTime Function()? clock, Random? random})
    : _clock = clock ?? DateTime.now,
      plan = PlanStore(db, clock: clock),
      _random = random ?? Random.secure();

  final CalendarApi calendar;
  final Firestore db;
  final PlanStore plan;
  final DateTime Function() _clock;
  final Random _random;

  /// How long a proposal stays committable; one that needs the operator
  /// himself waits longer.
  static const proposalLife = Duration(hours: 24), manualLife = Duration(days: 7);

  String _id(String prefix) {
    final t = _clock().toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp = '${t.year}${two(t.month)}${two(t.day)}-${two(t.hour)}${two(t.minute)}${two(t.second)}';
    return '$prefix-$stamp-${_random.nextInt(1 << 32).toRadixString(36)}';
  }

  /// Validates [changes] against the live calendar and stores them as a
  /// pending proposal. Writes nothing to the calendar. [onCanvas]: one the app
  /// draws for the operator to answer; it says what is his alone to allow
  /// (`manual`; [ask]: this always is, and why), and refuses what nobody can write.
  Future<Map<String, Object?>> propose({
    required String summary,
    required String reason,
    String? trigger,
    required List<Change> changes,
    bool onCanvas = false,
    String? ask,
    Map<String, Object?> extra = const {},
  }) async {
    if (changes.isEmpty) throw ScheduleError('A proposal needs at least one change.');
    final stored = <Map<String, Object?>>[];
    final diff = <String>[], manual = <String>[?ask];
    final calendars = onCanvas ? await calendar.listCalendars() : const <Map<String, dynamic>>[];
    for (final (i, c) in changes.indexed) {
      final n = 'Change ${i + 1}';
      if (c.isPlan) {
        final (entry, line) = await _planChange(n, c);
        stored.add(entry);
        diff.add(line);
        continue;
      }
      Map<String, dynamic>? before;
      switch (c.action) {
        case 'create':
          if (c.eventId != null) throw ScheduleError('$n: create takes no eventId.');
          if (c.event['summary'] == null || c.event['start'] == null || c.event['end'] == null) {
            throw ScheduleError('$n: create needs summary, start and end.');
          }
        case 'update' || 'delete':
          if (c.eventId == null) throw ScheduleError('$n: ${c.action} needs eventId.');
          if (c.action == 'update' && c.event.isEmpty) throw ScheduleError('$n: update needs fields to change.');
          before = await calendar.getEvent(c.calendarId, c.eventId!);
          if (before == null || before['status'] == 'cancelled') {
            throw ScheduleError('$n: event ${c.eventId} does not exist on ${c.calendarId}.');
          }
        default:
          throw ScheduleError('$n: action must be create, update, delete, plan_create, plan_update or plan_delete, not "${c.action}".');
      }
      final after = c.action == 'delete' ? null : {...?before, ...c.event};
      if (after != null) {
        final start = eventTime(after['start']);
        final end = eventTime(after['end']);
        if (start == null || end == null) throw ScheduleError('$n: start/end need dateTime or date.');
        if (!end.isAfter(start)) throw ScheduleError('$n: end must be after start.');
      }
      if (onCanvas) {
        final cal = calendars.where((x) => x['id'] == c.calendarId || c.calendarId == 'primary' && x['primary'] == true).firstOrNull;
        if (cal == null || cal['accessRole'] != 'owner' && cal['accessRole'] != 'writer') {
          throw ScheduleError('$n: calendar ${c.calendarId} is read-only.');
        }
        if (reserved(c, before) case final why?) manual.add('"${(before ?? after)!['summary'] ?? '(untitled)'}": $why');
      }
      if (((c.event['extendedProperties'] as Map?)?['private'] as Map?)?['tucsonNode'] case final String id) {
        final d = await db.get('${PlanCollections.nodes}/$id');
        if (d == null) throw ScheduleError('$n: no node $id in the plan.');
        final node = PlanNode.fromFields(id, d.data);
        if (!node.canHaveEvent) throw ScheduleError('$n: "${node.title}" (${node.label}) has no event in his calendar: give the time to a Session of his.');
      }
      final private = (after?['extendedProperties'] as Map?)?['private'] as Map?;
      stored.add({
        'action': c.action,
        // What the app draws.
        'title': '${(after ?? before)!['summary'] ?? ''}',
        'start': ?eventInstant(after?['start']),
        'end': ?eventInstant(after?['end']),
        'wasStart': ?eventInstant(before?['start']),
        'wasEnd': ?eventInstant(before?['end']),
        'nodeId': ?private?['tucsonNode'],
        'calendarId': c.calendarId,
        'eventId': ?c.eventId,
        'event': jsonEncode(c.event),
        if (before != null) 'before': jsonEncode(before),
        if (before != null) 'etag': before['etag'],
        'why': ?c.why,
      });
      diff.add(switch (c.action) {
        'create' => '+ ${describe(after)}',
        'delete' => '− ${describe(before)}',
        _ => '~ ${describe(before)}  ⇒  ${describe(after)}',
      } + (c.why == null ? '' : '  — ${c.why}'));
    }
    final id = _id('p');
    await db.set('${TucsonCollections.proposals}/$id', {
      'status': 'pending',
      'summary': summary,
      'reason': reason,
      'trigger': ?trigger,
      'changes': stored,
      'diff': diff,
      if (onCanvas) 'onCanvas': true,
      if (manual.isNotEmpty) 'manual': manual,
      ...extra,
      'createdAt': _clock(),
    }, mustNotExist: true);
    return {'proposalId': id, 'summary': summary, 'diff': diff, if (manual.isNotEmpty) 'manual': manual};
  }

  /// Why [c] is the operator's alone to allow, or null: other people are in
  /// it, someone else organises it, it invites people, or it deletes a whole
  /// series.
  static String? reserved(Change c, Map<String, dynamic>? before) {
    if (c.event['attendees'] case final List a when a.isNotEmpty) return 'it invites people';
    if (before == null) return null;
    if (c.action == 'delete' && before['recurrence'] != null) return 'it deletes the whole series';
    return Reconcile.handsOff({...before}..remove('recurrence'), true, repeats: false);
  }

  /// A change to the plan, checked (nothing is written) and as the app draws
  /// it.
  Future<(Map<String, Object?>, String)> _planChange(String n, Change c) async {
    final dry = PlanStore(db, clock: _clock, dry: true);
    Map<String, dynamic>? before;
    if (c.action != 'plan_create') {
      final id = c.nodeId;
      if (id == null) throw ScheduleError('$n: ${c.action} needs nodeId.');
      before = (await db.get('tucson_plan_nodes/$id'))?.data;
      if (before == null) throw ScheduleError('$n: no node $id in the plan.');
    }
    try {
      switch (c.action) {
        case 'plan_create':
          await dry.createNode(c.node);
        case 'plan_update':
          await dry.updateNode(c.nodeId!, c.node);
        case 'plan_delete':
          await dry.deleteNodes([c.nodeId!]);
        default:
          throw ScheduleError('$n: no action "${c.action}".');
      }
    } on FormatException catch (e) {
      throw ScheduleError('$n: ${e.message}');
    } on CascadeError catch (e) {
      throw ScheduleError('$n: ${e.message}');
    }
    final clear = [for (final x in (c.node['clear'] as List? ?? const [])) '$x'];
    DateTime? at(String key) => clear.contains(key) || key == 'endAt' && clear.contains('startAt')
        ? null
        : c.node[key] is String ? DateTime.parse(c.node[key] as String).toUtc() : before?[key] as DateTime?;
    final gone = c.action == 'plan_delete';
    final title = '${c.node['title'] ?? before?['title'] ?? ''}';
    String span(Object? s, Object? e) => s == null ? 'no time' : '$s → ${e ?? '…'}';
    final start = gone ? null : at('startAt'), end = gone ? null : at('endAt');
    final what = [
      if (start != before?['startAt'] || end != before?['endAt']) span(start, end),
      for (final k in c.node.keys)
        if (!const {'title', 'startAt', 'endAt', 'clear', 'reason', 'notes'}.contains(k)) '$k: ${c.node[k]}',
      for (final k in clear)
        if (k != 'startAt' && k != 'endAt') 'no $k',
    ].join(', ');
    return (
      {
        'action': c.action,
        'title': title,
        'start': ?start,
        'end': ?end,
        'wasStart': ?before?['startAt'],
        'wasEnd': ?before?['endAt'],
        'nodeId': ?c.nodeId,
        'node': jsonEncode(c.node),
        'what': what,
        if (before != null) 'was': _planState(before),
        'why': ?c.why,
      },
      switch (c.action) {
        'plan_create' => '+ "$title" in the plan${what.isEmpty ? '' : ' ($what)'}',
        'plan_delete' => '− "$title" from the plan',
        _ => '~ "${before?['title']}" in the plan ⇒ ${what.isEmpty ? '"$title"' : what}',
      } + (c.why == null ? '' : '  — ${c.why}'),
    );
  }

  /// What must be as it was for a change to a node to still make sense.
  static String _planState(Map<String, Object?> node) => jsonEncode([
    for (final k in const ['title', 'kind', 'status', 'startAt', 'endAt', 'dueAt'])
      switch (node[k]) { final DateTime t => t.toUtc().toIso8601String(), final v => v },
  ]);

  /// Applies an approved proposal, all or nothing. Refuses when an event
  /// changed since it was proposed (most likely the operator edited it).
  /// What the operator crossed out (`skip`) is left out. [auto]: nobody
  /// looked; the app then lists it as done while he was away.
  Future<Map<String, Object?>> commit(String proposalId, {String? approval, bool auto = false}) async {
    final path = '${TucsonCollections.proposals}/$proposalId';
    final doc = await db.get(path);
    if (doc == null) throw ScheduleError('No proposal "$proposalId".');
    final p = doc.data;
    if (p['status'] != 'pending' && p['status'] != 'accepted') throw ScheduleError('Proposal $proposalId is ${p['status']}, not pending.');
    final created = p['createdAt'] as DateTime;
    if (p['status'] == 'pending' && _clock().difference(created) > (p['manual'] == null ? proposalLife : manualLife)) {
      await db.set(path, {'status': 'expired'}, mask: ['status']);
      throw ScheduleError('Proposal $proposalId expired; re-propose against the current calendar.');
    }
    final skip = {for (final i in (p['skip'] as List? ?? const [])) (i as num).toInt()};
    final changes = [
      for (final (i, c) in (p['changes'] as List).indexed)
        if (!skip.contains(i)) (c as Map).cast<String, Object?>(),
    ];
    if (changes.isEmpty) throw ScheduleError('Proposal $proposalId: every change in it was rejected.');

    // Nothing moved under us?
    final conflicts = <String>[];
    for (final c in changes) {
      if (c['action'] == 'create' || c['action'] == 'plan_create') continue;
      if ('${c['action']}'.startsWith('plan_')) {
        final node = (await db.get('tucson_plan_nodes/${c['nodeId']}'))?.data;
        if (node == null || _planState(node) != c['was']) {
          conflicts.add('"${c['title']}": ${node == null ? 'deleted' : 'edited'} in the plan since the proposal');
        }
        continue;
      }
      final now = await calendar.getEvent(c['calendarId'] as String, c['eventId'] as String);
      if (now == null || now['status'] == 'cancelled' || now['etag'] != c['etag']) {
        conflicts.add('${c['eventId']}: ${now == null || now['status'] == 'cancelled' ? 'deleted' : 'edited'} since the proposal'
            ' (now ${describe(now)})');
      }
    }
    if (conflicts.isNotEmpty) {
      await db.set(path, {'status': 'stale', 'conflicts': conflicts}, mask: ['status', 'conflicts']);
      throw ScheduleError(
          'Not applied: the calendar changed since the proposal — treat it as an override (§6C) and re-propose.',
          conflicts);
    }

    // Claim the proposal so it cannot be applied twice.
    try {
      await db.set(path, {'status': 'applying'}, mask: ['status'], ifUpdateTime: doc.updateTime);
    } on PreconditionFailed {
      throw ScheduleError('Proposal $proposalId is already being applied.');
    }
    final versionId = _id('v');
    final applied = <Map<String, Object?>>[];
    try {
      for (final c in changes) {
        applied.add(await _apply(c, '${p['summary']}'));
      }
    } catch (e) {
      final undo = await _undo(applied);
      await db.set('${TucsonCollections.versions}/$versionId', {
        'status': 'failed',
        'kind': 'commit',
        'proposalId': proposalId,
        'summary': p['summary'],
        'reason': p['reason'],
        'error': '$e',
        'compensation': undo,
        'entries': applied,
        'createdAt': _clock(),
      });
      await db.set(path, {'status': 'failed', 'versionId': versionId}, mask: ['status', 'versionId']);
      throw ScheduleError(
          'Not applied: $e. ${undo.isEmpty ? 'Nothing had been written.' : 'The changes already made were reversed.'}',
          {'compensation': undo});
    }
    await db.set('${TucsonCollections.versions}/$versionId', {
      'status': 'committed',
      'kind': 'commit',
      'proposalId': proposalId,
      'summary': p['summary'],
      'reason': p['reason'],
      'trigger': p['trigger'],
      'approval': ?approval,
      'diff': [for (final (i, d) in (p['diff'] as List).indexed) if (!skip.contains(i)) d],
      if (auto) 'auto': true,
      'entries': applied,
      'createdAt': _clock(),
    });
    await db.set(path, {'status': 'committed', 'versionId': versionId, 'appliedAt': _clock(), 'auto': auto}, mask: ['status', 'versionId', 'appliedAt', 'auto']);
    return {
      'versionId': versionId,
      'applied': [
        for (final a in applied)
          {'action': a['action'], 'calendarId': ?a['calendarId'], 'eventId': ?a['eventId'], 'nodeId': ?a['nodeId'], 'planChangeId': ?a['changeId']},
      ],
    };
  }

  /// Applies one stored change; returns its version entry (event before and
  /// after, as JSON).
  Future<Map<String, Object?>> _apply(Map<String, Object?> c, String summary) async {
    if ('${c['action']}'.startsWith('plan_')) {
      final a = {...(jsonDecode(c['node'] as String) as Map).cast<String, Object?>(), 'reason': c['why'] ?? summary};
      final r = switch (c['action']) {
        'plan_create' => await plan.createNode(a),
        'plan_update' => await plan.updateNode(c['nodeId'] as String, a),
        _ => await plan.deleteNodes([c['nodeId'] as String], reason: '${a['reason']}'),
      };
      return {'action': 'plan', 'changeId': r['changeId'], 'nodeId': r['nodeId'] ?? c['nodeId']};
    }
    final calendarId = c['calendarId'] as String;
    final event = (jsonDecode(c['event'] as String) as Map).cast<String, dynamic>();
    switch (c['action']) {
      case 'create':
        final after = await calendar.insertEvent(calendarId, event);
        return {'action': 'create', 'calendarId': calendarId, 'eventId': after['id'], 'after': jsonEncode(after)};
      case 'update':
        final after = await calendar.patchEvent(calendarId, c['eventId'] as String, event);
        return {
          'action': 'update', 'calendarId': calendarId, 'eventId': c['eventId'],
          'before': c['before'], 'after': jsonEncode(after),
        };
      default:
        await calendar.deleteEvent(calendarId, c['eventId'] as String);
        return {'action': 'delete', 'calendarId': calendarId, 'eventId': c['eventId'], 'before': c['before']};
    }
  }

  /// Reverses applied entries, newest first; returns what happened to each.
  Future<List<String>> _undo(List<Map<String, Object?>> applied) async {
    final out = <String>[];
    for (final a in applied.reversed) {
      try {
        await _inverse(a);
        out.add('reversed ${a['action']} of ${a['eventId']}');
      } catch (e) {
        out.add('COULD NOT reverse ${a['action']} of ${a['eventId']}: $e');
      }
    }
    return out;
  }

  /// Puts an entry's event back the way it was before; returns the entry
  /// describing that inverse write.
  Future<Map<String, Object?>> _inverse(Map<String, Object?> a) async {
    if (a['action'] == 'plan') {
      final r = await plan.revert(a['changeId'] as String, force: true, reason: 'Rolled back');
      return {'action': 'plan', 'changeId': r['changeId'], 'nodeId': a['nodeId']};
    }
    final calendarId = a['calendarId'] as String;
    final eventId = a['eventId'] as String;
    Map<String, dynamic> decode(Object? s) => (jsonDecode(s as String) as Map).cast<String, dynamic>();
    switch (a['action']) {
      case 'create':
        await calendar.deleteEvent(calendarId, eventId);
        return {'action': 'delete', 'calendarId': calendarId, 'eventId': eventId, 'before': a['after']};
      case 'update':
        final restored = await calendar.putEvent(calendarId, eventId, writable(decode(a['before'])));
        return {
          'action': 'update', 'calendarId': calendarId, 'eventId': eventId,
          'before': a['after'], 'after': jsonEncode(restored),
        };
      default: // delete: un-cancel the same event, else re-create it.
        final before = decode(a['before']);
        Map<String, dynamic> restored;
        try {
          restored = await calendar.putEvent(calendarId, eventId, {...writable(before), 'status': 'confirmed'});
        } on ApiException {
          restored = await calendar.insertEvent(calendarId, writable(before, forInsert: true));
        }
        return {'action': 'create', 'calendarId': calendarId, 'eventId': restored['id'], 'after': jsonEncode(restored)};
    }
  }

  /// Restores the calendar to how it was before [versionId]. Refuses when
  /// its events were changed since (unless [force]); the rollback is itself
  /// a version.
  Future<Map<String, Object?>> rollback(String versionId, {required String reason, bool force = false}) async {
    final path = '${TucsonCollections.versions}/$versionId';
    final doc = await db.get(path);
    if (doc == null) throw ScheduleError('No version "$versionId".');
    final v = doc.data;
    if (v['status'] != 'committed') throw ScheduleError('Version $versionId is ${v['status']}; only committed versions roll back.');
    final entries = [for (final e in (v['entries'] as List)) (e as Map).cast<String, Object?>()];

    final conflicts = <String>[];
    for (final e in entries) {
      if (e['action'] == 'plan') {
        final drifted = await plan.drift(e['changeId'] as String);
        if (drifted.isNotEmpty) conflicts.add('the plan was edited since (${drifted.join(', ')}).');
        continue;
      }
      final now = await calendar.getEvent(e['calendarId'] as String, e['eventId'] as String);
      final alive = now != null && now['status'] != 'cancelled';
      if (e['action'] == 'delete') {
        if (alive) conflicts.add('${e['eventId']} was deleted by this version but exists again.');
      } else {
        final after = (jsonDecode(e['after'] as String) as Map).cast<String, dynamic>();
        if (!alive) {
          conflicts.add('${e['eventId']} has been deleted since.');
        } else if (now['etag'] != after['etag'] && !_sameContent(now, after)) {
          conflicts.add('${e['eventId']} was edited since (now ${describe(now)}).');
        }
      }
    }
    if (conflicts.isNotEmpty && !force) {
      throw ScheduleError(
          'Not rolled back: later changes would be overwritten. Ask the operator; pass force to overwrite them.',
          conflicts);
    }

    try {
      await db.set(path, {'status': 'rolling-back'}, mask: ['status'], ifUpdateTime: doc.updateTime);
    } on PreconditionFailed {
      throw ScheduleError('Version $versionId is already being rolled back.');
    }
    final rollbackId = _id('v');
    final done = <Map<String, Object?>>[];
    try {
      for (final e in entries.reversed) {
        done.add(await _inverse(e));
      }
    } catch (e) {
      final undo = await _undo(done);
      await db.set(path, {'status': 'committed'}, mask: ['status']);
      throw ScheduleError('Rollback failed: $e. ${undo.isEmpty ? 'Nothing was changed.' : 'Partial steps were reversed.'}',
          {'compensation': undo});
    }
    await db.set('${TucsonCollections.versions}/$rollbackId', {
      'status': 'committed',
      'kind': 'rollback',
      'of': versionId,
      'summary': 'Rollback of ${v['summary']}',
      'reason': reason,
      'forced': force,
      'overwritten': conflicts,
      'entries': done,
      'createdAt': _clock(),
    });
    await db.set(path, {'status': 'rolled-back', 'rolledBackBy': rollbackId}, mask: ['status', 'rolledBackBy']);
    return {'rollbackVersionId': rollbackId, 'restored': done.length, 'overwritten': conflicts};
  }

  /// The newest versions first (the full history is kept).
  Future<List<Map<String, Object?>>> versions({int limit = 20}) async {
    final docs = await db.list(TucsonCollections.versions);
    docs.sort((a, b) => (b.data['createdAt'] as DateTime).compareTo(a.data['createdAt'] as DateTime));
    return [
      for (final d in docs.take(limit))
        {
          'versionId': d.id,
          'status': d.data['status'],
          'kind': d.data['kind'],
          'summary': d.data['summary'],
          'reason': d.data['reason'],
          'trigger': ?d.data['trigger'],
          'of': ?d.data['of'],
          'rolledBackBy': ?d.data['rolledBackBy'],
          'diff': ?d.data['diff'],
          'events': [for (final e in (d.data['entries'] as List? ?? const [])) '${(e as Map)['action']} ${e['eventId'] ?? e['nodeId']}'],
          'createdAt': d.data['createdAt'],
        },
    ];
  }

  /// What TUCSON itself wrote (event etags) and deleted (event ids), to tell
  /// its own edits from the operator's.
  Future<({Set<String> etags, Set<String> deleted})> ownWrites() async {
    final etags = <String>{};
    final deleted = <String>{};
    for (final d in await db.list(TucsonCollections.versions)) {
      for (final e in (d.data['entries'] as List? ?? const [])) {
        final after = (e as Map)['after'];
        if (after is String) {
          final etag = (jsonDecode(after) as Map)['etag'];
          if (etag is String) etags.add(etag);
        }
        if (e['action'] == 'delete') deleted.add('${e['eventId']}');
      }
    }
    return (etags: etags, deleted: deleted);
  }
}
