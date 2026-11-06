import 'dart:convert';
import 'dart:math';

import 'package:service_mesh/service_mesh.dart';

import 'calendar_api.dart';
import 'http_json.dart';

/// Platform database collections TUCSON owns.
abstract final class TucsonCollections {
  static const proposals = 'tucson_proposals';
  static const versions = 'tucson_versions';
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
    this.why,
  });

  factory Change.fromJson(Map<String, dynamic> j) => Change(
    action: j['action'] as String? ?? '',
    calendarId: j['calendarId'] as String? ?? 'primary',
    eventId: j['eventId'] as String?,
    event: (j['event'] as Map?)?.cast<String, dynamic>() ?? const {},
    why: j['why'] as String?,
  );

  final String action; // create | update | delete
  final String calendarId;
  final String? eventId;

  /// The new event (create) or the fields to change (update).
  final Map<String, dynamic> event;
  final String? why;
}

/// When an event starts or ends, from `{dateTime}` or `{date}`.
DateTime? eventTime(Object? t) {
  if (t is! Map) return null;
  final v = (t['dateTime'] ?? t['date']) as String?;
  return v == null ? null : DateTime.tryParse(v);
}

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
      _random = random ?? Random.secure();

  final CalendarApi calendar;
  final Firestore db;
  final DateTime Function() _clock;
  final Random _random;

  /// How long a proposal stays committable.
  static const proposalLife = Duration(hours: 24);

  String _id(String prefix) {
    final t = _clock().toUtc();
    String two(int n) => n.toString().padLeft(2, '0');
    final stamp = '${t.year}${two(t.month)}${two(t.day)}-${two(t.hour)}${two(t.minute)}${two(t.second)}';
    return '$prefix-$stamp-${_random.nextInt(1 << 32).toRadixString(36)}';
  }

  /// Validates [changes] against the live calendar and stores them as a
  /// pending proposal. Writes nothing to the calendar.
  Future<Map<String, Object?>> propose({
    required String summary,
    required String reason,
    String? trigger,
    required List<Change> changes,
  }) async {
    if (changes.isEmpty) throw ScheduleError('A proposal needs at least one change.');
    final stored = <Map<String, Object?>>[];
    final diff = <String>[];
    for (final (i, c) in changes.indexed) {
      final n = 'Change ${i + 1}';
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
          throw ScheduleError('$n: action must be create, update or delete, not "${c.action}".');
      }
      final after = c.action == 'delete' ? null : {...?before, ...c.event};
      if (after != null) {
        final start = eventTime(after['start']);
        final end = eventTime(after['end']);
        if (start == null || end == null) throw ScheduleError('$n: start/end need dateTime or date.');
        if (!end.isAfter(start)) throw ScheduleError('$n: end must be after start.');
      }
      stored.add({
        'action': c.action,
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
      'createdAt': _clock(),
    }, mustNotExist: true);
    return {'proposalId': id, 'summary': summary, 'diff': diff};
  }

  /// Applies an approved proposal, all or nothing. Refuses when an event
  /// changed since it was proposed (most likely the operator edited it).
  Future<Map<String, Object?>> commit(String proposalId, {String? approval}) async {
    final path = '${TucsonCollections.proposals}/$proposalId';
    final doc = await db.get(path);
    if (doc == null) throw ScheduleError('No proposal "$proposalId".');
    final p = doc.data;
    if (p['status'] != 'pending') throw ScheduleError('Proposal $proposalId is ${p['status']}, not pending.');
    final created = p['createdAt'] as DateTime;
    if (_clock().difference(created) > proposalLife) {
      await db.set(path, {'status': 'expired'}, mask: ['status']);
      throw ScheduleError('Proposal $proposalId expired (older than 24 h); re-propose against the current calendar.');
    }
    final changes = [for (final c in (p['changes'] as List)) (c as Map).cast<String, Object?>()];

    // Nothing moved under us?
    final conflicts = <String>[];
    for (final c in changes) {
      if (c['action'] == 'create') continue;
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
        applied.add(await _apply(c));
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
      'diff': p['diff'],
      'entries': applied,
      'createdAt': _clock(),
    });
    await db.set(path, {'status': 'committed', 'versionId': versionId}, mask: ['status', 'versionId']);
    return {
      'versionId': versionId,
      'applied': [
        for (final a in applied) {'action': a['action'], 'calendarId': a['calendarId'], 'eventId': a['eventId']},
      ],
    };
  }

  /// Applies one stored change; returns its version entry (event before and
  /// after, as JSON).
  Future<Map<String, Object?>> _apply(Map<String, Object?> c) async {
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
          'events': [for (final e in (d.data['entries'] as List? ?? const [])) '${(e as Map)['action']} ${e['eventId']}'],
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
