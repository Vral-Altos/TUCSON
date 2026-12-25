import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart';

/// Which model the stored plan is of ([PlanNode.model]). The database's rules
/// keep older apps from writing; this keeps older and newer servers from it:
/// a build works only on a plan of its own model.
abstract final class PlanModel {
  static const path = 'tucson_plan_sync/model';

  /// Why this build may not touch the plan now, or null.
  static Future<String?> refusal(Firestore db) async {
    final stored = (await db.get(path))?.data['model'];
    if (stored == PlanNode.model) return null;
    // A new, empty plan is of the newest model from now on.
    if (stored == null && (await db.query(PlanCollections.nodes, limit: 1)).isEmpty) {
      await db.set(path, mark(PlanNode.model, DateTime.now().toUtc()));
      return null;
    }
    return 'TUCSON\'s plan is of model ${stored ?? 'before ${PlanNode.model}'} and this program is for model ${PlanNode.model}: nothing was read or changed. '
        '${stored is num && stored > PlanNode.model ? 'Use the newest build.' : 'The plan is about to be moved.'}';
  }

  static Map<String, Object?> mark(int model, DateTime at) => {'model': model, 'at': at};
}
