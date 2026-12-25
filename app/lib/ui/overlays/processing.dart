import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/providers.dart';
import '../actions.dart';
import '../format.dart';
import '../theme.dart';
import 'floating.dart';

/// The Processing list (Q): what waits for a time (scheduling's), then what is
/// to be broken down or decided about, and what the audit finds. A row selects its node, drags onto the
/// timescale to schedule it, and offers what TUCSON would do; a card dropped
/// here comes off the schedule.
class ProcessingPanel extends ConsumerWidget {
  const ProcessingPanel({super.key, required this.onFocusNode, required this.onClose, this.width = 380, this.maxHeight = 600});
  final void Function(String) onFocusNode;
  final VoidCallback onClose;
  final double width;
  final double maxHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(processingCountProvider);
    final over = ref.watch(processingHoverProvider);
    return Container(
      key: const ValueKey('processing-panel'),
      width: width,
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: vaOverlayDecoration(radius: 14),
      foregroundDecoration: over ? BoxDecoration(borderRadius: BorderRadius.circular(14), border: Border.all(color: VaColors.accentText, width: 2)) : null,
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Material(
          type: MaterialType.transparency,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            PanelDragArea(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(10, 8, 6, 4),
                child: Row(children: [
                  const PanelGripIcon(),
                  Icon(Icons.inbox_outlined, size: 16, color: VaColors.accentText),
                  const SizedBox(width: 8),
                  Text('Processing', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: VaColors.text)),
                  const SizedBox(width: 6),
                  Text('$count', style: TextStyle(fontSize: 12, color: VaColors.muted)),
                  const Spacer(),
                  IconButton(
                    tooltip: 'Close (Q)',
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close_rounded, size: 17, color: VaColors.muted),
                    onPressed: onClose,
                  ),
                ]),
              ),
            ),
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
                child: ProcessingList(onFocusNode: onFocusNode),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

/// The rows (in the panel, and in a phone's sheet), under a line for each
/// reason.
class ProcessingList extends ConsumerWidget {
  const ProcessingList({super.key, required this.onFocusNode, this.draggable = true});
  final void Function(String) onFocusNode;

  /// Rows can be dragged onto the canvas.
  final bool draggable;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final all = [...ref.watch(waitingProvider), ...ref.watch(processingProvider)];
    if (all.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Text('Nothing to process: everything adds up. Unscheduled work comes here, and anything you put here (Q).',
            style: TextStyle(fontSize: 12, color: VaColors.muted)),
      );
    }
    final groups = <ProcessingReason, List<ProcessingEntry>>{};
    for (final e in all) {
      (groups[e.reason] ??= []).add(e);
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final MapEntry(key: reason, value: entries) in groups.entries) ...[
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 8, 6, 2),
          child: Text('${reason.label}  ${entries.length}', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: VaColors.muted)),
        ),
        for (final e in entries) _Row(key: ValueKey('processing-${e.nodeIds.first}'), entry: e, onFocusNode: onFocusNode, draggable: draggable),
      ],
    ]);
  }
}

class _Row extends ConsumerWidget {
  const _Row({super.key, required this.entry, required this.onFocusNode, required this.draggable});
  final ProcessingEntry entry;
  final void Function(String) onFocusNode;
  final bool draggable;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(planProvider);
    final nodes = [for (final id in entry.nodeIds) ?data.nodes[id]];
    if (nodes.isEmpty) return const SizedBox.shrink();
    final n = nodes.first, several = nodes.length > 1;
    final now = ref.watch(nowProvider);
    final since = entry.item?.createdAt;
    final meta = [
      if (n.startAt != null) formatSpan(n.startAt!.toLocal(), n.endAt?.toLocal()),
      if (entry.detail.isNotEmpty) entry.detail,
      if (since != null) formatAgo(since, now: now),
    ];
    final ids = entry.nodeIds.toSet();
    final sameKind = nodes.every((x) => x.kind == n.kind);
    final history = ref.read(historyProvider.notifier);
    PopupMenuItem<VoidCallback> item(String label, IconData icon, VoidCallback run) => PopupMenuItem(
      value: run,
      height: 36,
      child: Row(children: [
        Icon(icon, size: 16, color: VaColors.muted),
        const SizedBox(width: 10),
        Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: VaColors.text))),
      ]),
    );
    void snooze(DateTime until) => history.apply(ref.read(editsProvider).snooze(entry, until));
    final today = DateTime(now.year, now.month, now.day, 8);
    final row = InkWell(
      onTap: () {
        ref.read(selectionProvider.notifier).nodes(ids);
        onFocusNode(n.id);
      },
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 5, 0, 5),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 2), child: Icon(workIcon(n), size: 15, color: nodeHue(n))),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(several && nodes.any((x) => x.title != n.title) ? '${n.title} and ${nodes.length - 1} more' : n.title,
                  maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: VaColors.text)),
              if (meta.isNotEmpty) Text(meta.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: VaColors.muted)),
              if (entry.suggestion case final s? when s.text.isNotEmpty)
                InkWell(
                  key: ValueKey('processing-accept-${n.id}'),
                  onTap: () => acceptSuggestion(context, ref, entry),
                  borderRadius: BorderRadius.circular(5),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      Icon(s.action == 'breakdown' ? Icons.auto_awesome_rounded : Icons.check_circle_outline_rounded, size: 14, color: VaColors.accentText),
                      const SizedBox(width: 5),
                      Flexible(child: Text(s.text, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: VaColors.accentText))),
                    ]),
                  ),
                ),
            ]),
          ),
          if (entry.reason != ProcessingReason.unscheduled) IconButton(
            key: ValueKey('processing-done-${n.id}'),
            tooltip: entry.finding == null ? 'Done: off the list' : 'Fine as it is: don\'t ask again',
            visualDensity: VisualDensity.compact,
            iconSize: 17,
            icon: Icon(Icons.check_rounded, color: VaColors.muted),
            onPressed: () => entry.reason == ProcessingReason.duplicate ? answerDifferent(ref, entry) : history.apply(ref.read(editsProvider).settle(entry)),
          ),
          PopupMenuButton<VoidCallback>(
            key: ValueKey('processing-more-${n.id}'),
            tooltip: 'More',
            iconSize: 17,
            padding: EdgeInsets.zero,
            color: VaColors.panel,
            icon: Icon(Icons.more_vert_rounded, size: 17, color: VaColors.muted),
            onSelected: (run) => run(),
            itemBuilder: (_) => [
              if (entry.reason == ProcessingReason.duplicate) item('Different things', Icons.call_split_rounded, () => answerDifferent(ref, entry)),
              if (nodes.every((x) => x.kind == NodeKind.event)) ...[
                item('It really is an event', Icons.event_available_outlined, () => history.apply(ref.read(editsProvider).isEvent(entry))),
                for (final k in const [NodeKind.session, NodeKind.task]) item('Make it a ${k.label}…', kindIcon(k), () => convertNodes(context, ref, ids, k)),
              ],
              if (sameKind && Cascade.parentsOf(n.kind).isNotEmpty) item('Move under…', Icons.account_tree_outlined, () => chooseParent(context, ref, ids)),
              item('Hand it to TUCSON', Icons.auto_awesome_rounded, () => askAboutEntry(context, ref, entry)),
              if (entry.reason != ProcessingReason.unscheduled) item('Snooze to tomorrow', Icons.snooze_rounded, () => snooze(today.add(const Duration(days: 1)))),
              if (entry.reason != ProcessingReason.unscheduled) item('Snooze a week', Icons.snooze_rounded, () => snooze(today.add(const Duration(days: 7)))),
            ],
          ),
        ]),
      ),
    );
    if (!draggable || several) return row;
    return Draggable<String>(
      data: n.id,
      dragAnchorStrategy: pointerDragAnchorStrategy,
      feedback: Material(
        type: MaterialType.transparency,
        child: Container(
          constraints: const BoxConstraints(maxWidth: 240),
          margin: const EdgeInsets.only(left: 12, top: 12),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: vaOverlayDecoration(radius: 8),
          child: Text(n.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: VaColors.text)),
        ),
      ),
      childWhenDragging: Opacity(opacity: 0.4, child: row),
      child: row,
    );
  }
}
