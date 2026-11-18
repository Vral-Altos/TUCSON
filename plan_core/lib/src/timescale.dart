import 'dart:math' as math;

/// The timescale's world x axis: hours since [anchor] × pixels per hour. The
/// anchor is fixed so saved views stay valid.
final DateTime timescaleAnchor = DateTime(2026, 1, 1);

const double minPxPerHour = 0.6; // ~3 months across a wide screen
const double maxPxPerHour = 720; // 12 px a minute

class TimeScale {
  const TimeScale(this.pxPerHour);

  final double pxPerHour;

  static const _msPerHour = 3600000.0;

  double xOf(DateTime t) =>
      (t.millisecondsSinceEpoch - timescaleAnchor.millisecondsSinceEpoch) / _msPerHour * pxPerHour;

  DateTime timeAt(double x) => DateTime.fromMillisecondsSinceEpoch(
    timescaleAnchor.millisecondsSinceEpoch + (x / pxPerHour * _msPerHour).round(),
  );

  double widthOf(Duration d) => d.inMilliseconds / _msPerHour * pxPerHour;

  /// The grid unit times snap to: the smallest friendly step at least 12 px
  /// wide (5 minutes when zoomed in, a day when zoomed out).
  Duration get snapStep {
    for (final s in _snapSteps) {
      if (widthOf(s) >= 12) return s;
    }
    return _snapSteps.last;
  }

  static const _snapSteps = [
    Duration(minutes: 5),
    Duration(minutes: 15),
    Duration(minutes: 30),
    Duration(hours: 1),
    Duration(hours: 3),
    Duration(hours: 6),
    Duration(days: 1),
  ];

  /// [t] rounded to the nearest [step] (local time; day steps snap to midnight).
  static DateTime snap(DateTime t, Duration step) {
    if (step >= const Duration(days: 1)) {
      final day = DateTime(t.year, t.month, t.day);
      return t.difference(day) >= const Duration(hours: 12) ? DateTime(t.year, t.month, t.day + 1) : day;
    }
    final day = DateTime(t.year, t.month, t.day);
    final m = t.difference(day).inMilliseconds;
    final s = step.inMilliseconds;
    return day.add(Duration(milliseconds: ((m / s).round()) * s));
  }

  /// A new scale zoomed by [factor], kept within limits.
  TimeScale zoomed(double factor) =>
      TimeScale((pxPerHour * factor).clamp(minPxPerHour, maxPxPerHour).toDouble());

  /// Ticks between [from] and [to]: minor lines with labels, and major lines
  /// (day starts while hours show; month starts while days show) for the
  /// sticky header's second row.
  TimeTicks ticks(DateTime from, DateTime to) {
    final unit = _unitFor();
    final minor = <Tick>[];
    final major = <Tick>[];
    switch (unit) {
      case _Unit(:final minutes) when minutes != null:
        var day = DateTime(from.year, from.month, from.day);
        while (!day.isAfter(to)) {
          major.add(Tick(day, '${day.day} ${_weekday(day)}', major: true));
          for (var m = 0; m < 24 * 60; m += minutes) {
            final t = DateTime(day.year, day.month, day.day, 0, m);
            if (t.isBefore(from) || t.isAfter(to)) continue;
            minor.add(Tick(t, _hhmm(t), major: m == 0));
          }
          day = DateTime(day.year, day.month, day.day + 1);
        }
      case _Unit(:final days) when days != null:
        var month = DateTime(from.year, from.month);
        while (!month.isAfter(to)) {
          major.add(Tick(month, '${_months[month.month - 1]} ${month.year}', major: true));
          month = DateTime(month.year, month.month + 1);
        }
        var day = DateTime(from.year, from.month, from.day);
        if (days == 7) day = day.subtract(Duration(days: day.weekday - 1)); // Mondays
        while (!day.isAfter(to)) {
          if (!day.isBefore(DateTime(from.year, from.month, from.day))) {
            final keep = days == 1 || days == 7 || (day.day - 1) % days == 0;
            if (keep) {
              minor.add(Tick(day, days == 1 ? '${day.day} ${_weekday(day)}' : '${day.day}', major: day.day == 1));
            }
          }
          day = DateTime(day.year, day.month, day.day + (days == 7 ? 7 : 1));
        }
      default:
        var month = DateTime(from.year, from.month);
        var year = DateTime(from.year);
        while (!year.isAfter(to)) {
          major.add(Tick(year, '${year.year}', major: true));
          year = DateTime(year.year + 1);
        }
        while (!month.isAfter(to)) {
          minor.add(Tick(month, _months[month.month - 1], major: month.month == 1));
          month = DateTime(month.year, month.month + 1);
        }
    }
    return TimeTicks(minor: minor, major: major, showsHours: unit.minutes != null);
  }

  _Unit _unitFor() {
    const minLabelPx = 52.0;
    for (final m in const [5, 10, 15, 30, 60, 120, 180, 360, 720]) {
      if (widthOf(Duration(minutes: m)) >= minLabelPx) return _Unit(minutes: m);
    }
    for (final d in const [1, 2, 7]) {
      if (widthOf(Duration(days: d)) >= minLabelPx * (d == 1 ? 1.3 : 1)) return _Unit(days: d);
    }
    return const _Unit();
  }

  static String _hhmm(DateTime t) =>
      '${t.hour.toString().padLeft(2, '0')}${t.minute.toString().padLeft(2, '0')}';

  static const _weekdays = ['MON', 'TUE', 'WED', 'THU', 'FRI', 'SAT', 'SUN'];
  static const _months = ['JAN', 'FEB', 'MAR', 'APR', 'MAY', 'JUN', 'JUL', 'AUG', 'SEP', 'OCT', 'NOV', 'DEC'];

  static String _weekday(DateTime t) => _weekdays[t.weekday - 1];
}

class _Unit {
  const _Unit({this.minutes, this.days});
  final int? minutes;
  final int? days;
}

class Tick {
  const Tick(this.time, this.label, {this.major = false});
  final DateTime time;
  final String label;
  final bool major;
}

class TimeTicks {
  const TimeTicks({required this.minor, required this.major, required this.showsHours});
  final List<Tick> minor;
  final List<Tick> major;

  /// Minor ticks are times of day (else days or months).
  final bool showsHours;
}

/// A rectangle in world space, independent of any UI library.
class Box {
  const Box(this.left, this.top, this.width, this.height);
  final double left, top, width, height;
  double get right => left + width;
  double get bottom => top + height;
  bool overlaps(Box o, {double gap = 0}) =>
      left < o.right + gap && o.left < right + gap && top < o.bottom + gap && o.top < bottom + gap;
}

/// Gives each unplaced timed item a lane (a y) that does not overlap anything
/// already placed or packed, lowest lane first, in start order. [fixed] are
/// the boxes of placed items; [items] the unplaced ones' x spans by id.
/// Returns id → top.
Map<String, double> packLanes({
  required List<Box> fixed,
  required Map<String, ({double left, double right})> items,
  required double laneHeight,
  required double itemHeight,
  double top = 0,
  double gap = 6,
}) {
  // Items go in start order, so a lane is free for an item when its last
  // packed item ends before the item starts: one number per lane. Placed
  // boxes (few) are checked directly.
  final laneRight = <double>[];
  final result = <String, double>{};
  final order = items.entries.toList()..sort((a, b) => a.value.left.compareTo(b.value.left));
  for (final MapEntry(key: id, value: span) in order) {
    final width = math.max(span.right - span.left, 1.0);
    for (var lane = 0; ; lane++) {
      if (lane == laneRight.length) laneRight.add(double.negativeInfinity);
      if (laneRight[lane] + gap > span.left) continue;
      final y = top + lane * laneHeight;
      final box = Box(span.left, y, width, itemHeight);
      if (fixed.any((t) => t.overlaps(box, gap: gap))) continue;
      laneRight[lane] = span.left + width;
      result[id] = y;
      break;
    }
  }
  return result;
}
