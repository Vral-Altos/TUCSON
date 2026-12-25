import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/platform/browser.dart';
import '../../data/providers.dart';
import '../actions.dart';
import '../format.dart';
import '../reminders.dart';
import '../theme.dart';
import 'floating.dart';
import 'refs.dart';
import 'rollouts.dart';

/// The details of the one selected node or link, beside the canvas. Every
/// field saves on Enter or when it loses focus; Esc in a field restores it.
class Inspector extends ConsumerWidget {
  const Inspector({super.key, required this.onFocusNode, this.readOnly = false, this.width = 320});

  /// Select and show another node (from a relation).
  final void Function(String nodeId) onFocusNode;
  final bool readOnly;
  final double width;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sel = ref.watch(selectionProvider);
    final data = ref.watch(planProvider);
    Widget? body;
    if (sel.singleNode != null && data.nodes[sel.singleNode] != null) {
      body = _NodePanel(key: ValueKey('n-${sel.singleNode}'), node: data.nodes[sel.singleNode]!, onFocusNode: onFocusNode, readOnly: readOnly);
    } else if (sel.singleLink != null && data.links[sel.singleLink] != null) {
      body = _LinkPanel(key: ValueKey('l-${sel.singleLink}'), link: data.links[sel.singleLink]!, onFocusNode: onFocusNode, readOnly: readOnly);
    } else if (sel.nodes.length > 1) {
      body = _MultiPanel(ids: sel.nodes);
    }
    if (body == null) return const SizedBox.shrink();
    return Container(
      width: width,
      constraints: const BoxConstraints(maxHeight: 720),
      decoration: vaOverlayDecoration(radius: 14),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(14),
        child: Material(
          type: MaterialType.transparency,
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            const PanelGripBar(),
            Flexible(child: SingleChildScrollView(padding: const EdgeInsets.all(14), child: body)),
          ]),
        ),
      ),
    );
  }
}

Widget _label(String text) => Padding(
  padding: const EdgeInsets.only(top: 14, bottom: 6),
  child: Text(text.toUpperCase(), style: TextStyle(fontSize: 12, letterSpacing: 0.9, fontWeight: FontWeight.w700, color: VaColors.faint)),
);

/// A text field that commits on submit or blur.
class _Field extends StatefulWidget {
  const _Field({super.key, required this.value, required this.onCommit, this.hint, this.maxLines = 1, this.style, this.readOnly = false, this.display});
  final String value;
  final ValueChanged<String> onCommit;
  final String? hint;
  final int maxLines;
  final TextStyle? style;
  final bool readOnly;

  /// Shown while not editing (e.g. a formatted time); editing shows [value].
  final String? display;

  @override
  State<_Field> createState() => _FieldState();
}

class _FieldState extends State<_Field> {
  late final controller = TextEditingController(text: widget.display ?? widget.value);
  final focus = FocusNode();

  @override
  void initState() {
    super.initState();
    focus.addListener(() {
      if (focus.hasFocus) {
        controller.text = widget.value;
        controller.selection = TextSelection(baseOffset: 0, extentOffset: controller.text.length);
      } else {
        _commit();
      }
    });
  }

  @override
  void didUpdateWidget(_Field old) {
    super.didUpdateWidget(old);
    if (!focus.hasFocus) controller.text = widget.display ?? widget.value;
  }

  void _commit() {
    if (controller.text != widget.value) widget.onCommit(controller.text);
    if (!focus.hasFocus) controller.text = widget.display ?? widget.value;
  }

  @override
  void dispose() {
    controller.dispose();
    focus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    focusNode: focus,
    readOnly: widget.readOnly,
    maxLines: widget.maxLines,
    minLines: 1,
    style: widget.style ?? TextStyle(fontSize: 13, color: VaColors.text),
    decoration: InputDecoration(hintText: widget.hint),
    onSubmitted: widget.maxLines == 1 ? (_) => focus.unfocus() : null,
    onTapOutside: (_) => focus.unfocus(),
  );
}

class _Segmented<T> extends StatelessWidget {
  const _Segmented({super.key, required this.values, required this.selected, required this.label, required this.onSelect, this.color});
  final List<T> values;
  final T selected;
  final String Function(T) label;
  final ValueChanged<T>? onSelect;
  final Color? Function(T)? color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(color: VaColors.canvas, borderRadius: BorderRadius.circular(9), border: Border.all(color: VaColors.border)),
      child: Row(
        children: [
          for (final v in values)
            Expanded(
              child: GestureDetector(
                onTap: onSelect == null ? null : () => onSelect!(v),
                child: MouseRegion(
                  cursor: onSelect == null ? SystemMouseCursors.basic : SystemMouseCursors.click,
                  child: AnimatedContainer(
                    duration: const Duration(milliseconds: 140),
                    padding: const EdgeInsets.symmetric(vertical: 6),
                    decoration: BoxDecoration(
                      color: v == selected ? VaColors.raised : null,
                      borderRadius: BorderRadius.circular(6),
                      border: v == selected ? Border.all(color: VaColors.border) : null,
                    ),
                    alignment: Alignment.center,
                    child: Text(label(v),
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: v == selected ? FontWeight.w700 : FontWeight.w500,
                          color: v == selected ? (color?.call(v) ?? VaColors.text) : VaColors.muted,
                        )),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _NodePanel extends ConsumerWidget {
  const _NodePanel({super.key, required this.node, required this.onFocusNode, required this.readOnly});
  final PlanNode node;
  final void Function(String) onFocusNode;
  final bool readOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(planProvider);
    final a = ref.watch(analysisProvider);
    final now = ref.watch(nowProvider);
    final hue = nodeHue(node);
    final fromCalendar = node.isFromCalendar;
    void save(PlanNode n, [String label = 'Edit']) {
      if (readOnly) return;
      // A calendar event's title and times go to Google Calendar too.
      final history = ref.read(historyProvider.notifier);
      if (fromCalendar) {
        history.applyFrom(() => ref.read(eventEditsProvider).update(node, n, label: label));
      } else {
        history.apply(ref.read(eventEditsProvider).rescheduled(ref.read(editsProvider).updateNodes([n], label: label)));
      }
    }

    String name(String id) => data.nodes[id]?.title ?? '…';
    final links = data.liveLinks.toList();
    final dependsOn = [for (final l in links) if (l.to == node.id && l.kind == LinkKind.dependency) l.from];
    final unlocks = [for (final l in links) if (l.from == node.id && l.kind == LinkKind.dependency) l.to];
    final parents = a.parents[node.id] ?? const [];
    final children = a.children[node.id] ?? const [];
    final branches = [for (final l in links) if (l.from == node.id && l.kind == LinkKind.branch) l];
    final canvases = [
      for (final c in data.orderedCanvases)
        if (data.placements.containsKey(placementId(c.id, node.id)) || (c.kind == CanvasKind.timescale && c.showAllTimed && node.isTimed)) c.name,
    ];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            Icon(workIcon(node), size: 16, color: hue),
            const SizedBox(width: 6),
            Expanded(child: PopupMenuButton<NodeKind>(
              enabled: !readOnly,
              tooltip: 'Kind',
              onSelected: (k) => convertNodes(context, ref, {node.id}, k),
              itemBuilder: (_) => [
                for (final k in NodeKind.values)
                  PopupMenuItem(value: k, height: 34, child: Row(children: [
                    Icon(kindIcon(k), size: 15, color: kindColor(k)),
                    const SizedBox(width: 8),
                    Text(k.label, style: const TextStyle(fontSize: 13)),
                  ])),
              ],
              child: Row(children: [
                Flexible(child: Text(node.label.toUpperCase(), maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 12, letterSpacing: 0.9, fontWeight: FontWeight.w700, color: hue))),
                if (!readOnly) Icon(Icons.expand_more_rounded, size: 16, color: VaColors.muted),
              ]),
            )),
            IconButton(
              tooltip: 'Close (Esc)',
              visualDensity: VisualDensity.compact,
              icon: Icon(Icons.close_rounded, size: 17, color: VaColors.muted),
              onPressed: () => ref.read(selectionProvider.notifier).clear(),
            ),
          ],
        ),
        const SizedBox(height: 6),
        if (fromCalendar) _CalendarBadge(node: node),
        _Field(
          value: node.title,
          hint: 'Title',
          readOnly: readOnly,
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: VaColors.text),
          onCommit: (v) => v.trim().isEmpty ? null : save(node.copyWith(title: v.trim()), 'Rename'),
        ),
        _Insights(node: node, analysis: a, data: data, onFocusNode: onFocusNode),
        _label('Status'),
        _Segmented<NodeStatus>(
          values: NodeStatus.values,
          selected: node.status,
          label: (s) => s.name[0].toUpperCase() + s.name.substring(1),
          color: (s) => switch (s) { NodeStatus.done => VaColors.success, NodeStatus.active => VaColors.accentText, NodeStatus.dropped => VaColors.danger, _ => null },
          onSelect: readOnly ? null : (s) => save(node.copyWith(status: s), 'Status'),
        ),
        if (node.kind.canBeAgentWork) ...[
          _label('Done by'),
          _Segmented<bool>(
            key: const ValueKey('done-by'),
            values: const [false, true],
            selected: node.isAgentWork,
            label: (v) => v ? 'Ironforge' : 'Me',
            onSelect: readOnly ? null : (v) => v == node.isAgentWork ? null : assignNodes(context, ref, {node.id}, agents: v),
          ),
        ],
        if (node.isAgentWork) _IfsPlanned(node: node),
        if (node.kind == NodeKind.session) _OutcomeEditor(node: node, readOnly: readOnly),
        if (node.kind == NodeKind.deliverable) ...[
          _label('Form'),
          _Segmented<DeliverableForm>(
            key: const ValueKey('form'),
            values: DeliverableForm.values,
            selected: node.form ?? DeliverableForm.deliverable,
            label: (f) => f.label,
            onSelect: readOnly ? null : (f) => save(node.copyWith(form: f), 'Form'),
          ),
        ],
        _label('Priority'),
        _Segmented<int>(
          values: const [0, 1, 2, 3],
          selected: node.priority,
          label: (v) => v == 0 ? '—' : '!' * v,
          color: (v) => v == 3 ? VaColors.danger : (v > 0 ? VaColors.warning : null),
          onSelect: readOnly ? null : (v) => save(node.copyWith(priority: v), 'Priority'),
        ),
        if (node.kind == NodeKind.event || fromCalendar || (node.canHaveEvent && node.isTimed && node.endAt != null)) ...[
          _label('Calendar'),
          _CalendarPicker(node: node, readOnly: readOnly),
        ],
        if (data.rollouts.isNotEmpty) ...[
          _label('Rollout'),
          if (readOnly)
            Text(node.rollouts.isEmpty ? 'Default' : [for (final id in node.rollouts) ?data.rollouts[id]?.name].join(', '), style: TextStyle(fontSize: 13, color: VaColors.text))
          else ...[
            RolloutChoice(chosen: node.rollouts, onChanged: (l) => applyRollouts(context, ref, ref.read(editsProvider).setRollouts({node.id}, l),
                l.isEmpty ? 'In the Default Rollout.' : 'Only in ${l.map((id) => '"${data.rollouts[id]?.name}"').join(' and ')}.')),
            if (node.rollouts.isEmpty) _RolloutExceptions(node: node, onFocusNode: onFocusNode),
          ],
        ],
        _label('When'),
        if (node.canSchedule) _TimeRow(
          label: 'Start',
          value: node.startAt,
          readOnly: readOnly,
          now: now,
          onClear: () => unscheduleNodes(context, ref, {node.id}),
          onCommit: (text) {
            final w = parseWhen(text, now: now, day: node.startAt ?? now);
            if (w == null) return;
            final keep = node.duration ?? const Duration(hours: 1);
            final start = w.at;
            final end = node.kind.isPoint ? null : (w.until ?? (w.hasTime ? start.add(keep) : start.add(const Duration(days: 1))));
            save(node.copyWith(startAt: start, endAt: end), 'Schedule');
          },
        ),
        if (!node.kind.isPoint && node.startAt != null) ...[
          const SizedBox(height: 6),
          _TimeRow(
            label: 'End',
            value: node.endAt,
            readOnly: readOnly,
            now: now,
            trailing: node.duration == null ? null : formatDuration(node.duration!),
            onCommit: (text) {
              final w = parseWhen(text, now: now, day: node.startAt);
              if (w == null || !w.at.isAfter(node.startAt!)) return;
              save(node.copyWith(endAt: w.at), 'Schedule');
            },
          ),
        ],
        if (node.canSchedule) const SizedBox(height: 6),
        _TimeRow(
          label: 'Due',
          value: node.dueAt,
          readOnly: readOnly,
          now: now,
          danger: a.overdue.contains(node.id),
          onClear: () => save(node.copyWith(dueAt: null), 'Due'),
          onCommit: (text) {
            final w = parseWhen(text, now: now, day: now);
            if (w == null) return;
            final due = w.hasTime ? w.at : DateTime(w.at.year, w.at.month, w.at.day, 23, 59);
            save(node.copyWith(dueAt: due), 'Due');
          },
        ),
        if (!node.isAgentWork && (node.kind == NodeKind.event || node.kind == NodeKind.session || node.startAt != null || node.dueAt != null || node.reminders != null)) ...[
          _label('Reminders'),
          NodeReminders(node: node, readOnly: readOnly),
        ],
        if (!readOnly && !node.isTimed && node.canHaveEvent) ...[
          const SizedBox(height: 10),
          _AskTucson(node: node),
        ],
        if (branches.isNotEmpty) ...[
          _label('Scenarios'),
          for (final b in branches) _BranchRow(link: b, target: name(b.to), readOnly: readOnly, onFocusNode: onFocusNode),
        ],
        _label('Notes'),
        _Field(
          value: node.notes,
          hint: readOnly ? '' : 'Context, links, the why…',
          maxLines: 8,
          readOnly: readOnly,
          onCommit: (v) => save(node.copyWith(notes: v), 'Notes'),
        ),
        if (node.kind != NodeKind.event) _Planning(node: node, readOnly: readOnly, save: save),
        if (parents.isNotEmpty || children.isNotEmpty || dependsOn.isNotEmpty || unlocks.isNotEmpty) _label('Relations'),
        if (parents.isNotEmpty) _Relation('Part of', parents, name, onFocusNode),
        if (children.isNotEmpty) _Relation('Breaks down into', children, name, onFocusNode),
        if (dependsOn.isNotEmpty) _Relation('After', dependsOn, name, onFocusNode),
        if (unlocks.isNotEmpty) _Relation('Unlocks', unlocks, name, onFocusNode),
        if (canvases.isNotEmpty) ...[
          _label('On canvases'),
          Text(canvases.join(' · '), style: TextStyle(fontSize: 12, color: VaColors.muted)),
        ],
        if (!readOnly) ...[
          const SizedBox(height: 16),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: VaColors.danger),
              onPressed: () {
                // A calendar event goes from Google Calendar too (⌘Z brings it back).
                ref.read(historyProvider.notifier).applyFrom(() => ref.read(eventEditsProvider).delete({node.id}));
                ref.read(selectionProvider.notifier).clear();
              },
              icon: const Icon(Icons.delete_outline_rounded, size: 17),
              label: Text(fromCalendar ? 'Delete (also from Google Calendar)' : 'Delete everywhere'),
            ),
          ),
        ],
      ],
    );
  }
}

/// One of several, from a menu.
class _Choice<T> extends StatelessWidget {
  const _Choice({super.key, required this.values, required this.selected, required this.label, required this.onSelect});
  final List<T> values;
  final T selected;
  final String Function(T) label;
  final ValueChanged<T>? onSelect;

  @override
  Widget build(BuildContext context) => PopupMenuButton<int>(
    enabled: onSelect != null,
    tooltip: '',
    color: VaColors.panel,
    onSelected: (i) => onSelect!(values[i]),
    itemBuilder: (_) => [
      for (final (i, v) in values.indexed)
        PopupMenuItem(value: i, height: 34, child: Text(label(v), style: TextStyle(fontSize: 13, fontWeight: v == selected ? FontWeight.w700 : null))),
    ],
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(children: [
        Flexible(child: Text(label(selected), overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: selected == null ? VaColors.muted : VaColors.text))),
        if (onSelect != null) Icon(Icons.expand_more_rounded, size: 16, color: VaColors.muted),
      ]),
    ),
  );
}

/// How an Ironforge Session was planned: what it is expected to use of the
/// Claude accounts, whether that is a guess, or why it has no time.
class _IfsPlanned extends ConsumerWidget {
  const _IfsPlanned({required this.node});
  final PlanNode node;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final plan = ref.watch(ifsPlanProvider).value;
    Object? of(String k) => switch (plan?[k]) { final Map m => m[node.id], _ => null };
    final est = of('sessions'), why = of('unplaced');
    final text = why is String && !node.isTimed
        ? 'No time yet: $why.'
        : est is Map && est['estUsd'] is num
        ? 'About US\$${(est['estUsd'] as num).toStringAsFixed(0)} of Claude use${est['guess'] == true ? ', a guess: too few sessions have finished' : ', from finished sessions'}.'
        : node.isTimed ? 'Planned; it starts under a signed Deliverable.' : 'Planned by the room in the Claude accounts.';
    return Padding(
      key: const ValueKey('ifs-planned'),
      padding: const EdgeInsets.only(top: 6),
      child: Text(text, style: TextStyle(fontSize: 12, color: VaColors.muted)),
    );
  }
}

/// What came of a Session. TUCSON weighs what comes next, silently.
class _OutcomeEditor extends ConsumerWidget {
  const _OutcomeEditor({required this.node, required this.readOnly});
  final PlanNode node;
  final bool readOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final o = node.outcome;
    void save(SessionOutcome? next) => ref.read(historyProvider.notifier).apply(ref.read(editsProvider).setOutcome(node.id, next));
    if (readOnly && o == null) return const SizedBox.shrink();
    return Column(key: const ValueKey('outcome'), crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _label('Outcome'),
      _Segmented<OutcomeResult?>(
        values: const [null, ...OutcomeResult.values],
        selected: o?.result,
        label: (r) => r?.label ?? '—',
        color: (r) => switch (r) { OutcomeResult.done => VaColors.success, OutcomeResult.failed => VaColors.danger, null => null, _ => VaColors.warning },
        onSelect: readOnly ? null : (r) => r == o?.result ? null : save(r == null ? null : SessionOutcome(result: r, text: o?.text ?? '', refs: o?.refs ?? const [])),
      ),
      if (o != null) ...[
        const SizedBox(height: 6),
        _Field(
          key: const ValueKey('outcome-text'),
          value: o.text,
          hint: readOnly ? '' : 'What came of it',
          maxLines: 5,
          readOnly: readOnly,
          onCommit: (v) => save(o.copyWith(text: v.trim(), by: 'operator')),
        ),
        for (final r in o.refs) RefLink(r),
        if (o.by != 'operator') Text('Said by ${o.by == Executors.ironforge ? 'Ironforge' : 'TUCSON'}', style: TextStyle(fontSize: 12, color: VaColors.muted)),
      ],
    ]);
  }
}

/// Where a node sits in the Standing Order and what doing it takes: area,
/// repetition, estimate, objectives; for a Session also its context (block,
/// LETR: location, energy, minimum stretch, resources).
class _Planning extends StatelessWidget {
  const _Planning({required this.node, required this.readOnly, required this.save});
  final PlanNode node;
  final bool readOnly;
  final void Function(PlanNode, [String]) save;

  static const _areas = <String?>[null, ...Areas.all];

  Widget _row(String label, Widget child) => Padding(
    padding: const EdgeInsets.only(bottom: 4),
    child: Row(children: [
      SizedBox(width: 72, child: Text(label, style: TextStyle(fontSize: 12, color: VaColors.muted))),
      Expanded(child: child),
    ]),
  );

  @override
  Widget build(BuildContext context) {
    void invalid(Object e) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e is FormatException ? e.message : '$e')));
    final ctx = node.context ?? const WorkContext();
    void saveContext(WorkContext c, String label) => save(node.copyWith(context: c.isEmpty ? null : c), label);
    String? text(String v) => v.trim().isEmpty ? null : v.trim();
    int? minutes(String v) => v.trim().isEmpty ? null : QuickEntry.parseDuration(v)?.inMinutes;
    final session = node.kind == NodeKind.session;
    return Column(
      key: const ValueKey('planning'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _label(session ? 'Session' : 'Planning'),
        _row('Area', _Choice<String?>(
          key: const ValueKey('area'),
          values: _areas,
          selected: node.area,
          label: (v) => v == null ? '—' : Areas.label(v),
          onSelect: readOnly ? null : (v) => save(node.copyWith(area: v), 'Area'),
        )),
        if (const {NodeKind.project, NodeKind.milestone, NodeKind.deliverable, NodeKind.task}.contains(node.kind))
          _row('Sessions', _Choice<bool?>(
            key: const ValueKey('software'),
            values: const [null, true, false],
            selected: node.software,
            label: (v) => switch (v) { null => 'As above it', true => 'Software: Ironforge\'s', false => 'Mine' },
            onSelect: readOnly ? null : (v) => save(node.copyWith(software: v), 'Who does its Sessions'),
          )),
        if (node.soc case final soc?)
          _row('', Align(
            alignment: Alignment.centerLeft,
            child: InkWell(key: const ValueKey('soc-open'), onTap: () => openSoc(soc), child: Text('Open its text in SOC', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: VaColors.accentText))),
          )),
        _row('SOC', _Field(
          key: const ValueKey('soc'),
          value: node.soc ?? '',
          hint: readOnly ? '—' : 'soc:… (the block with its text)',
          readOnly: readOnly,
          onCommit: (v) => text(v) != null && !Refs.isSoc(text(v)!)
              ? invalid(const FormatException('A reference to a SOC block: soc:<block id>.'))
              : save(node.copyWith(soc: text(v)), 'SOC'),
        )),
        _row('Estimate', _Field(
          key: const ValueKey('estimate'),
          value: node.estMinutes == null ? '' : '${node.estMinutes}m',
          display: node.estMinutes == null ? '' : formatDuration(Duration(minutes: node.estMinutes!)),
          hint: readOnly ? '—' : '45m · 1h30m · 2h',
          readOnly: readOnly,
          onCommit: (v) {
            final m = minutes(v);
            if (v.trim().isNotEmpty && (m == null || m > 1440)) return invalid(const FormatException('An estimate like 45m, 1h30m or 2h (up to a day).'));
            save(node.copyWith(estMinutes: m), 'Estimate');
          },
        )),
        _row('Repeats', _Field(
          key: const ValueKey('recurrence'),
          value: node.recurrence ?? '',
          hint: readOnly ? '—' : 'daily · weekdays · FREQ=WEEKLY;BYDAY=MO',
          readOnly: readOnly,
          onCommit: (v) {
            try {
              save(node.copyWith(recurrence: Recurrence.normalize(v)), 'Repeats');
            } on FormatException catch (e) {
              invalid(e);
            }
          },
        )),
        _row('Objectives', _Field(
          key: const ValueKey('objectives'),
          value: node.objectives ?? '',
          hint: readOnly ? '' : 'What done looks like',
          maxLines: 4,
          readOnly: readOnly,
          onCommit: (v) => save(node.copyWith(objectives: text(v)), 'Objectives'),
        )),
        if (session || !ctx.isEmpty) ...[
          _row('Block', _Field(
            key: const ValueKey('context-block'),
            value: ctx.block ?? '',
            hint: readOnly ? '—' : 'peak · admin · light',
            readOnly: readOnly,
            onCommit: (v) => saveContext(ctx.copyWith(block: text(v)), 'Context block'),
          )),
          _row('Location', _Field(
            value: ctx.location ?? '',
            hint: readOnly ? '—' : 'desk · anywhere',
            readOnly: readOnly,
            onCommit: (v) => saveContext(ctx.copyWith(location: text(v)), 'Location'),
          )),
          _row('Energy', _Segmented<int?>(
            values: const [null, 1, 2, 3, 4],
            selected: ctx.energyTier,
            label: (v) => v == null ? '—' : 'T$v',
            onSelect: readOnly ? null : (v) => saveContext(ctx.copyWith(energyTier: v), 'Energy'),
          )),
          _row('Min. block', _Field(
            value: ctx.minBlockMinutes == null ? '' : '${ctx.minBlockMinutes}m',
            display: ctx.minBlockMinutes == null ? '' : formatDuration(Duration(minutes: ctx.minBlockMinutes!)),
            hint: readOnly ? '—' : '60m',
            readOnly: readOnly,
            onCommit: (v) {
              final m = minutes(v);
              if (v.trim().isNotEmpty && m == null) return invalid(const FormatException('A length like 45m or 1h30m.'));
              saveContext(ctx.copyWith(minBlockMinutes: m), 'Min. block');
            },
          )),
          _row('Needs', _Field(
            value: ctx.resources.join(', '),
            hint: readOnly ? '—' : 'docs, repos, tools (comma-separated)',
            readOnly: readOnly,
            onCommit: (v) => saveContext(ctx.copyWith(resources: [for (final r in v.split(',')) if (r.trim().isNotEmpty) r.trim()]), 'Needs'),
          )),
        ],
        if (node.pin != null) _row('Pinned', Text('on the Standing Order', style: TextStyle(fontSize: 12, color: VaColors.accentText))),
      ],
    );
  }
}

class _TimeRow extends StatelessWidget {
  const _TimeRow({
    required this.label,
    required this.value,
    required this.onCommit,
    required this.now,
    this.onClear,
    this.readOnly = false,
    this.trailing,
    this.danger = false,
  });
  final String label;
  final DateTime? value;
  final ValueChanged<String> onCommit;
  final VoidCallback? onClear;
  final DateTime now;
  final bool readOnly, danger;
  final String? trailing;

  @override
  Widget build(BuildContext context) {
    final shown = value == null ? '' : formatDateTime(value!);
    return Row(
      children: [
        SizedBox(width: 44, child: Text(label, style: TextStyle(fontSize: 12, color: VaColors.muted))),
        Expanded(
          child: _Field(
            value: value == null ? '' : '${value!.day}/${value!.month}/${value!.year} ${formatTime(value!)}',
            display: shown,
            hint: readOnly ? '—' : 'fri 14:00 · tmr 9-11 · 21/11',
            readOnly: readOnly,
            style: TextStyle(fontSize: 13, color: danger ? VaColors.danger : VaColors.text, fontWeight: danger ? FontWeight.w700 : null),
            onCommit: onCommit,
          ),
        ),
        if (trailing != null) Padding(padding: const EdgeInsets.only(left: 6), child: Text(trailing!, style: TextStyle(fontSize: 12, color: VaColors.muted))),
        if (onClear != null && value != null && !readOnly)
          IconButton(
            tooltip: 'Clear',
            visualDensity: VisualDensity.compact,
            onPressed: onClear,
            icon: Icon(Icons.close_rounded, size: 15, color: VaColors.faint),
          ),
      ],
    );
  }
}

class _Relation extends StatelessWidget {
  const _Relation(this.label, this.ids, this.name, this.onFocusNode);
  final String label;
  final List<String> ids;
  final String Function(String) name;
  final void Function(String) onFocusNode;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(width: 96, child: Text(label, style: TextStyle(fontSize: 12, color: VaColors.muted))),
          Expanded(
            child: Wrap(
              spacing: 6,
              runSpacing: 4,
              children: [for (final id in ids) _Pill(name(id), onTap: () => onFocusNode(id))],
            ),
          ),
        ],
      ),
    );
  }
}

class _Pill extends StatelessWidget {
  const _Pill(this.text, {this.onTap, this.color});
  final String text;
  final VoidCallback? onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      cursor: onTap == null ? SystemMouseCursors.basic : SystemMouseCursors.click,
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
          decoration: BoxDecoration(
            color: (color ?? VaColors.muted).withValues(alpha: 0.12),
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(text, maxLines: 1, overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 12, color: color ?? VaColors.text, fontWeight: FontWeight.w500)),
        ),
      ),
    );
  }
}

/// What the analysis says about this node, in words.
class _Insights extends StatelessWidget {
  const _Insights({required this.node, required this.analysis, required this.data, required this.onFocusNode});
  final PlanNode node;
  final PlanAnalysis analysis;
  final PlanData data;
  final void Function(String) onFocusNode;

  @override
  Widget build(BuildContext context) {
    final a = analysis;
    final id = node.id;
    final items = <Widget>[];
    void add(IconData icon, Color color, String text, [List<String> refs = const []]) {
      items.add(Padding(
        padding: const EdgeInsets.only(top: 6),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(padding: const EdgeInsets.only(top: 1), child: Icon(icon, size: 14, color: color)),
          const SizedBox(width: 6),
          Expanded(
            child: Wrap(spacing: 4, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
              Text(text, style: TextStyle(fontSize: 12, color: color, fontWeight: FontWeight.w600)),
              for (final r in refs) _Pill(data.nodes[r]?.title ?? '…', onTap: () => onFocusNode(r), color: color),
            ]),
          ),
        ]),
      ));
    }

    if (a.offPath.contains(id)) add(Icons.alt_route_rounded, VaColors.faint, 'Off the plan: only reachable through a rejected branch');
    if (a.contingent.contains(id)) add(Icons.help_outline_rounded, VaColors.warning, 'Contingent on a pending scenario');
    if (a.isBlocked(id)) add(Icons.lock_outline_rounded, VaColors.muted, 'Waiting on', a.blockedBy[id]!);
    if (a.overdue.contains(id)) add(Icons.flag_rounded, VaColors.danger, 'Overdue');
    if (a.slipped.contains(id)) add(Icons.history_rounded, VaColors.warning, 'Slipped: its time passed and it never started');
    if (a.openDecisions.contains(id)) add(Icons.call_split_rounded, VaColors.warning, 'Decision open: take a scenario below');
    if (Cascade.spanHint(node) case final hint?) add(Icons.straighten_rounded, VaColors.muted, hint);
    final conflicts = [
      for (final l in data.liveLinks)
        if (a.conflicts.contains(l.id) && (l.from == id || l.to == id)) l.from == id ? l.to : l.from,
    ];
    if (conflicts.isNotEmpty) add(Icons.warning_amber_rounded, VaColors.danger, 'Scheduled out of order with', conflicts);
    final prog = a.progress[id];
    if (prog != null && prog.total > 0) {
      items.add(Padding(
        padding: const EdgeInsets.only(top: 10),
        child: Row(children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: prog.done / prog.total,
                minHeight: 5,
                backgroundColor: VaColors.border,
                color: nodeHue(node),
              ),
            ),
          ),
          const SizedBox(width: 8),
          Text('${prog.done}/${prog.total}', style: TextStyle(fontSize: 12, color: VaColors.muted)),
        ]),
      ));
    }
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: items);
  }
}

class _BranchRow extends ConsumerWidget {
  const _BranchRow({required this.link, required this.target, required this.readOnly, required this.onFocusNode});
  final PlanLink link;
  final String target;
  final bool readOnly;
  final void Function(String) onFocusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final color = switch (link.outcome) {
      BranchOutcome.taken => VaColors.success,
      BranchOutcome.rejected => VaColors.faint,
      BranchOutcome.pending => VaColors.warning,
    };
    void resolve(BranchOutcome o) => resolveBranchLink(context, ref, link.id, o);
    return Container(
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.fromLTRB(10, 7, 4, 7),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(8), border: Border.all(color: color.withValues(alpha: 0.5))),
      child: Row(children: [
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(link.condition.isEmpty ? 'if …' : link.condition,
                style: TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600, color: color,
                    decoration: link.outcome == BranchOutcome.rejected ? TextDecoration.lineThrough : null)),
            const SizedBox(height: 2),
            GestureDetector(
              onTap: () => onFocusNode(link.to),
              child: Text('→ $target', style: TextStyle(fontSize: 12, color: VaColors.muted)),
            ),
          ]),
        ),
        if (!readOnly && link.outcome != BranchOutcome.taken)
          IconButton(tooltip: 'Take this branch', visualDensity: VisualDensity.compact,
              onPressed: () => resolve(BranchOutcome.taken), icon: Icon(Icons.check_rounded, size: 17, color: VaColors.success)),
        if (!readOnly && link.outcome != BranchOutcome.rejected)
          IconButton(tooltip: 'Reject', visualDensity: VisualDensity.compact,
              onPressed: () => resolve(BranchOutcome.rejected), icon: Icon(Icons.close_rounded, size: 17, color: VaColors.muted)),
        if (!readOnly && link.outcome != BranchOutcome.pending)
          IconButton(tooltip: 'Back to pending', visualDensity: VisualDensity.compact,
              onPressed: () => resolve(BranchOutcome.pending), icon: Icon(Icons.undo_rounded, size: 16, color: VaColors.muted)),
      ]),
    );
  }
}

class _LinkPanel extends ConsumerWidget {
  const _LinkPanel({super.key, required this.link, required this.onFocusNode, required this.readOnly});
  final PlanLink link;
  final void Function(String) onFocusNode;
  final bool readOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(planProvider);
    final edits = ref.read(editsProvider);
    void apply(Change c) => ref.read(historyProvider.notifier).apply(c);
    final conflict = ref.watch(analysisProvider).conflicts.contains(link.id);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(children: [
          Icon(Icons.timeline_rounded, size: 16, color: VaColors.muted),
          const SizedBox(width: 6),
          Text('LINK', style: TextStyle(fontSize: 12, letterSpacing: 0.9, fontWeight: FontWeight.w700, color: VaColors.muted)),
          const Spacer(),
          IconButton(
            visualDensity: VisualDensity.compact,
            icon: Icon(Icons.close_rounded, size: 17, color: VaColors.muted),
            onPressed: () => ref.read(selectionProvider.notifier).clear(),
          ),
        ]),
        const SizedBox(height: 6),
        Wrap(crossAxisAlignment: WrapCrossAlignment.center, spacing: 6, runSpacing: 4, children: [
          _Pill(data.nodes[link.from]?.title ?? '…', onTap: () => onFocusNode(link.from)),
          Icon(Icons.arrow_forward_rounded, size: 14, color: VaColors.muted),
          _Pill(data.nodes[link.to]?.title ?? '…', onTap: () => onFocusNode(link.to)),
        ]),
        if (conflict) ...[
          const SizedBox(height: 8),
          Text('Scheduled out of order: the second starts before the first ends.',
              style: TextStyle(fontSize: 12, color: VaColors.danger, fontWeight: FontWeight.w600)),
        ],
        _label('Kind'),
        _Segmented<LinkKind>(
          values: LinkKind.values,
          selected: link.kind,
          label: (k) => switch (k) { LinkKind.breakdown => 'Breakdown', LinkKind.dependency => 'Depends', LinkKind.branch => 'Branch' },
          onSelect: readOnly ? null : (k) => apply(edits.updateLinks([link.copyWith(kind: k)], label: 'Link kind')),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text(
            switch (link.kind) {
              LinkKind.breakdown => 'The second is part of the first.',
              LinkKind.dependency => 'The second can start only once the first is done.',
              LinkKind.branch => 'The second happens only if the condition holds.',
            },
            style: TextStyle(fontSize: 12, color: VaColors.muted),
          ),
        ),
        if (link.kind == LinkKind.branch) ...[
          _label('Condition'),
          _Field(
            value: link.condition,
            hint: 'e.g. visa approved',
            readOnly: readOnly,
            onCommit: (v) => apply(edits.updateLinks([link.copyWith(condition: v.trim())], label: 'Condition')),
          ),
          _label('Outcome'),
          _Segmented<BranchOutcome>(
            values: BranchOutcome.values,
            selected: link.outcome,
            label: (o) => switch (o) { BranchOutcome.pending => 'Pending', BranchOutcome.taken => 'Taken', BranchOutcome.rejected => 'Rejected' },
            color: (o) => switch (o) { BranchOutcome.taken => VaColors.success, BranchOutcome.rejected => VaColors.danger, _ => VaColors.warning },
            onSelect: readOnly ? null : (o) => resolveBranchLink(context, ref, link.id, o),
          ),
          Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('Taking a branch rejects the other pending branches from the same node.',
                style: TextStyle(fontSize: 12, color: VaColors.muted)),
          ),
        ],
        if (!readOnly) ...[
          const SizedBox(height: 14),
          Align(
            alignment: Alignment.centerLeft,
            child: TextButton.icon(
              style: TextButton.styleFrom(foregroundColor: VaColors.danger),
              onPressed: () {
                apply(edits.deleteLinks({link.id}));
                ref.read(selectionProvider.notifier).clear();
              },
              icon: const Icon(Icons.delete_outline_rounded, size: 17),
              label: const Text('Delete link'),
            ),
          ),
        ],
      ],
    );
  }
}

class _MultiPanel extends ConsumerWidget {
  const _MultiPanel({required this.ids});
  final Set<String> ids;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(planProvider);
    final nodes = [for (final id in ids) ?data.nodes[id]];
    void save(List<PlanNode> ns, String label) =>
        ref.read(historyProvider.notifier).apply(ref.read(editsProvider).updateNodes(ns, label: label));
    final status = nodes.map((n) => n.status).toSet();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text('${nodes.length} selected', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: VaColors.text)),
        _label('Status'),
        _Segmented<NodeStatus?>(
          values: NodeStatus.values,
          selected: status.length == 1 ? status.first : null,
          label: (s) => s!.name[0].toUpperCase() + s.name.substring(1),
          onSelect: (s) => save([for (final n in nodes) n.copyWith(status: s!)], 'Status'),
        ),
        _label('Priority'),
        _Segmented<int?>(
          values: const [0, 1, 2, 3],
          selected: nodes.map((n) => n.priority).toSet().length == 1 ? nodes.first.priority : null,
          label: (v) => v == 0 ? '—' : '!' * v!,
          onSelect: (v) => save([for (final n in nodes) n.copyWith(priority: v!)], 'Priority'),
        ),
        const SizedBox(height: 12),
        Text('L links the first selected to the others · ⌘D duplicates · ⌫ deletes',
            style: TextStyle(fontSize: 12, color: VaColors.muted)),
      ],
    );
  }
}

/// "From Google Calendar", with a link to the event.
/// Which calendar an Event, Task or Session is in: picking one puts it there (made, moved, or
/// for None, deleted from Google Calendar and kept as plan only).
/// For a Default event: the Rollouts it does not happen in, or happens
/// differently in.
class _RolloutExceptions extends ConsumerWidget {
  const _RolloutExceptions({required this.node, required this.onFocusNode});
  final PlanNode node;
  final void Function(String) onFocusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(planProvider);
    final state = ref.watch(rolloutsProvider);
    final open = [for (final r in Rollouts.ordered(data)) if (state.statusOf(r) == RolloutStatus.possible) r];
    if (open.isEmpty) return const SizedBox.shrink();
    final out = [for (final r in open) if (r.omits.contains(node.id)) r];
    return Row(children: [
      Expanded(child: Text(out.isEmpty ? '' : 'Not in ${out.map((r) => '"${r.name}"').join(', ')}', style: TextStyle(fontSize: 12, color: VaColors.muted))),
      PopupMenuButton<VoidCallback>(
        key: const ValueKey('rollout-exception'),
        tooltip: 'In one Rollout only',
        color: VaColors.panel,
        onSelected: (run) => run(),
        itemBuilder: (_) => [
          for (final r in open) ...[
            if (!r.omits.contains(node.id))
              PopupMenuItem(height: 34, value: () {
                final (change, id) = ref.read(editsProvider).variant(node.id, r.id);
                applyRollouts(context, ref, change, 'A version of its own in "${r.name}": change it as you like.');
                WidgetsBinding.instance.addPostFrameCallback((_) => ref.read(selectionProvider.notifier).nodes({id}));
              }, child: Text('Different in "${r.name}"', style: const TextStyle(fontSize: 13))),
            PopupMenuItem(height: 34, value: () => applyRollouts(context, ref, ref.read(editsProvider).setOmitted({node.id}, r.id, !r.omits.contains(node.id)),
                r.omits.contains(node.id) ? 'Back in "${r.name}".' : 'Left out of "${r.name}".'),
              child: Text(r.omits.contains(node.id) ? 'Also in "${r.name}"' : 'Not in "${r.name}"', style: const TextStyle(fontSize: 13))),
          ],
        ],
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
          child: Text('Except in…', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: VaColors.accentText)),
        ),
      ),
    ]);
  }
}

class _CalendarPicker extends ConsumerWidget {
  const _CalendarPicker({required this.node, required this.readOnly});
  final PlanNode node;
  final bool readOnly;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final calendars = ref.watch(calendarsProvider);
    // Of something only possible: where it goes once its Rollout is taken.
    final waits = !node.isFromCalendar && node.rollouts.isNotEmpty && node.calendarId != null;
    final current = node.isFromCalendar || waits ? node.calendarId : null;
    final info = calendars.where((c) => c.id == current).firstOrNull;
    Widget row(String name, String? hex) => Row(children: [
      Icon(Icons.circle, size: 10, color: calendarColor(hex) ?? VaColors.faint),
      const SizedBox(width: 8),
      Flexible(child: Text(name, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: VaColors.text))),
    ]);
    final label = current == null ? row('None (plan only)', null) : row('${info?.name ?? current}${waits ? ' (once it happens)' : ''}', info?.color ?? node.color);
    if (readOnly) return label;
    return PopupMenuButton<String>(
      key: const ValueKey('calendar-picker'),
      tooltip: 'Calendar',
      onSelected: (id) {
        final to = id == '' ? null : calendars.firstWhere((c) => c.id == id);
        LastCalendar.set(to);
        ref.read(historyProvider.notifier).applyFrom(() => ref.read(eventEditsProvider).setCalendar(node, to));
      },
      itemBuilder: (_) => [
        PopupMenuItem(value: '', height: 34, child: row('None (plan only)', null)),
        for (final c in calendars.where((c) => c.writable)) PopupMenuItem(value: c.id, height: 34, child: row(c.name, c.color)),
      ],
      child: Row(children: [Expanded(child: label), Icon(Icons.expand_more_rounded, size: 16, color: VaColors.muted)]),
    );
  }
}

class _CalendarBadge extends StatelessWidget {
  const _CalendarBadge({required this.node});
  final PlanNode node;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(children: [
        Icon(Icons.calendar_month_rounded, size: 14, color: VaColors.muted),
        const SizedBox(width: 6),
        Expanded(
          child: Text('In Google Calendar · edits here change it there (⌘Z undoes both)',
              style: TextStyle(fontSize: 12, color: VaColors.muted)),
        ),
        if (node.link != null)
          TextButton(
            onPressed: () => openUrl(node.link!),
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 6)),
            child: const Text('Open', style: TextStyle(fontSize: 12)),
          ),
      ]),
    );
  }
}

/// Hands a node without a time to TUCSON, to find it a slot. The node itself
/// takes the time and the Google Calendar event.
class _AskTucson extends ConsumerStatefulWidget {
  const _AskTucson({required this.node});
  final PlanNode node;

  @override
  ConsumerState<_AskTucson> createState() => _AskTucsonState();
}

class _AskTucsonState extends ConsumerState<_AskTucson> {
  bool _busy = false;

  static String requestFor(PlanNode n) {
    return 'Find a slot for this plan node and put it there.\n'
        'Node: ${n.id} — ${n.label} "${n.title}".\n'
        'When: a slot that fits the LETR factors${n.dueAt != null ? ', before it is due ${formatDateTime(n.dueAt!)}' : ''}.\n'
        'Read its context with plan_overview. In calendar_propose, set '
        'extendedProperties.private.tucsonNode to "${n.id}": the node carries the event itself.';
  }

  Future<void> _send() async {
    setState(() => _busy = true);
    await askTucson(context, ref, title: 'Calendar: ${widget.node.title}', text: requestFor(widget.node));
    if (mounted) setState(() => _busy = false);
  }

  @override
  Widget build(BuildContext context) {
    return Align(
      alignment: Alignment.centerLeft,
      child: OutlinedButton.icon(
        onPressed: _busy ? null : _send,
        icon: const Icon(Icons.auto_awesome_rounded, size: 16),
        label: const Text('Schedule with TUCSON'),
      ),
    );
  }
}

