@Tags(['emulator'])
library;

import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart' hide Placement;
import 'package:service_mesh/testing.dart';
import 'package:test/test.dart';
import 'package:tucson_server/tucson_server.dart';

DateTime sgt(int day, int hour, [int minute = 0]) => DateTime.utc(2026, 12, day, hour, minute).subtract(const Duration(hours: 8));

void main() {
  late FirestoreEmulator emulator;
  late Firestore db;
  late List<Map> sent;
  late DateTime now;

  setUpAll(() async => emulator = await FirestoreEmulator.start());
  tearDownAll(() => emulator.stop());
  setUp(() async {
    db = Firestore(emulator.client());
    sent = [];
    now = sgt(4, 12);
    await db.set('users/u1/pushTokens/h', {'token': 't', 'app': 'tucson', 'createdAt': now});
  });

  Future<String> run() => ProcessingDigest(db, PushSender(db: db, clock: () => now, send: (m) async {
    sent.add((m['webpush'] as Map)['data'] as Map);
    return (status: 200, body: '{}');
  }), clock: () => now).run();
  Future<void> put(PlanNode n) => db.set('${PlanCollections.nodes}/${n.id}', n.toFields());

  test('asks once a day at a free moment, grouped; never again what was answered, a week later what was not', () async {
    now = sgt(4, 8);
    expect(await run(), 'processing: quiet hours');
    now = sgt(4, 12);
    expect(await run(), 'processing: nothing to ask');
    await put(const PlanNode(id: 'a', kind: NodeKind.task, title: 'Taxes'));
    await put(const PlanNode(id: 'g', kind: NodeKind.goal, title: 'Fit'));
    await put(PlanNode(id: 'e', kind: NodeKind.event, title: 'Lunch', startAt: sgt(4, 11, 30), endAt: sgt(4, 12, 30)));
    expect(await run(), 'processing: not now (Lunch)');
    now = sgt(4, 13);
    expect(await run(), 'processing: asked about 2 of 2');
    expect(sent.single['title'], '2 things to settle when you are free');
    expect(sent.single['body'], 'Where does "Taxes" belong?\nWhat comes under "Fit"?');
    expect(sent.single['url'], '/?panel=processing');
    now = sgt(4, 15);
    expect(await run(), 'processing: asked today');
    now = sgt(5, 13);
    expect(await run(), 'processing: nothing to ask'); // asked, still open
    final data = await PlanStore(db).load();
    final goal = PlanProcessing.of(data, now: now).firstWhere((e) => e.nodeIds.single == 'g');
    await PlanStore(db).apply(PlanEdits(data, (_) => '', clock: () => now).settle(goal), summary: 'x');
    now = sgt(12, 13);
    expect(await run(), 'processing: asked about 1 of 1');
    expect(sent.last['title'], 'One thing to settle');
  });

  test('not on shift, nor in the peak block, nor while he is looking', () async {
    await put(const PlanNode(id: 'a', kind: NodeKind.task, title: 'Taxes'));
    await put(PlanNode(id: 's', kind: NodeKind.event, title: 'Shift', source: 'calendar', calendarId: 'c', eventId: 'x', startAt: sgt(4, 7), endAt: sgt(5, 7)));
    expect(await run(), 'processing: not now (Shift)');
    await db.set('${PlanCollections.contexts}/peak', const LetrContext(id: 'peak', name: 'peak', color: '#F2B84B', tier: 1, rules: [ContextRule(days: ['off1', 'off2'], start: 18 * 60, end: 22 * 60 + 30)]).toFields());
    now = sgt(5, 19);
    expect(await run(), 'processing: not now (peak block)');
    now = sgt(5, 14);
    await db.set('users/u1/notifyPrefs/tucson', {'processing': false});
    expect(await run(), startsWith('processing: he is in TUCSON'));
    await db.set('users/u1/notifyPrefs/tucson', {'processing': true});
    expect(await run(), 'processing: asked about 1 of 1');
  });
}
