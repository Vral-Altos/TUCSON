import 'credentials.dart';
import 'http_json.dart';

/// Google Calendar API v3 (https://developers.google.com/calendar/api/v3/reference)
/// for the operator's own account, with a user OAuth refresh token.
class CalendarApi {
  CalendarApi(
    this.credentials, {
    Uri? apiBase,
    Uri? tokenEndpoint,
  }) : _api = JsonHttp(apiBase ?? Uri.parse('https://www.googleapis.com/calendar/v3')),
       _token = JsonHttp(tokenEndpoint ?? Uri.parse('https://oauth2.googleapis.com/token'));

  final Credentials credentials;
  final JsonHttp _api;
  final JsonHttp _token;
  String? _accessToken;
  DateTime _expiry = DateTime.fromMillisecondsSinceEpoch(0);

  static const notConnected =
      'Google Calendar is not connected: no OAuth credentials in Secret Manager '
      '(tucson-credentials). The operator runs `tucson_mcp login-calendar`.';

  /// A fresh access token, redeeming the refresh token when needed. A
  /// rotated refresh token (Google rarely rotates) is stored before use.
  Future<String> accessToken({bool force = false}) async {
    if (!force && _accessToken != null && DateTime.now().isBefore(_expiry)) return _accessToken!;
    final c = await credentials.values(fresh: force);
    final id = c[CredentialKeys.calendarClientId];
    final secret = c[CredentialKeys.calendarClientSecret];
    final refresh = c[CredentialKeys.calendarRefreshToken];
    if (id == null || secret == null || refresh == null) throw NotConnected(notConnected);
    final r = await _token.send('POST', _token.base, form: Uri(queryParameters: {
      'client_id': id,
      'client_secret': secret,
      'refresh_token': refresh,
      'grant_type': 'refresh_token',
    }).query);
    if (!r.ok) {
      final error = r.json['error'];
      throw ApiException(r.status,
          'Google token refresh failed ($error). If it is invalid_grant, the consent was '
          'revoked or expired; the operator runs `tucson_mcp login-calendar` again.');
    }
    final rotated = r.json['refresh_token'] as String?;
    if (rotated != null && rotated != refresh) {
      await credentials.update((v) => v[CredentialKeys.calendarRefreshToken] = rotated);
    }
    _accessToken = r.json['access_token'] as String;
    final seconds = (r.json['expires_in'] as num?)?.toInt() ?? 3600;
    _expiry = DateTime.now().add(Duration(seconds: seconds - 60));
    return _accessToken!;
  }

  Future<ApiResponse> _call(String method, String path,
      {Map<String, Object?> query = const {}, Object? json}) async {
    var r = await _api.send(method, _api.url(path, query),
        headers: {'Authorization': 'Bearer ${await accessToken()}'}, json: json);
    if (r.status == 401) {
      r = await _api.send(method, _api.url(path, query),
          headers: {'Authorization': 'Bearer ${await accessToken(force: true)}'}, json: json);
    }
    return r;
  }

  Future<Map<String, dynamic>> _ok(ApiResponse r, String what) async {
    if (r.ok) return r.json;
    final message = (r.json['error'] as Map?)?['message'] ?? r.body;
    throw ApiException(r.status, 'Calendar $what failed (HTTP ${r.status}): $message');
  }

  static String _events(String calendarId) => '/calendars/${Uri.encodeComponent(calendarId)}/events';

  Future<List<Map<String, dynamic>>> listCalendars() async {
    final r = await _ok(await _call('GET', '/users/me/calendarList'), 'calendar list');
    return [for (final c in (r['items'] as List? ?? const [])) (c as Map).cast<String, dynamic>()];
  }

  /// Events of [calendarId], recurring ones expanded into instances, in
  /// start order (every page, at most [max]).
  Future<List<Map<String, dynamic>>> listEvents(
    String calendarId, {
    DateTime? timeMin,
    DateTime? timeMax,
    String? query,
    DateTime? updatedMin,
    bool showDeleted = false,
    int max = 500,
  }) async {
    final out = <Map<String, dynamic>>[];
    String? page;
    do {
      final r = await _ok(await _call('GET', _events(calendarId), query: {
        'singleEvents': 'true',
        if (updatedMin == null) 'orderBy': 'startTime',
        'timeMin': timeMin?.toUtc().toIso8601String(),
        'timeMax': timeMax?.toUtc().toIso8601String(),
        'q': query,
        'updatedMin': updatedMin?.toUtc().toIso8601String(),
        if (showDeleted) 'showDeleted': 'true',
        'maxResults': '250',
        'pageToken': page,
      }), 'event list');
      for (final e in (r['items'] as List? ?? const [])) {
        out.add((e as Map).cast<String, dynamic>());
      }
      page = r['nextPageToken'] as String?;
    } while (page != null && out.length < max);
    return out;
  }

  /// One event, or null when it does not exist (deleted events come back
  /// with status `cancelled`).
  Future<Map<String, dynamic>?> getEvent(String calendarId, String eventId) async {
    final r = await _call('GET', '${_events(calendarId)}/${Uri.encodeComponent(eventId)}');
    if (r.status == 404 || r.status == 410) return null;
    return _ok(r, 'event read');
  }

  Future<Map<String, dynamic>> insertEvent(String calendarId, Map<String, dynamic> event) async =>
      _ok(await _call('POST', _events(calendarId), json: event), 'event create');

  Future<Map<String, dynamic>> patchEvent(
          String calendarId, String eventId, Map<String, dynamic> patch) async =>
      _ok(await _call('PATCH', '${_events(calendarId)}/${Uri.encodeComponent(eventId)}', json: patch),
          'event update');

  /// Replaces the whole event (used to restore a snapshot exactly).
  Future<Map<String, dynamic>> putEvent(
          String calendarId, String eventId, Map<String, dynamic> event) async =>
      _ok(await _call('PUT', '${_events(calendarId)}/${Uri.encodeComponent(eventId)}', json: event),
          'event restore');

  Future<void> deleteEvent(String calendarId, String eventId) async {
    final r = await _call('DELETE', '${_events(calendarId)}/${Uri.encodeComponent(eventId)}');
    if (r.status == 410) return; // Already deleted.
    if (!r.ok) await _ok(r, 'event delete');
  }
}
