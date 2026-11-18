import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plan_core/plan_core.dart';
import 'package:tucson_app/data/providers.dart';
import 'package:tucson_app/ui/app.dart';
import 'package:tucson_app/ui/workspace.dart';

Future<FakeFirebaseFirestore> pumpWorkspace(WidgetTester tester, {Size size = const Size(1400, 900)}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  final db = FakeFirebaseFirestore();
  await tester.pumpWidget(ProviderScope(
    overrides: [firestoreProvider.overrideWithValue(db)],
    child: const TucsonApp(fonts: false, home: Workspace()),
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
}
