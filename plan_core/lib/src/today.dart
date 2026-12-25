import 'analysis.dart';
import 'models.dart';

/// Where an entry of [Today] stands against the clock.
enum TodayPhase { past, now, next, later }

/// Something on today's list.
class TodayEntry {
  const TodayEntry(this.node, this.phase, {this.start, this.end, this.allDay = false});
  final PlanNode node;
  final TodayPhase phase;

  /// Null: only its day is known.
  final DateTime? start, end;
  final bool allDay;
}

/// What is scheduled for the day of `now` (in the time zone of `now`), in
/// order of time: the operator's Sessions and Events, and the Milestones and
/// Deliverables of the day. Ironforge's Sessions are apart: they take none of
/// his time. Possible events (Rollouts) and what is off the plan are left out.
class Today {
  const Today({required this.entries, required this.agents, required this.late, required this.overdue});

  /// What has no hour first, then by time.
  final List<TodayEntry> entries;
  final List<TodayEntry> agents;

  /// Sessions whose time went by without a word of how they ended.
  final List<PlanNode> late;

  /// Past their due date and still open.
  final List<PlanNode> overdue;

  bool get isEmpty => entries.isEmpty && agents.isEmpty;

  static Today of(PlanData data, {required DateTime now, PlanAnalysis? analysis}) {
    final a = analysis ?? PlanAnalysis.of(data, now: now);
    final from = DateTime(now.year, now.month, now.day), to = DateTime(now.year, now.month, now.day + 1);
    bool inDay(DateTime t) => !t.isBefore(from) && t.isBefore(to);
    final mine = <(PlanNode, DateTime?, DateTime?)>[], agents = <(PlanNode, DateTime?, DateTime?)>[];
    for (final n in data.nodes.values) {
      if (n.status == NodeStatus.dropped || a.offPath.contains(n.id) || a.possible.contains(n.id)) continue;
      final start = n.startAt?.toLocal(), end = n.endAt?.toLocal(), due = n.dueAt?.toLocal();
      switch (n.kind) {
        case NodeKind.session || NodeKind.event when start != null:
          final last = end ?? start;
          if (!start.isBefore(to) || (last.isAfter(start) ? !last.isAfter(from) : last.isBefore(from))) continue;
          final whole = !start.isAfter(from) && !last.isBefore(to);
          (n.isAgentWork ? agents : mine).add((n, whole ? null : start, whole ? null : last));
        case NodeKind.milestone || NodeKind.deliverable:
          final at = [end, start, due].where((t) => t != null && inDay(t)).firstOrNull;
          if (at != null) mine.add((n, at == from ? null : at, null));
        default:
      }
    }
    List<TodayEntry> list(List<(PlanNode, DateTime?, DateTime?)> l) {
      l.sort((x, y) {
        final c = (x.$2 ?? from).compareTo(y.$2 ?? from);
        final d = (x.$2 == null ? 0 : 1) - (y.$2 == null ? 0 : 1);
        return d != 0 ? d : c != 0 ? c : x.$1.id.compareTo(y.$1.id);
      });
      final next = l.where((e) => e.$2 != null && e.$2!.isAfter(now) && _open(e.$1)).firstOrNull?.$2;
      return [
        for (final (n, start, end) in l)
          TodayEntry(n, start: start, end: end, allDay: start == null, switch (start) {
            null => TodayPhase.later,
            _ when start.isAfter(now) => start == next ? TodayPhase.next : TodayPhase.later,
            _ when end != null && end.isAfter(now) && _open(n) => TodayPhase.now,
            _ => TodayPhase.past,
          }),
      ];
    }

    return Today(
      entries: list(mine),
      agents: list(agents),
      late: lateSessions(data, now: now, analysis: a),
      overdue: [for (final n in data.nodes.values) if (a.overdue.contains(n.id)) n]..sort((x, y) => x.dueAt!.compareTo(y.dueAt!)),
    );
  }

  static bool _open(PlanNode n) => !n.status.isClosed && n.outcome == null;

  /// Open Sessions whose time went by and nobody said how they ended, the
  /// latest first; none older than [within].
  static List<PlanNode> lateSessions(PlanData data, {required DateTime now, required PlanAnalysis analysis, Duration within = const Duration(days: 14)}) => [
    for (final n in data.nodes.values)
      if (n.kind == NodeKind.session && _open(n) && n.isTimed && !analysis.offPath.contains(n.id) && !analysis.possible.contains(n.id))
        if (n.effectiveEnd!.isBefore(now) && n.effectiveEnd!.isAfter(now.subtract(within))) n,
  ]..sort((x, y) => y.effectiveEnd!.compareTo(x.effectiveEnd!));

  /// Sessions that failed or were blocked and are still open, the latest first.
  static List<PlanNode> failedSessions(PlanData data, {required DateTime now, Duration within = const Duration(days: 14)}) => [
    for (final n in data.nodes.values)
      if (n.kind == NodeKind.session && !n.status.isClosed && const {OutcomeResult.failed, OutcomeResult.blocked}.contains(n.outcome?.result))
        if (n.outcome!.at?.isAfter(now.subtract(within)) ?? true) n,
  ]..sort((x, y) => (y.outcome!.at ?? now).compareTo(x.outcome!.at ?? now));
}
