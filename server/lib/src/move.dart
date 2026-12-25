import 'dart:convert';
import 'dart:io';

import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart' hide Placement;

import 'backup.dart';
import 'plan.dart';
import 'plan_model.dart';
import 'reminder_store.dart';

/// The one-time move of the stored plan to model 6 ([PlanMove]), and the way
/// back. Each is one commit: all of it, or nothing. Google Calendar is not
/// touched by either.
class PlanMover {
  PlanMover(this.db, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;
  final Firestore db;
  final DateTime Function() _clock;

  static const _moved = [PlanCollections.nodes, PlanCollections.links, PlanCollections.placements, PlanCollections.canvases, PlanCollections.processing];

  /// To the letter (the stamps too), whatever order the fields came in.
  static bool _same(Map<String, Object?>? a, Map<String, Object?>? b) {
    Object? sorted(Object? v) => switch (v) {
      Map m => {for (final k in m.keys.toList()..sort()) k: sorted(m[k])},
      List l => [for (final x in l) sorted(x)],
      _ => v,
    };
    String? text(Map<String, Object?>? m) => m == null ? null : jsonEncode(sorted(encodeFields(m)));
    return text(a) == text(b);
  }

  String _name(String path) => 'projects/${db.rest.project}/databases/${db.database}/documents/$path';

  Map<String, Object?> _write(String path, Map<String, Object?>? before, Map<String, Object?>? after, String? readAt) => {
    if (after == null) 'delete': _name(path) else ...db.updateWrite(path, after, mask: {...?before?.keys, ...after.keys}.toList()),
    'currentDocument': readAt == null ? {'exists': false} : {'updateTime': readAt},
  };

  /// What the move does, by case; with [apply], does it: only when the plan is
  /// as it is in the backup [dir] taken just before.
  Future<Map<String, Object?>> run({bool apply = false, Directory? dir}) async {
    final marker = await db.get(PlanModel.path);
    if (marker?.data['model'] == PlanNode.model) return {'moved': false, 'why': 'the plan is of model ${PlanNode.model} already'};
    final now = _clock().toUtc();
    final docs = {for (final c in _moved) c: {for (final d in await db.list(c, max: 100000)) d.id: d}};
    Map<String, Map<String, Object?>> of(String c) => {for (final d in docs[c]!.values) d.id: d.data};
    final m = PlanMove.of(
      nodes: of(PlanCollections.nodes), links: of(PlanCollections.links), processing: of(PlanCollections.processing),
      canvases: of(PlanCollections.canvases), placements: of(PlanCollections.placements), newId: PlanStore(db).newId, now: now,
    );
    for (final w in m.change.writes) {
      if (w.collection != PlanCollections.nodes) continue;
      if (PlanRules.node(PlanNode.fromFields(w.id, w.after!)) case final why?) throw StateError('${w.id} would break a rule: $why');
    }
    final out = <String, Object?>{
      'cases': {for (final e in m.cases.entries) e.key: e.value},
      'writes': {for (final c in _moved) c: m.change.writes.where((w) => w.collection == c).length},
      'nodes': {'before': docs[PlanCollections.nodes]!.length, 'after': docs[PlanCollections.nodes]!.length + m.change.writes.where((w) => w.collection == PlanCollections.nodes && w.before == null).length},
    };
    if (!apply) return {'moved': false, 'dryRun': true, ...out};
    if (dir == null) throw const FormatException('--apply needs the backup just taken');
    for (final c in _moved) {
      final saved = Backup.read(dir, c), live = of(c);
      final differ = [for (final id in {...saved.keys, ...live.keys}) if (!_same(saved[id], live[id])) id];
      if (differ.isNotEmpty) throw StateError('$c changed since the backup (${differ.length}): take a new one');
    }
    final stamped = (await ReminderStore(db).settings()).stamp(m.change, now);
    await db.commit([
      for (final w in stamped.writes) _write(w.path, w.before, w.after, docs[w.collection]![w.id]?.updateTime),
      db.updateWrite(PlanModel.path, {...PlanModel.mark(PlanNode.model, now), 'backup': dir.path}),
    ]);
    return {'moved': true, ...out};
  }

  /// Puts the plan's collections back as they are in [dir], in one commit.
  /// Refuses when the plan was edited since the move, unless [force]; says
  /// what those edits are.
  Future<Map<String, Object?>> restore(Directory dir, {bool apply = false, bool force = false}) async {
    final marker = (await db.get(PlanModel.path))?.data;
    final at = marker?['at'];
    final writes = <Map<String, Object?>>[];
    final since = <String>{};
    final counts = <String, int>{};
    for (final c in Backup.plan) {
      final file = File('${dir.path}/$c.json');
      final saved = file.existsSync() ? Backup.read(dir, c) : const <String, Map<String, Object?>>{};
      final live = {for (final d in await db.list(c, max: 100000)) d.id: d};
      for (final id in {...saved.keys, ...live.keys}) {
        final now = live[id], old = saved[id];
        if (_same(now?.data, old)) continue;
        if (now != null && at is DateTime && now.updateTime != null && DateTime.parse(now.updateTime!).isAfter(at.add(const Duration(minutes: 1)))) since.add('$c/$id');
        writes.add(_write('$c/$id', now?.data, old, now?.updateTime));
        counts[c] = (counts[c] ?? 0) + 1;
      }
    }
    final out = {'writes': counts, 'editedSinceTheMove': since.length, if (since.isNotEmpty) 'edited': since.take(50).toList()};
    if (!apply) return {'restored': false, 'dryRun': true, ...out};
    if (since.isNotEmpty && !force) throw StateError('${since.length} documents were edited since the move and would be lost: --force to go on ($since)');
    await db.commit([...writes, {'delete': _name(PlanModel.path)}]);
    return {'restored': true, ...out};
  }
}

/// The operator's Google Calendar as it matters to him: which events, when,
/// called what, with whom. Taken before and after the move, and compared.
abstract final class CalendarPrint {
  /// Calendar and event id → what it says.
  static Map<String, String> of(Map<String, List<Map<String, dynamic>>> events) => {
    for (final e in events.entries)
      for (final x in e.value)
        '${e.key}/${x['id']}': jsonEncode([
          x['summary'], x['start'], x['end'], x['status'], x['location'], x['description'], x['recurrence'], x['recurringEventId'], x['colorId'], x['transparency'],
          x['reminders'], x['etag'], x['updated'],
          [for (final a in x['attendees'] as List? ?? const []) [(a as Map)['email'], a['responseStatus']]],
        ]),
  };

  static Map<String, List<Map<String, dynamic>>> read(File f) => {
    for (final e in (jsonDecode(f.readAsStringSync()) as Map<String, dynamic>).entries)
      e.key: [for (final x in e.value as List) (x as Map).cast<String, dynamic>()],
  };

  /// Between two backups' events.
  static ({int same, List<String> changed, List<String> gone, List<String> added}) compare(Map<String, String> a, Map<String, String> b) => (
    same: a.keys.where((k) => a[k] == b[k]).length,
    changed: [for (final k in a.keys) if (b.containsKey(k) && a[k] != b[k]) k],
    gone: [for (final k in a.keys) if (!b.containsKey(k)) k],
    added: [for (final k in b.keys) if (!a.containsKey(k)) k],
  );
}
