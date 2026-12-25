import 'cascade.dart';
import 'changes.dart';
import 'edits.dart';
import 'models.dart';
import 'threads.dart';
import 'uso.dart';

/// A place in the Standing Order: in [thread]'s own list, or among the Tasks
/// of its Deliverable [under]; right after the entry [after] (null: first).
class UsoPlace {
  const UsoPlace(this.thread, {this.under, this.after});

  /// [UsoThread.id].
  final String thread;
  final String? under;
  final String? after;
}

/// Putting the plan in order by hand. An entry's place is where it hangs (its
/// breakdown link, or its area) and its `sequence`, so an entry is always in
/// one place: a move changes the link it has instead of adding one, and
/// writes only the entries whose number must change.
extension OrderEdits on PlanEdits {
  /// Puts [id] at [to], or says why it cannot go there ([CascadeError]).
  Change moveInOrder(String id, UsoPlace to, {required DateTime now}) {
    final n = data.nodes[id];
    if (n == null) throw const CascadeError('It is not in the plan any more.');
    final uso = Uso.of(data, now: now, horizon: null);
    final thread = uso.threads.where((t) => t.id == to.thread || t.members.contains(to.thread)).firstOrNull;
    if (thread == null) throw const CascadeError('That column is not there any more.');
    final List<UsoItem> list;
    if (to.under == null) {
      list = thread.items;
    } else {
      final over = thread.items.where((i) => i.node.id == to.under).firstOrNull;
      if (over == null) throw const CascadeError('That Deliverable is not there any more.');
      if (n.kind != NodeKind.task) throw CascadeError('${Cascade.rule(n.kind)}.');
      list = over.tasks;
    }
    final there = list.any((i) => i.node.id == id);
    final ids = [for (final i in list) if (i.node.id != id) i.node.id];
    final at = to.after == null ? 0 : ids.indexOf(to.after!) + 1;
    final change = there ? const Change('Reorder', []) : _hang(n, thread, to.under, at == 0 ? ids.firstOrNull : ids[at - 1]);
    final base = data.after(change), wanted = [...ids.take(at), id, ...ids.skip(at)];
    List<String> shown(Change c) {
      final t = Uso.of(base.after(c), now: now, horizon: null).threads.firstWhere((t) => t.members.contains(thread.id));
      return [for (final i in to.under == null ? t.items : t.items.firstWhere((i) => i.node.id == to.under).tasks) i.node.id];
    }

    // A number between its neighbours is enough, unless dependencies already
    // set their order; then all are numbered. What it depends on stays before it.
    for (final c in [_sequence(base, id, ids, at), PlanEdits(base, newId).reorder(wanted)]) {
      if (_same(shown(c), wanted)) return Change.join('Reorder', [change, c]);
    }
    final order = shown(PlanEdits(base, newId).reorder(wanted));
    final first = [for (final (i, x) in order.indexed) if (i >= wanted.length || wanted[i] != x) x].firstOrNull;
    throw CascadeError('It cannot go there: "${base.nodes[first]?.title ?? n.title}" has to come first, by its dependencies.');
  }

  static bool _same(List<String> a, List<String> b) => a.length == b.length && a.indexed.every((e) => b[e.$1] == e.$2);

  /// Puts [id] under [parentId], right after its child [after] (null: first).
  /// [from]: the parent it leaves, for a Session that serves several Tasks.
  Change moveChild(String id, String parentId, {String? after, String? from}) {
    final n = data.nodes[id], p = data.nodes[parentId];
    if (n == null || p == null) throw const CascadeError('It is not in the plan any more.');
    if (Cascade.refuse(p.kind, n.kind) case final why?) throw CascadeError(why);
    final kids = [for (final k in _children(parentId)) if (k.id != id) k.id];
    final hangs = data.liveLinks.any((l) => l.kind == LinkKind.breakdown && l.from == parentId && l.to == id);
    final change = hangs ? const Change('Move', []) : _relink(n, parentId, from: from);
    return Change.join('Move', [change, _sequence(data.after(change), id, kids, after == null ? 0 : kids.indexOf(after) + 1)]);
  }

  /// A new child of [parentId] right after [after] (null: last), without a
  /// time. Its level: [kind], else that of its siblings, else the usual one.
  (Change, String) addChild(String parentId, String title, {NodeKind? kind, String? after, int? estMinutes, DateTime? dueAt, int priority = 0, DeliverableForm? form}) {
    final p = data.nodes[parentId];
    if (p == null) throw const CascadeError('It is not in the plan any more.');
    final kids = _children(parentId);
    final k = kind ?? childKind(parentId);
    if (k == null) throw CascadeError('A ${p.kind.label} is not broken down further.');
    final (made, id) = createNode(kind: k, title: title, canvasId: '', x: 0, y: 0, place: false, dueAt: dueAt, priority: priority, form: form, linkFrom: parentId, linkKind: LinkKind.breakdown);
    final node = PlanNode.fromFields(id, made.writes.first.after!).copyWith(estMinutes: estMinutes);
    final add = Change(made.label, [DocWrite(PlanCollections.nodes, id, after: node.toFields()), ...made.writes.skip(1)]);
    final ids = [for (final x in kids) x.id];
    final at = after == null ? ids.length : ids.indexOf(after) + 1;
    return (Change.join(made.label, [add, _sequence(data.after(add), id, ids, at)]), id);
  }

  /// What a new child of [parentId] is: what its children are, else the usual
  /// next level. Null for a Session.
  NodeKind? childKind(String parentId) =>
      _children(parentId).where((k) => Cascade.fits(data.nodes[parentId]!.kind, k.kind)).lastOrNull?.kind ??
      Cascade.childrenOf(data.nodes[parentId]!.kind).firstOrNull;

  /// [parentId]'s open and closed children, in order.
  List<PlanNode> _children(String parentId) => Uso.ordered([
    for (final l in data.liveLinks)
      if (l.kind == LinkKind.breakdown && l.from == parentId) data.nodes[l.to]!,
  ], const {});

  /// Moves [n] into [thread]: under [under], else beside [beside], else
  /// straight into the thread's first project or area.
  Change _hang(PlanNode n, UsoThread thread, String? under, String? beside) {
    if (under != null) return _relink(n, under);
    String? parentOf(String id) => data.liveLinks.where((l) => l.kind == LinkKind.breakdown && l.to == id).firstOrNull?.from;
    final near = beside == null ? null : parentOf(beside);
    if (near != null && Cascade.fits(data.nodes[near]!.kind, n.kind)) return _relink(n, near);
    final area = near == null && beside != null
        ? data.nodes[beside]!.area ?? 'other'
        : thread.members.where((m) => m.startsWith('area:')).firstOrNull?.substring(5);
    final project = data.nodes[near]?.kind == NodeKind.project ? data.nodes[near] : thread.projects.firstOrNull;
    if (project case final p? when near != null || area == null || Cascade.fits(p.kind, n.kind)) {
      if (Cascade.fits(p.kind, n.kind)) return _relink(n, p.id);
      final milestones = [for (final k in _children(p.id)) if (k.kind == NodeKind.milestone && !k.status.isClosed) k];
      if (milestones.isNotEmpty) return _relink(n, milestones.first.id);
      throw CascadeError('${Cascade.rule(n.kind)}: drop it on a Deliverable of "${thread.name}".');
    }
    if (area == null) throw const CascadeError('That column has no project or area to move it to.');
    if (n.kind != NodeKind.task && parentOf(n.id) != null) {
      throw CascadeError('${Cascade.rule(n.kind)}: it cannot leave its project for "${thread.name}".');
    }
    return Change('Move', [
      ...updateNodes([n.copyWith(area: area == 'other' ? null : area)]).writes,
      ...deleteLinks({for (final l in data.links.values) if (l.kind == LinkKind.breakdown && l.to == n.id) l.id}).writes,
    ]);
  }

  /// Hangs [n] from [parentId] by the breakdown link it has (one written by
  /// two devices at once still has one parent), else by a new one. A Session
  /// that serves several Tasks leaves only [from].
  Change _relink(PlanNode n, String parentId, {String? from}) {
    final p = data.nodes[parentId]!;
    if (Cascade.refuse(p.kind, n.kind) case final why?) throw CascadeError(why);
    final links = [for (final l in data.links.values) if (l.kind == LinkKind.breakdown && l.to == n.id) l]
      ..sort((a, b) => (a.from == from ? 0 : 1) - (b.from == from ? 0 : 1) != 0 ? (a.from == from ? -1 : 1) : a.id.compareTo(b.id));
    final area = Change('Move', [if (n.area != null && _inProject(parentId)) ...updateNodes([n.copyWith(area: null)]).writes]);
    if (links.isEmpty) return Change.join('Move', [area, setParent({n.id}, parentId)]);
    final had = links.where((l) => l.from == parentId).firstOrNull;
    final gone = {for (final l in links) if (l != (had ?? links.first) && (n.kind != NodeKind.session || had != null && l == links.first)) l.id};
    return Change.join('Move', [
      if (had == null) updateLinks([links.first.copyWith(from: parentId)]),
      deleteLinks(gone),
      area,
    ]);
  }

  bool _inProject(String id) {
    final seen = {id}, stack = [id];
    while (stack.isNotEmpty) {
      final x = stack.removeLast();
      if (data.nodes[x]!.kind == NodeKind.project) return true;
      stack.addAll([for (final l in data.liveLinks) if (l.kind == LinkKind.breakdown && l.to == x && seen.add(l.from)) l.from]);
    }
    return false;
  }

  /// Gives [id] a number between its neighbours at [at] of [others]; where
  /// there is none, numbers the whole list.
  Change _sequence(PlanData after, String id, List<String> others, int at) {
    double? of(int i) => after.nodes[others[i]]?.sequence;
    final edits = PlanEdits(after, newId);
    final before = at == 0 ? 0.0 : of(at - 1), next = at == others.length ? null : of(at);
    final open = at == others.length || next != null;
    if (before != null && open && (at == 0 || before > 0) && (next == null || next - before > 1e-6)) {
      final s = next == null ? before + 1 : (before + next) / 2;
      return edits.updateNodes([after.nodes[id]!.copyWith(sequence: s)], label: 'Reorder');
    }
    return edits.reorder([...others.take(at), id, ...others.skip(at)]);
  }

  // ── The threads of work ──

  /// The setting as it stands, with every thread of [uso] in it.
  List<ThreadSetting> _settings(Uso uso) {
    final own = {for (final t in data.threads.threads) for (final m in t.members) m: t};
    final out = [for (final t in uso.threads) own[t.id] ?? ThreadSetting(members: t.members)];
    return [...out, for (final t in data.threads.threads) if (!out.contains(t)) t];
  }

  Change _change(Uso uso, String id, ThreadSetting Function(ThreadSetting) f) => saveThreads(ThreadSettings(threads: [
    for (final t in _settings(uso)) t.members.contains(id) ? f(t) : t,
  ]));

  /// An empty name: its project's own.
  Change renameThread(Uso uso, String id, String name) => _change(uso, id, (t) => t.copyWith(name: name.trim()));

  Change hideThread(Uso uso, String id, {bool hidden = true}) => _change(uso, id, (t) => t.copyWith(hidden: hidden));

  /// Puts the column [id] right before the column [before] (null: last).
  Change moveThread(Uso uso, String id, {String? before}) {
    if (id == before) return const Change('Threads', []);
    final all = _settings(uso);
    final t = all.firstWhere((t) => t.members.contains(id));
    all.remove(t);
    final at = before == null ? uso.threads.length - 1 : all.indexWhere((t) => t.members.contains(before));
    all.insert(at, t);
    return saveThreads(ThreadSettings(threads: all));
  }

  /// Makes [id] part of [into]: one order, [into]'s work first to begin with.
  Change mergeThreads(Uso uso, String id, {required String into}) {
    if (id == into) return const Change('Threads', []);
    final all = _settings(uso);
    final from = all.firstWhere((t) => t.members.contains(id));
    UsoThread named(String x) => uso.threads.firstWhere((t) => t.id == x);
    return Change.join('Merge threads', [
      saveThreads(ThreadSettings(threads: [
        for (final t in all)
          if (t.members.contains(into)) t.copyWith(members: [...t.members, ...from.members]) else if (t != from) t,
      ])),
      reorder([for (final x in [into, id]) for (final i in named(x).items) i.node.id]),
    ]);
  }

  /// Every member of the merged thread [id] a column of its own again.
  Change splitThread(Uso uso, String id) => saveThreads(ThreadSettings(threads: [
    for (final t in _settings(uso))
      if (t.members.contains(id)) ...[for (final (i, m) in t.members.indexed) ThreadSetting(name: i == 0 ? t.name : '', members: [m])] else t,
  ]));
}
