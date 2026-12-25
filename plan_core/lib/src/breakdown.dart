import 'analysis.dart';
import 'cascade.dart';
import 'changes.dart';
import 'edits.dart';
import 'models.dart';
import 'order.dart';
import 'scheduling.dart';
import 'uso.dart';

/// What a breakdown lacks at a node.
enum GapKind { missing, coarse }

class BreakdownGap {
  const BreakdownGap(this.kind, this.text);
  final GapKind kind;

  /// "No Tasks yet", "4 h in one Session".
  final String text;
}

/// A child TUCSON proposes for a node.
class ProposedChild {
  const ProposedChild(this.title, this.kind, {this.estMinutes});
  final String title;
  final NodeKind kind;
  final int? estMinutes;

  ProposedChild copyWith({String? title}) => ProposedChild(title ?? this.title, kind, estMinutes: estMinutes);
}

/// The cascade as a tree to plan in (T-Processing): what hangs from what, in
/// order, and where the breakdown is missing or too coarse. It knows nothing
/// of times: those are scheduling's ([SchedulingQueue]).
class Breakdown {
  Breakdown(this.data, {required DateTime now, PlanAnalysis? analysis}) : a = analysis ?? PlanAnalysis.of(data, now: now) {
    for (final l in data.liveLinks) {
      if (l.kind == LinkKind.dependency) (_deps[l.to] ??= []).add(l.from);
    }
  }

  final PlanData data;
  final PlanAnalysis a;
  final _deps = <String, List<String>>{};
  final _gaps = <String, BreakdownGap?>{};
  final _children = <String, List<PlanNode>>{};
  final _under = <String, int>{};

  bool _shown(PlanNode n) => n.kind.rank != null && n.status != NodeStatus.dropped && !a.offPath.contains(n.id);

  /// What hangs from nothing above it, the highest levels first.
  late final List<PlanNode> roots = _byLevel([
    for (final n in data.nodes.values)
      if (_shown(n) && !n.status.isClosed && n.recurrence == null && (a.parents[n.id] ?? const <String>[]).every((p) => !_shown(data.nodes[p]!))) n,
  ]);

  /// [id]'s children in order, closed ones too.
  List<PlanNode> children(String id) => _children[id] ??= _byLevel([
    for (final k in {...?a.children[id]}) if (data.nodes[k] case final n? when _shown(n)) n,
  ]);

  List<PlanNode> _byLevel(List<PlanNode> l) {
    final kinds = {for (final n in l) n.kind}.toList()..sort((x, y) => x.index - y.index);
    return [for (final k in kinds) ...Uso.ordered([for (final n in l) if (n.kind == k) n], _deps)];
  }

  /// What it hangs from, from the top down.
  List<PlanNode> path(String id) {
    final out = <PlanNode>[], seen = {id};
    var at = id;
    while (true) {
      final p = (a.parents[at] ?? const <String>[]).where(seen.add).firstOrNull;
      if (p == null) return out.reversed.toList();
      out.add(data.nodes[p]!);
      at = p;
    }
  }

  /// What [id]'s own breakdown lacks (null: nothing).
  BreakdownGap? gap(String id) => _gaps.putIfAbsent(id, () => _gap(id));

  BreakdownGap? _gap(String id) {
    final n = data.nodes[id]!;
    if (n.status.isClosed || n.outcome != null) return null;
    final kids = children(id);
    if (n.kind == NodeKind.session) {
      final m = n.estMinutes ?? n.duration?.inMinutes ?? 0;
      return m > SchedulingQueue.longest && !n.isAgentWork ? BreakdownGap(GapKind.coarse, '${_time(m)} in one Session') : null;
    }
    if (kids.isEmpty) {
      if (n.form == DeliverableForm.deadline || n.recurrence != null) return null;
      return BreakdownGap(GapKind.missing, 'No ${Cascade.childrenOf(n.kind).first.label}s yet');
    }
    if (n.kind == NodeKind.task) {
      final own = kids.fold(0, (m, s) => m + (s.estMinutes ?? 0));
      if (n.estMinutes != null && kids.every((s) => s.estMinutes != null) && own * 2 < n.estMinutes!) {
        return BreakdownGap(GapKind.coarse, 'Sessions cover ${_time(own)} of ${_time(n.estMinutes!)}');
      }
    }
    final span = Cascade.spanHint(n);
    return span != null && span.startsWith('Longer') ? BreakdownGap(GapKind.coarse, span) : null;
  }

  static String _time(int m) => m < 60 ? '$m min' : m % 60 == 0 ? '${m ~/ 60} h' : '${(m / 60).toStringAsFixed(1)} h';

  /// How many gaps are beneath [id] (itself not counted).
  int gapsUnder(String id) => _under[id] ??= _gapsUnder(id);

  int _gapsUnder(String id) {
    var n = 0;
    final seen = {id}, stack = [id];
    while (stack.isNotEmpty) {
      for (final k in children(stack.removeLast())) {
        if (!seen.add(k.id)) continue;
        if (gap(k.id) != null) n++;
        stack.add(k.id);
      }
    }
    return n;
  }

  /// Its Sessions that have no time yet: scheduling's next step.
  bool readyToSchedule(String id) {
    final seen = {id}, stack = [id];
    while (stack.isNotEmpty) {
      final x = stack.removeLast(), n = data.nodes[x]!;
      if (n.kind == NodeKind.session && !n.isTimed && !n.status.isClosed && n.outcome == null) return true;
      stack.addAll([for (final k in a.children[x] ?? const <String>[]) if (seen.add(k)) k]);
    }
    return false;
  }

  /// What TUCSON proposes under [id] and waits for an answer: a `breakdown`
  /// suggestion with `children` ([{title, kind, estMinutes}]) or `titles`.
  static List<ProposedChild> proposed(PlanData data, String id, DateTime now) {
    final n = data.nodes[id], i = data.processing[id], s = i?.suggestion;
    if (n == null || i == null || s?.action != 'breakdown' || !i.isOpen(n, now)) return const [];
    final usual = PlanEdits(data, (_) => '').childKind(id);
    final list = s!.params['children'] ?? s.params['titles'];
    return [
      for (final c in list is List ? list : const [])
        if (c is String && c.trim().isNotEmpty && usual != null)
          ProposedChild(c.trim(), usual)
        else if (c is Map && c['title'] is String && (c['title'] as String).trim().isNotEmpty)
          if (NodeKind.values.where((k) => k.name == c['kind']).firstOrNull ?? usual case final k? when Cascade.fits(n.kind, k))
            ProposedChild((c['title'] as String).trim(), k, estMinutes: c['estMinutes'] is num ? (c['estMinutes'] as num).toInt() : null),
    ];
  }
}

extension BreakdownEdits on PlanEdits {
  /// Makes [children] under [id] and settles TUCSON's proposal, as one change.
  Change acceptBreakdown(String id, List<ProposedChild> children) {
    var at = data;
    final made = <Change>[];
    for (final c in children) {
      final (change, _) = PlanEdits(at, newId).addChild(id, c.title, kind: c.kind, estMinutes: c.estMinutes);
      made.add(change);
      at = at.after(change);
    }
    return Change.join('Break down', [...made, _answered(id, children.isEmpty ? 'Rejected' : 'Accepted')]);
  }

  Change rejectBreakdown(String id) => Change('Reject breakdown', _answered(id, 'Rejected').writes);

  Change _answered(String id, String answer) => updateProcessing([
    if (data.processing[id] case final i?) i.copyWith(doneAt: DateTime.now(), answer: answer),
  ]);
}
