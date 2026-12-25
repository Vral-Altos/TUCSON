import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/providers.dart';
import '../format.dart';
import '../theme.dart';
import 'floating.dart';

/// Today (J) in a floating panel.
class TodayPanel extends StatelessWidget {
  const TodayPanel({super.key, required this.onOpen, required this.onClose, this.maxHeight = 600});
  final void Function(String id) onOpen;
  final VoidCallback onClose;
  final double maxHeight;

  @override
  Widget build(BuildContext context) => PanelFrame(
    key: const ValueKey('today-panel'),
    title: 'Today', icon: Icons.today_outlined, shortcut: 'J', onClose: onClose, width: 380, maxHeight: maxHeight,
    child: TodayView(onOpen: onOpen),
  );
}

/// What is scheduled today in order of time, Ironforge's Sessions apart. What
/// counts, and what is now or next, is `plan_core`'s ([Today]).
class TodayView extends ConsumerWidget {
  const TodayView({super.key, required this.onOpen});
  final void Function(String id) onOpen;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(planStreamProvider.select((s) => s.hasValue))) return const ListSkeleton();
    final t = ref.watch(todayProvider), now = ref.watch(nowProvider);
    final late = [for (final n in t.late) if (!t.entries.any((e) => e.node.id == n.id) && !t.agents.any((e) => e.node.id == n.id)) n];
    return ListView(
      shrinkWrap: true,
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 14),
      children: [
        Padding(padding: const EdgeInsets.fromLTRB(6, 2, 6, 6), child: Text('${formatDay(now)} · ${formatTime(now)}', style: TextStyle(fontSize: 12, color: VaColors.muted))),
        if (t.entries.isEmpty)
          Padding(padding: const EdgeInsets.fromLTRB(6, 4, 6, 8), child: Text('Nothing is scheduled for you today.', style: TextStyle(fontSize: 13, color: VaColors.muted))),
        for (final e in t.entries) TodayRow(key: ValueKey('today-${e.node.id}'), entry: e, onOpen: onOpen),
        if (t.agents.isNotEmpty) ...[
          SectionTitle('Ironforge, beside your time', count: t.agents.length),
          for (final e in t.agents) TodayRow(key: ValueKey('today-${e.node.id}'), entry: e, onOpen: onOpen),
        ],
        if (late.isNotEmpty) ...[
          SectionTitle('Earlier, without an outcome', count: late.length),
          for (final n in late) SessionRow(key: ValueKey('today-late-${n.id}'), node: n, onOpen: onOpen),
        ],
      ],
    );
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.count});
  final String text;
  final int? count;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(6, 14, 6, 4),
    child: Text(count == null ? text : '$text  $count', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: VaColors.muted)),
  );
}

class TodayRow extends StatelessWidget {
  const TodayRow({super.key, required this.entry, required this.onOpen});
  final TodayEntry entry;
  final void Function(String id) onOpen;

  @override
  Widget build(BuildContext context) {
    final n = entry.node, phase = entry.phase;
    final now = phase == TodayPhase.now, next = phase == TodayPhase.next, past = phase == TodayPhase.past || n.status.isClosed;
    final due = n.kind == NodeKind.milestone || n.kind == NodeKind.deliverable;
    final time = entry.allDay ? 'all day' : formatTime(entry.start!.toLocal());
    final until = entry.end == null ? null : 'to ${formatTime(entry.end!.toLocal())}';
    return Opacity(
      opacity: past && n.outcome == null && n.kind != NodeKind.session ? 0.55 : 1,
      child: Container(
        key: ValueKey('today-${phase.name}-${n.id}'),
        margin: const EdgeInsets.only(bottom: 2),
        decoration: BoxDecoration(
          color: now ? VaColors.accentText.withValues(alpha: 0.12) : null,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: now ? VaColors.accentText.withValues(alpha: 0.6) : Colors.transparent),
        ),
        child: InkWell(
          onTap: () => onOpen(n.id),
          borderRadius: BorderRadius.circular(8),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(6, 6, 2, 6),
            child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SizedBox(
                width: 58,
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(time, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: now ? VaColors.accentText : VaColors.text)),
                  if (until != null) Text(until, style: TextStyle(fontSize: 12, color: VaColors.muted)),
                ]),
              ),
              Padding(padding: const EdgeInsets.only(top: 2, right: 7), child: Icon(workIcon(n), size: 15, color: nodeHue(n))),
              Expanded(
                child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                  Text(n.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, height: 1.3, color: VaColors.text, decoration: n.status == NodeStatus.done ? TextDecoration.lineThrough : null)),
                  if (due) Text('${n.label} due', style: TextStyle(fontSize: 12, color: VaColors.warning)),
                ]),
              ),
              if (now || next)
                Container(
                  margin: const EdgeInsets.only(top: 1, left: 6),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(color: now ? VaColors.accentText : null, border: Border.all(color: VaColors.accentText), borderRadius: BorderRadius.circular(6)),
                  child: Text(now ? 'Now' : 'Next', style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: now ? VaColors.panel : VaColors.accentText)),
                ),
              if (n.kind == NodeKind.session) OutcomeButton(node: n),
            ]),
          ),
        ),
      ),
    );
  }
}

/// A Session with its time and what came of it.
class SessionRow extends StatelessWidget {
  const SessionRow({super.key, required this.node, required this.onOpen});
  final PlanNode node;
  final void Function(String id) onOpen;

  @override
  Widget build(BuildContext context) {
    final o = node.outcome;
    final text = [if (node.isTimed) formatSpan(node.startAt!.toLocal(), node.endAt?.toLocal()), if (o != null && o.text.isNotEmpty) o.text.replaceAll('\n', ' ')].join(' · ');
    return InkWell(
      onTap: () => onOpen(node.id),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 5, 2, 5),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 2, right: 8), child: Icon(workIcon(node), size: 15, color: workHue(node))),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(node.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: VaColors.text)),
              if (text.isNotEmpty) Text(text, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: VaColors.muted)),
            ]),
          ),
          OutcomeButton(node: node),
        ]),
      ),
    );
  }
}

Color outcomeColor(OutcomeResult r) => switch (r) { OutcomeResult.done => VaColors.success, OutcomeResult.failed => VaColors.danger, _ => VaColors.warning };

/// Says how a Session ended, in two taps.
class OutcomeButton extends ConsumerWidget {
  const OutcomeButton({super.key, required this.node});
  final PlanNode node;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final o = node.outcome;
    void save(OutcomeResult? r) => ref.read(historyProvider.notifier).apply(
      ref.read(editsProvider).setOutcome(node.id, r == null ? null : SessionOutcome(result: r, text: o?.text ?? '', refs: o?.refs ?? const [])));
    return PopupMenuButton<OutcomeResult?>(
      key: ValueKey('outcome-${node.id}'),
      tooltip: 'How it ended', color: VaColors.panel, position: PopupMenuPosition.under,
      onSelected: save,
      itemBuilder: (_) => [
        for (final r in OutcomeResult.values)
          PopupMenuItem(value: r, height: 36, child: Row(children: [
            Icon(Icons.circle, size: 9, color: outcomeColor(r)),
            const SizedBox(width: 10),
            Text(r.label, style: TextStyle(fontSize: 13, color: VaColors.text)),
          ])),
      ],
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Text(o?.result.label ?? 'Outcome', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: o == null ? VaColors.accentText : outcomeColor(o.result))),
      ),
    );
  }
}
