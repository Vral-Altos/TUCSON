import 'models.dart';
import 'rollouts.dart';
import 'processing.dart';

/// How sure a [DuplicateMatch] is.
enum MatchConfidence {
  /// Tied by an id: the Event a Task or Session was scheduled with.
  explicit,

  /// The same thing at the same time under (nearly) the same name.
  high,

  /// Worth asking about.
  medium;

  /// Merged without asking.
  bool get sure => this != medium;
}

/// Two nodes that are one thing: [dropId] (always an Event) goes into
/// [keepId].
class DuplicateMatch {
  const DuplicateMatch(this.keepId, this.dropId, this.confidence, this.why);

  final String keepId;
  final String dropId;
  final MatchConfidence confidence;
  final String why;

  @override
  String toString() => '${confidence.name}: $dropId → $keepId ($why)';
}

/// A title as compared: its words, and the part number it carries.
class TitleKey {
  TitleKey._(this.words, this.part);

  final Set<String> words;

  /// `(2)`, `part 2`, `#2`, `2/3`: which of several it is.
  final int? part;

  /// The words in order: the same for the same title.
  String get core => (words.toList()..sort()).join(' ');

  static final _tag = RegExp(r'^\s*\[[^\]]{1,24}\]\s*');
  static final _lead = RegExp(r'^\s*(reminder|todo|task|event|session)\s*:\s*', caseSensitive: false);
  static final _part = RegExp(r'\(\s*(\d{1,3})\s*(?:/\s*\d+\s*)?\)|\b(?:part|pt|session|day|week|#)\s*\.?\s*(\d{1,3})\b|#(\d{1,3})\b|\b(\d{1,2})\s*/\s*\d{1,2}\s*$', caseSensitive: false);
  static const _stop = {'the', 'a', 'an', 'and', 'of', 'for', 'to', 'with', 'in', 'on', 'at', 'my', 'finish', 'do'};

  factory TitleKey.of(String title) {
    var t = title.replaceFirst(_tag, '').replaceFirst(_lead, '');
    final m = _part.firstMatch(t);
    final part = m == null ? null : int.tryParse(m[1] ?? m[2] ?? m[3] ?? m[4] ?? '');
    if (m != null) t = t.replaceRange(m.start, m.end, ' ');
    final all = [
      for (final w in t.toLowerCase().replaceAll(RegExp(r"['’]"), '').split(RegExp(r'[^\p{L}\p{N}]+', unicode: true)))
        if (w.isNotEmpty) w.length > 3 && w.endsWith('s') && !w.endsWith('ss') ? w.substring(0, w.length - 1) : w,
    ];
    final words = {for (final w in all) if (!_stop.contains(w)) w};
    return TitleKey._(words.isEmpty ? all.toSet() : words, part);
  }

  /// 0–1: how much of their words two titles share.
  double similarity(TitleKey o) =>
      words.isEmpty || o.words.isEmpty ? 0 : 2 * words.intersection(o.words).length / (words.length + o.words.length);
}

/// Finds the same thing twice in the plan: an Event that is a Task's or
/// Session's own calendar event, or two Events for one. Pure; the merge is
/// [PlanEdits.merge]. Never matched: instances of a repeating event, two
/// numbered parts ("(1)" and "(2)"), and pairs he said are different
/// ([PlanAnswer.different]).
abstract final class Reconciler {
  static const _work = {NodeKind.task, NodeKind.subtask, NodeKind.session};

  /// Matches among nodes that end after [from] (null: all), surest first,
  /// each Event in at most one and each kept node taking at most one.
  static List<DuplicateMatch> matches(PlanData data, {DateTime? from}) {
    final keys = <String, TitleKey>{};
    TitleKey key(PlanNode n) => keys[n.id] ??= TitleKey.of(n.title);
    // What is only possible may well copy what is planned.
    final rollouts = Rollouts(data);
    bool live(PlanNode n) => n.status != NodeStatus.dropped && rollouts.stateOf(n) == RolloutState.on;
    bool recent(PlanNode n) => from == null || !(n.effectiveEnd ?? from).isBefore(from);

    final events = [
      for (final n in data.nodes.values)
        if (n.kind == NodeKind.event && n.isTimed && live(n)) n,
    ];
    final byEventId = {for (final e in events) if (e.eventId != null) e.eventId!: e};
    final out = <DuplicateMatch>[];
    final used = <String>{};
    void add(DuplicateMatch m) {
      if (used.contains(m.keepId) || used.contains(m.dropId)) return;
      used..add(m.keepId)..add(m.dropId);
      out.add(m);
    }

    // 1. By id: the Event node beside a scheduled Task or Session (how it
    // was kept before one object was one node).
    for (final n in data.nodes.values) {
      if (n.scheduledEventId == null || n.isFromCalendar || !live(n)) continue;
      final e = byEventId[n.scheduledEventId] ?? data.nodes[n.scheduledEventId];
      if (e != null && e.kind == NodeKind.event && e.id != n.id) {
        add(DuplicateMatch(n.id, e.id, MatchConfidence.explicit, 'the event this ${n.kind.label} was scheduled with'));
      }
    }
    final linked = <String, Set<String>>{};
    for (final l in data.liveLinks) {
      (linked[l.from] ??= {}).add(l.to);
      (linked[l.to] ??= {}).add(l.from);
      if (l.id != 'gcal_link_${l.to}') continue;
      final n = data.nodes[l.from]!, e = data.nodes[l.to]!;
      if (e.kind != NodeKind.event || !live(e) || e.seriesId != null || !n.kind.canHoldEvent || n.isFromCalendar || !live(n)) continue;
      if (_work.contains(n.kind) && n.isTimed) continue; // its own time: compared below
      if (key(n).similarity(key(e)) >= 0.5 && key(n).part == key(e).part) {
        add(DuplicateMatch(n.id, e.id, MatchConfidence.explicit, 'the event made for this ${n.kind.label}'));
      }
    }

    bool different(PlanNode a, PlanNode b) => data.answers.containsKey(PlanAnswer.differentKey(a.id, b.id));
    bool allDay(PlanNode n) => (n.duration ?? Duration.zero) >= const Duration(hours: 20);

    // 2. Overlapping in time.
    final timed = [
      ...events.where(recent),
      for (final n in data.nodes.values)
        if (_work.contains(n.kind) && n.isTimed && n.endAt != null && live(n) && recent(n)) n,
    ]..sort((a, b) => a.startAt!.compareTo(b.startAt!));
    final sure = <DuplicateMatch>[], maybe = <DuplicateMatch>[];
    for (var i = 0; i < timed.length; i++) {
      final a = timed[i], aEnd = a.effectiveEnd!;
      for (var j = i + 1; j < timed.length; j++) {
        final b = timed[j];
        if (b.startAt!.isAfter(aEnd) || (b.startAt == aEnd && aEnd != a.startAt)) break;
        if (a.kind != NodeKind.event && b.kind != NodeKind.event) continue;
        if (a.seriesId != null || b.seriesId != null || allDay(a) != allDay(b) || different(a, b)) continue;
        // One Google event, held twice.
        final sameEvent = a.eventId != null && a.eventId == b.eventId && a.calendarId == b.calendarId;
        final ka = key(a), kb = key(b);
        if (!sameEvent && ka.part != null && kb.part != null && ka.part != kb.part) continue;
        final alike = ka.similarity(kb);
        if (!sameEvent && alike < 0.6) continue;
        final (keep, drop) = _which(data, linked, a, b);
        final overlap = _overlap(a, b);
        final apart = a.startAt!.difference(b.startAt!).abs();
        final work = _work.contains(keep.kind);
        final parts = ka.part == kb.part;
        final certain = sameEvent ||
            parts && alike == 1 && overlap >= 0.95 ||
            // A plan-only copy of a Google event, with one end moved.
            parts && alike == 1 && overlap >= 0.6 && a.isFromCalendar != b.isFromCalendar &&
                (a.startAt == b.startAt || a.endAt == b.endAt) ||
            parts && work && alike >= 0.8 && overlap >= 0.7 && apart <= const Duration(minutes: 15);
        (certain ? sure : maybe).add(DuplicateMatch(
          keep.id, drop.id, certain ? MatchConfidence.high : MatchConfidence.medium,
          sameEvent ? 'the same Google event' : alike == 1 ? 'same name, ${overlap >= 0.95 ? 'same time' : 'overlapping'}' : 'similar names, overlapping',
        ));
      }
    }
    sure.forEach(add);

    // 3. An open Task or Session without a time, and one Event of that name.
    final names = <String, int>{};
    for (final e in events) {
      names.update(key(e).core, (n) => n + 1, ifAbsent: () => 1);
    }
    final hasChildren = {for (final l in data.liveLinks) if (l.kind == LinkKind.breakdown) l.from};
    for (final n in data.nodes.values) {
      if (!_work.contains(n.kind) || !live(n) || n.isTimed || n.status.isClosed || hasChildren.contains(n.id)) continue;
      PlanNode? best;
      var score = 0.0;
      for (final e in events) {
        if (e.seriesId != null || !recent(e) || allDay(e) || e.status.isClosed || used.contains(e.id) || different(n, e)) continue;
        if (key(n).part != key(e).part || (names[key(e).core] ?? 0) > 2) continue;
        final s = key(n).similarity(key(e));
        if (s >= 0.75 && key(n).words.intersection(key(e).words).length >= 2 && s > score) (best, score) = (e, s);
      }
      if (best != null) {
        maybe.add(DuplicateMatch(n.id, best.id, MatchConfidence.medium,
            score == 1 ? 'same name; the ${n.kind.label} has no time' : 'similar names; the ${n.kind.label} has no time'));
      }
    }
    maybe.forEach(add);
    return out;
  }

  /// Tasks with a time of their own that only repeats their Session's: the
  /// Session holds it, so the Task is on the schedule twice.
  static List<PlanNode> doubled(PlanData data) => [
    for (final t in data.nodes.values)
      if ((t.kind == NodeKind.task || t.kind == NodeKind.subtask) && t.isTimed && t.endAt != null && !t.isFromCalendar && !t.status.isClosed)
        if (data.liveLinks.any((l) {
          final s = l.from == t.id && l.kind == LinkKind.breakdown ? data.nodes[l.to] : null;
          return s != null && s.kind == NodeKind.session && s.isTimed && s.endAt != null && s.status != NodeStatus.dropped &&
              _overlap(t, s) >= 0.6 && TitleKey.of(t.title).similarity(TitleKey.of(s.title)) >= 0.75;
        })) t,
  ];

  /// Shared time over covered time (1: the same span).
  static double _overlap(PlanNode a, PlanNode b) {
    int ms(DateTime t) => t.millisecondsSinceEpoch;
    final (s1, e1, s2, e2) = (ms(a.startAt!), ms(a.effectiveEnd!), ms(b.startAt!), ms(b.effectiveEnd!));
    final shared = (e1 < e2 ? e1 : e2) - (s1 > s2 ? s1 : s2), all = (e1 > e2 ? e1 : e2) - (s1 < s2 ? s1 : s2);
    return all == 0 ? 1 : shared < 0 ? 0 : shared / all;
  }

  /// The one to keep: work over an Event, then the one he did more with.
  static (PlanNode, PlanNode) _which(PlanData data, Map<String, Set<String>> linked, PlanNode a, PlanNode b) {
    int score(PlanNode n) =>
        (_work.contains(n.kind) ? 1000 : 0) +
        10 * (linked[n.id]?.length ?? 0) +
        (n.notes.trim().isEmpty ? 0 : 20) + (n.priority > 0 ? 10 : 0) + (n.reminders == null ? 0 : 10) +
        (n.status == NodeStatus.planned ? 0 : 10) +
        // Made in TUCSON (the calendar's own have the mirror's ids).
        (n.id.startsWith('gcal_') ? 0 : 5);
    final d = score(a) - score(b);
    if (d != 0) return d > 0 ? (a, b) : (b, a);
    final older = (a.createdAt ?? DateTime(9999)).compareTo(b.createdAt ?? DateTime(9999));
    return older <= 0 ? (a, b) : (b, a);
  }
}

/// What a merge does to Google Calendar: the kept node's event says what the
/// node says, and a second event for the same thing goes.
class EventAdjustment {
  const EventAdjustment.patch(this.calendarId, this.eventId, this.node) : delete = false;
  const EventAdjustment.remove(this.calendarId, this.eventId, this.node) : delete = true;

  final String calendarId;
  final String eventId;

  /// The kept node, as it is after the merge.
  final PlanNode node;
  final bool delete;
}
