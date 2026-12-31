import 'dart:convert';

import 'package:service_mesh/service_mesh.dart' hide Placement;

/// Reads a whole collection, or all of it since a time, page by page and only
/// the fields asked for. (The shared client's `query` has neither, and its
/// `list` stops at its maximum without saying so.)
extension Pages on Firestore {
  /// Every document of [collection] with only [fields]; with [since], those
  /// whose timestamp field is at or after that time, oldest first. All of
  /// them, or it throws: never a part.
  Future<List<Doc>> readAll(String collection, {required List<String> fields, (String field, DateTime at)? since, int pageSize = 500}) async {
    final out = <Doc>[];
    final by = since?.$1;
    List<Object?>? after;
    while (true) {
      final r = await rest.send('POST', Uri.parse('https://firestore.googleapis.com/v1/projects/${rest.project}/databases/$database/documents:runQuery'), json: {
        'structuredQuery': {
          'select': {'fields': [for (final f in {...fields, ?by}) {'fieldPath': f}]},
          'from': [{'collectionId': collection}],
          if (since != null)
            'where': {'fieldFilter': {'field': {'fieldPath': by}, 'op': 'GREATER_THAN_OR_EQUAL', 'value': encodeValue(since.$2)}},
          'orderBy': [
            for (final f in [?by, '__name__']) {'field': {'fieldPath': f}, 'direction': 'ASCENDING'},
          ],
          if (after != null) 'startAt': {'values': after, 'before': false},
          'limit': pageSize,
        },
      });
      if (!r.ok) throw StateError('Firestore read of $collection failed (${r.status}): ${r.body}');
      var n = 0;
      for (final row in jsonDecode(r.body) as List) {
        if ((row as Map)['error'] case final e?) throw StateError('Firestore read of $collection broke off: $e');
        if (row['document'] case final Map<String, dynamic> d) {
          final name = d['name'] as String, raw = d['fields'] as Map<String, dynamic>? ?? const {};
          out.add(Doc(name.split('/documents/').last, decodeFields(raw), d['updateTime'] as String?));
          after = [?raw[by], {'referenceValue': name}];
          n++;
        }
      }
      if (n < pageSize) return out;
    }
  }
}
