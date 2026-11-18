import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'data/firebase.dart';
import 'data/platform/browser.dart';
import 'data/providers.dart';
import 'ui/app.dart';

Future<void> main() async {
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
      ],
      child: const TucsonApp(),
    ),
  );
}
