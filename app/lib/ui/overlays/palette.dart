import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../actions.dart';
import '../../data/providers.dart';
import '../format.dart';
import '../theme.dart';
import 'floating.dart';

enum PaletteMode { search, next, decisions, tucson }

class PaletteCommand {
  const PaletteCommand(this.label, this.icon, this.run, {this.shortcut});
  final String label;
  final IconData icon;
  final VoidCallback run;
  final String? shortcut;
}

/// ⌘K: find any node (and bring it here), run a command, see what is next
/// or which decisions are open.
class CommandPalette extends ConsumerStatefulWidget {
  const CommandPalette({
    super.key,
    required this.mode,
    required this.commands,
    required this.inView,
    required this.onNode,
    required this.onClose,
  });

  final PaletteMode mode;
  final List<PaletteCommand> commands;

  /// Nodes shown on the open canvas.
  final Set<String> inView;
  final void Function(String nodeId) onNode;
  final VoidCallback onClose;

  @override
  ConsumerState<CommandPalette> createState() => _CommandPaletteState();
}

sealed class _Item {}

class _NodeItem extends _Item {
  _NodeItem(this.node, {this.note});
  final PlanNode node;
  final String? note;
}

class _ChangeItem extends _Item {
  _ChangeItem(this.change);
  final AgentChange change;
}

class _CommandItem extends _Item {
  _CommandItem(this.command);
  final PaletteCommand command;
}

class _CommandPaletteState extends ConsumerState<CommandPalette> {
  final controller = TextEditingController();
  final focus = FocusNode();
  late PaletteMode mode = widget.mode;
  int index = 0;
  bool hideInView = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => focus.requestFocus());
  }

  @override
  void dispose() {
    controller.dispose();
    focus.dispose();
    super.dispose();
  }

  List<_Item> _items() {
    final data = ref.read(planProvider);
    final a = ref.read(analysisProvider);
    final q = controller.text.trim().toLowerCase();
    bool matches(PlanNode n) => q.isEmpty || n.title.toLowerCase().contains(q) || n.kind.name.startsWith(q.replaceFirst('#', ''));
    switch (mode) {
      case PaletteMode.next:
        return [
          for (final n in a.nextActions(data))
            if (matches(n)) _NodeItem(n, note: a.overdue.contains(n.id) ? 'overdue' : (a.contingent.contains(n.id) ? 'contingent' : null)),
        ];
      case PaletteMode.decisions:
        return [
          for (final id in a.openDecisions)
            if (data.nodes[id] case final n? when matches(n)) _NodeItem(n, note: 'open'),
        ];
      case PaletteMode.tucson:
        return [
          for (final c in ref.read(agentChangesProvider).value ?? const <AgentChange>[])
            if (q.isEmpty || c.summary.toLowerCase().contains(q) || c.reason.toLowerCase().contains(q)) _ChangeItem(c),
        ];
      case PaletteMode.search:
        final nodes = data.nodes.values.where((n) => matches(n) && !(hideInView && widget.inView.contains(n.id))).toList()
          ..sort((x, y) {
            // Titles that start with the query first, then open before closed, then recent.
            final sx = q.isNotEmpty && x.title.toLowerCase().startsWith(q) ? 0 : 1;
            final sy = q.isNotEmpty && y.title.toLowerCase().startsWith(q) ? 0 : 1;
            if (sx != sy) return sx - sy;
            final cx = x.status.isClosed ? 1 : 0, cy = y.status.isClosed ? 1 : 0;
            if (cx != cy) return cx - cy;
            return (y.updatedAt ?? DateTime(0)).compareTo(x.updatedAt ?? DateTime(0));
          });
        final commands = widget.commands.where((c) => q.isNotEmpty && c.label.toLowerCase().contains(q));
        return [
          for (final c in q.isEmpty ? <PaletteCommand>[] : commands) _CommandItem(c),
          for (final n in nodes.take(60)) _NodeItem(n),
          if (q.isEmpty) for (final c in widget.commands) _CommandItem(c),
        ];
    }
  }

  Future<void> _revert(AgentChange c) async {
    final messenger = ScaffoldMessenger.maybeOf(context);
    final container = ProviderScope.containerOf(context, listen: false);
    final why = await ref.read(historyProvider.notifier).revertAgentChange(c);
    if (why != null) {
      messenger?.showSnackBar(SnackBar(content: Text(why)));
    } else {
      showUndo(messenger, container, 'Reverted: ${c.summary}');
    }
  }

  void _run(_Item item) {
    if (item is _ChangeItem) {
      // Revert from the list; the palette stays open to show the result.
      if (item.change.revertedAt == null) _revert(item.change);
      return;
    }
    widget.onClose();
    switch (item) {
      case _ChangeItem():
        break;
      case _NodeItem():
        widget.onNode(item.node.id);
      case _CommandItem():
        item.command.run();
    }
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e, List<_Item> items) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.escape) {
      widget.onClose();
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowDown) {
      setState(() => index = items.isEmpty ? 0 : (index + 1) % items.length);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.arrowUp) {
      setState(() => index = items.isEmpty ? 0 : (index - 1 + items.length) % items.length);
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.tab) {
      setState(() {
        final n = PaletteMode.values.length;
        mode = PaletteMode.values[(mode.index + (HardwareKeyboard.instance.isShiftPressed ? n - 1 : 1)) % n];
        index = 0;
      });
      return KeyEventResult.handled;
    }
    if (k == LogicalKeyboardKey.enter && items.isNotEmpty) {
      _run(items[index.clamp(0, items.length - 1)]);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    ref.watch(planProvider);
    final items = _items();
    final a = ref.watch(analysisProvider);
    return Material(
      type: MaterialType.transparency,
      child: Container(
        width: 580,
        constraints: const BoxConstraints(maxHeight: 520),
        decoration: vaOverlayDecoration(radius: 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const PanelGripBar(),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 10, 4),
              child: Row(children: [
                Icon(Icons.search_rounded, size: 19, color: VaColors.muted),
                const SizedBox(width: 8),
                Expanded(
                  child: Focus(
                    onKeyEvent: (n, e) => _onKey(n, e, items),
                    child: TextField(
                      controller: controller,
                      focusNode: focus,
                      onChanged: (_) => setState(() => index = 0),
                      style: TextStyle(fontSize: 15, color: VaColors.text),
                      decoration: InputDecoration(
                        hintText: switch (mode) {
                          PaletteMode.search => 'Find a node, or type a command…',
                          PaletteMode.next => 'Filter next actions…',
                          PaletteMode.decisions => 'Filter open decisions…',
                          PaletteMode.tucson => "Filter TUCSON's changes…",
                        },
                        filled: false,
                        border: InputBorder.none,
                        enabledBorder: InputBorder.none,
                        focusedBorder: InputBorder.none,
                      ),
                    ),
                  ),
                ),
              ]),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
              child: Row(children: [
                _ModeChip('Search', mode == PaletteMode.search, () => setState(() => mode = PaletteMode.search)),
                _ModeChip('Next actions', mode == PaletteMode.next, () => setState(() => mode = PaletteMode.next)),
                _ModeChip('Decisions${a.openDecisions.isEmpty ? '' : ' · ${a.openDecisions.length}'}', mode == PaletteMode.decisions,
                    () => setState(() => mode = PaletteMode.decisions)),
                _ModeChip('TUCSON', mode == PaletteMode.tucson, () => setState(() => mode = PaletteMode.tucson)),
                const Spacer(),
                if (mode == PaletteMode.search)
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () => setState(() => hideInView = !hideInView),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
                      child: Row(children: [
                        Icon(hideInView ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded, size: 15, color: VaColors.muted),
                        const SizedBox(width: 5),
                        Text('Hide results in view', style: TextStyle(fontSize: 12, color: VaColors.muted)),
                      ]),
                    ),
                  ),
              ]),
            ),
            Container(height: 1, color: VaColors.border),
            Flexible(
              child: items.isEmpty
                  ? Padding(
                      padding: const EdgeInsets.all(28),
                      child: Text(
                        switch (mode) {
                          PaletteMode.next => 'Nothing actionable: everything open is blocked, done or off the plan.',
                          PaletteMode.decisions => 'No open decisions.',
                          PaletteMode.tucson => 'TUCSON has not changed the plan.',
                          PaletteMode.search => 'No matches.',
                        },
                        style: TextStyle(color: VaColors.muted),
                      ),
                    )
                  : ListView.builder(
                      shrinkWrap: true,
                      padding: const EdgeInsets.symmetric(vertical: 6),
                      itemCount: items.length,
                      itemBuilder: (context, i) => _Row(
                        item: items[i],
                        selected: i == index,
                        inView: items[i] is _NodeItem && widget.inView.contains((items[i] as _NodeItem).node.id),
                        onTap: () => _run(items[i]),
                        onHover: () => setState(() => index = i),
                      ),
                    ),
            ),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
              decoration: BoxDecoration(border: Border(top: BorderSide(color: VaColors.border))),
              child: Row(children: [
                Text(
                    mode == PaletteMode.tucson
                        ? '↑↓ choose   ↵ revert (⌘Z brings it back)   Tab switch list   Esc close'
                        : '↑↓ choose   ↵ open (brings it here if it is not)   Tab switch list   Esc close',
                    style: TextStyle(fontSize: 12, color: VaColors.faint)),
              ]),
            ),
          ],
        ),
      ),
    );
  }
}

class _ModeChip extends StatelessWidget {
  const _ModeChip(this.label, this.active, this.onTap);
  final String label;
  final bool active;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
        borderRadius: BorderRadius.circular(7),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: active ? VaColors.accentText.withValues(alpha: 0.14) : null,
            borderRadius: BorderRadius.circular(7),
          ),
          child: Text(label, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: active ? VaColors.accentText : VaColors.muted)),
        ),
      ),
    );
  }
}

class _Row extends StatelessWidget {
  const _Row({required this.item, required this.selected, required this.inView, required this.onTap, required this.onHover});
  final _Item item;
  final bool selected, inView;
  final VoidCallback onTap, onHover;

  @override
  Widget build(BuildContext context) {
    final Widget leading, title;
    Widget? trailing;
    switch (item) {
      case _ChangeItem(:final change):
        final reverted = change.revertedAt != null;
        leading = Icon(Icons.auto_awesome_rounded, size: 16, color: reverted ? VaColors.faint : VaColors.accentText);
        title = Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
          Text(change.summary, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 13.5, color: reverted ? VaColors.muted : VaColors.text,
                  decoration: reverted ? TextDecoration.lineThrough : null)),
          if (change.reason.isNotEmpty)
            Text(change.reason, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: VaColors.muted)),
        ]);
        trailing = Text('${_ago(change.at)}${reverted ? ' · reverted' : '   ↵ revert'}', style: TextStyle(fontSize: 12, color: VaColors.faint));
      case _NodeItem(:final node, :final note):
        leading = Icon(kindIcon(node.kind), size: 16, color: nodeHue(node));
        title = Text(node.title.isEmpty ? 'Untitled' : node.title, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 13.5, color: node.status.isClosed ? VaColors.muted : VaColors.text,
                decoration: node.status == NodeStatus.dropped ? TextDecoration.lineThrough : null));
        final bits = [
          ?note,
          if (node.status != NodeStatus.planned) node.status.name,
          if (node.dueAt != null) 'due ${formatDay(node.dueAt!)}',
          if (node.startAt != null) formatSpan(node.startAt!, node.endAt),
          inView ? 'in view' : 'elsewhere',
        ];
        trailing = Text(bits.join(' · '), style: TextStyle(fontSize: 12, color: note == 'overdue' ? VaColors.danger : VaColors.faint));
      case _CommandItem(:final command):
        leading = Icon(command.icon, size: 16, color: VaColors.muted);
        title = Text(command.label, style: TextStyle(fontSize: 13.5, color: VaColors.text));
        if (command.shortcut != null) trailing = Text(command.shortcut!, style: TextStyle(fontSize: 12, color: VaColors.faint));
    }
    return MouseRegion(
      onEnter: (_) => onHover(),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 6),
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
          decoration: BoxDecoration(
            color: selected ? VaColors.accentText.withValues(alpha: 0.13) : null,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(children: [
            leading,
            const SizedBox(width: 10),
            Expanded(child: title),
            if (trailing != null) ...[const SizedBox(width: 10), trailing],
          ]),
        ),
      ),
    );
  }
}

String _ago(DateTime t) {
  final d = DateTime.now().difference(t);
  if (d.inMinutes < 1) return 'just now';
  if (d.inHours < 1) return '${d.inMinutes} min ago';
  if (d.inDays < 1) return '${d.inHours} h ago';
  return '${d.inDays} d ago';
}
