import 'dart:convert';

import 'package:firebase_auth/firebase_auth.dart';
import 'package:http/http.dart' as http;
import 'package:plan_core/plan_core.dart';

/// Moving and resizing Google Calendar events from the canvas (DECISIONS.md
/// 19/11/26, "TUCSON: calendar colours, drag to reschedule, vertical
/// timescale"). The operator's own drag is the approval: the app writes to
/// Calendar API v3 (https://developers.google.com/calendar/api/v3/reference)
/// directly, with the operator's Google token (Firebase Auth's Google
/// provider, scope [CalendarAccess.scope]). Each write is a [CalendarChange]
/// in the undo history: Calendar first, then the event's node.

/// Raised for a write that cannot go ahead; [message] is for the operator.
class CalendarWriteError implements Exception {
  CalendarWriteError(this.message, {this.status});
  final String message;

  /// The HTTP status, when Google answered with one.
  final int? status;
  @override
  String toString() => message;
}

/// Where Calendar tokens come from.
abstract interface class CalendarTokens {
  /// A token, asking Google for one if needed.
  Future<String> token();

  /// The token was refused: ask again next time.
  void forget();
}

/// The operator's Google access token for Calendar: asked for with a popup
/// (Google remembers the consent, so later popups close by themselves) and
/// kept in memory until shortly before it expires.
class CalendarAccess implements CalendarTokens {
  CalendarAccess(this.auth, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final FirebaseAuth auth;
  final DateTime Function() _clock;

  static const scope = 'https://www.googleapis.com/auth/calendar.events';

  /// Emulator builds (E2E): a token the local fake Calendar accepts. Never
  /// read by a live build.
  static const _testToken = String.fromEnvironment('CALENDAR_TEST_TOKEN');
  static const _emulators = bool.fromEnvironment('USE_EMULATORS');

  String? _token;
  DateTime _expires = DateTime(0);

  bool get connected => (_emulators && _testToken.isNotEmpty) || (_token != null && _clock().isBefore(_expires));

  /// A popup when Google must be asked: call it from a click or a drop.
  @override
  Future<String> token() async {
    if (_emulators && _testToken.isNotEmpty) return _testToken;
    if (_token != null && _clock().isBefore(_expires)) return _token!;
    final user = auth.currentUser;
    if (user == null) throw CalendarWriteError('Sign in first.');
    final google = GoogleAuthProvider()
      ..addScope(scope)
      ..setCustomParameters({'login_hint': ?user.email});
    try {
      final cred = await user.reauthenticateWithPopup(google);
      final t = (cred.credential as OAuthCredential?)?.accessToken;
      if (t == null || t.isEmpty) throw CalendarWriteError('Google did not grant Calendar access.');
      _token = t;
      _expires = _clock().add(const Duration(minutes: 50)); // Google's tokens last an hour
      return t;
    } on FirebaseAuthException catch (e) {
      throw CalendarWriteError(switch (e.code) {
        'popup-blocked' => 'The browser blocked Google\'s window: allow pop-ups for TUCSON, then try again.',
        'popup-closed-by-user' || 'cancelled-popup-request' => 'Google Calendar was not connected.',
        _ => 'Google Calendar: ${e.message ?? e.code}',
      });
    }
  }

  @override
  void forget() => _token = null;
}

/// Calendar API v3, from the browser.
class GoogleCalendarClient {
  GoogleCalendarClient(this.access, {http.Client? client, Uri? base})
    : _http = client ?? http.Client(),
      _base = base ?? Uri.parse(const String.fromEnvironment('CALENDAR_API_BASE', defaultValue: 'https://www.googleapis.com/calendar/v3'));

  final CalendarTokens access;
  final http.Client _http;
  final Uri _base;

  static String _e(String s) => Uri.encodeComponent(s);

  Future<Map<String, dynamic>?> _call(String method, String path, {Map<String, String>? query, Object? json, bool retried = false}) async {
    final token = await access.token();
    final uri = _base.replace(path: '${_base.path}$path', queryParameters: query);
    final req = http.Request(method, uri)..headers['Authorization'] = 'Bearer $token';
    if (json != null) {
      req.headers['Content-Type'] = 'application/json';
      req.body = jsonEncode(json);
    }
    final res = await http.Response.fromStream(await _http.send(req));
    if (res.statusCode == 401 && !retried) {
      access.forget();
      return _call(method, path, query: query, json: json, retried: true);
    }
    if (res.statusCode == 204 || (method == 'DELETE' && res.statusCode == 410)) return null;
    final body = res.body.isEmpty ? <String, dynamic>{} : (jsonDecode(res.body) as Map).cast<String, dynamic>();
    if (res.statusCode >= 300) {
      final msg = (body['error'] as Map?)?['message'] ?? res.reasonPhrase;
      throw CalendarWriteError('Google Calendar refused it (HTTP ${res.statusCode}): $msg', status: res.statusCode);
    }
    return body;
  }

  Future<Map<String, dynamic>> get(String calendarId, String eventId) async =>
      (await _call('GET', '/calendars/${_e(calendarId)}/events/${_e(eventId)}'))!;

  Future<Map<String, dynamic>> patch(String calendarId, String eventId, Map<String, dynamic> fields) async =>
      (await _call('PATCH', '/calendars/${_e(calendarId)}/events/${_e(eventId)}', json: fields))!;

  Future<Map<String, dynamic>> insert(String calendarId, Map<String, dynamic> event) async =>
      (await _call('POST', '/calendars/${_e(calendarId)}/events', json: event))!;

  Future<void> delete(String calendarId, String eventId) =>
      _call('DELETE', '/calendars/${_e(calendarId)}/events/${_e(eventId)}');

  /// Events: move (https://developers.google.com/calendar/api/v3/reference/events/move):
  /// the event keeps its id in [destination].
  Future<Map<String, dynamic>> move(String calendarId, String eventId, String destination) async =>
      (await _call('POST', '/calendars/${_e(calendarId)}/events/${_e(eventId)}/move', query: {'destination': destination}))!;

  /// How many instances of a recurring event start before [before]
  /// (cancelled ones included: they count towards a COUNT).
  Future<int> instancesBefore(String calendarId, String eventId, DateTime before) async {
    var n = 0;
    String? page;
    do {
      final r = await _call('GET', '/calendars/${_e(calendarId)}/events/${_e(eventId)}/instances', query: {
        'timeMax': before.toUtc().toIso8601String(),
        'showDeleted': 'true',
        'maxResults': '2500',
        'pageToken': ?page,
      });
      n += (r!['items'] as List? ?? const []).length;
      page = r['nextPageToken'] as String?;
    } while (page != null);
    return n;
  }
}

/// One Calendar write and how to take it back.
sealed class CalendarStep {
  const CalendarStep(this.calendarId);
  final String calendarId;

  Future<void> run(GoogleCalendarClient c);
  CalendarStep get inverse;
}

/// Sets fields of an event; its inverse sets them back.
class PatchStep extends CalendarStep {
  const PatchStep(super.calendarId, this.eventId, {required this.before, required this.after});
  final String eventId;
  final Map<String, dynamic> before, after;

  @override
  Future<void> run(GoogleCalendarClient c) => c.patch(calendarId, eventId, after);

  @override
  CalendarStep get inverse => PatchStep(calendarId, eventId, before: after, after: before);
}

/// Creates an event (a series split off by "this and following"); its
/// inverse deletes whatever it created last.
class CreateStep extends CalendarStep {
  CreateStep(super.calendarId, this.event, [MadeEvent? made]) : made = made ?? MadeEvent();
  final Map<String, dynamic> event;
  final MadeEvent made;

  @override
  Future<void> run(GoogleCalendarClient c) async => made.id = (await c.insert(calendarId, event))['id'] as String?;

  @override
  CalendarStep get inverse => _DeleteMade(calendarId, this);
}

/// The id of the event a [CreateStep] made last.
class MadeEvent {
  String? id;
}

class _DeleteMade extends CalendarStep {
  _DeleteMade(super.calendarId, this.create);
  final CreateStep create;

  @override
  Future<void> run(GoogleCalendarClient c) async {
    final id = create.made.id;
    if (id != null) await c.delete(calendarId, id);
    create.made.id = null;
  }

  @override
  CalendarStep get inverse => create;
}

/// Makes the event [eventId] (an id chosen here, so the plan knows it before
/// Google answers). Once made, running it again (redo) restores it: Google
/// keeps a deleted event's id, so it cannot be made twice.
class InsertStep extends CalendarStep {
  InsertStep(super.calendarId, this.eventId, this.event);
  final String eventId;
  final Map<String, dynamic> event;
  bool _made = false;

  @override
  Future<void> run(GoogleCalendarClient c) async {
    if (_made) {
      await c.patch(calendarId, eventId, const {'status': 'confirmed'});
    } else {
      await c.insert(calendarId, {...event, 'id': eventId});
      _made = true;
    }
  }

  @override
  CalendarStep get inverse => DeleteStep(calendarId, eventId);
}

/// Deletes an event; its inverse restores it (a deleted event keeps its
/// details on its organiser's calendar, and setting its status back to
/// `confirmed` brings it back; checked against the live API 03/12/26).
class DeleteStep extends CalendarStep {
  const DeleteStep(super.calendarId, this.eventId);
  final String eventId;

  @override
  Future<void> run(GoogleCalendarClient c) => c.delete(calendarId, eventId);

  @override
  CalendarStep get inverse => _RestoreStep(calendarId, eventId);
}

class _RestoreStep extends CalendarStep {
  const _RestoreStep(super.calendarId, this.eventId);
  final String eventId;

  @override
  Future<void> run(GoogleCalendarClient c) => c.patch(calendarId, eventId, const {'status': 'confirmed'});

  @override
  CalendarStep get inverse => DeleteStep(calendarId, eventId);
}

/// Moves an event to the calendar [destination]; its inverse moves it back.
class MoveStep extends CalendarStep {
  const MoveStep(super.calendarId, this.eventId, this.destination);
  final String eventId;
  final String destination;

  @override
  Future<void> run(GoogleCalendarClient c) => c.move(calendarId, eventId, destination);

  @override
  CalendarStep get inverse => MoveStep(destination, eventId, calendarId);
}

/// A plan [Change] that first writes Google Calendar ([steps], in order).
class CalendarChange extends Change {
  const CalendarChange(super.label, super.writes, this.steps);
  final List<CalendarStep> steps;

  @override
  bool get isEmpty => super.isEmpty && steps.isEmpty;

  @override
  CalendarChange get inverse => CalendarChange(label, super.inverse.writes, [for (final s in steps.reversed) s.inverse]);
}

/// Which events a change to one instance of a recurring event touches.
enum RecurrenceScope {
  thisEvent('This event'),
  following('This and following events'),
  all('All events');

  const RecurrenceScope(this.label);
  final String label;
}

/// An instance of a recurring event has an id `<series id>_<original start>`
/// (`…_20261120T020000Z`, or `…_20261120` all day).
bool isRecurringInstance(String? eventId) => eventId != null && RegExp(r'_\d{8}(T\d{6}Z)?$').hasMatch(eventId);

String? seriesIdOf(String? eventId) =>
    isRecurringInstance(eventId) ? eventId!.substring(0, eventId.lastIndexOf('_')) : null;

/// Builds [CalendarChange]s: reads the events now, so the change holds
/// exactly what to write and what to put back.
class CalendarRescheduler {
  CalendarRescheduler(this.client);
  final GoogleCalendarClient client;

  static DateTime? _when(Object? t) {
    if (t is! Map) return null;
    if (t['dateTime'] case final String s) return DateTime.parse(s);
    if (t['date'] case final String d) return DateTime.parse(d); // local midnight
    return null;
  }

  static String _date(DateTime t) {
    final l = t.toLocal();
    return '${l.year.toString().padLeft(4, '0')}-${l.month.toString().padLeft(2, '0')}-${l.day.toString().padLeft(2, '0')}';
  }

  /// [t] written the way [like] is (all day → a date; else a time, keeping
  /// its time zone).
  static Map<String, dynamic> _time(DateTime t, Map<String, dynamic> like) => like['date'] != null
      ? {'date': _date(t)}
      : {'dateTime': t.toUtc().toIso8601String(), 'timeZone': ?like['timeZone']};

  static Map<String, dynamic> _map(Object? v) => (v as Map?)?.cast<String, dynamic>() ?? {};

  /// Moves (or resizes) the events of [moves] (node → new start and end).
  /// Recurring instances follow [scope]. Refused when an event changed in
  /// the calendar since it was mirrored. [nodes] get the new times; for a
  /// series change, the other mirrored instances shift with it.
  Future<CalendarChange> reschedule(
    Map<PlanNode, (DateTime, DateTime?)> moves, {
    required PlanData data,
    RecurrenceScope scope = RecurrenceScope.thisEvent,
    String label = 'Reschedule',
  }) async {
    final steps = <CalendarStep>[];
    final nodes = <String, PlanNode>{};
    final seriesDone = <String>{};
    for (final MapEntry(key: node, value: (start, endOrNull)) in moves.entries) {
      final calId = node.calendarId, eventId = node.eventId;
      if (calId == null || eventId == null) throw CalendarWriteError('"${node.title}" is not a calendar event.');
      final end = endOrNull ?? start;
      final event = await client.get(calId, eventId);
      if (event['status'] == 'cancelled') throw CalendarWriteError('"${node.title}" was deleted in Google Calendar.');
      final was = _when(event['start']), wasEnd = _when(event['end']);
      bool same(DateTime? a, DateTime? b) => a == null || b == null || a.difference(b).abs() < const Duration(minutes: 1);
      if (!same(was, node.startAt) || (node.endAt != null && !same(wasEnd, node.endAt))) {
        throw CalendarWriteError('"${node.title}" changed in Google Calendar since the last sync; try again after it updates.');
      }
      final series = event['recurringEventId'] as String?;
      final s = series == null ? RecurrenceScope.thisEvent : scope;
      nodes[node.id] = node.copyWith(startAt: start, endAt: endOrNull == null ? node.endAt : end);
      if (s == RecurrenceScope.thisEvent) {
        steps.add(PatchStep(calId, eventId,
            before: {'start': event['start'], 'end': event['end']},
            after: {'start': _time(start, _map(event['start'])), 'end': _time(end, _map(event['end']))}));
        continue;
      }
      if (!seriesDone.add('$calId/$series')) continue;
      final parent = await client.get(calId, series!);
      final dStart = start.difference(was!), dEnd = end.difference(wasEnd ?? was);
      final pStart = _when(parent['start'])!, pEnd = _when(parent['end']) ?? pStart;
      final original = _when(event['originalStartTime']) ?? was;
      final rules = [for (final r in (parent['recurrence'] as List? ?? const [])) '$r'];
      final allDay = _map(parent['start'])['date'] != null;
      final splitting = s == RecurrenceScope.following && original.isAfter(pStart);
      if (!splitting) {
        // The whole series moves by what this instance moved.
        final newStart = pStart.add(dStart);
        steps.add(PatchStep(calId, series,
            before: {'start': parent['start'], 'end': parent['end'], 'recurrence': parent['recurrence']},
            after: {
              'start': _time(newStart, _map(parent['start'])),
              'end': _time(pEnd.add(dEnd), _map(parent['end'])),
              'recurrence': [for (final r in rules) _followDay(r, pStart, newStart)],
            }));
      } else {
        // Split: the series ends before this instance; a new one starts here.
        final count = RegExp(r'COUNT=(\d+)').firstMatch(rules.firstWhere((r) => r.startsWith('RRULE:'), orElse: () => ''));
        final before = count == null ? null : await client.instancesBefore(calId, series, original);
        final until = allDay ? _date(original.subtract(const Duration(days: 1))).replaceAll('-', '') : _basic(original.subtract(const Duration(seconds: 1)));
        steps.add(PatchStep(calId, series,
            before: {'recurrence': parent['recurrence']},
            after: {
              'recurrence': [
                for (final r in rules)
                  r.startsWith('RRULE:') ? _withEnd(r, until: until) : r,
              ],
            }));
        final copy = {
          for (final k in const ['summary', 'description', 'location', 'colorId', 'transparency', 'visibility', 'reminders', 'extendedProperties', 'attendees', 'guestsCanModify', 'guestsCanInviteOthers', 'guestsCanSeeOtherGuests'])
            if (parent[k] != null) k: parent[k],
        };
        steps.add(CreateStep(calId, {
          ...copy,
          'start': _time(start, _map(parent['start'])),
          'end': _time(end, _map(parent['end'])),
          'recurrence': [
            for (final r in rules)
              if (r.startsWith('RRULE:'))
                _followDay(count == null ? r : _withEnd(r, count: int.parse(count[1]!) - before!), was, start)
              else if (!r.startsWith('EXDATE') && !r.startsWith('RDATE'))
                r,
          ],
        }));
      }
      // The other mirrored instances shift too (the next sync replaces them).
      for (final n in data.nodes.values) {
        if (n.id == node.id || n.calendarId != calId || seriesIdOf(n.eventId) != series || n.startAt == null) continue;
        if (splitting && n.startAt!.isBefore(original)) continue;
        nodes[n.id] = n.copyWith(startAt: n.startAt!.add(dStart), endAt: n.endAt?.add(dEnd));
      }
    }
    final writes = [
      for (final n in nodes.values)
        DocWrite(PlanCollections.nodes, n.id, before: data.nodes[n.id]?.toFields(), after: n.copyWith(updatedAt: DateTime.now()).toFields()),
    ];
    return CalendarChange(label, writes, steps);
  }

  /// `20261120T015959Z`.
  static String _basic(DateTime t) =>
      t.toUtc().toIso8601String().replaceAll(RegExp(r'[-:]'), '').replaceAll(RegExp(r'\.\d+'), '');

  /// An RRULE ending at [until] or after [count] occurrences (they exclude
  /// each other).
  static String _withEnd(String rule, {String? until, int? count}) {
    final parts = rule.substring('RRULE:'.length).split(';').where((p) => !p.startsWith('UNTIL=') && !p.startsWith('COUNT=')).toList();
    if (until != null) parts.add('UNTIL=$until');
    if (count != null) parts.add('COUNT=${count < 1 ? 1 : count}');
    return 'RRULE:${parts.join(';')}';
  }

  /// A rule pinned to one weekday (BYDAY=MO) or day of month (BYMONTHDAY=3)
  /// follows the event when it moves to another day; other rules are kept.
  static String _followDay(String rule, DateTime from, DateTime to) {
    if (!rule.startsWith('RRULE:')) return rule;
    final a = from.toLocal(), b = to.toLocal();
    if (a.year == b.year && a.month == b.month && a.day == b.day) return rule;
    const days = ['MO', 'TU', 'WE', 'TH', 'FR', 'SA', 'SU'];
    return rule
        .replaceFirstMapped(RegExp(r'BYDAY=([+-]?\d*)(MO|TU|WE|TH|FR|SA|SU)(?=;|$)'), (m) => 'BYDAY=${m[1]}${days[b.weekday - 1]}')
        .replaceFirstMapped(RegExp(r'BYMONTHDAY=\d+(?=;|$)'), (_) => 'BYMONTHDAY=${b.day}');
  }
}
