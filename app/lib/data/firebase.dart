import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/foundation.dart';

typedef FirebaseServices = ({FirebaseAuth auth, FirebaseFirestore db, Map<String, String> webConfig});

/// The project's Web Push certificate (Firebase console → Cloud Messaging →
/// Web Push certificates); empty: FCM's default key.
const vapidKey = String.fromEnvironment('FIREBASE_VAPID_KEY');

/// The platform database (the `(default)` one is Financier's).
const platformDatabase = 'platform';

/// The operator's Google account: the only one the platform database's rules
/// (`apps/console/firestore.rules`) let in.
const ownerEmails = {'siddharth.chitikela@gmail.com'};

/// Connects to Firebase from compile-time values (`--dart-define-from-file=.env`).
/// Debug builds (and USE_EMULATORS builds) use the local emulators only;
/// release builds the live project. Null when no configuration was compiled in.
Future<FirebaseServices?> initializeFirebase() async {
  const apiKey = String.fromEnvironment('FIREBASE_API_KEY');
  const appId = String.fromEnvironment('FIREBASE_APP_ID');
  const senderId = String.fromEnvironment('FIREBASE_MESSAGING_SENDER_ID');
  const projectId = String.fromEnvironment('FIREBASE_PROJECT_ID');
  const authDomain = String.fromEnvironment('FIREBASE_AUTH_DOMAIN');
  if (apiKey.isEmpty || appId.isEmpty || projectId.isEmpty) return null;

  final app = await Firebase.initializeApp(
    options: const FirebaseOptions(
      apiKey: apiKey,
      appId: appId,
      messagingSenderId: senderId,
      projectId: projectId,
      authDomain: authDomain == '' ? null : authDomain,
    ),
  );
  final auth = FirebaseAuth.instanceFor(app: app);
  final db = FirebaseFirestore.instanceFor(app: app, databaseId: platformDatabase);
  // A local copy of what was read, shared by every tab: a revisit draws from it.
  db.settings = const Settings(
    persistenceEnabled: true,
    webPersistentTabManager: WebPersistentMultipleTabManager(),
    webExperimentalAutoDetectLongPolling: true,
  );
  if (kDebugMode || const bool.fromEnvironment('USE_EMULATORS')) {
    await auth.useAuthEmulator('localhost', const int.fromEnvironment('AUTH_EMULATOR_PORT', defaultValue: 9099));
    db.useFirestoreEmulator('localhost', const int.fromEnvironment('FIRESTORE_EMULATOR_PORT', defaultValue: 8080));
  }
  final webConfig = {
    'apiKey': apiKey,
    'appId': appId,
    'messagingSenderId': senderId,
    'projectId': projectId,
    if (authDomain.isNotEmpty) 'authDomain': authDomain,
  };
  return (auth: auth, db: db, webConfig: webConfig);
}

/// Deletes the browser's copy of the database: nobody is signed in here.
/// Firestore only allows it before its first use or after [stop]ping it, and
/// while no other tab has it open (the last one to close clears it then).
Future<void> clearLocalCopy(FirebaseFirestore db, {bool stop = false}) async {
  try {
    if (stop) await db.terminate();
    await db.clearPersistence();
  } catch (e) {
    debugPrint('Local copy not cleared: $e');
  }
}
