import 'credentials.dart';
import 'http_json.dart';

/// The TUCSON root page in the operator's Notion workspace. Writes are
/// allowed only on this page and beneath it.
const defaultNotionRoot = '3c680c8d-827a-8069-915e-f72b3990b121';

/// Notion's public REST API (https://developers.notion.com/reference) with an
/// internal integration token. The integration sees only the pages the
/// operator shared with it.
class NotionApi {
  NotionApi(this.credentials, {Uri? apiBase, String? root})
    : _api = JsonHttp(apiBase ?? Uri.parse('https://api.notion.com/v1')),
      root = normalizeId(root ?? defaultNotionRoot);

  static const version = '2022-06-28';
  static const notConnected =
      'Notion is not connected: no integration token in Secret Manager '
      '(tucson-credentials). The operator creates an internal integration, shares '
      'the TUCSON root and strategy pages with it, and runs `tucson_mcp set-notion`.';

  final Credentials credentials;
  final JsonHttp _api;

  /// The write root, as 32 hex digits.
  final String root;

  static String normalizeId(String id) => id.replaceAll('-', '').toLowerCase();

  Future<Map<String, dynamic>> _call(String method, String path,
      {Map<String, Object?> query = const {}, Object? json}) async {
    final token = (await credentials.values())[CredentialKeys.notionToken];
    if (token == null) throw NotConnected(notConnected);
    final r = await _api.send(method, _api.url(path, query),
        headers: {'Authorization': 'Bearer $token', 'Notion-Version': version}, json: json);
    if (r.ok) return r.json;
    final message = r.json['message'] ?? r.body;
    throw ApiException(r.status, 'Notion $method $path failed (HTTP ${r.status}): $message');
  }

  Future<Map<String, dynamic>> me() => _call('GET', '/users/me');

  Future<List<Map<String, dynamic>>> search(String query, {String? type, int limit = 20}) async {
    final r = await _call('POST', '/search', json: {
      'query': query,
      if (type != null) 'filter': {'property': 'object', 'value': type},
      'page_size': limit.clamp(1, 100),
    });
    return [for (final x in (r['results'] as List? ?? const [])) (x as Map).cast<String, dynamic>()];
  }

  Future<Map<String, dynamic>> page(String id) => _call('GET', '/pages/$id');
  Future<Map<String, dynamic>> database(String id) => _call('GET', '/databases/$id');
  Future<Map<String, dynamic>> block(String id) => _call('GET', '/blocks/$id');

  Future<List<Map<String, dynamic>>> children(String id, {int max = 300}) async {
    final out = <Map<String, dynamic>>[];
    String? cursor;
    do {
      final r = await _call('GET', '/blocks/$id/children',
          query: {'page_size': '100', 'start_cursor': cursor});
      for (final b in (r['results'] as List? ?? const [])) {
        out.add((b as Map).cast<String, dynamic>());
      }
      cursor = r['has_more'] == true ? r['next_cursor'] as String? : null;
    } while (cursor != null && out.length < max);
    return out;
  }

  Future<List<Map<String, dynamic>>> queryDatabase(String id,
      {Object? filter, Object? sorts, int limit = 100}) async {
    final out = <Map<String, dynamic>>[];
    String? cursor;
    do {
      final r = await _call('POST', '/databases/$id/query', json: {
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

  /// Whether [id] (a page, database or block) is the write root or beneath
  /// it, following parents up to the workspace.
  Future<bool> underRoot(String id) async {
    var current = id;
    var kind = 'page';
    for (var hop = 0; hop < 30; hop++) {
      if (normalizeId(current) == root) return true;
      final Map<String, dynamic> object;
      try {
        object = switch (kind) {
          'database' => await database(current),
          'block' => await block(current),
          _ => await page(current),
        };
      } on ApiException catch (e) {
        // A page id that is really a database (or the reverse).
        if (e.status == 400 || e.status == 404) {
          if (kind == 'page') {
            kind = 'database';
            continue;
          }
          if (kind == 'database') {
            kind = 'block';
            continue;
          }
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

  Future<Map<String, dynamic>> createPage(Map<String, dynamic> body) => _call('POST', '/pages', json: body);

  Future<Map<String, dynamic>> appendChildren(String id, List<Map<String, dynamic>> blocks) =>
      _call('PATCH', '/blocks/$id/children', json: {'children': blocks});

  Future<Map<String, dynamic>> updatePage(String id, Map<String, dynamic> properties) =>
      _call('PATCH', '/pages/$id', json: {'properties': properties});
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
    _ => text.isEmpty ? '[$type]' : text,
  };
}
