import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../data/providers.dart';
import 'theme.dart';

/// Push reminders in the app (DECISIONS.md 11/12/26, "Opt-in reminders"):
/// a node's list in the inspector and the phone event sheet, and the
/// defaults and presets in Settings. A node notifies only through its own
/// reminders, its Google Calendar popups, or the defaults that apply to it.

TextStyle get _small => TextStyle(fontSize: 12, color: VaColors.muted);

/// Quick leads (minutes) offered as one-tap chips.
const quickLeads = [5, 10, 15, 30, 60, 1440];

/// An editable list of reminders: chips (tap to edit, × to remove), quick
/// leads, a custom builder and the presets. [onChanged] null: read-only.
class ReminderListEditor extends StatelessWidget {
  const ReminderListEditor({
    super.key,
    required this.reminders,
    required this.onChanged,
    this.anchors = const [ReminderAnchor.start, ReminderAnchor.end],
    this.presets = const [],
    this.tag,
    this.keyPrefix = 'rem',
  });

  final List<Reminder> reminders;
  final ValueChanged<List<Reminder>>? onChanged;

  /// What a lead can count back from here; the first is the quick chips'.
  final List<ReminderAnchor> anchors;
  final List<ReminderPreset> presets;

  /// Shown on each chip (where they come from), e.g. "Calendar default".
  final String? tag;
  final String keyPrefix;

  void _set(List<Reminder> l) {
    // One per time and anchor: adding the same twice keeps one.
    final seen = <String>{};
    onChanged!([for (final r in l) if (seen.add(r.short)) r].take(Reminder.maxCount).toList());
  }

  @override
  Widget build(BuildContext context) {
    final edit = onChanged != null;
    final anchor = anchors.first;
    final full = reminders.length >= Reminder.maxCount;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Wrap(
          spacing: 6,
          runSpacing: 6,
          children: [
            for (final (i, r) in reminders.indexed)
              InputChip(
                key: ValueKey('$keyPrefix-chip-$i'),
                visualDensity: VisualDensity.compact,
                avatar: Icon(r.isAbsolute ? Icons.event_outlined : Icons.notifications_none_rounded, size: 15, color: VaColors.muted),
                label: Text([r.label, if (r.message != null) '“${r.message}”', ?tag].join(' · '), style: const TextStyle(fontSize: 12)),
                onPressed: edit
                    ? () async {
                        final changed = await showReminderBuilder(context, initial: r, anchors: anchors);
                        if (changed != null) _set([...reminders]..[i] = changed);
                      }
                    : null,
                onDeleted: edit ? () => _set([...reminders]..removeAt(i)) : null,
              ),
            if (reminders.isEmpty) Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text('None', style: _small)),
          ],
        ),
        if (edit && !full) ...[
          const SizedBox(height: 6),
          Wrap(
            spacing: 4,
            runSpacing: 4,
            children: [
              for (final m in quickLeads)
                if (!reminders.contains(Reminder(anchor: anchor, minutes: m)))
                  ActionChip(
                    key: ValueKey('$keyPrefix-quick-$m'),
                    visualDensity: VisualDensity.compact,
                    label: Text('+${Reminder.leadShort(m)}', style: const TextStyle(fontSize: 12)),
                    tooltip: Reminder(anchor: anchor, minutes: m).label,
                    onPressed: () => _set([...reminders, Reminder(anchor: anchor, minutes: m)]),
                  ),
              ActionChip(
                key: ValueKey('$keyPrefix-custom'),
                visualDensity: VisualDensity.compact,
                avatar: const Icon(Icons.tune_rounded, size: 15),
                label: const Text('Custom…', style: TextStyle(fontSize: 12)),
                onPressed: () async {
                  final r = await showReminderBuilder(context, anchors: anchors);
                  if (r != null) _set([...reminders, r]);
                },
              ),
              if (presets.isNotEmpty)
                PopupMenuButton<ReminderPreset>(
                  key: ValueKey('$keyPrefix-presets'),
                  tooltip: 'Apply a preset',
                  onSelected: (p) => _set([...p.reminders]),
                  itemBuilder: (_) => [
                    for (final p in presets)
                      PopupMenuItem(
                        value: p,
                        height: 34,
                        child: Text('${p.name}  ·  ${p.reminders.map((r) => r.short).join(', ')}', style: const TextStyle(fontSize: 13)),
                      ),
                  ],
                  child: Chip(
                    visualDensity: VisualDensity.compact,
                    avatar: const Icon(Icons.bookmarks_outlined, size: 15),
                    label: const Text('Preset', style: TextStyle(fontSize: 12)),
                  ),
                ),
            ],
          ),
        ],
      ],
    );
  }
}

enum _Mode { before, dayAt, at }

/// The custom reminder builder: N minutes/hours/days/weeks before the start,
/// end or due time (0: at it), N days before at HH:MM, or a date and time;
/// with an optional message. Null when cancelled.
Future<Reminder?> showReminderBuilder(BuildContext context, {Reminder? initial, List<ReminderAnchor> anchors = ReminderAnchor.values}) =>
    showDialog<Reminder>(context: context, builder: (_) => _ReminderBuilder(initial: initial, anchors: anchors));

class _ReminderBuilder extends StatefulWidget {
  const _ReminderBuilder({this.initial, required this.anchors});
  final Reminder? initial;
  final List<ReminderAnchor> anchors;

  @override
  State<_ReminderBuilder> createState() => _ReminderBuilderState();
}

class _ReminderBuilderState extends State<_ReminderBuilder> {
  static const units = {'min': 1, 'hours': 60, 'days': 1440, 'weeks': 10080};
  late _Mode mode;
  late ReminderAnchor anchor;
  late String unit;
  final amount = TextEditingController(), days = TextEditingController(), clock = TextEditingController();
  final at = TextEditingController(), message = TextEditingController();
  String? error;

  @override
  void initState() {
    super.initState();
    final r = widget.initial;
    mode = r == null ? _Mode.before : (r.isAbsolute ? _Mode.at : (r.isDayAt ? _Mode.dayAt : _Mode.before));
    anchor = r != null && !r.isAbsolute && widget.anchors.contains(r.anchor) ? r.anchor : widget.anchors.first;
    final m = r?.isBefore == true ? r!.minutes : 15;
    unit = units.entries.lastWhere((e) => m % e.value == 0 && (m >= e.value || e.value == 1)).key;
    amount.text = '${m ~/ units[unit]!}';
    days.text = '${r?.days ?? 1}';
    final c = r?.clock ?? 9 * 60;
    clock.text = '${(c ~/ 60).toString().padLeft(2, '0')}:${(c % 60).toString().padLeft(2, '0')}';
    at.text = r?.isAbsolute == true ? r!.short.split(':').take(2).join(':').replaceFirst('T', ' ') : '';
    message.text = r?.message ?? '';
  }

  /// The short form for [Reminder.parse].
  String get _short {
    final a = anchor == ReminderAnchor.start ? '' : ' ${anchor.name}';
    return switch (mode) {
      _Mode.before => () {
        final n = int.tryParse(amount.text.trim());
        if (n == null || n < 0) throw const FormatException('Amount: a whole number');
        final minutes = n * units[unit]!;
        return minutes == 0 ? anchor.name : '${Reminder.leadShort(minutes)}$a';
      }(),
      _Mode.dayAt => '${int.tryParse(days.text.trim()) ?? (throw const FormatException('Days: a whole number'))}d@${clock.text.trim()}$a',
      _Mode.at => at.text.trim().replaceFirst(' ', 'T'),
    };
  }

  void _done() {
    try {
      final msg = message.text.trim();
      final r = Reminder.parse(msg.isEmpty ? _short : '$_short: $msg');
      Navigator.pop(context, r);
    } on FormatException catch (e) {
      setState(() => error = e.message.replaceFirst('reminder: ', ''));
    }
  }

  Widget _field(TextEditingController c, String hint, {double width = 70, String? key}) => SizedBox(
    width: width,
    child: TextField(
      key: key == null ? null : ValueKey(key),
      controller: c,
      decoration: InputDecoration(hintText: hint, isDense: true),
      onSubmitted: (_) => _done(),
    ),
  );

  Widget _anchorPicker() => DropdownButton<ReminderAnchor>(
    key: const ValueKey('rem-builder-anchor'),
    value: anchor,
    isDense: true,
    dropdownColor: VaColors.panel,
    onChanged: (v) => setState(() => anchor = v ?? anchor),
    items: [
      for (final a in widget.anchors)
        DropdownMenuItem(value: a, child: Text(switch (a) { ReminderAnchor.start => 'the start', ReminderAnchor.end => 'the end', ReminderAnchor.due => 'it is due' })),
    ],
  );

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.initial == null ? 'Add reminder' : 'Edit reminder'),
    content: SizedBox(
      width: 380,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SegmentedButton<_Mode>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: _Mode.before, label: Text('Before')),
              ButtonSegment(value: _Mode.dayAt, label: Text('Day at')),
              ButtonSegment(value: _Mode.at, label: Text('Date & time')),
            ],
            selected: {mode},
            onSelectionChanged: (s) => setState(() {
              mode = s.first;
              error = null;
            }),
          ),
          const SizedBox(height: 12),
          if (mode == _Mode.before)
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 6, children: [
              _field(amount, '15', width: 56, key: 'rem-builder-amount'),
              DropdownButton<String>(
                key: const ValueKey('rem-builder-unit'),
                value: unit,
                isDense: true,
                dropdownColor: VaColors.panel,
                onChanged: (v) => setState(() => unit = v ?? unit),
                items: [for (final u in units.keys) DropdownMenuItem(value: u, child: Text(u))],
              ),
              const Text('before'),
              _anchorPicker(),
            ]),
          if (mode == _Mode.dayAt)
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 8, runSpacing: 6, children: [
              _field(days, '1', width: 44, key: 'rem-builder-days'),
              const Text('days before'),
              _anchorPicker(),
              const Text('at'),
              _field(clock, '09:00', width: 64, key: 'rem-builder-clock'),
            ]),
          if (mode == _Mode.dayAt) Padding(padding: const EdgeInsets.only(top: 4), child: Text('0 days: on the day. Singapore time.', style: _small)),
          if (mode == _Mode.at) ...[
            _field(at, '2026-12-20 14:00', width: 200, key: 'rem-builder-at'),
            Padding(padding: const EdgeInsets.only(top: 4), child: Text('Singapore time.', style: _small)),
          ],
          const SizedBox(height: 10),
          TextField(
            key: const ValueKey('rem-builder-message'),
            controller: message,
            decoration: const InputDecoration(hintText: 'Message (optional)', isDense: true),
            onSubmitted: (_) => _done(),
          ),
          if (error != null)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text(error!, style: TextStyle(fontSize: 12, color: VaColors.danger))),
        ],
      ),
    ),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(key: const ValueKey('rem-builder-done'), onPressed: _done, child: const Text('Done')),
    ],
  );
}

/// The anchors a node's reminders can count back from.
List<ReminderAnchor> anchorsFor(PlanNode n) => [
  if (n.startAt != null) ReminderAnchor.start,
  if (n.startAt != null && n.endAt != null) ReminderAnchor.end,
  if (n.dueAt != null) ReminderAnchor.due,
];

/// A node's reminders: its own (editable), else the defaults that apply
/// (shown with where they come from; editing makes them its own), and
/// Google Calendar's (read-only). Edits are plan-only: TUCSON never writes
/// reminders to Google (it would notify twice).
class NodeReminders extends ConsumerWidget {
  const NodeReminders({super.key, required this.node, this.readOnly = false});
  final PlanNode node;
  final bool readOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final settings = ref.watch(reminderSettingsProvider);
    final now = ref.watch(nowProvider);
    final anchors = anchorsFor(node);
    final own = node.reminders != null;
    final defaults = settings.defaultsFor(node);
    final google = settings.googleFor(node);
    final next = settings.remindAt(node, now.toUtc());
    void save(List<Reminder>? l) {
      if (readOnly) return;
      ref.read(historyProvider.notifier).apply(ref.read(editsProvider).updateNodes([node.copyWith(reminders: l)], label: 'Reminders'));
    }

    final edit = readOnly ? null : save;
    return Column(
      key: const ValueKey('node-reminders'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (anchors.isEmpty && !own)
          Text('Give it a start or due time to remind of it, or add a reminder at a date and time.', style: _small),
        ReminderListEditor(
          keyPrefix: 'node-rem',
          reminders: own ? node.reminders! : [for (final (r, _) in defaults) r],
          tag: own || defaults.isEmpty ? null : defaults.first.$2.label,
          anchors: anchors.isEmpty ? const [ReminderAnchor.start] : anchors,
          presets: settings.presets,
          onChanged: edit,
        ),
        if (google.isNotEmpty) ...[
          const SizedBox(height: 6),
          Wrap(spacing: 6, runSpacing: 6, children: [
            for (final (r, src) in google)
              Chip(
                visualDensity: VisualDensity.compact,
                avatar: Icon(Icons.calendar_month_rounded, size: 14, color: VaColors.muted),
                label: Text('${r.label} · ${src.label}', style: const TextStyle(fontSize: 12)),
              ),
          ]),
        ],
        const SizedBox(height: 4),
        Row(children: [
          Expanded(
            child: Text(
              next == null ? 'No notification coming.' : 'Next: ${Reminder(at: next).label}',
              key: const ValueKey('node-rem-next'),
              style: _small,
            ),
          ),
          if (!readOnly && own)
            TextButton(
              key: const ValueKey('node-rem-defaults'),
              onPressed: () => save(null),
              child: Text(defaults.isEmpty ? 'Clear' : 'Use defaults', style: const TextStyle(fontSize: 12)),
            ),
          if (!readOnly && !own && defaults.isNotEmpty)
            TextButton(
              key: const ValueKey('node-rem-none'),
              onPressed: () => save(const []),
              child: const Text('None for this', style: TextStyle(fontSize: 12)),
            ),
        ]),
      ],
    );
  }
}

/// Settings → Reminders: TUCSON's default reminders per calendar and
/// whether each calendar's Google defaults count, the Session and deadline
/// defaults, and the presets.
class ReminderSettingsPanel extends ConsumerWidget {
  const ReminderSettingsPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final s = ref.watch(reminderSettingsProvider);
    final calendars = ref.watch(calendarsProvider);
    final signedIn = ref.watch(uidProvider) != null;
    Future<void> save(ReminderSettings next) async {
      if (!await saveReminderSettings(ref, next) && context.mounted) {
        ScaffoldMessenger.maybeOf(context)?.showSnackBar(const SnackBar(content: Text('Sign in to change reminders.')));
      }
    }

    Widget head(String t) => Padding(
      padding: const EdgeInsets.only(top: 14, bottom: 6),
      child: Text(t.toUpperCase(), style: TextStyle(fontSize: 12, letterSpacing: 0.9, fontWeight: FontWeight.w700, color: VaColors.faint)),
    );
    final edit = signedIn;
    return Column(
      key: const ValueKey('reminder-settings'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        head('Reminders'),
        Text('Only what has reminders notifies: its own, its Google Calendar reminders, or these defaults.', style: _small),
        head('Events, by calendar'),
        if (calendars.isEmpty) Text('No calendars yet (the calendar sync has not run).', style: _small),
        for (final c in calendars) ...[
          Padding(
            padding: const EdgeInsets.only(top: 8, bottom: 4),
            child: Row(children: [
              Container(width: 10, height: 10, decoration: BoxDecoration(color: calendarColor(c.color) ?? VaColors.muted, shape: BoxShape.circle)),
              const SizedBox(width: 8),
              Expanded(child: Text(c.name, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: VaColors.text))),
            ]),
          ),
          ReminderListEditor(
            keyPrefix: 'cal-${c.id}',
            reminders: s.calendars[c.id] ?? const [],
            presets: s.presets,
            onChanged: edit
                ? (l) => save(s.copyWith(calendars: {...s.calendars}..[c.id] = l))
                : null,
          ),
          if ((s.googleCalendarDefaults[c.id] ?? const []).isNotEmpty)
            SwitchListTile(
              key: ValueKey('cal-${c.id}-google'),
              dense: true,
              contentPadding: EdgeInsets.zero,
              title: Text(
                "Also its Google default reminders (${[for (final m in s.googleCalendarDefaults[c.id]!) Reminder.leadShort(m)].join(', ')})",
                style: const TextStyle(fontSize: 12),
              ),
              value: s.googleDefaults.contains(c.id),
              onChanged: edit
                  ? (on) => save(s.copyWith(googleDefaults: on ? {...s.googleDefaults, c.id} : ({...s.googleDefaults}..remove(c.id))))
                  : null,
            ),
        ],
        head('Sessions (not on the calendar yet)'),
        ReminderListEditor(
          keyPrefix: 'sessions',
          reminders: s.sessions,
          presets: s.presets,
          anchors: const [ReminderAnchor.start],
          onChanged: edit ? (l) => save(s.copyWith(sessions: l)) : null,
        ),
        head('Deadlines'),
        ReminderListEditor(
          keyPrefix: 'deadlines',
          reminders: s.deadlines,
          anchors: const [ReminderAnchor.due],
          onChanged: edit ? (l) => save(s.copyWith(deadlines: l)) : null,
        ),
        head('Presets'),
        for (final (i, p) in s.presets.indexed) ...[
          Row(children: [
            Expanded(child: Text(p.name, style: TextStyle(fontSize: 13, color: VaColors.text))),
            if (edit)
              IconButton(
                tooltip: 'Delete preset',
                visualDensity: VisualDensity.compact,
                icon: Icon(Icons.delete_outline_rounded, size: 17, color: VaColors.muted),
                onPressed: () => save(s.copyWith(presets: [...s.presets]..removeAt(i))),
              ),
          ]),
          ReminderListEditor(
            keyPrefix: 'preset-$i',
            reminders: p.reminders,
            onChanged: edit ? (l) => save(s.copyWith(presets: [...s.presets]..[i] = p.copyWith(reminders: l))) : null,
          ),
          const SizedBox(height: 6),
        ],
        if (edit)
          TextButton.icon(
            key: const ValueKey('preset-add'),
            icon: const Icon(Icons.add_rounded, size: 17),
            label: const Text('Add preset'),
            onPressed: () async {
              final name = await _askName(context);
              if (name != null) save(s.copyWith(presets: [...s.presets, ReminderPreset(name: name)]));
            },
          ),
      ],
    );
  }

  static Future<String?> _askName(BuildContext context) {
    final c = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('New preset'),
        content: TextField(
          key: const ValueKey('preset-name'),
          controller: c,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'e.g. Meeting'),
          onSubmitted: (v) => Navigator.pop(context, v.trim().isEmpty ? null : v.trim()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          FilledButton(
            key: const ValueKey('preset-name-ok'),
            onPressed: () => Navigator.pop(context, c.text.trim().isEmpty ? null : c.text.trim()),
            child: const Text('Add'),
          ),
        ],
      ),
    );
  }
}
