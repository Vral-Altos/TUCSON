import 'package:chat_mesh/chat_mesh.dart' show chatRepositoryProvider;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../data/platform/browser.dart' show openUrl;
import '../data/providers.dart';
import 'format.dart';
import 'overlays/chat.dart' show tucsonFolder;
import 'overlays/parent_picker.dart';
export 'overlays/rollouts.dart' show matchRollout, showRolloutPicker, resolveBranchLink;

/// A snackbar whose Undo undoes the change just made. It goes when the
/// history moves on, so its button can never undo something else.
void showUndo(ScaffoldMessengerState? messenger, ProviderContainer container, String text, {int seconds = 6}) {
  if (messenger == null || !messenger.mounted) return;
  // Above the control bar on a computer: its links stay in reach.
  final width = MediaQuery.sizeOf(messenger.context).width;
  final margin = width >= 700 ? EdgeInsets.fromLTRB((width - 560) / 2, 0, (width - 560) / 2, 64) : null;
  final shown = messenger.showSnackBar(SnackBar(
    behavior: margin == null ? null : SnackBarBehavior.floating,
    margin: margin,
    persist: false,
    content: Text(text),
    duration: Duration(seconds: seconds),
    action: SnackBarAction(label: 'Undo', onPressed: () => container.read(historyProvider.notifier).undo()),
  ));
  var open = true;
  final sub = container.listen(historyProvider.select((h) => h.undo.lastOrNull), (_, _) {
    if (open) shown.close();
  });
  shown.closed.whenComplete(() {
    open = false;
    sub.close();
  });
}

/// Takes [ids] off the schedule (their Google events too) and onto the
/// Processing list, as one undo step, and says so; the ones that can't go
/// are named with the reason. Returns what went wrong, if nothing was done.
Future<Object?> unscheduleNodes(BuildContext context, WidgetRef ref, Set<String> ids) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final history = ref.read(historyProvider.notifier);
  final data = ref.read(planProvider);
  var done = const <String>{};
  var kept = const <String>[];
  final error = await history.applyFrom(() async {
    final r = await ref.read(eventEditsProvider).unschedule(ids);
    done = r.ids;
    kept = r.kept;
    return r.change;
  });
  if (error != null) return error;
  final what = done.length == 1 ? '"${data.nodes[done.first]?.title}"' : '${done.length} items';
  showUndo(messenger, container, ['Unscheduled $what: it waits for a new time.', ...kept].join(' '), seconds: kept.isEmpty ? 6 : 10);
  return null;
}

/// Gives the Sessions [ids] to Ironforge, or back to the operator, as one
/// undo step.
Future<void> assignNodes(BuildContext context, WidgetRef ref, Set<String> ids, {required bool agents}) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final to = agents ? Executors.ironforge : null;
  if (await ref.read(historyProvider.notifier).applyFrom(() => ref.read(eventEditsProvider).assign(ids, to)) != null) return;
  showUndo(messenger, container, agents ? 'Ironforge\'s: planned in its own lane, out of your calendar.' : 'Yours again: it needs a time.');
}

/// Asks what [ids] (all of one kind) hang from, and hangs them there.
Future<void> chooseParent(BuildContext context, WidgetRef ref, Set<String> ids) async {
  final data = ref.read(planProvider);
  final first = data.nodes[ids.firstOrNull];
  if (first == null) return;
  final container = ProviderScope.containerOf(context, listen: false);
  final messenger = ScaffoldMessenger.maybeOf(context);
  final picked = await pickParent(context, data, first.kind, ids);
  if (picked?.id == null) return;
  final edits = container.read(editsProvider);
  if (await container.read(historyProvider.notifier).apply(edits.setParent(ids, picked!.id!)) != null) return;
  showUndo(messenger, container, 'Under "${data.nodes[picked.id]?.title}".');
}

/// Makes [ids] a [kind]; one that needs a parent and has none that fits asks
/// for it first ([parentId]: known already).
Future<void> convertNodes(BuildContext context, WidgetRef ref, Set<String> ids, NodeKind kind, {String? parentId}) async {
  final data = ref.read(planProvider);
  final container = ProviderScope.containerOf(context, listen: false);
  final messenger = ScaffoldMessenger.maybeOf(context);
  bool fits(String id) => data.liveLinks.any((l) => l.to == id && l.kind == LinkKind.breakdown && Cascade.fits(data.nodes[l.from]!.kind, kind));
  if (parentId == null && ids.any((id) => data.nodes[id] != null && Cascade.needsParent(data.nodes[id]!.copyWith(kind: kind)) && !fits(id))) {
    final picked = await pickParent(context, data, kind, ids, optional: true);
    if (picked == null) return;
    parentId = picked.id;
  }
  if (await container.read(historyProvider.notifier).apply(container.read(editsProvider).convert(ids, kind, parentId: parentId)) != null) return;
  final what = ids.length == 1 ? '"${data.nodes[ids.first]?.title}"' : '${ids.length} items';
  showUndo(messenger, container, '$what: now ${kind == NodeKind.event ? 'an' : 'a'} ${kind.label}${parentId == null ? '' : ' of "${data.nodes[parentId]?.title}"'}.');
}

/// Starts a conversation with TUCSON and opens it. False when it could not
/// be sent.
/// [open] false: the answer shows elsewhere than in the chat.
Future<bool> askTucson(BuildContext context, WidgetRef ref, {required String title, required String text, String sent = 'Sent to TUCSON.', bool open = true}) async {
  final repo = ref.read(chatRepositoryProvider);
  if (repo == null) return false;
  final container = ProviderScope.containerOf(context, listen: false);
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    final thread = await repo.startThread(agent: 'tucson', folder: tucsonFolder, folderSet: true, title: title, text: text,
        model: container.read(chatModelProvider).model, effort: container.read(chatModelProvider).effort);
    if (open) {
      container.read(chatThreadProvider.notifier).open(thread);
      container.read(chatOpenProvider.notifier).set(true);
    }
    messenger?.showSnackBar(SnackBar(content: Text(sent)));
    return true;
  } catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text('Not sent: $e')));
    return false;
  }
}

/// Has TUCSON break [entry] down (or re-plan, estimate); the row
/// goes for a day, and comes back if it is still so then.
Future<void> askAboutEntry(BuildContext context, WidgetRef ref, ProcessingEntry entry) async {
  final data = ref.read(planProvider);
  final container = ProviderScope.containerOf(context, listen: false);
  final nodes = [for (final id in entry.nodeIds) '- $id: ${data.nodes[id]!.kind.name} "${data.nodes[id]!.title}"'];
  final sent = await askTucson(context, ref,
    title: 'Process: ${data.nodes[entry.nodeIds.first]!.title}',
    text: 'From the Processing list: ${entry.reason.label}${entry.detail.isEmpty ? '' : ' (${entry.detail})'}.\n'
        '${nodes.join('\n')}\n'
        '${entry.reason == ProcessingReason.unscheduled ? 'Find it a time (schedule_sessions)' : entry.suggestion == null ? 'Work out what it needs (break it down, a parent, estimates); set no time' : 'Do this: ${entry.suggestion!.text}'}. '
        'Keep to the cascade, make the edits yourself, then say in a few lines what you did.',
  );
  if (!sent) return;
  final now = DateTime.now();
  container.read(historyProvider.notifier).apply(container.read(editsProvider).snooze(entry, now.add(const Duration(days: 1))));
}

/// Does what [entry] suggests, as one undo step.
Future<void> acceptSuggestion(BuildContext context, WidgetRef ref, ProcessingEntry entry) async {
  final s = entry.suggestion;
  if (s == null) return askAboutEntry(context, ref, entry);
  final data = ref.read(planProvider), edits = ref.read(editsProvider), history = ref.read(historyProvider.notifier);
  final ids = entry.nodeIds.toSet();
  final container = ProviderScope.containerOf(context, listen: false);
  final messenger = ScaffoldMessenger.maybeOf(context);
  String? param(String k) => s.params[k] is String ? s.params[k] as String : null;
  DateTime? when(String k) => switch (s.params[k]) { final DateTime t => t, final String t => DateTime.tryParse(t)?.toLocal(), _ => null };
  Change closing(Change c) => entry.item == null
      ? c
      : Change.join(c.label, [c, edits.updateProcessing([entry.item!.copyWith(doneAt: DateTime.now(), answer: s.text)])]);

  Object? error;
  switch (s.action) {
    case 'parent' when data.nodes.containsKey(param('parentId')):
      error = await history.apply(edits.setParent(ids, param('parentId')!));
    case 'convert':
      return convertNodes(context, ref, ids, NodeKind.parse(param('kind')), parentId: data.nodes.containsKey(param('parentId')) ? param('parentId') : null);
    case 'unlink':
      error = await history.apply(closing(edits.standAlone(ids)));
    case 'done' || 'drop':
      final status = s.action == 'done' ? NodeStatus.done : NodeStatus.dropped;
      error = await history.apply(closing(edits.updateNodes([for (final id in ids) data.nodes[id]!.copyWith(status: status)], label: s.text)));
    case 'merge' when data.nodes.containsKey(param('keepId')) && data.nodes.containsKey(param('dropId')):
      error = await history.applyFrom(() => ref.read(eventEditsProvider).merge(param('keepId')!, param('dropId')!));
    case 'schedule' when when('startAt') != null:
      final change = ref.read(eventEditsProvider).schedule(ids.first, when('startAt')!, when('endAt'), fallback: LastCalendar.of(ref.read(calendarsProvider)));
      error = await history.apply(change);
    // What TUCSON proposed in full.
    case 'breakdown' when ids.length == 1 && Breakdown.proposed(data, ids.first, DateTime.now()).isNotEmpty:
      error = await history.apply(edits.acceptBreakdown(ids.first, Breakdown.proposed(data, ids.first, DateTime.now())));
    // Tasks without Sessions: made here, by their estimates.
    case 'breakdown' when ids.every((id) => data.nodes[id]?.kind == NodeKind.task && data.nodes[id]!.estMinutes != null):
      final made = Change.join('Sessions', [for (final id in ids) edits.addSessions(id)]);
      if (made.isEmpty) return askAboutEntry(context, ref, entry);
      error = await history.apply(closing(made));
      if (error == null) showUndo(messenger, container, 'Broken down into Sessions, by the estimate.');
      return;
    default:
      return askAboutEntry(context, ref, entry);
  }
  if (error == null) showUndo(messenger, container, s.action == 'schedule' ? '${s.text} (${formatDateTime(when('startAt')!)}).' : '${s.text}: done.');
}

/// The two things [entry] compares are not the same: never asked again.
void answerDifferent(WidgetRef ref, ProcessingEntry entry) {
  final other = entry.suggestion?.params['otherId'];
  final edits = ref.read(editsProvider);
  ref.read(historyProvider.notifier).apply(Change.join('Different things', [
    if (other is String) edits.remember(PlanAnswer(key: PlanAnswer.differentKey(entry.nodeIds.first, other), answer: 'Different things')),
    edits.settle(entry, answer: 'Different things'),
  ]));
}

/// Applies what [build] makes; a refusal ([CascadeError]) is said as one.
Future<bool> applyEdit(BuildContext context, WidgetRef ref, Change Function(PlanEdits edits) build) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  final Change change;
  try {
    change = build(ref.read(editsProvider));
  } on CascadeError catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text(e.message)));
    return false;
  }
  return await ref.read(historyProvider.notifier).apply(change) == null;
}

/// Asks TUCSON how [id] could be broken down. It answers with a proposal on
/// the Processing list, which T-Processing shows under the node to accept,
/// change or reject; it changes nothing itself.
Future<bool> askBreakdown(BuildContext context, WidgetRef ref, String id) {
  final data = ref.read(planProvider), n = data.nodes[id]!;
  final kids = ref.read(breakdownProvider).children(id);
  final levels = Cascade.childrenOf(n.kind).map((k) => k.name).join(' or ');
  return askTucson(context, ref, open: false, title: 'Break down: ${n.title}', sent: 'TUCSON is working out a breakdown. It shows here when it is ready.', text:
      'Propose a breakdown of this ${n.label}: $id "${n.title}".\n'
      '${kids.isEmpty ? 'Nothing is under it yet.' : 'Under it now:\n${[for (final k in kids) '- ${k.id}: ${k.kind.name} "${k.title}"${k.status.isClosed ? ' (closed)' : ''}'].join('\n')}\nPropose only what is missing.'}\n'
      'Read what you need of the plan${n.soc == null ? '' : ' and its text, ${n.soc}'}. Change nothing in the plan and set no time. Give the proposal with processing_add: nodeIds ["$id"], reason "added", '
      'suggestion {"action": "breakdown", "text": "<one line on the idea>", "params": {"children": [{"title": "…", "kind": "$levels", "estMinutes": <minutes, for a task or session>}]}}, '
      'in the order of the work. Then say in one line that it is there.');
}

/// Opens the text in SOC a reference points to.
void openSoc(String ref) => openUrl('https://soc.vraltos.dev/?ref=${Uri.encodeQueryComponent(ref)}');
