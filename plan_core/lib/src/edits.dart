import 'analysis.dart';
import 'audit.dart';
import 'cascade.dart';
import 'changes.dart';
import 'contexts.dart';
import 'models.dart';
import 'processing.dart';
import 'reconcile.dart';
import 'rollouts.dart';
import 'scheduling.dart';
import 'threads.dart';

/// Builds [Change]s against the plan as it is now ([data]). Pure: nothing is
/// written until the change is applied (by the app, or by TUCSON's server).
class PlanEdits {
  PlanEdits(this.data, this.newId, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final PlanData data;
  final String Function(String collection) newId;
  final DateTime Function() _clock;

  DocWrite _node(PlanNode? before, PlanNode? after) => DocWrite(
    PlanCollections.nodes,
    (after ?? before)!.id,
    before: before?.toFields(),
    after: after?.copyWith(updatedAt: _clock()).toFields(),
  );

  DocWrite _link(PlanLink? before, PlanLink? after) => DocWrite(
    PlanCollections.links,
    (after ?? before)!.id,
    before: before?.toFields(),
    after: after?.copyWith(updatedAt: _clock()).toFields(),
  );

  DocWrite _placement(Placement? before, Placement? after) => DocWrite(
    PlanCollections.placements,
    (after ?? before)!.id,
    before: before?.toFields(),
    after: after?.toFields(),
  );

  DocWrite _canvas(PlanCanvas? before, PlanCanvas? after) => DocWrite(
    PlanCollections.canvases,
    (after ?? before)!.id,
    before: before?.toFields(),
    after: after?.copyWith(updatedAt: _clock()).toFields(),
  );

  DocWrite _processing(ProcessingItem? before, ProcessingItem? after) => DocWrite(
    PlanCollections.processing,
    (after ?? before)!.nodeId,
    before: before?.toFields(),
    after: after?.copyWith(updatedAt: _clock()).toFields(),
  );

  /// A new node placed on [canvasId] at ([x], [y]); optionally linked from
  /// [linkFrom] (its kind inferred unless [linkKind] is given). Returns the
  /// change and the new node's id.
  (Change, String) createNode({
    required NodeKind kind,
    required String title,
    required String canvasId,
    required double x,
    required double y,
    int priority = 0,
    DeliverableForm? form,
    DateTime? startAt,
    DateTime? endAt,
    DateTime? dueAt,
    String? linkFrom,

    /// [linkFrom]'s kind, when it may not be in [data] yet (just created).
    NodeKind? linkFromKind,
    LinkKind? linkKind,
    BranchOutcome outcome = BranchOutcome.pending,

    /// False: no placement on [canvasId] (a timescale that shows every timed
    /// node shows it anyway).
    bool place = true,

    /// A Google Calendar event made with it ([NodeSources.calendar]).
    String? calendarId,
    String? eventId,
    String? color,

    /// The Rollouts it is in; [calendarId] without an [eventId] is where it
    /// goes once one of them is taken.
    List<String> rollouts = const [],
  }) {
    final now = _clock();
    final node = PlanNode(
      id: newId(PlanCollections.nodes),
      kind: kind,
      title: title,
      priority: priority,
      startAt: startAt,
      endAt: endAt,
      dueAt: dueAt,
      createdAt: now,
      source: eventId == null ? null : NodeSources.calendar,
      calendarId: eventId == null && rollouts.isEmpty ? null : calendarId,
      eventId: eventId,
      color: eventId == null ? null : color,
      rollouts: rollouts,
      form: kind == NodeKind.deliverable ? form : null,
      // Software work is Ironforge's, unless he gives it a time himself.
      executor: startAt == null && kind == NodeKind.session && linkFrom != null && const {null, LinkKind.breakdown}.contains(linkKind)
          ? executorUnder(linkFrom)
          : null,
    );
    final writes = [
      _node(null, node),
      if (place) _placement(null, Placement(canvasId: canvasId, nodeId: node.id, x: x, y: y)),
    ];
    final fromKind = linkFrom == null ? null : (data.nodes[linkFrom]?.kind ?? linkFromKind);
    if (linkFrom != null && fromKind != null) {
      final k = linkKind ?? inferLinkKind(fromKind, kind);
      writes.add(_link(null, PlanLink(
        id: newId(PlanCollections.links),
        from: linkFrom,
        to: node.id,
        kind: k,
        outcome: k == LinkKind.branch ? outcome : BranchOutcome.pending,
        createdAt: now,
      )));
    }
    return (Change('Add ${kind.label.toLowerCase()}', writes), node.id);
  }

  /// Whether [id] is software work: what it says itself, else the nearest
  /// node above it that says.
  bool isSoftware(String id) {
    final up = <String, List<String>>{};
    for (final l in data.links.values) {
      if (l.kind == LinkKind.breakdown) (up[l.to] ??= []).add(l.from);
    }
    final seen = {id};
    var level = [id];
    while (level.isNotEmpty) {
      final said = [for (final x in level) ?data.nodes[x]?.software];
      if (said.isNotEmpty) return said.contains(true);
      level = [for (final x in level) for (final p in up[x] ?? const <String>[]) if (seen.add(p)) p];
    }
    return false;
  }

  /// Who does a new Session under [taskId] unless he says otherwise.
  String? executorUnder(String taskId) => isSoftware(taskId) ? Executors.ironforge : null;

  Change updateNodes(Iterable<PlanNode> nodes, {String label = 'Edit'}) => Change(label, [
    for (final n in nodes)
      if (data.nodes[n.id] != null && data.nodes[n.id] != n) _node(data.nodes[n.id], n),
  ]);

  /// Moves and retimes in one step (a drag on the timescale does both).
  /// Moves placements (a card keeps the size it was given unless [p] sets
  /// one) and reschedules nodes.
  Change move({Iterable<Placement> placements = const [], Iterable<PlanNode> nodes = const [], String label = 'Move'}) =>
      Change(label, [
        for (final p in placements.map(_keepSize))
          if (data.placements[p.id] != p) _placement(data.placements[p.id], p),
        ...updateNodes(nodes).writes,
      ]);

  /// Takes [ids] off the schedule and onto the Processing list: their times
  /// go, the nodes (notes, links, Flow cards) stay. Their Google events go
  /// with the times, so the caller deletes those in the same change
  /// ([scheduledEvents]); the calendar is remembered for the next time.
  Change unschedule(Set<String> ids, {String by = 'operator', String detail = ''}) {
    final timed = [for (final id in ids) if (data.nodes[id] case final n? when n.isTimed) n];
    final now = _clock();
    return Change(timed.length == 1 ? 'Unschedule' : 'Unschedule ${timed.length}', [
      for (final n in timed)
        _node(n, _untimed(n)),
      // Off every timescale; its place on a Flow canvas stays.
      for (final n in timed)
        for (final p in data.placements.values)
          if (p.nodeId == n.id && data.canvases[p.canvasId]?.kind == CanvasKind.timescale) _placement(p, null),
      for (final n in timed)
        _processing(data.processing[n.id], ProcessingItem(
          nodeId: n.id, reason: ProcessingReason.unscheduled, detail: detail, by: by, createdAt: now,
        )),
    ]);
  }

  /// Gives the Sessions in [ids] to [executor] (null: the operator again).
  /// Ironforge's keep their planned start and length, in a lane of their own;
  /// their Google events go, so the caller deletes those in the same change
  /// ([scheduledEvents]). One that comes back to him needs a time of his.
  Change assign(Set<String> ids, String? executor) {
    final nodes = [for (final id in ids) if (data.nodes[id] case final n? when n.kind.canBeAgentWork && n.executor != executor) n];
    if (executor == null) {
      return Change.join('Back to me', [
        updateNodes([for (final n in nodes) _untimed(n).copyWith(executor: null)]),
        Change('', [
          for (final n in nodes)
            if (n.isTimed) _processing(data.processing[n.id], ProcessingItem(nodeId: n.id, reason: ProcessingReason.unscheduled, createdAt: _clock())),
        ]),
      ]);
    }
    return updateNodes([for (final n in nodes) _noEvent(n).copyWith(executor: executor)], label: 'To Ironforge');
  }

  /// [n] without its Google event.
  static PlanNode _noEvent(PlanNode n) => n.copyWith(
    source: null, eventId: null, link: null, color: null, scheduledEventId: null, googleReminders: null, googleDefault: false, seriesId: null,
  );

  static PlanNode _untimed(PlanNode n) => _noEvent(n).copyWith(startAt: null, endAt: null);

  /// What came of the Session [id] (null: nothing said). Done closes it; the
  /// rest is TUCSON's to weigh ([SessionOutcome.asked]).
  Change setOutcome(String id, SessionOutcome? outcome) => updateNodes([
    if (data.nodes[id] case final n? when n.kind == NodeKind.session)
      n.copyWith(
        outcome: outcome?.copyWith(at: _clock(), asked: false),
        status: outcome?.result == OutcomeResult.done ? NodeStatus.done : n.status,
      ),
  ], label: 'Outcome');

  /// The nodes whose Google events [unschedule] of [ids] takes away.
  List<PlanNode> scheduledEvents(Set<String> ids) => {
    for (final id in ids)
      if (data.nodes[id] case final n? when n.isFromCalendar && n.calendarId != null && n.eventId != null && n.status != NodeStatus.dropped) n,
  }.toList();

  /// Makes one node of two that are the same thing: the Event [dropId] goes
  /// into [keepId], which keeps its name and (unless it is over) its time, and
  /// takes the other's Google event, notes, links, cards, reminders and
  /// further status where it has none. [calendar]: what Google Calendar needs
  /// for it (null: nothing), done by the caller in the same step.
  ({Change change, PlanNode node, EventAdjustment? calendar}) merge(String keepId, String dropId) {
    final keep = data.nodes[keepId]!, drop = data.nodes[dropId]!;
    bool holds(PlanNode n) => n.isFromCalendar && n.calendarId != null && n.eventId != null;
    final takes = !holds(keep) && holds(drop);
    final both = holds(keep) && holds(drop) && (keep.eventId != drop.eventId || keep.calendarId != drop.calendarId);
    const rank = [NodeStatus.dropped, NodeStatus.planned, NodeStatus.active, NodeStatus.done];
    final (a, b) = (keep.notes.trim(), drop.notes.trim());
    var node = keep.copyWith(
      scheduledEventId: null,
      notes: b.isEmpty || a.contains(b) ? keep.notes : (a.isEmpty ? drop.notes : '$a\n\n$b'),
      status: rank.indexOf(drop.status) > rank.indexOf(keep.status) ? drop.status : keep.status,
      priority: drop.priority > keep.priority ? drop.priority : keep.priority,
      dueAt: keep.dueAt ?? drop.dueAt,
      reminders: keep.reminders ?? drop.reminders,
      context: keep.context ?? drop.context,
      area: keep.area ?? drop.area,
    );
    // What is over happened when the calendar says.
    final past = takes && (drop.effectiveEnd?.isBefore(_clock()) ?? false);
    if (!node.isTimed || past) node = node.copyWith(startAt: drop.startAt, endAt: drop.endAt);
    if (takes) {
      node = node.copyWith(
        source: NodeSources.calendar, calendarId: drop.calendarId, eventId: drop.eventId, link: drop.link, color: drop.color,
        googleReminders: drop.googleReminders, googleDefault: drop.googleDefault, seriesId: drop.seriesId,
      );
    }
    final says = node.title == drop.title && node.startAt == drop.startAt && node.endAt == drop.endAt;

    final ends = {for (final l in data.links.values) if (l.from != dropId && l.to != dropId) (l.from, l.to, l.kind)};
    final hasParent = data.liveLinks.any((l) => l.to == keepId && l.kind == LinkKind.breakdown);
    final links = <DocWrite>[];
    for (final l in data.links.values) {
      if (l.from != dropId && l.to != dropId) continue;
      final moved = l.copyWith(from: l.from == dropId ? keepId : l.from, to: l.to == dropId ? keepId : l.to);
      final from = data.nodes[moved.from]?.kind, to = data.nodes[moved.to]?.kind;
      final extra = moved.from == moved.to || (moved.to == keepId && l.kind == LinkKind.breakdown && hasParent) ||
          // An Event stood under it, or hung where its other half may not.
          (l.kind == LinkKind.breakdown && from != null && to != null && !Cascade.fits(from, to)) ||
          !ends.add((moved.from, moved.to, moved.kind));
      links.add(_link(l, extra ? null : moved));
    }
    return (
      change: Change('Merge', [
        if (node != keep) _node(keep, node),
        ...links,
        for (final p in data.placements.values)
          if (p.nodeId == dropId) ...[
            _placement(p, null),
            if (!data.placements.containsKey(placementId(p.canvasId, keepId))) _placement(null, p.copyWith(nodeId: keepId)),
          ],
        if (data.processing[dropId] case final i?) _processing(i, null),
        if (data.processing[keepId] case final i? when i.reason == ProcessingReason.duplicate && i.doneAt == null)
          _processing(i, i.copyWith(doneAt: _clock(), answer: 'Merged')),
        _node(drop, null),
      ]),
      node: node,
      calendar: both
          ? EventAdjustment.remove(drop.calendarId!, drop.eventId!, node)
          : (takes && !says ? EventAdjustment.patch(drop.calendarId!, drop.eventId!, node) : null),
    );
  }

  /// Settles a question for good ([PlanAnswer]).
  Change remember(PlanAnswer answer) {
    final before = data.answers[answer.key];
    return Change('Remember', [
      if (before?.answer != answer.answer || before?.at == null || _clock().difference(before!.at!) > const Duration(hours: 1))
        DocWrite(PlanCollections.answers, answer.id, before: before?.toFields(), after: answer.copyWith(at: _clock()).toFields()),
    ]);
  }

  DocWrite _newLink(String from, String to, LinkKind kind) =>
      _link(null, PlanLink(id: newId(PlanCollections.links), from: from, to: to, kind: kind, createdAt: _clock()));

  /// Hangs [ids] from [parentId] in the breakdown instead of what they hang
  /// from now. A Session that serves several Tasks keeps those.
  Change setParent(Set<String> ids, String parentId, {String label = 'Set parent'}) => Change.join(label, [
    Change(label, [
      for (final id in ids)
        if (data.nodes[id] case final n? when id != parentId) ..._parent(n, n.kind, parentId),
    ]),
    _settled(ids, 'Under "${data.nodes[parentId]?.title}"'),
  ]);

  List<DocWrite> _parent(PlanNode n, NodeKind kind, String parentId) {
    final out = <DocWrite>[];
    var there = false;
    for (final l in data.links.values) {
      if (l.to != n.id) continue;
      if (l.from == parentId) {
        there = true;
        if (l.kind != LinkKind.breakdown) out.add(_link(l, l.copyWith(kind: LinkKind.breakdown)));
      } else if (l.kind == LinkKind.breakdown) {
        final from = data.nodes[l.from]?.kind;
        if (kind != NodeKind.session || from == null || !Cascade.fits(from, kind)) out.add(_link(l, null));
      }
    }
    if (!there) out.add(_newLink(parentId, n.id, LinkKind.breakdown));
    return out;
  }

  /// Makes [ids] a [kind], under [parentId] when given. Breakdown links the
  /// new kind may not have go. A Task takes no time: what has one becomes a
  /// Session (it keeps the time and the Google event) of a new Task there, and
  /// so does a Session put under something above a Task. [CascadeError] when
  /// a time would be lost.
  Change convert(Set<String> ids, NodeKind kind, {String? parentId}) {
    final label = 'Make it a ${kind.label}';
    final nodes = [for (final id in ids) if (data.nodes[id] case final n? when id != parentId) n];
    final timed = nodes.any((n) => n.isTimed || n.isFromCalendar);
    if (timed && !kind.canHoldEvent && kind != NodeKind.task) {
      throw CascadeError('It has a time, and a ${kind.label} has none: take it off the schedule first.');
    }
    final parent = data.nodes[parentId];
    if (nodes.isNotEmpty && (timed && kind == NodeKind.task || kind == NodeKind.session && parent != null && parent.kind != NodeKind.task)) {
      final first = nodes.first;
      final task = PlanNode(
        id: newId(PlanCollections.nodes), kind: NodeKind.task, title: first.title, priority: first.priority, area: first.area, createdAt: _clock(),
        dueAt: first.dueAt,
      );
      final made = Change(label, [
        _node(null, task),
        if (parent != null) _newLink(parent.id, task.id, LinkKind.breakdown),
        for (final p in data.placements.values)
          if (parent != null && p.nodeId == parent.id && data.canvases[p.canvasId]?.kind == CanvasKind.flow)
            if (autoPosition(data, p.canvasId, parentId: parent.id) case final at) _placement(null, Placement(canvasId: p.canvasId, nodeId: task.id, x: at.x, y: at.y)),
      ]);
      return Change.join(label, [made, PlanEdits(data.after(made), newId, clock: _clock).convert(ids, NodeKind.session, parentId: task.id)]);
    }
    return Change.join(label, [
      Change(label, [
        for (final n in nodes)
          if (n.kind != kind) _node(n, _as(n, kind)),
        for (final n in nodes)
          for (final l in data.links.values)
            if (l.kind == LinkKind.breakdown && (l.from == n.id || l.to == n.id))
              if (!_fits(l, ids, kind)) _link(l, null),
        for (final n in nodes)
          if (parentId != null) ..._parent(n, kind, parentId),
      ]),
      _settled(ids, 'Made a ${kind.label}'),
    ]);
  }

  /// [n] as a [kind], without what only its old kind has.
  static PlanNode _as(PlanNode n, NodeKind kind) => n.copyWith(
    kind: kind,
    endAt: kind.isPoint && !n.isFromCalendar ? null : n.endAt,
    executor: kind == NodeKind.session ? n.executor : null,
    outcome: kind == NodeKind.session ? n.outcome : null,
    form: kind == NodeKind.deliverable ? n.form : null,
  );

  bool _fits(PlanLink l, Set<String> ids, NodeKind kind) {
    final from = ids.contains(l.from) ? kind : data.nodes[l.from]?.kind, to = ids.contains(l.to) ? kind : data.nodes[l.to]?.kind;
    return from == null || to == null || Cascade.fits(from, to);
  }

  /// Takes the breakdown links between [ids] and what they hang from away.
  Change standAlone(Set<String> ids) => Change('Out of the breakdown', [
    for (final l in data.links.values)
      if (l.kind == LinkKind.breakdown && ids.contains(l.to)) _link(l, null),
  ]);

  /// What is asked about [ids] on the Processing list is answered.
  Change _settled(Set<String> ids, String answer) => Change('Processed', [
    for (final id in ids)
      if (data.processing[id] case final i? when i.doneAt == null && i.reason != ProcessingReason.unscheduled)
        _processing(i, i.copyWith(doneAt: _clock(), answer: answer)),
  ]);

  /// Off the Processing list: he dealt with [entry], or it is fine as it is.
  /// What the audit found is remembered, so it is not asked again.
  Change settle(ProcessingEntry entry, {String answer = 'Done'}) => Change.join('Processed', [
    if (entry.finding != null)
      for (final id in entry.nodeIds) remember(PlanAnswer(key: PlanProcessing.fineKey(entry.finding!.reason, id), answer: answer)),
    if (entry.item != null) updateProcessing([entry.item!.copyWith(doneAt: _clock(), answer: answer)]),
  ]);

  /// Off the Processing list until [until].
  Change snooze(ProcessingEntry entry, DateTime until) => _mark(entry, 'Snooze', (i) => i.copyWith(snoozedUntil: until));

  Change _mark(ProcessingEntry entry, String label, ProcessingItem Function(ProcessingItem) f) => Change(label, [
    for (final id in entry.nodeIds)
      if (data.nodes[id] != null)
        _processing(data.processing[id], f(entry.item?.nodeId == id
            ? entry.item!
            // What the audit found: kept only for the answer.
            : ProcessingItem(nodeId: id, reason: entry.reason, detail: entry.detail, by: 'audit', createdAt: _clock()))),
  ]);

  /// It really is an event: remembered for its series, or its name.
  Change isEvent(ProcessingEntry entry) => Change.join('It is an event', [
    for (final id in entry.nodeIds.take(1))
      if (data.nodes[id] case final n?) remember(PlanAnswer(key: entry.finding?.answerKey ?? PlanAudit.eventKey(n), answer: 'It really is an event')),
    if (entry.reason == ProcessingReason.wrongLevel) standAlone(entry.nodeIds.toSet()),
    if (entry.item != null && entry.item!.doneAt == null) settle(entry, answer: 'It really is an event'),
  ]);

  // ── Contexts ──

  DocWrite _context(LetrContext? before, LetrContext? after) => DocWrite(
    PlanCollections.contexts,
    (after ?? before)!.id,
    before: before?.toFields(),
    after: after?.copyWith(updatedAt: _clock()).toFields(),
  );

  /// Adds or changes [c] (with an empty id: a new one).
  (Change, String) saveContext(LetrContext c) {
    final old = data.contexts[c.id];
    final next = c.id.isEmpty ? c.copyWith(id: newId(PlanCollections.contexts), createdAt: _clock()) : c;
    return (Change(old == null ? 'New context' : 'Edit context', [if (old != next) _context(old, next)]), next.id);
  }

  /// Removes [id]; what followed it no longer does.
  Change deleteContext(String id) => Change('Delete context', [
    if (data.contexts[id] case final c?) _context(c, null),
    for (final c in data.contexts.values)
      if (c.id != id && c.rules.any((r) => r.after == id)) _context(c, c.copyWith(rules: [for (final r in c.rules) if (r.after != id) r])),
  ]);

  Change saveContextSettings(ContextSettings s) => Change('Context settings', [
    DocWrite(PlanCollections.contexts, ContextSettings.docId, before: data.contextSettings.toFields(), after: s.toFields()),
  ]);

  Change saveThreads(ThreadSettings t) => Change('Threads', [
    if (t != data.threads) DocWrite(PlanCollections.settings, ThreadSettings.docId, before: data.threads.toFields(), after: t.toFields()),
  ]);

  // ── Breaking work down ──

  /// Sessions for [taskId], without a time: one of its estimate, or several
  /// smaller ones ([SchedulingQueue.split]). None when it has Sessions.
  Change addSessions(String taskId, {int? minutes}) {
    final t = data.nodes[taskId];
    if (t == null || t.kind != NodeKind.task) return const Change('Sessions', []);
    if (data.liveLinks.any((l) => l.from == taskId && l.kind == LinkKind.breakdown && data.nodes[l.to]!.kind == NodeKind.session)) {
      return const Change('Sessions', []);
    }
    final parts = SchedulingQueue.split(minutes ?? t.estMinutes ?? 60), now = _clock();
    return Change(parts.length == 1 ? 'Add session' : 'Add ${parts.length} sessions', [
      for (final (i, m) in parts.indexed) ...() {
        final s = PlanNode(
          id: newId(PlanCollections.nodes), kind: NodeKind.session, title: parts.length == 1 ? t.title : '${t.title} (${i + 1}/${parts.length})',
          estMinutes: m, sequence: i + 1.0, context: t.context, area: t.area, objectives: parts.length == 1 ? t.objectives : null,
          executor: executorUnder(taskId), createdAt: now,
        );
        return [_node(null, s), _newLink(taskId, s.id, LinkKind.breakdown)];
      }(),
    ]);
  }

  // ── Rollouts ──

  DocWrite _rollout(Rollout? before, Rollout? after) => DocWrite(
    PlanCollections.rollouts,
    (after ?? before)!.id,
    before: before?.toFields(),
    after: after?.copyWith(updatedAt: _clock()).toFields(),
  );

  /// A new Rollout after the others. With [alternativeTo], it and that one
  /// exclude each other; [copy] also gives it copies of what is in that one.
  (Change, String) createRollout(String name, {List<String> conditions = const [], String? alternativeTo, bool copy = false, String? branchId, String notes = '', String? contingency, String by = 'operator'}) {
    final now = _clock();
    final id = newId(PlanCollections.rollouts);
    final other = data.rollouts[alternativeTo];
    final set = other == null ? null : other.set ?? other.id;
    final last = data.rollouts.values.fold<double>(0, (m, r) => r.order > m ? r.order : m);
    final own = [if (copy && other != null) for (final n in data.nodes.values) if (n.rollouts.contains(other.id)) n];
    final map = {for (final n in own) n.id: newId(PlanCollections.nodes)};
    return (Change('New Rollout', [
      if (other != null && other.set == null) _rollout(other, other.copyWith(set: set)),
      _rollout(null, Rollout(id: id, name: name, conditions: conditions, order: last + 1, set: set, branchId: branchId,
          omits: copy ? other?.omits ?? const [] : const [], notes: notes, contingency: contingency, by: by, createdAt: now)),
      for (final n in own) _node(null, _copyInto(n, map[n.id]!, id)),
      ..._copyLinks(map),
    ]), id);
  }

  /// A plan-only copy of [n], in [rolloutId] alone.
  PlanNode _copyInto(PlanNode n, String id, String rolloutId) =>
      _noEvent(n).copyWith(id: id, rollouts: [rolloutId], outcome: null, createdAt: _clock());

  /// Links for copies (original → copy): among them, and to what the
  /// originals hang from.
  Iterable<DocWrite> _copyLinks(Map<String, String> map) sync* {
    for (final l in data.links.values) {
      if (map.containsKey(l.to) && (map.containsKey(l.from) || l.kind == LinkKind.breakdown && data.nodes[l.from] != null)) {
        yield _link(null, l.copyWith(id: newId(PlanCollections.links), from: map[l.from] ?? l.from, to: map[l.to]!, createdAt: _clock()));
      }
    }
  }

  Change updateRollout(Rollout r, {String label = 'Edit Rollout'}) =>
      Change(label, [if (data.rollouts[r.id] case final old? when old != r) _rollout(old, r)]);

  /// Removes [id]; what was in no other Rollout goes with it.
  Change deleteRollout(String id) {
    final r = data.rollouts[id];
    if (r == null) return const Change('Delete Rollout', []);
    bool lives(PlanNode n) => n.rollouts.any((x) => x != id && data.rollouts.containsKey(x));
    final mine = [for (final n in data.nodes.values) if (n.rollouts.contains(id)) n];
    // Taken: its events are the plan now, so they become Default.
    final taken = Rollouts(data).statusOf(r) == RolloutStatus.taken;
    final gone = {for (final n in mine) if (!taken && !lives(n) && !n.isFromCalendar) n.id};
    return Change('Delete Rollout', [
      ..._delete(gone).writes,
      for (final n in mine)
        if (!gone.contains(n.id)) _node(n, n.copyWith(rollouts: [for (final x in n.rollouts) if (x != id) x])),
      _rollout(r, null),
    ]);
  }

  /// Puts [ids] in [rollouts] (empty: Default).
  Change setRollouts(Set<String> ids, List<String> rollouts) => updateNodes([
    for (final id in ids)
      if (data.nodes[id] case final n?) n.copyWith(rollouts: rollouts),
  ], label: rollouts.isEmpty ? 'To the Default Rollout' : 'Set Rollout');

  /// Leaves Default [ids] out of [rolloutId] (or puts them back in).
  Change setOmitted(Set<String> ids, String rolloutId, bool omitted) {
    final r = data.rollouts[rolloutId];
    if (r == null) return const Change('Rollout', []);
    return updateRollout(r.copyWith(omits: [
      for (final x in r.omits) if (!ids.contains(x)) x,
      if (omitted) ...ids,
    ]), label: omitted ? 'Leave out of ${r.name}' : 'Back in ${r.name}');
  }

  /// A different version of Default [nodeId] for [rolloutId]: the original is
  /// left out there, and a copy to change stands in for it. Returns its id.
  (Change, String) variant(String nodeId, String rolloutId) {
    final n = data.nodes[nodeId]!, r = data.rollouts[rolloutId]!;
    final id = newId(PlanCollections.nodes);
    return (Change('Change in ${r.name}', [
      _node(null, _copyInto(n, id, rolloutId)),
      ..._copyLinks({nodeId: id}),
      for (final p in data.placements.values) if (p.nodeId == nodeId) _placement(null, p.copyWith(nodeId: id)),
      if (!r.omits.contains(nodeId)) _rollout(r, r.copyWith(omits: [...r.omits, nodeId])),
    ]), id);
  }

  /// [rolloutId] happened, did not, or is open again (its branch too).
  Change resolveRollout(String rolloutId, RolloutStatus status) {
    final w = Rollouts(data).resolve(rolloutId, status);
    return Change(switch (status) { RolloutStatus.taken => 'Take Rollout', RolloutStatus.rejected => 'Reject Rollout', RolloutStatus.possible => 'Reopen Rollout' }, [
      for (final r in w.rollouts) _rollout(data.rollouts[r.id], r),
      for (final l in w.links) _link(data.links[l.id], l),
    ]);
  }

  /// Nodes that no longer happen keep their times, not their Google events
  /// (the caller deletes those); the calendar is remembered.
  Change releaseEvents(Iterable<PlanNode> nodes) => updateNodes([
    for (final n in nodes)
      _noEvent(n),
  ], label: 'Out of Google Calendar');

  /// Puts [ids] on the Processing list (again).
  Change process(Set<String> ids, {ProcessingReason reason = ProcessingReason.added, String detail = '', ProcessingSuggestion? suggestion, String by = 'operator'}) =>
      Change('To Processing', [
        for (final id in ids)
          if (data.nodes[id] != null)
            _processing(data.processing[id], ProcessingItem(
              nodeId: id, reason: reason, detail: detail, suggestion: suggestion, by: by, createdAt: _clock(),
            )),
      ]);

  Change updateProcessing(Iterable<ProcessingItem> items, {String label = 'Processing'}) => Change(label, [
    for (final i in items)
      if (data.processing[i.nodeId] != i) _processing(data.processing[i.nodeId], i),
  ]);

  Placement _keepSize(Placement p) {
    final old = data.placements[p.id];
    return old == null ? p : p.copyWith(w: p.w ?? old.w, h: p.h ?? old.h);
  }

  /// Gives a card on [canvasId] a size ([w]/[h] null: back to its kind's).
  Change resize(String canvasId, String nodeId, {double? w, double? h}) {
    final old = data.placements[placementId(canvasId, nodeId)];
    if (old == null) return Change('Resize', const []);
    final next = old.copyWith(w: w, h: h);
    return Change('Resize', [if (next != old) _placement(old, next)]);
  }

  /// Removes nodes everywhere: their links and placements go with them.
  /// Calendar events are not deleted here (the calendar owns them; the next
  /// sync would bring them back): see [deletable].
  Change deleteNodes(Set<String> ids) {
    ids = deletable(ids);
    return _delete(ids);
  }

  /// The Standing Order: [ids] get sequence 1, 2, 3… (only those that change
  /// are written).
  Change reorder(List<String> ids, {String label = 'Reorder'}) => updateNodes([
    for (var i = 0; i < ids.length; i++)
      if (data.nodes[ids[i]] case final n? when n.sequence != i + 1.0) n.copyWith(sequence: i + 1.0),
  ], label: label);

  /// Pins [ids] to the USO's Pinboard, after what is pinned already.
  Change pin(List<String> ids) {
    var top = data.nodes.values.fold<double>(0, (m, n) => n.pin != null && n.pin! > m ? n.pin! : m);
    return updateNodes([
      for (final id in ids)
        // The Standing Order shows no Sessions, its Pinboard neither.
        if (data.nodes[id] case final n? when n.pin == null && n.kind != NodeKind.session) n.copyWith(pin: ++top),
    ], label: 'Pin');
  }

  Change unpin(List<String> ids) => updateNodes([
    for (final id in ids)
      if (data.nodes[id] case final n? when n.pin != null) n.copyWith(pin: null),
  ], label: 'Unpin');

  /// The Pinboard in this order.
  Change reorderPins(List<String> ids) => updateNodes([
    for (var i = 0; i < ids.length; i++)
      if (data.nodes[ids[i]] case final n? when n.pin != i + 1.0) n.copyWith(pin: i + 1.0),
  ], label: 'Reorder pinboard');

  /// Removes nodes everywhere, calendar events included: for a caller that
  /// deletes those events in Google Calendar in the same change.
  Change deleteNodesAndEvents(Set<String> ids) => _delete({for (final id in ids) if (data.nodes[id] != null) id});

  /// [ids] without the calendar's events.
  Set<String> deletable(Set<String> ids) => {for (final id in ids) if (data.nodes[id]?.isFromCalendar != true) id};

  Change _delete(Set<String> ids) => Change(ids.length == 1 ? 'Delete' : 'Delete ${ids.length}', [
    for (final l in data.links.values)
      if (ids.contains(l.from) || ids.contains(l.to)) _link(l, null),
    for (final p in data.placements.values)
      if (ids.contains(p.nodeId)) _placement(p, null),
    for (final id in ids)
      if (data.processing[id] case final i?) _processing(i, null),
    for (final id in ids)
      if (data.nodes[id] != null) _node(data.nodes[id], null),
  ]);

  /// Removes nodes from one canvas only.
  Change unplace(String canvasId, Set<String> ids) => Change('Remove from canvas', [
    for (final id in ids)
      if (data.placements[placementId(canvasId, id)] case final p?) _placement(p, null),
  ]);

  /// Links [from] → [to], unless such a link already exists or it would link a node to itself.
  (Change, String?) createLink(String from, String to, {LinkKind? kind}) {
    final a = data.nodes[from], b = data.nodes[to];
    if (a == null || b == null || from == to) return (const Change('Link', []), null);
    if (data.links.values.any((l) => l.from == from && l.to == to)) return (const Change('Link', []), null);
    final link = PlanLink(
      id: newId(PlanCollections.links),
      from: from,
      to: to,
      kind: kind ?? inferLinkKind(a.kind, b.kind),
      createdAt: _clock(),
    );
    return (Change('Link', [_link(null, link)]), link.id);
  }

  Change updateLinks(Iterable<PlanLink> links, {String label = 'Edit link'}) => Change(label, [
    for (final l in links)
      if (data.links[l.id] != null && data.links[l.id] != l) _link(data.links[l.id], l),
  ]);

  Change resolve(String linkId, BranchOutcome outcome) =>
      updateLinks(resolveBranch(data.links, linkId, outcome), label: outcome == BranchOutcome.taken ? 'Take branch' : 'Branch outcome');

  Change deleteLinks(Set<String> ids) => Change('Delete link', [
    for (final id in ids)
      if (data.links[id] != null) _link(data.links[id], null),
  ]);

  /// Copies nodes (the links among them, and what they hang from) onto [canvasId], offset by
  /// ([dx], [dy]) from their placements there. Returns the new ids.
  (Change, Set<String>) duplicate(Set<String> ids, String canvasId, {double dx = 32, double dy = 32}) {
    final now = _clock();
    final map = <String, String>{};
    final writes = <DocWrite>[];
    for (final id in ids) {
      final n = data.nodes[id];
      if (n == null) continue;
      // A copy of a calendar event is the operator's own event, not the calendar's.
      final copy = _noEvent(n).copyWith(
        id: newId(PlanCollections.nodes), createdAt: now, status: NodeStatus.planned, outcome: null, calendarId: null,
      );
      map[id] = copy.id;
      writes.add(_node(null, copy));
      final p = data.placements[placementId(canvasId, id)];
      if (p != null) {
        writes.add(_placement(null, p.copyWith(nodeId: copy.id, x: p.x + dx, y: p.y + dy)));
      }
    }
    for (final l in data.links.values) {
      if (map.containsKey(l.from) && map.containsKey(l.to)) {
        writes.add(_link(null, l.copyWith(id: newId(PlanCollections.links), from: map[l.from]!, to: map[l.to]!, createdAt: now)));
      } else if (map.containsKey(l.to) && l.kind == LinkKind.breakdown && data.nodes[l.from] != null && Cascade.fits(data.nodes[l.from]!.kind, data.nodes[l.to]!.kind)) {
        // The copy belongs where the original does.
        writes.add(_link(null, l.copyWith(id: newId(PlanCollections.links), to: map[l.to]!, createdAt: now)));
      }
    }
    return (Change('Duplicate', writes), map.values.toSet());
  }

  (Change, String) createCanvas(String name, CanvasKind kind, {double viewX = 0, double viewY = 0, double pxPerHour = 60}) {
    final order = data.canvases.values.fold<double>(0, (m, c) => c.order > m ? c.order : m) + 1;
    final canvas = PlanCanvas(
      id: newId(PlanCollections.canvases),
      name: name,
      kind: kind,
      order: order,
      viewX: viewX,
      viewY: viewY,
      pxPerHour: pxPerHour,
      createdAt: _clock(),
    );
    return (Change('New canvas', [_canvas(null, canvas)]), canvas.id);
  }

  Change updateCanvas(PlanCanvas canvas, {String label = 'Edit canvas'}) =>
      Change(label, [if (data.canvases[canvas.id] != canvas) _canvas(data.canvases[canvas.id], canvas)]);

  /// A canvas and its placements; the nodes stay in the plan.
  Change deleteCanvas(String id) => Change('Delete canvas', [
    for (final p in data.placements.values)
      if (p.canvasId == id) _placement(p, null),
    if (data.canvases[id] != null) _canvas(data.canvases[id], null),
  ]);
}
