@Tags(['emulator'])
library;

import 'dart:io';

import 'package:plan_core/plan_core.dart' hide Change;
import 'package:service_mesh/service_mesh.dart' hide Placement;
import 'package:service_mesh/testing.dart';
import 'package:test/test.dart';
import 'package:tucson_server/tucson_server.dart';

/// The move of a stored plan to model 6, and the way back, whole.
void main() {
  late FirestoreEmulator emulator;
  late Firestore db;
  late Directory tmp;
  // Ahead of the real clock, which the move runs by: a reminder that has passed is not set.
  final today = DateTime.now().toUtc();
  final now = DateTime.utc(2026, 12, 25, 4), at = DateTime.utc(today.year, today.month, today.day + 3, 2), to = at.add(const Duration(hours: 1));

  setUpAll(() async => emulator = await FirestoreEmulator.start());
  tearDownAll(() => emulator.stop());
  setUp(() async {
    db = Firestore(emulator.client());
    tmp = Directory.systemTemp.createTempSync('tucson_move');
    for (final c in [...Backup.collections, 'agent_updates']) {
      for (final d in await db.list(c)) {
        await db.delete(d.path);
      }
    }
    Map<String, Object?> node(String kind, [Map<String, Object?> more = const {}]) =>
        {'model': 5, 'kind': kind, 'title': kind, 'notes': '', 'status': 'planned', 'priority': 0, 'startAt': null, 'endAt': null, 'dueAt': null, 'createdAt': now, 'updatedAt': now, ...more};
    final nodes = {
      'm': node('milestone'), 'f': node('feature'),
      't': node('task', {'startAt': at, 'endAt': to, 'source': 'calendar', 'calendarId': 'c', 'eventId': 'ev', 'reminders': [{'anchor': 'start', 'minutes': 15}]}),
      'sub': node('subtask'), 'ai': node('task', {'executor': 'ironforge'}), 'e': node('event', {'startAt': at}),
    };
    for (final e in nodes.entries) {
      await db.set('${PlanCollections.nodes}/${e.key}', e.value);
    }
    for (final (a, b) in [('m', 'f'), ('f', 't'), ('t', 'sub'), ('f', 'ai')]) {
      await db.set('${PlanCollections.links}/$a-$b', PlanLink(id: '', from: a, to: b, kind: LinkKind.breakdown).toFields());
    }
    await db.set('${PlanCollections.answers}/x', {'a': 1});
  });
  tearDown(() => tmp.deleteSync(recursive: true));

  PlanMover mover() => PlanMover(db, clock: () => DateTime.now());
  Future<Map<String, Object?>> all() async => {for (final c in Backup.plan) for (final d in await db.list(c)) d.path: d.data};
  Directory dir(String name) => Directory('${tmp.path}/$name');

  test('dry: says what it does and writes nothing; applied: once, whole, with its mark; restored: exactly as it was', () async {
    final before = await all();
    final dry = await mover().run();
    expect((dry['cases'] as Map).keys, unorderedEquals(['feature', 'subtask → session', 'agent work', 'agent work, new session', 'task with an event']));
    expect([await all(), await PlanModel.refusal(db)], [before, contains('about to be moved')]);
    await expectLater(mover().run(apply: true), throwsFormatException); // no backup

    await Backup.save(db, dir('a'));
    final done = await mover().run(apply: true, dir: dir('a'));
    expect((done['moved'], await PlanModel.refusal(db)), (true, null));
    final plan = await PlanStore(db).load();
    expect(plan.nodes.values.map(PlanRules.node), everyElement(isNull));
    final held = plan.nodes.values.singleWhere((n) => n.eventId == 'ev');
    expect((held.kind, held.startAt, plan.nodes['t']!.startAt), (NodeKind.session, at, null));
    expect((await db.get('${PlanCollections.nodes}/${held.id}'))!.data['remindAt'], at.subtract(const Duration(minutes: 15)));
    expect({for (final d in await db.list(PlanCollections.nodes)) d.data['model']}, {PlanNode.model});
    expect((await mover().run(apply: true, dir: dir('a')))['moved'], false); // once

    expect((await mover().restore(dir('a')))['dryRun'], true);
    await mover().restore(dir('a'), apply: true);
    expect(await all(), before);
    expect(await PlanModel.refusal(db), isNotNull);
    // And it can be moved again.
    expect((await mover().run(apply: true, dir: dir('a')))['moved'], true);
  });

  test('edited since the backup: not moved', () async {
    await Backup.save(db, dir('a'));
    await db.set('${PlanCollections.nodes}/m', {'notes': 'his'}, mask: ['notes']);
    await expectLater(mover().run(apply: true, dir: dir('a')), throwsStateError);
    expect((await db.get('${PlanCollections.nodes}/f'))!.data['kind'], 'feature');
  });

  test('edited since the move: restoring says so and keeps it, unless forced', () async {
    await Backup.save(db, dir('a'));
    // Moved a while ago.
    await PlanMover(db, clock: () => DateTime.now().subtract(const Duration(hours: 1))).run(apply: true, dir: dir('a'));
    await db.set('${PlanCollections.nodes}/m', {'notes': 'his'}, mask: ['notes']);
    await expectLater(mover().restore(dir('a'), apply: true), throwsStateError);
    expect((await db.get('${PlanCollections.nodes}/m'))!.data['notes'], 'his');
    await mover().restore(dir('a'), apply: true, force: true);
    expect((await db.get('${PlanCollections.nodes}/m'))!.data['notes'], '');
  });

  test('two calendars compared: the same, changed (a guest who answered too), gone, new', () {
    Map<String, dynamic> e(String id, {String s = 'A', String answer = 'accepted'}) =>
        {'id': id, 'summary': s, 'start': {'date': '2026-12-28'}, 'attendees': [{'email': 'a@example.com', 'responseStatus': answer}]};
    final a = CalendarPrint.of({'c': [e('1'), e('2'), e('3'), e('4')]}), b = CalendarPrint.of({'c': [e('1'), e('2', s: 'B'), e('3', answer: 'declined'), e('5')]});
    final c = CalendarPrint.compare(a, b);
    expect((c.same, c.changed, c.gone, c.added).toString(), '(1, [c/2, c/3], [c/4], [c/5])');
  });
}
