import 'package:plan_core/plan_core.dart';
import 'package:test/test.dart';


PlanNode n(String id, NodeKind kind, {NodeStatus status = NodeStatus.planned, DateTime? start, DateTime? end, DateTime? due, int priority = 0}) =>
    PlanNode(id: id, kind: kind, title: id, status: status, startAt: start, endAt: end, dueAt: due, priority: priority);

PlanLink l(String id, String from, String to, LinkKind kind, [BranchOutcome outcome = BranchOutcome.pending]) =>
    PlanLink(id: id, from: from, to: to, kind: kind, outcome: outcome);

PlanData plan(List<PlanNode> nodes, List<PlanLink> links) => PlanData(
  nodes: {for (final x in nodes) x.id: x},
  links: {for (final x in links) x.id: x},
);

void main() {
  final now = DateTime(2026, 11, 18, 10); // a Wednesday

  group('Processing', () {
    final s = n('s', NodeKind.session, start: now, end: now.add(const Duration(hours: 1)))
        .copyWith(source: NodeSources.calendar, calendarId: 'work', eventId: 'e', notes: 'keep');
    PlanData data() => PlanData(
      nodes: {'s': s, 'u': n('u', NodeKind.task)},
      links: {'d': l('d', 'u', 's', LinkKind.dependency)},
      canvases: const {
        'f': PlanCanvas(id: 'f', name: 'Plan', kind: CanvasKind.flow),
        't': PlanCanvas(id: 't', name: 'Schedule', kind: CanvasKind.timescale),
      },
      placements: const {
        'f__s': Placement(canvasId: 'f', nodeId: 's', x: 1, y: 1),
        't__s': Placement(canvasId: 't', nodeId: 's', x: 1, y: 1),
      },
    );
    test('unschedule: the times go, the object stays with its notes, links and Flow card; its Google event is named', () {
      final d = data();
      final edits = PlanEdits(d, (_) => 'id', clock: () => now);
      expect(edits.scheduledEvents({'s', 'u'}).map((x) => x.id), ['s']);
      final c = edits.unschedule({'s', 'u'});
      final a = d.after(c);
      final node = a.nodes['s']!;
      expect((node.isTimed, node.eventId, node.calendarId, node.notes), (false, null, 'work', 'keep'));
      expect(a.nodes.keys, {'s', 'u'});
      expect(a.links.keys, {'d'});
      expect(a.placements.keys, {'f__s'});
      expect(a.openProcessing(now).map((i) => (i.nodeId, i.reason)), [('s', ProcessingReason.unscheduled)]);
      expect(a.after(c.inverse).nodes['s']!.copyWith(updatedAt: null), s);
      expect(a.after(c.inverse).processing, isEmpty);
    });

    test('an item closes when its node has a time again, is done, snoozed, or closed; deleting the node takes it along', () {
      final d = data();
      final a = d.after(PlanEdits(d, (_) => 'id', clock: () => now).unschedule({'s'}));
      final edits = PlanEdits(a, (_) => 'id', clock: () => now);
      expect(a.after(edits.updateNodes([a.nodes['s']!.copyWith(startAt: now)])).openProcessing(now), isEmpty);
      final item = a.processing['s']!;
      expect(a.after(edits.updateProcessing([item.copyWith(doneAt: now)])).openProcessing(now), isEmpty);
      final snoozed = a.after(edits.updateProcessing([item.copyWith(snoozedUntil: now.add(const Duration(days: 1)))]));
      expect(snoozed.openProcessing(now), isEmpty);
      expect(snoozed.openProcessing(now.add(const Duration(days: 2))), hasLength(1));
      expect(a.after(edits.deleteNodes({'s'})).processing, isEmpty);
      expect(a.after(edits.process({'u'}, detail: 'break it down')).openProcessing(now), hasLength(2));
    });

    test('round-trip, and unknown reasons are read', () {
      final i = ProcessingItem(
        nodeId: 'a', reason: ProcessingReason.noParent, detail: 'why', by: 'tucson', createdAt: now,
        suggestion: const ProcessingSuggestion(action: 'parent', text: 'Under x', params: {'parentId': 'x'}),
      );
      expect(ProcessingItem.fromFields('a', i.toFields()), i);
      expect(ProcessingItem.fromFields('a', {'reason': 'later'}).reason, ProcessingReason.added);
    });
  });

  group('models', () {
    test('round-trip through plain fields', () {
      final node = n('a', NodeKind.milestone, start: now, due: now, priority: 2).copyWith(notes: 'x');
      expect(PlanNode.fromFields('a', node.toFields()), node);
      final link = l('l', 'a', 'b', LinkKind.branch, BranchOutcome.taken).copyWith(condition: 'rain');
      expect(PlanLink.fromFields('l', link.toFields()), link);
      const canvas = PlanCanvas(id: 'c', name: 'Plan', kind: CanvasKind.timescale, pxPerHour: 30, viewX: 5);
      expect(PlanCanvas.fromFields('c', canvas.toFields()), canvas);
      const p = Placement(canvasId: 'c', nodeId: 'a', x: 1, y: 2);
      expect(Placement.fromFields(p.toFields()), p);
      expect(p.id, 'c__a');
    });

    test('calendar provenance round-trips; ids for mirrored events are stable and safe', () {
      const n = PlanNode(id: 'x', kind: NodeKind.event, title: 'Standup', source: NodeSources.calendar,
          calendarId: 'a@group.calendar.google.com', eventId: 'ev_1', link: 'https://x');
      expect(PlanNode.fromFields('x', n.toFields()), n);
      expect(n.isFromCalendar, isTrue);
      expect(const PlanNode(id: 'y', kind: NodeKind.task, title: 't').toFields().containsKey('source'), isFalse);
      final id = calendarNodeId('a@group.calendar.google.com', 'ev_1');
      expect(id, calendarNodeId('a@group.calendar.google.com', 'ev_1'));
      expect(id, isNot(calendarNodeId('b@group.calendar.google.com', 'ev_1')));
      expect(id, matches(RegExp(r'^gcal_[0-9a-f]+_ev_1$')));
    });

    test('change log entries round-trip; drift is detected; copies of calendar events are ordinary', () {
      final change = Change('Edit', [
        DocWrite(PlanCollections.nodes, 'a', before: {'title': 'A'}, after: {'title': 'B', 'startAt': now}),
      ]);
      final entry = AgentChange(id: 'c', summary: 's', reason: 'r', at: now, change: change);
      final back = AgentChange.fromFields('c', entry.toFields());
      expect(back.change.writes.single.after, {'title': 'B', 'startAt': now});
      expect(back.driftedPaths({'tucson_plan_nodes/a': {'title': 'B', 'startAt': now, 'updatedAt': now}}), isEmpty);
      expect(back.driftedPaths({'tucson_plan_nodes/a': {'title': 'C', 'startAt': now}}), ['tucson_plan_nodes/a']);
      expect(back.driftedPaths({'tucson_plan_nodes/a': null}), ['tucson_plan_nodes/a']);
      expect(change.inverse.writes.single.after, {'title': 'A'});

      final data = PlanData(nodes: {
        'e': const PlanNode(id: 'e', kind: NodeKind.event, title: 'E', source: NodeSources.calendar, calendarId: 'p', eventId: '1'),
      });
      var i = 0;
      final edits = PlanEdits(data, (_) => 'n${i++}', clock: () => now);
      final (dup, _) = edits.duplicate({'e'}, 'k');
      expect(dup.writes.single.after!.containsKey('source'), isFalse);
      expect(edits.deleteNodes({'e'}).writes, isEmpty); // the calendar owns it
    });

    test('autoPosition: beside the parent, below its children; else below everything', () {
      final data = PlanData(nodes: {
        'p': const PlanNode(id: 'p', kind: NodeKind.project, title: 'P'),
        'c': const PlanNode(id: 'c', kind: NodeKind.task, title: 'C'),
      }, links: {
        'l': const PlanLink(id: 'l', from: 'p', to: 'c', kind: LinkKind.breakdown),
      }, placements: {
        'k__p': const Placement(canvasId: 'k', nodeId: 'p', x: 0, y: 0),
        'k__c': const Placement(canvasId: 'k', nodeId: 'c', x: 336, y: 10),
      });
      expect(autoPosition(data, 'k', parentId: 'p'), (x: 336.0, y: 80.0)); // 264 + 72; 10 + 54 + 16
      expect(autoPosition(data, 'k'), (x: 0.0, y: 144.0)); // below the lowest card + 80
      expect(autoPosition(data, 'empty'), (x: 0.0, y: 0.0));
    });

    test('a card keeps its size when moved, duplicated or auto-placed beside', () {
      final data = PlanData(nodes: {
        'p': const PlanNode(id: 'p', kind: NodeKind.project, title: 'P'),
      }, placements: {
        'k__p': const Placement(canvasId: 'k', nodeId: 'p', x: 0, y: 0, w: 400, h: 120),
      });
      var i = 0;
      final edits = PlanEdits(data, (_) => 'n${i++}', clock: () => DateTime(2026, 11, 18));
      final moved = edits.move(placements: [const Placement(canvasId: 'k', nodeId: 'p', x: 50, y: 60)]);
      expect(moved.writes.single.after, {'canvasId': 'k', 'nodeId': 'p', 'x': 50.0, 'y': 60.0, 'w': 400.0, 'h': 120.0});
      final resized = edits.resize('k', 'p', w: 300, h: 120);
      expect(resized.writes.single.after!['w'], 300.0);
      expect(resized.inverse.writes.single.after!['w'], 400.0);
      expect(edits.resize('k', 'p', w: 400, h: 120).writes, isEmpty);
      expect(edits.resize('k', 'p').writes.single.after!.containsKey('w'), isFalse); // back to the default
      final (dup, _) = edits.duplicate({'p'}, 'k');
      expect(dup.writes.firstWhere((w) => w.collection == PlanCollections.placements).after!['w'], 400.0);
      expect(autoPosition(data, 'k', parentId: 'p').x, 472.0); // 400 + 72
      expect(Placement.fromFields(moved.writes.single.after!).h, 120.0);
    });

    test('unknown or missing values fall back instead of throwing', () {
      final node = PlanNode.fromFields('x', {'kind': 'bogus', 'priority': 9, 'startAt': '2026-11-18T10:00:00'});
      expect(node.kind, NodeKind.task);
      expect(node.priority, 3);
      expect(node.status, NodeStatus.planned);
      expect(node.startAt, DateTime(2026, 11, 18, 10));
    });
  });

  group('analysis', () {
    test('a rejected branch puts what lies only behind it off the plan', () {
      final data = plan([
        n('d', NodeKind.decision), n('yes', NodeKind.task), n('no', NodeKind.task),
        n('after-no', NodeKind.task), n('shared', NodeKind.task),
      ], [
        l('b1', 'd', 'yes', LinkKind.branch, BranchOutcome.taken),
        l('b2', 'd', 'no', LinkKind.branch, BranchOutcome.rejected),
        l('x', 'no', 'after-no', LinkKind.dependency),
        l('y', 'no', 'shared', LinkKind.dependency),
        l('z', 'yes', 'shared', LinkKind.dependency),
      ]);
      final a = PlanAnalysis.of(data, now: now);
      expect(a.offPath, {'no', 'after-no'});
      expect(a.contingent, isEmpty);
      expect(a.openDecisions, isEmpty);
      // An off-plan dependency does not block.
      expect(a.blockedBy['shared'], ['yes']);
    });

    test('pending branches make their scenarios contingent and the decision open', () {
      final data = plan([n('d', NodeKind.decision), n('a', NodeKind.task), n('b', NodeKind.task), n('c', NodeKind.session)], [
        l('b1', 'd', 'a', LinkKind.branch),
        l('b2', 'd', 'b', LinkKind.branch),
        l('k', 'a', 'c', LinkKind.breakdown),
      ]);
      final a = PlanAnalysis.of(data, now: now);
      expect(a.contingent, {'a', 'b', 'c'});
      expect(a.openDecisions, {'d'});
    });

    test('blocked, progress, overdue, slipped and conflicts', () {
      final data = plan([
        n('p', NodeKind.project),
        n('t1', NodeKind.task, status: NodeStatus.done, start: DateTime(2026, 11, 20, 9), end: DateTime(2026, 11, 20, 12)),
        n('t2', NodeKind.task, start: DateTime(2026, 11, 20, 11), end: DateTime(2026, 11, 20, 13)),
        n('t3', NodeKind.task, due: DateTime(2026, 11, 17)),
        n('t4', NodeKind.task, status: NodeStatus.dropped),
        n('t5', NodeKind.task, start: DateTime(2026, 11, 17, 9), end: DateTime(2026, 11, 17, 10)),
      ], [
        l('k1', 'p', 't1', LinkKind.breakdown),
        l('k2', 'p', 't2', LinkKind.breakdown),
        l('k3', 'p', 't4', LinkKind.breakdown),
        l('dep', 't1', 't2', LinkKind.dependency),
        l('dep2', 't3', 't2', LinkKind.dependency),
      ]);
      final a = PlanAnalysis.of(data, now: now);
      expect(a.blockedBy['t2'], ['t3']); // t1 is done
      expect(a.progress['p'], (done: 1, total: 2)); // the dropped one is not counted
      expect(a.overdue, {'t3'});
      expect(a.slipped, {'t5'});
      expect(a.conflicts, {'dep'}); // t2 starts before t1 ends
      expect(a.children['p'], ['t1', 't2', 't4']);
      expect(a.parents['t1'], ['p']);
    });

    test('next actions: open, unblocked, on the plan; overdue first then due, start, priority', () {
      final data = plan([
        n('late', NodeKind.task, due: DateTime(2026, 11, 1)),
        n('due-soon', NodeKind.task, due: DateTime(2026, 11, 19)),
        n('starts', NodeKind.session, start: DateTime(2026, 11, 18, 14), end: DateTime(2026, 11, 18, 15)),
        n('hi', NodeKind.task, priority: 3),
        n('lo', NodeKind.task, priority: 1),
        n('blocked', NodeKind.task),
        n('goal', NodeKind.goal),
        n('event', NodeKind.event),
        n('done', NodeKind.task, status: NodeStatus.done),
      ], [
        l('d', 'lo', 'blocked', LinkKind.dependency),
      ]);
      final a = PlanAnalysis.of(data, now: now);
      expect(a.nextActions(data).map((x) => x.id), ['late', 'due-soon', 'starts', 'hi', 'lo']);
    });

    test('a decision is a next action only while it is open', () {
      final data = plan([n('open', NodeKind.decision), n('made', NodeKind.decision), n('x', NodeKind.task), n('y', NodeKind.task)], [
        l('a', 'open', 'x', LinkKind.branch),
        l('b', 'made', 'y', LinkKind.branch, BranchOutcome.taken),
      ]);
      final a = PlanAnalysis.of(data, now: now);
      expect(a.nextActions(data).map((x) => x.id), containsAll(['open', 'y']));
      expect(a.nextActions(data).map((x) => x.id), isNot(contains('made')));
    });

    test('links to missing nodes are ignored', () {
      final data = plan([n('a', NodeKind.task)], [l('x', 'a', 'gone', LinkKind.dependency)]);
      final a = PlanAnalysis.of(data, now: now);
      expect(a.blockedBy, isEmpty);
      expect(a.offPath, isEmpty);
    });

    test('inferLinkKind', () {
      expect(inferLinkKind(NodeKind.goal, NodeKind.project), LinkKind.breakdown);
      expect(inferLinkKind(NodeKind.task, NodeKind.session), LinkKind.breakdown);
      expect(inferLinkKind(NodeKind.task, NodeKind.task), LinkKind.dependency);
      expect(inferLinkKind(NodeKind.session, NodeKind.task), LinkKind.dependency);
      expect(inferLinkKind(NodeKind.decision, NodeKind.task), LinkKind.branch);
      expect(inferLinkKind(NodeKind.event, NodeKind.task), LinkKind.dependency);
    });

    test('taking a branch rejects its pending siblings only', () {
      final links = {
        'a': l('a', 'd', 'x', LinkKind.branch),
        'b': l('b', 'd', 'y', LinkKind.branch),
        'c': l('c', 'd', 'z', LinkKind.branch, BranchOutcome.rejected),
        'o': l('o', 'other', 'w', LinkKind.branch),
        'dep': l('dep', 'd', 'v', LinkKind.dependency),
      };
      final changed = resolveBranch(links, 'a', BranchOutcome.taken);
      expect({for (final c in changed) c.id: c.outcome}, {'a': BranchOutcome.taken, 'b': BranchOutcome.rejected});
      expect(resolveBranch(links, 'b', BranchOutcome.rejected).single.outcome, BranchOutcome.rejected);
      expect(resolveBranch(links, 'dep', BranchOutcome.taken), isEmpty);
    });
  });

  group('quick entry', () {
    QuickEntry p(String s, {DateTime? day, NodeKind? hint}) => QuickEntry.parse(s, now: now, day: day, kindHint: hint);

    test('plain text is the title', () {
      final q = p('  Write   the proposal ');
      expect(q.title, 'Write the proposal');
      expect(q.kind, isNull);
      expect(q.hasTime, isFalse);
    });

    test('kind, priority and due', () {
      final q = p('Ship beta #ms ^fri !!');
      expect(q.title, 'Ship beta');
      expect(q.kind, NodeKind.milestone);
      expect(q.priority, 2);
      expect(q.dueAt, DateTime(2026, 11, 20, 23, 59));
      expect(p('x #proj').kind, NodeKind.project);
      expect(p('x #sub').kind, NodeKind.subgoal);
      expect((p('x #st').kind, p('x #strategy').kind, p('x #del').kind), (NodeKind.stratagem, NodeKind.strategy, NodeKind.deliverable));
      expect((p('x #feature').kind, p('x #feature').form, p('x #deadline').form), (NodeKind.deliverable, DeliverableForm.feature, DeliverableForm.deadline));
      expect(p('x #dec').kind, NodeKind.decision);
      expect(p('x !3').priority, 3);
    });

    test('unrecognised tokens stay in the title', () {
      final q = p('Email @alice about #42 ~soon ^^');
      expect(q.title, 'Email @alice about #42 ~soon ^^');
      expect(q.hasTime, isFalse);
    });

    test('time, ranges and durations', () {
      var q = p('Gym @tmr @7-8am');
      expect(q.title, 'Gym');
      expect(q.startAt, DateTime(2026, 11, 19, 7));
      expect(q.endAt, DateTime(2026, 11, 19, 8));

      q = p('Call @14:30 ~45m');
      expect(q.startAt, DateTime(2026, 11, 18, 14, 30));
      expect(q.endAt, DateTime(2026, 11, 18, 15, 15));
      expect(q.duration, const Duration(minutes: 45));
      expect(p('Read ~1h30m').duration, const Duration(minutes: 90));
      expect(p('Read ~1h30m').hasTime, isFalse);

      q = p('Deep work @9am-12:30pm');
      expect(q.startAt, DateTime(2026, 11, 18, 9));
      expect(q.endAt, DateTime(2026, 11, 18, 12, 30));

      q = p('Late @22-1');
      expect(q.endAt, DateTime(2026, 11, 19, 1));

      q = p('Thing @2pm');
      expect(q.startAt, DateTime(2026, 11, 18, 14));
      expect(q.endAt, DateTime(2026, 11, 18, 15)); // default hour

      q = p('Thing @1430');
      expect(q.startAt, DateTime(2026, 11, 18, 14, 30));
    });

    test('a bare time falls on the given day; a date alone is the whole day', () {
      expect(p('x @10', day: DateTime(2026, 12, 1, 18)).startAt, DateTime(2026, 12, 1, 10));
      final q = p('Offsite @21/11');
      expect(q.startAt, DateTime(2026, 11, 21));
      expect(q.endAt, DateTime(2026, 11, 22));
    });

    test('points get no end', () {
      final q = p('Launch #ms @fri @17');
      expect(q.startAt, DateTime(2026, 11, 20, 17));
      expect(q.endAt, isNull);
      expect(p('Launch @fri', hint: NodeKind.milestone).endAt, isNull);
    });

    test('weekdays and dates', () {
      expect(p('x @wed').startAt, DateTime(2026, 11, 18)); // today is Wednesday
      expect(p('x @mon').startAt, DateTime(2026, 11, 23));
      expect(p('x @monday').startAt, DateTime(2026, 11, 23));
      expect(p('x @1/1').startAt, DateTime(2027, 1, 1)); // past this year → next
      expect(p('x @31/2').title, 'x @31/2'); // not a date
      expect(p('x @5/3/27').startAt, DateTime(2027, 3, 5));
      expect(p('x @25:00').title, 'x @25:00');
    });

    test('+calendar picks a calendar by name; +none means plan only; C++ and +1 stay in the title', () {
      expect((p('Dentist +personal').title, p('Dentist +personal').calendar), ('Dentist', 'personal'));
      expect(p('Lunch +None').calendar, 'none');
      expect((p('Learn C++ +1').title, p('Learn C++ +1').calendar), ('Learn C++ +1', null));
    });

    test('a node made with a calendar event is the calendar\'s; deleteNodesAndEvents removes events too', () {
      final now = DateTime(2026, 12, 3);
      var i = 0;
      final edits = PlanEdits(PlanData(), (_) => 'n${i++}', clock: () => now);
      final (c, id) = edits.createNode(kind: NodeKind.event, title: 'Dentist', canvasId: 't', x: 0, y: 0,
          startAt: now, endAt: now.add(const Duration(hours: 1)), calendarId: 'primary', eventId: 'abc12345', color: '#16a765');
      final n = PlanNode.fromFields(id, c.writes.first.after!);
      expect((n.isFromCalendar, n.calendarId, n.eventId, n.color), (true, 'primary', 'abc12345', '#16a765'));
      final plain = edits.createNode(kind: NodeKind.event, title: 'X', canvasId: 't', x: 0, y: 0, calendarId: 'primary').$1;
      expect(PlanNode.fromFields('x', plain.writes.first.after!).isFromCalendar, false);
      final data = PlanData(nodes: {id: n});
      expect(PlanEdits(data, (_) => 'z').deleteNodes({id}).writes, isEmpty);
      expect(PlanEdits(data, (_) => 'z').deleteNodesAndEvents({id}).writes.single.after, isNull);
    });
  });

  group('USO', () {
    final now = DateTime(2026, 12, 3, 9);
    PlanNode n(String id, NodeKind k, {int priority = 0, double? seq, String? area, String? rec, double? pin, DateTime? due, NodeStatus status = NodeStatus.planned}) =>
        PlanNode(id: id, kind: k, title: id, priority: priority, sequence: seq, area: area, recurrence: rec, pin: pin, dueAt: due, status: status);
    PlanLink bd(String from, String to) => PlanLink(id: 'b$from$to', from: from, to: to, kind: LinkKind.breakdown);
    PlanLink dep(String from, String to) => PlanLink(id: 'd$from$to', from: from, to: to, kind: LinkKind.dependency);
    final data = PlanData(nodes: {
      for (final x in [
        n('low', NodeKind.project, priority: 1),
        n('top', NodeKind.project, priority: 3),
        n('ms', NodeKind.milestone),
        n('a', NodeKind.task, seq: 2),
        n('b', NodeKind.task, seq: 1),
        n('c', NodeKind.session),
        n('dl', NodeKind.deliverable, seq: 3),
        n('dt', NodeKind.task),
        n('later', NodeKind.task, due: now.add(const Duration(days: 60))),
        n('done', NodeKind.task, status: NodeStatus.done),
        n('x', NodeKind.task),
        n('inbox', NodeKind.task, area: 'admin'),
        n('loose', NodeKind.task),
        n('gym', NodeKind.task, rec: 'daily', area: 'personal'),
        n('idea', NodeKind.note, pin: 2),
        n('urgent', NodeKind.task, pin: 1, area: 'admin'),
      ]) x.id: x,
    }, links: {
      for (final l in [bd('top', 'ms'), bd('ms', 'a'), bd('ms', 'b'), bd('a', 'c'), bd('ms', 'dl'), bd('dl', 'dt'), bd('top', 'later'), bd('top', 'done'), bd('low', 'x'), dep('a', 'b')]) l.id: l,
    });

    test('pinboard, threads by priority with their work in sequence (dependencies first), areas, recurring; never a Session', () {
      final u = Uso.of(data, now: now);
      expect(u.pinboard.map((i) => i.node.id), ['urgent', 'idea']);
      expect(u.threads.map((t) => t.id), ['project:top', 'project:low', 'area:admin', 'area:other']);
      // b has sequence 1 but waits for a: a goes first. Far-off and done work is left out.
      expect(u.threads.first.items.map((i) => i.node.id), ['a', 'b', 'dl']);
      expect(u.threads.first.items[1].after, ['a']);
      expect(u.threads.first.items.last.tasks.map((i) => i.node.id), ['dt']);
      expect(u.threads[2].items.map((i) => i.node.id), ['inbox', 'urgent']);
      expect(u.recurring.map((i) => i.node.id), ['gym']);
      expect(u.tasks.map((t) => t.$1.id), ['a', 'b', 'dt', 'x', 'inbox', 'urgent', 'loose']);
      final json = u.toJson();
      expect((json['threads'] as List).first['items'][1]['after'], ['a']);
      expect('$json', isNot(contains('kind: session')));
      // A pinned Session is not shown, and cannot be pinned.
      final e = PlanEdits(data, (_) => 'z');
      expect(e.pin(['c']).isEmpty, isTrue);
      expect(Uso.of(data.after(e.updateNodes([data.nodes['c']!.copyWith(pin: 0)])), now: now).pinboard.map((i) => i.node.id), ['urgent', 'idea']);
    });

    test('a Deliverable waits for what its Tasks wait for; under a Stratagem a Task is still the Deliverable\'s', () {
      final d = PlanData(nodes: {
        for (final x in [n('p', NodeKind.project), n('m', NodeKind.milestone), n('d1', NodeKind.deliverable, seq: 1), n('d2', NodeKind.deliverable, seq: 2),
          n('s', NodeKind.stratagem), n('t1', NodeKind.task), n('t2', NodeKind.task)]) x.id: x,
      }, links: {
        for (final l in [bd('p', 'm'), bd('m', 'd1'), bd('m', 'd2'), bd('d1', 's'), bd('s', 't1'), bd('d2', 't2'), dep('t2', 't1')]) l.id: l,
      });
      final t = Uso.of(d, now: now).threads.single;
      expect([for (final i in t.items) (i.node.id, i.tasks.single.node.id)], [('d2', 't2'), ('d1', 't1')]);
    });

    test('threads merged, named and ordered by the setting; the rest follow; a setting for what is gone does nothing', () {
      const set = ThreadSettings(threads: [
        ThreadSetting(name: 'House', members: ['area:admin', 'project:low']), ThreadSetting(members: ['project:gone']), ThreadSetting(members: ['project:top']),
      ]);
      expect(set.problem, isNull);
      final d = data.after(PlanEdits(data, (_) => 'z').saveThreads(set));
      expect(d.threads, set);
      final u = Uso.of(d, now: now);
      expect([for (final t in u.threads) (t.name, t.items.map((i) => i.node.id).join())], [('House', 'inboxurgentx'), ('top', 'abdl'), ('Other', 'loose')]);
      expect(const ThreadSettings(threads: [ThreadSetting(members: ['area:admin']), ThreadSetting(members: ['area:admin'])]).problem, contains('two threads'));
      expect(const ThreadSettings(threads: [ThreadSetting(members: ['x'])]).problem, isNotNull);
    });

    test('reorder writes sequence 1..n; pin appends; unpin clears; fields round-trip', () {
      final e = PlanEdits(data, (_) => 'z');
      final c = e.reorder(['c', 'a', 'b']);
      expect({for (final w in c.writes) w.id: w.after!['sequence']}, {'c': 1.0, 'b': 3.0}); // a keeps its 2
      expect(e.pin(['x']).writes.single.after!['pin'], 3.0);
      expect(e.unpin(['idea']).writes.single.after!.containsKey('pin'), isFalse);
      final s = PlanNode(id: 's', kind: NodeKind.session, title: 'S', estMinutes: 90, objectives: 'ship v1',
          context: const WorkContext(block: 'peak', energyTier: 1, minBlockMinutes: 90, resources: ['repo:tucson']), scheduledEventId: 'ev');
      expect(PlanNode.fromFields('s', s.toFields()), s);
      expect(PlanNode(id: 'p', kind: NodeKind.task, title: 'P').toFields().keys, isNot(contains('context')));
    });
  });
}
