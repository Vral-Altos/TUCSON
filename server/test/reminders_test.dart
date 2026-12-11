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

  /// Writes [n] as every writer does: with its next reminder (`remindAt`).
  Future<void> node(PlanNode n) async {
    final s = await ReminderStore(db).settings();
    await db.set('${PlanCollections.nodes}/${n.id}', {...n.toFields(), 'remindAt': s.remindAt(n, now)});
  }

  PlanNode event(String id, DateTime start, {List<String>? reminders, List<int>? google, bool googleDefault = false, String? cal, String? series, Duration length = const Duration(hours: 1)}) =>
      PlanNode(id: id, kind: NodeKind.event, title: id, startAt: start, endAt: start.add(length), calendarId: cal,
          source: cal == null ? null : NodeSources.calendar, reminders: reminders?.map(Reminder.parse).toList(),
          googleReminders: google, googleDefault: googleDefault, seriesId: series);

  test('nothing is read or sent without a TUCSON device', () async {
    await device(app: 'genie');
    await node(event('e1', sgt(4, 14, 30), reminders: ['10m']));
    expect(await reminders().run(), 'reminders: no devices');
    expect(sent, isEmpty);
  });

  test('an event or Session without reminders is not pushed (no blanket lead)', () async {
    await device();
    await node(event('e1', sgt(4, 14, 30)));
    await node(PlanNode(id: 's1', kind: NodeKind.session, title: 'Deep work', startAt: sgt(4, 14, 28)));
    for (final t in [sgt(4, 14, 20), sgt(4, 14, 25), sgt(4, 14, 30)]) {
      now = t;
      expect(await reminders().run(), startsWith('reminders: sent 0'));
    }
    expect(ticks, isEmpty);
    expect((await db.get('${PlanCollections.nodes}/e1'))!.data['remindAt'], isNull);
  });

  test('a Google override pushes at its time, once', () async {
    await device();
    await node(event('Call with Ana', sgt(4, 15), google: [10], cal: 'work'));
    expect(await reminders().run(), 'reminders: sent 0, 1 tick(s) asked');
    expect(ticks.single, (sgt(4, 14, 50), 'tucson-reminders-${sgt(4, 14, 50).millisecondsSinceEpoch ~/ 60000}'));
    now = sgt(4, 14, 50);
    expect(await reminders().run(), 'reminders: sent 1');
    expect(data().single, allOf(containsPair('title', 'Call with Ana'), containsPair('body', 'In 10 min · 15:00–16:00'),
        containsPair('url', '/?n=Call+with+Ana'), containsPair('kind', 'events')));
    now = sgt(4, 14, 51);
    expect(await reminders().run(), 'reminders: sent 0');
    expect((await db.get('${PlanCollections.nodes}/Call with Ana'))!.data['remindAt'], isNull);
  });

  test("a calendar's Google default counts only when turned on for it", () async {
    await device(prefs: {});
    await db.set(CalendarMirror.statusPath, {'calendarList': [{'id': 'work', 'defaultReminders': [10]}]});
    await node(event('e1', sgt(4, 15), googleDefault: true, cal: 'work'));
    expect(await reminders().run(), 'reminders: sent 0');
    expect(ticks, isEmpty);
    await db.set('users/u1/notifyPrefs/tucson', {ReminderSettings.googleDefaultsKey: ['work']});
    expect(await reminders().run(), 'reminders: sent 0, 1 tick(s) asked, 1 re-stamped');
    expect(ticks.single.$1, sgt(4, 14, 50));
  });

  test('several TUCSON reminders fire once each, incl. before the end and an absolute time', () async {
    await device();
    await node(event('Review', sgt(4, 15), reminders: ['30m: prep slides', '10m', '5m end', '2026-12-04T17:00: send notes']));
    now = sgt(4, 14, 30);
    expect(await reminders().run(), 'reminders: sent 1, 1 tick(s) asked');
    expect(data().last['body'], 'prep slides · In 30 min · 15:00–16:00');
    expect(await reminders().run(), 'reminders: sent 0, 1 tick(s) asked');
    now = sgt(4, 14, 50);
    expect(await reminders().run(), 'reminders: sent 1');
    now = sgt(4, 15, 55);
    expect(await reminders().run(), 'reminders: sent 1');
    expect(data().last['body'], 'Ends in 5 min · 15:00–16:00');
    now = sgt(4, 17);
    expect(await reminders().run(), 'reminders: sent 1');
    expect(data().last['body'], startsWith('send notes · '));
    now = sgt(4, 17, 1);
    expect(await reminders().run(), 'reminders: sent 0');
    expect(sent, hasLength(4));
  });

  test('a 6-week lead', () async {
    await device();
    final start = sgt(4, 15).add(const Duration(days: 42));
    await node(event('Conference', start, reminders: ['6w']));
    expect((await db.get('${PlanCollections.nodes}/Conference'))!.data['remindAt'], sgt(4, 15));
    now = sgt(4, 15);
    expect(await reminders().run(), 'reminders: sent 1');
    expect(data().single['body'], 'Fri 15 Jan 15:00 · 15:00–16:00');
  });

  test('a recurring event: each occurrence reminded once', () async {
    await device();
    await node(event('w1', sgt(4, 15), reminders: ['10m'], cal: 'work', series: 'standup'));
    await node(event('w2', sgt(5, 15), reminders: ['10m'], cal: 'work', series: 'standup'));
    now = sgt(4, 14, 50);
    expect(await reminders().run(), 'reminders: sent 1');
    expect(await reminders().run(), 'reminders: sent 0');
    now = sgt(5, 14, 50);
    expect(await reminders().run(), 'reminders: sent 1');
    expect(data().map((d) => d['title']), ['w1', 'w2']);
  });

  test('a moved event is reminded again', () async {
    await device();
    await node(event('e1', sgt(4, 14, 30), reminders: ['10m']));
    expect(await reminders().run(), 'reminders: sent 1');
    await node(event('e1', sgt(4, 15), reminders: ['10m']));
    now = sgt(4, 14, 50);
    expect(await reminders().run(), 'reminders: sent 1');
  });

  test('calendar and Session defaults; the toggles are preferences', () async {
    await device(prefs: {
      ReminderSettings.calendarsKey: {'work': ['15m']},
      ReminderSettings.sessionsKey: ['5m'],
    });
    await node(event('Sync', sgt(4, 14, 35), cal: 'work'));
    await node(event('Quiet', sgt(4, 14, 35), cal: 'work', reminders: []));
    await node(PlanNode(id: 's1', kind: NodeKind.session, title: 'Deep work', startAt: sgt(4, 14, 25)));
    expect(await reminders().run(), 'reminders: sent 2');
    expect(data().map((d) => d['title']), unorderedEquals(['Sync', 'Deep work']));
    sent.clear();
    await db.set('users/u1/notifyPrefs/tucson', {'events': false}, mask: ['events']);
    await node(event('Off', sgt(4, 14, 30), reminders: ['10m']));
    expect(await reminders().run(), 'reminders: sent 0');
  });

  test('deadlines: 09:00 SGT on the day and the day before by default; overridable to none', () async {
    await device();
    now = sgt(4, 8, 30); // the sweep before asks for a tick at 09:00
    await node(PlanNode(id: 'd1', kind: NodeKind.task, title: 'File taxes', dueAt: sgt(4, 0)));
    await node(PlanNode(id: 'd2', kind: NodeKind.task, title: 'Send deck', dueAt: sgt(5, 17)));
    await node(PlanNode(id: 'd3', kind: NodeKind.task, title: 'Done', dueAt: sgt(4, 0), status: NodeStatus.done));
    await node(PlanNode(id: 'd4', kind: NodeKind.task, title: 'Far', dueAt: sgt(8, 0)));
    await node(PlanNode(id: 'd5', kind: NodeKind.task, title: 'Muted', dueAt: sgt(5, 0), reminders: const []));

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
