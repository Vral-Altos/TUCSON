import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart' hide Placement;

import 'plan.dart';
import 'schedule.dart' show TucsonCollections;
import 'sessions.dart';

/// TUCSON's questions about the plan, asked when he can answer them: at most
/// one push a day, at a free moment, grouped. What he settled is never asked
/// again ([PlanProcessing]); what he leaves open is not pushed again for a
/// week (the app's badge still counts it). Run by the runner's sweep
/// (`tucson_mcp processing-digest`).
class ProcessingDigest {
  ProcessingDigest(this.db, this.push, {DateTime Function()? clock, this.offset = operatorUtcOffset}) : _clock = clock ?? DateTime.now;

  final Firestore db;
  final PushSender push;
  final DateTime Function() _clock;
  final Duration offset;

  static const statePath = 'tucson_plan_sync/processing';
  static const again = Duration(days: 7);

  /// His waking, answering hours (local).
  static const fromHour = 9, toHour = 22;

  Future<String> run() async {
    final now = _clock().toUtc();
    final wall = now.add(offset);
    if (wall.hour < fromHour || wall.hour >= toHour) return 'processing: quiet hours';
    final today = wall.toIso8601String().substring(0, 10);
    final state = await db.get(statePath);
    if (state?.data['askedOn'] == today) return 'processing: asked today';
    if ((await push.devices('tucson')).isEmpty) return 'processing: no devices';

    final store = PlanStore(db, clock: _clock);
    final data = await store.load();
    if (_busy(data, now) case final what?) return 'processing: not now ($what)';
    final cfg = (await db.get('${TucsonCollections.preferences}/${ContextBlocks.docId}'))?.data;
    if (cfg != null && SessionPlanner.tierAt(data, ContextBlocks.fromFields(cfg), now) == 1) return 'processing: not now (peak block)';

    final entries = [
      for (final e in PlanProcessing.of(data, now: now))
        if (e.isQuestion && !e.nodeIds.every((id) => switch (data.processing[id]?.askedAt) { final t? => now.difference(t) < again, _ => false })) e,
    ];
    if (entries.isEmpty) return 'processing: nothing to ask';
    final asked = entries.take(5).toList();
    final sent = await push.deliver(note(data, entries, asked), presence: true);
    if (sent == 0) return 'processing: he is in TUCSON, or has these off';
    var after = data;
    final marks = <Change>[];
    for (final e in asked) {
      final c = PlanEdits(after, (_) => '', clock: () => now).asked(e);
      marks.add(c);
      after = after.after(c);
    }
    await store.apply(Change.join('Asked', marks), summary: 'Asked about ${asked.length} item${asked.length == 1 ? '' : 's'} on the Processing list', base: data);
    await db.set(statePath, {'askedOn': today, 'at': now, 'asked': asked.length});
    return 'processing: asked about ${asked.length} of ${entries.length}';
  }

  /// What he is in the middle of, or about to start.
  static String? _busy(PlanData data, DateTime now) {
    final rollouts = Rollouts(data);
    for (final n in data.nodes.values) {
      if (rollouts.stateOf(n) != RolloutState.on || n.startAt == null || n.status == NodeStatus.dropped || n.kind.isPoint) continue;
      final end = n.endAt ?? n.startAt!.add(const Duration(minutes: 30));
      // Whole days: holidays and birthdays are free time, a shift is not.
      final shift = n.isCalendarEvent && n.title.trim().toLowerCase().startsWith('shift');
      if (end.difference(n.startAt!) >= const Duration(hours: 20) && !shift) continue;
      if (n.startAt!.isBefore(now.add(const Duration(minutes: 15))) && end.isAfter(now.subtract(const Duration(minutes: 5)))) return n.title;
    }
    return null;
  }

  static PushNote note(PlanData data, List<ProcessingEntry> all, List<ProcessingEntry> asked) {
    String line(ProcessingEntry e) {
      final title = data.nodes[e.nodeIds.first]!.title;
      return switch (e.reason) {
        ProcessingReason.looksLikeWork => '"$title": an event, or work?',
        ProcessingReason.noParent => 'Where does "$title" belong?',
        ProcessingReason.noChildren => 'What comes under "$title"?',
        ProcessingReason.wrongLevel => e.nodeIds.length == 1 ? '"$title": ${e.detail}' : e.detail,
        ProcessingReason.duplicate => '"$title": the same thing twice?',
        _ => '"$title": ${e.detail.isEmpty ? e.reason.label : e.detail}',
      };
    }

    return PushNote(
      app: 'tucson', kind: 'processing',
      title: all.length == 1 ? 'One thing to settle' : '${all.length} things to settle when you are free',
      body: [for (final e in asked.take(3)) line(e)].join('\n'),
      url: '/?panel=processing', tag: 'processing',
    );
  }
}
