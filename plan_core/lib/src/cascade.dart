import 'changes.dart';
import 'models.dart';

/// The cascade (operator, 22/12/26): projects come from goals, milestones
/// from projects, tasks from milestones, sessions from tasks. A Feature may
/// stand between a Milestone and its Tasks, a Subtask between a Task and its
/// Sessions. Events, decisions and notes stand alone: they have no breakdown
/// links (dependencies and branches are free).
abstract final class Cascade {
  static const _parents = <NodeKind, List<NodeKind>>{
    NodeKind.project: [NodeKind.goal],
    NodeKind.milestone: [NodeKind.project],
    NodeKind.feature: [NodeKind.milestone],
    NodeKind.task: [NodeKind.milestone, NodeKind.feature],
    NodeKind.subtask: [NodeKind.task],
    NodeKind.session: [NodeKind.task, NodeKind.subtask],
  };

  /// What a [k] can hang from (none: a goal, or a kind that stands alone).
  static List<NodeKind> parentsOf(NodeKind k) => _parents[k] ?? const [];

  static bool fits(NodeKind parent, NodeKind child) => parentsOf(child).contains(parent);

  /// What a [k] breaks down into, the usual one first.
  static List<NodeKind> childrenOf(NodeKind k) => switch (k) {
    NodeKind.milestone => const [NodeKind.task, NodeKind.feature],
    NodeKind.task => const [NodeKind.session, NodeKind.subtask],
    _ => [for (final c in _parents.keys) if (fits(k, c)) c],
  };

  /// [n] should hang from something. Tasks of an area (admin, personal,
  /// recreational) and recurring ones need no project; a Session always needs
  /// its Task.
  static bool needsParent(PlanNode n) =>
      parentsOf(n.kind).isNotEmpty &&
      !(n.kind == NodeKind.task && (n.recurrence != null || n.area != null && n.area != Areas.project));

  /// "A Task goes under a Milestone or a Feature".
  static String rule(NodeKind k) {
    final p = parentsOf(k);
    if (k == NodeKind.goal) return 'A Goal is at the top: nothing is above it';
    if (p.isEmpty) return '${_a(k)} stands alone: it is not part of a breakdown';
    return '${_a(k)} goes under ${p.map((x) => _a(x).replaceFirst('A', 'a')).join(' or ')}';
  }

  static String _a(NodeKind k) => '${k == NodeKind.event ? 'An' : 'A'} ${k.label}';

  /// Why a breakdown link from [parent] to [child] is not allowed (null: it is).
  static String? refuse(NodeKind parent, NodeKind child) {
    if (fits(parent, child)) return null;
    if (parentsOf(parent).isEmpty && parent != NodeKind.goal) return '${rule(parent)}.';
    return '${rule(child)}, not under ${_a(parent).replaceFirst('A', 'a')}.';
  }

  /// Why [change] may not be made to [data]: it adds a breakdown link the
  /// cascade does not allow, or changes a kind so that one no longer fits.
  /// What was already wrong is left to the audit. Null: go ahead.
  static String? refusal(PlanData data, Change change) {
    final kinds = <String, NodeKind>{}, changed = <String>{}, links = <String, PlanLink>{}, gone = <String>{};
    for (final w in change.writes) {
      if (w.collection == PlanCollections.nodes && w.after != null) {
        final k = kinds[w.id] = NodeKind.parse(w.after!['kind']);
        if (data.nodes[w.id] case final n? when n.kind != k) changed.add(w.id);
      }
      if (w.collection == PlanCollections.links) {
        w.after == null ? gone.add(w.id) : links[w.id] = PlanLink.fromFields(w.id, w.after!);
      }
    }
    NodeKind? kind(String id) => kinds[id] ?? data.nodes[id]?.kind;
    String? check(PlanLink l) {
      final p = kind(l.from), c = kind(l.to);
      return l.kind != LinkKind.breakdown || p == null || c == null ? null : refuse(p, c);
    }

    for (final l in links.values) {
      final had = data.links[l.id];
      final same = had != null && had.from == l.from && had.to == l.to && had.kind == l.kind;
      if (same) continue;
      if (check(l) case final why?) return why;
    }
    if (changed.isEmpty) return null;
    for (final l in data.links.values) {
      if (gone.contains(l.id) || links.containsKey(l.id) || !(changed.contains(l.from) || changed.contains(l.to))) continue;
      final p = data.nodes[l.from]?.kind, c = data.nodes[l.to]?.kind;
      if (p == null || c == null || !fits(p, c)) continue; // wrong before
      if (check(l) case final why?) return why;
    }
    return null;
  }
}

/// A plan edit the cascade does not allow.
class CascadeError implements Exception {
  const CascadeError(this.message);
  final String message;

  @override
  String toString() => message;
}
