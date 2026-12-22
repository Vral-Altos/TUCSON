import 'contexts.dart';

/// His contexts to begin with, from TUCSON's doctrine §4–5 (LETR on the NS
/// rota) and the scheduler's old context blocks: what schedule_sessions went
/// by until now, and what it could not say (coffee, naps, early nights).
abstract final class ContextSeeds {
  /// [old]: `tucson_preferences/context_blocks` as it was.
  static ({List<LetrContext> contexts, ContextSettings settings}) from(Map<String, Object?> old, {DateTime? now}) {
    final contexts = <LetrContext>[];
    for (final b in old['blocks'] is List ? old['blocks'] as List : const []) {
      if (b is! Map) continue;
      final name = '${b['name']}', tier = (b['tier'] as num?)?.toInt();
      // No days meant every off-shift day.
      final days = [for (final d in b['days'] is List ? b['days'] as List : const []) '$d'];
      contexts.add(LetrContext(
        id: name.toLowerCase().replaceAll(RegExp('[^a-z0-9]+'), '-'), name: name, color: LetrContext.colorFor(tier), tier: tier, priority: 10,
        interruptible: tier == 5 ? true : null, notes: '${b['note'] ?? ''}',
        rules: [ContextRule(days: days.isEmpty ? const ['off1', 'off2'] : days, start: ClockTime.parse(b['start']), end: ClockTime.parse(b['end']))],
        by: 'tucson', reason: 'Doctrine §4: energy on off-shift days', createdAt: now, updatedAt: now,
      ));
    }
    LetrContext more(String id, String name, String color, List<ContextRule> rules, String reason,
            {int? delta, String? location, bool? interruptible, bool advisory = false, int priority = 0, String notes = ''}) =>
        LetrContext(id: id, name: name, color: color, tierDelta: delta, location: location, interruptible: interruptible, advisory: advisory,
            priority: priority, rules: rules, notes: notes, by: 'tucson', reason: reason, createdAt: now, updatedAt: now);
    const rest = 'nap, exercise, gym, workout, run, swim, sport, PT, training';
    contexts.addAll([
      more('on-shift', 'on shift', '#5E6B78', const [ContextRule(days: ['shift'], start: 0, end: 1440)], 'Doctrine §5: on shift, time is unpredictable',
          location: 'camp', interruptible: true, priority: 20, notes: 'Interruptible, admin or mundane work; Claude Code from the phone.'),
      more('after-coffee', 'after coffee', '#C98B4B', const [ContextRule(type: ContextRuleType.event, match: 'coffee, espresso, latte', fromMinutes: 20, toMinutes: 180)],
          'Doctrine §4: caffeine lifts the hours after it', delta: -1),
      more('after-nap', 'after a nap', '#3FA7B5', const [ContextRule(type: ContextRuleType.event, match: 'nap', toMinutes: 120)],
          'Doctrine §4: sharp clarity right after a nap', delta: -1),
      more('early-night', 'early night', '#5E5A8A', const [
        ContextRule(start: 18 * 60, end: 22 * 60 + 30, conditions: [ContextCondition(match: 'sleep, lights out, bedtime', sameDay: true, startFrom: 18 * 60, startTo: 22 * 60 + 45)]),
      ], 'Doctrine §4: sleep before 22:45 cuts the second coffee, so the evening peak drops', delta: 2),
      more('no-rest', 'no nap or exercise', '#8D6E63', const [
        ContextRule(days: ['off1', 'off2'], start: 16 * 60, end: 18 * 60, conditions: [ContextCondition(match: rest, not: true)]),
      ], 'Doctrine §4: 1600–1800 stays dull without a nap or exercise before it', delta: 1, advisory: true,
          notes: 'Shown only: Sessions may still go here (his rule of 03/12/26).'),
    ]);
    return (contexts: contexts, settings: ContextSettings.fromFields(old));
  }
}
