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

/// A notification tapped while TUCSON is open: `/?n=<node>` opens that node,
/// `/?panel=processing` the Processing list (a closed app opens the URL itself).
void openPushLink(WidgetRef ref, Uri url) {
  if (url.queryParameters['panel'] == 'processing') ref.read(processingLinkProvider.notifier).set(true);
  final link = linkedReference(url);
  if (link != null) ref.read(linkProvider.notifier).set(link);
}

/// What a link names: `/?ref=<reference>` (Vral Altos 2.0, References), or a
/// notification's `/?n=<node>`.
String? linkedReference(Uri url) {
  final reference = url.queryParameters['ref'] ?? '', node = url.queryParameters['n'] ?? '';
  if (reference.isNotEmpty) return reference;
  return node.isEmpty ? null : 'tucson:$node';
}

/// The node a reference names, with or without a field; null if it is not a
/// `tucson:` reference.
String? linkedNodeId(String reference) {
  if (!reference.startsWith('tucson:')) return null;
  final id = reference.substring(7).split('.').first;
  return id.isEmpty ? null : id;
}
