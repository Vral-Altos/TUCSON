import 'package:chat_mesh/chat_mesh.dart' show NotificationSettings, NotifyMinutes, NotifyToggle;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/providers.dart';

/// What TUCSON reminds of (server/lib/src/reminders.dart), per device's
/// owner: `users/{uid}/notifyPrefs/tucson`.
const tucsonNotifyOptions = [
  NotifyToggle('events', 'Events and Sessions'),
  NotifyMinutes('eventLeadMin', 'Remind before they start', choices: [0, 5, 10, 15, 30, 60], fallback: 10),
  NotifyToggle('deadlines', 'Deadlines (09:00, the day before and on the day)'),
  NotifyToggle('standingOrder', 'Standing Order changes by TUCSON'),
];

/// TUCSON's settings: notifications on this device and what they are for.
void showTucsonSettings(BuildContext context) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text('Settings'),
    content: const SizedBox(
      width: 420,
      child: SingleChildScrollView(child: NotificationSettings(appName: 'TUCSON', options: tucsonNotifyOptions)),
    ),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
  ),
);

/// A notification tapped while TUCSON is open: `/?n=<node>` selects that
/// node (a closed app opens the URL itself: [linkedNodeProvider]).
void openPushLink(WidgetRef ref, Uri url) {
  final node = url.queryParameters['n'];
  if (node != null && node.isNotEmpty) ref.read(selectionProvider.notifier).nodes([node]);
}
