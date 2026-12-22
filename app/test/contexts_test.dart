import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plan_core/plan_core.dart';
import 'package:tucson_app/data/prefs.dart';
import 'package:tucson_app/ui/canvas/context_lane.dart';
import 'package:tucson_app/ui/canvas/painters.dart';
import 'package:tucson_app/ui/canvas/plan_canvas.dart';
import 'package:tucson_app/ui/overlays/contexts.dart';

import 'canvas_test.dart' show docs, pumpWorkspace, settle, unmount;
import 'processing_test.dart' show plan, put;

final _now = DateTime.now();
DateTime at(int hours) => DateTime(_now.year, _now.month, _now.day, _now.hour + hours);

const coffee = LetrContext(id: 'coffee', name: 'after coffee', color: '#C98B4B', tierDelta: -1, by: 'tucson', reason: 'he works faster then',
    rules: [ContextRule(type: ContextRuleType.event, match: 'coffee', toMinutes: 120)]);
const usual = LetrContext(id: 'usual', name: 'usual', color: '#4C8DD6', tier: 3, location: 'home', rules: [ContextRule(start: 0, end: 1440)]);

Future<void> seed(FakeFirebaseFirestore db) async {
  await plan(db);
  for (final c in [coffee, usual]) {
    await db.collection(PlanCollections.contexts).doc(c.id).set(c.toFields());
  }
  await db.collection(PlanCollections.contexts).doc(ContextSettings.docId).set(ContextSettings(utcOffsetMinutes: _now.timeZoneOffset.inMinutes).toFields());
  await put(db, 'cup', NodeKind.event, 'Coffee', more: {'startAt': at(1), 'endAt': at(2)});
}

PlanCanvasState canvas(WidgetTester tester) => tester.state(find.byType(PlanCanvasView).first);

void main() {
  setUp(() {
    for (final k in ['contexts', 'rollouts', 'processing']) {
      Prefs.set(k, 'false');
    }
    Prefs.set('rollout.focus', '');
  });

  testWidgets('the timescale knows its contexts; pointing at it names one and why; dragging the coffee moves it, live', (tester) async {
    await pumpWorkspace(tester, seed: seed);
    final c = canvas(tester);
    expect(c.contextLane.at(at(3).subtract(const Duration(minutes: 1)))!.tier, 2);
    expect(c.contextLane.at(at(5))!.tier, 3);

    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(Offset(c.view.screenPosOf(at(3)), 20));
    await tester.pump();
    expect(find.byKey(const ValueKey('context-tip')), findsOneWidget);
    expect(find.text('usual + after coffee'), findsOneWidget);
    expect(find.textContaining('energy 2 (usually 3) · home'), findsOneWidget);
    expect(find.textContaining('Coffee at'), findsOneWidget);
    await mouse.moveTo(const Offset(700, 500));
    await tester.pump();
    expect(find.byKey(const ValueKey('context-tip')), findsNothing);

    // Two hours later, before it is let go.
    final from = tester.getCenter(find.byKey(const ValueKey('cup')));
    await mouse.moveTo(from);
    await mouse.down(from);
    await mouse.moveBy(Offset(c.view.pxPerHour, 0));
    await mouse.moveBy(Offset(c.view.pxPerHour, 0));
    await tester.pump();
    expect(c.contextLane.at(at(5))!.tier, 2);
    expect(c.contextLane.at(at(3))!.tier, 3);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await mouse.up();
    await tester.pumpAndSettle();
    await unmount(tester);
  });

  testWidgets('a new context: the timescale shows it as it is typed; saved, switched off, deleted, undone', (tester) async {
    final db = await pumpWorkspace(tester, seed: plan);
    await tester.tap(find.byKey(const ValueKey('contexts-button')));
    await settle(tester);
    expect(find.textContaining('None yet.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('context-new')));
    await tester.pumpAndSettle();
    final c = canvas(tester);
    await tester.enterText(find.byKey(const ValueKey('context-start-0')), '00:00');
    await tester.enterText(find.byKey(const ValueKey('context-end-0')), '24:00');
    await tester.pump();
    expect(c.contextLane.at(at(1))!.tier, 2);
    await tester.tap(find.byKey(const ValueKey('context-tier-4')));
    await tester.pump();
    expect(c.contextLane.at(at(1))!.tier, 4);
    // Half a time is not taken, and cannot be saved.
    await tester.enterText(find.byKey(const ValueKey('context-end-0')), '2');
    await tester.enterText(find.byKey(const ValueKey('context-name')), 'errands');
    await tester.pump();
    expect(tester.widget<FilledButton>(find.byKey(const ValueKey('context-save'))).onPressed, isNull);
    await tester.enterText(find.byKey(const ValueKey('context-end-0')), '24:00');
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('context-save')));
    await tester.tap(find.byKey(const ValueKey('context-save')));
    await tester.pumpAndSettle();
    final saved = (await docs(db, PlanCollections.contexts)).single;
    expect((saved['name'], saved['tier'], saved['by']), ('errands', 4, 'operator'));

    await tester.tap(find.byKey(ValueKey('context-on-${saved['id']}')));
    await tester.pumpAndSettle();
    expect(c.contextLane.at(at(1)), isNull);
    await tester.tap(find.byKey(ValueKey('context-delete-${saved['id']}')));
    await tester.pumpAndSettle();
    expect(await docs(db, PlanCollections.contexts), isEmpty);
    await tester.tap(find.text('Undo').last);
    await tester.pumpAndSettle();
    expect(await docs(db, PlanCollections.contexts), hasLength(1));
    await unmount(tester);
  });

  testWidgets("TUCSON's own are marked with the reason; a rule around events, with a condition", (tester) async {
    final db = await pumpWorkspace(tester, seed: seed, size: const Size(1400, 1300));
    await tester.tap(find.byKey(const ValueKey('contexts-button')));
    await settle(tester);
    expect(find.text('TUCSON: he works faster then'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('context-coffee')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('context-match-0')), 'coffee, latte');
    await tester.enterText(find.byKey(const ValueKey('context-toMin-0')), '1h30m');
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('context-add-condition-0')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const ValueKey('context-cond-0-0')), 'gym');
    await tester.pump();
    await tester.ensureVisible(find.byKey(const ValueKey('context-save')));
    await tester.tap(find.byKey(const ValueKey('context-save')));
    await tester.pumpAndSettle();
    final c = LetrContext.fromFields('coffee', (await docs(db, PlanCollections.contexts)).firstWhere((d) => d['id'] == 'coffee'));
    expect((c.by, c.rules.single.match, c.rules.single.toMinutes, c.rules.single.conditions.single.match), ('operator', 'coffee, latte', 90, 'gym'));
    await unmount(tester);
  });

  test('spans', () {
    expect([for (final s in ['20m', '3h', '1h30m', '-30m', '45', '1.5h', 'x', '']) parseSpan(s)], [20, 180, 90, -30, 45, 90, null, null]);
    expect([for (final m in [20, 180, 90, -30, 0]) spanText(m)], ['20m', '3h', '1h30m', '-30m', '0m']);
  });

  test('labels stay legible on every context colour', () {
    double luminance(Color c) => c.computeLuminance();
    for (final hex in [...LetrContext.colors, '#FFFFFF']) {
      final s = ContextSegment(start: _now, end: _now, context: LetrContext(id: 'x', name: 'x', color: hex));
      final ratio = (luminance(const Color(0xFFE6EDF3)) + 0.05) / (luminance(RulerPainter.contextFill(s)) + 0.05);
      expect(ratio, greaterThan(4.5), reason: hex);
    }
  });

  test('the lane asks again only for what can change it', () {
    final cup = PlanNode(id: 'cup', kind: NodeKind.event, title: 'Coffee', startAt: at(1), endAt: at(2));
    final other = PlanNode(id: 'o', kind: NodeKind.event, title: 'Lunch', startAt: at(1), endAt: at(2));
    final lane = ContextLane()..update(PlanData(nodes: {'cup': cup, 'o': other}, contexts: {'coffee': coffee}));
    final v = lane.version;
    lane.overrides = {'o': other.copyWith(startAt: at(4), endAt: at(5))};
    expect(lane.version, v);
    lane.overrides = {'cup': cup.copyWith(startAt: at(4), endAt: at(5))};
    expect(lane.version, greaterThan(v));
    expect(lane.at(at(6))!.modifiers.single.id, 'coffee');
    lane.overrides = const {};
    expect(lane.at(at(6)), isNull);
  });
}
