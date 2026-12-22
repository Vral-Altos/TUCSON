import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../data/platform/browser.dart';
import '../data/providers.dart';
import 'theme.dart';

/// Whether a newer build is deployed (tests replace it).
final updateCheckProvider = Provider<Future<bool> Function()>((_) => updateWaiting);

/// Reloads the page (tests replace it).
final reloadProvider = Provider<void Function()>((_) => reloadPage);

/// Keeps an open tab from running old code: it looks for a new build every
/// ten minutes and whenever the tab comes back. A hidden tab with nothing
/// left to save reloads by itself; a visible one offers it.
class UpdateNotice extends ConsumerStatefulWidget {
  const UpdateNotice({super.key, required this.child});
  final Widget child;

  @override
  ConsumerState<UpdateNotice> createState() => _UpdateNoticeState();
}

class _UpdateNoticeState extends ConsumerState<UpdateNotice> {
  late final Timer _timer;
  late final AppLifecycleListener _life;
  bool _waiting = false, _hidden = false;

  @override
  void initState() {
    super.initState();
    _timer = Timer.periodic(const Duration(minutes: 10), (_) => _look());
    _life = AppLifecycleListener(
      onHide: () {
        _hidden = true;
        _reloadIfIdle();
      },
      onShow: () {
        _hidden = false;
        _look();
      },
    );
  }

  @override
  void dispose() {
    _timer.cancel();
    _life.dispose();
    super.dispose();
  }

  Future<void> _look() async {
    if (_waiting) return _reloadIfIdle();
    final found = await ref.read(updateCheckProvider)();
    if (!mounted || !found) return;
    setState(() => _waiting = true);
    _reloadIfIdle();
  }

  void _reloadIfIdle() {
    if (_waiting && _hidden && !ref.read(syncStateProvider).pendingWrites) ref.read(reloadProvider)();
  }

  @override
  Widget build(BuildContext context) => Stack(children: [
    widget.child,
    if (_waiting)
      Align(
        alignment: Alignment.topCenter,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.only(top: 60),
            child: Material(
              color: VaColors.panel,
              elevation: 3,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8), side: BorderSide(color: VaColors.border)),
              child: Padding(
                padding: const EdgeInsets.only(left: 14, right: 4),
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Text('TUCSON was updated', style: TextStyle(fontSize: 13, color: VaColors.text)),
                  const SizedBox(width: 4),
                  TextButton(onPressed: () => ref.read(reloadProvider)(), child: const Text('Reload')),
                ]),
              ),
            ),
          ),
        ),
      ),
  ]);
}
