import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:tucson_app/data/google_calendar.dart';

/// Calendar API v3 in memory, enough for the canvas's writes: events by
/// calendar and id, get / patch / insert / delete / instances. Every write is
/// logged in [writes]; [failNext] makes the next write fail.
class FakeCalendar implements CalendarTokens {
  final events = <String, Map<String, Map<String, dynamic>>>{'primary': {}};
  final writes = <String>[];
  int _seq = 0;
  int? failOnWrite;
  int _writeCount = 0;

  @override
  Future<String> token() async => 'test-token';

  @override
  void forget() {}

  GoogleCalendarClient client() => GoogleCalendarClient(this, client: MockClient(_handle), base: Uri.parse('https://calendar.test/v3'));

  Map<String, dynamic> add(String id, DateTime start, DateTime end, {String calendar = 'primary', Map<String, dynamic> extra = const {}}) =>
      (events[calendar] ??= {})[id] = {
        'id': id,
        'status': 'confirmed',
        'summary': id,
        'start': {'dateTime': start.toUtc().toIso8601String(), 'timeZone': 'Asia/Singapore'},
        'end': {'dateTime': end.toUtc().toIso8601String(), 'timeZone': 'Asia/Singapore'},
        ...extra,
      };

  Future<http.Response> _handle(http.Request req) async {
    if (req.headers['Authorization'] != 'Bearer test-token') return http.Response('{}', 401);
    final m = RegExp(r'^/v3/calendars/([^/]+)/events(?:/([^/]+))?(/instances)?$').firstMatch(req.url.path);
    if (m == null) return http.Response('{}', 404);
    final cal = events[Uri.decodeComponent(m[1]!)] ??= {};
    final id = m[2] == null ? null : Uri.decodeComponent(m[2]!);
    if (req.method != 'GET') {
      writes.add('${req.method} ${id ?? ''}');
      if (failOnWrite != null && ++_writeCount == failOnWrite) {
        return http.Response(jsonEncode({'error': {'message': 'backend error'}}), 500);
      }
    }
    switch (req.method) {
      case 'GET' when m[3] != null:
        final before = DateTime.parse(req.url.queryParameters['timeMax']!);
        final n = cal.values.where((e) => e['recurringEventId'] == id && DateTime.parse(e['start']['dateTime'] as String).isBefore(before)).length;
        return http.Response(jsonEncode({'items': List.filled(n, {})}), 200);
      case 'GET':
        final e = cal[id];
        return e == null ? http.Response('{}', 404) : http.Response(jsonEncode(e), 200);
      case 'PATCH':
        final e = cal[id];
        if (e == null) return http.Response('{}', 404);
        e.addAll((jsonDecode(req.body) as Map).cast<String, dynamic>());
        return http.Response(jsonEncode(e), 200);
      case 'POST':
        final e = {...(jsonDecode(req.body) as Map).cast<String, dynamic>(), 'id': 'new${++_seq}', 'status': 'confirmed'};
        cal[e['id'] as String] = e;
        return http.Response(jsonEncode(e), 200);
      case 'DELETE':
        cal.remove(id);
        return http.Response('', 204);
    }
    return http.Response('{}', 405);
  }
}
