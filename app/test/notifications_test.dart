import 'package:chat_mesh/chat_mesh.dart';
// ignore: implementation_imports
import 'package:chat_mesh/src/notify/push_js.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tucson_app/data/providers.dart';
import 'package:tucson_app/ui/notifications.dart';

class _Js implements PushJs {
  String permission = 'on';
  @override
  String state() => permission;
  @override
  Future<String> enable(String configJson, String vapidKey) async => 'tok';
  @override
  Future<String> current(String configJson, String vapidKey) async => 'tok';
  @override
  Future<void> disable(String configJson) async {}
  @override
  Future<void> seen() async {}
  @override
  void onOpen(void Function(String url) handler) {}
  @override
  bool attending() => true;
  @override
  String ua() => 'test';
  @override
  void onAttention(void Function() handler) {}
  @override
  void onNote(bool Function(Map<String, String> note) handler) {}
}

void main() {
  test('a notification link selects its node, at start and while open', () {
    final c = ProviderContainer(overrides: [linkedNodeProvider.overrideWithValue('n1')]);
    expect(c.read(selectionProvider).nodes, {'n1'});
    c.dispose();
  });

  testWidgets('settings: what notifies, the reminder defaults, and a test button', (tester) async {
    final db = FakeFirebaseFirestore();
    writePref('va-push-token-tucson', null);
    await db.doc('users/u1/notifyPrefs/tucson').set({'deadlines': true}); // he turned them on
    final client = PushClient(app: 'tucson', db: db, uid: 'u1', firebaseConfig: const {'projectId': 'p'}, vapidKey: '', js: _Js());
    late WidgetRef widgetRef;
    await tester.pumpWidget(ProviderScope(
      overrides: [pushClientProvider.overrideWithValue(client), firestoreProvider.overrideWithValue(db), uidProvider.overrideWithValue('u1')],
      child: MaterialApp(home: Consumer(builder: (context, ref, _) {
        widgetRef = ref;
        return Scaffold(body: TextButton(onPressed: () => showTucsonSettings(context), child: const Text('open')));
      })),
    ));
    openPushLink(widgetRef, Uri.parse('/?n=abc'));
    expect(widgetRef.read(selectionProvider).nodes, {'abc'});

    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    for (final label in ['Events and Sessions with reminders', 'Deadline reminders', 'Send test notification', 'Day before at 09:00 (due)']) {
      expect(find.textContaining(label), findsWidgets, reason: label);
    }
    for (final gone in ['Remind before they start', 'Standing Order changes', 'Questions about the plan']) {
      expect(find.textContaining(gone), findsNothing);
    }
    // Sessions default: none → +15m.
    await tester.ensureVisible(find.byKey(const ValueKey('sessions-quick-15')));
    await tester.tap(find.byKey(const ValueKey('sessions-quick-15')));
    await tester.pumpAndSettle();
    final prefs = (await db.doc('users/u1/notifyPrefs/tucson').get()).data()!;
    expect(prefs['sessionReminders'], [{'anchor': 'start', 'minutes': 15}]);
    expect(prefs['deadlineReminders'], hasLength(2)); // what turning them on meant, kept
    expect(prefs.containsKey('eventLeadMin'), isFalse);
    expect((await db.collection('users/u1/pushTokens').get()).docs.single.data(), containsPair('app', 'tucson'));
  });
}
