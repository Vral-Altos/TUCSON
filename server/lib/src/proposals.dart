import 'package:plan_core/plan_core.dart' hide Change, DocWrite;
import 'package:service_mesh/service_mesh.dart' hide Placement;

import 'calendar_mirror.dart';
import 'schedule.dart';

/// TUCSON's schedule changes, done without asking (DECISIONS.md 22/12/26):
///
/// - TUCSON's app is not on screen: applied at once.
/// - It is: drawn on the canvas, for him to allow, reject or advise on; left
///   unanswered, applied [grace] after he leaves.
/// - What is his alone to allow (other people's events, whole series,
///   invitations: [Schedule.reserved]) waits for him, however long.
///
/// Everything is decided here, not in the app: the app only writes his answer
/// on the proposal, in a transaction, and [Schedule.commit] claims the
/// proposal as it read it, so an answer and an auto-accept cannot both win.
class Proposals {
  Proposals(this.db, this.schedule, this.mirror, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final Firestore db;
  final Schedule schedule;
  final CalendarMirror mirror;
  final DateTime Function() _clock;

  static const presencePath = '${TucsonCollections.presence}/app';

  /// The app beats every minute while it is visible.
  static const beat = Duration(seconds: 75);
  static const grace = Duration(minutes: 2);

  /// Left in `applying` this long: the process died on the way.
  static const stuck = Duration(minutes: 10);

  static const automatic = 'Automatic: TUCSON\'s app was not open (standing autonomy, DECISIONS.md 22/12/26)';
  static const allowed = 'The operator allowed it on the canvas';

  Future<DateTime?> _seen() async => switch ((await db.get(presencePath))?.data['at']) { final DateTime t => t.toUtc(), _ => null };

  /// Whether TUCSON's app is on his screen now.
  Future<bool> onScreen() async {
    final at = await _seen();
    return at != null && _clock().toUtc().difference(at) < beat;
  }

  /// Checks and stores [changes]; applies them now unless he is looking or
  /// they are his to allow. [revises]: the proposal this one replaces.
  /// [waitFor]: why he must say yes, whatever it changes.
  Future<Map<String, Object?>> submit({
    required String summary,
    required String reason,
    String? trigger,
    required List<Change> changes,
    String? revises,
    String? waitFor,
  }) async {
    if (revises != null) await _replace(revises);
    final p = await schedule.propose(summary: summary, reason: reason, trigger: trigger, changes: changes, onCanvas: true, ask: waitFor, extra: {'revises': ?revises});
    final id = p['proposalId'] as String;
    final visible = await onScreen();
    if (p['manual'] == null && !visible) return {...p, 'status': 'applied', ...await apply(id, approval: automatic, auto: true)};
    await db.add(TucsonCollections.proposalEvents, {'proposalId': id, 'kind': 'proposed', 'at': _clock()});
    return {
      ...p,
      'status': 'waiting',
      'note': p['manual'] != null
          ? 'It waits for him: only he can allow this. He sees it in TUCSON (kept a week); say so, and why, in your reply.'
          : 'He has TUCSON open: it is on his canvas to allow, reject or advise on, and goes through by itself two minutes '
              'after he leaves. Do not ask him, do not wait, and do not commit it.',
    };
  }

  /// A revised proposal takes the place of the one he advised on.
  Future<void> _replace(String id) async {
    final path = '${TucsonCollections.proposals}/$id';
    final doc = await db.get(path);
    if (doc == null) throw ScheduleError('revises: no proposal "$id".');
    final status = doc.data['status'];
    if (status != 'pending' && status != 'advised') return; // settled already: this one stands alone
    try {
      await db.set(path, {'status': 'revised'}, mask: ['status'], ifUpdateTime: doc.updateTime);
    } on PreconditionFailed {
      throw ScheduleError('He answered proposal $id just now: read it again.');
    }
  }

  /// Applies proposal [id]: Google and the plan, then the nodes it gave a
  /// time.
  Future<Map<String, Object?>> apply(String id, {required String approval, bool auto = false}) async {
    final done = await schedule.commit(id, approval: approval, auto: auto);
    await _hold(done);
    try {
      await mirror.sync();
    } catch (_) {
      // The sweep mirrors it.
    }
    return done;
  }

  /// What was given an event has its time and that event itself.
  Future<void> _hold(Map<String, Object?> done) async {
    final version = (await db.get('${TucsonCollections.versions}/${done['versionId']}'))!.data;
    final held = <String, Map<String, dynamic>>{};
    for (final e in (version['entries'] as List).cast<Map>()) {
      if (e['action'] != 'create') continue;
      final event = decodeEvent(e['after']);
      final node = ((event['extendedProperties'] as Map?)?['private'] as Map?)?['tucsonNode'];
      if (node is String) held[node] = {...event, 'calendarId': e['calendarId']};
    }
    if (held.isEmpty) return;
    final plan = schedule.plan, data = await plan.load();
    final nodes = [
      for (final MapEntry(:key, value: e) in held.entries)
        if (data.nodes[key] case final n? when n.kind != NodeKind.event && n.canHaveEvent && !n.isFromCalendar)
          n.copyWith(startAt: eventInstant(e['start']), endAt: eventInstant(e['end']), source: NodeSources.calendar,
              calendarId: e['calendarId'] as String?, eventId: e['id'] as String?),
    ];
    if (nodes.isEmpty) return;
    await plan.apply(
      PlanEdits(data, plan.newId, clock: () => _clock().toUtc()).updateNodes(nodes, label: 'Schedule'),
      summary: 'Scheduled ${nodes.length == 1 ? '"${nodes.single.title}"' : '${nodes.length} items'} (calendar version ${done['versionId']})',
      reason: '${version['reason'] ?? ''}',
    );
  }

  /// Settles what is open: his answers, and proposals he left unanswered.
  /// [tick] asks for the next look. Run when a proposal is made or answered,
  /// at the times it asks for, and by the sweep (`tucson_mcp proposals`).
  Future<String> run({Future<void> Function(DateTime at, String name)? tick}) async {
    final events = await db.list(TucsonCollections.proposalEvents);
    final seen = await _seen();
    final said = <String>[];
    DateTime? next;
    final open = [
      for (final status in const ['pending', 'accepted', 'rejected', 'advised', 'applying'])
        ...await db.query(TucsonCollections.proposals, where: {'status': status}),
      ...await db.query(TucsonCollections.proposals, where: {'revertAsked': true}),
    ];
    for (final d in open) {
      final p = d.data;
      if (p['onCanvas'] != true) continue; // committed by whoever made it
      final now = _clock().toUtc();
      try {
        if (p['revertAsked'] == true) {
          said.add(await _revert(d));
          continue;
        }
        switch (p['status']) {
          case 'accepted':
            final r = await apply(d.id, approval: allowed);
            await _learn(d);
            said.add('applied ${d.id} (${r['versionId']})');
          case 'rejected' || 'advised':
            await _learn(d);
          case 'applying':
            final at = p['updatedAt'] is DateTime ? p['updatedAt'] as DateTime : p['createdAt'] as DateTime;
            if (now.difference(at) > stuck && now.difference(p['createdAt'] as DateTime) > stuck) {
              await db.set('${TucsonCollections.proposals}/${d.id}', {'status': 'failed', 'error': 'Interrupted while it was being applied: check the calendar.'},
                  mask: ['status', 'error'], ifUpdateTime: d.updateTime);
            }
          case 'pending':
            if (p['manual'] != null) continue;
            final made = (p['createdAt'] as DateTime).toUtc();
            final due = (seen != null && seen.isAfter(made) ? seen : made).add(grace);
            if (now.isBefore(due)) {
              final at = due.add(const Duration(seconds: 5));
              if (next == null || at.isBefore(next)) next = at;
              continue;
            }
            final r = await apply(d.id, approval: automatic, auto: true);
            await _learn(d);
            said.add('accepted ${d.id} by itself (${r['versionId']})');
        }
      } on ScheduleError catch (e) {
        said.add('${d.id}: ${e.message}');
      } on PreconditionFailed {
        said.add('${d.id}: answered meanwhile');
      }
    }
    for (final e in events) {
      await db.delete('${TucsonCollections.proposalEvents}/${e.id}');
    }
    if (next != null && tick != null) await tick(next, 'tucson-proposals-${next.millisecondsSinceEpoch ~/ 30000}');
    return 'proposals: ${said.isEmpty ? 'nothing to settle' : said.join('; ')}${next == null ? '' : ', next look ${next.toIso8601String().substring(11, 19)}Z'}';
  }

  /// "Revert" on what was done while he was away.
  Future<String> _revert(Doc d) async {
    final path = '${TucsonCollections.proposals}/${d.id}';
    try {
      final r = await schedule.rollback(d.data['versionId'] as String, reason: 'The operator reverted it in TUCSON');
      await db.set(path, {'status': 'reverted', 'revertAsked': false, 'revertedAt': _clock()}, mask: ['status', 'revertAsked', 'revertedAt']);
      await _learn(Doc(d.path, {...d.data, 'status': 'reverted'}, d.updateTime));
      try {
        await mirror.sync();
      } catch (_) {}
      return 'reverted ${d.id} (${r['rollbackVersionId']})';
    } on ScheduleError catch (e) {
      final details = e.details is List ? ' ${(e.details as List).join(' ')}' : '';
      await db.set(path, {'revertAsked': false, 'error': '${e.message}$details'}, mask: ['revertAsked', 'error']);
      return '${d.id} not reverted: ${e.message}';
    }
  }

  /// What he turned down is an override (doctrine §6C), once.
  Future<void> _learn(Doc d) async {
    final p = d.data;
    if (p['learned'] == true && p['status'] != 'reverted') return;
    final diff = (p['diff'] as List? ?? const []).map((x) => '$x').toList();
    final skip = {for (final i in (p['skip'] as List? ?? const [])) (i as num).toInt()};
    final status = p['status'];
    final whole = status == 'rejected' || status == 'reverted' || status == 'advised';
    if (!whole && skip.isEmpty) return;
    final advice = '${p['advice'] ?? ''}'.trim();
    await db.commit([
      db.createWrite('${TucsonCollections.overrides}/${d.id}-$status', {
        'situation': '${p['summary']}: ${p['reason']}',
        'proposed': [for (final (i, line) in diff.indexed) if (whole || skip.contains(i)) line].join('\n'),
        'actual': switch (status) {
          'advised' => 'He asked for something else.',
          'reverted' => 'He reverted it after it was applied.',
          _ => whole ? 'He rejected it.' : 'He rejected these and let the rest through.',
        },
        'rationale': advice.isEmpty ? 'Not said.' : advice,
        'rationaleSource': advice.isEmpty ? 'inferred' : 'stated',
        'proposalId': d.id,
        'at': _clock(),
      }),
      db.updateWrite('${TucsonCollections.proposals}/${d.id}', {'learned': true}, mask: ['learned']),
    ]);
  }

  /// Nodes to leave alone when scheduling by itself: in a proposal that is
  /// open, or turned down (or taken off the schedule by hand) within a day.
  /// [except]: a proposal about to be replaced.
  Future<Set<String>> leaveAlone(PlanData data, {String? except}) async {
    final now = _clock().toUtc();
    bool recent(Object? t) => t is DateTime && now.difference(t) < const Duration(hours: 24);
    return {
      for (final i in data.processing.values)
        if (i.reason == ProcessingReason.unscheduled && i.doneAt == null && recent(i.createdAt)) i.nodeId,
      for (final d in await db.query(TucsonCollections.proposals, ranges: [('createdAt', '>', now.subtract(const Duration(days: 7)))]))
        if (d.data['onCanvas'] == true && d.id != except)
          for (final (i, c) in (d.data['changes'] as List).cast<Map>().indexed)
            if (c['nodeId'] case final String id
                when const {'pending', 'accepted', 'applying', 'advised'}.contains(d.data['status']) ||
                    (const {'rejected', 'reverted'}.contains(d.data['status']) || (d.data['skip'] as List? ?? const []).contains(i)) &&
                        recent(d.data['decidedAt'] ?? d.data['revertedAt'] ?? d.data['createdAt']))
              id,
    };
  }
}
