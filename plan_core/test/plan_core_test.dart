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
      final data = plan([n('d', NodeKind.decision), n('a', NodeKind.task), n('b', NodeKind.task), n('c', NodeKind.subtask)], [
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
      expect(inferLinkKind(NodeKind.task, NodeKind.subtask), LinkKind.breakdown);
      expect(inferLinkKind(NodeKind.task, NodeKind.task), LinkKind.dependency);
      expect(inferLinkKind(NodeKind.subtask, NodeKind.task), LinkKind.dependency);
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
      expect(p('x #sub').kind, NodeKind.subtask);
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
  });

  group('timescale', () {
    const scale = TimeScale(60);

    test('x and time map both ways', () {
      final t = DateTime(2026, 11, 18, 10, 30);
      expect(scale.timeAt(scale.xOf(t)), t);
      expect(scale.xOf(DateTime(2026, 11, 18, 11)) - scale.xOf(DateTime(2026, 11, 18, 10)), 60);
      expect(scale.widthOf(const Duration(minutes: 30)), 30);
    });

    test('snap step follows the zoom', () {
      expect(const TimeScale(720).snapStep, const Duration(minutes: 5));
      expect(const TimeScale(60).snapStep, const Duration(minutes: 15));
      expect(const TimeScale(2).snapStep, const Duration(hours: 6));
      expect(const TimeScale(1).snapStep, const Duration(days: 1));
      expect(TimeScale.snap(DateTime(2026, 11, 18, 10, 8), const Duration(minutes: 15)), DateTime(2026, 11, 18, 10, 15));
      expect(TimeScale.snap(DateTime(2026, 11, 18, 13), const Duration(days: 1)), DateTime(2026, 11, 19));
    });

    test('zoom is clamped', () {
      expect(const TimeScale(700).zoomed(10).pxPerHour, maxPxPerHour);
      expect(const TimeScale(1).zoomed(0.01).pxPerHour, minPxPerHour);
    });

    test('ticks: hours with day headers, thinning as it zooms out, then days with months', () {
      final from = DateTime(2026, 11, 18, 9), to = DateTime(2026, 11, 18, 13);
      var t = const TimeScale(60).ticks(from, to);
      expect(t.showsHours, isTrue);
      expect(t.minor.map((x) => x.label), ['0900', '1000', '1100', '1200', '1300']);
      expect(t.major.single.label, '18 WED');

      t = const TimeScale(30).ticks(from, to); // alternating lines removed
      expect(t.minor.map((x) => x.label), ['1000', '1200']);

      t = const TimeScale(3).ticks(DateTime(2026, 11, 29), DateTime(2026, 12, 2));
      expect(t.showsHours, isFalse);
      expect(t.minor.map((x) => x.label), ['29 SUN', '30 MON', '1 TUE', '2 WED']);
      expect(t.major.map((x) => x.label), ['NOV 2026', 'DEC 2026']);

      // Fully zoomed out: Mondays, under month headers.
      t = const TimeScale(minPxPerHour).ticks(DateTime(2026, 11, 1), DateTime(2026, 12, 1));
      expect(t.minor.map((x) => x.label), ['2', '9', '16', '23', '30']);
      expect(t.major.map((x) => x.label), ['NOV 2026', 'DEC 2026']);
    });

    test('lane packing avoids overlaps, lowest lane first', () {
      final lanes = packLanes(
        fixed: [const Box(0, 0, 100, 40)],
        items: {'a': (left: 50, right: 150), 'b': (left: 200, right: 260), 'c': (left: 60, right: 90)},
        laneHeight: 50,
        itemHeight: 40,
      );
      expect(lanes, {'a': 50, 'c': 100, 'b': 0});
    });

    test('lane packing stays fast for a calendar\'s worth of events', () {
      final items = {for (var i = 0; i < 2000; i++) 'e$i': (left: i * 37.0, right: i * 37.0 + 120)};
      final sw = Stopwatch()..start();
      final lanes = packLanes(fixed: const [], items: items, laneHeight: 48, itemHeight: 40);
      expect(sw.elapsedMilliseconds, lessThan(200));
      expect(lanes.values.toSet().length, 4); // 120 px wide, every 37 px: four lanes
    });
  });
}
