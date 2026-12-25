import 'package:clock/clock.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/providers.dart';
import '../actions.dart';
import '../format.dart';
import '../theme.dart';
import 'floating.dart';
import 'processing.dart';

/// T-Processing (Q) in a floating panel.
class BreakdownPanel extends StatelessWidget {
  const BreakdownPanel({super.key, required this.onOpen, required this.onSchedule, required this.onClose, this.width = 480, this.maxHeight = 600});
  final void Function(String id) onOpen;
  final VoidCallback onSchedule, onClose;
  final double width, maxHeight;

  @override
  Widget build(BuildContext context) => Consumer(builder: (context, ref, _) => PanelFrame(
    key: const ValueKey('processing-panel'),
    title: 'T-Processing', icon: Icons.account_tree_outlined, shortcut: 'Q', onClose: onClose, width: width, height: maxHeight,
    highlight: ref.watch(processingHoverProvider),
    child: BreakdownView(onOpen: onOpen, onSchedule: onSchedule),
  ));
}

/// Which node T-Processing is opened at (null: the whole plan).
final breakdownRootProvider = NotifierProvider<BreakdownRoot, String?>(BreakdownRoot.new);

class BreakdownRoot extends Notifier<String?> {
  @override
  String? build() => null;
  void set(String? id) => state = id;
}

/// How the work breaks down, from any level to its Sessions (`plan_core`
/// [Breakdown]): what is missing or too coarse, children added, moved and
/// reworded from the keyboard, TUCSON's proposals. It sets no time: its last
/// step leads to scheduling.
class BreakdownView extends ConsumerStatefulWidget {
  const BreakdownView({super.key, required this.onOpen, required this.onSchedule});
  final void Function(String id) onOpen;
  final VoidCallback onSchedule;

  @override
  ConsumerState<BreakdownView> createState() => _BreakdownViewState();
}

/// A line of the tree.
typedef _Line = ({PlanNode node, String? parent, int depth, bool open, bool kids});

class _BreakdownViewState extends ConsumerState<BreakdownView> {
  final _focus = FocusNode(debugLabel: 't-processing');
  final _toggled = <String>{};
  bool _questions = false;

  /// The line the keyboard is on (parent, node).
  (String?, String)? _at;

  /// Typing: a new child of [parent] after [after], or [node]'s new words.
  ({String? parent, String? after, String? node})? _typing;
  final _text = TextEditingController();
  final _typingKey = GlobalKey();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => mounted ? _focus.requestFocus() : null);
  }

  @override
  void dispose() {
    _focus.dispose();
    _text.dispose();
    super.dispose();
  }

  bool _isOpen(PlanNode n, String? root) => (n.id == root || n.kind.index < NodeKind.deliverable.index) != _toggled.contains(n.id);

  List<_Line> _lines(Breakdown b, String? root) {
    final out = <_Line>[];
    void walk(PlanNode n, String? parent, int depth, Set<String> above) {
      final kids = b.children(n.id), open = _isOpen(n, root) && kids.isNotEmpty;
      out.add((node: n, parent: parent, depth: depth, open: open, kids: kids.isNotEmpty));
      if (open) {
        for (final k in kids) {
          if (!above.contains(k.id)) walk(k, n.id, depth + 1, {...above, n.id});
        }
      }
    }

    for (final r in root == null ? b.roots : [b.data.nodes[root]!]) {
      walk(r, null, 0, {r.id});
    }
    return out;
  }

  void _toggle(PlanNode n) => setState(() => _toggled.contains(n.id) ? _toggled.remove(n.id) : _toggled.add(n.id));

  void _expand(PlanNode n, String? root) {
    if (!_isOpen(n, root)) _toggled.contains(n.id) ? _toggled.remove(n.id) : _toggled.add(n.id);
  }

  void _add(String parent, {String? after}) {
    final n = ref.read(planProvider).nodes[parent]!;
    if (ref.read(editsProvider).childKind(parent) == null) return _say('A Session is not broken down further.');
    _text.clear();
    setState(() {
      _expand(n, ref.read(breakdownRootProvider));
      _typing = (parent: parent, after: after, node: null);
    });
  }

  void _reword(PlanNode n) {
    _text.text = n.title;
    _text.selection = TextSelection(baseOffset: 0, extentOffset: n.title.length);
    setState(() => _typing = (parent: null, after: null, node: n.id));
  }

  void _say(String text) => ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(content: Text(text)));

  void _stop() {
    setState(() => _typing = null);
    _focus.requestFocus();
  }

  /// Writes what was typed; after a new child, the next one.
  Future<void> _commit() async {
    final t = _typing;
    if (t == null) return;
    if (_text.text.trim().isEmpty) return _stop();
    final q = QuickEntry.parse(_text.text, now: DateTime.now());
    if (q.startAt != null || q.endAt != null) return _say('No time here: Sessions get theirs when they are scheduled. A due date is ^fri.');
    if (q.title.isEmpty) return;
    if (t.node != null) {
      final n = ref.read(planProvider).nodes[t.node]!;
      _stop();
      final next = n.copyWith(
        title: q.title, priority: q.priority ?? n.priority, dueAt: q.dueAt ?? n.dueAt, estMinutes: q.duration?.inMinutes ?? n.estMinutes);
      await applyEdit(context, ref, (e) => e.updateNodes([if (next != n) next], label: 'Reword'));
      return;
    }
    String? made;
    final ok = await applyEdit(context, ref, (e) {
      final (c, id) = e.addChild(t.parent!, q.title, kind: q.kind, after: t.after, estMinutes: q.duration?.inMinutes, dueAt: q.dueAt, priority: q.priority ?? 0, form: q.form);
      made = id;
      return c;
    });
    if (!ok || !mounted) return;
    _text.clear();
    setState(() {
      _at = (t.parent, made!);
      _typing = (parent: t.parent, after: made, node: null);
    });
  }

  void _step(_Line l, int by) {
    if (l.parent == null) return;
    final ids = [for (final k in ref.read(breakdownProvider).children(l.parent!)) if (k.kind == l.node.kind) k.id];
    final i = ids.indexOf(l.node.id), to = i + by;
    if (i < 0 || to < 0 || to >= ids.length) return;
    ids.removeAt(i);
    applyEdit(context, ref, (e) => e.moveChild(l.node.id, l.parent!, from: l.parent, after: to == 0 ? null : ids[to - 1]));
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent || _typing != null || !_focus.hasPrimaryFocus || _questions) return KeyEventResult.ignored;
    final root = ref.read(breakdownRootProvider);
    final lines = _lines(ref.read(breakdownProvider), ref.read(planProvider).nodes.containsKey(root) ? root : null);
    if (lines.isEmpty) return KeyEventResult.ignored;
    final i = lines.indexWhere((l) => (l.parent, l.node.id) == _at);
    final l = i < 0 ? null : lines[i];
    final alt = HardwareKeyboard.instance.isAltPressed;
    if (HardwareKeyboard.instance.isMetaPressed || HardwareKeyboard.instance.isControlPressed) return KeyEventResult.ignored;
    void go(int to) {
      final x = lines[to.clamp(0, lines.length - 1)];
      setState(() => _at = (x.parent, x.node.id));
    }

    switch (e.logicalKey) {
      case LogicalKeyboardKey.arrowDown when alt && l != null:
        _step(l, 1);
      case LogicalKeyboardKey.arrowUp when alt && l != null:
        _step(l, -1);
      case LogicalKeyboardKey.arrowDown:
        go(i + 1);
      case LogicalKeyboardKey.arrowUp:
        go(i <= 0 ? 0 : i - 1);
      case LogicalKeyboardKey.arrowRight when l != null:
        l.kids && !l.open ? _toggle(l.node) : go(i + 1);
      case LogicalKeyboardKey.arrowLeft when l != null:
        if (l.open) {
          _toggle(l.node);
        } else if (l.parent != null) {
          go(lines.lastIndexWhere((x) => x.node.id == l.parent, i));
        }
      case LogicalKeyboardKey.enter when l != null:
        l.parent == null ? _add(l.node.id) : _add(l.parent!, after: l.node.id);
      case LogicalKeyboardKey.tab when l != null:
        _add(l.node.id);
      case LogicalKeyboardKey.f2 || LogicalKeyboardKey.keyR when l != null:
        _reword(l.node);
      case LogicalKeyboardKey.keyM when l != null:
        chooseParent(context, ref, {l.node.id});
      case LogicalKeyboardKey.keyA when l != null:
        _ask(l.node);
      case LogicalKeyboardKey.keyS:
        widget.onSchedule();
      case LogicalKeyboardKey.space when l != null:
        widget.onOpen(l.node.id);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  void _ask(PlanNode n) {
    if (Cascade.childrenOf(n.kind).isEmpty) return _say('A Session is not broken down further.');
    askBreakdown(context, ref, n.id);
  }

  Widget _input(int depth, NodeKind? kind) => Padding(
    key: _typingKey,
    padding: EdgeInsets.fromLTRB(26.0 + depth * 16, 2, 10, 4),
    child: Focus(
      onKeyEvent: (_, e) {
        if (e is KeyDownEvent && e.logicalKey == LogicalKeyboardKey.escape) {
          _stop();
          return KeyEventResult.handled;
        }
        return KeyEventResult.ignored;
      },
      child: TextField(
        key: const ValueKey('breakdown-input'),
        controller: _text,
        autofocus: true,
        style: TextStyle(fontSize: 13, color: VaColors.text),
        decoration: InputDecoration(isDense: true, hintText: kind == null ? 'New words' : 'New ${kind.label}   ~45m  ^fri  !!', suffixText: '↵'),
        onSubmitted: (_) => _commit(),
        onEditingComplete: () {}, // stays for the next one
      ),
    ),
  );

  (String, DateTime)? _tapped;

  Widget _row(_Line l, Breakdown b) {
    final n = l.node, gap = b.gap(n.id), under = l.open ? 0 : b.gapsUnder(n.id);
    final on = _at == (l.parent, n.id);
    final kids = Cascade.childrenOf(n.kind).isNotEmpty;
    PopupMenuItem<VoidCallback> act(String key, String label, IconData icon, VoidCallback run) => PopupMenuItem(
      key: ValueKey('breakdown-$key'), value: run, height: 36,
      child: Row(children: [Icon(icon, size: 16, color: VaColors.muted), const SizedBox(width: 10), Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: VaColors.text)))]),
    );
    return InkWell(
      key: ValueKey('breakdown-${n.id}'),
      canRequestFocus: false,
      // Not `onDoubleTap`: every tap on the row, its menu too, would wait for
      // a second one.
      onTap: () {
        final now = clock.now(), twice = _tapped?.$1 == n.id && now.difference(_tapped!.$2) < kDoubleTapTimeout;
        _tapped = twice ? null : (n.id, now);
        if (twice) return _reword(n);
        setState(() => _at = (l.parent, n.id));
        _focus.requestFocus();
      },
      child: Container(
        color: on ? VaColors.accentText.withValues(alpha: 0.12) : null,
        padding: EdgeInsets.only(left: 4.0 + l.depth * 16),
        child: Row(children: [
          SizedBox(
            width: 22, height: 30,
            child: l.kids
                ? GestureDetector(
                    key: ValueKey('breakdown-toggle-${n.id}'), behavior: HitTestBehavior.opaque, onTap: () => _toggle(n),
                    child: Icon(l.open ? Icons.expand_more_rounded : Icons.chevron_right_rounded, size: 18, color: VaColors.muted),
                  )
                : null,
          ),
          Tooltip(message: n.label, child: Icon(workIcon(n), size: 15, color: workHue(n))),
          const SizedBox(width: 7),
          Expanded(
            child: Text(n.title, maxLines: 1, overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 13, color: n.status.isClosed ? VaColors.faint : VaColors.text, decoration: n.status.isClosed ? TextDecoration.lineThrough : null)),
          ),
          if (gap != null)
            Tooltip(
              message: gap.text,
              child: Container(
                margin: const EdgeInsets.only(left: 6), padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                constraints: const BoxConstraints(maxWidth: 150),
                decoration: BoxDecoration(borderRadius: BorderRadius.circular(6), color: VaColors.warning.withValues(alpha: 0.14)),
                child: Text(gap.text, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 11.5, color: VaColors.warning)),
              ),
            )
          else if (under > 0)
            Tooltip(message: '$under to break down beneath', child: Text('$under', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: VaColors.warning))),
          if (n.estMinutes != null) Padding(padding: const EdgeInsets.only(left: 6), child: Text(formatDuration(Duration(minutes: n.estMinutes!)), style: TextStyle(fontSize: 12, color: VaColors.muted))),
          PopupMenuButton<VoidCallback>(
            key: ValueKey('breakdown-more-${n.id}'), tooltip: 'More', padding: EdgeInsets.zero, iconSize: 16, color: VaColors.panel,
            icon: Icon(Icons.more_vert_rounded, size: 16, color: VaColors.faint),
            onSelected: (run) => run(),
            itemBuilder: (_) => [
              if (kids) act('add', 'Add beneath  (Tab)', Icons.subdirectory_arrow_right_rounded, () => _add(n.id)),
              if (l.parent != null) act('next', 'Add after it  (↵)', Icons.add_rounded, () => _add(l.parent!, after: n.id)),
              act('reword', 'Reword  (R)', Icons.edit_outlined, () => _reword(n)),
              if (l.parent != null) act('up', 'Move up  (⌥↑)', Icons.arrow_upward_rounded, () => _step(l, -1)),
              if (l.parent != null) act('down', 'Move down  (⌥↓)', Icons.arrow_downward_rounded, () => _step(l, 1)),
              if (Cascade.parentsOf(n.kind).isNotEmpty) act('under', 'Move under…  (M)', Icons.drive_file_move_outline, () => chooseParent(context, ref, {n.id})),
              if (kids) act('ask', 'Ask TUCSON  (A)', Icons.auto_awesome_rounded, () => _ask(n)),
              if (kids) act('root', 'Only this', Icons.center_focus_strong_outlined, () => ref.read(breakdownRootProvider.notifier).set(n.id)),
              if (n.soc != null) act('soc', 'Its text in SOC', Icons.article_outlined, () => openSoc(n.soc!)),
              act('open', 'Show in the plan  (space)', Icons.my_location_rounded, () => widget.onOpen(n.id)),
            ],
          ),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!ref.watch(planStreamProvider.select((s) => s.hasValue))) return const ListSkeleton();
    final b = ref.watch(breakdownProvider), asked = ref.watch(processingProvider).length, waiting = ref.watch(waitingProvider).length;
    final wanted = ref.watch(breakdownRootProvider);
    final root = b.data.nodes.containsKey(wanted) ? wanted : null;
    final small = TextStyle(fontSize: 12, color: VaColors.muted);
    Widget tab(String key, String label, bool on, VoidCallback tap) => InkWell(
      key: ValueKey('processing-tab-$key'), onTap: tap, borderRadius: BorderRadius.circular(6),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
        decoration: BoxDecoration(color: on ? VaColors.accentText.withValues(alpha: 0.13) : null, borderRadius: BorderRadius.circular(6)),
        child: Text(label, style: small.copyWith(fontWeight: FontWeight.w600, color: on ? VaColors.accentText : VaColors.muted)),
      ),
    );
    final Widget body;
    if (_questions) {
      body = SingleChildScrollView(padding: const EdgeInsets.fromLTRB(10, 0, 10, 12), child: ProcessingList(onFocusNode: widget.onOpen, entries: ref.watch(processingProvider)));
    } else {
      final lines = _lines(b, root), now = ref.watch(quarterProvider);
      final rows = <Widget Function()>[];
      final t = _typing;
      for (final (i, l) in lines.indexed) {
        rows.add(t?.node == l.node.id && _at == (l.parent, l.node.id) || t?.node == l.node.id && !lines.take(i).any((x) => x.node.id == l.node.id)
            ? () => _input(l.depth, null) : () => _row(l, b));
        final offered = Breakdown.proposed(b.data, l.node.id, now);
        if (offered.isNotEmpty) rows.add(() => _Proposal(key: ValueKey('proposal-${l.node.id}'), id: l.node.id, children: offered, depth: l.depth + 1));
      }
      // The line being typed: under its parent, after the sibling with all that is beneath it.
      if (t?.parent != null) {
        final p = lines.indexWhere((l) => l.node.id == t!.parent);
        if (p >= 0) {
          var at = p + 1;
          final d = lines[p].depth + 1;
          if (t!.after != null) {
            final s = lines.indexWhere((l) => l.parent == t.parent && l.node.id == t.after);
            if (s >= 0) at = s + 1;
          }
          while (at < lines.length && lines[at].depth > (t.after == null ? d - 1 : d)) {
            at++;
          }
          final kind = ref.read(editsProvider).childKind(t.parent!);
          // Proposals add rows of their own before it.
          final extra = lines.take(at).where((l) => Breakdown.proposed(b.data, l.node.id, now).isNotEmpty).length;
          rows.insert(at + extra, () => _input(d, kind));
        }
      }
      body = Focus(
        focusNode: _focus,
        onKeyEvent: _onKey,
        child: rows.isEmpty
            ? Padding(padding: const EdgeInsets.all(16), child: Text('Nothing open to break down.', style: small))
            : ListView.builder(key: const ValueKey('breakdown-tree'), padding: const EdgeInsets.only(bottom: 12), itemCount: rows.length, itemBuilder: (_, i) => rows[i]()),
      );
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Padding(
        padding: const EdgeInsets.fromLTRB(10, 0, 10, 4),
        child: Row(children: [
          tab('tree', 'Breakdown', !_questions, () => setState(() => _questions = false)),
          const SizedBox(width: 4),
          tab('questions', asked == 0 ? 'Questions' : 'Questions $asked', _questions, () => setState(() => _questions = true)),
        ]),
      ),
      if (root != null && !_questions)
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
          child: Row(children: [
            InkWell(key: const ValueKey('breakdown-all'), onTap: () => ref.read(breakdownRootProvider.notifier).set(null), child: Text('All', style: small.copyWith(color: VaColors.accentText))),
            for (final p in b.path(root))
              InkWell(
                onTap: () => ref.read(breakdownRootProvider.notifier).set(p.id),
                child: Text('  ›  ${p.title.length > 28 ? '${p.title.substring(0, 27)}…' : p.title}', style: small.copyWith(color: VaColors.accentText)),
              ),
          ]),
        ),
      Expanded(child: body),
      Container(
        decoration: BoxDecoration(border: Border(top: BorderSide(color: VaColors.border))),
        padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
        child: Row(children: [
          Expanded(child: Text(waiting == 0 ? 'No Session waits for a time.' : '$waiting without a time', style: small)),
          TextButton(key: const ValueKey('to-scheduling'), onPressed: widget.onSchedule, child: const Text('Schedule →', style: TextStyle(fontSize: 13))),
        ]),
      ),
    ]);
  }
}

/// TUCSON's breakdown of a node: keep, reword or leave out each child, then
/// accept or reject the whole.
class _Proposal extends ConsumerStatefulWidget {
  const _Proposal({super.key, required this.id, required this.children, required this.depth});
  final String id;
  final List<ProposedChild> children;
  final int depth;

  @override
  ConsumerState<_Proposal> createState() => _ProposalState();
}

class _ProposalState extends ConsumerState<_Proposal> {
  late List<TextEditingController> _titles = _fields();
  final _out = <int>{};

  List<TextEditingController> _fields() => [for (final c in widget.children) TextEditingController(text: c.title)];

  @override
  void didUpdateWidget(_Proposal old) {
    super.didUpdateWidget(old);
    String key(List<ProposedChild> l) => l.map((c) => '${c.kind.name} ${c.estMinutes} ${c.title}').join('\n');
    if (key(old.children) == key(widget.children)) return;
    for (final c in _titles) {
      c.dispose();
    }
    _titles = _fields(); // TUCSON sent another one
    _out.clear();
  }

  @override
  void dispose() {
    for (final c in _titles) {
      c.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final kept = [
      for (final (i, c) in widget.children.indexed)
        if (!_out.contains(i) && _titles[i].text.trim().isNotEmpty) c.copyWith(title: _titles[i].text.trim()),
    ];
    final why = ref.watch(planProvider.select((d) => d.processing[widget.id]?.suggestion?.text ?? ''));
    return Container(
      margin: EdgeInsets.fromLTRB(10.0 + widget.depth * 16, 2, 10, 6),
      padding: const EdgeInsets.fromLTRB(10, 6, 6, 4),
      decoration: BoxDecoration(border: Border.all(color: VaColors.accentText.withValues(alpha: 0.5)), borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(Icons.auto_awesome_rounded, size: 14, color: VaColors.accentText),
          const SizedBox(width: 6),
          Expanded(child: Text(why.isEmpty ? 'TUCSON proposes' : why, maxLines: 3, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: VaColors.accentText))),
        ]),
        for (final (i, c) in widget.children.indexed)
          Row(children: [
            Checkbox(key: ValueKey('proposed-keep-$i'), visualDensity: VisualDensity.compact, value: !_out.contains(i), onChanged: (v) => setState(() => v! ? _out.remove(i) : _out.add(i))),
            Tooltip(message: c.kind.label, child: Icon(kindIcon(c.kind), size: 14, color: kindColor(c.kind))),
            const SizedBox(width: 6),
            Expanded(
              child: TextField(
                key: ValueKey('proposed-title-$i'), controller: _titles[i], enabled: !_out.contains(i), onChanged: (_) => setState(() {}),
                style: TextStyle(fontSize: 13, color: VaColors.text), decoration: const InputDecoration(isDense: true, contentPadding: EdgeInsets.symmetric(horizontal: 6, vertical: 5)),
              ),
            ),
            if (c.estMinutes != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 6), child: Text(formatDuration(Duration(minutes: c.estMinutes!)), style: TextStyle(fontSize: 12, color: VaColors.muted))),
          ]),
        Row(mainAxisAlignment: MainAxisAlignment.end, children: [
          TextButton(key: const ValueKey('proposed-reject'), onPressed: () => applyEdit(context, ref, (e) => e.rejectBreakdown(widget.id)), child: const Text('Reject')),
          TextButton(
            key: const ValueKey('proposed-accept'),
            onPressed: kept.isEmpty ? null : () => applyEdit(context, ref, (e) => e.acceptBreakdown(widget.id, kept)),
            child: Text(kept.length == widget.children.length ? 'Accept' : 'Accept ${kept.length}'),
          ),
        ]),
      ]),
    );
  }
}

/// What waits for a time: scheduling's side, where T-Processing leads. A row
/// is dragged onto the timescale, or TUCSON finds the times.
class SchedulingPanel extends ConsumerWidget {
  const SchedulingPanel({super.key, required this.onOpen, required this.onClose, this.maxHeight = 600});
  final void Function(String id) onOpen;
  final VoidCallback onClose;
  final double maxHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) => PanelFrame(
    key: const ValueKey('scheduling-panel'),
    title: 'To schedule', icon: Icons.event_available_outlined, onClose: onClose, width: 380, maxHeight: maxHeight,
    child: SchedulingView(onOpen: onOpen),
  );
}

class SchedulingView extends ConsumerWidget {
  const SchedulingView({super.key, required this.onOpen, this.draggable = true});
  final void Function(String id) onOpen;
  final bool draggable;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final waiting = ref.watch(waitingProvider);
    return SingleChildScrollView(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 2, 6, 4),
          child: Text(waiting.isEmpty ? 'Nothing waits for a time.' : draggable ? 'Drag one onto the timescale, or let TUCSON find the times.' : 'TUCSON can find the times.', style: TextStyle(fontSize: 12, color: VaColors.muted)),
        ),
        if (waiting.isNotEmpty) ...[
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              key: const ValueKey('ask-schedule'),
              icon: const Icon(Icons.auto_awesome_rounded, size: 16),
              label: const Text('Ask TUCSON to schedule them'),
              onPressed: () => askTucson(context, ref, title: 'Schedule what waits for a time',
                  text: 'Schedule the Sessions that wait for a time (schedule_sessions), in the Standing Order\'s order. Propose it; then say in a line or two what fits and what does not.'),
            ),
          ),
          ProcessingList(onFocusNode: onOpen, entries: waiting, draggable: draggable),
        ],
      ]),
    );
  }
}
