import 'package:plan_core/plan_core.dart';
import 'package:test/test.dart';

final now = DateTime.utc(2026, 12, 22, 4);
var _n = 0;
String newId(String _) => 'x${_n++}';

PlanNode node(String id, NodeKind kind, {String? title, DateTime? at, int minutes = 60, DateTime? due, int? est, String? area, NodeStatus status = NodeStatus.planned, String? series}) => PlanNode(
  id: id, kind: kind, title: title ?? id, startAt: at, endAt: at == null || kind.isPoint ? null : at.add(Duration(minutes: minutes)),
  dueAt: due, estMinutes: est, area: area, status: status, seriesId: series, createdAt: now,
);

PlanData plan(List<PlanNode> nodes, [List<(String, String)> under = const [], List<PlanAnswer> answers = const []]) => PlanData(
  nodes: {for (final n in nodes) n.id: n},
  links: {for (final (p, c) in under) '$p>$c': PlanLink(id: '$p>$c', from: p, to: c, kind: LinkKind.breakdown)},
  answers: {for (final a in answers) a.key: a},
);

/// Goal → project → milestone → task → session, all as they should be.
PlanData whole() => plan(
  [
    node('g', NodeKind.goal), node('p', NodeKind.project, title: 'Atlas'), node('m', NodeKind.milestone, due: now.add(const Duration(days: 10))),
    node('t', NodeKind.task, title: 'Landing page copy', est: 120), node('s', NodeKind.session, est: 120),
  ],
  [('g', 'p'), ('p', 'm'), ('m', 't'), ('t', 's')],
);

PlanEdits edits(PlanData d) => PlanEdits(d, newId, clock: () => now);
List<PlanFinding> audit(PlanData d) => PlanAudit.of(d, now: now);
List<ProcessingEntry> list(PlanData d, [DateTime? at]) => PlanProcessing.of(d, now: at ?? now);

void main() {
  group('cascade', () {
    test('each level hangs from what the contract says, and from nothing else', () {
      const K = NodeKind.values;
      const allowed = {
        NodeKind.goal: <NodeKind>{},
        NodeKind.subgoal: {NodeKind.goal},
        NodeKind.strategy: {NodeKind.subgoal, NodeKind.goal},
        NodeKind.project: {NodeKind.strategy, NodeKind.subgoal, NodeKind.goal},
        NodeKind.milestone: {NodeKind.project},
        NodeKind.deliverable: {NodeKind.milestone, NodeKind.project},
        NodeKind.stratagem: {NodeKind.deliverable, NodeKind.milestone},
        NodeKind.task: {NodeKind.stratagem, NodeKind.deliverable, NodeKind.milestone},
        NodeKind.session: {NodeKind.task},
        NodeKind.event: <NodeKind>{}, NodeKind.decision: <NodeKind>{}, NodeKind.note: <NodeKind>{},
      };
      expect(allowed.keys, K);
      for (final c in K) {
        for (final p in K) {
          expect(Cascade.refuse(p, c) == null, allowed[c]!.contains(p), reason: '$p > $c');
        }
      }
      expect(Cascade.refuse(NodeKind.project, NodeKind.task), 'A Task goes under a Stratagem, a Deliverable or a Milestone, not under a Project.');
      expect(Cascade.refuse(NodeKind.goal, NodeKind.session), 'A Session goes under a Task, not under a Goal.');
      expect(Cascade.refuse(NodeKind.event, NodeKind.session), 'An Event stands alone: it is not part of a breakdown.');
    });

    test('a span outside the usual one is a hint, never a refusal', () {
      final m = node('m', NodeKind.milestone, due: now.add(const Duration(days: 900)));
      expect(Cascade.spanHint(m), 'Longer than a Milestone usually takes (4–12 months)');
      expect(PlanRules.node(m), isNull);
      expect(Cascade.spanHint(node('m', NodeKind.milestone, due: now.add(const Duration(days: 200)))), isNull);
      // Made today and due soon says nothing; a span that is given does.
      expect(Cascade.spanHint(node('d', NodeKind.deliverable, due: now.add(const Duration(days: 3)))), isNull);
      expect(Cascade.spanHint(node('d', NodeKind.deliverable, at: now, due: now.add(const Duration(days: 3)))), contains('Shorter'));
    });

    test('refuses only what a change makes wrong', () {
      final d = plan([node('p', NodeKind.project), node('t', NodeKind.task), node('t2', NodeKind.task), node('m', NodeKind.milestone)], [('p', 't')]);
      final (bad, _) = edits(d).createLink('p', 't2');
      expect(Cascade.refusal(d, bad), contains('a Deliverable or a Milestone'));
      final (good, _) = edits(d).createLink('m', 't2');
      expect(Cascade.refusal(d, good), isNull);
      // Already wrong: editing the task (even its kind) is not refused for it.
      expect(Cascade.refusal(d, edits(d).updateNodes([d.nodes['t']!.copyWith(title: 'x', kind: NodeKind.stratagem)])), isNull);
      // A dependency may join anything.
      final (dep, _) = edits(d).createLink('p', 't2', kind: LinkKind.dependency);
      expect(Cascade.refusal(d, dep), isNull);
      // A kind change that breaks a link which was right.
      final w = whole();
      expect(Cascade.refusal(w, edits(w).updateNodes([w.nodes['t']!.copyWith(kind: NodeKind.project)])), isNotNull);
      expect(Cascade.refusal(w, edits(w).convert({'t'}, NodeKind.project)), isNull);
    });
  });

  group('audit', () {
    test('a plan that adds up has nothing to say', () => expect(audit(whole()), isEmpty));

    test('finds work without a parent, and suggests the likely one', () {
      final d = whole();
      final x = plan([...d.nodes.values, node('s2', NodeKind.session, title: 'Landing page: write copy'), node('o', NodeKind.task, title: 'Taxes', area: 'admin')],
        [for (final l in d.links.values) (l.from, l.to)]);
      final f = audit(x).singleWhere((f) => f.reason == ProcessingReason.noParent);
      expect((f.reason, f.nodeIds.single, f.suggestion!.params['parentId']), (ProcessingReason.noParent, 's2', 't'));
    });

    test('one finding for alike children at the wrong level; an Event under a Task is a Session', () {
      final d = plan([
        node('g', NodeKind.goal), node('p', NodeKind.project), node('a', NodeKind.task), node('b', NodeKind.task),
        node('m', NodeKind.milestone), node('t', NodeKind.task), node('e', NodeKind.event, title: 'Lunch', at: now),
      ], [('g', 'p'), ('p', 'a'), ('p', 'b'), ('p', 'm'), ('m', 't'), ('t', 'e')]);
      final f = audit(d);
      expect(f.where((x) => x.reason == ProcessingReason.wrongLevel).map((x) => (x.reason, x.nodeIds.length, x.suggestion!.action)), [
        (ProcessingReason.wrongLevel, 1, 'convert'), (ProcessingReason.wrongLevel, 2, 'parent'),
      ]);
      expect(f.lastWhere((x) => x.reason == ProcessingReason.wrongLevel).suggestion!.params['parentId'], 'm');
      // Tasks of one parent without Sessions are one finding.
      expect(f.last.nodeIds, ['a', 'b']);
    });

    test('empty projects; milestones that are done, late or too full', () {
      final d = plan([
        node('g', NodeKind.goal), node('p', NodeKind.project), node('p2', NodeKind.project),
        node('done', NodeKind.milestone), node('d1', NodeKind.task, status: NodeStatus.done),
        node('full', NodeKind.milestone, due: now.add(const Duration(days: 2))), node('f1', NodeKind.task, est: 600),
        node('late', NodeKind.milestone, due: now.add(const Duration(days: 9))), node('l1', NodeKind.task, est: 60, due: now.add(const Duration(days: 12))),
        node('none', NodeKind.milestone, due: now.add(const Duration(days: 9))), node('n1', NodeKind.task),
      ], [('g', 'p'), ('g', 'p2'), for (final m in ['done', 'full', 'late', 'none']) ('p', m), ('done', 'd1'), ('full', 'f1'), ('late', 'l1'), ('none', 'n1')]);
      expect({for (final f in audit(d)) if (f.nodeIds.first.length > 2 || f.nodeIds.first == 'p2') f.nodeIds.single: f.detail}, {
        'done': 'everything under it is done', 'full': '10 h of work left, room for 8 h', 'late': '"l1" is planned after its date',
        'none': 'no estimates under it', 'p2': 'no Milestones under it',
      });
    });

    test('Events that read like work, by name and series; never a shift, a meal or a tagged event', () {
      final d = whole();
      PlanNode e(String id, String title, {int day = 1, String? series, int minutes = 60}) =>
          node(id, NodeKind.event, title: title, at: now.add(Duration(days: day)), series: series, minutes: minutes);
      final x = plan([
        ...d.nodes.values,
        e('e1', 'Landing page copy'), e('e2', 'Atlas: pricing table'), e('e3', 'Revise notes', series: 'r'), e('e4', 'Revise notes', series: 'r', day: 2),
        e('n1', 'Shift'), e('n2', 'Lunch prep'), e('n3', '[EVENT] Write-in poll'), e('n4', 'Finish line', minutes: 24 * 60), e('n5', 'Draft report', day: -2), e('n6', 'Guitar'),
      ], [for (final l in d.links.values) (l.from, l.to)]);
      final f = audit(x);
      expect([for (final y in f) (y.nodeIds, y.suggestion!.params['kind'], y.suggestion!.params['parentId'])], [
        (['e1'], 'session', 't'), (['e2'], 'task', 'm'), (['e3', 'e4'], 'task', null),
      ].map((r) => anyOf(predicate((v) => '$v' == '$r'))).toList());
      // Answered for the series: never again, for the ones to come either.
      final entry = PlanProcessing.of(x, now: now).firstWhere((y) => y.nodeIds.contains('e3'));
      final after = x.after(edits(x).isEvent(entry));
      expect(list(after).map((y) => y.nodeIds.first), ['e1', 'e2']);
    });
  });

  group('Processing list', () {
    test('what he put there comes first, with the audit\'s suggestion; done and snoozed ones go', () {
      final d = plan([node('g', NodeKind.goal), node('p', NodeKind.project), node('a', NodeKind.task, title: 'A'), node('b', NodeKind.task, title: 'B')], [('g', 'p'), ('p', 'a'), ('p', 'b')]);
      List<ProcessingEntry> list(PlanData d, [DateTime? at]) =>
          [for (final e in PlanProcessing.of(d, now: at ?? now)) if (e.reason != ProcessingReason.noChildren) e];
      expect(list(d).single.nodeIds, ['a', 'b']);
      final put = d.after(edits(d).process({'b'}));
      final l = list(put);
      expect([for (final e in l) (e.reason, e.nodeIds.join())], [(ProcessingReason.added, 'b'), (ProcessingReason.wrongLevel, 'a')]);
      expect(l.first.suggestion?.action, 'breakdown');
      final snoozed = d.after(edits(d).snooze(list(d).single, now.add(const Duration(days: 1))));
      expect(list(snoozed), isEmpty);
      expect(list(snoozed, now.add(const Duration(days: 2))).single.nodeIds, ['a', 'b']);
      final settled = d.after(edits(d).settle(list(d).single));
      expect(list(settled, now.add(const Duration(days: 90))), isEmpty);
    });

    test('one answer does not undo another about the same node', () {
      final d = plan([node('m', NodeKind.milestone)]);
      final a = d.after(edits(d).settle(list(d).single, answer: 'Leave it'));
      expect(list(a).single.reason, ProcessingReason.noChildren, reason: 'the next question, once where it belongs is settled');
      final b = a.after(edits(a).settle(list(a).single, answer: 'Leave it'));
      expect(list(b), isEmpty);
    });

    test('a settled structural question leaves the list on its own', () {
      final d = plan([node('g', NodeKind.goal), node('p', NodeKind.project), node('m', NodeKind.milestone), node('t', NodeKind.task)], [('g', 'p'), ('p', 'm')]);
      final asked = d.after(edits(d).process({'t'}, reason: ProcessingReason.noParent, by: 'tucson'));
      expect(list(asked).where((e) => e.nodeIds.contains('t')).single.item, isNotNull);
      final done = asked.after(edits(asked).setParent({'t'}, 'm'));
      expect(list(done).where((e) => e.nodeIds.contains('t') && e.reason == ProcessingReason.noParent), isEmpty);
    });
  });

  group('edits', () {
    test('an Event becomes a Session under a Task and keeps its time and Google event', () {
      final d = whole();
      final e = node('e', NodeKind.event, at: now).copyWith(source: NodeSources.calendar, calendarId: 'c', eventId: 'ev');
      final x = plan([...d.nodes.values, e], [for (final l in d.links.values) (l.from, l.to)]);
      final c = edits(x).convert({'e'}, NodeKind.session, parentId: 't');
      expect(Cascade.refusal(x, c), isNull);
      final after = x.after(c), n = after.nodes['e']!;
      expect((n.kind, n.startAt, n.eventId, n.isCalendarEvent), (NodeKind.session, now, 'ev', false));
      expect(after.links.values.where((l) => l.to == 'e').single.from, 't');
    });

    test('set parent moves a Task; a Session keeps the other Task it serves', () {
      final d = plan([node('p', NodeKind.project), node('m', NodeKind.milestone), node('t', NodeKind.task), node('t2', NodeKind.task), node('s', NodeKind.session)],
        [('p', 'm'), ('p', 't'), ('t', 's')]);
      final a = d.after(edits(d).setParent({'t'}, 'm'));
      expect(a.links.values.where((l) => l.to == 't').map((l) => l.from), ['m']);
      final b = a.after(edits(a).setParent({'s'}, 't2'));
      expect(b.links.values.where((l) => l.to == 's').map((l) => l.from).toSet(), {'t', 't2'});
    });

    test('a copy hangs where the original does', () {
      final d = whole();
      final (c, ids) = edits(d).duplicate({'s'}, 'c');
      expect(d.after(c).links.values.where((l) => l.to == ids.single).single.from, 't');
    });
  });

  group('processing apart from scheduling', () {
    test('processing breaks down level by level and never sets a time; what only needs a time is scheduling\'s', () {
      final d = plan([
        node('g', NodeKind.goal), node('p', NodeKind.project), node('m', NodeKind.milestone), node('d', NodeKind.deliverable),
        node('dl', NodeKind.deliverable, due: now.add(const Duration(days: 5))).copyWith(form: DeliverableForm.deadline),
        node('d2', NodeKind.deliverable), node('st', NodeKind.stratagem), node('d3', NodeKind.deliverable), node('t', NodeKind.task, est: 60), node('s', NodeKind.session, est: 60),
        node('far', NodeKind.task, est: 60, due: now.add(const Duration(days: 90))),
        node('new', NodeKind.goal), node('sg', NodeKind.subgoal), node('sy', NodeKind.strategy),
      ], [('g', 'p'), ('p', 'm'), ('m', 'd'), ('m', 'dl'), ('m', 'd2'), ('d2', 'st'), ('m', 'd3'), ('d3', 't'), ('t', 's'), ('d3', 'far'), ('new', 'sg'), ('sg', 'sy')]);
      expect({for (final f in audit(d)) if (f.reason == ProcessingReason.noChildren) f.nodeIds.single: f.detail},
          {'d': 'no Tasks under it', 'st': 'no Tasks under it', 'sy': 'no Projects under it'});
      expect(audit(d).every((f) => f.suggestion?.action != 'schedule'), isTrue);
      expect(SchedulingQueue.of(d, now: now).map((q) => q.node.id), ['s']);
      final off = d.after(edits(d).process({'s'}, reason: ProcessingReason.unscheduled, detail: 'overlaps'));
      expect(list(off).where((e) => e.nodeIds.contains('s')), isEmpty);
      expect(SchedulingQueue.of(off, now: now).single.detail, 'overlaps');
    });

    test('a simple Task gets one Session, a complex one several smaller ones; never twice', () {
      expect(SchedulingQueue.split(45), [45]);
      expect(SchedulingQueue.split(120), [120]);
      expect(SchedulingQueue.split(300), [100, 100, 100]);
      expect(SchedulingQueue.split(250), [85, 85, 80]);
      for (var m = 5; m < 1000; m += 7) {
        final s = SchedulingQueue.split(m);
        expect(s.fold(0, (a, b) => a + b), m);
        expect(s.every((x) => x <= 125), isTrue, reason: '$m: $s');
      }
      final d = plan([node('m', NodeKind.milestone), node('t', NodeKind.task, est: 300)], [('m', 't')]);
      final a = d.after(edits(d).addSessions('t'));
      final made = [for (final n in a.nodes.values) if (n.kind == NodeKind.session) n];
      expect(made.map((s) => (s.estMinutes, s.isTimed, s.title)), [(100, false, 't (1/3)'), (100, false, 't (2/3)'), (100, false, 't (3/3)')]);
      expect(edits(a).addSessions('t').isEmpty, isTrue);
      expect(PlanRules.refusal(d, edits(d).addSessions('t')), isNull);
    });

    test('Sessions choose their time in the Standing Order\'s order, each with the earliest date above it', () {
      final d = plan([
        node('g', NodeKind.goal), node('lo', NodeKind.project), node('hi', NodeKind.project).copyWith(priority: 3), node('ml', NodeKind.milestone, due: now.add(const Duration(days: 5))),
        node('mh', NodeKind.milestone), node('tl', NodeKind.task, due: now.add(const Duration(days: 9))), node('th', NodeKind.task), node('sl', NodeKind.session), node('s2', NodeKind.session).copyWith(sequence: 2), node('s1', NodeKind.session).copyWith(sequence: 1),
      ], [('g', 'lo'), ('g', 'hi'), ('lo', 'ml'), ('hi', 'mh'), ('ml', 'tl'), ('mh', 'th'), ('tl', 'sl'), ('th', 's2'), ('th', 's1')]);
      final q = SchedulingQueue.sessions(d, now: now);
      expect(q.map((x) => (x.session.id, x.thread.id)), [('s1', 'project:hi'), ('s2', 'project:hi'), ('sl', 'project:lo')]);
      expect(q.last.due, now.add(const Duration(days: 5)));
    });
  });

  group('what may have a time', () {
    final h = now.add(const Duration(days: 1));
    test('only a Milestone, a Deliverable, a Session and an Event', () {
      for (final k in NodeKind.values) {
        final ok = const {NodeKind.milestone, NodeKind.deliverable, NodeKind.session, NodeKind.event}.contains(k);
        expect(PlanRules.node(node('x', k, at: h)) == null, ok, reason: '$k with a time');
        expect(PlanRules.node(node('x', k).copyWith(source: NodeSources.calendar, eventId: 'e')) == null, ok, reason: '$k with an event');
        expect(PlanRules.node(node('x', k, due: h)), isNull, reason: '$k with a due date');
      }
    });

    test('no edit gives a Task a time: an edit, a move, a new node, a new kind, a merge, a copy, an undo', () {
      final d = whole();
      final t = d.nodes['t']!;
      String? no(Change c) => PlanRules.refusal(d, c);
      expect(no(edits(d).updateNodes([t.copyWith(startAt: h, endAt: h.add(const Duration(hours: 1)))])), contains('A Task takes no time'));
      expect(no(edits(d).move(nodes: [t.copyWith(startAt: h)])), contains('A Task takes no time'));
      expect(no(edits(d).createNode(kind: NodeKind.task, title: 'x', canvasId: 'c', x: 0, y: 0, startAt: h, linkFrom: 'm').$1), contains('A Task takes no time'));
      expect(no(edits(d).updateNodes([t.copyWith(source: NodeSources.calendar, calendarId: 'c', eventId: 'e')])), contains('A Task takes no time'));
      // Undo of something from before: a Task with a time, or a kind that is gone.
      final old = {...t.toFields(), 'startAt': h, 'model': 5};
      expect(no(Change('Undo', [DocWrite(PlanCollections.nodes, 't', before: t.toFields(), after: old)])), contains('A Task takes no time'));
      for (final k in ['feature', 'subtask']) {
        expect(no(Change('Undo', [DocWrite(PlanCollections.nodes, 't', before: t.toFields(), after: {...t.toFields(), 'kind': k})])), contains('is gone'));
      }
      // An Event that is work: its time goes to a Session of a new Task.
      final e = node('e', NodeKind.event, title: 'Pricing', at: h).copyWith(source: NodeSources.calendar, calendarId: 'c', eventId: 'ev');
      final x = plan([...d.nodes.values, e], [for (final l in d.links.values) (l.from, l.to)]);
      for (final kind in [NodeKind.task, NodeKind.session]) {
        final c = edits(x).convert({'e'}, kind, parentId: 'm');
        expect(PlanRules.refusal(x, c), isNull);
        final a = x.after(c), s = a.nodes['e']!;
        expect((s.kind, s.startAt, s.eventId), (NodeKind.session, h, 'ev'));
        final task = a.nodes[a.links.values.singleWhere((l) => l.to == 'e').from]!;
        expect((task.kind, task.title, task.isTimed), (NodeKind.task, 'Pricing', false));
        expect(a.links.values.singleWhere((l) => l.to == task.id).from, 'm');
      }
      expect(() => edits(x).convert({'e'}, NodeKind.goal), throwsA(isA<CascadeError>()));
      // The same thing as an open Task is not merged into it.
      final same = plan([...d.nodes.values, e.copyWith(title: 'Landing page copy')], [for (final l in d.links.values) (l.from, l.to)]);
      expect(Reconciler.matches(same), isEmpty);
      expect(audit(same).single.suggestion!.params, {'kind': 'session', 'parentId': 't'});
    });
  });

  group('Ironforge Sessions', () {
    final at = now.add(const Duration(days: 1));
    PlanData given() {
      final d = plan([...whole().nodes.values, node('x', NodeKind.session, at: at).copyWith(source: NodeSources.calendar, calendarId: 'c', eventId: 'ev')],
        [('g', 'p'), ('p', 'm'), ('m', 't'), ('t', 's'), ('t', 'x')]);
      return d.after(edits(d).assign({'t', 's', 'x'}, Executors.ironforge));
    }

    test('only Sessions; a planned start stays, the Google event goes; it takes none of his time', () {
      final d = given();
      expect((d.nodes['t']!.executor, d.nodes['s']!.isAgentWork, d.nodes['x']!.isAgentWork), (null, true, true));
      expect((d.nodes['x']!.startAt, d.nodes['x']!.eventId, d.nodes['x']!.takesTime), (at, null, false));
      expect(PlanNode.fromFields('x', d.nodes['x']!.toFields()).startAt, at);
      expect(PlanRules.node(d.nodes['x']!), isNull);
      expect(PlanRules.node(d.nodes['x']!.copyWith(source: NodeSources.calendar, eventId: 'e')), contains('no event'));
      expect(PlanRules.node(d.nodes['t']!.copyWith(executor: Executors.ironforge)), contains('Only a Session'));
    });

    test('back to him it needs a time of his own', () {
      final d = given(), a = d.after(edits(d).assign({'x'}, null));
      expect((a.nodes['x']!.isAgentWork, a.nodes['x']!.startAt), (false, null));
      expect(SchedulingQueue.of(a, now: now).map((q) => q.node.id), containsAll(['x']));
    });

    test('is not counted against his hours, nor reminded of', () {
      final d = given();
      expect(audit(d), isEmpty);
      final loose = d.after(edits(d).updateNodes([d.nodes['s']!.copyWith(estMinutes: 90000)]));
      expect(audit(loose), isEmpty);
      expect(const ReminderSettings().fires(d.nodes['x']!.copyWith(reminders: [const Reminder(minutes: 15)])), isEmpty);
    });

    test('is the default under software work, by the nearest answer above; he can say otherwise', () {
      final w = whole();
      final d = w.after(edits(w).updateNodes([w.nodes['p']!.copyWith(software: true)]));
      PlanNode made(PlanData d, {DateTime? start}) {
        final (c, id) = edits(d).createNode(kind: NodeKind.session, title: 'more', canvasId: 'c', x: 0, y: 0, linkFrom: 't', place: false, startAt: start);
        return d.after(c).nodes[id]!;
      }

      expect(made(w).isAgentWork, isFalse);
      expect(made(d).isAgentWork, isTrue);
      expect(made(d, start: at).isAgentWork, isFalse, reason: 'he drew it in his own time');
      final not = d.after(edits(d).updateNodes([d.nodes['t']!.copyWith(software: false)]));
      expect(made(not).isAgentWork, isFalse);
    });
  });

  group('outcome', () {
    test('round-trips; done closes the Session; each new one is a new turn for TUCSON', () {
      final d = whole();
      final a = d.after(edits(d).setOutcome('s', const SessionOutcome(result: OutcomeResult.done, text: 'Shipped', refs: ['forge:x.y'], asked: true)));
      final s = a.nodes['s']!;
      expect((s.status, s.outcome!.asked, s.outcome!.at, s.outcome!.refs.single), (NodeStatus.done, false, now, 'forge:x.y'));
      expect(PlanNode.fromFields('s', s.toFields()), s);
      final b = d.after(edits(d).setOutcome('s', const SessionOutcome(result: OutcomeResult.blocked, by: 'ironforge')));
      expect((b.nodes['s']!.status, b.nodes['s']!.outcome!.by), (NodeStatus.planned, 'ironforge'));
      expect(edits(d).setOutcome('t', const SessionOutcome(result: OutcomeResult.done)).isEmpty, isTrue, reason: 'a Task has none');
      expect(PlanRules.node(d.nodes['t']!.copyWith(outcome: const SessionOutcome(result: OutcomeResult.done))), contains('Only a Session'));
      expect(SessionOutcome.parse({'result': 'maybe'}), isNull);
    });
  });

  group('references', () {
    test('soc: a block, or the older path; nothing else', () {
      for (final ok in ['soc:k3fabc012xyz', 'soc:vral-altos/specs/x.md', 'soc:vral-altos/specs/x.md#Planning levels']) {
        expect(Refs.isSoc(ok), isTrue, reason: ok);
      }
      for (final bad in ['k3fabc012xyz', 'soc:', 'soc:short', 'soc:3abcabcabcab', 'tucson:k3fabc012xyz', 'https://x.y']) {
        expect(Refs.isSoc(bad), isFalse, reason: bad);
      }
      expect(Refs.forge('forge:demo.first-one.summary'), (session: 'demo.first-one', field: 'summary'));
      expect(Refs.forge('forge:demo'), isNull);
      expect('${Refs.link('forge:demo.one')}', 'https://genie.vraltos.dev/?ref=forge%3Ademo.one');
      expect(Refs.link('http://x'), isNull);
      expect(PlanRules.node(node('p', NodeKind.project).copyWith(soc: 'x')), contains('soc'));
      final d = node('d', NodeKind.deliverable).copyWith(form: DeliverableForm.feature, soc: 'soc:k3fabc012xyz', software: true);
      expect(PlanNode.fromFields('d', d.toFields()), d);
      expect((d.label, PlanNode.fromFields('o', const {'kind': 'feature'}).form), ('Feature', DeliverableForm.feature));
    });
  });
}
