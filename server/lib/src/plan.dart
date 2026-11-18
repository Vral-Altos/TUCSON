import 'dart:math';

import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart' hide Placement;

/// The operator's plan (the TUCSON app's canvases) for the agent: the same
/// models, analysis and edits as the app (`plan_core`), read and written in
/// the platform Firestore with IAM. TUCSON edits it on its own judgement;
/// every edit is one atomic [Change] logged as an [AgentChange] in
/// `tucson_plan_changes`, so the operator (or TUCSON) can see and revert it.
class PlanStore {
  PlanStore(this.db, {DateTime Function()? clock, Random? random})
    : _clock = clock ?? DateTime.now,
      _random = random ?? Random.secure();

  final Firestore db;
  final DateTime Function() _clock;
  final Random _random;

  static const _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';

  /// A Firestore-style document id.
  String newId([String _ = '']) =>
      String.fromCharCodes(List.generate(20, (_) => _alphabet.codeUnitAt(_random.nextInt(_alphabet.length))));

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

  PlanEdits _edits(PlanData data) => PlanEdits(data, newId, clock: () => _clock().toUtc());

  String _name(String path) => 'projects/${db.rest.project}/databases/${db.database}/documents/$path';

  /// Writes [change] and its log entry in one commit. Returns the log id.
  Future<String?> apply(Change change, {required String summary, String reason = ''}) async {
    if (change.isEmpty) return null;
    if (change.writes.length > 400) {
      throw FormatException('too much in one change (${change.writes.length} writes); split it');
    }
    final id = newId();
    final entry = AgentChange(id: id, summary: summary, reason: reason, at: _clock().toUtc(), change: change);
    await db.commit([
      for (final w in change.writes)
        if (w.after == null)
          {'delete': _name(w.path)}
        else
          // Replace the document: every field before or after is in the mask.
          db.updateWrite(w.path, w.after!, mask: {...?w.before?.keys, ...w.after!.keys}.toList()),
      db.updateWrite('${PlanCollections.changes}/$id', entry.toFields()),
    ]);
    return id;
  }

  // ───────────────────────────── reading ─────────────────────────────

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
    if (n.isFromCalendar) 'fromCalendar': n.calendarId,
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
    'on': [
      for (final c in data.orderedCanvases)
        if (data.placements.containsKey(placementId(c.id, n.id))) c.name,
    ],
  };

  /// The plan, interpreted. Calendar events show only within [eventDays] of
  /// now, or when linked (the mirror holds weeks of them).
  Future<Map<String, Object?>> overview({String? canvas, bool includeClosed = false, int eventDays = 7}) async {
    final data = await load();
    final now = _clock();
    final a = PlanAnalysis.of(data, now: now);
    Set<String>? only;
    if (canvas != null && canvas.isNotEmpty) {
      final c = _canvas(data, canvas);
      only = {
        for (final p in data.placementsOn(c.id)) p.nodeId,
        if (c.kind == CanvasKind.timescale && c.showAllTimed) ...data.nodes.values.where((n) => n.isTimed).map((n) => n.id),
      };
    }
    final linked = {for (final l in data.liveLinks) ...[l.from, l.to]};
    bool relevant(PlanNode n) =>
        !n.isFromCalendar ||
        linked.contains(n.id) ||
        (n.startAt != null && n.startAt!.difference(now).inDays.abs() <= eventDays);
    final nodes = data.nodes.values
        .where((n) => (only == null || only.contains(n.id)) && (includeClosed || !n.status.isClosed) && relevant(n))
        .toList()
      ..sort((x, y) {
        final r = (x.kind.rank ?? 9).compareTo(y.kind.rank ?? 9);
        return r != 0 ? r : (x.startAt ?? DateTime(9999)).compareTo(y.startAt ?? DateTime(9999));
      });
    final ids = nodes.map((n) => n.id).toSet();
    return {
      'now': _iso(now),
      'canvases': [for (final c in data.orderedCanvases) {'id': c.id, 'name': c.name, 'kind': c.kind.name}],
      'counts': {
        'nodes': data.nodes.length,
        'open': data.nodes.values.where((n) => !n.status.isClosed).length,
        'calendarEvents': data.nodes.values.where((n) => n.isFromCalendar).length,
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

  // ───────────────────────────── helpers ─────────────────────────────

  static PlanCanvas _canvas(PlanData data, String ref) =>
      data.canvases.values.where((c) => c.id == ref || c.name.toLowerCase() == ref.toLowerCase()).firstOrNull ??
      (throw FormatException('No canvas "$ref"'));

  /// The canvas new nodes go on when none is named: the first Flow canvas.
  static PlanCanvas? _defaultCanvas(PlanData data) =>
      data.orderedCanvases.where((c) => c.kind == CanvasKind.flow).firstOrNull;

  static PlanNode _nodeOf(PlanData data, String id) => data.nodes[id] ?? (throw FormatException('No node $id'));

  static PlanLink _linkOf(PlanData data, String id) => data.links[id] ?? (throw FormatException('No link $id'));

  static T _enum<T extends Enum>(List<T> values, Object? v, String what) =>
      values.where((x) => x.name == v).firstOrNull ??
      (throw FormatException('$what must be one of ${values.map((x) => x.name).join(', ')}'));

  static DateTime? _when(Map<String, Object?> a, String key) {
    final v = a[key];
    if (v == null) return null;
    final t = DateTime.tryParse('$v');
    if (t == null) throw FormatException('$key is not an ISO 8601 time');
    return t.toUtc();
  }

  static void _checkTimes(PlanNode n) {
    if (n.startAt == null && n.endAt != null) throw const FormatException('an end needs a start');
    if (n.startAt != null && n.endAt != null && !n.endAt!.isAfter(n.startAt!)) {
      throw const FormatException('endAt must be after startAt');
    }
  }

  /// A placement on a Flow canvas, or on a Timescale (x = its time).
  Placement _place(PlanData data, PlanCanvas canvas, PlanNode node, {double? x, double? y, String? parentId}) {
    if (canvas.kind == CanvasKind.timescale) {
      final t = node.startAt ?? _clock();
      final taken = data.placementsOn(canvas.id).map((p) => p.y);
      return Placement(
        canvasId: canvas.id,
        nodeId: node.id,
        x: x ?? t.millisecondsSinceEpoch.toDouble(),
        y: y ?? (taken.isEmpty ? 0 : taken.reduce(max) + 48),
      );
    }
    final at = autoPosition(data, canvas.id, parentId: parentId);
    return Placement(canvasId: canvas.id, nodeId: node.id, x: x ?? at.x, y: y ?? at.y);
  }

  // ───────────────────────────── nodes ─────────────────────────────

  Future<Map<String, Object?>> createNode(Map<String, Object?> a) async {
    final data = await load();
    final kind = _enum(NodeKind.values, a['kind'] ?? 'task', 'kind');
    final title = '${a['title'] ?? ''}'.trim();
    if (title.isEmpty) throw const FormatException('title is required');
    final parentId = a['parentId'] as String?;
    if (parentId != null) _nodeOf(data, parentId);
    final canvasRef = a['canvas'] as String?;
    final canvas = canvasRef != null ? _canvas(data, canvasRef) : _defaultCanvas(data);
    final now = _clock().toUtc();
    final node = PlanNode(
      id: newId(),
      kind: kind,
      title: title,
      notes: '${a['notes'] ?? ''}',
      status: a['status'] == null ? NodeStatus.planned : _enum(NodeStatus.values, a['status'], 'status'),
      priority: ((a['priority'] as num?)?.toInt() ?? 0).clamp(0, 3),
      startAt: _when(a, 'startAt'),
      endAt: kind.isPoint ? null : _when(a, 'endAt'),
      dueAt: _when(a, 'dueAt'),
      createdAt: now,
      updatedAt: now,
    );
    _checkTimes(node);
    final writes = <DocWrite>[DocWrite(PlanCollections.nodes, node.id, after: node.toFields())];
    if (canvas != null) {
      final p = _place(data, canvas, node,
          x: (a['x'] as num?)?.toDouble(), y: (a['y'] as num?)?.toDouble(), parentId: parentId);
      writes.add(DocWrite(PlanCollections.placements, p.id, after: p.toFields()));
    }
    String? linkId;
    if (parentId != null) {
      final parent = data.nodes[parentId]!;
      final lk = a['linkKind'] == null ? inferLinkKind(parent.kind, kind) : _enum(LinkKind.values, a['linkKind'], 'linkKind');
      final link = PlanLink(
        id: linkId = newId(),
        from: parentId,
        to: node.id,
        kind: lk,
        condition: '${a['condition'] ?? ''}',
        createdAt: now,
        updatedAt: now,
      );
      writes.add(DocWrite(PlanCollections.links, link.id, after: link.toFields()));
    }
    final change = Change('Add ${kind.label.toLowerCase()}', writes);
    final id = await apply(change, summary: 'Added ${kind.name} "$title"', reason: '${a['reason'] ?? ''}');
    return {'changeId': id, 'nodeId': node.id, 'linkId': ?linkId, 'canvas': canvas?.name};
  }

  /// Changes any field of a node. Calendar events keep the calendar's title,
  /// kind and times (those change through calendar_propose).
  Future<Map<String, Object?>> updateNode(String id, Map<String, Object?> a) async {
    final data = await load();
    final node = _nodeOf(data, id);
    var n = node;
    if (a['kind'] != null) n = n.copyWith(kind: _enum(NodeKind.values, a['kind'], 'kind'));
    if (a['status'] != null) n = n.copyWith(status: _enum(NodeStatus.values, a['status'], 'status'));
    if (a['title'] case final String t when t.trim().isNotEmpty) n = n.copyWith(title: t.trim());
    if (a['priority'] case final num p) n = n.copyWith(priority: p.toInt().clamp(0, 3));
    if (a['notes'] case final String s) n = n.copyWith(notes: s);
    if (a['startAt'] != null) n = n.copyWith(startAt: _when(a, 'startAt'));
    if (a['endAt'] != null) n = n.copyWith(endAt: _when(a, 'endAt'));
    if (a['dueAt'] != null) n = n.copyWith(dueAt: _when(a, 'dueAt'));
    for (final key in [for (final c in (a['clear'] as List? ?? const [])) '$c']) {
      n = switch (key) {
        'startAt' => n.copyWith(startAt: null, endAt: null),
        'endAt' => n.copyWith(endAt: null),
        'dueAt' => n.copyWith(dueAt: null),
        _ => throw const FormatException('clear takes startAt, endAt, dueAt'),
      };
    }
    if (n.kind.isPoint) n = n.copyWith(endAt: null);
    if (node.isFromCalendar &&
        (n.title != node.title || n.startAt != node.startAt || n.endAt != node.endAt || n.kind != node.kind)) {
      throw const FormatException('a calendar event keeps its title, kind and times; change it with calendar_propose');
    }
    _checkTimes(n);
    final change = _edits(data).updateNodes([n]);
    if (change.isEmpty) throw const FormatException('nothing to change');
    final changeId = await apply(change, summary: 'Edited "${n.title}"', reason: '${a['reason'] ?? ''}');
    final next = PlanData(nodes: {...data.nodes, id: n}, links: data.links, canvases: data.canvases, placements: data.placements);
    return {'changeId': changeId, ..._node(n, next, PlanAnalysis.of(next, now: _clock()))};
  }

  Future<Map<String, Object?>> deleteNodes(List<String> ids, {String reason = ''}) async {
    final data = await load();
    for (final id in ids) {
      if (_nodeOf(data, id).isFromCalendar) {
        throw FormatException('$id is a calendar event: it goes when the calendar event does');
      }
    }
    final change = _edits(data).deleteNodes(ids.toSet());
    final titles = [for (final id in ids) data.nodes[id]!.title];
    final changeId = await apply(change, summary: 'Deleted ${titles.map((t) => '"$t"').join(', ')}', reason: reason);
    return {'changeId': changeId, 'deleted': titles, 'writes': change.writes.length};
  }

  // ───────────────────────────── links ─────────────────────────────

  Future<Map<String, Object?>> createLink(Map<String, Object?> a) async {
    final data = await load();
    final from = _nodeOf(data, '${a['from']}'), to = _nodeOf(data, '${a['to']}');
    final kind = a['kind'] == null ? null : _enum(LinkKind.values, a['kind'], 'kind');
    var (change, linkId) = _edits(data).createLink(from.id, to.id, kind: kind);
    if (linkId == null) throw const FormatException('those nodes are already linked that way (or are the same node)');
    if (a['condition'] case final String c when c.isNotEmpty) {
      final w = change.writes.single;
      change = Change(change.label, [DocWrite(w.collection, w.id, after: {...w.after!, 'condition': c})]);
    }
    final changeId = await apply(change, summary: 'Linked "${from.title}" → "${to.title}"', reason: '${a['reason'] ?? ''}');
    return {'changeId': changeId, 'linkId': linkId, 'kind': change.writes.single.after!['kind']};
  }

  Future<Map<String, Object?>> updateLink(String id, Map<String, Object?> a) async {
    var data = await load();
    final original = _linkOf(data, id);
    var l = original;
    if (a['kind'] != null) l = l.copyWith(kind: _enum(LinkKind.values, a['kind'], 'kind'));
    if (a['condition'] case final String c) l = l.copyWith(condition: c);
    final writes = <String, DocWrite>{};
    if (l != original) {
      writes[id] = DocWrite(PlanCollections.links, id, before: original.toFields(), after: l.copyWith(updatedAt: _clock().toUtc()).toFields());
    }
    if (a['outcome'] != null) {
      final outcome = _enum(BranchOutcome.values, a['outcome'], 'outcome');
      if (l.kind != LinkKind.branch) throw const FormatException('only a branch has an outcome');
      data = PlanData(nodes: data.nodes, links: {...data.links, id: l}, canvases: data.canvases);
      for (final r in resolveBranch(data.links, id, outcome)) {
        final before = (r.id == id ? original : data.links[r.id]!).toFields();
        writes[r.id] = DocWrite(PlanCollections.links, r.id, before: before, after: r.copyWith(updatedAt: _clock().toUtc()).toFields());
      }
    }
    final change = Change('Edit link', writes.values.toList());
    if (change.isEmpty) throw const FormatException('nothing to change');
    final changeId = await apply(change, summary: 'Edited a link', reason: '${a['reason'] ?? ''}');
    return {'changeId': changeId, 'writes': change.writes.length};
  }

  Future<Map<String, Object?>> deleteLinks(List<String> ids, {String reason = ''}) async {
    final data = await load();
    for (final id in ids) {
      _linkOf(data, id);
    }
    final change = _edits(data).deleteLinks(ids.toSet());
    return {'changeId': await apply(change, summary: 'Deleted ${ids.length} link(s)', reason: reason)};
  }

  /// Records which scenario happened. Taking a branch rejects its pending
  /// siblings. Returns what fell off (or came back onto) the plan.
  Future<Map<String, Object?>> resolve(String linkId, BranchOutcome outcome, {String reason = ''}) async {
    final data = await load();
    final link = _linkOf(data, linkId);
    if (link.kind != LinkKind.branch) throw FormatException('$linkId is a ${link.kind.name} link, not a branch');
    final now = _clock();
    final before = PlanAnalysis.of(data, now: now);
    final change = _edits(data).resolve(linkId, outcome);
    final changed = [for (final w in change.writes) PlanLink.fromFields(w.id, w.after!)];
    final changeId = await apply(change, summary: 'Branch "${link.condition}": ${outcome.name}', reason: reason);
    final after = PlanAnalysis.of(
      PlanData(nodes: data.nodes, links: {...data.links, for (final l in changed) l.id: l}, canvases: data.canvases),
      now: now,
    );
    String title(String id) => data.nodes[id]?.title ?? id;
    return {
      'changeId': changeId,
      'changed': [
        for (final l in changed) {'linkId': l.id, 'condition': l.condition, 'outcome': l.outcome.name, 'leadsTo': title(l.to)},
      ],
      'nowOffPlan': [for (final id in after.offPath.difference(before.offPath)) title(id)],
      'backOnPlan': [for (final id in before.offPath.difference(after.offPath)) title(id)],
    };
  }

  // ───────────────────────────── canvases and placements ─────────────────────────────

  Future<Map<String, Object?>> createCanvas(String name, CanvasKind kind, {String reason = ''}) async {
    final data = await load();
    final (change, id) = _edits(data).createCanvas(name, kind);
    return {'changeId': await apply(change, summary: 'New ${kind.name} canvas "$name"', reason: reason), 'canvasId': id};
  }

  Future<Map<String, Object?>> updateCanvas(String ref, Map<String, Object?> a) async {
    final data = await load();
    var c = _canvas(data, ref);
    if (a['name'] case final String n when n.trim().isNotEmpty) c = c.copyWith(name: n.trim());
    if (a['showAllTimed'] case final bool b) c = c.copyWith(showAllTimed: b);
    final change = _edits(data).updateCanvas(c);
    if (change.isEmpty) throw const FormatException('nothing to change');
    return {'changeId': await apply(change, summary: 'Edited canvas "${c.name}"', reason: '${a['reason'] ?? ''}')};
  }

  Future<Map<String, Object?>> deleteCanvas(String ref, {String reason = ''}) async {
    final data = await load();
    final c = _canvas(data, ref);
    if (data.canvases.length == 1) throw const FormatException('the last canvas stays');
    final change = _edits(data).deleteCanvas(c.id);
    return {'changeId': await apply(change, summary: 'Deleted canvas "${c.name}"', reason: reason)};
  }

  /// Puts nodes on a canvas (or moves them there). Without x/y each goes next
  /// to its parent there, or below the rest.
  Future<Map<String, Object?>> place(String canvasRef, List<String> nodeIds,
      {double? x, double? y, double? w, double? h, String reason = ''}) async {
    var data = await load();
    final canvas = _canvas(data, canvasRef);
    final writes = <DocWrite>[];
    for (final (i, id) in nodeIds.indexed) {
      final node = _nodeOf(data, id);
      final parent = data.liveLinks
          .where((l) => l.to == id && data.placements.containsKey(placementId(canvas.id, l.from)))
          .map((l) => l.from)
          .firstOrNull;
      final before = data.placements[placementId(canvas.id, id)];
      // Already there and no position given: stays put (only resized).
      final at = before != null && x == null && y == null
          ? before
          : _place(data, canvas, node, x: x, y: y == null ? null : y + i * 70, parentId: parent);
      final p = at.copyWith(
        w: w?.clamp(minCardWidth, maxCardWidth).toDouble() ?? before?.w,
        h: h?.clamp(minCardHeight, maxCardHeight).toDouble() ?? before?.h,
      );
      if (before == p) continue;
      writes.add(DocWrite(PlanCollections.placements, p.id, before: before?.toFields(), after: p.toFields()));
      data = PlanData(nodes: data.nodes, links: data.links, canvases: data.canvases, placements: {...data.placements, p.id: p});
    }
    final change = Change('Place', writes);
    if (change.isEmpty) return {'changeId': null, 'placed': 0};
    final changeId = await apply(change, summary: 'Placed ${writes.length} node(s) on "${canvas.name}"', reason: reason);
    return {'changeId': changeId, 'placed': writes.length};
  }

  Future<Map<String, Object?>> unplace(String canvasRef, List<String> nodeIds, {String reason = ''}) async {
    final data = await load();
    final canvas = _canvas(data, canvasRef);
    final change = _edits(data).unplace(canvas.id, nodeIds.toSet());
    final changeId = await apply(change, summary: 'Removed ${change.writes.length} node(s) from "${canvas.name}"', reason: reason);
    return {'changeId': changeId};
  }

  // ───────────────────────────── history ─────────────────────────────

  Future<List<Map<String, Object?>>> changes({int limit = 20, bool includeReverted = false}) async {
    final docs = await db.list(PlanCollections.changes, max: 2000);
    final all = [for (final d in docs) AgentChange.fromFields(d.id, d.data)]..sort((a, b) => b.at.compareTo(a.at));
    return [
      for (final c in all.where((c) => includeReverted || c.revertedAt == null).take(limit))
        {
          'changeId': c.id,
          'at': _iso(c.at),
          'summary': c.summary,
          'reason': ?(c.reason.isEmpty ? null : c.reason),
          'writes': c.change.writes.length,
          'revertedAt': ?_iso(c.revertedAt),
        },
    ];
  }

  /// Undoes one of TUCSON's changes exactly. Refuses when the documents were
  /// edited since, unless [force].
  Future<Map<String, Object?>> revert(String changeId, {bool force = false, String reason = ''}) async {
    final doc = await db.get('${PlanCollections.changes}/$changeId');
    if (doc == null) throw FormatException('No change $changeId');
    final c = AgentChange.fromFields(changeId, doc.data);
    if (c.revertedAt != null) throw FormatException('$changeId was already reverted');
    final current = <String, Map<String, Object?>?>{
      for (final w in c.change.writes) w.path: (await db.get(w.path))?.data,
    };
    final drifted = c.driftedPaths(current);
    if (drifted.isNotEmpty && !force) {
      throw FormatException('changed since (${drifted.join(', ')}); revert with force to overwrite those edits');
    }
    // From what is there now, so the revert is itself revertible.
    final inverse = Change('Revert', [
      for (final w in c.change.writes.reversed) DocWrite(w.collection, w.id, before: current[w.path], after: w.before),
    ]);
    final id = await apply(inverse, summary: 'Reverted: ${c.summary}', reason: reason);
    await db.set('${PlanCollections.changes}/$changeId', {'revertedAt': _clock().toUtc()}, mask: ['revertedAt']);
    return {'changeId': id, 'reverted': c.summary, 'overwrote': drifted};
  }
}
