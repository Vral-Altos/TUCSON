import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart' hide Placement;

/// The operator's plan (the TUCSON app's canvases) for the agent: the same
/// models and analysis as the app (`plan_core`), read from and written to the
/// platform Firestore with IAM.
class PlanStore {
  PlanStore(this.db, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final Firestore db;
  final DateTime Function() _clock;

  Future<PlanData> load() async {
    final (nodes, links, canvases, placements) = await (
      db.list(PlanCollections.nodes, max: 5000),
      db.list(PlanCollections.links, max: 10000),
      db.list(PlanCollections.canvases, max: 200),
      db.list(PlanCollections.placements, max: 20000),
    ).wait;
    return PlanData(
      nodes: {for (final d in nodes) d.id: PlanNode.fromFields(d.id, d.data)},
      links: {for (final d in links) d.id: PlanLink.fromFields(d.id, d.data)},
      canvases: {for (final d in canvases) d.id: PlanCanvas.fromFields(d.id, d.data)},
      placements: {for (final d in placements) d.id: Placement.fromFields(d.data)},
    );
  }

  static String? _iso(DateTime? t) => t?.toUtc().toIso8601String();

  Map<String, Object?> _node(PlanNode n, PlanData data, PlanAnalysis a, {bool notes = true}) => {
    'id': n.id,
    'kind': n.kind.name,
    'title': n.title,
    'status': n.status.name,
    if (n.priority > 0) 'priority': n.priority,
    'startAt': ?_iso(n.startAt),
    'endAt': ?_iso(n.endAt),
    'dueAt': ?_iso(n.dueAt),
    if (notes && n.notes.isNotEmpty) 'notes': n.notes.length > 600 ? '${n.notes.substring(0, 600)}…' : n.notes,
    'flags': [
      if (a.offPath.contains(n.id)) 'offPlan',
      if (a.contingent.contains(n.id)) 'contingent',
      if (a.isBlocked(n.id)) 'blocked',
      if (a.overdue.contains(n.id)) 'overdue',
      if (a.slipped.contains(n.id)) 'slipped',
      if (a.openDecisions.contains(n.id)) 'openDecision',
    ],
    if (a.isBlocked(n.id)) 'blockedBy': [for (final b in a.blockedBy[n.id]!) data.nodes[b]?.title ?? b],
    if (a.progress[n.id] case final p? when p.total > 0) 'progress': '${p.done}/${p.total}',
  };

  /// The whole plan, interpreted: what is live, contingent, blocked or off the
  /// plan, the open decisions and what can be done next.
  Future<Map<String, Object?>> overview({String? canvas, bool includeClosed = false}) async {
    final data = await load();
    final now = _clock();
    final a = PlanAnalysis.of(data, now: now);
    Set<String>? only;
    if (canvas != null && canvas.isNotEmpty) {
      final c = data.canvases.values.where((c) => c.id == canvas || c.name.toLowerCase() == canvas.toLowerCase()).firstOrNull;
      if (c == null) throw FormatException('No canvas "$canvas"');
      only = {
        for (final p in data.placementsOn(c.id)) p.nodeId,
        if (c.kind == CanvasKind.timescale && c.showAllTimed) ...data.nodes.values.where((n) => n.isTimed).map((n) => n.id),
      };
    }
    final nodes = data.nodes.values
        .where((n) => (only == null || only.contains(n.id)) && (includeClosed || !n.status.isClosed))
        .toList()
      ..sort((x, y) => (x.kind.rank ?? 9).compareTo(y.kind.rank ?? 9));
    final ids = nodes.map((n) => n.id).toSet();
    return {
      'now': _iso(now),
      'canvases': [for (final c in data.orderedCanvases) {'id': c.id, 'name': c.name, 'kind': c.kind.name}],
      'counts': {
        'nodes': data.nodes.length,
        'open': data.nodes.values.where((n) => !n.status.isClosed).length,
        'overdue': a.overdue.length,
        'openDecisions': a.openDecisions.length,
        'offPlan': a.offPath.length,
      },
      'nodes': [for (final n in nodes) _node(n, data, a)],
      'links': [
        for (final l in data.liveLinks)
          if (ids.contains(l.from) || ids.contains(l.to))
            {
              'id': l.id,
              'from': l.from,
              'to': l.to,
              'kind': l.kind.name,
              if (l.kind == LinkKind.branch) 'condition': l.condition,
              if (l.kind == LinkKind.branch) 'outcome': l.outcome.name,
              if (a.conflicts.contains(l.id)) 'conflict': 'scheduled out of order',
            },
      ],
      'openDecisions': [for (final id in a.openDecisions) _decision(id, data)],
      'nextActions': [for (final n in a.nextActions(data).take(15)) _node(n, data, a, notes: false)],
    };
  }

  Map<String, Object?> _decision(String id, PlanData data) => {
    'nodeId': id,
    'title': data.nodes[id]?.title,
    'branches': [
      for (final l in data.liveLinks)
        if (l.from == id && l.kind == LinkKind.branch)
          {'linkId': l.id, 'condition': l.condition, 'outcome': l.outcome.name, 'leadsTo': data.nodes[l.to]?.title},
    ],
  };

  Future<List<Map<String, Object?>>> nextActions({int limit = 20}) async {
    final data = await load();
    final a = PlanAnalysis.of(data, now: _clock());
    return [for (final n in a.nextActions(data).take(limit)) _node(n, data, a, notes: false)];
  }

  /// Records which scenario happened. Taking a branch rejects its pending
  /// siblings. Returns what changed and what fell off (or came back onto) the plan.
  Future<Map<String, Object?>> resolve(String linkId, BranchOutcome outcome) async {
    final data = await load();
    final link = data.links[linkId];
    if (link == null) throw FormatException('No link $linkId');
    if (link.kind != LinkKind.branch) throw FormatException('$linkId is a ${link.kind.name} link, not a branch');
    final now = _clock();
    final before = PlanAnalysis.of(data, now: now);
    final changed = resolveBranch(data.links, linkId, outcome);
    await db.commit([
      for (final l in changed)
        db.updateWrite('${PlanCollections.links}/${l.id}', {'outcome': l.outcome.name, 'updatedAt': now.toUtc()}),
    ]);
    final after = PlanAnalysis.of(
      PlanData(nodes: data.nodes, links: {...data.links, for (final l in changed) l.id: l}, canvases: data.canvases),
      now: now,
    );
    String title(String id) => data.nodes[id]?.title ?? id;
    return {
      'changed': [for (final l in changed) {'linkId': l.id, 'condition': l.condition, 'outcome': l.outcome.name, 'leadsTo': title(l.to)}],
      'nowOffPlan': [for (final id in after.offPath.difference(before.offPath)) title(id)],
      'backOnPlan': [for (final id in before.offPath.difference(after.offPath)) title(id)],
    };
  }

  /// Changes a node's status, times or notes. `clear` empties time fields.
  Future<Map<String, Object?>> updateNode(String id, Map<String, Object?> args) async {
    final data = await load();
    final node = data.nodes[id];
    if (node == null) throw FormatException('No node $id');
    final fields = <String, Object?>{};
    if (args['status'] case final String s) {
      if (!NodeStatus.values.any((v) => v.name == s)) throw FormatException('status must be planned, active, done or dropped');
      fields['status'] = s;
    }
    if (args['title'] case final String t when t.trim().isNotEmpty) fields['title'] = t.trim();
    if (args['priority'] case final num p) fields['priority'] = p.toInt().clamp(0, 3);
    if (args['notes'] case final String n) fields['notes'] = n;
    for (final key in const ['startAt', 'endAt', 'dueAt']) {
      if (args[key] case final String s) {
        final t = DateTime.tryParse(s);
        if (t == null) throw FormatException('$key is not an ISO 8601 time');
        fields[key] = t.toUtc();
      }
    }
    for (final key in [for (final c in (args['clear'] as List? ?? const [])) '$c']) {
      if (!const ['startAt', 'endAt', 'dueAt'].contains(key)) throw FormatException('clear takes startAt, endAt, dueAt');
      fields[key] = null;
    }
    final start = fields.containsKey('startAt') ? fields['startAt'] as DateTime? : node.startAt;
    final end = fields.containsKey('endAt') ? fields['endAt'] as DateTime? : node.endAt;
    if (start == null && end != null) throw FormatException('an end needs a start');
    if (start != null && end != null && !end.isAfter(start)) throw FormatException('endAt must be after startAt');
    if (fields.isEmpty) throw FormatException('nothing to change');
    fields['updatedAt'] = _clock().toUtc();
    await db.set('${PlanCollections.nodes}/$id', fields, mask: fields.keys.toList());
    final updated = PlanNode.fromFields(id, {...node.toFields(), ...fields});
    final next = PlanData(nodes: {...data.nodes, id: updated}, links: data.links, canvases: data.canvases);
    return _node(updated, next, PlanAnalysis.of(next, now: _clock()));
  }
}
