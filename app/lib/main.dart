import 'package:chat_mesh/chat_mesh.dart' show PushClient, openSettingsProvider, pushClientProvider;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'data/firebase.dart';
import 'data/platform/browser.dart';
import 'data/providers.dart';
import 'ui/app.dart';
import 'ui/notifications.dart';

Future<void> main() async {
  perfMark('tucson-main');
  WidgetsFlutterBinding.ensureInitialized();
  // The canvas has its own right-click menu.
  if (kIsWeb) {
    await BrowserContextMenu.disableContextMenu();
    installTabGuard();
  }
  final firebase = await initializeFirebase();
  runApp(
    ProviderScope(
      overrides: [
        firebaseAuthProvider.overrideWithValue(firebase?.auth),
        firestoreProvider.overrideWithValue(firebase?.db),
        ...tucsonChatOverrides,
        pushClientProvider.overrideWith((ref) {
          final uid = ref.watch(authStateProvider).value?.uid;
          if (firebase == null || uid == null || const bool.fromEnvironment('USE_EMULATORS')) return null;
          return PushClient(app: 'tucson', db: firebase.db, uid: uid, firebaseConfig: firebase.webConfig, vapidKey: vapidKey);
        }),
        openSettingsProvider.overrideWithValue(showTucsonSettings),
        if (_linkedNode() case final n?) linkedNodeProvider.overrideWithValue(n),
        if (kIsWeb && Uri.base.queryParameters['panel'] == 'processing') processingLinkProvider.overrideWith(() => FlagNotifier(true)),
      ],
      child: const TucsonApp(),
    ),
  );
}

/// `/?n=<node>`: a notification opened the app on that node.
String? _linkedNode() {
  if (!kIsWeb) return null;
  final n = Uri.base.queryParameters['n'];
  return n == null || n.isEmpty ? null : n;
}
