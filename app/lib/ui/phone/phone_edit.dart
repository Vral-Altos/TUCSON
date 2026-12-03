import 'package:flutter/foundation.dart';

/// The Event open on a phone: shared by the sheet (its fields) and the
/// canvas (its grab handles). [nodeId] is null for a new one, which the
/// canvas draws as a draft at [laneY] until it is saved.
@immutable
class PhoneEdit {
  const PhoneEdit({this.nodeId, required this.start, required this.end, this.laneY = 0, this.seq = 0});

  final String? nodeId;
  final DateTime start, end;
  final double laneY;

  /// Which opening this is (a new sheet for each, even for the same Event).
  final int seq;

  bool get isNew => nodeId == null;

  PhoneEdit withTimes(DateTime start, DateTime end) => PhoneEdit(nodeId: nodeId, start: start, end: end, laneY: laneY, seq: seq);

  @override
  bool operator ==(Object other) =>
      other is PhoneEdit && other.nodeId == nodeId && other.start == start && other.end == end && other.laneY == laneY && other.seq == seq;

  @override
  int get hashCode => Object.hash(nodeId, start, end, laneY, seq);
}

/// A typed time of day, read leniently: "930", "0930", "9:30", "9.30",
/// "21:30", "21", "9p", "9:30pm", "12a". Null when it can't be read.
({int hour, int minute})? parseClock(String input) {
  final s = input.trim().toLowerCase().replaceAll(' ', '');
  final m = RegExp(r'^(\d{1,4})(?:[:.h](\d{2}))?(a|am|p|pm)?$').firstMatch(s);
  if (m == null) return null;
  final digits = m.group(1)!;
  int h, min;
  if (m.group(2) != null) {
    if (digits.length > 2) return null;
    h = int.parse(digits);
    min = int.parse(m.group(2)!);
  } else if (digits.length <= 2) {
    h = int.parse(digits);
    min = 0;
  } else {
    h = int.parse(digits.substring(0, digits.length - 2));
    min = int.parse(digits.substring(digits.length - 2));
  }
  final suffix = m.group(3);
  if (suffix != null) {
    if (h < 1 || h > 12) return null;
    h = h % 12 + (suffix.startsWith('p') ? 12 : 0);
  }
  if (h > 23 || min > 59) return null;
  return (hour: h, minute: min);
}
