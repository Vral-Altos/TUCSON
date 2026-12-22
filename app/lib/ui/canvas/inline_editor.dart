import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:plan_core/plan_core.dart';

import '../format.dart';
import '../theme.dart';

/// What to do after committing: nothing, or start the next node right away.
enum Continuation { none, child, sibling }

/// The one-line editor that creates and renames nodes in place. Quick-entry
/// tokens (`#kind @time ~duration ^due !`) are parsed as you type and shown
/// underneath, so a node is fully set up without leaving the keyboard.
class InlineEditor extends StatefulWidget {
  const InlineEditor({
    super.key,
    required this.initial,
    required this.onSubmit,
    required this.onCancel,
    required this.now,
    this.session = 0,
    this.day,
    this.kindHint,
    this.fixedTime,
    this.placeholder = 'Name it…',
    this.parse = true,
    this.width = 300,
    this.calendarChip,
    this.rollouts = const [],
    this.rollout,
    this.matchRollout,
    this.onRollout,
  });

  final String initial;
  final void Function(String text, Continuation next) onSubmit;
  final VoidCallback onCancel;
  final DateTime now;

  /// A new session (the next node) resets the text but keeps the focus.
  final int session;

  /// The day a bare time falls on.
  final DateTime? day;
  final NodeKind? kindHint;

  /// The time the node gets unless the text gives one (timescale creation).
  final (DateTime, DateTime?)? fixedTime;
  final String placeholder;

  /// Parse quick-entry tokens (off for plain text, like a branch condition).
  final bool parse;
  final double width;

  /// For an Event: the calendar it goes in for a typed `+token` (null: none
  /// typed) as a name and `#rrggbb` colour, or null for no chip.
  final (String, String?)? Function(String? token)? calendarChip;

  /// The Rollouts it can go in (id, name), the one picked (null: Default),
  /// what a typed `?token` names, and picking one.
  final List<(String, String)> rollouts;
  final String? rollout;
  final String? Function(String token)? matchRollout;
  final void Function(String? id)? onRollout;

  @override
  State<InlineEditor> createState() => _InlineEditorState();
}

class _InlineEditorState extends State<InlineEditor> {
  late final controller = TextEditingController(text: widget.initial)
    ..selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);
  final focus = FocusNode();
  bool _done = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => focus.requestFocus());
    focus.addListener(() {
      // Clicking away commits (empty text cancels).
      // ignore: avoid_print
      if (!focus.hasFocus && !_done) _submit(Continuation.none);
    });
  }

  @override
  void didUpdateWidget(InlineEditor old) {
    super.didUpdateWidget(old);
    if (old.session != widget.session) {
      _done = false;
      if (widget.initial.isNotEmpty) {
        controller.text = widget.initial;
        controller.selection = TextSelection(baseOffset: 0, extentOffset: widget.initial.length);
      }
      if (!focus.hasFocus) focus.requestFocus();
    }
  }

  @override
  void dispose() {
    controller.dispose();
    focus.dispose();
    super.dispose();
  }

  void _submit(Continuation next) {
    if (_done) return;
    final text = controller.text.trim();
    if (text.isEmpty) {
      _done = true;
      widget.onCancel();
      return;
    }
    if (next == Continuation.none || !widget.parse) {
      _done = true;
      widget.onSubmit(text, next);
      return;
    }
    // On to the next node: clear now (not on the next frame) so no keystroke is lost.
    controller.clear();
    widget.onSubmit(text, next);
  }

  KeyEventResult _onKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    final cmd = HardwareKeyboard.instance.isMetaPressed || HardwareKeyboard.instance.isControlPressed;
    if (e.logicalKey == LogicalKeyboardKey.escape) {
      _done = true;
      widget.onCancel();
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.tab && widget.parse) {
      _submit(Continuation.child);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.enter && cmd && widget.parse) {
      _submit(Continuation.sibling);
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      type: MaterialType.transparency,
      child: Container(
        width: widget.width,
        padding: const EdgeInsets.all(6),
        decoration: vaOverlayDecoration(radius: 12).copyWith(border: Border.all(color: VaColors.accentText.withValues(alpha: 0.7), width: 1.2)),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Focus(
              onKeyEvent: _onKey,
              child: TextField(
                controller: controller,
                focusNode: focus,
                style: TextStyle(fontSize: 14, color: VaColors.text, fontWeight: FontWeight.w500),
                decoration: InputDecoration(
                  hintText: widget.placeholder,
                  filled: false,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(horizontal: 6, vertical: 6),
                ),
                onSubmitted: (_) => _submit(Continuation.none),
                onChanged: (_) => setState(() {}),
              ),
            ),
            if (widget.parse) ...[
              Container(height: 1, color: VaColors.border, margin: const EdgeInsets.symmetric(vertical: 4)),
              Padding(padding: const EdgeInsets.fromLTRB(6, 2, 6, 2), child: _Preview(this)),
            ],
          ],
        ),
      ),
    );
  }
}

class _Preview extends StatelessWidget {
  const _Preview(this.state);
  final _InlineEditorState state;

  @override
  Widget build(BuildContext context) {
    final w = state.widget;
    final q = QuickEntry.parse(state.controller.text, now: w.now, day: w.day, kindHint: w.kindHint);
    final kind = q.kind ?? w.kindHint ?? NodeKind.task;
    var start = q.startAt, end = q.endAt;
    if (start == null && w.fixedTime != null) {
      start = w.fixedTime!.$1;
      end = kind.isPoint ? null : (q.duration != null ? start.add(q.duration!) : w.fixedTime!.$2);
    }
    final small = TextStyle(fontSize: 12, color: VaColors.muted);
    final cal = kind == NodeKind.event || (kind.canHoldEvent && start != null && end != null) ? w.calendarChip?.call(q.calendar) : null;
    final chips = <Widget>[
      _chip(Icon(kindIcon(kind), size: 12, color: kindColor(kind)), kind.label, kindColor(kind)),
      if (start != null) _chip(Icon(Icons.schedule_rounded, size: 12, color: VaColors.muted), formatSpan(start, end), null),
      if (q.dueAt != null) _chip(Icon(Icons.flag_outlined, size: 12, color: VaColors.danger), 'due ${formatDay(q.dueAt!)}', null),
      if (q.priority != null) _chip(null, '!' * q.priority!, VaColors.warning),
      if (cal case (final String name, final String? hex))
        _chip(Icon(Icons.calendar_month_rounded, size: 12, color: calendarColor(hex) ?? VaColors.muted), name, null),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(spacing: 6, runSpacing: 4, children: chips),
        if (w.rollouts.isNotEmpty && w.onRollout != null) ...[
          const SizedBox(height: 6),
          // Part of the field, so a click here does not leave the editor.
          TextFieldTapRegion(
            child: Wrap(spacing: 4, runSpacing: 4, children: [
              for (final (id, name) in [(null, 'Default'), ...w.rollouts])
                _pick(name, id == (q.rollout == null ? w.rollout : w.matchRollout?.call(q.rollout!)), () => w.onRollout!(id), key: ValueKey('new-rollout-${id ?? 'default'}')),
            ]),
          ),
        ],
        const SizedBox(height: 5),
        Text('#kind  @time  ~dur  ^due  !prio  +cal${w.rollouts.isEmpty ? '' : '  ?rollout'}   ·   Tab child   ⌘↵ sibling   Esc', style: small.copyWith(fontSize: 12, color: VaColors.faint)),
      ],
    );
  }

  Widget _pick(String name, bool on, VoidCallback onTap, {Key? key}) => GestureDetector(
    key: key,
    behavior: HitTestBehavior.opaque,
    onTap: onTap,
    child: MouseRegion(
      cursor: SystemMouseCursors.click,
      child: Container(
        constraints: const BoxConstraints(maxWidth: 180),
        padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
        decoration: BoxDecoration(
          color: on ? VaColors.accentText.withValues(alpha: 0.18) : VaColors.canvas,
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: on ? VaColors.accentText : VaColors.border),
        ),
        child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 12, color: on ? VaColors.text : VaColors.muted, fontWeight: FontWeight.w600)),
      ),
    ),
  );

  Widget _chip(Widget? icon, String label, Color? color) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    decoration: BoxDecoration(color: VaColors.canvas, borderRadius: BorderRadius.circular(5), border: Border.all(color: VaColors.border)),
    child: Row(mainAxisSize: MainAxisSize.min, children: [
      if (icon != null) ...[icon, const SizedBox(width: 4)],
      Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: color ?? VaColors.text, fontWeight: FontWeight.w600))),
    ]),
  );
}
