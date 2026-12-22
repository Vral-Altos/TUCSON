import 'dart:math' as math;

import 'package:freezed_annotation/freezed_annotation.dart';

import 'models.dart';
import 'rollouts.dart';

part 'contexts.freezed.dart';

/// How a [ContextRule] finds its times.
enum ContextRuleType {
  /// The same hours on some days ([ContextRule.days], [ContextRule.start]–[ContextRule.end]).
  window,

  /// Around events: from [ContextRule.fromMinutes] to [ContextRule.toMinutes]
  /// after the start or end of each one [ContextRule.match] names, or after
  /// the end of another context.
  event,

  /// Set by hand for one stretch of time.
  range;

  static ContextRuleType parse(Object? v) => values.firstWhere((t) => t.name == v, orElse: () => window);
}

DateTime? _time(Object? v) => switch (v) { final DateTime t => t.toUtc(), final String s => DateTime.tryParse(s)?.toUtc(), _ => null };
List<String> _strings(Object? v) => [for (final x in v is List ? v : const []) if (x is String && x.trim().isNotEmpty) x.trim()];
int? _int(Object? v) => v is num ? v.toInt() : null;

/// Something that must have happened (or must not, [not]) for a rule to hold.
@freezed
abstract class ContextCondition with _$ContextCondition {
  const ContextCondition._();

  const factory ContextCondition({
    /// The events meant ([eventMatches]): "nap, exercise".
    required String match,

    /// False: one that ended earlier the same day (the rule holds from its
    /// end). True: one that begins that day between [startFrom] and [startTo]
    /// (the rule holds that whole day): "sleep planned before 22:45".
    @Default(false) bool sameDay,

    /// Minutes after midnight, for [sameDay].
    int? startFrom,
    int? startTo,

    /// It must not have.
    @Default(false) bool not,
  }) = _ContextCondition;

  Map<String, Object?> toFields() => {
    'match': match, if (sameDay) 'sameDay': true, 'startFrom': ?startFrom, 'startTo': ?startTo, if (not) 'not': true,
  };

  static ContextCondition fromFields(Map<String, Object?> f) => ContextCondition(
    match: '${f['match'] ?? ''}'.trim(), sameDay: f['sameDay'] == true,
    startFrom: ClockTime.parse(f['startFrom']), startTo: ClockTime.parse(f['startTo']), not: f['not'] == true,
  );

  String get text => sameDay
      ? '${not ? 'no ' : ''}$match${startFrom == null && startTo == null ? ' that day' : ' ${startFrom == null ? '' : 'from ${ClockTime.text(startFrom!)} '}${startTo == null ? '' : 'before ${ClockTime.text(startTo!)}'}'.trimRight()}'
      : '${not ? 'no ' : ''}$match earlier that day';
}

/// Times of day as minutes after midnight.
abstract final class ClockTime {
  static int? parse(Object? v) {
    if (v is num) return v.toInt().clamp(0, 1440);
    final m = RegExp(r'^(\d{1,2}):?(\d{2})$').firstMatch('${v ?? ''}'.trim());
    if (m == null) return null;
    final t = int.parse(m[1]!) * 60 + int.parse(m[2]!);
    return int.parse(m[2]!) > 59 || t > 1440 ? null : t;
  }

  static String text(int minutes) => '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';
}

/// When a context holds. Its [conditions] must all hold too.
@freezed
abstract class ContextRule with _$ContextRule {
  const ContextRule._();

  const factory ContextRule({
    @Default(ContextRuleType.window) ContextRuleType type,

    /// Rota days (`shift`, `off1`, `off2`) and weekdays (`mon` … `sun`); any
    /// of them (none: every day). With both, one of each.
    @Default(<String>[]) List<String> days,

    /// [ContextRuleType.window]: minutes after midnight; an end at or before
    /// the start is the next day's.
    int? start,
    int? end,

    /// [ContextRuleType.event]: the events ([eventMatches]), or [after] another context (its id).
    String? match,
    String? calendarId,
    String? after,

    /// Counted from their start (else their end).
    @Default(false) bool fromStart,
    @Default(0) int fromMinutes,
    @Default(60) int toMinutes,

    /// [ContextRuleType.range].
    DateTime? from,
    DateTime? to,
    @Default(<ContextCondition>[]) List<ContextCondition> conditions,
  }) = _ContextRule;

  static const rotaDays = ['shift', 'off1', 'off2'];
  static const weekdays = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];

  Map<String, Object?> toFields() => {
    'type': type.name,
    if (days.isNotEmpty) 'days': days,
    'start': ?start, 'end': ?end, 'match': ?match, 'calendarId': ?calendarId, 'after': ?after,
    if (fromStart) 'fromStart': true,
    if (type == ContextRuleType.event) ...{'fromMinutes': fromMinutes, 'toMinutes': toMinutes},
    'from': ?from, 'to': ?to,
    if (conditions.isNotEmpty) 'conditions': [for (final c in conditions) c.toFields()],
  };

  static ContextRule fromFields(Map<String, Object?> f) => ContextRule(
    type: ContextRuleType.parse(f['type']),
    days: [for (final d in _strings(f['days'])) d.toLowerCase()],
    start: ClockTime.parse(f['start']), end: ClockTime.parse(f['end']),
    match: f['match'] is String && (f['match'] as String).trim().isNotEmpty ? (f['match'] as String).trim() : null,
    calendarId: f['calendarId'] as String?, after: f['after'] as String?,
    fromStart: f['fromStart'] == true, fromMinutes: _int(f['fromMinutes']) ?? 0, toMinutes: _int(f['toMinutes']) ?? 60,
    from: _time(f['from']), to: _time(f['to']),
    conditions: [for (final c in f['conditions'] is List ? f['conditions'] as List : const []) if (c is Map) ContextCondition.fromFields(c.cast<String, Object?>())],
  );

  /// Why it cannot work (null: it can).
  String? get problem {
    if (days.any((d) => !rotaDays.contains(d) && !weekdays.contains(d))) return 'days: shift, off1, off2, mon … sun';
    if (conditions.any((c) => c.match.isEmpty)) return 'a condition names its events (match)';
    return switch (type) {
      ContextRuleType.window => start == null || end == null ? 'a window has a start and an end (18:00)' : null,
      ContextRuleType.event => match == null && after == null
          ? 'an event rule names its events (match) or a context (after)'
          : toMinutes <= fromMinutes || toMinutes - fromMinutes > 7 * 1440 ? 'toMinutes comes after fromMinutes (within a week)' : null,
      ContextRuleType.range => from == null || to == null || !to!.isAfter(from!) ? 'a range has a from and a later to' : null,
    };
  }

  static String _span(int m) => m == 0 ? '' : m.abs() % 60 == 0 ? '${m ~/ 60} h' : m.abs() < 60 ? '$m min' : '${m ~/ 60} h ${m.abs() % 60} min';

  /// "18:00–22:30 on off1, off2"; "from 20 min to 3 h after coffee".
  String get text {
    final when = switch (type) {
      ContextRuleType.window => '${start == null ? '?' : ClockTime.text(start!)}–${end == null ? '?' : ClockTime.text(end!)}',
      ContextRuleType.event => '${fromMinutes == 0 ? '' : 'from ${_span(fromMinutes)} '}to ${_span(toMinutes)} after ${after == null ? '${match ?? '?'}${fromStart ? ' starts' : ''}' : 'another context'}',
      ContextRuleType.range => 'set by hand',
    };
    return [
      when,
      if (days.isNotEmpty) 'on ${days.join(', ')}',
      if (conditions.isNotEmpty) 'if ${conditions.map((c) => c.text).join(' and ')}',
    ].join(' ');
  }
}

/// A context: what a stretch of time is good for (LETR: Location, Energy,
/// Time, Resources), and when it holds. One with an energy [tier] (or none of
/// the energy fields) says what the time is; one with a [tierDelta] changes
/// what others say (coffee: one tier better).
@freezed
abstract class LetrContext with _$LetrContext {
  const LetrContext._();

  const factory LetrContext({
    required String id,
    required String name,

    /// `#rrggbb`.
    required String color,

    /// Where contexts overlap, the higher one decides.
    @Default(0) int priority,
    String? location,

    /// Energy 1 (peak) … 5 (trough).
    int? tier,

    /// −2 … 2; negative is better.
    int? tierDelta,

    /// The stretch of uninterrupted time to count on, in minutes.
    int? minBlockMinutes,

    /// Things may come up: interruptible work only.
    bool? interruptible,
    @Default(<String>[]) List<String> resources,
    @Default(<ContextRule>[]) List<ContextRule> rules,

    /// Stretches it does not hold for, whatever the rules say.
    @Default(<({DateTime from, DateTime to})>[]) List<({DateTime from, DateTime to})> except,

    /// Shown, but the scheduler does not go by it.
    @Default(false) bool advisory,
    @Default(true) bool enabled,
    @Default('') String notes,

    /// `operator` or `tucson`, and TUCSON's reason.
    @Default('operator') String by,
    @Default('') String reason,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) = _LetrContext;

  bool get isModifier => tierDelta != null && tier == null;

  static const colors = ['#F2B84B', '#4FB286', '#4C8DD6', '#8A7BD1', '#8D6E63', '#5E6B78', '#D96C8A', '#3FA7B5'];

  /// The colour a new context of energy [tier] gets.
  static String colorFor(int? tier) => tier == null ? colors[5] : colors[(tier - 1).clamp(0, 4)];

  Map<String, Object?> toFields() => {
    'name': name, 'color': color, 'priority': priority,
    'location': ?location, 'tier': ?tier, 'tierDelta': ?tierDelta, 'minBlockMinutes': ?minBlockMinutes, 'interruptible': ?interruptible,
    if (resources.isNotEmpty) 'resources': resources,
    'rules': [for (final r in rules) r.toFields()],
    if (except.isNotEmpty) 'except': [for (final e in except) {'from': e.from, 'to': e.to}],
    if (advisory) 'advisory': true,
    'enabled': enabled, 'notes': notes, 'by': by, 'reason': reason, 'createdAt': createdAt, 'updatedAt': updatedAt,
  };

  static LetrContext fromFields(String id, Map<String, Object?> f) => LetrContext(
    id: id,
    name: f['name'] is String ? f['name'] as String : 'Context',
    color: f['color'] is String ? f['color'] as String : colorFor(_int(f['tier'])),
    priority: _int(f['priority']) ?? 0,
    location: f['location'] as String?,
    tier: _int(f['tier'])?.clamp(1, 5), tierDelta: _int(f['tierDelta'])?.clamp(-2, 2),
    minBlockMinutes: _int(f['minBlockMinutes']), interruptible: f['interruptible'] as bool?,
    resources: _strings(f['resources']),
    rules: [for (final r in f['rules'] is List ? f['rules'] as List : const []) if (r is Map) ContextRule.fromFields(r.cast<String, Object?>())],
    except: [
      for (final e in f['except'] is List ? f['except'] as List : const [])
        if (e is Map) if ((_time(e['from']), _time(e['to'])) case (final from?, final to?) when to.isAfter(from)) (from: from, to: to),
    ],
    advisory: f['advisory'] == true, enabled: f['enabled'] != false,
    notes: f['notes'] is String ? f['notes'] as String : '',
    by: f['by'] is String ? f['by'] as String : 'operator', reason: f['reason'] is String ? f['reason'] as String : '',
    createdAt: _time(f['createdAt']), updatedAt: _time(f['updatedAt']),
  );

  String? get problem {
    if (name.trim().isEmpty) return 'a context has a name';
    if (!RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(color)) return 'color: #rrggbb';
    for (final r in rules) {
      if (r.problem case final p?) return p;
      if (r.after == id) return 'a context cannot follow itself';
    }
    return null;
  }

  /// "energy 1 · home · 90 min at a stretch".
  String get properties => [
    if (tier != null) 'energy $tier',
    if (tierDelta case final d? when tier == null) 'energy ${d.abs()} ${d < 0 ? 'better' : 'worse'}',
    ?location,
    if (minBlockMinutes case final m?) '$m min at a stretch',
    if (interruptible == true) 'interruptible work only',
    ...resources,
  ].join(' · ');
}

/// What all contexts share (`tucson_contexts/settings`): the rota's marker,
/// his time zone, and how Sessions go in.
class ContextSettings {
  const ContextSettings({
    this.utcOffsetMinutes = 480, this.shiftTitlePrefix = 'Shift', this.shiftCalendarId, this.offDay1Start = 0,
    this.bufferMinutes = 0, this.areaCalendars = const {}, this.defaultCalendar = 'primary',
  });

  static const docId = 'settings';

  /// His time zone as a fixed offset (Singapore: +08:00, no DST).
  final int utcOffsetMinutes;

  /// A day with an event whose title starts with this (in [shiftCalendarId],
  /// when given) is a shift day; the next is off-shift day 1, then day 2.
  final String shiftTitlePrefix;
  final String? shiftCalendarId;

  /// Off-shift day 1 starts late (he comes home from the shift): minutes.
  final int offDay1Start;

  /// Kept free around every event when Sessions are scheduled.
  final int bufferMinutes;

  /// Area (`project`, `admin`, …) → the calendar its Sessions go in.
  final Map<String, String> areaCalendars;
  final String defaultCalendar;

  Duration get offset => Duration(minutes: utcOffsetMinutes);
  String calendarFor(String area) => areaCalendars[area] ?? defaultCalendar;

  Map<String, Object?> toFields() => {
    'utcOffsetMinutes': utcOffsetMinutes, 'shiftTitlePrefix': shiftTitlePrefix, 'shiftCalendarId': ?shiftCalendarId,
    'offDay1Start': offDay1Start, 'bufferMinutes': bufferMinutes, 'areaCalendars': areaCalendars, 'defaultCalendar': defaultCalendar,
  };

  static ContextSettings fromFields(Map<String, Object?> f) => ContextSettings(
    utcOffsetMinutes: _int(f['utcOffsetMinutes']) ?? 480,
    shiftTitlePrefix: f['shiftTitlePrefix'] is String ? f['shiftTitlePrefix'] as String : 'Shift',
    shiftCalendarId: f['shiftCalendarId'] as String?,
    offDay1Start: ClockTime.parse(f['offDay1Start']) ?? 0,
    bufferMinutes: _int(f['bufferMinutes']) ?? 0,
    areaCalendars: f['areaCalendars'] is Map ? {for (final e in (f['areaCalendars'] as Map).entries) '${e.key}': '${e.value}'} : const {},
    defaultCalendar: f['defaultCalendar'] is String ? f['defaultCalendar'] as String : 'primary',
  );
}

/// [title] is one of the events [match] names: terms split by commas, each
/// matching when every word of it begins a word of the title ("nap, light
/// exercise"; a trailing `*` is allowed and means the same).
bool eventMatches(String match, String title) {
  final words = title.toLowerCase().split(RegExp(r'[^\p{L}\p{N}]+', unicode: true));
  return match.toLowerCase().split(',').any((term) {
    final wanted = term.split(RegExp(r'[^\p{L}\p{N}]+', unicode: true)).where((w) => w.isNotEmpty).toList();
    return wanted.isNotEmpty && wanted.every((w) => words.any((x) => x.startsWith(w)));
  });
}

/// A stretch of time over which the contexts stay the same.
class ContextSegment {
  const ContextSegment({
    required this.start, required this.end, this.context, this.modifiers = const [], this.baseTier, this.tier, this.location,
    this.minBlockMinutes, this.interruptible = false, this.resources = const [], this.also = const [], this.why = const [],
  });

  final DateTime start, end;

  /// What the time is (the highest that holds), null when only modifiers do.
  final LetrContext? context;

  /// Those that change it.
  final List<LetrContext> modifiers;

  /// Other contexts that hold beneath [context].
  final List<LetrContext> also;

  /// The energy before and after the [modifiers].
  final int? baseTier, tier;
  final String? location;
  final int? minBlockMinutes;
  final bool interruptible;
  final List<String> resources;

  /// For each context here, why it holds ("coffee at 15:00").
  final List<String> why;

  /// Whose colour it has.
  LetrContext get shown => context ?? modifiers.first;

  bool _same(ContextSegment o) =>
      context?.id == o.context?.id && tier == o.tier && '${modifiers.map((m) => m.id)}' == '${o.modifiers.map((m) => m.id)}' &&
      '${also.map((m) => m.id)}' == '${o.also.map((m) => m.id)}' && '$why' == '${o.why}';

  ContextSegment _until(DateTime t) => ContextSegment(start: start, end: t, context: context, modifiers: modifiers, baseTier: baseTier, tier: tier,
      location: location, minBlockMinutes: minBlockMinutes, interruptible: interruptible, resources: resources, also: also, why: why);
}

class _Span {
  const _Span(this.start, this.end, this.why);
  final int start, end; // UTC ms
  final String why;
}

/// Works out which contexts hold when. Pure; the app and the server use it
/// alike. [nodes] replaces nodes of the plan while something is dragged;
/// [rolloutId] looks at that Rollout's sequence (else what is on the plan).
class ContextResolver {
  ContextResolver(this.data, {Map<String, PlanNode> nodes = const {}, String? rolloutId}) {
    final rollouts = Rollouts(data);
    bool happens(PlanNode n) => rolloutId != null ? rollouts.happensIn(n, rolloutId) : rollouts.stateOf(n) == RolloutState.on;
    for (final old in data.nodes.values) {
      final n = nodes[old.id] ?? old;
      if (n.startAt == null || n.status == NodeStatus.dropped || n.kind == NodeKind.milestone || n.kind == NodeKind.note || !happens(n)) continue;
      _events.add(n);
      if (isShift(n)) _shiftDays.addAll(_daysOf(n));
    }
    _events.sort((a, b) => a.startAt!.compareTo(b.startAt!));
  }

  final PlanData data;
  final _events = <PlanNode>[];
  final _shiftDays = <int>{};
  ContextSettings get settings => data.contextSettings;

  static const _day = 86400000;
  int get _offset => settings.utcOffsetMinutes * 60000;

  /// Local days as numbers (days since 1970).
  int _dayOf(DateTime t) => ((t.millisecondsSinceEpoch + _offset) / _day).floor();
  int _at(int day, int minutes) => day * _day + minutes * 60000 - _offset;

  bool isShift(PlanNode n) =>
      n.isCalendarEvent && n.title.trim().toLowerCase().startsWith(settings.shiftTitlePrefix.toLowerCase()) &&
      (settings.shiftCalendarId == null || n.calendarId == settings.shiftCalendarId);

  /// A context depends on [n]: its times decide when one holds.
  bool matters(PlanNode n) => isShift(n) || data.contexts.values.any((c) => c.enabled && c.rules.any((r) =>
      r.match != null && eventMatches(r.match!, n.title) || r.conditions.any((x) => eventMatches(x.match, n.title))));

  Iterable<int> _daysOf(PlanNode n) sync* {
    final end = n.endAt ?? n.startAt!.add(const Duration(hours: 24));
    // A 24 h shift from 07:00 is the day it starts on; the next is day 1 off.
    for (var t = n.startAt!; t.isBefore(end); t = t.add(const Duration(days: 1))) {
      yield _dayOf(t);
    }
  }

  String _rota(int day) => _shiftDays.contains(day) ? 'shift' : _shiftDays.contains(day - 1) ? 'off1' : 'off2';

  /// `shift`, `off1` or `off2` for the local day of [t].
  String rotaDay(DateTime t) => _rota(_dayOf(t));

  bool _dayFits(List<String> days, int day) {
    if (days.isEmpty) return true;
    final rota = days.where(ContextRule.rotaDays.contains), week = days.where(ContextRule.weekdays.contains);
    return (rota.isEmpty || rota.contains(_rota(day))) && (week.isEmpty || week.contains(ContextRule.weekdays[(day + 3) % 7]));
  }

  static int _ms(DateTime t) => t.millisecondsSinceEpoch;
  static int _end(PlanNode n) => _ms(n.endAt ?? n.startAt!.add(const Duration(minutes: 30)));
  static bool _long(PlanNode n) => _end(n) - _ms(n.startAt!) >= 20 * 3600000;

  /// Events by the match that names them (in order; not all-day ones).
  final _named = <String, List<PlanNode>>{};

  Iterable<PlanNode> _matching(String match, String? calendarId, int from, int to) =>
      (_named[match] ??= [for (final n in _events) if (!_long(n) && eventMatches(match, n.title)) n])
          .where((n) => _end(n) > from && _ms(n.startAt!) < to && (calendarId == null || n.calendarId == calendarId));

  String _clock(int ms) {
    final m = ((ms + _offset) % _day) ~/ 60000;
    return ClockTime.text(m);
  }

  /// [spans] where [c] holds too.
  List<_Span> _under(List<_Span> spans, ContextCondition c) {
    final out = <_Span>[];
    for (final s in spans) {
      for (var day = ((s.start + _offset) / _day).floor(); _at(day, 0) < s.end; day++) {
        final a = math.max(s.start, _at(day, 0)), b = math.min(s.end, _at(day + 1, 0));
        int? holds; // from when, that day
        String? by;
        if (c.sameDay) {
          final from = _at(day, c.startFrom ?? 0), to = _at(day, c.startTo ?? 1440);
          final e = _matching(c.match, null, from, to).where((n) => _ms(n.startAt!) >= from && _ms(n.startAt!) < to).firstOrNull;
          if (e != null) (holds, by) = (_at(day, 0), '${e.title} at ${_clock(_ms(e.startAt!))}');
        } else {
          for (final e in _matching(c.match, null, _at(day, 0), b)) {
            if (_end(e) < b && (holds == null || _end(e) < holds)) (holds, by) = (_end(e), '${e.title} at ${_clock(_ms(e.startAt!))}');
          }
        }
        if (c.not) {
          final until = holds == null ? b : math.min(b, holds);
          if (until > a) out.add(_Span(a, until, '${s.why}, ${c.text}'));
        } else if (holds != null && holds < b) {
          out.add(_Span(math.max(a, holds), b, '${s.why}, $by'));
        }
      }
    }
    // Days that follow on join up again.
    out.sort((x, y) => x.start.compareTo(y.start));
    final joined = <_Span>[];
    for (final s in out) {
      if (joined.isNotEmpty && joined.last.end == s.start && joined.last.why == s.why) {
        joined.last = _Span(joined.last.start, s.end, s.why);
      } else {
        joined.add(s);
      }
    }
    return joined;
  }

  List<_Span> _rule(ContextRule r, int from, int to, Map<String, List<_Span>> known) {
    if (r.problem != null) return const [];
    var spans = <_Span>[];
    switch (r.type) {
      case ContextRuleType.window:
        final length = r.end! > r.start! ? r.end! - r.start! : r.end! + 1440 - r.start!;
        for (var day = ((from + _offset) / _day).floor() - 1; _at(day, 0) < to; day++) {
          if (!_dayFits(r.days, day)) continue;
          var s = _at(day, r.start!);
          final e = _at(day, r.start! + length);
          if (_rota(day) == 'off1') s = math.max(s, _at(day, settings.offDay1Start));
          if (e > s) spans.add(_Span(s, e, '${ClockTime.text(r.start!)}–${ClockTime.text(r.end!)}${r.days.isEmpty ? '' : ' (${_rota(day)})'}'));
        }
      case ContextRuleType.event:
        final a = r.fromMinutes * 60000, b = r.toMinutes * 60000;
        if (r.after != null) {
          for (final s in known[r.after] ?? const <_Span>[]) {
            final at = r.fromStart ? s.start : s.end;
            spans.add(_Span(at + a, at + b, 'after ${data.contexts[r.after]?.name}'));
          }
        } else {
          for (final e in _matching(r.match!, r.calendarId, from - b - _day, to - a + _day)) {
            final at = r.fromStart ? _ms(e.startAt!) : _end(e);
            if (_dayFits(r.days, ((_ms(e.startAt!) + _offset) / _day).floor())) spans.add(_Span(at + a, at + b, '${e.title} at ${_clock(_ms(e.startAt!))}'));
          }
        }
      case ContextRuleType.range:
        spans.add(_Span(_ms(r.from!), _ms(r.to!), 'set by hand'));
    }
    spans = [for (final s in spans) if (s.end > from && s.start < to) s];
    for (final c in r.conditions) {
      spans = _under(spans, c);
    }
    return spans;
  }

  /// The contexts between [from] and [to], in order, without gaps filled in:
  /// where none holds there is no segment. Without [advisory] ones, what the
  /// scheduler goes by.
  List<ContextSegment> segments(DateTime from, DateTime to, {bool advisory = true}) {
    final a = _ms(from), b = _ms(to);
    final all = [for (final c in data.contexts.values) if (c.enabled && c.problem == null && (advisory || !c.advisory)) c];
    // Those that follow another come after it; in a ring, the last has none.
    final known = <String, List<_Span>>{};
    final visiting = <String>{};
    // Wider, so what follows a context that ended before [from] is there.
    final early = a - 7 * _day;
    List<_Span> spansOf(LetrContext c) {
      if (known[c.id] case final s?) return s;
      if (!visiting.add(c.id)) return const [];
      for (final r in c.rules) {
        if (data.contexts[r.after] case final x? when x.enabled) spansOf(x);
      }
      final follows = data.contexts.values.any((x) => x.rules.any((r) => r.after == c.id));
      var spans = [for (final r in c.rules) ..._rule(r, follows ? early : a, b, known)];
      for (final e in c.except) {
        final x = _ms(e.from), y = _ms(e.to);
        spans = [
          for (final s in spans) ...[
            if (s.start < x) _Span(s.start, math.min(s.end, x), s.why),
            if (s.end > y) _Span(math.max(s.start, y), s.end, s.why),
          ],
        ].where((s) => s.end > s.start).toList();
      }
      visiting.remove(c.id);
      return known[c.id] = spans;
    }

    final live = <(LetrContext, _Span)>[for (final c in all) for (final s in spansOf(c)) if (s.end > a && s.start < b) (c, s)];
    if (live.isEmpty) return const [];
    // The higher priority first; then what is set by hand, then what follows
    // an event, then the usual hours; then the newer.
    int rank(LetrContext c) => c.rules.isEmpty ? 0 : c.rules.map((r) => r.type.index).reduce(math.max);
    live.sort((x, y) {
      var c = y.$1.priority.compareTo(x.$1.priority);
      if (c == 0) c = rank(y.$1).compareTo(rank(x.$1));
      if (c == 0) c = (y.$1.createdAt ?? DateTime(0)).compareTo(x.$1.createdAt ?? DateTime(0));
      return c != 0 ? c : x.$1.id.compareTo(y.$1.id);
    });
    final cuts = {a, b, for (final (_, s) in live) ...[math.max(a, s.start), math.min(b, s.end)]}.toList()..sort();
    final byStart = [for (var i = 0; i < live.length; i++) i]..sort((x, y) => live[x].$2.start.compareTo(live[y].$2.start));
    var next = 0;
    final active = <int>[]; // in [live]'s order
    final out = <ContextSegment>[];
    for (var i = 0; i + 1 < cuts.length; i++) {
      final s = cuts[i], e = cuts[i + 1]; // nothing starts or ends between
      final here = <String, (LetrContext, _Span)>{};
      active.removeWhere((x) => live[x].$2.end <= s);
      while (next < byStart.length && live[byStart[next]].$2.start <= s) {
        if (live[byStart[next]].$2.end > s) active.add(byStart[next]);
        next++;
      }
      active.sort();
      for (final x in active) {
        here.putIfAbsent(live[x].$1.id, () => live[x]);
      }
      if (here.isEmpty) continue;
      final base = [for (final l in here.values) if (!l.$1.isModifier) l], mods = [for (final l in here.values) if (l.$1.isModifier) l];
      T? first<T>(T? Function(LetrContext) f) {
        for (final l in base) {
          if (f(l.$1) case final v?) return v;
        }
        for (final l in mods) {
          if (f(l.$1) case final v?) return v;
        }
        return null;
      }

      final baseTier = first((c) => c.tier);
      final delta = mods.fold(0, (d, l) => d + l.$1.tierDelta!).clamp(-2, 2);
      final segment = ContextSegment(
        start: DateTime.fromMillisecondsSinceEpoch(s, isUtc: true), end: DateTime.fromMillisecondsSinceEpoch(e, isUtc: true),
        context: base.firstOrNull?.$1, modifiers: [for (final l in mods) l.$1], also: [for (final l in base.skip(1)) l.$1],
        baseTier: baseTier, tier: baseTier == null ? null : (baseTier + delta).clamp(1, 5),
        location: first((c) => c.location), minBlockMinutes: first((c) => c.minBlockMinutes), interruptible: first((c) => c.interruptible) ?? false,
        resources: {for (final l in here.values) ...l.$1.resources}.toList(),
        why: [for (final l in [...base, ...mods]) '${l.$1.name}: ${l.$2.why}'],
      );
      if (out.isNotEmpty && out.last.end == segment.start && out.last._same(segment)) {
        out.last = out.last._until(segment.end);
      } else {
        out.add(segment);
      }
    }
    return out;
  }

  ContextSegment? at(DateTime t, {bool advisory = true}) =>
      segments(t, t.add(const Duration(minutes: 1)), advisory: advisory).firstOrNull;
}
