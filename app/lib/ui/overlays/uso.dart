import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/providers.dart';
import '../actions.dart';
import '../format.dart';
import '../theme.dart';
import 'floating.dart';

/// The Unified Standing Order (O) in a floating panel, as wide as its columns
/// need.
class UsoPanel extends ConsumerWidget {
  const UsoPanel({super.key, required this.onOpen, required this.onClose, required this.maxWidth, this.maxHeight = 600});
  final void Function(String id) onOpen;
  final VoidCallback onClose;
  final double maxWidth, maxHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final columns = ref.watch(usoProvider.select((u) => u.shown.length + (u.pinboard.isEmpty ? 0 : 1) + (u.recurring.isEmpty ? 0 : 1)));
    return PanelFrame(
      key: const ValueKey('uso-panel'),
      title: 'Standing Order', icon: Icons.view_column_outlined, shortcut: 'O', onClose: onClose,
      width: (columns.clamp(1, 20) * (UsoView.columnWidth + 8) + 12).clamp(420.0.clamp(0.0, maxWidth), maxWidth), height: maxHeight,
      actions: const [UsoActions()],
      child: UsoView(onOpen: onOpen),
    );
  }
}

/// Later work too, and the hidden columns.
class UsoActions extends ConsumerWidget {
  const UsoActions({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final uso = ref.watch(usoProvider), all = ref.watch(usoAllProvider);
    final hidden = uso.hidden.toList();
    return Row(mainAxisSize: MainAxisSize.min, children: [
      if (hidden.isNotEmpty)
        PopupMenuButton<String>(
          key: const ValueKey('uso-hidden'),
          tooltip: 'Show a hidden column',
          color: VaColors.panel,
          onSelected: (id) => applyEdit(context, ref, (e) => e.hideThread(uso, id, hidden: false)),
          itemBuilder: (_) => [for (final t in hidden) PopupMenuItem(value: t.id, height: 36, child: Text(t.name, style: TextStyle(fontSize: 13, color: VaColors.text)))],
          child: Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: Text('${hidden.length} hidden', style: TextStyle(fontSize: 12, color: VaColors.muted))),
        ),
      TextButton(
        key: const ValueKey('uso-all'),
        onPressed: () => ref.read(usoAllProvider.notifier).toggle(),
        child: Text(all ? 'Next 3 weeks' : 'Show later', style: const TextStyle(fontSize: 12)),
      ),
    ]);
  }
}

/// What is being dragged: an entry, or a whole column.
sealed class _Drag {
  const _Drag(this.id);
  final String id;
}

class _EntryDrag extends _Drag {
  const _EntryDrag(super.id, this.kind);
  final NodeKind kind;
}

class _ColumnDrag extends _Drag {
  const _ColumnDrag(super.id);
}

/// The threads of work side by side, each with its Deliverables and their
/// Tasks; first the pinboard, last what repeats. What it shows, and what a
/// move means, is `plan_core`'s ([Uso], [OrderEdits]).
class UsoView extends ConsumerStatefulWidget {
  const UsoView({super.key, required this.onOpen, this.phone = false});
  final void Function(String id) onOpen;

  /// A column fills most of the width; entries are dragged after a long press.
  final bool phone;

  static const columnWidth = 290.0;

  @override
  ConsumerState<UsoView> createState() => _UsoViewState();
}

class _UsoViewState extends ConsumerState<UsoView> {
  final _across = ScrollController();

  @override
  void dispose() {
    _across.dispose();
    super.dispose();
  }

  /// Dragging near the side brings the next columns.
  void _nudge(Offset global) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !_across.hasClients) return;
    final x = box.globalToLocal(global).dx;
    final by = x < 36 ? -18.0 : x > box.size.width - 36 ? 18.0 : 0.0;
    if (by != 0) _across.jumpTo((_across.offset + by).clamp(0.0, _across.position.maxScrollExtent));
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(planStreamProvider.select((s) => s.hasValue))) return const ListSkeleton();
    final uso = ref.watch(usoProvider);
    final threads = uso.shown.toList();
    if (uso.isEmpty && threads.isEmpty) {
      return Padding(
        padding: const EdgeInsets.all(16),
        child: Text(uso.hidden.isNotEmpty ? 'Every column is hidden.' : 'Nothing open. Projects, and Tasks of an area, make the columns.', style: TextStyle(fontSize: 13, color: VaColors.muted)),
      );
    }
    void apply(Change c) => ref.read(historyProvider.notifier).apply(c);
    return LayoutBuilder(builder: (context, box) {
      final width = widget.phone ? (box.maxWidth * 0.86).clamp(240.0, 420.0) : UsoView.columnWidth;
      final columns = <Widget>[
        if (uso.pinboard.isNotEmpty) _FixedColumn(key: const ValueKey('uso-column-pins'), title: 'Pinned', icon: Icons.push_pin_outlined, items: uso.pinboard, view: this,
            onOrder: (ids) => apply(ref.read(editsProvider).reorderPins(ids))),
        for (final t in threads) _Column(key: ValueKey('uso-column-${t.id}'), thread: t, uso: uso, view: this),
        if (uso.recurring.isNotEmpty) _FixedColumn(key: const ValueKey('uso-column-recurring'), title: 'Daily and recurring', icon: Icons.repeat_rounded, items: uso.recurring, view: this,
            onOrder: (ids) => apply(ref.read(editsProvider).reorder(ids))),
      ];
      return Scrollbar(
        controller: _across,
        child: ListView.builder(
          key: const ValueKey('uso-columns'),
          controller: _across,
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(8, 0, 4, 10),
          itemCount: columns.length,
          itemBuilder: (_, i) => Padding(padding: const EdgeInsets.only(right: 8), child: SizedBox(width: width, child: columns[i])),
        ),
      );
    });
  }
}

final _box = BoxDecoration(color: VaColors.raised.withValues(alpha: 0.45), borderRadius: BorderRadius.circular(10));

/// The pinboard and the recurring work: one list each, dragged in place.
class _FixedColumn extends StatelessWidget {
  const _FixedColumn({super.key, required this.title, required this.icon, required this.items, required this.onOrder, required this.view});
  final String title;
  final IconData icon;
  final List<UsoItem> items;
  final void Function(List<String>) onOrder;
  final _UsoViewState view;

  @override
  Widget build(BuildContext context) => Container(
    decoration: _box,
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 9, 8, 5),
        child: Row(children: [
          Icon(icon, size: 14, color: VaColors.faint),
          const SizedBox(width: 6),
          Expanded(child: Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: VaColors.muted))),
        ]),
      ),
      Expanded(
        child: ReorderableListView.builder(
          padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
          buildDefaultDragHandles: false,
          itemCount: items.length,
          onReorderItem: (from, to) {
            final ids = [for (final i in items) i.node.id];
            ids.insert(to, ids.removeAt(from));
            onOrder(ids);
          },
          proxyDecorator: (child, _, _) => Material(color: VaColors.raised, borderRadius: BorderRadius.circular(8), child: child),
          itemBuilder: (_, i) => Row(key: ValueKey('uso-fixed-${items[i].node.id}'), children: [
            ReorderableDragStartListener(
              index: i,
              child: Padding(padding: const EdgeInsets.all(4), child: Icon(Icons.drag_indicator_rounded, size: 15, color: VaColors.faint)),
            ),
            Expanded(child: _Card(item: items[i], onOpen: view.widget.onOpen)),
          ]),
        ),
      ),
    ]),
  );
}

/// One thread of work.
class _Column extends ConsumerStatefulWidget {
  const _Column({super.key, required this.thread, required this.uso, required this.view});
  final UsoThread thread;
  final Uso uso;
  final _UsoViewState view;

  @override
  ConsumerState<_Column> createState() => _ColumnState();
}

class _ColumnState extends ConsumerState<_Column> {
  bool _renaming = false;

  UsoThread get t => widget.thread;

  Future<void> _edit(Change Function(PlanEdits e) f) => applyEdit(context, ref, f);

  void _drop(_Drag d, {String? after, String? under}) => _edit((e) => e.moveInOrder(d.id, UsoPlace(t.id, under: under, after: after), now: DateTime.now()));

  Widget _header() {
    final others = [for (final x in widget.uso.shown) if (x.id != t.id) x];
    final at = widget.uso.shown.toList().indexWhere((x) => x.id == t.id);
    final shown = widget.uso.shown.toList();
    PopupMenuItem<VoidCallback> item(String key, String label, IconData icon, VoidCallback run) => PopupMenuItem(
      key: ValueKey('uso-column-$key'), value: run, height: 36,
      child: Row(children: [
        Icon(icon, size: 16, color: VaColors.muted),
        const SizedBox(width: 10),
        Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: VaColors.text))),
      ]),
    );
    if (_renaming) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
        child: TextFormField(
          key: const ValueKey('uso-column-name'),
          autofocus: true,
          initialValue: t.name,
          style: TextStyle(fontSize: 13, color: VaColors.text),
          decoration: const InputDecoration(isDense: true, hintText: 'Empty: its own name'),
          onTapOutside: (_) => setState(() => _renaming = false),
          onFieldSubmitted: (v) {
            setState(() => _renaming = false);
            if (v.trim() != t.name) _edit((e) => e.renameThread(widget.uso, t.id, v));
          },
        ),
      );
    }
    final p = t.projects.firstOrNull?.priority ?? 0;
    final title = Padding(
      padding: const EdgeInsets.fromLTRB(10, 7, 0, 3),
      child: Row(children: [
        Expanded(
          child: Row(children: [
            Flexible(child: Text(t.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: VaColors.text))),
            if (p > 0) Padding(padding: const EdgeInsets.only(left: 6), child: _Priority(p)),
            const SizedBox(width: 6),
            Text('${t.items.length}', style: TextStyle(fontSize: 12, color: VaColors.faint)),
          ]),
        ),
        PopupMenuButton<VoidCallback>(
          key: ValueKey('uso-column-menu-${t.id}'),
          tooltip: 'Column', color: VaColors.panel, padding: EdgeInsets.zero, iconSize: 17,
          icon: Icon(Icons.more_horiz_rounded, size: 17, color: VaColors.muted),
          onSelected: (run) => run(),
          itemBuilder: (_) => [
            item('rename', 'Rename', Icons.edit_outlined, () => setState(() => _renaming = true)),
            if (t.projects.isNotEmpty) item('open', 'Open the project', Icons.folder_outlined, () => widget.view.widget.onOpen(t.projects.first.id)),
            if (at > 0) item('left', 'Move left', Icons.arrow_back_rounded, () => _edit((e) => e.moveThread(widget.uso, t.id, before: shown[at - 1].id))),
            if (at < shown.length - 1)
              item('right', 'Move right', Icons.arrow_forward_rounded, () => _edit((e) => e.moveThread(widget.uso, t.id, before: at + 2 < shown.length ? shown[at + 2].id : null))),
            item('hide', 'Hide', Icons.visibility_off_outlined, () => _edit((e) => e.hideThread(widget.uso, t.id))),
            if (t.members.length > 1) item('split', 'Take apart', Icons.call_split_rounded, () => _edit((e) => e.splitThread(widget.uso, t.id))),
            for (final x in others) item('merge-${x.id}', 'Merge into ${x.name}', Icons.merge_rounded, () => _edit((e) => e.mergeThreads(widget.uso, t.id, into: x.id))),
          ],
        ),
      ]),
    );
    return _draggable(_ColumnDrag(t.id), t.name, title);
  }

  Widget _draggable(_Drag data, String label, Widget child) {
    final feedback = Material(
      type: MaterialType.transparency,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 260),
        margin: const EdgeInsets.only(left: 12, top: 12),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 7),
        decoration: vaOverlayDecoration(radius: 8),
        child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: VaColors.text)),
      ),
    );
    void update(DragUpdateDetails d) => widget.view._nudge(d.globalPosition);
    final dim = Opacity(opacity: 0.35, child: child);
    return widget.view.widget.phone
        ? LongPressDraggable<_Drag>(data: data, dragAnchorStrategy: pointerDragAnchorStrategy, feedback: feedback, childWhenDragging: dim, onDragUpdate: update, child: child)
        : Draggable<_Drag>(data: data, dragAnchorStrategy: pointerDragAnchorStrategy, feedback: feedback, childWhenDragging: dim, onDragUpdate: update,
            child: MouseRegion(cursor: SystemMouseCursors.grab, child: child));
  }

  Widget _row(UsoItem i, {String? under, String? before, String? next}) => _Slot(
    key: ValueKey('uso-slot-${i.node.id}'),
    // A Task over a Deliverable goes into it.
    into: under == null && i.node.kind == NodeKind.deliverable ? (d) => d is _EntryDrag && d.kind == NodeKind.task : null,
    takes: (d) => d is _EntryDrag && d.id != i.node.id && (under == null || d.kind == NodeKind.task),
    onBefore: (d) => _drop(d, under: under, after: before == d.id ? null : before),
    onAfter: (d) => _drop(d, under: under, after: i.node.id),
    onInto: (d) => _drop(d, under: i.node.id, after: i.tasks.where((t) => t.node.id != d.id).lastOrNull?.node.id),
    child: _draggable(
      _EntryDrag(i.node.id, i.node.kind), i.node.title,
      _Card(item: i, onOpen: widget.view.widget.onOpen, inDeliverable: under != null,
          onUp: before == null ? null : () => _step(i, under, up: true),
          onDown: next == null ? null : () => _step(i, under, up: false),
          columns: [for (final x in widget.uso.shown) if (x.id != t.id) x],
          onColumn: (x) => _edit((e) => e.moveInOrder(i.node.id, UsoPlace(x.id, after: x.items.lastOrNull?.node.id), now: DateTime.now()))),
    ),
  );

  void _step(UsoItem i, String? under, {required bool up}) {
    final list = under == null ? t.items : t.items.firstWhere((x) => x.node.id == under).tasks;
    final at = list.indexWhere((x) => x.node.id == i.node.id);
    final after = up ? (at >= 2 ? list[at - 2].node.id : null) : list[at + 1].node.id;
    _edit((e) => e.moveInOrder(i.node.id, UsoPlace(t.id, under: under, after: after), now: DateTime.now()));
  }

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[
      for (final (n, i) in t.items.indexed) ...[
        _row(i, before: n == 0 ? null : t.items[n - 1].node.id, next: n == t.items.length - 1 ? null : t.items[n + 1].node.id),
        for (final (k, x) in i.tasks.indexed)
          Padding(
            padding: const EdgeInsets.only(left: 14),
            child: _row(x, under: i.node.id, before: k == 0 ? null : i.tasks[k - 1].node.id, next: k == i.tasks.length - 1 ? null : i.tasks[k + 1].node.id),
          ),
      ],
    ];
    // Another column dropped here goes before this one.
    return DragTarget<_Drag>(
      onWillAcceptWithDetails: (d) => d.data is _ColumnDrag && d.data.id != t.id,
      onAcceptWithDetails: (d) => _edit((e) => e.moveThread(widget.uso, d.data.id, before: t.id)),
      builder: (context, over, _) => Container(
        decoration: _box,
        foregroundDecoration: over.isEmpty ? null : BoxDecoration(border: Border(left: BorderSide(color: VaColors.accentText, width: 3))),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _header(),
          Expanded(
            child: CustomScrollView(slivers: [
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                sliver: SliverList.builder(itemCount: rows.length, itemBuilder: (_, i) => rows[i]),
              ),
              // The rest of the column: last.
              SliverFillRemaining(
                hasScrollBody: false,
                child: DragTarget<_Drag>(
                  key: ValueKey('uso-end-${t.id}'),
                  onWillAcceptWithDetails: (d) => d.data is _EntryDrag,
                  onAcceptWithDetails: (d) => _drop(d.data, after: t.items.where((i) => i.node.id != d.data.id).lastOrNull?.node.id),
                  builder: (context, over, _) => Container(
                    constraints: const BoxConstraints(minHeight: 48),
                    alignment: Alignment.topCenter,
                    decoration: over.isEmpty ? null : BoxDecoration(border: Border(top: BorderSide(color: VaColors.accentText, width: 2))),
                    padding: const EdgeInsets.all(12),
                    child: t.items.isEmpty ? Text('Nothing open in the next 3 weeks', style: TextStyle(fontSize: 12, color: VaColors.faint)) : null,
                  ),
                ),
              ),
            ]),
          ),
        ]),
      ),
    );
  }
}

/// A row that takes a drop before it, after it, or into it.
class _Slot extends StatefulWidget {
  const _Slot({super.key, required this.child, required this.takes, required this.onBefore, required this.onAfter, required this.onInto, this.into});
  final Widget child;
  final bool Function(_Drag) takes;
  final bool Function(_Drag)? into;
  final void Function(_Drag) onBefore, onAfter, onInto;

  @override
  State<_Slot> createState() => _SlotState();
}

class _SlotState extends State<_Slot> {
  /// -1 before, 0 into, 1 after; null: nothing over it.
  int? _at;

  int _where(DragTargetDetails<_Drag> d) {
    final box = context.findRenderObject()! as RenderBox;
    final y = box.globalToLocal(d.offset).dy / box.size.height;
    if (widget.into?.call(d.data) ?? false) return y < 0.25 ? -1 : 0;
    return y < 0.5 ? -1 : 1;
  }

  @override
  Widget build(BuildContext context) => DragTarget<_Drag>(
    onWillAcceptWithDetails: (d) => widget.takes(d.data),
    onMove: (d) {
      if (!widget.takes(d.data)) return;
      final at = _where(d);
      if (at != _at) setState(() => _at = at);
    },
    onLeave: (_) => setState(() => _at = null),
    onAcceptWithDetails: (d) {
      final at = _where(d);
      setState(() => _at = null);
      (at < 0 ? widget.onBefore : at > 0 ? widget.onAfter : widget.onInto)(d.data);
    },
    builder: (context, _, _) {
      final line = BorderSide(color: VaColors.accentText, width: 2);
      return DecoratedBox(
        position: DecorationPosition.foreground,
        decoration: switch (_at) {
          null => const BoxDecoration(),
          0 => BoxDecoration(border: Border.fromBorderSide(line), borderRadius: BorderRadius.circular(8)),
          < 0 => BoxDecoration(border: Border(top: line)),
          _ => BoxDecoration(border: Border(bottom: line)),
        },
        child: widget.child,
      );
    },
  );
}

class _Priority extends StatelessWidget {
  const _Priority(this.p);
  final int p;

  @override
  Widget build(BuildContext context) => Text('!' * p, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: p == 3 ? VaColors.danger : VaColors.warning));
}

/// An entry with what matters for its order.
class _Card extends ConsumerWidget {
  const _Card({required this.item, required this.onOpen, this.inDeliverable = false, this.onUp, this.onDown, this.columns = const [], this.onColumn});
  final UsoItem item;
  final void Function(String id) onOpen;
  final bool inDeliverable;
  final VoidCallback? onUp, onDown;
  final List<UsoThread> columns;
  final void Function(UsoThread)? onColumn;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = item.node;
    final data = ref.watch(planProvider);
    final overdue = ref.watch(analysisProvider.select((a) => a.overdue.contains(n.id)));
    final small = TextStyle(fontSize: 12, height: 1.35, color: VaColors.muted);
    final waits = [for (final id in item.after) ?data.nodes[id]?.title];
    final share = item.share;
    final facts = [
      if (share != null) '${share.done}/${share.total} done',
      if (n.estMinutes != null) formatDuration(Duration(minutes: n.estMinutes!)),
      if (n.recurrence != null) n.recurrence!,
    ];
    final edits = ref.read(editsProvider);
    PopupMenuItem<VoidCallback> act(String key, String label, IconData icon, VoidCallback run) => PopupMenuItem(
      key: ValueKey('uso-$key-${n.id}'), value: run, height: 36,
      child: Row(children: [
        Icon(icon, size: 16, color: VaColors.muted),
        const SizedBox(width: 10),
        Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: VaColors.text))),
      ]),
    );
    return InkWell(
      key: ValueKey('uso-${n.id}'),
      onTap: () => onOpen(n.id),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: EdgeInsets.fromLTRB(6, inDeliverable ? 3 : 7, 0, inDeliverable ? 3 : 5),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Tooltip(message: item.blocked ? 'Blocked' : n.label, child: Icon(item.blocked ? Icons.lock_outline_rounded : workIcon(n), size: 15, color: item.blocked ? VaColors.warning : workHue(n))),
          ),
          const SizedBox(width: 7),
          Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text.rich(TextSpan(children: [
                TextSpan(text: n.title),
                if (n.priority > 0) TextSpan(text: '  ${'!' * n.priority}', style: TextStyle(fontWeight: FontWeight.w800, color: n.priority == 3 ? VaColors.danger : VaColors.warning)),
              ]), maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, height: 1.3, fontWeight: inDeliverable ? FontWeight.w400 : FontWeight.w600, color: VaColors.text)),
              if (waits.isNotEmpty) Text('waits for ${waits.join(', ')}', maxLines: 1, overflow: TextOverflow.ellipsis, style: small.copyWith(color: VaColors.warning)),
              if (facts.isNotEmpty || n.dueAt != null)
                Text.rich(TextSpan(children: [
                  if (n.dueAt != null) TextSpan(text: 'due ${formatDay(n.dueAt!.toLocal())}${facts.isEmpty ? '' : ' · '}', style: TextStyle(color: overdue ? VaColors.danger : null)),
                  TextSpan(text: facts.join(' · ')),
                ]), maxLines: 1, overflow: TextOverflow.ellipsis, style: small),
              if (share != null && !inDeliverable)
                Padding(
                  padding: const EdgeInsets.only(top: 4, right: 8),
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(2),
                    child: LinearProgressIndicator(value: share.done / share.total, minHeight: 3, color: VaColors.success, backgroundColor: VaColors.border),
                  ),
                ),
            ]),
          ),
          if (n.soc != null)
            IconButton(
              key: ValueKey('uso-soc-${n.id}'), tooltip: 'Its text in SOC', visualDensity: VisualDensity.compact, iconSize: 15,
              icon: Icon(Icons.article_outlined, color: VaColors.muted), onPressed: () => openSoc(n.soc!),
            ),
          SizedBox(
            width: 26,
            child: PopupMenuButton<VoidCallback>(
              key: ValueKey('uso-more-${n.id}'), tooltip: 'More', padding: EdgeInsets.zero, iconSize: 16, color: VaColors.panel,
              icon: Icon(Icons.more_vert_rounded, size: 16, color: VaColors.faint),
              onSelected: (run) => run(),
              itemBuilder: (_) => [
                if (onUp != null) act('up', 'Move up', Icons.arrow_upward_rounded, onUp!),
                if (onDown != null) act('down', 'Move down', Icons.arrow_downward_rounded, onDown!),
                act('pin', n.pin != null ? 'Unpin' : 'Pin', Icons.push_pin_outlined, () => ref.read(historyProvider.notifier).apply(n.pin != null ? edits.unpin([n.id]) : edits.pin([n.id]))),
                for (final c in columns) act('to-${c.id}', 'Move to ${c.name}', Icons.arrow_forward_rounded, () => onColumn!(c)),
              ],
            ),
          ),
        ]),
      ),
    );
  }
}
