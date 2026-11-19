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
}
