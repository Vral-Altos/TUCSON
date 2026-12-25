import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:plan_core/plan_core.dart';

/// Load status of the plan: whether local edits are still being written, and
/// whether what shows is only the local copy so far.
class SyncState {
  const SyncState({this.pendingWrites = false, this.fromCache = false, this.error});
  final bool pendingWrites;

  /// The server has not confirmed the plan yet (offline, or just opened).
  final bool fromCache;
  final Object? error;
}

/// The plan in the platform Firestore: live, and atomic [Change]s. Firestore
/// applies writes locally first, so the UI sees them at once, and keeps a
/// local copy, so a revisit draws before the network answers.
///
/// Everything but Events is always loaded; Events (years of calendar) load by
/// date ([ensureRange]), plus those a link or a placement refers to.
class PlanRepository {
  PlanRepository(this.db, {DateTime Function()? now}) : _now = now ?? DateTime.now;

  final FirebaseFirestore db;
  final DateTime Function() _now;
  _PlanFeed? _feed;

  /// Batches sent and not yet acknowledged.
  int _writing = 0;

  /// What loads at once, and what follows quietly once the plan shows
  /// (search, conflicts and the USO look that far).
  static const _firstDays = (before: 14, after: 21);
  static const _settledDays = (before: 30, after: 120);
  static const _settleAfter = Duration(seconds: 3);

  CollectionReference<Map<String, Object?>> _col(String name) => db.collection(name);

  /// Every new document id comes from Firestore.
  String newId(String collection) => _col(collection).doc().id;

  /// The plan, re-emitted on any change once its parts loaded.
  Stream<(PlanData, SyncState)> watch() {
    late _PlanFeed feed;
    late StreamController<(PlanData, SyncState)> controller;
    controller = StreamController(
      onListen: () {
        final now = _now();
        feed = _feed = _PlanFeed(this, controller)
          ..start(now.subtract(Duration(days: _firstDays.before)), now.add(Duration(days: _firstDays.after)));
      },
      onCancel: () async {
        if (_feed == feed) _feed = null;
        await feed.stop();
      },
    );
    return controller.stream;
  }

  /// Loads the Events between [from] and [to] too, and keeps them live.
  void ensureRange(DateTime from, DateTime to) => _feed?.ensureRange(from, to);

  /// Applies [change] in one batch.
  Future<void> apply(Change change) async {
    if (change.isEmpty) return;
    final batch = db.batch();
    for (final w in change.writes) {
      final ref = _col(w.collection).doc(w.id);
      final fields = w.after == null ? null : changedFields(w);
      if (w.after == null) {
        batch.delete(ref);
      } else if (fields != null) {
        batch.update(ref, fields);
      } else {
        // An undo writes a state from before: of this model all the same.
        batch.set(ref, w.collection == PlanCollections.nodes ? {...w.after!, 'model': PlanNode.model} : w.after!);
      }
      // An Event put at a date not loaded yet must not vanish.
      if (w.collection == PlanCollections.nodes && w.after?['startAt'] is DateTime) {
        final at = w.after!['startAt'] as DateTime;
        ensureRange(at, at.add(const Duration(minutes: 1)));
      }
    }
    _writing++;
    _feed?.emitSoon();
    try {
      await batch.commit();
    } finally {
      _writing--;
      _feed?.emitSoon();
    }
  }

  /// What [w] changes in a node or link that is there already: only that is
  /// written, so an edit made on another device meanwhile (its name, while
  /// it is put in order here) stays. Null: the whole document is written.
  static Map<String, Object?>? changedFields(DocWrite w) {
    final a = w.before, b = w.after;
    if (a == null || b == null || !const {PlanCollections.nodes, PlanCollections.links}.contains(w.collection)) return null;
    return {
      for (final k in {...a.keys, ...b.keys})
        if (!sameFields({'v': a[k]}, {'v': b[k]}) || a.containsKey(k) != b.containsKey(k) || k == ReminderSettings.remindAtField)
          k: b.containsKey(k) ? b[k] : FieldValue.delete(),
      if (w.collection == PlanCollections.nodes) 'model': PlanNode.model,
      // Undoing puts back a state without its next reminder: work it out anew.
      if (w.collection == PlanCollections.nodes && !b.containsKey(ReminderSettings.remindAtField)) ReminderSettings.remindAtField: FieldValue.delete(),
    };
  }

  /// The calendar mirror's last run (`tucson_plan_sync/calendar`), or null.
  Stream<Map<String, Object?>?> watchCalendarSync() =>
      db.doc('tucson_plan_sync/calendar').snapshots().map((d) => d.data() == null ? null : plain(d.data()!));

  /// How Ironforge's Sessions were last planned, or null.
  Stream<Map<String, Object?>?> watchIfsPlan() =>
      db.doc('tucson_plan_sync/ifs').snapshots().map((d) => d.data() == null ? null : plain(d.data()!));

  /// TUCSON's recent edits to the plan, newest first.
  Stream<List<AgentChange>> watchAgentChanges({int limit = 40}) => _col(PlanCollections.changes)
      .orderBy('at', descending: true)
      .limit(limit)
      .snapshots()
      .map((q) => [for (final d in q.docs) AgentChange.fromFields(d.id, plain(d.data()))]);

  Future<void> markReverted(String changeId) =>
      _col(PlanCollections.changes).doc(changeId).update({'revertedAt': Timestamp.now()});

  /// Saves a canvas's view (not part of undo history).
  Future<void> saveView(String canvasId, {required double x, required double y, required double scale, double? pxPerHour}) =>
      _col(PlanCollections.canvases).doc(canvasId).update({
        'viewX': x,
        'viewY': y,
        'viewScale': scale,
        'pxPerHour': ?pxPerHour,
      });

  /// Firestore values as plain Dart: [Timestamp] → [DateTime].
  static Map<String, Object?> plain(Map<String, Object?> data) => data.map((k, v) => MapEntry(k, _plain(v)));

  static Object? _plain(Object? v) => switch (v) {
    Timestamp t => t.toDate(),
    Map m => {for (final e in m.entries) '${e.key}': _plain(e.value)},
    List l => [for (final x in l) _plain(x)],
    _ => v,
  };
}

/// One listener's documents: a node can be held by more than one query (a
/// Session is work and has a time).
class _Held {
  final ids = <String>{};
  bool loaded = false;
}

/// The live queries behind [PlanRepository.watch], merged into one [PlanData].
class _PlanFeed {
  _PlanFeed(this.repo, this.out);

  final PlanRepository repo;
  final StreamController<(PlanData, SyncState)> out;
  final _subs = <StreamSubscription<QuerySnapshot<Map<String, Object?>>>>[];
  final _nodeQueries = <_Held>[];
  final _asked = <String>{};
  Map<String, PlanNode> _nodes = {};
  Map<String, PlanLink>? _links;
  Map<String, PlanCanvas>? _canvases;
  Map<String, Placement>? _placements;
  Map<String, ProcessingItem>? _processing;
  Map<String, PlanAnswer>? _answers;
  Map<String, Rollout>? _rollouts;

  ThreadSettings _threads = const ThreadSettings();
  Map<String, Map<String, Object?>>? _settings;

  /// Contexts, and the document `settings` among them.
  Map<String, Map<String, Object?>>? _contextDocs;
  Map<String, LetrContext> _contexts = const {};
  ContextSettings _contextSettings = const ContextSettings();
  late DateTime _from, _to;
  Timer? _settle;
  bool _ready = false, _queued = false, _stopped = false, _fromCache = true, _oldWrites = false;

  void start(DateTime from, DateTime to) {
    _from = from;
    _to = to;
    final nodes = repo._col(PlanCollections.nodes);
    _watchNodes(nodes.where('kind', isNotEqualTo: NodeKind.event.name));
    _watchNodes(nodes.where('kind', isEqualTo: NodeKind.event.name).where('startAt', isNull: true));
    _watchRange(from, to);
    _watch(PlanCollections.links, PlanLink.fromFields, () => _links, (m) => _links = m);
    _watch(PlanCollections.placements, (_, f) => Placement.fromFields(f), () => _placements, (m) => _placements = m);
    _watch(PlanCollections.canvases, PlanCanvas.fromFields, () => _canvases, (m) => _canvases = m, metadata: true);
    // Not waited for: the plan opens without it.
    _watch(PlanCollections.processing, ProcessingItem.fromFields, () => _processing, (m) => _processing = m, optional: true);
    _watch(PlanCollections.answers, (_, f) => PlanAnswer.fromFields(f), () => _answers, (m) => _answers = m, optional: true);
    _watch(PlanCollections.rollouts, Rollout.fromFields, () => _rollouts, (m) => _rollouts = m, optional: true);
    _watch(PlanCollections.settings, (_, f) => f, () => _settings, (m) {
      _settings = m;
      _threads = ThreadSettings.fromFields(m[ThreadSettings.docId] ?? const {});
    }, optional: true);
    _watch(PlanCollections.contexts, (_, f) => f, () => _contextDocs, (m) {
      _contextDocs = m;
      _contexts = {for (final e in m.entries) if (e.key != ContextSettings.docId) e.key: LetrContext.fromFields(e.key, e.value)};
      _contextSettings = ContextSettings.fromFields(m[ContextSettings.docId] ?? const {});
    }, optional: true);
  }

  Future<void> stop() async {
    _stopped = true;
    _settle?.cancel();
    for (final s in _subs) {
      await s.cancel();
    }
  }

  void ensureRange(DateTime from, DateTime to) {
    if (_stopped) return;
    // Long Events that began before the range still cross it.
    if (from.isBefore(_from)) {
      final start = from.subtract(const Duration(days: 14));
      _watchRange(start, _from);
      _from = start;
    }
    if (to.isAfter(_to)) {
      final end = to.add(const Duration(days: 14));
      _watchRange(_to, end);
      _to = end;
    }
  }

  void _watchRange(DateTime from, DateTime to) => _watchNodes(
    repo._col(PlanCollections.nodes)
        .where('startAt', isGreaterThanOrEqualTo: Timestamp.fromDate(from))
        .where('startAt', isLessThan: Timestamp.fromDate(to)),
  );

  void _watch<T>(
    String name,
    T Function(String id, Map<String, Object?> fields) parse,
    Map<String, T>? Function() get,
    void Function(Map<String, T>) set, {
    bool metadata = false,
    bool optional = false,
  }) {
    _subs.add(repo._col(name).snapshots(includeMetadataChanges: metadata).listen((snap) {
      if (metadata) _fromCache = snap.metadata.isFromCache;
      _noteWrites(snap);
      final next = {...?get()};
      for (final c in snap.docChanges) {
        if (c.type == DocumentChangeType.removed) {
          next.remove(c.doc.id);
        } else {
          next[c.doc.id] = parse(c.doc.id, PlanRepository.plain(c.doc.data()!));
        }
      }
      set(next);
      emitSoon();
    }, onError: optional ? (Object _) {} : out.addError));
  }

  void _watchNodes(Query<Map<String, Object?>> query) {
    final held = _Held();
    _nodeQueries.add(held);
    _subs.add(query.snapshots().listen((snap) {
      held.loaded = true;
      _noteWrites(snap);
      final next = {..._nodes};
      for (final c in snap.docChanges) {
        final id = c.doc.id;
        if (c.type == DocumentChangeType.removed) {
          held.ids.remove(id);
          if (!_nodeQueries.any((q) => q.ids.contains(id))) next.remove(id);
        } else {
          held.ids.add(id);
          next[id] = PlanNode.fromFields(id, PlanRepository.plain(c.doc.data()!));
        }
      }
      _nodes = next;
      emitSoon();
    }, onError: out.addError));
  }

  /// Edits a closed tab left behind are still on their way.
  void _noteWrites(QuerySnapshot<Map<String, Object?>> snap) {
    if (_oldWrites || _ready || !snap.metadata.hasPendingWrites) return;
    _oldWrites = true;
    unawaited(repo.db.waitForPendingWrites().catchError((Object _) {}).whenComplete(() {
      _oldWrites = false;
      emitSoon();
    }));
  }

  /// Events outside the loaded dates that a link or a card refers to.
  void _fetchReferenced() {
    final missing = <String>{
      for (final l in _links!.values) ...[l.from, l.to],
      for (final p in _placements!.values) p.nodeId,
    }..removeWhere((id) => id.isEmpty || _nodes.containsKey(id) || !_asked.add(id));
    final ids = missing.toList();
    for (var i = 0; i < ids.length; i += 30) {
      final chunk = ids.sublist(i, i + 30 > ids.length ? ids.length : i + 30);
      _watchNodes(repo._col(PlanCollections.nodes).where(FieldPath.documentId, whereIn: chunk));
    }
  }

  /// One emission for everything that changed in this turn of the event loop.
  void emitSoon() {
    if (_queued || _stopped) return;
    _queued = true;
    scheduleMicrotask(() {
      _queued = false;
      if (_stopped) return;
      if (!_ready) {
        if (_links == null || _placements == null || _canvases == null || !_nodeQueries.every((q) => q.loaded)) return;
        _ready = true;
        _settle = Timer(PlanRepository._settleAfter, () {
          final now = repo._now();
          ensureRange(
            now.subtract(Duration(days: PlanRepository._settledDays.before)),
            now.add(Duration(days: PlanRepository._settledDays.after)),
          );
        });
      }
      _fetchReferenced();
      out.add((
        PlanData(nodes: _nodes, links: _links, canvases: _canvases, placements: _placements, processing: _processing ?? const {},
            answers: _answers ?? const {}, rollouts: _rollouts ?? const {}, contexts: _contexts, contextSettings: _contextSettings, threads: _threads),
        SyncState(pendingWrites: repo._writing > 0 || _oldWrites, fromCache: _fromCache),
      ));
    });
  }
}
