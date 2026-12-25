import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plan_core/plan_core.dart';
import 'package:tucson_app/data/google_calendar.dart';
import 'package:tucson_app/data/prefs.dart';
import 'package:tucson_app/data/providers.dart';
import 'package:tucson_app/ui/canvas/layout.dart';
import 'package:tucson_app/ui/workspace.dart';

import 'canvas_test.dart' show docs, doubleClick, pumpWorkspace, settle, unmount;
import 'support/fake_calendar.dart';

/// The levels of Vral Altos 2.0 in the app: what may have a time, Ironforge
/// Sessions, outcomes, threads.
void main() {
  final day = DateTime(2026, 12, 28, 9);
  Future<void> put(FakeFirebaseFirestore db, List<PlanNode> nodes, [List<(String, String)> under = const []]) async {
    for (final n in nodes) {
      await db.collection(PlanCollections.nodes).doc(n.id).set(n.toFields());
    }
    for (final (a, b) in under) {
      await db.collection(PlanCollections.links).doc('$a-$b').set(PlanLink(id: '', from: a, to: b, kind: LinkKind.breakdown).toFields());
    }
  }

  ProviderContainer container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(Workspace)));

  testWidgets('a time on a Task is refused before anything is written, whoever built the change', (tester) async {
    final db = await pumpWorkspace(tester, seed: (db) => put(db, [const PlanNode(id: 't', kind: NodeKind.task, title: 'T', area: Areas.home)]));
    final c = container(tester);
    final t = c.read(planProvider).nodes['t']!;
    for (final n in [t.copyWith(startAt: day), t.copyWith(startAt: day, endAt: day.add(const Duration(hours: 1))), t.copyWith(eventId: 'e', source: NodeSources.calendar)]) {
      expect(await c.read(historyProvider.notifier).apply(c.read(editsProvider).updateNodes([n])), isA<CascadeError>());
    }
    final d = (await docs(db, PlanCollections.nodes)).single;
    expect((d['startAt'], d['eventId'], d['model']), (null, null, PlanNode.model));
    await unmount(tester);
  });

  testWidgets('typed with a time, a Task is a Task and a Session of it that has the time', (tester) async {
    final calendar = FakeCalendar();
    final db = await pumpWorkspace(tester, calendar: calendar);
    await doubleClick(tester, const Offset(300, 300));
    await tester.enterText(find.byType(TextField), 'Call the bank #task @tmr @10-10:30');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    final nodes = await docs(db, PlanCollections.nodes);
    final t = nodes.singleWhere((n) => n['kind'] == 'task'), s = nodes.singleWhere((n) => n['kind'] == 'session');
    expect((t['title'], t['startAt'], s['title'], s['startAt'] != null), ('Call the bank', null, 'Call the bank', true));
    final l = (await docs(db, PlanCollections.links)).single;
    expect(calendar.writes.single, startsWith('POST')); // the Session's event
    expect((l['from'], l['to'], l['kind']), (t['id'], s['id'], 'breakdown'));
    await unmount(tester);
  });

  test('an Ironforge Session is moved in the plan only: no event is made for it', () {
    final s = PlanNode(id: 's', kind: NodeKind.session, title: 'S', executor: Executors.ironforge, calendarId: 'primary');
    final data = PlanData(nodes: {'s': s});
    final events = EventEdits(FakeCalendar().client(), data, PlanEdits(data, (_) => 'x'), calendars: const [CalendarInfo(id: 'primary', name: 'Me')]);
    final c = events.schedule('s', day, day.add(const Duration(hours: 1)));
    expect(c, isNot(isA<CalendarChange>()));
    expect(PlanNode.fromFields('s', c.writes.single.after!).startAt, day);
    expect(events.setCalendar(s, const CalendarInfo(id: 'primary', name: 'Me')), throwsA(isA<CalendarWriteError>()));
  });

  test('Ironforge has a lane of its own: at the right edge, or above; his own keep their room', () {
    PlanNode n(String id, {String? executor}) =>
        PlanNode(id: id, kind: NodeKind.session, title: id, startAt: day, endAt: day.add(const Duration(hours: 1)), executor: executor);
    CanvasLayout of(List<PlanNode> nodes, bool vertical) => CanvasLayout.of(
      data: PlanData(nodes: {for (final x in nodes) x.id: x}),
      canvas: PlanCanvas(id: 't', name: 'S', kind: CanvasKind.timescale, vertical: vertical, showAllTimed: true),
      pxPerHour: 60, vertical: vertical, width: 1000,
    );
    final his = [n('a'), n('b')], both = [...his, n('i', executor: Executors.ironforge)];
    for (final vertical in [true, false]) {
      final alone = of(his, vertical), l = of(both, vertical);
      for (final id in ['a', 'b']) {
        expect(l.boxes[id]!.rect, alone.boxes[id]!.rect);
        expect(l.boxes[id]!.rect.overlaps(l.boxes['i']!.rect), isFalse);
      }
    }
    expect(of(both, true).boxes['i']!.rect.left, greaterThanOrEqualTo(1000 - 8 - ironforgeLane(1000) - 1));
    expect(of(both, false).boxes['i']!.rect.bottom, lessThan(0));
  });

  testWidgets('the inspector: a Task has a due date and no start; a Session an outcome; done closes it', (tester) async {
    Prefs.set('inspector', 'true');
    final db = await pumpWorkspace(tester, seed: (db) => put(db, [
      const PlanNode(id: 't', kind: NodeKind.task, title: 'T', area: Areas.home),
      const PlanNode(id: 's', kind: NodeKind.session, title: 'S'),
      const PlanNode(id: 'i', kind: NodeKind.session, title: 'I', executor: Executors.ironforge),
    ], [('t', 's'), ('t', 'i')]));
    await db.doc('tucson_plan_sync/ifs').set({'sessions': {'i': {'estUsd': 24.0, 'guess': true}}, 'unplaced': {'i': 'no room'}});
    final select = container(tester).read(selectionProvider.notifier);
    select.nodes({'t'});
    await settle(tester);
    expect((find.text('Due').evaluate().length, find.text('Start').evaluate().length), (1, 0));
    select.nodes({'i'});
    await settle(tester);
    expect(find.text('No time yet: no room.'), findsOneWidget);
    expect(find.text('Schedule with TUCSON'), findsNothing);
    select.nodes({'s'});
    await settle(tester);
    final done = find.descendant(of: find.byKey(const ValueKey('outcome')), matching: find.text(OutcomeResult.done.label));
    await tester.ensureVisible(done);
    await tester.tap(done);
    await settle(tester);
    final s = (await docs(db, PlanCollections.nodes)).firstWhere((n) => n['id'] == 's');
    expect((s['status'], (s['outcome'] as Map)['result'], (s['outcome'] as Map)['by'], (s['outcome'] as Map)['asked']), ('done', 'done', 'operator', false));
    await unmount(tester);
  });

  testWidgets('the Standing Order shows the threads as he set them, Tasks under their Deliverables, no Session', (tester) async {
    await pumpWorkspace(tester, seed: (db) async {
      await put(db, [
        const PlanNode(id: 'p', kind: NodeKind.project, title: 'Atlas'), const PlanNode(id: 'm', kind: NodeKind.milestone, title: 'M'),
        const PlanNode(id: 'd', kind: NodeKind.deliverable, title: 'Map', form: DeliverableForm.feature),
        const PlanNode(id: 't', kind: NodeKind.task, title: 'Draw it'), const PlanNode(id: 's', kind: NodeKind.session, title: 'Hidden one'),
        const PlanNode(id: 'h', kind: NodeKind.task, title: 'Clean', area: Areas.home),
      ], [('p', 'm'), ('m', 'd'), ('d', 't'), ('t', 's')]);
      await db.collection(PlanCollections.settings).doc(ThreadSettings.docId)
          .set(const ThreadSettings(threads: [ThreadSetting(name: 'House and maps', members: ['project:p', 'area:home'])]).toFields());
    });
    container(tester).read(usoOpenProvider.notifier).set(true);
    await settle(tester);
    final panel = find.byKey(const ValueKey('uso-panel'));
    Finder inPanel(String s) => find.descendant(of: panel, matching: find.text(s));
    for (final (s, n) in [('House and maps', 1), ('Map', 1), ('Draw it', 1), ('Clean', 1), ('Hidden one', 0), ('Atlas', 0), ('Home', 0)]) {
      expect(inPanel(s).evaluate().length, n, reason: s);
    }
    container(tester).read(usoOpenProvider.notifier).set(false);
    await unmount(tester);
  });
}
