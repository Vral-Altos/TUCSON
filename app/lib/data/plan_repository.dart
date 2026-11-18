import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:plan_core/plan_core.dart';

/// One document's state before and after an edit (null = absent).
class DocWrite {
  const DocWrite(this.collection, this.id, {this.before, this.after});

  final String collection;
  final String id;
  final Map<String, Object?>? before;
  final Map<String, Object?>? after;

  DocWrite get inverse => DocWrite(collection, id, before: after, after: before);
}

/// An edit as a set of document writes, applied atomically. Undo applies
/// [inverse]; redo applies it again. Every edit in the app goes through this.
class Change {
  const Change(this.label, this.writes);

  final String label;
  final List<DocWrite> writes;

  bool get isEmpty => writes.isEmpty;

  Change get inverse => Change(label, [for (final w in writes.reversed) w.inverse]);
}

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

  /// Saves a canvas's view (not part of undo history).
  Future<void> saveView(String canvasId, {required double x, required double y, required double scale, double? pxPerHour}) =>
      _col(PlanCollections.canvases).doc(canvasId).update({
        'viewX': x,
        'viewY': y,
        'viewScale': scale,
        'pxPerHour': ?pxPerHour,
      });

  /// Firestore values as plain Dart: [Timestamp] → [DateTime].
  static Map<String, Object?> plain(Map<String, Object?> data) =>
      data.map((k, v) => MapEntry(k, v is Timestamp ? v.toDate() : v));
}
