import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plan_core/plan_core.dart';
import 'package:tucson_app/data/prefs.dart';
import 'package:tucson_app/ui/canvas/node_card.dart';

import 'canvas_test.dart' show docs, pumpWorkspace, settle, unmount, doubleClick;
import 'processing_test.dart' show plan, put;
import 'support/fake_calendar.dart';

final now = DateTime.now();
DateTime soon(int minutes) {
  final t = DateTime(now.year, now.month, now.day, now.hour).add(Duration(minutes: 60 + minutes));
  return t;
}

Future<void> rollout(FakeFirebaseFirestore db, String id, String name, List<String> conditions, {String? set, List<String> omits = const []}) =>
    db.collection(PlanCollections.rollouts).doc(id).set({
      ...Rollout(id: id, name: name, conditions: conditions, set: set, omits: omits).toFields(),
    });

NodeCard card(WidgetTester tester, String id) => tester.widget<NodeCard>(find.byKey(ValueKey(id)));

// A drag right after a tap grabs elsewhere: at the same spot it is a double-click.
void main() {
  setUp(() {
    Prefs.set('rollouts', 'false');
    Prefs.set('rollout.focus', '');
    Prefs.set('processing', 'false');
  });

  Future<void> seed(FakeFirebaseFirestore db) async {
    await plan(db);
    await rollout(db, 'rain', 'Rain', ['it rains'], set: 'w', omits: ['run']);
    await rollout(db, 'dry', 'Dry', ['it stays dry'], set: 'w');
    await put(db, 'run', NodeKind.event, 'Run', more: {'startAt': soon(0), 'endAt': soon(120)});
    await put(db, 'gym', NodeKind.event, 'Gym', more: {'startAt': soon(0), 'endAt': soon(120), 'rollouts': ['rain'], 'calendarId': 'primary'});
    await put(db, 'swim', NodeKind.event, 'Swim', more: {'startAt': soon(180), 'endAt': soon(300), 'rollouts': ['dry'], 'calendarId': 'primary'});
  }

  testWidgets('all possibilities show, the possible ones with their precondition; one in focus shows alone with the Default', (tester) async {
    await pumpWorkspace(tester, seed: seed);
    expect(card(tester, 'gym').flags.condition, 'it rains');
    expect(card(tester, 'run').flags.condition, isNull);
    expect(find.descendant(of: find.byKey(const ValueKey('gym')), matching: find.text('if it rains')), findsOneWidget);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyW, character: 'w');
    await settle(tester);
    expect(find.byKey(const ValueKey('rollouts-panel')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('rollout-focus-rain')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('gym')), findsOneWidget);
    expect(find.byKey(const ValueKey('swim')), findsNothing);
    expect(find.byKey(const ValueKey('run')), findsNothing); // it leaves that out
    expect(find.text('Rollout: Rain'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('rollout-unfocus')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('swim')), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('it happened: its event goes into Google Calendar, its alternative leaves the schedule; undo restores both', (tester) async {
    final cal = FakeCalendar();
    final db = await pumpWorkspace(tester, seed: seed, calendar: cal);
    await tester.tap(find.byKey(const ValueKey('rollouts-button')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('rollout-take-rain')));
    await tester.pumpAndSettle();
    expect(cal.writes.single, startsWith('POST'));
    final all = {for (final r in await docs(db, PlanCollections.rollouts)) r['id']: r['status']};
    expect(all, {'rain': 'taken', 'dry': 'rejected'});
    final gym = (await docs(db, PlanCollections.nodes)).firstWhere((n) => n['id'] == 'gym');
    expect(gym['eventId'], isNotNull);
    expect(find.byKey(const ValueKey('swim')), findsNothing);
    expect(card(tester, 'gym').flags.condition, isNull);

    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(cal.writes.last, startsWith('DELETE'));
    expect({for (final r in await docs(db, PlanCollections.rollouts)) r['status']}, {'possible'});
    await unmount(tester);
  });

  testWidgets('a new Rollout from the panel; what is typed next goes in it, dashed and out of Google Calendar', (tester) async {
    final cal = FakeCalendar();
    final db = await pumpWorkspace(tester, seed: plan, calendar: cal);
    await tester.tap(find.byKey(const ValueKey('rollouts-button')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('rollout-new')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('rollout-name')), 'Leave');
    await tester.enterText(find.byKey(const ValueKey('rollout-conditions')), 'If leave is approved\nflights are cheap');
    await tester.tap(find.byKey(const ValueKey('rollout-save')));
    await tester.pumpAndSettle();
    final r = (await docs(db, PlanCollections.rollouts)).single;
    expect(r['conditions'], ['leave is approved', 'flights are cheap']);

    await doubleClick(tester, const Offset(900, 400));
    await tester.enterText(find.byType(TextField).last, 'Fly #event');
    await tester.pump();
    // The focused one is picked already; Default is one click away, and the editor stays.
    await tester.tap(find.byKey(const ValueKey('new-rollout-default')), kind: PointerDeviceKind.mouse);
    await tester.pump();
    await tester.tap(find.byKey(ValueKey('new-rollout-${r['id']}')), kind: PointerDeviceKind.mouse);
    await tester.pump();
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    final fly = (await docs(db, PlanCollections.nodes)).firstWhere((n) => n['title'] == 'Fly');
    expect(fly['rollouts'], [r['id']]);
    expect((fly['eventId'], fly['calendarId']), (null, 'primary'));
    expect(cal.writes, isEmpty);
    expect(card(tester, fly['id'] as String).flags.condition, 'leave is approved and flights are cheap');
    await unmount(tester);
  });

  testWidgets('the inspector moves an Event into a Rollout: it leaves Google Calendar, and moves like any other', (tester) async {
    final start = soon(0);
    final cal = FakeCalendar()..add('e1', start, start.add(const Duration(hours: 2)));
    final db = await pumpWorkspace(tester, calendar: cal, seed: (db) async {
      await plan(db);
      await rollout(db, 'rain', 'Rain', ['it rains']);
      await put(db, 'x', NodeKind.event, 'Standup', more: {'startAt': start, 'endAt': start.add(const Duration(hours: 2)), 'source': 'calendar', 'calendarId': 'primary', 'eventId': 'e1'});
    });
    await tester.tapAt(tester.getCenter(find.byKey(const ValueKey('x'))));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('rollout-choice-rain')));
    await tester.pumpAndSettle();
    expect(cal.writes, ['DELETE e1']);
    Future<Map<String, dynamic>> x() async => (await docs(db, PlanCollections.nodes)).firstWhere((n) => n['id'] == 'x');
    expect((await x())['rollouts'], ['rain']);
    expect(((await x())['eventId'], (await x())['calendarId']), (null, 'primary'));
    // A drag moves it, in the plan only.
    final g = await tester.startGesture(tester.getCenter(find.byKey(const ValueKey('x'))) + const Offset(12, 0), kind: PointerDeviceKind.mouse);
    for (var i = 0; i < 4; i++) {
      await g.moveBy(const Offset(15, 0));
      await tester.pump();
    }
    await g.up();
    await tester.pumpAndSettle();
    expect(((await x())['startAt'] as Timestamp).toDate().isAfter(start), isTrue);
    expect(cal.writes, ['DELETE e1']);
    await unmount(tester);
  });

  testWidgets('a Default event changed in one Rollout only: the original stays, a copy stands in for it there', (tester) async {
    final db = await pumpWorkspace(tester, seed: (db) async {
      await plan(db);
      await rollout(db, 'rain', 'Rain', ['it rains']);
      await put(db, 'run', NodeKind.event, 'Run', more: {'startAt': soon(0), 'endAt': soon(120)});
    });
    await tester.tapAt(tester.getCenter(find.byKey(const ValueKey('run'))));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('rollout-exception')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Different in "Rain"'));
    await tester.pumpAndSettle();
    final runs = [for (final n in await docs(db, PlanCollections.nodes)) if (n['title'] == 'Run') n['rollouts']];
    expect(runs, hasLength(2));
    expect(runs, contains(equals(['rain'])));
    expect((await docs(db, PlanCollections.rollouts)).single['omits'], ['run']);
    await unmount(tester);
  });

  testWidgets('a phone: a new Event can go in a Rollout, and the list opens', (tester) async {
    final cal = FakeCalendar();
    final db = await pumpWorkspace(tester, size: const Size(390, 844), seed: seed, calendar: cal);
    await tester.tap(find.byKey(const ValueKey('phone-add-event')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('event-title')), 'Cinema');
    await tester.tap(find.byKey(const ValueKey('event-rollout')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('rollout-choice-rain')));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('event-rollout-ok')));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byKey(const ValueKey('event-save')));
    await tester.tap(find.byKey(const ValueKey('event-save')));
    await tester.pumpAndSettle();
    expect((await docs(db, PlanCollections.nodes)).firstWhere((n) => n['title'] == 'Cinema')['rollouts'], ['rain']);
    expect(cal.writes, isEmpty);
    await tester.tap(find.byKey(const ValueKey('phone-rollouts')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rollout-dry')), findsOneWidget);
    await unmount(tester);
  });
}
