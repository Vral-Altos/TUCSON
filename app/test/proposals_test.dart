import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plan_core/plan_core.dart';
import 'package:tucson_app/data/prefs.dart';
import 'package:tucson_app/data/proposals.dart';
import 'package:tucson_app/data/providers.dart';
import 'package:tucson_app/ui/canvas/layout.dart';
import 'package:tucson_app/ui/canvas/proposal_layer.dart';
import 'package:tucson_app/ui/canvas/view.dart';

import 'canvas_test.dart' show docs, pumpWorkspace, settle, unmount;

final _now = DateTime.now();
final _at = DateTime(_now.year, _now.month, _now.day, _now.hour).add(const Duration(hours: 1));

Map<String, Object?> _change(String action, String title, {DateTime? start, DateTime? was, String? eventId, String why = ''}) => {
  'action': action, 'title': title, 'why': why, 'eventId': ?eventId,
  if (start != null) 'start': Timestamp.fromDate(start),
  if (start != null) 'end': Timestamp.fromDate(start.add(const Duration(hours: 2))),
  if (was != null) 'wasStart': Timestamp.fromDate(was),
  if (was != null) 'wasEnd': Timestamp.fromDate(was.add(const Duration(hours: 2))),
};

Future<void> Function(FakeFirebaseFirestore) _seed({Map<String, Object?> proposal = const {}, bool withProposal = true}) => (db) async {
  await db.collection(PlanCollections.canvases).doc('time').set(
      PlanCanvas(id: 'time', name: 'Schedule', kind: CanvasKind.timescale, order: 1, showAllTimed: true, createdAt: _now, updatedAt: _now).toFields());
  await db.collection(PlanCollections.nodes).doc('gym').set(PlanNode(id: 'gym', kind: NodeKind.event, title: 'Gym', source: NodeSources.calendar, calendarId: 'primary', eventId: 'e1',
      startAt: _at, endAt: _at.add(const Duration(hours: 2)), createdAt: _now, updatedAt: _now).toFields());
  if (!withProposal) return;
  await db.collection(ProposalRepository.collection).doc('p1').set({
    'status': 'pending', 'onCanvas': true, 'summary': 'Make room for the draft', 'reason': 'It is due on Friday.', 'createdAt': Timestamp.fromDate(_now),
    'changes': [
      _change('update', 'Gym', start: _at.add(const Duration(hours: 5)), was: _at, eventId: 'e1', why: 'after work'),
      _change('create', 'Draft', start: _at, why: 'peak hours'),
    ],
    ...proposal,
  });
};

Finder _key(String k) => find.byKey(ValueKey(k));

void main() {
  setUp(() {
    for (final panel in const ['uso', 'processing', 'rollouts', 'contexts']) {
      Prefs.set(panel, 'false');
    }
    Prefs.set('canvas', 'time');
  });
  Future<Map<String, dynamic>> proposal(FakeFirebaseFirestore db) async => (await docs(db, ProposalRepository.collection)).single;

  test('ghosts: a move keeps its lane, what is new takes a free one, a rejected part is gone; both orientations', () {
    final node = PlanNode(id: 'gym', kind: NodeKind.event, title: 'Gym', eventId: 'e1', startAt: _at, endAt: _at.add(const Duration(hours: 2)));
    final data = PlanData(nodes: {'gym': node});
    for (final vertical in [false, true]) {
      final view = CanvasView(timescale: true, vertical: vertical)..size = const Size(1000, 800);
      final a = view.timePos(_at), b = view.timePos(node.endAt!);
      final card = vertical ? Rect.fromLTRB(70, a, 400, b) : Rect.fromLTRB(a, 96, b, 136);
      final layout = CanvasLayout({'gym': NodeBox('gym', card, NodeShape.bar)}, ['gym'], vertical: vertical);
      Proposal p({List<int> skip = const []}) => Proposal.fromFields('p', {
        'status': 'pending', 'onCanvas': true, 'skip': skip,
        'changes': [
          {'action': 'update', 'title': 'Gym', 'eventId': 'e1', 'start': _at.add(const Duration(hours: 5)), 'end': _at.add(const Duration(hours: 7)), 'wasStart': _at, 'wasEnd': node.endAt},
          {'action': 'create', 'title': 'Draft', 'start': _at, 'end': _at.add(const Duration(hours: 2))},
          {'action': 'delete', 'title': 'Gym', 'eventId': 'e1', 'wasStart': _at, 'wasEnd': node.endAt},
        ],
      });
      final [move, make, drop] = placeProposal(p(), data, layout, view);
      expect(move.from, card);
      expect(vertical ? (move.to!.left, move.to!.top) : (move.to!.top, move.to!.left), (vertical ? 70 : 96, view.timePos(_at.add(const Duration(hours: 5)))));
      expect(make.from, null);
      if (!vertical) expect(make.to!.overlaps(card), isFalse);
      expect((drop.from, drop.to), (card, null));
      expect(placeProposal(p(skip: [0, 2]), data, layout, view).single.item.title, 'Draft');
    }
  });

  testWidgets('a proposal is drawn on the canvas with its reasons; Allow writes his answer once and wakes the server', (tester) async {
    final db = await pumpWorkspace(tester, seed: _seed());
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.byType(ProposalLayer), findsOneWidget);
    expect(_key('proposal-card'), findsOneWidget);
    expect(find.text('Make room for the draft'), findsOneWidget);
    expect(find.textContaining('peak hours'), findsWidgets);
    expect(find.textContaining('two minutes after you leave'), findsOneWidget);
    await tester.tap(_key('proposal-allow'));
    await settle(tester);
    expect((await proposal(db))['status'], 'accepted');
    expect((await docs(db, ProposalRepository.events)).single['proposalId'], 'p1');
    expect(find.text('Applying…'), findsOneWidget);
    // The server applied it.
    await db.doc('${ProposalRepository.collection}/p1').update({'status': 'committed', 'auto': false});
    await settle(tester);
    expect(_key('proposal-card'), findsNothing);
    expect(_key('away-card'), findsNothing); // he was there
    await unmount(tester);
  });

  testWidgets('part by part: the last answer settles it', (tester) async {
    final db = await pumpWorkspace(tester, seed: _seed());
    await tester.pump(const Duration(milliseconds: 500));
    Finder inCard(String k) => find.descendant(of: _key('proposal-card'), matching: _key(k));
    await tester.tap(inCard('proposal-reject-0'));
    await settle(tester);
    var p = await proposal(db);
    expect((p['status'], '${p['skip']}'), ('pending', '[0]'));
    expect(find.text('Allow 1'), findsOneWidget);
    expect(await docs(db, ProposalRepository.events), isEmpty);
    await tester.tap(inCard('proposal-allow-1'));
    await settle(tester);
    p = await proposal(db);
    expect((p['status'], '${p['allow']}'), ('accepted', '[1]'));
    await unmount(tester);
  });

  testWidgets('Reject; an answer that comes too late says so and changes nothing', (tester) async {
    final db = await pumpWorkspace(tester, seed: _seed());
    await tester.pump(const Duration(milliseconds: 500));
    final repo = ProposalRepository(db);
    await tester.tap(_key('proposal-reject'));
    await settle(tester);
    expect((await proposal(db))['status'], 'rejected');
    expect(_key('proposal-card'), findsNothing);
    await expectLater(repo.allow('p1'), throwsA(isA<ProposalSettled>()));
    expect((await proposal(db))['status'], 'rejected');
    await unmount(tester);
  });

  testWidgets('Advise holds it with his words', (tester) async {
    final db = await pumpWorkspace(tester, seed: _seed());
    await tester.pump(const Duration(milliseconds: 500));
    await tester.tap(_key('proposal-advise'));
    await settle(tester);
    await tester.enterText(_key('proposal-advice'), 'keep gym where it is');
    await tester.tap(_key('proposal-advice-send'));
    await settle(tester);
    final p = await proposal(db);
    expect((p['status'], p['advice']), ('advised', 'keep gym where it is'));
    await unmount(tester);
  });

  testWidgets('only he can allow it: says why, and that it waits', (tester) async {
    await pumpWorkspace(tester, seed: _seed(proposal: {'manual': ['"Gym": it has other people in it']}));
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.textContaining('Only you can allow this'), findsOneWidget);
    expect(find.textContaining('two minutes'), findsNothing);
    await unmount(tester);
  });

  testWidgets('while he was away: listed once, with Revert', (tester) async {
    final db = await pumpWorkspace(tester, seed: _seed(proposal: {'status': 'committed', 'auto': true, 'appliedAt': Timestamp.fromDate(_now)}));
    await tester.pump(const Duration(milliseconds: 500));
    expect((_key('away-card').evaluate().length, _key('proposal-card').evaluate().length), (1, 0));
    await tester.tap(_key('away-revert-p1'));
    await settle(tester);
    expect((await proposal(db))['revertAsked'], true);
    expect((await docs(db, ProposalRepository.events)).single['kind'], 'revert');
    expect(find.text('Reverting…'), findsOneWidget);
    await tester.tap(_key('away-ok'));
    await settle(tester);
    expect(_key('away-card'), findsNothing);
    await unmount(tester);
  });

  testWidgets('a phone: one line until opened; the same answers', (tester) async {
    final db = await pumpWorkspace(tester, size: const Size(390, 844), seed: _seed());
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('It is due on Friday.'), findsNothing);
    expect(_key('phone-add-event'), findsOneWidget);
    await tester.tap(_key('proposal-header'));
    await settle(tester);
    expect(find.text('It is due on Friday.'), findsOneWidget);
    await tester.tap(_key('proposal-allow'));
    await settle(tester);
    expect((await proposal(db))['status'], 'accepted');
    await unmount(tester);
  });

  testWidgets('presence: a beat a minute while visible, none while hidden', (tester) async {
    final db = FakeFirebaseFirestore();
    var beats = 0;
    db.doc(ProposalRepository.presence).snapshots().listen((d) => beats += d.exists ? 1 : 0);
    await tester.pumpWidget(ProviderScope(overrides: [firestoreProvider.overrideWithValue(db)], child: const ScreenPresence(child: SizedBox())));
    await tester.pump(const Duration(milliseconds: 10));
    expect(beats, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    await tester.pump(const Duration(minutes: 5));
    expect(beats, 1);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await unmount(tester);
  });
}
