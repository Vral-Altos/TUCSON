@Tags(['emulator'])
library;

import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart';
import 'package:service_mesh/testing.dart';
import 'package:test/test.dart';
import 'package:tucson_server/tucson_server.dart';

/// Singapore wall time → the instant.
DateTime sgt(int day, int hour, [int minute = 0]) => DateTime.utc(2026, 12, day, hour, minute).subtract(const Duration(hours: 8));

void main() {
  late FirestoreEmulator emulator;
  late Firestore db;
  late List<Map<String, Object?>> sent;
  late DateTime now;
  late List<(DateTime, String)> ticks;

  setUpAll(() async => emulator = await FirestoreEmulator.start());
  tearDownAll(() => emulator.stop());
  setUp(() {
    db = Firestore(emulator.client());
    sent = [];
    ticks = [];
    now = sgt(4, 14, 20);
  });

  Reminders reminders() => Reminders(
    db,
    tick: (at, name) async => ticks.add((at, name)),
    PushSender(db: db, clock: () => now, send: (m) async {
      sent.add(m);
      return (status: 200, body: '{}');
    }),
    clock: () => now,
  );

  List<Map> data() => [for (final m in sent) (m['webpush'] as Map)['data'] as Map];

  Future<void> device({String app = 'tucson', Map<String, Object?>? prefs}) async {
    await db.set('users/u1/pushTokens/h-$app', {'token': 'tok-$app', 'app': app, 'createdAt': now});
    if (prefs != null) await db.set('users/u1/notifyPrefs/tucson', prefs);
  }

  Future<void> node(PlanNode n) => db.set('${PlanCollections.nodes}/${n.id}', n.toFields());

  test('nothing is read or sent without a TUCSON device', () async {
    await device(app: 'genie');
    await node(PlanNode(id: 'e1', kind: NodeKind.event, title: 'Call', startAt: sgt(4, 14, 30)));
    expect(await reminders().run(), 'reminders: no devices');
    expect(sent, isEmpty);
  });

  test('events and Sessions: once, at the lead time; skips all-day, closed, placed Sessions', () async {
    await device();
    await node(PlanNode(id: 'e1', kind: NodeKind.event, title: 'Call with Ana', startAt: sgt(4, 14, 30), endAt: sgt(4, 15, 30)));
    await node(PlanNode(id: 's1', kind: NodeKind.session, title: 'Deep work', startAt: sgt(4, 14, 28)));
    await node(PlanNode(id: 's2', kind: NodeKind.session, title: 'Placed', startAt: sgt(4, 14, 30), scheduledEventId: 'ev9'));
    await node(PlanNode(id: 'e2', kind: NodeKind.event, title: 'Holiday', startAt: sgt(4, 0), endAt: sgt(5, 0)));
    await node(PlanNode(id: 'e3', kind: NodeKind.event, title: 'Dropped', startAt: sgt(4, 14, 30), status: NodeStatus.dropped));
    await node(PlanNode(id: 'e4', kind: NodeKind.event, title: 'Later', startAt: sgt(4, 15, 0)));
    await node(PlanNode(id: 't1', kind: NodeKind.task, title: 'Task', startAt: sgt(4, 14, 30)));

    expect(await reminders().run(), 'reminders: sent 2, 1 tick(s) asked');
    expect(data().map((d) => d['title']), unorderedEquals(['Call with Ana', 'Deep work']));
    // 'Later' (15:00) is due at 14:50: a tick for that minute.
    expect(ticks.single, (sgt(4, 14, 50), 'tucson-reminders-${sgt(4, 14, 50).millisecondsSinceEpoch ~/ 60000}'));
    final call = data().firstWhere((d) => d['title'] == 'Call with Ana');
    expect(call, allOf(containsPair('body', 'In 10 min · 14:30–15:30'), containsPair('url', '/?n=e1'), containsPair('kind', 'events'), containsPair('app', 'tucson')));
    expect(data().firstWhere((d) => d['title'] == 'Deep work')['body'], 'In 8 min · 14:28 · Session');

    sent.clear();
    now = sgt(4, 14, 50);
    expect(await reminders().run(), 'reminders: sent 1');
    expect(data().single['title'], 'Later');
    sent.clear();
    now = now.add(const Duration(minutes: 1));
    expect(await reminders().run(), 'reminders: sent 0');

    // Moved: a new occurrence, reminded again.
    await node(PlanNode(id: 'e1', kind: NodeKind.event, title: 'Call with Ana', startAt: sgt(4, 15, 0)));
    expect(await reminders().run(), 'reminders: sent 1');
  });

  test('the lead time and the toggles are preferences', () async {
    await device(prefs: {'eventLeadMin': 30});
    await node(PlanNode(id: 'e1', kind: NodeKind.event, title: 'Soon', startAt: sgt(4, 14, 30)));
    await node(PlanNode(id: 'e4', kind: NodeKind.event, title: 'Later', startAt: sgt(4, 14, 50)));
    await reminders().run();
    // Both start within the 30 minutes.
    expect(data().map((d) => d['title']), unorderedEquals(['Soon', 'Later']));

    sent.clear();
    await db.set('users/u1/notifyPrefs/tucson', {'events': false});
    await node(PlanNode(id: 'e5', kind: NodeKind.event, title: 'Off', startAt: sgt(4, 14, 30)));
    expect(await reminders().run(), 'reminders: sent 0');
  });

  test('deadlines: 09:00 SGT on the day and the day before, once each', () async {
    await device();
    await node(PlanNode(id: 'd1', kind: NodeKind.task, title: 'File taxes', dueAt: sgt(4, 0)));
    await node(PlanNode(id: 'd2', kind: NodeKind.task, title: 'Send deck', dueAt: sgt(5, 17)));
    await node(PlanNode(id: 'd3', kind: NodeKind.task, title: 'Done', dueAt: sgt(4, 0), status: NodeStatus.done));
    await node(PlanNode(id: 'd4', kind: NodeKind.task, title: 'Far', dueAt: sgt(8, 0)));

    expect(await reminders().run(), 'reminders: sent 0'); // 14:20: not the hour

    now = sgt(4, 8, 30); // the sweep before asks for a tick at 09:00
    expect(await reminders().run(), 'reminders: sent 0, 1 tick(s) asked');
    expect(ticks.single.$1, sgt(4, 9, 0));

    now = sgt(4, 9, 0);
    expect(await reminders().run(), 'reminders: sent 2');
    expect(data().map((d) => d['title']), unorderedEquals(['Due today: File taxes', 'Due tomorrow: Send deck']));
    expect(data().firstWhere((d) => d['title'] == 'Due tomorrow: Send deck')['body'], 'Task, due at 17:00');

    sent.clear();
    now = sgt(4, 9, 1);
    expect(await reminders().run(), 'reminders: sent 0');

    now = sgt(5, 9, 0);
    expect(await reminders().run(), 'reminders: sent 1');
    expect(data().single['title'], 'Due today: Send deck');
  });

  test('Standing Order: pushed when TUCSON\'s changes reorder it, not on the first look', () async {
    await device();
    await node(PlanNode(id: 'a', kind: NodeKind.task, title: 'Alpha', pin: 1));
    expect(await reminders().run(), 'reminders: sent 0');
    expect((await db.get(Reminders.statePath))!.data['usoSignature'], isA<String>());

    // A change that leaves the order alone: nothing.
    await db.add(PlanCollections.changes, {'summary': 'Renamed notes', 'at': now.add(const Duration(seconds: 1))});
    now = now.add(const Duration(minutes: 1));
    expect(await reminders().run(), 'reminders: sent 0');

    await node(PlanNode(id: 'b', kind: NodeKind.task, title: 'Bravo', pin: 0));
    await db.add(PlanCollections.changes, {'summary': 'Pinned Bravo first', 'at': now.add(const Duration(seconds: 1))});
    now = now.add(const Duration(minutes: 1));
    expect(await reminders().run(), 'reminders: sent 1');
    expect(data().single, allOf(containsPair('title', 'Standing Order changed'), containsPair('body', 'Pinned Bravo first · First: Bravo'), containsPair('kind', 'standingOrder')));

    sent.clear();
    now = now.add(const Duration(minutes: 1));
    expect(await reminders().run(), 'reminders: sent 0');
  });
}
