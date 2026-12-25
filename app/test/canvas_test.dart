import 'package:cloud_firestore/cloud_firestore.dart' show Timestamp;
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plan_core/plan_core.dart';
import 'package:tucson_app/data/providers.dart';
import 'package:tucson_app/ui/app.dart';
import 'package:tucson_app/ui/canvas/node_card.dart';
import 'package:tucson_app/data/prefs.dart';
import 'package:tucson_app/ui/canvas/painters.dart';
import 'package:tucson_app/ui/canvas/plan_canvas.dart';
import 'package:tucson_app/ui/overlays/floating.dart';
import 'package:tucson_app/ui/phone/phone_edit.dart';
import 'package:tucson_app/ui/theme.dart' show kindColor;
import 'package:tucson_app/ui/overlays/chat.dart';
import 'package:tucson_app/ui/workspace.dart';
import 'package:ui_mesh/ui_mesh.dart';

import 'support/fake_calendar.dart';

Future<FakeFirebaseFirestore> pumpWorkspace(WidgetTester tester,
    {Size size = const Size(1400, 900), Future<void> Function(FakeFirebaseFirestore db)? seed, FakeCalendar? calendar, String? uid}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = FakeFirebaseFirestore();
  await seed?.call(db);
  await tester.pumpWidget(ProviderScope(
    overrides: [
      firestoreProvider.overrideWithValue(db),
      ...tucsonChatOverrides,
      if (calendar != null) calendarClientProvider.overrideWithValue(calendar.client()),
      if (uid != null) uidProvider.overrideWithValue(uid),
    ],
    child: const TucsonApp(home: Workspace()),
  ));
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
  return db;
}

Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 30));
  }
}

Future<void> doubleClick(WidgetTester tester, Offset at) async {
  await tester.tapAt(at, kind: PointerDeviceKind.mouse);
  await tester.pump(const Duration(milliseconds: 40));
  await tester.tapAt(at, kind: PointerDeviceKind.mouse);
  await settle(tester);
}

Future<List<Map<String, dynamic>>> docs(FakeFirebaseFirestore db, String c) async =>
    [for (final d in (await db.collection(c).get()).docs) {'id': d.id, ...d.data()}];

Future<void> unmount(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  // Panels a test left open would cover the next one's cards.
  setUp(() {
    for (final panel in const ['uso', 'processing', 'rollouts', 'contexts']) {
      Prefs.set(panel, 'false');
    }
  });
  testWidgets('a new plan gets a Flow and a Timescale canvas and shows how to start', (tester) async {
    final db = await pumpWorkspace(tester);
    final canvases = await docs(db, PlanCollections.canvases);
    expect(canvases.map((c) => (c['name'], c['kind'])).toSet(), {('Plan', 'flow'), ('Schedule', 'timescale')});
    expect(find.text('No plan yet'), findsOneWidget);
    expect(find.byTooltip('Saved'), findsOneWidget);
    // The one VA theme: dark, ink canvas, Cairo.
    final theme = Theme.of(tester.element(find.byTooltip('Saved')));
    expect(theme.brightness, Brightness.dark);
    expect(theme.scaffoldBackgroundColor, VaColors.canvas);
    expect(theme.textTheme.bodyMedium!.fontFamily, VaType.family);
    await unmount(tester);
  });

  testWidgets('double-click, type with tokens, Tab for a child, Enter: nodes and a breakdown link', (tester) async {
    final db = await pumpWorkspace(tester);
    await doubleClick(tester, const Offset(300, 300));
    expect(find.byType(TextField), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Launch TUCSON #goal !!');
    await tester.pump();
    expect(find.text('Goal'), findsOneWidget); // the live preview
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await settle(tester);
    // The same editor stays, cleared and focused, for the child.
    expect(find.byType(TextField), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Build the app');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);

    final nodes = await docs(db, PlanCollections.nodes);
    expect(nodes.map((n) => (n['title'], n['kind'], n['priority'])).toSet(),
        {('Launch TUCSON', 'goal', 2), ('Build the app', 'subgoal', 0)});
    final links = await docs(db, PlanCollections.links);
    expect(links.single['kind'], 'breakdown');
    expect((await docs(db, PlanCollections.placements)).length, 2);
    expect(find.text('Launch TUCSON'), findsWidgets);
    expect(find.text('Build the app'), findsWidgets);

    // Keyboard on the selection: D marks it done; ⌘Z undoes it.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
    await settle(tester);
    expect((await docs(db, PlanCollections.nodes)).firstWhere((n) => n['title'] == 'Build the app')['status'], 'done');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await settle(tester);
    expect((await docs(db, PlanCollections.nodes)).firstWhere((n) => n['title'] == 'Build the app')['status'], 'planned');

    // Delete removes the node and its link.
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await settle(tester);
    expect((await docs(db, PlanCollections.nodes)).single['title'], 'Launch TUCSON');
    expect(await docs(db, PlanCollections.links), isEmpty);
    await unmount(tester);
  });

  testWidgets('Escape cancels an empty editor without creating anything', (tester) async {
    final db = await pumpWorkspace(tester);
    await doubleClick(tester, const Offset(500, 400));
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.byType(TextField), findsNothing);
    expect(await docs(db, PlanCollections.nodes), isEmpty);
    await unmount(tester);
  });

  testWidgets('a phone gets the read-only layout: no editing', (tester) async {
    final db = await pumpWorkspace(tester, size: const Size(390, 844));
    expect(find.text('Read-only on a phone'), findsOneWidget);
    await doubleClick(tester, const Offset(200, 400));
    expect(find.byType(TextField), findsNothing);
    expect(await docs(db, PlanCollections.nodes), isEmpty);
    await unmount(tester);
  });

  /// One Flow canvas with one node on it, centred on screen once fitted.
  Future<void> Function(FakeFirebaseFirestore) oneNode(PlanNode node) => (db) async {
    await db.collection(PlanCollections.canvases).doc('k').set(const PlanCanvas(id: 'k', name: 'Plan', kind: CanvasKind.flow).toFields());
    await db.collection(PlanCollections.nodes).doc(node.id).set(node.toFields());
    await db.collection(PlanCollections.placements).doc('k__${node.id}')
        .set(Placement(canvasId: 'k', nodeId: node.id, x: 0, y: 0).toFields());
  };

  Future<void> selectCentre(WidgetTester tester) async {
    await tester.pump(const Duration(milliseconds: 500)); // the fit animation
    await tester.tapAt(const Offset(700, 450), kind: PointerDeviceKind.mouse);
    await settle(tester);
  }

  testWidgets('split view: ⌘\\ opens a second pane; the clicked pane takes the focus and its edits; one undo stack; divider, kept, stacked when narrow, × closes', (tester) async {
    void forget() {
      Prefs.set('split', '');
      Prefs.set('canvas', '');
    }
    forget();
    addTearDown(forget);
    Future<void> seed(FakeFirebaseFirestore db) async {
      await db.collection(PlanCollections.canvases).doc('a').set(const PlanCanvas(id: 'a', name: 'Alpha', kind: CanvasKind.flow, order: 1).toFields());
      await db.collection(PlanCollections.canvases).doc('b').set(const PlanCanvas(id: 'b', name: 'Beta', kind: CanvasKind.flow, order: 2).toFields());
    }
    Future<void> cmd(LogicalKeyboardKey k) async {
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(k);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await settle(tester);
    }
    Future<void> make(Offset at, String title) async {
      await doubleClick(tester, at);
      await tester.enterText(find.byType(TextField), title);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
    }

    var db = await pumpWorkspace(tester, seed: seed);
    await tester.pump(const Duration(milliseconds: 500));
    await cmd(LogicalKeyboardKey.backslash);
    expect(find.byType(PlanCanvasView), findsNWidgets(2));
    expect(Prefs.get('split'), startsWith('b|'));
    expect(find.byKey(const ValueKey('pane-0-focused')), findsOneWidget);

    // Click into the right pane: it has the focus, and what is made there lands on its canvas.
    await make(const Offset(1050, 450), 'In Beta');
    expect(find.byKey(const ValueKey('pane-1-focused')), findsOneWidget);
    final container = ProviderScope.containerOf(tester.element(find.byType(Workspace)));
    expect(container.read(activeCanvasProvider), 'b');
    await make(const Offset(350, 450), 'In Alpha');
    expect(find.byKey(const ValueKey('pane-0-focused')), findsOneWidget);
    final placed = {for (final pl in await docs(db, PlanCollections.placements)) pl['canvasId']};
    expect(placed, {'a', 'b'});
    // One plan-wide undo stack: ⌘Z here takes back both, newest first.
    await cmd(LogicalKeyboardKey.keyZ);
    await cmd(LogicalKeyboardKey.keyZ);
    expect(await docs(db, PlanCollections.nodes), isEmpty);

    // The divider: dragged, kept.
    await tester.timedDrag(find.byKey(const ValueKey('split-divider')), const Offset(-280, 0), const Duration(milliseconds: 300));
    await settle(tester);
    final ratio = double.parse(Prefs.get('split')!.split('|')[1]);
    expect(ratio, closeTo(0.3, 0.02));

    // Kept across a reload.
    await unmount(tester);
    db = await pumpWorkspace(tester, seed: seed);
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.byType(PlanCanvasView), findsNWidgets(2));

    // Narrow: stacked.
    tester.view.physicalSize = const Size(1000, 800);
    await settle(tester);
    final top = tester.getRect(find.byKey(const ValueKey('pane-bar-0'))), bottom = tester.getRect(find.byKey(const ValueKey('pane-bar-1')));
    expect(bottom.top > top.bottom + 100 && (bottom.center.dx - top.center.dx).abs() < 1, isTrue, reason: '$top $bottom');
    tester.view.physicalSize = const Size(1400, 900);
    await settle(tester);

    // × closes a pane: one canvas again.
    await tester.tap(find.byKey(const ValueKey('pane-close-1')));
    await settle(tester);
    expect(find.byType(PlanCanvasView), findsOneWidget);
    expect(Prefs.get('split'), '');
    await unmount(tester);
  });

  testWidgets('split view: the same canvas in both panes, each with its own view', (tester) async {
    Prefs.set('split', 'k|0.5|0');
    Prefs.set('canvas', 'k');
    addTearDown(() {
      Prefs.set('split', '');
      Prefs.set('canvas', '');
      Prefs.set('split.view.k', '');
    });
    await pumpWorkspace(tester, seed: oneNode(const PlanNode(id: 'p', kind: NodeKind.project, title: 'Launch')));
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.byType(PlanCanvasView), findsNWidgets(2));
    expect(find.text('Launch'), findsNWidgets(2));
    final states = tester.stateList<PlanCanvasState>(find.byType(PlanCanvasView)).toList();
    final before = states[0].view.pan, right = states[1].view.pan;
    await tester.timedDragFrom(const Offset(1050, 700), const Offset(-120, -80), const Duration(milliseconds: 300), buttons: kMiddleMouseButton);
    await tester.pump(const Duration(milliseconds: 900)); // saved after 0.7 s
    expect(states[1].view.pan, isNot(right)); // the right pane panned…
    expect(states[0].view.pan, before); // …the left one, its own view, did not
    expect(Prefs.get('split.view.k'), isNotNull);
    await unmount(tester);
  });

  testWidgets('floating panels: dragged by the header (not the canvas), kept, clamped into the window, snapped to an edge, docked by double-click', (tester) async {
    addTearDown(() => resetPanels(const ['notifications', 'chat', 'inspector', 'palette']));
    await pumpWorkspace(tester, seed: oneNode(const PlanNode(id: 'p', kind: NodeKind.project, title: 'Launch')));
    await selectCentre(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyB);
    await settle(tester);
    final panel = find.byKey(const ValueKey('notifications-panel'));
    final docked = tester.getTopLeft(panel);
    final canvas = tester.state<PlanCanvasState>(find.byType(PlanCanvasView));
    final pan = canvas.view.pan;
    await tester.timedDragFrom(tester.getCenter(find.descendant(of: panel, matching: find.text('Notifications'))), const Offset(300, 200), const Duration(milliseconds: 300));
    await settle(tester);
    expect(tester.getTopLeft(panel), docked + const Offset(300, 200));
    expect(canvas.view.pan, pan); // the canvas underneath stays put
    expect(Prefs.get('panel.notifications'), '${(docked.dx + 300).toStringAsFixed(1)},${(docked.dy + 200).toStringAsFixed(1)}');

    // A smaller window: still wholly inside it.
    tester.view.physicalSize = const Size(800, 600);
    await settle(tester);
    final r = tester.getRect(panel);
    expect(r.right <= 800 && r.bottom <= 600 && r.left >= 0 && r.top >= 0, isTrue, reason: '$r');
    tester.view.physicalSize = const Size(1400, 900);
    await settle(tester);

    // Near the left edge: snapped to the margin.
    final at = tester.getRect(panel);
    await tester.timedDragFrom(tester.getCenter(find.descendant(of: panel, matching: find.text('Notifications'))), Offset(20 - at.left, 0), const Duration(milliseconds: 300));
    await settle(tester);
    expect(tester.getRect(panel).left, FloatingPanel.margin);

    // Double-click the grip: docked again (and forgotten).
    final grip = find.descendant(of: panel, matching: find.byKey(const ValueKey('panel-grip')));
    await tester.tap(grip, kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 40));
    await tester.tap(grip, kind: PointerDeviceKind.mouse);
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.getTopLeft(panel), docked);
    expect(Prefs.get('panel.notifications'), '');
    ProviderScope.containerOf(tester.element(find.byType(Workspace))).read(notificationsOpenProvider.notifier).set(false);
    await unmount(tester);
  });

  testWidgets('the Standing Order: O opens it; dragging a row reorders its project (sequence); pin moves a node to the pinboard', (tester) async {
    final db = await pumpWorkspace(tester, seed: (db) async {
      await oneNode(const PlanNode(id: 'p', kind: NodeKind.project, title: 'Launch', priority: 2))(db);
      for (final (id, title) in [('a', 'Write copy'), ('b', 'Record demo')]) {
        await db.collection(PlanCollections.nodes).doc(id).set(PlanNode(id: id, kind: NodeKind.task, title: title).toFields());
        await db.collection(PlanCollections.links).doc('l$id').set(PlanLink(id: 'l$id', from: 'p', to: id, kind: LinkKind.breakdown).toFields());
      }
      await db.collection(PlanCollections.nodes).doc('s').set(const PlanNode(id: 's', kind: NodeKind.task, title: 'Inbox zero', area: Areas.admin, estMinutes: 30).toFields());
    });
    await selectCentre(tester); // focuses the canvas
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await settle(tester);
    expect(find.byKey(const ValueKey('uso-panel')), findsOneWidget);
    for (final t in ['project:p', 'area:admin']) {
      expect(find.byKey(ValueKey('uso-column-$t')), findsOneWidget);
    }
    final a = tester.getTopLeft(find.byKey(const ValueKey('uso-a'))).dy, b = tester.getTopLeft(find.byKey(const ValueKey('uso-b'))).dy;
    expect(a < b, isTrue); // by age, unsequenced
    // Drag "Record demo" above "Write copy".
    final to = tester.getTopLeft(find.byKey(const ValueKey('uso-a'))) + const Offset(60, 3);
    final g = await tester.startGesture(tester.getCenter(find.descendant(of: find.byKey(const ValueKey('uso-panel')), matching: find.text('Record demo'))), kind: PointerDeviceKind.mouse);
    await tester.pump(const Duration(milliseconds: 50));
    for (var i = 0; i < 3; i++) {
      await g.moveTo(to + Offset(0, 2.0 - i));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await g.up();
    await settle(tester);
    final nodes = {for (final d in await docs(db, PlanCollections.nodes)) d['id']: d};
    expect(nodes['b']!['sequence'], 1);
    expect(nodes['a']!['sequence'], 2);
    // Pin the Task: it heads the panel.
    await tester.tap(find.byKey(const ValueKey('uso-more-s')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('uso-pin-s')));
    await tester.pumpAndSettle();
    await settle(tester);
    expect((await docs(db, PlanCollections.nodes)).firstWhere((d) => d['id'] == 's')['pin'], 1);
    expect(find.byKey(const ValueKey('uso-column-pins')), findsOneWidget);
    // ⌘Z unpins.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await settle(tester);
    expect((await docs(db, PlanCollections.nodes)).firstWhere((d) => d['id'] == 's').containsKey('pin'), isFalse);
    await unmount(tester);
  });

  testWidgets('the inspector sets a Session\'s estimate, repetition and context block', (tester) async {
    final db = await pumpWorkspace(tester, seed: oneNode(const PlanNode(id: 's', kind: NodeKind.session, title: 'Deep work')));
    await selectCentre(tester);
    expect(find.byKey(const ValueKey('planning')), findsOneWidget);
    Future<void> enter(String key, String text) async {
      final f = find.descendant(of: find.byKey(ValueKey(key)), matching: find.byType(TextField));
      await tester.ensureVisible(f);
      await settle(tester);
      await tester.tap(f);
      await settle(tester);
      await tester.enterText(f, text);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
    }
    Future<Map<String, dynamic>> node() async => (await docs(db, PlanCollections.nodes)).single;
    await enter('estimate', '1h30m');
    expect((await node())['estMinutes'], 90);
    await enter('context-block', 'peak');
    expect((await node())['context'], {'block': 'peak'});
    await enter('recurrence', 'weekdays');
    expect((await node())['recurrence'], 'weekdays');
    await enter('recurrence', 'sometimes'); // refused
    expect((await node())['recurrence'], 'weekdays');
    expect(find.textContaining('recurrence: daily'), findsOneWidget);
    await unmount(tester);
  });

  test('typed times are read leniently', () {
    String? f(String s) => switch (parseClock(s)) { (:final hour, :final minute)? => '$hour:$minute', null => null };
    expect([for (final x in ['930', '0930', '9:30', '9.30', '21:30', '2130', '9', '21', '9p', '9pm', '9:30pm', '12a', '12p', '12:15 am']) f(x)],
        ['9:30', '9:30', '9:30', '9:30', '21:30', '21:30', '9:0', '21:0', '21:0', '21:0', '21:30', '0:0', '12:0', '0:15']);
    expect([for (final x in ['', '24:00', '9:7', '960', '13p', 'abc', '12345', '0a']) f(x)], everyElement(isNull));
  });

  group('phone (390×844): Events', () {
    final now = DateTime.now();
    final t = DateTime(now.year, now.month, now.day, now.hour).add(const Duration(hours: 1));
    FakeCalendar calendar() => FakeCalendar()..add('1', t, t.add(const Duration(hours: 1)), extra: {'summary': 'Standup'});
    Future<void> Function(FakeFirebaseFirestore) seed() => (db) async {
      await db.collection(PlanCollections.canvases).doc('t')
          .set(const PlanCanvas(id: 't', name: 'Schedule', kind: CanvasKind.timescale, pxPerHour: 60, showAllTimed: true).toFields());
      await db.collection(PlanCollections.nodes).doc('gcal_x_1').set(PlanNode(
        id: 'gcal_x_1', kind: NodeKind.event, title: 'Standup', source: NodeSources.calendar, calendarId: 'primary',
        eventId: '1', startAt: t, endAt: t.add(const Duration(hours: 1)),
      ).toFields());
    };
    Future<void> wait(WidgetTester tester, [int n = 12]) async {
      for (var i = 0; i < n; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }
    Future<FakeFirebaseFirestore> phone(WidgetTester tester, FakeCalendar cal) async {
      final db = await pumpWorkspace(tester, size: const Size(390, 844), seed: seed(), calendar: cal);
      await tester.pump(const Duration(milliseconds: 600)); // it frames itself
      return db;
    }
    DateTime at(Map<String, dynamic> n, String f) => (n[f] as dynamic).toDate() as DateTime;
    Future<void> hold(WidgetTester tester, Offset from, Offset by) async {
      final g = await tester.startGesture(from, kind: PointerDeviceKind.touch);
      await tester.pump(const Duration(milliseconds: 700)); // a long press
      for (var i = 1; i <= 8; i++) {
        await g.moveTo(from + by * (i / 8));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await wait(tester);
    }

    testWidgets('tap an Event: the sheet edits its title (in Google Calendar too)', (tester) async {
      final cal = calendar();
      final db = await phone(tester, cal);
      expect(find.text('Hold, then drag to add or move an event'), findsOneWidget);
      await tester.tap(find.text('Standup'));
      await wait(tester);
      expect(find.byKey(const ValueKey('phone-event-sheet')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('event-title')), 'Daily sync');
      await tester.tap(find.byKey(const ValueKey('event-save')));
      await wait(tester);
      expect(find.byKey(const ValueKey('phone-event-sheet')), findsNothing);
      expect(cal.events['primary']!['1']!['summary'], 'Daily sync');
      expect((await docs(db, PlanCollections.nodes)).single['title'], 'Daily sync');
      await unmount(tester);
    });

    testWidgets('the sheet shows Reminders as one line; tapping it opens the editor, a quick chip saves', (tester) async {
      final cal = calendar();
      final db = await phone(tester, cal);
      await tester.tap(find.text('Standup'));
      await wait(tester);
      final row = find.byKey(const ValueKey('sheet-reminders'));
      expect(row, findsOneWidget);
      expect(find.descendant(of: row, matching: find.text('None')), findsOneWidget);
      expect(find.byKey(const ValueKey('node-reminders')), findsNothing);
      await tester.ensureVisible(row);
      await tester.tap(row);
      await wait(tester);
      await tester.ensureVisible(find.byKey(const ValueKey('node-rem-quick-10')));
      await tester.tap(find.byKey(const ValueKey('node-rem-quick-10')));
      await wait(tester);
      final n = (await docs(db, PlanCollections.nodes)).single;
      expect(n['reminders'], hasLength(1));
      expect(n['remindAt'], isNotNull);
      expect(find.descendant(of: row, matching: find.textContaining('Next ')), findsOneWidget);
      await unmount(tester);
    });

    testWidgets('delete from the sheet, then Undo on the snackbar: back in both', (tester) async {
      final cal = calendar();
      final db = await phone(tester, cal);
      await tester.tap(find.text('Standup'));
      await wait(tester);
      await tester.tap(find.byKey(const ValueKey('event-delete')));
      await wait(tester);
      expect(await docs(db, PlanCollections.nodes), isEmpty);
      expect(cal.events['primary']!['1']!['status'], 'cancelled');
      await tester.tap(find.text('Undo'));
      await wait(tester);
      expect(cal.events['primary']!['1']!['status'], 'confirmed');
      expect((await docs(db, PlanCollections.nodes)).single['title'], 'Standup');
      await unmount(tester);
    });

    testWidgets('Unschedule from the sheet: off the calendar, to be scheduled anew; T-Processing leads there', (tester) async {
      final cal = calendar();
      final db = await phone(tester, cal);
      await tester.tap(find.text('Standup'));
      await wait(tester);
      await tester.tap(find.byKey(const ValueKey('event-unschedule')));
      await wait(tester);
      expect(cal.events['primary']!['1']!['status'], 'cancelled');
      expect((await docs(db, PlanCollections.nodes)).single['startAt'], isNull);
      await tester.tap(find.byKey(const ValueKey('bar-processing')));
      await wait(tester);
      await tester.tap(find.byKey(const ValueKey('to-scheduling')));
      await wait(tester);
      expect(find.byKey(const ValueKey('processing-gcal_x_1')), findsOneWidget);
      await unmount(tester);
    });

    testWidgets('+ makes an Event at the next half hour, in the primary calendar', (tester) async {
      final cal = calendar();
      final db = await phone(tester, cal);
      await tester.tap(find.byKey(const ValueKey('phone-add-event')));
      await wait(tester);
      await tester.enterText(find.byKey(const ValueKey('event-title')), 'Swim');
      await tester.tap(find.byKey(const ValueKey('event-save')));
      await wait(tester);
      final n = (await docs(db, PlanCollections.nodes)).firstWhere((n) => n['title'] == 'Swim');
      final start = at(n, 'startAt');
      expect((n['kind'], n['calendarId'], start.minute % 30, at(n, 'endAt').difference(start)), ('event', 'primary', 0, const Duration(hours: 1)));
      expect(cal.events['primary']![n['eventId']]!['summary'], 'Swim');
      await unmount(tester);
    });

    testWidgets('hold on empty time, then drag: a new Event over that range', (tester) async {
      final cal = calendar();
      final db = await phone(tester, cal);
      final bar = tester.getRect(find.ancestor(of: find.text('Standup'), matching: find.byType(NodeCard)).first);
      await hold(tester, Offset(bar.left + 4, bar.bottom + 150), const Offset(60, 0)); // an hour along, below the bar
      expect(find.byKey(const ValueKey('phone-event-sheet')), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('event-title')), 'Run');
      await tester.tap(find.byKey(const ValueKey('event-save')));
      await wait(tester);
      final n = (await docs(db, PlanCollections.nodes)).firstWhere((n) => n['title'] == 'Run');
      expect(n['kind'], 'event');
      expect(at(n, 'endAt').isAfter(at(n, 'startAt')), isTrue);
      expect(cal.events['primary']![n['eventId']]!['summary'], 'Run');
      await unmount(tester);
    });

    String field(WidgetTester tester, String key) => tester.widget<TextField>(find.byKey(ValueKey(key))).controller!.text;
    String day(DateTime d) => const ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'][d.weekday - 1];

    testWidgets('typed times: start keeps the length, end changes it; bad input is flagged inline', (tester) async {
      final cal = calendar();
      final db = await phone(tester, cal);
      await tester.tap(find.text('Standup'));
      await wait(tester);
      expect(find.byType(Dialog), findsNothing);
      await tester.enterText(find.byKey(const ValueKey('event-start-time')), '25:99');
      await wait(tester, 2);
      expect(find.text("Can't read that time"), findsOneWidget);
      await tester.enterText(find.byKey(const ValueKey('event-start-time')), '2p');
      await wait(tester, 8); // the error fades out
      expect(find.text("Can't read that time"), findsNothing);
      expect(field(tester, 'event-end-time'), '15:00'); // an hour, kept
      await tester.enterText(find.byKey(const ValueKey('event-end-time')), '130');
      await wait(tester, 2);
      expect(find.text('Ends before it starts'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('event-save')));
      await wait(tester);
      expect(find.byKey(const ValueKey('phone-event-sheet')), findsOneWidget); // refused
      await tester.enterText(find.byKey(const ValueKey('event-end-time')), '1530');
      await wait(tester, 2);
      await tester.tap(find.byKey(const ValueKey('event-save')));
      await wait(tester);
      final n = (await docs(db, PlanCollections.nodes)).single;
      final d = DateTime(t.year, t.month, t.day);
      expect(((n['startAt'] as dynamic).toDate() as DateTime).toLocal(), d.add(const Duration(hours: 14)));
      expect(((n['endAt'] as dynamic).toDate() as DateTime).toLocal(), d.add(const Duration(hours: 15, minutes: 30)));
      expect(cal.writes.where((w) => w.startsWith('PATCH')), isNotEmpty);
      await unmount(tester);
    });

    testWidgets('the day stepper moves the start a day, keeping the length', (tester) async {
      final cal = calendar();
      await phone(tester, cal);
      await tester.tap(find.text('Standup'));
      await wait(tester);
      final next = t.add(const Duration(days: 1));
      await tester.tap(find.byKey(const ValueKey('event-start-next')));
      await wait(tester, 2);
      expect(tester.widget<Text>(find.byKey(const ValueKey('event-start-date'))).data, startsWith('${day(next)} ${next.day} '));
      final end = t.add(const Duration(days: 1, hours: 1));
      expect(tester.widget<Text>(find.byKey(const ValueKey('event-end-date'))).data, startsWith('${day(end)} ${end.day} '));
      expect(field(tester, 'event-start-time'), '${t.hour.toString().padLeft(2, '0')}:00');
      await unmount(tester);
    });

    testWidgets('the open Event has grab handles: dragging the end resizes it live, written on release, one undo', (tester) async {
      final cal = calendar();
      final db = await phone(tester, cal);
      await tester.tap(find.text('Standup'));
      await wait(tester);
      final canvas = tester.state<PlanCanvasState>(find.byType(PlanCanvasView));
      final endHandle = tester.getTopLeft(find.byType(PlanCanvasView)) + canvas.phoneHandles()!.$2;
      final pxPerHour = tester.getRect(find.ancestor(of: find.text('Standup'), matching: find.byType(NodeCard)).first).width;
      final g = await tester.startGesture(endHandle, kind: PointerDeviceKind.touch);
      for (var i = 1; i <= 10; i++) {
        await g.moveTo(endHandle + Offset(pxPerHour * 2 * i / 10, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      final end = t.add(const Duration(hours: 3));
      expect(field(tester, 'event-end-time'), '${end.hour.toString().padLeft(2, '0')}:00'); // live, before release
      expect(cal.writes.where((w) => w.startsWith('PATCH')), isEmpty);
      await g.up();
      await wait(tester);
      var n = (await docs(db, PlanCollections.nodes)).single;
      expect((n['startAt'] as dynamic).toDate(), t);
      expect((n['endAt'] as dynamic).toDate(), end);
      expect(cal.events['primary']!['1']!['end']['dateTime'], end.toUtc().toIso8601String());
      expect(find.byKey(const ValueKey('phone-event-sheet')), findsOneWidget); // still open
      await ProviderScope.containerOf(tester.element(find.byType(PlanCanvasView))).read(historyProvider.notifier).undo();
      await wait(tester);
      n = (await docs(db, PlanCollections.nodes)).single;
      expect((n['endAt'] as dynamic).toDate(), t.add(const Duration(hours: 1)));
      expect(field(tester, 'event-end-time'), '${t.add(const Duration(hours: 1)).hour.toString().padLeft(2, '0')}:00');
      await unmount(tester);
    });

    testWidgets('a new Event (from +) shows a draft with handles; dragging one sets the sheet, writing nothing', (tester) async {
      final cal = calendar();
      final db = await phone(tester, cal);
      await tester.tap(find.byKey(const ValueKey('phone-add-event')));
      await wait(tester);
      final canvas = tester.state<PlanCanvasState>(find.byType(PlanCanvasView));
      final before = field(tester, 'event-end-time');
      final endHandle = tester.getTopLeft(find.byType(PlanCanvasView)) + canvas.phoneHandles()!.$2;
      final g = await tester.startGesture(endHandle, kind: PointerDeviceKind.touch);
      for (var i = 1; i <= 10; i++) {
        await g.moveTo(endHandle + Offset(8.0 * i, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await wait(tester);
      expect(field(tester, 'event-end-time'), isNot(before));
      expect(cal.writes, isEmpty);
      expect((await docs(db, PlanCollections.nodes)).length, 1);
      await unmount(tester);
    });

    testWidgets('hold an Event, then drag: it moves (in Google Calendar too)', (tester) async {
      final cal = calendar();
      final db = await phone(tester, cal);
      final bar = tester.getRect(find.ancestor(of: find.text('Standup'), matching: find.byType(NodeCard)).first);
      final pxPerHour = bar.width; // a 1 h bar
      await hold(tester, bar.center, Offset(pxPerHour * 2, 0));
      final n = (await docs(db, PlanCollections.nodes)).single;
      expect(at(n, 'startAt'), t.add(const Duration(hours: 2)));
      expect(cal.writes.where((w) => w.startsWith('PATCH')), isNotEmpty);
      expect(find.byKey(const ValueKey('phone-event-sheet')), findsNothing);
      await unmount(tester);
    });
  });

  testWidgets('a calendar event: renaming and deleting it write Google Calendar (⌘Z undoes both); the inspector shows its calendar', (tester) async {
    final t = DateTime(2026, 11, 19, 9);
    final cal = FakeCalendar()..add('1', t, t.add(const Duration(minutes: 30)), extra: {'summary': 'Standup'});
    final db = await pumpWorkspace(tester, calendar: cal, seed: oneNode(PlanNode(
      id: 'gcal_x_1', kind: NodeKind.event, title: 'Standup', source: NodeSources.calendar, calendarId: 'primary',
      eventId: '1', link: 'https://calendar.google.com/x', startAt: t, endAt: t.add(const Duration(minutes: 30)),
    )));
    await selectCentre(tester);
    expect(find.textContaining('In Google Calendar'), findsOneWidget);
    expect(find.byKey(const ValueKey('calendar-picker')), findsOneWidget);
    expect(find.text('Schedule with TUCSON'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter); // rename
    await settle(tester);
    await tester.enterText(find.byType(TextField).first, 'Daily sync');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(cal.events['primary']!['1']!['summary'], 'Daily sync');
    expect((await docs(db, PlanCollections.nodes)).single['title'], 'Daily sync');
    // Its status is still the operator's alone.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
    await settle(tester);
    expect((await docs(db, PlanCollections.nodes)).single['status'], 'done');
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(await docs(db, PlanCollections.nodes), isEmpty);
    expect(cal.events['primary']!['1']!['status'], 'cancelled');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }
    expect(cal.events['primary']!['1']!['status'], 'confirmed');
    expect((await docs(db, PlanCollections.nodes)).single['title'], 'Daily sync');
    await unmount(tester);
  });

  testWidgets('reminders: an event has none until added; quick and custom ones are stored with remindAt; the bell; defaults and "none"', (tester) async {
    final start = DateTime(2027, 3, 10, 14), end = DateTime(2027, 3, 10, 15);
    final db = await pumpWorkspace(tester, uid: 'u1', seed: (db) async {
      await oneNode(PlanNode(id: 'e1', kind: NodeKind.event, title: 'Board call', startAt: start, endAt: end))(db);
      await db.doc('users/u1/notifyPrefs/tucson').set({'sessionReminders': [{'anchor': 'start', 'minutes': 30}]});
    });
    Future<Map<String, Object?>> node(String id) async => (await db.collection(PlanCollections.nodes).doc(id).get()).data()!;
    expect(find.byKey(const ValueKey('node-bell')), findsNothing);
    await selectCentre(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('node-reminders')));
    expect(find.text('No notification coming.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('node-rem-quick-10')));
    await settle(tester);
    var n = await node('e1');
    expect(n['reminders'], [{'anchor': 'start', 'minutes': 10}]);
    expect((n['remindAt'] as Timestamp).toDate(), start.subtract(const Duration(minutes: 10)));
    expect(find.byKey(const ValueKey('node-bell')), findsOneWidget);
    expect(find.textContaining('Next: '), findsOneWidget);
    // Custom: 6 weeks before the start, with a message.
    await tester.ensureVisible(find.byKey(const ValueKey('node-rem-custom')));
    await tester.tap(find.byKey(const ValueKey('node-rem-custom')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('rem-builder-amount')), '6');
    await tester.tap(find.byKey(const ValueKey('rem-builder-unit')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('weeks').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('rem-builder-message')), 'book flights');
    await tester.tap(find.byKey(const ValueKey('rem-builder-done')));
    await tester.pumpAndSettle();
    n = await node('e1');
    expect(n['reminders'], [{'anchor': 'start', 'minutes': 10}, {'anchor': 'start', 'minutes': 6 * 7 * 1440, 'message': 'book flights'}]);
    expect((n['remindAt'] as Timestamp).toDate(), start.subtract(const Duration(days: 42)));
    // Remove both: none left, no bell, remindAt cleared.
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('node-rem-chip-1')), matching: find.byIcon(Icons.clear)).first);
    await settle(tester);
    await tester.tap(find.descendant(of: find.byKey(const ValueKey('node-rem-chip-0')), matching: find.byIcon(Icons.clear)).first);
    await settle(tester);
    n = await node('e1');
    expect(n['reminders'], isEmpty);
    expect(n['remindAt'], isNull);
    expect(find.byKey(const ValueKey('node-bell')), findsNothing);
    await unmount(tester);
  });

  testWidgets('reminders: an unplaced Session takes the Session default; "None for this" opts out', (tester) async {
    final db = await pumpWorkspace(tester, uid: 'u1', seed: (db) async {
      await oneNode(PlanNode(id: 's1', kind: NodeKind.session, title: 'Deep work', startAt: DateTime(2027, 3, 10, 9), endAt: DateTime(2027, 3, 10, 11)))(db);
      await db.doc('users/u1/notifyPrefs/tucson').set({'sessionReminders': [{'anchor': 'start', 'minutes': 30}]});
    });
    await tester.pump(const Duration(milliseconds: 200));
    expect(find.byKey(const ValueKey('node-bell')), findsOneWidget);
    await selectCentre(tester);
    await tester.ensureVisible(find.byKey(const ValueKey('node-reminders')));
    expect(find.textContaining('30 min before · Session default'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('node-rem-none')));
    await settle(tester);
    final n = (await db.collection(PlanCollections.nodes).doc('s1').get()).data()!;
    expect(n['reminders'], isEmpty);
    expect(n['remindAt'], isNull);
    expect(find.byKey(const ValueKey('node-bell')), findsNothing);
    await unmount(tester);
  });

  testWidgets('Schedule with TUCSON asks for a slot in a new conversation', (tester) async {
    final db = await pumpWorkspace(tester, seed: oneNode(PlanNode(
      id: 'n1', kind: NodeKind.session, title: 'Deep work',
    )));
    await selectCentre(tester);
    await tester.ensureVisible(find.text('Schedule with TUCSON'));
    await tester.tap(find.text('Schedule with TUCSON'));
    await settle(tester);
    final threads = await docs(db, 'threads');
    expect((threads.single['agent'], threads.single['title'], threads.single['closed'], threads.single['folder']), ('tucson', 'Calendar: Deep work', false, 'area/mission-control'));
    final message = (await docs(db, 'messages')).single;
    expect((message['threadId'], message['role'], message['kind'], message['status']), (threads.single['id'], 'operator', 'turn', 'queued'));
    expect(message['text'], allOf(contains('n1'), contains('tucsonNode'), contains('Find a slot')));
    expect(find.textContaining('Sent to TUCSON'), findsOneWidget);
    await unmount(tester);
  });

  /// Hovers [from], presses, drags to [to] in steps, releases (a mouse).
  Future<void> mouseDrag(WidgetTester tester, Offset from, Offset to) async {
    final g = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await g.addPointer(location: from - const Offset(30, 30));
    await g.moveTo(from);
    await tester.pump(const Duration(milliseconds: 30));
    await g.down(from);
    for (var i = 1; i <= 8; i++) {
      await g.moveTo(Offset.lerp(from, to, i / 8)!);
      await tester.pump(const Duration(milliseconds: 16));
    }
    await g.up();
    await g.removePointer();
    await settle(tester);
  }

  Rect cardRect(WidgetTester tester, String title) =>
      tester.getRect(find.ancestor(of: find.text(title), matching: find.byType(NodeCard)).first);

  testWidgets('dragging a card\'s corner grip resizes it on this canvas; double-clicking the grip resets it', (tester) async {
    final db = await pumpWorkspace(tester, seed: oneNode(const PlanNode(id: 'n1', kind: NodeKind.task, title: 'Write spec')));
    await tester.pump(const Duration(milliseconds: 500)); // the fit animation
    final r = cardRect(tester, 'Write spec');
    final scale = r.width / 228;
    await mouseDrag(tester, r.bottomRight - const Offset(2, 2), r.bottomRight + Offset(100 * scale, 66 * scale));
    var p = (await docs(db, PlanCollections.placements)).single;
    expect((p['x'], p['y'], p['w'], p['h']), (0.0, 0.0, 328.0, 120.0)); // 8 px steps
    expect(cardRect(tester, 'Write spec').width, closeTo(328 * scale, 1));
    // Moving it keeps the size.
    final moved = cardRect(tester, 'Write spec');
    await mouseDrag(tester, moved.center, moved.center + const Offset(40, 0));
    p = (await docs(db, PlanCollections.placements)).single;
    expect((p['w'], p['h']), (328.0, 120.0));
    expect(p['x'], greaterThan(0));
    // ⌘Z twice: back where and how big it was.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await settle(tester);
    p = (await docs(db, PlanCollections.placements)).single;
    expect(p.containsKey('w'), isFalse);
    // Resize again, then double-click the grip: the kind's size.
    final r2 = cardRect(tester, 'Write spec');
    await mouseDrag(tester, r2.bottomRight - const Offset(2, 2), r2.bottomRight + Offset(80 * scale, 0));
    expect((await docs(db, PlanCollections.placements)).single['w'], 312.0); // 228 + 80, to 8 px
    final r3 = cardRect(tester, 'Write spec');
    await doubleClick(tester, r3.bottomRight - const Offset(2, 2));
    expect((await docs(db, PlanCollections.placements)).single.containsKey('w'), isFalse);
    await unmount(tester);
  });

  testWidgets('dragging a bar\'s start grip on the timescale moves its start time, not its end', (tester) async {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day, now.hour); // the timescale opens on now
    final db = await pumpWorkspace(tester, seed: (db) async {
      await db.collection(PlanCollections.canvases).doc('t')
          .set(const PlanCanvas(id: 't', name: 'Schedule', kind: CanvasKind.timescale, pxPerHour: 60).toFields());
      await db.collection(PlanCollections.nodes).doc('n1').set(PlanNode(
        id: 'n1', kind: NodeKind.session, title: 'Deep work', startAt: start, endAt: start.add(const Duration(hours: 2)),
      ).toFields());
    });
    await tester.pump(const Duration(milliseconds: 500));
    final r = cardRect(tester, 'Deep work');
    expect(r.width, closeTo(120, 1)); // 2 h at 60 px an hour
    await mouseDrag(tester, r.centerLeft + const Offset(2, 0), r.centerLeft + const Offset(-118, 0));
    final n = (await docs(db, PlanCollections.nodes)).single;
    expect(((n['startAt'] as dynamic).toDate(), (n['endAt'] as dynamic).toDate()),
        (start.subtract(const Duration(hours: 2)), start.add(const Duration(hours: 2))));
    await unmount(tester);
  });

  group('a drag on empty timescale creates an Event (like Google Calendar)', () {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day, now.hour); // the timescale opens on now

    Future<void> Function(FakeFirebaseFirestore) seed({bool vertical = false}) => (db) async {
      await db.collection(PlanCollections.canvases).doc('t')
          .set(PlanCanvas(id: 't', name: 'Schedule', kind: CanvasKind.timescale, pxPerHour: 60, vertical: vertical).toFields());
      await db.collection(PlanCollections.nodes).doc('ref').set(PlanNode(
        id: 'ref', kind: NodeKind.session, title: 'Ref', startAt: start, endAt: start.add(const Duration(hours: 1)),
      ).toFields());
    };

    Future<void> sweep(WidgetTester tester, Offset from, Offset to) async {
      await mouseDrag(tester, from, to);
      await settle(tester);
    }

    Future<void> waitForCalendar(WidgetTester tester) async {
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    DateTime t(Map<String, dynamic> n, String f) => (n[f] as dynamic).toDate() as DateTime;

    testWidgets('sweeps a snapped range; the editor opens as an Event with it; ↵ saves', (tester) async {
      final cal = FakeCalendar();
      final db = await pumpWorkspace(tester, seed: seed(), calendar: cal);
      await tester.pump(const Duration(milliseconds: 500));
      final ref = cardRect(tester, 'Ref'); // left = start, 60 px an hour
      await sweep(tester, Offset(ref.left + 121, 600), Offset(ref.left + 238, 600));
      expect(find.byType(TextField), findsOneWidget);
      expect(find.text('New event…'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Lunch with A');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
      await waitForCalendar(tester);
      final n = (await docs(db, PlanCollections.nodes)).firstWhere((n) => n['title'] == 'Lunch with A');
      expect(n['kind'], 'event');
      expect((t(n, 'startAt'), t(n, 'endAt')), (start.add(const Duration(hours: 2)), start.add(const Duration(hours: 4))));
      // In the calendar used last (none yet: the primary one), as the same event.
      expect((n['source'], n['calendarId']), ('calendar', 'primary'));
      expect(cal.events['primary']![n['eventId']]!['summary'], 'Lunch with A');
      // +none: a plan-only event.
      await sweep(tester, Offset(ref.left + 301, 600), Offset(ref.left + 358, 600));
      expect(find.text('No calendar (plan only)'), findsNothing);
      await tester.enterText(find.byType(TextField), 'Think +none');
      await tester.pump();
      expect(find.text('No calendar (plan only)'), findsOneWidget);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await waitForCalendar(tester);
      final p = (await docs(db, PlanCollections.nodes)).firstWhere((n) => n['title'] == 'Think');
      expect((p['kind'], p['calendarId'], p['eventId']), ('event', null, null));
      expect(cal.events['primary']!.length, 1);
      await unmount(tester);
    });

    testWidgets('a click on empty time makes nothing; ⇧-drag selects instead', (tester) async {
      final db = await pumpWorkspace(tester, seed: seed(), calendar: FakeCalendar());
      await tester.pump(const Duration(milliseconds: 500));
      final ref = cardRect(tester, 'Ref');
      // A click, and a 3 px wobble (under 6 px and a snap step): nothing.
      await mouseDrag(tester, Offset(ref.left + 200, 600), Offset(ref.left + 200, 600));
      await tester.pump(const Duration(milliseconds: 400)); // not a double-click
      await mouseDrag(tester, Offset(ref.left + 260, 600), Offset(ref.left + 263, 601));
      expect(find.byType(TextField), findsNothing);
      expect((await docs(db, PlanCollections.nodes)).length, 1);
      // ⇧-drag around the Ref bar: it is selected (the inspector shows it), nothing is made.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await mouseDrag(tester, Offset(ref.left - 10, ref.top - 10), Offset(ref.right + 10, ref.bottom + 10));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await settle(tester);
      expect(find.textContaining('New '), findsNothing); // no create editor
      expect(ProviderScope.containerOf(tester.element(find.byType(Workspace))).read(selectionProvider).nodes, {'ref'});
      expect((await docs(db, PlanCollections.nodes)).length, 1);
      await unmount(tester);
    });

    testWidgets('Esc (or an empty title) discards it', (tester) async {
      final cal = FakeCalendar();
      final db = await pumpWorkspace(tester, seed: seed(), calendar: cal);
      await tester.pump(const Duration(milliseconds: 500));
      final ref = cardRect(tester, 'Ref');
      await sweep(tester, Offset(ref.left + 121, 600), Offset(ref.left + 238, 600));
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await settle(tester);
      expect(find.byType(TextField), findsNothing);
      expect((await docs(db, PlanCollections.nodes)).length, 1);
      await unmount(tester);
    });

    testWidgets('vertical: the range runs down the time axis', (tester) async {
      final cal = FakeCalendar();
      final db = await pumpWorkspace(tester, seed: seed(vertical: true), calendar: cal);
      await tester.pump(const Duration(milliseconds: 500));
      final ref = cardRect(tester, 'Ref'); // top = start
      await sweep(tester, Offset(300, ref.top + 121), Offset(300, ref.top + 149));
      await tester.enterText(find.byType(TextField), 'Call');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await waitForCalendar(tester);
      final n = (await docs(db, PlanCollections.nodes)).firstWhere((n) => n['title'] == 'Call');
      expect(n['kind'], 'event');
      expect((t(n, 'startAt'), t(n, 'endAt')),
          (start.add(const Duration(hours: 2)), start.add(const Duration(hours: 2, minutes: 30))));
      await unmount(tester);
    });

    testWidgets('touch: a long press, then a drag, sweeps an Event; a quick drag does not', (tester) async {
      final cal = FakeCalendar();
      final db = await pumpWorkspace(tester, seed: seed(), calendar: cal);
      await tester.pump(const Duration(milliseconds: 500));
      final ref = cardRect(tester, 'Ref');
      final from = Offset(ref.left + 121, 600);
      var g = await tester.startGesture(from, kind: PointerDeviceKind.touch);
      await tester.pump(const Duration(milliseconds: 600));
      for (var i = 1; i <= 6; i++) {
        await g.moveTo(from + Offset(117.0 * i / 6, 0));
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await settle(tester);
      expect(find.text('New event…'), findsOneWidget);
      await tester.enterText(find.byType(TextField), 'Swim');
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await waitForCalendar(tester);
      final n = (await docs(db, PlanCollections.nodes)).firstWhere((n) => n['title'] == 'Swim');
      expect((n['kind'], t(n, 'startAt')), ('event', start.add(const Duration(hours: 2))));
      // A drag straight away selects (no editor).
      g = await tester.startGesture(from + const Offset(0, 100), kind: PointerDeviceKind.touch);
      for (var i = 1; i <= 6; i++) {
        await g.moveTo(from + Offset(20.0 * i, 100));
        await tester.pump(const Duration(milliseconds: 100));
      }
      await g.up();
      await settle(tester);
      expect(find.byType(TextField), findsNothing);
      await unmount(tester);
    });
  });

  testWidgets('chat: C opens it; a message goes to TUCSON with the canvas and selection; replies and work in progress show', (tester) async {
    final db = await pumpWorkspace(tester, seed: oneNode(const PlanNode(id: 'n1', kind: NodeKind.task, title: 'Write spec')));
    await selectCentre(tester);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await settle(tester);
    expect(find.text('Ask TUCSON'), findsOneWidget);
    expect(find.text('Plan · 1 selected'), findsOneWidget);
    final input = find.descendant(of: find.byType(ChatPanel), matching: find.byType(TextField));
    await tester.enterText(input, 'Break this down');
    await settle(tester);
    await tester.tap(find.descendant(of: find.byType(ChatPanel), matching: find.byTooltip('Send')));
    await settle(tester);

    final thread = (await docs(db, 'threads')).single;
    expect((thread['agent'], thread['title'], thread['folder'], thread['folderSet']), ('tucson', 'Break this down', 'area/mission-control', true));
    final sent = (await docs(db, 'messages')).single;
    expect((sent['threadId'], sent['role'], sent['kind'], sent['status']), (thread['id'], 'operator', 'turn', 'queued'));
    expect(sent['text'], allOf(startsWith('Break this down'), contains('canvas "Plan" (flow, id k)'), contains('Task "Write spec" (id n1)')));
    // The bubble shows what was typed; the context is a chip, not text.
    expect(find.text('Break this down', findRichText: true), findsNWidgets(2)); // the bubble and the header
    expect(find.textContaining('TUCSON app context'), findsNothing);
    expect(find.text('Plan · 1 selected'), findsNWidgets(2)); // the composer's chip and the sent message's
    expect(find.text('Sending…'), findsOneWidget); // chat_mesh's TurnView before a worker takes it (editable, cancellable)
    expect(tucsonContextSummary('canvas "Plan" (flow, id k); selected: task "A" (id a), task "B" (id b) and 3 more'), 'Plan · 5 selected');

    // The worker takes it and streams progress; Stop asks it to end the turn.
    await db.collection('messages').doc(sent['id'] as String)
        .update({'status': 'running', 'partial': 'Splitting it into', 'activity': 'plan_overview', 'claimedBy': 'mac'});
    await settle(tester);
    expect(find.textContaining('plan_overview'), findsOneWidget);
    await tester.tap(find.text('Stop'));
    await settle(tester);
    expect((await db.collection('messages').doc(sent['id'] as String).get()).data()!['cancelRequested'], isTrue);

    // Its reply (Markdown) lands under the message, in place of the progress.
    await db.collection('messages').doc(sent['id'] as String).update({'status': 'done'});
    await db.collection('messages').add({
      'threadId': thread['id'], 'role': 'agent', 'agent': 'tucson', 'text': 'Added **3 tasks** under it.',
      'createdAt': DateTime.now().add(const Duration(seconds: 1)),
    });
    await settle(tester);
    expect(find.textContaining('3 tasks', findRichText: true), findsOneWidget);
    expect(find.textContaining('plan_overview'), findsNothing);

    // Esc in the input closes it.
    await tester.tap(input);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    expect(find.text('Ask TUCSON'), findsNothing);
    expect(find.byType(ChatPanel), findsNothing);
    await unmount(tester);
  });

  group('calendar events on the timescale', () {
    final now = DateTime.now();
    final start = DateTime(now.year, now.month, now.day, now.hour); // the timescale opens on now

    Future<void> Function(FakeFirebaseFirestore) seed(String eventId, {bool vertical = false}) => (db) async {
      await db.collection(PlanCollections.canvases).doc('t')
          .set(PlanCanvas(id: 't', name: 'Schedule', kind: CanvasKind.timescale, pxPerHour: 60, vertical: vertical).toFields());
      await db.collection(PlanCollections.nodes).doc('gcal_$eventId').set(PlanNode(
        id: 'gcal_$eventId', kind: NodeKind.event, title: 'Standup', source: NodeSources.calendar, calendarId: 'primary',
        eventId: eventId, color: '#16a765', startAt: start, endAt: start.add(const Duration(hours: 1)),
      ).toFields());
    };

    Future<void> waitForWrites(WidgetTester tester) async {
      for (var i = 0; i < 20; i++) {
        await tester.pump(const Duration(milliseconds: 50));
      }
    }

    DateTime startOf(Map<String, dynamic> n) => (n['startAt'] as dynamic).toDate() as DateTime;

    testWidgets('a calendar event takes its calendar\'s colour', (tester) async {
      await pumpWorkspace(tester, seed: seed('e1'));
      await tester.pump(const Duration(milliseconds: 500));
      final card = tester.widget<NodeCard>(find.ancestor(of: find.text('Standup'), matching: find.byType(NodeCard)).first);
      expect(card.node.color, '#16a765');
      final stripe = tester.widgetList<ColoredBox>(find.descendant(of: find.byType(NodeCard), matching: find.byType(ColoredBox)));
      expect(stripe.map((b) => b.color), contains(const Color(0xFF16A765)));
      await unmount(tester);
    });

    testWidgets('the schedule colours by calendar: an event takes its calendar\'s fill, a Session sits on a neutral surface; Flow keeps kind colours', (tester) async {
      await pumpWorkspace(tester, seed: (db) async {
        await seed('e1')(db);
        await db.collection(PlanCollections.nodes).doc('t1').set(PlanNode(
          id: 't1', kind: NodeKind.session, title: 'Write', startAt: start.add(const Duration(hours: 2)), endAt: start.add(const Duration(hours: 3)),
        ).toFields());
      });
      await tester.pump(const Duration(milliseconds: 500));
      BoxDecoration deco(String title) => tester.widgetList<Container>(find.descendant(
          of: find.ancestor(of: find.text(title), matching: find.byType(NodeCard)).first, matching: find.byType(Container)))
          .map((c) => c.decoration).whereType<BoxDecoration>().first;
      expect(deco('Standup').color, NodeCard.barFill(const Color(0xFF16A765)));
      expect(deco('Write').color, VaColors.panel);
      expect((deco('Write').border as Border).top.color.withValues(alpha: 1), kindColor(NodeKind.session));
      final card = tester.widget<NodeCard>(find.ancestor(of: find.text('Write'), matching: find.byType(NodeCard)).first);
      expect(card.schedule, isTrue);
      await unmount(tester);
    });

    testWidgets('the legend lists the calendars; clicking one hides its events on this timescale (saved, undoable)', (tester) async {
      final db = await pumpWorkspace(tester, seed: seed('e1'));
      await tester.pump(const Duration(milliseconds: 500));
      expect(find.text('Standup'), findsWidgets);
      await tester.tap(find.byKey(const ValueKey('calendar-legend')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('legend-primary')));
      await settle(tester);
      expect((await docs(db, PlanCollections.canvases)).single['hiddenCalendars'], ['primary']);
      expect(find.ancestor(of: find.text('Standup'), matching: find.byType(NodeCard)), findsNothing);
      expect(find.text('Calendars · 1 hidden'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('legend-primary')));
      await settle(tester);
      expect((await docs(db, PlanCollections.canvases)).single.containsKey('hiddenCalendars'), isFalse);
      expect(find.ancestor(of: find.text('Standup'), matching: find.byType(NodeCard)), findsWidgets);
      await unmount(tester);
    });

    RulerMark? mark(WidgetTester tester) => tester.widgetList<CustomPaint>(find.byType(CustomPaint))
        .map((c) => c.painter).whereType<RulerPainter>().first.mark.value;

    for (final vertical in [false, true]) {
      testWidgets('while it moves, the ruler holds the exact new times (${vertical ? 'vertical' : 'horizontal'})', (tester) async {
        final cal = FakeCalendar()..add('e1', start, start.add(const Duration(hours: 1)));
        await pumpWorkspace(tester, seed: seed('e1', vertical: vertical), calendar: cal);
        await tester.pump(const Duration(milliseconds: 500));
        expect(mark(tester), isNull);
        final r = cardRect(tester, 'Standup');
        final by = vertical ? const Offset(0, 120) : const Offset(120, 0);
        final g = await tester.startGesture(r.center, kind: PointerDeviceKind.mouse);
        for (var i = 1; i <= 4; i++) {
          await g.moveTo(r.center + by * (i / 4));
          await tester.pump(const Duration(milliseconds: 16));
          if (i == 2) expect(mark(tester)!.start, start.add(const Duration(hours: 1)));
        }
        expect((mark(tester)!.start, mark(tester)!.end), (start.add(const Duration(hours: 2)), start.add(const Duration(hours: 3))));
        final card = tester.widget<NodeCard>(find.ancestor(of: find.text('Standup'), matching: find.byType(NodeCard)).first);
        expect(card.node.startAt, start.add(const Duration(hours: 2))); // the card says the same
        await g.up();
        await waitForWrites(tester);
        expect(mark(tester), isNull);
        await unmount(tester);
      });
    }

    testWidgets('U unschedules a calendar event: gone from Google, waiting to be scheduled; undo brings it back', (tester) async {
      final cal = FakeCalendar()..add('e1', start, start.add(const Duration(hours: 1)));
      final db = await pumpWorkspace(tester, seed: seed('e1'), calendar: cal);
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tapAt(cardRect(tester, 'Standup').center);
      await settle(tester);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyU);
      await waitForWrites(tester);
      expect(cal.writes, ['DELETE e1']);
      final n = (await docs(db, PlanCollections.nodes)).single;
      expect((n['title'], n['startAt'], n['eventId']), ('Standup', null, null));
      expect((await docs(db, PlanCollections.processing)).single['reason'], 'unscheduled');
      expect(find.textContaining('waits for a new time'), findsOneWidget);
      // The list names it and why.
      await tester.tap(find.byKey(const ValueKey('bar-processing')));
      await settle(tester);
      await tester.tap(find.byKey(const ValueKey('to-scheduling')));
      await settle(tester);
      expect(find.byKey(const ValueKey('scheduling-panel')), findsOneWidget);
      expect(find.byKey(const ValueKey('processing-gcal_e1')), findsOneWidget);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await waitForWrites(tester);
      expect(cal.events['primary']!['e1']!['status'], 'confirmed');
      expect(startOf((await docs(db, PlanCollections.nodes)).single), start);
      expect(await docs(db, PlanCollections.processing), isEmpty);
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.textContaining('waits for a new time'), findsNothing); // its Undo would undo something else now
      await unmount(tester);
    });

    testWidgets('⇧Q puts the selection on the questions without touching its times', (tester) async {
      final db = await pumpWorkspace(tester, seed: seed('e1'), calendar: FakeCalendar());
      await tester.pump(const Duration(milliseconds: 500));
      await tester.tapAt(cardRect(tester, 'Standup').center);
      await settle(tester);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyQ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
      await waitForWrites(tester);
      expect((await docs(db, PlanCollections.processing)).single['reason'], 'added');
      expect(startOf((await docs(db, PlanCollections.nodes)).single), start);
      await unmount(tester);
    });

    test('ruler labels: the day only when it changes; they never overlap or leave the ruler', () {
      final d = DateTime(2026, 12, 22, 23);
      expect(RulerMark(d, d.add(const Duration(minutes: 45))).labels, ((null, '23:00'), (null, '23:45')));
      final over = RulerMark(d, d.add(const Duration(hours: 2)), was: d).labels;
      expect((over.$1.$1, over.$2!.$1 != null, over.$2!.$2), (null, true, '01:00'));
      expect(RulerMark(d.add(const Duration(days: 1)), null, was: d).labels.$1.$1, isNotNull);
      for (final (a, b) in [(100.0, 104.0), (-500.0, 200.0), (300.0, 9000.0), (-90.0, -80.0), (390.0, 395.0)]) {
        final (s, e) = RulerPainter.placeMarks(a - 40, 40, b, 40, 2, 398);
        expect(s >= 2 && e + 40 <= 398 && s + 40 <= e, isTrue, reason: '$a–$b: $s, $e');
      }
    });

    testWidgets('dragging a calendar event moves it in Google Calendar and in the plan; undo moves it back', (tester) async {
      final cal = FakeCalendar()..add('e1', start, start.add(const Duration(hours: 1)));
      final db = await pumpWorkspace(tester, seed: seed('e1'), calendar: cal);
      await tester.pump(const Duration(milliseconds: 500));
      final r = cardRect(tester, 'Standup');
      await mouseDrag(tester, r.center, r.center + const Offset(120, 0)); // 2 h later
      await waitForWrites(tester);
      final later = start.add(const Duration(hours: 2));
      expect(cal.writes, ['PATCH e1']);
      expect(DateTime.parse(cal.events['primary']!['e1']!['start']['dateTime'] as String), later.toUtc());
      expect(startOf((await docs(db, PlanCollections.nodes)).single), later);
      await tester.sendKeyEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await tester.sendKeyEvent(LogicalKeyboardKey.keyZ);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await waitForWrites(tester);
      expect(DateTime.parse(cal.events['primary']!['e1']!['start']['dateTime'] as String), start.toUtc());
      expect(startOf((await docs(db, PlanCollections.nodes)).single), start);
      await unmount(tester);
    });

    testWidgets('a refused calendar write puts the bar back and says why', (tester) async {
      final cal = FakeCalendar()..add('e1', start.add(const Duration(minutes: 30)), start.add(const Duration(hours: 2))); // changed since
      final db = await pumpWorkspace(tester, seed: seed('e1'), calendar: cal);
      await tester.pump(const Duration(milliseconds: 500));
      final r = cardRect(tester, 'Standup');
      await mouseDrag(tester, r.center, r.center + const Offset(120, 0));
      await waitForWrites(tester);
      expect(cal.writes, isEmpty);
      expect(find.textContaining('changed in Google Calendar'), findsOneWidget);
      expect(startOf((await docs(db, PlanCollections.nodes)).single), start);
      expect(cardRect(tester, 'Standup').left, closeTo(r.left, 1));
      await unmount(tester);
    });

    testWidgets('a recurring event asks which events to change; holding ⌘ changes only this one', (tester) async {
      final id = 'ser_${start.toUtc().toIso8601String().replaceAll(RegExp(r'[-:]'), '').replaceAll('.000', '')}';
      final cal = FakeCalendar()
        ..add('ser', start.subtract(const Duration(days: 7)), start.subtract(const Duration(days: 7)).add(const Duration(hours: 1)),
            extra: {'recurrence': ['RRULE:FREQ=WEEKLY']})
        ..add(id, start, start.add(const Duration(hours: 1)), extra: {'recurringEventId': 'ser', 'originalStartTime': {'dateTime': start.toUtc().toIso8601String()}});
      await pumpWorkspace(tester, seed: seed(id), calendar: cal);
      await tester.pump(const Duration(milliseconds: 500));
      var r = cardRect(tester, 'Standup');
      await mouseDrag(tester, r.center, r.center + const Offset(60, 0));
      await settle(tester);
      expect(find.text('RECURRING EVENT'), findsOneWidget);
      expect(cal.writes, isEmpty);
      await tester.tap(find.text('All events'));
      await waitForWrites(tester);
      expect(cal.writes, ['PATCH ser']);
      expect(find.text('RECURRING EVENT'), findsNothing);
      // Calendar moves the series' instances (the fake does not).
      final moved = start.add(const Duration(hours: 1));
      cal.events['primary']![id]!['start'] = {'dateTime': moved.toUtc().toIso8601String()};
      cal.events['primary']![id]!['end'] = {'dateTime': moved.add(const Duration(hours: 1)).toUtc().toIso8601String()};

      r = cardRect(tester, 'Standup');
      await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
      await mouseDrag(tester, r.center, r.center + const Offset(60, 0));
      await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
      await waitForWrites(tester);
      expect(find.text('RECURRING EVENT'), findsNothing);
      expect(cal.writes.last, 'PATCH $id');
      await unmount(tester);
    });

    testWidgets('V turns the timescale vertical (saved); dragging down reschedules; the bottom grip changes the end', (tester) async {
      final cal = FakeCalendar()..add('e1', start, start.add(const Duration(hours: 1)));
      final db = await pumpWorkspace(tester, seed: seed('e1'), calendar: cal);
      await tester.pump(const Duration(milliseconds: 500));
      expect(cardRect(tester, 'Standup').width, closeTo(60, 1));
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await waitForWrites(tester);
      expect((await docs(db, PlanCollections.canvases)).single['vertical'], true);
      var r = cardRect(tester, 'Standup');
      expect(r.height, closeTo(60, 1)); // 1 h down the screen
      expect(r.left, closeTo(VaTimeAxis.gutterWidth + 8, 1));
      expect(r.right, lessThan(1400 * 0.7)); // the short events' region
      await mouseDrag(tester, r.center, r.center + const Offset(0, 60));
      await waitForWrites(tester);
      expect(DateTime.parse(cal.events['primary']!['e1']!['start']['dateTime'] as String), start.add(const Duration(hours: 1)).toUtc());
      r = cardRect(tester, 'Standup');
      await mouseDrag(tester, r.bottomCenter + const Offset(0, -2), r.bottomCenter + const Offset(0, 58));
      await waitForWrites(tester);
      expect(DateTime.parse(cal.events['primary']!['e1']!['end']['dateTime'] as String), start.add(const Duration(hours: 3)).toUtc());
      await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
      await waitForWrites(tester);
      expect((await docs(db, PlanCollections.canvases)).single['vertical'], false);
      await unmount(tester);
    });
  });
}
