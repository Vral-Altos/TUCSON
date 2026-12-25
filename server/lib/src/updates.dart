import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:plan_core/plan_core.dart' show Refs;
import 'package:service_mesh/service_mesh.dart';

/// What TUCSON has to say that can wait (`agent_updates`, the contract of
/// Vral Altos 2.0): no push. Whoever the operator talks to about that subject
/// next raises it (agent_mesh `AgentUpdates`, which reads these; the id is
/// made as there, so one subject has one open update).
abstract final class AgentUpdates {
  static const collection = 'agent_updates';

  static String idFor(String kind, String about) => sha256.convert(utf8.encode(jsonEncode(['tucson', kind, about]))).toString().substring(0, 24);

  /// Says [text] about the plan items [nodes], the subject first. Said again
  /// word for word while it is open, it is not news.
  static Future<void> say(Firestore db, {required String text, required DateTime at, required List<String> nodes, bool question = false}) async {
    final kind = question ? 'question' : 'update';
    final about = [for (final id in nodes.take(10)) Refs.node(id)];
    final path = '$collection/${idFor(kind, about.first)}';
    final old = await db.get(path);
    if (old != null && old.data['doneAt'] == null && old.data['text'] == text) return;
    await db.set(path, {
      'from': 'tucson', 'about': about, 'project': null, 'text': text.length > 1000 ? '${text.substring(0, 999)}…' : text, 'kind': kind,
      'createdAt': at, 'raisedAt': null, 'raisedIn': null, 'doneAt': null,
    });
  }
}
