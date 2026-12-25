import 'changes.dart';
import 'models.dart';

/// The cascade (Vral Altos 2.0, 25/12/26): goal → sub-goal → strategy →
/// project → milestone → deliverable → stratagem → task → session, where some
/// levels may be left out. Events, decisions and notes stand alone: they have
/// no breakdown links (dependencies and branches are free).
abstract final class Cascade {
  static const _parents = <NodeKind, List<NodeKind>>{
    NodeKind.subgoal: [NodeKind.goal],
    NodeKind.strategy: [NodeKind.subgoal, NodeKind.goal],
    NodeKind.project: [NodeKind.strategy, NodeKind.subgoal, NodeKind.goal],
    NodeKind.milestone: [NodeKind.project],
    NodeKind.deliverable: [NodeKind.milestone, NodeKind.project],
    NodeKind.stratagem: [NodeKind.deliverable, NodeKind.milestone],
    NodeKind.task: [NodeKind.stratagem, NodeKind.deliverable, NodeKind.milestone],
    NodeKind.session: [NodeKind.task],
  };

  /// The usual span of a level, in days (shortest, longest).
  static const usualDays = <NodeKind, (int, int)>{
    NodeKind.goal: (3650, 36500),
    NodeKind.subgoal: (1461, 3653),
    NodeKind.strategy: (365, 1461),
    NodeKind.project: (365, 731),
    NodeKind.milestone: (120, 366),
    NodeKind.deliverable: (28, 124),
    NodeKind.stratagem: (1, 62),
    NodeKind.task: (0, 31),
  };

  static const _usual = <NodeKind, String>{
    NodeKind.goal: '10 years or more', NodeKind.subgoal: '4–10 years', NodeKind.strategy: '1–4 years', NodeKind.project: '1–2 years',
    NodeKind.milestone: '4–12 months', NodeKind.deliverable: '1–4 months', NodeKind.stratagem: 'under 2 months', NodeKind.task: 'under a month',
  };

  /// A hint, never a refusal: [n] runs over another span than its level
  /// usually does. From its start, or since it was made (then only "longer").
  static String? spanHint(PlanNode n) {
    final usual = usualDays[n.kind], to = n.dueAt ?? n.endAt, from = n.startAt ?? n.createdAt;
    if (usual == null || to == null || from == null || !to.isAfter(from)) return null;
    final days = to.difference(from).inHours / 24;
    final long = days > usual.$2 + 1, short = n.startAt != null && days < usual.$1;
    return long || short ? '${long ? 'Longer' : 'Shorter'} than a ${n.label} usually takes (${_usual[n.kind]})' : null;
  }

  /// What a [k] can hang from (none: a goal, or a kind that stands alone).
  static List<NodeKind> parentsOf(NodeKind k) => _parents[k] ?? const [];

  static bool fits(NodeKind parent, NodeKind child) => parentsOf(child).contains(parent);

  /// What a [k] breaks down into, the usual one first.
  static List<NodeKind> childrenOf(NodeKind k) => switch (k) {
    NodeKind.deliverable => const [NodeKind.task, NodeKind.stratagem],
    _ => [for (final c in _parents.keys) if (fits(k, c)) c],
  };

  /// [n] should hang from something. Tasks of an area (admin, home, NS …) and
  /// recurring ones need no project; a Session always needs its Task.
  static bool needsParent(PlanNode n) =>
      parentsOf(n.kind).isNotEmpty &&
      !(n.kind == NodeKind.task && (n.recurrence != null || n.area != null && n.area != Areas.project));

  /// "A Task goes under a Stratagem, a Deliverable or a Milestone".
  static String rule(NodeKind k) {
    final p = parentsOf(k);
    if (k == NodeKind.goal) return 'A Goal is at the top: nothing is above it';
    if (p.isEmpty) return '${_a(k)} stands alone: it is not part of a breakdown';
    return '${_a(k)} goes under ${_or([for (final x in p) _a(x).replaceFirst('A', 'a')])}';
  }

  static String _or(List<String> l) => l.length < 2 ? l.join() : '${l.sublist(0, l.length - 1).join(', ')} or ${l.last}';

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
