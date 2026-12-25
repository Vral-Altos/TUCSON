import 'package:freezed_annotation/freezed_annotation.dart';

import 'analysis.dart';
import 'models.dart';

part 'rollouts.freezed.dart';

/// Whether a Rollout may still happen, is what happens, or did not.
enum RolloutStatus {
  possible,
  taken,
  rejected;

  static RolloutStatus parse(Object? v) => RolloutStatus.values.firstWhere((s) => s.name == v, orElse: () => possible);
}

/// One possible sequence of events, told apart from the others by what has to
/// be true for it ([conditions]). What is in no Rollout is the same in all of
/// them: the Default Rollout. A Rollout adds its own nodes
/// ([PlanNode.rollouts]) and may leave out Default ones ([omits]).
@freezed
abstract class Rollout with _$Rollout {
  const Rollout._();

  const factory Rollout({
    required String id,
    required String name,

    /// Its preconditions; all of them hold when it happens.
    @Default(<String>[]) List<String> conditions,
    @Default(RolloutStatus.possible) RolloutStatus status,
    @Default(0) double order,

    /// Rollouts of one set exclude each other: taking one rejects the rest.
    String? set,

    /// The branch link it goes with, if any: then that link's outcome is its
    /// status ([Rollouts.statusOf]).
    String? branchId,

    /// Default nodes that do not happen in it.
    @Default(<String>[]) List<String> omits,
    @Default('') String notes,

    /// The SOC contingency it comes from (`soc:<block id>`).
    String? contingency,

    /// `operator` or `tucson`.
    @Default('operator') String by,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) = _Rollout;

  /// "Leave approved and dry weather", else its name.
  String get precondition => conditions.isEmpty ? name : conditions.join(' and ');

  Map<String, Object?> toFields() => {
    'name': name,
    'conditions': conditions,
    'status': status.name,
    'order': order,
    'set': ?set,
    'branchId': ?branchId,
    if (omits.isNotEmpty) 'omits': omits,
    'notes': notes,
    'contingency': ?contingency,
    'by': by,
    'createdAt': createdAt,
    'updatedAt': updatedAt,
  };

  static Rollout fromFields(String id, Map<String, Object?> f) {
    List<String> strings(Object? v) => [for (final x in v is List ? v : const []) if (x is String) x];
    return Rollout(
      id: id,
      name: f['name'] is String ? f['name'] as String : 'Rollout',
      conditions: strings(f['conditions']),
      status: RolloutStatus.parse(f['status']),
      order: f['order'] is num ? (f['order'] as num).toDouble() : 0,
      set: f['set'] as String?,
      branchId: f['branchId'] as String?,
      omits: strings(f['omits']),
      notes: f['notes'] is String ? f['notes'] as String : '',
      contingency: f['contingency'] as String?,
      by: f['by'] is String ? f['by'] as String : 'operator',
      createdAt: f['createdAt'] is DateTime ? f['createdAt'] as DateTime : null,
      updatedAt: f['updatedAt'] is DateTime ? f['updatedAt'] as DateTime : null,
    );
  }
}

/// How a node stands: on the plan, only in Rollouts that may happen, or only
/// in ones that did not (or left out by the one that did).
enum RolloutState { on, possible, off }

/// The Rollouts of a plan and what they mean for its nodes.
class Rollouts {
  Rollouts(this.data) : _branches = {for (final l in data.links.values) if (l.kind == LinkKind.branch) l.id: l};

  final PlanData data;
  final Map<String, PlanLink> _branches;

  static List<Rollout> ordered(PlanData data) =>
      data.rollouts.values.toList()..sort((a, b) {
        final c = a.order.compareTo(b.order);
        return c != 0 ? c : (a.createdAt ?? DateTime(0)).compareTo(b.createdAt ?? DateTime(0));
      });

  RolloutStatus statusOf(Rollout r) => switch (_branches[r.branchId]?.outcome) {
    BranchOutcome.taken => RolloutStatus.taken,
    BranchOutcome.rejected => RolloutStatus.rejected,
    BranchOutcome.pending => RolloutStatus.possible,
    null => r.status,
  };

  /// [n]'s Rollouts that exist (none: it is Default).
  List<Rollout> of(PlanNode n) => [for (final id in n.rollouts) ?data.rollouts[id]];

  late final Set<String> _omitted = {
    for (final r in data.rollouts.values)
      if (statusOf(r) == RolloutStatus.taken) ...r.omits,
  };

  RolloutState stateOf(PlanNode n) {
    if (_omitted.contains(n.id)) return RolloutState.off;
    final mine = of(n);
    if (mine.isEmpty) return RolloutState.on;
    final statuses = {for (final r in mine) statusOf(r)};
    if (statuses.contains(RolloutStatus.taken)) return RolloutState.on;
    return statuses.contains(RolloutStatus.possible) ? RolloutState.possible : RolloutState.off;
  }

  /// What the card says: the precondition of the Rollouts that may still
  /// bring [n] about.
  String? conditionOf(PlanNode n) {
    final open = [for (final r in of(n)) if (statusOf(r) == RolloutStatus.possible) r];
    return stateOf(n) != RolloutState.possible ? null : open.map((r) => r.precondition).join(' or ');
  }

  /// [n] happens when [rolloutId] does (what is Default, and not left out).
  bool happensIn(PlanNode n, String rolloutId) {
    final r = data.rollouts[rolloutId];
    if (r == null) return stateOf(n) == RolloutState.on;
    if (r.omits.contains(n.id) || stateOf(n) == RolloutState.off) return false;
    return n.rollouts.contains(rolloutId) || stateOf(n) == RolloutState.on;
  }

  /// There is a Rollout (or the Default) in which both happen.
  bool coexist(PlanNode a, PlanNode b) {
    final sa = stateOf(a), sb = stateOf(b);
    if (sa == RolloutState.off || sb == RolloutState.off) return false;
    if (sa == RolloutState.on && sb == RolloutState.on) return true;
    return {...a.rollouts, ...b.rollouts}.any((id) => data.rollouts.containsKey(id) && happensIn(a, id) && happensIn(b, id));
  }

  /// Timed things of [rolloutId]'s sequence that overlap, at least one of
  /// them its own (all-day ones don't count).
  List<(PlanNode, PlanNode)> overlaps(String rolloutId, {DateTime? from}) {
    final list = [
      for (final n in data.nodes.values)
        if (n.takesTime && n.endAt != null && !n.status.isClosed && n.duration! < const Duration(hours: 20) &&
            (from == null || n.endAt!.isAfter(from)) && happensIn(n, rolloutId)) n,
    ]..sort((a, b) => a.startAt!.compareTo(b.startAt!));
    final out = <(PlanNode, PlanNode)>[];
    for (var i = 0; i < list.length; i++) {
      for (var j = i + 1; j < list.length && list[j].startAt!.isBefore(list[i].endAt!); j++) {
        if (list[i].rollouts.contains(rolloutId) || list[j].rollouts.contains(rolloutId)) out.add((list[i], list[j]));
      }
    }
    return out;
  }


  /// Documents to write so that [id] gets [status]: its branch when it goes
  /// with one; taking it rejects the possible others of its set.
  ({List<Rollout> rollouts, List<PlanLink> links}) resolve(String id, RolloutStatus status) {
    final rollouts = <String, Rollout>{}, links = <String, PlanLink>{};
    void give(Rollout r, RolloutStatus s) {
      if (r.branchId != null && _branches.containsKey(r.branchId)) {
        final outcome = switch (s) {
          RolloutStatus.taken => BranchOutcome.taken,
          RolloutStatus.rejected => BranchOutcome.rejected,
          RolloutStatus.possible => BranchOutcome.pending,
        };
        for (final l in resolveBranch({..._branches, ...links}, r.branchId!, outcome)) {
          links[l.id] = l;
        }
      }
      if (r.status != s) rollouts[r.id] = r.copyWith(status: s);
    }

    final r = data.rollouts[id];
    if (r == null) return (rollouts: const [], links: const []);
    give(r, status);
    if (status == RolloutStatus.taken && r.set != null) {
      for (final o in data.rollouts.values) {
        if (o.id != id && o.set == r.set && statusOf(o) == RolloutStatus.possible) give(o, RolloutStatus.rejected);
      }
    }
    return (rollouts: rollouts.values.toList(), links: links.values.toList());
  }
}

/// Where Google Calendar does not yet say what happens: [remove] is in it but
/// only possible, rejected or left out; [add] happens and has a calendar to
/// go in ([PlanNode.calendarId]), but no event there.
({List<PlanNode> add, List<PlanNode> remove}) rolloutCalendar(PlanData data, DateTime now) {
  final rollouts = Rollouts(data);
  final add = <PlanNode>[], remove = <PlanNode>[];
  for (final n in data.nodes.values) {
    if (!n.kind.canHoldEvent || !n.isTimed || n.status == NodeStatus.dropped) continue;
    if (rollouts.stateOf(n) != RolloutState.on) {
      if (n.isFromCalendar && n.eventId != null && n.calendarId != null) remove.add(n);
    } else if (!n.isFromCalendar && n.eventId == null && n.calendarId != null && n.endAt != null && n.endAt!.isAfter(now)) {
      add.add(n);
    }
  }
  return (add: add, remove: remove);
}
