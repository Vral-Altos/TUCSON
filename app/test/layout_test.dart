import 'dart:math' as math;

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
}
