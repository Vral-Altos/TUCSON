import 'package:flutter/material.dart';
import 'package:plan_core/plan_core.dart';

import '../theme.dart';

/// What was picked; [id] null: none for now.
class PickedParent {
  const PickedParent(this.id);
  final String? id;
}

/// Asks what [ids], as [kind], hang from: the open nodes of the level above,
/// the likeliest first. Null when dismissed. [optional]: it may be left for
/// later (it then waits on the Processing list).
Future<PickedParent?> pickParent(BuildContext context, PlanData data, NodeKind kind, Set<String> ids, {bool optional = false}) => showDialog<PickedParent>(
  context: context,
  builder: (_) => _ParentPicker(data: data, kind: kind, ids: ids, optional: optional),
);

class _ParentPicker extends StatefulWidget {
  const _ParentPicker({required this.data, required this.kind, required this.ids, required this.optional});
  final PlanData data;
  final NodeKind kind;
  final Set<String> ids;
  final bool optional;

  @override
  State<_ParentPicker> createState() => _ParentPickerState();
}

class _ParentPickerState extends State<_ParentPicker> {
  String _query = '';
  late final List<(PlanNode, String)> _all = _candidates();

  List<(PlanNode, String)> _candidates() {
    final d = widget.data;
    final wanted = Cascade.parentsOf(widget.kind);
    final parent = {for (final l in d.liveLinks) if (l.kind == LinkKind.breakdown) l.to: l.from};
    String path(PlanNode n) {
      final names = <String>[];
      var id = parent[n.id];
      while (id != null && names.length < 3) {
        names.insert(0, d.nodes[id]!.title);
        id = parent[id];
      }
      return names.join(' › ');
    }

    final titles = [for (final id in widget.ids) if (d.nodes[id] case final n?) TitleKey.of(n.title)];
    final scored = [
      for (final n in d.nodes.values)
        if (wanted.contains(n.kind) && !n.status.isClosed && !widget.ids.contains(n.id))
          (n, path(n), titles.fold(0.0, (m, t) {
            final s = t.similarity(TitleKey.of('${n.title} ${path(n)}'));
            return s > m ? s : m;
          })),
    ]..sort((x, y) {
        final c = y.$3.compareTo(x.$3);
        return c != 0 ? c : (y.$1.updatedAt ?? DateTime(0)).compareTo(x.$1.updatedAt ?? DateTime(0));
      });
    return [for (final (n, p, _) in scored) (n, p)];
  }

  @override
  Widget build(BuildContext context) {
    final wanted = Cascade.parentsOf(widget.kind).map((k) => k.label).join(' or ');
    final q = _query.toLowerCase();
    final shown = [for (final c in _all) if (q.isEmpty || '${c.$1.title} ${c.$2}'.toLowerCase().contains(q)) c];
    void pick(String? id) => Navigator.of(context).pop(PickedParent(id));
    return AlertDialog(
      key: const ValueKey('parent-picker'),
      backgroundColor: VaColors.panel,
      title: Text('Under which $wanted?', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700, color: VaColors.text)),
      contentPadding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      content: SizedBox(
        width: 420,
        height: 340,
        child: Column(children: [
          TextField(
            autofocus: true,
            decoration: const InputDecoration(hintText: 'Search'),
            onChanged: (v) => setState(() => _query = v.trim()),
            onSubmitted: (_) => shown.isEmpty ? null : pick(shown.first.$1.id),
          ),
          const SizedBox(height: 8),
          Expanded(
            child: shown.isEmpty
                ? Center(child: Text(_all.isEmpty ? 'There is no open $wanted yet.' : 'None by that name.', style: TextStyle(fontSize: 13, color: VaColors.muted)))
                : ListView(children: [
                    for (final (n, path) in shown)
                      ListTile(
                        key: ValueKey('parent-${n.id}'),
                        dense: true,
                        contentPadding: const EdgeInsets.symmetric(horizontal: 6),
                        leading: Icon(kindIcon(n.kind), size: 17, color: nodeHue(n)),
                        title: Text(n.title, style: TextStyle(fontSize: 13, color: VaColors.text)),
                        subtitle: path.isEmpty ? null : Text(path, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: VaColors.muted)),
                        onTap: () => pick(n.id),
                      ),
                  ]),
          ),
        ]),
      ),
      actions: [
        if (widget.optional) TextButton(onPressed: () => pick(null), child: const Text('Decide later')),
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
      ],
    );
  }
}
