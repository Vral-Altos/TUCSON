@Tags(['emulator'])
library;

import 'package:plan_core/plan_core.dart' hide Change, DocWrite;
import 'package:service_mesh/service_mesh.dart' hide Placement;
import 'package:service_mesh/testing.dart';
import 'package:test/test.dart';
import 'package:tucson_server/tucson_server.dart';

import 'support/fake_apis.dart';

/// Autonomy, decided on the server: what goes through by itself, what waits
/// on his canvas, what is his alone, and that nothing is applied twice or
/// after he said no.
void main() {
  late FirestoreEmulator emulator;
  late FakeApis apis;
  late Firestore db;
  late Proposals proposals;
  // Now is a morning, Singapore time.
  var now = DateTime.utc(2026, 11, 6, 1);

  setUpAll(() async => emulator = await FirestoreEmulator.start());
  tearDownAll(() => emulator.stop());

  setUp(() async {
    now = DateTime.utc(2026, 11, 6, 1);
    apis = await FakeApis.start();
    db = Firestore(emulator.client());
    final calendar = CalendarApi(
      Credentials(MemoryCredentials({
        CredentialKeys.calendarClientId: 'client',
        CredentialKeys.calendarClientSecret: 'shh',
        CredentialKeys.calendarRefreshToken: 'refresh-1',
      })),
      apiBase: apis.calendarBase, tokenEndpoint: apis.tokenEndpoint,
    );
    DateTime clock() => now;
    proposals = Proposals(db, Schedule(calendar, db, clock: clock), CalendarMirror(calendar, db, clock: clock), clock: clock);
  });
  tearDown(() => apis.close());

  Future<void> looking([DateTime? at]) => db.set(Proposals.presencePath, {'at': at ?? now});
  Future<Map<String, Object?>> stored(String id) async => (await db.get('${TucsonCollections.proposals}/$id'))!.data;
  Future<void> answer(String id, Map<String, Object?> fields) =>
      db.set('${TucsonCollections.proposals}/$id', {...fields, 'decidedAt': now}, mask: [...fields.keys, 'decidedAt']);
  Future<Map<String, Object?>> move(Map<String, dynamic> e, {String? revises}) => proposals.submit(
    summary: 'Move ${e['summary']}', reason: 'it clashes', revises: revises,
    changes: [
      Change(action: 'update', calendarId: 'primary', eventId: e['id'] as String, why: 'clash', event: {
        'start': {'dateTime': '2026-11-06T20:00:00+08:00'},
        'end': {'dateTime': '2026-11-06T21:00:00+08:00'},
      }),
    ],
  );
  Map<String, dynamic> gym([String name = 'Gym']) => apis.addEvent(name, '2026-11-06T18:00:00+08:00', '2026-11-06T19:00:00+08:00');
  String startOf(Map<String, dynamic> e) => '${(apis.calendars['primary']![e['id']]!['start'] as Map)['dateTime']}'.substring(11, 16);

  test('his app is closed: applied at once, and listed as done while he was away; Revert puts it back', () async {
    final e = gym();
    final r = await move(e);
    expect((r['status'], startOf(e)), ('applied', '20:00'));
    final id = r['proposalId'] as String;
    expect(((await stored(id))['status'], (await stored(id))['auto']), ('committed', true));

    await answer(id, {'revertAsked': true});
    expect(await proposals.run(), contains('reverted'));
    expect((startOf(e), (await stored(id))['status']), ('18:00', 'reverted'));
    expect((await db.list(TucsonCollections.overrides)).single.data['actual'], contains('reverted'));
  });

  test('he is looking: it waits, drawn; allowed once is applied once', () async {
    await looking();
    final e = gym();
    final r = await move(e);
    final id = r['proposalId'] as String;
    expect((r['status'], startOf(e)), ('waiting', '18:00'));
    expect(await db.list(TucsonCollections.proposalEvents), hasLength(1)); // wakes the runner
    final c = ((await stored(id))['changes'] as List).single as Map;
    expect((c['title'], c['start'], c['wasStart'], c['why']),
        ('Gym', DateTime.utc(2026, 11, 6, 12), DateTime.utc(2026, 11, 6, 10), 'clash'));

    await answer(id, {'status': 'accepted'});
    expect(await proposals.run(), contains('applied'));
    expect((startOf(e), (await stored(id))['auto']), ('20:00', false));
    final writes = apis.writes.length;
    expect(await proposals.run(), contains('nothing to settle'));
    expect([apis.writes.length, await db.list(TucsonCollections.proposalEvents)], [writes, isEmpty]);
  });

  test('unanswered: applied two minutes after he left, not before', () async {
    await looking();
    final e = gym();
    await move(e);
    final asked = <DateTime>[];
    Future<void> tick(DateTime at, String _) async => asked.add(at);
    now = now.add(const Duration(minutes: 30));
    await looking(now.subtract(const Duration(seconds: 50))); // still there
    await proposals.run(tick: tick);
    expect((startOf(e), asked.single.difference(now).inSeconds), ('18:00', 75));
    now = now.add(const Duration(seconds: 80));
    expect(await proposals.run(tick: tick), contains('by itself'));
    expect([startOf(e), asked], ['20:00', hasLength(1)]);
  });

  test('rejected: never applied, not even once he left; kept as an override', () async {
    await looking();
    final e = gym();
    final id = (await move(e))['proposalId'] as String;
    await answer(id, {'status': 'rejected'});
    now = now.add(const Duration(hours: 1));
    await proposals.run();
    await proposals.run();
    expect([startOf(e), apis.writes], ['18:00', isEmpty]);
    expect(() => proposals.apply(id, approval: 'x'), throwsA(isA<ScheduleError>()));
    expect((await db.list(TucsonCollections.overrides)).single.data['proposed'], contains('Gym'));
  });

  test('an answer and an auto-accept at the same moment: one of them wins', () async {
    await looking();
    final e = gym();
    final id = (await move(e))['proposalId'] as String;
    now = now.add(const Duration(minutes: 5));
    // Two runners at once.
    await Future.wait([proposals.run(), proposals.run()]);
    expect(apis.writes.where((w) => w.startsWith('PATCH')), hasLength(1));
    expect((await stored(id))['status'], 'committed');
    expect(await db.list(TucsonCollections.versions), hasLength(1));
  });

  test('one part rejected: the rest goes through', () async {
    await looking();
    final a = gym('A'), b = gym('B');
    final r = await proposals.submit(summary: 's', reason: 'r', changes: [
      for (final e in [a, b]) Change(action: 'delete', calendarId: 'primary', eventId: e['id'] as String),
    ]);
    await answer(r['proposalId'] as String, {'skip': [0], 'status': 'accepted'});
    await proposals.run();
    expect([for (final e in [a, b]) apis.calendars['primary']![e['id']]!['status']], ['confirmed', 'cancelled']);
    final o = (await db.list(TucsonCollections.overrides)).single.data;
    expect([o['proposed'], o['actual']], [allOf(contains('"A"'), isNot(contains('"B"'))), contains('the rest')]);
  });

  test('advised: held, and the revised one takes its place', () async {
    await looking();
    final e = gym();
    final id = (await move(e))['proposalId'] as String;
    await answer(id, {'status': 'advised', 'advice': 'not after dinner'});
    now = now.add(const Duration(minutes: 10));
    await proposals.run();
    expect(startOf(e), '18:00');
    expect((await db.list(TucsonCollections.overrides)).single.data['rationale'], 'not after dinner');
    await looking();
    final next = await move(e, revises: id);
    expect(((await stored(id))['status'], next['status']), ('revised', 'waiting'));
  });

  test('what is his alone waits for him, app open or not', () async {
    final guests = gym('Lunch')..['attendees'] = [{'email': 'a@example.com'}];
    final theirs = gym('Talk')..['organizer'] = {'email': 'b@example.com'};
    final series = gym('Standup')..['recurrence'] = ['RRULE:FREQ=DAILY'];
    Future<Map<String, Object?>> one(Change c) => proposals.submit(summary: 's', reason: 'r', changes: [c]);
    for (final (c, why) in [
      (Change(action: 'delete', calendarId: 'primary', eventId: guests['id'] as String), 'other people'),
      (Change(action: 'update', calendarId: 'primary', eventId: theirs['id'] as String, event: const {'summary': 'x'}), 'someone else'),
      (Change(action: 'delete', calendarId: 'primary', eventId: series['id'] as String), 'whole series'),
      (Change(action: 'create', calendarId: 'primary', event: const {
        'summary': 'Dinner', 'attendees': [{'email': 'a@example.com'}],
        'start': {'dateTime': '2026-11-07T20:00:00+08:00'}, 'end': {'dateTime': '2026-11-07T21:00:00+08:00'},
      }), 'invites'),
    ]) {
      final r = await one(c);
      expect([r['status'], '${r['manual']}'], ['waiting', contains(why)]);
    }
    now = now.add(const Duration(days: 2));
    await proposals.run();
    expect(apis.writes, isEmpty);
    final first = (await db.query(TucsonCollections.proposals, where: {'status': 'pending'})).firstWhere((d) => '${d.data['manual']}'.contains('Lunch'));
    await answer(first.id, {'status': 'accepted'});
    await proposals.run();
    expect(apis.calendars['primary']![guests['id']]!['status'], 'cancelled');
  });

  test('the calendar changed under it: not applied', () async {
    await looking();
    final e = gym();
    final id = (await move(e))['proposalId'] as String;
    apis.operatorEdit(e['id'] as String, {'summary': 'Gym with Ravi'});
    now = now.add(const Duration(minutes: 5));
    expect(await proposals.run(), contains('changed since'));
    expect(((await stored(id))['status'], startOf(e)), ('stale', '18:00'));
  });

  test('the plan and the calendar in one: both go through, both come back', () async {
    final e = gym();
    await db.set('${PlanCollections.nodes}/t', const PlanNode(id: 't', kind: NodeKind.task, title: 'Pack', area: 'personal').toFields());
    Future<Map<String, Object?>> node() async => (await db.get('${PlanCollections.nodes}/t'))!.data;
    final bad = proposals.submit(summary: 's', reason: 'r', changes: [
      Change(action: 'plan_update', calendarId: 'primary', nodeId: 't', node: const {'startAt': '2026-11-06T18:00:00+08:00', 'endAt': '2026-11-06T17:00:00+08:00'}),
    ]);
    await expectLater(bad, throwsA(isA<ScheduleError>()));
    final r = await proposals.submit(summary: 's', reason: 'r', changes: [
      Change(action: 'delete', calendarId: 'primary', eventId: e['id'] as String),
      Change(action: 'plan_update', calendarId: 'primary', nodeId: 't', node: const {'startAt': '2026-11-06T18:00:00+08:00', 'endAt': '2026-11-06T19:00:00+08:00'}, why: 'free now'),
    ]);
    expect((r['status'], (await node())['startAt']), ('applied', DateTime.utc(2026, 11, 6, 10)));
    await answer(r['proposalId'] as String, {'revertAsked': true});
    await proposals.run();
    expect(((await node())['startAt'], apis.calendars['primary']![e['id']]!['status']), (null, 'confirmed'));
  });

  test('an event for a Task is that Task; what he turned down is left alone for a day', () async {
    await db.set('${PlanCollections.nodes}/t', const PlanNode(id: 't', kind: NodeKind.task, title: 'Pack', area: 'personal').toFields());
    final c = Change(action: 'create', calendarId: 'primary', event: const {
      'summary': 'Pack', 'start': {'dateTime': '2026-11-06T20:00:00+08:00'}, 'end': {'dateTime': '2026-11-06T21:00:00+08:00'},
      'extendedProperties': {'private': {'tucsonNode': 't'}},
    });
    await looking();
    final id = (await proposals.submit(summary: 's', reason: 'r', changes: [c]))['proposalId'] as String;
    final data = await PlanStore(db).load();
    expect(await proposals.leaveAlone(data), {'t'});
    await answer(id, {'status': 'rejected'});
    expect(await proposals.leaveAlone(data), {'t'});
    now = now.add(const Duration(hours: 25));
    expect(await proposals.leaveAlone(data), isEmpty);
    await proposals.submit(summary: 's', reason: 'r', changes: [c]);
    final t = (await db.get('${PlanCollections.nodes}/t'))!.data;
    expect((t['startAt'], t['eventId'] != null, t['source']), (DateTime.utc(2026, 11, 6, 12), true, 'calendar'));
    expect(await db.list(PlanCollections.nodes), hasLength(1)); // no Event beside it
  });

  test('proactive: one morning pass, only when there is news; a clash later in the day, once settled', () async {
    Future<String> run() => Proactive(db, clock: () => now).run();
    Future<List<Doc>> asked() => db.list('messages');
    Future<void> event(String id, int hour, {DateTime? updated}) => db.set('${PlanCollections.nodes}/$id', PlanNode(
      id: id, kind: NodeKind.event, title: id, source: NodeSources.calendar, calendarId: 'primary', eventId: id,
      startAt: DateTime.utc(2026, 11, 7, hour), endAt: DateTime.utc(2026, 11, 7, hour + 1), updatedAt: updated ?? now).toFields());

    now = DateTime.utc(2026, 11, 5, 22); // 06:00
    expect(await run(), contains('quiet'));
    now = DateTime.utc(2026, 11, 5, 23); // 07:00
    await event('coffee', 2);
    expect(await run(), contains('queued'));
    expect(await run(), contains('not again yet'));
    final m = (await asked()).single.data;
    expect([m['threadId'], m['text']], ['tucson-2026-11-06', contains('"coffee"')]);

    now = DateTime.utc(2026, 11, 6, 3); // 11:00
    await event('lunch', 5); // clashes with nothing
    expect(await run(), contains('nothing that matters'));
    await event('call', 2);
    expect(await run(), contains('still changing'));
    now = now.add(const Duration(minutes: 20));
    expect(await run(), contains('1 change'));
    expect((await asked()), hasLength(2));

    now = DateTime.utc(2026, 11, 6, 23, 30); // the next morning: nothing new
    expect(await run(), contains('nothing new'));
    expect((await asked()), hasLength(2));
  });
}
