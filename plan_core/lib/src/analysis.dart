import 'models.dart';
import 'rollouts.dart';

/// What the plan means right now, derived from nodes and links. The app draws
/// it; TUCSON's MCP server reports it. Pure and deterministic for a given [now].
///
/// - **Off the plan**: reachable from a root only through a rejected branch
///   (the scenario did not happen).
/// - **Contingent**: still on the plan, but only through a branch that is
///   pending (a scenario that may or may not happen), or in a Rollout that is.
/// - **Possible**: in a Rollout that may happen, and in none that does: not
///   work to do now, and not in the way of anything outside it.
/// - **Blocked**: an unfinished, on-plan dependency comes first.
/// - **Overdue**: due before [now] and not closed. **Slipped**: its scheduled
///   end passed and it was never started.
/// - **Conflict**: a dependency whose target is scheduled to start before its
///   source ends.
class PlanAnalysis {
  PlanAnalysis._({
    required this.offPath,
    required this.contingent,
    required this.possible,
    required this.blockedBy,
    required this.progress,
    required this.overdue,
    required this.slipped,
    required this.conflicts,
    required this.openDecisions,
    required this.children,
    required this.parents,
  });

  final Set<String> offPath;
  final Set<String> contingent;
  final Set<String> possible;

  /// Node → the unfinished dependencies that block it.
  final Map<String, List<String>> blockedBy;

  /// Parent → (closed children, children) over its on-plan breakdown children.
  final Map<String, ({int done, int total})> progress;
  final Set<String> overdue;
  final Set<String> slipped;

  /// Link ids of dependencies scheduled out of order.
  final Set<String> conflicts;

  /// Node ids with branches out of them and none taken yet, while at least
  /// one is pending: a decision still to make.
  final Set<String> openDecisions;

  /// Breakdown children and parents.
  final Map<String, List<String>> children;
  final Map<String, List<String>> parents;

  bool isBlocked(String id) => (blockedBy[id] ?? const []).isNotEmpty;

  factory PlanAnalysis.of(PlanData data, {required DateTime now}) {
    final nodes = data.nodes;
    final links = data.liveLinks.toList();
    final out = <String, List<PlanLink>>{};
    final incoming = <String, List<PlanLink>>{};
    for (final l in links) {
      (out[l.from] ??= []).add(l);
      (incoming[l.to] ??= []).add(l);
    }
    final roots = nodes.keys.where((id) => (incoming[id] ?? const []).isEmpty);

    Set<String> reach(bool Function(PlanLink) follow) {
      final seen = <String>{...roots};
      final stack = [...roots];
      while (stack.isNotEmpty) {
        for (final l in out[stack.removeLast()] ?? const <PlanLink>[]) {
          if (follow(l) && seen.add(l.to)) stack.add(l.to);
        }
      }
      return seen;
    }

    final all = reach((_) => true);
    final live = reach((l) => !(l.kind == LinkKind.branch && l.outcome == BranchOutcome.rejected));
    final confirmed = reach((l) => l.kind != LinkKind.branch || l.outcome == BranchOutcome.taken);
    final offPath = all.difference(live);
    // Nodes in a cycle with no root are left alone: neither off nor contingent.
    final contingent = live.difference(confirmed);

    // Rollouts: what is only in rejected ones (or left out by the taken one)
    // is off the plan; what is only in possible ones is possible, and so is
    // what breaks down only from that.
    final rollouts = Rollouts(data);
    final possible = <String>{};
    if (data.rollouts.isNotEmpty) {
      for (final n in nodes.values) {
        switch (rollouts.stateOf(n)) {
          case RolloutState.off:
            offPath.add(n.id);
          case RolloutState.possible:
            possible.add(n.id);
          case RolloutState.on:
        }
      }
      for (final into in [offPath, possible]) {
        final stack = [...into];
        while (stack.isNotEmpty) {
          for (final l in out[stack.removeLast()] ?? const <PlanLink>[]) {
            if (l.kind != LinkKind.breakdown || into.contains(l.to)) continue;
            final above = (incoming[l.to] ?? const <PlanLink>[]).where((x) => x.kind == LinkKind.breakdown);
            if (above.every((x) => into.contains(x.from)) && into.add(l.to)) stack.add(l.to);
          }
        }
      }
      possible.removeAll(offPath);
      contingent.addAll(possible);
    }

    final blockedBy = <String, List<String>>{};
    final conflicts = <String>{};
    final children = <String, List<String>>{};
    final parents = <String, List<String>>{};
    for (final l in links) {
      final from = nodes[l.from]!, to = nodes[l.to]!;
      switch (l.kind) {
        case LinkKind.dependency:
          if (!from.status.isClosed && !offPath.contains(from.id) && (!possible.contains(from.id) || possible.contains(to.id) && rollouts.coexist(from, to))) {
            (blockedBy[to.id] ??= []).add(from.id);
          }
          final fromEnd = from.effectiveEnd;
          if (fromEnd != null && to.startAt != null && to.startAt!.isBefore(fromEnd) && rollouts.coexist(from, to)) {
            conflicts.add(l.id);
          }
        case LinkKind.breakdown:
          (children[from.id] ??= []).add(to.id);
          (parents[to.id] ??= []).add(from.id);
        case LinkKind.branch:
          break;
      }
    }

    final progress = <String, ({int done, int total})>{};
    for (final MapEntry(key: parent, value: kids) in children.entries) {
      final counted = kids
          .map((k) => nodes[k]!)
          .where((n) => n.status != NodeStatus.dropped && !offPath.contains(n.id));
      progress[parent] = (
        done: counted.where((n) => n.status == NodeStatus.done).length,
        total: counted.length,
      );
    }

    final overdue = <String>{};
    final slipped = <String>{};
    for (final n in nodes.values) {
      if (n.status.isClosed || offPath.contains(n.id)) continue;
      if (n.dueAt != null && n.dueAt!.isBefore(now)) overdue.add(n.id);
      final end = n.effectiveEnd;
      if (n.status == NodeStatus.planned && end != null && end.isBefore(now) && n.kind != NodeKind.event) {
        slipped.add(n.id);
      }
    }

    final openDecisions = <String>{};
    for (final MapEntry(key: from, value: ls) in out.entries) {
      final branches = ls.where((l) => l.kind == LinkKind.branch);
      if (branches.isEmpty || offPath.contains(from)) continue;
      if (branches.any((l) => l.outcome == BranchOutcome.pending) &&
          !branches.any((l) => l.outcome == BranchOutcome.taken)) {
        openDecisions.add(from);
      }
    }

    return PlanAnalysis._(
      offPath: offPath,
      contingent: contingent,
      possible: possible,
      blockedBy: blockedBy,
      progress: progress,
      overdue: overdue,
      slipped: slipped,
      conflicts: conflicts,
      openDecisions: openDecisions,
      children: children,
      parents: parents,
    );
  }

  /// What can be worked on next: open, on the plan, not blocked, and
  /// actionable (not a goal, project, event or note). Overdue first, then by
  /// due date, start, priority (high first) and title. Contingent items are
  /// included (callers say so); what is only in a possible Rollout is not.
  List<PlanNode> nextActions(PlanData data) {
    const actionable = {
      NodeKind.milestone, NodeKind.deliverable, NodeKind.stratagem, NodeKind.task, NodeKind.session, NodeKind.decision,
    };
    final list = data.nodes.values.where((n) =>
        actionable.contains(n.kind) &&
        // A decision is something to do only until a branch is taken.
        (n.kind != NodeKind.decision || openDecisions.contains(n.id)) &&
        !n.status.isClosed &&
        !offPath.contains(n.id) &&
        !possible.contains(n.id) &&
        !isBlocked(n.id) &&
        // A parent with open children is done through them.
        !(progress[n.id] != null && progress[n.id]!.done < progress[n.id]!.total)).toList();
    int cmpTime(DateTime? a, DateTime? b) =>
        a == null ? (b == null ? 0 : 1) : (b == null ? -1 : a.compareTo(b));
    list.sort((a, b) {
      final o = (overdue.contains(b.id) ? 1 : 0) - (overdue.contains(a.id) ? 1 : 0);
      if (o != 0) return o;
      final d = cmpTime(a.dueAt, b.dueAt);
      if (d != 0) return d;
      final s = cmpTime(a.startAt, b.startAt);
      if (s != 0) return s;
      final p = b.priority - a.priority;
      if (p != 0) return p;
      return a.title.toLowerCase().compareTo(b.title.toLowerCase());
    });
    return list;
  }
}

/// The link kind a new connector gets from its ends: a branch out of a
/// decision; a breakdown from a broader kind to a narrower one (goal →
/// sub-goal, task → Session); otherwise a dependency.
LinkKind inferLinkKind(NodeKind from, NodeKind to) {
  if (from == NodeKind.decision) return LinkKind.branch;
  final a = from.rank, b = to.rank;
  if (a != null && b != null && a < b) return LinkKind.breakdown;
  return LinkKind.dependency;
}

/// The links to write when the branch [linkId] gets [outcome]. Taking a branch
/// rejects its pending siblings (the other scenarios out of the same node);
/// other outcomes change only that branch.
List<PlanLink> resolveBranch(Map<String, PlanLink> links, String linkId, BranchOutcome outcome) {
  final link = links[linkId];
  if (link == null || link.kind != LinkKind.branch) return const [];
  final changed = <PlanLink>[if (link.outcome != outcome) link.copyWith(outcome: outcome)];
  if (outcome == BranchOutcome.taken) {
    for (final s in links.values) {
      if (s.id != linkId && s.from == link.from && s.kind == LinkKind.branch && s.outcome == BranchOutcome.pending) {
        changed.add(s.copyWith(outcome: BranchOutcome.rejected));
      }
    }
  }
  return changed;
}
