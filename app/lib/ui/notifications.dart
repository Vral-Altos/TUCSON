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
  NotifyToggle('processing', 'Questions about the plan (one a day at most)'),
  NotifyToggle('standingOrder', 'Standing Order changes by TUCSON'),
];

/// TUCSON's settings: notifications on this device and what they are for.
void showTucsonSettings(BuildContext context) => showDialog<void>(
  context: context,
  builder: (context) => AlertDialog(
    title: const Text('Settings'),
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
  final node = url.queryParameters['n'];
  if (node != null && node.isNotEmpty) ref.read(selectionProvider.notifier).nodes([node]);
}
