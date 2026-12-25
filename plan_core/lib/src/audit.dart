import 'analysis.dart';
import 'cascade.dart';
import 'models.dart';
import 'processing.dart';
import 'reconcile.dart';
import 'scheduling.dart';

/// Something in the plan that does not add up, about one node or several
/// alike ("6 Tasks hang straight from *Thesis*").
class PlanFinding {
  const PlanFinding(this.reason, this.nodeIds, this.detail, {this.suggestion, this.answerKey, this.at});

  final ProcessingReason reason;
  final List<String> nodeIds;
  final String detail;
  final ProcessingSuggestion? suggestion;

  /// Under which his answer is remembered ([PlanAnswer.key]).
  final String? answerKey;

  /// When it starts to matter (the soonest of its times), for the order.
  final DateTime? at;
}

/// Checks the plan against the cascade ([Cascade]) and its own numbers. Pure:
/// it finds, and never changes or stores anything. What he already answered
/// ([PlanData.answers]) is left out.
abstract final class PlanAudit {
  /// Hours of a day's work a milestone may count on.
  static const hoursPerDay = 4;

  static List<PlanFinding> of(PlanData data, {required DateTime now, PlanAnalysis? analysis}) {
    final a = analysis ?? PlanAnalysis.of(data, now: now);
    return _Audit(data, now, a).run();
  }

  static final _keys = <String, TitleKey>{};
  static TitleKey _key(String title) {
    if (_keys.length > 4000) _keys.clear();
    return _keys[title] ??= TitleKey.of(title);
  }

  /// The key under which "it really is an event" is kept for [n]: its
  /// series, else its name.
  static String eventKey(PlanNode n) => n.seriesId != null ? 'event:series:${n.seriesId}' : 'event:${_key(n.title).core}';

  static const _verbs = {
    'draft', 'write', 'finish', 'prepare', 'prep', 'plan', 'review', 'research', 'build', 'implement', 'fix', 'design',
    'study', 'revise', 'code', 'debug', 'deploy', 'refactor', 'edit', 'outline', 'submit', 'compile', 'analyse', 'analyze',
    'work', 'setup', 'develop', 'test', 'document', 'proposal', 'assignment', 'homework', 'coding', 'writing', 'update',
    'brainstorm', 'organise', 'organize', 'complete', 'investigate', 'configure', 'migrate', 'order', 'buy', 'apply',
  };
  static const _notWork = {
    'shift', 'meeting', 'meet', 'call', 'lunch', 'dinner', 'breakfast', 'brunch', 'supper', 'coffee', 'drink', 'gym', 'run', 'swim',
    'workout', 'training', 'class', 'lecture', 'tutorial', 'lab', 'exam', 'flight', 'train', 'travel', 'trip', 'commute', 'party', 'birthday',
    'wedding', 'appointment', 'dentist', 'doctor', 'clinic', 'medical', 'checkup', 'interview', 'date', 'concert', 'movie', 'show', 'game',
    'match', 'sleep', 'nap', 'rest', 'wake', 'holiday', 'leave', 'haircut', 'visit', 'hangout', 'catchup', 'sync', 'standup', 'session with',
    'ceremony', 'briefing', 'parade', 'duty', 'guard', 'camp', 'overseas', 'test drive', 'reminder', 'webinar', 'conference', 'talk', 'workshop',
    'meal', 'festival', 'dnd', 'church', 'mass', 'temple', 'prayer', 'pickup', 'delivery', 'collect', 'checkin', 'checkout',
  };
  static final _eventTag = RegExp(r'^\s*\[event\]', caseSensitive: false);
}

class _Audit {
  _Audit(this.data, this.now, this.a) {
    for (final n in data.nodes.values) {
      if (_open(n)) (byKind[n.kind] ??= []).add(n);
    }
  }

  final PlanData data;
  final DateTime now;
  final PlanAnalysis a;
  final byKind = <NodeKind, List<PlanNode>>{};
  final out = <PlanFinding>[];
  final orphans = <String>{};

  bool _open(PlanNode n) => !n.status.isClosed && !a.offPath.contains(n.id);
  Iterable<PlanNode> _all(Iterable<NodeKind> kinds) => kinds.expand((k) => byKind[k] ?? const <PlanNode>[]);
  List<PlanNode> _kids(String id) =>
      [for (final k in a.children[id] ?? const <String>[]) if (data.nodes[k]!.status != NodeStatus.dropped && !a.offPath.contains(k)) data.nodes[k]!];
  Iterable<PlanNode> _parents(String id) => (a.parents[id] ?? const <String>[]).map((p) => data.nodes[p]!);

  List<PlanFinding> run() {
    _links();
    _orphans();
    _empty();
    _sums();
    _events();
    int order(PlanFinding f) => switch (f.reason) {
      ProcessingReason.looksLikeWork => 0,
      ProcessingReason.noParent => 1,
      ProcessingReason.wrongLevel => 2,
      ProcessingReason.doesNotAddUp => 3,
      _ => 4,
    };
    final sorted = [for (final (i, f) in out.indexed) (i, f)]..sort((x, y) {
        var c = order(x.$2).compareTo(order(y.$2));
        if (c == 0) c = (x.$2.at ?? DateTime(9999)).compareTo(y.$2.at ?? DateTime(9999));
        return c != 0 ? c : x.$1.compareTo(y.$1);
      });
    return [for (final (_, f) in sorted) f];
  }

  static String _q(PlanNode n) => '"${n.title}"';
  static String _s(int n, String what) => '$n $what${n == 1 ? '' : 's'}';

  /// The candidate [n] most likely belongs to; [any]: also the only one there is.
  PlanNode? _best(String title, Iterable<PlanNode> from, {bool any = false, double atLeast = 0.34}) {
    final k = PlanAudit._key(title);
    PlanNode? best;
    var score = 0.0, count = 0;
    PlanNode? only;
    for (final c in from) {
      count++;
      only = c;
      final s = k.similarity(PlanAudit._key(c.title));
      if (s >= atLeast && s > score) (best, score) = (c, s);
    }
    return best ?? (any && count == 1 ? only : null);
  }

  ProcessingSuggestion _under(PlanNode p) =>
      ProcessingSuggestion(action: 'parent', text: 'Put under ${p.kind.label} ${_q(p)}', params: {'parentId': p.id});

  /// Breakdown links between the wrong levels, one finding per parent.
  void _links() {
    final wrong = <(String, NodeKind), List<PlanNode>>{};
    for (final l in data.liveLinks) {
      if (l.kind != LinkKind.breakdown) continue;
      final p = data.nodes[l.from]!, c = data.nodes[l.to]!;
      if (!_open(p) || !_open(c) || Cascade.fits(p.kind, c.kind)) continue;
      if (_parents(c.id).any((x) => Cascade.fits(x.kind, c.kind))) continue; // it also hangs where it should
      (wrong[(p.id, c.kind)] ??= []).add(c);
    }
    for (final MapEntry(key: (pid, kind), value: kids) in wrong.entries) {
      final p = data.nodes[pid]!;
      final alone = Cascade.parentsOf(kind).isEmpty || Cascade.parentsOf(p.kind).isEmpty && p.kind != NodeKind.goal;
      final ids = [for (final k in kids) k.id], n = kids.length;
      if (alone) {
        // Under a Task it is a Session of it; under a Milestone, a Task.
        final work = kind != NodeKind.event ? null : [NodeKind.session, NodeKind.task].where((k) => Cascade.fits(p.kind, k)).firstOrNull;
        out.add(PlanFinding(ProcessingReason.wrongLevel, ids, '${n == 1 ? '${kind == NodeKind.event ? 'an' : 'a'} ${kind.label}' : _s(n, kind.label)} under ${p.kind.label} ${_q(p)}, but ${kind.label}s stand alone',
          at: _soonest(kids),
          suggestion: work == null
              ? ProcessingSuggestion(action: 'unlink', text: 'Take ${n == 1 ? 'it' : 'them'} out of the breakdown')
              : ProcessingSuggestion(action: 'convert', text: 'Make ${n == 1 ? 'it a ${work.label}' : 'them ${work.label}s'} of ${_q(p)}',
                  params: {'kind': work.name, 'parentId': pid})));
        continue;
      }
      final wanted = Cascade.parentsOf(kind);
      // A level is missing between them: what is there already, else a new one.
      final between = [for (final k in _kids(pid)) if (_open(k) && wanted.contains(k.kind)) k];
      final to = kids.length == 1 ? _best(kids.single.title, between, any: true) : (between.length == 1 ? between.single : null);
      out.add(PlanFinding(
        ProcessingReason.wrongLevel, ids,
        '${n == 1 ? '' : '${_s(n, kind.label)} '}straight under ${p.kind.label} ${_q(p)}: no ${wanted.first.label} between',
        at: _soonest(kids),
        suggestion: to != null
            ? _under(to)
            : ProcessingSuggestion(action: 'breakdown', params: {'parentId': pid},
                text: 'TUCSON groups ${n == 1 ? 'it' : 'them'} under ${wanted.first.label}s'),
      ));
    }
  }

  DateTime? _soonest(Iterable<PlanNode> l) {
    DateTime? t;
    for (final n in l) {
      final x = n.startAt ?? n.dueAt;
      if (x != null && (t == null || x.isBefore(t))) t = x;
    }
    return t;
  }

  void _orphans() {
    // What a decision leads to belongs to it.
    final branched = {for (final l in data.liveLinks) if (l.kind == LinkKind.branch) l.to};
    for (final n in _all([for (final k in NodeKind.values) if (Cascade.parentsOf(k).isNotEmpty) k])) {
      if (!Cascade.needsParent(n) || _parents(n.id).any((p) => p.status != NodeStatus.dropped) || branched.contains(n.id)) continue;
      final wanted = Cascade.parentsOf(n.kind);
      if (!data.answers.containsKey(PlanProcessing.fineKey(ProcessingReason.noParent, n.id))) orphans.add(n.id);
      final to = _best(n.title, _all(wanted), any: n.kind == NodeKind.project);
      out.add(PlanFinding(
        ProcessingReason.noParent, [n.id], 'no ${wanted.map((k) => k.label).join(' or ')} above it',
        at: n.startAt ?? n.dueAt,
        suggestion: to == null ? null : _under(to),
      ));
    }
  }

  /// How far ahead a Task gets its Sessions.
  static const _sessionsAhead = Duration(days: 28);

  /// What is not broken down into the next level. Tasks and Deliverables only
  /// when their turn has come: nothing open stands before them.
  void _empty() {
    for (final n in _all(const [
      NodeKind.goal, NodeKind.subgoal, NodeKind.strategy, NodeKind.project, NodeKind.milestone, NodeKind.deliverable, NodeKind.stratagem,
    ])) {
      // One question at a time: where it belongs comes first.
      if (_kids(n.id).isNotEmpty || orphans.contains(n.id) || n.form == DeliverableForm.deadline) continue;
      final work = n.kind == NodeKind.deliverable || n.kind == NodeKind.stratagem;
      if (work && (a.isBlocked(n.id) || a.possible.contains(n.id))) continue;
      final next = Cascade.childrenOf(n.kind).first.label;
      final date = n.dueAt ?? n.startAt;
      final over = n.kind.canHoldEvent && date != null && date.isBefore(now);
      out.add(PlanFinding(
        ProcessingReason.noChildren, [n.id], over ? 'its date has passed, with no ${next}s under it' : 'no ${next}s under it',
        at: date,
        suggestion: over
            ? const ProcessingSuggestion(action: 'done', text: 'Mark it done')
            : ProcessingSuggestion(action: 'breakdown', text: 'TUCSON breaks it down into ${next}s'),
      ));
    }
    // Tasks without Sessions, one finding for those of one parent.
    final bare = <String, List<PlanNode>>{};
    for (final t in _all(const [NodeKind.task])) {
      if (t.recurrence != null || orphans.contains(t.id) || a.isBlocked(t.id) || a.possible.contains(t.id)) continue;
      if (t.dueAt != null && t.dueAt!.isAfter(now.add(_sessionsAhead)) || _kids(t.id).isNotEmpty) continue;
      (bare[_parents(t.id).firstOrNull?.id ?? t.id] ??= []).add(t);
    }
    for (final MapEntry(key: pid, value: tasks) in bare.entries) {
      final one = tasks.length == 1;
      out.add(PlanFinding(
        ProcessingReason.noChildren, [for (final t in tasks) t.id],
        one ? 'no Sessions under it' : '${tasks.length} Tasks of ${_q(data.nodes[pid]!)} have no Sessions',
        at: _soonest(tasks),
        suggestion: ProcessingSuggestion(action: 'breakdown', text: 'TUCSON breaks ${one ? 'it' : 'them'} down into Sessions'),
      ));
    }
  }

  static const _work = {NodeKind.task, NodeKind.session};

  int? _minutes(PlanNode n) => n.estMinutes ?? (n.kind == NodeKind.session ? n.duration?.inMinutes : null);

  /// Open work left under [n] in minutes, and how much of it has no estimate.
  ({int minutes, int unknown, int count}) _left(PlanNode n, Set<String> seen) {
    if (!_open(n) || n.isAgentWork || a.possible.contains(n.id) || !seen.add(n.id)) return (minutes: 0, unknown: 0, count: 0);
    final kids = [for (final k in _kids(n.id)) if (k.kind != NodeKind.event) k];
    // Ironforge's Sessions take none of his time.
    if (kids.isNotEmpty && kids.every((k) => k.isAgentWork)) return (minutes: 0, unknown: 0, count: 0);
    if (_work.contains(n.kind) && (_minutes(n) != null || kids.isEmpty)) {
      final m = _minutes(n);
      return (minutes: m ?? 0, unknown: m == null ? 1 : 0, count: 1);
    }
    var (minutes, unknown, count) = (0, 0, 0);
    for (final k in kids) {
      final r = _left(k, seen);
      minutes += r.minutes;
      unknown += r.unknown;
      count += r.count;
    }
    return (minutes: minutes, unknown: unknown, count: count);
  }

  static String _h(int minutes) => minutes % 60 == 0 ? '${minutes ~/ 60} h' : '${(minutes / 60).toStringAsFixed(1)} h';

  void _sums() {
    for (final d in _all(const [NodeKind.deliverable])) {
      if (d.form == DeliverableForm.deadline && d.dueAt == null && d.startAt == null) {
        out.add(PlanFinding(ProcessingReason.doesNotAddUp, [d.id], 'a deadline without a date'));
      }
    }
    for (final m in _all(const [NodeKind.milestone, NodeKind.deliverable])) {
      final kids = _kids(m.id);
      if (kids.isEmpty) continue;
      if (kids.every((k) => k.status == NodeStatus.done)) {
        out.add(PlanFinding(ProcessingReason.doesNotAddUp, [m.id], 'everything under it is done',
          at: now, suggestion: const ProcessingSuggestion(action: 'done', text: 'Mark it done')));
        continue;
      }
      final date = m.dueAt ?? m.startAt;
      if (date == null) continue;
      final left = _left(m, {});
      final late = [
        for (final k in _under_(m.id))
          if (_open(k) && !k.isAgentWork && !a.possible.contains(k.id) && _dayAfter(k.dueAt ?? k.startAt, date)) k,
      ];
      final days = date.difference(now).inMinutes / (24 * 60);
      final room = days <= 0 ? 0 : (days * PlanAudit.hoursPerDay * 60).ceil();
      final why = [
        if (late.isNotEmpty) '${late.length == 1 ? '${_q(late.single)} is' : '${late.length} of its items are'} planned after its date',
        if (left.minutes > room) '${_h(left.minutes)} of work left, room for ${_h(room)}',
        if (left.count > 0 && left.unknown == left.count) 'no estimates under it',
      ];
      if (why.isEmpty) continue;
      out.add(PlanFinding(ProcessingReason.doesNotAddUp, [m.id], why.join('; '), at: date,
        suggestion: ProcessingSuggestion(action: 'breakdown',
          text: late.isEmpty && left.minutes <= room ? 'TUCSON estimates its Tasks' : 'TUCSON re-plans it to fit')));
    }
    for (final t in _all(const [NodeKind.task])) {
      final est = t.estMinutes;
      final sessions = [for (final k in _kids(t.id)) if (k.kind == NodeKind.session && !a.possible.contains(k.id)) k];
      if (est == null || sessions.isEmpty) continue;
      final covered = sessions.fold<int>(0, (m, s) => m + (_minutes(s) ?? 0));
      if (sessions.any((s) => _minutes(s) == null) || covered >= est * 0.8) continue;
      out.add(PlanFinding(ProcessingReason.doesNotAddUp, [t.id], 'its Sessions cover ${_h(covered)} of ${_h(est)}', at: t.dueAt,
        suggestion: const ProcessingSuggestion(action: 'breakdown', text: 'TUCSON adds the Sessions it still needs')));
    }
  }

  static bool _dayAfter(DateTime? t, DateTime date) => t != null && t.isAfter(date.add(const Duration(hours: 24)));

  Iterable<PlanNode> _under_(String id) {
    final seen = <String>{id}, stack = [id], out = <PlanNode>[];
    while (stack.isNotEmpty) {
      for (final k in _kids(stack.removeLast())) {
        if (seen.add(k.id)) {
          out.add(k);
          stack.add(k.id);
        }
      }
    }
    return out;
  }

  /// Events to come that read like work, one finding per series or name.
  void _events() {
    final groups = <String, List<PlanNode>>{};
    for (final e in byKind[NodeKind.event] ?? const <PlanNode>[]) {
      if (!e.isTimed || e.endAt == null || e.endAt!.isBefore(now)) continue;
      if ((e.duration ?? Duration.zero) >= const Duration(hours: 12) || PlanAudit._eventTag.hasMatch(e.title)) continue;
      final key = PlanAudit.eventKey(e);
      if (data.answers.containsKey(key) || data.answers.containsKey('event:${PlanAudit._key(e.title).core}')) continue;
      (groups[key] ??= []).add(e);
    }
    final targets = _all(const [NodeKind.task, NodeKind.stratagem, NodeKind.deliverable, NodeKind.milestone, NodeKind.project]).toList();
    for (final MapEntry(:key, value: events) in groups.entries) {
      events.sort((x, y) => x.startAt!.compareTo(y.startAt!));
      final e = events.first, k = PlanAudit._key(e.title);
      if (k.words.any(PlanAudit._notWork.contains)) continue;
      final verb = k.words.any(PlanAudit._verbs.contains);
      final (to, alike) = _belongs(e.title, k, targets);
      if (to == null && !verb) continue;
      final (kind, parent) = switch (to?.kind) {
        NodeKind.task => (NodeKind.session, to),
        NodeKind.stratagem || NodeKind.deliverable || NodeKind.milestone => (NodeKind.task, to),
        NodeKind.project => (NodeKind.task, _best(e.title, _kids(to!.id).where((x) => _open(x) && x.kind == NodeKind.milestone), any: true)),
        _ => (NodeKind.task, null),
      };
      out.add(PlanFinding(
        ProcessingReason.looksLikeWork, [for (final x in events) x.id],
        [
          if (events.length > 1) '${events.length} times',
          to == null ? 'reads like work' : alike ? 'the same name as ${to.kind.label} ${_q(to)}' : 'part of ${to.kind.label} ${_q(to)}?',
        ].join(' · '),
        at: e.startAt, answerKey: key,
        suggestion: ProcessingSuggestion(action: 'convert', params: {'kind': kind.name, 'parentId': ?parent?.id},
          text: parent == null ? 'Make it a ${kind.label}' : 'Make it a ${kind.label} of ${_q(parent)}'),
      ));
    }
  }

  /// The work an Event named [title] is part of: the same words, or the
  /// project's name leading it ("Atlas: landing page").
  (PlanNode?, bool) _belongs(String title, TitleKey k, List<PlanNode> targets) {
    PlanNode? best;
    var score = 0.0;
    for (final t in targets) {
      final tk = PlanAudit._key(t.title);
      if (tk.words.isEmpty) continue;
      final shared = k.words.intersection(tk.words).length;
      final leads = t.kind == NodeKind.project && shared == tk.words.length &&
          title.toLowerCase().trimLeft().startsWith(t.title.toLowerCase().trim());
      final s = leads ? 0.7 : (shared >= 2 || tk.words.length == 1 && k.words.length == 1 ? k.similarity(tk) : 0.0);
      if (s >= 0.6 && s > score) (best, score) = (t, s);
    }
    return (best, score >= 0.95);
  }
}

/// One row of the Processing list: what is stored about a node ([item]), or
/// what the audit finds now ([finding]), or both.
class ProcessingEntry {
  const ProcessingEntry({required this.reason, required this.nodeIds, this.detail = '', this.suggestion, this.item, this.finding});

  final ProcessingReason reason;
  final List<String> nodeIds;
  final String detail;
  final ProcessingSuggestion? suggestion;
  final ProcessingItem? item;
  final PlanFinding? finding;

  String get id => '${reason.name}-${nodeIds.first}';

  /// TUCSON (or the audit) wants to know, rather than he put it here.
  bool get isQuestion => item == null || item!.by != 'operator';
}

/// The Processing list: breaking the plan down, level by level. What he or
/// TUCSON put on it, then what the audit finds, without what he answered or
/// snoozed. It never sets a time: what only needs one is in the
/// [SchedulingQueue].
abstract final class PlanProcessing {
  static const _structural = {
    ProcessingReason.noParent, ProcessingReason.noChildren, ProcessingReason.wrongLevel, ProcessingReason.doesNotAddUp, ProcessingReason.looksLikeWork,
  };

  static List<ProcessingEntry> of(PlanData data, {required DateTime now, PlanAnalysis? analysis, List<PlanFinding>? findings}) {
    findings ??= PlanAudit.of(data, now: now, analysis: analysis);
    final byNode = <String, List<PlanFinding>>{};
    for (final f in findings) {
      for (final id in f.nodeIds) {
        (byNode[id] ??= []).add(f);
      }
    }
    final out = <ProcessingEntry>[];
    final shown = <String>{};
    for (final i in data.openProcessing(now)) {
      final about = byNode[i.nodeId] ?? const <PlanFinding>[];
      final same = about.where((f) => f.reason == i.reason).firstOrNull;
      if (SchedulingQueue.isScheduling(i)) continue;
      if (i.by == 'audit') continue; // the finding speaks for itself, while it holds
      if (_structural.contains(i.reason) && i.by != 'operator' && same == null) continue; // settled since
      if (i.reason == ProcessingReason.duplicate && i.suggestion?.params['otherId'] is String && !data.nodes.containsKey(i.suggestion!.params['otherId'])) continue;
      final f = same ?? (i.suggestion == null && i.reason == ProcessingReason.added ? about.firstOrNull : null);
      out.add(ProcessingEntry(
        reason: i.reason, nodeIds: [i.nodeId], item: i, finding: f,
        detail: i.detail.isNotEmpty ? i.detail : f?.detail ?? '',
        suggestion: i.suggestion ?? f?.suggestion,
      ));
      shown.add(i.nodeId);
    }
    for (final f in findings) {
      final ids = [for (final id in f.nodeIds) if (!shown.contains(id) && !_quiet(data, id, f, now)) id];
      if (ids.isEmpty) continue;
      out.add(ProcessingEntry(reason: f.reason, nodeIds: ids, detail: f.detail, suggestion: f.suggestion, finding: f,
        item: ids.length == 1 && data.processing[ids.single]?.by == 'audit' ? data.processing[ids.single] : null));
    }
    return out;
  }

  /// The key under which "it is fine as it is" is kept.
  static String fineKey(ProcessingReason reason, String nodeId) => 'fine:${reason.name}:$nodeId';

  /// Numbers move on, so that answer lasts two weeks; the others for good.
  static bool _quiet(PlanData data, String id, PlanFinding f, DateTime now) {
    if (data.processing[id]?.isSnoozed(now) ?? false) return true;
    final a = data.answers[fineKey(f.reason, id)];
    return a != null && (f.reason != ProcessingReason.doesNotAddUp || a.at == null || now.difference(a.at!) < const Duration(days: 14));
  }
}
