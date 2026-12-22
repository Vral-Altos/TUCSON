import 'package:plan_core/plan_core.dart' hide Change;
import 'package:service_mesh/service_mesh.dart' hide Placement;

import 'calendar_api.dart';
import 'plan.dart';
import 'schedule.dart';

/// One Session placed in a context.
class SessionSlot {
  const SessionSlot(this.session, this.start, this.end, this.block, this.calendarId, this.area);
  final PlanNode session;
  final DateTime start, end;
  final LetrContext block;
  final String calendarId, area;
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
/// Standing Order priority: project order, then sequence, dependencies
/// first (TUCSON vNext part 6). Pure: [plan] reads the plan and returns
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
      if (n.startAt == null || n.status == NodeStatus.dropped || rollouts.stateOf(n) != RolloutState.on) continue;
      // Scheduled work and Events take up time, in Google Calendar or not.
      if (!n.isFromCalendar && (n.endAt == null || !n.kind.canHoldEvent)) continue;
      if (contexts.isShift(n)) continue; // the day's kind, not one block of it
      if (_allDay(n, offset)) continue; // holidays, reminders: not busy
      busy.add((n.startAt!.toUtc().subtract(buffer), (n.endAt ?? n.startAt!.add(const Duration(minutes: 30))).toUtc().add(buffer)));
    }

    final segments = contexts.segments(start, to, advisory: false);

    // Sessions in Standing Order order, each with its list (for sequence).
    final uso = Uso.of(data, now: now, horizon: to.difference(now).isNegative ? Duration.zero : to.difference(now));
    // Priority = who picks first; only dependencies force an order in time.
    final order = <(PlanNode, String area)>[];
    for (final p in uso.projects) {
      for (final i in p.tasks) {
        if (i.node.kind == NodeKind.session) order.add((i.node, Areas.project));
      }
    }
    for (final MapEntry(:key, :value) in uso.areas.entries) {
      for (final i in value) {
        if (i.node.kind == NodeKind.session) order.add((i.node, key));
      }
    }

    final deps = <String, List<String>>{}, parents = <String, List<String>>{};
    for (final l in data.liveLinks) {
      if (l.kind == LinkKind.dependency) (deps[l.to] ??= []).add(l.from);
      if (l.kind == LinkKind.breakdown) (parents[l.to] ??= []).add(l.from);
    }
    final ends = <String, DateTime>{}; // node → when it is done by (timed or placed)
    for (final n in data.nodes.values) {
      if (n.endAt != null || n.startAt != null) ends[n.id] = (n.endAt ?? n.startAt!).toUtc();
    }

    final placed = <SessionSlot>[];
    final unplaced = <String, String>{};
    final kept = <String>[];
    final days = <String, String>{};
    for (var d = wall(start); !instant(d, 0).isAfter(to); d = d.add(const Duration(days: 1))) {
      days[_date(d)] = contexts.rotaDay(d.subtract(offset));
    }

    bool free(DateTime s, DateTime e) => !busy.any((b) => s.isBefore(b.$2) && b.$1.isBefore(e));

    for (final (s, area) in order) {
      // Its time is busy already, and what depends on it comes after it.
      if (s.isTimed || s.scheduledEventId != null) {
        kept.add(s.id);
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
        final e = ends[d];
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
      for (final (open, close, block) in windows) {
        var t = open.isBefore(earliest) ? earliest : open;
        // Step through the window in 5-minute steps from each obstacle.
        while (!t.add(need).isAfter(close) && !t.add(length).isAfter(to)) {
          if (free(t, t.add(need))) {
            slot = SessionSlot(s, t, t.add(length), block, cfg.calendarFor(area), area);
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
/// every placement, committed when approved (or under the operator's
/// standing approval), then each Session given its time and event.
class SessionScheduler {
  SessionScheduler(this.db, this.plan, this.schedule, this.calendar, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final Firestore db;
  final PlanStore plan;
  final Schedule schedule;
  final CalendarApi calendar;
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

  /// Plans Sessions between [from] and [to]; with [approval] (the operator's
  /// words, Full Permissions or his standing approval) commits them: each
  /// Session then has its time and its Google event.
  Future<Map<String, Object?>> run({required DateTime from, required DateTime to, String? approval, String trigger = ''}) async {
    final data = await plan.load();
    if (data.contexts.isEmpty) throw ScheduleError('No contexts defined: add them with context_save (doctrine §4–5).');
    final cfg = data.contextSettings;
    final now = _clock().toUtc();
    final p = SessionPlanner.plan(data, now: now, from: from, to: to);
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
          },
      ],
      'unplaced': [for (final MapEntry(:key, :value) in p.unplaced.entries) {'sessionId': key, 'title': data.nodes[key]?.title, 'why': value}],
      'kept': p.kept.length,
      'days': p.days,
    };
    if (p.placed.isEmpty) return {...out, 'proposal': null};
    final proposal = await schedule.propose(
      summary: 'Schedule ${p.placed.length} Session${p.placed.length == 1 ? '' : 's'}',
      reason: 'Standing Order priority (project order, sequence, dependencies) into matching contexts (doctrine §4–5).',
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
    out['proposal'] = proposal;
    if (approval == null) return out;
    final committed = await schedule.commit(proposal['proposalId'] as String, approval: approval);
    out['committed'] = committed;
    final applied = (committed['applied'] as List).cast<Map>();
    final fresh = await plan.load();
    final updates = <PlanNode>[
      for (final (i, s) in p.placed.indexed)
        if (fresh.nodes[s.session.id] case final n?)
          n.copyWith(
            startAt: s.start, endAt: s.end, source: NodeSources.calendar, calendarId: applied[i]['calendarId'] as String?,
            eventId: applied[i]['eventId'] as String?, updatedAt: now,
          ),
    ];
    out['planChangeId'] = await plan.apply(
      PlanEdits(fresh, plan.newId, clock: () => now).updateNodes(updates, label: 'Schedule Sessions'),
      summary: 'Scheduled ${updates.length} Session${updates.length == 1 ? '' : 's'} (calendar version ${committed['versionId']})',
      reason: 'schedule_sessions',
    );
    return out;
  }
}
