import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/google_calendar.dart';
import '../../data/providers.dart';
import '../actions.dart';
import '../format.dart';
import '../theme.dart';
import '../reminders.dart';
import '../overlays/rollouts.dart' show RolloutChoice;
import 'phone_edit.dart';

/// An Event on a phone, as a low panel under the canvas so the Event and
/// its grab handles stay in view: its title, its times (typed: "930",
/// "9:30", "21:30", "9p"; days with ‹ ›), whether it is all day, and its
/// calendar. Save writes Google Calendar first, then the plan, as on the
/// desktop (refused when the event changed there since the last sync).
/// Delete offers Undo, as there is no ⌘Z. The times follow [live]: a handle
/// dragged on the canvas shows here as it moves.
class PhoneEventSheet extends ConsumerStatefulWidget {
  const PhoneEventSheet({super.key, required this.live, required this.canvas, required this.onClose});

  /// The open Event (its times change as its handles are dragged).
  final ValueNotifier<PhoneEdit?> live;
  final PlanCanvas canvas;
  final VoidCallback onClose;

  @override
  ConsumerState<PhoneEventSheet> createState() => _PhoneEventSheetState();
}

class _PhoneEventSheetState extends ConsumerState<PhoneEventSheet> {
  static const _none = '__none__';
  late final PhoneEdit opened;
  late final TextEditingController title;
  final startText = TextEditingController(), endText = TextEditingController();
  final startFocus = FocusNode(), endFocus = FocusNode();
  late DateTime start, end;
  late bool allDay;
  late String calendarId;

  /// The Rollouts it is in (none: Default).
  late List<String> rollouts;
  String? error, startError, endError;
  bool busy = false;
  bool remindersOpen = false;

  String _remindersSummary(PlanNode n) {
    final next = ref.watch(reminderSettingsProvider).remindAt(n, ref.watch(nowProvider));
    return next == null ? 'None' : 'Next ${formatDateTime(next.toLocal())}';
  }

  PlanNode? get node => opened.nodeId == null ? null : ref.read(planProvider).nodes[opened.nodeId];
  bool get isNew => opened.isNew;

  static bool _midnight(DateTime t) => t.hour == 0 && t.minute == 0;
  static DateTime _day(DateTime t) => DateTime(t.year, t.month, t.day);

  @override
  void initState() {
    super.initState();
    opened = widget.live.value!;
    final n = node;
    title = TextEditingController(text: n?.title ?? '');
    start = opened.start.toLocal();
    end = opened.end.toLocal();
    allDay = _midnight(start) && _midnight(end) && end.difference(start).inHours >= 24;
    final calendars = ref.read(calendarsProvider);
    rollouts = n?.rollouts ?? [?ref.read(focusedRolloutProvider)?.id];
    calendarId = n != null
        ? ((n.isFromCalendar || n.rollouts.isNotEmpty) && n.calendarId != null ? n.calendarId! : _none)
        : (LastCalendar.of(calendars)?.id ?? _none);
    _showTimes();
    startFocus.addListener(() => _blur(startFocus, true));
    endFocus.addListener(() => _blur(endFocus, false));
    widget.live.addListener(_onLive);
  }

  @override
  void dispose() {
    widget.live.removeListener(_onLive);
    for (final c in [title, startText, endText]) {
      c.dispose();
    }
    startFocus.dispose();
    endFocus.dispose();
    super.dispose();
  }

  /// A handle dragged on the canvas (or a write refused): its times here.
  void _onLive() {
    final e = widget.live.value;
    if (!mounted || e == null || e.seq != opened.seq) return;
    final s = e.start.toLocal(), en = e.end.toLocal();
    if (s == start && en == end) return;
    setState(() {
      start = s;
      end = en;
      startError = endError = null;
      _showTimes();
    });
  }

  /// Tells the canvas (a new Event's draft, the handles).
  void _publish() {
    final e = widget.live.value;
    if (e != null && e.seq == opened.seq && end.isAfter(start)) widget.live.value = e.withTimes(start, end);
  }

  void _showTimes() {
    if (!startFocus.hasFocus) startText.text = formatTime(start);
    if (!endFocus.hasFocus) endText.text = formatTime(end);
  }

  void _blur(FocusNode f, bool isStart) {
    if (f.hasFocus) return;
    final c = isStart ? startText : endText;
    if (parseClock(c.text) != null) c.text = formatTime(isStart ? start : end);
  }

  /// Typed: start keeps the length; end changes it.
  void _typed(String text, bool isStart) {
    final t = parseClock(text);
    setState(() {
      if (t == null) {
        if (isStart) {
          startError = text.trim().isEmpty ? null : "Can't read that time";
        } else {
          endError = text.trim().isEmpty ? null : "Can't read that time";
        }
        return;
      }
      if (isStart) {
        startError = null;
        final length = end.difference(start);
        start = DateTime(start.year, start.month, start.day, t.hour, t.minute);
        end = start.add(length);
        if (!endFocus.hasFocus) endText.text = formatTime(end);
      } else {
        end = DateTime(end.year, end.month, end.day, t.hour, t.minute);
      }
      endError = end.isAfter(start) ? null : 'Ends before it starts';
    });
    _publish();
  }

  /// ‹ › on a day: start keeps the length; end changes it.
  void _stepDay(bool isStart, int days) {
    setState(() {
      if (isStart) {
        final length = end.difference(start);
        start = DateTime(start.year, start.month, start.day + days, start.hour, start.minute);
        end = start.add(length);
      } else {
        final next = DateTime(end.year, end.month, end.day + days, end.hour, end.minute);
        if (next.isAfter(start)) end = next;
      }
      endError = end.isAfter(start) ? null : 'Ends before it starts';
      _showTimes();
    });
    _publish();
  }

  void _setAllDay(bool v) {
    setState(() {
      allDay = v;
      if (v) {
        start = _day(start);
        final last = _day(end.isAfter(start) ? end.subtract(const Duration(minutes: 1)) : start);
        end = last.add(const Duration(days: 1));
      } else {
        start = _day(start).add(const Duration(hours: 9));
        end = start.add(const Duration(hours: 1));
      }
      startError = endError = null;
      _showTimes();
    });
    _publish();
  }

  static bool _same(List<String> a, List<String> b) => a.length == b.length && a.toSet().containsAll(b);

  Future<void> _pickRollouts() async {
    final picked = await showDialog<List<String>>(
      context: context,
      builder: (context) {
        var chosen = rollouts;
        return StatefulBuilder(builder: (context, set) => AlertDialog(
          backgroundColor: VaColors.panel,
          title: Text('Rollout', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: VaColors.text)),
          content: SingleChildScrollView(child: RolloutChoice(chosen: chosen, onChanged: (l) => set(() => chosen = l))),
          actions: [FilledButton(key: const ValueKey('event-rollout-ok'), onPressed: () => Navigator.of(context).pop(chosen), child: const Text('OK'))],
        ));
      },
    );
    if (picked != null && mounted) setState(() => rollouts = picked);
  }

  CalendarInfo? get _calendar => calendarId == _none ? null : ref.read(calendarsProvider).where((c) => c.id == calendarId).firstOrNull;

  Future<void> _save() async {
    final text = title.text.trim();
    if (text.isEmpty) return setState(() => error = 'Give it a title.');
    if (startError != null || endError != null) return setState(() => error = 'Fix the times first.');
    if (!end.isAfter(start)) return setState(() => error = 'The end must be after the start.');
    setState(() {
      busy = true;
      error = null;
    });
    final history = ref.read(historyProvider.notifier);
    Object? e;
    final n = node;
    if (isNew) {
      final cal = _calendar;
      final (change, id) = ref.read(eventEditsProvider).create(
        title: text,
        canvasId: widget.canvas.id,
        x: start.millisecondsSinceEpoch.toDouble(),
        y: opened.laneY,
        startAt: start,
        endAt: end,
        calendar: cal,
        place: !widget.canvas.showAllTimed,
        rollouts: rollouts,
      );
      e = await history.apply(change);
      if (e == null) {
        LastCalendar.set(cal);
        ref.read(selectionProvider.notifier).nodes({id});
      }
    } else if (n == null) {
      e = 'It is gone from the plan.';
    } else {
      final updated = n.copyWith(title: text, startAt: start, endAt: end);
      if (updated != n) e = await history.applyFrom(() => ref.read(eventEditsProvider).update(n, updated, label: 'Edit'));
      final from = n.isFromCalendar || n.rollouts.isNotEmpty ? n.calendarId : null;
      final to = calendarId == _none ? null : calendarId;
      if (e == null && from != to) {
        final cal = _calendar;
        e = await history.applyFrom(() => ref.read(eventEditsProvider).setCalendar(updated, cal));
        if (e == null) LastCalendar.set(cal);
      }
      if (e == null && !_same(rollouts, n.rollouts)) {
        // On top of what was just written.
        for (var i = 0; i < 40 && mounted; i++) {
          final now = node;
          if (now != null && now.title == text && now.startAt == start && now.endAt == end && (from == to || (now.isFromCalendar ? now.calendarId : null) == to || now.rollouts.isNotEmpty && now.calendarId == to)) break;
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
        if (!mounted) return;
        e = await history.applyFrom(() async {
          final r = await ref.read(eventEditsProvider).following(ref.read(editsProvider).setRollouts({n.id}, rollouts));
          return r.change;
        });
      }
    }
    if (!mounted) return;
    if (e != null) {
      ref.read(historyProvider.notifier).clearError(); // shown here, not twice
      setState(() {
        busy = false;
        error = e is CalendarWriteError ? e.message : '$e';
      });
      return;
    }
    widget.onClose();
  }

  Future<void> _delete() async {
    final n = node;
    if (n == null) return widget.onClose();
    setState(() => busy = true);
    final messenger = ScaffoldMessenger.of(context);
    final container = ProviderScope.containerOf(context, listen: false);
    final history = ref.read(historyProvider.notifier);
    final e = await history.applyFrom(() => ref.read(eventEditsProvider).delete({n.id}));
    if (!mounted) return;
    if (e != null) {
      history.clearError();
      setState(() {
        busy = false;
        error = e is CalendarWriteError ? e.message : '$e';
      });
      return;
    }
    ref.read(selectionProvider.notifier).clear();
    widget.onClose();
    showUndo(messenger, container, 'Deleted "${n.title}"${n.isFromCalendar ? ' (also from Google Calendar)' : ''}');
  }

  /// Off the schedule and Google Calendar, into Processing.
  Future<void> _unschedule() async {
    final n = node;
    if (n == null) return widget.onClose();
    setState(() => busy = true);
    final e = await unscheduleNodes(context, ref, {n.id});
    if (!mounted) return;
    if (e != null) {
      ref.read(historyProvider.notifier).clearError(); // shown here, not twice
      setState(() {
        busy = false;
        error = '$e';
      });
      return;
    }
    ref.read(selectionProvider.notifier).clear();
    widget.onClose();
  }

  Widget _when(String label, bool isStart) {
    final t = isStart ? start : (allDay ? end.subtract(const Duration(days: 1)) : end);
    final which = isStart ? 'start' : 'end';
    final err = isStart ? startError : endError;
    final text = isStart ? startText : endText;
    final parsed = parseClock(text.text);
    final hint = err == null && parsed != null && text.text.trim() != formatTime(t) ? '→ ${formatTime(t)}' : null;
    return Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(width: 44, child: Padding(padding: const EdgeInsets.only(top: 12), child: Text(label, style: TextStyle(fontSize: 13, color: VaColors.muted)))),
      IconButton(
        key: ValueKey('event-$which-prev'),
        visualDensity: VisualDensity.compact,
        onPressed: busy ? null : () => _stepDay(isStart, -1),
        icon: const Icon(Icons.chevron_left_rounded),
      ),
      Expanded(
        child: Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(formatDay(t), key: ValueKey('event-$which-date'), textAlign: TextAlign.center, style: TextStyle(fontSize: 15, color: VaColors.text)),
        ),
      ),
      IconButton(
        key: ValueKey('event-$which-next'),
        visualDensity: VisualDensity.compact,
        onPressed: busy ? null : () => _stepDay(isStart, 1),
        icon: const Icon(Icons.chevron_right_rounded),
      ),
      if (!allDay)
        SizedBox(
          width: 112,
          child: TextField(
            key: ValueKey('event-$which-time'),
            controller: text,
            focusNode: isStart ? startFocus : endFocus,
            enabled: !busy,
            keyboardType: TextInputType.datetime,
            textInputAction: TextInputAction.done,
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600, color: VaColors.text),
            decoration: InputDecoration(
              isDense: true,
              errorText: err,
              helperText: hint,
              errorMaxLines: 2,
            ),
            onTap: () => text.selection = TextSelection(baseOffset: 0, extentOffset: text.text.length),
            onChanged: (v) => _typed(v, isStart),
          ),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final calendars = [for (final c in ref.watch(calendarsProvider)) if (c.writable || c.id == calendarId) c];
    final n = isNew ? null : ref.watch(planProvider).nodes[opened.nodeId];
    if (!isNew) {
      // Its times changed elsewhere (undo, a sync): here too.
      ref.listen<(DateTime?, DateTime?)>(planProvider.select((d) => (d.nodes[opened.nodeId]?.startAt, d.nodes[opened.nodeId]?.endAt)), (prev, next) {
        final (s, e) = next;
        if (s == null || e == null || prev == next) return;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final live = widget.live.value;
          if (mounted && live != null && live.seq == opened.seq) widget.live.value = live.withTimes(s, e);
        });
      });
    }
    final recurring = n != null && isRecurringInstance(n.eventId);
    return Material(
      color: VaColors.panel,
      elevation: 12,
      borderRadius: const BorderRadius.vertical(top: Radius.circular(16)),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 10, 16, 10),
        child: Column(
          key: const ValueKey('phone-event-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(isNew ? 'New event' : 'Event', style: TextStyle(fontSize: 13, letterSpacing: 0.8, fontWeight: FontWeight.w700, color: VaColors.faint)),
            const SizedBox(height: 4),
            TextField(
              key: const ValueKey('event-title'),
              controller: title,
              autofocus: isNew,
              enabled: !busy,
              textInputAction: TextInputAction.done,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: VaColors.text),
              decoration: const InputDecoration(hintText: 'Title', isDense: true),
              onSubmitted: (_) => _save(),
            ),
            _when('Start', true),
            _when('End', false),
            Row(children: [
              Text('All day', style: TextStyle(fontSize: 13, color: VaColors.muted)),
              Switch(key: const ValueKey('event-allday'), value: allDay, onChanged: busy ? null : _setAllDay),
              const SizedBox(width: 8),
              Expanded(
                child: DropdownButton<String>(
                  key: const ValueKey('event-calendar'),
                  value: calendarId,
                  isExpanded: true,
                  dropdownColor: VaColors.panel,
                  onChanged: busy || recurring ? null : (v) => setState(() => calendarId = v ?? _none),
                  items: [
                    for (final c in calendars)
                      DropdownMenuItem(
                        value: c.id,
                        child: Row(children: [
                          Container(width: 10, height: 10, decoration: BoxDecoration(color: calendarColor(c.color) ?? VaColors.muted, shape: BoxShape.circle)),
                          const SizedBox(width: 8),
                          Flexible(child: Text(c.name, overflow: TextOverflow.ellipsis, style: TextStyle(color: VaColors.text))),
                        ]),
                      ),
                    DropdownMenuItem(value: _none, child: Text('No calendar (plan only)', style: TextStyle(color: VaColors.muted))),
                  ],
                ),
              ),
            ]),
            if (ref.watch(planProvider).rollouts case final all when all.isNotEmpty)
              InkWell(
                key: const ValueKey('event-rollout'),
                onTap: busy ? null : _pickRollouts,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(children: [
                    Icon(Icons.alt_route_rounded, size: 16, color: VaColors.muted),
                    const SizedBox(width: 6),
                    Text('Rollout', style: TextStyle(fontSize: 13, color: VaColors.muted)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(rollouts.isEmpty ? 'Default' : [for (final id in rollouts) ?all[id]?.name].join(', '),
                          textAlign: TextAlign.right, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: rollouts.isEmpty ? VaColors.muted : VaColors.text)),
                    ),
                    Icon(Icons.expand_more, size: 18, color: VaColors.muted),
                  ]),
                ),
              ),
            if (n != null) ...[
              // One line on a phone (the sheet stays low); tap to open the full editor.
              InkWell(
                key: const ValueKey('sheet-reminders'),
                onTap: () => setState(() => remindersOpen = !remindersOpen),
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 6),
                  child: Row(children: [
                    Icon(Icons.notifications_none, size: 16, color: VaColors.muted),
                    const SizedBox(width: 6),
                    Text('Reminders', style: TextStyle(fontSize: 13, color: VaColors.muted)),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(_remindersSummary(n),
                          textAlign: TextAlign.right, maxLines: 1, overflow: TextOverflow.ellipsis,
                          style: TextStyle(fontSize: 13, color: VaColors.muted)),
                    ),
                    Icon(remindersOpen ? Icons.expand_less : Icons.expand_more, size: 18, color: VaColors.muted),
                  ]),
                ),
              ),
              if (remindersOpen) NodeReminders(node: n),
            ],
            if (recurring)
              Text('Repeats: changes apply to this event; its calendar is changed in Google Calendar.',
                  style: TextStyle(fontSize: 12, color: VaColors.muted)),
            if (error != null)
              Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, key: const ValueKey('event-error'), style: TextStyle(fontSize: 13, color: VaColors.danger))),
            const SizedBox(height: 6),
            Row(children: [
              if (!isNew)
                IconButton(
                  key: const ValueKey('event-delete'),
                  tooltip: 'Delete',
                  onPressed: busy ? null : _delete,
                  icon: Icon(Icons.delete_outline_rounded, size: 20, color: VaColors.danger),
                ),
              Expanded(
                child: isNew
                    ? const SizedBox()
                    : Align(
                        alignment: Alignment.centerLeft,
                        child: TextButton(
                          key: const ValueKey('event-unschedule'),
                          onPressed: busy ? null : _unschedule,
                          child: const Text('Unschedule', maxLines: 1, overflow: TextOverflow.ellipsis),
                        ),
                      ),
              ),
              TextButton(key: const ValueKey('event-cancel'), onPressed: busy ? null : widget.onClose, child: const Text('Cancel')),
              const SizedBox(width: 4),
              FilledButton(
                key: const ValueKey('event-save'),
                onPressed: busy ? null : _save,
                child: busy ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)) : const Text('Save'),
              ),
            ]),
          ],
        ),
      ),
    );
  }
}
