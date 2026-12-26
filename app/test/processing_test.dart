import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plan_core/plan_core.dart';
import 'package:tucson_app/data/prefs.dart';
import 'package:tucson_app/data/providers.dart';
import 'package:tucson_app/ui/app.dart';
import 'package:tucson_app/ui/workspace.dart';

import 'canvas_test.dart' show docs, pumpWorkspace, settle, unmount;
import 'support/fake_calendar.dart';

final now = DateTime.now();
DateTime tomorrow(int h, [int m = 0]) => DateTime(now.year, now.month, now.day + 1, h, m);

Future<void> put(FakeFirebaseFirestore db, String id, NodeKind kind, String title, {String? under, Map<String, Object?> more = const {}}) async {
  final fields = PlanNode(id: id, kind: kind, title: title, createdAt: now, updatedAt: now).toFields();
  await db.collection(PlanCollections.nodes).doc(id).set({...fields, ...more}.map((k, v) => MapEntry(k, v is DateTime ? Timestamp.fromDate(v) : v)));
  if (under != null) {
    await db.collection(PlanCollections.links).doc('$under-$id').set({
      ...PlanLink(id: '', from: under, to: id, kind: LinkKind.breakdown, createdAt: now, updatedAt: now).toFields(),
      'createdAt': Timestamp.fromDate(now), 'updatedAt': Timestamp.fromDate(now),
    });
  }
}

/// A goal with a project, a milestone and a task that add up, and a Schedule.
Future<void> plan(FakeFirebaseFirestore db) async {
  await db.collection(PlanCollections.canvases).doc('s').set({'name': 'Schedule', 'kind': 'timescale', 'order': 1, 'showAllTimed': true, 'vertical': false});
  await put(db, 'g', NodeKind.goal, 'Goal');
  await put(db, 'p', NodeKind.project, 'Atlas', under: 'g');
  await put(db, 'm', NodeKind.milestone, 'Atlas launch', under: 'p');
  await put(db, 'd', NodeKind.deliverable, 'Atlas site', under: 'm');
  await put(db, 't', NodeKind.task, 'Atlas landing page', under: 'd');
  await put(db, 'done', NodeKind.session, 'First draft', under: 't', more: {'status': 'done'});
}

Future<void> open(WidgetTester tester, {bool scheduling = false}) async {
  await tester.tap(find.byKey(const ValueKey('bar-processing')));
  await settle(tester);
  await tester.tap(find.byKey(ValueKey(scheduling ? 'to-scheduling' : 'processing-tab-questions')));
  await settle(tester);
}

void main() {
  setUp(() {
    Prefs.set('processing', 'false');
    Prefs.set('scheduling', 'false');
  });

  testWidgets('an Event that is work: one tap makes it a Session of its Task, with its time', (tester) async {
    final db = await pumpWorkspace(tester, seed: (db) async {
      await plan(db);
      await put(db, 'e', NodeKind.event, 'Atlas landing page', more: {'startAt': tomorrow(10), 'endAt': tomorrow(12)});
    });
    await open(tester);
    expect(find.textContaining('Event or work?'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('processing-accept-e')));
    await settle(tester);
    final e = (await docs(db, PlanCollections.nodes)).firstWhere((n) => n['id'] == 'e');
    expect(e['kind'], 'session');
    expect((e['startAt'] as Timestamp).toDate(), tomorrow(10));
    expect((await docs(db, PlanCollections.links)).any((l) => l['from'] == 't' && l['to'] == 'e'), isTrue);
    expect(find.text('Questions'), findsOneWidget); // none left
    await unmount(tester);
  });

  testWidgets('"It really is an event" is remembered and not asked again', (tester) async {
    final db = await pumpWorkspace(tester, seed: (db) async {
      await plan(db);
      await put(db, 'e', NodeKind.event, 'Atlas landing page', more: {'startAt': tomorrow(10), 'endAt': tomorrow(12)});
      await put(db, 'e2', NodeKind.event, 'Atlas landing page', more: {'startAt': tomorrow(15), 'endAt': tomorrow(16)});
    });
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('processing-more-e')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('It really is an event'));
    await tester.pumpAndSettle();
    expect((await docs(db, PlanCollections.answers)).single['answer'], 'It really is an event');
    expect(find.byKey(const ValueKey('processing-e')), findsNothing);
    expect(find.byKey(const ValueKey('processing-e2')), findsNothing);
    await unmount(tester);
  });

  testWidgets('a Task without a parent: choose one, and undo', (tester) async {
    final db = await pumpWorkspace(tester, seed: (db) async {
      await plan(db);
      await put(db, 'lone', NodeKind.task, 'Sort the archive');
      await put(db, 'ls', NodeKind.session, 'Sort', under: 'lone', more: {'status': 'done'});
    });
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('processing-more-lone')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Move under…'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('parent-p')), findsNothing); // a project is a level too high
    await tester.tap(find.byKey(const ValueKey('parent-m')));
    await tester.pumpAndSettle();
    expect((await docs(db, PlanCollections.links)).any((l) => l['from'] == 'm' && l['to'] == 'lone' && l['kind'] == 'breakdown'), isTrue);
    expect(find.byKey(const ValueKey('processing-lone')), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect((await docs(db, PlanCollections.links)).any((l) => l['to'] == 'lone'), isFalse);
    await unmount(tester);
  });

  testWidgets('a row dragged onto the timescale is scheduled there; its card dropped back on the list comes off', (tester) async {
    final calendar = FakeCalendar();
    final db = await pumpWorkspace(tester, calendar: calendar, seed: (db) async {
      await plan(db);
      await put(db, 's1', NodeKind.session, 'Write the copy', under: 't', more: {'estMinutes': 90});
      await db.collection(PlanCollections.processing).doc('s1').set({
        ...ProcessingItem(nodeId: 's1', reason: ProcessingReason.unscheduled, createdAt: now).toFields(), 'createdAt': Timestamp.fromDate(now),
      });
    });
    await open(tester, scheduling: true);
    final g = await tester.startGesture(tester.getCenter(find.text('Write the copy').last), kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(30, 10));
    await tester.pump();
    await g.moveTo(const Offset(900, 450));
    await tester.pump();
    await g.up();
    await settle(tester);
    Future<Map<String, dynamic>> s1() async => (await docs(db, PlanCollections.nodes)).firstWhere((n) => n['id'] == 's1');
    final at = await s1();
    expect(at['startAt'], isNotNull);
    expect((at['endAt'] as Timestamp).toDate().difference((at['startAt'] as Timestamp).toDate()), const Duration(minutes: 90));
    expect(find.byKey(const ValueKey('processing-s1')), findsNothing);

    expect(calendar.writes.single, startsWith('POST')); // and in Google Calendar

    // Back: the card dropped on the panel.
    final g2 = await tester.startGesture(tester.getCenter(find.text('Write the copy').first), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 20));
    await g2.moveBy(const Offset(-20, 0));
    await tester.pump();
    await g2.moveTo(tester.getCenter(find.byKey(processingDropKeys[0])));
    await tester.pump();
    await g2.up();
    await settle(tester);
    expect((await s1())['startAt'], isNull);
    expect(calendar.writes.last, startsWith('DELETE'));
    expect(find.byKey(const ValueKey('processing-s1')), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('what waits for a time stands apart; a Task gets a Session first, and that the time', (tester) async {
    final calendar = FakeCalendar();
    final db = await pumpWorkspace(tester, calendar: calendar, seed: (db) async {
      await plan(db);
      await put(db, 't2', NodeKind.task, 'Send the letters', under: 'd', more: {'estMinutes': 45});
    });
    await open(tester, scheduling: true);
    final waiting = find.descendant(of: find.byKey(const ValueKey('scheduling-panel')), matching: find.text('Send the letters'));
    expect(waiting, findsNothing);
    await tester.tap(find.byKey(const ValueKey('processing-tab-questions')));
    await settle(tester);
    await tester.tap(find.byKey(const ValueKey('processing-accept-t2')));
    await settle(tester);
    final g = await tester.startGesture(tester.getCenter(waiting), kind: PointerDeviceKind.mouse);
    await g.moveBy(const Offset(30, 10));
    await tester.pump();
    await g.moveTo(const Offset(900, 450));
    await tester.pump();
    await g.up();
    await settle(tester);
    final nodes = await docs(db, PlanCollections.nodes);
    expect(nodes.firstWhere((n) => n['id'] == 't2')['startAt'], isNull);
    final s = nodes.singleWhere((n) => n['title'] == 'Send the letters' && n['kind'] == 'session');
    expect((s['endAt'] as Timestamp).toDate().difference((s['startAt'] as Timestamp).toDate()), const Duration(minutes: 45));
    expect((await docs(db, PlanCollections.links)).any((l) => l['from'] == 't2' && l['to'] == s['id'] && l['kind'] == 'breakdown'), isTrue);
    expect(calendar.writes.where((w) => w.startsWith('POST')), hasLength(1));
    // Taken off again: under its own heading, with no "fine as it is".
    ProviderScope.containerOf(tester.element(find.byType(Workspace))).read(selectionProvider.notifier).nodes({s['id'] as String});
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.keyU);
    await settle(tester);
    expect(find.textContaining(ProcessingReason.unscheduled.label), findsWidgets);
    expect(find.byKey(ValueKey('processing-done-${s['id']}')), findsNothing);
    await unmount(tester);
  });

  testWidgets('a Task with an estimate: one tap makes its Sessions, without a time', (tester) async {
    final db = await pumpWorkspace(tester, seed: (db) async {
      await plan(db);
      await put(db, 't2', NodeKind.task, 'Write the report', under: 'd', more: {'estMinutes': 200});
    });
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('processing-accept-t2')));
    await settle(tester);
    final made = [for (final n in await docs(db, PlanCollections.nodes)) if (n['kind'] == 'session' && n['id'] != 'done') n];
    expect([for (final n in made) n['estMinutes']], [100, 100]);
    expect(made.every((n) => n['startAt'] == null), isTrue);
    await unmount(tester);
  });

  testWidgets('snooze hides a row; ✓ on a finding means it is fine as it is', (tester) async {
    final db = await pumpWorkspace(tester, seed: (db) async {
      await plan(db);
      await put(db, 'l1', NodeKind.task, 'Sort the archive');
      await put(db, 'l2', NodeKind.task, 'Label the boxes');
      await put(db, 'l2s', NodeKind.session, 'Label', under: 'l2', more: {'status': 'done'});
    });
    await open(tester);
    await tester.tap(find.byKey(const ValueKey('processing-more-l1')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Snooze a week'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('processing-l1')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('processing-done-l2')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('processing-l2')), findsNothing);
    expect((await docs(db, PlanCollections.answers)).single['key'], PlanProcessing.fineKey(ProcessingReason.noParent, 'l2'));
    await unmount(tester);
  });

  testWidgets('a level that does not fit is refused, and the reason is shown', (tester) async {
    await pumpWorkspace(tester, seed: plan);
    final container = ProviderScope.containerOf(tester.element(find.byType(Workspace)));
    final (change, _) = container.read(editsProvider).createLink('t', 'g', kind: LinkKind.breakdown);
    final error = await container.read(historyProvider.notifier).apply(change);
    expect(error, isA<CascadeError>());
    await settle(tester);
    expect(find.textContaining('A Goal is at the top'), findsOneWidget);
    await unmount(tester);
  });

  testWidgets('a phone: the tray shows the count, a row can be accepted there', (tester) async {
    final db = await pumpWorkspace(tester, size: const Size(390, 844), seed: (db) async {
      await plan(db);
      await put(db, 'e', NodeKind.event, 'Atlas landing page', more: {'startAt': tomorrow(10), 'endAt': tomorrow(12)});
    });
    await tester.tap(find.byKey(const ValueKey('bar-processing')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('processing-tab-questions')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('processing-accept-e')));
    await tester.pumpAndSettle();
    expect((await docs(db, PlanCollections.nodes)).firstWhere((n) => n['id'] == 'e')['kind'], 'session');
    await unmount(tester);
  });

  testWidgets('a notification opens the list', (tester) async {
    await pumpWorkspace(tester, seed: plan);
    ProviderScope.containerOf(tester.element(find.byType(TucsonApp))).read(processingLinkProvider.notifier).set(true);
    await settle(tester);
    expect(find.byKey(const ValueKey('processing-panel')), findsOneWidget);
    expect(HardwareKeyboard.instance.logicalKeysPressed, isEmpty);
    await unmount(tester);
  });

  for (final size in const [Size(1400, 900), Size(390, 844)]) {
    testWidgets('a link opens its node, with a field or without; an unknown one says so (${size.width})', (tester) async {
      await pumpWorkspace(tester, size: size, seed: plan);
      final c = ProviderScope.containerOf(tester.element(find.byType(TucsonApp)));
      c.read(linkProvider.notifier).set('tucson:t.dueAt');
      await settle(tester);
      expect(c.read(selectionProvider).nodes, {'t'});
      expect(c.read(linkProvider), isNull);
      expect(find.textContaining('Atlas landing page'), findsWidgets, reason: 'it is opened, not only selected');
      for (final (link, says) in [('tucson:nope', 'There is no tucson:nope'), ('soc:abc', 'cannot be opened here')]) {
        ScaffoldMessenger.of(tester.element(find.byType(Workspace))).removeCurrentSnackBar();
        c.read(linkProvider.notifier).set(link);
        await settle(tester);
        expect(find.textContaining(says), findsOneWidget);
      }
      await unmount(tester);
    });
  }
}
