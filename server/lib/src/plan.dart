import 'dart:math';

import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart' hide Placement;

import 'reminder_store.dart';

/// The operator's plan (the TUCSON app's canvases) for the agent: the same
/// models, analysis and edits as the app (`plan_core`), read and written in
/// the platform Firestore with IAM. TUCSON edits it on its own judgement;
/// every edit is one atomic [Change] logged as an [AgentChange] in
/// `tucson_plan_changes`, so the operator (or TUCSON) can see and revert it.
class PlanStore {
  PlanStore(this.db, {DateTime Function()? clock, Random? random, this.dry = false})
    : _clock = clock ?? DateTime.now,
      _random = random ?? Random.secure();

  final Firestore db;

  /// Edits are checked, not written (a proposal's).
  final bool dry;
  final DateTime Function() _clock;
  final Random _random;

  static const _alphabet = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';

  /// A Firestore-style document id.
  String newId([String _ = '']) =>
      String.fromCharCodes(List.generate(20, (_) => _alphabet.codeUnitAt(_random.nextInt(_alphabet.length))));

  Future<PlanData> load() async {
    final (nodes, links, canvases, placements, processing, answers, rollouts, contexts, settings) = await (
      db.list(PlanCollections.nodes, max: 5000),
      db.list(PlanCollections.links, max: 10000),
      db.list(PlanCollections.canvases, max: 200),
      db.list(PlanCollections.placements, max: 20000),
      db.list(PlanCollections.processing, max: 5000),
      db.list(PlanCollections.answers, max: 5000),
      db.list(PlanCollections.rollouts, max: 500),
      db.list(PlanCollections.contexts, max: 500),
      db.list(PlanCollections.settings, max: 100),
    ).wait;
    final data = PlanData(
      nodes: {for (final d in nodes) d.id: PlanNode.fromFields(d.id, d.data)},
      links: {for (final d in links) d.id: PlanLink.fromFields(d.id, d.data)},
      canvases: {for (final d in canvases) d.id: PlanCanvas.fromFields(d.id, d.data)},
      placements: {for (final d in placements) d.id: Placement.fromFields(d.data)},
      processing: {for (final d in processing) d.id: ProcessingItem.fromFields(d.id, d.data)},
      answers: {for (final d in answers) if (PlanAnswer.fromFields(d.data) case final a) a.key: a},
      rollouts: {for (final d in rollouts) d.id: Rollout.fromFields(d.id, d.data)},
      contexts: {for (final d in contexts) if (d.id != ContextSettings.docId) d.id: LetrContext.fromFields(d.id, d.data)},
      contextSettings: ContextSettings.fromFields(contexts.where((d) => d.id == ContextSettings.docId).firstOrNull?.data ?? const {}),
      threads: ThreadSettings.fromFields(settings.where((d) => d.id == ThreadSettings.docId).firstOrNull?.data ?? const {}),
    );
    _read[data] = {
      for (final docs in [nodes, links, canvases, placements, processing, answers, rollouts, contexts, settings])
        for (final d in docs) d.path: d.updateTime,
    };
    return data;
  }

  /// When each document of a loaded plan was last written.
  final _read = Expando<Map<String, String?>>();

  PlanEdits _edits(PlanData data) => PlanEdits(data, newId, clock: () => _clock().toUtc());

  String _name(String path) => 'projects/${db.rest.project}/databases/${db.database}/documents/$path';

  /// Writes [change] and its log entry in one commit. Returns the log id.
  /// With [base] (a plan from [load] the change was made from), nothing is
  /// written when a document it touches was edited since
  /// ([PreconditionFailed]).
  /// What a plan may never hold is refused ([PlanRules], [CascadeError]); with
  /// [on] (the plan it edits), what the cascade does not allow too.
  Future<String?> apply(Change change, {required String summary, String reason = '', PlanData? base, PlanData? on, bool undo = false}) async {
    if (change.isEmpty) return null;
    if (PlanRules.refusal(on ?? PlanData(), change, undo: undo) case final why?) throw CascadeError(why);
    if (change.writes.length > 400) {
      throw FormatException('too much in one change (${change.writes.length} writes); split it');
    }
    if (dry) return null;
    // An undo writes a state from before: of this model all the same.
    change = Change(change.label, [
      for (final w in change.writes)
        w.collection == PlanCollections.nodes && w.after != null ? DocWrite(w.collection, w.id, before: w.before, after: {...w.after!, 'model': PlanNode.model}) : w,
    ]);
    // The next reminder of each node written (DECISIONS.md 11/12/26).
    change = (await ReminderStore(db).settings()).stamp(change, _clock());
    final id = newId();
    final entry = AgentChange(id: id, summary: summary, reason: reason, at: _clock().toUtc(), change: change);
    final read = base == null ? null : _read[base];
    await db.commit([
      for (final w in change.writes)
        {
          if (w.after == null)
            'delete': _name(w.path)
          else
            // Replace the document: every field before or after is in the mask.
            ...db.updateWrite(w.path, w.after!, mask: {...?w.before?.keys, ...w.after!.keys}.toList()),
          if (read != null) 'currentDocument': read[w.path] == null ? {'exists': false} : {'updateTime': read[w.path]},
        },
      db.updateWrite('${PlanCollections.changes}/$id', entry.toFields()),
    ]);
    return id;
  }

  // ───────────────────────────── reading ─────────────────────────────

  static String? _iso(DateTime? t) => t?.toUtc().toIso8601String();

  Map<String, Object?> _node(PlanNode n, PlanData data, PlanAnalysis a, {bool notes = true}) => {
    'id': n.id,
    'kind': n.kind.name,
    if (n.kind == NodeKind.deliverable) 'form': (n.form ?? DeliverableForm.deliverable).name,
    'title': n.title,
    'status': n.status.name,
    if (n.priority > 0) 'priority': n.priority,
    'startAt': ?_iso(n.startAt),
    'endAt': ?_iso(n.endAt),
    'dueAt': ?_iso(n.dueAt),
    if (n.isFromCalendar) 'fromCalendar': n.calendarId,
    'executor': ?n.executor,
    'soc': ?n.soc,
    'software': ?n.software,
    if (n.outcome case final o?) 'outcome': {'result': o.result.name, 'text': o.text, if (o.refs.isNotEmpty) 'refs': o.refs, 'by': o.by, 'at': ?_iso(o.at)},
    'hint': ?Cascade.spanHint(n),
    'area': ?n.area,
    'sequence': ?n.sequence,
    'recurrence': ?n.recurrence,
    if (n.pin != null) 'pinned': true,
    'estMinutes': ?n.estMinutes,
    'objectives': ?n.objectives,
    if (n.context != null && !n.context!.isEmpty) 'context': n.context!.toFields(),
    if (n.reminders != null) 'reminders': [for (final r in n.reminders!) r.short],
    if (n.googleReminders != null) 'googleReminders': [for (final m in n.googleReminders!) Reminder(minutes: m).short],
    if (n.rollouts.isNotEmpty) 'rollouts': [for (final r in n.rollouts) ?data.rollouts[r]?.name],
    if (notes && n.notes.isNotEmpty) 'notes': n.notes.length > 600 ? '${n.notes.substring(0, 600)}…' : n.notes,
    'flags': [
      if (a.offPath.contains(n.id)) 'offPlan',
      if (a.possible.contains(n.id)) 'possible' else if (a.contingent.contains(n.id)) 'contingent',
      if (a.isBlocked(n.id)) 'blocked',
      if (a.overdue.contains(n.id)) 'overdue',
      if (a.slipped.contains(n.id)) 'slipped',
      if (a.openDecisions.contains(n.id)) 'openDecision',
    ],
    if (a.isBlocked(n.id)) 'blockedBy': [for (final b in a.blockedBy[n.id]!) data.nodes[b]?.title ?? b],
    if (a.progress[n.id] case final p? when p.total > 0) 'progress': '${p.done}/${p.total}',
    'on': [
      for (final c in data.orderedCanvases)
        if (data.placements.containsKey(placementId(c.id, n.id))) c.name,
    ],
  };

  /// The plan, interpreted. Mirrored calendar events (most of the plan's
  /// nodes) are left out unless [includeEvents]: then those overlapping
  /// [from]–[to] (default the next 7 days) are in. Either way `events` gives
  /// their count and the next 48 hours. Long results come in pages of
  /// [limit] nodes; pass `nextCursor` back as [cursor] for the next. Counts,
  /// open decisions, next actions and the events summary are on the first
  /// page only.
  Future<Map<String, Object?>> overview({
    String? canvas,
    bool includeClosed = false,
    bool includeEvents = false,
    DateTime? from,
    DateTime? to,
    int limit = 150,
    String? cursor,
  }) async {
    final data = await load();
    final now = _clock();
    final a = PlanAnalysis.of(data, now: now);
    Set<String>? only;
    if (canvas != null && canvas.isNotEmpty) {
      final c = _canvas(data, canvas);
      only = {
        for (final p in data.placementsOn(c.id)) p.nodeId,
        if (c.kind == CanvasKind.timescale && c.showAllTimed) ...data.nodes.values.where((n) => n.isTimed).map((n) => n.id),
      };
    }
    final rangeFrom = from ?? now, rangeTo = to ?? now.add(const Duration(days: 7));
    if (!rangeTo.isAfter(rangeFrom)) throw const FormatException('to must be after from');
    bool inRange(PlanNode n) {
      final s = n.startAt;
      if (s == null) return false;
      return s.isBefore(rangeTo) && (n.endAt ?? s).isAfter(rangeFrom) || (n.endAt == null && !s.isBefore(rangeFrom) && s.isBefore(rangeTo));
    }
    bool relevant(PlanNode n) => !n.isCalendarEvent || (includeEvents && inRange(n));
    final nodes = data.nodes.values
        .where((n) => (only == null || only.contains(n.id)) && (includeClosed || !n.status.isClosed) && relevant(n))
        .toList()
      ..sort((x, y) {
        final r = (x.kind.rank ?? 9).compareTo(y.kind.rank ?? 9);
        if (r != 0) return r;
        final t = (x.startAt ?? DateTime(9999)).compareTo(y.startAt ?? DateTime(9999));
        return t != 0 ? t : x.id.compareTo(y.id);
      });
    final offset = cursor == null || cursor.isEmpty ? 0 : (int.tryParse(cursor) ?? (throw const FormatException('cursor: pass nextCursor back')));
    final page = nodes.skip(offset).take(limit).toList();
    final more = offset + page.length < nodes.length;
    final ids = page.map((n) => n.id).toSet();
    final first = offset == 0;
    final events = [for (final n in data.nodes.values) if (n.isCalendarEvent && !n.status.isClosed) n];
    final soon = now.add(const Duration(hours: 48));
    return {
      'now': _iso(now),
      if (first) 'canvases': [for (final c in data.orderedCanvases) {'id': c.id, 'name': c.name, 'kind': c.kind.name}],
      if (first)
        'counts': {
          'nodes': data.nodes.length,
          'open': data.nodes.values.where((n) => !n.status.isClosed).length,
          'calendarEvents': events.length,
          'overdue': a.overdue.length,
          'openDecisions': a.openDecisions.length,
          'offPlan': a.offPath.length,
        },
      if (first)
        'events': {
          'count': events.length,
          'included': includeEvents ? {'from': _iso(rangeFrom), 'to': _iso(rangeTo)} : false,
          'next48h': [
            for (final n in (events.where((n) => n.startAt != null && (n.endAt ?? n.startAt!).isAfter(now) && n.startAt!.isBefore(soon)).toList()
              ..sort((x, y) => x.startAt!.compareTo(y.startAt!))))
              {'id': n.id, 'title': n.title, 'startAt': _iso(n.startAt), 'endAt': ?_iso(n.endAt), 'calendarId': n.calendarId},
          ],
        },
      if (first && data.rollouts.isNotEmpty)
        'rollouts': [
          for (final r in Rollouts.ordered(data))
            {'id': r.id, 'name': r.name, 'conditions': r.conditions, 'status': Rollouts(data).statusOf(r).name},
        ],
      'total': nodes.length,
      'nodes': [for (final n in page) _node(n, data, a)],
      'links': [
        for (final l in data.liveLinks)
          if (ids.contains(l.from) || ids.contains(l.to))
            {
              'id': l.id,
              'from': l.from,
              'to': l.to,
              'kind': l.kind.name,
              if (l.kind == LinkKind.branch) 'condition': l.condition,
              if (l.kind == LinkKind.branch) 'outcome': l.outcome.name,
              if (a.conflicts.contains(l.id)) 'conflict': 'scheduled out of order',
            },
      ],
      if (first) 'openDecisions': [for (final id in a.openDecisions) _decision(id, data)],
      if (first) 'nextActions': [for (final n in a.nextActions(data).where((n) => !n.isCalendarEvent).take(15)) _node(n, data, a, notes: false)],
      if (more) 'nextCursor': '${offset + page.length}',
    };
  }

  Map<String, Object?> _decision(String id, PlanData data) => {
    'nodeId': id,
    'title': data.nodes[id]?.title,
    'branches': [
      for (final l in data.liveLinks)
        if (l.from == id && l.kind == LinkKind.branch)
          {'linkId': l.id, 'condition': l.condition, 'outcome': l.outcome.name, 'leadsTo': data.nodes[l.to]?.title},
    ],
  };

  Future<List<Map<String, Object?>>> nextActions({int limit = 20}) async {
    final data = await load();
    final a = PlanAnalysis.of(data, now: _clock());
    return [for (final n in a.nextActions(data).take(limit)) _node(n, data, a, notes: false)];
  }

  // ───────────────────────────── helpers ─────────────────────────────

  static PlanCanvas _canvas(PlanData data, String ref) =>
      data.canvases.values.where((c) => c.id == ref || c.name.toLowerCase() == ref.toLowerCase()).firstOrNull ??
      (throw FormatException('No canvas "$ref"'));

  /// The canvas new nodes go on when none is named: the first Flow canvas.
  static PlanCanvas? _defaultCanvas(PlanData data) =>
      data.orderedCanvases.where((c) => c.kind == CanvasKind.flow).firstOrNull;

  static PlanNode _nodeOf(PlanData data, String id) => data.nodes[id] ?? (throw FormatException('No node $id'));

  static PlanLink _linkOf(PlanData data, String id) => data.links[id] ?? (throw FormatException('No link $id'));

  static T _enum<T extends Enum>(List<T> values, Object? v, String what) =>
      values.where((x) => x.name == v).firstOrNull ??
      (throw FormatException('$what must be one of ${values.map((x) => x.name).join(', ')}'));

  static DateTime? _when(Map<String, Object?> a, String key) {
    final v = a[key];
    if (v == null) return null;
    final t = DateTime.tryParse('$v');
    if (t == null) throw FormatException('$key is not an ISO 8601 time');
    return t.toUtc();
  }

  /// The planning fields (USO and Sessions) an argument map sets; `clear`
  /// handled by the caller.
  static PlanNode _planning(PlanNode n, Map<String, Object?> a) {
    if (a['area'] case final String v) n = n.copyWith(area: v.trim().isEmpty ? null : v.trim().toLowerCase());
    if (a['executor'] case final String v) {
      final to = v.trim().isEmpty || v.trim() == 'none' ? null : v.trim().toLowerCase();
      if (to != null && !Executors.all.contains(to)) throw FormatException('executor: ${Executors.all.join(' | ')} | none');
      n = n.copyWith(executor: to);
    }
    if (a['form'] case final String v) {
      final form = DeliverableForm.parse(v) ?? (throw const FormatException('form: deliverable | feature | deadline'));
      if (n.kind != NodeKind.deliverable) throw const FormatException('only a deliverable has a form');
      n = n.copyWith(form: form);
    }
    if (a['soc'] case final String v) {
      if (v.trim().isNotEmpty && !Refs.isSoc(v.trim())) throw const FormatException('soc: a reference to a SOC block, soc:<block id>');
      n = n.copyWith(soc: v.trim().isEmpty ? null : v.trim());
    }
    if (a['software'] case final bool v) n = n.copyWith(software: v);
    if (a['sequence'] case final num v) n = n.copyWith(sequence: v.toDouble());
    if (a['recurrence'] case final String v) n = n.copyWith(recurrence: Recurrence.normalize(v));
    if (a['estMinutes'] case final num v) {
      if (v <= 0 || v > 24 * 60) throw const FormatException('estMinutes must be 1-1440');
      n = n.copyWith(estMinutes: v.toInt());
    }
    if (a['objectives'] case final String v) n = n.copyWith(objectives: v.trim().isEmpty ? null : v.trim());
    if (a['reminders'] case final List v) n = n.copyWith(reminders: Reminder.parseList(v));
    if (a['context'] case final Map v) {
      final c = WorkContext.fromFields(v.cast<String, Object?>());
      if (c.energyTier != null && (c.energyTier! < 1 || c.energyTier! > 4)) throw const FormatException('context.energyTier is 1-4');
      n = n.copyWith(context: c.isEmpty ? null : c);
    }
    return n;
  }

  /// Rollouts by id or name (empty: Default).
  static List<String> _rollouts(PlanData data, Object? v) => [
    for (final x in v is List ? v : const [])
      (data.rollouts['$x'] ?? data.rollouts.values.where((r) => r.name.toLowerCase() == '$x'.toLowerCase()).firstOrNull ??
              (throw FormatException('No Rollout "$x"')))
          .id,
  ];

  /// A placement on a Flow canvas, or on a Timescale (x = its time).
  Placement _place(PlanData data, PlanCanvas canvas, PlanNode node, {double? x, double? y, String? parentId}) {
    if (canvas.kind == CanvasKind.timescale) {
      final t = node.startAt ?? _clock();
      final taken = data.placementsOn(canvas.id).map((p) => p.y);
      return Placement(
        canvasId: canvas.id,
        nodeId: node.id,
        x: x ?? t.millisecondsSinceEpoch.toDouble(),
        y: y ?? (taken.isEmpty ? 0 : taken.reduce(max) + 48),
      );
    }
    final at = autoPosition(data, canvas.id, parentId: parentId);
    return Placement(canvasId: canvas.id, nodeId: node.id, x: x ?? at.x, y: y ?? at.y);
  }

  // ───────────────────────────── USO ─────────────────────────────

  /// The Unified Standing Order, computed from the plan ([Uso]).
  Future<Map<String, Object?>> uso({int horizonDays = 21}) async {
    final data = await load();
    final now = _clock();
    final a = PlanAnalysis.of(data, now: now);
    return {
      'now': _iso(now),
      'horizonDays': horizonDays,
      ...Uso.of(data, now: now, horizon: Duration(days: horizonDays), analysis: a).toJson(),
    };
  }

  Future<Map<String, Object?>> usoPin(List<String> ids, {required bool pin, String reason = ''}) async {
    final data = await load();
    for (final id in ids) {
      _nodeOf(data, id);
    }
    final change = pin ? _edits(data).pin(ids) : _edits(data).unpin(ids);
    if (change.isEmpty) return {'changeId': null, 'changed': 0};
    final id = await apply(change, on: data, summary: '${pin ? 'Pinned' : 'Unpinned'} ${change.writes.length} on the USO', reason: reason);
    return {'changeId': id, 'changed': change.writes.length};
  }

  /// [ids] in this order: the Pinboard's when [pinboard], else their
  /// sequence (one project's or area's work, or the projects themselves).
  Future<Map<String, Object?>> usoReorder(List<String> ids, {bool pinboard = false, String reason = ''}) async {
    final data = await load();
    for (final id in ids) {
      final n = _nodeOf(data, id);
      if (pinboard && n.pin == null) throw FormatException('$id is not pinned');
    }
    if (ids.toSet().length != ids.length) throw const FormatException('an id is repeated');
    final e = _edits(data);
    final change = pinboard ? e.reorderPins(ids) : e.reorder(ids, label: 'Reorder USO');
    if (change.isEmpty) return {'changeId': null, 'changed': 0};
    final id = await apply(change, on: data, summary: 'Reordered ${pinboard ? 'the Pinboard' : 'the USO'} (${ids.length})', reason: reason);
    return {'changeId': id, 'changed': change.writes.length};
  }

  /// How the threads are merged, named and ordered: [threads] are his first
  /// ones, in this order; the rest follow by themselves.
  Future<Map<String, Object?>> usoThreads(List<Object?> threads, {String reason = ''}) async {
    final data = await load();
    final next = ThreadSettings.fromFields({'threads': threads});
    if (next.threads.length != threads.length) throw const FormatException('threads: [{name, members: [project:<id> | area:<area>]}]');
    if (next.problem case final p?) throw FormatException(p);
    for (final t in next.threads) {
      for (final m in t.members) {
        if (m.startsWith('project:') && data.nodes[m.substring(8)]?.kind != NodeKind.project) throw FormatException('no project ${m.substring(8)}');
      }
    }
    final id = await apply(_edits(data).saveThreads(next), on: data, summary: 'Threads of the Standing Order', reason: reason);
    return {'changeId': id, 'threads': [for (final t in Uso.of(data.after(_edits(data).saveThreads(next)), now: _clock()).threads) {'id': t.id, 'name': t.name, 'members': t.members, if (t.hidden) 'hidden': true}]};
  }

  /// Sessions without a time for [taskIds]: one each, or several smaller ones
  /// for a longer Task ([PlanEdits.addSessions]).
  Future<Map<String, Object?>> addSessions(List<String> taskIds, {int? minutes, String reason = ''}) async {
    if (minutes != null && (minutes <= 0 || minutes > 24 * 60)) throw const FormatException('minutes must be 1-1440');
    var data = await load();
    final base = data;
    final steps = <Change>[];
    final had = <String>[];
    for (final id in taskIds) {
      final t = _nodeOf(data, id);
      if (t.kind != NodeKind.task) throw FormatException('"${t.title}" is a ${t.label}: only a Task has Sessions');
      final c = _edits(data).addSessions(id, minutes: minutes);
      c.isEmpty ? had.add(id) : steps.add(c);
      data = data.after(c);
    }
    final change = Change.join('Sessions', steps);
    final changeId = await apply(change, on: base, summary: 'Sessions for ${_titles(base, taskIds)}', reason: reason);
    return {
      'changeId': changeId,
      'sessions': [
        for (final w in change.writes)
          if (w.collection == PlanCollections.nodes)
            if (data.nodes[w.id] case final s?) {'id': s.id, 'title': s.title, 'estMinutes': s.estMinutes, 'executor': ?s.executor},
      ],
      if (had.isNotEmpty) 'haveSessions': had,
    };
  }

  /// What waits for a time ([SchedulingQueue]).
  Future<List<Map<String, Object?>>> queue() async {
    final data = await load();
    return [
      for (final q in SchedulingQueue.of(data, now: _clock()))
        {'id': q.node.id, 'kind': q.node.kind.name, 'title': q.node.title, 'estMinutes': ?q.node.estMinutes, 'executor': ?q.node.executor,
          if (q.detail.isNotEmpty) 'detail': q.detail, 'suggestion': ?q.suggestion?.toFields()},
    ];
  }

  /// Frontloading (Planning Protocol 3): for each task, what TUCSON worked
  /// out (its objectives, context, estimate; Sessions linked to it
  /// and to any other tasks they serve), applied as one change.
  Future<Map<String, Object?>> frontload(List<Map<String, Object?>> items, {String reason = ''}) async {
    if (items.isEmpty) throw const FormatException('items is empty');
    final data = await load();
    final now = _clock().toUtc();
    final canvas = _defaultCanvas(data);
    final writes = <DocWrite>[];
    final made = <String, List<String>>{};
    var working = data;
    String add(PlanNode n, List<String> parents) {
      writes.add(DocWrite(PlanCollections.nodes, n.id, after: n.toFields()));
      for (final p in parents) {
        final l = PlanLink(id: newId(), from: p, to: n.id, kind: LinkKind.breakdown, createdAt: now, updatedAt: now);
        writes.add(DocWrite(PlanCollections.links, l.id, after: l.toFields()));
      }
      working = PlanData(nodes: {...working.nodes, n.id: n}, links: working.links, canvases: working.canvases, placements: working.placements);
      if (canvas != null) {
        final pl = _place(working, canvas, n, parentId: parents.firstOrNull);
        writes.add(DocWrite(PlanCollections.placements, pl.id, after: pl.toFields()));
        working = PlanData(nodes: working.nodes, links: working.links, canvases: working.canvases, placements: {...working.placements, pl.id: pl});
      }
      return n.id;
    }

    PlanNode fresh(NodeKind kind, Map<String, Object?> m) {
      final title = '${m['title'] ?? ''}'.trim();
      if (title.isEmpty) throw FormatException('a ${kind.name} needs a title');
      return _planning(
          PlanNode(id: newId(), kind: kind, title: title, notes: '${m['notes'] ?? ''}', createdAt: now, updatedAt: now), m);
    }

    for (var item in items) {
      final taskId = '${item['taskId'] ?? ''}';
      final task = _nodeOf(data, taskId);
      if (task.kind != NodeKind.task) throw FormatException('$taskId is a ${task.label}, not a Task');
      if (item['subtasks'] != null) throw const FormatException('there are no subtasks: make more Tasks, or Sessions of this one');
      final executor = item['executor'] ?? _edits(data).executorUnder(taskId) ?? 'none';
      item = {...item}..remove('executor');
      final updated = _planning(task, item).copyWith(updatedAt: now);
      if (updated != task.copyWith(updatedAt: now)) {
        writes.add(DocWrite(PlanCollections.nodes, task.id, before: task.toFields(), after: updated.toFields()));
      }
      final ids = made[taskId] = [];
      for (final se in (item['sessions'] as List? ?? const []).cast<Map>()) {
        final m = {'executor': executor, ...se.cast<String, Object?>()};
        if (m['estMinutes'] == null) throw const FormatException('a Session needs estMinutes');
        final serves = [taskId, for (final t in (m['tasks'] as List? ?? const [])) if ('$t' != taskId) '$t'];
        for (final t in serves) {
          if (_nodeOf(data, t).kind != NodeKind.task) throw FormatException('$t is not a Task');
        }
        // Date-agnostic: no start or end.
        ids.add(add(fresh(NodeKind.session, m), serves));
      }
    }
    final change = Change('Frontload', writes);
    final titles = [for (final i in items) data.nodes['${i['taskId']}']!.title];
    final changeId = await apply(change, on: data, summary: 'Frontloaded ${titles.map((t) => '"$t"').join(', ')}', reason: reason);
    return {'changeId': changeId, 'created': made, 'writes': writes.length};
  }

  // ───────────────────────────── nodes ─────────────────────────────

  Future<Map<String, Object?>> createNode(Map<String, Object?> a) async {
    final data = await load();
    final kind = _enum(NodeKind.values, a['kind'] ?? 'task', 'kind');
    final title = '${a['title'] ?? ''}'.trim();
    if (title.isEmpty) throw const FormatException('title is required');
    final parentId = a['parentId'] as String?;
    if (parentId != null) _nodeOf(data, parentId);
    final canvasRef = a['canvas'] as String?;
    final canvas = canvasRef != null ? _canvas(data, canvasRef) : _defaultCanvas(data);
    final now = _clock().toUtc();
    final base = PlanNode(
      id: newId(),
      kind: kind,
      title: title,
      notes: '${a['notes'] ?? ''}',
      status: a['status'] == null ? NodeStatus.planned : _enum(NodeStatus.values, a['status'], 'status'),
      priority: ((a['priority'] as num?)?.toInt() ?? 0).clamp(0, 3),
      startAt: _when(a, 'startAt'),
      endAt: kind.isPoint ? null : _when(a, 'endAt'),
      dueAt: _when(a, 'dueAt'),
      createdAt: now,
      updatedAt: now,
    );
    // A Session of software work is Ironforge's, unless it says otherwise or
    // has a time of his.
    if (parentId != null && kind == NodeKind.session && a['executor'] == null && a['startAt'] == null && const {null, 'breakdown'}.contains(a['linkKind'])) {
      a = {...a, 'executor': _edits(data).executorUnder(parentId) ?? 'none'};
    }
    final node = _planning(base.copyWith(rollouts: _rollouts(data, a['rollouts']), calendarId: a['rollouts'] is List && kind.canHoldEvent ? a['calendarId'] as String? : null), a);
    if (parentId == null && Cascade.needsParent(node)) throw CascadeError(_needsParent(data, node));
    final writes = <DocWrite>[DocWrite(PlanCollections.nodes, node.id, after: node.toFields())];
    if (canvas != null) {
      final p = _place(data, canvas, node,
          x: (a['x'] as num?)?.toDouble(), y: (a['y'] as num?)?.toDouble(), parentId: parentId);
      writes.add(DocWrite(PlanCollections.placements, p.id, after: p.toFields()));
    }
    String? linkId;
    if (parentId != null) {
      final parent = data.nodes[parentId]!;
      final lk = a['linkKind'] == null ? inferLinkKind(parent.kind, kind) : _enum(LinkKind.values, a['linkKind'], 'linkKind');
      final link = PlanLink(
        id: linkId = newId(),
        from: parentId,
        to: node.id,
        kind: lk,
        condition: '${a['condition'] ?? ''}',
        createdAt: now,
        updatedAt: now,
      );
      writes.add(DocWrite(PlanCollections.links, link.id, after: link.toFields()));
    }
    final change = Change('Add ${kind.label.toLowerCase()}', writes);
    final id = await apply(change, on: data, summary: 'Added ${kind.name} "$title"', reason: '${a['reason'] ?? ''}');
    return {'changeId': id, 'nodeId': node.id, 'linkId': ?linkId, 'canvas': canvas?.name};
  }

  /// Which parent to give, with the open ones there are.
  static String _needsParent(PlanData data, PlanNode n) {
    final wanted = Cascade.parentsOf(n.kind);
    final open = [for (final p in data.nodes.values) if (wanted.contains(p.kind) && !p.status.isClosed) p];
    return '${Cascade.rule(n.kind)}: give its parentId'
        '${n.kind == NodeKind.task ? ', or an area (${Areas.all.skip(1).join(', ')}) for work outside projects' : ''}. '
        '${open.isEmpty ? 'There is none yet: make it first' : 'Open ones: ${open.take(12).map((p) => '${p.kind.name} "${p.title}" (${p.id})').join(', ')}${open.length > 12 ? ', …' : ''}'}.';
  }

  /// Changes any field of a node, its kind and its parent too. What is in Google Calendar keeps the
  /// calendar's title and times (those change through calendar_propose).
  Future<Map<String, Object?>> updateNode(String id, Map<String, Object?> a) async {
    final data = await load();
    final node = _nodeOf(data, id);
    var n = node;
    if (a['kind'] != null) n = n.copyWith(kind: _enum(NodeKind.values, a['kind'], 'kind'));
    if (a['status'] != null) n = n.copyWith(status: _enum(NodeStatus.values, a['status'], 'status'));
    if (a['title'] case final String t when t.trim().isNotEmpty) n = n.copyWith(title: t.trim());
    if (a['priority'] case final num p) n = n.copyWith(priority: p.toInt().clamp(0, 3));
    if (a['notes'] case final String s) n = n.copyWith(notes: s);
    if (a['rollouts'] is List) n = n.copyWith(rollouts: _rollouts(data, a['rollouts']));
    if (a['startAt'] != null) n = n.copyWith(startAt: _when(a, 'startAt'));
    if (a['endAt'] != null) n = n.copyWith(endAt: _when(a, 'endAt'));
    if (a['dueAt'] != null) n = n.copyWith(dueAt: _when(a, 'dueAt'));
    n = _planning(n, a);
    for (final key in [for (final c in (a['clear'] as List? ?? const [])) '$c']) {
      n = switch (key) {
        'startAt' => n.copyWith(startAt: null, endAt: null),
        'endAt' => n.copyWith(endAt: null),
        'dueAt' => n.copyWith(dueAt: null),
        'area' => n.copyWith(area: null),
        'sequence' => n.copyWith(sequence: null),
        'recurrence' => n.copyWith(recurrence: null),
        'estMinutes' => n.copyWith(estMinutes: null),
        'objectives' => n.copyWith(objectives: null),
        'context' => n.copyWith(context: null),
        'reminders' => n.copyWith(reminders: null),
        'soc' => n.copyWith(soc: null),
        'software' => n.copyWith(software: null),
        'outcome' => n.copyWith(outcome: null),
        _ => throw const FormatException('clear takes startAt, endAt, dueAt, area, sequence, recurrence, estMinutes, objectives, context, reminders, soc, software, outcome'),
      };
    }
    if (a['outcome'] case final Map o) {
      final said = SessionOutcome.parse(o) ?? (throw const FormatException('outcome: {result: done | partly | failed | blocked, text, refs}'));
      if (n.kind != NodeKind.session) throw const FormatException('only a session has an outcome');
      // Its own words are no news to TUCSON.
      n = n.copyWith(outcome: said.copyWith(by: 'tucson', at: _clock().toUtc(), asked: true), status: said.result == OutcomeResult.done && a['status'] == null ? NodeStatus.done : n.status);
    }
    if (n.kind.isPoint && !n.isFromCalendar) n = n.copyWith(endAt: null);
    if (node.isFromCalendar) {
      if (n.title != node.title || n.startAt != node.startAt || n.endAt != node.endAt) {
        throw FormatException('it is in Google Calendar (calendar ${node.calendarId}, event ${node.eventId}): change its title and times with calendar_propose');
      }
      if (n.isAgentWork) throw const FormatException('it is in his Google Calendar: delete that event with calendar_propose first, then give it to Ironforge');
    }
    final parentId = a['parentId'] as String?;
    if (parentId != null && n.kind == node.kind) {
      final p = _nodeOf(data, parentId);
      if (Cascade.refuse(p.kind, n.kind) case final why?) throw CascadeError(why);
    }
    // A new kind first (breakdown links it may not have go), then the rest.
    final steps = <Change>[];
    var next = data;
    void step(Change c) {
      steps.add(c);
      next = next.after(c);
    }

    if (n.kind != node.kind) {
      step(_edits(data).convert({id}, n.kind, parentId: parentId));
      // A time makes it a Session of a new Task ([PlanEdits.convert]).
      final as = next.nodes[id]!;
      n = n.copyWith(kind: as.kind, endAt: as.kind.isPoint && !as.isFromCalendar ? null : n.endAt, executor: as.kind == NodeKind.session ? n.executor : null,
          outcome: as.kind == NodeKind.session ? n.outcome : null, form: as.kind == NodeKind.deliverable ? n.form : null);
    }
    step(_edits(next).updateNodes([n]));
    if (parentId != null && n.kind == node.kind) step(_edits(next).setParent({id}, parentId));
    final change = Change.join('Edit', steps);
    if (change.isEmpty) throw const FormatException('nothing to change');
    final changeId = await apply(change, on: data, summary: 'Edited "${n.title}"', reason: '${a['reason'] ?? ''}');
    return {'changeId': changeId, ..._node(n, next, PlanAnalysis.of(next, now: _clock()))};
  }

  Future<Map<String, Object?>> deleteNodes(List<String> ids, {String reason = ''}) async {
    final data = await load();
    for (final id in ids) {
      final n = _nodeOf(data, id);
      if (n.isFromCalendar && n.status != NodeStatus.dropped) {
        throw FormatException('"${n.title}" is in Google Calendar (calendar ${n.calendarId}, event ${n.eventId}): delete that event with calendar_propose first');
      }
    }
    final change = _edits(data).deleteNodes(ids.toSet());
    final titles = [for (final id in ids) data.nodes[id]!.title];
    final changeId = await apply(change, on: data, summary: 'Deleted ${titles.map((t) => '"$t"').join(', ')}', reason: reason);
    return {'changeId': changeId, 'deleted': titles, 'writes': change.writes.length};
  }

  // ───────────────────────────── links ─────────────────────────────

  Future<Map<String, Object?>> createLink(Map<String, Object?> a) async {
    final data = await load();
    final from = _nodeOf(data, '${a['from']}'), to = _nodeOf(data, '${a['to']}');
    final kind = a['kind'] == null ? null : _enum(LinkKind.values, a['kind'], 'kind');
    var (change, linkId) = _edits(data).createLink(from.id, to.id, kind: kind);
    if (linkId == null) throw const FormatException('those nodes are already linked that way (or are the same node)');
    if (a['condition'] case final String c when c.isNotEmpty) {
      final w = change.writes.single;
      change = Change(change.label, [DocWrite(w.collection, w.id, after: {...w.after!, 'condition': c})]);
    }
    final changeId = await apply(change, on: data, summary: 'Linked "${from.title}" → "${to.title}"', reason: '${a['reason'] ?? ''}');
    return {'changeId': changeId, 'linkId': linkId, 'kind': change.writes.single.after!['kind']};
  }

  Future<Map<String, Object?>> updateLink(String id, Map<String, Object?> a) async {
    var data = await load();
    final original = _linkOf(data, id);
    var l = original;
    if (a['kind'] != null) l = l.copyWith(kind: _enum(LinkKind.values, a['kind'], 'kind'));
    if (a['condition'] case final String c) l = l.copyWith(condition: c);
    final writes = <String, DocWrite>{};
    if (l != original) {
      writes[id] = DocWrite(PlanCollections.links, id, before: original.toFields(), after: l.copyWith(updatedAt: _clock().toUtc()).toFields());
    }
    if (a['outcome'] != null) {
      final outcome = _enum(BranchOutcome.values, a['outcome'], 'outcome');
      if (l.kind != LinkKind.branch) throw const FormatException('only a branch has an outcome');
      data = PlanData(nodes: data.nodes, links: {...data.links, id: l}, canvases: data.canvases);
      for (final r in resolveBranch(data.links, id, outcome)) {
        final before = (r.id == id ? original : data.links[r.id]!).toFields();
        writes[r.id] = DocWrite(PlanCollections.links, r.id, before: before, after: r.copyWith(updatedAt: _clock().toUtc()).toFields());
      }
    }
    final change = Change('Edit link', writes.values.toList());
    if (change.isEmpty) throw const FormatException('nothing to change');
    final changeId = await apply(change, on: data, summary: 'Edited a link', reason: '${a['reason'] ?? ''}');
    return {'changeId': changeId, 'writes': change.writes.length};
  }

  Future<Map<String, Object?>> deleteLinks(List<String> ids, {String reason = ''}) async {
    final data = await load();
    for (final id in ids) {
      _linkOf(data, id);
    }
    final change = _edits(data).deleteLinks(ids.toSet());
    return {'changeId': await apply(change, on: data, summary: 'Deleted ${ids.length} link(s)', reason: reason)};
  }

  /// Records which scenario happened. Taking a branch rejects its pending
  /// siblings. Returns what fell off (or came back onto) the plan.
  Future<Map<String, Object?>> resolve(String linkId, BranchOutcome outcome, {String reason = ''}) async {
    final data = await load();
    final link = _linkOf(data, linkId);
    if (link.kind != LinkKind.branch) throw FormatException('$linkId is a ${link.kind.name} link, not a branch');
    final now = _clock();
    final before = PlanAnalysis.of(data, now: now);
    final change = _edits(data).resolve(linkId, outcome);
    final changed = [for (final w in change.writes) PlanLink.fromFields(w.id, w.after!)];
    final changeId = await apply(change, on: data, summary: 'Branch "${link.condition}": ${outcome.name}', reason: reason);
    final after = PlanAnalysis.of(
      data.after(change),
      now: now,
    );
    String title(String id) => data.nodes[id]?.title ?? id;
    return {
      'changeId': changeId,
      'changed': [
        for (final l in changed) {'linkId': l.id, 'condition': l.condition, 'outcome': l.outcome.name, 'leadsTo': title(l.to)},
      ],
      'nowOffPlan': [for (final id in after.offPath.difference(before.offPath)) title(id)],
      'backOnPlan': [for (final id in before.offPath.difference(after.offPath)) title(id)],
    };
  }

  // ───────────────────────────── canvases and placements ─────────────────────────────

  Future<Map<String, Object?>> createCanvas(String name, CanvasKind kind, {String reason = ''}) async {
    final data = await load();
    final (change, id) = _edits(data).createCanvas(name, kind);
    return {'changeId': await apply(change, on: data, summary: 'New ${kind.name} canvas "$name"', reason: reason), 'canvasId': id};
  }

  Future<Map<String, Object?>> updateCanvas(String ref, Map<String, Object?> a) async {
    final data = await load();
    var c = _canvas(data, ref);
    if (a['name'] case final String n when n.trim().isNotEmpty) c = c.copyWith(name: n.trim());
    if (a['showAllTimed'] case final bool b) c = c.copyWith(showAllTimed: b);
    final change = _edits(data).updateCanvas(c);
    if (change.isEmpty) throw const FormatException('nothing to change');
    return {'changeId': await apply(change, on: data, summary: 'Edited canvas "${c.name}"', reason: '${a['reason'] ?? ''}')};
  }

  Future<Map<String, Object?>> deleteCanvas(String ref, {String reason = ''}) async {
    final data = await load();
    final c = _canvas(data, ref);
    if (data.canvases.length == 1) throw const FormatException('the last canvas stays');
    final change = _edits(data).deleteCanvas(c.id);
    return {'changeId': await apply(change, on: data, summary: 'Deleted canvas "${c.name}"', reason: reason)};
  }

  /// Puts nodes on a canvas (or moves them there). Without x/y each goes next
  /// to its parent there, or below the rest.
  Future<Map<String, Object?>> place(String canvasRef, List<String> nodeIds,
      {double? x, double? y, double? w, double? h, String reason = ''}) async {
    var data = await load();
    final canvas = _canvas(data, canvasRef);
    final writes = <DocWrite>[];
    for (final (i, id) in nodeIds.indexed) {
      final node = _nodeOf(data, id);
      final parent = data.liveLinks
          .where((l) => l.to == id && data.placements.containsKey(placementId(canvas.id, l.from)))
          .map((l) => l.from)
          .firstOrNull;
      final before = data.placements[placementId(canvas.id, id)];
      // Already there and no position given: stays put (only resized).
      final at = before != null && x == null && y == null
          ? before
          : _place(data, canvas, node, x: x, y: y == null ? null : y + i * 70, parentId: parent);
      final p = at.copyWith(
        w: w?.clamp(minCardWidth, maxCardWidth).toDouble() ?? before?.w,
        h: h?.clamp(minCardHeight, maxCardHeight).toDouble() ?? before?.h,
      );
      if (before == p) continue;
      writes.add(DocWrite(PlanCollections.placements, p.id, before: before?.toFields(), after: p.toFields()));
      data = PlanData(nodes: data.nodes, links: data.links, canvases: data.canvases, placements: {...data.placements, p.id: p});
    }
    final change = Change('Place', writes);
    if (change.isEmpty) return {'changeId': null, 'placed': 0};
    final changeId = await apply(change, on: data, summary: 'Placed ${writes.length} node(s) on "${canvas.name}"', reason: reason);
    return {'changeId': changeId, 'placed': writes.length};
  }

  Future<Map<String, Object?>> unplace(String canvasRef, List<String> nodeIds, {String reason = ''}) async {
    final data = await load();
    final canvas = _canvas(data, canvasRef);
    final change = _edits(data).unplace(canvas.id, nodeIds.toSet());
    final changeId = await apply(change, on: data, summary: 'Removed ${change.writes.length} node(s) from "${canvas.name}"', reason: reason);
    return {'changeId': changeId};
  }

  // ───────────────────────────── Processing ─────────────────────────────

  /// The Processing list ([PlanProcessing]): what is stored, then what the
  /// audit finds.
  Future<Map<String, Object?>> processing({bool snoozed = false, int limit = 100}) async {
    final data = await load();
    final now = _clock();
    final all = PlanProcessing.of(data, now: now);
    Map<String, Object?> node(String id) {
      final n = data.nodes[id]!;
      return {'id': id, 'kind': n.kind.name, 'title': n.title, 'startAt': ?_iso(n.startAt)};
    }

    return {
      'count': all.length,
      'entries': [
        for (final e in all.take(limit))
          {
            'reason': e.reason.name,
            'nodes': [for (final id in e.nodeIds.take(30)) node(id)],
            if (e.nodeIds.length > 30) 'moreNodes': e.nodeIds.length - 30,
            'detail': e.detail,
            'suggestion': ?e.suggestion?.toFields(),
            'by': e.item?.by ?? 'audit',
            'since': ?_iso(e.item?.createdAt),
          },
      ],
      if (snoozed)
        'snoozed': [
          for (final i in data.processing.values)
            if (i.isSnoozed(now) && data.nodes.containsKey(i.nodeId)) {...node(i.nodeId), 'until': _iso(i.snoozedUntil)},
        ],
    };
  }

  /// Files [ids] on the Processing list with what TUCSON would do. What he
  /// answered already is not asked again.
  Future<Map<String, Object?>> addProcessing(List<String> ids, Map<String, Object?> a) async {
    final data = await load();
    final reason = _enum(ProcessingReason.values, a['reason'] ?? 'added', 'reason');
    final suggestion = ProcessingSuggestion.parse(a['suggestion']);
    if (a['suggestion'] != null && suggestion == null) throw const FormatException('suggestion: {action, text, params}');
    if (reason == ProcessingReason.unscheduled || suggestion?.action == 'schedule') throw const FormatException('processing breaks work down; what needs a time is scheduling\'s (schedule_queue, schedule_sessions)');
    if (suggestion != null && !_suggestions.contains(suggestion.action)) throw FormatException('suggestion.action must be one of ${_suggestions.join(', ')}');
    for (final id in ids) {
      final n = _nodeOf(data, id);
      final said = data.answers[PlanProcessing.fineKey(reason, id)]?.answer ??
          (reason == ProcessingReason.looksLikeWork ? data.answers[PlanAudit.eventKey(n)]?.answer : null) ??
          switch (data.processing[id]) {
            final i? when i.reason == reason && i.doneAt != null && i.by != 'operator' && reason != ProcessingReason.added => i.answer,
            _ => null,
          };
      if (said != null) throw FormatException('the operator answered this about "${n.title}" already: $said');
    }
    final change = _edits(data).process(ids.toSet(), reason: reason, detail: '${a['detail'] ?? ''}', suggestion: suggestion, by: 'tucson');
    return {'changeId': await apply(change, on: data, summary: 'To Processing: ${_titles(data, ids)}', reason: '${a['why'] ?? ''}')};
  }

  static const _suggestions = {'parent', 'convert', 'merge', 'drop', 'breakdown', 'unlink', 'done'};

  static String _titles(PlanData data, List<String> ids) =>
      '${ids.take(3).map((id) => '"${data.nodes[id]?.title}"').join(', ')}${ids.length > 3 ? ' and ${ids.length - 3} more' : ''}';

  /// Answers what is asked about [ids]: `done` (dealt with, or fine as it
  /// is), `event` (it really is an event; remembered for its name or series)
  /// or `snooze` until a time.
  Future<Map<String, Object?>> answerProcessing(List<String> ids, Map<String, Object?> a) async {
    var data = await load();
    final now = _clock();
    final steps = <Change>[];
    final left = ids.toSet();
    final entries = [for (final e in PlanProcessing.of(data, now: now)) if (e.nodeIds.any(left.contains)) e];
    if (entries.isEmpty) throw const FormatException('none of those is on the Processing list');
    for (final e in entries) {
      final own = ProcessingEntry(reason: e.reason, nodeIds: [for (final id in e.nodeIds) if (left.contains(id)) id],
          detail: e.detail, suggestion: e.suggestion, item: e.item, finding: e.finding);
      final edits = _edits(data);
      final c = switch (a['answer']) {
        'done' => edits.settle(own, answer: '${a['note'] ?? 'Done'}'),
        'event' => edits.isEvent(own),
        'snooze' => edits.snooze(own, _when(a, 'until') ?? (throw const FormatException('snooze needs until'))),
        _ => throw const FormatException('answer: done | event | snooze'),
      };
      steps.add(c);
      data = data.after(c);
    }
    return {'changeId': await apply(Change.join('Processing', steps), summary: 'Processing: ${a['answer']} ${_titles(data, ids)}', reason: '${a['reason'] ?? ''}')};
  }

  // ───────────────────────────── contexts ─────────────────────────────

  static LetrContext _contextOf(PlanData data, String ref) =>
      data.contexts[ref] ??
      data.contexts.values.where((c) => c.name.toLowerCase() == ref.trim().toLowerCase()).firstOrNull ??
      (throw FormatException('No context "$ref"'));

  static Map<String, Object?> _clocks(Map<String, Object?> rule) => {
    for (final e in rule.entries)
      e.key: const {'start', 'end', 'startFrom', 'startTo'}.contains(e.key) && e.value is num ? ClockTime.text((e.value! as num).toInt())
          : e.value is List ? [for (final x in e.value! as List) x is Map ? _clocks(x.cast<String, Object?>()) : x] : e.value,
  };

  Map<String, Object?> _describe(LetrContext c) => {
    'id': c.id,
    ...c.toFields()..remove('createdAt'),
    'rules': [for (final r in c.rules) {..._clocks(r.toFields()), 'text': r.text}],
  };

  /// The contexts, and what they come to between [from] and [to].
  Future<Map<String, Object?>> contexts({DateTime? from, DateTime? to}) async {
    final data = await load();
    final start = from ?? _clock(), end = to ?? start.add(const Duration(days: 2));
    if (!end.isAfter(start) || end.difference(start) > const Duration(days: 60)) throw const FormatException('from – to: up to 60 days');
    final s = data.contextSettings, resolver = ContextResolver(data);
    String local(DateTime t) => t.toUtc().add(s.offset).toIso8601String().substring(0, 16).replaceFirst('T', ' ');
    return {
      'contexts': [for (final c in data.contexts.values.toList()..sort((a, b) => b.priority.compareTo(a.priority))) _describe(c)],
      'settings': {...s.toFields(), 'offDay1Start': ClockTime.text(s.offDay1Start)},
      'segments': [
        for (final x in resolver.segments(start, end))
          {
            'from': local(x.start), 'to': local(x.end), 'day': resolver.rotaDay(x.start), 'context': ?x.context?.name,
            if (x.modifiers.isNotEmpty) 'changedBy': [for (final m in x.modifiers) m.name],
            'energy': ?x.tier, 'location': ?x.location, 'minBlockMinutes': ?x.minBlockMinutes, if (x.interruptible) 'interruptible': true,
            'why': x.why,
          },
      ],
    };
  }

  static List<Map<String, Object?>> _maps(Object? v, String what) => [
    for (final x in v is List ? v : const []) x is Map ? x.cast<String, Object?>() : (throw FormatException('$what: objects')),
  ];

  /// Adds a context, or changes the one [a] names.
  Future<Map<String, Object?>> saveContext(Map<String, Object?> a) async {
    final data = await load();
    final old = a['context'] == null ? null : _contextOf(data, '${a['context']}');
    final name = a['name'] is String ? (a['name'] as String).trim() : old?.name ?? '';
    if (data.contexts.values.any((c) => c.id != old?.id && c.name.toLowerCase() == name.toLowerCase())) throw FormatException('there is a context "$name" already');
    final clear = {for (final x in a['clear'] is List ? a['clear'] as List : const []) '$x'};
    if (a['tier'] case final num t when t < 1 || t > 5) throw const FormatException('tier: 1 (peak) … 5 (trough)');
    if (a['tierDelta'] case final num t when t == 0 || t.abs() > 2) throw const FormatException('tierDelta: -2, -1, 1 or 2 (negative is better)');
    final fields = {
      ...?old?.toFields(),
      for (final k in const ['name', 'color', 'priority', 'location', 'tier', 'tierDelta', 'minBlockMinutes', 'interruptible', 'resources', 'advisory', 'enabled', 'notes'])
        if (a[k] != null) k: a[k],
      if (a['rules'] is List) 'rules': _maps(a['rules'], 'rules'),
    }..removeWhere((k, _) => clear.contains(k) && k != 'name');
    fields['rules'] = [..._maps(fields['rules'], 'rules'), ..._maps(a['addRules'], 'addRules')];
    fields['except'] = [..._maps(fields['except'], 'except'), ..._maps(a['addExcept'], 'addExcept')];
    // By name too: "after": "gym".
    fields['rules'] = [
      for (final r in fields['rules'] as List) {...(r as Map).cast<String, Object?>(), if (r['after'] != null) 'after': _contextOf(data, '${r['after']}').id},
    ];
    final next = LetrContext.fromFields(old?.id ?? '', fields).copyWith(by: 'tucson', reason: '${a['reason'] ?? ''}');
    if (next.problem case final p?) throw FormatException(p);
    if (next.except.length != (fields['except'] as List).length) throw const FormatException('except: {from, to}, ISO 8601');
    final (change, id) = _edits(data).saveContext(next);
    final changeId = await apply(change, summary: '${old == null ? 'New context' : 'Context'} "${next.name}"', reason: next.reason);
    return {'changeId': changeId, 'context': _describe(data.after(change).contexts[id]!)};
  }

  Future<Map<String, Object?>> deleteContext(String ref, {String reason = ''}) async {
    final data = await load();
    final c = _contextOf(data, ref);
    return {'changeId': await apply(_edits(data).deleteContext(c.id), summary: 'Deleted context "${c.name}"', reason: reason)};
  }

  Future<Map<String, Object?>> saveContextSettings(Map<String, Object?> a) async {
    final data = await load();
    if (a['offDay1Start'] != null && ClockTime.parse(a['offDay1Start']) == null) throw const FormatException('offDay1Start: a time like 11:00');
    final next = ContextSettings.fromFields({...data.contextSettings.toFields(), for (final e in a.entries) if (e.key != 'reason' && e.value != null) e.key: e.value});
    return {'changeId': await apply(_edits(data).saveContextSettings(next), summary: 'Context settings', reason: '${a['reason'] ?? ''}'), 'settings': next.toFields()};
  }

  /// His first contexts, from the scheduler's old context blocks and the
  /// doctrine. Nothing when there are contexts already.
  Future<String> seedContexts() async {
    final data = await load();
    if (data.contexts.isNotEmpty) return 'There are ${data.contexts.length} contexts already; nothing changed.';
    final old = await db.get('tucson_preferences/context_blocks');
    if (old == null) return 'No tucson_preferences/context_blocks to start from.';
    final now = _clock().toUtc();
    final seed = ContextSeeds.from(old.data, now: now);
    final id = await apply(Change('Contexts', [
      DocWrite(PlanCollections.contexts, ContextSettings.docId, after: seed.settings.toFields()),
      for (final c in seed.contexts) DocWrite(PlanCollections.contexts, c.id, after: c.toFields()),
    ]), summary: '${seed.contexts.length} contexts from the doctrine', reason: 'TUCSON v3: contexts replace the context blocks');
    return 'Made ${seed.contexts.length} contexts (change $id): ${seed.contexts.map((c) => c.name).join(', ')}.';
  }

  // ───────────────────────────── history ─────────────────────────────

  Future<List<Map<String, Object?>>> changes({int limit = 20, bool includeReverted = false}) async {
    final docs = await db.list(PlanCollections.changes, max: 2000);
    final all = [for (final d in docs) AgentChange.fromFields(d.id, d.data)]..sort((a, b) => b.at.compareTo(a.at));
    return [
      for (final c in all.where((c) => includeReverted || c.revertedAt == null).take(limit))
        {
          'changeId': c.id,
          'at': _iso(c.at),
          'summary': c.summary,
          'reason': ?(c.reason.isEmpty ? null : c.reason),
          'writes': c.change.writes.length,
          'revertedAt': ?_iso(c.revertedAt),
        },
    ];
  }

  /// What was edited since [changeId] (a revert would undo that too).
  Future<List<String>> drift(String changeId) async {
    final doc = await db.get('${PlanCollections.changes}/$changeId');
    if (doc == null) return const ['its record is gone'];
    final c = AgentChange.fromFields(changeId, doc.data);
    return c.driftedPaths({for (final w in c.change.writes) w.path: (await db.get(w.path))?.data});
  }

  /// Undoes one of TUCSON's changes exactly. Refuses when the documents were
  /// edited since, unless [force].
  Future<Map<String, Object?>> revert(String changeId, {bool force = false, String reason = ''}) async {
    final doc = await db.get('${PlanCollections.changes}/$changeId');
    if (doc == null) throw FormatException('No change $changeId');
    final c = AgentChange.fromFields(changeId, doc.data);
    if (c.revertedAt != null) throw FormatException('$changeId was already reverted');
    final current = <String, Map<String, Object?>?>{
      for (final w in c.change.writes) w.path: (await db.get(w.path))?.data,
    };
    final drifted = c.driftedPaths(current);
    if (drifted.isNotEmpty && !force) {
      throw FormatException('changed since (${drifted.join(', ')}); revert with force to overwrite those edits');
    }
    // From what is there now, so the revert is itself revertible.
    final inverse = Change('Revert', [
      for (final w in c.change.writes.reversed) DocWrite(w.collection, w.id, before: current[w.path], after: w.before),
    ]);
    final id = await apply(inverse, summary: 'Reverted: ${c.summary}', reason: reason, undo: true);
    await db.set('${PlanCollections.changes}/$changeId', {'revertedAt': _clock().toUtc()}, mask: ['revertedAt']);
    return {'changeId': id, 'reverted': c.summary, 'overwrote': drifted};
  }
}
