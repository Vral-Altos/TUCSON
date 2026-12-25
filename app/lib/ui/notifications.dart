import 'package:chat_mesh/chat_mesh.dart' show NotificationSettings, NotifyToggle;
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/providers.dart';
import 'reminders.dart';

/// What TUCSON reminds of (server/lib/src/reminders.dart), per device's
/// owner: `users/{uid}/notifyPrefs/tucson`. Which items and when: their
/// reminders ([ReminderSettingsPanel], DECISIONS.md 11/12/26).
const tucsonNotifyOptions = [
  NotifyToggle('events', 'Events and Sessions with reminders'),
  NotifyToggle('deadlines', 'Deadline reminders'),
];

/// TUCSON's settings: notifications on this device and what they are for.
void showTucsonSettings(BuildContext context) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text('Reminders and push'),
    content: const SizedBox(
      width: 460,
      child: SingleChildScrollView(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            NotificationSettings(appName: 'TUCSON', options: tucsonNotifyOptions),
            Divider(height: 24),
            ReminderSettingsPanel(),
          ],
        ),
      ),
    ),
    actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
  ),
);

/// A notification tapped while TUCSON is open: `/?n=<node>` selects that
/// node, `/?panel=processing` opens the Processing list (a closed app opens the URL itself: [linkedNodeProvider]).
void openPushLink(WidgetRef ref, Uri url) {
  if (url.queryParameters['panel'] == 'processing') ref.read(processingLinkProvider.notifier).set(true);
  final node = linkedNode(url);
  if (node != null) ref.read(selectionProvider.notifier).nodes([node]);
}

/// The node a link opens: `/?n=<node>` (a notification), or a reference
/// `/?ref=tucson:<node>[.<field>]` (Vral Altos 2.0, References).
String? linkedNode(Uri url) {
  final ref = url.queryParameters['ref'] ?? '';
  final n = ref.startsWith('tucson:') ? ref.substring(7).split('.').first : url.queryParameters['n'] ?? '';
  return n.isEmpty ? null : n;
}
