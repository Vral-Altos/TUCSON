@Tags(['emulator'])
library;

import 'dart:convert';

import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart' hide Placement;
import 'package:service_mesh/testing.dart';
import 'package:test/test.dart';
import 'package:tucson_server/src/pages.dart';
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
    for (final r in [room([]), room([account('a', null)]), room([account('spare', 0, lastResort: true)])]) {
      final p = run(plan(2), r);
      expect([p.planned, p.unplaced.length], [isEmpty, 2]);
      expect(p.unplaced.values, everyElement(contains('not known')));
    }
  });

  test('what a week holds not known: a cautious first figure, said to be a guess; a known one is used as it is', () {
    final guessed = room([account('a', 0)], cap: null), known = room([account('a', 0)], cap: 20);
    expect([guessed.isGuess, guessed.weekUsd, guessed.capUsd, guessed.unknown], [true, 250, null, null]);
    expect([known.isGuess, known.weekUsd], [false, 20]);
    expect(run(plan(2), guessed).planned, hasLength(2));
    expect(run(plan(2), room([account('a', null)], cap: null)).planned, isEmpty);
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

  group("what an account's week holds", () {
    Spent spent(String? account, DateTime at, double usd) => (account: account, at: at, usd: usd);
    List<WeekEstimate> estimates(List<AccountWeek> accounts, List<Spent> costs, [DateTime? at]) => [for (final a in accounts) WeekEstimate.of(a, costs, at ?? now)];
    double? capacity(List<AccountWeek> accounts, List<Spent> costs, {double? last, DateTime? at}) => ClaudeRoom.capacity(estimates(accounts, costs, at), last: last);

    test('its own cost since the very moment its window began, over the share used; the median, last resorts too', () {
      // Began 3, 4 and 5 days ago.
      final accounts = [account('a', 0.5, resetsInDays: 4), account('b', 0.25, resetsInDays: 3), account('c', 0.8, resetsInDays: 2, lastResort: true)];
      final began = now.subtract(const Duration(days: 3));
      final costs = [
        spent('a', began, 40), spent('a', now, 10), spent('a', began.subtract(const Duration(seconds: 1)), 500), // 100
        spent('b', began.subtract(const Duration(hours: 1)), 75), // 300
        spent('c', now, 160), // 200
        spent(null, now, 900), spent('gone', now, 900),
      ];
      expect([for (final e in estimates(accounts, costs)) e.capUsd], [100, 300, 200]);
      expect(capacity(accounts, costs), 200);
      expect(capacity(accounts.take(2).toList(), costs), 200, reason: 'of two, the middle between them');
    });

    test('too young, too little used, reset or not known: no estimate, and why; then the stored one holds', () {
      final costs = [spent('a', now.subtract(const Duration(hours: 1)), 100)];
      final young = AccountWeek('a', used: 0.5, resetsAt: now.add(const Duration(days: 5, minutes: 1)));
      final thin = [young, account('a', 0.19, resetsInDays: 1), account('a', 0.5, resetsInDays: 0), account('a', null), const AccountWeek('a')];
      for (final e in estimates(thin, costs)) {
        expect([e.capUsd, e.why], [isNull, isNotNull]);
      }
      expect([capacity(thin, costs, last: 300), capacity(thin, costs), capacity([], costs, last: 300)], [300, null, 300]);
      expect(capacity([AccountWeek('a', used: 0.2, resetsAt: now.add(const Duration(days: 5)))], costs), 500, reason: 'just enough');
    });

    test('at most a quarter at once, up or down; under US\$20 stored is not known', () {
      final a = [account('a', 0.5, resetsInDays: 4)];
      List<Spent> of(double usd) => [spent('a', now, usd)];
      expect([for (final last in [100.0, 390.0, 1000.0]) capacity(a, of(200), last: last)], [125, 400, 750]);
      expect([capacity(a, of(200), last: 0.0026), capacity(a, of(200), last: 19.99)], [400, 400]);
      expect(capacity([], [], last: 0.0026), isNull);
      // A cost that does not explain the use is no estimate either.
      expect(capacity(a, of(0.003), last: 390), 390);
    });

    test('the failure of 31 December: the newest window all but unused by us, the older ones hold hundreds', () {
      final at = DateTime.utc(2026, 12, 31, 2);
      final accounts = [
        AccountWeek('old', used: 0.73, resetsAt: DateTime.utc(2027, 1, 1, 6)),
        AccountWeek('older', used: 0.98, resetsAt: DateTime.utc(2026, 12, 31, 20), lastResort: true),
        AccountWeek('new', used: 0.34, resetsAt: DateTime.utc(2027, 1, 4, 1)), // began 28 December
      ];
      final costs = [
        spent('old', DateTime.utc(2026, 12, 26, 5), 285), spent('older', DateTime.utc(2026, 12, 26, 9), 343),
        spent('new', DateTime.utc(2026, 12, 29, 5), 0.003), spent('new', DateTime.utc(2026, 12, 30, 5), 11),
      ];
      for (final last in [null, 0.0026, 390.0]) {
        expect(capacity(accounts, costs, last: last, at: at), inInclusiveRange(200, 500));
      }
    });

    test('quiet days after a new window: day by day it holds', () {
      final began = now;
      for (final used in [0.01, 0.34]) {
        double? cap = 390;
        for (var d = 0; d < 7; d++) {
          final at = began.add(Duration(days: d, hours: 1));
          cap = capacity([AccountWeek('a', used: used, resetsAt: began.add(AccountWeek.week))], [spent('a', began, 0.003), spent('a', began.subtract(const Duration(days: 1)), 300)], last: cap, at: at);
          expect(cap, 390, reason: 'day $d, $used used');
        }
      }
    });

    test('everything else: the average of 7 whole days of his, without last resorts; no account counts in full', () {
      final accounts = [account('a', 0.5), account('spare', 0.5, lastResort: true)];
      final midnight = DateTime.utc(2026, 12, 13, 16);
      final costs = [
        spent('a', midnight.subtract(const Duration(days: 7)), 7), spent('a', midnight.subtract(const Duration(seconds: 1)), 14), spent(null, midnight.subtract(const Duration(days: 3)), 21),
        spent('spare', midnight.subtract(const Duration(days: 2)), 700), spent('a', midnight, 700), spent('a', midnight.subtract(const Duration(days: 7, seconds: 1)), 700),
      ];
      expect(ClaudeRoom.averageDay(accounts, costs, now), 6);
    });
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
      // The window began 3 days ago: 12 of replies, 8 of Ironforge's own.
      Future<void> reply(String id, int daysAgo, Object usd, {String? account = 'a'}) => db.set('messages/$id',
          {'role': 'agent', 'text': 'x', 'createdAt': now.subtract(Duration(days: daysAgo)), 'costUsd': usd, 'accountId': ?account});
      await reply('r1', 1, 7.0);
      await reply('r2', 2, 5);
      await reply('before', 5, 2.0);
      await db.set('messages/q', {'role': 'operator', 'text': 'x', 'createdAt': now, 'costUsd': null});
      await db.set('forge_sessions/f', {'state': 'running', 'project': 'x', 'costUsd': 8.0, 'account': 'a', 'updatedAt': now.subtract(const Duration(hours: 3)).toIso8601String()});
      await db.set(IfsScheduler.statusPath, {'capUsd': 0.0026});
      await usage(0.2);
      final store = PlanStore(db, clock: () => now);
      final ifs = IfsScheduler(db, store, clock: () => now);
      final dry = await ifs.run(dryRun: true);
      expect(await db.list(PlanCollections.changes), isEmpty);
      expect((dry['planned'] as List).every((x) => (x as Map)['guess'] == true), isTrue);

      // 100 a week holds 85; a guessed hour is 24.
      final r = await ifs.run();
      final status = (await db.get(IfsScheduler.statusPath))!.data;
      expect([status['capUsd'], status['otherPerDayUsd']], [closeTo(100, 1e-9), 2.0]);
      expect((status['accounts'] as Map)['a'], {'costUsd': 20.0, 'used': 0.2, 'since': now.subtract(const Duration(days: 3)), 'capUsd': 100.0});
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
      for (var i = 1; i <= 7; i++) {
        await reply('busy$i', i, 900.0, account: null);
      }
      final messages = (await db.list('messages')).length;
      await ifs.run();
      await ifs.run();
      final said = await db.list('agent_updates');
      expect(said, hasLength(1));
      expect((said.single.data['from'], said.single.data['kind'], said.single.data['doneAt']), ('tucson', 'update', null));
      expect(await db.list('messages'), hasLength(messages));
    });

    for (final (other, fits) in [(27.0, true), (167.0, false)]) {
      test('first run just after all windows were reset, US\$$other a day of other use: ${fits ? 'a start for each' : 'no room'}', () async {
        db = Firestore(emulator.client());
        final data = plan(2);
        for (final n in data.nodes.values) {
          await db.set('${PlanCollections.nodes}/${n.id}', n.toFields());
        }
        for (final l in data.links.values) {
          await db.set('${PlanCollections.links}/${l.id}', l.toFields());
        }
        Future<void> windows(Map<String, (double, DateTime)> of) => db.set('agent_mesh/state', {'json': jsonEncode({
          'accounts': [for (final id in of.keys) {'id': id, 'tokenRef': id}],
          'usage': {for (final MapEntry(:key, value: (used, resetsAt)) in of.entries) key: {'sevenDay': {'utilization': used, 'resetsAt': resetsAt.toIso8601String()}}},
        })});
        final reset = now.subtract(const Duration(hours: 1));
        await windows({'a': (0.73, reset), 'b': (0.34, reset), 'spare': (0.98, reset)});
        await db.set('agent_mesh/account_policy', {'lastResort': ['spare']});
        for (var i = 1; i <= 7; i++) {
          await db.set('messages/m$i', {'createdAt': now.subtract(Duration(days: i)), 'costUsd': other, 'accountId': 'a'});
        }
        await db.set(IfsScheduler.statusPath, {'capUsd': 0.0026});
        IfsScheduler at(DateTime t) => IfsScheduler(db, PlanStore(db, clock: () => t), clock: () => t);

        final r = await at(now).run();
        final status = (await db.get(IfsScheduler.statusPath))!.data;
        for (final said in [r, status]) {
          expect([said['room'], said['guessedCapUsd']], [contains('guess'), 250.0]);
        }
        expect([status['capUsd'], status['otherPerDayUsd']], [null, other], reason: 'a guess is not stored as known');
        expect([(r['planned'] as List).length, (r['unplaced'] as List).length], fits ? [2, 0] : [0, 2]);
        for (final id in ['s0', 's1']) {
          expect((await db.get('${PlanCollections.nodes}/$id'))!.data['startAt'], fits ? isA<DateTime>() : isNull);
        }
        if (!fits) {
          expect([for (final w in r['weeks'] as List) (w as Map)['roomUsd']], everyElement(0));
          expect([for (final x in r['unplaced'] as List) (x as Map)['why']], everyElement(contains('no room')));
          return;
        }

        // The first real estimate counts at once, not a quarter step from 250.
        final later = now.add(const Duration(days: 3));
        await windows({'a': (0.25, now.add(AccountWeek.week)), 'b': (0.01, now.add(AccountWeek.week)), 'spare': (0, reset)});
        await db.set('messages/new', {'createdAt': now.add(const Duration(days: 1)), 'costUsd': 150.0, 'accountId': 'a'});
        final next = await at(later).run();
        final known = (await db.get(IfsScheduler.statusPath))!.data;
        expect([known['capUsd'], known['room'], next['room']], [600.0, 'known', 'known']);
        expect([known, next].any((x) => x.containsKey('guessedCapUsd')), isFalse);
      });
    }

    test('read whole, page by page, only what is asked for; since a time, that moment included', () async {
      db = Firestore(emulator.client());
      // Several at one moment, across the pages.
      for (var i = 0; i < 7; i++) {
        await db.set('messages/m$i', {'createdAt': now.add(Duration(seconds: i ~/ 4)), 'costUsd': i, 'text': 'long'});
      }
      await db.set('messages/early', {'createdAt': now.subtract(const Duration(microseconds: 1)), 'costUsd': 9});
      for (final size in [1, 3, 7, 500]) {
        final since = await db.readAll('messages', fields: ['costUsd'], since: ('createdAt', now), pageSize: size);
        expect([for (final d in since) d.id], [for (var i = 0; i < 7; i++) 'm$i']);
        expect(since.first.data.keys, unorderedEquals(['costUsd', 'createdAt']));
        expect(await db.readAll('messages', fields: ['costUsd'], pageSize: size), hasLength(8));
      }
      expect(await db.readAll('none', fields: ['x']), isEmpty);
    });

    test('messages or sessions not read to the end: the run fails and the stored figures stay', () async {
      final good = emulator.client();
      db = Firestore(good);
      Map<String, Object?> message(int i) => db.createWrite('messages/m$i', {'createdAt': now, 'costUsd': 1.0, 'accountId': 'a'});
      await db.commit([for (var i = 0; i < 500; i++) message(i)]);
      await db.commit([message(500)]);
      await db.set('agent_mesh/state', {'json': jsonEncode({
        'accounts': [{'id': 'a', 'tokenRef': 'x'}],
        'usage': {'a': {'sevenDay': {'utilization': 0.5, 'resetsAt': now.add(const Duration(days: 4)).toIso8601String()}}},
      })});
      await db.set(IfsScheduler.statusPath, {'capUsd': 900.0});
      IfsScheduler failingAt(int? nth) {
        var n = 0;
        final broken = Firestore(GoogleRest(project: good.project, tokens: good.tokens,
            rewrite: (u) => good.rewrite!(u.path.endsWith(':runQuery') && ++n == nth ? u.replace(path: '/nowhere') : u)));
        return IfsScheduler(broken, PlanStore(broken, clock: () => now), clock: () => now);
      }

      // The sessions, the first page of messages, the second.
      for (final nth in [1, 2, 3]) {
        await expectLater(failingAt(nth).run(), throwsA(anything), reason: 'read $nth');
        expect((await db.get(IfsScheduler.statusPath))!.data, {'capUsd': 900.0});
      }
      await failingAt(null).run();
      expect((await db.get(IfsScheduler.statusPath))!.data['capUsd'], 1002.0);

      await db.set('forge_sessions/f', {'state': 'closed', 'costUsd': 5.0, 'account': 'a'});
      await expectLater(failingAt(null).run(), throwsStateError, reason: 'a cost without a time');
    });
  });
}
