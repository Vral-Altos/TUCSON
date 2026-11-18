import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart' hide Placement;

import 'calendar_api.dart';

/// The operator's offset (Asia/Singapore, TUCSON's doctrine): all-day events
/// start at local midnight.
const operatorOffset = '+08:00';

/// Mirrors Google Calendar into the plan: each event in the window becomes
/// one `event` node (`calendarNodeId`), so the Timescale shows the calendar
/// as TUCSON's own Events. The calendar owns title, times and link; notes,
/// priority, status, links and placements stay the operator's. An event that
/// disappears from the calendar is dropped (kept, struck through, so links
/// to it survive). An event TUCSON committed for a plan node
/// (`extendedProperties.private.tucsonNode`) is linked to that node.
class CalendarMirror {
  CalendarMirror(this.calendar, this.db, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final CalendarApi calendar;
  final Firestore db;
  final DateTime Function() _clock;

  static const statusPath = 'tucson_plan_sync/calendar';
  static const back = Duration(days: 14);
  static const ahead = Duration(days: 90);

  /// Fields the calendar owns.
  static const owned = ['kind', 'title', 'startAt', 'endAt', 'source', 'calendarId', 'eventId', 'link'];

  static DateTime? _time(Object? t) {
    if (t is! Map) return null;
    if (t['dateTime'] case final String s) return DateTime.parse(s).toUtc();
    if (t['date'] case final String d) return DateTime.parse('${d}T00:00:00$operatorOffset').toUtc();
    return null;
  }

  /// The calendars shown in the operator's Google Calendar.
  Future<List<Map<String, dynamic>>> _calendars() async => [
    for (final c in await calendar.listCalendars())
      if ((c['selected'] == true || c['primary'] == true) && c['deleted'] != true) c,
  ];

  Future<Map<String, Object?>> sync() async {
    final now = _clock().toUtc();
    final from = now.subtract(back), to = now.add(ahead);
    try {
      final calendars = await _calendars();
      final existing = {
        for (final d in await db.query(PlanCollections.nodes, where: {'source': NodeSources.calendar}))
          d.id: PlanNode.fromFields(d.id, d.data),
      };
      final linkIds = {for (final d in await db.list(PlanCollections.links, max: 10000)) d.id};
      final seen = <String>{};
      final writes = <Map<String, Object?>>[];
      var created = 0, updated = 0, dropped = 0, linked = 0, events = 0;
      for (final c in calendars) {
        final calId = c['id'] as String;
        for (final e in await calendar.listEvents(calId, timeMin: from, timeMax: to, max: 2500)) {
          if (e['status'] == 'cancelled') continue;
          final start = _time(e['start']), end = _time(e['end']);
          if (start == null) continue;
          events++;
          final id = calendarNodeId(calId, e['id'] as String);
          seen.add(id);
          final fields = <String, Object?>{
            'kind': NodeKind.event.name,
            'title': (e['summary'] as String?)?.trim().isNotEmpty == true ? (e['summary'] as String).trim() : '(busy)',
            'startAt': start,
            'endAt': end != null && end.isAfter(start) ? end : null,
            'source': NodeSources.calendar,
            'calendarId': calId,
            'eventId': e['id'],
            'link': e['htmlLink'],
          };
          final old = existing[id];
          if (old == null) {
            writes.add(db.updateWrite('${PlanCollections.nodes}/$id', {
              ...fields,
              'notes': '',
              'status': NodeStatus.planned.name,
              'priority': 0,
              'dueAt': null,
              'createdAt': now,
              'updatedAt': now,
            }));
            created++;
          } else {
            final mine = {for (final k in owned) k: old.toFields()[k]};
            final reopened = old.status == NodeStatus.dropped;
            if (!sameFields(mine, fields) || reopened) {
              writes.add(db.updateWrite('${PlanCollections.nodes}/$id', {
                ...fields,
                if (reopened) 'status': NodeStatus.planned.name,
                'updatedAt': now,
              }));
              updated++;
            }
          }
          // The plan node this event was made for (calendar_propose).
          final nodeFor = ((e['extendedProperties'] as Map?)?['private'] as Map?)?['tucsonNode'];
          final linkId = 'gcal_link_$id';
          if (nodeFor is String && nodeFor.isNotEmpty && nodeFor != id && !linkIds.contains(linkId)) {
            if (await db.get('${PlanCollections.nodes}/$nodeFor') != null) {
              writes.add(db.updateWrite('${PlanCollections.links}/$linkId', {
                'from': nodeFor,
                'to': id,
                'kind': LinkKind.breakdown.name,
                'condition': '',
                'outcome': BranchOutcome.pending.name,
                'createdAt': now,
                'updatedAt': now,
              }));
              linked++;
            }
          }
        }
      }
      for (final n in existing.values) {
        final inWindow = n.startAt != null && !n.startAt!.isBefore(from) && n.startAt!.isBefore(to);
        if (seen.contains(n.id) || !inWindow || n.status == NodeStatus.dropped) continue;
        // Gone from its calendar, or the calendar is no longer shown.
        writes.add(db.updateWrite('${PlanCollections.nodes}/${n.id}', {'status': NodeStatus.dropped.name, 'updatedAt': now}));
        dropped++;
      }
      for (var i = 0; i < writes.length; i += 400) {
        await db.commit(writes.sublist(i, i + 400 > writes.length ? writes.length : i + 400));
      }
      final result = {
        'at': now,
        'calendars': calendars.length,
        'events': events,
        'created': created,
        'updated': updated,
        'dropped': dropped,
        'linked': linked,
        'error': null,
      };
      await db.set(statusPath, result);
      return result;
    } catch (e) {
      await db.set(statusPath, {'at': now, 'error': '$e'}, mask: ['at', 'error']);
      rethrow;
    }
  }
}
