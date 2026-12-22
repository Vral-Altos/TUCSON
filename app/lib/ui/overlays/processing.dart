import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/providers.dart';
import '../format.dart';
import '../theme.dart';
import 'floating.dart';

/// The Processing list (Q): objects to schedule, break down further or decide
/// about. A row selects its node; ✓ takes it off the list.
class ProcessingPanel extends ConsumerWidget {
  const ProcessingPanel({super.key, required this.onFocusNode, required this.onClose, this.width = 340, this.maxHeight = 600});
  final void Function(String) onFocusNode;
  final VoidCallback onClose;
  final double width;
  final double maxHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final count = ref.watch(openProcessingProvider).length;
    return Container(
      key: const ValueKey('processing-panel'),
      width: width,
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: vaOverlayDecoration(radius: 14),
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

/// The items themselves (in the panel, and in a phone's sheet).
class ProcessingList extends ConsumerWidget {
  const ProcessingList({super.key, required this.onFocusNode});
  final void Function(String) onFocusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final items = ref.watch(openProcessingProvider);
    if (items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(8),
        child: Text('Nothing to process. Unscheduled work comes here, and anything you put here (Q).',
            style: TextStyle(fontSize: 12, color: VaColors.muted)),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final i in items) _Row(key: ValueKey('processing-${i.nodeId}'), item: i, onFocusNode: onFocusNode),
    ]);
  }
}

class _Row extends ConsumerWidget {
  const _Row({super.key, required this.item, required this.onFocusNode});
  final ProcessingItem item;
  final void Function(String) onFocusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = ref.watch(planProvider).nodes[item.nodeId];
    if (n == null) return const SizedBox.shrink();
    final now = ref.watch(nowProvider);
    final meta = [
      item.reason.label,
      if (item.detail.isNotEmpty) item.detail,
      if (item.createdAt != null) formatAgo(item.createdAt!, now: now),
    ];
    return InkWell(
      onTap: () {
        ref.read(selectionProvider.notifier).nodes({n.id});
        onFocusNode(n.id);
      },
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(6, 5, 0, 5),
        child: Row(children: [
          Icon(kindIcon(n.kind), size: 15, color: nodeHue(n)),
          const SizedBox(width: 8),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(n.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: VaColors.text)),
              Text(meta.join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: VaColors.muted)),
            ]),
          ),
          IconButton(
            key: ValueKey('processing-done-${n.id}'),
            tooltip: 'Done: off the list',
            visualDensity: VisualDensity.compact,
            iconSize: 17,
            icon: Icon(Icons.check_rounded, color: VaColors.muted),
            onPressed: () => ref.read(historyProvider.notifier).apply(
              ref.read(editsProvider).updateProcessing([item.copyWith(doneAt: now)], label: 'Processed'),
            ),
          ),
        ]),
      ),
    );
  }
}
