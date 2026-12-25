import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/agent_updates.dart';
import '../../data/proposals.dart';
import '../../data/providers.dart';
import '../theme.dart';

/// The control bar's entries, in the operator's order (VA 2.0). Nothing else
/// goes on it.
enum BarEntry {
  uso('USO', 'Unified Standing Order', 'O', Icons.view_column_outlined),
  today('Today', 'What is scheduled today', 'J', Icons.today_outlined),
  processing('T-Processing', 'T-Processing: how the work breaks down', 'Q', Icons.account_tree_outlined),
  rollouts('Rollouts', 'Rollouts: other ways the days could go', 'W', Icons.alt_route_rounded),
  contexts('Contexts', 'Contexts: what your time is good for', 'E', Icons.wb_twilight_rounded),
  split('Split', 'Two views side by side', '⌘\\', Icons.vertical_split_outlined),
  chat('Chat', 'Chat with TUCSON', 'C', Icons.forum_outlined),
  notifications('Notifications', 'Notifications', 'B', Icons.notifications_none_rounded);

  const BarEntry(this.label, this.what, this.shortcut, this.icon);
  final String label, what, shortcut;
  final IconData icon;
}

/// How much waits in Notifications.
final noticeCountProvider = Provider<int>((ref) {
  final today = ref.watch(todayProvider);
  return (ref.watch(agentUpdatesProvider).value?.length ?? 0) +
      ref.watch(openProposalsProvider).length +
      today.late.length +
      ref.watch(failedSessionsProvider).length +
      (ref.watch(calendarSyncProvider).value?['error'] == null ? 0 : 1);
});

/// The eight entries: words on a wide screen, icons on a narrower one and a
/// phone ([phone]: the whole width).
class ControlBar extends ConsumerWidget {
  const ControlBar({super.key, required this.onTap, this.open = const {}, this.words = true, this.phone = false});
  final void Function(BarEntry) onTap;
  final Set<BarEntry> open;
  final bool words, phone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final entries = [
      for (final e in BarEntry.values)
        _Entry(
          key: ValueKey('bar-${e.name}'),
          entry: e,
          words: words && !phone,
          phone: phone,
          open: open.contains(e) || e == BarEntry.rollouts && ref.watch(focusedRolloutProvider) != null,
          count: switch (e) {
            BarEntry.processing => ref.watch(processingCountProvider),
            BarEntry.notifications => ref.watch(noticeCountProvider),
            _ => 0,
          },
          over: e == BarEntry.processing && ref.watch(processingHoverProvider),
          onTap: () => onTap(e),
        ),
    ];
    // A card dropped on T-Processing comes off the schedule.
    final row = [
      for (final (i, w) in entries.indexed)
        BarEntry.values[i] == BarEntry.processing ? KeyedSubtree(key: processingDropKeys[1], child: w) : w,
    ];
    if (phone) {
      return Container(
        key: const ValueKey('control-bar'),
        decoration: BoxDecoration(color: VaColors.panel, border: Border(top: BorderSide(color: VaColors.border))),
        child: SafeArea(top: false, child: SizedBox(height: 52, child: Row(children: [for (final w in row) Expanded(child: w)]))),
      );
    }
    return Container(
      key: const ValueKey('control-bar'),
      padding: const EdgeInsets.all(4),
      decoration: vaOverlayDecoration(radius: 12),
      child: Material(type: MaterialType.transparency, child: Row(mainAxisSize: MainAxisSize.min, children: row)),
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry({super.key, required this.entry, required this.words, required this.phone, required this.open, required this.count, required this.over, required this.onTap});
  final BarEntry entry;
  final bool words, phone, open, over;
  final int count;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final color = over ? VaColors.success : open ? VaColors.accentText : VaColors.muted;
    final icon = Icon(entry.icon, size: phone ? 21 : 16, color: color);
    final n = count > 99 ? '99+' : '$count';
    return Tooltip(
      message: phone ? entry.label : '${entry.what} (${entry.shortcut})',
      child: Semantics(
        button: true,
        selected: open,
        label: count > 0 ? '${entry.label}, $count' : entry.label,
        excludeSemantics: true,
        child: InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(8),
          child: Container(
            alignment: phone ? Alignment.center : null,
            padding: phone ? null : const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(color: open && !phone ? VaColors.accentText.withValues(alpha: 0.13) : null, borderRadius: BorderRadius.circular(8)),
            child: words
                ? Row(mainAxisSize: MainAxisSize.min, children: [
                    icon,
                    const SizedBox(width: 6),
                    Text(entry.label, style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: open || over ? color : VaColors.text)),
                    if (count > 0) Padding(padding: const EdgeInsets.only(left: 5), child: Text(n, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: VaColors.accentText))),
                  ])
                : Badge(isLabelVisible: count > 0, label: Text(n), child: icon),
          ),
        ),
      ),
    );
  }
}
