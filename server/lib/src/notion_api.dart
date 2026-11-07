import 'dart:convert';

import 'package:service_mesh/service_mesh.dart';

import 'credentials.dart';

/// The TUCSON root page in the operator's Notion workspace (Mission
/// Control). Writes are allowed only on a write root and beneath it.
const defaultNotionRoot = '3c680c8d-827a-8069-915e-f72b3990b121';

/// One Notion workspace that granted TUCSON's public connection (OAuth).
class NotionWorkspace {
  NotionWorkspace({
    required this.id,
    required this.name,
    required this.accessToken,
    this.refreshToken,
    this.expiresAt,
    this.root,
  });

  factory NotionWorkspace.fromJson(Map<String, dynamic> j) => NotionWorkspace(
    id: j['id'] as String,
    name: j['name'] as String? ?? '',
    accessToken: j['accessToken'] as String,
    refreshToken: j['refreshToken'] as String?,
    expiresAt: j['expiresAt'] == null ? null : DateTime.parse(j['expiresAt'] as String),
    root: j['root'] as String?,
  );

  final String id;
  final String name;
  String accessToken;
  String? refreshToken;
  DateTime? expiresAt;

  /// This workspace's write root page; none means read-only.
  String? root;

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'accessToken': accessToken,
    'refreshToken': ?refreshToken,
    'expiresAt': ?expiresAt?.toUtc().toIso8601String(),
    'root': ?root,
  };
}

/// Notion's public REST API (https://developers.notion.com/reference) through
/// TUCSON's public connection (OAuth, any workspace). Each workspace that
/// granted it has its own token; TUCSON sees only the pages chosen at
/// consent (or shared with the connection later).
class NotionApi {
  NotionApi(this.credentials, {Uri? apiBase})
    : _api = JsonHttp(apiBase ?? Uri.parse('https://api.notion.com/v1'));

  static const version = '2022-06-28';
  static const notConnected =
      'Notion is not connected: no workspace has granted TUCSON\'s connection. '
      'The operator runs `tucson_mcp login-notion`.';

  final Credentials credentials;
  final JsonHttp _api;
  final _located = <String, String>{}; // object id → workspace id
  Future<void> _refreshing = Future.value();

  static String normalizeId(String id) => id.replaceAll('-', '').toLowerCase();

  Future<List<NotionWorkspace>> workspaces({bool fresh = false}) async {
    final raw = (await credentials.values(fresh: fresh))[CredentialKeys.notionWorkspaces];
    if (raw == null) return const [];
    return [
      for (final w in (jsonDecode(raw) as Map).values) NotionWorkspace.fromJson((w as Map).cast<String, dynamic>()),
    ];
  }

  Future<List<NotionWorkspace>> _connected() async {
    final list = await workspaces();
    if (list.isEmpty) throw NotConnected(notConnected);
    return list;
  }

  /// Stores [ws] (added, or with new tokens or root).
  Future<void> save(NotionWorkspace ws) => credentials.update((v) {
    final all = v[CredentialKeys.notionWorkspaces] == null
        ? <String, Object?>{}
        : (jsonDecode(v[CredentialKeys.notionWorkspaces]!) as Map).cast<String, Object?>();
    all[ws.id] = ws.toJson();
    v[CredentialKeys.notionWorkspaces] = jsonEncode(all);
  });

  /// The workspace named (by name or id) [nameOrId].
  Future<NotionWorkspace> workspace(String nameOrId) async {
    final all = await _connected();
    final key = nameOrId.toLowerCase();
    return all.firstWhere(
      (w) => w.id == nameOrId || w.name.toLowerCase() == key,
      orElse: () => throw ApiException(404,
          'No connected Notion workspace "$nameOrId". Connected: ${all.map((w) => w.name).join(', ')}.'),
    );
  }

  /// The token endpoint call (code or refresh) with the connection's client
  /// credentials (HTTP Basic, as Notion requires).
  Future<Map<String, dynamic>> tokenRequest(Map<String, Object?> body, {Map<String, String>? client}) async {
    final c = client ?? await credentials.values();
    final id = c[CredentialKeys.notionClientId];
    final secret = c[CredentialKeys.notionClientSecret];
    if (id == null || secret == null) throw NotConnected(notConnected);
    final r = await _api.send('POST', _api.url('/oauth/token'),
        headers: {'Authorization': 'Basic ${base64.encode(utf8.encode('$id:$secret'))}'}, json: body);
    if (!r.ok) {
      throw ApiException(r.status, 'Notion token request failed (HTTP ${r.status}): ${r.json['error'] ?? r.body}. '
          'If the grant is invalid, the operator runs `tucson_mcp login-notion` again.');
    }
    return r.json;
  }

  /// Renews [ws]'s access token. A rotated refresh token is single-use, so
  /// it is stored before the new access token is used. Serialised so two
  /// calls never redeem the same refresh token.
  Future<void> _refresh(NotionWorkspace ws) {
    final run = _refreshing.then((_) async {
      final current = (await workspaces(fresh: true)).firstWhere((w) => w.id == ws.id, orElse: () => ws);
      if (current.accessToken != ws.accessToken) {
        // Another call already refreshed it.
        ws
          ..accessToken = current.accessToken
          ..refreshToken = current.refreshToken
          ..expiresAt = current.expiresAt;
        return;
      }
      final refresh = current.refreshToken;
      if (refresh == null) {
        throw ApiException(401, 'Notion token for ${ws.name} expired and cannot be refreshed; '
            'the operator runs `tucson_mcp login-notion`.');
      }
      final t = await tokenRequest({'grant_type': 'refresh_token', 'refresh_token': refresh});
      ws
        ..accessToken = t['access_token'] as String
        ..refreshToken = (t['refresh_token'] as String?) ?? refresh
        ..expiresAt = t['expires_in'] == null
            ? null
            : DateTime.now().add(Duration(seconds: (t['expires_in'] as num).toInt() - 60));
      await save(ws);
    });
    _refreshing = run.catchError((_) {});
    return run;
  }

  Future<Map<String, dynamic>> call(NotionWorkspace ws, String method, String path,
      {Map<String, Object?> query = const {}, Object? json}) async {
    if (ws.expiresAt != null && DateTime.now().isAfter(ws.expiresAt!)) await _refresh(ws);
    Future<ApiResponse> send() => _api.send(method, _api.url(path, query),
        headers: {'Authorization': 'Bearer ${ws.accessToken}', 'Notion-Version': version}, json: json);
    var r = await send();
    if (r.status == 401 && ws.refreshToken != null) {
      await _refresh(ws);
      r = await send();
    }
    if (r.ok) return r.json;
    final message = r.json['message'] ?? r.body;
    throw ApiException(r.status, 'Notion $method $path failed in ${ws.name} (HTTP ${r.status}): $message');
  }

  Future<Map<String, dynamic>> me(NotionWorkspace ws) => call(ws, 'GET', '/users/me');

  /// Searches [only] workspaces (all when null); each hit carries its
  /// workspace.
  Future<List<({NotionWorkspace ws, Map<String, dynamic> hit})>> search(String query,
      {String? type, int limit = 20, NotionWorkspace? only}) async {
    final out = <({NotionWorkspace ws, Map<String, dynamic> hit})>[];
    for (final ws in only == null ? await _connected() : [only]) {
      final r = await call(ws, 'POST', '/search', json: {
        'query': query,
        if (type != null) 'filter': {'property': 'object', 'value': type},
        'page_size': limit.clamp(1, 100),
      });
      for (final x in (r['results'] as List? ?? const [])) {
        final hit = (x as Map).cast<String, dynamic>();
        _located[normalizeId(hit['id'] as String)] = ws.id;
        out.add((ws: ws, hit: hit));
      }
    }
    return out;
  }

  /// The workspace that can see [id] (a page, database or block).
  Future<NotionWorkspace> locate(String id) async {
    final all = await _connected();
    final known = _located[normalizeId(id)];
    if (known != null) {
      for (final w in all) {
        if (w.id == known) return w;
      }
    }
    for (final ws in all) {
      for (final kind in const ['pages', 'databases', 'blocks']) {
        try {
          await call(ws, 'GET', '/$kind/$id');
          _located[normalizeId(id)] = ws.id;
          return ws;
        } on ApiException catch (e) {
          if (e.status != 400 && e.status != 404) rethrow;
        }
      }
    }
    throw ApiException(404, 'No connected Notion workspace can see $id (not shared with TUCSON\'s connection?).');
  }

  Future<Map<String, dynamic>> page(NotionWorkspace ws, String id) => call(ws, 'GET', '/pages/$id');
  Future<Map<String, dynamic>> database(NotionWorkspace ws, String id) => call(ws, 'GET', '/databases/$id');
  Future<Map<String, dynamic>> block(NotionWorkspace ws, String id) => call(ws, 'GET', '/blocks/$id');

  Future<List<Map<String, dynamic>>> children(NotionWorkspace ws, String id, {int max = 300}) async {
    final out = <Map<String, dynamic>>[];
    String? cursor;
    do {
      final r = await call(ws, 'GET', '/blocks/$id/children', query: {'page_size': '100', 'start_cursor': cursor});
      for (final b in (r['results'] as List? ?? const [])) {
        out.add((b as Map).cast<String, dynamic>());
      }
      cursor = r['has_more'] == true ? r['next_cursor'] as String? : null;
    } while (cursor != null && out.length < max);
    return out;
  }

  Future<List<Map<String, dynamic>>> queryDatabase(NotionWorkspace ws, String id,
      {Object? filter, Object? sorts, int limit = 100}) async {
    final out = <Map<String, dynamic>>[];
    String? cursor;
    do {
      final r = await call(ws, 'POST', '/databases/$id/query', json: {
        'filter': ?filter,
        'sorts': ?sorts,
        'page_size': (limit - out.length).clamp(1, 100),
        'start_cursor': ?cursor,
      });
      for (final p in (r['results'] as List? ?? const [])) {
        out.add((p as Map).cast<String, dynamic>());
      }
      cursor = r['has_more'] == true ? r['next_cursor'] as String? : null;
    } while (cursor != null && out.length < limit);
    return out;
  }

  /// [ws]'s write root: its own, or the TUCSON root for the workspace that
  /// holds it (set at login).
  static String? rootOf(NotionWorkspace ws) => ws.root == null ? null : normalizeId(ws.root!);

  /// Whether [id] is [ws]'s write root or beneath it, following parents up
  /// to the workspace.
  Future<bool> underRoot(NotionWorkspace ws, String id) async {
    final root = rootOf(ws);
    if (root == null) return false;
    var current = id;
    var kind = 'page';
    for (var hop = 0; hop < 30; hop++) {
      if (normalizeId(current) == root) return true;
      final Map<String, dynamic> object;
      try {
        object = switch (kind) {
          'database' => await database(ws, current),
          'block' => await block(ws, current),
          _ => await page(ws, current),
        };
      } on ApiException catch (e) {
        // A page id that is really a database (or the reverse).
        if ((e.status == 400 || e.status == 404) && kind != 'block') {
          kind = kind == 'page' ? 'database' : 'block';
          continue;
        }
        rethrow;
      }
      final parent = (object['parent'] as Map?)?.cast<String, dynamic>() ?? const {};
      switch (parent['type']) {
        case 'page_id':
          current = parent['page_id'] as String;
          kind = 'page';
        case 'database_id':
          current = parent['database_id'] as String;
          kind = 'database';
        case 'block_id':
          current = parent['block_id'] as String;
          kind = 'block';
        default:
          return false; // Reached the workspace.
      }
    }
    return false;
  }

  Future<Map<String, dynamic>> createPage(NotionWorkspace ws, Map<String, dynamic> body) =>
      call(ws, 'POST', '/pages', json: body);

  Future<Map<String, dynamic>> appendChildren(NotionWorkspace ws, String id, List<Map<String, dynamic>> blocks) =>
      call(ws, 'PATCH', '/blocks/$id/children', json: {'children': blocks});

  Future<Map<String, dynamic>> updatePage(NotionWorkspace ws, String id, Map<String, dynamic> properties) =>
      call(ws, 'PATCH', '/pages/$id', json: {'properties': properties});
}

/// Plain text of a rich-text array.
String richText(Object? rich) => [
  for (final r in (rich as List? ?? const [])) (r as Map)['plain_text'] ?? '',
].join();

/// A page's title, whatever its title property is called.
String pageTitle(Map<String, dynamic> page) {
  if (page['object'] == 'database') return richText(page['title']);
  final props = (page['properties'] as Map?) ?? const {};
  for (final p in props.values) {
    if ((p as Map)['type'] == 'title') return richText(p['title']);
  }
  return '';
}

/// A property's value as plain JSON (text, number, date range, names).
Object? propertyValue(Map<String, dynamic> p) {
  final type = p['type'] as String?;
  final v = p[type];
  return switch (type) {
    'title' || 'rich_text' => richText(v),
    'select' || 'status' => (v as Map?)?['name'],
    'multi_select' => [for (final o in (v as List? ?? const [])) (o as Map)['name']],
    'date' => v == null ? null : {'start': (v as Map)['start'], 'end': v['end']},
    'people' => [for (final o in (v as List? ?? const [])) (o as Map)['name'] ?? o['id']],
    'relation' => [for (final o in (v as List? ?? const [])) (o as Map)['id']],
    'formula' => (v as Map?)?[v?['type']],
    'rollup' => (v as Map?)?[v?['type']],
    _ => v,
  };
}

/// Simple Markdown-ish text as Notion blocks: `# `/`## `/`### ` headings,
/// `- ` bullets, `[ ] `/`[x] ` to-dos, other lines paragraphs.
List<Map<String, dynamic>> textToBlocks(String text) {
  Map<String, dynamic> b(String type, String content, [Map<String, dynamic> extra = const {}]) => {
    'object': 'block',
    'type': type,
    type: {
      'rich_text': [
        for (var i = 0; i < content.length || i == 0; i += 2000)
          {
            'type': 'text',
            'text': {'content': content.substring(i, i + 2000 > content.length ? content.length : i + 2000)},
          },
      ],
      ...extra,
    },
  };
  final out = <Map<String, dynamic>>[];
  for (final line in text.split('\n')) {
    if (line.trim().isEmpty) continue;
    if (line.startsWith('### ')) {
      out.add(b('heading_3', line.substring(4)));
    } else if (line.startsWith('## ')) {
      out.add(b('heading_2', line.substring(3)));
    } else if (line.startsWith('# ')) {
      out.add(b('heading_1', line.substring(2)));
    } else if (line.startsWith('- ') || line.startsWith('* ')) {
      out.add(b('bulleted_list_item', line.substring(2)));
    } else if (line.startsWith('[ ] ') || line.startsWith('[x] ')) {
      out.add(b('to_do', line.substring(4), {'checked': line.startsWith('[x]')}));
    } else {
      out.add(b('paragraph', line));
    }
  }
  return out;
}

/// A block as one line of text (with its type when it is not a paragraph).
String blockLine(Map<String, dynamic> block) {
  final type = block['type'] as String? ?? '';
  final body = (block[type] as Map?) ?? const {};
  final text = richText(body['rich_text']);
  return switch (type) {
    'heading_1' => '# $text',
    'heading_2' => '## $text',
    'heading_3' => '### $text',
    'bulleted_list_item' => '- $text',
    'numbered_list_item' => '1. $text',
    'to_do' => '[${body['checked'] == true ? 'x' : ' '}] $text',
    'child_page' => '[page: ${body['title']}] (${block['id']})',
    'child_database' => '[database: ${body['title']}] (${block['id']})',
    'paragraph' || 'quote' || 'callout' || 'toggle' => text,
    'code' => '```\n$text\n```',
    'divider' => '---',
    'table_row' => '| ${[for (final c in (body['cells'] as List? ?? const [])) richText(c)].join(' | ')} |',
    _ => text.isEmpty ? '[$type]' : text,
  };
}
