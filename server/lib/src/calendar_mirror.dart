import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart' hide Placement;

import 'calendar_api.dart';
import 'reminder_store.dart';

/// The operator's offset (Asia/Singapore, TUCSON's doctrine): all-day events
/// start at local midnight.
const operatorOffset = '+08:00';

/// Mirrors Google Calendar into the plan. One object is one node (DECISIONS.md
/// 22/12/26): a calendar event is the node that holds its id, whatever its
/// kind. An event nobody holds goes to the Task or Session it was made for
/// (`extendedProperties.private.tucsonNode`), else becomes an Event node
/// (`calendarNodeId`). The calendar owns title, times, link and colour; kind,
/// notes, priority, status, links and placements stay the operator's.
///
/// An event that disappears from the calendar: an Event is dropped (kept,
/// struck through, so links to it survive) when the operator added to it, else
/// deleted; an open Task or Session goes back to the Processing list for a new
/// time. The status document also lists the calendars (`calendars`: id, name,
/// colour, primary, writable) for the app's pickers: the app's own Google
/// token has only the `calendar.events` scope.
///
/// Every write is conditional on what was read (an edit in the app wins), and
/// the pass is made again when it loses.
///
/// Reminders (DECISIONS.md 11/12/26): an event's own popup reminders in
/// Google (`reminders.overrides`) become `googleReminders`, `useDefault`
/// becomes `googleDefault`, and each calendar's `defaultReminders` are in
/// `calendarList`. TUCSON's own reminders stay TUCSON's (never written to
/// Google, which would notify twice); a new instance of a recurring event
/// takes those of its series' latest instance that has some. Every node
/// written gets `remindAt` ([ReminderSettings.stamp]).
class CalendarMirror {
  CalendarMirror(this.calendar, this.db, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final CalendarApi calendar;
  final Firestore db;
  final DateTime Function() _clock;

  static const statusPath = 'tucson_plan_sync/calendar';
  static const back = Duration(days: 14);
  static const ahead = Duration(days: 90);

  /// Fields the calendar owns.
  static const owned = [
    'title', 'startAt', 'endAt', 'source', 'calendarId', 'eventId', 'link', 'color',
    'googleReminders', 'googleDefault', 'seriesId',
  ];

  /// Popup reminders (minutes before) in a Google reminder list.
  static List<int> popups(Object? list) => [
    for (final o in (list is List ? list : const []))
      if (o is Map && o['method'] == 'popup' && o['minutes'] is num) (o['minutes'] as num).toInt(),
  ]..sort();

  /// `#rrggbb` (lower case), or null for anything else.
  static String? _hex(Object? v) =>
      v is String && RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(v) ? v.toLowerCase() : null;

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
    try {
      for (var tries = 1; ; tries++) {
        try {
          final result = await _pass(now);
          await db.set(statusPath, result);
          return result;
        } on PreconditionFailed {
          if (tries == 4) rethrow;
        }
      }
    } catch (e) {
      await db.set(statusPath, {'at': now, 'error': '$e'}, mask: ['at', 'error']);
      rethrow;
    }
  }

  Future<Map<String, Object?>> _pass(DateTime now) async {
    final from = now.subtract(back), to = now.add(ahead);
    // The plan first: an edit made while Google answers makes the write fail
    // (and the pass run again) instead of being overwritten.
    final docs = {
      for (final d in await db.query(PlanCollections.nodes, where: {'source': NodeSources.calendar})) d.id: d,
    };
    final existing = {for (final d in docs.values) d.id: PlanNode.fromFields(d.id, d.data)};
    final settings = await ReminderStore(db).settings();
    final calendars = await _calendars();
    // An event's colour as Google Calendar shows it: its own (colorId in the
    // event palette), else its calendar's (the operator's colour for it).
    final palette = ((await calendar.colors())['event'] as Map?) ?? const {};
    final events = <_Event>[
      for (final c in calendars)
        for (final e in await calendar.listEvents(c['id'] as String, timeMin: from, timeMax: to, max: 2500))
          if (e['status'] != 'cancelled' && _time(e['start']) != null) _Event(c['id'] as String, _hex(c['backgroundColor']), e),
    ];

    // Whose event is it?
    final holder = {
      for (final n in existing.values)
        if (n.calendarId != null && n.eventId != null) '${n.calendarId}/${n.eventId}': n.id,
    };
    final owner = <String, _Event>{}; // node id → its event
    void claim(String id, _Event e) => owner[id] = e;
    final rest = <_Event>[];
    for (final e in events) {
      final id = holder[e.key];
      id == null ? rest.add(e) : claim(id, e);
    }
    // Moved to another calendar in Google.
    final byEventId = {for (final n in existing.values) if (n.eventId != null && !owner.containsKey(n.id)) n.eventId!: n.id};
    rest.removeWhere((e) {
      final id = byEventId.remove(e.id);
      if (id != null) claim(id, e);
      return id != null;
    });
    // Not in the list, but nodes hold them: moved out of the window, or gone.
    final listed = {for (final c in calendars) c['id'] as String: c};
    final gone = <PlanNode>[];
    final missing = [
      for (final n in existing.values)
        if (!owner.containsKey(n.id) && n.status != NodeStatus.dropped && n.startAt != null &&
            !n.startAt!.isBefore(from) && n.startAt!.isBefore(to)) n,
    ];
    for (var i = 0; i < missing.length; i += 10) {
      await Future.wait([
        for (final n in missing.skip(i).take(10))
          () async {
            final c = listed[n.calendarId];
            // Its calendar is no longer shown: an Event goes with it, work stays.
            if (c == null) return n.kind == NodeKind.event ? gone.add(n) : null;
            final e = n.eventId == null ? null : await calendar.getEvent(n.calendarId!, n.eventId!);
            e == null || e['status'] == 'cancelled' || _time(e['start']) == null
                ? gone.add(n)
                : claim(n.id, _Event(n.calendarId!, _hex(c['backgroundColor']), e));
          }(),
      ]);
    }
    // Made for a Task or Session that has no event yet: it is that node's. An
    // Event node of an earlier sync, or one cut loose, takes its own back.
    var linked = 0;
    final forOther = <String, PlanNode>{}; // new Event node → the node it was made for
    for (final e in rest) {
      final own = calendarNodeId(e.calendarId, e.id);
      final madeFor = e.madeFor;
      if (madeFor != null && madeFor != own && e.json['recurringEventId'] == null) {
        final d = docs[madeFor] ?? await db.get('${PlanCollections.nodes}/$madeFor');
        if (d != null) {
          final n = existing[madeFor] ?? PlanNode.fromFields(madeFor, d.data);
          if (n.kind.canHoldEvent && !n.isFromCalendar && n.scheduledEventId == null && n.status != NodeStatus.dropped && !owner.containsKey(madeFor)) {
            docs[madeFor] = d;
            existing[madeFor] = n;
            claim(madeFor, e);
            linked++;
            continue;
          }
          if (n.kind != NodeKind.event) forOther[own] = n;
        }
      }
      if (await db.get('${PlanCollections.nodes}/$own') case final d?) {
        docs[own] = d;
        existing[own] = PlanNode.fromFields(own, d.data);
        forOther.remove(own);
      }
      claim(own, e);
    }

    // TUCSON reminders per recurring series, from its latest instance with some.
    final series = <String, PlanNode>{};
    for (final n in existing.values) {
      if (n.seriesId == null || n.reminders == null) continue;
      final had = series[n.seriesId!];
      if (had == null || (n.updatedAt ?? DateTime(0)).isAfter(had.updatedAt ?? DateTime(0))) series[n.seriesId!] = n;
    }
    // A series he made work (Tasks, Sessions) stays that in what is still to
    // come into range, under the same parent.
    final workSeries = <String, PlanNode>{};
    for (final n in existing.values) {
      if (n.seriesId == null || n.kind == NodeKind.event || n.status == NodeStatus.dropped) continue;
      final had = workSeries[n.seriesId!];
      if (had == null || (n.startAt ?? DateTime(0)).isAfter(had.startAt ?? DateTime(0))) workSeries[n.seriesId!] = n;
    }
    final parentLinks = workSeries.isEmpty ? const <PlanLink>[] : [
      for (final d in await db.query(PlanCollections.links, where: {'kind': LinkKind.breakdown.name})) PlanLink.fromFields(d.id, d.data),
    ];
    final writes = <Map<String, Object?>>[];
    Map<String, Object?> when(String id, Map<String, Object?> write) => {
      ...write,
      if (docs[id]?.updateTime case final t?) 'currentDocument': {'updateTime': t},
    };
    var created = 0, updated = 0, dropped = 0, deleted = 0, unscheduled = 0;
    for (final MapEntry(key: id, value: e) in owner.entries) {
      final j = e.json;
      final start = _time(j['start'])!, end = _time(j['end']);
      final fields = <String, Object?>{
        'title': (j['summary'] as String?)?.trim().isNotEmpty == true ? (j['summary'] as String).trim() : '(busy)',
        'startAt': start,
        'endAt': end != null && end.isAfter(start) ? end : null,
        'source': NodeSources.calendar,
        'calendarId': e.calendarId,
        'eventId': e.id,
        'link': j['htmlLink'],
        'color': _hex((palette[j['colorId']] as Map?)?['background']) ?? e.calendarColor,
        'googleReminders': switch (popups((j['reminders'] as Map?)?['overrides'])) { final l when l.isNotEmpty => l, _ => null },
        'googleDefault': (j['reminders'] as Map?)?['useDefault'] == true ? true : null,
        'seriesId': j['recurringEventId'],
      };
      final old = existing[id];
      if (old == null) {
        final fromSeries = series[j['recurringEventId']]?.reminders?.where((r) => !r.isAbsolute).toList();
        final like = workSeries[j['recurringEventId']];
        final doc = {
          ...fields,
          'model': PlanNode.model,
          'kind': (like?.kind ?? NodeKind.event).name,
          'notes': '',
          'status': NodeStatus.planned.name,
          'priority': 0,
          'dueAt': null,
          if (fromSeries != null) 'reminders': Reminder.fieldsOf(fromSeries),
          'createdAt': now,
          'updatedAt': now,
        };
        writes.add(db.createWrite('${PlanCollections.nodes}/$id', {
          ...doc,
          ReminderSettings.remindAtField: settings.remindAt(PlanNode.fromFields(id, doc), now),
        }));
        created++;
        for (final l in parentLinks) {
          if (l.to != like?.id) continue;
          writes.add(db.updateWrite('${PlanCollections.links}/series_${l.from}_$id',
              PlanLink(id: '', from: l.from, to: id, kind: LinkKind.breakdown, createdAt: now, updatedAt: now).toFields()));
        }
        if (forOther[id] case final n?) {
          writes.add(db.updateWrite('${PlanCollections.processing}/$id', _madeFor(id, n, now).toFields()));
        }
        continue;
      }
      final mine = {for (final k in owned) k: old.toFields()[k]};
      final reopened = old.kind == NodeKind.event && old.status == NodeStatus.dropped;
      if (sameFields(mine, fields) && !reopened) continue;
      final after = {...old.toFields(), ...fields, if (reopened) 'status': NodeStatus.planned.name};
      writes.add(when(id, db.updateWrite('${PlanCollections.nodes}/$id', {
        ...fields,
        if (reopened) 'status': NodeStatus.planned.name,
        ReminderSettings.remindAtField: settings.remindAt(PlanNode.fromFields(id, after), now),
        'updatedAt': now,
      })));
      updated++;
    }

    if (gone.isNotEmpty) {
      final (links, placements) = await (
        db.list(PlanCollections.links, max: 10000),
        db.list(PlanCollections.placements, max: 20000),
      ).wait;
      final work = {for (final n in gone) if (n.kind != NodeKind.event && !n.status.isClosed) n.id};
      if (work.isNotEmpty) {
        // Off every timescale, as when he unschedules it.
        final timescales = {for (final d in await db.query(PlanCollections.canvases, where: {'kind': CanvasKind.timescale.name})) d.id};
        for (final d in placements) {
          if (work.contains(d.data['nodeId']) && timescales.contains(d.data['canvasId'])) writes.add(db.deleteWrite(d.path));
        }
      }
      final tied = {
        for (final d in links) ...[d.data['from'], d.data['to']],
        for (final d in placements) d.data['nodeId'],
      };
      for (final n in gone) {
        final path = '${PlanCollections.nodes}/${n.id}';
        if (n.kind != NodeKind.event) {
          // Work keeps its place in the plan. Done: it keeps its time too.
          writes.add(when(n.id, db.updateWrite(path, {
            for (final k in owned) if (!const {'title', 'startAt', 'endAt', 'calendarId'}.contains(k)) k: null,
            if (!n.status.isClosed) ...{'startAt': null, 'endAt': null, ReminderSettings.remindAtField: settings.remindAt(n.copyWith(startAt: null, endAt: null), now)},
            'updatedAt': now,
          })));
          if (!n.status.isClosed) {
            writes.add(db.updateWrite('${PlanCollections.processing}/${n.id}', ProcessingItem(
              nodeId: n.id, reason: ProcessingReason.unscheduled, detail: 'Its Google Calendar event was deleted', by: 'tucson', createdAt: now, updatedAt: now,
            ).toFields()));
          }
          unscheduled++;
        } else if (!tied.contains(n.id) && n.notes.trim().isEmpty && n.priority == 0 && n.status == NodeStatus.planned) {
          // Nothing would be lost (a recurring series moved from the canvas
          // comes back as new instances).
          writes.add(when(n.id, db.deleteWrite(path)));
          deleted++;
        } else {
          writes.add(when(n.id, db.updateWrite(path, {'status': NodeStatus.dropped.name, ReminderSettings.remindAtField: null, 'updatedAt': now})));
          dropped++;
        }
      }
    }
    for (var i = 0; i < writes.length; i += 400) {
      await db.commit(writes.sublist(i, i + 400 > writes.length ? writes.length : i + 400));
    }
    return {
      'at': now,
      'calendars': calendars.length,
      'events': events.length,
      'created': created,
      'updated': updated,
      'dropped': dropped,
      'deleted': deleted,
      'linked': linked,
      'unscheduled': unscheduled,
      'error': null,
      'calendarList': [
        for (final c in calendars)
          {
            'id': c['id'],
            'name': (c['summaryOverride'] as String?) ?? (c['summary'] as String?) ?? c['id'],
            'color': _hex(c['backgroundColor']),
            'primary': c['primary'] == true,
            'writable': c['accessRole'] == 'owner' || c['accessRole'] == 'writer',
            'defaultReminders': popups(c['defaultReminders']),
          },
      ],
    };
  }

  /// An event made for [n], which cannot hold it (a milestone, or a Task that
  /// has one): work, probably.
  static ProcessingItem _madeFor(String id, PlanNode n, DateTime now) {
    final task = n.kind == NodeKind.task || n.kind == NodeKind.subtask;
    final kind = task ? NodeKind.session : NodeKind.task;
    final parent = task || n.kind == NodeKind.milestone || n.kind == NodeKind.feature;
    return ProcessingItem(
      nodeId: id,
      reason: ProcessingReason.looksLikeWork,
      detail: 'Made for the ${n.kind.label} "${n.title}"',
      suggestion: ProcessingSuggestion(
        action: 'convert',
        text: 'Make it a ${kind.label}${parent ? ' under "${n.title}"' : ''}',
        params: {'kind': kind.name, if (parent) 'parentId': n.id},
      ),
      by: 'tucson',
      createdAt: now,
      updatedAt: now,
    );
  }
}

class _Event {
  _Event(this.calendarId, this.calendarColor, this.json);
  final String calendarId;
  final String? calendarColor;
  final Map<String, dynamic> json;

  String get id => json['id'] as String;
  String get key => '$calendarId/$id';

  /// The plan node it was made for (calendar_propose, schedule_sessions).
  String? get madeFor => switch (((json['extendedProperties'] as Map?)?['private'] as Map?)?['tucsonNode']) {
    final String s when s.isNotEmpty => s,
    _ => null,
  };
}
