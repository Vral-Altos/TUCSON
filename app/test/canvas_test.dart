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
import 'package:tucson_app/ui/overlays/chat.dart';
import 'package:tucson_app/ui/workspace.dart';
import 'package:ui_mesh/ui_mesh.dart';

Future<FakeFirebaseFirestore> pumpWorkspace(WidgetTester tester,
    {Size size = const Size(1400, 900), Future<void> Function(FakeFirebaseFirestore db)? seed}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = FakeFirebaseFirestore();
  await seed?.call(db);
  await tester.pumpWidget(ProviderScope(
    overrides: [firestoreProvider.overrideWithValue(db), ...tucsonChatOverrides],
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
  testWidgets('a new plan gets a Flow and a Timescale canvas and shows how to start', (tester) async {
    final db = await pumpWorkspace(tester);
    final canvases = await docs(db, PlanCollections.canvases);
    expect(canvases.map((c) => (c['name'], c['kind'])).toSet(), {('Plan', 'flow'), ('Schedule', 'timescale')});
    expect(find.text('No plan yet'), findsOneWidget);
    expect(find.text('Saved'), findsOneWidget);
    // The one VA theme: dark, ink canvas, Cairo.
    final theme = Theme.of(tester.element(find.text('Saved')));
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
        {('Launch TUCSON', 'goal', 2), ('Build the app', 'project', 0)});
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

  testWidgets('a calendar event is locked: no rename, no delete; the inspector says where it lives', (tester) async {
    final db = await pumpWorkspace(tester, seed: oneNode(PlanNode(
      id: 'gcal_x_1', kind: NodeKind.event, title: 'Standup', source: NodeSources.calendar, calendarId: 'primary',
      eventId: '1', link: 'https://calendar.google.com/x',
      startAt: DateTime(2026, 11, 19, 9), endAt: DateTime(2026, 11, 19, 9, 30),
    )));
    await selectCentre(tester);
    expect(find.textContaining('From Google Calendar'), findsOneWidget);
    expect(find.text('Propose to Calendar'), findsNothing);
    expect(find.text('Delete everywhere'), findsNothing);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter); // rename
    await settle(tester);
    expect(find.textContaining('comes from Google Calendar'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.delete);
    await settle(tester);
    expect((await docs(db, PlanCollections.nodes)).single['title'], 'Standup');
    // Its status is still the operator's.
    await tester.sendKeyEvent(LogicalKeyboardKey.keyD);
    await settle(tester);
    expect((await docs(db, PlanCollections.nodes)).single['status'], 'done');
    await unmount(tester);
  });

  testWidgets('Propose to Calendar asks TUCSON in a new Console conversation', (tester) async {
    final db = await pumpWorkspace(tester, seed: oneNode(PlanNode(
      id: 'n1', kind: NodeKind.task, title: 'Deep work', startAt: DateTime(2026, 11, 19, 14), endAt: DateTime(2026, 11, 19, 16),
    )));
    await selectCentre(tester);
    await tester.tap(find.text('Propose to Calendar'));
    await settle(tester);
    final threads = await docs(db, 'threads');
    expect((threads.single['agent'], threads.single['title'], threads.single['closed'], threads.single['folder']), ('tucson', 'Calendar: Deep work', false, 'area/mission-control'));
    final message = (await docs(db, 'messages')).single;
    expect((message['threadId'], message['role'], message['kind'], message['status']), (threads.single['id'], 'operator', 'turn', 'queued'));
    expect(message['text'], allOf(contains('n1'), contains('tucsonNode'), contains('Thu 19 Nov 14:00–16:00')));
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
        id: 'n1', kind: NodeKind.task, title: 'Deep work', startAt: start, endAt: start.add(const Duration(hours: 2)),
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
    expect(sent['text'], allOf(startsWith('Break this down'), contains('canvas "Plan" (flow, id k)'), contains('task "Write spec" (id n1)')));
    // The bubble shows what was typed; the context is a chip, not text.
    expect(find.text('Break this down', findRichText: true), findsNWidgets(2)); // the bubble and the header
    expect(find.textContaining('TUCSON app context'), findsNothing);
    expect(find.text('Plan · 1 selected'), findsNWidgets(2)); // the composer's chip and the sent message's
    expect(find.textContaining('Waking the cloud runner'), findsOneWidget);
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
}
