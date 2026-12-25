import 'dart:math';

import 'package:plan_core/plan_core.dart';
import 'package:test/test.dart';

/// What the control bar's views ask of the plan: the Standing Order put in
/// order by hand, today, the breakdown.
void main() {
  final now = DateTime(2026, 12, 28, 10, 30);
  DateTime at(int h, [int m = 0]) => DateTime(2026, 12, 28, h, m);
  var made = 0;
  PlanEdits edits(PlanData d) => PlanEdits(d, (_) => 'new${made++}', clock: () => now);
  PlanNode n(String id, NodeKind k, {double? seq, String? area, DateTime? start, DateTime? end, DateTime? due, int? est, NodeStatus status = NodeStatus.planned, String? executor, SessionOutcome? outcome}) =>
      PlanNode(id: id, kind: k, title: id, sequence: seq, area: area, startAt: start, endAt: end, dueAt: due, estMinutes: est, status: status, executor: executor, outcome: outcome);
  PlanData plan(List<PlanNode> nodes, List<String> under, {List<String> waits = const []}) => PlanData(
    nodes: {for (final x in nodes) x.id: x},
    links: {
      for (final u in under) u: PlanLink(id: u, from: u.split('>').first, to: u.split('>').last, kind: LinkKind.breakdown),
      for (final u in waits) 'w$u': PlanLink(id: 'w$u', from: u.split('>').first, to: u.split('>').last, kind: LinkKind.dependency),
    },
  );
  // Two projects with a Milestone and Deliverables each, and an area.
  final two = plan([
    n('p', NodeKind.project), n('q', NodeKind.project), n('m', NodeKind.milestone), n('k', NodeKind.milestone),
    n('a', NodeKind.deliverable), n('b', NodeKind.deliverable), n('c', NodeKind.deliverable), n('x', NodeKind.deliverable),
    n('t1', NodeKind.task), n('t2', NodeKind.task), n('u1', NodeKind.task), n('home', NodeKind.task, area: 'home'),
    n('s1', NodeKind.session, status: NodeStatus.done), n('s2', NodeKind.session),
  ], ['p>m', 'q>k', 'm>a', 'm>b', 'm>c', 'k>x', 'a>t1', 'a>t2', 'x>u1', 't1>s1', 't1>s2']);

  Map<String, List<String>> columns(PlanData d) => {
    for (final t in Uso.of(d, now: now, horizon: null).threads) t.id: [for (final i in t.items) ...[i.node.id, for (final x in i.tasks) '.${x.node.id}']],
  };
  PlanData move(PlanData d, String id, String thread, {String? under, String? after}) =>
      d.after(edits(d).moveInOrder(id, UsoPlace(thread, under: under, after: after), now: now));

  group('order by hand', () {
    test('within a column: one entry goes between two others and only it is written, once they are numbered', () {
      var d = move(two, 'c', 'project:p');
      expect(columns(d)['project:p'], ['c', 'a', '.t1', '.t2', 'b']);
      d = d.after(edits(d).reorder(['c', 'a', 'b']));
      final c = edits(d).moveInOrder('b', const UsoPlace('project:p', after: 'c'), now: now);
      expect([for (final w in c.writes) (w.id, w.after!['sequence'])], [('b', 1.5)]);
      expect(columns(d.after(c))['project:p'], ['c', 'b', 'a', '.t1', '.t2']);
    });

    test('to another column: it hangs there by the same link, beside its neighbour', () {
      final c = edits(two).moveInOrder('b', const UsoPlace('project:q', after: 'x'), now: now);
      final d = two.after(c);
      expect(columns(d), {'project:p': ['a', '.t1', '.t2', 'c'], 'project:q': ['x', '.u1', 'b'], 'area:home': ['home']});
      expect(d.links['m>b']!.from, 'k');
      expect(d.links.length, two.links.length);
      expect(PlanRules.refusal(two, c), isNull);
    });

    test('a Task goes to another Deliverable, to an area and back; a Deliverable does not leave its project for an area', () {
      var d = move(two, 't2', 'project:q', under: 'x');
      expect(columns(d)['project:q'], ['x', '.t2', '.u1']);
      d = move(d, 't2', 'area:home', after: 'home');
      expect(columns(d)['area:home'], ['home', 't2']);
      expect(d.links.values.where((l) => l.to == 't2'), isEmpty);
      d = move(d, 't2', 'project:p', under: 'a', after: 't1');
      expect(columns(d)['project:p'], ['a', '.t1', '.t2', 'b', 'c']);
      expect(d.nodes['t2']!.area, isNull);
      expect(() => move(two, 'b', 'area:home'), throwsA(isA<CascadeError>()));
      expect(() => move(two, 'b', 'project:q', under: 'x'), throwsA(isA<CascadeError>()));
    });

    test('what depends on another cannot go before it, and says so; around it the order is as he puts it', () {
      final d = plan([for (final (i, x) in ['a', 'b', 'c', 'e'].indexed) n(x, NodeKind.task, area: 'home', seq: [5.0, 1.0, 6.0, 7.0][i])], [], waits: ['a>b']);
      expect(columns(d)['area:home'], ['a', 'b', 'c', 'e']);
      expect(() => move(d, 'b', 'area:home'), throwsA(predicate((e) => '$e'.contains('"a" has to come first'))));
      expect(() => move(d, 'a', 'area:home', after: 'b'), throwsA(isA<CascadeError>()));
      expect(columns(move(d, 'e', 'area:home', after: 'b'))['area:home'], ['a', 'b', 'e', 'c']);
      expect(columns(move(d, 'e', 'area:home', after: 'a'))['area:home'], ['a', 'e', 'b', 'c']);
    });

    test('hundreds of moves, two devices from the same plan at once: nothing is lost or doubled, and nothing gets a time', () {
      final r = Random(7);
      var d = two;
      List<String> entries(PlanData d) => [for (final c in columns(d).values) for (final e in c) e.replaceFirst('.', '')]..sort();
      final all = entries(two);
      Change? any(PlanData d) {
        final u = Uso.of(d, now: now, horizon: null), t = u.threads[r.nextInt(u.threads.length)];
        final id = all[r.nextInt(all.length)];
        final over = r.nextBool() ? null : t.items.where((i) => i.node.kind == NodeKind.deliverable).firstOrNull;
        final list = [for (final i in over?.tasks ?? t.items) if (i.node.id != id) i.node.id];
        try {
          return edits(d).moveInOrder(id, UsoPlace(t.id, under: over?.node.id, after: list.isEmpty || r.nextInt(3) == 0 ? null : list[r.nextInt(list.length)]), now: now);
        } on CascadeError {
          return null;
        }
      }

      // The second device's change is built on the plan before the first's,
      // and written as the repository does: only the fields it changed.
      PlanData late(PlanData d, Change c) => d.after(Change(c.label, [
        for (final w in c.writes)
          if (w.after == null || w.before == null)
            w
          else
            DocWrite(w.collection, w.id, after: {
              ...switch (w.collection) { PlanCollections.nodes => d.nodes[w.id]!.toFields(), PlanCollections.links => d.links[w.id]?.toFields() ?? w.after!, _ => w.after! },
              for (final k in w.after!.keys) if ('${w.after![k]}' != '${w.before![k]}') k: w.after![k],
            }),
      ]));
      var moves = 0;
      for (var i = 0; i < 400; i++) {
        final one = any(d), other = any(d);
        for (final c in [?one, ?other]) {
          expect(PlanRules.refusal(d, c), isNull);
          d = late(d, c);
          moves++;
        }
        expect(entries(d), all, reason: 'after $i');
      }
      expect(moves, greaterThan(300));
      expect(d.nodes.values.where((n) => n.isTimed), isEmpty);
    });
  });

  group('threads', () {
    Uso uso(PlanData d) => Uso.of(d, now: now, horizon: null);
    test('ordered, renamed, hidden, merged as one order, and apart again', () {
      var d = two.after(edits(two).moveThread(uso(two), 'area:home', before: 'project:p'));
      expect([for (final t in uso(d).threads) t.id], ['area:home', 'project:p', 'project:q']);
      d = d.after(edits(d).moveThread(uso(d), 'area:home'));
      expect([for (final t in uso(d).threads) t.id], ['project:p', 'project:q', 'area:home']);
      d = d.after(edits(d).renameThread(uso(d), 'project:q', ' Second '));
      d = d.after(edits(d).hideThread(uso(d), 'project:p'));
      expect([for (final t in uso(d).shown) t.name], ['Second', 'Home']);
      expect([for (final t in uso(d).hidden) t.id], ['project:p']);
      expect(uso(d).tasks.map((t) => t.$1.id), contains('t1')); // still scheduled
      d = d.after(edits(d).hideThread(uso(d), 'project:p', hidden: false));
      d = d.after(edits(d).mergeThreads(uso(d), 'project:p', into: 'project:q'));
      expect(columns(d), {'project:q': ['x', '.u1', 'a', '.t1', '.t2', 'b', 'c'], 'area:home': ['home']});
      d = move(d, 'x', 'project:q', after: 'b');
      expect(columns(d)['project:q'], ['a', '.t1', '.t2', 'b', 'x', '.u1', 'c']);
      expect(d.threads.problem, isNull);
      expect(ThreadSettings.fromFields(d.threads.toFields()), d.threads);
      d = d.after(edits(d).splitThread(uso(d), 'project:q'));
      expect(columns(d).keys, ['project:q', 'project:p', 'area:home']);
    });

    test('the share done: a Deliverable\'s Tasks, a Task\'s Sessions', () {
      final d = two.after(edits(two).updateNodes([two.nodes['t2']!.copyWith(status: NodeStatus.done)]));
      final a = uso(d).threads.first.items.first;
      expect((a.share, a.tasks.single.share), ((done: 1, total: 2), (done: 1, total: 2)));
    });
  });

  test('today: by time, now and next, Ironforge apart; late, failed and overdue ones', () {
    final d = plan([
      n('past', NodeKind.session, start: at(8), end: at(9)), n('on', NodeKind.session, start: at(10), end: at(11)),
      n('soon', NodeKind.event, start: at(12), end: at(13)), n('last', NodeKind.event, start: at(20), end: at(21)),
      n('trip', NodeKind.event, start: DateTime(2026, 12, 27), end: DateTime(2026, 12, 30)),
      n('ship', NodeKind.deliverable, due: at(18)), n('mile', NodeKind.milestone, start: at(0)),
      n('ifs', NodeKind.session, start: at(9), end: at(12), executor: Executors.ironforge),
      n('tomorrow', NodeKind.session, start: DateTime(2026, 12, 29), end: DateTime(2026, 12, 29, 1)),
      n('gone', NodeKind.event, start: at(9), end: at(10), status: NodeStatus.dropped),
      n('task', NodeKind.task, due: DateTime(2026, 12, 20)),
      n('bad', NodeKind.session, start: at(7), end: at(8), outcome: SessionOutcome(result: OutcomeResult.failed, at: at(8))),
    ], []);
    final t = Today.of(d, now: now);
    expect([for (final e in t.entries) (e.node.id, e.phase.name)], [
      ('mile', 'later'), ('trip', 'later'), ('bad', 'past'), ('past', 'past'), ('on', 'now'), ('soon', 'next'), ('ship', 'later'), ('last', 'later'),
    ]);
    expect([for (final e in t.agents) (e.node.id, e.phase.name)], [('ifs', 'now')]);
    expect([for (final x in t.late) x.id], ['past']);
    expect([for (final x in t.overdue) x.id], contains('task'));
    expect([for (final x in Today.failedSessions(d, now: now)) x.id], ['bad']);
    expect(Today.of(PlanData(), now: now).isEmpty, isTrue);
  });

  group('breakdown', () {
    test('roots, children in order, and what is missing or too coarse', () {
      final d = plan([
        n('p', NodeKind.project), n('m', NodeKind.milestone), n('d', NodeKind.deliverable), n('e', NodeKind.deliverable),
        n('t', NodeKind.task, est: 600), n('s', NodeKind.session, est: 200), n('loose', NodeKind.task, area: 'home'),
      ], ['p>m', 'm>d', 'm>e', 'd>t', 't>s'], waits: ['e>d']);
      final b = Breakdown(d, now: now);
      expect([for (final x in b.roots) x.id], ['p', 'loose']);
      expect([for (final x in b.children('m')) x.id], ['e', 'd']);
      expect([for (final x in b.path('t')) x.id], ['p', 'm', 'd']);
      expect((b.gap('e')!.text, b.gap('t')!.kind, b.gap('s')!.kind, b.gap('d')), ('No Tasks yet', GapKind.coarse, GapKind.coarse, null));
      expect((b.gapsUnder('p'), b.readyToSchedule('d'), b.readyToSchedule('e')), (3, true, false));
    });

    test('children are added, moved and put in order without ever getting a time', () {
      var d = two;
      final (add, id) = edits(d).addChild('a', 'Between', after: 't1');
      d = d.after(add);
      expect([for (final x in Breakdown(d, now: now).children('a')) x.id], ['t1', id, 't2']);
      expect((d.nodes[id]!.kind, d.nodes[id]!.isTimed), (NodeKind.task, false));
      final (under, s) = edits(d).addChild(id, 'Sit down');
      d = d.after(under);
      expect(d.nodes[s]!.kind, NodeKind.session);
      expect(() => edits(d).addChild(s, 'No'), throwsA(isA<CascadeError>()));
      d = d.after(edits(d).moveChild(id, 'b'));
      expect([for (final x in Breakdown(d, now: now).children('b')) x.id], [id]);
      expect(Breakdown(d, now: now).children('a').length, 2);
      expect(() => edits(d).moveChild('b', 'a'), throwsA(isA<CascadeError>()));
      expect(d.nodes.values.where((n) => n.isTimed || n.eventId != null), isEmpty);
    });

    test('a Session of two Tasks leaves only the one it is moved from', () {
      final d = plan([for (final t in ['t', 'u', 'v']) n(t, NodeKind.task, area: 'home'), n('s', NodeKind.session)], ['t>s', 'u>s']);
      final m = d.after(edits(d).moveChild('s', 'v', from: 'u'));
      expect({for (final l in m.links.values) l.from}, {'t', 'v'});
      final back = m.after(edits(m).moveChild('s', 't', from: 'v'));
      expect({for (final l in back.links.values) l.from}, {'t', 'v'}); // it is under t already
    });

    test('a proposed breakdown: read, changed, accepted as one change, or rejected; a level that does not fit is left out', () {
      final d = two.after(edits(two).process({'b'}, by: 'tucson', suggestion: const ProcessingSuggestion(action: 'breakdown', text: 'x', params: {
        'children': [{'title': 'One', 'kind': 'task', 'estMinutes': 60, 'startAt': '2026-12-28T10:00:00Z'}, {'title': 'Two'}, {'title': 'No', 'kind': 'goal'}, 'Three'],
      })));
      final list = Breakdown.proposed(d, 'b', now);
      expect([for (final c in list) (c.title, c.kind.name, c.estMinutes)], [('One', 'task', 60), ('Two', 'task', null), ('Three', 'task', null)]);
      final yes = d.after(edits(d).acceptBreakdown('b', [list[0].copyWith(title: 'First'), list[2]]));
      final kids = Breakdown(yes, now: now).children('b');
      expect([for (final k in kids) (k.title, k.estMinutes, k.startAt)], [('First', 60, null), ('Three', null, null)]);
      expect(Breakdown.proposed(yes, 'b', now), isEmpty);
      expect(Breakdown.proposed(d.after(edits(d).rejectBreakdown('b')), 'b', now), isEmpty);
    });
  });
}
