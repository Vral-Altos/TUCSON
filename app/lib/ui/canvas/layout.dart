import 'dart:ui';

import 'package:plan_core/plan_core.dart';
import 'package:ui_mesh/ui_mesh.dart' show TimeScale, Box, packLanes;

/// A card's default size on the Flow canvas (and for untimed nodes on the
/// timescale): plan_core's, shared with the agent's auto-placement.
Size cardSize(NodeKind k) {
  final f = cardFootprint(k);
  return Size(f.width, f.height);
}

/// A placed card's size: the operator's, else the kind's.
Size placedCardSize(Placement p, NodeKind k) {
  final s = placedSize(p, k);
  return Size(s.width, s.height);
}

/// Timescale bars.
const double barHeight = 40;
const double laneHeight = 48;

/// A milestone's pill (diamond and title inside), sized to its title.
double pointWidthFor(String title) => (pointInset + 16 + 6 + 12 + (title.isEmpty ? 8 : title.length) * 6.6).clamp(64, 220).toDouble();

/// The narrowest a crowded milestone pill gets: just the diamond.
const double pointMinWidth = 28;

/// Pill edge to diamond: the diamond's centre sits on the moment.
const double pointInset = 6;

enum NodeShape { card, bar, point }

class NodeBox {
  const NodeBox(this.id, this.rect, this.shape);
  final String id;

  /// World coordinates.
  final Rect rect;
  final NodeShape shape;

  /// Where links attach: a point's diamond, otherwise the rect.
  Rect get anchorRect => shape == NodeShape.point ? Rect.fromLTWH(rect.left + pointInset, rect.top, 16, rect.height) : rect;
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
        boxes[n.id] = NodeBox(n.id, Offset(p.x, p.y) & placedCardSize(p, n.kind), NodeShape.card);
      }
    } else {
      final scale = TimeScale(pxPerHour);
      NodeShape shapeOf(PlanNode n) => n.kind.isPoint || n.endAt == null ? NodeShape.point : NodeShape.bar;
      Rect bar(PlanNode n, double y) {
        if (shapeOf(n) == NodeShape.point) {
          return Rect.fromLTWH(scale.xOf(n.startAt!) - pointInset - 8, y, pointWidthFor(n.title), barHeight);
        }
        final w = scale.widthOf(n.endAt!.difference(n.startAt!));
        return Rect.fromLTWH(scale.xOf(n.startAt!), y, w < 4 ? 4 : w, barHeight);
      }

      // Rows are packed by time, not by pixels, so zooming never moves a node
      // up or down: two items share a row exactly when their times don't
      // overlap, at every zoom. Labels live inside the shapes, so nothing
      // needs room beside them.
      double ms(DateTime t) => t.millisecondsSinceEpoch.toDouble();
      ({double left, double right}) span(PlanNode n) =>
          (left: ms(n.startAt!), right: shapeOf(n) == NodeShape.point ? ms(n.startAt!) + 1 : ms(n.endAt!));

      final fixed = <Box>[];
      for (final p in placements.values) {
        final n = node(p.nodeId);
        if (n == null) continue;
        if (n.isTimed) {
          boxes[n.id] = NodeBox(n.id, bar(n, p.y), shapeOf(n));
          final s = span(n);
          fixed.add(Box(s.left, p.y, s.right - s.left, barHeight));
        } else {
          final x = scale.xOf(DateTime.fromMillisecondsSinceEpoch(p.x.round()));
          final size = placedCardSize(p, n.kind);
          boxes[n.id] = NodeBox(n.id, Offset(x, p.y) & size, NodeShape.card);
          fixed.add(Box(p.x, p.y, size.width / pxPerHour * 3600000, size.height));
        }
      }
      if (canvas.showAllTimed) {
        final loose = [
          for (final n in data.nodes.values)
            if (!placements.containsKey(n.id) && node(n.id)!.isTimed) node(n.id)!,
        ];
        final lanes = packLanes(
          fixed: fixed,
          items: {for (final n in loose) n.id: span(n)},
          laneHeight: laneHeight,
          itemHeight: barHeight,
          gap: 0,
        );
        for (final n in loose) {
          boxes[n.id] = NodeBox(n.id, bar(n, lanes[n.id]!), shapeOf(n));
        }
      }
      _fitPoints(boxes);
    }

    final order = boxes.keys.toList()
      ..sort((a, b) {
        final na = node(a)!, nb = node(b)!;
        final c = (na.createdAt ?? DateTime(0)).compareTo(nb.createdAt ?? DateTime(0));
        return c != 0 ? c : a.compareTo(b);
      });
    return CanvasLayout(boxes, order);
  }

  /// A milestone pill shrinks (down to its diamond) rather than run into the
  /// next thing in its row; its title is clipped inside it.
  static void _fitPoints(Map<String, NodeBox> boxes) {
    final points = [for (final b in boxes.values) if (b.shape == NodeShape.point) b];
    if (points.isEmpty) return;
    final rows = <double, List<double>>{};
    for (final b in boxes.values) {
      (rows[b.rect.top] ??= []).add(b.rect.left);
    }
    for (final lefts in rows.values) {
      lefts.sort();
    }
    for (final p in points) {
      final lefts = rows[p.rect.top]!;
      var lo = 0, hi = lefts.length;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (lefts[mid] <= p.rect.left) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      if (lo == lefts.length) continue;
      final room = lefts[lo] - p.rect.left - 4;
      if (room < p.rect.width) {
        final w = room < pointMinWidth ? pointMinWidth : room;
        boxes[p.id] = NodeBox(p.id, Rect.fromLTWH(p.rect.left, p.rect.top, w, p.rect.height), NodeShape.point);
      }
    }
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
