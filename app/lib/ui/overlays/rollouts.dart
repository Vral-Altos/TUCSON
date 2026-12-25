import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/providers.dart';
import '../actions.dart' show openSoc, showUndo;
import '../format.dart';
import '../theme.dart';
import 'floating.dart';

/// The Rollout `?token` names: `default`, or the first whose name (or a word
/// of it) starts with it.
({bool matched, String? id}) matchRollout(String token, PlanData data) {
  if (token == 'default' || token == 'none') return (matched: true, id: null);
  final open = [for (final r in Rollouts.ordered(data)) if (Rollouts(data).statusOf(r) != RolloutStatus.rejected) r];
  for (final r in open) {
    final name = r.name.toLowerCase();
    if (name.startsWith(token) || name.split(RegExp(r'[^a-z0-9]+')).any((w) => w.startsWith(token))) return (matched: true, id: r.id);
  }
  return (matched: false, id: null);
}

/// Applies a change to Rollouts with Google Calendar following it, and says
/// what stayed there.
Future<void> applyRollouts(BuildContext context, WidgetRef ref, Change change, String said) async {
  final container = ProviderScope.containerOf(context, listen: false);
  final messenger = ScaffoldMessenger.maybeOf(context);
  var kept = const <String>[];
  final error = await container.read(historyProvider.notifier).applyFrom(() async {
    final r = await container.read(eventEditsProvider).following(change);
    kept = r.kept;
    return r.change;
  });
  if (error == null) showUndo(messenger, container, [said, ...kept].join(' '), seconds: kept.isEmpty ? 6 : 10);
}

/// Gives a branch its outcome; Rollouts that go with it follow, Google
/// Calendar too.
Future<void> resolveBranchLink(BuildContext context, WidgetRef ref, String linkId, BranchOutcome outcome) async {
  final data = ref.read(planProvider);
  final change = ref.read(editsProvider).resolve(linkId, outcome);
  if (!data.rollouts.values.any((r) => r.branchId != null)) {
    await ref.read(historyProvider.notifier).apply(change);
    return;
  }
  await applyRollouts(context, ref, change, 'Branch ${outcome.name}.');
}

/// Which Rollouts [ids] are in: Default, or any of the others.
Future<void> showRolloutPicker(BuildContext context, WidgetRef ref, Set<String> ids) async {
  final data = ref.read(planProvider);
  final nodes = [for (final id in ids) ?data.nodes[id]];
  if (nodes.isEmpty) return;
  final container = ProviderScope.containerOf(context, listen: false);
  final picked = await showDialog<List<String>>(
    context: context,
    builder: (context) {
      var chosen = nodes.first.rollouts.toSet();
      return StatefulBuilder(builder: (context, setState) => AlertDialog(
        key: const ValueKey('rollout-picker'),
        backgroundColor: VaColors.panel,
        title: Text(nodes.length == 1 ? '"${nodes.first.title}" happens' : '${nodes.length} items happen', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: VaColors.text)),
        content: SizedBox(width: 380, child: SingleChildScrollView(child: RolloutChoice(chosen: chosen.toList(), onChanged: (l) => setState(() => chosen = l.toSet())))),
        actions: [
          TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
          FilledButton(key: const ValueKey('rollout-picker-save'), onPressed: () => Navigator.of(context).pop(chosen.toList()), child: const Text('Save')),
        ],
      ));
    },
  );
  if (picked == null || !context.mounted) return;
  final names = [for (final id in picked) '"${data.rollouts[id]?.name}"'];
  await applyRollouts(context, ref, container.read(editsProvider).setRollouts(ids, picked), names.isEmpty ? 'In the Default Rollout.' : 'Only in ${names.join(' and ')}.');
}

/// Default, or any of the Rollouts (their preconditions beneath).
class RolloutChoice extends ConsumerWidget {
  const RolloutChoice({super.key, required this.chosen, required this.onChanged});
  final List<String> chosen;
  final void Function(List<String>) onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(planProvider);
    final state = ref.watch(rolloutsProvider);
    final known = [for (final id in chosen) if (data.rollouts.containsKey(id)) id];
    Widget row(String? id, String name, String? sub) {
      final on = id == null ? known.isEmpty : known.contains(id);
      return InkWell(
        key: ValueKey('rollout-choice-${id ?? 'default'}'),
        onTap: () => onChanged(id == null ? const [] : on ? [for (final x in known) if (x != id) x] : [...known, id]),
        borderRadius: BorderRadius.circular(6),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 5, horizontal: 4),
          child: Row(children: [
            Icon(id == null
                ? (on ? Icons.radio_button_checked_rounded : Icons.radio_button_off_rounded)
                : (on ? Icons.check_box_rounded : Icons.check_box_outline_blank_rounded),
                size: 17, color: on ? VaColors.accentText : VaColors.muted),
            const SizedBox(width: 9),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(name, style: TextStyle(fontSize: 13, color: VaColors.text)),
              if (sub != null && sub != name) Text('if $sub', style: TextStyle(fontSize: 12, color: VaColors.muted)),
            ])),
          ]),
        ),
      );
    }

    return Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      row(null, 'Default: in every Rollout', null),
      for (final r in Rollouts.ordered(data))
        if (state.statusOf(r) != RolloutStatus.rejected || known.contains(r.id)) row(r.id, r.name, r.precondition),
    ]);
  }
}

/// The Rollouts (W): the possible sequences of events and what has to be true
/// for each; look at one alone, say which happened.
class RolloutsPanel extends ConsumerWidget {
  const RolloutsPanel({super.key, required this.onClose, required this.onFocusNode, this.width = 380, this.maxHeight = 600});
  final VoidCallback onClose;
  final void Function(String) onFocusNode;
  final double width;
  final double maxHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) => Container(
    key: const ValueKey('rollouts-panel'),
    width: width,
    constraints: BoxConstraints(maxHeight: maxHeight),
    decoration: vaOverlayDecoration(radius: 14),
    child: ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: Material(
        type: MaterialType.transparency,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          PanelDragArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 8, 6, 4),
              child: Row(children: [
                const PanelGripIcon(),
                Icon(Icons.alt_route_rounded, size: 16, color: VaColors.accentText),
                const SizedBox(width: 8),
                Text('Rollouts', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: VaColors.text)),
                const Spacer(),
                TextButton(
                  key: const ValueKey('rollout-new'),
                  onPressed: () => editRollout(context, ref),
                  child: const Text('New', style: TextStyle(fontSize: 13)),
                ),
                IconButton(
                  tooltip: 'Close (W)', visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.close_rounded, size: 17, color: VaColors.muted), onPressed: onClose,
                ),
              ]),
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(10, 0, 10, 12),
              child: RolloutList(onFocusNode: onFocusNode),
            ),
          ),
        ]),
      ),
    ),
  );
}

class RolloutList extends ConsumerWidget {
  const RolloutList({super.key, required this.onFocusNode});
  final void Function(String) onFocusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(planProvider);
    final focus = ref.watch(focusedRolloutProvider)?.id;
    final all = Rollouts.ordered(data);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      _tile(context, ref, on: focus == null, key: 'default', title: 'Default', sub: 'What happens in every Rollout. All possibilities show, dashed.',
          onTap: () => ref.read(focusRolloutProvider.notifier).set(null)),
      if (all.isEmpty)
        Padding(
          padding: const EdgeInsets.fromLTRB(8, 6, 8, 4),
          child: Text('None yet. A Rollout is another way the days could go, with what has to be true for it: "leave approved", "it rains".',
              style: TextStyle(fontSize: 12, color: VaColors.muted)),
        ),
      for (final r in all) _Entry(key: ValueKey('rollout-${r.id}'), rollout: r, focused: focus == r.id, onFocusNode: onFocusNode),
    ]);
  }
}

Widget _tile(BuildContext context, WidgetRef ref, {required bool on, required String key, required String title, required String sub, required VoidCallback onTap, Color? color, Widget? trailing, List<Widget> below = const []}) => Container(
  margin: const EdgeInsets.only(bottom: 4),
  decoration: BoxDecoration(
    color: on ? VaColors.accentText.withValues(alpha: 0.10) : null,
    borderRadius: BorderRadius.circular(8),
    border: Border.all(color: on ? VaColors.accentText.withValues(alpha: 0.6) : Colors.transparent),
  ),
  child: InkWell(
    key: ValueKey('rollout-focus-$key'),
    onTap: onTap,
    borderRadius: BorderRadius.circular(8),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(8, 6, 2, 6),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Padding(padding: const EdgeInsets.only(top: 1), child: Icon(on ? Icons.visibility_rounded : Icons.visibility_outlined, size: 16, color: on ? VaColors.accentText : VaColors.faint)),
        const SizedBox(width: 8),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: color ?? VaColors.text)),
          Text(sub, style: TextStyle(fontSize: 12, color: VaColors.muted)),
          ...below,
        ])),
        ?trailing,
      ]),
    ),
  ),
);

class _Entry extends ConsumerWidget {
  const _Entry({super.key, required this.rollout, required this.focused, required this.onFocusNode});
  final Rollout rollout;
  final bool focused;
  final void Function(String) onFocusNode;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final r = rollout;
    final data = ref.watch(planProvider);
    final state = ref.watch(rolloutsProvider);
    final now = ref.watch(nowProvider);
    final status = state.statusOf(r);
    final own = data.nodes.values.where((n) => n.rollouts.contains(r.id)).toList();
    final clashes = status == RolloutStatus.possible ? state.overlaps(r.id, from: now) : const <(PlanNode, PlanNode)>[];
    final others = r.set == null ? const <Rollout>[] : [for (final o in Rollouts.ordered(data)) if (o.id != r.id && o.set == r.set) o];
    final edits = ref.read(editsProvider);
    void resolve(RolloutStatus s) => applyRollouts(context, ref, edits.resolveRollout(r.id, s), switch (s) {
      RolloutStatus.taken => '"${r.name}" is the plan now.',
      RolloutStatus.rejected => '"${r.name}" is off the plan.',
      RolloutStatus.possible => '"${r.name}" is possible again.',
    });
    PopupMenuItem<VoidCallback> item(String label, IconData icon, VoidCallback run) => PopupMenuItem(
      value: run, height: 36,
      child: Row(children: [Icon(icon, size: 16, color: VaColors.muted), const SizedBox(width: 10), Flexible(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 13, color: VaColors.text)))]),
    );
    final small = TextStyle(fontSize: 12, color: VaColors.muted);
    final color = switch (status) { RolloutStatus.taken => VaColors.success, RolloutStatus.rejected => VaColors.faint, _ => null };
    final selected = {for (final id in ref.watch(selectionProvider).nodes) if (data.nodes.containsKey(id)) id};
    final selectedDefault = {for (final id in selected) if (data.nodes[id]!.rollouts.isEmpty) id};
    return _tile(
      context, ref, on: focused, key: r.id, title: r.name, color: color,
      sub: r.conditions.isEmpty ? 'No precondition yet' : 'If ${r.conditions.join('\nand ')}',
      onTap: () {
        ref.read(focusRolloutProvider.notifier).set(focused ? null : r.id);
        final first = (own.where((n) => n.isTimed && n.effectiveEnd!.isAfter(now)).toList()..sort((a, b) => a.startAt!.compareTo(b.startAt!))).firstOrNull;
        if (!focused && first != null) WidgetsBinding.instance.addPostFrameCallback((_) => onFocusNode(first.id));
      },
      below: [
        Text([
          if (status != RolloutStatus.possible) status.name,
          '${own.length} of its own',
          if (r.omits.isNotEmpty) '${r.omits.length} left out',
          if (others.isNotEmpty) 'or ${others.map((o) => '"${o.name}"').join(', ')}',
        ].join(' · '), style: small),
        if (clashes.isNotEmpty)
          Text('${clashes.length == 1 ? 'Overlap' : '${clashes.length} overlaps'}: "${clashes.first.$1.title}" and "${clashes.first.$2.title}" ${formatDay(clashes.first.$2.startAt!.toLocal())}',
              style: small.copyWith(color: VaColors.warning)),
        if (r.notes.trim().isNotEmpty) Text(r.notes.trim(), maxLines: 3, overflow: TextOverflow.ellipsis, style: small),
        if (r.contingency case final soc?)
          TextButton.icon(
            key: ValueKey('rollout-soc-${r.id}'), onPressed: () => openSoc(soc), style: _compact,
            icon: const Icon(Icons.article_outlined, size: 14), label: const Text('Its contingency in SOC', style: TextStyle(fontSize: 12)),
          ),
        if (status == RolloutStatus.possible)
          Row(children: [
            TextButton(key: ValueKey('rollout-take-${r.id}'), onPressed: () => resolve(RolloutStatus.taken), style: _compact, child: const Text('It happened', style: TextStyle(fontSize: 12))),
            TextButton(key: ValueKey('rollout-reject-${r.id}'), onPressed: () => resolve(RolloutStatus.rejected), style: _compact, child: Text('It didn\'t', style: small)),
          ])
        else
          TextButton(key: ValueKey('rollout-reopen-${r.id}'), onPressed: () => resolve(RolloutStatus.possible), style: _compact, child: Text('Possible again', style: small)),
      ],
      trailing: PopupMenuButton<VoidCallback>(
        key: ValueKey('rollout-more-${r.id}'),
        tooltip: 'More', color: VaColors.panel, padding: EdgeInsets.zero,
        icon: Icon(Icons.more_vert_rounded, size: 17, color: VaColors.muted),
        onSelected: (run) => run(),
        itemBuilder: (_) => [
          item('Edit…', Icons.edit_outlined, () => editRollout(context, ref, rollout: r)),
          item('Duplicate as an alternative', Icons.copy_rounded, () => editRollout(context, ref, copyOf: r)),
          if (selected.isNotEmpty)
            item('Put the selection only in it', Icons.playlist_add_rounded, () => applyRollouts(context, ref, edits.setRollouts(selected, [r.id]), 'Only in "${r.name}".')),
          if (selectedDefault.isNotEmpty && !selectedDefault.every(r.omits.contains))
            item('Leave the selection out of it', Icons.remove_circle_outline_rounded, () => applyRollouts(context, ref, edits.setOmitted(selectedDefault, r.id, true), 'Left out of "${r.name}".')),
          if (selectedDefault.any(r.omits.contains))
            item('Put the selection back in it', Icons.add_circle_outline_rounded, () => applyRollouts(context, ref, edits.setOmitted(selectedDefault, r.id, false), 'Back in "${r.name}".')),
          if (r.omits.isNotEmpty)
            item('Put back all it leaves out', Icons.restore_rounded, () => applyRollouts(context, ref, edits.setOmitted(r.omits.toSet(), r.id, false), 'Back in "${r.name}".')),
          item('Delete', Icons.delete_outline_rounded, () => _delete(context, ref, r, own.length, status)),
        ],
      ),
    );
  }

  static final _compact = TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 6), minimumSize: const Size(0, 28), tapTargetSize: MaterialTapTargetSize.shrinkWrap);

  void _delete(BuildContext context, WidgetRef ref, Rollout r, int count, RolloutStatus status) => applyRollouts(
    context, ref, ref.read(editsProvider).deleteRollout(r.id),
    'Deleted "${r.name}"${count == 0 ? '' : status == RolloutStatus.taken ? '; its $count stay as Default' : ' and what was only in it'}.',
  );
}

/// The form for a Rollout: a new one, [rollout], or a copy of [copyOf].
Future<void> editRollout(BuildContext context, WidgetRef ref, {Rollout? rollout, Rollout? copyOf}) async {
  final data = ref.read(planProvider);
  final edits = ref.read(editsProvider);
  final container = ProviderScope.containerOf(context, listen: false);
  final r = await showDialog<_RolloutForm>(context: context, builder: (_) => _RolloutDialog(data: data, rollout: rollout, copyOf: copyOf));
  if (r == null || !context.mounted) return;
  if (rollout == null) {
    final (change, id) = edits.createRollout(r.name, conditions: r.conditions, alternativeTo: copyOf?.id ?? r.alternativeTo, copy: copyOf != null, branchId: r.branchId, notes: r.notes);
    if (await container.read(historyProvider.notifier).apply(change) == null) container.read(focusRolloutProvider.notifier).set(id);
    return;
  }
  final other = data.rollouts[r.alternativeTo];
  final set = other == null ? (r.alternativeTo == null ? null : rollout.set) : other.set ?? other.id;
  final change = Change.join('Edit Rollout', [
    if (other != null && other.set == null) edits.updateRollout(other.copyWith(set: set)),
    edits.updateRollout(rollout.copyWith(name: r.name, conditions: r.conditions, notes: r.notes, branchId: r.branchId, set: set)),
  ]);
  if (!change.isEmpty) await applyRollouts(context, ref, change, 'Saved "${r.name}".');
}

class _RolloutForm {
  const _RolloutForm(this.name, this.conditions, this.notes, this.alternativeTo, this.branchId);
  final String name, notes;
  final List<String> conditions;
  final String? alternativeTo, branchId;
}

class _RolloutDialog extends StatefulWidget {
  const _RolloutDialog({required this.data, this.rollout, this.copyOf});
  final PlanData data;
  final Rollout? rollout, copyOf;

  @override
  State<_RolloutDialog> createState() => _RolloutDialogState();
}

class _RolloutDialogState extends State<_RolloutDialog> {
  late final _from = widget.rollout ?? widget.copyOf;
  late final name = TextEditingController(text: widget.copyOf != null ? '${widget.copyOf!.name} (2)' : _from?.name ?? '');
  late final conditions = TextEditingController(text: _from?.conditions.join('\n') ?? '');
  late final notes = TextEditingController(text: _from?.notes ?? '');
  late final List<Rollout> _others = [for (final r in Rollouts.ordered(widget.data)) if (r.id != widget.rollout?.id) r];
  late String? alternativeTo = widget.copyOf?.id ?? (widget.rollout?.set == null ? null : _others.where((o) => o.set == widget.rollout!.set).firstOrNull?.id);
  late String? branchId = widget.data.links.containsKey(widget.rollout?.branchId) ? widget.rollout!.branchId : null;

  @override
  void dispose() {
    for (final c in [name, conditions, notes]) {
      c.dispose();
    }
    super.dispose();
  }

  void _save() {
    final lines = [for (final l in conditions.text.split('\n')) if (l.trim().isNotEmpty) l.trim().replaceFirst(RegExp(r'^if\s+', caseSensitive: false), '')];
    final title = name.text.trim().isNotEmpty ? name.text.trim() : lines.firstOrNull;
    if (title == null) return;
    Navigator.of(context).pop(_RolloutForm(title, lines, notes.text.trim(), alternativeTo, branchId));
  }

  @override
  Widget build(BuildContext context) {
    final branches = [for (final l in widget.data.liveLinks) if (l.kind == LinkKind.branch) l];
    final label = TextStyle(fontSize: 12, color: VaColors.muted, fontWeight: FontWeight.w600);
    Widget pick(String key, String none, String? value, List<(String, String)> options, void Function(String?) set) => DropdownButton<String?>(
      key: ValueKey(key),
      value: value, isExpanded: true, dropdownColor: VaColors.panel, style: TextStyle(fontSize: 13, color: VaColors.text),
      items: [
        DropdownMenuItem(value: null, child: Text(none, style: TextStyle(fontSize: 13, color: VaColors.muted))),
        for (final (id, text) in options) DropdownMenuItem(value: id, child: Text(text, overflow: TextOverflow.ellipsis)),
      ],
      onChanged: (v) => setState(() => set(v)),
    );
    return AlertDialog(
      key: const ValueKey('rollout-dialog'),
      backgroundColor: VaColors.panel,
      title: Text(widget.rollout != null ? 'Rollout' : widget.copyOf != null ? 'Duplicate "${widget.copyOf!.name}"' : 'New Rollout',
          style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: VaColors.text)),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            TextField(key: const ValueKey('rollout-name'), controller: name, autofocus: true, decoration: const InputDecoration(labelText: 'Name'), onSubmitted: (_) => _save()),
            const SizedBox(height: 12),
            TextField(
              key: const ValueKey('rollout-conditions'), controller: conditions, minLines: 2, maxLines: 6,
              decoration: const InputDecoration(labelText: 'Happens if… (one precondition a line)', hintText: 'leave approved'),
            ),
            if (widget.copyOf == null && _others.isNotEmpty) ...[
              const SizedBox(height: 12),
              Text('Excludes', style: label),
              pick('rollout-alternative', 'Nothing: it can happen beside the others', alternativeTo, [for (final o in _others) (o.id, o.name)], (v) => alternativeTo = v),
            ],
            if (branches.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text('Goes with the scenario', style: label),
              pick('rollout-branch', 'None', branchId, [
                for (final l in branches) (l.id, '${widget.data.nodes[l.from]!.title}: ${l.condition.isEmpty ? '→ ${widget.data.nodes[l.to]!.title}' : l.condition}'),
              ], (v) => branchId = v),
            ],
            const SizedBox(height: 8),
            TextField(controller: notes, minLines: 1, maxLines: 4, decoration: const InputDecoration(labelText: 'Notes')),
          ]),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(key: const ValueKey('rollout-save'), onPressed: _save, child: const Text('Save')),
      ],
    );
  }
}
