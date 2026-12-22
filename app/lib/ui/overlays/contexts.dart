import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/providers.dart';
import '../actions.dart' show showUndo;
import '../format.dart';
import '../theme.dart';
import 'floating.dart';

Color contextColor(LetrContext c) => calendarColor(c.color) ?? VaColors.muted;

String _energy(ContextSegment s) => switch ((s.baseTier, s.tier)) {
  (final b?, final t?) when b != t => 'energy $t (usually $b)',
  (_, final t?) => 'energy $t',
  _ => '',
};

/// What the timescale's background means where the pointer is (or was tapped):
/// the context, what it is good for, and why it holds.
class ContextTip extends StatelessWidget {
  const ContextTip({super.key, required this.tip, required this.vertical, required this.size});
  final ValueNotifier<(Offset, ContextSegment)?> tip;
  final bool vertical;
  final Size size;

  static const _width = 260.0;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: tip,
    builder: (context, value, _) {
      if (value == null) return const SizedBox.shrink();
      final (at, s) = value;
      final small = TextStyle(fontSize: 12, height: 1.35, color: VaColors.muted);
      final a = s.start.toLocal(), b = s.end.toLocal();
      final facts = [
        _energy(s), ?s.location, if (s.minBlockMinutes case final m?) '$m min at a stretch',
        if (s.interruptible) 'interruptible work only', ...s.resources,
      ].where((x) => x.isNotEmpty).join(' · ');
      final name = [?s.context?.name, for (final m in s.modifiers) m.name].join(' + ');
      return Stack(children: [
        Positioned(
          left: vertical ? VaTimeAxis.gutterWidth + 8 : (at.dx - _width / 2).clamp(8.0, (size.width - _width - 8).clamp(8.0, double.infinity)),
          top: vertical ? (at.dy - 30).clamp(8.0, (size.height - 180).clamp(8.0, double.infinity)) : VaTimeAxis.rulerHeight + 8,
          width: _width,
          child: IgnorePointer(
            child: Container(
              key: const ValueKey('context-tip'),
              padding: const EdgeInsets.fromLTRB(10, 8, 10, 9),
              decoration: vaOverlayDecoration(radius: 10),
              child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  _Swatch(contextColor(s.shown)),
                  const SizedBox(width: 7),
                  Expanded(child: Text(name, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w700, color: VaColors.text))),
                ]),
                Text('${formatTime(a)}–${formatTime(b)}${facts.isEmpty ? '' : ' · $facts'}', style: small.copyWith(color: VaColors.text)),
                for (final w in s.why) Text(w, style: small),
                if (s.shown.advisory) Text('Shown only: Sessions may still go here', style: small),
              ]),
            ),
          ),
        ),
      ]);
    },
  );
}

class _Swatch extends StatelessWidget {
  const _Swatch(this.color);
  final Color color;

  @override
  Widget build(BuildContext context) => Container(width: 11, height: 11, decoration: BoxDecoration(color: color, borderRadius: BorderRadius.circular(3)));
}

/// The Contexts (E): what his time is good for, and when. Editing one shows on
/// the timescale as it is typed.
class ContextsPanel extends ConsumerWidget {
  const ContextsPanel({super.key, required this.onClose, this.width = 390, this.maxHeight = 600});
  final VoidCallback onClose;
  final double width;
  final double maxHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Container(
    key: const ValueKey('contexts-panel'),
    width: width,
    constraints: BoxConstraints(maxHeight: maxHeight),
    decoration: vaOverlayDecoration(radius: 14),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Material(
        type: MaterialType.transparency,
        child: ContextsBody(
          header: (title, action) => PanelDragArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 6, 4),
              child: Row(children: [
                const PanelGripIcon(),
                Icon(Icons.wb_twilight_rounded, size: 16, color: VaColors.accentText),
                const SizedBox(width: 8),
                Expanded(child: Text(title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: VaColors.text))),
                ?action,
                IconButton(
                  tooltip: 'Close (E)', visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.close_rounded, size: 17, color: VaColors.muted), onPressed: onClose,
                ),
              ]),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The list, or the form over one context.
class ContextsBody extends ConsumerStatefulWidget {
  const ContextsBody({super.key, required this.header});
  final Widget Function(String title, Widget? action) header;

  @override
  ConsumerState<ContextsBody> createState() => _ContextsBodyState();
}

class _ContextsBodyState extends ConsumerState<ContextsBody> {
  LetrContext? _editing;
  late final _preview = ref.read(contextPreviewProvider.notifier);

  @override
  void initState() {
    super.initState();
    _preview;
  }

  @override
  void dispose() {
    // Not while the tree is being taken down.
    final preview = _preview;
    Future.microtask(() {
      try {
        preview.set(null);
      } catch (_) {} // the app is closing
    });
    super.dispose();
  }

  void _edit(LetrContext? c) {
    setState(() => _editing = c);
    _preview.set(c == null || c.name.isNotEmpty ? c : c.copyWith(name: 'New context'));
  }

  Future<void> _apply(Change change, String said) async {
    if (change.isEmpty) return;
    final container = ProviderScope.containerOf(context, listen: false);
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (await container.read(historyProvider.notifier).apply(change) == null) showUndo(messenger, container, said);
  }

  void _new() => _edit(LetrContext(
    id: '_new', name: '', color: LetrContext.colors[ref.read(planProvider).contexts.length % LetrContext.colors.length], priority: 10, tier: 2,
    rules: const [ContextRule(start: 9 * 60, end: 11 * 60)],
  ));

  @override
  Widget build(BuildContext context) {
    final data = ref.watch(planProvider);
    final editing = _editing;
    final all = data.contexts.values.toList()..sort((a, b) {
      final c = b.priority.compareTo(a.priority);
      return c != 0 ? c : (a.tier ?? 9) != (b.tier ?? 9) ? (a.tier ?? 9).compareTo(b.tier ?? 9) : a.name.compareTo(b.name);
    });
    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (editing == null)
        widget.header('Contexts', TextButton(key: const ValueKey('context-new'), onPressed: _new, child: const Text('New', style: TextStyle(fontSize: 13))))
      else
        widget.header(editing.id == '_new' ? 'New context' : 'Edit context', null),
      Flexible(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
          child: editing != null
              ? ContextForm(
                  key: ValueKey('context-form-${editing.id}'),
                  context_: editing, others: [for (final c in all) if (c.id != editing.id) c],
                  onChanged: _preview.set,
                  onCancel: () => _edit(null),
                  onSave: (c) async {
                    final (change, _) = ref.read(editsProvider).saveContext(c.copyWith(id: c.id == '_new' ? '' : c.id, by: 'operator', reason: ''));
                    await _apply(change, 'Saved "${c.name}".');
                    if (mounted) _edit(null);
                  },
                )
              : Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (all.isEmpty)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
                      child: Text('None yet. A context says what a stretch of time is good for (place, energy, uninterrupted time, resources): fixed hours, or around events, like the hours after a coffee.',
                          style: TextStyle(fontSize: 12, color: VaColors.muted)),
                    ),
                  for (final c in all) _entry(c),
                ]),
        ),
      ),
    ]);
  }

  Widget _entry(LetrContext c) {
    final small = TextStyle(fontSize: 12, height: 1.35, color: VaColors.muted);
    final after = {for (final r in c.rules) if (ref.read(planProvider).contexts[r.after] case final x?) x.id: x.name};
    return InkWell(
      key: ValueKey('context-${c.id}'),
      onTap: () => _edit(c),
      borderRadius: BorderRadius.circular(8),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 6, 0, 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 3), child: _Swatch(contextColor(c).withValues(alpha: c.enabled ? 1 : 0.35))),
          const SizedBox(width: 9),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(c.name, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: c.enabled ? VaColors.text : VaColors.faint)),
            if (c.properties.isNotEmpty) Text(c.properties, style: small.copyWith(color: c.enabled ? VaColors.text : VaColors.faint)),
            for (final r in c.rules) Text(r.after == null ? r.text : r.text.replaceFirst('another context', '"${after[r.after] ?? '?'}"'), style: small),
            if (c.advisory) Text('Shown only: Sessions may still go here', style: small),
            if (c.by == 'tucson') Text('TUCSON${c.reason.isEmpty ? '' : ': ${c.reason}'}', style: small.copyWith(color: VaColors.accentText)),
          ])),
          Tooltip(
            message: c.enabled ? 'On' : 'Off',
            child: Transform.scale(scale: 0.7, child: Switch(
              key: ValueKey('context-on-${c.id}'),
              value: c.enabled,
              onChanged: (v) => _apply(ref.read(editsProvider).saveContext(c.copyWith(enabled: v)).$1, '"${c.name}" is ${v ? 'on' : 'off'}.'),
            )),
          ),
          IconButton(
            key: ValueKey('context-delete-${c.id}'),
            tooltip: 'Delete', visualDensity: VisualDensity.compact,
            icon: Icon(Icons.delete_outline_rounded, size: 16, color: VaColors.muted),
            onPressed: () => _apply(ref.read(editsProvider).deleteContext(c.id), 'Deleted "${c.name}".'),
          ),
        ]),
      ),
    );
  }
}

/// `20m`, `3h`, `1h30m`, `-30m` or plain minutes → minutes.
int? parseSpan(String s) {
  final t = s.trim().toLowerCase().replaceAll(' ', '');
  final m = RegExp(r'^([+-]?)(?:(\d+(?:\.\d+)?)h)?(?:(\d+)m?(?:in)?)?$').firstMatch(t);
  if (m == null || m[2] == null && m[3] == null) return null;
  final v = ((double.tryParse(m[2] ?? '') ?? 0) * 60).round() + (int.tryParse(m[3] ?? '') ?? 0);
  return m[1] == '-' ? -v : v;
}

String spanText(int minutes) {
  final m = minutes.abs();
  return '${minutes < 0 ? '-' : ''}${m >= 60 ? '${m ~/ 60}h' : ''}${m % 60 != 0 || m == 0 ? '${m % 60}m' : ''}';
}

class ContextForm extends StatefulWidget {
  const ContextForm({super.key, required this.context_, required this.others, required this.onChanged, required this.onSave, required this.onCancel});
  final LetrContext context_;
  final List<LetrContext> others;

  /// Every change that makes sense, for the timescale to show.
  final void Function(LetrContext) onChanged;
  final void Function(LetrContext) onSave;
  final VoidCallback onCancel;

  @override
  State<ContextForm> createState() => _ContextFormState();
}

class _ContextFormState extends State<ContextForm> {
  late LetrContext c = widget.context_;

  /// Fields whose text means nothing yet.
  final _bad = <String>{};

  void _set(LetrContext next) {
    setState(() => c = next);
    final shown = next.name.isEmpty ? next.copyWith(name: 'New context') : next;
    if (shown.problem == null) widget.onChanged(shown);
  }

  void _rule(int i, ContextRule r) => _set(c.copyWith(rules: [for (final (j, x) in c.rules.indexed) j == i ? r : x]));

  static final _label = TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: VaColors.muted);
  static final _text = TextStyle(fontSize: 13, color: VaColors.text);

  Widget _field(String key, String hint, String initial, bool Function(String) set, {double? width, int lines = 1}) {
    final field = TextFormField(
      key: ValueKey('context-$key'),
      initialValue: initial, style: _text, minLines: 1, maxLines: lines,
      decoration: InputDecoration(
        isDense: true, hintText: hint, hintStyle: TextStyle(fontSize: 13, color: VaColors.faint),
        contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
        enabledBorder: _bad.contains(key) ? OutlineInputBorder(borderSide: BorderSide(color: VaColors.warning)) : null,
        focusedBorder: _bad.contains(key) ? OutlineInputBorder(borderSide: BorderSide(color: VaColors.warning)) : null,
      ),
      onChanged: (s) => setState(() => set(s) ? _bad.remove(key) : _bad.add(key)),
    );
    return width == null ? field : SizedBox(width: width, child: field);
  }

  Widget _chip(String key, String text, bool on, VoidCallback tap) => InkWell(
    key: ValueKey('context-$key'),
    onTap: tap,
    borderRadius: BorderRadius.circular(6),
    child: Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 4),
      decoration: BoxDecoration(
        color: on ? VaColors.accentText.withValues(alpha: 0.16) : null,
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: on ? VaColors.accentText.withValues(alpha: 0.7) : VaColors.border),
      ),
      child: Text(text, style: TextStyle(fontSize: 12, color: on ? VaColors.text : VaColors.muted)),
    ),
  );

  Widget _pick<T>(String key, T value, List<(T, String)> options, void Function(T) set) => DropdownButton<T>(
    key: ValueKey('context-$key'), value: value, isDense: true, underline: const SizedBox.shrink(), dropdownColor: VaColors.panel, style: _text,
    items: [for (final (v, t) in options) DropdownMenuItem(value: v, child: Text(t, overflow: TextOverflow.ellipsis))],
    onChanged: (v) => v is T ? set(v) : null,
  );

  Widget _title(String t) => Padding(padding: const EdgeInsets.only(top: 12, bottom: 5), child: Text(t, style: _label));

  @override
  Widget build(BuildContext context) {
    final problem = c.problem;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const SizedBox(height: 2),
      _field('name', 'Name: deep work, after coffee', c.name, (s) {
        _set(c.copyWith(name: s.trim()));
        return true;
      }),
      _title('Colour'),
      Wrap(spacing: 6, runSpacing: 6, crossAxisAlignment: WrapCrossAlignment.center, children: [
        for (final hex in {...LetrContext.colors, c.color})
          InkWell(
            key: ValueKey('context-color-$hex'),
            onTap: () => _set(c.copyWith(color: hex)),
            child: Container(
              width: 24, height: 24,
              decoration: BoxDecoration(
                color: calendarColor(hex), borderRadius: BorderRadius.circular(6),
                border: Border.all(width: 2, color: hex == c.color ? VaColors.text : Colors.transparent),
              ),
            ),
          ),
        _field('hex', '#rrggbb', '', (s) {
          final hex = s.trim().startsWith('#') ? s.trim() : '#${s.trim()}';
          if (s.trim().isEmpty) return true;
          if (calendarColor(hex) == null) return false;
          _set(c.copyWith(color: hex));
          return true;
        }, width: 88),
      ]),
      _title('Energy'),
      Wrap(spacing: 5, runSpacing: 5, children: [
        for (var t = 1; t <= 5; t++)
          _chip('tier-$t', '$t${t == 1 ? ' peak' : t == 5 ? ' trough' : ''}', c.tier == t, () => _set(c.copyWith(tier: c.tier == t ? null : t, tierDelta: null))),
        for (final (d, t) in const [(-1, '1 better'), (-2, '2 better'), (1, '1 worse'), (2, '2 worse')])
          _chip('delta$d', t, c.tier == null && c.tierDelta == d, () => _set(c.copyWith(tierDelta: c.tierDelta == d ? null : d, tier: null))),
      ]),
      _title('Place, time, resources'),
      Row(children: [
        Expanded(child: _field('location', 'Place: home', c.location ?? '', (s) {
          _set(c.copyWith(location: s.trim().isEmpty ? null : s.trim()));
          return true;
        })),
        const SizedBox(width: 6),
        _field('min', 'At a stretch: 90m', c.minBlockMinutes == null ? '' : spanText(c.minBlockMinutes!), (s) {
          final m = parseSpan(s);
          if (s.trim().isNotEmpty && (m == null || m <= 0)) return false;
          _set(c.copyWith(minBlockMinutes: s.trim().isEmpty ? null : m));
          return true;
        }, width: 130),
      ]),
      const SizedBox(height: 6),
      _field('resources', 'Resources: laptop, quiet', c.resources.join(', '), (s) {
        _set(c.copyWith(resources: [for (final x in s.split(',')) if (x.trim().isNotEmpty) x.trim()]));
        return true;
      }),
      const SizedBox(height: 6),
      Wrap(spacing: 5, runSpacing: 5, children: [
        _chip('interruptible', 'Interruptible work only', c.interruptible == true, () => _set(c.copyWith(interruptible: c.interruptible == true ? null : true))),
        _chip('advisory', 'Shown only', c.advisory, () => _set(c.copyWith(advisory: !c.advisory))),
      ]),
      _title('When'),
      for (final (i, r) in c.rules.indexed) _ruleBox(i, r),
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: const ValueKey('context-add-rule'),
          onPressed: () => _set(c.copyWith(rules: [...c.rules, const ContextRule(type: ContextRuleType.event, match: 'coffee', fromMinutes: 20, toMinutes: 180)])),
          icon: const Icon(Icons.add_rounded, size: 16), label: const Text('Add a rule', style: TextStyle(fontSize: 12)),
        ),
      ),
      if (c.except.isNotEmpty) ...[
        _title('Not'),
        Wrap(spacing: 5, runSpacing: 5, children: [
          for (final (i, e) in c.except.indexed)
            _chip('except-$i', '${formatDateTime(e.from.toLocal())} – ${formatDateTime(e.to.toLocal())}  ×', false,
                () => _set(c.copyWith(except: [for (final (j, x) in c.except.indexed) if (j != i) x]))),
        ]),
      ],
      Row(children: [
        Expanded(child: Text('Where contexts overlap, the higher decides', style: _label)),
        const SizedBox(width: 8),
        _field('priority', '10', '${c.priority}', (s) {
          final p = int.tryParse(s.trim());
          if (p == null) return false;
          _set(c.copyWith(priority: p));
          return true;
        }, width: 56),
      ]),
      const SizedBox(height: 6),
      _field('notes', 'Notes', c.notes, (s) {
        _set(c.copyWith(notes: s.trim()));
        return true;
      }, lines: 4),
      const SizedBox(height: 8),
      Row(children: [
        Expanded(child: Text(_bad.isNotEmpty ? 'Check what is outlined' : problem ?? '', style: TextStyle(fontSize: 12, color: VaColors.warning))),
        TextButton(key: const ValueKey('context-cancel'), onPressed: widget.onCancel, child: const Text('Cancel')),
        const SizedBox(width: 4),
        FilledButton(key: const ValueKey('context-save'), onPressed: problem != null || _bad.isNotEmpty ? null : () => widget.onSave(c), child: const Text('Save')),
      ]),
    ]);
  }

  Widget _ruleBox(int i, ContextRule r) {
    // The dropdown's value: '' for events by name, else a context's id.
    final kind = switch (r.type) {
      ContextRuleType.window => 'window',
      ContextRuleType.range => 'range',
      ContextRuleType.event => r.after == null ? 'event' : 'after',
    };
    void days(String d) => _rule(i, r.copyWith(days: r.days.contains(d) ? [for (final x in r.days) if (x != d) x] : [...r.days, d]));
    bool clock(String s, ContextRule Function(int) set) {
      final t = ClockTime.parse(s);
      if (t == null) return false;
      _rule(i, set(t));
      return true;
    }

    bool span(String s, ContextRule Function(int) set) {
      final t = parseSpan(s);
      if (t == null) return false;
      _rule(i, set(t));
      return true;
    }

    final small = TextStyle(fontSize: 12, color: VaColors.muted);
    return Container(
      key: ValueKey('context-rule-$i-$kind-${c.rules.length}'),
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(8, 5, 4, 8),
      decoration: BoxDecoration(border: Border.all(color: VaColors.border), borderRadius: BorderRadius.circular(8)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Expanded(child: _pick('kind-$i', kind, [
            ('window', 'The same hours'), ('event', 'Around events'),
            if (widget.others.isNotEmpty || kind == 'after') ('after', 'After another context'),
            ('range', 'One stretch of time'),
          ], (k) {
            final now = DateTime.now(), from = DateTime(now.year, now.month, now.day, now.hour + 1);
            _bad.removeWhere((b) => b.endsWith('-$i'));
            _rule(i, switch (k) {
              'window' => ContextRule(days: r.days, start: 9 * 60, end: 11 * 60, conditions: r.conditions),
              'event' => ContextRule(type: ContextRuleType.event, days: r.days, match: 'coffee', fromMinutes: 20, toMinutes: 180, conditions: r.conditions),
              'after' => ContextRule(type: ContextRuleType.event, days: r.days, after: widget.others.first.id, toMinutes: 60, conditions: r.conditions),
              _ => ContextRule(type: ContextRuleType.range, from: from.toUtc(), to: from.add(const Duration(hours: 2)).toUtc()),
            });
          })),
          IconButton(
            key: ValueKey('context-rule-remove-$i'), visualDensity: VisualDensity.compact, tooltip: 'Remove',
            icon: Icon(Icons.close_rounded, size: 15, color: VaColors.muted),
            onPressed: () {
              _bad.removeWhere((b) => b.contains(RegExp(r'-\d+$')));
              _set(c.copyWith(rules: [for (final (j, x) in c.rules.indexed) if (j != i) x]));
            },
          ),
        ]),
        const SizedBox(height: 4),
        switch (kind) {
          'window' => Wrap(crossAxisAlignment: WrapCrossAlignment.center, children: [
            _field('start-$i', '09:00', r.start == null ? '' : ClockTime.text(r.start!), (s) => clock(s, (t) => r.copyWith(start: t)), width: 70),
            Text('  to  ', style: small),
            _field('end-$i', '11:00', r.end == null ? '' : ClockTime.text(r.end!), (s) => clock(s, (t) => r.copyWith(end: t)), width: 70),
          ]),
          'range' => Wrap(crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 4, children: [
            for (final (from, t) in [(true, r.from), (false, r.to)]) ...[
              if (!from) Text('  to  ', style: small),
              OutlinedButton(
                key: ValueKey('context-${from ? 'from' : 'to'}-$i'),
                onPressed: () async {
                  final was = (t ?? DateTime.now()).toLocal();
                  final d = await showDatePicker(context: context, initialDate: was, firstDate: DateTime(was.year - 1), lastDate: DateTime(was.year + 3));
                  if (d == null || !mounted) return;
                  final h = await showTimePicker(context: context, initialTime: TimeOfDay.fromDateTime(was));
                  if (h == null || !mounted) return;
                  final at = DateTime(d.year, d.month, d.day, h.hour, h.minute).toUtc();
                  final length = r.to == null || r.from == null ? const Duration(hours: 2) : r.to!.difference(r.from!);
                  _rule(i, from ? r.copyWith(from: at, to: at.add(length)) : r.copyWith(to: at));
                },
                style: OutlinedButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
                child: Text(t == null ? '…' : formatDateTime(t.toLocal()), style: const TextStyle(fontSize: 12)),
              ),
            ],
          ]),
          _ => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            if (kind == 'after')
              _pick<String>('after-$i', widget.others.any((o) => o.id == r.after) ? r.after! : widget.others.first.id, [for (final o in widget.others) (o.id, o.name)], (v) => _rule(i, r.copyWith(after: v)))
            else
              _field('match-$i', 'Events named: coffee, espresso', r.match ?? '', (s) {
                if (s.trim().isEmpty) return false;
                _rule(i, r.copyWith(match: s.trim()));
                return true;
              }),
            const SizedBox(height: 6),
            Wrap(crossAxisAlignment: WrapCrossAlignment.center, runSpacing: 4, children: [
              _field('fromMin-$i', '20m', spanText(r.fromMinutes), (s) => span(s, (t) => r.copyWith(fromMinutes: t)), width: 62),
              Text('  to  ', style: small),
              _field('toMin-$i', '3h', spanText(r.toMinutes), (s) => span(s, (t) => r.copyWith(toMinutes: t)), width: 62),
              Text('  after its  ', style: small),
              _pick<bool>('edge-$i', r.fromStart, const [(false, 'end'), (true, 'start')], (v) => _rule(i, r.copyWith(fromStart: v))),
            ]),
          ]),
        },
        if (kind != 'range') ...[
          const SizedBox(height: 6),
          Wrap(spacing: 4, runSpacing: 4, children: [
            for (final (d, t) in const [('shift', 'Shift'), ('off1', 'Off day 1'), ('off2', 'Off day 2')]) _chip('day-$d-$i', t, r.days.contains(d), () => days(d)),
            for (final d in ContextRule.weekdays) _chip('day-$d-$i', '${d[0].toUpperCase()}${d.substring(1)}', r.days.contains(d), () => days(d)),
          ]),
          for (final (k, x) in r.conditions.indexed) _condition(i, r, k, x),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton(
              key: ValueKey('context-add-condition-$i'),
              onPressed: () => _rule(i, r.copyWith(conditions: [...r.conditions, const ContextCondition(match: 'nap')])),
              child: Text(r.conditions.isEmpty ? 'Only if…' : 'and if…', style: const TextStyle(fontSize: 12)),
            ),
          ),
        ],
      ]),
    );
  }

  Widget _condition(int i, ContextRule r, int k, ContextCondition x) {
    void put(ContextCondition? n) => _rule(i, r.copyWith(conditions: [for (final (j, y) in r.conditions.indexed) if (j != k) y else ?n]));
    final n = r.conditions.length;
    bool clock(String s, ContextCondition Function(int?) set) {
      final t = ClockTime.parse(s);
      if (s.trim().isNotEmpty && t == null) return false;
      put(set(t));
      return true;
    }

    return Padding(
      key: ValueKey('context-condition-$i-$k-$n'),
      padding: const EdgeInsets.only(top: 6),
      child: Wrap(spacing: 4, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
        _pick<bool>('not-$i-$k', x.not, const [(false, 'if'), (true, 'if no')], (v) => put(x.copyWith(not: v))),
        _field('cond-$i-$k', 'nap, exercise', x.match, (s) {
          if (s.trim().isEmpty) return false;
          put(x.copyWith(match: s.trim()));
          return true;
        }, width: 120),
        _pick<bool>('when-$i-$k', x.sameDay, const [(false, 'earlier that day'), (true, 'begins that day')], (v) => put(x.copyWith(sameDay: v, startFrom: null, startTo: null))),
        if (x.sameDay) ...[
          _field('condFrom-$i-$k', 'from', x.startFrom == null ? '' : ClockTime.text(x.startFrom!), (s) => clock(s, (t) => x.copyWith(startFrom: t)), width: 62),
          _field('condTo-$i-$k', 'before', x.startTo == null ? '' : ClockTime.text(x.startTo!), (s) => clock(s, (t) => x.copyWith(startTo: t)), width: 62),
        ],
        InkWell(key: ValueKey('context-condition-remove-$i-$k'), onTap: () {
          _bad.removeWhere((b) => b.contains('-$i-'));
          put(null);
        }, child: Icon(Icons.close_rounded, size: 14, color: VaColors.muted)),
      ]),
    );
  }
}
