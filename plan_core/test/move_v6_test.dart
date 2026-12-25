import 'package:plan_core/plan_core.dart';
import 'package:test/test.dart';

final now = DateTime.utc(2026, 12, 25, 4);
final at = DateTime.utc(2026, 12, 28, 2), to = at.add(const Duration(hours: 1));

Map<String, Object?> doc(String kind, {Map<String, Object?> more = const {}}) =>
    {'model': 5, 'kind': kind, 'title': 'x', 'notes': '', 'status': 'planned', 'priority': 0, 'startAt': null, 'endAt': null, 'dueAt': null, 'createdAt': now, 'updatedAt': now, ...more};
const google = {'source': 'calendar', 'calendarId': 'c', 'eventId': 'ev', 'link': 'https://x', 'color': '#112233', 'googleDefault': true};

typedef Docs = Map<String, Map<String, Object?>>;

(PlanMove, PlanData) move(Docs nodes, List<(String, String)> under, {List<(String, String)> deps = const [], Docs items = const {}, Docs canvases = const {}, Docs places = const {}}) {
  var i = 0;
  Map<String, Object?> link(String a, String b, String k) => {'from': a, 'to': b, 'kind': k, 'condition': '', 'outcome': 'pending', 'createdAt': now, 'updatedAt': now};
  final links = {for (final (a, b) in under) '$a>$b': link(a, b, 'breakdown'), for (final (a, b) in deps) '$a-$b': link(a, b, 'dependency')};
  final m = PlanMove.of(nodes: nodes, links: links, processing: items, canvases: canvases, placements: places, newId: (_) => 'new${i++}', now: now);
  final before = PlanData(
    nodes: {for (final e in nodes.entries) e.key: PlanNode.fromFields(e.key, e.value)},
    links: {for (final e in links.entries) e.key: PlanLink.fromFields(e.key, e.value)},
    processing: {for (final e in items.entries) e.key: ProcessingItem.fromFields(e.key, e.value)},
    canvases: {for (final e in canvases.entries) e.key: PlanCanvas.fromFields(e.key, e.value)},
    placements: {for (final e in places.entries) e.key: Placement.fromFields(e.value)},
  );
  final after = before.after(m.change);
  // Whatever was moved obeys the rules, keeps every id, and is of the new model.
  for (final n in after.nodes.values) {
    expect(PlanRules.node(n), isNull, reason: n.id);
  }
  expect(after.nodes.keys, containsAll(nodes.keys));
  expect({for (final w in m.change.writes) if (w.collection == PlanCollections.nodes) w.after!['model']}, {6});
  expect({for (final w in m.change.writes) if (w.collection == PlanCollections.nodes) w.id}, containsAll(nodes.keys), reason: 'older code may write over none');
  // Every Google event is still held, once.
  List<Object?> held(Iterable<PlanNode> l) => [for (final n in l) if (n.eventId != null) '${n.calendarId}/${n.eventId} ${n.startAt} ${n.endAt} ${n.title}']..sort();
  expect(held(after.nodes.values), held(before.nodes.values));
  // And back again, exactly.
  final back = after.after(m.change.inverse);
  expect(back.nodes, before.nodes);
  expect(back.links, before.links);
  expect(back.placements, before.placements);
  expect(back.processing, before.processing);
  return (m, after);
}

List<String> parents(PlanData d, String id) => [for (final l in d.links.values) if (l.to == id && l.kind == LinkKind.breakdown) l.from]..sort();
List<PlanNode> kids(PlanData d, String id) => [for (final l in d.links.values) if (l.from == id && l.kind == LinkKind.breakdown) d.nodes[l.to]!];

void main() {
  test('a Feature is a Deliverable of form feature, with its links and time', () {
    final (_, d) = move({'m': doc('milestone'), 'f': doc('feature', more: {'startAt': at, 'dueAt': to}), 't': doc('task')}, [('m', 'f'), ('f', 't')]);
    expect((d.nodes['f']!.kind, d.nodes['f']!.form, d.nodes['f']!.startAt), (NodeKind.deliverable, DeliverableForm.feature, at));
    expect((parents(d, 'f'), parents(d, 't')).toString(), '([m], [f])');
  });

  test('a Task with a Google event: a Session under it takes time, event and reminders; the due date and its reminder stay', () {
    final (m, d) = move({
      'm': doc('milestone'),
      't': doc('task', more: {'startAt': at, 'endAt': to, 'dueAt': to, ...google, 'estMinutes': 45, 'pin': 1.0, 'area': 'admin',
        'reminders': [{'anchor': 'start', 'minutes': 15}, {'anchor': 'due', 'minutes': 60}]}),
    }, [('m', 't')], canvases: {
      'f': const PlanCanvas(id: 'f', name: 'F', kind: CanvasKind.flow).toFields(), 'z': const PlanCanvas(id: 'z', name: 'Z', kind: CanvasKind.timescale).toFields(),
    }, places: {
      for (final c in ['f', 'z']) '${c}__t': Placement(canvasId: c, nodeId: 't', x: 5, y: 6).toFields(),
    });
    final t = d.nodes['t']!, s = kids(d, 't').single;
    expect((t.isTimed, t.eventId, t.calendarId, t.dueAt, t.pin, t.reminders!.single.short), (false, null, null, to, 1.0, '1h due'));
    expect((s.kind, s.startAt, s.endAt, s.calendarId, s.eventId, s.googleDefault, s.estMinutes, s.area, s.reminders!.single.short),
        (NodeKind.session, at, to, 'c', 'ev', true, 45, 'admin', '15m'));
    expect(m.cases, {'task with an event': ['t']});
    expect(d.placements.keys.toSet(), {'f__t', 'f__${s.id}', 'z__${s.id}'});
  });

  test('a Task with a time only, with Sessions of its own, or with a start alone', () {
    final (_, d) = move({
      't': doc('task', more: {'startAt': at, 'endAt': to, 'area': 'home'}), 's': doc('session', more: {...google, 'startAt': to, 'endAt': to.add(const Duration(hours: 1))}),
      'u': doc('task', more: {'startAt': at, 'area': 'home'}),
      'w': doc('task', more: {'startAt': at, 'endAt': at.add(const Duration(days: 7)), 'area': 'home'}),
    }, [('t', 's')]);
    final made = kids(d, 't').singleWhere((x) => x.id != 's');
    expect((made.startAt, made.endAt, made.isFromCalendar, made.estMinutes), (at, to, false, null));
    expect(d.nodes['s']!.eventId, 'ev');
    expect((kids(d, 'u').single.startAt, kids(d, 'u').single.endAt), (at, null));
    expect((kids(d, 'w').single.endAt, kids(d, 'w').single.estMinutes), (at.add(const Duration(days: 7)), null));
  });

  test('a Subtask with Sessions is a Task beside its parent, depending where it did; one without is a Session', () {
    final (m, d) = move({
      'm': doc('milestone'), 't': doc('task'), 'a': doc('subtask'), 'b': doc('subtask', more: {'startAt': at, 'endAt': to, ...google}), 's': doc('session'), 'x': doc('task', more: {'area': 'home'}),
      'loose': doc('subtask'),
    }, [('m', 't'), ('t', 'a'), ('t', 'b'), ('a', 's')], deps: [('x', 'a'), ('a', 'b')]);
    expect((d.nodes['a']!.kind, d.nodes['b']!.kind, d.nodes['b']!.eventId), (NodeKind.task, NodeKind.session, 'ev'));
    expect((parents(d, 'a'), parents(d, 'b'), parents(d, 's')).toString(), '([m], [t], [a])');
    expect({for (final l in d.links.values) if (l.kind == LinkKind.dependency) (l.from, l.to)}, {('x', 'a'), ('a', 'b')});
    expect(m.cases, {'subtask → task': ['a', 'loose'], 'subtask → session': ['b']});
  });

  test('agent work on a Task goes to its Sessions, or a new one without a time; what is in his calendar stays his', () {
    final (_, d) = move({
      'm': doc('milestone'), 't': doc('task', more: {'executor': 'ironforge', 'dueAt': to}), 'u': doc('task', more: {'executor': 'ironforge'}),
      's': doc('session'), 'h': doc('session', more: {'startAt': at, 'endAt': to, ...google}), 'k': doc('session', more: {'executor': 'ironforge'}),
    }, [('m', 't'), ('m', 'u'), ('u', 's'), ('u', 'h')]);
    final made = kids(d, 't').single;
    expect((made.isAgentWork, made.isTimed, d.nodes['t']!.executor, d.nodes['t']!.dueAt), (true, false, null, to));
    expect((d.nodes['s']!.isAgentWork, d.nodes['h']!.isAgentWork, d.nodes['k']!.isAgentWork), (true, false, true));
    expect(kids(d, 'u'), hasLength(2));
  });

  test('recurring work stays a Task with its rule; a Task that waited for a time has a Session that does', () {
    final waits = ProcessingItem(nodeId: 'w', reason: ProcessingReason.unscheduled, detail: 'gone', by: 'tucson', createdAt: now).toFields();
    final (m, d) = move({
      'r': doc('task', more: {'recurrence': 'daily', 'area': 'personal'}), 'w': doc('task', more: {'calendarId': 'c', 'area': 'home'}),
      'v': doc('task', more: {'area': 'home'}), 'vs': doc('session'),
    }, [('v', 'vs')], items: {'w': waits, 'v': waits});
    expect((d.nodes['r']!.kind, d.nodes['r']!.recurrence, kids(d, 'r')).toString(), '(NodeKind.task, daily, [])');
    final s = kids(d, 'w').single;
    expect((s.calendarId, s.isTimed, d.processing[s.id]!.detail, d.processing['w']), ('c', false, 'gone', null));
    expect((kids(d, 'v').single.id, d.processing.keys.toSet()).toString(), '(vs, {${s.id}, vs})');
    expect(SchedulingQueue.of(d, now: now).map((q) => q.node.id).toSet(), {s.id, 'vs'});
    expect(m.cases, {'waited for a time': ['w', 'v']});
  });

  test('a level that has no time keeps it as its due date and in its notes; events, notes and the rest are only stamped', () {
    final (m, d) = move({
      'p': doc('project', more: {'startAt': at, 'endAt': to, 'notes': 'Mine'}), 'q': doc('goal', more: {'startAt': at, 'dueAt': to}),
      'e': doc('event', more: {'startAt': at, 'endAt': at}), 'n': doc('note', more: {'pin': 1.0}),
    }, []);
    expect(d.nodes['p']!.dueAt, to);
    expect(d.nodes['p']!.notes, startsWith('Mine\n\nHad the time 2026-12-28T02:00'));
    expect(d.nodes['q']!.dueAt, to);
    expect((d.nodes['e']!.startAt, d.nodes['e']!.endAt, d.nodes['n']!.pin), (at, null, 1.0));
    expect(m.cases.keys, containsAll(['time off a project', 'time off a goal', 'end without a span']));
  });

  test('moving twice changes nothing but the stamp', () {
    final (m, _) = move({'m': doc('milestone'), 't': doc('task', more: {'startAt': at, 'endAt': to})}, [('m', 't')]);
    final nodes = {for (final w in m.change.writes) if (w.collection == PlanCollections.nodes) w.id: w.after!};
    final links = {for (final w in m.change.writes) if (w.collection == PlanCollections.links) w.id: w.after!};
    final again = PlanMove.of(nodes: nodes, links: links, processing: {}, newId: (_) => throw StateError('nothing new'), now: now);
    expect(again.cases, isEmpty);
    expect(again.change.writes.every((w) => sameFields(w.before, w.after)), isTrue);
  });
}
