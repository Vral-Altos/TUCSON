import 'changes.dart';
import 'models.dart';
import 'processing.dart';
import 'reminders.dart';
import 'scheduling.dart';

/// What the move to the levels of Vral Altos 2.0 did, by case.
class PlanMove {
  PlanMove(this.change, this.cases);

  /// Every node (at the new [PlanNode.model]), and the links and items that
  /// change with them.
  final Change change;

  /// Case → the node ids it was applied to.
  final Map<String, List<String>> cases;

  /// Moves stored documents ([nodes], [links], [processing] as they are in the
  /// database) to model 6. Ids stay; nothing in Google Calendar changes: an
  /// event keeps its id, and the node that holds it changes.
  ///
  /// - A Feature is a Deliverable of form feature.
  /// - A Subtask with Sessions is a Task beside its parent Task, depending
  ///   where it did; one without is a Session of it.
  /// - A Task that holds a time or an event: a new Session under it takes over
  ///   the time, the event and the reminders about them.
  /// - Agent work marked on a Task goes to its Sessions, or to a new one
  ///   without a time. A Session keeps its mark.
  /// - A Task that was waiting for a time: its Session waits instead.
  /// - What else has a time that its level cannot have keeps the end (or
  ///   start) as its due date when it has none, and says so in its notes.
  static PlanMove of({
    required Map<String, Map<String, Object?>> nodes,
    required Map<String, Map<String, Object?>> links,
    required Map<String, Map<String, Object?>> processing,
    Map<String, Map<String, Object?>> canvases = const {},
    Map<String, Map<String, Object?>> placements = const {},
    required String Function(String collection) newId,
    required DateTime now,
  }) {
    final cases = <String, List<String>>{};
    void did(String what, String id) => (cases[what] ??= []).add(id);
    final n = {for (final e in nodes.entries) e.key: PlanNode.fromFields(e.key, e.value)};
    final l = {for (final e in links.entries) e.key: PlanLink.fromFields(e.key, e.value)};
    final was = {for (final e in nodes.entries) e.key: e.value['kind']};
    final items = {for (final e in processing.entries) e.key: ProcessingItem.fromFields(e.key, e.value)};
    final c = {for (final e in canvases.entries) e.key: PlanCanvas.fromFields(e.key, e.value)};
    final p = {for (final e in placements.entries) e.key: Placement.fromFields(e.value)};

    /// The new Session's card: beside the Task on a Flow canvas; on a
    /// timescale it takes the Task's place.
    void place(String task, String session) {
      for (final x in [for (final x in p.values) if (x.nodeId == task) x]) {
        final at = c[x.canvasId]?.kind == CanvasKind.timescale
            ? (x: x.x, y: x.y)
            : autoPosition(PlanData(nodes: n, links: l, canvases: c, placements: p), x.canvasId, parentId: task);
        final own = Placement(canvasId: x.canvasId, nodeId: session, x: at.x, y: at.y);
        if (c[x.canvasId]?.kind == CanvasKind.timescale) p.remove(x.id);
        p[own.id] = own;
      }
    }

    List<PlanLink> into(String id) => [for (final x in l.values) if (x.to == id && x.kind == LinkKind.breakdown && n.containsKey(x.from)) x];
    List<PlanNode> under(String id) => [for (final x in l.values) if (x.from == id && x.kind == LinkKind.breakdown) ?n[x.to]];
    void link(String from, String to) {
      if (l.values.any((x) => x.from == from && x.to == to && x.kind == LinkKind.breakdown)) return;
      final id = newId(PlanCollections.links);
      l[id] = PlanLink(id: id, from: from, to: to, kind: LinkKind.breakdown, createdAt: now, updatedAt: now);
    }

    for (final e in was.entries) {
      if (e.value == 'feature') did('feature', e.key);
    }

    for (final id in [for (final e in was.entries) if (e.value == 'subtask') e.key]) {
      final up = into(id);
      final tasks = [for (final x in up) if (n[x.from]!.kind == NodeKind.task) x];
      if (tasks.isNotEmpty && !under(id).any((k) => was[k.id] == 'session')) {
        n[id] = n[id]!.copyWith(kind: NodeKind.session, recurrence: null);
        did('subtask → session', id);
        continue;
      }
      // Beside its parent: under what that hangs from. Its dependencies stay.
      for (final x in tasks) {
        l.remove(x.id);
        for (final above in into(x.from)) {
          link(above.from, id);
        }
        final parent = n[x.from]!;
        if (into(id).isEmpty && n[id]!.area == null) n[id] = n[id]!.copyWith(area: parent.area);
      }
      did('subtask → task', id);
    }

    for (final id in n.keys.toList()) {
      final t = n[id]!;
      if (t.kind != NodeKind.task) continue;
      final timed = t.isTimed || t.endAt != null, held = t.isFromCalendar || t.eventId != null;
      final waits = switch (items[id]) { final i? => i.isOpen(t, now) && SchedulingQueue.isScheduling(i), null => false };
      if (!timed && !held && t.executor == null && !waits) continue;
      final work = [for (final k in under(id)) if (k.kind == NodeKind.session && k.status != NodeStatus.dropped) k];
      if (t.executor != null) {
        for (final s in work) {
          // One already in his calendar stays his.
          if (!s.isFromCalendar && !s.status.isClosed && s.executor == null) n[s.id] = s.copyWith(executor: t.executor);
        }
        did('agent work', id);
      }
      final free = work.where((s) => !s.isTimed && !s.status.isClosed).firstOrNull;
      if (waits && !timed && !held && free != null) {
        items[free.id] ??= items.remove(id)!.copyWith(nodeId: free.id);
        items.remove(id);
        did('waited for a time', id);
      }
      if (timed || held || (t.executor != null ? work.isEmpty : free == null)) {
        final sid = newId(PlanCollections.nodes);
        final own = t.reminders;
        bool ofTask(Reminder r) => r.anchor == ReminderAnchor.due && !r.isAbsolute;
        n[sid] = PlanNode(
          id: sid, kind: NodeKind.session, title: t.title, status: t.status, priority: t.priority,
          startAt: t.startAt, endAt: t.endAt, source: t.source, calendarId: t.calendarId, eventId: t.eventId, link: t.link, color: t.color,
          seriesId: t.seriesId, googleReminders: t.googleReminders, googleDefault: t.googleDefault, scheduledEventId: t.scheduledEventId,
          reminders: own == null || own.isEmpty ? own : [for (final r in own) if (!ofTask(r)) r],
          area: t.area, context: t.context, rollouts: t.rollouts,
          estMinutes: work.isEmpty ? t.estMinutes ?? (switch (t.duration?.inMinutes) { final m? when m > 0 && m <= 720 => m, _ => null }) : null,
          executor: held || timed ? null : t.executor,
          createdAt: now, updatedAt: now,
        );
        link(id, sid);
        place(id, sid);
        n[id] = n[id]!.copyWith(reminders: own == null || own.isEmpty ? own : [for (final r in own) if (ofTask(r)) r]);
        did(held ? 'task with an event' : timed ? 'task with a time' : t.executor != null ? 'agent work, new session' : 'waited for a time', id);
        // What was said about its time is about the Session now.
        if (items[id] case final i? when i.reason == ProcessingReason.unscheduled || i.suggestion?.action == 'schedule') {
          items.remove(id);
          items[sid] = i.copyWith(nodeId: sid);
        }
      }
      n[id] = n[id]!.copyWith(
        startAt: null, endAt: null, source: null, calendarId: null, eventId: null, link: null, color: null, seriesId: null,
        googleReminders: null, googleDefault: false, scheduledEventId: null, executor: null,
      );
    }

    for (final id in n.keys.toList()) {
      var x = n[id]!;
      if (x.executor != null && x.kind != NodeKind.session) {
        x = x.copyWith(executor: null);
        did('executor off a ${x.kind.name}', id);
      }
      if (x.isAgentWork && x.isFromCalendar) {
        x = x.copyWith(executor: null); // it is in his calendar: his
        did('agent session with an event', id);
      }
      if (!x.kind.canHoldEvent && (x.isTimed || x.endAt != null || x.isFromCalendar)) {
        final at = '${x.startAt?.toUtc().toIso8601String()} – ${x.endAt?.toUtc().toIso8601String() ?? ''}';
        x = x.copyWith(
          dueAt: x.dueAt ?? x.endAt ?? x.startAt, startAt: null, endAt: null, source: null, eventId: null,
          notes: '${x.notes.trim().isEmpty ? '' : '${x.notes.trimRight()}\n\n'}Had the time $at before 25/12/26.',
        );
        did('time off a ${x.kind.name}', id);
      }
      if (x.endAt != null && (x.startAt == null || !x.endAt!.isAfter(x.startAt!))) {
        x = x.copyWith(endAt: null);
        did('end without a span', id);
      }
      if (x.kind.isPoint && x.recurrence != null) did('recurring ${x.kind.name}', id);
      n[id] = x;
    }

    // Suggestions in words of the old levels.
    for (final e in items.entries.toList()) {
      final s = e.value.suggestion;
      final kind = s?.params['kind'];
      if (kind == 'feature' || kind == 'subtask') {
        items[e.key] = e.value.copyWith(suggestion: s!.copyWith(params: {...s.params, 'kind': kind == 'feature' ? 'deliverable' : 'session'}));
        did('suggestion', e.key);
      }
    }

    DocWrite? write(String collection, String id, Map<String, Object?>? before, Map<String, Object?>? after, {bool always = false}) {
      if (before != null && after != null && !always && sameFields(before, after)) return null;
      return before == null && after == null ? null : DocWrite(collection, id, before: before, after: after);
    }

    return PlanMove(
      Change('Levels of Vral Altos 2.0', [
        // Every node, so that no older code may write over any.
        for (final x in n.values) ?write(PlanCollections.nodes, x.id, nodes[x.id], x.toFields(), always: true),
        for (final id in {...links.keys, ...l.keys}) ?write(PlanCollections.links, id, links[id], l[id]?.toFields()),
        for (final id in {...placements.keys, ...p.keys}) ?write(PlanCollections.placements, id, placements[id], p[id]?.toFields()),
        for (final id in {...processing.keys, ...items.keys})
          if (processing[id] == null || items[id] == null || items[id] != ProcessingItem.fromFields(id, processing[id]!))
            ?write(PlanCollections.processing, id, processing[id], items[id]?.toFields(), always: true),
      ]),
      cases,
    );
  }
}
