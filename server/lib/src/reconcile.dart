import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart' hide Placement;

import 'calendar_api.dart';
import 'calendar_mirror.dart' show operatorOffset;
import 'plan.dart';
import 'schedule.dart' as cal;

/// Makes one object of what is in the plan twice (DECISIONS.md 22/12/26):
/// finds the pairs ([Reconciler]), merges the sure ones ([PlanEdits.merge])
/// with what Google Calendar needs for it, and puts the doubtful ones on the
/// Processing list to ask about.
///
/// Each batch is one version in Google Calendar (`calendar_rollback`) and one
/// change of the plan (`plan_revert`, whose reason names the version). Never
/// changed without asking: events with other people, somebody else's, and
/// those of a read-only calendar.
class Reconcile {
  Reconcile(this.db, this.plan, this.schedule, this.calendar, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final Firestore db;
  final PlanStore plan;
  final cal.Schedule schedule;
  final CalendarApi calendar;
  final DateTime Function() _clock;

  /// The last run; `automatic` is set by the first one applied by hand.
  static const statusPath = 'tucson_plan_sync/reconcile';

  /// How far back pairs are looked for (null: everything).
  static const back = Duration(days: 14);

  static const _maxWrites = 150;

  /// What the runner's sweep does after a sync: applies, once a day or when
  /// the sync [changed] something, and only after a first run by hand.
  Future<Map<String, Object?>?> afterSync({required bool changed}) async {
    final status = (await db.get(statusPath))?.data;
    if (status?['automatic'] != true) return null;
    final last = status!['at'];
    if (!changed && last is DateTime && _clock().difference(last) < const Duration(hours: 20)) return null;
    return run(apply: true);
  }

  /// Finds (and with [apply] merges) duplicates among what ended in the last
  /// two weeks or is to come; [all]: the whole plan.
  Future<Map<String, Object?>> run({bool apply = false, bool all = false}) async {
    final now = _clock().toUtc();
    for (var tries = 1; ; tries++) {
      try {
        return await _run(now, apply: apply, all: all);
      } on PreconditionFailed {
        if (tries == 3) rethrow; // edited each time while it ran
      }
    }
  }

  Future<Map<String, Object?>> _run(DateTime now, {required bool apply, required bool all}) async {
    final since = now.subtract(back);
    final merged = <Map<String, Object?>>[], asked = <Map<String, Object?>>[], versions = <String>[], changes = <String>[];
    final skip = <String>{}; // pairs that must be asked about
    final reserved = <DuplicateMatch>[];
    var writable = <String, bool>{};
    var more = true;
    while (more) {
      more = false;
      final base = await plan.load();
      var data = base;
      final steps = <Change>[], google = <cal.Change>[];
      var writes = 0;
      final before = merged.length;
      final found = Reconciler.matches(data, from: all ? null : since);
      for (final m in found.where((m) => m.confidence.sure && !skip.contains(m.dropId))) {
        if (writes > _maxWrites) {
          more = apply;
          if (apply) break;
        }
        final edits = PlanEdits(data, plan.newId, clock: () => now);
        var (:change, :node, calendar: adjust) = edits.merge(m.keepId, m.dropId);
        final keep = data.nodes[m.keepId]!, drop = data.nodes[m.dropId]!;
        String? inGoogle;
        if (adjust != null) {
          final event = await calendar.getEvent(adjust.calendarId, adjust.eventId);
          if (event != null && event['status'] != 'cancelled') {
            if (writable.isEmpty) {
              writable = {for (final c in await calendar.listCalendars()) c['id'] as String: c['accessRole'] == 'owner' || c['accessRole'] == 'writer'};
            }
            final why = handsOff(event, writable[adjust.calendarId] ?? false);
            if (why != null) {
              skip.add(m.dropId);
              reserved.add(DuplicateMatch(m.keepId, m.dropId, m.confidence, '${m.why}, but $why'));
              continue;
            }
            if (adjust.delete) {
              google.add(cal.Change(action: 'delete', calendarId: adjust.calendarId, eventId: adjust.eventId, why: 'the same as "${keep.title}"'));
              inGoogle = 'deleted "${event['summary']}" ${_when(event)}';
              final said = _said(event).where((t) => !node.notes.contains(t)).join('\n');
              if (said.isNotEmpty) {
                node = node.copyWith(notes: node.notes.trim().isEmpty ? said : '${node.notes.trim()}\n\n$said');
                change = Change(change.label, [
                  for (final w in change.writes)
                    if (w.path != '${PlanCollections.nodes}/${node.id}') w,
                  DocWrite(PlanCollections.nodes, node.id, before: keep.toFields(), after: node.copyWith(updatedAt: now).toFields()),
                ]);
              }
            } else {
              google.add(cal.Change(action: 'update', calendarId: adjust.calendarId, eventId: adjust.eventId, why: 'as in the plan', event: {
                'summary': node.title,
                if (node.startAt != drop.startAt || node.endAt != drop.endAt) ...googleTimes(node.startAt!, node.endAt),
              }));
              inGoogle = 'updated ${_when(event)} to "${node.title}"';
            }
          }
        }
        merged.add({..._pair(m, keep, drop), 'why': m.why, 'google': ?inGoogle});
        steps.add(change);
        writes += change.writes.length;
        data = data.after(change);
      }
      final doubled = more ? const <PlanNode>[] : Reconciler.doubled(data);
      if (doubled.isNotEmpty) {
        final change = PlanEdits(data, plan.newId, clock: () => now)
            .updateNodes([for (final t in doubled) t.copyWith(startAt: null, endAt: null)], label: 'Its Session has the time');
        steps.add(change);
        data = data.after(change);
        for (final t in doubled) {
          merged.add({'kept': t.title, 'keptId': t.id, 'why': 'its time only repeated its Session\'s: the Session has it', 'at': _iso(t.startAt)});
        }
      }
      if (!apply) {
        asked.addAll([for (final m in _open(data, [...reserved, ..._doubts(data, since)])) {..._pair(m, data.nodes[m.keepId]!, data.nodes[m.dropId]!), 'why': m.why}]);
        break;
      }
      if (!more) {
        final questions = <Change>[];
        for (final m in _open(data, [...reserved, ..._doubts(data, since)])) {
          final c = _ask(data, m, now);
          if (c == null) continue;
          questions.add(c);
          data = data.after(c);
          asked.add({..._pair(m, data.nodes[m.keepId]!, data.nodes[m.dropId]!), 'why': m.why});
        }
        steps.addAll(questions);
      }
      final change = Change.join('Reconcile', steps);
      if (change.isEmpty) break;

      final n = merged.length - before;
      final what = [if (n > 0) '$n duplicate${n == 1 ? '' : 's'}', if (asked.isNotEmpty) '${asked.length} to ask about'].join(', ');
      String? version;
      if (google.isNotEmpty) {
        final p = await schedule.propose(
          summary: 'Reconcile: ${google.length} event${google.length == 1 ? '' : 's'}', reason: 'The same thing twice', trigger: 'reconcile', changes: google);
        version = (await schedule.commit(p['proposalId'] as String, approval: 'Automatic: duplicates (DECISIONS.md 22/12/26)'))['versionId'] as String;
        versions.add(version);
      }
      try {
        final id = await plan.apply(change, base: base, summary: 'Reconciled $what',
            reason: 'The same thing twice is one object${version == null ? '' : ' (calendar version $version: roll it back too)'}');
        if (id != null) changes.add(id);
      } catch (_) {
        // Edited meanwhile: Google back as it was, then the whole run again.
        if (version != null) {
          await schedule.rollback(version, reason: 'the plan changed while reconciling', force: true);
          versions.remove(version);
        }
        rethrow;
      }
    }
    final out = {
      'applied': apply, 'merged': merged, 'toAsk': asked,
      if (changes.isNotEmpty) 'planChanges': changes,
      if (versions.isNotEmpty) 'calendarVersions': versions,
    };
    if (apply) {
      await db.set(statusPath, {'at': now, 'automatic': true, 'merged': merged.length, 'asked': asked.length});
    }
    return out;
  }

  static List<DuplicateMatch> _open(PlanData data, List<DuplicateMatch> all) =>
      [for (final m in all) if (data.nodes.containsKey(m.keepId) && data.nodes.containsKey(m.dropId)) m];

  static List<DuplicateMatch> _doubts(PlanData data, DateTime since) => [
    for (final m in Reconciler.matches(data, from: since))
      if (!m.confidence.sure) m,
  ];

  /// A question on the Processing list, unless it is there or was answered.
  static Change? _ask(PlanData data, DuplicateMatch m, DateTime now) {
    for (final (id, other) in [(m.keepId, m.dropId), (m.dropId, m.keepId)]) {
      final had = data.processing[id];
      if (had?.reason == ProcessingReason.duplicate && had?.suggestion?.params['otherId'] == other) return null;
    }
    for (final (id, other) in [(m.keepId, m.dropId), (m.dropId, m.keepId)]) {
      if (data.processing[id] case final i? when i.doneAt == null) continue; // busy with another question
      return PlanEdits(data, (_) => '', clock: () => now).process({id},
        reason: ProcessingReason.duplicate, by: 'tucson', detail: '${m.why}: "${data.nodes[other]!.title}"',
        suggestion: ProcessingSuggestion(action: 'merge', text: 'Make them one: "${data.nodes[m.keepId]!.title}"', params: {'otherId': other, 'keepId': m.keepId, 'dropId': m.dropId}),
      );
    }
    return null;
  }

  static Map<String, Object?> _pair(DuplicateMatch m, PlanNode keep, PlanNode drop) => {
    'kept': keep.title, 'keptKind': keep.kind.name, 'keptId': keep.id,
    'other': drop.title, 'otherId': drop.id, 'at': _iso(drop.startAt ?? keep.startAt), 'confidence': m.confidence.name,
  };

  /// Why [event] is not TUCSON's to change without asking, or null.
  static String? handsOff(Map<String, dynamic> event, bool writable, {bool repeats = true}) {
    if (!writable) return 'its calendar is read-only';
    if (repeats && event['recurringEventId'] != null || event['recurrence'] != null) return 'it repeats';
    final organizer = event['organizer'];
    if (organizer is Map && organizer['email'] != null && organizer['self'] != true) return 'someone else organises it';
    final guests = [for (final a in (event['attendees'] as List? ?? const [])) if (a is Map && a['self'] != true && a['resource'] != true) a];
    return guests.isEmpty ? null : 'it has other people in it';
  }

  /// What the event says that the plan would lose.
  static List<String> _said(Map<String, dynamic> event) => [
    for (final k in const ['location', 'description'])
      if (event[k] case final String s when s.trim().isNotEmpty) s.trim(),
  ];

  static String _when(Map<String, dynamic> e) {
    Object? t(Object? v) => v is Map ? v['dateTime'] ?? v['date'] : null;
    return '(${t(e['start'])} – ${t(e['end'])})';
  }

  static String? _iso(DateTime? t) => t?.toUtc().toIso8601String();
}

/// Start and end as Google Calendar takes them: whole local days are all-day.
Map<String, dynamic> googleTimes(DateTime start, DateTime? end) {
  const offset = Duration(hours: 8);
  assert(operatorOffset == '+08:00');
  final s = start.toUtc().add(offset), e = (end ?? start.add(const Duration(hours: 1))).toUtc().add(offset);
  bool midnight(DateTime t) => t.hour == 0 && t.minute == 0 && t.second == 0;
  String date(DateTime t) => t.toIso8601String().substring(0, 10);
  // Both forms: a patch from one to the other must clear the first.
  Map<String, Object?> at(DateTime t, bool day) =>
      day ? {'date': date(t), 'dateTime': null} : {'date': null, 'dateTime': '${t.toIso8601String().substring(0, 19)}$operatorOffset'};
  final day = midnight(s) && midnight(e) && e.isAfter(s);
  return {'start': at(s, day), 'end': at(e, day)};
}
