import 'package:plan_core/plan_core.dart';
import 'package:test/test.dart';

final now = DateTime(2026, 12, 22, 9);
DateTime at(int day, int h) => DateTime(2026, 12, day, h);

PlanNode node(String id, NodeKind kind, {DateTime? start, int hours = 1, List<String> rollouts = const [], String? eventId, String? calendarId, String? title}) => PlanNode(
  id: id, kind: kind, title: title ?? id, startAt: start, endAt: start?.add(Duration(hours: hours)), rollouts: rollouts,
  source: eventId == null ? null : NodeSources.calendar, eventId: eventId, calendarId: calendarId ?? (eventId == null ? null : 'c'),
);

PlanData plan(List<PlanNode> nodes, {List<PlanLink> links = const [], List<Rollout> rollouts = const []}) => PlanData(
  nodes: {for (final n in nodes) n.id: n}, links: {for (final l in links) l.id: l}, rollouts: {for (final r in rollouts) r.id: r},
);

PlanLink link(String from, String to, [LinkKind kind = LinkKind.breakdown]) => PlanLink(id: '$from-$to', from: from, to: to, kind: kind);

var _n = 0;
PlanEdits edits(PlanData d) => PlanEdits(d, (_) => 'new${_n++}', clock: () => now);

void main() {
  const rain = Rollout(id: 'rain', name: 'Rain', conditions: ['it rains'], set: 'w', omits: ['run']);
  const dry = Rollout(id: 'dry', name: 'Dry', set: 'w');

  test('fields round-trip, and an unknown Rollout leaves a node Default', () {
    final r = Rollout.fromFields('rain', rain.toFields());
    expect(r, rain);
    final n = node('a', NodeKind.event, start: at(23, 9), rollouts: ['rain']);
    expect(PlanNode.fromFields('a', n.toFields()), n);
    expect(Rollouts(plan([n])).stateOf(n), RolloutState.on);
  });

  test('possible: contingent, conditions shown, and kept out of next actions and the Standing Order', () {
    final d = plan([
      node('p', NodeKind.project), node('t', NodeKind.task, rollouts: ['rain']), node('s', NodeKind.session), node('u', NodeKind.task),
    ], links: [link('p', 't'), link('t', 's'), link('p', 'u'), link('t', 'u', LinkKind.dependency)], rollouts: [rain, dry]);
    final a = PlanAnalysis.of(d, now: now);
    expect(a.possible, {'t', 's'}); // the Session breaks down only from it
    expect(a.contingent, containsAll(['t', 's']));
    expect(a.isBlocked('u'), isFalse); // a possibility does not hold up the plan
    expect([for (final n in a.nextActions(d)) n.id], ['u']);
    expect([for (final i in Uso.of(d, now: now).projects.single.tasks) i.node.id], ['u']);
    expect(Rollouts(d).conditionOf(d.nodes['t']!), 'it rains');
  });

  test('taking one: its nodes are on, what it leaves out and its alternatives are off; reopening brings all back', () {
    final d = plan([
      node('run', NodeKind.event, start: at(23, 9), eventId: 'e1'),
      node('gym', NodeKind.event, start: at(23, 9), rollouts: ['rain'], calendarId: 'c'),
      node('swim', NodeKind.event, start: at(23, 11), rollouts: ['dry'], calendarId: 'c'),
    ], rollouts: [rain, dry]);
    expect(PlanAnalysis.of(d, now: now).offPath, isEmpty);
    final change = edits(d).resolveRollout('rain', RolloutStatus.taken);
    final after = d.after(change);
    final a = PlanAnalysis.of(after, now: now);
    expect(a.offPath, {'run', 'swim'});
    expect(a.possible, isEmpty);
    final google = rolloutCalendar(after, now);
    expect([for (final n in google.add) n.id], ['gym']);
    expect([for (final n in google.remove) n.id], ['run']);
    final back = after.after(edits(after).resolveRollout('rain', RolloutStatus.possible));
    expect(Rollouts(back).stateOf(back.nodes['run']!), RolloutState.on);
    expect(after.after(change.inverse).rollouts, d.rollouts);
  });

  test('tied to a branch: the branch is its status, either way', () {
    final tied = rain.copyWith(branchId: 'd-x', omits: const []);
    final other = dry.copyWith(branchId: 'd-y');
    final d = plan([node('d', NodeKind.decision), node('x', NodeKind.task), node('y', NodeKind.task), node('e', NodeKind.event, start: at(23, 9), rollouts: ['rain'])],
        links: [link('d', 'x', LinkKind.branch), link('d', 'y', LinkKind.branch)], rollouts: [tied, other]);
    final byBranch = d.after(edits(d).resolve('d-x', BranchOutcome.taken));
    expect(Rollouts(byBranch).stateOf(byBranch.nodes['e']!), RolloutState.on);
    expect(Rollouts(byBranch).statusOf(other), RolloutStatus.rejected);
    final byRollout = d.after(edits(d).resolveRollout('dry', RolloutStatus.taken));
    expect(byRollout.links['d-y']!.outcome, BranchOutcome.taken);
    expect(byRollout.links['d-x']!.outcome, BranchOutcome.rejected);
  });

  test('checked within themselves: overlaps and order only where both happen', () {
    final d = plan([
      node('run', NodeKind.event, start: at(23, 9)),
      node('gym', NodeKind.event, start: at(23, 9), rollouts: ['rain']),
      node('film', NodeKind.event, start: at(23, 9), rollouts: ['rain']),
      node('swim', NodeKind.event, start: at(23, 9), rollouts: ['dry']),
    ], links: [link('gym', 'swim', LinkKind.dependency), link('gym', 'film', LinkKind.dependency)], rollouts: [rain, dry]);
    final r = Rollouts(d);
    expect([for (final (a, b) in r.overlaps('rain')) {a.id, b.id}], [{'gym', 'film'}]); // not with the run it leaves out
    expect([for (final (a, b) in r.overlaps('dry')) {a.id, b.id}], [{'run', 'swim'}]);
    expect(PlanAnalysis.of(d, now: now).conflicts, {'gym-film'});
    expect(r.coexist(d.nodes['gym']!, d.nodes['run']!), isFalse);
  });

  test('duplicating one: an alternative with its own copies; a variant stands in for a Default event there', () {
    final d = plan([node('t', NodeKind.task), node('gym', NodeKind.session, start: at(23, 9), rollouts: ['dry'])],
        links: [link('t', 'gym')], rollouts: [dry.copyWith(set: null)]);
    final (change, id) = edits(d).createRollout('Dry, late', alternativeTo: 'dry', copy: true);
    final after = d.after(change);
    expect(after.rollouts[id]!.set, after.rollouts['dry']!.set);
    final copy = after.nodes.values.singleWhere((n) => n.rollouts.contains(id));
    expect(after.links.values.any((l) => l.from == 't' && l.to == copy.id), isTrue);

    final e = plan([node('run', NodeKind.event, start: at(23, 9), eventId: 'e1')], rollouts: [dry]);
    final (v, vid) = edits(e).variant('run', 'dry');
    final w = e.after(v);
    expect(w.nodes[vid]!.eventId, isNull);
    expect(w.nodes[vid]!.calendarId, 'c');
    expect(w.rollouts['dry']!.omits, ['run']);
    expect(Rollouts(w).happensIn(w.nodes['run']!, 'dry'), isFalse);
    expect(w.nodes['run']!.eventId, 'e1'); // still the plan meanwhile
  });

  test('deleting one takes what is only in it; a taken one leaves its events as Default', () {
    final d = plan([node('a', NodeKind.event, start: at(23, 9), rollouts: ['rain']), node('b', NodeKind.event, start: at(23, 9), rollouts: ['rain', 'dry'])], rollouts: [rain, dry]);
    final after = d.after(edits(d).deleteRollout('rain'));
    expect(after.nodes.keys, ['b']);
    expect(after.nodes['b']!.rollouts, ['dry']);
    final t = d.after(edits(d).resolveRollout('rain', RolloutStatus.taken));
    expect(t.after(edits(t).deleteRollout('rain')).nodes['a']!.rollouts, isEmpty);
  });

  test('a possible copy is never a duplicate of the planned event; ?token picks a Rollout', () {
    final d = plan([
      node('run', NodeKind.event, start: at(23, 9), eventId: 'e1', title: 'Morning run'),
      node('copy', NodeKind.event, start: at(23, 9), rollouts: ['dry'], title: 'Morning run'),
    ], rollouts: [dry]);
    expect(Reconciler.matches(d), isEmpty);
    final q = QuickEntry.parse('Swim ?dry @9-10 what?', now: now);
    expect((q.title, q.rollout), ('Swim what?', 'dry'));
  });
}
