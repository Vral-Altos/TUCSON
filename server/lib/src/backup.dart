import 'dart:convert';
import 'dart:io';

import 'package:service_mesh/service_mesh.dart';

/// Full copies of TUCSON's collections as JSON files (one per collection,
/// values in Firestore's own encoding, so nothing is lost), taken before a
/// migration. A backup holds the operator's plan: keep it out of git.
abstract final class Backup {
  static const collections = [
    'tucson_plan_nodes', 'tucson_plan_links', 'tucson_plan_canvases', 'tucson_plan_placements',
    'tucson_plan_changes', 'tucson_plan_sync', 'tucson_proposals', 'tucson_versions',
    'tucson_overrides', 'tucson_preferences', 'tucson_plan_processing',
  ];

  /// Writes every collection to [dir]; returns the count of each.
  static Future<Map<String, int>> save(Firestore db, Directory dir) async {
    if (dir.existsSync() && dir.listSync().isNotEmpty) throw FormatException('${dir.path} is not empty');
    dir.createSync(recursive: true);
    final counts = <String, int>{};
    for (final c in collections) {
      final docs = await db.list(c, max: 100000);
      File('${dir.path}/$c.json').writeAsStringSync(jsonEncode({for (final d in docs) d.id: encodeFields(d.data)}));
      counts[c] = docs.length;
    }
    return counts;
  }

  /// A saved collection: id → fields.
  static Map<String, Map<String, Object?>> read(Directory dir, String collection) {
    final raw = jsonDecode(File('${dir.path}/$collection.json').readAsStringSync()) as Map<String, dynamic>;
    return {for (final e in raw.entries) e.key: decodeFields(e.value as Map<String, dynamic>)};
  }
}
