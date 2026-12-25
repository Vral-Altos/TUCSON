import 'cascade.dart';
import 'changes.dart';
import 'models.dart';

/// What a plan may never hold, whoever writes it: the app, TUCSON's server
/// and its proposals ask here before every write ([refusal]); the database's
/// rules say the same again (`apps/console/firestore.rules`).
abstract final class PlanRules {
  static const _kinds = 'milestone, deliverable, session or event';

  /// Why [n] cannot be as it is, or null.
  static String? node(PlanNode n) {
    final timed = n.startAt != null || n.endAt != null;
    final held = n.source != null || n.eventId != null;
    if (!n.kind.canHoldEvent && (timed || held)) {
      return n.kind == NodeKind.task
          ? 'A Task takes no time: it has a due date (dueAt), and its Sessions have the time. Give the time to a Session under it.'
          : 'A ${n.kind.label} is not on the calendar: only a $_kinds has a time. Use a due date (dueAt).';
    }
    if (n.executor != null && n.kind != NodeKind.session) return 'Only a Session can be Ironforge\'s, not a ${n.kind.label}.';
    if (n.isAgentWork && held) return 'An Ironforge Session has a planned start and length, but no event in his Google Calendar.';
    if (n.startAt == null && n.endAt != null) return 'An end needs a start.';
    if (timed && n.endAt != null && !n.endAt!.isAfter(n.startAt!)) return 'The end must be after the start.';
    if (n.outcome != null && n.kind != NodeKind.session) return 'Only a Session has an outcome.';
    if (n.soc != null && !Refs.isSoc(n.soc!)) return 'soc: a reference to a SOC block, soc:<block id>.';
    return null;
  }

  /// Why [change] may not be made to [data], or null: what a node it writes
  /// may not be ([node]), or the cascade ([Cascade.refusal]).
  /// An [undo] puts links back as they were, wrong or not: the audit's to ask.
  static String? refusal(PlanData data, Change change, {bool undo = false}) {
    for (final w in change.writes) {
      if (w.collection != PlanCollections.nodes || w.after == null) continue;
      final kind = w.after!['kind'];
      if (!NodeKind.values.any((k) => k.name == kind)) {
        return 'It is from before the levels of Vral Altos 2.0 (25/12/26): "$kind" is gone.';
      }
      if (node(PlanNode.fromFields(w.id, w.after!)) case final why?) return why;
    }
    return undo ? null : Cascade.refusal(data, change);
  }
}
