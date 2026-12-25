import 'analysis.dart';
import 'models.dart';
import 'processing.dart';
import 'uso.dart';

/// Something that needs a time: a Session, or an Event taken off the calendar.
class QueueEntry {
  const QueueEntry(this.node, {this.detail = '', this.suggestion, this.item});
  final PlanNode node;

  /// Why, in words ("overlaps the work shift").
  final String detail;
  final ProcessingSuggestion? suggestion;
  final ProcessingItem? item;
}

/// A Session in the order it gets to choose its time.
class QueuedSession {
  const QueuedSession(this.session, this.task, this.thread, {required this.area, this.due});
  final PlanNode session;
  final PlanNode task;
  final UsoThread thread;

  /// [Areas.project], or its Task's area outside projects.
  final String area;

  /// The earliest due date of its Task and what that is part of.
  final DateTime? due;
}

/// Scheduling's side of the plan, apart from processing: processing breaks
/// work down and never sets a time ([PlanProcessing]); scheduling gives
/// Sessions their time and nothing else.
abstract final class SchedulingQueue {
  /// What waits for a time.
  static List<QueueEntry> of(PlanData data, {required DateTime now, PlanAnalysis? analysis}) {
    final a = analysis ?? PlanAnalysis.of(data, now: now);
    final items = {for (final i in data.openProcessing(now)) if (isScheduling(i)) i.nodeId: i};
    return [
      for (final n in data.nodes.values)
        if (!n.isTimed && !n.status.isClosed && n.canSchedule && n.outcome == null && !a.offPath.contains(n.id) && !a.possible.contains(n.id))
          if (n.kind == NodeKind.session || items.containsKey(n.id))
            QueueEntry(n, detail: items[n.id]?.detail ?? '', suggestion: items[n.id]?.suggestion, item: items[n.id]),
    ];
  }

  /// [i] asks for a time, not for a breakdown or a decision.
  static bool isScheduling(ProcessingItem i) => i.reason == ProcessingReason.unscheduled || i.suggestion?.action == 'schedule';

  /// Open Sessions (none that has an outcome: it is over) in the order they
  /// choose their time: the Standing Order's
  /// Tasks, each Task's Sessions by sequence.
  static List<QueuedSession> sessions(PlanData data, {required DateTime now, PlanAnalysis? analysis}) {
    final a = analysis ?? PlanAnalysis.of(data, now: now);
    final deps = <String, List<String>>{};
    for (final l in data.liveLinks) {
      if (l.kind == LinkKind.dependency) (deps[l.to] ??= []).add(l.from);
    }
    final out = <QueuedSession>[], seen = <String>{};
    for (final (task, thread) in Uso.of(data, now: now, horizon: null, analysis: a).tasks) {
      final due = dueOf(a, data, task.id);
      final area = _inProject(a, data, task.id) ? Areas.project : task.area ?? 'other';
      final own = [
        for (final k in a.children[task.id] ?? const <String>[])
          if (data.nodes[k] case final s? when s.kind == NodeKind.session && !s.status.isClosed && s.outcome == null && !a.offPath.contains(k) && !a.possible.contains(k) && seen.add(k)) s,
      ];
      for (final s in Uso.ordered(own, deps)) {
        out.add(QueuedSession(s, task, thread, area: area, due: s.dueAt != null && (due == null || s.dueAt!.isBefore(due)) ? s.dueAt : due));
      }
    }
    // Last, so that none is lost: those of recurring work, and those that hang
    // from no Task yet (the audit asks about them).
    final rest = [
      for (final s in data.nodes.values)
        if (s.kind == NodeKind.session && !s.status.isClosed && s.outcome == null && !a.offPath.contains(s.id) && !a.possible.contains(s.id) && !seen.contains(s.id))
          if ((a.parents[s.id] ?? const <String>[]).every((p) => !data.nodes[p]!.status.isClosed)) s,
    ];
    for (final s in Uso.ordered(rest, deps)) {
      final over = data.nodes[a.parents[s.id]?.firstOrNull] ?? s;
      final area = _inProject(a, data, s.id) ? Areas.project : over.area ?? 'other';
      out.add(QueuedSession(s, over, const UsoThread(id: 'area:other', name: '', members: ['area:other']), area: area, due: dueOf(a, data, s.id)));
    }
    return out;
  }

  static bool _inProject(PlanAnalysis a, PlanData data, String id) {
    final seen = {id}, stack = [id];
    while (stack.isNotEmpty) {
      final x = stack.removeLast();
      if (data.nodes[x]!.kind == NodeKind.project) return true;
      stack.addAll([for (final p in a.parents[x] ?? const <String>[]) if (seen.add(p)) p]);
    }
    return false;
  }

  /// The earliest due date of [id] and everything it is part of.
  static DateTime? dueOf(PlanAnalysis a, PlanData data, String id) {
    DateTime? due;
    final seen = {id}, stack = [id];
    while (stack.isNotEmpty) {
      final x = stack.removeLast(), t = data.nodes[x]?.dueAt;
      if (t != null && (due == null || t.isBefore(due))) due = t;
      stack.addAll([for (final p in a.parents[x] ?? const <String>[]) if (seen.add(p)) p]);
    }
    return due;
  }

  /// The longest one sitting is planned for, and the shortest.
  static const longest = 120, shortest = 30;

  /// [minutes] of work as Sessions: one for a simple Task, several smaller
  /// ones, as even as can be, for a longer one.
  static List<int> split(int minutes, {int max = longest}) {
    if (minutes <= max) return [minutes];
    final n = (minutes / max).ceil();
    // In steps of 5 minutes, the odd ones first.
    final each = minutes ~/ n ~/ 5 * 5;
    var rest = minutes - each * n;
    return [
      for (var i = 0; i < n; i++)
        each + (rest <= 0 ? 0 : () { final x = rest < 5 ? rest : 5; rest -= x; return x; }()),
    ];
  }
}
