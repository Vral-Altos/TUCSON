import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plan_core/plan_core.dart';
import 'package:tucson_app/data/plan_repository.dart';
import 'package:tucson_app/data/providers.dart';
import 'package:tucson_app/ui/format.dart';

Future<PlanData> load(PlanRepository repo) async => (await repo.watch().first).$1;

void main() {
  late FakeFirebaseFirestore db;
  late PlanRepository repo;
  var n = 0;
  String id(String c) => '${c.split('_').last}${n++}';
  final clock = DateTime(2026, 11, 18, 10);

  setUp(() {
    db = FakeFirebaseFirestore();
    repo = PlanRepository(db, now: () => clock);
    n = 0;
  });

  test('the repository loads all four collections as plain models', () async {
    await db.collection(PlanCollections.nodes).doc('a').set({
      'kind': 'milestone', 'title': 'Ship', 'startAt': Timestamp.fromDate(DateTime(2026, 11, 20, 9)),
    });
    await db.collection(PlanCollections.canvases).doc('c').set({'name': 'Plan', 'kind': 'flow'});
    await db.collection(PlanCollections.placements).doc('c__a').set({'canvasId': 'c', 'nodeId': 'a', 'x': 1, 'y': 2});
    final data = await load(repo);
    expect(data.nodes['a']!.startAt, DateTime(2026, 11, 20, 9));
    expect(data.canvases['c']!.kind, CanvasKind.flow);
    expect(data.placementsOn('c').single.x, 1);
    expect(data.links, isEmpty);
  });

  group('Events load by date', () {
    Future<void> event(String id, DateTime? at) => db.collection(PlanCollections.nodes).doc(id).set({
      'kind': 'event', 'title': id, 'startAt': at == null ? null : Timestamp.fromDate(at),
    });

    test('near ones at once, untimed and referenced ones always, others when asked for', () async {
      await event('near', clock.add(const Duration(days: 2)));
      await event('far', clock.add(const Duration(days: 200)));
      await event('old', clock.subtract(const Duration(days: 200)));
      await event('untimed', null);
      await event('linked', clock.add(const Duration(days: 300)));
      await db.collection(PlanCollections.nodes).doc('late').set({
        'kind': 'task', 'title': 'late', 'startAt': Timestamp.fromDate(clock.add(const Duration(days: 250))),
      });
      await db.collection(PlanCollections.links).doc('l').set({'from': 'late', 'to': 'linked', 'kind': 'dependency'});
      final seen = <Set<String>>[];
      final sub = repo.watch().listen((e) => seen.add(e.$1.nodes.keys.toSet()));
      await pumpEventQueue();
      expect(seen.first, {'near', 'untimed', 'late'});
      expect(seen.last, {'near', 'untimed', 'late', 'linked'});

      repo.ensureRange(clock, clock.add(const Duration(days: 201)));
      await pumpEventQueue();
      expect(seen.last, contains('far'));
      expect(seen.last, isNot(contains('old')));
      await sub.cancel();
    });

    test('an edit stays in sight when it moves an Event out of the loaded dates, and a deletion goes', () async {
      await event('e', clock);
      PlanData? data;
      final sub = repo.watch().listen((e) => data = e.$1);
      await pumpEventQueue();
      final before = data!.nodes['e']!;
      final there = clock.add(const Duration(days: 400));
      await repo.apply(Change('Move', [
        DocWrite(PlanCollections.nodes, 'e', before: before.toFields(), after: before.copyWith(startAt: there).toFields()),
      ]));
      await pumpEventQueue();
      expect(data!.nodes['e']!.startAt, there);
      await repo.apply(Change('Delete', [DocWrite(PlanCollections.nodes, 'e', before: before.toFields())]));
      await pumpEventQueue();
      expect(data!.nodes, isEmpty);
      await sub.cancel();
    });
  });

  test('create, delete and undo restore nodes, links and placements exactly', () async {
    var edits = PlanEdits(PlanData(), id, clock: () => clock);
    final (c1, parent) = edits.createNode(kind: NodeKind.project, title: 'P', canvasId: 'c', x: 0, y: 0);
    await repo.apply(c1);
    // The parent may not be loaded yet when the child is made: its kind is passed.
    final (c2, child) = edits.createNode(
      kind: NodeKind.task, title: 'T', canvasId: 'c', x: 300, y: 0, linkFrom: parent, linkFromKind: NodeKind.project,
      startAt: DateTime(2026, 11, 19, 9), endAt: DateTime(2026, 11, 19, 11),
    );
    await repo.apply(c2);
    var data = await load(repo);
    expect(data.nodes.length, 2);
    final link = data.links.values.single;
    expect((link.from, link.to, link.kind), (parent, child, LinkKind.breakdown));
    expect(data.nodes[child]!.endAt, DateTime(2026, 11, 19, 11));

    edits = PlanEdits(data, id, clock: () => clock);
    final delete = edits.deleteNodes({parent});
    await repo.apply(delete);
    data = await load(repo);
    expect(data.nodes.keys, [child]);
    expect(data.links, isEmpty);
    expect(data.placements.keys, ['c__$child']);

    await repo.apply(delete.inverse);
    data = await load(repo);
    expect(data.nodes.length, 2);
    expect(data.links.values.single.kind, LinkKind.breakdown);
    expect(data.placements.length, 2);
  });

  test('history: undo and redo go through the repository', () async {
    final container = ProviderContainer(overrides: [firestoreProvider.overrideWithValue(db)]);
    addTearDown(container.dispose);
    container.listen(planStreamProvider, (_, _) {});
    await container.read(planStreamProvider.future);
    final edits = container.read(editsProvider);
    final (change, nodeId) = edits.createNode(kind: NodeKind.goal, title: 'G', canvasId: 'c', x: 0, y: 0);
    final history = container.read(historyProvider.notifier);
    await history.apply(change);
    expect((await db.collection(PlanCollections.nodes).get()).docs.single.id, nodeId);
    await history.undo();
    expect((await db.collection(PlanCollections.nodes).get()).docs, isEmpty);
    expect(container.read(historyProvider).redo.length, 1);
    await history.redo();
    expect((await db.collection(PlanCollections.nodes).get()).docs.single['title'], 'G');
    expect(container.read(historyProvider).undo.single.label, 'Add goal');
  });

  test("reverting TUCSON's change restores the plan; edits made since block it", () async {
    final container = ProviderContainer(overrides: [firestoreProvider.overrideWithValue(db)]);
    addTearDown(container.dispose);
    container.listen(planStreamProvider, (_, _) {});
    // TUCSON added a node (as tucson_mcp writes it: the node plus its log entry).
    const node = PlanNode(id: 'a', kind: NodeKind.task, title: 'By TUCSON');
    final change = Change('Add task', [DocWrite(PlanCollections.nodes, 'a', after: node.toFields())]);
    await repo.apply(change);
    await db.collection(PlanCollections.changes).doc('c1')
        .set(AgentChange(id: 'c1', summary: 'Added task', reason: 'r', at: clock, change: change).toFields());
    await container.read(planStreamProvider.future);
    await Future<void>.delayed(Duration.zero);
    final history = container.read(historyProvider.notifier);

    // Edited since: refused.
    await db.collection(PlanCollections.nodes).doc('a').update({'title': 'Renamed by me'});
    await Future<void>.delayed(Duration.zero);
    final entry = AgentChange.fromFields('c1', PlanRepository.plain((await db.collection(PlanCollections.changes).doc('c1').get()).data()!));
    expect(await history.revertAgentChange(entry), contains('Changed since'));
    expect((await db.collection(PlanCollections.nodes).doc('a').get()).exists, isTrue);

    // As TUCSON left it: reverted, marked, and undoable.
    await db.collection(PlanCollections.nodes).doc('a').update({'title': 'By TUCSON'});
    await Future<void>.delayed(Duration.zero);
    expect(await history.revertAgentChange(entry), isNull);
    expect((await db.collection(PlanCollections.nodes).doc('a').get()).exists, isFalse);
    expect((await db.collection(PlanCollections.changes).doc('c1').get()).data()!['revertedAt'], isNotNull);
    await history.undo();
    expect((await db.collection(PlanCollections.nodes).doc('a').get()).data()!['title'], 'By TUCSON');
  });

  test('taking a branch rejects the pending alternatives in one change', () async {
    final data = PlanData(nodes: {
      'd': const PlanNode(id: 'd', kind: NodeKind.decision, title: 'Visa?'),
      'a': const PlanNode(id: 'a', kind: NodeKind.task, title: 'Fly'),
      'b': const PlanNode(id: 'b', kind: NodeKind.task, title: 'Reapply'),
    }, links: {
      'x': const PlanLink(id: 'x', from: 'd', to: 'a', kind: LinkKind.branch, condition: 'approved'),
      'y': const PlanLink(id: 'y', from: 'd', to: 'b', kind: LinkKind.branch, condition: 'refused'),
    });
    final change = PlanEdits(data, id, clock: () => clock).resolve('x', BranchOutcome.taken);
    expect(change.writes.map((w) => (w.id, w.after!['outcome'])), [('x', 'taken'), ('y', 'rejected')]);
    expect(change.inverse.writes.map((w) => w.after!['outcome']), ['pending', 'pending']);
  });

  test('duplicate copies nodes and the links among them', () {
    final data = PlanData(nodes: {
      'a': const PlanNode(id: 'a', kind: NodeKind.task, title: 'A', status: NodeStatus.done),
      'b': const PlanNode(id: 'b', kind: NodeKind.task, title: 'B'),
      'c': const PlanNode(id: 'c', kind: NodeKind.task, title: 'C'),
    }, links: {
      'ab': const PlanLink(id: 'ab', from: 'a', to: 'b', kind: LinkKind.dependency),
      'bc': const PlanLink(id: 'bc', from: 'b', to: 'c', kind: LinkKind.dependency),
    }, placements: {
      'k__a': const Placement(canvasId: 'k', nodeId: 'a', x: 10, y: 10),
      'k__b': const Placement(canvasId: 'k', nodeId: 'b', x: 50, y: 10),
    });
    final (change, copies) = PlanEdits(data, id, clock: () => clock).duplicate({'a', 'b'}, 'k');
    expect(copies.length, 2);
    final nodes = change.writes.where((w) => w.collection == PlanCollections.nodes).toList();
    expect(nodes.every((w) => w.after!['status'] == 'planned'), isTrue);
    expect(change.writes.where((w) => w.collection == PlanCollections.links).length, 1); // only a→b
    expect(change.writes.where((w) => w.collection == PlanCollections.placements).map((w) => w.after!['x']), [42, 82]);
  });

  test('deleting a canvas removes only its placements', () {
    final data = PlanData(canvases: {
      'k': const PlanCanvas(id: 'k', name: 'K', kind: CanvasKind.flow),
    }, placements: {
      'k__a': const Placement(canvasId: 'k', nodeId: 'a', x: 0, y: 0),
      'z__a': const Placement(canvasId: 'z', nodeId: 'a', x: 0, y: 0),
    }, nodes: {
      'a': const PlanNode(id: 'a', kind: NodeKind.task, title: 'A'),
    });
    final change = PlanEdits(data, id, clock: () => clock).deleteCanvas('k');
    expect(change.writes.map((w) => w.id), ['k__a', 'k']);
  });

  group('field times', () {
    final now = DateTime(2026, 11, 18, 10);
    test('parseWhen reads the quick-entry grammar without @', () {
      expect(parseWhen('fri 14:00', now: now)!.at, DateTime(2026, 11, 20, 14));
      expect(parseWhen('fri 14:00', now: now)!.hasTime, isTrue);
      final r = parseWhen('tmr 9-11', now: now)!;
      expect((r.at, r.until), (DateTime(2026, 11, 19, 9), DateTime(2026, 11, 19, 11)));
      expect(parseWhen('21/11', now: now)!.hasTime, isFalse);
      expect(parseWhen('15:30', now: now, day: DateTime(2026, 12, 1))!.at, DateTime(2026, 12, 1, 15, 30));
      expect(parseWhen('20/11/2026 14:00', now: now)!.at, DateTime(2026, 11, 20, 14));
      expect(parseWhen('someday', now: now), isNull);
      expect(parseWhen('', now: now), isNull);
    });

    test('formatSpan is compact', () {
      expect(formatSpan(DateTime(2026, 11, 18, 14), DateTime(2026, 11, 18, 15, 30), withDay: false), '14:00–15:30');
      expect(formatSpan(DateTime(2026, 11, 21), DateTime(2026, 11, 22)), 'Sat 21 Nov');
      expect(formatSpan(DateTime(2026, 11, 21), DateTime(2026, 11, 24)), 'Sat 21 Nov → Mon 23 Nov');
      expect(formatDuration(const Duration(minutes: 90)), '1h 30m');
    });
  });
}
