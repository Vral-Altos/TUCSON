import 'package:chat_mesh/chat_mesh.dart' show PushPresence;
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/firebase.dart';
import '../data/platform/browser.dart';
import '../data/proposals.dart';
import '../data/providers.dart';
import 'notifications.dart';
import 'theme.dart';
import 'update_notice.dart';
import 'workspace.dart';

class TucsonApp extends ConsumerWidget {
  const TucsonApp({super.key, this.home});

  /// Tests start past the sign-in gate.
  final Widget? home;

  @override
  Widget build(BuildContext context, WidgetRef ref) => MaterialApp(
    title: 'TUCSON',
    debugShowCheckedModeBanner: false,
    theme: vaTheme(),
    home: home ?? const AuthGate(),
  );
}

/// The operator → the workspace; anyone else → sign-in or a refusal.
class AuthGate extends ConsumerWidget {
  const AuthGate({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final auth = ref.watch(firebaseAuthProvider);
    if (auth == null) {
      return const Notice(
        icon: Icons.cloud_off_rounded,
        title: 'No database configured',
        body: 'This build has no Firebase configuration. Build with --dart-define-from-file=.env.',
      );
    }
    // Signed out (here or in another tab): the browser keeps no copy of the plan.
    ref.listen(authStateProvider, (before, now) async {
      final db = ref.read(firestoreProvider);
      if (db == null || !now.hasValue || now.value != null) return;
      final wasIn = before?.value != null;
      await clearLocalCopy(db, stop: wasIn);
      if (wasIn) reloadPage(); // a stopped database cannot start again
    });
    return ref.watch(authStateProvider).when(
      loading: () => const Scaffold(body: Center(child: CircularProgressIndicator(strokeWidth: 2))),
      error: (e, _) => Notice(icon: Icons.error_outline_rounded, title: 'Sign-in failed', body: '$e'),
      data: (user) {
        if (user == null) return SignInPage(auth: auth);
        if (!ownerEmails.contains(user.email) || !user.emailVerified) {
          return Notice(
            icon: Icons.lock_outline_rounded,
            title: 'Not authorised',
            body: '${user.email} cannot use TUCSON.',
            action: TextButton(onPressed: auth.signOut, child: const Text('Sign out')),
          );
        }
        return const PushPresence(onOpenUrl: openPushLink, child: UpdateNotice(child: ScreenPresence(child: Workspace())));
      },
    );
  }
}

class SignInPage extends StatefulWidget {
  const SignInPage({super.key, required this.auth});
  final FirebaseAuth auth;

  @override
  State<SignInPage> createState() => _SignInPageState();
}

class _SignInPageState extends State<SignInPage> {
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => bootDone());
  }

  Future<void> _signIn() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final google = GoogleAuthProvider()..setCustomParameters({'prompt': 'select_account'});
      await widget.auth.signInWithPopup(google);
    } on FirebaseAuthException catch (e) {
      if (e.code != 'popup-closed-by-user' && e.code != 'cancelled-popup-request') {
        setState(() => _error = e.message ?? e.code);
      }
    } catch (e) {
      setState(() => _error = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const TucsonMark(size: 44),
            const SizedBox(height: 18),
            Text('TUCSON', style: TextStyle(fontSize: 22, letterSpacing: 6, fontWeight: FontWeight.w700, color: VaColors.text)),
            const SizedBox(height: 6),
            Text('Plans, schedules and scenarios', style: TextStyle(color: VaColors.muted)),
            const SizedBox(height: 28),
            FilledButton.icon(
              onPressed: _busy ? null : _signIn,
              icon: const Icon(Icons.login_rounded, size: 18),
              label: const Text('Sign in with Google'),
              style: FilledButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 16)),
            ),
            if (_error != null) ...[
              const SizedBox(height: 14),
              SizedBox(width: 360, child: Text(_error!, textAlign: TextAlign.center, style: TextStyle(color: VaColors.danger))),
            ],
          ],
        ),
      ),
    );
  }
}

class Notice extends StatelessWidget {
  const Notice({super.key, required this.icon, required this.title, required this.body, this.action});
  final IconData icon;
  final String title, body;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    WidgetsBinding.instance.addPostFrameCallback((_) => bootDone());
    return Scaffold(
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(icon, size: 36, color: VaColors.muted),
                const SizedBox(height: 14),
                Text(title, style: TextStyle(fontSize: 18, fontWeight: FontWeight.w700, color: VaColors.text)),
                const SizedBox(height: 8),
                Text(body, textAlign: TextAlign.center, style: TextStyle(color: VaColors.muted, height: 1.5)),
                if (action != null) ...[const SizedBox(height: 14), action!],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// TUCSON's mark: two branches leaving one point.
class TucsonMark extends StatelessWidget {
  const TucsonMark({super.key, this.size = 20});
  final double size;

  @override
  Widget build(BuildContext context) => CustomPaint(size: Size.square(size), painter: const _MarkPainter());
}

class _MarkPainter extends CustomPainter {
  const _MarkPainter();

  @override
  void paint(Canvas canvas, Size s) {
    final w = s.width;
    final stroke = Paint()
      ..color = VaColors.accent
      ..style = PaintingStyle.stroke
      ..strokeWidth = w * 0.09
      ..strokeCap = StrokeCap.round;
    final origin = Offset(w * 0.18, w * 0.5);
    canvas.drawPath(Path()
      ..moveTo(origin.dx, origin.dy)
      ..cubicTo(w * 0.5, w * 0.5, w * 0.5, w * 0.2, w * 0.82, w * 0.2), stroke);
    canvas.drawPath(Path()
      ..moveTo(origin.dx, origin.dy)
      ..cubicTo(w * 0.5, w * 0.5, w * 0.5, w * 0.8, w * 0.82, w * 0.8), stroke..color = VaColors.accent.withValues(alpha: 0.45));
    canvas.drawCircle(origin, w * 0.11, Paint()..color = VaColors.accent);
    canvas.drawCircle(Offset(w * 0.82, w * 0.2), w * 0.08, Paint()..color = VaColors.accent);
    canvas.drawCircle(Offset(w * 0.82, w * 0.8), w * 0.08, Paint()..color = VaColors.accent.withValues(alpha: 0.45));
  }

  @override
  bool shouldRepaint(_MarkPainter old) => false;
}
