import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'plan_repository.dart';
import 'providers.dart';

/// What an agent left for the operator that can wait (`agent_updates`,
/// written by meshes/agent_mesh `AgentUpdates` and TUCSON's server).
@immutable
class AgentUpdate {
  const AgentUpdate({required this.id, required this.from, required this.text, required this.about, required this.question, required this.createdAt});

  factory AgentUpdate.fromFields(String id, Map<String, Object?> f) => AgentUpdate(
    id: id,
    from: '${f['from'] ?? ''}',
    text: '${f['text'] ?? ''}',
    about: [if (f['about'] is List) for (final r in f['about'] as List) '$r'],
    question: f['kind'] == 'question',
    createdAt: f['createdAt'] is DateTime ? f['createdAt'] as DateTime : DateTime(2000),
  );

  final String id, from, text;

  /// References, the subject first (`tucson:…`, `soc:…`).
  final List<String> about;
  final bool question;
  final DateTime createdAt;

  /// TUCSON's own, and what others left about something in the plan.
  bool get isAboutPlan => from == 'tucson' || about.any((r) => r.startsWith('tucson:'));
}

const _collection = 'agent_updates';

/// The open ones about the plan: questions first, then the newest.
final agentUpdatesProvider = StreamProvider<List<AgentUpdate>>((ref) {
  final db = ref.watch(firestoreProvider);
  if (db == null) return Stream.value(const []);
  return db.collection(_collection).where('doneAt', isNull: true).snapshots().map((q) => [
    for (final d in q.docs)
      if (AgentUpdate.fromFields(d.id, PlanRepository.plain(d.data())) case final u when u.isAboutPlan) u,
  ]..sort((a, b) => a.question != b.question ? (a.question ? -1 : 1) : b.createdAt.compareTo(a.createdAt)));
});

/// It is dealt with: no agent raises it any more.
Future<void> closeAgentUpdate(FirebaseFirestore db, String id) => db.collection(_collection).doc(id).update({'doneAt': FieldValue.serverTimestamp()});
