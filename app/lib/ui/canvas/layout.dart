import 'dart:math' as math;
import 'dart:ui';

import 'package:plan_core/plan_core.dart';
import 'package:ui_mesh/ui_mesh.dart' show TimeScale, Box, VaTimeAxis, packLanes, packColumns;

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

/// The vertical timescale: time runs down; short items take the left
/// [verticalSplit] of the width (after the time gutter), all-day, multi-day
/// and milestone items the rest.
const double verticalSplit = 0.7;

/// The shortest a vertical bar is drawn (a title fits).
const double verticalMinHeight = 20;

/// A milestone's height on the vertical timescale.
const double verticalPointHeight = 26;

/// The two regions of a vertical timescale [width] wide (world = screen x).
({double shortLeft, double shortRight, double longLeft, double longRight}) verticalRegions(double width) {
  final split = (width * verticalSplit).roundToDouble();
  return (shortLeft: VaTimeAxis.gutterWidth + 8, shortRight: split - 6, longLeft: split + 6, longRight: width - 8);
}

/// Goes in the vertical timescale's right-hand region: all day or longer,
/// or a milestone.
bool isLongItem(PlanNode n) => !n.isAgentWork && (
    n.kind == NodeKind.milestone || (n.endAt != null && n.startAt != null && n.endAt!.difference(n.startAt!) >= const Duration(hours: 24)));

/// Ironforge's lane on a vertical timescale [width] wide, at its right edge;
/// there only while something is in it.
double ironforgeLane(double width) => (width * 0.1).clamp(44, 130).toDouble();

enum NodeShape { card, bar, point }

/// Level of detail on the timescale: a bar shorter than [lodHidePx] along the
/// time axis is not drawn (nor packed), and comes back once longer than
/// [lodShowPx]; between the two it keeps its last state, so nothing flickers
/// at the threshold.
const double lodHidePx = 3, lodShowPx = 4;

/// Zoomed out further than this (a day under 6 px), milestones are fixed-size
/// diamond pips and only the important ones show: priority 2 and up, and the
/// next one of each project.
const double lodExtremePxPerHour = 0.25;

/// What the level of detail needs from the canvas: what must stay drawn
/// ([exempt]: selected, hovered, dragged, being edited), and each node's last
/// visibility ([visible], kept by the canvas and updated by every layout).
class Lod {
  Lod({this.exempt = const {}, Map<String, bool>? visible, DateTime? now})
    : visible = visible ?? {},
      now = now ?? DateTime.now();

  final Set<String> exempt;
  final Map<String, bool> visible;
  final DateTime now;

  /// Whether a bar [extentPx] long along the time axis is drawn.
  bool showBar(String id, double extentPx) {
    if (exempt.contains(id)) return visible[id] = true;
    final was = visible[id] ?? true;
    return visible[id] = was ? extentPx >= lodHidePx : extentPx > lodShowPx;
  }

  /// Milestones (and other moments) at an extreme zoom: priority 2 and up,
  /// and each project's next open one ([nextOfProject]).
  bool showPoint(PlanNode n, Set<String> nextOfProject) =>
      exempt.contains(n.id) || n.priority >= 2 || nextOfProject.contains(n.id);

  /// Each project's next open moment from [now] (moments under no project
  /// count as one group).
  static Set<String> nextPerProject(PlanData data, Iterable<PlanNode> points, DateTime now) {
    final parent = <String, String>{
      for (final l in data.links.values)
        if (l.kind == LinkKind.breakdown) l.to: l.from,
    };
    String projectOf(String id) {
      var cur = id;
      for (var i = 0; i < 12; i++) {
        final up = parent[cur];
        if (up == null) break;
        if (data.nodes[up]?.kind == NodeKind.project) return up;
        cur = up;
      }
      return '';
    }

    final next = <String, PlanNode>{};
    for (final n in points) {
      if (n.status.isClosed || n.startAt!.isBefore(now)) continue;
      final p = projectOf(n.id);
      if (next[p] == null || n.startAt!.isBefore(next[p]!.startAt!)) next[p] = n;
    }
    return {for (final n in next.values) n.id};
  }
}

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
  CanvasLayout(this.boxes, this.order, {this.vertical = false}) {
    _byStart = boxes.keys.toList()..sort((a, b) => _start(boxes[a]!).compareTo(_start(boxes[b]!)));
    for (final b in boxes.values) {
      final e = vertical ? b.rect.height : b.rect.width;
      if (e > _maxExtent) _maxExtent = e;
    }
  }

  static final empty = CanvasLayout(const {}, const []);

  final Map<String, NodeBox> boxes;
  final List<String> order;

  /// Time runs down (the boxes' axis is y).
  final bool vertical;

  late final List<String> _byStart;
  double _maxExtent = 0;

  double _start(NodeBox b) => vertical ? b.rect.top : b.rect.left;

  /// The ids whose boxes overlap [window]: a binary search over the boxes in
  /// start order (along the axis [vertical] names), then a check of each.
  Set<String> overlapping(Rect window) {
    final lo = (vertical ? window.top : window.left) - _maxExtent;
    final hi = vertical ? window.bottom : window.right;
    var a = 0, b = _byStart.length;
    while (a < b) {
      final mid = (a + b) >> 1;
      if (_start(boxes[_byStart[mid]]!) < lo) {
        a = mid + 1;
      } else {
        b = mid;
      }
    }
    final out = <String>{};
    for (var i = a; i < _byStart.length; i++) {
      final box = boxes[_byStart[i]]!;
      if (_start(box) > hi) break;
      if (window.overlaps(box.rect)) out.add(box.id);
    }
    return out;
  }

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

    /// A vertical timescale [width] wide (screen pixels).
    bool vertical = false,
    double width = 1200,

    /// Level of detail on the timescale (null: everything is drawn).
    Lod? lod,

    /// Which nodes a timescale shows at all (the Rollouts; null: every one).
    bool Function(PlanNode n)? shows,
  }) {
    final placements = <String, Placement>{
      for (final p in data.placementsOn(canvas.id)) p.nodeId: p,
      ...placementOverrides,
    };
    PlanNode? node(String id) => nodeOverrides[id] ?? data.nodes[id];
    final boxes = <String, NodeBox>{};

    // Level of detail: which timed nodes the timescale draws at this zoom.
    // Culled ones are left out before packing, so rows compact.
    final extreme = pxPerHour < lodExtremePxPerHour;
    Set<String>? nextOfProject;
    final hidden = canvas.kind == CanvasKind.timescale ? canvas.hiddenCalendars.toSet() : const <String>{};
    bool drawn(PlanNode n) {
      if (shows != null && canvas.kind == CanvasKind.timescale && !shows(n)) return false;
      // The legend hides a calendar's events on this timescale.
      if (hidden.isNotEmpty && n.isFromCalendar && hidden.contains(n.calendarId)) return false;
      if (lod == null || canvas.kind != CanvasKind.timescale || !n.isTimed) return true;
      if (n.kind.isPoint || n.endAt == null) {
        if (!extreme) return true;
        nextOfProject ??= Lod.nextPerProject(
            data, [for (final m in data.nodes.values) if (node(m.id) case final x? when x.isTimed && (x.kind.isPoint || x.endAt == null)) x], lod.now);
        return lod.showPoint(n, nextOfProject!);
      }
      return lod.showBar(n.id, n.endAt!.difference(n.startAt!).inMilliseconds / 3600000 * pxPerHour);
    }

    if (canvas.kind == CanvasKind.timescale && vertical) {
      _vertical(boxes, data, placements, (id) => switch (node(id)) { final n? when drawn(n) => n, _ => null }, canvas.showAllTimed,
          TimeScale(pxPerHour), width, pips: lod != null && extreme);
    } else if (canvas.kind == CanvasKind.flow) {
      for (final p in placements.values) {
        final n = node(p.nodeId);
        if (n == null) continue;
        boxes[n.id] = NodeBox(n.id, Offset(p.x, p.y) & placedCardSize(p, n.kind), NodeShape.card);
      }
    } else {
      final scale = TimeScale(pxPerHour);
      NodeShape shapeOf(PlanNode n) => n.kind.isPoint || n.endAt == null ? NodeShape.point : NodeShape.bar;
      final pips = lod != null && extreme;
      Rect bar(PlanNode n, double y) {
        if (shapeOf(n) == NodeShape.point) {
          return Rect.fromLTWH(scale.xOf(n.startAt!) - pointInset - 8, y, pips ? pointMinWidth : pointWidthFor(n.title), barHeight);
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
        if (n == null || !drawn(n)) continue;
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
            if (!placements.containsKey(n.id) && node(n.id)!.isTimed && drawn(node(n.id)!)) node(n.id)!,
        ];
        final mine = {for (final n in loose) if (!n.isAgentWork) n.id: span(n)}, ironforge = {for (final n in loose) if (n.isAgentWork) n.id: span(n)};
        final lanes = packLanes(fixed: fixed, items: mine, laneHeight: laneHeight, itemHeight: barHeight, gap: 0);
        // Ironforge's Sessions: a lane of their own, above everything.
        final own = packLanes(fixed: const [], items: ironforge, laneHeight: laneHeight, itemHeight: barHeight, gap: 0);
        final top = [for (final b in fixed) b.top, 0.0].reduce(math.min);
        for (final MapEntry(:key, :value) in own.entries) {
          lanes[key] = top - laneHeight * 1.25 - value;
        }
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
    return CanvasLayout(boxes, order, vertical: canvas.kind == CanvasKind.timescale && vertical);
  }

  /// Time runs down; x is the screen's. Only timed nodes show. Each region
  /// packs its items like a calendar: alone, an item takes the region's
  /// width; overlapping ones share it.
  static void _vertical(Map<String, NodeBox> boxes, PlanData data, Map<String, Placement> placements, PlanNode? Function(String) node,
      bool showAll, TimeScale scale, double width, {bool pips = false}) {
    final r = verticalRegions(width);
    final items = <PlanNode>[
      for (final n in data.nodes.values)
        if (node(n.id) case final m? when m.isTimed && (showAll || placements.containsKey(n.id))) m,
    ];
    final ironforge = [for (final n in items) if (n.isAgentWork) n];
    final lane = ironforge.isEmpty ? 0.0 : ironforgeLane(width);
    final short = [for (final n in items) if (!isLongItem(n) && !n.isAgentWork) n];
    final long = [for (final n in items) if (isLongItem(n)) n];
    double ms(DateTime t) => t.millisecondsSinceEpoch.toDouble();
    final pxToMs = 3600000 / scale.pxPerHour;
    void pack(List<PlanNode> list, double left, double right, double minPx) {
      final cols = packColumns({
        for (final n in list) n.id: (start: ms(n.startAt!), end: ms(n.effectiveEnd!)),
      }, minSpan: minPx * pxToMs);
      for (final n in list) {
        final c = cols[n.id]!;
        final w = (right - left) / c.columns;
        final x = left + c.column * w;
        final top = scale.xOf(n.startAt!);
        final point = n.kind.isPoint || n.endAt == null;
        final rect = point
            ? Rect.fromLTWH(x, top - verticalPointHeight / 2, pips ? math.min(w - 3, pointMinWidth) : w - 3, verticalPointHeight)
            : Rect.fromLTWH(x, top, w - 3, (scale.xOf(n.endAt!) - top).clamp(verticalMinHeight, double.infinity));
        boxes[n.id] = NodeBox(n.id, rect, point ? NodeShape.point : NodeShape.bar);
      }
    }

    pack(short, r.shortLeft, r.shortRight, verticalMinHeight + 2);
    pack(long, r.longLeft, r.longRight - (lane == 0 ? 0 : lane + 6), verticalPointHeight + 2);
    pack(ironforge, r.longRight - lane, r.longRight, verticalMinHeight + 2);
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
