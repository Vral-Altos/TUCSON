import 'models.dart';

/// One line typed into the quick-entry box, parsed. Anything that is not a
/// recognised token stays in the title, so typing never loses words.
///
///     #task #m #ms         kind (aliases, or any prefix of a kind's name)
///     !  !!  !!!  !1..!3   priority
///     @today @tmr @fri @21/11 @21/11/2027   date
///     @14 @14:30 @2pm @9-11 @9am-12:30pm @14:00-15:30   time or time range
///     ~45m ~1h30m ~2h ~1d  duration
///     ^fri ^21/11 ^tmr     due (end of that day)
///     ?rain ?default       Rollout (a prefix of a word in its name)
///     +work +none          calendar (a prefix of its name; `none`: plan only)
class QuickEntry {
  const QuickEntry({
    required this.title,
    this.kind,
    this.form,
    this.priority,
    this.startAt,
    this.endAt,
    this.dueAt,
    this.duration,
    this.calendar,
    this.rollout,
  });

  final String title;
  final NodeKind? kind;

  /// A Deliverable typed as `#feature` or `#deadline`.
  final DeliverableForm? form;
  final int? priority;
  final DateTime? startAt;
  final DateTime? endAt;
  final DateTime? dueAt;

  /// The `~…` duration typed, if any (also applied to [endAt]).
  final Duration? duration;

  /// The `+…` calendar typed (lower case, without the `+`), if any; the app
  /// matches it to a calendar's name. `none`: no calendar.
  final String? calendar;

  /// The `?…` Rollout typed (lower case, without the `?`), if any.
  final String? rollout;

  bool get hasTime => startAt != null;

  /// Parses [input]. [now] decides "today" and weekday names; [day] (default
  /// [now]'s day) is the date a bare time like `@14` falls on — the day under
  /// the cursor on the timescale. A start without an end lasts [duration]
  /// (`~…`) or [defaultDuration]; point kinds (milestones) get no end unless a
  /// range is typed.
  static QuickEntry parse(
    String input, {
    required DateTime now,
    DateTime? day,
    NodeKind? kindHint,
    Duration defaultDuration = const Duration(hours: 1),
  }) {
    final words = <String>[];
    NodeKind? kind;
    DeliverableForm? form;
    int? priority;
    DateTime? date;
    ({int start, int? end})? minutes; // minutes after midnight
    Duration? duration;
    DateTime? due;
    String? calendar, rollout;
    final today = DateTime(now.year, now.month, now.day);

    for (final token in input.trim().split(RegExp(r'\s+'))) {
      if (token.isEmpty) continue;
      if (token.length > 1 && token.startsWith('#')) {
        final (k, f) = _kind(token.substring(1).toLowerCase());
        if (k != null) {
          (kind, form) = (k, f);
          continue;
        }
      }
      if (RegExp(r'^!{1,3}$').hasMatch(token)) {
        priority = token.length;
        continue;
      }
      if (RegExp(r'^![1-3]$').hasMatch(token)) {
        priority = int.parse(token.substring(1));
        continue;
      }
      if (token.length > 1 && token.startsWith('@')) {
        final body = token.substring(1).toLowerCase();
        final d = _date(body, today);
        if (d != null) {
          date = d;
          continue;
        }
        final t = _timeRange(body);
        if (t != null) {
          minutes = t;
          continue;
        }
      }
      if (token.length > 1 && token.startsWith('~')) {
        final d = parseDuration(token.substring(1).toLowerCase());
        if (d != null) {
          duration = d;
          continue;
        }
      }
      if (token.length > 1 && token.startsWith('^')) {
        final d = _date(token.substring(1).toLowerCase(), today);
        if (d != null) {
          due = DateTime(d.year, d.month, d.day, 23, 59);
          continue;
        }
      }
      if (RegExp(r'^\?[A-Za-z][\w.-]*$').hasMatch(token)) {
        rollout = token.substring(1).toLowerCase();
        continue;
      }
      if (RegExp(r'^\+[A-Za-z][\w.-]*$').hasMatch(token)) {
        calendar = token.substring(1).toLowerCase();
        continue;
      }
      words.add(token);
    }

    final effectiveKind = kind ?? kindHint;
    DateTime? start, end;
    if (minutes != null) {
      final base = date ?? (day == null ? today : DateTime(day.year, day.month, day.day));
      start = base.add(Duration(minutes: minutes.start));
      if (minutes.end != null) {
        var e = base.add(Duration(minutes: minutes.end!));
        if (!e.isAfter(start)) e = e.add(const Duration(days: 1)); // 22-1 runs past midnight
        end = e;
      }
    } else if (date != null) {
      // A date alone: the whole day (or the day's start, for a point).
      start = date;
      if (effectiveKind?.isPoint != true && duration == null) end = date.add(const Duration(days: 1));
    }
    if (start != null && end == null && effectiveKind?.isPoint != true) {
      end = start.add(duration ?? defaultDuration);
    }

    return QuickEntry(
      title: words.join(' '),
      kind: kind,
      form: form,
      priority: priority,
      startAt: start,
      endAt: end,
      dueAt: due,
      duration: duration,
      calendar: calendar,
      rollout: rollout,
    );
  }

  static const _aliases = {
    'g': NodeKind.goal,
    'p': NodeKind.project,
    'proj': NodeKind.project,
    'm': NodeKind.milestone,
    'ms': NodeKind.milestone,
    'sg': NodeKind.subgoal,
    'del': NodeKind.deliverable,
    'st': NodeKind.stratagem,
    't': NodeKind.task,
    's': NodeKind.session,
    'e': NodeKind.event,
    'ev': NodeKind.event,
    'd': NodeKind.decision,
    'if': NodeKind.decision,
    'n': NodeKind.note,
  };

  static (NodeKind?, DeliverableForm?) _kind(String s) {
    if (s == 'f' || s.length > 1 && 'feature'.startsWith(s)) return (NodeKind.deliverable, DeliverableForm.feature);
    if (s == 'dl' || s.length > 2 && 'deadline'.startsWith(s)) return (NodeKind.deliverable, DeliverableForm.deadline);
    final alias = _aliases[s];
    if (alias != null) return (alias, null);
    for (final k in NodeKind.values) {
      if (k.name.startsWith(s)) return (k, null);
    }
    return (null, null);
  }

  static const _weekdays = ['mon', 'tue', 'wed', 'thu', 'fri', 'sat', 'sun'];

  static DateTime? _date(String s, DateTime today) {
    switch (s) {
      case 'today' || 'tod':
        return today;
      case 'tmr' || 'tom' || 'tomorrow' || 'tmrw':
        return today.add(const Duration(days: 1));
    }
    for (var i = 0; i < 7; i++) {
      final name = _weekdays[i];
      if (s.length >= 3 && name.startsWith(s.substring(0, 3)) && _weekdayWord(s, i)) {
        // The next such day, today included.
        final ahead = (i + 1 - today.weekday) % 7;
        return today.add(Duration(days: ahead));
      }
    }
    final m = RegExp(r'^(\d{1,2})/(\d{1,2})(?:/(\d{2}|\d{4}))?$').firstMatch(s);
    if (m != null) {
      final d = int.parse(m[1]!), mo = int.parse(m[2]!);
      if (d < 1 || d > 31 || mo < 1 || mo > 12) return null;
      var y = m[3] == null ? today.year : int.parse(m[3]!);
      if (y < 100) y += 2000;
      var result = DateTime(y, mo, d);
      if (result.day != d) return null; // 31/02
      // Without a year, a date already past this year means next year.
      if (m[3] == null && result.isBefore(today)) result = DateTime(y + 1, mo, d);
      return result;
    }
    return null;
  }

  static const _fullDays = ['monday', 'tuesday', 'wednesday', 'thursday', 'friday', 'saturday', 'sunday'];

  static bool _weekdayWord(String s, int i) => _fullDays[i].startsWith(s) || s == _weekdays[i];

  /// "14", "14:30", "2pm", "2:30pm", "9-11", "9am-12:30pm", "14:00-15:30".
  static ({int start, int? end})? _timeRange(String s) {
    final parts = s.split('-');
    if (parts.length > 2) return null;
    final endMeridiem = parts.length == 2 ? RegExp(r'(am|pm)$').firstMatch(parts[1])?.group(1) : null;
    final start = _time(parts[0], fallbackMeridiem: endMeridiem);
    if (start == null) return null;
    if (parts.length == 1) return (start: start, end: null);
    final end = _time(parts[1]);
    if (end == null) return null;
    return (start: start, end: end);
  }

  static int? _time(String s, {String? fallbackMeridiem}) {
    final m = RegExp(r'^(\d{1,2})(?::?(\d{2}))?(am|pm)?$').firstMatch(s);
    if (m == null) return null;
    var h = int.parse(m[1]!);
    final min = m[2] == null ? 0 : int.parse(m[2]!);
    final meridiem = m[3] ?? fallbackMeridiem;
    if (min > 59) return null;
    if (meridiem != null) {
      if (h < 1 || h > 12) return null;
      h = h % 12 + (meridiem == 'pm' ? 12 : 0);
    } else if (h > 24) {
      return null;
    }
    return h * 60 + min; // "1430" reads as 14:30
  }

  /// `45m`, `1h30m`, `2h`, `1d` (a bare number is minutes).
  static Duration? parseDuration(String s) {
    s = s.trim().toLowerCase();
    if (int.tryParse(s) case final n? when n > 0) return Duration(minutes: n);
    final m = RegExp(r'^(?:(\d+)d)?(?:(\d+)h)?(?:(\d+)m)?$').firstMatch(s);
    if (m == null || (m[1] == null && m[2] == null && m[3] == null)) return null;
    final d = Duration(
      days: int.tryParse(m[1] ?? '') ?? 0,
      hours: int.tryParse(m[2] ?? '') ?? 0,
      minutes: int.tryParse(m[3] ?? '') ?? 0,
    );
    return d == Duration.zero ? null : d;
  }
}
