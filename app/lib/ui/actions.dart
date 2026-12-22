import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/providers.dart';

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
  showUndo(messenger, container, ['Unscheduled $what: now in Processing.', ...kept].join(' '), seconds: kept.isEmpty ? 6 : 10);
  return null;
}
