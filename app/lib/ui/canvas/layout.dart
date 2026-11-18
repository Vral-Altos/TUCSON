import 'dart:ui';

import 'package:plan_core/plan_core.dart';

/// Card sizes on the Flow canvas (and for untimed nodes on the timescale).
Size cardSize(NodeKind k) => switch (k) {
  NodeKind.goal => const Size(288, 64),
  NodeKind.project => const Size(264, 62),
  NodeKind.subtask => const Size(208, 50),
  NodeKind.note => const Size(240, 54),
  _ => const Size(228, 54),
};

/// Timescale bars.
const double barHeight = 40;
const double laneHeight = 48;
const double pointWidth = 200; // a milestone's diamond plus its label

enum NodeShape { card, bar, point }

class NodeBox {
  const NodeBox(this.id, this.rect, this.shape);
  final String id;

  /// World coordinates.
  final Rect rect;
  final NodeShape shape;

  /// Where links attach: a point's diamond, otherwise the rect.
  Rect get anchorRect => shape == NodeShape.point ? Rect.fromLTWH(rect.left, rect.top, 16, rect.height) : rect;
}

/// Every visible node's box on one canvas, in paint order.
class CanvasLayout {
  CanvasLayout(this.boxes, this.order);

  static final empty = CanvasLayout(const {}, const []);

  final Map<String, NodeBox> boxes;
  final List<String> order;

  /// The topmost node at a world point.
  NodeBox? hit(Offset world, {double slop = 0}) {
    for (final id in order.reversed) {
      final b = boxes[id]!;
      if (b.rect.inflate(slop).contains(world)) return b;
    }
    return null;
  }

  Iterable<String> within(Rect world) => order.where((id) => world.overlaps(boxes[id]!.rect));

  Rect? get bounds {
    Rect? r;
    for (final b in boxes.values) {
      r = r == null ? b.rect : r.expandToInclude(b.rect);
    }
    return r;
  }

  static CanvasLayout of({
    required PlanData data,
    required PlanCanvas canvas,
    required double pxPerHour,
    Map<String, Placement> placementOverrides = const {},
    Map<String, PlanNode> nodeOverrides = const {},
  }) {
    final placements = <String, Placement>{
      for (final p in data.placementsOn(canvas.id)) p.nodeId: p,
      ...placementOverrides,
    };
    PlanNode? node(String id) => nodeOverrides[id] ?? data.nodes[id];
    final boxes = <String, NodeBox>{};

    if (canvas.kind == CanvasKind.flow) {
      for (final p in placements.values) {
        final n = node(p.nodeId);
        if (n == null) continue;
        boxes[n.id] = NodeBox(n.id, Offset(p.x, p.y) & cardSize(n.kind), NodeShape.card);
      }
    } else {
      final scale = TimeScale(pxPerHour);
      Rect bar(PlanNode n, double y) {
        if (n.kind.isPoint || n.endAt == null) {
          return Rect.fromLTWH(scale.xOf(n.startAt!) - 8, y, pointWidth, barHeight);
        }
        final w = scale.widthOf(n.endAt!.difference(n.startAt!));
        return Rect.fromLTWH(scale.xOf(n.startAt!), y, w < 4 ? 4 : w, barHeight);
      }

      NodeShape shapeOf(PlanNode n) => n.kind.isPoint || n.endAt == null ? NodeShape.point : NodeShape.bar;

      for (final p in placements.values) {
        final n = node(p.nodeId);
        if (n == null) continue;
        if (n.isTimed) {
          boxes[n.id] = NodeBox(n.id, bar(n, p.y), shapeOf(n));
        } else {
          final x = scale.xOf(DateTime.fromMillisecondsSinceEpoch(p.x.round()));
          boxes[n.id] = NodeBox(n.id, Offset(x, p.y) & cardSize(n.kind), NodeShape.card);
        }
      }
      if (canvas.showAllTimed) {
        final loose = {
          for (final n in data.nodes.values)
            if (!placements.containsKey(n.id) && node(n.id)!.isTimed) n.id: bar(node(n.id)!, 0),
        };
        // A bar too narrow for its title shows it to the right: keep that clear too.
        // (Hairline bars, zoomed far out, show no title and need no room for one.)
        double reach(String id, Rect r) => r.width < 90 && r.width > 4 && shapeOf(node(id)!) == NodeShape.bar
            ? r.right + 12 + (node(id)!.title.length * 6.5).clamp(40, 220)
            : r.right;
        final lanes = packLanes(
          fixed: [for (final b in boxes.values) Box(b.rect.left, b.rect.top, reach(b.id, b.rect) - b.rect.left, b.rect.height)],
          items: {for (final e in loose.entries) e.key: (left: e.value.left, right: reach(e.key, e.value))},
          laneHeight: laneHeight,
          itemHeight: barHeight,
        );
        for (final e in loose.entries) {
          final n = node(e.key)!;
          boxes[e.key] = NodeBox(e.key, e.value.translate(0, lanes[e.key]!), shapeOf(n));
        }
      }
    }

    final order = boxes.keys.toList()
      ..sort((a, b) {
        final na = node(a)!, nb = node(b)!;
        final c = (na.createdAt ?? DateTime(0)).compareTo(nb.createdAt ?? DateTime(0));
        return c != 0 ? c : a.compareTo(b);
      });
    return CanvasLayout(boxes, order);
  }
}

/// A connector between two boxes: a horizontal S-curve, or vertical when the
/// boxes sit above one another.
class LinkPath {
  LinkPath(this.start, this.c1, this.c2, this.end);

  final Offset start, c1, c2, end;

  static LinkPath between(Rect a, Rect b) {
    final horizontalGap = b.left - a.right;
    final reverseGap = a.left - b.right;
    if (horizontalGap >= 24 || reverseGap >= 24 || (b.center.dy - a.center.dy).abs() < 1) {
      final forward = horizontalGap >= 24 || (reverseGap < 24 && b.center.dx >= a.center.dx);
      final s = forward ? a.centerRight : a.centerLeft;
      final e = forward ? b.centerLeft : b.centerRight;
      final d = ((e.dx - s.dx).abs() / 2).clamp(36.0, 220.0) * (forward ? 1 : -1);
      return LinkPath(s, s.translate(d, 0), e.translate(-d, 0), e);
    }
    final down = b.center.dy > a.center.dy;
    final s = down ? a.bottomCenter : a.topCenter;
    final e = down ? b.topCenter : b.bottomCenter;
    final d = ((e.dy - s.dy).abs() / 2).clamp(24.0, 160.0) * (down ? 1 : -1);
    return LinkPath(s, s.translate(0, d), e.translate(0, -d), e);
  }

  Offset at(double t) {
    final u = 1 - t;
    return start * (u * u * u) + c1 * (3 * u * u * t) + c2 * (3 * u * t * t) + end * (t * t * t);
  }

  /// Direction at the end (for the arrowhead).
  Offset get endTangent {
    final d = end - c2;
    return d.distance < 0.01 ? end - start : d;
  }

  Path toPath() => Path()
    ..moveTo(start.dx, start.dy)
    ..cubicTo(c1.dx, c1.dy, c2.dx, c2.dy, end.dx, end.dy);

  /// Distance from [p] to the curve (sampled).
  double distanceTo(Offset p) {
    var best = double.infinity;
    var prev = start;
    for (var i = 1; i <= 24; i++) {
      final cur = at(i / 24);
      best = best < _segDist(p, prev, cur) ? best : _segDist(p, prev, cur);
      prev = cur;
    }
    return best;
  }

  static double _segDist(Offset p, Offset a, Offset b) {
    final ab = b - a;
    final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
    if (len2 == 0) return (p - a).distance;
    final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
    return (p - (a + ab * t)).distance;
  }
}
