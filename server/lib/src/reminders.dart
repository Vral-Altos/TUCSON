import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart';

import 'reminder_store.dart';

/// TUCSON's push reminders (DECISIONS.md 04/12/26 "Web push", 11/12/26
/// "Opt-in reminders"), run by the cloud runner (`tucson_mcp reminders`) on
/// each 30-minute sweep and at each tick it asked for: every run sends what
/// is due and asks [tick] for a run at each reminder's minute in the next
/// [horizon] (a Cloud Task calling the runner's `/tick`), so nothing runs
/// every minute.
///
/// - **Events, Sessions, deadlines**: only the reminders a node has
///   ([ReminderSettings.fires]: its own, Google Calendar's, and the
///   operator's defaults). Every writer (the app, the MCP server, the
///   mirror) keeps the next one on the node as `remindAt`, so a run reads
///   only what is due or about to be; after sending, the run moves
///   `remindAt` on. When the settings change, every node is re-stamped.
/// - **Standing Order**: when TUCSON's own edits (`tucson_plan_changes`)
///   change its order.
///
/// Each reminder is sent once: a marker per (user, node, time) in
/// [sentCollection], created only if absent; one node is one occurrence of
/// a recurring event, and a moved event's reminders have new times. A
/// reminder found late (made after the sweep before it) is still sent up to
/// [ReminderFire.lateLimit] after its time, unless what it leads up to has
/// started.
class Reminders {
  Reminders(this.db, this.push, {this.tick, DateTime Function()? clock, this.offset = operatorUtcOffset})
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

  /// Due within this is sent now (a tick runs at the start of its minute).
  static const grace = Duration(minutes: 1);

  Future<String> run() async {
    final now = _clock().toUtc();
    final users = await push.devices('tucson');
    if (users.isEmpty) return 'reminders: no devices';
    final store = ReminderStore(db);
    final settings = await store.settings();
    final restamped = await store.restampIfChanged(settings, now);
    final prefs = {
      for (final uid in users.keys) uid: (await db.get('users/$uid/notifyPrefs/tucson'))?.data ?? const <String, Object?>{},
    };
    var sent = 0;
    final ticks = <DateTime>{};
    final moves = <String, DateTime?>{};
    final docs = await db.query(PlanCollections.nodes, ranges: [(ReminderSettings.remindAtField, '<=', now.add(horizon))]);
    final rollouts = await _rollouts();
    for (final d in docs) {
      final n = PlanNode.fromFields(d.id, d.data);
      if (rollouts != null && rollouts.stateOf(n) != RolloutState.on) continue; // it may never happen
      final fires = settings.fires(n);
      final due = [for (final f in fires) if (!f.at.isAfter(now.add(grace)) && f.liveAt(now)) f];
      for (final uid in users.keys) {
        final p = prefs[uid]!;
        if (p['enabled'] == false || due.isEmpty) continue;
        final claimed = <ReminderFire>[];
        for (final f in due) {
          if (p[f.isDeadline(n) ? 'deadlines' : 'events'] == false) continue;
          if (await _claim('${uid}_${n.id}_at_${f.at.millisecondsSinceEpoch}', {'uid': uid, 'nodeId': n.id, 'fireAt': f.at, 'source': f.source.name})) {
            claimed.add(f);
          }
        }
        // Several due at once (found late): one notification, the latest.
        if (claimed.isNotEmpty) sent += await push.deliver(note(n, claimed.last, now), uid: uid, presence: false);
      }
      final next = settings.nextAfter(n, now.add(grace));
      final stored = d.data[ReminderSettings.remindAtField];
      if (stored is! DateTime || next == null || !stored.isAtSameMomentAs(next)) moves[n.id] = next;
      if (tick != null && next != null && !next.isAfter(now.add(horizon))) ticks.add(_minute(next));
    }
    await store.setRemindAt(moves);
    sent += await _standingOrder(now);
    if (_wall(now).hour == 3) await _prune(now);
    var asked = 0;
    if (tick != null) {
      for (final at in ticks) {
        await tick!(at, 'tucson-reminders-${at.millisecondsSinceEpoch ~/ 60000}');
        asked++;
      }
    }
    return 'reminders: sent $sent${asked > 0 ? ', $asked tick(s) asked' : ''}${restamped > 0 ? ', $restamped re-stamped' : ''}';
  }

  /// The Rollouts (null: there are none), with the branches they go with.
  Future<Rollouts?> _rollouts() async {
    final docs = await db.list(PlanCollections.rollouts, max: 500);
    if (docs.isEmpty) return null;
    final branches = await db.query(PlanCollections.links, where: {'kind': LinkKind.branch.name});
    return Rollouts(PlanData(
      rollouts: {for (final d in docs) d.id: Rollout.fromFields(d.id, d.data)},
      links: {for (final d in branches) d.id: PlanLink.fromFields(d.id, d.data)},
    ));
  }

  /// [t] at the start of its minute (a reminder at 14:20:30 runs at 14:20).
  static DateTime _minute(DateTime t) => DateTime.fromMillisecondsSinceEpoch(t.millisecondsSinceEpoch ~/ 60000 * 60000, isUtc: true);

  DateTime _wall(DateTime utc) => utc.add(offset);

  static String _pad(int v) => v.toString().padLeft(2, '0');

  String _time(DateTime utc) {
    final w = _wall(utc);
    return '${_pad(w.hour)}:${_pad(w.minute)}';
  }

  static const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// `Today`, `Tomorrow`, `Wed 17 Dec`.
  String _day(DateTime utc, DateTime now) {
    final w = _wall(utc), n = _wall(now);
    final days = DateTime.utc(w.year, w.month, w.day).difference(DateTime.utc(n.year, n.month, n.day)).inDays;
    return switch (days) { 0 => 'Today', 1 => 'Tomorrow', -1 => 'Yesterday', _ => '${_weekdays[w.weekday - 1]} ${w.day} ${_months[w.month - 1]}' };
  }

  /// `In 10 min`, `Starts now`, `Tomorrow 09:30`.
  String _when(DateTime t, DateTime now, {String verb = 'Starts'}) {
    final mins = (t.difference(now).inSeconds / 60).round();
    if (mins <= 0) return '$verb now';
    if (mins <= 90) return verb == 'Starts' ? 'In $mins min' : '$verb in $mins min';
    final day = _day(t, now);
    return '${verb == 'Starts' ? '' : '$verb '}$day ${_time(t)}'.trim();
  }

  bool _allDay(PlanNode n) {
    if (n.startAt == null || n.endAt == null) return false;
    final s = _wall(n.startAt!.toUtc()), e = _wall(n.endAt!.toUtc());
    bool midnight(DateTime t) => t.hour == 0 && t.minute == 0;
    return midnight(s) && midnight(e) && e.difference(s).inHours % 24 == 0;
  }

  /// The notification for [f] on [n] at [now].
  PushNote note(PlanNode n, ReminderFire f, DateTime now) {
    final msg = f.reminder.message;
    if (f.isDeadline(n) && n.dueAt != null) {
      final due = n.dueAt!.toUtc();
      final day = _day(due, now);
      final dueWall = _wall(due);
      final atTime = dueWall.hour == 0 && dueWall.minute == 0 ? '' : ' at ${_time(due)}';
      final head = switch (day) { 'Today' => 'Due today', 'Tomorrow' => 'Due tomorrow', 'Yesterday' => 'Overdue', _ => 'Due $day' };
      return PushNote(
        app: 'tucson', kind: 'deadlines',
        title: '$head: ${n.title}',
        body: [?msg, '${n.kind.label}${atTime.isEmpty ? '' : ', due$atTime'}', if (n.notes.trim().isNotEmpty) PushSender.firstLine(n.notes)].join(' · '),
        url: nodeUrl(n.id), tag: 'node-${n.id}',
      );
    }
    final start = n.startAt?.toUtc();
    final String? when;
    if (start == null) {
      when = n.notes.trim().isEmpty ? n.kind.label : '${n.kind.label} · ${PushSender.firstLine(n.notes)}';
    } else if (f.reminder.anchor == ReminderAnchor.end && !f.reminder.isAbsolute && n.endAt != null) {
      when = _when(n.endAt!.toUtc(), now, verb: 'Ends');
    } else {
      when = _when(start, now);
    }
    final span = start == null || _allDay(n)
        ? (start == null ? null : 'All day')
        : n.endAt == null ? _time(start) : '${_time(start)}–${_time(n.endAt!.toUtc())}';
    return PushNote(
      app: 'tucson', kind: 'events',
      title: n.title.trim().isEmpty ? (n.kind == NodeKind.session ? 'Session' : n.kind.label) : n.title,
      body: [?msg, when, ?span, if (n.kind == NodeKind.session) 'Session'].join(' · '),
      url: nodeUrl(n.id), tag: 'node-${n.id}',
    );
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
    final (nodes, links, rollouts) = await (
      db.list(PlanCollections.nodes, max: 5000), db.list(PlanCollections.links, max: 10000), db.list(PlanCollections.rollouts, max: 500),
    ).wait;
    final data = PlanData(
      nodes: {for (final d in nodes) d.id: PlanNode.fromFields(d.id, d.data)},
      links: {for (final d in links) d.id: PlanLink.fromFields(d.id, d.data)},
      rollouts: {for (final d in rollouts) d.id: Rollout.fromFields(d.id, d.data)},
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
