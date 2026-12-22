import 'package:plan_core/plan_core.dart' hide Change;
import 'package:service_mesh/service_mesh.dart' hide Placement;

import 'calendar_api.dart';
import 'plan.dart';
import 'schedule.dart';

/// The operator's context blocks (doctrine §4–5, kept as data in
/// `tucson_preferences/context_blocks`): when each kind of work can happen,
/// on which rota days, and where Sessions go.
class ContextBlocks {
  const ContextBlocks({
    required this.blocks,
    this.utcOffsetMinutes = 480,
    this.shiftTitlePrefix = 'Shift',
    this.shiftCalendarId,
    this.offDay1StartMinutes = 0,
    this.bufferMinutes = 0,
    this.areaCalendars = const {},
    this.defaultCalendar = 'primary',
  });

  static const docId = 'context_blocks';
  static const dayTypes = {'shift', 'off1', 'off2'};

  final List<ContextBlock> blocks;

  /// The operator's time zone as a fixed offset (Singapore: +08:00, no DST).
  final int utcOffsetMinutes;

  /// A day with an event whose title starts with this (in [shiftCalendarId],
  /// when given) is a shift day; the next is off-shift day 1, then day 2.
  final String shiftTitlePrefix;
  final String? shiftCalendarId;

  /// Off-shift day 1 starts late (he is home ~10:30–11:00).
  final int offDay1StartMinutes;

  /// Kept free around every event.
  final int bufferMinutes;

  /// Area (`project`, `admin`, …) → the calendar its Sessions go in.
  final Map<String, String> areaCalendars;
  final String defaultCalendar;

  Duration get offset => Duration(minutes: utcOffsetMinutes);

  static int _hm(Object? v, String what) {
    final m = RegExp(r'^(\d{1,2}):(\d{2})$').firstMatch('${v ?? ''}');
    final h = int.tryParse(m?[1] ?? ''), min = int.tryParse(m?[2] ?? '');
    if (h == null || min == null || h > 24 || min > 59 || h * 60 + min > 1440) throw FormatException('$what: a time like 18:00');
    return h * 60 + min;
  }

  static String hm(int minutes) => '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

  /// Parses and checks the stored (or proposed) definitions.
  static ContextBlocks fromFields(Map<String, Object?> f) {
    final raw = f['blocks'];
    if (raw is! List || raw.isEmpty) throw const FormatException('blocks: at least one block');
    final blocks = <ContextBlock>[];
    for (final (i, b) in raw.indexed) {
      if (b is! Map) throw FormatException('blocks[$i]: an object');
      final name = '${b['name'] ?? ''}'.trim();
      if (name.isEmpty) throw FormatException('blocks[$i]: a name');
      final start = _hm(b['start'], 'blocks[$i].start'), end = _hm(b['end'], 'blocks[$i].end');
      if (end <= start) throw FormatException('blocks[$i] ($name): end after start');
      final days = [for (final d in (b['days'] is List ? b['days'] as List : const ['off1', 'off2'])) '$d'];
      if (days.isEmpty || days.any((d) => !dayTypes.contains(d))) throw FormatException('blocks[$i] ($name).days: shift | off1 | off2');
      final tier = b['tier'];
      if (tier != null && (tier is! num || tier < 1 || tier > 5)) throw FormatException('blocks[$i] ($name).tier: 1-5');
      blocks.add(ContextBlock(name: name, tier: (tier as num?)?.toInt(), start: start, end: end, days: days.toSet(), note: b['note'] as String?));
    }
    final areas = f['areaCalendars'];
    return ContextBlocks(
      blocks: blocks,
      utcOffsetMinutes: (f['utcOffsetMinutes'] as num?)?.toInt() ?? 480,
      shiftTitlePrefix: (f['shiftTitlePrefix'] as String?) ?? 'Shift',
      shiftCalendarId: f['shiftCalendarId'] as String?,
      offDay1StartMinutes: f['offDay1Start'] == null ? 0 : _hm(f['offDay1Start'], 'offDay1Start'),
      bufferMinutes: (f['bufferMinutes'] as num?)?.toInt() ?? 0,
      areaCalendars: areas is Map ? {for (final e in areas.entries) '${e.key}': '${e.value}'} : const {},
      defaultCalendar: (f['defaultCalendar'] as String?) ?? 'primary',
    );
  }

  Map<String, Object?> toFields() => {
    'blocks': [for (final b in blocks) b.toFields()],
    'utcOffsetMinutes': utcOffsetMinutes,
    'shiftTitlePrefix': shiftTitlePrefix,
    'shiftCalendarId': ?shiftCalendarId,
    'offDay1Start': hm(offDay1StartMinutes),
    'bufferMinutes': bufferMinutes,
    'areaCalendars': areaCalendars,
    'defaultCalendar': defaultCalendar,
  };

  /// The calendar a Session in [area] goes in.
  String calendarFor(String area) => areaCalendars[area] ?? defaultCalendar;
}

class ContextBlock {
  const ContextBlock({required this.name, required this.start, required this.end, required this.days, this.tier, this.note});
  final String name;

  /// Energy tier 1 (peak) … 5 (trough).
  final int? tier;

  /// Minutes after local midnight.
  final int start, end;
  final Set<String> days;
  final String? note;

  Map<String, Object?> toFields() => {
    'name': name,
    'tier': ?tier,
    'start': ContextBlocks.hm(start),
    'end': ContextBlocks.hm(end),
    'days': days.toList()..sort(),
    'note': ?note,
  };
}

/// One Session placed in a block.
class SessionSlot {
  const SessionSlot(this.session, this.start, this.end, this.block, this.calendarId, this.area);
  final PlanNode session;
  final DateTime start, end;
  final ContextBlock block;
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

/// Fits unscheduled Sessions into free time in their context blocks, in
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

  static bool _isShift(PlanNode n, ContextBlocks cfg) =>
      n.isCalendarEvent && n.title.trim().toLowerCase().startsWith(cfg.shiftTitlePrefix.toLowerCase()) &&
      (cfg.shiftCalendarId == null || n.calendarId == cfg.shiftCalendarId);

  /// Every local day a shift covers.
  static Iterable<String> _shiftDays(PlanNode n, Duration offset) sync* {
    final end = (n.endAt ?? n.startAt!.add(const Duration(hours: 24))).toUtc().add(offset);
    for (var d = n.startAt!.toUtc().add(offset); d.isBefore(end); d = d.add(const Duration(days: 1))) {
      yield _date(d);
    }
  }

  static String _dayType(Set<String> shiftDays, DateTime wallDay) {
    if (shiftDays.contains(_date(wallDay))) return 'shift';
    return shiftDays.contains(_date(wallDay.subtract(const Duration(days: 1)))) ? 'off1' : 'off2';
  }

  /// The energy tier of the context block [at] is in (null: none).
  static int? tierAt(PlanData data, ContextBlocks cfg, DateTime at) {
    final rollouts = Rollouts(data);
    final shifts = {
      for (final n in data.nodes.values)
        if (n.startAt != null && n.status != NodeStatus.dropped && _isShift(n, cfg) && rollouts.stateOf(n) == RolloutState.on) ..._shiftDays(n, cfg.offset),
    };
    final wall = at.toUtc().add(cfg.offset), minutes = wall.hour * 60 + wall.minute, day = _dayType(shifts, wall);
    return cfg.blocks.where((b) => b.days.contains(day) && b.start <= minutes && minutes < b.end).firstOrNull?.tier;
  }

  /// A Session with a time is on the calendar already, however it got there.
  static SessionPlan plan(
    PlanData data,
    ContextBlocks cfg, {
    required DateTime now,
    required DateTime from,
    required DateTime to,
  }) {
    final offset = cfg.offset;
    now = now.toUtc();
    final start = (from.isBefore(now) ? now : from).toUtc();
    to = to.toUtc();
    DateTime wall(DateTime t) => t.toUtc().add(offset);
    DateTime instant(DateTime day, int minutes) => DateTime.utc(day.year, day.month, day.day).add(Duration(minutes: minutes)).subtract(offset);

    // Rota days from the calendar's shift events.
    final shiftDays = <String>{};
    final busy = <(DateTime, DateTime)>[];
    final buffer = Duration(minutes: cfg.bufferMinutes);
    final rollouts = Rollouts(data);
    for (final n in data.nodes.values) {
      // What is only possible takes no time from the plan.
      if (n.startAt == null || n.status == NodeStatus.dropped || rollouts.stateOf(n) != RolloutState.on) continue;
      // Scheduled work and Events take up time, in Google Calendar or not.
      if (!n.isFromCalendar && (n.endAt == null || !n.kind.canHoldEvent)) continue;
      if (_isShift(n, cfg)) {
        shiftDays.addAll(_shiftDays(n, offset));
        continue;
      }
      if (_allDay(n, offset)) continue; // holidays, reminders: not busy
      busy.add((n.startAt!.toUtc().subtract(buffer), (n.endAt ?? n.startAt!.add(const Duration(minutes: 30))).toUtc().add(buffer)));
    }

    String dayType(DateTime wallDay) => _dayType(shiftDays, wallDay);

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
      days[_date(d)] = dayType(d);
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
      final blocks = [
        for (final b in cfg.blocks)
          if (ctx?.block != null ? b.name == ctx!.block : (ctx?.energyTier != null && b.tier == ctx!.energyTier)) b,
      ];
      if (blocks.isEmpty) {
        unplaced[s.id] = ctx?.block != null
            ? 'no context block named "${ctx!.block}" (known: ${cfg.blocks.map((b) => b.name).join(', ')})'
            : 'no context block or energy tier';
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
      for (var d = wall(earliest); slot == null && !instant(d, 0).isAfter(to); d = d.add(const Duration(days: 1))) {
        final type = dayType(d);
        final windows = [
          for (final b in blocks)
            if (b.days.contains(type)) (b, type == 'off1' && b.start < cfg.offDay1StartMinutes ? cfg.offDay1StartMinutes : b.start),
        ]..sort((x, y) => x.$2.compareTo(y.$2));
        for (final (b, from) in windows) {
          if (from >= b.end) continue;
          var t = instant(d, from);
          final close = instant(d, b.end);
          if (t.isBefore(earliest)) t = earliest;
          // Step through the window in 5-minute steps from each obstacle.
          while (!t.add(need).isAfter(close) && !t.add(length).isAfter(to)) {
            if (free(t, t.add(need))) {
              slot = SessionSlot(s, t, t.add(length), b, cfg.calendarFor(area), area);
              break;
            }
            final blocking = busy.where((x) => t.isBefore(x.$2) && x.$1.isBefore(t.add(need))).map((x) => x.$2).reduce((a, b) => a.isAfter(b) ? a : b);
            final m = blocking.minute % 5;
            t = m == 0 ? blocking : blocking.add(Duration(minutes: 5 - m));
          }
          if (slot != null) break;
        }
      }
      if (slot == null) {
        unplaced[s.id] = 'no free ${need.inMinutes} min in ${blocks.map((b) => '${b.name} (${ContextBlocks.hm(b.start)}–${ContextBlocks.hm(b.end)})').join(' / ')} before ${_date(wall(to))}';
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

  static const _path = '${TucsonCollections.preferences}/${ContextBlocks.docId}';

  /// The daily run's last date and outcome.
  static const statusPath = 'tucson_plan_sync/sessions';

  Future<ContextBlocks?> blocks() async {
    final d = await db.get(_path);
    return d == null ? null : ContextBlocks.fromFields(d.data);
  }

  Future<Map<String, Object?>> setBlocks(Map<String, Object?> fields, {String reason = ''}) async {
    final cfg = ContextBlocks.fromFields(fields); // validates
    await db.set(_path, {...cfg.toFields(), 'kind': 'contextBlocks', 'reason': reason, 'updatedAt': _clock().toUtc()});
    return cfg.toFields();
  }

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
    final cfg = await blocks();
    if (cfg == null) {
      throw ScheduleError('No context blocks defined: set them with tucson_set_context_blocks (doctrine §4–5).');
    }
    final data = await plan.load();
    final now = _clock().toUtc();
    final p = SessionPlanner.plan(data, cfg, now: now, from: from, to: to);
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
      reason: 'Standing Order priority (project order, sequence, dependencies) into matching context blocks (doctrine §4–5).',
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
            why: '${s.block.name} block${s.block.tier == null ? '' : ' (tier ${s.block.tier})'}, ${s.area}',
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
