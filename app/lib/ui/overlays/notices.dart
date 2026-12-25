import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/agent_updates.dart';
import '../../data/proposals.dart';
import '../../data/providers.dart';
import '../actions.dart';
import '../format.dart';
import '../notifications.dart';
import '../theme.dart';
import 'floating.dart';
import 'today.dart';

/// Notifications (B) in a floating panel.
class NoticesPanel extends StatelessWidget {
  const NoticesPanel({super.key, required this.view, required this.onClose, this.maxHeight = 600});
  final NoticesView view;
  final VoidCallback onClose;
  final double maxHeight;

  @override
  Widget build(BuildContext context) => PanelFrame(
    key: const ValueKey('notifications-panel'),
    title: 'Notifications', icon: Icons.notifications_none_rounded, shortcut: 'B', onClose: onClose, width: 400, maxHeight: maxHeight,
    child: view,
  );
}

/// What waits for the operator: what agents left about the plan, proposals,
/// Sessions that failed or are late, and how the plan's own services do.
/// Nothing here pushes; only reminders he set do, and those are set from here.
class NoticesView extends ConsumerWidget {
  const NoticesView({super.key, required this.onOpen, required this.onProposal, required this.onNext, required this.onDecisions, required this.onChanges});
  final void Function(String id) onOpen;
  final void Function(Proposal) onProposal;
  final VoidCallback onNext, onDecisions, onChanges;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(planStreamProvider.select((s) => s.hasValue))) return const ListSkeleton();
    final data = ref.watch(planProvider), now = ref.watch(nowProvider), a = ref.watch(analysisProvider);
    final updates = ref.watch(agentUpdatesProvider);
    final proposals = [for (final p in ref.watch(proposalsProvider).value ?? const <Proposal>[]) if (p.waiting) p];
    final late = ref.watch(todayProvider).late, failed = ref.watch(failedSessionsProvider);
    final since = now.subtract(const Duration(hours: 24));
    final changes = (ref.watch(agentChangesProvider).value ?? const <AgentChange>[]).where((c) => c.revertedAt == null && c.at.isAfter(since)).length;
    final small = TextStyle(fontSize: 12, color: VaColors.muted);
    Widget line(String key, IconData icon, String text, VoidCallback? onTap, {Color? color}) => InkWell(
      key: ValueKey('notice-$key'), onTap: onTap, borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 7, 6, 7),
        child: Row(children: [
          Icon(icon, size: 15, color: color ?? VaColors.muted),
          const SizedBox(width: 8),
          Expanded(child: Text(text, style: TextStyle(fontSize: 13, color: color ?? VaColors.text))),
          if (onTap != null) Icon(Icons.chevron_right_rounded, size: 16, color: VaColors.faint),
        ]),
      ),
    );
    final quiet = (updates.value?.isEmpty ?? true) && !updates.hasError && proposals.isEmpty && late.isEmpty && failed.isEmpty;
    return ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(10, 0, 10, 14), children: [
      if (quiet && !updates.isLoading) Padding(padding: const EdgeInsets.fromLTRB(6, 4, 6, 8), child: Text('Nothing waits for you.', style: TextStyle(fontSize: 13, color: VaColors.muted))),
      if (updates.hasError) line('updates-error', Icons.cloud_off_rounded, 'What agents left cannot be read: no connection.', null, color: VaColors.danger),
      if (proposals.isNotEmpty) ...[
        SectionTitle('Proposals waiting', count: proposals.length),
        for (final p in proposals)
          InkWell(
            key: ValueKey('notice-proposal-${p.id}'),
            onTap: p.isOpen ? () => onProposal(p) : null,
            borderRadius: BorderRadius.circular(8),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(6, 5, 6, 5),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(p.summary, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: VaColors.text)),
                Text('${p.items.length} change${p.items.length == 1 ? '' : 's'} · ${formatAgo(p.createdAt.toLocal(), now: now)}${p.isOpen ? '' : ' · answered in the Console'}', style: small),
              ]),
            ),
          ),
      ],
      if (failed.isNotEmpty) ...[
        SectionTitle('Failed or blocked', count: failed.length),
        for (final n in failed) SessionRow(key: ValueKey('notice-failed-${n.id}'), node: n, onOpen: onOpen),
      ],
      if (late.isNotEmpty) ...[
        SectionTitle('Over, without an outcome', count: late.length),
        for (final n in late) SessionRow(key: ValueKey('notice-late-${n.id}'), node: n, onOpen: onOpen),
      ],
      if (updates.value case final list? when list.isNotEmpty) ...[
        SectionTitle('Left for you', count: list.length),
        for (final u in list) _Update(key: ValueKey('notice-update-${u.id}'), update: u, data: data, now: now, onOpen: onOpen),
      ],
      const SectionTitle('The plan'),
      if (a.overdue.isNotEmpty) line('overdue', Icons.schedule_rounded, '${a.overdue.length} overdue', onNext, color: VaColors.danger),
      if (a.openDecisions.isNotEmpty) line('decisions', Icons.call_split_rounded, '${a.openDecisions.length} open decision${a.openDecisions.length == 1 ? '' : 's'}', onDecisions),
      line('changes', Icons.auto_awesome_rounded, changes == 0 ? 'TUCSON changed nothing in the last day' : 'TUCSON made $changes change${changes == 1 ? '' : 's'} in the last day', onChanges),
      _Calendar(line: line),
      line('settings', Icons.notifications_active_outlined, 'Reminders and push', () => showTucsonSettings(context)),
    ]);
  }
}

/// How fresh the copy of Google Calendar is.
class _Calendar extends ConsumerWidget {
  const _Calendar({required this.line});
  final Widget Function(String key, IconData icon, String text, VoidCallback? onTap, {Color? color}) line;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sync = ref.watch(calendarSyncProvider).value;
    if (sync == null) return line('calendar', Icons.calendar_month_rounded, 'Google Calendar: never read yet', null);
    if (sync['error'] case final e?) return line('calendar', Icons.calendar_month_rounded, 'Google Calendar cannot be read: $e', null, color: VaColors.danger);
    final at = sync['at'];
    if (at is! DateTime) return line('calendar', Icons.calendar_month_rounded, 'Google Calendar: never read yet', null);
    final ago = formatAgo(at, now: ref.watch(nowProvider));
    final stale = ref.watch(nowProvider).difference(at) > const Duration(minutes: 30);
    return line('calendar', Icons.calendar_month_rounded, 'Google Calendar read ${ago == 'now' ? 'just now' : '$ago ago'}', null, color: stale ? VaColors.warning : null);
  }
}

class _Update extends ConsumerWidget {
  const _Update({super.key, required this.update, required this.data, required this.now, required this.onOpen});
  final AgentUpdate update;
  final PlanData data;
  final DateTime now;
  final void Function(String id) onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final small = TextStyle(fontSize: 12, color: VaColors.muted);
    return Padding(
      padding: const EdgeInsets.fromLTRB(6, 5, 0, 5),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('${update.from}${update.question ? ' asks' : ''} · ${formatAgo(update.createdAt.toLocal(), now: now)}', style: small.copyWith(color: update.question ? VaColors.accentText : null, fontWeight: FontWeight.w600)),
            Text(update.text, style: TextStyle(fontSize: 13, height: 1.35, color: VaColors.text)),
            Wrap(spacing: 10, children: [
              for (final r in update.about)
                if (r.startsWith('tucson:') && data.nodes[r.substring(7).split('.').first] != null)
                  InkWell(onTap: () => onOpen(r.substring(7).split('.').first), child: Text(data.nodes[r.substring(7).split('.').first]!.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: small.copyWith(color: VaColors.accentText)))
                else if (r.startsWith('soc:'))
                  InkWell(onTap: () => openSoc(r), child: Text('Text in SOC', style: small.copyWith(color: VaColors.accentText))),
            ]),
          ]),
        ),
        IconButton(
          key: ValueKey('update-done-${update.id}'), tooltip: 'Dealt with', visualDensity: VisualDensity.compact, iconSize: 17,
          icon: Icon(Icons.check_rounded, color: VaColors.muted),
          onPressed: () async {
            final messenger = ScaffoldMessenger.maybeOf(context);
            try {
              await closeAgentUpdate(ref.read(firestoreProvider)!, update.id);
            } catch (e) {
              messenger?.showSnackBar(SnackBar(content: Text('Not saved: $e')));
            }
          },
        ),
      ]),
    );
  }
}
