import 'dart:math';

import 'package:plan_core/plan_core.dart';

import 'google_calendar.dart';
import 'prefs.dart';

/// Scheduled things (Events, Tasks, Sessions) and their Google Calendar
/// events, kept as one: the node carries its own event. Creating, retitling,
/// retiming, changing the calendar of, or deleting one that has a calendar
/// writes Google Calendar first, then the plan, as one [CalendarChange] (⌘Z
/// undoes both). Without a calendar it is plan only.

/// A calendar the operator can put events in.
class CalendarInfo {
  const CalendarInfo({required this.id, required this.name, this.color, this.primary = false, this.writable = true});
  final String id;
  final String name;

  /// `#rrggbb`, the operator's colour for it in Google Calendar.
  final String? color;
  final bool primary;
  final bool writable;

  @override
  bool operator ==(Object other) => other is CalendarInfo && other.id == id;

  @override
  int get hashCode => id.hashCode;

  /// The calendars the mirror listed (`calendarList` on
  /// `tucson_plan_sync/calendar`; the server reads it, so the app's token
  /// needs no extra scope); before it has, the calendars the plan's events
  /// come from (named by id, with their events' colour).
  static List<CalendarInfo> fromMirror(Map<String, Object?>? status, PlanData data) {
    final listed = status?['calendarList'];
    if (listed is List && listed.isNotEmpty) {
      return [
        for (final c in listed.whereType<Map>())
          if (c['id'] is String)
            CalendarInfo(
              id: c['id'] as String,
              name: (c['name'] as String?) ?? c['id'] as String,
              color: c['color'] as String?,
              primary: c['primary'] == true,
              writable: c['writable'] != false,
            ),
      ]..sort((a, b) => a.primary != b.primary ? (a.primary ? -1 : 1) : a.name.toLowerCase().compareTo(b.name.toLowerCase()));
    }
    final seen = <String, String?>{};
    for (final n in data.nodes.values) {
      if (n.isFromCalendar && n.calendarId != null) seen.putIfAbsent(n.calendarId!, () => n.color);
    }
    seen.putIfAbsent('primary', () => null);
    return [
      for (final MapEntry(:key, :value) in seen.entries)
        CalendarInfo(id: key, name: key == 'primary' ? 'Primary' : key, color: value, primary: key == 'primary'),
    ]..sort((a, b) => a.primary != b.primary ? (a.primary ? -1 : 1) : a.name.compareTo(b.name));
  }

  /// The calendar `+name` picks: `none` → none (plan only); else the first
  /// writable calendar whose name (or a word of it) starts with [token].
  static (bool matched, CalendarInfo? calendar) match(String token, List<CalendarInfo> calendars) {
    if (token == 'none') return (true, null);
    for (final c in calendars.where((c) => c.writable)) {
      final name = c.name.toLowerCase();
      if (name.startsWith(token) || name.split(RegExp(r'[\s@._-]+')).any((w) => w.startsWith(token))) return (true, c);
    }
    return (false, null);
  }
}

/// The calendar newly scheduled things go to: the one used last (kept in this browser),
/// else the primary one. `none` when the operator last chose no calendar.
abstract final class LastCalendar {
  static const _key = 'calendar.last';

  static CalendarInfo? of(List<CalendarInfo> calendars) {
    final last = Prefs.get(_key);
    if (last == 'none') return null;
    return calendars.where((c) => c.id == last && c.writable).firstOrNull ??
        calendars.where((c) => c.primary).firstOrNull ??
        calendars.where((c) => c.writable).firstOrNull;
  }

  static void set(CalendarInfo? c) => Prefs.set(_key, c?.id ?? 'none');
}

/// Builds the [CalendarChange]s.
class EventEdits {
  EventEdits(this.client, this.data, this.edits, {this.calendars = const [], DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final GoogleCalendarClient? client;
  final PlanData data;
  final PlanEdits edits;
  final List<CalendarInfo> calendars;
  final DateTime Function() _clock;

  static final _rand = Random.secure();

  /// A new event id: base32hex (0-9, a-v), as Calendar requires of ids a
  /// client chooses.
  static String newEventId() {
    const chars = '0123456789abcdefghijklmnopqrstuv';
    return 'tucson${List.generate(20, (_) => chars[_rand.nextInt(32)]).join()}';
  }

  GoogleCalendarClient get _client => client ?? (throw CalendarWriteError('Google Calendar is not available in this build.'));

  static String _date(DateTime t) =>
      '${t.year.toString().padLeft(4, '0')}-${t.month.toString().padLeft(2, '0')}-${t.day.toString().padLeft(2, '0')}';

  static bool _midnight(DateTime t) => t.hour == 0 && t.minute == 0 && t.second == 0 && t.millisecond == 0;

  /// Start and end as Calendar writes them: whole local days → all-day dates.
  static Map<String, dynamic> times(DateTime start, DateTime? end) {
    final s = start.toLocal(), e = (end ?? start.add(const Duration(hours: 1))).toLocal();
    if (_midnight(s) && _midnight(e) && e.isAfter(s)) return {'start': {'date': _date(s)}, 'end': {'date': _date(e)}};
    return {'start': {'dateTime': s.toUtc().toIso8601String()}, 'end': {'dateTime': e.toUtc().toIso8601String()}};
  }

  /// A new Event (or a Session, Milestone or Deliverable with a time: [kind]), made in [calendar]
  /// too when one is given (and it has a time). Returns the change and the node's id at once (the event id is
  /// chosen here), so the editor can go on from it.
  (Change, String) create({
    required String title,
    required String canvasId,
    required double x,
    required double y,
    required DateTime? startAt,
    required DateTime? endAt,
    NodeKind kind = NodeKind.event,
    CalendarInfo? calendar,
    int priority = 0,
    DateTime? dueAt,
    String? linkFrom,
    NodeKind? linkFromKind,
    bool place = true,

    /// The Rollouts it is in: while they are only possible it stays out of
    /// Google Calendar ([calendar] is where it goes once one is taken).
    List<String> rollouts = const [],
  }) {
    // A Task takes no time: the time is a Session's of it. That one is named,
    // selected and drawn.
    if (kind == NodeKind.task && startAt != null) {
      final (task, taskId) = edits.createNode(
        kind: kind, title: title, canvasId: canvasId, x: x, y: y, priority: priority, dueAt: dueAt,
        linkFrom: linkFrom, linkFromKind: linkFromKind, place: data.canvases[canvasId]?.kind == CanvasKind.flow, rollouts: rollouts,
      );
      final (session, id) = create(
        kind: NodeKind.session, title: title, canvasId: canvasId, x: x, y: y, startAt: startAt, endAt: endAt ?? startAt.add(const Duration(hours: 1)),
        calendar: calendar, linkFrom: taskId, linkFromKind: NodeKind.task, place: place && data.canvases[canvasId]?.kind != CanvasKind.flow, rollouts: rollouts,
      );
      final writes = [...task.writes, ...session.writes];
      return (session is CalendarChange ? CalendarChange('Add task', writes, session.steps) : Change('Add task', writes), id);
    }
    final synced = calendar != null && _happens(rollouts) && startAt != null && kind.canHoldEvent && (kind == NodeKind.event || endAt != null);
    if (!synced && kind != NodeKind.event && (rollouts.isEmpty || startAt == null)) calendar = null;
    final eventId = synced ? newEventId() : null;
    final (change, id) = edits.createNode(
      kind: kind,
      title: title,
      canvasId: canvasId,
      x: x,
      y: y,
      priority: priority,
      startAt: startAt,
      endAt: endAt,
      dueAt: dueAt,
      linkFrom: linkFrom,
      linkFromKind: linkFromKind,
      place: place,
      calendarId: calendar?.id,
      eventId: eventId,
      color: calendar?.color,
      rollouts: rollouts,
    );
    if (!synced) return (change, id);
    return (
      CalendarChange('Add ${kind.name}', change.writes, [
        InsertStep(calendar!.id, eventId!, {'summary': title, ...times(startAt, endAt), 'extendedProperties': {'private': {'tucsonNode': id}}}),
      ]),
      id,
    );
  }

  late final _rollouts = Rollouts(data);

  /// Something in [rollouts] is on the plan (not only possible).
  bool _happens(List<String> rollouts) =>
      _rollouts.stateOf(PlanNode(id: '', kind: NodeKind.event, title: '', rollouts: rollouts)) == RolloutState.on;

  /// [change] to Rollouts (or their branches), with Google Calendar
  /// following: what happens now goes in, what no longer does comes out.
  /// [kept] says what could not be taken out, and why.
  Future<({Change change, List<String> kept})> following(Change change) async {
    if (change.isEmpty) return (change: change, kept: const <String>[]);
    final after = data.after(change);
    final before = {for (final n in rolloutCalendar(data, _clock()).add) n.id};
    final due = rolloutCalendar(after, _clock());
    final next = PlanEdits(after, edits.newId, clock: _clock);
    final steps = <CalendarStep>[], released = <PlanNode>[], held = <PlanNode>[], kept = <String>[];
    for (final n in due.add) {
      final to = before.contains(n.id) ? null : calendars.where((c) => c.id == n.calendarId && c.writable).firstOrNull;
      if (to == null) continue;
      final eventId = newEventId();
      steps.add(_insert(to.id, eventId, n));
      held.add(n.copyWith(source: NodeSources.calendar, eventId: eventId, color: to.color));
    }
    for (final n in due.remove) {
      try {
        if (await _removable(n, verb: 'taken out')) steps.add(DeleteStep(n.calendarId!, n.eventId!));
        released.add(n);
      } on CalendarWriteError catch (e) {
        if (e.status != null) rethrow;
        kept.add(e.message);
      }
    }
    final all = Change.join(change.label, [change, next.updateNodes(held), next.releaseEvents(released)]);
    return (change: steps.isEmpty ? all : CalendarChange(all.label, all.writes, steps), kept: kept);
  }

  /// The event as Google has it now; refused when it was deleted there or
  /// changed since the mirror last saw it (its times or title).
  Future<Map<String, dynamic>> _fresh(PlanNode n, {bool checkTitle = true}) async {
    final event = await _client.get(n.calendarId!, n.eventId!);
    if (event['status'] == 'cancelled') throw CalendarWriteError('"${n.title}" was deleted in Google Calendar.');
    DateTime? when(Object? t) => t is Map ? (t['dateTime'] is String ? DateTime.parse(t['dateTime'] as String) : (t['date'] is String ? DateTime.parse(t['date'] as String) : null)) : null;
    bool same(DateTime? a, DateTime? b) => a == null || b == null || a.difference(b).abs() < const Duration(minutes: 1);
    final summary = (event['summary'] as String?)?.trim() ?? '';
    final titleChanged = checkTitle && (summary.isEmpty ? n.title != '(busy)' : summary != n.title);
    if (!same(when(event['start']), n.startAt) || (n.endAt != null && !same(when(event['end']), n.endAt)) || titleChanged) {
      throw CalendarWriteError('"${n.title}" changed in Google Calendar since the last sync; try again after it updates.');
    }
    return event;
  }

  DocWrite _write(PlanNode before, PlanNode after) =>
      DocWrite(PlanCollections.nodes, before.id, before: before.toFields(), after: after.copyWith(updatedAt: _clock()).toFields());

  /// Saves [updated] (an edit of [node]: title, times, anything else). For a
  /// calendar event, a new title or new times go to Google Calendar too (this
  /// event only, for an instance of a recurring one). Its kind may change to
  /// another that can hold an event; the event stays with it.
  Future<Change> update(PlanNode node, PlanNode updated, {String label = 'Edit'}) async {
    if (!node.isFromCalendar || node.calendarId == null || node.eventId == null) {
      return rescheduled(edits.updateNodes([updated], label: label));
    }
    if (!updated.kind.canHoldEvent) {
      throw CalendarWriteError('A ${updated.kind.label} can\'t be in Google Calendar; set its calendar to None first.');
    }
    final patch = <String, dynamic>{
      if (updated.title != node.title) 'summary': updated.title,
      if (updated.startAt != node.startAt || updated.endAt != node.endAt)
        if (updated.startAt != null) ...times(updated.startAt!, updated.endAt),
    };
    if (patch.isEmpty) return edits.updateNodes([updated], label: label);
    if (updated.startAt == null) throw CalendarWriteError('A calendar event needs a time; set its calendar to None first.');
    final event = await _fresh(node);
    return CalendarChange(label, [_write(node, updated)], [
      PatchStep(node.calendarId!, node.eventId!, before: {for (final k in patch.keys) k: event[k]}, after: patch),
    ]);
  }

  /// Puts the Event, Session, Milestone or Deliverable in [to] (null: plan only): made there when it had no
  /// calendar, moved there from another, deleted from Google Calendar for
  /// none.
  Future<Change> setCalendar(PlanNode node, CalendarInfo? to) async {
    if (to != null && node.isAgentWork) throw CalendarWriteError('"${node.title}" is an Ironforge Session: it has a lane of its own and no event in your calendar.');
    if (to != null && !node.kind.canHoldEvent) throw CalendarWriteError('A ${node.label} does not go in a calendar: give the time to a Session of it.');
    final from = node.isFromCalendar ? node.calendarId : null;
    if (from == to?.id && (from != null || node.calendarId == null)) return Change('Calendar', const []);
    if (from == null && _rollouts.stateOf(node) != RolloutState.on) {
      // Only possible: where it goes once its Rollout is taken.
      return edits.updateNodes([node.copyWith(calendarId: to?.id)], label: 'Calendar');
    }
    if (from == null) {
      if (node.startAt == null) throw CalendarWriteError('Give "${node.title}" a time first.');
      final eventId = newEventId();
      final after = node.copyWith(source: NodeSources.calendar, calendarId: to!.id, eventId: eventId, color: to.color);
      return CalendarChange('Calendar', [_write(node, after)], [
        _insert(to.id, eventId, node),
      ]);
    }
    if (isRecurringInstance(node.eventId)) {
      throw CalendarWriteError('"${node.title}" repeats: change its calendar in Google Calendar (the whole series moves).');
    }
    final event = await _fresh(node);
    if (to == null) {
      final after = node.copyWith(source: null, calendarId: null, eventId: null, link: null, color: null,
          googleReminders: null, googleDefault: false);
      return CalendarChange('Calendar: none', [_write(node, after)], [DeleteStep(from, node.eventId!)]);
    }
    // Its own colour stays; else it takes the new calendar's.
    final after = node.copyWith(calendarId: to.id, color: event['colorId'] != null ? node.color : to.color);
    return CalendarChange('Calendar: ${to.name}', [_write(node, after)], [MoveStep(from, node.eventId!, to.id)]);
  }

  /// Gives [nodeId] (without a time) the time [start]–[end], from the
  /// Processing list: it goes in Google Calendar, where it was before, else
  /// the calendar used last. A Task's time is given to a Session of it (one
  /// that waits for a time, else a new one); Ironforge's keep out of Google.
  Change schedule(String nodeId, DateTime start, DateTime? end, {CalendarInfo? fallback}) {
    final n = data.nodes[nodeId]!;
    if (n.kind == NodeKind.task) {
      final waits = [
        for (final l in data.liveLinks)
          if (l.from == n.id && l.kind == LinkKind.breakdown)
            if (data.nodes[l.to] case final s? when s.kind == NodeKind.session && !s.isTimed && !s.status.isClosed && !s.isAgentWork) s.id,
      ].firstOrNull;
      if (waits != null) return schedule(waits, start, end, fallback: fallback);
      return create(
        kind: NodeKind.session, title: n.title, canvasId: '', x: 0, y: 0, place: false, startAt: start, endAt: end ?? start.add(const Duration(hours: 1)),
        linkFrom: n.id, calendar: fallback, rollouts: n.rollouts,
      ).$1;
    }
    final timed = n.copyWith(startAt: start, endAt: n.kind.isPoint ? null : end, calendarId: n.canHaveEvent ? n.calendarId ?? fallback?.id : n.calendarId);
    return rescheduled(edits.updateNodes([timed], label: 'Schedule'));
  }

  /// [change], with a new Google event for each thing in it that was taken off
  /// the schedule and has a time again: back in the calendar it came from.
  Change rescheduled(Change change) {
    final inserts = <CalendarStep>[];
    final writes = <DocWrite>[];
    for (final w in change.writes) {
      final n = w.collection == PlanCollections.nodes && w.after != null ? PlanNode.fromFields(w.id, w.after!) : null;
      final waiting = n != null && n.canHaveEvent && !n.isFromCalendar && n.eventId == null && n.calendarId != null &&
          n.isTimed && data.nodes[n.id]?.isTimed == false && _happens(n.rollouts);
      final to = waiting ? calendars.where((c) => c.id == n.calendarId && c.writable).firstOrNull : null;
      if (to == null) {
        writes.add(w);
        continue;
      }
      final eventId = newEventId();
      inserts.add(_insert(to.id, eventId, n!));
      writes.add(DocWrite(w.collection, w.id, before: w.before,
          after: n.copyWith(source: NodeSources.calendar, eventId: eventId, color: to.color).toFields()));
    }
    if (inserts.isEmpty) return change;
    return CalendarChange(change.label, writes, [if (change is CalendarChange) ...change.steps, ...inserts]);
  }

  static InsertStep _insert(String calendarId, String eventId, PlanNode n) => InsertStep(calendarId, eventId, {
    'summary': n.title,
    if (n.notes.trim().isNotEmpty) 'description': n.notes,
    ...times(n.startAt!, n.endAt),
    'extendedProperties': {'private': {'tucsonNode': n.id}},
  });

  /// Gives the Sessions in [ids] to [executor] (null: the operator again).
  /// Their events leave Google Calendar in the same step;
  /// refused, with the reason, when an event there isn't his to delete.
  Future<Change> assign(Set<String> ids, String? executor) async {
    final change = edits.assign(ids, executor);
    if (executor == null || change.isEmpty) return change;
    final steps = <CalendarStep>[];
    for (final e in edits.scheduledEvents({for (final id in ids) if (data.nodes[id]?.kind.canBeAgentWork ?? false) id})) {
      if (await _removable(e)) steps.add(DeleteStep(e.calendarId!, e.eventId!));
    }
    return steps.isEmpty ? change : CalendarChange(change.label, change.writes, steps);
  }

  /// Takes nodes off the schedule and onto the Processing list, whatever
  /// their kind: their times go, and so do their Google events (of a
  /// repeating one, this instance only). Those that can't are left as they
  /// are, with the reason in `kept`; refused when none can.
  Future<({Change change, Set<String> ids, List<String> kept})> unschedule(Set<String> ids) async {
    final kept = <String>[];
    final can = <String>{};
    final steps = <CalendarStep>[];
    final timed = [for (final id in ids) if (data.nodes[id] case final n? when n.isTimed) n];
    if (timed.isEmpty) throw CalendarWriteError('Nothing selected has a time.');
    await Future.wait([
      for (final n in timed)
        () async {
          try {
            final mine = <CalendarStep>[];
            for (final e in edits.scheduledEvents({n.id})) {
              if (await _removable(e)) mine.add(DeleteStep(e.calendarId!, e.eventId!));
            }
            can.add(n.id);
            steps.addAll(mine);
          } on CalendarWriteError catch (e) {
            kept.add(e.message);
          }
        }(),
    ]);
    if (can.isEmpty) throw CalendarWriteError(kept.join(' '));
    final plain = edits.unschedule(can);
    return (change: steps.isEmpty ? plain : CalendarChange(plain.label, plain.writes, steps), ids: can, kept: kept);
  }

  /// Whether [n]'s Google event is still there to delete (false: already
  /// gone); refused, with the reason, when it isn't the operator's to delete.
  Future<bool> _removable(PlanNode n, {String verb = 'unscheduled'}) async {
    final calendar = calendars.where((c) => c.id == n.calendarId).firstOrNull;
    if (calendar != null && !calendar.writable) {
      throw CalendarWriteError('"${n.title}" can\'t be $verb: ${calendar.name} is read-only.');
    }
    final Map<String, dynamic> event;
    try {
      event = await _client.get(n.calendarId!, n.eventId!);
    } on CalendarWriteError catch (e) {
      if (e.status == 404 || e.status == 410) return false;
      rethrow;
    }
    if (event['status'] == 'cancelled') return false;
    final organizer = event['organizer'];
    if (organizer is Map && organizer['self'] != true && organizer['email'] != null) {
      final who = organizer['displayName'] ?? organizer['email'];
      throw CalendarWriteError('"${n.title}" can\'t be $verb: $who organises it. Decline it in Google Calendar instead.');
    }
    return true;
  }

  /// Makes one of two nodes that are the same thing ([PlanEdits.merge]); a
  /// second Google event goes, or takes the kept one's name and time.
  Future<Change> merge(String keepId, String dropId) async {
    final m = edits.merge(keepId, dropId);
    final c = m.calendar;
    if (c == null) return m.change;
    final drop = data.nodes[dropId]!;
    if (c.delete) {
      if (!await _removable(drop, verb: 'removed')) return m.change;
      return CalendarChange(m.change.label, m.change.writes, [DeleteStep(c.calendarId, c.eventId)]);
    }
    final patch = {'summary': m.node.title, if (m.node.startAt != null) ...times(m.node.startAt!, m.node.endAt)};
    final event = await _fresh(drop);
    return CalendarChange(m.change.label, m.change.writes, [
      PatchStep(c.calendarId, c.eventId, before: {for (final k in patch.keys) k: event[k]}, after: patch),
    ]);
  }

  /// Deletes nodes everywhere; calendar events in Google Calendar too.
  Future<Change> delete(Set<String> ids) async {
    final steps = <CalendarStep>[];
    for (final id in ids) {
      final n = data.nodes[id];
      if (n == null || !n.isFromCalendar || n.calendarId == null || n.eventId == null) continue;
      if (n.status == NodeStatus.dropped) continue; // already gone from the calendar
      await _fresh(n, checkTitle: false);
      steps.add(DeleteStep(n.calendarId!, n.eventId!));
    }
    final plain = edits.deleteNodesAndEvents(ids);
    return steps.isEmpty ? plain : CalendarChange(plain.label, plain.writes, steps);
  }
}
