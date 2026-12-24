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
    test('allows the levels in order, a Feature and a Subtask between, and nothing else', () {
      for (final (p, c) in const [
        (NodeKind.goal, NodeKind.project), (NodeKind.project, NodeKind.milestone), (NodeKind.milestone, NodeKind.task), (NodeKind.milestone, NodeKind.feature),
        (NodeKind.feature, NodeKind.task), (NodeKind.task, NodeKind.subtask), (NodeKind.task, NodeKind.session), (NodeKind.subtask, NodeKind.session),
      ]) {
        expect(Cascade.refuse(p, c), isNull, reason: '$p > $c');
      }
      expect(Cascade.refuse(NodeKind.project, NodeKind.task), 'A Task goes under a Milestone or a Feature, not under a Project.');
      expect(Cascade.refuse(NodeKind.goal, NodeKind.session), 'A Session goes under a Task or a Subtask, not under a Goal.');
      expect(Cascade.refuse(NodeKind.task, NodeKind.event), 'An Event stands alone: it is not part of a breakdown, not under a Task.');
      expect(Cascade.refuse(NodeKind.event, NodeKind.session), 'An Event stands alone: it is not part of a breakdown.');
    });

    test('refuses only what a change makes wrong', () {
      final d = plan([node('p', NodeKind.project), node('t', NodeKind.task), node('t2', NodeKind.task), node('m', NodeKind.milestone)], [('p', 't')]);
      final (bad, _) = edits(d).createLink('p', 't2');
      expect(Cascade.refusal(d, bad), contains('Milestone or a Feature'));
      final (good, _) = edits(d).createLink('m', 't2');
      expect(Cascade.refusal(d, good), isNull);
      // Already wrong: editing the task (even its kind) is not refused for it.
      expect(Cascade.refusal(d, edits(d).updateNodes([d.nodes['t']!.copyWith(title: 'x', kind: NodeKind.subtask)])), isNull);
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
      final f = audit(x).single;
      expect((f.reason, f.nodeIds.single, f.suggestion!.params['parentId']), (ProcessingReason.noParent, 's2', 't'));
    });

    test('one finding for alike children at the wrong level; an Event under a Task is a Session', () {
      final d = plan([
        node('g', NodeKind.goal), node('p', NodeKind.project), node('a', NodeKind.task), node('b', NodeKind.task),
        node('m', NodeKind.milestone), node('t', NodeKind.task), node('e', NodeKind.event, title: 'Lunch', at: now),
      ], [('g', 'p'), ('p', 'a'), ('p', 'b'), ('p', 'm'), ('m', 't'), ('t', 'e')]);
      final f = audit(d);
      expect(f.map((x) => (x.reason, x.nodeIds.length, x.suggestion!.action)), [
        (ProcessingReason.wrongLevel, 1, 'convert'), (ProcessingReason.wrongLevel, 2, 'parent'),
      ]);
      expect(f.last.suggestion!.params['parentId'], 'm');
    });

    test('empty projects; milestones that are done, late or too full', () {
      final d = plan([
        node('g', NodeKind.goal), node('p', NodeKind.project), node('p2', NodeKind.project),
        node('done', NodeKind.milestone), node('d1', NodeKind.task, status: NodeStatus.done),
        node('full', NodeKind.milestone, due: now.add(const Duration(days: 2))), node('f1', NodeKind.task, est: 600),
        node('late', NodeKind.milestone, due: now.add(const Duration(days: 9))), node('l1', NodeKind.task, est: 60, due: now.add(const Duration(days: 12))),
        node('none', NodeKind.milestone, due: now.add(const Duration(days: 9))), node('n1', NodeKind.task),
      ], [('g', 'p'), ('g', 'p2'), for (final m in ['done', 'full', 'late', 'none']) ('p', m), ('done', 'd1'), ('full', 'f1'), ('late', 'l1'), ('none', 'n1')]);
      expect({for (final f in audit(d)) f.nodeIds.single: f.detail}, {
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
      expect(list(done).where((e) => e.nodeIds.contains('t')), isEmpty);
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

  group('agent work', () {
    PlanData given([bool timed = true]) {
      final d = plan(
        [...whole().nodes.values, if (timed) node('x', NodeKind.session, at: now.add(const Duration(days: 1)))],
        [('g', 'p'), ('p', 'm'), ('m', 't'), ('t', 's'), if (timed) ('t', 'x')],
      );
      return d.after(edits(d).assign({'t', 's', if (timed) 'x'}, Executors.ironforge));
    }

    test('leaves the schedule, and keeps its order and due date', () {
      final d = given();
      expect(d.nodes['x']!.isAgentWork, isTrue);
      expect(d.nodes['x']!.startAt, isNull);
      expect(d.nodes['x']!.canSchedule, isFalse);
      expect(Uso.of(d, now: now).projects.single.tasks.map((i) => i.node.id), containsAll(['t', 's', 'x']));
      // However a time gets on it, it is not stored; and it survives storage.
      final f = d.nodes['s']!.copyWith(startAt: now).toFields();
      expect(f['startAt'], isNull);
      expect(PlanNode.fromFields('s', f).isAgentWork, isTrue);
    });

    test('is never asked about, counted or reminded of', () {
      final d = given(false);
      // Without a parent, and with more hours than its milestone has room for.
      final loose = PlanData(nodes: {...d.nodes, 'o': node('o', NodeKind.task, est: 9000).copyWith(executor: Executors.ironforge)}, links: d.links);
      expect(audit(loose), isEmpty);
      const s = ReminderSettings();
      expect(s.fires(d.nodes['s']!.copyWith(dueAt: now.add(const Duration(days: 2)), reminders: [const Reminder(minutes: 15)])), isEmpty);
      final asked = ProcessingItem(nodeId: 's', reason: ProcessingReason.added, createdAt: now);
      expect(asked.isOpen(d.nodes['s'], now), isFalse);
    });

    test('what is made under it is agent work too; it can be his again', () {
      final d = given(false);
      final (c, id) = edits(d).createNode(kind: NodeKind.session, title: 'more', canvasId: 'c', x: 0, y: 0, linkFrom: 't', place: false);
      expect(d.after(c).nodes[id]!.isAgentWork, isTrue);
      expect(d.after(edits(d).assign({'t'}, null)).nodes['t']!.isAgentWork, isFalse);
    });
  });
}
