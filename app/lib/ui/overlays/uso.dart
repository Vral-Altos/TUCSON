import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/providers.dart';
import '../format.dart';
import '../theme.dart';
import 'floating.dart';

/// The Unified Standing Order (O): pinboard, then the threads of work with
/// their Deliverables and Tasks for the next three weeks, then daily and
/// recurring work. Generated from the plan; dragging a row reorders its
/// list (writes `sequence`, or the pin order on the pinboard), undoable.
class UsoPanel extends ConsumerWidget {
  const UsoPanel({super.key, required this.onFocusNode, required this.onClose, this.width = 340, this.maxHeight = 600});
  final void Function(String) onFocusNode;
  final VoidCallback onClose;
  final double width;
  final double maxHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final uso = ref.watch(usoProvider);
    final empty = uso.isEmpty && uso.threads.isEmpty;
    void apply(Change c) => ref.read(historyProvider.notifier).apply(c);
    List<String> moved(List<UsoItem> items, int from, int to) {
      final ids = [for (final i in items) i.node.id];
      final id = ids.removeAt(from);
      ids.insert(to, id); // onReorderItem: [to] is already past the removal
      return ids;
    }

    Widget list(String key, List<UsoItem> items, void Function(List<String>) onOrder) => _UsoList(
      key: ValueKey('uso-list-$key'),
      items: items,
      onFocusNode: onFocusNode,
      onReorder: (from, to) => onOrder(moved(items, from, to)),
    );

    return Container(
      key: const ValueKey('uso-panel'),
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
                Icon(Icons.format_list_numbered_rounded, size: 16, color: VaColors.accentText),
                const SizedBox(width: 8),
                Text('Standing Order', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: VaColors.text)),
                const Spacer(),
                IconButton(
                  tooltip: 'Close (O)',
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
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (empty)
                    Padding(
                      padding: const EdgeInsets.all(8),
                      child: Text('Nothing open. Add projects and tasks, or pin something (right-click → Pin).',
                          style: TextStyle(fontSize: 12, color: VaColors.muted)),
                    ),
                  if (uso.pinboard.isNotEmpty) ...[
                    _Heading('Pinboard', icon: Icons.push_pin_outlined),
                    list('pins', uso.pinboard, (ids) => apply(ref.read(editsProvider).reorderPins(ids))),
                  ],
                  for (final t in uso.threads)
                    if (t.items.isNotEmpty || t.projects.isNotEmpty) ...[
                      _Heading(t.name, priority: t.projects.firstOrNull?.priority ?? 0, onTap: t.projects.isEmpty ? null : () => onFocusNode(t.projects.first.id)),
                      if (t.items.isEmpty)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 0, 8, 4),
                          child: Text('No open work in the next 3 weeks', style: TextStyle(fontSize: 12, color: VaColors.faint)),
                        )
                      else
                        list(t.id, t.items, (ids) => apply(ref.read(editsProvider).reorder(ids))),
                    ],
                  if (uso.recurring.isNotEmpty) ...[
                    _Heading('Daily and recurring', icon: Icons.repeat_rounded),
                    list('recurring', uso.recurring, (ids) => apply(ref.read(editsProvider).reorder(ids))),
                  ],
                ]),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}

class _Heading extends StatelessWidget {
  const _Heading(this.text, {this.icon, this.priority = 0, this.onTap});
  final String text;
  final IconData? icon;
  final int priority;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final style = TextStyle(fontSize: 12, letterSpacing: 0.6, fontWeight: FontWeight.w700, color: VaColors.faint);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(5),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 12, 4, 4),
        child: Row(children: [
          if (icon != null) ...[Icon(icon, size: 13, color: VaColors.faint), const SizedBox(width: 5)],
          Flexible(child: Text(text.toUpperCase(), style: style, overflow: TextOverflow.ellipsis)),
          if (priority > 0) Text('  ${'!' * priority}', style: style.copyWith(color: priority == 3 ? VaColors.danger : VaColors.warning)),
        ]),
      ),
    );
  }
}

class _UsoList extends ConsumerWidget {
  const _UsoList({super.key, required this.items, required this.onFocusNode, required this.onReorder});
  final List<UsoItem> items;
  final void Function(String) onFocusNode;
  final void Function(int from, int to) onReorder;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return ReorderableListView.builder(
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      buildDefaultDragHandles: false,
      itemCount: items.length,
      onReorderItem: onReorder,
      proxyDecorator: (child, _, _) => Material(color: VaColors.raised, borderRadius: BorderRadius.circular(6), child: child),
      itemBuilder: (context, i) => Column(key: ValueKey('uso-${items[i].node.id}'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        _UsoRow(item: items[i], index: i, onFocusNode: onFocusNode),
        // A Deliverable's Tasks, in an order of their own.
        if (items[i].tasks.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(left: 16),
            child: _UsoList(items: items[i].tasks, onFocusNode: onFocusNode, onReorder: (from, to) {
              final ids = [for (final t in items[i].tasks) t.node.id];
              ids.insert(to, ids.removeAt(from));
              ref.read(historyProvider.notifier).apply(ref.read(editsProvider).reorder(ids));
            }),
          ),
      ]),
    );
  }
}

class _UsoRow extends ConsumerWidget {
  const _UsoRow({required this.item, required this.index, required this.onFocusNode});
  final UsoItem item;
  final int index;
  final void Function(String) onFocusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = item.node;
    final data = ref.watch(planProvider);
    final meta = [
      if (n.kind == NodeKind.deliverable) n.label.toLowerCase(),
      if (item.after.isNotEmpty) 'after ${item.after.map((id) => data.nodes[id]?.title ?? '…').join(', ')}',
      if (n.estMinutes != null) formatDuration(Duration(minutes: n.estMinutes!)),
      if (n.context?.block != null) n.context!.block!,
      if (n.recurrence != null) n.recurrence!,
      if (n.dueAt != null) 'due ${formatDay(n.dueAt!)}',
      if (n.isTimed) formatSpan(n.startAt!, n.endAt),
    ];
    final edits = ref.read(editsProvider);
    return InkWell(
      onTap: () {
        ref.read(selectionProvider.notifier).nodes({n.id});
        onFocusNode(n.id);
      },
      borderRadius: BorderRadius.circular(6),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(children: [
          ReorderableDragStartListener(
            index: index,
            child: MouseRegion(
              cursor: SystemMouseCursors.grab,
              child: Padding(padding: const EdgeInsets.all(4), child: Icon(Icons.drag_indicator_rounded, size: 15, color: VaColors.faint)),
            ),
          ),
          Icon(item.blocked ? Icons.lock_outline_rounded : workIcon(n), size: 14, color: item.blocked ? VaColors.warning : workHue(n)),
          const SizedBox(width: 6),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(n.title, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: VaColors.text)),
              if (meta.isNotEmpty)
                Text(meta.join(' · '), maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: VaColors.muted)),
            ]),
          ),
          IconButton(
            key: ValueKey('uso-pin-${n.id}'),
            tooltip: n.pin != null ? 'Unpin' : 'Pin',
            visualDensity: VisualDensity.compact,
            iconSize: 15,
            icon: Icon(n.pin != null ? Icons.push_pin_rounded : Icons.push_pin_outlined, color: n.pin != null ? VaColors.accentText : VaColors.faint),
            onPressed: () => ref.read(historyProvider.notifier).apply(n.pin != null ? edits.unpin([n.id]) : edits.pin([n.id])),
          ),
        ]),
      ),
    );
  }
}
