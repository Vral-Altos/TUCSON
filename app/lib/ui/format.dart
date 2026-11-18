import 'package:plan_core/plan_core.dart';

const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const _months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];

String two(int v) => v.toString().padLeft(2, '0');

String formatTime(DateTime t) => '${two(t.hour)}:${two(t.minute)}';

/// "Wed 18 Nov" (with the year when it is not this year).
String formatDay(DateTime t, {DateTime? now}) {
  final n = now ?? DateTime.now();
  final base = '${_days[t.weekday - 1]} ${t.day} ${_months[t.month - 1]}';
  return t.year == n.year ? base : '$base ${t.year}';
}

String formatDateTime(DateTime t) => '${formatDay(t)} ${formatTime(t)}';

bool _midnight(DateTime t) => t.hour == 0 && t.minute == 0;

/// A span, compactly: "Wed 18 Nov 14:00–15:30", "Wed 18 Nov" (a whole day),
/// "18 Nov → 21 Nov". Without the day: "14:00–15:30".
String formatSpan(DateTime start, DateTime? end, {bool withDay = true}) {
  if (end == null) return withDay ? formatDateTime(start) : formatTime(start);
  final sameDay = start.year == end.year && start.month == end.month && start.day == end.day;
  final wholeDays = _midnight(start) && _midnight(end) && end.isAfter(start);
  if (wholeDays) {
    final days = end.difference(start).inHours ~/ 24;
    if (days <= 1) return formatDay(start);
    return '${formatDay(start)} → ${formatDay(end.subtract(const Duration(days: 1)))}';
  }
  if (sameDay) {
    final hm = '${formatTime(start)}–${formatTime(end)}';
    return withDay ? '${formatDay(start)} $hm' : hm;
  }
  return '${formatDateTime(start)} → ${formatDateTime(end)}';
}

String formatDuration(Duration d) {
  if (d.inMinutes < 60) return '${d.inMinutes}m';
  if (d.inHours < 24) return d.inMinutes % 60 == 0 ? '${d.inHours}h' : '${d.inHours}h ${d.inMinutes % 60}m';
  return d.inHours % 24 == 0 ? '${d.inDays}d' : '${d.inDays}d ${d.inHours % 24}h';
}

/// A time typed into a field ("fri 14:00", "tmr 9-11", "21/11", "1430"),
/// read with the quick-entry grammar. [day] is the date a bare time falls on.
/// Null when nothing in it is a time or date.
({DateTime at, DateTime? until, bool hasTime})? parseWhen(String text, {required DateTime now, DateTime? day}) {
  final tokens = text.trim().split(RegExp(r'[\s,]+')).where((t) => t.isNotEmpty).toList();
  if (tokens.isEmpty) return null;
  final q = QuickEntry.parse(tokens.map((t) => t.startsWith('@') ? t : '@$t').join(' '),
      now: now, day: day, kindHint: NodeKind.milestone);
  if (q.startAt == null || q.title.isNotEmpty) return null;
  final timeLike = RegExp(r'^@?\d{1,2}(:?\d{2})?(am|pm)?(-.+)?$', caseSensitive: false);
  return (at: q.startAt!, until: q.endAt, hasTime: tokens.any(timeLike.hasMatch));
}

/// How long ago, briefly: "now", "4m", "3h", "2d", else the day.
String formatAgo(DateTime t, {DateTime? now}) {
  final d = (now ?? DateTime.now()).difference(t);
  if (d.inMinutes < 1) return 'now';
  if (d.inHours < 1) return '${d.inMinutes}m';
  if (d.inDays < 1) return '${d.inHours}h';
  if (d.inDays < 7) return '${d.inDays}d';
  return formatDay(t, now: now);
}
