import 'analysis.dart';
import 'models.dart';
import 'scheduling.dart';
import 'threads.dart';

/// The Unified Standing Order (Vral Altos 2.0): what to work on next, across
/// everything, computed from the plan and never kept by hand. It says order
/// only: which time a thing gets is scheduling's to say ([SchedulingQueue]).
/// It shows Deliverables and Tasks, never Sessions.
///
/// 1. **Pinboard**: nodes (and notes) pinned by hand, in pin order.
/// 2. **Threads of work**, side by side: one per open project, by priority
///    (3 first) then sequence, and one per area for work outside projects;
///    merged, named and ordered as the operator set them ([ThreadSettings]).
///    Each has its open Deliverables (with their Tasks) and the Tasks
///    straight under a Milestone, in sequence, dependencies first.
/// 3. **Everyday and recurring** work.
class Uso {
  const Uso({required this.pinboard, required this.threads, required this.recurring});

  final List<UsoItem> pinboard;

  /// Every thread in its order, the hidden ones too ([shown]).
  final List<UsoThread> threads;
  final List<UsoItem> recurring;

  /// The threads the operator looks at.
  Iterable<UsoThread> get shown => threads.where((t) => !t.hidden);
  Iterable<UsoThread> get hidden => threads.where((t) => t.hidden);

  /// Kinds the Standing Order orders.
  static const kinds = {NodeKind.deliverable, NodeKind.task};

  bool get isEmpty => pinboard.isEmpty && recurring.isEmpty && threads.every((t) => t.items.isEmpty);

  /// [horizon]: what is due later is left out (null: nothing is).
  static Uso of(PlanData data, {required DateTime now, Duration? horizon = const Duration(days: 21), PlanAnalysis? analysis}) {
    final a = analysis ?? PlanAnalysis.of(data, now: now);
    final until = horizon == null ? null : now.add(horizon);
    final deps = <String, List<String>>{}; // node → what it waits for
    for (final l in data.liveLinks) {
      if (l.kind == LinkKind.dependency) (deps[l.to] ??= []).add(l.from);
    }

    /// The nearest node above [id] that is a [kind].
    String? above(String id, NodeKind kind) {
      final seen = {id};
      var level = [id];
      while (level.isNotEmpty) {
        final next = <String>[];
        for (final x in level) {
          for (final p in a.parents[x] ?? const <String>[]) {
            if (!seen.add(p)) continue;
            if (data.nodes[p]!.kind == kind) return p;
            next.add(p);
          }
        }
        level = next;
      }
      return null;
    }

    bool open(PlanNode n) => !n.status.isClosed && !a.offPath.contains(n.id) && !a.possible.contains(n.id);
    bool soon(PlanNode n) => until == null || n.dueAt == null || n.dueAt!.isBefore(until);
    // How much is done: of a Deliverable's Tasks (under its Stratagems too),
    // of a Task's Sessions.
    final share = <String, ({int done, int total})>{};
    for (final n in data.nodes.values) {
      final up = switch (n.kind) { NodeKind.task => NodeKind.deliverable, NodeKind.session => NodeKind.task, _ => null };
      if (up == null || n.status == NodeStatus.dropped || a.offPath.contains(n.id) || a.possible.contains(n.id)) continue;
      if (above(n.id, up) case final id?) {
        final s = share[id] ?? (done: 0, total: 0);
        share[id] = (done: s.done + (n.status == NodeStatus.done ? 1 : 0), total: s.total + 1);
      }
    }
    UsoItem item(PlanNode n, [List<UsoItem> tasks = const []]) => UsoItem(n, tasks: tasks, blocked: a.isBlocked(n.id), share: share[n.id], after: [
      for (final d in deps[n.id] ?? const <String>[])
        if (data.nodes[d] case final x? when !x.status.isClosed) d,
    ]);

    final under = <String, List<PlanNode>>{}; // Deliverable → its Tasks
    final tops = <String, List<PlanNode>>{}; // thread member → what is straight in it
    final recurring = <PlanNode>[];
    String memberOf(PlanNode n) {
      final p = above(n.id, NodeKind.project);
      return p != null ? ThreadSettings.project(p) : ThreadSettings.area(n.area ?? 'other');
    }

    for (final n in data.nodes.values) {
      if (!open(n) || !kinds.contains(n.kind)) continue;
      if (n.recurrence != null) {
        recurring.add(n);
        continue;
      }
      if (n.kind != NodeKind.task || !soon(n)) continue;
      final d = above(n.id, NodeKind.deliverable);
      d != null && open(data.nodes[d]!) ? (under[d] ??= []).add(n) : (tops[memberOf(n)] ??= []).add(n);
    }
    for (final n in data.nodes.values) {
      if (n.kind != NodeKind.deliverable || n.recurrence != null || !open(n) || !soon(n) && !under.containsKey(n.id)) continue;
      (tops[memberOf(n)] ??= []).add(n);
    }
    // A Deliverable waits for what its Tasks wait for.
    final holder = {for (final e in under.entries) for (final t in e.value) t.id: e.key};
    final lifted = <String, List<String>>{};
    for (final MapEntry(:key, :value) in deps.entries) {
      for (final (to, from) in [for (final f in value) (key, f), for (final f in value) (holder[key] ?? key, holder[f] ?? f)]) {
        if (to != from) (lifted[to] ??= []).add(from);
      }
    }
    List<UsoItem> items(List<PlanNode> list) => [
      for (final n in ordered(list, lifted)) item(n, [for (final t in ordered(under[n.id] ?? const [], deps)) item(t)]),
    ];

    // The threads: his first, then projects by priority, then areas.
    final projects = [
      for (final p in data.nodes.values)
        if (p.kind == NodeKind.project && open(p)) p,
    ]..sort((x, y) {
        final c = y.priority.compareTo(x.priority);
        if (c != 0) return c;
        final s = (x.sequence ?? double.infinity).compareTo(y.sequence ?? double.infinity);
        return s != 0 ? s : x.title.toLowerCase().compareTo(y.title.toLowerCase());
      });
    final members = {
      for (final p in projects) ThreadSettings.project(p.id),
      for (final area in Areas.all) if (tops.containsKey(ThreadSettings.area(area))) ThreadSettings.area(area),
      ...tops.keys.toList()..sort(), // other areas; work under a project that is closed
    };
    UsoThread thread(String name, List<String> of, {bool hidden = false}) {
      final own = [
        for (final m in of)
          if (m.startsWith('project:')) ?data.nodes[m.substring(8)],
      ];
      return UsoThread(
        id: of.first,
        name: name.isNotEmpty ? name : own.firstOrNull?.title ?? Areas.label(of.first.substring(5)),
        members: of,
        projects: own,
        hidden: hidden,
        // Merged ones are one order.
        items: items([for (final m in of) ...?tops[m]]),
      );
    }

    final threads = <UsoThread>[];
    for (final t in data.threads.threads) {
      final of = [for (final m in t.members) if (members.remove(m)) m];
      if (of.isNotEmpty) threads.add(thread(t.name, of, hidden: t.hidden));
    }
    for (final m in members) {
      threads.add(thread('', [m]));
    }
    return Uso(
      pinboard: [
        for (final n in (data.nodes.values.where((n) => n.pin != null && n.kind != NodeKind.session).toList()..sort((x, y) => x.pin!.compareTo(y.pin!)))) item(n),
      ],
      threads: threads,
      recurring: [for (final n in ordered(recurring, deps)) item(n)],
    );
  }

  /// Every Task in its order: thread by thread, a Deliverable's in its place.
  Iterable<(PlanNode, UsoThread)> get tasks sync* {
    for (final t in threads) {
      for (final i in t.items) {
        if (i.node.kind == NodeKind.task) yield (i.node, t);
        for (final x in i.tasks) {
          yield (x.node, t);
        }
      }
    }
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

  Map<String, Object?> toJson() => {
    'pinboard': [for (final i in pinboard) i.toJson()],
    'threads': [for (final t in threads) t.toJson()],
    'recurring': [for (final i in recurring) i.toJson()],
  };
}

/// A thread of work: a project, an area, or several made one.
class UsoThread {
  const UsoThread({required this.id, required this.name, required this.members, this.projects = const [], this.items = const [], this.hidden = false});

  /// Its first member (`project:<id>`, `area:<area>`).
  final String id;
  final String name;
  final List<String> members;
  final List<PlanNode> projects;

  /// Deliverables, and Tasks under none.
  final List<UsoItem> items;
  final bool hidden;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    if (hidden) 'hidden': true,
    if (members.length > 1) 'members': members,
    if (projects.isNotEmpty) 'priority': projects.first.priority,
    'items': [for (final i in items) i.toJson()],
  };
}

class UsoItem {
  const UsoItem(this.node, {this.tasks = const [], this.blocked = false, this.after = const [], this.share});
  final PlanNode node;

  /// A Deliverable's open Tasks (those under its Stratagems too), in order.
  final List<UsoItem> tasks;
  final bool blocked;

  /// Open nodes it waits for (dependency links).
  final List<String> after;

  /// Done and all, of a Deliverable's Tasks or a Task's Sessions (null: none).
  final ({int done, int total})? share;

  Map<String, Object?> toJson() => {
    'id': node.id,
    'kind': node.kind.name,
    if (node.kind == NodeKind.deliverable) 'form': (node.form ?? DeliverableForm.deliverable).name,
    'title': node.title,
    if (node.priority > 0) 'priority': node.priority,
    if (node.sequence != null) 'sequence': node.sequence,
    if (blocked) 'blocked': true,
    if (after.isNotEmpty) 'after': after,
    if (share case final s?) ...{'done': s.done, 'total': s.total},
    if (node.estMinutes != null) 'estMinutes': node.estMinutes,
    if (node.recurrence != null) 'recurrence': node.recurrence,
    if (node.area != null) 'area': node.area,
    if (node.dueAt != null) 'dueAt': node.dueAt!.toUtc().toIso8601String(),
    if (tasks.isNotEmpty) 'tasks': [for (final t in tasks) t.toJson()],
  };
}
