import 'package:plan_core/plan_core.dart';
import 'package:test/test.dart';

void main() {
  // 10:00 SGT on Thu 11 Dec 2026.
  final now = DateTime.utc(2026, 12, 11, 2);
  PlanNode event({List<Reminder>? reminders, List<int>? google, bool googleDefault = false, String? cal = 'work', Duration inFrom = const Duration(hours: 3)}) =>
      PlanNode(id: 'e', kind: NodeKind.event, title: 'Standup', startAt: now.add(inFrom), endAt: now.add(inFrom).add(const Duration(hours: 1)),
          calendarId: cal, source: cal == null ? null : NodeSources.calendar, reminders: reminders, googleReminders: google, googleDefault: googleDefault);

  group('Reminder', () {
    test('short forms parse and round-trip', () {
      for (final s in ['15m', '1h30m', '1d', '6w', '10m end', '1d due', 'start', 'end', '1d@09:00', '0d@09:00 due', '2026-12-20T14:00', '1d@20:00 due: pack']) {
        expect(Reminder.parse(s).short, s, reason: s);
      }
      expect(Reminder.parse('6w').minutes, 6 * 7 * 24 * 60);
      expect(Reminder.parse('2026-12-20T14:00').at, DateTime.utc(2026, 12, 20, 6));
      expect(Reminder.parse('at start').minutes, 0);
      expect(Reminder.tryParse('soon'), isNull);
      expect(() => Reminder.parse('400d'), throwsFormatException);
    });

    test('stored fields round-trip', () {
      final l = [Reminder.parse('15m'), Reminder.parse('1d@09:00 due'), Reminder.parse('2026-12-20T14:00: call'), Reminder.parse('5m end')];
      final node = event(reminders: l);
      final back = PlanNode.fromFields('e', node.toFields());
      expect(back.reminders, l);
      expect(PlanNode.fromFields('e', event().toFields()).reminders, isNull, reason: 'unset stays unset');
      expect(PlanNode.fromFields('e', event(reminders: []).toFields()).reminders, isEmpty, reason: 'explicit none');
    });

    test('labels', () {
      expect(Reminder.parse('15m').label, '15 min before');
      expect(Reminder.parse('1h30m end').label, '1 h 30 min before end');
      expect(Reminder.parse('1d@09:00').label, 'Day before at 09:00');
      expect(Reminder.parse('start').label, 'At start');
      expect(Reminder.parse('2026-12-17T14:00').label, 'Thu 17 Dec 14:00');
    });
  });

  group('ReminderSettings', () {
    const s = ReminderSettings();

    test('an event without reminders has none (no blanket lead)', () {
      expect(s.fires(event()), isEmpty);
      expect(s.remindAt(event(), now), isNull);
    });

    test("Google's own popups are Google's to send", () {
      expect(s.fires(event(google: [10, 30])), isEmpty);
      expect(s.fires(event(googleDefault: true)), isEmpty);
    });

    test('union of TUCSON and Google, deduped by time', () {
      final f = s.fires(event(reminders: [Reminder.parse('10m: go'), Reminder.parse('1h')], google: [10]));
      expect(f.length, 2);
      expect(f.last.source, ReminderSource.own);
      expect(f.last.reminder.message, 'go');
    });

    test('before-end, absolute, 6-week lead', () {
      final e = event(reminders: [Reminder.parse('5m end'), Reminder.parse('2026-12-11T12:30'), Reminder.parse('6w')], inFrom: const Duration(days: 50));
      final f = s.fires(e);
      expect(f.map((x) => x.at), [
        DateTime.utc(2026, 12, 11, 4, 30),
        e.startAt!.subtract(const Duration(days: 42)),
        e.endAt!.subtract(const Duration(minutes: 5)),
      ]);
      expect(s.remindAt(e, now), DateTime.utc(2026, 12, 11, 4, 30));
    });

    test('calendar defaults apply unless the node overrides (also with none)', () {
      final c = ReminderSettings(calendars: {'work': [Reminder.parse('15m')]});
      expect(c.fires(event()).single.source, ReminderSource.calendarDefault);
      expect(c.fires(event(reminders: [])), isEmpty);
      expect(c.fires(event(cal: 'home')), isEmpty);
    });

    test('sessions: default none; a placed Session uses its event', () {
      final sess = PlanNode(id: 's', kind: NodeKind.session, title: 'Deep work', startAt: now.add(const Duration(hours: 1)));
      expect(s.fires(sess), isEmpty);
      final d = ReminderSettings(sessions: [Reminder.parse('10m')]);
      expect(d.fires(sess).single.source, ReminderSource.sessionDefault);
      expect(d.fires(sess.copyWith(source: NodeSources.calendar, calendarId: 'home', eventId: 'e')), isEmpty);
    });

    test('deadlines he turned on: 09:00 the day before and on the day; a node can turn them off', () {
      final s = ReminderSettings.from(const {'deadlines': true});
      final task = PlanNode(id: 't', kind: NodeKind.task, title: 'Report', dueAt: DateTime.utc(2026, 12, 13, 15, 59)); // 23:59 SGT 13 Dec
      final f = s.fires(task);
      expect(f.map((x) => x.at), [DateTime.utc(2026, 12, 12, 1), DateTime.utc(2026, 12, 13, 1)]);
      expect(f.every((x) => x.isDeadline(task)), isTrue);
      expect(s.fires(task.copyWith(reminders: [])), isEmpty);
      expect(const ReminderSettings(deadlines: []).fires(task), isEmpty);
      expect(s.fires(task.copyWith(status: NodeStatus.done)), isEmpty);
    });

    test('remindAt: earliest still live; next after a fire', () {
      final e = event(reminders: [Reminder.parse('2h'), Reminder.parse('10m')]);
      final first = now.add(const Duration(hours: 1));
      expect(s.remindAt(e, now), first);
      // 20 min after the first: still live (a late tick), then the next one.
      expect(s.remindAt(e, first.add(const Duration(minutes: 20))), first);
      expect(s.remindAt(e, first.add(const Duration(minutes: 40))), now.add(const Duration(hours: 2, minutes: 50)));
      expect(s.nextAfter(e, first), now.add(const Duration(hours: 2, minutes: 50)));
      // A lead is stale once its start has passed.
      expect(s.remindAt(e, now.add(const Duration(hours: 3, minutes: 5))), isNull);
    });

    test('a moved event moves its reminders', () {
      final e = event(reminders: [Reminder.parse('10m')]);
      final moved = e.copyWith(startAt: e.startAt!.add(const Duration(days: 1)));
      expect(s.remindAt(moved, now), s.remindAt(e, now)!.add(const Duration(days: 1)));
    });

    test('stamp sets remindAt on node writes only', () {
      final e = event(reminders: [Reminder.parse('10m')]);
      final c = s.stamp(Change('x', [
        DocWrite(PlanCollections.nodes, 'e', after: e.toFields()),
        DocWrite(PlanCollections.links, 'l', after: const {'from': 'a'}),
        const DocWrite(PlanCollections.nodes, 'gone', before: {'title': 'x'}),
      ]), now);
      expect(c.writes[0].after!['remindAt'], now.add(const Duration(hours: 2, minutes: 50)));
      expect(c.writes[1].after!.containsKey('remindAt'), isFalse);
      expect(c.writes[2].after, isNull);
      expect(sameFields(c.writes[0].after, e.toFields()), isTrue, reason: 'remindAt is derived');
    });

    test('prefs round-trip; signature ignores presets', () {
      final x = ReminderSettings(
        calendars: {'work': [Reminder.parse('15m')]},
        sessions: [Reminder.parse('5m')],
        deadlines: [Reminder.parse('1d@18:00 due')],
        presets: [ReminderPreset(name: 'Meeting', reminders: [Reminder.parse('1d'), Reminder.parse('15m')])],
      );
      final back = ReminderSettings.from(x.toPrefs());
      expect(back, x);
      // Deadlines are reminded of only once he turned them on.
      expect(ReminderSettings.from(const {}).deadlines, isEmpty);
      expect(ReminderSettings.from(const {'deadlines': true}).deadlines, ReminderSettings.defaultDeadlines);
      expect(x.copyWith(presets: []).signature, x.signature);
      expect(x.copyWith(sessions: []).signature, isNot(x.signature));
    });
  });
}
