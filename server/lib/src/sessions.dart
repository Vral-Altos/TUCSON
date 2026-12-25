import 'package:plan_core/plan_core.dart' hide Change;
import 'package:service_mesh/service_mesh.dart' hide Placement;

import 'plan.dart';
import 'proposals.dart';
import 'schedule.dart';

/// One Session placed in a context.
class SessionSlot {
  const SessionSlot(this.session, this.start, this.end, this.block, this.calendarId, this.area, {this.late = false});
  final PlanNode session;
  final DateTime start, end;
  final LetrContext block;
  final String calendarId, area;

  /// Only after its due date was there room.
  final bool late;
}

class SessionPlan {
  SessionPlan(this.placed, this.unplaced, this.kept, this.days);
  final List<SessionSlot> placed;

  /// Session id → why it was not placed.
  final Map<String, String> unplaced;

  /// Sessions already on the calendar (not moved: minimum disruption).
  final List<String> kept;

  /// Local date (`YYYY-MM-DD`) → its rota day type.
  final Map<String, String> days;
}

/// Fits unscheduled Sessions into free time in their contexts ([ContextResolver]), in
/// the Standing Order's order ([SchedulingQueue]), dependencies first, before
/// their due dates while there is room. Only his Sessions: Ironforge's have a
/// lane of their own ([IfsPlanner]). Pure: [plan] reads the plan and returns
/// slots; [SessionScheduler] proposes and commits them.
abstract final class SessionPlanner {
  static String _date(DateTime wall) =>
      '${wall.year.toString().padLeft(4, '0')}-${wall.month.toString().padLeft(2, '0')}-${wall.day.toString().padLeft(2, '0')}';

  static bool _allDay(PlanNode n, Duration offset) {
    if (n.startAt == null || n.endAt == null) return false;
    final s = n.startAt!.toUtc().add(offset), e = n.endAt!.toUtc().add(offset);
    bool midnight(DateTime t) => t.hour == 0 && t.minute == 0;
    return midnight(s) && midnight(e) && e.difference(s).inHours % 24 == 0;
  }

  /// [s] is time for a Session needing [ctx]: its context by name, else its
  /// energy tier. Energy that dropped below what the context usually has (an
  /// early night) does not do; energy that rose does.
  static bool _suits(ContextSegment s, WorkContext? ctx) {
    final block = ctx?.block, tier = ctx?.energyTier;
    if (ctx?.location != null && s.location != null && ctx!.location!.trim().toLowerCase() != s.location!.trim().toLowerCase()) return false;
    if (s.interruptible && (ctx?.minBlockMinutes ?? 0) > 30) return false;
    if (block != null) {
      final own = [?s.context, ...s.also].where((c) => c.name.toLowerCase() == block.trim().toLowerCase() || c.id == block).firstOrNull;
      return own != null && (s.tier == null || own.tier == null || s.tier! <= own.tier!);
    }
    return tier != null && s.tier != null && (s.tier == tier || s.baseTier == tier && s.tier! < tier);
  }

  /// A Session with a time is on the calendar already, however it got there.
  static SessionPlan plan(
    PlanData data, {
    required DateTime now,
    required DateTime from,
    required DateTime to,
    Set<String> leave = const {},
  }) {
    final first = _plan(data, now: now, from: from, to: to, leave: leave);
    final late = {for (final s in first.placed) if (s.late) s.session.id};
    if (late.isEmpty) return first;
    // What would miss its date chooses first, if that helps.
    final second = _plan(data, now: now, from: from, to: to, leave: leave, urgent: late);
    final still = second.placed.where((s) => s.late).length;
    return still < late.length && second.placed.length >= first.placed.length ? second : first;
  }

  static SessionPlan _plan(
    PlanData data, {
    required DateTime now,
    required DateTime from,
    required DateTime to,
    required Set<String> leave,
    Set<String> urgent = const {},
  }) {
    final cfg = data.contextSettings;
    final contexts = ContextResolver(data);
    final offset = cfg.offset;
    now = now.toUtc();
    final start = (from.isBefore(now) ? now : from).toUtc();
    to = to.toUtc();
    DateTime wall(DateTime t) => t.toUtc().add(offset);
    DateTime instant(DateTime day, int minutes) => DateTime.utc(day.year, day.month, day.day).add(Duration(minutes: minutes)).subtract(offset);

    final busy = <(DateTime, DateTime)>[];
    final buffer = Duration(minutes: cfg.bufferMinutes);
    final rollouts = Rollouts(data);
    for (final n in data.nodes.values) {
      // What is only possible takes no time from the plan.
      if (!n.takesTime || n.status == NodeStatus.dropped || rollouts.stateOf(n) != RolloutState.on) continue;
      if (!n.isFromCalendar && n.endAt == null) continue;
      if (contexts.isShift(n)) continue; // the day's kind, not one block of it
      if (_allDay(n, offset)) continue; // holidays, reminders: not busy
      busy.add((n.startAt!.toUtc().subtract(buffer), (n.endAt ?? n.startAt!.add(const Duration(minutes: 30))).toUtc().add(buffer)));
    }

    final segments = contexts.segments(start, to, advisory: false);

    // Who comes first in the Standing Order picks first; only dependencies
    // force an order in time.
    final queue = [for (final q in SchedulingQueue.sessions(data, now: now)) if (!q.session.isAgentWork) q];
    final order = [...queue.where((q) => urgent.contains(q.session.id)), ...queue.where((q) => !urgent.contains(q.session.id))];

    final deps = <String, List<String>>{}, parents = <String, List<String>>{};
    for (final l in data.liveLinks) {
      if (l.kind == LinkKind.dependency) (deps[l.to] ??= []).add(l.from);
      if (l.kind == LinkKind.breakdown) (parents[l.to] ??= []).add(l.from);
    }
    final ends = <String, DateTime>{}; // node → when it is done by (timed or placed)
    for (final n in data.nodes.values) {
      if (n.startAt != null) ends[n.id] = (n.endAt ?? n.startAt!).toUtc();
    }

    final placed = <SessionSlot>[];
    final unplaced = <String, String>{};
    final kept = <String>[];
    final days = <String, String>{};
    for (var d = wall(start); !instant(d, 0).isAfter(to); d = d.add(const Duration(days: 1))) {
      days[_date(d)] = contexts.rotaDay(d.subtract(offset));
    }

    bool free(DateTime s, DateTime e) => !busy.any((b) => s.isBefore(b.$2) && b.$1.isBefore(e));

    /// When [id] is over: its own time, else that of all its open Sessions.
    DateTime? doneBy(String id) {
      if (ends[id] case final e?) return e;
      final open = [for (final l in data.liveLinks) if (l.from == id && l.kind == LinkKind.breakdown && !data.nodes[l.to]!.status.isClosed) l.to];
      DateTime? last;
      for (final k in open) {
        final e = data.nodes[k]!.kind == NodeKind.session ? ends[k] : doneBy(k);
        if (e == null) return null;
        if (last == null || e.isAfter(last)) last = e;
      }
      return last;
    }

    for (final QueuedSession(session: s, :area, :due) in order) {
      // Its time is busy already, and what depends on it comes after it.
      if (s.isTimed) {
        kept.add(s.id);
        continue;
      }
      if (leave.contains(s.id)) {
        unplaced[s.id] = 'left alone: in an open proposal, or he took it off or turned it down in the last day';
        continue;
      }
      if (s.recurrence != null) {
        unplaced[s.id] = 'repeats: scheduled by hand or as a recurring event';
        continue;
      }
      final minutes = s.estMinutes;
      if (minutes == null) {
        unplaced[s.id] = 'no estimate (estMinutes)';
        continue;
      }
      final ctx = s.context;
      if (ctx?.block == null && ctx?.energyTier == null) {
        unplaced[s.id] = 'no context or energy tier';
        continue;
      }
      if (ctx?.block case final name? when !data.contexts.values.any((c) => c.enabled && (c.name.toLowerCase() == name.trim().toLowerCase() || c.id == name))) {
        unplaced[s.id] = 'no context named "$name" (known: ${data.contexts.values.where((c) => !c.isModifier).map((c) => c.name).join(', ')})';
        continue;
      }
      // After what it (or the task it serves) waits for.
      var earliest = start;
      String? waits;
      for (final d in {...?deps[s.id], for (final p in parents[s.id] ?? const <String>[]) ...?deps[p]}) {
        final n = data.nodes[d];
        if (n == null || n.status.isClosed) continue;
        final e = doneBy(d);
        if (e == null) {
          waits = n.title;
          break;
        }
        if (e.isAfter(earliest)) earliest = e;
      }
      if (waits != null) {
        unplaced[s.id] = 'waits for "$waits" (open, not scheduled)';
        continue;
      }

      final need = Duration(minutes: ctx?.minBlockMinutes != null && ctx!.minBlockMinutes! > minutes ? ctx.minBlockMinutes! : minutes);
      final length = Duration(minutes: minutes);
      SessionSlot? slot;
      // Stretches that suit it, joined where they follow on.
      final windows = <(DateTime, DateTime, LetrContext)>[];
      for (final x in segments) {
        if (!x.end.isAfter(earliest) || !_suits(x, ctx)) continue;
        if (windows.isNotEmpty && windows.last.$2 == x.start) {
          windows.last = (windows.last.$1, x.end, windows.last.$3);
        } else {
          windows.add((x.start, x.end, x.shown));
        }
      }
      final before = due != null && due.toUtc().isAfter(earliest) ? due.toUtc() : null;
      for (final (open, close, block) in windows) {
        var t = open.isBefore(earliest) ? earliest : open;
        // Step through the window in 5-minute steps from each obstacle.
        while (!t.add(need).isAfter(close) && !t.add(length).isAfter(to)) {
          if (free(t, t.add(need))) {
            slot = SessionSlot(s, t, t.add(length), block, cfg.calendarFor(area), area, late: before != null && t.add(length).isAfter(before));
            break;
          }
          final blocking = busy.where((x) => t.isBefore(x.$2) && x.$1.isBefore(t.add(need))).map((x) => x.$2).reduce((a, b) => a.isAfter(b) ? a : b);
          final m = blocking.minute % 5;
          t = m == 0 ? blocking : blocking.add(Duration(minutes: 5 - m));
        }
        if (slot != null) break;
      }
      if (slot == null) {
        unplaced[s.id] = 'no free ${need.inMinutes} min in ${ctx?.block ?? 'energy ${ctx?.energyTier}'} before ${_date(wall(to))}';
        continue;
      }
      placed.add(slot);
      busy.add((slot.start.subtract(buffer), slot.end.add(buffer)));
      ends[s.id] = slot.end;
    }
    return SessionPlan(placed, unplaced, kept, days);
  }
}

/// Runs the planner against the live plan and calendar: one proposal with
/// every placement ([Proposals]: applied at once, or on his canvas), and each
/// Session then has its time and event.
class SessionScheduler {
  SessionScheduler(this.db, this.plan, this.proposals, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final Firestore db;
  final PlanStore plan;
  final Proposals proposals;
  final DateTime Function() _clock;

  /// The daily run's last date and outcome.
  static const statusPath = 'tucson_plan_sync/sessions';

  String _iso(DateTime t, Duration offset) {
    final w = t.toUtc().add(offset);
    String two(int n) => n.toString().padLeft(2, '0');
    final sign = offset.isNegative ? '-' : '+';
    final o = offset.abs();
    return '${w.year}-${two(w.month)}-${two(w.day)}T${two(w.hour)}:${two(w.minute)}:00$sign${two(o.inHours)}:${two(o.inMinutes % 60)}';
  }

  /// Schedules Sessions between [from] and [to] ([dryRun]: only says where
  /// they would go). What he took off the schedule or turned down in the last
  /// day is left alone.
  Future<Map<String, Object?>> run({required DateTime from, required DateTime to, bool dryRun = false, String trigger = ''}) async {
    final data = await plan.load();
    if (data.contexts.isEmpty) throw ScheduleError('No contexts defined: add them with context_save (doctrine §4–5).');
    final cfg = data.contextSettings;
    final now = _clock().toUtc();
    final p = SessionPlanner.plan(data, now: now, from: from, to: to, leave: await proposals.leaveAlone(data));
    final out = <String, Object?>{
      'placed': [
        for (final s in p.placed)
          {
            'sessionId': s.session.id,
            'title': s.session.title,
            'start': _iso(s.start, cfg.offset),
            'end': _iso(s.end, cfg.offset),
            'block': s.block.name,
            'calendarId': s.calendarId,
            if (s.late) 'late': 'after its due date: no room before it',
          },
      ],
      'unplaced': [for (final MapEntry(:key, :value) in p.unplaced.entries) {'sessionId': key, 'title': data.nodes[key]?.title, 'why': value}],
      'kept': p.kept.length,
      'days': p.days,
    };
    if (p.placed.isEmpty || dryRun) return {...out, 'proposal': null};
    out['proposal'] = await proposals.submit(
      summary: 'Schedule ${p.placed.length} Session${p.placed.length == 1 ? '' : 's'}',
      reason: 'Standing Order priority (threads, sequence, dependencies, due dates) into matching contexts (doctrine §4–5).',
      trigger: trigger.isEmpty ? null : trigger,
      changes: [
        for (final s in p.placed)
          Change(
            action: 'create',
            calendarId: s.calendarId,
            event: {
              'summary': s.session.title,
              if (s.session.objectives != null) 'description': s.session.objectives,
              'start': {'dateTime': _iso(s.start, cfg.offset)},
              'end': {'dateTime': _iso(s.end, cfg.offset)},
              'extendedProperties': {'private': {'tucsonNode': s.session.id, 'tucsonSession': 'true'}},
            },
            why: '${s.block.name}${s.block.tier == null ? '' : ' (tier ${s.block.tier})'}, ${s.area}',
          ),
      ],
    );
    return out;
  }

  static const orderTrigger = 'order';

  /// The Standing Order turned round for [tasks]: proposes that their Sessions
  /// exchange times, so that who comes first now is first in time, and waits
  /// for him. Only Sessions alike (length and context) exchange, from a day
  /// ahead on; an exchange that would break a dependency or a due date is not
  /// made. Null: nothing would move. [revises]: the proposal it replaces.
  Future<Map<String, Object?>?> reorder(PlanData data, Set<String> tasks, {String? revises}) async {
    final now = _clock().toUtc(), from = now.add(const Duration(hours: 24));
    final leave = await proposals.leaveAlone(data, except: revises);
    final alike = <String, List<QueuedSession>>{};
    for (final q in SchedulingQueue.sessions(data, now: now)) {
      final s = q.session;
      if (!tasks.contains(q.task.id) || !s.takesTime || !s.isFromCalendar || s.seriesId != null || s.endAt == null || s.status != NodeStatus.planned) continue;
      if (!s.startAt!.isAfter(from) || leave.contains(s.id)) continue;
      final c = s.context;
      (alike['${s.duration!.inMinutes}|${c?.block}|${c?.energyTier}|${c?.location}|${c?.minBlockMinutes}'] ??= []).add(q);
    }
    var next = data;
    final moves = <PlanNode>[];
    for (final group in alike.values) {
      final slots = [for (final q in group) q.session]..sort((a, b) => a.startAt!.compareTo(b.startAt!));
      final moved = [
        for (final (i, q) in group.indexed)
          if (!q.session.startAt!.isAtSameMomentAs(slots[i].startAt!)) q.session.copyWith(startAt: slots[i].startAt, endAt: slots[i].endAt),
      ];
      if (moved.isEmpty) continue;
      final due = {for (final q in group) q.session.id: q.due};
      if (moved.any((s) => due[s.id] != null && s.endAt!.isAfter(due[s.id]!) && !data.nodes[s.id]!.endAt!.isAfter(due[s.id]!))) continue;
      final after = next.after(PlanEdits(next, (_) => '', clock: () => now).updateNodes(moved));
      if (_outOfOrder(after, now) > _outOfOrder(next, now)) continue;
      next = after;
      moves.addAll(moved);
    }
    if (moves.isEmpty) return null;
    final offset = data.contextSettings.offset;
    return proposals.submit(
      summary: 'New order: ${moves.length} Sessions exchange times',
      reason: 'The Standing Order changed. Nothing moves unless you allow it.',
      trigger: orderTrigger,
      revises: revises,
      waitFor: 'the order changed, and these have their time already',
      changes: [
        for (final s in moves)
          Change(
            action: 'update', calendarId: s.calendarId!, eventId: s.eventId,
            event: {'start': {'dateTime': _iso(s.startAt!, offset)}, 'end': {'dateTime': _iso(s.endAt!, offset)}},
            why: s.startAt!.isBefore(data.nodes[s.id]!.startAt!) ? 'earlier: it comes first now' : 'later: others come first now',
          ),
      ],
    );
  }

  /// Dependencies that are out of order in time, those between Tasks by
  /// their Sessions.
  static int _outOfOrder(PlanData data, DateTime now) {
    final a = PlanAnalysis.of(data, now: now);
    List<PlanNode> work(String id) => [
      if (data.nodes[id]!.isTimed) data.nodes[id]!,
      for (final k in a.children[id] ?? const <String>[]) if (data.nodes[k]!.isTimed && !data.nodes[k]!.status.isClosed) data.nodes[k]!,
    ];
    var n = 0;
    for (final l in data.liveLinks) {
      if (l.kind != LinkKind.dependency) continue;
      for (final x in work(l.from)) {
        for (final y in work(l.to)) {
          if (y.startAt!.isBefore(x.effectiveEnd!)) n++;
        }
      }
    }
    return n;
  }
}

/// The Tasks of the Standing Order, in order, to see what turned round.
abstract final class PlanOrder {
  static List<String> of(PlanData data, DateTime now) => [for (final (t, _) in Uso.of(data, now: now, horizon: null).tasks) t.id];

  /// Tasks that swapped places with another between [before] and [after].
  static Set<String> turned(List<String> before, List<String> after) {
    final was = {for (final (i, id) in before.indexed) id: i};
    final common = [for (final id in after) if (was.containsKey(id)) id];
    return {
      for (var i = 0; i < common.length; i++)
        for (var j = i + 1; j < common.length; j++)
          if (was[common[i]]! > was[common[j]]!) ...[common[i], common[j]],
    };
  }
}
