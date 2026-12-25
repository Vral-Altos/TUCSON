@Tags(['emulator'])
library;

import 'dart:convert';

import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart' hide Placement;
import 'package:service_mesh/testing.dart';
import 'package:test/test.dart';
import 'package:tucson_server/tucson_server.dart' hide Change;

/// Ironforge Sessions, planned by the room in the Claude accounts.
void main() {
  // Monday 14 Dec 2026, 10:00 in Singapore.
  final now = DateTime.utc(2026, 12, 14, 2);
  AccountWeek account(String id, double? used, {int resetsInDays = 7, bool lastResort = false}) =>
      AccountWeek(id, used: used, resetsAt: now.add(Duration(days: resetsInDays)), lastResort: lastResort);
  ClaudeRoom room(List<AccountWeek> accounts, {double? cap = 100, double other = 0}) => ClaudeRoom(accounts: accounts, capUsd: cap, otherPerDay: other);

  /// [n] one-hour Ironforge Sessions of one Task, `s0`…, and one of his.
  PlanData plan(int n, {DateTime? due, List<(String, String)> deps = const [], Map<String, DateTime> at = const {}}) {
    final nodes = [
      const PlanNode(id: 'p', kind: NodeKind.project, title: 'P', priority: 2),
      const PlanNode(id: 'm', kind: NodeKind.milestone, title: 'M'),
      PlanNode(id: 't', kind: NodeKind.task, title: 'T', dueAt: due),
      const PlanNode(id: 'his', kind: NodeKind.session, title: 'his', estMinutes: 60),
      for (var i = 0; i < n; i++)
        PlanNode(id: 's$i', kind: NodeKind.session, title: 's$i', estMinutes: 60, sequence: i + 1, executor: Executors.ironforge,
            startAt: at['s$i'], endAt: at['s$i']?.add(const Duration(hours: 1))),
    ];
    final links = [
      for (final (a, b) in [('p', 'm'), ('m', 't'), ('t', 'his'), for (var i = 0; i < n; i++) ('t', 's$i')]) PlanLink(id: '$a>$b', from: a, to: b, kind: LinkKind.breakdown),
      for (final (a, b) in deps) PlanLink(id: '$a-$b', from: a, to: b, kind: LinkKind.dependency),
    ];
    return PlanData(nodes: {for (final x in nodes) x.id: x}, links: {for (final l in links) l.id: l});
  }

  final ten = SessionEstimates.from([for (var i = 0; i < 5; i++) {'state': 'closed', 'project': 'x', 'costUsd': 10, 'minutes': 60}]);
  IfsPlan run(PlanData d, ClaudeRoom r, {SessionEstimates? estimates}) =>
      IfsPlanner.plan(d, now: now, room: r, estimates: estimates ?? ten, projectOf: (_) => 'x');
  void within(IfsPlan p) {
    for (final w in p.weeks) {
      expect(w.planned, lessThanOrEqualTo(w.room + 0.001));
    }
    final lane = [...p.planned]..sort((a, b) => a.start.compareTo(b.start));
    for (var i = 1; i < lane.length; i++) {
      expect(lane[i].start.isBefore(lane[i - 1].end), isFalse, reason: 'one after another');
    }
  }

  test('empty accounts: all planned this week, spread over its days, none of his time', () {
    final p = run(plan(7), room([account('a', 0)]));
    expect([p.planned.length, p.unplaced], [7, isEmpty]);
    expect({for (final x in p.planned) x.start.add(const Duration(hours: 8)).day}, hasLength(7));
    expect(p.planned.every((x) => !x.start.isBefore(now) && !x.guess), isTrue);
    within(p);
  });

  test('more than a week holds goes over the weeks, and never more than there is', () {
    // 85 a week: 8 Sessions of 10, one fewer in what is left of today's.
    final p = run(plan(40), room([account('a', 0)]));
    expect([for (final w in p.weeks) w.planned], [70, 80, 80, 80]);
    expect(p.unplaced, hasLength(9));
    expect(p.unplaced.values, everyElement(contains('no room')));
    expect(p.planned.map((x) => x.session.id), containsAll([for (var i = 0; i < 31; i++) 's$i'])); // the first in the order
    within(p);
  });

  test('full accounts: nothing before they reset; the last resort is no room; other use comes off', () {
    final full = [account('a', 0.85, resetsInDays: 3), account('b', 1, resetsInDays: 3)];
    final p = run(plan(3), room(full));
    // The week from today still has 4 days after the reset.
    expect(p.planned, hasLength(3));
    within(p);
    final all = run(plan(3), room([account('a', 0.9), account('spare', 0, lastResort: true)]));
    expect(all.weeks.first.room, 0);
    expect(all.planned.every((x) => x.start.isAfter(now.add(const Duration(days: 6)))), isTrue);
    final busy = run(plan(3), room([account('a', 0)], other: 20));
    expect([busy.planned, busy.unplaced.length], [isEmpty, 3]);
  });

  test('use not known: nothing is planned, and why is said', () {
    for (final r in [room([]), room([account('a', null)]), room([account('spare', 0, lastResort: true)]), room([account('a', 0)], cap: null)]) {
      final p = run(plan(2), r);
      expect([p.planned, p.unplaced.length], [isEmpty, 2]);
      expect(p.unplaced.values, everyElement(contains('not known')));
    }
  });

  test('order, dependencies and due dates; run again nothing moves; one that was missed is planned again', () {
    final p = run(plan(3, deps: [('s2', 's0')], due: now.add(const Duration(days: 2))), room([account('a', 0)]));
    final at = {for (final x in p.planned) x.session.id: x.start};
    expect(at['s0']!.isAfter(at['s2']!), isTrue);
    expect([for (final x in p.planned) if (x.end.isAfter(now.add(const Duration(days: 2)))) (x.session.id, x.start)], isEmpty);
    final again = run(plan(3, deps: [('s2', 's0')], due: now.add(const Duration(days: 2)), at: at), room([account('a', 0)]));
    expect({for (final x in again.planned) x.session.id: x.start}, at);
    final missed = run(plan(1, at: {'s0': now.subtract(const Duration(days: 1))}), room([account('a', 0)]));
    expect(missed.planned.single.start.isBefore(now), isFalse);
    // One that waits for his Session without a time waits too.
    expect(run(plan(1, deps: [('his', 's0')]), room([account('a', 0)])).unplaced['s0'], contains('waits for "his"'));
  });

  test('estimates: from finished sessions, on the high side; a guess is said to be one; drills do not count', () {
    expect(SessionEstimates.from([{'state': 'closed', 'project': 'x', 'costUsd': 0.01, 'minutes': 2}]).of(minutes: 50), (usd: 20.0, guess: true));
    final few = SessionEstimates.from([{'state': 'closed', 'project': 'x', 'costUsd': 12, 'minutes': 60}, {'state': 'running', 'project': 'x', 'costUsd': 90, 'minutes': 60}]);
    expect(few.of(minutes: 60, project: 'x'), (usd: 12.0, guess: true));
    expect(ten.of(minutes: 120, project: 'x'), (usd: 20.0, guess: false));
    expect(ten.of(minutes: 60, project: 'other').guess, isTrue);
  });

  test("what an account's week holds, from what was used: on the low side, never raised much at once", () {
    final a = [account('a', 0.5, resetsInDays: 4)];
    final costs = {'2026-12-12': 20.0, '2026-12-13': 20.0, '2026-12-14': 99.0, '2026-12-01': 500.0};
    expect(ClaudeRoom.capacity(a, costs, now), 80); // whole days of this window only
    expect(ClaudeRoom.capacity(a, costs, now, last: 40), 50);
    expect(ClaudeRoom.capacity([account('a', 0.01)], costs, now, last: 40), 40);
    expect(ClaudeRoom.capacity([], costs, now), isNull);
  });

  test('the accounts, as agent_mesh keeps them: only with a token; all marked last resort is none', () {
    final json = jsonEncode({
      'accounts': [{'id': 'a', 'tokenRef': 'x'}, {'id': 'b', 'tokenRef': 'y'}, {'id': 'old'}],
      'usage': {
        'a': {'sevenDay': {'utilization': 0.4, 'resetsAt': '2026-12-16T00:00:00Z'}},
        'b': {'sevenDay': {'utilization': 0.9, 'status': 'rejected', 'resetsAt': '2026-12-16T00:00:00Z'}},
        'old': {'sevenDay': {'utilization': 0}},
      },
    });
    final l = IfsScheduler.accountsFrom(json, ['b']);
    expect([for (final a in l) (a.id, a.used, a.lastResort)], [('a', 0.4, false), ('b', 1.0, true)]);
    expect(IfsScheduler.accountsFrom(json, ['a', 'b']).any((a) => a.lastResort), isFalse);
    expect(IfsScheduler.accountsFrom('{', null), isEmpty);
  });

  group('stored', () {
    late FirestoreEmulator emulator;
    late Firestore db;
    setUpAll(() async => emulator = await FirestoreEmulator.start());
    tearDownAll(() => emulator.stop());

    test('written to the plan as one change, without an event; no room is left as an update, once', () async {
      db = Firestore(emulator.client());
      final data = plan(3);
      for (final n in data.nodes.values) {
        await db.set('${PlanCollections.nodes}/${n.id}', n.toFields());
      }
      for (final l in data.links.values) {
        await db.set('${PlanCollections.links}/${l.id}', l.toFields());
      }
      Future<void> usage(double used) => db.set('agent_mesh/state', {'json': jsonEncode({
        'accounts': [{'id': 'a', 'tokenRef': 'x'}],
        'usage': {'a': {'sevenDay': {'utilization': used, 'resetsAt': now.add(const Duration(days: 4)).toIso8601String()}}},
      })});
      for (final d in ['2026-12-12', '2026-12-13']) {
        await db.set('usage_days/$d', {'costUsd': 5.0});
      }
      await usage(0.1);
      final store = PlanStore(db, clock: () => now);
      final ifs = IfsScheduler(db, store, clock: () => now);
      final dry = await ifs.run(dryRun: true);
      expect(await db.list(PlanCollections.changes), isEmpty);
      expect((dry['planned'] as List).every((x) => (x as Map)['guess'] == true), isTrue);

      // 100 a week holds 85; a guessed hour is 24.
      final r = await ifs.run();
      expect((r['planned'] as List).length + (r['unplaced'] as List).length, 3);
      final placed = [for (final x in r['planned'] as List) (x as Map)['sessionId'] as String];
      expect(placed, isNotEmpty);
      for (final id in placed) {
        final d = (await db.get('${PlanCollections.nodes}/$id'))!.data;
        expect((d['startAt'] is DateTime, d['eventId'], d['source'], d['executor']), (true, null, null, 'ironforge'));
      }
      expect((await db.get('${PlanCollections.nodes}/his'))!.data['startAt'], isNull);
      expect(await db.list(PlanCollections.changes), hasLength(1));
      await ifs.run();
      expect(await db.list(PlanCollections.changes), hasLength(1), reason: 'nothing moved');

      // Everything else uses it all up: no room; said once, pushed to nobody.
      for (var i = 1; i <= 14; i++) {
        await db.set('usage_days/${ClaudeRoom.dayOf(now.subtract(Duration(days: i)))}', {'costUsd': 900.0});
      }
      await ifs.run();
      await ifs.run();
      final said = await db.list('agent_updates');
      expect(said, hasLength(1));
      expect((said.single.data['from'], said.single.data['kind'], said.single.data['doneAt']), ('tucson', 'update', null));
      expect(await db.list('messages'), isEmpty);
    });
  });
}
