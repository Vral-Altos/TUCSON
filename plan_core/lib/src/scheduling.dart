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
  const QueuedSession(this.session, this.task, this.thread, {this.due});
  final PlanNode session;
  final PlanNode task;
  final UsoThread thread;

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
        if (!n.isTimed && !n.status.isClosed && n.canSchedule && !a.offPath.contains(n.id) && !a.possible.contains(n.id))
          if (n.kind == NodeKind.session || items.containsKey(n.id))
            QueueEntry(n, detail: items[n.id]?.detail ?? '', suggestion: items[n.id]?.suggestion, item: items[n.id]),
    ];
  }

  /// [i] asks for a time, not for a breakdown or a decision.
  static bool isScheduling(ProcessingItem i) => i.reason == ProcessingReason.unscheduled || i.suggestion?.action == 'schedule';

  /// Open Sessions in the order they choose their time: the Standing Order's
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
      final own = [
        for (final k in a.children[task.id] ?? const <String>[])
          if (data.nodes[k] case final s? when s.kind == NodeKind.session && !s.status.isClosed && !a.offPath.contains(k) && !a.possible.contains(k) && seen.add(k)) s,
      ];
      for (final s in Uso.ordered(own, deps)) {
        out.add(QueuedSession(s, task, thread, due: s.dueAt != null && (due == null || s.dueAt!.isBefore(due)) ? s.dueAt : due));
      }
    }
    return out;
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
