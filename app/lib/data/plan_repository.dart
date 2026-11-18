import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:plan_core/plan_core.dart';

/// Load status of the plan: whether local edits are still being written.
class SyncState {
  const SyncState({this.pendingWrites = false, this.error});
  final bool pendingWrites;
  final Object? error;
}

/// The plan in the platform Firestore: live snapshots of the four
/// collections, and atomic [Change]s. Firestore applies writes locally first,
/// so the UI sees them at once.
class PlanRepository {
  PlanRepository(this.db);

  final FirebaseFirestore db;

  CollectionReference<Map<String, Object?>> _col(String name) => db.collection(name);

  /// Every new document id comes from Firestore.
  String newId(String collection) => _col(collection).doc().id;

  /// The whole plan, re-emitted on any change once all four collections loaded.
  Stream<(PlanData, SyncState)> watch() {
    late StreamController<(PlanData, SyncState)> controller;
    final subs = <StreamSubscription<QuerySnapshot<Map<String, Object?>>>>[];
    final docs = <String, Map<String, Map<String, Object?>>>{};
    final pending = <String, bool>{};
    const names = [PlanCollections.nodes, PlanCollections.links, PlanCollections.canvases, PlanCollections.placements];

    void emit() {
      if (docs.length < names.length) return;
      controller.add((
        PlanData(
          nodes: {for (final e in docs[PlanCollections.nodes]!.entries) e.key: PlanNode.fromFields(e.key, e.value)},
          links: {for (final e in docs[PlanCollections.links]!.entries) e.key: PlanLink.fromFields(e.key, e.value)},
          canvases: {
            for (final e in docs[PlanCollections.canvases]!.entries) e.key: PlanCanvas.fromFields(e.key, e.value),
          },
          placements: {
            for (final e in docs[PlanCollections.placements]!.entries) e.key: Placement.fromFields(e.value),
          },
        ),
        SyncState(pendingWrites: pending.values.any((p) => p)),
      ));
    }

    controller = StreamController(
      onListen: () {
        for (final name in names) {
          subs.add(_col(name).snapshots(includeMetadataChanges: true).listen((snap) {
            docs[name] = {for (final d in snap.docs) d.id: plain(d.data())};
            pending[name] = snap.metadata.hasPendingWrites;
            emit();
          }, onError: controller.addError));
        }
      },
      onCancel: () async {
        for (final s in subs) {
          await s.cancel();
        }
      },
    );
    return controller.stream;
  }

  /// Applies [change] in one batch.
  Future<void> apply(Change change) async {
    if (change.isEmpty) return;
    final batch = db.batch();
    for (final w in change.writes) {
      final ref = _col(w.collection).doc(w.id);
      if (w.after == null) {
        batch.delete(ref);
      } else {
        batch.set(ref, w.after!);
      }
    }
    await batch.commit();
  }

  /// The calendar mirror's last run (`tucson_plan_sync/calendar`), or null.
  Stream<Map<String, Object?>?> watchCalendarSync() =>
      db.doc('tucson_plan_sync/calendar').snapshots().map((d) => d.data() == null ? null : plain(d.data()!));

  /// TUCSON's recent edits to the plan, newest first.
  Stream<List<AgentChange>> watchAgentChanges({int limit = 40}) => _col(PlanCollections.changes)
      .orderBy('at', descending: true)
      .limit(limit)
      .snapshots()
      .map((q) => [for (final d in q.docs) AgentChange.fromFields(d.id, plain(d.data()))]);

  Future<void> markReverted(String changeId) =>
      _col(PlanCollections.changes).doc(changeId).update({'revertedAt': Timestamp.now()});

  /// Asks TUCSON something in a new Console conversation (the mailbox: the
  /// Mac worker or the cloud runner answers; the operator follows it in the
  /// Console). Returns the thread id.
  Future<String> askTucson({required String title, required String text}) async {
    final thread = db.collection('threads').doc();
    await thread.set({
      'agent': 'tucson',
      'title': title.length > 200 ? '${title.substring(0, 199)}…' : title,
      'createdAt': FieldValue.serverTimestamp(),
      'updatedAt': FieldValue.serverTimestamp(),
      'closed': false,
      'project': 'TUCSON',
      'projectSet': true,
    });
    await db.collection('messages').add({
      'threadId': thread.id,
      'role': 'operator',
      'kind': 'turn',
      'text': text,
      'status': 'queued',
      'createdAt': FieldValue.serverTimestamp(),
    });
    return thread.id;
  }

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
