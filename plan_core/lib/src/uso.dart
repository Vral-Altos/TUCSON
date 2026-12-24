import 'analysis.dart';
import 'models.dart';

/// The Unified Standing Order (operator's Planning Protocol 2, 02/12/26): what
/// to work on next across projects, generated from the plan rather than kept
/// by hand. No time blocks or deadlines are set here; order only.
///
/// 1. **Pinboard**: nodes (and notes) pinned by hand, in pin order.
/// 2. **Projects**: open projects by priority (3 first), then their own
///    sequence, each with its open work for the next [horizon] (tasks,
///    subtasks, Sessions beneath it) in sequence order, dependencies first.
/// 3. **Non-project work**, by area (admin, personal, recreational, …).
/// 4. **Daily and recurring** work.
class Uso {
  const Uso({required this.pinboard, required this.projects, required this.areas, required this.recurring});

  final List<UsoItem> pinboard;
  final List<UsoProject> projects;

  /// Area → its open work, in sequence order.
  final Map<String, List<UsoItem>> areas;
  final List<UsoItem> recurring;

  /// Kinds that make up a sequence of work.
  static const workKinds = {NodeKind.task, NodeKind.subtask, NodeKind.session};

  static Uso of(PlanData data, {required DateTime now, Duration horizon = const Duration(days: 21), PlanAnalysis? analysis}) {
    final a = analysis ?? PlanAnalysis.of(data, now: now);
    final until = now.add(horizon);
    final breakdownParents = <String, List<String>>{};
    final deps = <String, List<String>>{}; // node → what it waits for
    for (final l in data.liveLinks) {
      if (l.kind == LinkKind.breakdown) (breakdownParents[l.to] ??= []).add(l.from);
      if (l.kind == LinkKind.dependency) (deps[l.to] ??= []).add(l.from);
    }
    String? projectOf(String id) {
      final seen = <String>{id};
      var frontier = [id];
      while (frontier.isNotEmpty) {
        final next = <String>[];
        for (final f in frontier) {
          for (final p in breakdownParents[f] ?? const <String>[]) {
            if (!seen.add(p)) continue;
            if (data.nodes[p]?.kind == NodeKind.project) return p;
            next.add(p);
          }
        }
        frontier = next;
      }
      return null;
    }

    bool open(PlanNode n) => !n.status.isClosed && !a.offPath.contains(n.id) && !a.possible.contains(n.id);
    bool soon(PlanNode n) {
      final when = n.startAt ?? n.dueAt;
      return when == null || when.isBefore(until);
    }

    UsoItem item(PlanNode n) => UsoItem(n, blocked: a.isBlocked(n.id), after: [
      for (final d in deps[n.id] ?? const <String>[])
        if (data.nodes[d] case final x? when !x.status.isClosed) d,
    ]);

    final byProject = <String, List<PlanNode>>{};
    final byArea = <String, List<PlanNode>>{};
    final recurring = <PlanNode>[];
    for (final n in data.nodes.values) {
      if (!open(n) || n.isCalendarEvent) continue;
      if (n.recurrence != null) {
        recurring.add(n);
        continue;
      }
      if (!workKinds.contains(n.kind) || !soon(n)) continue;
      final p = projectOf(n.id);
      if (p != null) {
        (byProject[p] ??= []).add(n);
      } else {
        (byArea[n.area ?? 'other'] ??= []).add(n);
      }
    }
    final projects = [
      for (final p in data.nodes.values)
        if (p.kind == NodeKind.project && open(p)) p,
    ]..sort((x, y) {
        final c = y.priority.compareTo(x.priority);
        if (c != 0) return c;
        final s = (x.sequence ?? double.infinity).compareTo(y.sequence ?? double.infinity);
        return s != 0 ? s : x.title.toLowerCase().compareTo(y.title.toLowerCase());
      });
    return Uso(
      pinboard: [
        for (final n in (data.nodes.values.where((n) => n.pin != null).toList()..sort((x, y) => x.pin!.compareTo(y.pin!)))) item(n),
      ],
      projects: [for (final p in projects) UsoProject(p, [for (final n in ordered(byProject[p.id] ?? const [], deps)) item(n)])],
      areas: {
        for (final area in [...Areas.all, ...byArea.keys.where((k) => !Areas.all.contains(k)).toList()..sort()])
          if (byArea[area] case final list?) area: [for (final n in ordered(list, deps)) item(n)],
      },
      recurring: [for (final n in ordered(recurring, deps)) item(n)],
    );
  }

  /// [nodes] by sequence (unsequenced last, then by due, start and age),
  /// with every node after what it depends on among them.
  static List<PlanNode> ordered(List<PlanNode> nodes, Map<String, List<String>> deps) {
    int cmpTime(DateTime? x, DateTime? y) => (x ?? DateTime(9999)).compareTo(y ?? DateTime(9999));
    final sorted = [...nodes]..sort((x, y) {
        var c = (x.sequence ?? double.infinity).compareTo(y.sequence ?? double.infinity);
        if (c == 0) c = cmpTime(x.dueAt, y.dueAt);
        if (c == 0) c = cmpTime(x.startAt, y.startAt);
        if (c == 0) c = cmpTime(x.createdAt, y.createdAt);
        return c != 0 ? c : x.id.compareTo(y.id);
      });
    final ids = {for (final n in sorted) n.id};
    final placed = <String>{};
    final out = <PlanNode>[];
    final pending = [...sorted];
    while (pending.isNotEmpty) {
      // The first whose dependencies (among these) are placed; a cycle takes the first.
      final i = pending.indexWhere((n) => (deps[n.id] ?? const []).every((d) => !ids.contains(d) || placed.contains(d)));
      final n = pending.removeAt(i < 0 ? 0 : i);
      placed.add(n.id);
      out.add(n);
    }
    return out;
  }

  Map<String, Object?> toJson({Map<String, Object?> Function(UsoItem)? describe}) {
    final d = describe ?? (UsoItem i) => i.toJson();
    return {
      'pinboard': [for (final i in pinboard) d(i)],
      'projects': [
        for (final p in projects)
          {'id': p.project.id, 'title': p.project.title, 'priority': p.project.priority, 'tasks': [for (final i in p.tasks) d(i)]},
      ],
      'nonProject': {for (final MapEntry(:key, :value) in areas.entries) key: [for (final i in value) d(i)]},
      'recurring': [for (final i in recurring) d(i)],
    };
  }
}

class UsoProject {
  const UsoProject(this.project, this.tasks);
  final PlanNode project;
  final List<UsoItem> tasks;
}

class UsoItem {
  const UsoItem(this.node, {this.blocked = false, this.after = const []});
  final PlanNode node;
  final bool blocked;

  /// Open nodes it waits for (dependency links).
  final List<String> after;

  Map<String, Object?> toJson() => {
    'id': node.id,
    'kind': node.kind.name,
    'title': node.title,
    if (node.sequence != null) 'sequence': node.sequence,
    if (blocked) 'blocked': true,
    if (after.isNotEmpty) 'after': after,
    if (node.estMinutes != null) 'estMinutes': node.estMinutes,
    if (node.recurrence != null) 'recurrence': node.recurrence,
    if (node.isAgentWork) 'executor': node.executor,
    if (node.area != null) 'area': node.area,
    if (node.dueAt != null) 'dueAt': node.dueAt!.toUtc().toIso8601String(),
    if (node.startAt != null) 'startAt': node.startAt!.toUtc().toIso8601String(),
  };
}
