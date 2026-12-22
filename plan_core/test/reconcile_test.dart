import 'package:plan_core/plan_core.dart';
import 'package:test/test.dart';


void main() {
  final day = DateTime.utc(2026, 11, 18);
  DateTime at(int h, [int m = 0]) => day.add(Duration(hours: h, minutes: m));
  PlanNode node(String id, NodeKind kind, String title, {DateTime? s, DateTime? e, String? cal, String? series}) => PlanNode(
    id: id, kind: kind, title: title, startAt: s, endAt: e, createdAt: day,
    source: cal == null ? null : NodeSources.calendar, calendarId: cal, eventId: cal == null ? null : 'g_$id', seriesId: series,
    color: cal == null ? null : '#112233', link: cal == null ? null : 'https://calendar/$id',
  );
  PlanData plan(List<PlanNode> nodes, {List<PlanLink> links = const [], List<Placement> placements = const [], Map<String, PlanAnswer> answers = const {}}) => PlanData(
    nodes: {for (final n in nodes) n.id: n},
    links: {for (final l in links) l.id: l},
    placements: {for (final p in placements) p.id: p},
    canvases: const {'t': PlanCanvas(id: 't', name: 'Schedule', kind: CanvasKind.timescale)},
    answers: answers,
  );
  PlanLink down(String id, String from, String to, [LinkKind k = LinkKind.breakdown]) => PlanLink(id: id, from: from, to: to, kind: k);
  List<(String, String, MatchConfidence)> found(PlanData d, {DateTime? from}) =>
      [for (final m in Reconciler.matches(d, from: from)) (m.keepId, m.dropId, m.confidence)];
  PlanEdits edits(PlanData d) => PlanEdits(d, (_) => 'new', clock: () => day);

  group('titles', () {
    test('tags, lead words, plurals and small words do not count; part numbers do', () {
      expect(TitleKey.of('[GYM] Leg day').core, TitleKey.of('leg day').core);
      expect(TitleKey.of('Finish market research: schools and studios').similarity(TitleKey.of('Market research: schools + studio')), 1);
      expect(TitleKey.of('Draft chapter (2)').part, 2);
      expect(TitleKey.of('Draft chapter, part 3').part, 3);
      expect(TitleKey.of('Draft chapter 1/4').part, 1);
      expect(TitleKey.of('Draft chapter').part, isNull);
      expect(TitleKey.of('The').words, {'the'});
    });
  });

  group('matches', () {
    test('a Session and the Event it was scheduled with, by id; a Task and the event made for it', () {
      final d = plan([
        node('s', NodeKind.session, 'Deep work').copyWith(scheduledEventId: 'g_e'),
        node('e', NodeKind.event, 'Deep work', s: at(9), e: at(10), cal: 'c'),
        node('t', NodeKind.task, 'Plan the trip'),
        node('r', NodeKind.event, 'Reminder: plan trip', s: at(12), e: at(13), cal: 'c'),
      ], links: [down('gcal_link_e', 's', 'e'), down('gcal_link_r', 't', 'r')]);
      expect(found(d), [('s', 'e', MatchConfidence.explicit), ('t', 'r', MatchConfidence.explicit)]);
    });

    test('the same name at the same time is sure; a Task and an Event nearly so; a looser fit is a question', () {
      expect(found(plan([
        node('gcal_a', NodeKind.event, 'Standup', s: at(9), e: at(10), cal: 'c'),
        node('b', NodeKind.event, 'standup', s: at(9), e: at(10)),
      ])), [('b', 'gcal_a', MatchConfidence.high)]);
      expect(found(plan([
        node('t', NodeKind.task, 'Finish market research: schools and design', s: at(9, 30), e: at(10, 30)),
        node('gcal_e', NodeKind.event, 'ACME market research: schools + design', s: at(9, 30), e: at(10, 15), cal: 'c'),
      ])), [('t', 'gcal_e', MatchConfidence.high)]);
      expect(found(plan([
        node('gcal_a', NodeKind.event, 'Workshop', s: at(14), e: at(20), cal: 'c'),
        node('gcal_b', NodeKind.event, 'Workshop', s: at(16, 15), e: at(20), cal: 'c'),
      ])).single.$3, MatchConfidence.medium);
    });

    test('a plan-only copy of a Google event is sure when one end agrees; two Google events are asked about', () {
      final g = node('gcal_g', NodeKind.event, 'Fitness test', s: at(14), e: at(18), cal: 'c');
      final mine = node('m', NodeKind.event, '[EVENT] Fitness test', s: at(15), e: at(18));
      expect(found(plan([g, mine])).single, ('m', 'gcal_g', MatchConfidence.high));
      expect(found(plan([g, mine.copyWith(startAt: at(14, 30), endAt: at(18, 30))])).single.$3, MatchConfidence.medium);
      expect(found(plan([g, mine.copyWith(startAt: at(14, 30), endAt: at(18, 30))], links: [down('gcal_link_gcal_g', 'm', 'gcal_g')])).single.$3,
          MatchConfidence.explicit);
    });

    test('a Task whose time only repeats its Session\'s is on the schedule twice', () {
      final t = node('t', NodeKind.task, 'Market research: schools', s: at(9, 30), e: at(10, 30));
      final s = node('s', NodeKind.session, 'ACME market research: schools', s: at(9, 30), e: at(10, 15), cal: 'c');
      List<String> twice(PlanData d) => [for (final n in Reconciler.doubled(d)) n.id];
      expect(twice(plan([t, s], links: [down('l', 't', 's')])), ['t']);
      expect(twice(plan([t, s])), isEmpty);
      expect(twice(plan([t, s.copyWith(startAt: at(15), endAt: at(16))], links: [down('l', 't', 's')])), isEmpty);
    });

    test('never: numbered parts, a repeating event, different names, back to back, other days, what he said differs', () {
      PlanData two(String a, String b, {DateTime? bs, DateTime? be, String? series, Map<String, PlanAnswer> answers = const {}}) => plan([
        node('a', NodeKind.event, a, s: at(9), e: at(10), cal: 'c', series: series),
        node('b', NodeKind.event, b, s: bs ?? at(9), e: be ?? at(10), cal: 'd', series: series),
      ], answers: answers);
      expect(found(two('Draft (1)', 'Draft (2)')), isEmpty);
      expect(found(two('Lunch', 'Lunch', series: 'l')), isEmpty);
      expect(found(two('Lunch', 'Dentist')), isEmpty);
      expect(found(two('Draft', 'Draft', bs: at(10), be: at(11))), isEmpty);
      expect(found(two('Draft', 'Draft', bs: at(33), be: at(34))), isEmpty);
      final key = PlanAnswer.differentKey('b', 'a');
      expect(found(two('Draft', 'Draft', answers: {key: PlanAnswer(key: key, answer: 'Different')})), isEmpty);
      expect(found(two('Draft', 'Draft')), hasLength(1));
      expect(found(two('Draft', 'Draft'), from: at(12)), isEmpty);
    });

    test('an open Task without a time and one Event of its name is a question; a routine, a finished or a broken-down Task is not', () {
      final t = node('t', NodeKind.task, 'Buy a workbench');
      final e = node('e', NodeKind.event, 'Buy workbench', s: at(9), e: at(10), cal: 'c');
      expect(found(plan([t, e])), [('t', 'e', MatchConfidence.medium)]);
      expect(found(plan([t.copyWith(status: NodeStatus.done), e])), isEmpty);
      expect(found(plan([t, node('s', NodeKind.session, 'First look'), e], links: [down('l', 't', 's')])), isEmpty);
      expect(found(plan([t, for (var i = 0; i < 3; i++) node('e$i', NodeKind.event, 'Buy workbench', s: at(9 + 24 * i), e: at(10 + 24 * i), cal: 'c')])), isEmpty);
    });
  });

  group('merge', () {
    test('a Session takes its Event\'s time, Google event, links, card, reminders and status; nothing to do in Google; undone exactly', () {
      final d = plan([
        node('p', NodeKind.task, 'Thesis'),
        node('x', NodeKind.task, 'After it'),
        node('s', NodeKind.session, 'Deep work').copyWith(scheduledEventId: 'g_e', notes: 'Outline'),
        node('e', NodeKind.event, 'Deep work', s: at(9), e: at(10), cal: 'c')
            .copyWith(notes: 'Bring laptop', status: NodeStatus.done, reminders: [Reminder.parse('10m')], googleDefault: true),
      ], links: [
        down('p_s', 'p', 's'), down('gcal_link_e', 's', 'e'), down('dep', 'e', 'x', LinkKind.dependency),
      ], placements: const [Placement(canvasId: 't', nodeId: 'e', x: 0, y: 40)]);
      final m = edits(d).merge('s', 'e');
      expect(m.calendar, isNull);
      final a = d.after(m.change);
      final s = a.nodes['s']!;
      expect(a.nodes.keys, isNot(contains('e')));
      expect((s.kind, s.startAt, s.endAt, s.calendarId, s.eventId, s.color, s.scheduledEventId, s.googleDefault),
          (NodeKind.session, at(9), at(10), 'c', 'g_e', '#112233', null, true));
      expect((s.notes, s.status, s.reminders!.single.short), ('Outline\n\nBring laptop', NodeStatus.done, '10m'));
      expect({for (final l in a.links.values) (l.from, l.to, l.kind)}, {('p', 's', LinkKind.breakdown), ('s', 'x', LinkKind.dependency)});
      expect(a.placements.keys, ['t__s']);
      expect(Reconciler.matches(a), isEmpty); // once is enough
      final back = a.after(m.change.inverse);
      expect(back.nodes, d.nodes.map((k, v) => MapEntry(k, back.nodes[k]!.copyWith(updatedAt: null))));
      expect(back.nodes['s']!.copyWith(updatedAt: null), d.nodes['s']);
      expect(back.links.keys.toSet(), d.links.keys.toSet());
      expect(back.placements, d.placements);
    });

    test('the plan\'s name and time win: the Google event is changed to them', () {
      final d = plan([
        node('t', NodeKind.task, 'Research', s: at(9), e: at(11)),
        node('e', NodeKind.event, 'ACME research', s: at(9), e: at(10), cal: 'c'),
      ]);
      final m = edits(d).merge('t', 'e');
      expect((m.calendar!.delete, m.calendar!.eventId, m.calendar!.node.title, m.calendar!.node.endAt), (false, 'g_e', 'Research', at(11)));
      expect(d.after(m.change).nodes['t']!.eventId, 'g_e');
    });

    test('what is over keeps the calendar\'s time', () {
      final d = plan([
        node('m', NodeKind.event, 'Fitness test', s: at(-10), e: at(-7)),
        node('e', NodeKind.event, 'Fitness test', s: at(-9), e: at(-7), cal: 'c'),
      ]);
      final m = edits(d).merge('m', 'e');
      expect((m.calendar, m.node.startAt), (null, at(-9)));
    });

    test('two Google events for one thing: the kept one\'s stays, the other goes', () {
      final d = plan([
        node('a', NodeKind.event, 'Call', s: at(9), e: at(10), cal: 'c'),
        node('b', NodeKind.event, 'Call', s: at(9), e: at(10), cal: 'd'),
      ]);
      final m = edits(d).merge('a', 'b');
      expect((m.calendar!.delete, m.calendar!.calendarId, m.calendar!.eventId), (true, 'd', 'g_b'));
      expect(d.after(m.change).nodes['a']!.eventId, 'g_a');
    });

    test('an answer is kept by its key', () {
      final d = plan([]);
      final a = PlanAnswer(key: PlanAnswer.differentKey('b/1', 'a'), answer: 'Different');
      final next = d.after(edits(d).remember(a));
      expect(next.answers.keys, ['different:a|b/1']);
      expect(edits(next).remember(a).isEmpty, isTrue);
    });
  });
}
