import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/platform/browser.dart';
import '../../data/providers.dart';
import '../theme.dart';

/// What a session of Ironforge is now: its title and state (`forge_sessions/{id}`), never a copy kept here.
final forgeSessionProvider = StreamProvider.autoDispose.family<Map<String, Object?>?, String>((ref, id) {
  final db = ref.watch(firestoreProvider);
  return db == null ? const Stream.empty() : db.doc('forge_sessions/$id').snapshots().map((d) => d.data());
});

/// How a reference to a session reads: its present state, or that it is gone.
String forgeText(String ref, AsyncValue<Map<String, Object?>?> session) => switch (session) {
  AsyncData(:final value?) => [
    (value['brief'] as Map?)?['title'] ?? ref,
    value['awaitingRelease'] == true ? 'merged, awaiting its release' : value['state'],
  ].join(' · '),
  AsyncData() => '$ref · gone from Ironforge',
  AsyncError() => '$ref · could not be read',
  _ => ref,
};

/// One reference as a link to its owner's app.
class RefLink extends ConsumerWidget {
  const RefLink(this.value, {super.key});
  final String value;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = Refs.forge(value)?.session, link = Refs.link(value);
    final text = Text(
      session == null ? value : forgeText(value, ref.watch(forgeSessionProvider(session))),
      style: TextStyle(fontSize: 12, color: link == null ? VaColors.muted : VaColors.accent),
      overflow: TextOverflow.ellipsis,
    );
    return link == null ? text : InkWell(onTap: () => openUrl('$link'), child: text);
  }
}
