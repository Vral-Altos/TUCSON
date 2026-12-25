import 'dart:convert';
import 'dart:io';

import 'package:service_mesh/service_mesh.dart';

import 'calendar_api.dart';

/// Full copies of TUCSON's collections as JSON files (one per collection,
/// values in Firestore's own encoding, so nothing is lost), taken before a
/// migration. A backup holds the operator's plan: keep it out of git.
abstract final class Backup {
  /// The plan itself: what a move changes and a restore puts back.
  static const plan = [
    'tucson_plan_nodes', 'tucson_plan_links', 'tucson_plan_canvases', 'tucson_plan_placements', 'tucson_plan_processing',
    'tucson_plan_answers', 'tucson_plan_rollouts', 'tucson_plan_settings',
  ];
  static const collections = [
    ...plan, 'tucson_contexts', 'tucson_plan_changes', 'tucson_plan_sync', 'tucson_proposals', 'tucson_versions',
    'tucson_overrides', 'tucson_preferences',
  ];

  /// Writes every collection to [dir], and with [calendar] every Google event
  /// from the start of last month to a year ahead (`google_events.json`: calendar id →
  /// events as Google returns them); returns the count of each.
  static Future<Map<String, int>> save(Firestore db, Directory dir, {CalendarApi? calendar}) async {
    if (dir.existsSync() && dir.listSync().isNotEmpty) throw FormatException('${dir.path} is not empty');
    dir.createSync(recursive: true);
    final counts = <String, int>{};
    for (final c in collections) {
      final docs = await db.list(c, max: 100000);
      File('${dir.path}/$c.json').writeAsStringSync(jsonEncode({for (final d in docs) d.id: encodeFields(d.data)}));
      counts[c] = docs.length;
    }
    if (calendar != null) {
      final now = DateTime.now();
      final ids = [for (final c in await calendar.listCalendars()) c['id'] as String];
      final events = await Future.wait([
        for (final id in ids)
          // Whole months, so that two backups of a month have the same span.
          calendar.listEvents(id, timeMin: DateTime.utc(now.year, now.month - 1), timeMax: DateTime.utc(now.year + 1, now.month + 1), max: 100000),
      ]);
      File('${dir.path}/google_events.json').writeAsStringSync(jsonEncode(Map.fromIterables(ids, events)));
      counts['google_events'] = events.fold(0, (n, e) => n + e.length);
    }
    return counts;
  }

  /// A saved collection: id → fields.
  static Map<String, Map<String, Object?>> read(Directory dir, String collection) {
    final raw = jsonDecode(File('${dir.path}/$collection.json').readAsStringSync()) as Map<String, dynamic>;
    return {for (final e in raw.entries) e.key: decodeFields(e.value as Map<String, dynamic>)};
  }
}
