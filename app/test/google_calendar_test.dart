import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plan_core/plan_core.dart';
import 'package:tucson_app/data/google_calendar.dart';
import 'package:tucson_app/data/plan_repository.dart';
import 'package:tucson_app/data/providers.dart';

import 'support/fake_calendar.dart';

void main() {
  final t9 = DateTime.utc(2026, 11, 20, 1); // 09:00 in Singapore
  PlanNode node(String eventId, DateTime start, DateTime end) => PlanNode(
    id: 'gcal_$eventId', kind: NodeKind.event, title: eventId, source: NodeSources.calendar,
    calendarId: 'primary', eventId: eventId, startAt: start, endAt: end,
  );

  test('a single event: Calendar gets the new times (its time zone kept); the inverse puts them back', () async {
    final cal = FakeCalendar();
    cal.add('e1', t9, t9.add(const Duration(minutes: 30)));
    final n = node('e1', t9, t9.add(const Duration(minutes: 30)));
    final later = t9.add(const Duration(hours: 2));
    final change = await CalendarRescheduler(cal.client())
        .reschedule({n: (later, later.add(const Duration(hours: 1)))}, data: PlanData(nodes: {n.id: n}));
    expect(change.writes.single.after!['startAt'], later);
    for (final s in change.steps) {
      await s.run(cal.client());
    }
    final e = cal.events['primary']!['e1']!;
    expect(e['start'], {'dateTime': later.toIso8601String(), 'timeZone': 'Asia/Singapore'});
    expect(DateTime.parse(e['end']['dateTime'] as String), later.add(const Duration(hours: 1)));
    for (final s in change.inverse.steps) {
      await s.run(cal.client());
    }
    expect(DateTime.parse(cal.events['primary']!['e1']!['start']['dateTime'] as String), t9);
  });

  test('refused when the event changed in Calendar since the mirror saw it', () async {
    final cal = FakeCalendar();
    cal.add('e1', t9.add(const Duration(hours: 1)), t9.add(const Duration(hours: 2)));
    final n = node('e1', t9, t9.add(const Duration(minutes: 30)));
    expect(
      () => CalendarRescheduler(cal.client()).reschedule({n: (t9, t9)}, data: PlanData(nodes: {n.id: n})),
      throwsA(isA<CalendarWriteError>().having((e) => e.message, 'message', contains('changed in Google Calendar'))),
    );
  });

  test('all events of a series move by what this one moved; a weekday rule follows the day; mirrored siblings shift', () async {
    final cal = FakeCalendar();
    final mon = DateTime.utc(2026, 11, 16, 1); // Monday 09:00 SGT
    cal.add('s', mon, mon.add(const Duration(hours: 1)), extra: {'recurrence': ['RRULE:FREQ=WEEKLY;BYDAY=MO']});
    final inst = mon.add(const Duration(days: 7));
    cal.add('s_20261123T010000Z', inst, inst.add(const Duration(hours: 1)),
        extra: {'recurringEventId': 's', 'originalStartTime': {'dateTime': inst.toIso8601String()}});
    final a = node('s_20261123T010000Z', inst, inst.add(const Duration(hours: 1)));
    final b = node('s_20261130T010000Z', inst.add(const Duration(days: 7)), inst.add(const Duration(days: 7, hours: 1)));
    final moved = inst.add(const Duration(days: 1, hours: 1)); // Tuesday 10:00
    final change = await CalendarRescheduler(cal.client()).reschedule(
      {a: (moved, moved.add(const Duration(hours: 1)))},
      data: PlanData(nodes: {a.id: a, b.id: b}),
      scope: RecurrenceScope.all,
    );
    for (final s in change.steps) {
      await s.run(cal.client());
    }
    final series = cal.events['primary']!['s']!;
    expect(DateTime.parse(series['start']['dateTime'] as String), mon.add(const Duration(days: 1, hours: 1)));
    expect(series['recurrence'], ['RRULE:FREQ=WEEKLY;BYDAY=TU']);
    final shifted = change.writes.firstWhere((w) => w.id == b.id).after!;
    expect(shifted['startAt'], b.startAt!.add(const Duration(days: 1, hours: 1)));
  });

  test('this and following: the series ends before it and a new one starts there; undo joins them again', () async {
    final cal = FakeCalendar();
    final mon = DateTime.utc(2026, 11, 2, 1);
    cal.add('s', mon, mon.add(const Duration(hours: 1)), extra: {'recurrence': ['RRULE:FREQ=WEEKLY;BYDAY=MO;COUNT=10']});
    for (var w = 0; w < 4; w++) {
      final t = mon.add(Duration(days: 7 * w));
      final id = 's_${t.toIso8601String().replaceAll(RegExp(r'[-:]'), '').replaceAll('.000', '')}';
      cal.add(id, t, t.add(const Duration(hours: 1)), extra: {'recurringEventId': 's', 'originalStartTime': {'dateTime': t.toIso8601String()}});
    }
    final third = mon.add(const Duration(days: 14));
    final n = node('s_20261116T010000Z', third, third.add(const Duration(hours: 1)));
    final moved = third.add(const Duration(hours: 3));
    final change = await CalendarRescheduler(cal.client())
        .reschedule({n: (moved, moved.add(const Duration(hours: 1)))}, data: PlanData(nodes: {n.id: n}), scope: RecurrenceScope.following);
    for (final s in change.steps) {
      await s.run(cal.client());
    }
    expect(cal.events['primary']!['s']!['recurrence'], ['RRULE:FREQ=WEEKLY;BYDAY=MO;UNTIL=20261116T005959Z']);
    final split = cal.events['primary']!['new1']!;
    expect(split['recurrence'], ['RRULE:FREQ=WEEKLY;BYDAY=MO;COUNT=8']); // 10 less the 2 before
    expect(DateTime.parse(split['start']['dateTime'] as String), moved);
    expect(split['summary'], 's');
    for (final s in change.inverse.steps) {
      await s.run(cal.client());
    }
    expect(cal.events['primary']!['new1']!['status'], 'cancelled'); // deleted (Google keeps it, cancelled)
    expect(cal.events['primary']!['s']!['recurrence'], ['RRULE:FREQ=WEEKLY;BYDAY=MO;COUNT=10']);
  });

  group('history', () {
    late FakeFirebaseFirestore db;
    late FakeCalendar cal;
    late ProviderContainer c;
    final n = node('e1', t9, t9.add(const Duration(minutes: 30)));
    setUp(() async {
      db = FakeFirebaseFirestore();
      cal = FakeCalendar()..add('e1', t9, t9.add(const Duration(minutes: 30)));
      await db.collection(PlanCollections.nodes).doc(n.id).set(n.toFields());
      c = ProviderContainer(overrides: [
        firestoreProvider.overrideWithValue(db),
        calendarClientProvider.overrideWithValue(cal.client()),
      ]);
      addTearDown(c.dispose);
    });

    Future<DateTime> stored() async => (await db.collection(PlanCollections.nodes).doc(n.id).get()).data()!['startAt'].toDate().toUtc() as DateTime;

    test('a calendar change writes Calendar, then the node; undo and redo go through Calendar', () async {
      final later = t9.add(const Duration(hours: 1));
      final change = await CalendarRescheduler(cal.client()).reschedule({n: (later, later.add(const Duration(minutes: 30)))}, data: PlanData(nodes: {n.id: n}));
      final h = c.read(historyProvider.notifier);
      expect(await h.apply(change), isNull);
      expect(await stored(), later);
      await h.undo();
      expect(await stored(), t9);
      expect(DateTime.parse(cal.events['primary']!['e1']!['start']['dateTime'] as String), t9);
      await h.redo();
      expect(DateTime.parse(cal.events['primary']!['e1']!['start']['dateTime'] as String), later);
      expect(cal.writes, ['PATCH e1', 'PATCH e1', 'PATCH e1']);
    });

    test('a refused Calendar write leaves the plan and the history as they were, and undoes its own earlier steps', () async {
      final later = t9.add(const Duration(hours: 1));
      cal.failOnWrite = 2;
      final change = CalendarChange('Reschedule', [
        DocWrite(PlanCollections.nodes, n.id, before: n.toFields(), after: n.copyWith(startAt: later, endAt: later.add(const Duration(hours: 1))).toFields()),
      ], [
        PatchStep('primary', 'e1', before: {'summary': 'e1'}, after: {'summary': 'renamed'}),
        PatchStep('primary', 'e1', before: {'start': cal.events['primary']!['e1']!['start']}, after: {'start': {'dateTime': later.toIso8601String()}}),
      ]);
      final h = c.read(historyProvider.notifier);
      final error = await h.apply(change);
      expect(error, isA<CalendarWriteError>());
      expect(await stored(), t9);
      expect(c.read(historyProvider).undo, isEmpty);
      expect(cal.events['primary']!['e1']!['summary'], 'e1'); // the first step was put back
    });
  });

  test('recurring instance ids', () {
    expect(isRecurringInstance('abc_20261120T010000Z'), isTrue);
    expect(isRecurringInstance('abc_20261120'), isTrue);
    expect(isRecurringInstance('abc123'), isFalse);
    expect(seriesIdOf('abc_def_20261120T010000Z'), 'abc_def');
  });

  group('events kept in step with Google Calendar (EventEdits)', () {
    late FakeFirebaseFirestore db;
    late FakeCalendar cal;
    late ProviderContainer c;
    const work = CalendarInfo(id: 'work', name: 'Work', color: '#4986e7');
    const primary = CalendarInfo(id: 'primary', name: 'me@x', color: '#16a765', primary: true);

    setUp(() async {
      db = FakeFirebaseFirestore();
      cal = FakeCalendar()..events['work'] = {};
      c = ProviderContainer(overrides: [
        firestoreProvider.overrideWithValue(db),
        calendarClientProvider.overrideWithValue(cal.client()),
        repositoryProvider.overrideWithValue(PlanRepository(db, now: () => t9)),
      ]);
      addTearDown(c.dispose);
      c.listen(planProvider, (_, _) {});
    });

    Future<void> idle() async {
      for (var i = 0; i < 5; i++) {
        await Future<void>.delayed(Duration.zero);
      }
    }

    Future<PlanNode?> stored(String id) async {
      final d = await db.collection(PlanCollections.nodes).doc(id).get();
      return d.exists ? PlanNode.fromFields(id, d.data()!) : null;
    }

    EventEdits edits() => c.read(eventEditsProvider);
    HistoryNotifier hist() => c.read(historyProvider.notifier);

    test('create: the event is made with the id the node stores; undo deletes it, redo restores it', () async {
      final (change, id) = edits().create(title: 'Dentist', canvasId: 't', x: 0, y: 0, startAt: t9, endAt: t9.add(const Duration(hours: 1)), calendar: work);
      expect(await hist().apply(change), isNull);
      final n = (await stored(id))!;
      expect((n.isFromCalendar, n.calendarId, n.color), (true, 'work', '#4986e7'));
      final e = cal.events['work']![n.eventId]!;
      expect((e['summary'], e['status'], DateTime.parse(e['start']['dateTime'] as String)), ('Dentist', 'confirmed', t9));
      expect(RegExp(r'^[0-9a-v]{5,1024}$').hasMatch(n.eventId!), isTrue); // base32hex, as Google requires
      await hist().undo();
      expect(await stored(id), isNull);
      expect(e['status'], 'cancelled');
      await hist().redo();
      expect(e['status'], 'confirmed');
      expect((await stored(id))!.eventId, n.eventId);
      expect(cal.writes, ['POST ${n.eventId}', 'DELETE ${n.eventId}', 'PATCH ${n.eventId}']);
    });

    test('whole local days become an all-day event; no calendar or no time: plan only', () {
      final day = DateTime(2026, 12, 4);
      expect(EventEdits.times(day, day.add(const Duration(days: 1))), {'start': {'date': '2026-12-04'}, 'end': {'date': '2026-12-05'}});
      final (plain, _) = edits().create(title: 'x', canvasId: 't', x: 0, y: 0, startAt: t9, endAt: null);
      expect(plain, isNot(isA<CalendarChange>()));
      final (untimed, _) = edits().create(title: 'x', canvasId: 't', x: 0, y: 0, startAt: null, endAt: null, calendar: work);
      expect(untimed, isNot(isA<CalendarChange>()));
    });

    Future<PlanNode> seeded() async {
      cal.add('e1', t9, t9.add(const Duration(minutes: 30)), extra: {'summary': 'Standup'});
      final n = node('e1', t9, t9.add(const Duration(minutes: 30))).copyWith(title: 'Standup', color: '#16a765');
      await db.collection(PlanCollections.nodes).doc(n.id).set(n.toFields());
      await idle();
      return n;
    }

    test('a new title and times go to Google Calendar in one patch; ⌘Z puts both back', () async {
      final n = await seeded();
      final later = t9.add(const Duration(hours: 2));
      expect(await hist().applyFrom(() => edits().update(n, n.copyWith(title: 'Daily sync', startAt: later, endAt: later.add(const Duration(hours: 1))))), isNull);
      final e = cal.events['primary']!['e1']!;
      expect((e['summary'], DateTime.parse(e['start']['dateTime'] as String)), ('Daily sync', later));
      expect((await stored(n.id))!.title, 'Daily sync');
      await hist().undo();
      expect((e['summary'], DateTime.parse(e['start']['dateTime'] as String)), ('Standup', t9));
      // Plan-only fields need no Calendar write.
      await idle();
      final plain = await edits().update(n, n.copyWith(notes: 'agenda'));
      expect(plain, isNot(isA<CalendarChange>()));
    });

    test('refused when the event changed in Google Calendar since the mirror saw it, or was deleted there', () async {
      final n = await seeded();
      cal.events['primary']!['e1']!['summary'] = 'Standup (moved by someone)';
      expect(await hist().applyFrom(() => edits().update(n, n.copyWith(title: 'Mine'))), isA<CalendarWriteError>());
      expect((await stored(n.id))!.title, 'Standup');
      cal.events['primary']!['e1']!['status'] = 'cancelled';
      final e = await hist().applyFrom(() => edits().delete({n.id}));
      expect('$e', contains('deleted in Google Calendar'));
      expect(await stored(n.id), isNotNull);
      expect(cal.writes, isEmpty);
    });

    test('calendar: moved to another (Events: move); None deletes it there and keeps a plan-only event; undo restores', () async {
      final n = await seeded();
      expect(await hist().applyFrom(() => edits().setCalendar(n, work)), isNull);
      expect(cal.events['work']!.containsKey('e1'), isTrue);
      var s = (await stored(n.id))!;
      expect((s.calendarId, s.color), ('work', '#4986e7'));
      await idle();
      expect(await hist().applyFrom(() => edits().setCalendar(s, null)), isNull);
      s = (await stored(n.id))!;
      expect((s.isFromCalendar, s.calendarId, s.eventId, s.title), (false, null, null, 'Standup'));
      expect(cal.events['work']!['e1']!['status'], 'cancelled');
      await hist().undo();
      expect(cal.events['work']!['e1']!['status'], 'confirmed');
      await hist().undo();
      expect(cal.events['primary']!.containsKey('e1'), isTrue);
      expect(cal.writes, ['POST e1 → work', 'DELETE e1', 'PATCH e1', 'POST e1 → primary']);
      // A plan-only event put in a calendar is made there.
      await idle();
      final plain = PlanNode(id: 'p1', kind: NodeKind.event, title: 'Gym', startAt: t9, endAt: t9.add(const Duration(hours: 1)));
      await db.collection(PlanCollections.nodes).doc('p1').set(plain.toFields());
      await idle();
      expect(await hist().applyFrom(() => edits().setCalendar(plain, primary)), isNull);
      final made = (await stored('p1'))!;
      expect((made.isFromCalendar, made.calendarId), (true, 'primary'));
      expect(cal.events['primary']![made.eventId]!['summary'], 'Gym');
    });

    test('a repeating instance keeps its calendar (Google moves whole series only)', () async {
      cal.add('s_20261120T010000Z', t9, t9.add(const Duration(minutes: 30)), extra: {'summary': 'Standup'});
      final n = node('s_20261120T010000Z', t9, t9.add(const Duration(minutes: 30))).copyWith(title: 'Standup');
      expect(() => edits().setCalendar(n, work), throwsA(isA<CalendarWriteError>()));
    });

    test('delete: the node and its links go, the event is deleted in Google Calendar; undo brings both back', () async {
      final n = await seeded();
      expect(await hist().applyFrom(() => edits().delete({n.id})), isNull);
      expect(await stored(n.id), isNull);
      expect(cal.events['primary']!['e1']!['status'], 'cancelled');
      await hist().undo();
      expect(await stored(n.id), isNotNull);
      expect(cal.events['primary']!['e1']!['status'], 'confirmed');
    });

    test('work holds its own event: made with it, kept when its kind changes, refused for a kind that can\'t', () async {
      final end = t9.add(const Duration(hours: 1));
      final cal = FakeCalendar();
      final empty = PlanData(nodes: const {});
      final (c, id) = EventEdits(cal.client(), empty, PlanEdits(empty, (_) => 'n1')).create(
        kind: NodeKind.session, title: 'Draft (1)', canvasId: 'c', x: 0, y: 0, startAt: t9, endAt: end, calendar: work, place: false);
      final step = (c as CalendarChange).steps.single as InsertStep;
      expect((step.calendarId, step.event['summary']), ('work', 'Draft (1)'));
      final made = PlanNode.fromFields(id, c.writes.single.after!);
      expect((made.kind, made.isFromCalendar, made.isCalendarEvent, made.eventId), (NodeKind.session, true, false, step.eventId));

      final data = PlanData(nodes: {id: made});
      final events = EventEdits(cal.client(), data, PlanEdits(data, (_) => 'x'));
      final task = await events.update(made, made.copyWith(kind: NodeKind.deliverable));
      expect(task, isNot(isA<CalendarChange>()), reason: 'nothing changes in Google Calendar');
      final after = PlanNode.fromFields(id, task.writes.single.after!);
      expect((after.kind, after.eventId), (NodeKind.deliverable, made.eventId));
      await expectLater(events.update(made, made.copyWith(kind: NodeKind.task)), throwsA(isA<CalendarWriteError>()));

      // Without an end it is a moment, not a block: plan only.
      final (point, _) = EventEdits(cal.client(), empty, PlanEdits(empty, (_) => 'n2')).create(
        kind: NodeKind.task, title: 'Someday', canvasId: 'c', x: 0, y: 0, startAt: null, endAt: null, calendar: work, place: false);
      expect(point, isNot(isA<CalendarChange>()));
    });

    test('merge: the second Google event goes, the kept one stays; an only event moves to the kept node', () async {
      final end = t9.add(const Duration(hours: 1));
      final cal = FakeCalendar()..add('e1', t9, end)..add('e2', t9, end);
      final s = node('e1', t9, end).copyWith(kind: NodeKind.session, title: 'e1');
      final e = node('e2', t9, end).copyWith(notes: 'room 4');
      final p = PlanNode(id: 'p', kind: NodeKind.session, title: 'e2', startAt: t9, endAt: end);
      final data = PlanData(nodes: {for (final n in [s, e, p]) n.id: n});
      final events = EventEdits(cal.client(), data, PlanEdits(data, (_) => 'id'));
      final both = await events.merge(s.id, e.id) as CalendarChange;
      expect((both.steps.single as DeleteStep).eventId, 'e2');
      final kept = PlanNode.fromFields(s.id, both.writes.firstWhere((w) => w.id == s.id).after!);
      expect((kept.eventId, kept.notes, kept.kind), ('e1', 'room 4', NodeKind.session));
      final only = await events.merge('p', e.id);
      expect(only, isNot(isA<CalendarChange>()), reason: 'the event already says the same');
      expect(PlanNode.fromFields('p', only.writes.firstWhere((w) => w.id == 'p').after!).eventId, 'e2');
    });

    test('unschedule: times and Google event go, the node waits in Processing with its links; undo restores both', () async {
      final cal = FakeCalendar()..add('e1', t9, t9.add(const Duration(minutes: 30)));
      final n = node('e1', t9, t9.add(const Duration(minutes: 30))).copyWith(notes: 'bring the form');
      const l = PlanLink(id: 'l', from: 'gcal_e1', to: 'x', kind: LinkKind.dependency);
      final data = PlanData(nodes: {n.id: n}, links: {l.id: l});
      final r = await EventEdits(cal.client(), data, PlanEdits(data, (_) => 'id')).unschedule({n.id});
      expect(r.kept, isEmpty);
      final c = r.change as CalendarChange;
      expect(c.steps.single, isA<DeleteStep>());
      final after = PlanNode.fromFields(n.id, c.writes.firstWhere((w) => w.collection == PlanCollections.nodes).after!);
      expect((after.isTimed, after.isFromCalendar, after.eventId, after.calendarId, after.notes), (false, false, null, 'primary', 'bring the form'));
      expect(c.writes.where((w) => w.collection == PlanCollections.links), isEmpty);
      expect(c.writes.singleWhere((w) => w.collection == PlanCollections.processing).after!['reason'], 'unscheduled');
      await c.steps.single.run(cal.client());
      expect(cal.events['primary']!['e1']!['status'], 'cancelled');
      await c.inverse.steps.single.run(cal.client());
      expect(cal.events['primary']!['e1']!['status'], 'confirmed');
    });

    test('unschedule: one instance of a series; what can\'t go is kept, with the reason; all refused: an error', () async {
      final cal = FakeCalendar()
        ..add('s_20261120T010000Z', t9, t9.add(const Duration(hours: 1)), extra: {'recurringEventId': 's', 'organizer': {'email': 'me', 'self': true}})
        ..add('theirs', t9, t9.add(const Duration(hours: 1)), extra: {'organizer': {'email': 'boss@x', 'displayName': 'Boss'}})
        ..add('hol', t9, t9.add(const Duration(hours: 1)), calendar: 'holidays');
      final a = node('s_20261120T010000Z', t9, t9.add(const Duration(hours: 1)));
      final b = node('theirs', t9, t9.add(const Duration(hours: 1)));
      final h = node('hol', t9, t9.add(const Duration(hours: 1))).copyWith(calendarId: 'holidays');
      final gone = node('gone', t9, t9.add(const Duration(hours: 1)));
      final data = PlanData(nodes: {for (final n in [a, b, h, gone]) n.id: n});
      final events = EventEdits(cal.client(), data, PlanEdits(data, (_) => 'id'),
          calendars: const [CalendarInfo(id: 'primary', name: 'Me'), CalendarInfo(id: 'holidays', name: 'Holidays', writable: false)]);
      final r = await events.unschedule({a.id, b.id, h.id, gone.id});
      expect(r.ids, {a.id, gone.id});
      expect((r.change as CalendarChange).steps.map((s) => (s as DeleteStep).eventId), ['s_20261120T010000Z']);
      expect(r.kept, [contains('Holidays is read-only'), contains('Boss organises it')]);
      await expectLater(events.unschedule({b.id}), throwsA(isA<CalendarWriteError>()));
    });

    test('what was unscheduled and gets a time goes back to its calendar, an Event or a Session; an Ironforge Session does not', () async {
      const e = PlanNode(id: 'e', kind: NodeKind.event, title: 'Dentist', calendarId: 'primary');
      const t = PlanNode(id: 't', kind: NodeKind.session, title: 'Write', calendarId: 'primary');
      const m = PlanNode(id: 'm', kind: NodeKind.session, title: 'Beta', calendarId: 'primary', executor: Executors.ironforge);
      final data = PlanData(nodes: const {'e': e, 't': t, 'm': m});
      final edits = PlanEdits(data, (_) => 'id');
      final events = EventEdits(FakeCalendar().client(), data, edits, calendars: const [CalendarInfo(id: 'primary', name: 'Me', color: '#112233')]);
      final c = await events.update(e, e.copyWith(startAt: t9, endAt: t9.add(const Duration(hours: 1)))) as CalendarChange;
      final step = c.steps.single as InsertStep;
      expect(step.event['summary'], 'Dentist');
      final after = PlanNode.fromFields('e', c.writes.single.after!);
      expect((after.isFromCalendar, after.eventId, after.color), (true, step.eventId, '#112233'));
      expect(await events.update(t, t.copyWith(startAt: t9)), isA<CalendarChange>());
      expect(await events.update(m, m.copyWith(startAt: t9)), isNot(isA<CalendarChange>()));
    });

    test('the calendars: the mirror\'s list, else the ones the plan\'s events come from; +token matches a name or a word of it', () {
      final listed = CalendarInfo.fromMirror({
        'calendarList': [
          {'id': 'work', 'name': 'Work', 'color': '#4986e7', 'primary': false, 'writable': true},
          {'id': 'hol', 'name': 'Holidays in Singapore', 'color': '#000000', 'primary': false, 'writable': false},
          {'id': 'me@x', 'name': 'me@x', 'color': '#16a765', 'primary': true, 'writable': true},
        ],
      }, PlanData());
      expect(listed.map((c) => c.id), ['me@x', 'hol', 'work']);
      expect(CalendarInfo.match('wo', listed), (true, listed[2]));
      expect(CalendarInfo.match('hol', listed), (false, null)); // read-only
      expect(CalendarInfo.match('none', listed), (true, null));
      final fallback = CalendarInfo.fromMirror(null, PlanData(nodes: {'a': node('e1', t9, t9).copyWith(calendarId: 'fam', color: '#a2845e')}));
      expect(fallback.map((c) => (c.id, c.color)), [('primary', null), ('fam', '#a2845e')]);
    });
  });
}
