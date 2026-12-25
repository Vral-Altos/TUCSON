import 'package:plan_core/plan_core.dart' hide Change;
import 'package:plan_core/plan_core.dart' as core show Change;

import 'calendar_api.dart';
import 'plan.dart';
import 'reconcile.dart';
import 'schedule.dart';

/// TUCSON's side of the Rollouts ([Rollout]): the possible sequences of
/// events, and Google Calendar following what happens. The plan is written
/// first; [follow] then puts a taken Rollout's events in Google Calendar and
/// takes out what no longer happens. It is idempotent and also runs with each
/// sweep, so a change made while Google could not be reached catches up.
class RolloutService {
  RolloutService(this.plan, this.schedule, this.calendar, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final PlanStore plan;
  final Schedule schedule;
  final CalendarApi calendar;
  final DateTime Function() _clock;

  PlanEdits _edits(PlanData d) => PlanEdits(d, plan.newId, clock: () => _clock().toUtc());

  static String? _iso(DateTime? t) => t?.toUtc().toIso8601String();

  Rollout _find(PlanData d, String ref) =>
      d.rollouts[ref] ??
      d.rollouts.values.where((r) => r.name.toLowerCase() == ref.trim().toLowerCase()).firstOrNull ??
      (throw FormatException('No Rollout "$ref"'));

  Map<String, Object?> _describe(PlanData d, Rollouts all, Rollout r) {
    Map<String, Object?> node(PlanNode n) => {'id': n.id, 'kind': n.kind.name, 'title': n.title, 'startAt': ?_iso(n.startAt), 'endAt': ?_iso(n.endAt)};
    final own = [for (final n in d.nodes.values) if (n.rollouts.contains(r.id)) n]
      ..sort((a, b) => (a.startAt ?? DateTime(9999)).compareTo(b.startAt ?? DateTime(9999)));
    return {
      'id': r.id,
      'name': r.name,
      'conditions': r.conditions,
      'status': all.statusOf(r).name,
      'by': r.by,
      if (r.set != null) 'alternatives': [for (final o in Rollouts.ordered(d)) if (o.id != r.id && o.set == r.set) o.name],
      'branchLinkId': ?r.branchId,
      'contingency': ?r.contingency,
      if (r.notes.isNotEmpty) 'notes': r.notes,
      'nodes': [for (final n in own) node(n)],
      'leavesOut': [for (final id in r.omits) if (d.nodes[id] case final n?) node(n)],
      'overlaps': [for (final (a, b) in all.overlaps(r.id, from: _clock())) '"${a.title}" and "${b.title}" at ${_iso(b.startAt)}'],
    };
  }

  static String? _contingency(Object? v) {
    final ref = v is String ? v.trim() : '';
    if (ref.isEmpty) return null;
    return Refs.isSoc(ref) ? ref : throw const FormatException('contingency: a reference to a SOC block, soc:<block id>');
  }

  Future<Map<String, Object?>> list() async {
    final d = await plan.load();
    final all = Rollouts(d);
    return {'default': 'everything in no Rollout', 'rollouts': [for (final r in Rollouts.ordered(d)) _describe(d, all, r)]};
  }

  List<String> _strings(Object? v) => [for (final x in v is List ? v : const []) if ('$x'.trim().isNotEmpty) '$x'.trim()];

  void _checkBranch(PlanData d, Object? id) {
    if (id != null && d.links['$id']?.kind != LinkKind.branch) throw FormatException('$id is not a branch link');
  }

  Future<Map<String, Object?>> create(Map<String, Object?> a) async {
    final d = await plan.load();
    final name = '${a['name'] ?? ''}'.trim();
    if (name.isEmpty) throw const FormatException('name is required');
    if (d.rollouts.values.any((r) => r.name.toLowerCase() == name.toLowerCase())) throw FormatException('there is a Rollout "$name" already');
    _checkBranch(d, a['branchLinkId']);
    final other = a['alternativeTo'] == null ? null : _find(d, '${a['alternativeTo']}');
    final (change, id) = _edits(d).createRollout(name, contingency: _contingency(a['contingency']), conditions: _strings(a['conditions']), alternativeTo: other?.id, copy: a['copy'] == true,
        branchId: a['branchLinkId'] as String?, notes: '${a['notes'] ?? ''}', by: 'tucson');
    return _save(d, change, id, 'New Rollout "$name"', '${a['reason'] ?? ''}');
  }

  Future<Map<String, Object?>> _save(PlanData d, core.Change change, String id, String summary, String reason, {bool google = false}) async {
    final changeId = await plan.apply(change, on: d, summary: summary, reason: reason);
    final followed = google ? await follow(why: summary) : null;
    final after = d.after(change);
    return {
      'changeId': changeId,
      if (after.rollouts[id] case final r?) 'rollout': _describe(after, Rollouts(after), r),
      'calendar': ?followed,
    };
  }

  Future<Map<String, Object?>> update(String ref, Map<String, Object?> a) async {
    final d = await plan.load();
    final r = _find(d, ref);
    _checkBranch(d, a['branchLinkId']);
    for (final k in const ['add', 'remove', 'leaveOut', 'putBack']) {
      for (final id in _strings(a[k])) {
        if (!d.nodes.containsKey(id)) throw FormatException('No node $id');
      }
    }
    var next = d;
    final steps = <core.Change>[];
    void step(core.Change c) {
      steps.add(c);
      next = next.after(c);
    }

    final other = a['alternativeTo'] == null ? null : _find(d, '${a['alternativeTo']}');
    if (other?.id == r.id) throw const FormatException('a Rollout is no alternative to itself');
    final set = other == null ? r.set : other.set ?? other.id;
    if (other != null && other.set == null) step(_edits(next).updateRollout(other.copyWith(set: set)));
    step(_edits(next).updateRollout(r.copyWith(
      name: a['name'] is String && (a['name'] as String).trim().isNotEmpty ? (a['name'] as String).trim() : r.name,
      conditions: a['conditions'] is List ? _strings(a['conditions']) : r.conditions,
      notes: a['notes'] is String ? a['notes'] as String : r.notes,
      order: a['order'] is num ? (a['order'] as num).toDouble() : r.order,
      branchId: a['branchLinkId'] as String? ?? r.branchId,
      contingency: a.containsKey('contingency') ? _contingency(a['contingency']) : r.contingency,
      set: set,
    )));
    for (final (k, omitted) in const [('leaveOut', true), ('putBack', false)]) {
      if (_strings(a[k]) case final ids when ids.isNotEmpty) step(_edits(next).setOmitted(ids.toSet(), r.id, omitted));
    }
    for (final id in _strings(a['add'])) {
      final n = next.nodes[id]!;
      if (!n.rollouts.contains(r.id)) step(_edits(next).setRollouts({id}, [...n.rollouts, r.id]));
    }
    for (final id in _strings(a['remove'])) {
      final n = next.nodes[id]!;
      step(_edits(next).setRollouts({id}, [for (final x in n.rollouts) if (x != r.id) x]));
    }
    final change = core.Change.join('Edit Rollout', steps);
    if (change.isEmpty) throw const FormatException('nothing to change');
    return _save(d, change, r.id, 'Edited Rollout "${r.name}"', '${a['reason'] ?? ''}', google: true);
  }

  Future<Map<String, Object?>> delete(String ref, {String reason = ''}) async {
    final d = await plan.load();
    final r = _find(d, ref);
    return _save(d, _edits(d).deleteRollout(r.id), r.id, 'Deleted Rollout "${r.name}"', reason, google: true);
  }

  /// It happened, did not, or is open again.
  Future<Map<String, Object?>> resolve(String ref, RolloutStatus status, {String reason = ''}) async {
    final d = await plan.load();
    final r = _find(d, ref);
    return _save(d, _edits(d).resolveRollout(r.id, status), r.id, 'Rollout "${r.name}": ${status.name}', reason, google: true);
  }

  /// Makes Google Calendar say what happens: events of a taken Rollout go in,
  /// those only in possible or rejected ones (and what the taken one leaves
  /// out) come out. Null when it already does.
  Future<Map<String, Object?>?> follow({String why = 'Rollouts'}) async {
    final d = await plan.load();
    if (d.rollouts.isEmpty) return null;
    final now = _clock().toUtc();
    final due = rolloutCalendar(d, now);
    if (due.add.isEmpty && due.remove.isEmpty) return null;
    final writable = {for (final c in await calendar.listCalendars()) c['id'] as String: c['accessRole'] == 'owner' || c['accessRole'] == 'writer'};
    final kept = <String>[], add = <PlanNode>[], remove = <PlanNode>[], gone = <PlanNode>[];
    for (final n in due.remove) {
      final e = await calendar.getEvent(n.calendarId!, n.eventId!);
      if (e == null || e['status'] == 'cancelled') {
        gone.add(n);
        continue;
      }
      final hands = Reconcile.handsOff(e, writable[n.calendarId] ?? false, repeats: false);
      hands == null ? remove.add(n) : kept.add('"${n.title}" stays in Google Calendar: $hands');
    }
    for (final n in due.add) {
      writable[n.calendarId] ?? false ? add.add(n) : kept.add('"${n.title}" is not in Google Calendar: its calendar is read-only');
    }
    String? version;
    var made = const <String>[];
    if (add.isNotEmpty || remove.isNotEmpty) {
      final p = await schedule.propose(summary: why, reason: 'Google Calendar follows the Rollouts.', changes: [
        for (final n in add)
          Change(action: 'create', calendarId: n.calendarId!, why: 'its Rollout is taken', event: {
            'summary': n.title,
            if (n.notes.trim().isNotEmpty) 'description': n.notes,
            ...googleTimes(n.startAt!, n.endAt),
            'extendedProperties': {'private': {'tucsonNode': n.id}},
          }),
        for (final n in remove) Change(action: 'delete', calendarId: n.calendarId!, eventId: n.eventId, why: 'it does not happen (for now)'),
      ]);
      final done = await schedule.commit(p['proposalId'] as String, approval: 'Automatic: Rollouts (DECISIONS.md 22/12/26)');
      version = done['versionId'] as String;
      made = [for (final x in (done['applied'] as List).take(add.length)) (x as Map)['eventId'] as String];
    }
    final edits = _edits(d);
    await plan.apply(core.Change.join('Rollouts', [
      edits.updateNodes([for (final (i, n) in add.indexed) n.copyWith(source: NodeSources.calendar, eventId: made[i])]),
      edits.releaseEvents([...remove, ...gone]),
    ]), summary: 'Google Calendar follows the Rollouts', reason: why);
    return {
      'versionId': ?version,
      'added': [for (final n in add) n.title],
      'removed': [for (final n in remove) n.title],
      if (kept.isNotEmpty) 'kept': kept,
    };
  }
}
