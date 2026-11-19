/// Test-only local stand-ins for Google's token endpoint, Calendar API v3
/// and Notion's API. Never imported by production code.
library;

import 'dart:convert';
import 'dart:io';

import 'package:service_mesh/service_mesh.dart';
import 'package:tucson_server/tucson_server.dart';

class MemoryCredentials implements CredentialSource {
  MemoryCredentials(this.values);
  final Map<String, String> values;
  @override
  Future<Map<String, String>> read() async => Map.of(values);
  @override
  Future<void> update(void Function(Map<String, String> values) change) async => change(values);
}

/// One HTTP server answering token, Calendar (`/calendar/v3`) and Notion
/// (`/notion/v1`) requests.
class FakeApis {
  FakeApis._(this._server) {
    _server.listen(_handle);
  }

  static Future<FakeApis> start() async => FakeApis._(await HttpServer.bind(InternetAddress.loopbackIPv4, 0));

  final HttpServer _server;
  Uri get base => Uri.parse('http://127.0.0.1:${_server.port}');
  Uri get calendarBase => base.replace(path: '/calendar/v3');
  Uri get tokenEndpoint => base.replace(path: '/token');
  Uri get notionBase => base.replace(path: '/notion/v1');

  // ---- Calendar state: calendarId → eventId → event.
  final calendars = <String, Map<String, Map<String, dynamic>>>{'primary': {}};

  /// Calendars the operator hides in Google Calendar (`selected: false`).
  final hidden = <String>{};
  int _seq = 0;
  int tokenRedemptions = 0;
  final writes = <String>[];

  /// Fails the n-th write from now (1 = the next) with HTTP 500.
  int? failWriteIn;

  Map<String, dynamic> addEvent(String summary, String start, String end, {String calendarId = 'primary'}) {
    final id = 'ev${++_seq}';
    final e = <String, dynamic>{
      'id': id,
      'summary': summary,
      'start': {'dateTime': start},
      'end': {'dateTime': end},
      'status': 'confirmed',
      'sequence': 0,
      'etag': '"$id-${++_seq}"',
      'updated': DateTime.now().toUtc().toIso8601String(),
    };
    calendars.putIfAbsent(calendarId, () => {})[id] = e;
    return e;
  }

  /// An edit made "by the operator" outside TUCSON.
  void operatorEdit(String id, Map<String, dynamic> fields, {String calendarId = 'primary'}) {
    final e = calendars[calendarId]![id]!;
    e.addAll(fields);
    e['etag'] = '"$id-${++_seq}"';
    e['updated'] = DateTime.now().toUtc().toIso8601String();
  }

  // ---- Notion state: id (no dashes) → object.
  final notion = <String, Map<String, dynamic>>{};
  final notionChildren = <String, List<Map<String, dynamic>>>{};

  /// Access tokens → workspace; refresh tokens (single-use) → workspace.
  final notionTokens = <String, String>{};
  final notionRefresh = <String, String>{};
  final usedRefresh = <String>{};
  int notionRefreshes = 0;
  bool notionRevoked = false;

  void addNotionPage(String id, String title, {String? parentPage, String? parentDatabase, String ws = 'wsA'}) {
    notion[NotionApi.normalizeId(id)] = {
      '_ws': ws,
      'object': 'page',
      'id': id,
      'url': 'https://notion.so/$id',
      'parent': parentPage != null
          ? {'type': 'page_id', 'page_id': parentPage}
          : parentDatabase != null
              ? {'type': 'database_id', 'database_id': parentDatabase}
              : {'type': 'workspace', 'workspace': true},
      'properties': {
        'title': {'type': 'title', 'title': [{'plain_text': title}]},
      },
    };
  }

  void addNotionDatabase(String id, String title, {required String parentPage, String ws = 'wsA'}) {
    notion[NotionApi.normalizeId(id)] = {
      '_ws': ws,
      'object': 'database',
      'id': id,
      'title': [{'plain_text': title}],
      'parent': {'type': 'page_id', 'page_id': parentPage},
      'properties': {
        'Name': {'type': 'title'},
        'Status': {'type': 'select'},
      },
    };
  }

  Future<void> _handle(HttpRequest req) async {
    final body = await utf8.decoder.bind(req).join();
    Object? reply;
    var status = 200;
    try {
      final path = req.uri.path;
      if (path == '/token') {
        tokenRedemptions++;
        final form = Uri.splitQueryString(body);
        if (form['refresh_token'] != 'refresh-1') {
          status = 400;
          reply = {'error': 'invalid_grant'};
        } else {
          reply = {'access_token': 'access-$tokenRedemptions', 'expires_in': 3600};
        }
      } else if (path.startsWith('/calendar/v3')) {
        if (req.headers.value('authorization')?.startsWith('Bearer access-') != true) {
          status = 401;
          reply = {'error': {'message': 'unauthenticated'}};
        } else {
          (status, reply) = _calendar(req.method, path.substring('/calendar/v3'.length), req.uri.queryParameters,
              body.isEmpty ? null : jsonDecode(body) as Map<String, dynamic>);
        }
      } else if (path == '/notion/v1/oauth/token') {
        (status, reply) = _notionToken(req.headers.value('authorization'), jsonDecode(body) as Map<String, dynamic>);
      } else if (path.startsWith('/notion/v1')) {
        final auth = req.headers.value('authorization') ?? '';
        final ws = notionTokens[auth.replaceFirst('Bearer ', '')];
        if (ws == null || notionRevoked || req.headers.value('notion-version') != NotionApi.version) {
          status = 401;
          reply = {'message': 'unauthorized'};
        } else {
          (status, reply) = _notion(ws, req.method, path.substring('/notion/v1'.length),
              body.isEmpty ? null : jsonDecode(body) as Map<String, dynamic>);
        }
      } else {
        status = 404;
      }
    } catch (e) {
      status = 500;
      reply = {'error': {'message': '$e'}};
    }
    req.response.statusCode = status;
    req.response.headers.contentType = ContentType.json;
    if (reply != null) req.response.write(jsonEncode(reply));
    await req.response.close();
  }

  /// Calendar id → its colour in the calendar list (default `#9fe1e7`).
  final calendarColors = <String, String>{};

  (int, Object?) _calendar(String method, String path, Map<String, String> q, Map<String, dynamic>? body) {
    if (path == '/users/me/calendarList') {
      return (200, {
        'items': [
          for (final id in calendars.keys) {'id': id, 'summary': id, 'timeZone': 'Asia/Singapore', 'accessRole': 'owner', 'primary': id == 'primary', 'selected': !hidden.contains(id), 'backgroundColor': calendarColors[id] ?? '#9fe1e7'},
        ],
      });
    }
    if (path == '/colors') {
      // Calendar's event palette (two of its eleven entries).
      return (200, {
        'calendar': {'14': {'background': '#9fe1e7', 'foreground': '#000000'}},
        'event': {'4': {'background': '#ff887c', 'foreground': '#1d1d1d'}, '11': {'background': '#dc2127', 'foreground': '#1d1d1d'}},
      });
    }
    final m = RegExp(r'^/calendars/([^/]+)/events(?:/([^/]+))?$').firstMatch(path);
    if (m == null) return (404, null);
    final cal = calendars[Uri.decodeComponent(m[1]!)];
    if (cal == null) return (404, {'error': {'message': 'no calendar'}});
    final id = m[2] == null ? null : Uri.decodeComponent(m[2]!);
    if (method != 'GET') {
      writes.add('$method ${id ?? ''}');
      final left = failWriteIn == null ? null : failWriteIn! - 1;
      failWriteIn = left;
      if (left == 0) {
        failWriteIn = null;
        return (500, {'error': {'message': 'backend error'}});
      }
    }
    // Like Calendar: a write may not carry a sequence below the current one.
    bool staleSequence(Map<String, dynamic> e) =>
        body?['sequence'] is int && (body!['sequence'] as int) < ((e['sequence'] as int?) ?? 0);
    Map<String, dynamic> touch(Map<String, dynamic> e, {int? was}) {
      e['sequence'] = (was ?? (e['sequence'] as int?) ?? -1) + 1;
      e['etag'] = '"${e['id']}-${++_seq}"';
      e['updated'] = DateTime.now().toUtc().toIso8601String();
      return e;
    }
    switch ((method, id)) {
      case ('GET', null):
        final updatedMin = q['updatedMin'] == null ? null : DateTime.parse(q['updatedMin']!);
        return (200, {
          'items': [
            for (final e in cal.values)
              if ((q['showDeleted'] == 'true' || e['status'] != 'cancelled') &&
                  (updatedMin == null || !DateTime.parse(e['updated'] as String).isBefore(updatedMin)))
                e,
          ],
        });
      case ('POST', null):
        final nid = 'ev${++_seq}';
        final e = <String, dynamic>{...body!, 'id': nid, 'status': body['status'] ?? 'confirmed'};
        cal[nid] = touch(e, was: -1);
        return (200, e);
      case ('GET', final String id):
        final e = cal[id];
        return e == null ? (404, {'error': {'message': 'Not Found'}}) : (200, e);
      case ('PATCH', final String id):
        final e = cal[id];
        if (e == null || e['status'] == 'cancelled') return (404, {'error': {'message': 'Not Found'}});
        if (staleSequence(e)) return (400, {'error': {'message': 'Invalid sequence value.'}});
        final was = e['sequence'] as int?;
        e.addAll(body!);
        return (200, touch(e, was: was));
      case ('PUT', final String id):
        final e = cal[id];
        if (e == null) return (404, {'error': {'message': 'Not Found'}});
        if (staleSequence(e)) return (400, {'error': {'message': 'Invalid sequence value.'}});
        final replaced = <String, dynamic>{...body!, 'id': id};
        cal[id] = touch(replaced, was: e['sequence'] as int?);
        return (200, replaced);
      case ('DELETE', final String id):
        final e = cal[id];
        if (e == null || e['status'] == 'cancelled') return (410, {'error': {'message': 'Resource has been deleted'}});
        e['status'] = 'cancelled';
        touch(e);
        return (204, null);
    }
    return (405, null);
  }

  (int, Object?) _notionToken(String? auth, Map<String, dynamic> body) {
    if (auth != 'Basic ${base64.encode(utf8.encode('notion-client:notion-secret'))}') {
      return (401, {'error': 'invalid_client'});
    }
    if (body['grant_type'] != 'refresh_token') return (400, {'error': 'unsupported_grant_type'});
    final refresh = body['refresh_token'] as String;
    if (usedRefresh.contains(refresh)) {
      notionRevoked = true; // Reuse looks like theft: the whole grant goes.
      return (400, {'error': 'invalid_grant'});
    }
    final ws = notionRefresh.remove(refresh);
    if (ws == null) return (400, {'error': 'invalid_grant'});
    usedRefresh.add(refresh);
    notionRefreshes++;
    final access = 'acc-$ws-$notionRefreshes';
    final next = 'ref-$ws-$notionRefreshes';
    notionTokens.removeWhere((_, w) => w == ws);
    notionTokens[access] = ws;
    notionRefresh[next] = ws;
    return (200, {'access_token': access, 'refresh_token': next, 'expires_in': 3600, 'workspace_id': ws});
  }

  (int, Object?) _notion(String ws, String method, String path, Map<String, dynamic>? body) {
    final parts = path.split('/').where((p) => p.isNotEmpty).toList();
    Map<String, dynamic>? find(String id, String object) {
      final o = notion[NotionApi.normalizeId(id)];
      return o != null && o['object'] == object && o['_ws'] == ws ? o : null;
    }
    (int, Object?) missing(String id) => (404, {'object': 'error', 'message': 'Could not find $id'});
    switch ((method, parts)) {
      case ('GET', ['users', 'me']):
        return (200, {'object': 'user', 'id': 'bot', 'name': 'TUCSON'});
      case ('POST', ['search']):
        final query = (body?['query'] as String? ?? '').toLowerCase();
        return (200, {
          'results': [
            for (final o in notion.values)
              if (o['_ws'] == ws && o['object'] != 'block' && pageTitle(o).toLowerCase().contains(query)) o,
          ],
          'has_more': false,
        });
      case ('GET', ['pages', final id]):
        final o = find(id, 'page');
        return o == null ? missing(id) : (200, o);
      case ('GET', ['databases', final id]):
        final o = find(id, 'database');
        return o == null ? missing(id) : (200, o);
      case ('GET', ['blocks', final id]):
        final o = notion[NotionApi.normalizeId(id)];
        return o == null || o['_ws'] != ws ? missing(id) : (200, o);
      case ('GET', ['blocks', final id, 'children']):
        return (200, {'results': notionChildren[NotionApi.normalizeId(id)] ?? const [], 'has_more': false});
      case ('PATCH', ['blocks', final id, 'children']):
        final children = [for (final c in (body!['children'] as List)) (c as Map).cast<String, dynamic>()];
        notionChildren.putIfAbsent(NotionApi.normalizeId(id), () => []).addAll(children);
        return (200, {'results': children});
      case ('POST', ['pages']):
        final parent = (body!['parent'] as Map).cast<String, dynamic>();
        final nid = 'page${++_seq}';
        notion[nid] = {
          '_ws': ws,
          'object': 'page',
          'id': nid,
          'url': 'https://notion.so/$nid',
          'parent': parent.containsKey('database_id')
              ? {'type': 'database_id', 'database_id': parent['database_id']}
              : {'type': 'page_id', 'page_id': parent['page_id']},
          // Notion returns each property with its type.
          'properties': {
            for (final e in (body['properties'] as Map).entries)
              e.key: {
                'type': (e.value as Map).keys.first,
                ...(e.value as Map),
                if ((e.value as Map).containsKey('title'))
                  'title': [for (final t in (e.value as Map)['title'] as List) {'plain_text': (t as Map)['text']['content']}],
              },
          },
        };
        if (body['children'] != null) {
          notionChildren[nid] = [for (final c in (body['children'] as List)) (c as Map).cast<String, dynamic>()];
        }
        return (200, notion[nid]);
      case ('PATCH', ['pages', final id]):
        final o = find(id, 'page');
        if (o == null) return missing(id);
        (o['properties'] as Map).addAll(body!['properties'] as Map);
        return (200, o);
      case ('POST', ['databases', final id, 'query']):
        return (200, {
          'results': [
            for (final o in notion.values)
              if (o['_ws'] == ws && (o['parent'] as Map?)?['database_id'] == id) o,
          ],
          'has_more': false,
        });
    }
    return (400, {'object': 'error', 'message': 'unsupported $method $path'});
  }

  Future<void> close() => _server.close(force: true);
}
