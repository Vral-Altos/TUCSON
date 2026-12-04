import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart';

/// TUCSON's push reminders (DECISIONS.md 04/12/26, "Web push"), run by the
/// cloud runner (`tucson_mcp reminders`) on each 30-minute sweep and at each
/// tick it asked for: every run sends what is due and asks [tick] for a run
/// at each reminder's minute in the next [horizon] (a Cloud Task calling the
/// runner's `/tick`), so nothing runs every minute:
///
/// - **Events and Sessions**: [defaultLeadMin] minutes before they start
///   (the operator's `eventLeadMin` in `users/{uid}/notifyPrefs/tucson`).
///   A Session placed on the calendar is reminded through its event.
/// - **Deadlines**: at 09:00 SGT on the due day and the day before.
/// - **Standing Order**: when TUCSON's own edits (`tucson_plan_changes`)
///   change its order.
///
/// Each reminder is sent once: a marker per (user, item, occurrence) in
/// [sentCollection], created only if absent; a moved event is a new
/// occurrence. Nothing is read beyond the device list while no TUCSON
/// device is registered. An event made or moved after the sweep before its
/// reminder is reminded at the next sweep if it has not started by then.
class Reminders {
  Reminders(this.db, this.push, {this.tick, DateTime Function()? clock, this.offset = const Duration(hours: 8)})
    : _clock = clock ?? DateTime.now;

  final Firestore db;
  final PushSender push;
  final DateTime Function() _clock;

  /// Asks for a run at a time: [name] is the same for the same minute, so
  /// asking twice makes one run. Null: sweeps only (a test, the Mac).
  final Future<void> Function(DateTime at, String name)? tick;

  /// How far ahead each run asks for ticks: past the next sweep.
  static const horizon = Duration(minutes: 40);

  /// The operator's wall clock (Asia/Singapore).
  final Duration offset;

  static const sentCollection = 'tucson_reminders_sent';
  static const statePath = 'tucson_plan_sync/reminders';
  static const defaultLeadMin = 10;

  /// A start already passed by this much still counts (lead 0, a late tick).
  static const grace = Duration(minutes: 1);

  /// Deadline reminders go out from 09:00 to 09:30 SGT.
  static const deadlineHour = 9;

  Future<String> run() async {
    final now = _clock().toUtc();
    final users = await push.devices('tucson');
    if (users.isEmpty) return 'reminders: no devices';
    var sent = 0;
    final ticks = <DateTime>{};
    for (final uid in users.keys) {
      final prefs = (await db.get('users/$uid/notifyPrefs/tucson'))?.data ?? const {};
      if (prefs['enabled'] == false) continue;
      if (prefs['events'] != false) {
        sent += await _starts(uid, now, _lead(prefs));
        if (tick != null) ticks.addAll(await _startTicks(now, _lead(prefs)));
      }
      if (prefs['deadlines'] != false) {
        sent += await _deadlines(uid, now);
        ticks.addAll(_deadlineTicks(now));
      }
    }
    sent += await _standingOrder(now);
    if (_wall(now).hour == 3) await _prune(now);
    var asked = 0;
    if (tick != null) {
      for (final at in ticks) {
        await tick!(at, 'tucson-reminders-${at.millisecondsSinceEpoch ~/ 60000}');
        asked++;
      }
    }
    return 'reminders: sent $sent${asked > 0 ? ', $asked tick(s) asked' : ''}';
  }

  /// The minutes in (now, now + [horizon]] at which an event or Session's
  /// reminder falls due.
  Future<Iterable<DateTime>> _startTicks(DateTime now, int leadMin) async {
    final lead = Duration(minutes: leadMin);
    final docs = await db.query(PlanCollections.nodes,
        ranges: [('startAt', '>', now.add(lead)), ('startAt', '<=', now.add(lead).add(horizon))]);
    return [
      for (final d in docs)
        if (PlanNode.fromFields(d.id, d.data) case final n
            when (n.kind == NodeKind.event || (n.kind == NodeKind.session && n.scheduledEventId == null)) &&
                !n.status.isClosed && !_allDay(n))
          _minute(n.startAt!.toUtc().subtract(lead)),
    ];
  }

  /// 09:00 SGT when it falls in (now, now + [horizon]].
  List<DateTime> _deadlineTicks(DateTime now) {
    final wall = _wall(now);
    var at = DateTime.utc(wall.year, wall.month, wall.day, deadlineHour).subtract(offset);
    if (!at.isAfter(now)) at = at.add(const Duration(days: 1));
    return at.isAfter(now.add(horizon)) ? const [] : [at];
  }

  /// [t] at the start of its minute (a reminder at 14:20:30 runs at 14:20).
  static DateTime _minute(DateTime t) => DateTime.fromMillisecondsSinceEpoch(t.millisecondsSinceEpoch ~/ 60000 * 60000, isUtc: true);

  static int _lead(Map<String, Object?> prefs) {
    final v = prefs['eventLeadMin'];
    return v is int && v >= 0 && v <= 1440 ? v : defaultLeadMin;
  }

  DateTime _wall(DateTime utc) => utc.add(offset);

  String _date(DateTime wall) =>
      '${wall.year.toString().padLeft(4, '0')}-${wall.month.toString().padLeft(2, '0')}-${wall.day.toString().padLeft(2, '0')}';

  String _time(DateTime utc) {
    final w = _wall(utc);
    return '${w.hour.toString().padLeft(2, '0')}:${w.minute.toString().padLeft(2, '0')}';
  }

  bool _allDay(PlanNode n) {
    if (n.startAt == null || n.endAt == null) return false;
    final s = _wall(n.startAt!.toUtc()), e = _wall(n.endAt!.toUtc());
    bool midnight(DateTime t) => t.hour == 0 && t.minute == 0;
    return midnight(s) && midnight(e) && e.difference(s).inHours % 24 == 0;
  }

  /// Claims the marker [id]; false when it was already sent.
  Future<bool> _claim(String id, Map<String, Object?> fields) async {
    final path = '$sentCollection/$id';
    if (await db.get(path) != null) return false;
    try {
      await db.set(path, {...fields, 'at': _clock().toUtc()}, mustNotExist: true);
      return true;
    } on PreconditionFailed {
      return false;
    }
  }

  static String nodeUrl(String id) => '/?n=${Uri.encodeQueryComponent(id)}';

  Future<int> _starts(String uid, DateTime now, int leadMin) async {
    final lead = Duration(minutes: leadMin);
    // Anything about to start within the lead time and not yet reminded:
    // also events made, or a lead lengthened, after their reminder time.
    final from = now.subtract(grace);
    final docs = await db.query(PlanCollections.nodes,
        ranges: [('startAt', '>=', from), ('startAt', '<=', now.add(lead).add(const Duration(minutes: 1)))]);
    var sent = 0;
    for (final d in docs) {
      final n = PlanNode.fromFields(d.id, d.data);
      if (n.kind != NodeKind.event && n.kind != NodeKind.session) continue;
      if (n.status.isClosed || n.startAt == null || _allDay(n)) continue;
      // A placed Session is reminded through its calendar event.
      if (n.kind == NodeKind.session && n.scheduledEventId != null) continue;
      final start = n.startAt!.toUtc();
      if (!await _claim('${uid}_${n.id}_start_${start.millisecondsSinceEpoch}', {'uid': uid, 'nodeId': n.id, 'kind': 'start'})) continue;
      final mins = (start.difference(now).inSeconds / 60).round();
      final when = mins <= 0 ? 'Starts now' : 'In $mins min';
      final span = n.endAt == null ? _time(start) : '${_time(start)}–${_time(n.endAt!.toUtc())}';
      sent += await push.deliver(
        PushNote(
          app: 'tucson', kind: 'events',
          title: n.title.trim().isEmpty ? (n.kind == NodeKind.session ? 'Session' : 'Event') : n.title,
          body: '$when · $span${n.kind == NodeKind.session ? ' · Session' : ''}',
          url: nodeUrl(n.id), tag: 'node-${n.id}',
        ),
        uid: uid,
        presence: false,
      );
    }
    return sent;
  }

  Future<int> _deadlines(String uid, DateTime now) async {
    final wall = _wall(now);
    if (wall.hour != deadlineHour || wall.minute >= 30) return 0;
    final today = DateTime.utc(wall.year, wall.month, wall.day).subtract(offset);
    final docs = await db.query(PlanCollections.nodes,
        ranges: [('dueAt', '>=', today), ('dueAt', '<', today.add(const Duration(days: 2)))]);
    var sent = 0;
    final todayKey = _date(wall);
    for (final d in docs) {
      final n = PlanNode.fromFields(d.id, d.data);
      if (n.status.isClosed || n.dueAt == null) continue;
      final due = n.dueAt!.toUtc();
      final isToday = due.isBefore(today.add(const Duration(days: 1)));
      final which = isToday ? 'today' : 'eve';
      if (!await _claim('${uid}_${n.id}_due_${due.millisecondsSinceEpoch}_$which', {'uid': uid, 'nodeId': n.id, 'kind': 'due-$which', 'day': todayKey})) {
        continue;
      }
      final dueWall = _wall(due);
      final atTime = dueWall.hour == 0 && dueWall.minute == 0 ? '' : ' at ${_time(due)}';
      sent += await push.deliver(
        PushNote(
          app: 'tucson', kind: 'deadlines',
          title: isToday ? 'Due today: ${n.title}' : 'Due tomorrow: ${n.title}',
          body: '${n.kind.label}${atTime.isEmpty ? '' : ', due$atTime'}${n.notes.trim().isEmpty ? '' : ' · ${PushSender.firstLine(n.notes)}'}',
          url: nodeUrl(n.id), tag: 'node-${n.id}',
        ),
        uid: uid,
        presence: false,
      );
    }
    return sent;
  }

  /// The Standing Order's order as one string: pinboard, then each
  /// project's tasks, then each area's, then recurring work.
  static String signature(Uso uso) => [
    for (final i in uso.pinboard) 'p:${i.node.id}',
    for (final p in uso.projects) ...[for (final i in p.tasks) '${p.project.id}:${i.node.id}'],
    for (final e in uso.areas.entries) ...[for (final i in e.value) 'a${e.key}:${i.node.id}'],
    for (final i in uso.recurring) 'r:${i.node.id}',
  ].join(',');

  static String? first(Uso uso) =>
      uso.pinboard.firstOrNull?.node.title ??
      uso.projects.expand((p) => p.tasks).firstOrNull?.node.title ??
      uso.areas.values.expand((l) => l).firstOrNull?.node.title;

  /// Only after TUCSON changed the plan (its change log): the operator's own
  /// edits in the app need no notification.
  Future<int> _standingOrder(DateTime now) async {
    final state = await db.get(statePath);
    final seen = state?.data['changesSeenAt'];
    final changes = seen is DateTime
        ? await db.query(PlanCollections.changes, ranges: [('at', '>', seen)], orderBy: 'at')
        : const <Doc>[];
    if (seen is DateTime && changes.isEmpty) return 0;
    final (nodes, links) = await (db.list(PlanCollections.nodes, max: 5000), db.list(PlanCollections.links, max: 10000)).wait;
    final data = PlanData(
      nodes: {for (final d in nodes) d.id: PlanNode.fromFields(d.id, d.data)},
      links: {for (final d in links) d.id: PlanLink.fromFields(d.id, d.data)},
      canvases: const {},
      placements: const {},
    );
    final uso = Uso.of(data, now: now);
    final sig = signature(uso);
    final lastAt = changes.map((c) => c.data['at']).whereType<DateTime>().fold<DateTime?>(
        seen is DateTime ? seen : null, (a, b) => a == null || b.isAfter(a) ? b : a) ?? now;
    final before = state?.data['usoSignature'];
    try {
      await db.set(statePath, {'changesSeenAt': lastAt, 'usoSignature': sig, 'checkedAt': now},
          mask: ['changesSeenAt', 'usoSignature', 'checkedAt'], ifUpdateTime: state?.updateTime, mustNotExist: state == null);
    } on PreconditionFailed {
      return 0; // another run took it
    }
    if (before is! String || before == sig) return 0;
    final summary = changes.map((c) => c.data['summary']).whereType<String>().where((s) => s.trim().isNotEmpty).lastOrNull;
    final top = first(uso);
    return push.deliver(PushNote(
      app: 'tucson', kind: 'standingOrder', title: 'Standing Order changed',
      body: [?summary, if (top != null) 'First: $top'].join(' · '),
      url: '/', tag: 'standing-order',
    ));
  }

  Future<void> _prune(DateTime now) async {
    final old = await db.query(sentCollection, ranges: [('at', '<', now.subtract(const Duration(days: 14)))], limit: 500);
    for (final d in old) {
      await db.delete(d.path);
    }
  }
}
