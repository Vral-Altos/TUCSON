import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../data/platform/browser.dart';
import '../data/proposals.dart';
import '../data/providers.dart';
import 'app.dart';
import 'canvas/painters.dart';
import 'actions.dart';
import 'canvas/plan_canvas.dart';
import 'format.dart';
import 'overlays/chat.dart';
import 'overlays/chrome.dart';
import 'overlays/floating.dart';
import 'overlays/inspector.dart';
import 'overlays/palette.dart';
import 'overlays/processing.dart';
import 'overlays/contexts.dart';
import 'overlays/proposals.dart';
import 'overlays/rollouts.dart';
import 'overlays/uso.dart';
import 'notifications.dart';
import 'phone/event_sheet.dart';
import 'phone/phone_edit.dart';
import 'split.dart';
import 'theme.dart';

/// Below this width TUCSON is read-only (a phone).
const phoneBreakpoint = 700.0;

/// The whole app once signed in: one fullscreen canvas and a few overlays.
class Workspace extends ConsumerStatefulWidget {
  const Workspace({super.key});

  @override
  ConsumerState<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends ConsumerState<Workspace> {
  /// Per pane and canvas: "pane/canvasId".
  final _canvasKeys = <String, GlobalKey<PlanCanvasState>>{};
  PaletteMode? _palette;
  bool _help = false;
  bool _seeding = false;
  bool _marked = false;

  /// The focused pane's canvas (the only one without a split).
  PlanCanvasState? get _canvas {
    final id = ref.read(activeCanvasProvider);
    final pane = ref.read(splitProvider)?.focused ?? 0;
    return id == null ? null : _canvasKeys['$pane/$id']?.currentState;
  }

  /// ⌘\: a second pane (another canvas, or this one again), or back to one.
  void _toggleSplit() {
    final split = ref.read(splitProvider.notifier);
    if (ref.read(splitProvider) != null) {
      split.close();
    } else {
      final active = ref.read(activeCanvasProvider);
      final canvases = ref.read(planProvider).orderedCanvases;
      final other = canvases.where((c) => c.id != active).firstOrNull ?? canvases.firstOrNull;
      if (other != null) split.open(other.id);
    }
    setState(() => _palette = null);
  }

  /// A new plan gets a Flow canvas and a Timescale canvas.
  void _seedCanvases(PlanData data) {
    if (_seeding || data.canvases.isNotEmpty) return;
    _seeding = true;
    final repo = ref.read(repositoryProvider);
    if (repo == null) return;
    final edits = ref.read(editsProvider);
    final (a, flowId) = edits.createCanvas('Plan', CanvasKind.flow);
    final (b, _) = edits.createCanvas('Schedule', CanvasKind.timescale);
    repo.apply(Change('Canvases', [...a.writes, ...b.writes.map((w) => DocWrite(w.collection, w.id, after: {...w.after!, 'order': 2.0}))]));
    ref.read(activeCanvasProvider.notifier).open(flowId);
  }

  void _newCanvas(CanvasKind kind) {
    final data = ref.read(planProvider);
    final n = data.canvases.values.where((c) => c.kind == kind).length + 1;
    final (change, id) = ref.read(editsProvider).createCanvas(kind == CanvasKind.flow ? 'Flow $n' : 'Timescale $n', kind);
    ref.read(historyProvider.notifier).apply(change);
    ref.read(activeCanvasProvider.notifier).open(id);
  }

  void _focusNode(String id) {
    final c = _canvas;
    if (c == null) return;
    if (c.layout.value.boxes.containsKey(id)) {
      c.flyTo(id);
    } else {
      c.place(id);
    }
  }

  /// Shows a part of a proposal where it would be (on a Timescale).
  void _showItem(ProposalItem i) {
    final at = i.start ?? i.wasStart!, end = i.start == null ? i.wasEnd : i.end;
    if (_canvas?.isTimescale ?? false) return _canvas!.flyToTime(at, end);
    final timescale = ref.read(planProvider).orderedCanvases.where((c) => c.kind == CanvasKind.timescale).firstOrNull;
    if (timescale == null) return;
    ref.read(activeCanvasProvider.notifier).open(timescale.id);
    WidgetsBinding.instance.addPostFrameCallback((_) => WidgetsBinding.instance.addPostFrameCallback((_) => _canvas?.flyToTime(at, end)));
  }

  bool get _canvasHasFocus {
    final f = _canvas?.focus;
    return f != null && FocusManager.instance.primaryFocus == f;
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_global);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_global);
    super.dispose();
  }

  /// ⌘K, ⌘J and ⌘1…9 work wherever the focus is.
  bool _global(KeyEvent e) {
    if (e is! KeyDownEvent || !mounted || MediaQuery.sizeOf(context).width < phoneBreakpoint) return false;
    if (_help && e.logicalKey == LogicalKeyboardKey.escape) {
      _closeOverlays();
      return true;
    }
    final cmd = HardwareKeyboard.instance.isMetaPressed || HardwareKeyboard.instance.isControlPressed;
    if (!cmd) return false;
    final k = e.logicalKey;
    if (k == LogicalKeyboardKey.keyK) {
      setState(() => _palette = _palette == null ? PaletteMode.search : null);
      return true;
    }
    if (k == LogicalKeyboardKey.keyJ) {
      setState(() => _palette = PaletteMode.next);
      return true;
    }
    if (k == LogicalKeyboardKey.backslash) {
      _toggleSplit();
      return true;
    }
    const digits = [
      LogicalKeyboardKey.digit1, LogicalKeyboardKey.digit2, LogicalKeyboardKey.digit3,
      LogicalKeyboardKey.digit4, LogicalKeyboardKey.digit5, LogicalKeyboardKey.digit6,
      LogicalKeyboardKey.digit7, LogicalKeyboardKey.digit8, LogicalKeyboardKey.digit9,
    ];
    final i = digits.indexOf(k);
    final canvases = ref.read(planProvider).orderedCanvases;
    if (i >= 0 && i < canvases.length) {
      setState(() => _palette = null);
      ref.read(activeCanvasProvider.notifier).open(canvases[i].id);
      return true;
    }
    return false;
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    if (!_canvasHasFocus) return KeyEventResult.ignored;
    if (e.character == '?') {
      setState(() => _help = !_help);
      return KeyEventResult.handled;
    }
    if (e.character == 'c' || e.character == 'C') {
      _openChat();
      return KeyEventResult.handled;
    }
    if (e.character == 'o' || e.character == 'O') {
      ref.read(usoOpenProvider.notifier).toggle();
      return KeyEventResult.handled;
    }
    if (e.character == 'q' || e.character == 'Q') {
      ref.read(processingOpenProvider.notifier).toggle();
      return KeyEventResult.handled;
    }
    if (e.character == 'w' || e.character == 'W') {
      ref.read(rolloutsOpenProvider.notifier).toggle();
      return KeyEventResult.handled;
    }
    if (e.character == 'e' || e.character == 'E') {
      ref.read(contextsOpenProvider.notifier).toggle();
      return KeyEventResult.handled;
    }
    if (e.character == 'i' || e.character == 'I') {
      ref.read(inspectorOpenProvider.notifier).toggle();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  void _openChat() {
    setState(() => _palette = null);
    if (ref.read(chatOpenProvider)) {
      _chatKey.currentState?.focusInput();
    } else {
      ref.read(chatOpenProvider.notifier).set(true);
    }
  }

  void _closeChat() {
    ref.read(chatOpenProvider.notifier).set(false);
    _canvas?.focus.requestFocus();
  }

  final _chatKey = GlobalKey<ChatPanelState>();

  List<PaletteCommand> _commands() {
    final auth = ref.read(firebaseAuthProvider);
    return [
      PaletteCommand('Next actions', Icons.bolt_rounded, () => setState(() => _palette = PaletteMode.next), shortcut: '⌘J'),
      PaletteCommand('Chat with TUCSON', Icons.forum_outlined, _openChat, shortcut: 'C'),
      PaletteCommand('Standing Order', Icons.format_list_numbered_rounded, () => ref.read(usoOpenProvider.notifier).toggle(), shortcut: 'O'),
      PaletteCommand('Processing list', Icons.inbox_outlined, () => ref.read(processingOpenProvider.notifier).toggle(), shortcut: 'Q'),
      PaletteCommand('Contexts', Icons.wb_twilight_rounded, () => ref.read(contextsOpenProvider.notifier).toggle(), shortcut: 'E'),
      PaletteCommand('Rollouts', Icons.alt_route_rounded, () => ref.read(rolloutsOpenProvider.notifier).toggle(), shortcut: 'W'),
      PaletteCommand("TUCSON's changes", Icons.auto_awesome_rounded, () => setState(() => _palette = PaletteMode.tucson)),
      PaletteCommand('New node here', Icons.add_rounded, () => _canvas?.quickCreate(), shortcut: 'N'),
      PaletteCommand('New Flow canvas', Icons.account_tree_outlined, () => _newCanvas(CanvasKind.flow)),
      PaletteCommand('New Timescale canvas', Icons.view_timeline_outlined, () => _newCanvas(CanvasKind.timescale)),
      PaletteCommand('Zoom to fit', Icons.fit_screen_outlined, () => _canvas?.fit(), shortcut: 'F'),
      PaletteCommand('Go to today', Icons.today_outlined, () => _canvas?.goToday(), shortcut: 'T'),
      PaletteCommand('Vertical / horizontal timescale', Icons.view_agenda_outlined, () => _canvas?.toggleVertical(), shortcut: 'V'),
      PaletteCommand(ref.read(splitProvider) == null ? 'Split view: two canvases' : 'Close the split', Icons.vertical_split_outlined, _toggleSplit, shortcut: '⌘\\'),
      PaletteCommand('Show or hide the inspector', Icons.view_sidebar_outlined, () => ref.read(inspectorOpenProvider.notifier).toggle(), shortcut: 'I'),
      PaletteCommand('Keyboard shortcuts', Icons.keyboard_outlined, () => setState(() => _help = true), shortcut: '?'),
      PaletteCommand('Dock all panels', Icons.dashboard_outlined, () => resetPanels(const ['uso', 'processing', 'rollouts', 'contexts', 'proposal', 'away', 'chat', 'inspector', 'palette'])),
      if (auth != null) PaletteCommand('Sign out', Icons.logout_rounded, auth.signOut),
    ];
  }

  void _closeOverlays() {
    setState(() {
      _palette = null;
      _help = false;
    });
    _canvas?.focus.requestFocus();
  }

  @override
  Widget build(BuildContext context) {
    final stream = ref.watch(planStreamProvider);
    final data = ref.watch(planProvider);
    ref.listen(historyProvider.select((h) => h.error), (_, error) {
      if (error == null) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(error is CascadeError ? error.message : 'Not saved: $error')));
      ref.read(historyProvider.notifier).clearError();
    });

    if (ref.watch(processingLinkProvider) && MediaQuery.sizeOf(context).width >= phoneBreakpoint) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ref.read(processingOpenProvider.notifier).set(true);
        ref.read(processingLinkProvider.notifier).set(false);
      });
    }

    if (stream.hasError) {
      return Notice(icon: Icons.cloud_off_rounded, title: 'No connection to the plan', body: '${stream.error}');
    }
    if (!stream.hasValue) return const Scaffold(body: Center(child: CircularProgressIndicator(strokeWidth: 2)));
    if (data.canvases.isEmpty) {
      // Only a plan the server says is empty is new (offline it just isn't here).
      if (!ref.watch(syncStateProvider).fromCache) WidgetsBinding.instance.addPostFrameCallback((_) => _seedCanvases(data));
      return const Scaffold(body: Center(child: CircularProgressIndicator(strokeWidth: 2)));
    }
    if (!_marked) {
      _marked = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        perfMark('tucson-usable');
        bootDone();
      });
    }
    var activeId = ref.watch(activeCanvasProvider);
    if (activeId == null || !data.canvases.containsKey(activeId)) {
      activeId = data.orderedCanvases.first.id;
      WidgetsBinding.instance.addPostFrameCallback((_) => ref.read(activeCanvasProvider.notifier).open(activeId!));
    }
    final canvas = data.canvases[activeId]!;
    final split = ref.watch(splitProvider);
    final other = split == null ? null : data.canvases[split.other];
    if (split != null && other == null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => ref.read(splitProvider.notifier).close()); // its canvas is gone
    }

    return LayoutBuilder(builder: (context, constraints) {
      if (constraints.maxWidth < phoneBreakpoint) return PhoneWorkspace(canvas: canvas);
      final sel = ref.watch(selectionProvider);
      final inspectorOpen = ref.watch(inspectorOpenProvider) && !ref.watch(editingProvider);
      final chatOpen = ref.watch(chatOpenProvider);
      final usoOpen = ref.watch(usoOpenProvider);
      final processingOpen = ref.watch(processingOpenProvider);
      final rolloutsOpen = ref.watch(rolloutsOpenProvider);
      final contextsOpen = ref.watch(contextsOpenProvider);
      // Beside a vertical timescale's hours, not over them.
      final left = canvas.kind == CanvasKind.timescale && canvas.vertical ? VaTimeAxis.gutterWidth + 10 : 12.0;
      const chatWidth = 400.0;
      final top = canvas.kind == CanvasKind.timescale ? RulerPainter.height + 10 : 12.0;
      return Scaffold(
        body: Focus(
          onKeyEvent: _onKey,
          child: Stack(
            children: [
              Positioned.fill(child: _panes(canvas, other == null ? null : split, other, constraints)),
              Positioned(
                left: 12,
                bottom: 12,
                child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                  CanvasTabs(onNew: _newCanvas),
                  const SizedBox(width: 8),
                  StatusBar(
                    onNext: () => setState(() => _palette = PaletteMode.next),
                    onDecisions: () => setState(() => _palette = PaletteMode.decisions),
                    onHelp: () => setState(() => _help = true),
                    onTucson: () => setState(() => _palette = PaletteMode.tucson),
                    onChat: chatOpen ? _closeChat : _openChat,
                    chatOpen: chatOpen,
                    onUso: () => ref.read(usoOpenProvider.notifier).toggle(),
                    onProcessing: () => ref.read(processingOpenProvider.notifier).toggle(),
                    onRollouts: () => ref.read(rolloutsOpenProvider.notifier).toggle(),
                    onContexts: () => ref.read(contextsOpenProvider.notifier).toggle(),
                    onSplit: _toggleSplit,
                    split: split != null,
                  ),
                ]),
              ),
              // Floating panels: each can be dragged by its header (kept per
              // panel); double-click its grip to dock it again.
              if (usoOpen)
                Positioned.fill(
                  child: FloatingPanel(
                    id: 'uso',
                    dock: (w, p) => Offset(left, top),
                    child: UsoPanel(
                      onFocusNode: _focusNode,
                      onClose: () => ref.read(usoOpenProvider.notifier).set(false),
                      maxHeight: (constraints.maxHeight - top - 70).clamp(200, 900),
                    ),
                  ),
                ),
              if (processingOpen)
                Positioned.fill(
                  child: FloatingPanel(
                    id: 'processing',
                    dock: (w, p) => Offset(left + (usoOpen ? 350 : 0), top),
                    child: ProcessingPanel(
                      key: processingDropKeys[0],
                      onFocusNode: _focusNode,
                      onClose: () => ref.read(processingOpenProvider.notifier).set(false),
                      maxHeight: (constraints.maxHeight - top - 70).clamp(200, 900),
                    ),
                  ),
                ),
              if (rolloutsOpen)
                Positioned.fill(
                  child: FloatingPanel(
                    id: 'rollouts',
                    dock: (w, p) => Offset(left + (usoOpen ? 350 : 0) + (processingOpen ? 390 : 0), top),
                    child: RolloutsPanel(
                      onFocusNode: _focusNode,
                      onClose: () => ref.read(rolloutsOpenProvider.notifier).set(false),
                      maxHeight: (constraints.maxHeight - top - 70).clamp(200, 900),
                    ),
                  ),
                ),
              if (contextsOpen)
                Positioned.fill(
                  child: FloatingPanel(
                    id: 'contexts',
                    dock: (w, p) => Offset(left + (usoOpen ? 350 : 0) + (processingOpen ? 390 : 0) + (rolloutsOpen ? 390 : 0), top),
                    child: ContextsPanel(
                      onClose: () => ref.read(contextsOpenProvider.notifier).set(false),
                      maxHeight: (constraints.maxHeight - top - 70).clamp(200, 900),
                    ),
                  ),
                ),
              // What TUCSON wants to change; else what it did meanwhile.
              if (ref.watch(shownProposalProvider) case final p?)
                Positioned.fill(
                  child: FloatingPanel(
                    id: 'proposal',
                    dock: (w, p) => Offset(w.width - p.width - (chatOpen ? 12 + chatWidth + 10 : 12), w.height - p.height - 12),
                    child: ProposalCard(key: ValueKey(p.id), onShow: _showItem),
                  ),
                )
              else if (ref.watch(awayProvider).isNotEmpty)
                Positioned.fill(
                  child: FloatingPanel(
                    id: 'away',
                    dock: (w, p) => Offset(w.width - p.width - (chatOpen ? 12 + chatWidth + 10 : 12), w.height - p.height - 12),
                    child: const AwayCard(),
                  ),
                ),
              if (chatOpen)
                Positioned.fill(
                  child: FloatingPanel(
                    id: 'chat',
                    dock: (w, p) => Offset(w.width - p.width - 12, w.height - p.height - 12),
                    child: ChatPanel(key: _chatKey, canvas: canvas, onClose: _closeChat, width: chatWidth),
                  ),
                ),
              // Docked beside the chat when both are open.
              if (inspectorOpen && !sel.isEmpty)
                Positioned.fill(
                  child: FloatingPanel(
                    id: 'inspector',
                    dock: (w, p) => Offset(w.width - p.width - (chatOpen ? 12 + chatWidth + 10 : 12), top),
                    child: Inspector(onFocusNode: _focusNode),
                  ),
                ),
              if (_palette != null || _help) ...[
                Positioned.fill(
                  child: GestureDetector(
                    onTap: _closeOverlays,
                    child: ColoredBox(color: Colors.black.withValues(alpha: 0.35)),
                  ),
                ),
                if (_palette != null)
                  Positioned.fill(
                    child: FloatingPanel(
                      id: 'palette',
                      dock: (w, p) => Offset((w.width - p.width) / 2, 90),
                      child: CommandPalette(
                        key: ValueKey(_palette),
                        mode: _palette!,
                        commands: _commands(),
                        inView: _canvas?.layout.value.boxes.keys.toSet() ?? const {},
                        onNode: _focusNode,
                        onClose: _closeOverlays,
                      ),
                    ),
                  ),
                if (_help)
                  Center(
                    child: Focus(
                      autofocus: true,
                      onKeyEvent: (_, e) {
                        if (e is KeyDownEvent && (e.logicalKey == LogicalKeyboardKey.escape || e.character == '?')) {
                          _closeOverlays();
                          return KeyEventResult.handled;
                        }
                        return KeyEventResult.ignored;
                      },
                      child: HelpSheet(onClose: _closeOverlays),
                    ),
                  ),
              ],
            ],
          ),
        ),
      );
    });
  }
}

extension on _WorkspaceState {
  /// One canvas, or two side by side (stacked below [splitSideBySideWidth])
  /// with a divider. The focused pane (clicked last) has the accent border
  /// and the active canvas; the other pane keeps its own canvas and view.
  Widget _panes(PlanCanvas active, SplitState? split, PlanCanvas? other, BoxConstraints box) {
    if (split == null || other == null) return _pane(0, active, null);
    final across = box.maxWidth >= splitSideBySideWidth;
    final canvases = [split.focused == 0 ? active : other, split.focused == 1 ? active : other];
    final total = across ? box.maxWidth : box.maxHeight;
    return Flex(
      direction: across ? Axis.horizontal : Axis.vertical,
      children: [
        Expanded(flex: (split.ratio * 1000).round(), child: _pane(0, canvases[0], split)),
        MouseRegion(
          cursor: across ? SystemMouseCursors.resizeColumn : SystemMouseCursors.resizeRow,
          child: GestureDetector(
            key: const ValueKey('split-divider'),
            behavior: HitTestBehavior.opaque,
            onPanUpdate: (d) {
              final r = ref.read(splitProvider)?.ratio ?? 0.5;
              ref.read(splitProvider.notifier).setRatio(r + (across ? d.delta.dx : d.delta.dy) / total);
            },
            onPanEnd: (_) => ref.read(splitProvider.notifier).commitRatio(),
            child: Container(
              width: across ? 6 : null,
              height: across ? null : 6,
              color: VaColors.border,
            ),
          ),
        ),
        Expanded(flex: ((1 - split.ratio) * 1000).round(), child: _pane(1, canvases[1], split)),
      ],
    );
  }

  Widget _pane(int pane, PlanCanvas c, SplitState? split) {
    final view = PlanCanvasView(
      key: _canvasKeys.putIfAbsent('$pane/${c.id}', GlobalKey<PlanCanvasState>.new),
      canvas: c,
      viewPrefsKey: pane == 1 ? 'split.view.${c.id}' : null,
    );
    if (split == null) return view;
    final focused = split.focused == pane;
    return Listener(
      // After the canvas has handled the press: this pane has the focus now.
      onPointerDown: (_) => ref.read(splitProvider.notifier).focus(pane),
      child: Stack(fit: StackFit.expand, children: [
        view,
        IgnorePointer(
          child: DecoratedBox(
            key: ValueKey('pane-$pane${focused ? '-focused' : ''}'),
            decoration: BoxDecoration(border: Border.all(color: focused ? VaColors.accentText : Colors.transparent, width: 2)),
          ),
        ),
        Positioned(
          top: 6,
          left: 0,
          right: 0,
          child: Center(child: _PaneBar(pane: pane, canvas: c, focused: focused)),
        ),
      ]),
    );
  }
}

/// A pane's own canvas picker, and × to close the pane.
class _PaneBar extends ConsumerWidget {
  const _PaneBar({required this.pane, required this.canvas, required this.focused});
  final int pane;
  final PlanCanvas canvas;
  final bool focused;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canvases = ref.watch(planProvider).orderedCanvases;
    final style = TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: focused ? VaColors.text : VaColors.muted);
    return Container(
      key: ValueKey('pane-bar-$pane'),
      height: 28,
      padding: const EdgeInsets.only(left: 8),
      decoration: vaOverlayDecoration(radius: 8),
      child: Material(
        type: MaterialType.transparency,
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          PopupMenuButton<String>(
            tooltip: 'This pane\'s canvas',
            position: PopupMenuPosition.under,
            onSelected: (id) {
              final split = ref.read(splitProvider);
              if (split == null) return;
              if (split.focused == pane) {
                ref.read(activeCanvasProvider.notifier).open(id);
              } else {
                ref.read(splitProvider.notifier).showOther(id);
              }
            },
            itemBuilder: (_) => [for (final c in canvases) PopupMenuItem(value: c.id, child: Text(c.name))],
            child: Row(children: [
              Icon(canvas.kind == CanvasKind.timescale ? Icons.view_timeline_outlined : Icons.account_tree_outlined, size: 14, color: VaColors.muted),
              const SizedBox(width: 6),
              Text(canvas.name, style: style),
              Icon(Icons.expand_more_rounded, size: 16, color: VaColors.muted),
            ]),
          ),
          IconButton(
            key: ValueKey('pane-close-$pane'),
            tooltip: 'Close this pane',
            visualDensity: VisualDensity.compact,
            iconSize: 15,
            icon: Icon(Icons.close_rounded, color: VaColors.muted),
            onPressed: () => ref.read(splitProvider.notifier).closePane(pane),
          ),
        ]),
      ),
    );
  }
}

/// A phone: the same canvases. Pan, pinch, tap for details; Events can be
/// made (long-press then drag on empty time, or +), edited (tap), moved
/// (long-press then drag) and deleted; everything else is read-only.
class PhoneWorkspace extends ConsumerStatefulWidget {
  const PhoneWorkspace({super.key, required this.canvas});
  final PlanCanvas canvas;

  @override
  ConsumerState<PhoneWorkspace> createState() => _PhoneWorkspaceState();
}

class _PhoneWorkspaceState extends ConsumerState<PhoneWorkspace> {
  final _canvasKeys = <String, GlobalKey<PlanCanvasState>>{};
  PlanCanvas get canvas => widget.canvas;

  /// The Event open in the sheet (its handles on the canvas); null: closed.
  final _edit = ValueNotifier<PhoneEdit?>(null);
  int _seq = 0;

  /// About the sheet's height: the open Event is kept above it.
  static const sheetHeight = 300.0;

  @override
  void dispose() {
    _edit.dispose();
    super.dispose();
  }

  void _open(PhoneEdit e) {
    setState(() => _edit.value = e);
    WidgetsBinding.instance.addPostFrameCallback((_) => _canvasKeys[canvas.id]?.currentState?.revealPhoneTarget(sheetHeight));
  }

  void _close() {
    if (_edit.value == null) return;
    setState(() => _edit.value = null);
  }

  void _tap(BuildContext context, String id) {
    final n = ref.read(planProvider).nodes[id];
    if (n != null && n.kind.canHoldEvent && n.isTimed && n.status != NodeStatus.dropped) {
      _open(PhoneEdit(nodeId: n.id, start: n.startAt!, end: n.endAt ?? n.startAt!.add(const Duration(hours: 1)), seq: ++_seq));
    } else {
      _close();
      _details(context);
    }
  }

  /// + : a new Event at the next half hour in view (now, if now is in view).
  void _add(BuildContext context) {
    final (from, to) = _canvasKeys[canvas.id]?.currentState?.visibleTimes() ?? (DateTime.now(), DateTime.now().add(const Duration(days: 1)));
    final now = DateTime.now();
    var t = now.isAfter(from) && now.isBefore(to) ? now : from;
    t = DateTime(t.year, t.month, t.day, t.hour, t.minute < 30 ? 30 : 60);
    final end = t.add(const Duration(hours: 1));
    ref.read(selectionProvider.notifier).clear();
    _open(PhoneEdit(start: t, end: end, laneY: _canvasKeys[canvas.id]?.currentState?.freeLaneY(t, end) ?? 0, seq: ++_seq));
  }

  void _details(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    backgroundColor: Colors.transparent,
    builder: (_) => DraggableScrollableSheet(
      expand: false,
      initialChildSize: 0.55,
      maxChildSize: 0.92,
      builder: (context, scroll) => SingleChildScrollView(
        controller: scroll,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            _PhoneNodeActions(onDone: () => Navigator.of(context).pop()),
            Inspector(onFocusNode: (_) {}, readOnly: true, width: double.infinity),
          ]),
        ),
      ),
    ),
  );

  /// The Processing list; a row opens its node.
  void _processing(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    backgroundColor: VaColors.panel,
    isScrollControlled: true,
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
    builder: (sheet) => SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 0, 8, 8),
          child: Text('Processing', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: VaColors.text)),
        ),
        ProcessingList(draggable: false, onFocusNode: (id) {
          Navigator.of(sheet).pop();
          _tap(context, id);
        }),
      ]),
    ),
  );

  /// The Rollouts; one in focus shows alone with the Default.
  void _rollouts(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    backgroundColor: VaColors.panel,
    isScrollControlled: true,
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.8),
    builder: (sheet) => SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(12, 14, 12, 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const SizedBox(width: 8),
          Expanded(child: Text('Rollouts', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: VaColors.text))),
          TextButton(key: const ValueKey('rollout-new'), onPressed: () => editRollout(sheet, ref), child: const Text('New')),
        ]),
        RolloutList(onFocusNode: (id) {
          Navigator.of(sheet).pop();
          _canvasKeys[canvas.id]?.currentState?.flyTo(id);
        }),
      ]),
    ),
  );

  /// The contexts; the timescale shows them as they are edited.
  void _contexts(BuildContext context) => showModalBottomSheet<void>(
    context: context,
    backgroundColor: VaColors.panel,
    barrierColor: Colors.transparent,
    isScrollControlled: true,
    constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.62),
    builder: (sheet) => Padding(
      padding: EdgeInsets.fromLTRB(4, 10, 4, MediaQuery.viewInsetsOf(sheet).bottom),
      child: ContextsBody(header: (title, action) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 4, 8, 4),
        child: Row(children: [
          Expanded(child: Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: VaColors.text))),
          ?action,
        ]),
      )),
    ),
  );

  void _next(BuildContext context) {
    final data = ref.read(planProvider);
    final a = ref.read(analysisProvider);
    final next = a.nextActions(data);
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: VaColors.panel,
      builder: (_) => ListView(
        padding: const EdgeInsets.symmetric(vertical: 12),
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
            child: Text('Next actions', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: VaColors.text)),
          ),
          if (next.isEmpty) Padding(padding: const EdgeInsets.all(20), child: Text('Nothing actionable.', style: TextStyle(color: VaColors.muted))),
          for (final n in next)
            ListTile(
              dense: true,
              leading: Icon(kindIcon(n.kind), color: nodeHue(n), size: 18),
              title: Text(n.title, style: TextStyle(color: VaColors.text)),
              subtitle: Text(
                [
                  if (a.overdue.contains(n.id)) 'overdue',
                  if (n.dueAt != null) 'due ${formatDay(n.dueAt!)}',
                  if (n.startAt != null) formatSpan(n.startAt!, n.endAt),
                ].join(' · '),
                style: TextStyle(color: a.overdue.contains(n.id) ? VaColors.danger : VaColors.muted, fontSize: 12),
              ),
            ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(planProvider);
    final canvases = data.orderedCanvases;
    final timescale = canvas.kind == CanvasKind.timescale;
    final shown = ref.watch(shownProposalProvider);
    final telling = shown != null || ref.watch(awayProvider).isNotEmpty;
    if (ref.watch(processingLinkProvider)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!context.mounted || !ref.read(processingLinkProvider)) return;
        ref.read(processingLinkProvider.notifier).set(false);
        _processing(context);
      });
    }
    return Scaffold(
      body: SafeArea(
        child: Stack(
          children: [
            Positioned.fill(
              top: 52,
              child: PlanCanvasView(
                key: _canvasKeys.putIfAbsent(canvas.id, GlobalKey<PlanCanvasState>.new),
                canvas: canvas,
                readOnly: true,
                phoneEvents: true,
                onNodeTap: (id) => _tap(context, id),
                phoneEdit: _edit,
                onBackgroundTap: _close,
                onCreateRange: (start, end, laneY) {
                  ref.read(selectionProvider.notifier).clear();
                  _open(PhoneEdit(start: start, end: end, laneY: laneY, seq: ++_seq));
                },
              ),
            ),
            Positioned(
              left: 0,
              right: 0,
              top: 0,
              height: 52,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(color: VaColors.panel, border: Border(bottom: BorderSide(color: VaColors.border))),
                child: Row(children: [
                  const TucsonMark(size: 18),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        value: canvas.id,
                        isExpanded: true,
                        dropdownColor: VaColors.panel,
                        style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: VaColors.text),
                        items: [for (final c in canvases) DropdownMenuItem(value: c.id, child: Text(c.name))],
                        onChanged: (id) => id == null ? null : ref.read(activeCanvasProvider.notifier).open(id),
                      ),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('phone-next'),
                    tooltip: 'Next actions',
                    onPressed: () => _next(context),
                    icon: Icon(Icons.bolt_rounded, size: 20, color: VaColors.muted),
                  ),
                  IconButton(
                    key: const ValueKey('phone-rollouts'),
                    tooltip: 'Rollouts',
                    onPressed: () => _rollouts(context),
                    icon: Icon(Icons.alt_route_rounded, size: 20, color: ref.watch(focusedRolloutProvider) == null ? VaColors.muted : VaColors.accentText),
                  ),
                  IconButton(
                    key: const ValueKey('phone-contexts'),
                    tooltip: 'Contexts',
                    onPressed: () => _contexts(context),
                    icon: Icon(Icons.wb_twilight_rounded, size: 20, color: VaColors.muted),
                  ),
                  IconButton(
                    key: const ValueKey('phone-processing'),
                    tooltip: 'Processing',
                    onPressed: () => _processing(context),
                    icon: Badge.count(
                      count: ref.watch(processingProvider).length,
                      isLabelVisible: ref.watch(processingProvider).isNotEmpty,
                      child: Icon(Icons.inbox_outlined, size: 20, color: VaColors.muted),
                    ),
                  ),
                  IconButton(
                    key: const ValueKey('phone-settings'),
                    tooltip: 'Notifications',
                    onPressed: () => showTucsonSettings(context),
                    icon: Icon(Icons.notifications_none_rounded, size: 20, color: VaColors.muted),
                  ),
                ]),
              ),
            ),
            if (_edit.value == null && !telling)
              Positioned(
                right: 12,
                bottom: 12,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: vaOverlayDecoration(radius: 8),
                  child: Text(timescale ? 'Hold, then drag to add or move an event' : 'Read-only on a phone',
                      style: TextStyle(fontSize: 12, color: VaColors.muted)),
                ),
              ),
            if (timescale && _edit.value != null)
              Positioned(
                left: 0,
                right: 0,
                bottom: 0,
                child: PhoneEventSheet(key: ValueKey('sheet-${_edit.value!.seq}'), live: _edit, canvas: canvas, onClose: _close),
              ),
            if (timescale && _edit.value == null)
              Positioned(
                right: 16,
                bottom: telling ? 116 : 52,
                child: FloatingActionButton(
                  key: const ValueKey('phone-add-event'),
                  tooltip: 'New event',
                  onPressed: () => _add(context),
                  child: const Icon(Icons.add_rounded),
                ),
              ),
            if (_edit.value == null && telling)
              Positioned(
                left: 8,
                right: 8,
                bottom: 8,
                child: shown == null
                    ? AwayCard(width: double.infinity, maxHeight: MediaQuery.sizeOf(context).height * 0.4)
                    : ProposalCard(key: ValueKey(shown.id), compact: true, width: double.infinity, maxHeight: MediaQuery.sizeOf(context).height * 0.5,
                        onShow: (i) => _canvasKeys[canvas.id]?.currentState?.flyToTime(i.start ?? i.wasStart!, i.start == null ? i.wasEnd : i.end)),
              ),
          ],
        ),
      ),
    );
  }
}

/// What a phone can do with the selected node (the rest is read-only there).
class _PhoneNodeActions extends ConsumerWidget {
  const _PhoneNodeActions({required this.onDone});
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final id = ref.watch(selectionProvider).singleNode;
    final n = ref.watch(planProvider).nodes[id];
    if (n == null || n.status.isClosed || n.isAgentWork) return const SizedBox.shrink();
    final listed = ref.watch(listedProvider).contains(id);
    if (!n.isTimed && listed) return const SizedBox.shrink();
    return Align(
      alignment: Alignment.centerRight,
      child: Material(
        color: VaColors.panel,
        borderRadius: BorderRadius.circular(10),
        child: TextButton.icon(
          key: ValueKey(n.isTimed ? 'phone-unschedule' : 'phone-process'),
          onPressed: () {
            if (n.isTimed) {
              unscheduleNodes(context, ref, {n.id});
            } else {
              ref.read(historyProvider.notifier).apply(ref.read(editsProvider).process({n.id}));
            }
            onDone();
          },
          icon: Icon(n.isTimed ? Icons.event_busy_outlined : Icons.inbox_outlined, size: 18),
          label: Text(n.isTimed ? 'Unschedule' : 'To Processing'),
        ),
      ),
    );
  }
}
