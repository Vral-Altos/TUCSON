import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart';

import 'calendar_mirror.dart';

/// The operator's reminder settings as the server sees them: his
/// `users/{uid}/notifyPrefs/tucson` (the plan has one owner: the first user
/// with TUCSON preferences, else with a TUCSON device) and the calendars'
/// Google defaults (the mirror's `calendarList`).
class ReminderStore {
  ReminderStore(this.db);

  final Firestore db;

  /// The owner's preference document path, or null when there is no TUCSON
  /// user yet.
  Future<String?> prefsPath() async {
    final prefs = [
      for (final d in await db.query('notifyPrefs', group: true))
        if (d.path.endsWith('/notifyPrefs/tucson') && d.path.startsWith('users/')) d.path,
    ]..sort();
    if (prefs.isNotEmpty) return prefs.first;
    final tokens = [
      for (final d in await db.query('pushTokens', group: true))
        if (d.data['app'] == 'tucson' && d.path.startsWith('users/')) d.path.split('/')[1],
    ]..sort();
    return tokens.isEmpty ? null : 'users/${tokens.first}/notifyPrefs/tucson';
  }

  Future<Map<String, Object?>?> prefs() async {
    final path = await prefsPath();
    return path == null ? null : (await db.get(path))?.data;
  }

  Future<ReminderSettings> settings() async {
    final (p, status) = await (prefs(), db.get(CalendarMirror.statusPath)).wait;
    return ReminderSettings.from(p, status?.data);
  }

  /// Saves [s] (only the reminder fields of the document).
  Future<void> save(ReminderSettings s) async {
    final path = await prefsPath();
    if (path == null) throw const FormatException('No TUCSON user yet: open tucson.vraltos.dev and turn on notifications first.');
    final fields = s.toPrefs();
    await db.set(path, fields, mask: fields.keys.toList());
  }

  /// The settings' signature the nodes were last stamped with.
  static const settingsPath = 'tucson_plan_sync/reminder_settings';

  /// After the settings changed (or the first time): `remindAt` on every
  /// node from [settings]. Returns how many moved.
  Future<int> restampIfChanged(ReminderSettings settings, DateTime now) async {
    final state = await db.get(settingsPath);
    final sig = settings.signature;
    if (state?.data['signature'] == sig) return 0;
    final moves = <String, DateTime?>{};
    for (final d in await db.list(PlanCollections.nodes, max: 5000)) {
      final at = settings.remindAt(PlanNode.fromFields(d.id, d.data), now);
      final stored = d.data[ReminderSettings.remindAtField];
      if (at == null ? stored != null : !(stored is DateTime && stored.isAtSameMomentAs(at))) moves[d.id] = at;
    }
    await setRemindAt(moves);
    await db.set(settingsPath, {'signature': sig, 'at': now});
    return moves.length;
  }

  /// Sets `remindAt` on nodes ([updates]: node id → time or null), skipping
  /// any deleted meanwhile.
  Future<void> setRemindAt(Map<String, DateTime?> updates) async {
    Map<String, Object?> write(String id, DateTime? at) => {
      ...db.updateWrite('${PlanCollections.nodes}/$id', {ReminderSettings.remindAtField: at}),
      'currentDocument': {'exists': true},
    };
    final ids = updates.keys.toList();
    for (var i = 0; i < ids.length; i += 400) {
      final chunk = ids.sublist(i, i + 400 > ids.length ? ids.length : i + 400);
      try {
        await db.commit([for (final id in chunk) write(id, updates[id])]);
      } catch (_) {
        for (final id in chunk) {
          try {
            await db.commit([write(id, updates[id])]);
          } catch (_) {
            // Deleted since: nothing to remind of.
          }
        }
      }
    }
  }
}
