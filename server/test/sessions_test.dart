import 'package:plan_core/plan_core.dart';
import 'package:test/test.dart';
import 'package:tucson_server/tucson_server.dart';

/// Singapore wall time → the instant.
DateTime sgt(int month, int day, int hour, [int minute = 0]) => DateTime.utc(2026, month, day, hour, minute).subtract(const Duration(hours: 8));

void main() {
  final cfg = ContextSeeds.from({
    'blocks': [
      {'name': 'peak', 'tier': 1, 'start': '18:00', 'end': '22:30'},
      {'name': 'strong', 'tier': 2, 'start': '11:00', 'end': '13:00'},
      {'name': 'good', 'tier': 3, 'start': '07:30', 'end': '11:00'},
    ],
    'offDay1Start': '11:00',
    'bufferMinutes': 10,
    'shiftCalendarId': 'admin',
    'areaCalendars': {'project': 'projects', 'admin': 'admin'},
  });

  PlanNode session(String id, {String? block, int? tier, int est = 60, DateTime? created}) => PlanNode(
    id: id,
    kind: NodeKind.session,
    title: id,
    estMinutes: est,
    context: WorkContext(block: block, energyTier: tier),
    createdAt: created ?? DateTime.utc(2026, 1, 1),
  );
  PlanNode event(String id, DateTime start, DateTime end, {String calendar = 'personal', String? title}) => PlanNode(
    id: 'gcal_$id', kind: NodeKind.event, title: title ?? id, source: NodeSources.calendar, calendarId: calendar, eventId: id,
    startAt: start, endAt: end,
  );
  var n = 0;
  PlanLink link(String from, String to, [LinkKind kind = LinkKind.breakdown]) => PlanLink(id: 'l${n++}', from: from, to: to, kind: kind);

  /// Monday 7 Dec is a shift (all day, in the Admin calendar): the 8th is
  /// off-shift day 1, the 9th day 2. Project P (!!!) has A then D (D after
  /// A), and C, B; project Q (!) has F; E waits for an open task; Z names
  /// no known block.
  PlanData plan() {
    final nodes = [
      const PlanNode(id: 'P', kind: NodeKind.project, title: 'P', priority: 3),
      const PlanNode(id: 'Q', kind: NodeKind.project, title: 'Q', priority: 1),
      const PlanNode(id: 'T', kind: NodeKind.task, title: 'Write spec'),
      const PlanNode(id: 'Pt', kind: NodeKind.task, title: 'Pt'),
      const PlanNode(id: 'Qt', kind: NodeKind.task, title: 'Qt'),
      session('A', block: 'peak', est: 120, created: DateTime.utc(2026, 1, 1)),
      session('D', block: 'peak', created: DateTime.utc(2026, 1, 2)),
      session('B', tier: 2, created: DateTime.utc(2026, 1, 3)),
      session('C', block: 'good', created: DateTime.utc(2026, 1, 4)),
      session('E', block: 'peak', created: DateTime.utc(2026, 1, 5)),
      session('Z', block: 'zen', created: DateTime.utc(2026, 1, 6)),
      session('F', block: 'peak'),
      event('shift', sgt(12, 7, 0), sgt(12, 8, 0), calendar: 'admin', title: 'Shift Highrise'),
      event('dinner', sgt(12, 8, 18, 30), sgt(12, 8, 19)),
      event('holiday', sgt(12, 9, 0), sgt(12, 10, 0)), // all day: not busy
    ];
    final links = [
      for (final t in ['T', 'Pt']) link('P', t),
      for (final s in ['A', 'D', 'B', 'C', 'E', 'Z']) link('Pt', s),
      link('Q', 'Qt'),
      link('Qt', 'F'),
      link('A', 'D', LinkKind.dependency),
      link('T', 'E', LinkKind.dependency),
    ];
    return PlanData(
      nodes: {for (final x in nodes) x.id: x}, links: {for (final l in links) l.id: l},
      contexts: {for (final c in cfg.contexts) c.id: c}, contextSettings: cfg.settings,
    );
  }

  final now = sgt(12, 7, 0);
  SessionPlan run(PlanData data) => SessionPlanner.plan(data, now: now, from: now, to: now.add(const Duration(days: 7)));
  Map<String, SessionSlot> byId(SessionPlan p) => {for (final s in p.placed) s.session.id: s};

  test('rota days come from the shift event: shift, then off-shift day 1 and 2', () {
    final p = run(plan());
    expect((p.days['2026-12-07'], p.days['2026-12-08'], p.days['2026-12-09']), ('shift', 'off1', 'off2'));
  });

  test('block matching: by name or energy tier, never on a shift day, day 1 starting at 11:00', () {
    final s = byId(run(plan()));
    expect(s['B']!.start, sgt(12, 8, 11)); // tier 2 → strong, day 1
    expect(s['C']!.start, sgt(12, 9, 7, 30)); // good is empty on day 1 (before 11:00)
    expect(s.values.every((x) => x.start.isAfter(sgt(12, 8, 0))), isTrue); // nothing on the shift day
    for (final x in s.values.where((x) => x.block.name == 'peak')) {
      final wall = x.start.add(const Duration(hours: 8)), end = x.end.add(const Duration(hours: 8));
      expect(wall.hour >= 18 && (end.hour < 22 || (end.hour == 22 && end.minute <= 30)), isTrue, reason: x.session.id);
    }
    expect(s['A']!.calendarId, 'projects');
  });

  test('no overlap: around events with the buffer, and with each other', () {
    final p = run(plan());
    final s = byId(p);
    expect(s['A']!.start, sgt(12, 8, 19, 10)); // dinner 18:30–19:00 + 10 min
    final all = p.placed..sort((x, y) => x.start.compareTo(y.start));
    for (var i = 1; i < all.length; i++) {
      expect(!all[i].start.isBefore(all[i - 1].end.add(const Duration(minutes: 10))), isTrue);
    }
  });

  test('Standing Order priority and dependencies: A before D; P (!!!) before Q (!); waits and unknown blocks are reported', () {
    final p = run(plan());
    final s = byId(p);
    expect(s['D']!.start, sgt(12, 8, 21, 20)); // after A (21:10) + buffer
    expect(s['F']!.start, sgt(12, 9, 18)); // Q's Session gets what P left
    expect(p.unplaced['E'], contains('Write spec'));
    expect(p.unplaced['Z'], contains('zen'));
  });

  test('agent work gets no slot, and leaves its time to the others', () {
    final data = plan();
    final p = run(PlanData(
      nodes: {...data.nodes, 'A': data.nodes['A']!.copyWith(executor: Executors.ironforge)},
      links: data.links, contexts: data.contexts, contextSettings: data.contextSettings,
    ));
    expect(byId(p).keys, isNot(contains('A')));
    expect(p.unplaced.keys, isNot(contains('A')));
  });

  test('idempotent: once committed, running again keeps every Session and proposes nothing', () {
    final data = plan();
    final first = run(data);
    final nodes = {...data.nodes};
    for (final (i, s) in first.placed.indexed) {
      nodes[s.session.id] = nodes[s.session.id]!.copyWith(
          startAt: s.start, endAt: s.end, source: NodeSources.calendar, calendarId: s.calendarId, eventId: 'ev$i');
    }
    final again = run(PlanData(nodes: nodes, links: data.links, contexts: data.contexts, contextSettings: data.contextSettings));
    expect(again.placed, isEmpty);
    expect(again.kept.toSet(), first.placed.map((s) => s.session.id).toSet());
    expect(again.unplaced.keys.toSet(), first.unplaced.keys.toSet());
    // Taken off the schedule: placed again, around the others.
    final off = first.placed.first.session.id;
    nodes[off] = nodes[off]!.copyWith(startAt: null, endAt: null, source: null, eventId: null);
    final redo = run(PlanData(nodes: nodes, links: data.links, contexts: data.contexts, contextSettings: data.contextSettings));
    expect(redo.placed.map((s) => s.session.id), [first.placed.first.session.id]);
  });

  test('coffee makes the hours after it better: a tier 1 Session may go into a tier 2 block', () {
    final data = plan();
    PlanData only(List<PlanNode> more) => PlanData(
      nodes: {for (final n in [data.nodes['shift'] ?? data.nodes['gcal_shift']!, session('X', tier: 1, est: 60), ...more]) n.id: n},
      contexts: data.contexts, contextSettings: data.contextSettings,
    );
    expect(byId(run(only([])))['X']!.start, sgt(12, 8, 18)); // the evening peak
    // Coffee at 11:00: the strong block (tier 2) is tier 1 from 11:50.
    expect(byId(run(only([event('coffee', sgt(12, 8, 11), sgt(12, 8, 11, 30), title: 'Coffee')])))['X']!.start, sgt(12, 8, 11, 50));
  });

  test('one that has an outcome is over: it gets no time; one of recurring work and one under no Task do', () {
    final data = plan();
    final over = run(PlanData(
      nodes: {...data.nodes, 'A': data.nodes['A']!.copyWith(outcome: const SessionOutcome(result: OutcomeResult.partly))},
      links: data.links, contexts: data.contexts, contextSettings: data.contextSettings,
    ));
    expect(byId(over).keys, isNot(contains('A')));
    final loose = run(PlanData(
      nodes: {
        for (final n in [data.nodes['gcal_shift']!, session('L', block: 'peak'), session('R', block: 'peak'),
          const PlanNode(id: 'daily', kind: NodeKind.task, title: 'Daily', area: Areas.personal, recurrence: 'FREQ=DAILY')]) n.id: n,
      },
      links: {'r': const PlanLink(id: 'r', from: 'daily', to: 'R', kind: LinkKind.breakdown)},
      contexts: data.contexts, contextSettings: data.contextSettings,
    ));
    expect(byId(loose).keys, unorderedEquals(['L', 'R']));
  });

  test('due dates: before the date while there is room; said when there was none', () {
    final data = plan();
    PlanData due(DateTime at) => PlanData(
      nodes: {...data.nodes, 'F': data.nodes['F']!.copyWith(dueAt: at)},
      links: data.links, contexts: data.contexts, contextSettings: data.contextSettings,
    );
    // F comes last in the order (Q, !), but is due after the first evening.
    final first = byId(run(due(sgt(12, 9, 0))))['F']!;
    expect((first.start.isBefore(sgt(12, 9, 0)), first.late), (true, false));
    final missed = byId(run(due(sgt(12, 8, 12))))['F']!;
    expect(missed.late, isTrue);
  });
}
