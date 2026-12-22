import 'package:plan_core/plan_core.dart';
import 'package:test/test.dart';

/// Singapore wall time, December 2026 (the 22nd is a Tuesday).
DateTime sgt(int day, int h, [int m = 0]) => DateTime.utc(2026, 12, day, h, m).subtract(const Duration(hours: 8));

PlanNode event(String id, String title, DateTime start, DateTime end, {String calendar = 'c', List<String> rollouts = const []}) => PlanNode(
  id: id, kind: NodeKind.event, title: title, startAt: start, endAt: end, source: NodeSources.calendar, calendarId: calendar, eventId: id, rollouts: rollouts,
);

final old = <String, Object?>{
  'blocks': [
    {'name': 'peak', 'tier': 1, 'start': '18:00', 'end': '22:30', 'days': ['off1', 'off2']},
    {'name': 'strong', 'tier': 2, 'start': '11:00', 'end': '13:00', 'days': ['off1', 'off2']},
    {'name': 'good', 'tier': 3, 'start': '07:30', 'end': '11:00', 'days': ['off1', 'off2']},
    {'name': 'conditional', 'tier': 4, 'start': '16:00', 'end': '18:00', 'days': ['off1', 'off2']},
    {'name': 'trough', 'tier': 5, 'start': '13:00', 'end': '16:00', 'days': ['off1', 'off2']},
  ],
  'offDay1Start': '11:00', 'shiftTitlePrefix': 'Shift', 'bufferMinutes': 10, 'areaCalendars': {'admin': 'a'}, 'utcOffsetMinutes': 480,
};

PlanData plan(List<PlanNode> events, {List<LetrContext>? contexts, List<Rollout> rollouts = const []}) {
  final seed = ContextSeeds.from(old);
  return PlanData(
    nodes: {for (final e in events) e.id: e}, rollouts: {for (final r in rollouts) r.id: r},
    contexts: {for (final c in contexts ?? seed.contexts) c.id: c}, contextSettings: seed.settings,
  );
}

/// "11:00–13:00 strong 2" for each segment.
List<String> brief(Iterable<ContextSegment> l) {
  String t(DateTime x) {
    final w = x.toUtc().add(const Duration(hours: 8));
    return ClockTime.text(w.hour * 60 + w.minute);
  }

  return [for (final s in l) '${t(s.start)}–${t(s.end)} ${s.context?.name ?? '-'}${s.modifiers.map((m) => ' +${m.name}').join()} ${s.tier ?? '-'}'];
}

void main() {
  final shift = event('s', 'Shift', sgt(22, 8), sgt(23, 0)); // Tuesday

  test('rota days: a shift day, off-shift day 1 from 11:00, then day 2', () {
    final r = ContextResolver(plan([shift]));
    expect([r.rotaDay(sgt(22, 9)), r.rotaDay(sgt(23, 9)), r.rotaDay(sgt(24, 9))], ['shift', 'off1', 'off2']);
    expect(brief(r.segments(sgt(22, 0), sgt(23, 0))), ['00:00–00:00 on shift -']);
    expect(brief(r.segments(sgt(23, 0), sgt(24, 0))),
        ['11:00–13:00 strong 2', '13:00–16:00 trough 5', '16:00–18:00 conditional +no nap or exercise 5', '18:00–22:30 peak 1']);
    expect(brief(r.segments(sgt(24, 0), sgt(25, 0))).first, '07:30–11:00 good 3');
    expect(brief(r.segments(sgt(23, 16), sgt(23, 18), advisory: false)), ['16:00–18:00 conditional 4']); // what the scheduler goes by
  });

  test('a coffee lifts the hours after it, and moving the coffee moves them', () {
    final coffee = event('k', 'Coffee with Sam', sgt(24, 14), sgt(24, 14, 30));
    final d = plan([shift, coffee]);
    expect(brief(ContextResolver(d).segments(sgt(24, 13), sgt(24, 18), advisory: false)),
        ['13:00–14:50 trough 5', '14:50–16:00 trough +after coffee 4', '16:00–17:30 conditional +after coffee 3', '17:30–18:00 conditional 4']);
    final moved = ContextResolver(d, nodes: {'k': coffee.copyWith(startAt: sgt(24, 17), endAt: sgt(24, 17, 30))});
    expect(brief(moved.segments(sgt(24, 13), sgt(24, 23), advisory: false)),
        ['13:00–16:00 trough 5', '16:00–17:50 conditional 4', '17:50–18:00 conditional +after coffee 3', '18:00–20:30 peak +after coffee 1', '20:30–22:30 peak 1']);
    expect(ContextResolver(d).at(sgt(24, 15))!.why, ['trough: 13:00–16:00 (off2)', 'after coffee: Coffee with Sam at 14:00']);
  });

  test('conditions: a nap makes 1600–1800 usable from its end; an early night lowers the evening', () {
    final nap = event('n', 'Nap', sgt(24, 16), sgt(24, 16, 40));
    expect(brief(ContextResolver(plan([nap])).segments(sgt(24, 16), sgt(24, 19))),
        ['16:00–16:40 conditional +no nap or exercise 5', '16:40–18:00 conditional +after a nap 3', '18:00–18:40 peak +after a nap 1', '18:40–19:00 peak 1']);
    final sleep = event('z', 'Sleep', sgt(24, 22), sgt(25, 6));
    expect(brief(ContextResolver(plan([sleep])).segments(sgt(24, 18), sgt(24, 23))), ['18:00–22:30 peak +early night 3']);
    final late = event('z', 'Sleep', sgt(24, 23), sgt(25, 6));
    expect(brief(ContextResolver(plan([late])).segments(sgt(24, 18), sgt(24, 23))), ['18:00–22:30 peak 1']);
  });

  test('past midnight, weekdays, set by hand, left out, and priority', () {
    LetrContext c(String id, List<ContextRule> rules, {int priority = 0, int? tier, String? location, List<({DateTime from, DateTime to})> except = const []}) =>
        LetrContext(id: id, name: id, color: '#112233', rules: rules, priority: priority, tier: tier, location: location, except: except);
    final d = plan([], contexts: [
      c('night', const [ContextRule(start: 22 * 60, end: 2 * 60, days: ['tue'])], tier: 4),
      c('train', [ContextRule(type: ContextRuleType.range, from: sgt(23, 1), to: sgt(23, 3))], location: 'train', except: [(from: sgt(23, 2, 30), to: sgt(23, 2, 45))]),
    ]);
    // By hand beats the usual hours; it says where, the night still says how much energy.
    expect(brief(ContextResolver(d).segments(sgt(22, 0), sgt(24, 0))),
        ['22:00–01:00 night 4', '01:00–02:00 train 4', '02:00–02:30 train -', '02:45–03:00 train -']);
    expect(ContextResolver(d).at(sgt(23, 1, 30))!.also.single.id, 'night');
    final higher = d.after(PlanEdits(d, (_) => 'x').saveContext(d.contexts['night']!.copyWith(priority: 5)).$1);
    expect(brief(ContextResolver(higher).segments(sgt(23, 0), sgt(23, 3))).take(2), ['00:00–01:00 night 4', '01:00–02:00 night 4']);
  });

  test('chained: one context after another, which follows an event; a ring ends', () {
    LetrContext after(String id, String name, ContextRule r) => LetrContext(id: id, name: name, color: '#112233', tier: 3, rules: [r]);
    final d = plan([event('g', 'Gym', sgt(24, 9), sgt(24, 10))], contexts: [
      after('b', 'fresh', const ContextRule(type: ContextRuleType.event, after: 'a', toMinutes: 90)),
      after('a', 'shower', const ContextRule(type: ContextRuleType.event, match: 'gym', toMinutes: 30)),
    ]);
    expect(brief(ContextResolver(d).segments(sgt(24, 0), sgt(25, 0))), ['10:00–10:30 shower 3', '10:30–12:00 fresh 3']);
    // Asked about only the later part, the same.
    expect(brief(ContextResolver(d).segments(sgt(24, 11), sgt(24, 13))), ['11:00–12:00 fresh 3']);
    final ring = plan([], contexts: [
      after('a', 'a', const ContextRule(type: ContextRuleType.event, after: 'b')), after('b', 'b', const ContextRule(type: ContextRuleType.event, after: 'a')),
    ]);
    expect(ContextResolver(ring).segments(sgt(24, 0), sgt(25, 0)), isEmpty);
  });

  test('modifiers stack within limits; a Rollout has its own contexts', () {
    LetrContext mod(String id, int delta) => LetrContext(id: id, name: id, color: '#112233', tierDelta: delta, rules: const [ContextRule(start: 0, end: 1440)]);
    final base = LetrContext(id: 'base', name: 'base', color: '#112233', tier: 5, rules: const [ContextRule(start: 0, end: 1440)]);
    expect(ContextResolver(plan([], contexts: [base, mod('a', -2), mod('b', -2)])).at(sgt(24, 9))!.tier, 3);

    final d = plan([event('k', 'Coffee', sgt(24, 14), sgt(24, 14, 30), rollouts: ['x'])], rollouts: const [Rollout(id: 'x', name: 'X')]);
    expect(ContextResolver(d).at(sgt(24, 15))!.tier, 5);
    expect(ContextResolver(d, rolloutId: 'x').at(sgt(24, 15))!.tier, 4);
  });

  test('stored and read back the same; mistakes are named; a deleted context is followed no more', () {
    final seed = ContextSeeds.from(old, now: sgt(22, 9));
    for (final c in seed.contexts) {
      expect(LetrContext.fromFields(c.id, c.toFields()), c);
      expect(c.problem, isNull);
    }
    expect(seed.settings.calendarFor('admin'), 'a');
    expect(ContextSettings.fromFields(seed.settings.toFields()).offDay1Start, 11 * 60);
    expect(seed.contexts.firstWhere((c) => c.id == 'after-coffee').rules.single.text, 'from 20 min to 3 h after coffee, espresso, latte');
    expect(const ContextRule(type: ContextRuleType.event).problem, contains('match'));
    expect(const ContextRule(start: 5, end: 9, days: ['someday']).problem, contains('days'));
    expect(eventMatches('coffee, light run', 'Light morning running'), isTrue);
    expect(eventMatches('nap', 'Snapshot review'), isFalse);
    final d = plan([], contexts: [
      const LetrContext(id: 'a', name: 'a', color: '#112233'),
      const LetrContext(id: 'b', name: 'b', color: '#112233', rules: [ContextRule(type: ContextRuleType.event, after: 'a')]),
    ]);
    final gone = d.after(PlanEdits(d, (_) => 'x').deleteContext('a'));
    expect(gone.contexts.keys, ['b']);
    expect(gone.contexts['b']!.rules, isEmpty);
  });

  test('a season of a full calendar resolves quickly', () {
    final events = [for (var i = 0; i < 900; i++) event('e$i', i % 9 == 0 ? 'Coffee' : 'Thing $i', sgt(1, 8 + i * 3), sgt(1, 9 + i * 3))];
    final d = plan(events);
    final w = Stopwatch()..start();
    expect(ContextResolver(d).segments(sgt(1, 0), sgt(95, 0)), isNotEmpty);
    expect(w.elapsedMilliseconds, lessThan(1500));
    print('resolved in ${w.elapsedMilliseconds} ms');
  });
}
