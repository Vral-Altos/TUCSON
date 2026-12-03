import 'dart:math' as math;
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:plan_core/plan_core.dart';
import 'package:ui_mesh/ui_mesh.dart' show minPxPerHour, maxPxPerHour;
import 'package:tucson_app/ui/canvas/layout.dart';

void main() {
  // A dense week: overlapping meetings, back-to-back blocks, short events,
  // milestones between them.
  PlanData week() {
    final rnd = math.Random(7);
    final nodes = <String, PlanNode>{};
    final day0 = DateTime(2026, 11, 16, 8);
    for (var i = 0; i < 160; i++) {
      final start = day0.add(Duration(minutes: rnd.nextInt(7 * 24 * 4) * 15));
      final milestone = i % 9 == 0;
      nodes['n$i'] = PlanNode(
        id: 'n$i',
        kind: milestone ? NodeKind.milestone : NodeKind.event,
        title: 'Item $i with a fairly long title',
        startAt: start,
        endAt: milestone ? null : start.add(Duration(minutes: 15 + rnd.nextInt(16) * 15)),
      );
    }
    return PlanData(
      nodes: nodes,
      canvases: {'t': const PlanCanvas(id: 't', name: 'Schedule', kind: CanvasKind.timescale, showAllTimed: true)},
    );
  }

  test('zooming the timescale never moves a node to another row', () {
    final data = week();
    final canvas = data.canvases['t']!;
    Map<String, double> rows(double pxPerHour) => {
      for (final b in CanvasLayout.of(data: data, canvas: canvas, pxPerHour: pxPerHour).boxes.values) b.id: b.rect.top,
    };
    final reference = rows(60);
    for (final z in [minPxPerHour, 2.0, 8.0, 24.0, 120.0, 400.0, maxPxPerHour]) {
      expect(rows(z), reference, reason: 'at $z px/h');
    }
  });

  test('items sharing a row never overlap in time, and milestone pills stop short of the next item', () {
    final data = week();
    final canvas = data.canvases['t']!;
    for (final z in [2.0, 60.0, 400.0]) {
      final layout = CanvasLayout.of(data: data, canvas: canvas, pxPerHour: z);
      final byRow = <double, List<NodeBox>>{};
      for (final b in layout.boxes.values) {
        (byRow[b.rect.top] ??= []).add(b);
      }
      for (final row in byRow.values) {
        row.sort((a, b) => a.rect.left.compareTo(b.rect.left));
        for (var i = 1; i < row.length; i++) {
          final prev = data.nodes[row[i - 1].id]!, cur = data.nodes[row[i].id]!;
          expect(!(prev.endAt ?? prev.startAt!).isAfter(cur.startAt!) || prev.endAt == null, isTrue);
          if (row[i - 1].shape == NodeShape.point && row[i - 1].rect.width > pointMinWidth) {
            expect(row[i - 1].rect.right, lessThanOrEqualTo(row[i].rect.left), reason: 'at $z px/h');
          }
        }
      }
    }
  });

  test('vertical: short items in the left 70%, all-day, multi-day and milestones in the right 30%; alone, an item takes its region\'s width', () {
    final d = DateTime(2026, 11, 20);
    PlanNode n(String id, NodeKind k, DateTime s, [DateTime? e]) => PlanNode(id: id, kind: k, title: id, startAt: s, endAt: e);
    final nodes = {
      for (final x in [
        n('solo', NodeKind.event, d.add(const Duration(hours: 8)), d.add(const Duration(hours: 8, minutes: 15))),
        n('a', NodeKind.task, d.add(const Duration(hours: 10)), d.add(const Duration(hours: 12))),
        n('b', NodeKind.task, d.add(const Duration(hours: 11)), d.add(const Duration(hours: 13))), // a branch's alternative, say
        n('allday', NodeKind.event, d, d.add(const Duration(days: 1))),
        n('phase', NodeKind.project, d.subtract(const Duration(days: 3)), d.add(const Duration(days: 10))),
        n('ship', NodeKind.milestone, d.add(const Duration(hours: 17))),
        n('untimed', NodeKind.task, d),
      ]) x.id: x,
    };
    final untimed = nodes['untimed']!.copyWith(startAt: null);
    nodes['untimed'] = untimed;
    final l = CanvasLayout.of(
      data: PlanData(nodes: nodes, canvases: {'t': const PlanCanvas(id: 't', name: 'S', kind: CanvasKind.timescale)}),
      canvas: const PlanCanvas(id: 't', name: 'S', kind: CanvasKind.timescale, vertical: true),
      pxPerHour: 60,
      vertical: true,
      width: 1000,
    );
    final r = verticalRegions(1000);
    expect(l.boxes.containsKey('untimed'), isFalse);
    final solo = l.boxes['solo']!.rect;
    expect((solo.left, solo.right), (r.shortLeft, r.shortRight - 3));
    expect(solo.height, verticalMinHeight); // 15 min is 15 px: drawn readable
    final a = l.boxes['a']!.rect, b = l.boxes['b']!.rect;
    expect(a.width, closeTo(b.width, 0.01));
    expect(a.right <= b.left, isTrue); // side by side
    expect(a.height, closeTo(120, 0.01)); // 2 h at 60 px an hour, down the screen
    for (final id in ['allday', 'phase', 'ship']) {
      expect(l.boxes[id]!.rect.left >= r.longLeft, isTrue, reason: id);
      expect(l.boxes[id]!.rect.right <= r.longRight, isTrue, reason: id);
    }
    expect(l.boxes['ship']!.shape, NodeShape.point);
    expect(r.shortRight < 1000 * 0.7 && r.longLeft > 1000 * 0.7, isTrue);
  });

  group('level of detail', () {
    final d = DateTime(2026, 12, 2, 9);
    const canvas = PlanCanvas(id: 't', name: 'S', kind: CanvasKind.timescale);
    PlanData plan(List<PlanNode> nodes, [List<PlanLink> links = const []]) =>
        PlanData(nodes: {for (final n in nodes) n.id: n}, links: {for (final l in links) l.id: l}, canvases: {'t': canvas});
    final short = PlanNode(id: 'short', kind: NodeKind.event, title: 'Standup', startAt: d, endAt: d.add(const Duration(minutes: 30)));
    final year = PlanNode(id: 'year', kind: NodeKind.project, title: 'Year', startAt: d, endAt: d.add(const Duration(days: 365)));

    test('a 30-min event hides at year scale and returns zooming in; a 1-year item stays at the 3-year zoom', () {
      final data = plan([short, year]);
      final lod = Lod(now: d);
      for (final vertical in [false, true]) {
        var l = CanvasLayout.of(data: data, canvas: canvas, pxPerHour: minPxPerHour, lod: lod, vertical: vertical);
        expect(l.boxes.containsKey('short'), isFalse);
        expect(l.boxes.containsKey('year'), isTrue);
        l = CanvasLayout.of(data: data, canvas: canvas, pxPerHour: 60, lod: lod, vertical: vertical);
        expect(l.boxes.containsKey('short'), isTrue);
      }
    });

    test('a selected (or hovered, dragged) short event stays', () {
      final l = CanvasLayout.of(data: plan([short]), canvas: canvas, pxPerHour: minPxPerHour, lod: Lod(exempt: {'short'}, now: d));
      expect(l.boxes.containsKey('short'), isTrue);
    });

    test('no flicker at the threshold: between 3 and 4 px a bar keeps its last state', () {
      final data = plan([short]); // 0.5 h
      final lod = Lod(now: d);
      bool shown(double extentPx) =>
          CanvasLayout.of(data: data, canvas: canvas, pxPerHour: extentPx / 0.5, lod: lod).boxes.containsKey('short');
      expect(shown(10), isTrue);
      expect(shown(3.5), isTrue); // was shown: stays
      expect(shown(3.2), isTrue);
      expect(shown(2.9), isFalse); // under 3: hides
      expect(shown(3.5), isFalse); // was hidden: stays hidden
      expect(shown(3.9), isFalse);
      expect(shown(4.1), isTrue); // over 4: back
    });

    test('culled items leave their rows before packing: rows compact', () {
      final nodes = [
        for (var i = 0; i < 6; i++)
          PlanNode(id: 's$i', kind: NodeKind.event, title: 's$i', startAt: d, endAt: d.add(const Duration(minutes: 20))),
        year,
      ];
      final l = CanvasLayout.of(data: plan(nodes), canvas: canvas, pxPerHour: minPxPerHour, lod: Lod(now: d));
      expect(l.boxes.keys, ['year']);
      expect(l.boxes['year']!.rect.top, 0); // the first row, not the seventh
    });

    test('milestones: pips at an extreme zoom, only priority 2+ or each project\'s next one', () {
      final p = PlanNode(id: 'p', kind: NodeKind.project, title: 'P');
      PlanNode m(String id, int days, {int priority = 0}) =>
          PlanNode(id: id, kind: NodeKind.milestone, title: id, priority: priority, startAt: d.add(Duration(days: days)));
      final nodes = [p, m('next', 10), m('later', 40), m('big', 60, priority: 2), m('past', -5)];
      final links = [
        for (final id in ['next', 'later', 'big', 'past']) PlanLink(id: 'l$id', from: 'p', to: id, kind: LinkKind.breakdown),
      ];
      var l = CanvasLayout.of(data: plan(nodes, links), canvas: canvas, pxPerHour: minPxPerHour, lod: Lod(now: d));
      expect(l.boxes.keys.toSet(), {'next', 'big'});
      expect(l.boxes['next']!.rect.width, pointMinWidth);
      l = CanvasLayout.of(data: plan(nodes, links), canvas: canvas, pxPerHour: 2, lod: Lod(now: d));
      expect(l.boxes.keys.toSet(), {'next', 'later', 'big', 'past'});
    });

    test('the window query matches a scan of every box', () {
      final data = week();
      for (final vertical in [false, true]) {
        final l = CanvasLayout.of(data: data, canvas: data.canvases['t']!, pxPerHour: 60, vertical: vertical, width: 1400);
        for (final w in [const Rect.fromLTWH(0, 0, 1400, 900), const Rect.fromLTWH(-5000, -200, 30000, 3000), const Rect.fromLTWH(1e6, 0, 10, 10)]) {
          final origin = l.boxes.values.first.rect.topLeft;
          final win = w.shift(origin);
          expect(l.overlapping(win), {for (final b in l.boxes.values) if (win.overlaps(b.rect)) b.id}, reason: '$w vertical $vertical');
        }
      }
    });
  });

  test('the legend hides a calendar\'s events on that timescale (before packing)', () {
    final d = DateTime(2026, 12, 2, 9);
    PlanNode ev(String id, String cal) => PlanNode(id: id, kind: NodeKind.event, title: id, source: NodeSources.calendar,
        calendarId: cal, eventId: id, startAt: d, endAt: d.add(const Duration(hours: 1)));
    final nodes = {for (final n in [ev('w', 'work'), ev('h', 'home'), PlanNode(id: 't', kind: NodeKind.task, title: 't', startAt: d, endAt: d.add(const Duration(hours: 1)))]) n.id: n};
    const shown = PlanCanvas(id: 'c', name: 'S', kind: CanvasKind.timescale);
    final hid = shown.copyWith(hiddenCalendars: ['work']);
    for (final vertical in [false, true]) {
      expect(CanvasLayout.of(data: PlanData(nodes: nodes, canvases: {'c': shown}), canvas: shown, pxPerHour: 60, vertical: vertical).boxes.keys.toSet(), {'w', 'h', 't'});
      final l = CanvasLayout.of(data: PlanData(nodes: nodes, canvases: {'c': hid}), canvas: hid, pxPerHour: 60, vertical: vertical);
      expect(l.boxes.keys.toSet(), {'h', 't'}, reason: 'vertical $vertical');
    }
    expect(PlanCanvas.fromFields('c', hid.toFields()).hiddenCalendars, ['work']);
    expect(shown.toFields().containsKey('hiddenCalendars'), isFalse); // additive: absent until used
  });
}
