import 'dart:convert';

import 'package:plan_core/plan_core.dart';
import 'package:service_mesh/service_mesh.dart' hide Placement;

import 'pages.dart';
import 'plan.dart';
import 'updates.dart';

/// One Claude account's week, as `agent_mesh/state` has it.
class AccountWeek {
  const AccountWeek(this.id, {this.used, this.resetsAt, this.lastResort = false});
  final String id;

  /// Share of its 7-day window used when last reported (null: not known).
  final double? used;
  final DateTime? resetsAt;
  final bool lastResort;

  static const week = Duration(days: 7);

  /// When its present window began (null: not known).
  DateTime? get since => resetsAt?.subtract(week);

  bool isCurrent(DateTime now) => resetsAt != null && now.isBefore(resetsAt!);

  /// Used now: nothing once the window was reset.
  double? usedAt(DateTime now) => used == null || resetsAt == null ? null : isCurrent(now) ? used! : 0;
}

/// What one reply or one Ironforge session cost (US$), when, and on which
/// account (null: not said).
typedef Spent = ({String? account, DateTime at, double usd});

/// What an account's week holds, told from its present window: what was spent
/// on it since the window began, over the share of it used.
class WeekEstimate {
  const WeekEstimate(this.account, {required this.costUsd, this.capUsd, this.why});

  factory WeekEstimate.of(AccountWeek a, Iterable<Spent> spent, DateTime now) {
    final since = a.since;
    if (a.used == null || since == null) return WeekEstimate(a, costUsd: 0, why: 'its use is not known');
    if (!a.isCurrent(now)) return WeekEstimate(a, costUsd: 0, why: 'nothing reported since its window was reset');
    final cost = spent.where((s) => s.account == a.id && !s.at.isBefore(since)).fold(0.0, (sum, s) => sum + s.usd);
    final cap = a.used! > 0 ? cost / a.used! : 0.0;
    final why = now.difference(since) < leastAge
        ? 'its window began less than ${leastAge.inDays} days ago'
        : a.used! < leastUsed
            ? 'less than ${(leastUsed * 100).round()}% of its window is used'
            : cap < ClaudeRoom.leastCap
                ? 'what is known to have been spent does not explain its use'
                : null;
    return WeekEstimate(a, costUsd: cost, capUsd: why == null ? cap : null, why: why);
  }

  /// A window younger, or used less, than this tells nothing yet.
  static const leastAge = Duration(days: 2);
  static const leastUsed = 0.2;

  final AccountWeek account;
  final double costUsd;

  /// Null when its window does not tell, and then [why].
  final double? capUsd;
  final String? why;
}

/// How much Claude use Ironforge Sessions may be planned for, day by day, in
/// US$ at API prices (what sessions and turns are counted in).
///
/// An account's week holds [weekUsd]. New work leaves an account at [limit] of
/// its week (agent_mesh's `AccountPool.nearLimitAt`), so that is all there is;
/// a last resort is no room, nor is an account whose use is not known. What
/// everything else uses on an average day ([otherPerDay]) comes off.
class ClaudeRoom {
  ClaudeRoom({required this.accounts, required this.capUsd, required this.otherPerDay, this.estimates = const []});

  final List<AccountWeek> accounts;

  /// What an account's week holds, as [capacity] tells it (null: not known).
  final double? capUsd;
  final double otherPerDay;

  /// Stands in for [capUsd] while that is not known, as just after all windows
  /// were reset: a cautious first figure, just under the lowest of the live
  /// estimates of 31/12/26 (US$254, 347 and 393). A guess, never stored as
  /// [capUsd], so the first real estimate replaces it at once.
  static const firstCap = 250.0;

  bool get isGuess => capUsd == null;

  /// What the room is worked out with.
  double get weekUsd => capUsd ?? firstCap;

  /// Where [capUsd] came from, per account.
  final List<WeekEstimate> estimates;

  static const limit = 0.85;

  List<AccountWeek> get _counted => [for (final a in accounts) if (!a.lastResort && a.used != null && a.resetsAt != null) a];

  /// Why the room is not known, or null.
  String? get unknown => _counted.isEmpty ? 'the Claude accounts\' use is not known' : null;

  /// Room between [from] and [to].
  double between(DateTime from, DateTime to, DateTime now) {
    if (unknown != null) return 0;
    double days(Duration d) => d.inMinutes / 1440;
    var sum = 0.0;
    for (final a in _counted) {
      final reset = a.isCurrent(now) ? a.resetsAt! : now;
      final before = to.isBefore(reset) ? to : reset;
      if (before.isAfter(from) && reset.isAfter(now)) {
        final left = (limit - a.usedAt(now)!).clamp(0.0, 1.0) * weekUsd;
        sum += left * days(before.difference(from)) / days(reset.difference(now));
      }
      final after = from.isAfter(reset) ? from : reset;
      if (to.isAfter(after)) sum += limit * weekUsd / 7 * days(to.difference(after));
    }
    return (sum - otherPerDay * days(to.difference(from))).clamp(0.0, double.infinity);
  }

  /// Less than this (US$) is no account's week, but a sign that the figures
  /// behind it were wrong: it counts as not known.
  static const leastCap = 20.0;

  /// The most it changes at once, up or down.
  static const step = 0.25;

  /// What an account's week holds: the median of what the accounts'
  /// [estimates] say, within a [step] of [last] (told before). When none says
  /// anything, [last] holds. Null: not known ([firstCap] stands in).
  static double? capacity(Iterable<WeekEstimate> estimates, {double? last}) {
    final known = last != null && last >= leastCap ? last : null;
    final caps = [for (final e in estimates) ?e.capUsd]..sort();
    if (caps.isEmpty) return known;
    final half = caps.length ~/ 2;
    final median = caps.length.isOdd ? caps[half] : (caps[half - 1] + caps[half]) / 2;
    return known == null ? median : median.clamp(known * (1 - step), known * (1 + step));
  }

  /// Whole days behind [otherPerDay].
  static const history = 7;

  /// When the operator's day [now] is in began.
  static DateTime today(DateTime now) {
    final wall = now.toUtc().add(operatorUtcOffset);
    return DateTime.utc(wall.year, wall.month, wall.day).subtract(operatorUtcOffset);
  }

  /// The average day of the last [history] whole ones, of what was [spent] on
  /// accounts that are not a last resort, or on one that is not said.
  static double averageDay(List<AccountWeek> accounts, Iterable<Spent> spent, DateTime now) {
    final spare = {for (final a in accounts) if (a.lastResort) a.id};
    final to = today(now), from = to.subtract(const Duration(days: history));
    return spent.where((s) => !s.at.isBefore(from) && s.at.isBefore(to) && !spare.contains(s.account)).fold(0.0, (sum, s) => sum + s.usd) / history;
  }
}

/// What an Ironforge Session will use, from finished ones.
class SessionEstimates {
  SessionEstimates(this._finished);

  /// From `forge_sessions`: those that ran. Drills cost next to nothing and
  /// say nothing about work.
  factory SessionEstimates.from(Iterable<Map<String, Object?>> docs) => SessionEstimates([
    for (final d in docs)
      if (d['state'] == 'closed' && d['costUsd'] is num && d['minutes'] is num && (d['costUsd']! as num) >= 0.1 && (d['minutes']! as num) >= 1)
        (project: '${d['project']}', usd: (d['costUsd']! as num).toDouble(), minutes: (d['minutes']! as num).toDouble()),
  ]);

  final List<({String project, double usd, double minutes})> _finished;

  /// Finished sessions an estimate needs to be more than a guess.
  static const enough = 5;

  /// Used while none has finished: US$ a minute.
  static const guessPerMinute = 0.4;
  static const usualMinutes = 60;

  /// For a Session of [minutes] in Ironforge's [project] (null: not known).
  /// On the high side: three in four took less.
  ({double usd, bool guess}) of({int? minutes, String? project}) {
    final own = [for (final f in _finished) if (f.project == project) f];
    final from = own.length >= enough ? own : _finished;
    final guess = own.length < enough;
    if (from.isEmpty) return (usd: guessPerMinute * (minutes ?? usualMinutes), guess: true);
    double q3(Iterable<double> v) => (v.toList()..sort())[((v.length - 1) * 0.75).ceil()];
    final each = q3([for (final f in from) f.usd]);
    final rate = q3([for (final f in from) f.usd / f.minutes]);
    final long = minutes == null ? each : rate * minutes;
    return (usd: long > each ? long : each, guess: guess);
  }
}

class PlannedIfs {
  const PlannedIfs(this.session, this.start, this.end, this.usd, this.guess, {this.kept = false});
  final PlanNode session;
  final DateTime start, end;
  final double usd;
  final bool guess, kept;
}

class IfsPlan {
  const IfsPlan(this.planned, this.unplaced, this.weeks);
  final List<PlannedIfs> planned;

  /// Session id → why it has no time.
  final Map<String, String> unplaced;

  /// Per week from today: the room there is and what is planned of it (US$).
  final List<({double room, double planned})> weeks;
}

/// Gives Ironforge Sessions their planned start, in the Standing Order's
/// order, spread over the days and, when there is too much, over the weeks.
/// Never more in a week than there is room. One after another in a lane of
/// their own; the operator's calendar has no say, as they take none of his
/// time. What is planned already stays where it still fits. Pure.
abstract final class IfsPlanner {
  static const weeks = 4;

  /// The lane's day starts here (local hour) while there is room in it.
  static const dayStart = 8;

  /// One whose start passed this long ago was missed, and is planned again.
  static const late = Duration(hours: 12);

  /// Time between two of them.
  static const gap = Duration(minutes: 10);

  static IfsPlan plan(PlanData data, {required DateTime now, required ClaudeRoom room, required SessionEstimates estimates, String? Function(PlanNode session)? projectOf}) {
    now = now.toUtc();
    final offset = data.contextSettings.offset;
    final wall = now.add(offset);
    final today = DateTime.utc(wall.year, wall.month, wall.day).subtract(offset);
    DateTime day(int d) => today.add(Duration(days: d));
    final rooms = [for (var w = 0; w < weeks; w++) room.between(w == 0 ? now : day(7 * w), day(7 * (w + 1)), now)];
    final used = List.filled(weeks, 0.0), perDay = List.filled(weeks * 7, 0.0);
    final a = PlanAnalysis.of(data, now: now);
    final deps = <String, List<String>>{};
    for (final l in data.liveLinks) {
      if (l.kind == LinkKind.dependency) (deps[l.to] ??= []).add(l.from);
    }
    final planned = <PlannedIfs>[], unplaced = <String, String>{};
    final ends = <String, DateTime>{};
    final lane = <(DateTime, DateTime)>[];
    final queue = [for (final q in SchedulingQueue.sessions(data, now: now, analysis: a)) if (q.session.isAgentWork) q];
    int dayOf(DateTime t) => t.difference(today).inDays;

    void take(PlanNode s, DateTime start, DateTime end, ({double usd, bool guess}) e, {bool kept = false}) {
      planned.add(PlannedIfs(s, start, end, e.usd, e.guess, kept: kept));
      lane.add((start, end));
      ends[s.id] = end;
      final d = dayOf(start);
      if (d >= 0 && d < perDay.length) {
        perDay[d] += e.usd;
        used[d ~/ 7] += e.usd;
      }
    }

    DateTime? free(DateTime from, Duration length, DateTime until) {
      var t = from;
      for (final (s, e) in [...lane]..sort((x, y) => x.$1.compareTo(y.$1))) {
        if (t.isBefore(e.add(gap)) && s.isBefore(t.add(length).add(gap))) t = e.add(gap);
      }
      return t.isBefore(until) ? t : null;
    }

    // Under way, or due to start by now: it is what it is.
    for (final q in queue) {
      final s = q.session;
      if (s.startAt != null && (s.status == NodeStatus.active || s.startAt!.isBefore(now) && now.difference(s.startAt!) < late)) {
        take(s, s.startAt!, s.endAt ?? s.startAt!.add(Duration(minutes: s.estMinutes ?? SessionEstimates.usualMinutes)), estimates.of(minutes: s.estMinutes, project: projectOf?.call(s)), kept: true);
      }
    }
    for (final q in queue) {
      final s = q.session;
      if (ends.containsKey(s.id)) continue;
      if (room.unknown case final why?) {
        unplaced[s.id] = why;
        continue;
      }
      if (s.recurrence != null) {
        unplaced[s.id] = 'repeats: set its time by hand';
        continue;
      }
      // After what it, or its Task, waits for.
      var earliest = now;
      String? waits;
      for (final d in {...?deps[s.id], ...?deps[q.task.id]}) {
        final n = data.nodes[d];
        if (n == null || n.status.isClosed || a.offPath.contains(d)) continue;
        final e = ends[d] ?? (n.isAgentWork ? null : n.endAt) ?? _doneBy(a, data, d, ends);
        if (e == null) {
          waits = n.title;
          break;
        }
        if (e.isAfter(earliest)) earliest = e;
      }
      if (waits != null) {
        unplaced[s.id] = 'waits for "$waits" (open, without a time)';
        continue;
      }
      final e = estimates.of(minutes: s.estMinutes, project: projectOf?.call(s));
      final length = Duration(minutes: s.estMinutes ?? SessionEstimates.usualMinutes);
      bool fits(int w) => used[w] + e.usd <= rooms[w] + 1e-9;
      // Where it is already, when that still holds.
      if (s.startAt case final at? when !at.isBefore(earliest) && dayOf(at) < perDay.length && fits(dayOf(at) ~/ 7) &&
          !lane.any((x) => at.isBefore(x.$2) && x.$1.isBefore(s.endAt ?? at.add(length)))) {
        take(s, at, s.endAt ?? at.add(length), e, kept: true);
        continue;
      }
      final due = q.due != null && q.due!.isAfter(now) ? q.due : null;
      ({DateTime start, int day})? best;
      for (var w = dayOf(earliest) ~/ 7; w < weeks && best == null; w++) {
        if (!fits(w)) continue;
        // The day of the week with the least on it, before it is due if that can be.
        for (final early in [if (due != null) true, false]) {
          for (var d = 7 * w; d < 7 * (w + 1); d++) {
            if (day(d + 1).isBefore(earliest) || best != null && perDay[d] >= perDay[best.day]) continue;
            final morning = day(d).add(const Duration(hours: dayStart));
            final from = _step(earliest.isAfter(morning) ? earliest : morning);
            final t = free(from, length, day(d + 1));
            if (t == null || early && t.add(length).isAfter(due!)) continue;
            best = (start: t, day: d);
          }
          if (best != null) break;
        }
      }
      if (best == null) {
        unplaced[s.id] = 'no room in the Claude accounts for about US\$${e.usd.toStringAsFixed(0)} in the next $weeks weeks';
        continue;
      }
      take(s, best.start, best.start.add(length), e);
    }
    return IfsPlan(planned, unplaced, [for (var w = 0; w < weeks; w++) (room: rooms[w], planned: used[w])]);
  }

  /// When all open Sessions under [id] are over (null: some have no time).
  static DateTime? _doneBy(PlanAnalysis a, PlanData data, String id, Map<String, DateTime> ends) {
    DateTime? last;
    final stack = [id], seen = {id};
    while (stack.isNotEmpty) {
      final x = stack.removeLast();
      final kids = [for (final k in a.children[x] ?? const <String>[]) if (!data.nodes[k]!.status.isClosed) k];
      final n = data.nodes[x]!;
      if (n.kind == NodeKind.session) {
        final e = ends[x] ?? (n.isAgentWork ? null : n.endAt);
        if (e == null) return null;
        if (last == null || e.isAfter(last)) last = e;
      } else if (kids.isEmpty) {
        return null;
      }
      stack.addAll(kids.where(seen.add));
    }
    return last;
  }

  /// [t] at the next quarter of an hour.
  static DateTime _step(DateTime t) {
    const q = 15 * 60000;
    return DateTime.fromMillisecondsSinceEpoch((t.millisecondsSinceEpoch / q).ceil() * q, isUtc: true);
  }
}

/// Reads what the accounts and finished sessions say, and writes the planned
/// starts: one change of the plan, logged; nothing in Google Calendar.
class IfsScheduler {
  IfsScheduler(this.db, this.plan, {DateTime Function()? clock}) : _clock = clock ?? DateTime.now;

  final Firestore db;
  final PlanStore plan;
  final DateTime Function() _clock;

  /// The last run: the room per week, what is planned, and what is not and why.
  static const statusPath = 'tucson_plan_sync/ifs';

  /// From the accounts' windows, the replies in `messages` and Ironforge's own
  /// [sessions]. Throws when the replies cannot be read in full: what is
  /// missing is not nothing.
  Future<ClaudeRoom> room(DateTime now, List<Doc> sessions) async {
    // Also before every present window: none began more than 7 days ago.
    final from = ClaudeRoom.today(now).subtract(const Duration(days: ClaudeRoom.history));
    final (state, policy, status, messages) = await (
      db.get('agent_mesh/state'),
      db.get('agent_mesh/account_policy'),
      db.get(statusPath),
      db.readAll('messages', fields: ['costUsd', 'accountId'], since: ('createdAt', from)),
    ).wait;
    // A turn's cost is on its reply, or on the message when it had none.
    final replies = [for (final d in messages) ?_spent(d, account: 'accountId', at: 'createdAt')];
    final own = [for (final d in sessions) ?_spent(d, account: 'account', at: 'updatedAt')];
    final accounts = accountsFrom(state?.data['json'], policy?.data['lastResort']);
    final estimates = [for (final a in accounts) WeekEstimate.of(a, replies.followedBy(own), now)];
    return ClaudeRoom(
      accounts: accounts,
      capUsd: ClaudeRoom.capacity(estimates, last: (status?.data['capUsd'] as num?)?.toDouble()),
      otherPerDay: ClaudeRoom.averageDay(accounts, replies, now),
      estimates: estimates,
    );
  }

  /// Null when it cost nothing. A cost without a time is an error: it cannot
  /// be left out without a word.
  static Spent? _spent(Doc d, {required String account, required String at}) {
    final usd = (d.data['costUsd'] as num? ?? 0).toDouble();
    if (usd == 0) return null;
    // `messages` has timestamps, `forge_sessions` ISO 8601 texts.
    final t = switch (d.data[at]) {
      final DateTime t => t,
      final String s => DateTime.tryParse(s),
      _ => null,
    };
    if (t == null) throw StateError('${d.path} has a cost but no time ($at)');
    return (account: d.data[account] as String?, at: t.toUtc(), usd: usd);
  }

  /// The registered accounts in `agent_mesh/state` ([json]). An entry without
  /// a token of its own is none (agent_mesh `AccountPool.accounts`).
  static List<AccountWeek> accountsFrom(Object? json, Object? lastResort) {
    if (json is! String) return const [];
    final Object? s;
    try {
      s = jsonDecode(json);
    } on FormatException {
      return const [];
    }
    if (s is! Map) return const [];
    final marked = {for (final x in lastResort is List ? lastResort : const []) '$x'};
    final usage = s['usage'] is Map ? s['usage'] as Map : const {};
    final ids = [for (final a in s['accounts'] is List ? s['accounts'] as List : const []) if (a is Map && a['tokenRef'] != null) '${a['id']}'];
    // Marking every account is marking none.
    final all = ids.isNotEmpty && ids.every(marked.contains);
    return [
      for (final id in ids)
        () {
          final u = usage[id], w = u is Map ? u['sevenDay'] : null;
          final full = w is Map && w['status'] == 'rejected';
          return AccountWeek(id,
              used: w is Map && w['utilization'] is num ? (full && (w['utilization'] as num) < 1 ? 1 : (w['utilization'] as num).toDouble()) : null,
              resetsAt: w is Map && w['resetsAt'] is String ? DateTime.tryParse(w['resetsAt'] as String)?.toUtc() : null,
              lastResort: !all && marked.contains(id));
        }(),
    ];
  }

  Future<Map<String, Object?>> run({bool dryRun = false}) async {
    final data = await plan.load();
    final now = _clock().toUtc();
    final (sessions, projects) = await (
      db.readAll('forge_sessions', fields: ['state', 'project', 'minutes', 'costUsd', 'account', 'updatedAt']),
      db.list('forge_projects', max: 500),
    ).wait;
    final r = await room(now, sessions);
    final a = PlanAnalysis.of(data, now: now);
    final forge = {for (final p in projects) if (p.data['tucson'] is String) (p.data['tucson'] as String).replaceFirst('tucson:', ''): p.id};
    String? projectOf(PlanNode s) {
      final seen = {s.id}, stack = [s.id];
      while (stack.isNotEmpty) {
        final x = stack.removeLast();
        if (forge[x] case final p?) return p;
        stack.addAll([for (final p in a.parents[x] ?? const <String>[]) if (seen.add(p)) p]);
      }
      return null;
    }

    final p = IfsPlanner.plan(data, now: now, room: r, estimates: SessionEstimates.from([for (final d in sessions) d.data]), projectOf: projectOf);
    final moved = [
      for (final x in p.planned)
        if (x.session.startAt == null || !x.session.startAt!.isAtSameMomentAs(x.start) || x.session.endAt == null || !x.session.endAt!.isAtSameMomentAs(x.end))
          x.session.copyWith(startAt: x.start, endAt: x.end),
      // No room for it any more: no time either.
      for (final id in p.unplaced.keys)
        if (data.nodes[id]!.isTimed) data.nodes[id]!.copyWith(startAt: null, endAt: null),
    ];
    final out = <String, Object?>{
      'planned': [
        for (final x in p.planned)
          {'sessionId': x.session.id, 'title': x.session.title, 'start': x.start, 'end': x.end, 'estUsd': _round(x.usd), if (x.guess) 'guess': true, if (x.kept) 'kept': true},
      ],
      'unplaced': [for (final e in p.unplaced.entries) {'sessionId': e.key, 'title': data.nodes[e.key]!.title, 'why': e.value}],
      'weeks': [for (final w in p.weeks) {'roomUsd': _round(w.room), 'plannedUsd': _round(w.planned)}],
      'room': r.unknown ?? (r.isGuess ? 'a guess: what an account\'s week holds is not known yet, taken as US\$${ClaudeRoom.firstCap.round()}' : 'known'),
      if (r.isGuess) 'guessedCapUsd': ClaudeRoom.firstCap,
    };
    if (dryRun) return out;
    if (moved.isNotEmpty) {
      out['changeId'] = await plan.apply(
        PlanEdits(data, plan.newId, clock: () => now).updateNodes(moved, label: 'Ironforge Sessions'),
        base: data, on: data,
        summary: 'Planned ${moved.length} Ironforge Session${moved.length == 1 ? '' : 's'}',
        reason: 'Standing Order, spread by the room in the Claude accounts',
      );
    }
    // No room: he should know, when he next looks at it. Once.
    final short = [for (final e in p.unplaced.entries) if (e.value.startsWith('no room')) e.key];
    if (short.isNotEmpty) {
      await AgentUpdates.say(db, at: now, nodes: short,
          text: '${short.length} Ironforge Session${short.length == 1 ? '' : 's'} (${short.take(3).map((id) => '"${data.nodes[id]!.title}"').join(', ')}${short.length > 3 ? ', …' : ''}) '
              'do${short.length == 1 ? 'es' : ''} not fit in the Claude accounts\' room for the next ${IfsPlanner.weeks} weeks. Fewer, smaller or later: the Standing Order decides who goes first.');
    }
    await db.set(statusPath, {
      'at': now, 'capUsd': r.capUsd, if (r.isGuess) 'guessedCapUsd': ClaudeRoom.firstCap, 'otherPerDayUsd': _round(r.otherPerDay), 'room': out['room'], 'weeks': out['weeks'],
      'accounts': {
        for (final e in r.estimates)
          e.account.id: {'costUsd': _round(e.costUsd), 'used': e.account.used, 'since': e.account.since, 'capUsd': e.capUsd == null ? null : _round(e.capUsd!), 'why': ?e.why},
      },
      'sessions': {for (final x in p.planned) x.session.id: {'estUsd': _round(x.usd), 'guess': x.guess}},
      'unplaced': p.unplaced,
    });
    return out;
  }

  static double _round(double v) => (v * 100).roundToDouble() / 100;
}
