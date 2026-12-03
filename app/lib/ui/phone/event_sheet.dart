import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/google_calendar.dart';
import '../../data/providers.dart';
import '../format.dart';
import '../theme.dart';

/// An Event on a phone: its title, times (the platform's date and time
/// pickers), whether it is all day, and its calendar; Save writes Google
/// Calendar first, then the plan, as on the desktop (refused when the event
/// changed there since the last sync). Delete offers Undo, as there is no ⌘Z.
class PhoneEventSheet extends ConsumerStatefulWidget {
  const PhoneEventSheet({super.key, this.node, this.start, this.end, required this.canvas, this.laneY = 0});

  /// The Event to edit; null makes a new one from [start]–[end].
  final PlanNode? node;
  final DateTime? start, end;
  final PlanCanvas canvas;
  final double laneY;

  static Future<void> show(BuildContext context, {PlanNode? node, DateTime? start, DateTime? end, required PlanCanvas canvas, double laneY = 0}) =>
      showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        backgroundColor: VaColors.panel,
        builder: (_) => Padding(
          padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(context).bottom),
          child: PhoneEventSheet(node: node, start: start, end: end, canvas: canvas, laneY: laneY),
        ),
      );

  @override
  ConsumerState<PhoneEventSheet> createState() => _PhoneEventSheetState();
}

class _PhoneEventSheetState extends ConsumerState<PhoneEventSheet> {
  static const _none = '__none__';
  late final TextEditingController title;
  late DateTime start, end;
  late bool allDay;
  late String calendarId;
  String? error;
  bool busy = false;

  bool get isNew => widget.node == null;

  static bool _midnight(DateTime t) => t.hour == 0 && t.minute == 0;
  static DateTime _day(DateTime t) => DateTime(t.year, t.month, t.day);

  @override
  void initState() {
    super.initState();
    final n = widget.node;
    title = TextEditingController(text: n?.title ?? '');
    start = (n?.startAt ?? widget.start ?? DateTime.now()).toLocal();
    end = (n?.endAt ?? widget.end ?? start.add(const Duration(hours: 1))).toLocal();
    allDay = _midnight(start) && _midnight(end) && end.difference(start).inHours >= 24;
    final calendars = ref.read(calendarsProvider);
    calendarId = n != null
        ? (n.isFromCalendar && n.calendarId != null ? n.calendarId! : _none)
        : (LastCalendar.of(calendars)?.id ?? _none);
  }

  @override
  void dispose() {
    title.dispose();
    super.dispose();
  }

  Future<void> _pickDate(bool isStart) async {
    final current = isStart ? start : (allDay ? end.subtract(const Duration(days: 1)) : end);
    final d = await showDatePicker(context: context, initialDate: current, firstDate: DateTime(2000), lastDate: DateTime(2100));
    if (d == null) return;
    setState(() {
      if (isStart) {
        final length = end.difference(start);
        start = DateTime(d.year, d.month, d.day, start.hour, start.minute);
        end = start.add(length);
      } else {
        end = allDay ? _day(d).add(const Duration(days: 1)) : DateTime(d.year, d.month, d.day, end.hour, end.minute);
      }
    });
  }

  Future<void> _pickTime(bool isStart) async {
    final current = isStart ? start : end;
    final t = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(current));
    if (t == null) return;
    setState(() {
      if (isStart) {
        final length = end.difference(start);
        start = DateTime(start.year, start.month, start.day, t.hour, t.minute);
        end = start.add(length);
      } else {
        end = DateTime(end.year, end.month, end.day, t.hour, t.minute);
      }
    });
  }

  void _setAllDay(bool v) => setState(() {
    allDay = v;
    if (v) {
      start = _day(start);
      final last = _day(end.isAfter(start) ? end.subtract(const Duration(minutes: 1)) : start);
      end = last.add(const Duration(days: 1));
    } else {
      start = _day(start).add(const Duration(hours: 9));
      end = start.add(const Duration(hours: 1));
    }
  });

  CalendarInfo? get _calendar => calendarId == _none ? null : ref.read(calendarsProvider).where((c) => c.id == calendarId).firstOrNull;

  Future<void> _save() async {
    final text = title.text.trim();
    if (text.isEmpty) return setState(() => error = 'Give it a title.');
    if (!end.isAfter(start)) return setState(() => error = 'The end must be after the start.');
    setState(() {
      busy = true;
      error = null;
    });
    final history = ref.read(historyProvider.notifier);
    Object? e;
    final n = widget.node;
    if (n == null) {
      final cal = _calendar;
      final (change, id) = ref.read(eventEditsProvider).create(
        title: text,
        canvasId: widget.canvas.id,
        x: start.millisecondsSinceEpoch.toDouble(),
        y: widget.laneY,
        startAt: start,
        endAt: end,
        calendar: cal,
        place: !widget.canvas.showAllTimed,
      );
      e = await history.apply(change);
      if (e == null) {
        LastCalendar.set(cal);
        ref.read(selectionProvider.notifier).nodes({id});
      }
    } else {
      final updated = n.copyWith(title: text, startAt: start, endAt: end);
      if (updated != n) e = await history.applyFrom(() => ref.read(eventEditsProvider).update(n, updated, label: 'Edit'));
      final from = n.isFromCalendar ? n.calendarId : null;
      final to = calendarId == _none ? null : calendarId;
      if (e == null && from != to) {
        final cal = _calendar;
        e = await history.applyFrom(() => ref.read(eventEditsProvider).setCalendar(updated, cal));
        if (e == null) LastCalendar.set(cal);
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
    Navigator.of(context).pop();
  }

  Future<void> _delete() async {
    final n = widget.node!;
    setState(() => busy = true);
    final messenger = ScaffoldMessenger.of(context);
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
    Navigator.of(context).pop();
    messenger.showSnackBar(SnackBar(
      content: Text('Deleted "${n.title}"${n.isFromCalendar ? ' (also from Google Calendar)' : ''}'),
      duration: const Duration(seconds: 6),
      action: SnackBarAction(label: 'Undo', onPressed: history.undo),
    ));
  }

  Widget _when(String label, bool isStart) {
    final t = isStart ? start : (allDay ? end.subtract(const Duration(days: 1)) : end);
    final style = TextStyle(fontSize: 15, color: VaColors.text);
    return Row(children: [
      SizedBox(width: 72, child: Text(label, style: TextStyle(fontSize: 13, color: VaColors.muted))),
      Expanded(
        child: TextButton(
          key: ValueKey('event-${isStart ? 'start' : 'end'}-date'),
          style: TextButton.styleFrom(alignment: Alignment.centerLeft),
          onPressed: busy ? null : () => _pickDate(isStart),
          child: Text(formatDay(t), style: style),
        ),
      ),
      if (!allDay)
        TextButton(
          key: ValueKey('event-${isStart ? 'start' : 'end'}-time'),
          onPressed: busy ? null : () => _pickTime(isStart),
          child: Text(formatTime(t), style: style),
        ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final calendars = [for (final c in ref.watch(calendarsProvider)) if (c.writable || c.id == calendarId) c];
    final recurring = widget.node != null && isRecurringInstance(widget.node!.eventId);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
        child: Column(
          key: const ValueKey('phone-event-sheet'),
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(isNew ? 'New event' : 'Event', style: TextStyle(fontSize: 13, letterSpacing: 0.8, fontWeight: FontWeight.w700, color: VaColors.faint)),
            const SizedBox(height: 8),
            TextField(
              key: const ValueKey('event-title'),
              controller: title,
              autofocus: isNew,
              enabled: !busy,
              textInputAction: TextInputAction.done,
              style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: VaColors.text),
              decoration: const InputDecoration(hintText: 'Title'),
              onSubmitted: (_) => _save(),
            ),
            const SizedBox(height: 8),
            SwitchListTile(
              key: const ValueKey('event-allday'),
              contentPadding: EdgeInsets.zero,
              title: Text('All day', style: TextStyle(fontSize: 15, color: VaColors.text)),
              value: allDay,
              onChanged: busy ? null : _setAllDay,
            ),
            _when('Start', true),
            _when('End', false),
            const SizedBox(height: 4),
            Row(children: [
              SizedBox(width: 72, child: Text('Calendar', style: TextStyle(fontSize: 13, color: VaColors.muted))),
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
            if (recurring)
              Text('Repeats: changes apply to this event; its calendar is changed in Google Calendar.',
                  style: TextStyle(fontSize: 12, color: VaColors.muted)),
            if (error != null)
              Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, key: const ValueKey('event-error'), style: TextStyle(fontSize: 13, color: VaColors.danger))),
            const SizedBox(height: 14),
            Row(children: [
              if (!isNew)
                TextButton.icon(
                  key: const ValueKey('event-delete'),
                  style: TextButton.styleFrom(foregroundColor: VaColors.danger),
                  onPressed: busy ? null : _delete,
                  icon: const Icon(Icons.delete_outline_rounded, size: 18),
                  label: const Text('Delete'),
                ),
              const Spacer(),
              TextButton(onPressed: busy ? null : () => Navigator.of(context).pop(), child: const Text('Cancel')),
              const SizedBox(width: 8),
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
