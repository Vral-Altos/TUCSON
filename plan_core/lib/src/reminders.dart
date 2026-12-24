import 'dart:convert';

import 'package:freezed_annotation/freezed_annotation.dart';

import 'changes.dart';
import 'models.dart';

part 'reminders.freezed.dart';

/// The operator's wall clock (Asia/Singapore): "the day before at 09:00".
const operatorUtcOffset = Duration(hours: 8);

/// What a relative reminder counts back from.
enum ReminderAnchor {
  start,
  end,
  due;

  static ReminderAnchor parse(Object? v) => values.firstWhere((a) => a.name == v, orElse: () => start);
}

/// One push reminder on a node (DECISIONS.md 11/12/26, "Opt-in reminders").
/// Exactly one of three forms:
/// - **before**: [minutes] before the [anchor] (0 = at it), any lead up to
///   [maxMinutes] (a year);
/// - **day at**: [days] before the anchor's day at [clock] (minutes after
///   midnight, the operator's wall clock), e.g. the day before at 09:00;
/// - **at**: an absolute moment.
/// [message] replaces the usual body text.
@freezed
abstract class Reminder with _$Reminder {
  const Reminder._();

  const factory Reminder({
    @Default(ReminderAnchor.start) ReminderAnchor anchor,
    @Default(0) int minutes,
    int? days,
    int? clock,
    DateTime? at,
    String? message,
  }) = _Reminder;

  /// Reminders per node (and per default set).
  static const maxCount = 20;
  static const maxMinutes = 366 * 24 * 60;
  static const maxDays = 366;

  bool get isAbsolute => at != null;
  bool get isDayAt => at == null && days != null && clock != null;

  /// Counts back a fixed lead from its anchor (stale once the anchor passed).
  bool get isBefore => at == null && !isDayAt;

  Map<String, Object?> toFields() => {
    if (at != null)
      'at': at!.toUtc()
    else ...{
      'anchor': anchor.name,
      if (isDayAt) ...{'days': days, 'clock': clock} else 'minutes': minutes,
    },
    if (message != null && message!.trim().isNotEmpty) 'message': message!.trim(),
  };

  /// A stored reminder, a short form (see [parse]) or null when unreadable.
  static Reminder? fromFields(Object? v) {
    if (v is String) return tryParse(v);
    if (v is! Map) return null;
    final f = v.cast<String, Object?>();
    final msg = f['message'] is String && (f['message'] as String).trim().isNotEmpty ? (f['message'] as String).trim() : null;
    final at = f['at'];
    if (at is DateTime) return Reminder(at: at.toUtc(), message: msg);
    if (at is String) {
      final t = _absolute(at);
      return t == null ? null : Reminder(at: t, message: msg);
    }
    final anchor = ReminderAnchor.parse(f['anchor']);
    final days = (f['days'] as num?)?.toInt();
    final clockV = f['clock'];
    final clock = clockV is String ? _clockOf(clockV) : (clockV as num?)?.toInt();
    if (days != null && clock != null) {
      if (days < 0 || days > maxDays || clock < 0 || clock >= 24 * 60) return null;
      return Reminder(anchor: anchor, days: days, clock: clock, message: msg);
    }
    final minutes = (f['minutes'] as num?)?.toInt() ?? 0;
    if (minutes < 0 || minutes > maxMinutes) return null;
    return Reminder(anchor: anchor, minutes: minutes, message: msg);
  }

  /// A list as stored; unreadable entries dropped, at most [maxCount].
  static List<Reminder> listOf(Object? v) => [
    for (final r in (v is List ? v : const [])) ?Reminder.fromFields(r),
  ].take(maxCount).toList();

  /// A list given by a person or an agent: short forms or stored fields;
  /// a [FormatException] for anything unreadable or too many.
  static List<Reminder> parseList(List<Object?> v) {
    if (v.length > maxCount) throw FormatException('at most $maxCount reminders');
    return [for (final x in v) x is String ? parse(x) : (fromFields(x) ?? (throw FormatException('reminder: unreadable $x')))];
  }

  static List<Map<String, Object?>> fieldsOf(List<Reminder> l) => [for (final r in l) r.toFields()];

  static int? _clockOf(String s) {
    final m = RegExp(r'^(\d{1,2}):?(\d{2})$').firstMatch(s.trim());
    if (m == null) return null;
    final h = int.parse(m[1]!), mi = int.parse(m[2]!);
    return h < 24 && mi < 60 ? h * 60 + mi : null;
  }

  /// An ISO date-time; without an offset it is the operator's wall clock.
  static DateTime? _absolute(String s) {
    final t = DateTime.tryParse(s.trim());
    if (t == null) return null;
    final hasZone = RegExp(r'(Z|[+-]\d{2}:?\d{2})$').hasMatch(s.trim());
    return hasZone ? t.toUtc() : DateTime.utc(t.year, t.month, t.day, t.hour, t.minute).subtract(operatorUtcOffset);
  }

  /// The short form: `15m`, `2h`, `1d`, `6w`, `1h30m` (before the start),
  /// followed by `end` or `due` for another anchor; `start` / `end` alone
  /// (at it); `1d@09:00` (days before at a time, `0d@09:00` on the day);
  /// an ISO time `2026-12-20T14:00` (SGT unless it has an offset). A
  /// message follows `: `, e.g. `1d@20:00 due: pack`.
  static Reminder parse(String s) {
    var text = s.trim();
    String? message;
    final colon = text.indexOf(': ');
    if (colon > 0) {
      message = text.substring(colon + 2).trim();
      text = text.substring(0, colon).trim();
      if (message.isEmpty) message = null;
    }
    final lower = text.toLowerCase();
    final abs = RegExp(r'^\d{4}-\d{2}-\d{2}[t ]').hasMatch(lower) ? _absolute(text.replaceFirst(' ', 'T')) : null;
    if (abs != null) return Reminder(at: abs, message: message);
    final words = lower.replaceAll('before', ' ').replaceAll(RegExp(r'\bat\b'), ' ').split(RegExp(r'\s+')).where((w) => w.isNotEmpty).toList();
    var anchor = ReminderAnchor.start;
    words.removeWhere((w) {
      final a = ReminderAnchor.values.where((a) => a.name == w).firstOrNull;
      if (a != null) anchor = a;
      return a != null;
    });
    if (words.isEmpty) return Reminder(anchor: anchor, message: message);
    if (words.length != 1) throw FormatException('reminder: unreadable "$s"');
    final w = words.single;
    final dayAt = RegExp(r'^(\d+)d@(\d{1,2}:?\d{2})$').firstMatch(w);
    if (dayAt != null) {
      final days = int.parse(dayAt[1]!), clock = _clockOf(dayAt[2]!);
      if (clock == null || days > maxDays) throw FormatException('reminder: unreadable "$s"');
      return Reminder(anchor: anchor, days: days, clock: clock, message: message);
    }
    final parts = RegExp(r'(\d+)(w|d|h|m|min)').allMatches(w).toList();
    if (parts.isEmpty || parts.map((m) => m[0]).join() != w) throw FormatException('reminder: unreadable "$s"');
    var minutes = 0;
    for (final m in parts) {
      minutes += int.parse(m[1]!) * switch (m[2]) { 'w' => 7 * 24 * 60, 'd' => 24 * 60, 'h' => 60, _ => 1 };
    }
    if (minutes > maxMinutes) throw FormatException('reminder: at most a year ahead ("$s")');
    return Reminder(anchor: anchor, minutes: minutes, message: message);
  }

  static Reminder? tryParse(String s) {
    try {
      return parse(s);
    } on FormatException {
      return null;
    }
  }

  /// The short form [parse] reads back.
  String get short {
    final tail = message == null ? '' : ': $message';
    if (at != null) {
      final w = at!.toUtc().add(operatorUtcOffset);
      return '${w.year}-${_pad(w.month)}-${_pad(w.day)}T${_pad(w.hour)}:${_pad(w.minute)}$tail';
    }
    final a = anchor == ReminderAnchor.start ? '' : ' ${anchor.name}';
    if (isDayAt) return '${days}d@${_pad(clock! ~/ 60)}:${_pad(clock! % 60)}$a$tail';
    if (minutes == 0) return '${anchor.name}$tail';
    return '${leadShort(minutes)}$a$tail';
  }

  static String _pad(int v) => v.toString().padLeft(2, '0');

  /// `1w2d`, `1h30m`, `15m`.
  static String leadShort(int minutes) {
    final parts = <String>[];
    var m = minutes;
    for (final (unit, size) in const [('w', 10080), ('d', 1440), ('h', 60)]) {
      if (m >= size) {
        parts.add('${m ~/ size}$unit');
        m %= size;
      }
    }
    if (m > 0 || parts.isEmpty) parts.add('${m}m');
    return parts.join();
  }

  /// `1 wk 2 d`, `1 h 30 min`.
  static String leadLabel(int minutes) => leadShort(minutes)
      .replaceAllMapped(RegExp(r'(\d+)([wdhm])'), (m) => '${m[1]} ${switch (m[2]) { 'w' => 'wk', 'd' => 'd', 'h' => 'h', _ => 'min' }} ')
      .trim();

  static const _weekdays = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
  static const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

  /// For people: `15 min before`, `10 min before end`, `At start`,
  /// `Day before at 09:00`, `Wed 17 Dec 14:00`.
  String get label {
    if (at != null) {
      final w = at!.toUtc().add(operatorUtcOffset);
      return '${_weekdays[w.weekday - 1]} ${w.day} ${_months[w.month - 1]} ${_pad(w.hour)}:${_pad(w.minute)}';
    }
    final of = switch (anchor) { ReminderAnchor.start => '', ReminderAnchor.end => ' end', ReminderAnchor.due => ' due' };
    if (isDayAt) {
      final t = '${_pad(clock! ~/ 60)}:${_pad(clock! % 60)}';
      final d = switch (days) { 0 => 'On the day', 1 => 'Day before', _ => '$days days before' };
      return '$d at $t${anchor == ReminderAnchor.start ? '' : ' (${anchor.name})'}';
    }
    if (minutes == 0) return switch (anchor) { ReminderAnchor.start => 'At start', ReminderAnchor.end => 'At end', ReminderAnchor.due => 'When due' };
    return '${leadLabel(minutes)} before$of';
  }

  /// When it fires for [n] (UTC), or null when [n] lacks its anchor.
  DateTime? fireAt(PlanNode n) {
    if (at != null) return at!.toUtc();
    final t = switch (anchor) { ReminderAnchor.start => n.startAt, ReminderAnchor.end => n.endAt ?? n.startAt, ReminderAnchor.due => n.dueAt };
    if (t == null) return null;
    if (isDayAt) {
      final w = t.toUtc().add(operatorUtcOffset);
      return DateTime.utc(w.year, w.month, w.day - days!, 0, clock!).subtract(operatorUtcOffset);
    }
    return t.toUtc().subtract(Duration(minutes: minutes));
  }
}

/// A named set of reminders the operator applies in one tap.
@freezed
abstract class ReminderPreset with _$ReminderPreset {
  const ReminderPreset._();

  const factory ReminderPreset({required String name, @Default(<Reminder>[]) List<Reminder> reminders}) = _ReminderPreset;

  Map<String, Object?> toFields() => {'name': name, 'reminders': Reminder.fieldsOf(reminders)};

  static ReminderPreset? fromFields(Object? v) {
    if (v is! Map || v['name'] is! String || (v['name'] as String).trim().isEmpty) return null;
    return ReminderPreset(name: (v['name'] as String).trim(), reminders: Reminder.listOf(v['reminders']));
  }
}

/// Where a node's reminders come from.
enum ReminderSource {
  /// Set on the node in TUCSON.
  own('TUCSON'),

  /// The event's own reminders in Google Calendar.
  google('Google Calendar'),

  /// Its calendar's default reminders in Google Calendar (only when the
  /// operator turned them on for that calendar).
  googleDefault('Google default'),

  /// TUCSON's default for its calendar.
  calendarDefault('Calendar default'),
  sessionDefault('Session default'),
  deadlineDefault('Deadline default');

  const ReminderSource(this.label);
  final String label;

  bool get isGoogle => this == google || this == googleDefault;
}

/// One reminder of a node at its time.
class ReminderFire {
  const ReminderFire(this.at, this.reminder, this.source);

  /// UTC.
  final DateTime at;
  final Reminder reminder;
  final ReminderSource source;

  /// A deadline's reminder (the `deadlines` preference), else an event's.
  bool isDeadline(PlanNode n) =>
      reminder.isAbsolute ? n.startAt == null && n.dueAt != null : reminder.anchor == ReminderAnchor.due;

  /// Sent this late at most (a sweep's gap, when a tick was missed).
  static const lateLimit = Duration(minutes: 35);

  /// A lead counted back from a start or end is pointless after it.
  static const anchorGrace = Duration(minutes: 2);

  /// Still worth sending at [now] (its time may have passed).
  bool liveAt(DateTime now) {
    if (now.isAfter(at.add(lateLimit))) return false;
    if (reminder.isBefore && reminder.anchor != ReminderAnchor.due) {
      return !now.isAfter(at.add(Duration(minutes: reminder.minutes)).add(anchorGrace));
    }
    return true;
  }

  @override
  String toString() => '${at.toIso8601String()} ${reminder.short} (${source.name})';
}

/// The operator's reminder settings (`users/{uid}/notifyPrefs/tucson`) and
/// the calendars' Google defaults (the mirror's `calendarList`): which
/// reminders each node has, and when the next is due ([remindAt], kept on
/// each node as `remindAt` so the sender queries only what is due).
///
/// A node's TUCSON list is its own [PlanNode.reminders] when set (an empty
/// list: none), else the defaults that apply: its calendar's (an Event), the
/// Session default (an unplaced Session) and the deadline default (anything
/// with a due time). Google's reminders (the event's own popups, and its
/// calendar's defaults when turned on here) are added; the union is deduped
/// by time. Done or dropped nodes have none.
@freezed
abstract class ReminderSettings with _$ReminderSettings {
  const ReminderSettings._();

  const factory ReminderSettings({
    /// TUCSON's default reminders per calendar id.
    @Default(<String, List<Reminder>>{}) Map<String, List<Reminder>> calendars,

    /// Calendars whose Google default reminders count.
    @Default(<String>{}) Set<String> googleDefaults,

    /// Each calendar's default popup reminders in Google (minutes before).
    @Default(<String, List<int>>{}) Map<String, List<int>> googleCalendarDefaults,
    @Default(<Reminder>[]) List<Reminder> sessions,
    @Default(ReminderSettings.defaultDeadlines) List<Reminder> deadlines,
    @Default(<ReminderPreset>[]) List<ReminderPreset> presets,
  }) = _ReminderSettings;

  /// 09:00 the day before and on the day.
  static const defaultDeadlines = [
    Reminder(anchor: ReminderAnchor.due, days: 1, clock: 9 * 60),
    Reminder(anchor: ReminderAnchor.due, days: 0, clock: 9 * 60),
  ];

  /// The preference document's fields.
  static const calendarsKey = 'calendarReminders',
      googleDefaultsKey = 'googleDefaultReminders',
      sessionsKey = 'sessionReminders',
      deadlinesKey = 'deadlineReminders',
      presetsKey = 'reminderPresets';

  /// From the preference document and the mirror's status document.
  factory ReminderSettings.from(Map<String, Object?>? prefs, Map<String, Object?>? calendarStatus) {
    final p = prefs ?? const {};
    final cals = p[calendarsKey];
    return ReminderSettings(
      calendars: {
        if (cals is Map)
          for (final e in cals.entries)
            if (e.value is List) '${e.key}': Reminder.listOf(e.value),
      },
      googleDefaults: {for (final c in (p[googleDefaultsKey] is List ? p[googleDefaultsKey] as List : const [])) if (c is String) c},
      googleCalendarDefaults: {
        for (final c in (calendarStatus?['calendarList'] is List ? calendarStatus!['calendarList'] as List : const []))
          if (c is Map && c['id'] is String && c['defaultReminders'] is List)
            c['id'] as String: [for (final m in c['defaultReminders'] as List) if (m is num) m.toInt()],
      },
      sessions: Reminder.listOf(p[sessionsKey]),
      deadlines: p[deadlinesKey] is List ? Reminder.listOf(p[deadlinesKey]) : defaultDeadlines,
      presets: [for (final x in (p[presetsKey] is List ? p[presetsKey] as List : const [])) ?ReminderPreset.fromFields(x)],
    );
  }

  /// The preference fields (merge them into the document).
  Map<String, Object?> toPrefs() => {
    calendarsKey: {for (final e in calendars.entries) e.key: Reminder.fieldsOf(e.value)},
    googleDefaultsKey: googleDefaults.toList()..sort(),
    sessionsKey: Reminder.fieldsOf(sessions),
    deadlinesKey: Reminder.fieldsOf(deadlines),
    presetsKey: [for (final p in presets) p.toFields()],
  };

  /// Changes when any node's reminders could (not presets): the sender
  /// then re-stamps every node.
  String get signature {
    String list(List<Reminder> l) => l.map((r) => r.short).join(',');
    final cals = calendars.keys.toList()..sort();
    final g = googleDefaults.toList()..sort();
    final gd = [for (final c in g) '$c=${googleCalendarDefaults[c] ?? const []}'];
    return jsonEncode([for (final c in cals) '$c=${list(calendars[c]!)}', gd, list(sessions), list(deadlines)]);
  }

  /// An Event, or work with a Google event: the calendar's defaults apply.
  static bool _onCalendar(PlanNode n) => n.kind == NodeKind.event || n.isFromCalendar;

  /// The defaults that apply to [n] when it has no list of its own.
  List<(Reminder, ReminderSource)> defaultsFor(PlanNode n) => [
    if (_onCalendar(n) && n.calendarId != null)
      for (final r in calendars[n.calendarId] ?? const <Reminder>[]) (r, ReminderSource.calendarDefault),
    if (n.kind == NodeKind.session && !n.isFromCalendar)
      for (final r in sessions) (r, ReminderSource.sessionDefault),
    if (n.dueAt != null)
      for (final r in deadlines) (r, ReminderSource.deadlineDefault),
  ];

  /// TUCSON's reminders of [n]: its own, else the defaults.
  List<(Reminder, ReminderSource)> tucsonFor(PlanNode n) =>
      n.reminders != null ? [for (final r in n.reminders!) (r, ReminderSource.own)] : defaultsFor(n);

  /// Google's reminders of [n] (a mirrored event).
  List<(Reminder, ReminderSource)> googleFor(PlanNode n) => [
    if (_onCalendar(n))
      for (final m in n.googleReminders ?? const <int>[]) (Reminder(minutes: m), ReminderSource.google),
    if (_onCalendar(n) && n.googleDefault && n.calendarId != null && googleDefaults.contains(n.calendarId))
      for (final m in googleCalendarDefaults[n.calendarId] ?? const <int>[]) (Reminder(minutes: m), ReminderSource.googleDefault),
  ];

  /// Every reminder of [n] at its time, earliest first, one per time
  /// (TUCSON's first, so its message wins).
  List<ReminderFire> fires(PlanNode n) {
    if (n.status.isClosed || n.isAgentWork) return const [];
    final byTime = <int, ReminderFire>{};
    for (final (r, src) in [...tucsonFor(n), ...googleFor(n)]) {
      final at = r.fireAt(n);
      if (at != null) byTime.putIfAbsent(at.millisecondsSinceEpoch, () => ReminderFire(at, r, src));
    }
    return byTime.values.toList()..sort((a, b) => a.at.compareTo(b.at));
  }

  /// The time to keep on [n] as `remindAt`: its earliest reminder still
  /// worth sending at [now] (null: none).
  DateTime? remindAt(PlanNode n, DateTime now) => fires(n).where((f) => f.liveAt(now)).firstOrNull?.at;

  /// Its first reminder after [after] (null: none).
  DateTime? nextAfter(PlanNode n, DateTime after) => fires(n).where((f) => f.at.isAfter(after)).firstOrNull?.at;

  /// [change] with `remindAt` set on each node it writes.
  Change stamp(Change change, DateTime now) => Change(change.label, [
    for (final w in change.writes)
      if (w.collection == PlanCollections.nodes && w.after != null)
        DocWrite(w.collection, w.id, before: w.before, after: {
          ...w.after!,
          remindAtField: remindAt(PlanNode.fromFields(w.id, w.after!), now.toUtc()),
        })
      else
        w,
  ]);

  /// The denormalised field on each node document (derived: ignored when
  /// comparing documents).
  static const remindAtField = 'remindAt';
}
