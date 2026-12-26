import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plan_core/plan_core.dart';
import 'package:tucson_app/data/plan_repository.dart';
import 'package:tucson_app/data/prefs.dart';
import 'package:tucson_app/data/providers.dart';
import 'package:tucson_app/ui/notifications.dart';
import 'package:tucson_app/ui/overlays/chrome.dart';
import 'package:tucson_app/ui/overlays/control_bar.dart';
import 'package:tucson_app/ui/workspace.dart';

import 'canvas_test.dart' show docs, pumpWorkspace, settle, unmount;

/// The control bar and the views behind it, on a computer and a phone.
void main() {
  const phone = Size(390, 844);
  setUp(() {
    for (final k in ['uso', 'today', 'processing', 'rollouts', 'contexts', 'split', 'chat.model', 'uso.all']) {
      Prefs.set(k, '');
    }
  });

  Future<void> put(FakeFirebaseFirestore db, List<PlanNode> nodes, [List<String> under = const []]) async {
    for (final n in nodes) {
      await db.collection(PlanCollections.nodes).doc(n.id).set(n.toFields());
    }
    for (final u in under) {
      final [a, b] = u.split('>');
      await db.collection(PlanCollections.links).doc(u).set(PlanLink(id: '', from: a, to: b, kind: LinkKind.breakdown).toFields());
    }
  }

  PlanNode n(String id, NodeKind k, {double? seq, String? area, DateTime? start, DateTime? end, String? soc}) =>
      PlanNode(id: id, kind: k, title: 'The $id', sequence: seq, area: area, startAt: start, endAt: end, soc: soc);

  Future<void> two(FakeFirebaseFirestore db) => put(db, [
    n('p', NodeKind.project), n('q', NodeKind.project), n('m', NodeKind.milestone), n('k', NodeKind.milestone),
    n('a', NodeKind.deliverable, seq: 1, soc: 'soc:abcdefghijkl'), n('b', NodeKind.deliverable, seq: 2), n('x', NodeKind.deliverable, seq: 1),
    n('t', NodeKind.task, seq: 1), n('u', NodeKind.task, seq: 2), n('s', NodeKind.session),
  ], ['p>m', 'q>k', 'm>a', 'm>b', 'k>x', 'a>t', 'a>u', 't>s']);

  ProviderContainer container(WidgetTester tester) => ProviderScope.containerOf(tester.element(find.byType(Workspace)));
  Finder key(String k) => find.byKey(ValueKey(k));
  Future<void> tap(WidgetTester tester, String k) async {
    await tester.tap(key(k));
    await settle(tester);
    await tester.pump(const Duration(milliseconds: 300));
  }

  Future<void> drag(WidgetTester tester, Finder from, Offset to, {bool long = false}) async {
    final g = await tester.startGesture(tester.getCenter(from), kind: long ? PointerDeviceKind.touch : PointerDeviceKind.mouse);
    await tester.pump(Duration(milliseconds: long ? 600 : 50));
    for (var i = 0; i < 4; i++) {
      await g.moveTo(to + Offset(0, 3.0 - i));
      await tester.pump(const Duration(milliseconds: 50));
    }
    await g.up();
    await settle(tester);
  }

  for (final size in [const Size(1400, 900), phone]) {
    testWidgets('the bar has the eight entries in order and nothing else; each opens (${size.width.round()} wide)', (tester) async {
      await pumpWorkspace(tester, size: size, seed: two);
      final entries = find.descendant(of: key('control-bar'), matching: find.byWidgetPredicate((w) => w is InkWell));
      expect(entries, findsNWidgets(8));
      final names = ['uso', 'today', 'processing', 'rollouts', 'contexts', 'split', 'chat', 'notifications'];
      expect([for (final e in BarEntry.values) e.name], names);
      final xs = [for (final e in names) tester.getCenter(key('bar-$e')).dx];
      expect(xs, [...xs]..sort());
      expect(tester.takeException(), isNull);
      final shows = {'uso': 'uso-columns', 'today': 'today-', 'processing': 'breakdown-tree', 'notifications': 'notice-settings'};
      for (final e in names) {
        await tap(tester, 'bar-$e');
        expect(tester.takeException(), isNull, reason: e);
        if (shows[e] case final k? when k != 'today-') expect(key(k), findsOneWidget, reason: e);
        if (e == 'today') expect(find.text('Nothing is scheduled for you today.'), findsOneWidget);
        if (size == phone && e != 'split') {
          Navigator.of(tester.element(find.byType(BottomSheet))).pop();
          await tester.pumpAndSettle();
        } else if (e != 'chat') {
          await tap(tester, 'bar-$e');
        } else {
          container(tester).read(chatOpenProvider.notifier).set(false);
          await settle(tester);
        }
      }
      await unmount(tester);
    });
  }

  testWidgets('each entry has its key; letters typed into a field stay letters', (tester) async {
    await pumpWorkspace(tester, seed: two);
    await tester.tapAt(const Offset(900, 700));
    await tester.pump(const Duration(milliseconds: 400));
    for (final (k, c, p) in [(LogicalKeyboardKey.keyO, 'o', 'uso-panel'), (LogicalKeyboardKey.keyJ, 'j', 'today-panel'), (LogicalKeyboardKey.keyW, 'w', 'rollouts-panel'),
      (LogicalKeyboardKey.keyE, 'e', 'contexts-panel'), (LogicalKeyboardKey.keyB, 'b', 'notifications-panel'), (LogicalKeyboardKey.keyQ, 'q', 'processing-panel')]) {
      await tester.sendKeyEvent(k, character: c);
      await settle(tester);
      expect(key(p), findsOneWidget, reason: c);
      await tester.sendKeyEvent(k, character: c);
      await settle(tester);
      expect(key(p), findsNothing, reason: c);
    }
    await unmount(tester);
  });

  testWidgets('USO: a Deliverable dragged to another column hangs there by the link it had; a Task goes into a Deliverable; no Session shows', (tester) async {
    final db = await pumpWorkspace(tester, seed: two);
    await tap(tester, 'bar-uso');
    expect(find.descendant(of: key('uso-panel'), matching: find.text('The s')), findsNothing);
    await drag(tester, key('uso-b'), tester.getTopLeft(key('uso-x')) + const Offset(60, 2));
    var links = await docs(db, PlanCollections.links);
    expect(links.singleWhere((l) => l['to'] == 'b')['from'], 'k');
    expect(links.length, 8);
    expect(find.descendant(of: key('uso-column-project:q'), matching: key('uso-b')), findsOneWidget);
    await drag(tester, key('uso-u'), tester.getCenter(key('uso-x')) + const Offset(0, 6));
    links = await docs(db, PlanCollections.links);
    expect(links.singleWhere((l) => l['to'] == 'u')['from'], 'x');
    for (final id in ['a', 'b', 'x', 't', 'u']) {
      expect(find.descendant(of: key('uso-panel'), matching: key('uso-$id')), findsOneWidget, reason: id);
    }
    expect([for (final d in await docs(db, PlanCollections.nodes)) if (d['startAt'] != null) d], isEmpty);
    await unmount(tester);
  });

  testWidgets('USO: columns are renamed, hidden and brought back, merged; the setting is stored', (tester) async {
    final db = await pumpWorkspace(tester, seed: two);
    await tap(tester, 'bar-uso');
    Future<void> menu(String column, String action) async {
      await tester.tap(key('uso-column-menu-$column'));
      await tester.pumpAndSettle();
      await tester.tap(key('uso-column-$action'));
      await tester.pumpAndSettle();
      await settle(tester);
    }

    await menu('project:p', 'right');
    expect(tester.getTopLeft(key('uso-column-project:q')).dx < tester.getTopLeft(key('uso-column-project:p')).dx, isTrue);
    await menu('project:p', 'rename');
    await tester.enterText(key('uso-column-name'), 'First');
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await settle(tester);
    expect(find.text('First'), findsOneWidget);
    await menu('project:p', 'hide');
    expect(key('uso-column-project:p'), findsNothing);
    await tester.tap(key('uso-hidden'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('First'));
    await tester.pumpAndSettle();
    await menu('project:q', 'merge-project:p');
    final stored = ThreadSettings.fromFields((await docs(db, PlanCollections.settings)).single);
    expect(stored.threads.single.members, ['project:p', 'project:q']);
    expect(key('uso-column-project:q'), findsNothing);
    expect(key('uso-x'), findsOneWidget);
    await unmount(tester);
  });

  test('two devices at once: one renames an entry while the other moves it; both stay', () async {
    final db = FakeFirebaseFirestore();
    await two(db);
    final a = PlanRepository(db), b = PlanRepository(db);
    final seen = (await a.watch().first).$1;
    PlanEdits edits() => PlanEdits(seen, (c) => db.collection(c).doc().id);
    await a.apply(edits().updateNodes([seen.nodes['b']!.copyWith(title: 'Renamed')]));
    await b.apply(edits().moveInOrder('b', const UsoPlace('project:q', after: 'x'), now: DateTime.now()));
    await a.apply(edits().moveInOrder('b', const UsoPlace('project:p'), now: DateTime.now()));
    final now = (await PlanRepository(db).watch().first).$1;
    expect(now.nodes['b']!.title, 'Renamed');
    expect(now.links.values.where((l) => l.to == 'b'), hasLength(1));
    expect(now.nodes.length, seen.nodes.length);
  });

  testWidgets('Today: now and next, Ironforge apart, and an outcome from the list', (tester) async {
    final now = DateTime.now(), day = DateTime(now.year, now.month, now.day);
    DateTime clamp(Duration d) {
      final t = now.add(d), last = day.add(const Duration(hours: 23, minutes: 59, seconds: 59));
      return t.isBefore(day) ? day : t.isAfter(last) ? last : t;
    }

    final db = await pumpWorkspace(tester, seed: (db) => put(db, [
      n('on', NodeKind.session, start: now.subtract(const Duration(minutes: 5)), end: now.add(const Duration(minutes: 30))),
      n('soon', NodeKind.event, start: clamp(const Duration(minutes: 40)), end: now.add(const Duration(minutes: 90))),
      n('ifs', NodeKind.session, start: now.subtract(const Duration(minutes: 5)), end: now.add(const Duration(minutes: 30))).copyWith(executor: Executors.ironforge),
    ]));
    await tap(tester, 'bar-today');
    expect(key('today-now-on'), findsOneWidget);
    if (clamp(const Duration(minutes: 40)).isAfter(now.add(const Duration(minutes: 1)))) expect(key('today-next-soon'), findsOneWidget);
    expect(tester.getTopLeft(key('today-ifs')).dy > tester.getTopLeft(key('today-on')).dy, isTrue);
    expect(find.textContaining('Ironforge, beside'), findsOneWidget);
    await tester.tap(key('outcome-on'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Done').last);
    await tester.pumpAndSettle();
    final on = (await docs(db, PlanCollections.nodes)).firstWhere((d) => d['id'] == 'on');
    expect((on['status'], (on['outcome'] as Map)['result']), ('done', 'done'));
    await unmount(tester);
  });

  testWidgets('T-Processing from the keyboard: add, add beneath, reword, move; a time is refused; nothing gets one', (tester) async {
    final db = await pumpWorkspace(tester, seed: two);
    await tap(tester, 'bar-processing');
    expect(find.text('No Tasks yet'), findsNWidgets(2)); // b and x
    await tap(tester, 'breakdown-b');
    await tester.pump(const Duration(milliseconds: 400));
    Future<void> type(String text) async {
      await tester.enterText(key('breakdown-input'), text);
      await tester.testTextInput.receiveAction(TextInputAction.done);
      await settle(tester);
    }

    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await settle(tester);
    await type('First ~45m');
    await type('Second');
    await type('Third @tmr @10-11');
    expect(find.textContaining('No time here'), findsOneWidget);
    await tester.sendKeyEvent(LogicalKeyboardKey.escape);
    await settle(tester);
    var data = container(tester).read(planProvider);
    List<PlanNode> kids(String id) => container(tester).read(breakdownProvider).children(id);
    expect([for (final k in kids('b')) (k.title, k.kind, k.estMinutes)], [('First', NodeKind.task, 45), ('Second', NodeKind.task, null)]);
    // The last one made is where the keyboard is.
    await tester.sendKeyDownEvent(LogicalKeyboardKey.altLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.altLeft);
    await settle(tester);
    expect([for (final k in kids('b')) k.title], ['Second', 'First']);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyR);
    await settle(tester);
    await type('Second, better');
    expect(kids('b').first.title, 'Second, better');
    data = container(tester).read(planProvider);
    expect(data.nodes.values.where((n) => n.isTimed || n.eventId != null), isEmpty);
    expect((await docs(db, PlanCollections.nodes)).length, 12);
    await unmount(tester);
  });

  testWidgets('T-Processing: TUCSON\'s breakdown is changed and accepted there; asking sends a message with Sonnet 5.6, medium', (tester) async {
    final db = await pumpWorkspace(tester, seed: (db) async {
      await two(db);
      await db.collection(PlanCollections.processing).doc('b').set(ProcessingItem(nodeId: 'b', reason: ProcessingReason.added, by: 'tucson', createdAt: DateTime.now(),
        suggestion: const ProcessingSuggestion(action: 'breakdown', text: 'Two steps', params: {'children': [{'title': 'One', 'kind': 'task', 'estMinutes': 30}, {'title': 'Two', 'kind': 'task'}]})).toFields());
    });
    await tap(tester, 'bar-processing');
    await tester.enterText(key('proposed-title-0'), 'One, reworded');
    await tester.tap(key('proposed-keep-1'));
    await tester.pump();
    await tap(tester, 'proposed-accept');
    expect([for (final k in container(tester).read(breakdownProvider).children('b')) k.title], ['One, reworded']);
    expect(key('proposed-accept'), findsNothing);
    await tester.tap(key('breakdown-more-x'));
    await tester.pumpAndSettle();
    await tester.tap(key('breakdown-ask'));
    await tester.pumpAndSettle();
    final t = (await docs(db, 'threads')).single;
    expect((t['agent'], t['model'], t['effort']), ('tucson', 'claude-sonnet-5-6', 'medium'));
    await unmount(tester);
  });

  testWidgets('Split: the USO or Today can be one side; the canvas keeps the focus', (tester) async {
    await pumpWorkspace(tester, seed: two);
    await tap(tester, 'bar-split');
    await tester.tap(find.descendant(of: key('pane-bar-1'), matching: find.byTooltip('What this pane shows')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('USO').last);
    await tester.pumpAndSettle();
    expect(Prefs.get('split'), startsWith('view:uso|'));
    expect(key('uso-columns'), findsOneWidget);
    await tap(tester, 'uso-a'); // opens it: no focus for the view
    expect(key('pane-0-focused'), findsOneWidget);
    expect(container(tester).read(selectionProvider).nodes, {'a'});
    await unmount(tester);
  });

  testWidgets('Notifications: what agents left about the plan, late Sessions; one is dealt with', (tester) async {
    final now = DateTime.now();
    final db = await pumpWorkspace(tester, seed: (db) async {
      await put(db, [n('l', NodeKind.session, start: now.subtract(const Duration(days: 1, hours: 2)), end: now.subtract(const Duration(days: 1)))]);
      Map<String, Object?> u(String from, List<String> about) => {'from': from, 'about': about, 'project': null, 'text': 'Says $from', 'kind': 'update', 'createdAt': Timestamp.now(), 'raisedAt': null, 'raisedIn': null, 'doneAt': null};
      await db.doc('agent_updates/1').set(u('tucson', ['tucson:l']));
      await db.doc('agent_updates/2').set(u('rhog', ['tucson:l.dueAt']));
      await db.doc('agent_updates/3').set(u('sierra', ['soc:abcdefghijkl']));
    });
    await tap(tester, 'bar-notifications');
    expect((find.text('Says tucson').evaluate().length, find.text('Says rhog').evaluate().length, find.text('Says sierra').evaluate().length), (1, 1, 0));
    expect(key('notice-late-l'), findsOneWidget);
    expect(container(tester).read(noticeCountProvider), 3);
    await tap(tester, 'update-done-1');
    expect((await db.doc('agent_updates/1').get()).data()!['doneAt'], isNotNull);
    expect(find.text('Says tucson'), findsNothing);
    await unmount(tester);
  });

  testWidgets('while the plan loads there are grey lines, not a blank or a spinner', (tester) async {
    await tester.pumpWidget(ProviderScope(overrides: [planStreamProvider.overrideWith((ref) => const Stream.empty())], child: const MaterialApp(home: Workspace())));
    await tester.pump();
    expect(key('skeleton'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  test('a reference opens its node; the eight shortcuts differ and are in the help', () {
    String? node(String url) => switch (linkedReference(Uri.parse(url))) { final r? => linkedNodeId(r), null => null };
    expect(node('/?ref=tucson:abc.dueAt'), 'abc');
    expect((node('/?n=x'), node('/?ref=soc:abc'), node('/')), ('x', null, null));
    expect({for (final e in BarEntry.values) e.shortcut}.length, 8);
    final help = {for (final (k, _) in HelpSheet.groups.singleWhere((g) => g.$1 == 'Control bar').$2) k};
    for (final e in BarEntry.values) {
      expect(help, contains(e.shortcut));
    }
  });
}
