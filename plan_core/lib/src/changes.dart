import 'contexts.dart';
import 'models.dart';
import 'processing.dart';
import 'rollouts.dart';
import 'threads.dart';

/// One document's state before and after an edit (null = absent). Fields are
/// plain Dart values (timestamps as [DateTime]).
class DocWrite {
  const DocWrite(this.collection, this.id, {this.before, this.after});

  final String collection;
  final String id;
  final Map<String, Object?>? before;
  final Map<String, Object?>? after;

  DocWrite get inverse => DocWrite(collection, id, before: after, after: before);

  String get path => '$collection/$id';

  Map<String, Object?> toFields() => {'collection': collection, 'id': id, 'before': before, 'after': after};

  static DocWrite fromFields(Map<String, Object?> f) => DocWrite(
    f['collection'] as String,
    f['id'] as String,
    before: (f['before'] as Map?)?.cast<String, Object?>(),
    after: (f['after'] as Map?)?.cast<String, Object?>(),
  );
}

/// An edit as a set of document writes, applied atomically. Undo applies
/// [inverse]. The app and TUCSON's MCP server both edit the plan this way.
class Change {
  const Change(this.label, this.writes);

  final String label;
  final List<DocWrite> writes;

  bool get isEmpty => writes.isEmpty;

  Change get inverse => Change(label, [for (final w in writes.reversed) w.inverse]);

  /// Several edits made one after the other as one: each document once, from
  /// its first state to its last.
  factory Change.join(String label, Iterable<Change> changes) {
    final all = <String, DocWrite>{};
    for (final c in changes) {
      for (final w in c.writes) {
        all[w.path] = DocWrite(w.collection, w.id, before: all.containsKey(w.path) ? all[w.path]!.before : w.before, after: w.after);
      }
    }
    return Change(label, [for (final w in all.values) if (w.before != null || w.after != null) w]);
  }

  /// Both changes, applied together, under [label].
  Change merge(Change other, {String? label}) => Change(label ?? this.label, [...writes, ...other.writes]);
}

/// An edit TUCSON made to the plan, kept so the operator (or TUCSON) can see
/// and revert it (`tucson_plan_changes`).
class AgentChange {
  const AgentChange({
    required this.id,
    required this.summary,
    required this.reason,
    required this.at,
    required this.change,
    this.by = 'tucson',
    this.revertedAt,
  });

  final String id;
  final String summary;
  final String reason;
  final DateTime at;
  final String by;
  final Change change;
  final DateTime? revertedAt;

  Map<String, Object?> toFields() => {
    'summary': summary,
    'reason': reason,
    'at': at,
    'by': by,
    'writes': [for (final w in change.writes) w.toFields()],
    'revertedAt': revertedAt,
  };

  static AgentChange fromFields(String id, Map<String, Object?> f) => AgentChange(
    id: id,
    summary: f['summary'] as String? ?? '',
    reason: f['reason'] as String? ?? '',
    at: f['at'] is DateTime ? f['at'] as DateTime : DateTime.fromMillisecondsSinceEpoch(0),
    by: f['by'] as String? ?? 'tucson',
    change: Change(f['summary'] as String? ?? '', [
      for (final w in (f['writes'] as List? ?? const [])) DocWrite.fromFields((w as Map).cast<String, Object?>()),
    ]),
    revertedAt: f['revertedAt'] is DateTime ? f['revertedAt'] as DateTime : null,
  );

  /// Documents whose current state is not what this change left: reverting
  /// would overwrite later edits. [current] maps a path to its fields (null =
  /// absent); timestamps compared to the millisecond.
  List<String> driftedPaths(Map<String, Map<String, Object?>?> current) => [
    for (final w in change.writes)
      if (!sameFields(current[w.path], w.after)) w.path,
  ];
}

/// Two documents' fields are the same (ignoring `updatedAt`, the derived
/// `remindAt`, and which version of the code wrote them).
bool sameFields(Map<String, Object?>? a, Map<String, Object?>? b) {
  if (a == null || b == null) return a == null && b == null;
  Object? norm(Object? v) => switch (v) {
    DateTime t => t.millisecondsSinceEpoch,
    num n => n.toDouble(),
    Map m => {for (final e in m.entries) '${e.key}': norm(e.value)},
    List l => [for (final x in l) norm(x)],
    _ => v,
  };
  final keys = {...a.keys, ...b.keys}..remove('updatedAt')..remove('remindAt')..remove('model');
  for (final k in keys) {
    if ('${norm(a[k])}' != '${norm(b[k])}') return false;
  }
  return true;
}

/// Where a node's card sits when nobody placed it by hand: right of its
/// parent (below the parent's other children), or below everything on the
/// canvas. Flow canvases only; card sizes are the app's (`cardFootprint`).
({double x, double y}) autoPosition(PlanData data, String canvasId, {String? parentId}) {
  final placements = {for (final p in data.placementsOn(canvasId)) p.nodeId: p};
  final parent = parentId == null ? null : placements[parentId];
  if (parent != null) {
    final parentKind = data.nodes[parentId]?.kind ?? NodeKind.task;
    final x = parent.x + placedSize(parent, parentKind).width + 72;
    final kids = [
      for (final l in data.liveLinks)
        if (l.from == parentId && placements[l.to] != null) placements[l.to]!,
    ];
    final y = kids.isEmpty
        ? parent.y
        : kids.map((p) => p.y + placedSize(p, data.nodes[p.nodeId]!.kind).height).reduce((a, b) => a > b ? a : b) + 16;
    return (x: x, y: y);
  }
  if (placements.isEmpty) return (x: 0, y: 0);
  final left = placements.values.map((p) => p.x).reduce((a, b) => a < b ? a : b);
  final bottom = placements.values
      .map((p) => p.y + placedSize(p, data.nodes[p.nodeId]?.kind ?? NodeKind.task).height)
      .reduce((a, b) => a > b ? a : b);
  return (x: left, y: bottom + 80);
}

/// A placed card's size: the one the operator gave it, else its kind's.
({double width, double height}) placedSize(Placement p, NodeKind k) {
  final d = cardFootprint(k);
  return (width: p.w ?? d.width, height: p.h ?? d.height);
}

/// Card limits when resizing (world pixels).
const double minCardWidth = 140, maxCardWidth = 720, minCardHeight = 44, maxCardHeight = 480;

/// A card's default size on a Flow canvas (world pixels).
({double width, double height}) cardFootprint(NodeKind k) => switch (k) {
  NodeKind.goal => (width: 288, height: 64),
  NodeKind.project => (width: 264, height: 62),
  NodeKind.subgoal || NodeKind.strategy => (width: 276, height: 62),
  NodeKind.session => (width: 208, height: 50),
  NodeKind.note => (width: 240, height: 54),
  _ => (width: 228, height: 54),
};

extension AppliedChange on PlanData {
  /// The plan with [change] written, as the database would have it.
  PlanData after(Change change) {
    final n = {...nodes}, l = {...links}, c = {...canvases}, p = {...placements}, i = {...processing}, a = {...answers}, r = {...rollouts}, x = {...contexts};
    var settings = contextSettings;
    var threads = this.threads;
    void put<T>(Map<String, T> into, DocWrite w, T Function(Map<String, Object?> f) parse, [String Function(T)? key]) {
      if (w.after == null) {
        into.removeWhere((k, v) => (key?.call(v) ?? k) == w.id);
      } else {
        final v = parse(w.after!);
        into[v is PlanAnswer ? v.key : w.id] = v;
      }
    }

    for (final w in change.writes) {
      switch (w.collection) {
        case PlanCollections.nodes:
          put(n, w, (f) => PlanNode.fromFields(w.id, f));
        case PlanCollections.links:
          put(l, w, (f) => PlanLink.fromFields(w.id, f));
        case PlanCollections.canvases:
          put(c, w, (f) => PlanCanvas.fromFields(w.id, f));
        case PlanCollections.placements:
          put(p, w, Placement.fromFields);
        case PlanCollections.processing:
          put(i, w, (f) => ProcessingItem.fromFields(w.id, f));
        case PlanCollections.answers:
          put(a, w, PlanAnswer.fromFields, (v) => v.id);
        case PlanCollections.rollouts:
          put(r, w, (f) => Rollout.fromFields(w.id, f));
        case PlanCollections.contexts when w.id == ContextSettings.docId:
          settings = ContextSettings.fromFields(w.after ?? const {});
        case PlanCollections.settings when w.id == ThreadSettings.docId:
          threads = ThreadSettings.fromFields(w.after ?? const {});
        case PlanCollections.contexts:
          put(x, w, (f) => LetrContext.fromFields(w.id, f));
      }
    }
    return PlanData(nodes: n, links: l, canvases: c, placements: p, processing: i, answers: a, rollouts: r, contexts: x, contextSettings: settings, threads: threads);
  }
}
