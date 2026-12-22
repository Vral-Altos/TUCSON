import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import 'plan_repository.dart';
import 'providers.dart';

/// One change of a [Proposal], as the canvas draws it.
@immutable
class ProposalItem {
  const ProposalItem({required this.index, required this.action, required this.title, this.start, this.end, this.wasStart, this.wasEnd, this.nodeId, this.eventId, this.what = '', this.why = ''});

  factory ProposalItem.fromFields(int index, Map<Object?, Object?> f) {
    DateTime? t(String k) => f[k] is DateTime ? (f[k] as DateTime).toLocal() : null;
    String s(String k) => f[k] is String ? f[k] as String : '';
    return ProposalItem(
      index: index, action: s('action'), title: s('title'), start: t('start'), end: t('end'), wasStart: t('wasStart'), wasEnd: t('wasEnd'),
      nodeId: f['nodeId'] as String?, eventId: f['eventId'] as String?, what: s('what'), why: s('why'),
    );
  }

  final int index;
  final String action, title, what, why;
  final DateTime? start, end, wasStart, wasEnd;
  final String? nodeId, eventId;

  bool get deletes => action == 'delete' || action == 'plan_delete';
  bool get creates => action == 'create' || action == 'plan_create';
  bool get moves => !deletes && !creates && (start != wasStart || end != wasEnd);

  /// The node it is about, if the plan has it.
  PlanNode? nodeIn(PlanData data) =>
      eventId == null ? data.nodes[nodeId] : data.nodes.values.where((n) => n.eventId == eventId).firstOrNull ?? data.nodes[nodeId];
}

/// A change to the schedule TUCSON made or wants to make
/// (`tucson_proposals`). The server applies it; the app only answers.
@immutable
class Proposal {
  const Proposal({required this.id, required this.status, required this.summary, required this.reason, required this.items, required this.createdAt,
      this.manual = const [], this.allow = const {}, this.skip = const {}, this.auto = false, this.onCanvas = false, this.revertAsked = false,
      this.answered = false, this.seen = false, this.appliedAt, this.error});

  factory Proposal.fromFields(String id, Map<String, Object?> f) {
    Set<int> ints(Object? v) => {if (v is List) for (final x in v) if (x is num) x.toInt()};
    final conflicts = f['conflicts'];
    return Proposal(
      id: id,
      status: '${f['status'] ?? ''}',
      summary: '${f['summary'] ?? ''}',
      reason: '${f['reason'] ?? ''}',
      items: [for (final (i, c) in (f['changes'] is List ? f['changes'] as List : const []).indexed) if (c is Map) ProposalItem.fromFields(i, c)],
      createdAt: f['createdAt'] is DateTime ? f['createdAt'] as DateTime : DateTime(2000),
      manual: [if (f['manual'] is List) for (final m in f['manual'] as List) '$m'],
      allow: ints(f['allow']), skip: ints(f['skip']),
      auto: f['auto'] == true, onCanvas: f['onCanvas'] == true, revertAsked: f['revertAsked'] == true,
      answered: f['decidedAt'] != null, seen: f['seenAt'] != null,
      appliedAt: f['appliedAt'] is DateTime ? f['appliedAt'] as DateTime : null,
      error: f['error'] is String ? f['error'] as String : conflicts is List && conflicts.isNotEmpty ? 'The calendar changed meanwhile: ${conflicts.join('; ')}' : null,
    );
  }

  final String id, status, summary, reason;
  final List<ProposalItem> items;
  final DateTime createdAt;

  /// Why only he can allow it; empty: it goes through by itself.
  final List<String> manual;
  final Set<int> allow, skip;
  final bool auto, onCanvas, revertAsked, answered, seen;
  final DateTime? appliedAt;
  final String? error;

  bool get waiting => status == 'pending';

  /// On the canvas: to answer, or answered and being applied.
  bool get isOpen => onCanvas && const {'pending', 'accepted', 'applying'}.contains(status);

  /// To tell him about: done while he was away, or it did not go through.
  bool get isNews => !seen && onCanvas && (auto && const {'committed', 'reverted'}.contains(status) || (auto || answered) && const {'failed', 'stale'}.contains(status));
}

/// He answered it already, or it went through.
class ProposalSettled implements Exception {
  const ProposalSettled(this.status);
  final String status;
  @override
  String toString() => switch (status) {
    'committed' => 'It went through already; you can revert it.',
    'applying' || 'accepted' => 'It is being applied.',
    _ => 'It was settled already ($status).',
  };
}

/// Reads and answers proposals. An answer is a transaction on a pending
/// proposal, so it can't cross the server applying it.
class ProposalRepository {
  ProposalRepository(this.db);
  final FirebaseFirestore db;

  static const collection = 'tucson_proposals', events = 'tucson_proposal_events', presence = 'tucson_presence/app';

  Stream<List<Proposal>> watch({int limit = 40}) => db.collection(collection).orderBy('createdAt', descending: true).limit(limit).snapshots()
      .map((q) => [for (final d in q.docs) Proposal.fromFields(d.id, PlanRepository.plain(d.data()))]);

  Future<void> _answer(String id, Map<String, Object?> Function(Proposal p) fields) => db.runTransaction((tx) async {
    final ref = db.collection(collection).doc(id);
    final p = Proposal.fromFields(id, PlanRepository.plain((await tx.get(ref)).data() ?? const {}));
    if (!p.waiting) throw ProposalSettled(p.status);
    final f = fields(p);
    tx.update(ref, {...f, 'decidedAt': FieldValue.serverTimestamp()});
    if (f['status'] != null) _wake(tx, id, 'answer');
  });

  /// The runner acts on each of these.
  void _wake(Transaction tx, String id, String kind) =>
      tx.set(db.collection(events).doc(), {'proposalId': id, 'kind': kind, 'at': FieldValue.serverTimestamp()});

  Future<void> allow(String id) => _answer(id, (p) => {'status': p.skip.length == p.items.length ? 'rejected' : 'accepted'});
  Future<void> reject(String id) => _answer(id, (_) => {'status': 'rejected'});
  Future<void> advise(String id, String advice) => _answer(id, (_) => {'status': 'advised', 'advice': advice});

  /// Answers one part; the last one answered settles the whole.
  Future<void> answerItem(String id, int index, {required bool allowed}) => _answer(id, (p) {
    final allow = {...p.allow}..remove(index), skip = {...p.skip}..remove(index);
    (allowed ? allow : skip).add(index);
    return {
      'allow': allow.toList()..sort(),
      'skip': skip.toList()..sort(),
      if (allow.length + skip.length == p.items.length) 'status': allow.isEmpty ? 'rejected' : 'accepted',
    };
  });

  Future<void> revert(String id) => db.runTransaction((tx) async {
    tx.update(db.collection(collection).doc(id), {'revertAsked': true, 'decidedAt': FieldValue.serverTimestamp()});
    _wake(tx, id, 'revert');
  });

  Future<void> markSeen(Iterable<String> ids) {
    final batch = db.batch();
    for (final id in ids) {
      batch.update(db.collection(collection).doc(id), {'seenAt': FieldValue.serverTimestamp()});
    }
    return batch.commit();
  }

  Future<void> beat() => db.doc(presence).set({'at': FieldValue.serverTimestamp()});
}

final proposalRepositoryProvider = Provider<ProposalRepository?>((ref) {
  final db = ref.watch(firestoreProvider);
  return db == null ? null : ProposalRepository(db);
});

final proposalsProvider = StreamProvider<List<Proposal>>((ref) => ref.watch(proposalRepositoryProvider)?.watch() ?? Stream.value(const []));

/// To answer, oldest first.
final openProposalsProvider = Provider<List<Proposal>>((ref) =>
    [for (final p in ref.watch(proposalsProvider).value ?? const <Proposal>[]) if (p.isOpen) p].reversed.toList());

/// Done while he was away (or it failed), newest first.
final awayProvider = Provider<List<Proposal>>((ref) => [for (final p in ref.watch(proposalsProvider).value ?? const <Proposal>[]) if (p.isNews) p]);

/// The open proposal on the canvas: the one chosen, else the oldest.
final shownProposalIdProvider = NotifierProvider<ShownProposal, String?>(ShownProposal.new);

class ShownProposal extends Notifier<String?> {
  @override
  String? build() => null;
  void show(String id) => state = id;
}

final shownProposalProvider = Provider<Proposal?>((ref) {
  final open = ref.watch(openProposalsProvider), id = ref.watch(shownProposalIdProvider);
  return open.where((p) => p.id == id).firstOrNull ?? open.firstOrNull;
});

/// Tells the server TUCSON is on screen: a beat a minute while the tab is
/// visible, none when it is hidden or closed. What TUCSON proposes then waits
/// for him; two minutes after the last beat it goes through by itself.
class ScreenPresence extends ConsumerStatefulWidget {
  const ScreenPresence({super.key, required this.child});
  final Widget child;

  static const every = Duration(seconds: 60);

  @override
  ConsumerState<ScreenPresence> createState() => _ScreenPresenceState();
}

class _ScreenPresenceState extends ConsumerState<ScreenPresence> {
  Timer? _timer;
  late final AppLifecycleListener _life;
  DateTime _last = DateTime(2000);

  @override
  void initState() {
    super.initState();
    _life = AppLifecycleListener(onShow: _start, onHide: _stop);
    final s = WidgetsBinding.instance.lifecycleState;
    if (s != AppLifecycleState.hidden && s != AppLifecycleState.paused && s != AppLifecycleState.detached) _start();
  }

  void _start() {
    _timer?.cancel();
    _timer = Timer.periodic(ScreenPresence.every, (_) => _beat());
    _beat();
  }

  void _stop() {
    _timer?.cancel();
    _timer = null;
  }

  void _beat() {
    final now = DateTime.now();
    // Switching tabs back and forth adds no writes.
    if (now.difference(_last) < ScreenPresence.every - const Duration(seconds: 5)) return;
    _last = now;
    unawaited(ref.read(proposalRepositoryProvider)?.beat().catchError((Object e) => debugPrint('presence: $e')));
  }

  @override
  void dispose() {
    _stop();
    _life.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
