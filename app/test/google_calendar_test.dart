import 'package:fake_cloud_firestore/fake_cloud_firestore.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:plan_core/plan_core.dart';
import 'package:tucson_app/data/google_calendar.dart';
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
    expect(cal.events['primary']!.containsKey('new1'), isFalse);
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
        DocWrite(PlanCollections.nodes, n.id, before: n.toFields(), after: n.copyWith(startAt: later).toFields()),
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
}
