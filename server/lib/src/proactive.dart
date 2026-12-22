import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:plan_core/plan_core.dart' hide Change, DocWrite;
import 'package:service_mesh/service_mesh.dart' hide Placement;

import 'plan.dart';
import 'schedule.dart';

/// TUCSON's own initiative (`tucson_mcp proactive`, on the runner's sweep):
/// starts a turn of the TUCSON agent once in the morning, and after changes
/// to his calendar that matter once they have settled. One conversation a day.
/// Nothing new since the last look: no turn, so it costs nothing.
class Proactive {
  Proactive(this.db, {DateTime Function()? clock, this.offset = operatorUtcOffset}) : _clock = clock ?? DateTime.now;

  final Firestore db;
  final DateTime Function() _clock;
  final Duration offset;

  static const statePath = 'tucson_plan_sync/proactive';
  static const folder = 'area/mission-control';

  /// Local times: the morning pass from [morning] (after the 06:30 Session
  /// run) to noon; reactions until [until].
  static const morning = (6, 45), until = 22;

  /// Changes count once nothing moved for [settled]; reactions are at least
  /// [apart], and at most [mostReactions] a day.
  static const settled = Duration(minutes: 15), apart = Duration(hours: 3), mostReactions = 3;

  Future<String> run() async {
    final now = _clock().toUtc(), wall = now.add(offset);
    final minutes = wall.hour * 60 + wall.minute;
    if (minutes < morning.$1 * 60 + morning.$2 || wall.hour >= until) return 'proactive: quiet hours';
    final day = wall.toIso8601String().substring(0, 10);
    final state = (await db.get(statePath))?.data ?? const <String, Object?>{};
    final first = state['day'] != day;
    if (first && wall.hour >= 12) {
      // The morning was missed (the runner was down): from now on only reactions.
      await _save(day, now, reactions: 0, print: '${state['print'] ?? ''}');
      return 'proactive: too late for the morning pass';
    }
    final reactions = first ? 0 : (state['reactions'] as num? ?? 0).toInt();
    final since = state['at'] is DateTime ? (state['at'] as DateTime).toUtc() : now.subtract(const Duration(days: 1));
    if (!first && (reactions >= mostReactions || now.difference(since) < apart)) return 'proactive: not again yet';

    final data = await PlanStore(db, clock: _clock).load();
    final changed = await _changes(data, since, now);
    if (!first) {
      final matter = [for (final n in changed) if (_matters(data, n, now)) n];
      if (matter.isEmpty) return 'proactive: nothing that matters changed';
      if (matter.any((n) => now.difference(n.updatedAt!) < settled)) return 'proactive: still changing';
      await _ask(day, now, 'His calendar changed:\n${_lines(matter)}\n\n'
          'See what that does to the next days (clashes, Sessions that lost their context or their room, travel, rest) and put it right. '
          'Nothing to put right: end with "Nothing to change."');
      await _save(day, now, reactions: reactions + 1, print: '${state['print'] ?? ''}');
      return 'proactive: asked about ${matter.length} change(s)';
    }

    final analysis = PlanAnalysis.of(data, now: now);
    final entries = PlanProcessing.of(data, now: now);
    final answers = await db.query(TucsonCollections.proposals, ranges: [('createdAt', '>', since)]);
    final settledBadly = [for (final d in answers) if (const {'stale', 'failed', 'rejected', 'reverted', 'advised'}.contains(d.data['status'])) d];
    final print = sha256.convert(utf8.encode(jsonEncode([
      for (final e in entries) [e.reason.name, ...e.nodeIds],
      analysis.overdue.toList()..sort(),
      analysis.openDecisions.toList()..sort(),
    ]))).toString().substring(0, 20);
    if (print == state['print'] && changed.isEmpty && settledBadly.isEmpty) {
      await _save(day, now, reactions: 0, print: print);
      return 'proactive: nothing new this morning';
    }
    await _ask(day, now, [
      'Morning pass ($day), on your own initiative (§6E). New since the last one:',
      '- ${changed.length} calendar change(s) in the next 7 days${changed.isEmpty ? '' : ':\n${_lines(changed)}'}',
      '- ${entries.length} on the Processing list, ${analysis.overdue.length} overdue, ${analysis.openDecisions.length} open decision(s)',
      if (settledBadly.isNotEmpty) '- proposals that did not go through:\n${[for (final d in settledBadly) '  - ${d.id} ${d.data['status']}: ${d.data['summary']}'].join('\n')}',
      '',
      'Look over the coming 7 days: duplicates, the cascade, Sessions without a time, contexts his calendar shows a pattern for, risks to deadlines and to rest. '
          'Do what is clear, put what is not on the Processing list with your suggestion, then report in at most six lines. '
          'Nothing to do: end with "Nothing to change."',
    ].join('\n'));
    await _save(day, now, reactions: 0, print: print);
    return 'proactive: morning pass queued';
  }

  /// What moved in the next 7 days since [since], other than by TUCSON.
  Future<List<PlanNode>> _changes(PlanData data, DateTime since, DateTime now) async {
    final own = <String>{
      for (final d in await db.query(TucsonCollections.versions, ranges: [('createdAt', '>', since.subtract(const Duration(minutes: 5)))]))
        for (final e in (d.data['entries'] as List? ?? const []).cast<Map>()) '${e['eventId']}',
    };
    final end = now.add(const Duration(days: 7));
    return [
      for (final n in data.nodes.values)
        if (n.isFromCalendar && !own.contains(n.eventId) && n.startAt != null && n.startAt!.isBefore(end) &&
            (n.endAt ?? n.startAt!).isAfter(now) && (n.updatedAt?.isAfter(since) ?? false))
          n,
    ]..sort((a, b) => a.startAt!.compareTo(b.startAt!));
  }

  /// A change worth a turn, within three days: a shift, a clash with
  /// something else, or an hour or more that came free.
  bool _matters(PlanData data, PlanNode n, DateTime now) {
    if (n.startAt!.isAfter(now.add(const Duration(days: 3)))) return false;
    final marker = data.contextSettings.shiftTitlePrefix.toLowerCase();
    if (marker.isNotEmpty && n.title.toLowerCase().startsWith(marker)) return true;
    final end = n.endAt ?? n.startAt!;
    if (n.status == NodeStatus.dropped) return end.difference(n.startAt!) >= const Duration(hours: 1);
    if (end.difference(n.startAt!) >= const Duration(hours: 20)) return false;
    final rollouts = Rollouts(data);
    return data.nodes.values.any((o) =>
        o.id != n.id && o.startAt != null && o.endAt != null && !o.status.isClosed && !o.kind.isPoint &&
        rollouts.stateOf(o) == RolloutState.on && o.endAt!.difference(o.startAt!) < const Duration(hours: 20) &&
        o.startAt!.isBefore(end) && o.endAt!.isAfter(n.startAt!));
  }

  String _lines(List<PlanNode> nodes) => [
    for (final n in nodes.take(12))
      '  - "${n.title}" ${_wall(n.startAt!)}–${_wall(n.endAt ?? n.startAt!).substring(11)}${n.status == NodeStatus.dropped ? ' (deleted)' : ''}',
    if (nodes.length > 12) '  - and ${nodes.length - 12} more',
  ].join('\n');

  String _wall(DateTime t) => t.toUtc().add(offset).toIso8601String().substring(0, 16).replaceFirst('T', ' ');

  Future<void> _ask(String day, DateTime now, String text) async {
    final thread = 'tucson-$day';
    if (await db.get('threads/$thread') == null) {
      await db.set('threads/$thread', {
        'agent': 'tucson', 'title': 'TUCSON · $day', 'folder': folder, 'createdAt': now, 'updatedAt': now, 'closed': false,
      }, mustNotExist: true);
    }
    await db.add('messages', {'threadId': thread, 'role': 'operator', 'kind': 'turn', 'text': text, 'status': 'queued', 'createdAt': now});
  }

  Future<void> _save(String day, DateTime at, {required int reactions, required String print}) =>
      db.set(statePath, {'day': day, 'at': at, 'reactions': reactions, 'print': print});
}
