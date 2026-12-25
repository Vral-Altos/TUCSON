import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/providers.dart';
import '../app.dart';
import '../notifications.dart';
import '../theme.dart';

/// The canvas tabs, top left: just the open canvas until hovered, then all of
/// them, a + for a new one, double-click to rename, × to delete.
class CanvasTabs extends ConsumerStatefulWidget {
  const CanvasTabs({super.key, required this.onNew});
  final void Function(CanvasKind kind) onNew;

  @override
  ConsumerState<CanvasTabs> createState() => _CanvasTabsState();
}

class _CanvasTabsState extends ConsumerState<CanvasTabs> {
  bool open = false;
  String? renaming;

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(planProvider);
    final active = ref.watch(activeCanvasProvider);
    final canvases = data.orderedCanvases;
    final current = canvases.where((c) => c.id == active).firstOrNull;
    final shown = open || renaming != null ? canvases : [?current];
    return MouseRegion(
      onEnter: (_) => setState(() => open = true),
      onExit: (_) => setState(() => open = false),
      child: AnimatedSize(
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOutCubic,
        alignment: Alignment.centerLeft,
        child: Container(
          padding: const EdgeInsets.all(4),
          decoration: vaOverlayDecoration(radius: 12),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: TucsonMark(size: 18)),
              for (final c in shown)
                _Tab(
                  canvas: c,
                  active: c.id == active,
                  renaming: renaming == c.id,
                  showClose: open && canvases.length > 1,
                  onTap: () => ref.read(activeCanvasProvider.notifier).open(c.id),
                  onRename: () => setState(() => renaming = c.id),
                  onRenamed: (name) {
                    setState(() => renaming = null);
                    if (name.trim().isNotEmpty && name.trim() != c.name) {
                      ref.read(historyProvider.notifier).apply(
                          ref.read(editsProvider).updateCanvas(c.copyWith(name: name.trim()), label: 'Rename canvas'));
                    }
                  },
                  onClose: () {
                    final rest = canvases.where((x) => x.id != c.id).toList();
                    if (c.id == active && rest.isNotEmpty) ref.read(activeCanvasProvider.notifier).open(rest.first.id);
                    ref.read(historyProvider.notifier).apply(ref.read(editsProvider).deleteCanvas(c.id));
                    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                      content: Text('Deleted canvas "${c.name}". Its nodes stay in the plan.'),
                      action: SnackBarAction(label: 'Undo', onPressed: () => ref.read(historyProvider.notifier).undo()),
                    ));
                  },
                ),
              if (open)
                PopupMenuButton<CanvasKind>(
                  tooltip: 'New canvas',
                  onSelected: widget.onNew,
                  position: PopupMenuPosition.under,
                  itemBuilder: (_) => const [
                    PopupMenuItem(value: CanvasKind.flow, child: _KindRow(Icons.account_tree_outlined, 'Flow canvas', 'Break goals down; link and branch')),
                    PopupMenuItem(value: CanvasKind.timescale, child: _KindRow(Icons.view_timeline_outlined, 'Timescale canvas', 'Place things in time')),
                  ],
                  child: Padding(padding: const EdgeInsets.all(7), child: Icon(Icons.add_rounded, size: 18, color: VaColors.muted)),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _KindRow extends StatelessWidget {
  const _KindRow(this.icon, this.title, this.sub);
  final IconData icon;
  final String title, sub;

  @override
  Widget build(BuildContext context) => Row(children: [
    Icon(icon, size: 18),
    const SizedBox(width: 10),
    Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
      Text(title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
      Text(sub, style: TextStyle(fontSize: 12, color: VaColors.muted)),
    ]),
  ]);
}

class _Tab extends StatefulWidget {
  const _Tab({
    required this.canvas,
    required this.active,
    required this.renaming,
    required this.showClose,
    required this.onTap,
    required this.onRename,
    required this.onRenamed,
    required this.onClose,
  });
  final PlanCanvas canvas;
  final bool active, renaming, showClose;
  final VoidCallback onTap, onRename, onClose;
  final ValueChanged<String> onRenamed;

  @override
  State<_Tab> createState() => _TabState();
}

class _TabState extends State<_Tab> {
  bool hover = false;

  @override
  Widget build(BuildContext context) {
    final c = widget.canvas;
    final icon = c.kind == CanvasKind.flow ? Icons.account_tree_outlined : Icons.view_timeline_outlined;
    return MouseRegion(
      onEnter: (_) => setState(() => hover = true),
      onExit: (_) => setState(() => hover = false),
      cursor: SystemMouseCursors.click,
      child: GestureDetector(
        onTap: widget.onTap,
        onDoubleTap: widget.onRename,
        child: Container(
          margin: const EdgeInsets.symmetric(horizontal: 2),
          padding: const EdgeInsets.fromLTRB(10, 6, 6, 6),
          decoration: BoxDecoration(
            color: widget.active ? VaColors.accentText.withValues(alpha: 0.13) : (hover ? VaColors.border.withValues(alpha: 0.5) : null),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 15, color: widget.active ? VaColors.accentText : VaColors.muted),
            const SizedBox(width: 7),
            if (widget.renaming)
              SizedBox(
                width: 140,
                child: TextField(
                  autofocus: true,
                  controller: TextEditingController(text: c.name)..selection = TextSelection(baseOffset: 0, extentOffset: c.name.length),
                  style: TextStyle(fontSize: 13, color: VaColors.text),
                  decoration: const InputDecoration(contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 4)),
                  onSubmitted: widget.onRenamed,
                  onTapOutside: (_) => widget.onRenamed(c.name),
                ),
              )
            else
              Text(c.name, style: TextStyle(fontSize: 13, fontWeight: widget.active ? FontWeight.w600 : FontWeight.w500, color: widget.active ? VaColors.text : VaColors.muted)),
            SizedBox(
              width: 20,
              child: widget.showClose && hover
                  ? InkWell(
                      onTap: widget.onClose,
                      borderRadius: BorderRadius.circular(5),
                      child: Icon(Icons.close_rounded, size: 14, color: VaColors.muted),
                    )
                  : null,
            ),
          ]),
        ),
      ),
    );
  }
}

/// Bottom left: whether edits are saved, and what needs attention.
class StatusBar extends ConsumerWidget {
  const StatusBar({
    super.key,
    required this.onNext,
    required this.onDecisions,
    required this.onHelp,
    required this.onTucson,
    required this.onChat,
    required this.onUso,
    required this.onProcessing,
    required this.onRollouts,
    required this.onContexts,
    this.chatOpen = false,
    this.onSplit,
    this.split = false,
  });
  final VoidCallback onNext, onDecisions, onHelp, onTucson, onChat, onUso, onProcessing, onRollouts, onContexts;
  final bool chatOpen;

  /// ⌘\: two canvases side by side (or back to one).
  final VoidCallback? onSplit;
  final bool split;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sync = ref.watch(syncStateProvider);
    final a = ref.watch(analysisProvider);
    final loaded = ref.watch(planStreamProvider).hasValue;
    final (Color dot, String text) = sync.error != null
        ? (VaColors.danger, 'Not connected')
        : !loaded
            ? (VaColors.faint, 'Loading…')
            : sync.pendingWrites
                ? (VaColors.warning, 'Saving…')
                : sync.fromCache
                ? (VaColors.faint, 'Updating…')
                : (VaColors.success, 'Saved');
    final style = TextStyle(fontSize: 12, color: VaColors.muted);
    Widget link(String label, Color color, VoidCallback onTap, {Key? key}) => InkWell(
      key: key,
      onTap: onTap,
      borderRadius: BorderRadius.circular(5),
      child: Padding(padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2), child: Text(label, style: style.copyWith(color: color, fontWeight: FontWeight.w600))),
    );
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: vaOverlayDecoration(radius: 10),
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        Tooltip(
          message: sync.error?.toString() ?? '',
          child: Row(children: [
            Container(width: 7, height: 7, decoration: BoxDecoration(color: dot, shape: BoxShape.circle)),
            const SizedBox(width: 6),
            Text(text, style: style),
          ]),
        ),
        ..._calendar(ref, style),
        const CalendarLegend(),
        if (_recentAgentChanges(ref) case final n when n > 0) ...[
          const SizedBox(width: 8),
          link('TUCSON: $n change${n == 1 ? '' : 's'}', VaColors.accentText, onTucson),
        ],
        if (a.overdue.isNotEmpty) ...[const SizedBox(width: 8), link('${a.overdue.length} overdue', VaColors.danger, onNext)],
        if (a.openDecisions.isNotEmpty) ...[const SizedBox(width: 4), link('${a.openDecisions.length} open decision${a.openDecisions.length == 1 ? '' : 's'}', VaColors.warning, onDecisions)],
        const SizedBox(width: 8),
        Tooltip(message: 'Standing Order (O)', child: link('Order', VaColors.muted, onUso)),
        const SizedBox(width: 4),
        Tooltip(
          message: 'Processing: to schedule, break down or decide (Q)',
          child: KeyedSubtree(key: processingDropKeys[1], child: link(
            key: const ValueKey('processing-button'),
            switch (ref.watch(processingCountProvider)) { 0 => 'Processing', final n => 'Processing $n' },
            ref.watch(processingHoverProvider) ? VaColors.success : ref.watch(processingCountProvider) == 0 ? VaColors.muted : VaColors.accentText,
            onProcessing,
          )),
        ),
        const SizedBox(width: 4),
        Tooltip(
          message: 'Rollouts: other ways the days could go, and what each depends on (W)',
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            link(
              key: const ValueKey('rollouts-button'),
              switch (ref.watch(focusedRolloutProvider)) { null => 'Rollouts', final r => 'Rollout: ${r.name.length > 24 ? '${r.name.substring(0, 23)}…' : r.name}' },
              ref.watch(focusedRolloutProvider) == null ? VaColors.muted : VaColors.accentText,
              onRollouts,
            ),
            if (ref.watch(focusedRolloutProvider) != null)
              InkWell(
                key: const ValueKey('rollout-unfocus'),
                onTap: () => ref.read(focusRolloutProvider.notifier).set(null),
                child: Icon(Icons.close_rounded, size: 14, color: VaColors.muted),
              ),
          ]),
        ),
        const SizedBox(width: 4),
        Tooltip(
          message: 'Contexts: what your time is good for, behind the timescale (E)',
          child: link(key: const ValueKey('contexts-button'), 'Contexts', VaColors.muted, onContexts),
        ),
        if (onSplit != null) ...[
          const SizedBox(width: 4),
          Tooltip(message: split ? 'Back to one canvas (⌘\\)' : 'Two canvases side by side (⌘\\)', child: link(split ? 'Unsplit' : 'Split', split ? VaColors.accentText : VaColors.muted, onSplit!)),
        ],
        const SizedBox(width: 4),
        _ChatButton(onTap: onChat, open: chatOpen),
        const SizedBox(width: 4),
        Tooltip(
          message: 'Notifications',
          child: InkWell(
            key: const ValueKey('settings'),
            onTap: () => showTucsonSettings(context),
            borderRadius: BorderRadius.circular(5),
            child: Padding(padding: const EdgeInsets.all(3), child: Icon(Icons.notifications_none_rounded, size: 15, color: VaColors.muted)),
          ),
        ),
        const SizedBox(width: 2),
        link('?', VaColors.muted, onHelp),
      ]),
    );
  }
}

/// The calendars on this timescale, each with its colour: clicking one hides
/// or shows its events here (saved with the canvas). Only on a timescale.
class CalendarLegend extends ConsumerWidget {
  const CalendarLegend({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(planProvider);
    final canvas = data.canvases[ref.watch(activeCanvasProvider)];
    if (canvas == null || canvas.kind != CanvasKind.timescale) return const SizedBox.shrink();
    final counts = <String, int>{};
    for (final n in data.nodes.values) {
      if (n.isFromCalendar && n.calendarId != null) counts[n.calendarId!] = (counts[n.calendarId!] ?? 0) + 1;
    }
    final calendars = [for (final c in ref.watch(calendarsProvider)) if (counts.containsKey(c.id) || c.primary) c];
    if (calendars.isEmpty) return const SizedBox.shrink();
    final hidden = canvas.hiddenCalendars.toSet();
    void toggle(String id) {
      final next = hidden.contains(id) ? (hidden.toSet()..remove(id)) : (hidden.toSet()..add(id));
      final name = calendars.firstWhere((c) => c.id == id).name;
      ref.read(historyProvider.notifier).apply(ref.read(editsProvider).updateCanvas(canvas.copyWith(hiddenCalendars: next.toList()..sort()),
          label: '${hidden.contains(id) ? 'Show' : 'Hide'} $name'));
    }

    final style = TextStyle(fontSize: 12, color: VaColors.muted, fontWeight: FontWeight.w600);
    return Padding(
      padding: const EdgeInsets.only(left: 8),
      child: MenuAnchor(
        style: MenuStyle(backgroundColor: WidgetStatePropertyAll(VaColors.panel)),
        menuChildren: [
          for (final c in calendars)
            MenuItemButton(
              key: ValueKey('legend-${c.id}'),
              closeOnActivate: false,
              onPressed: () => toggle(c.id),
              leadingIcon: Icon(hidden.contains(c.id) ? Icons.circle_outlined : Icons.circle, size: 12,
                  color: calendarColor(c.color) ?? VaColors.faint),
              trailingIcon: Text('${counts[c.id] ?? 0}', style: TextStyle(fontSize: 12, color: VaColors.faint)),
              child: Text(c.name,
                  style: TextStyle(fontSize: 13, color: hidden.contains(c.id) ? VaColors.faint : VaColors.text,
                      decoration: hidden.contains(c.id) ? TextDecoration.lineThrough : null)),
            ),
        ],
        builder: (context, menu, _) => InkWell(
          key: const ValueKey('calendar-legend'),
          onTap: () => menu.isOpen ? menu.close() : menu.open(),
          borderRadius: BorderRadius.circular(5),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
            child: Row(mainAxisSize: MainAxisSize.min, children: [
              for (final c in calendars.where((c) => !hidden.contains(c.id)).take(6))
                Padding(
                  padding: const EdgeInsets.only(right: 3),
                  child: Icon(Icons.circle, size: 8, color: calendarColor(c.color) ?? VaColors.faint),
                ),
              const SizedBox(width: 3),
              Text(hidden.isEmpty ? 'Calendars' : 'Calendars · ${hidden.length} hidden', style: style),
            ]),
          ),
        ),
      ),
    );
  }
}

/// Opens the chat; shows when TUCSON is working on a message.
class _ChatButton extends ConsumerWidget {
  const _ChatButton({required this.onTap, required this.open});
  final VoidCallback onTap;
  final bool open;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Tooltip(
      message: open ? 'Close the chat (Esc)' : 'Chat with TUCSON (C)',
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(6),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 3),
          decoration: BoxDecoration(
            color: open ? VaColors.accentText.withValues(alpha: 0.16) : null,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(Icons.forum_outlined, size: 13, color: VaColors.accentText),
            const SizedBox(width: 5),
            Text('Chat', style: TextStyle(fontSize: 12, color: VaColors.accentText, fontWeight: FontWeight.w600)),
          ]),
        ),
      ),
    );
  }
}

/// TUCSON's edits in the last day that are still in place.
int _recentAgentChanges(WidgetRef ref) {
  final since = DateTime.now().subtract(const Duration(hours: 24));
  return (ref.watch(agentChangesProvider).value ?? const <AgentChange>[])
      .where((c) => c.revertedAt == null && c.at.isAfter(since))
      .length;
}

/// How fresh the calendar mirror is ("Calendar 4m"), or that it failed.
List<Widget> _calendar(WidgetRef ref, TextStyle style) {
  final sync = ref.watch(calendarSyncProvider).value;
  if (sync == null) return const [];
  final at = sync['at'] is DateTime ? sync['at'] as DateTime : null;
  final error = sync['error'] as String?;
  final age = at == null ? null : DateTime.now().difference(at);
  final label = error != null
      ? 'Calendar not synced'
      : age == null
          ? 'Calendar'
          : 'Calendar ${age.inMinutes < 1 ? 'now' : age.inHours < 1 ? '${age.inMinutes}m' : '${age.inHours}h'}';
  final stale = age != null && age > const Duration(minutes: 30);
  return [
    const SizedBox(width: 10),
    Tooltip(
      message: error ?? 'Google Calendar mirrored ${sync['events'] ?? 0} events (every 10 minutes)',
      child: Row(children: [
        Icon(Icons.calendar_month_rounded, size: 13, color: error != null ? VaColors.danger : (stale ? VaColors.warning : VaColors.muted)),
        const SizedBox(width: 4),
        Text(label, style: style.copyWith(color: error != null ? VaColors.danger : (stale ? VaColors.warning : null))),
      ]),
    ),
  ];
}

/// Every shortcut, on ?.
class HelpSheet extends StatelessWidget {
  const HelpSheet({super.key, required this.onClose});
  final VoidCallback onClose;

  static const groups = <(String, List<(String, String)>)>[
    ('Create', [
      ('Double-click / N', 'New node here; type, then ↵'),
      ('Tab', 'New child of the selected node'),
      ('⌘↵', 'New sibling'),
      ('Drag the ● handle', 'Link to a node, or drop on empty canvas for a new one'),
      ('⌘-drag (timescale)', 'Draw a time block'),
      ('Drag on empty time', 'New event over that time, like Google Calendar (touch: long-press, then drag); Esc cancels'),
      ('⇧-drag (timescale)', 'Select what the box touches (adds to the selection)'),
      ('Right-click', 'Add a node of any kind'),
    ]),
    ('Standing Order', [
      ('O', 'Pinboard, projects in order with their next work, other work by area, recurring; drag a row to reorder'),
      ('P', 'Pin the selection to the top of the Standing Order (again: unpin)'),
    ]),
    ('Split view', [
      ('⌘\\', 'Two canvases side by side (stacked in a narrow window); each pane picks its canvas and keeps its own view'),
      ('Click a pane', 'It takes the focus (accent border): shortcuts, the tabs, the inspector and ⌘1…9 follow it'),
      ('Drag the divider', 'Resize the panes; × on a pane closes it'),
    ]),
    ('Panels', [
      ('Drag a panel header', 'Move it anywhere (kept in this browser; stays inside the window)'),
      ('Double-click its grip', 'Back to its dock (⌘K → Dock all panels: every one)'),
    ]),
    ('TUCSON', [
      ('C', 'Chat with TUCSON (it sees the canvas and your selection)'),
      ('⌘K → TUCSON', 'Its edits; ↵ reverts one'),
    ]),
    ('Google Calendar', [
      ('Drag · drag an end', 'Move or resize the event in Google Calendar (⌘Z undoes it there too)'),
      ('Inspector → Calendar', 'Put an Event in a calendar, move it to another, or None (plan only)'),
      ('Rename · ⌫', 'Retitle or delete it in Google Calendar too (⌘Z restores it)'),
      ('Recurring event', 'Asks: this event, this and following, or all; hold ⌘ for this one only'),
    ]),
    ('Quick entry', [
      ('#task #ms #del #feature …', 'Kind (goal, subgoal, strategy, project, milestone, deliverable, feature, deadline, stratagem, task, session, event, decision, note)'),
      ('@fri @14:30 @9-11am', 'When'),
      ('~45m ~2h', 'How long'),
      ('^fri ^21/11', 'Due'),
      ('! !! !!!', 'Priority'),
      ('+work · +none', 'Calendar of an Event (by name; none: plan only)'),
      ('?rain · ?default', 'Rollout (by name; or click one under the editor)'),
    ]),
    ('Edit', [
      ('↵ / F2', 'Rename (tokens work here too)'),
      ('D · A · X', 'Done · active · drop'),
      ('0–3', 'Priority'),
      ('L', 'Link first selected → the others'),
      ('U', 'Unschedule: off the schedule (and Google Calendar), into Processing'),
      ('Q', 'The selection to Processing; nothing selected: the Processing list'),
      ('W', 'Rollouts: other ways the days could go; one in focus shows alone'),
      ('E', 'Contexts: what your time is good for, behind the timescale'),
      ('Y · K (link)', 'Take branch · cycle link kind'),
      ('⌘D · ⌫', 'Duplicate · delete'),
      ('Arrows', 'Nudge (timescale: by the snap step)'),
      ('Drag a grip', "Resize a card (⌘ for free); a bar's ends are its start and end"),
      ('Double-click a grip', "A card back to its kind's size"),
      ('⌘Z · ⌘⇧Z', 'Undo · redo'),
    ]),
    ('Move around', [
      ('Scroll · Space-drag', 'Pan'),
      ('⌘-scroll · pinch', 'Zoom (timescale: stretch time)'),
      ('F · T', 'Fit · today'),
      ('V (timescale)', 'Vertical: time runs down; all-day and longer on the right'),
      ('Drag · ⌘ while dragging', 'Snap to the timescale · move freely'),
      ('⌘K · ⌘J', 'Find · next actions'),
      ('⌘1…9', 'Switch canvas'),
      ('I', 'Show or hide the inspector'),
    ]),
  ];

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: Container(
        width: 760,
        constraints: const BoxConstraints(maxHeight: 600),
        padding: const EdgeInsets.all(22),
        decoration: vaOverlayDecoration(radius: 16),
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Text('Shortcuts', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: VaColors.text)),
              const Spacer(),
              IconButton(onPressed: onClose, icon: Icon(Icons.close_rounded, color: VaColors.muted)),
            ]),
            const SizedBox(height: 8),
            Wrap(
              spacing: 28,
              runSpacing: 18,
              children: [
                for (final (title, rows) in groups)
                  SizedBox(
                    width: 340,
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(title.toUpperCase(), style: TextStyle(fontSize: 12, letterSpacing: 0.9, fontWeight: FontWeight.w700, color: VaColors.accentText)),
                      const SizedBox(height: 8),
                      for (final (keys, what) in rows)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6),
                          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            SizedBox(width: 140, child: Text(keys, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: VaColors.text))),
                            Expanded(child: Text(what, style: TextStyle(fontSize: 12, color: VaColors.muted))),
                          ]),
                        ),
                    ]),
                  ),
              ],
            ),
          ]),
        ),
      ),
    );
  }
}
