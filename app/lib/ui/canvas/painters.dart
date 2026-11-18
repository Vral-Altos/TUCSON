import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:plan_core/plan_core.dart';

import '../format.dart';
import '../theme.dart';
import 'layout.dart';
import 'node_card.dart';
import 'view.dart';

/// Laid-out text, cached by content and style (labels repaint every frame).
class _TextCache {
  final _cache = <(String, double, int, FontWeight, double, double), TextPainter>{};

  TextPainter get(String text, double size, Color color,
      {FontWeight weight = FontWeight.w500, double maxWidth = 260, double spacing = 0.2}) {
    final key = (text, size, color.toARGB32(), weight, maxWidth, spacing);
    return _cache.putIfAbsent(key, () {
      if (_cache.length > 600) _cache.clear();
      return TextPainter(
        text: TextSpan(text: text, style: TextStyle(fontSize: size, color: color, fontWeight: weight, letterSpacing: spacing, fontFamily: labelFontFamily)),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: maxWidth);
    });
  }
}

final _text = _TextCache();

/// The theme's font, for text painted on the canvas (set by the canvas).
String? labelFontFamily;

/// The Flow canvas's dot grid; coarser as it zooms out.
class FlowGridPainter extends CustomPainter {
  FlowGridPainter(this.view, this.palette) : super(repaint: view);
  final CanvasView view;
  final Palette palette;

  @override
  void paint(Canvas canvas, Size size) {
    var step = 24.0 * view.scale;
    while (step < 12) {
      step *= 4;
    }
    final paint = Paint()
      ..color = palette.gridStrong
      ..strokeWidth = step > 40 ? 2 : 1.5
      ..strokeCap = StrokeCap.round;
    final ox = view.pan.dx % step, oy = view.pan.dy % step;
    final points = <Offset>[
      for (var x = ox; x < size.width; x += step)
        for (var y = oy; y < size.height; y += step) Offset(x, y),
    ];
    canvas.drawPoints(ui.PointMode.points, points, paint);
  }

  @override
  bool shouldRepaint(FlowGridPainter old) => old.palette != palette || old.view != view;
}

/// The timescale's background: a line per tick, stronger at day starts,
/// shaded weekends, faint lanes and the now line.
class TimeGridPainter extends CustomPainter {
  TimeGridPainter(this.view, this.palette, this.now) : super(repaint: view);
  final CanvasView view;
  final Palette palette;
  final DateTime now;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = view.time;
    final from = scale.timeAt(view.toWorld(Offset.zero).dx);
    final to = scale.timeAt(view.toWorld(Offset(size.width, 0)).dx);
    final ticks = scale.ticks(from, to);
    double sx(DateTime t) => view.toScreen(Offset(scale.xOf(t), 0)).dx;

    // Weekends.
    final weekend = Paint()..color = palette.weekend;
    if (scale.widthOf(const Duration(days: 1)) > 6) {
      var day = DateTime(from.year, from.month, from.day);
      while (day.isBefore(to)) {
        final next = DateTime(day.year, day.month, day.day + 1);
        if (day.weekday >= DateTime.saturday) {
          canvas.drawRect(Rect.fromLTRB(sx(day), 0, sx(next), size.height), weekend);
        }
        day = next;
      }
    }

    // Lanes.
    final lane = Paint()..color = palette.grid.withValues(alpha: 0.5);
    for (var y = view.pan.dy % laneHeight; y < size.height; y += laneHeight) {
      canvas.drawRect(Rect.fromLTWH(0, y - 0.5, size.width, 1), lane);
    }

    final minor = Paint()..color = palette.grid;
    final major = Paint()..color = palette.gridStrong;
    for (final t in ticks.minor) {
      canvas.drawRect(Rect.fromLTWH(sx(t.time) - 0.5, 0, 1, size.height), t.major ? major : minor);
    }
    if (ticks.showsHours) {
      for (final t in ticks.major) {
        canvas.drawRect(Rect.fromLTWH(sx(t.time) - 0.75, 0, 1.5, size.height), major);
      }
    }

    // Now.
    final x = sx(now);
    if (x >= -2 && x <= size.width + 2) {
      canvas.drawRect(Rect.fromLTWH(x - 0.75, 0, 1.5, size.height), Paint()..color = palette.danger.withValues(alpha: 0.85));
    }
  }

  @override
  bool shouldRepaint(TimeGridPainter old) => old.palette != palette || old.now != now || old.view != view;
}

/// The sticky time header: day (or month) labels above, ticks below, the
/// current day's label pinned at the left edge.
class RulerPainter extends CustomPainter {
  RulerPainter(this.view, this.palette, this.now, this.highlight) : super(repaint: Listenable.merge([view, highlight]));
  final CanvasView view;
  final Palette palette;
  final DateTime now;

  /// A time range to mark (what a drag will schedule).
  final ValueNotifier<(DateTime, DateTime?)?> highlight;

  static const height = 52.0;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = view.time;
    final from = scale.timeAt(view.toWorld(Offset.zero).dx);
    final to = scale.timeAt(view.toWorld(Offset(size.width, 0)).dx);
    final ticks = scale.ticks(from, to);
    double sx(DateTime t) => view.toScreen(Offset(scale.xOf(t), 0)).dx;

    canvas.drawRect(Offset.zero & size, Paint()..color = palette.canvas.withValues(alpha: 0.92));
    canvas.drawRect(Rect.fromLTWH(0, size.height - 1, size.width, 1), Paint()..color = palette.border);

    if (highlight.value case (final a, final b)) {
      final l = sx(a), r = b == null ? l + 2 : sx(b);
      canvas.drawRect(Rect.fromLTRB(l, 0, math.max(r, l + 2), size.height),
          Paint()..color = palette.accent.withValues(alpha: 0.16));
      final label = _text.get(_hm(a) + (b == null ? '' : ' – ${_hm(b)}'), 11, palette.accent, weight: FontWeight.w600);
      label.paint(canvas, Offset(l + 4, size.height - 18));
    }

    // Major row: labels start at their tick; the current one sticks to the left.
    final majors = ticks.major;
    for (var i = 0; i < majors.length; i++) {
      final x = sx(majors[i].time);
      final nextX = i + 1 < majors.length ? sx(majors[i + 1].time) : size.width + 400;
      final isToday = ticks.showsHours && _sameDay(majors[i].time, now);
      final tp = _text.get(majors[i].label, 11.5, isToday ? palette.accent : palette.text, weight: FontWeight.w700);
      final left = math.min(math.max(x, 0.0) + 10, nextX - tp.width - 10);
      if (left + tp.width > 0 && left < size.width) tp.paint(canvas, Offset(left, 8));
    }

    // Minor row.
    for (final t in ticks.minor) {
      final x = sx(t.time);
      if (x < -60 || x > size.width + 10) continue;
      final isToday = !ticks.showsHours && _sameDay(t.time, now);
      final tp = _text.get(t.label, 10.5, isToday ? palette.accent : (t.major ? palette.text : palette.muted),
          weight: t.major || isToday ? FontWeight.w600 : FontWeight.w500);
      tp.paint(canvas, Offset(x + 4, 30));
      canvas.drawRect(Rect.fromLTWH(x - 0.5, size.height - 6, 1, 6), Paint()..color = palette.gridStrong);
    }

    final x = sx(now);
    if (x >= 0 && x <= size.width) {
      final p = Paint()..color = palette.danger;
      canvas.drawCircle(Offset(x, size.height - 1), 3.5, p);
    }
  }

  static bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
  static String _hm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';

  @override
  bool shouldRepaint(RulerPainter old) => old.palette != palette || old.now != now || old.highlight != highlight || old.view != view;
}

/// Connectors. Breakdown: a quiet line. Dependency: an arrow (red when the
/// schedule breaks it). Branch: dashed, coloured by outcome, with its condition
/// in a pill at the middle. Anything off the plan fades.
class LinksPainter extends CustomPainter {
  LinksPainter({
    required this.view,
    required this.layout,
    required this.links,
    required this.analysis,
    required this.selected,
    required this.palette,
    this.hovered,
    this.timescale = false,
    Listenable? repaint,
  }) : super(repaint: Listenable.merge([view, ?repaint]));

  final CanvasView view;
  final ValueNotifier<CanvasLayout> layout;
  final List<PlanLink> links;
  final PlanAnalysis analysis;
  final Set<String> selected;
  final String? hovered;
  final Palette palette;

  /// On a timeline only time-bearing links show (dependencies and branches).
  final bool timescale;

  /// Label pills in world coordinates, for hit-testing (filled while painting).
  static final labelRects = <String, Rect>{};

  @override
  void paint(Canvas canvas, Size size) {
    final boxes = layout.value.boxes;
    final visible = view.visibleWorld.inflate(400);
    labelRects.clear();
    canvas.save();
    canvas.transform(view.matrix.storage);
    final px = 1 / view.scale;
    for (final l in links) {
      if (timescale && l.kind == LinkKind.breakdown) continue;
      final a = boxes[l.from], b = boxes[l.to];
      if (a == null || b == null) continue;
      if (!visible.overlaps(a.rect.expandToInclude(b.rect))) continue;
      final path = LinkPath.between(a.anchorRect, b.anchorRect);
      final sel = selected.contains(l.id);
      final hov = hovered == l.id;
      final faded = analysis.offPath.contains(l.to) || analysis.offPath.contains(l.from) ||
          (l.kind == LinkKind.branch && l.outcome == BranchOutcome.rejected);
      var color = switch (l.kind) {
        LinkKind.breakdown => palette.faint,
        LinkKind.dependency => analysis.conflicts.contains(l.id) ? palette.danger : palette.muted,
        LinkKind.branch => switch (l.outcome) {
          BranchOutcome.pending => palette.warning,
          BranchOutcome.taken => palette.success,
          BranchOutcome.rejected => palette.faint,
        },
      };
      if (sel) color = palette.accent;
      if (faded && !sel) color = color.withValues(alpha: 0.35);
      final width = (sel || hov ? 2.6 : (l.kind == LinkKind.breakdown ? 1.3 : 1.7)) * px;
      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = width
        ..strokeCap = StrokeCap.round;
      final p = path.toPath();
      if (l.kind == LinkKind.branch && l.outcome != BranchOutcome.taken) {
        _dashed(canvas, p, paint, 7 * px, 5 * px);
      } else {
        canvas.drawPath(p, paint);
      }
      if (l.kind == LinkKind.breakdown) {
        canvas.drawCircle(path.end, 2.6 * px, Paint()..color = color);
        canvas.drawCircle(path.start, 2.6 * px, Paint()..color = color);
      } else {
        _arrow(canvas, path.end, path.endTangent, color, 8 * px);
      }
      if (l.kind == LinkKind.branch) {
        // Readable size when zoomed in; shrinks with the canvas when zoomed out.
        final px = 1 / math.max(view.scale, 0.85);
        final mid = path.at(0.5);
        final label = l.condition.isEmpty ? 'if …' : l.condition;
        final prefix = switch (l.outcome) { BranchOutcome.taken => '✓ ', BranchOutcome.rejected => '× ', _ => '' };
        final tp = _text.get('$prefix$label', 10.5, sel ? palette.accent : (faded ? palette.faint : palette.text),
            weight: FontWeight.w600, maxWidth: 150);
        final rect = Rect.fromCenter(center: mid, width: (tp.width + 16) * px, height: 22 * px);
        final r = RRect.fromRectAndRadius(rect, Radius.circular(11 * px));
        canvas.drawRRect(r, Paint()..color = palette.surface);
        canvas.drawRRect(r, Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2 * px);
        canvas.save();
        canvas.translate(rect.left + 8 * px, rect.top + (22 * px - tp.height * px) / 2);
        canvas.scale(px);
        tp.paint(canvas, Offset.zero);
        canvas.restore();
        labelRects[l.id] = rect;
      }
    }
    canvas.restore();
  }

  static void _arrow(Canvas canvas, Offset tip, Offset dir, Color color, double size) {
    final d = dir / (dir.distance == 0 ? 1 : dir.distance);
    final n = Offset(-d.dy, d.dx);
    final base = tip - d * size;
    final path = Path()
      ..moveTo(tip.dx, tip.dy)
      ..lineTo(base.dx + n.dx * size * 0.5, base.dy + n.dy * size * 0.5)
      ..lineTo(base.dx - n.dx * size * 0.5, base.dy - n.dy * size * 0.5)
      ..close();
    canvas.drawPath(path, Paint()..color = color);
  }

  static void _dashed(Canvas canvas, Path path, Paint paint, double dash, double gap) {
    for (final m in path.computeMetrics()) {
      var d = 0.0;
      while (d < m.length) {
        canvas.drawPath(m.extractPath(d, math.min(d + dash, m.length)), paint);
        d += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(LinksPainter old) => true;
}

/// What the pointer is doing, drawn over the nodes: selection and hover
/// outlines, the marquee, a connector being drawn, a time range being drawn.
class InteractionState {
  const InteractionState({
    this.hovered,
    this.marquee,
    this.linkFrom,
    this.linkTo,
    this.linkTarget,
    this.rangeDraft,
    this.showHandle = false,
  });

  final String? hovered;

  /// World rects.
  final Rect? marquee;
  final Rect? rangeDraft;

  /// A connector from a node (world) to the pointer.
  final String? linkFrom;
  final Offset? linkTo;
  final String? linkTarget;

  /// The hovered node shows its connector handle.
  final bool showHandle;
}

class InteractionPainter extends CustomPainter {
  InteractionPainter({
    required this.view,
    required this.layout,
    required this.state,
    required this.selected,
    required this.palette,
    required this.readOnly,
    required this.resizable,
  }) : super(repaint: Listenable.merge([view, layout, state, selected]));

  /// Whether a node's grips show (a calendar event's times are locked).
  final bool Function(String id) resizable;

  final CanvasView view;
  final ValueNotifier<CanvasLayout> layout;
  final ValueNotifier<InteractionState> state;
  final ValueNotifier<Set<String>> selected;
  final Palette palette;
  final bool readOnly;

  /// The connector handle: a dot just outside a node's right edge (screen),
  /// clear of the edge's resize grip.
  static Offset handleOf(Rect screenRect) => screenRect.centerRight + const Offset(16, 0);

  /// Resize grips: corner squares on a card, end tabs on a bar.
  void _grips(Canvas canvas, NodeBox b, {required bool strong}) {
    if (readOnly || b.shape == NodeShape.point || !resizable(b.id)) return;
    final r = view.rectToScreen(b.rect);
    final accent = palette.accent;
    final stroke = Paint()
      ..color = strong ? accent : accent.withValues(alpha: 0.6)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    final fill = Paint()..color = palette.surface;
    if (b.shape == NodeShape.bar) {
      if (r.width < 18) return;
      final h = math.min(18.0, r.height * 0.5);
      for (final x in [r.left + 4.5, r.right - 4.5]) {
        final tab = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(x, r.center.dy), width: 5, height: h), const Radius.circular(2.5));
        canvas.drawRRect(tab, fill);
        canvas.drawRRect(tab, stroke);
      }
      return;
    }
    if (r.width < 40) return;
    for (final c in [r.topLeft, r.topRight, r.bottomLeft, r.bottomRight]) {
      final sq = Rect.fromCenter(center: c, width: 7, height: 7);
      canvas.drawRect(sq, fill);
      canvas.drawRect(sq, stroke);
    }
  }

  @override
  void paint(Canvas canvas, Size size) {
    final s = state.value;
    final boxes = layout.value.boxes;
    final accent = palette.accent;
    for (final id in selected.value) {
      final b = boxes[id];
      if (b == null) continue;
      final r = view.rectToScreen(b.shape == NodeShape.point ? b.anchorRect : b.rect).inflate(3);
      canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(12)), Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2);
    }
    if (s.linkFrom == null && s.marquee == null) {
      for (final id in selected.value) {
        if (boxes[id] != null) _grips(canvas, boxes[id]!, strong: true);
      }
    }
    final hov = s.hovered == null ? null : boxes[s.hovered];
    if (hov != null && !selected.value.contains(hov.id) && s.linkFrom == null) _grips(canvas, hov, strong: false);
    if (hov != null && !selected.value.contains(hov.id)) {
      final r = view.rectToScreen(hov.shape == NodeShape.point ? hov.anchorRect : hov.rect).inflate(2);
      canvas.drawRRect(RRect.fromRectAndRadius(r, const Radius.circular(11)), Paint()
        ..color = accent.withValues(alpha: 0.45)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4);
    }
    if (hov != null && s.showHandle && !readOnly && hov.shape != NodeShape.point) {
      final h = handleOf(view.rectToScreen(hov.rect));
      canvas.drawCircle(h, 6, Paint()..color = palette.surface);
      canvas.drawCircle(h, 6, Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6);
      canvas.drawCircle(h, 2.2, Paint()..color = accent);
    }
    if (s.marquee != null) {
      final r = view.rectToScreen(s.marquee!);
      canvas.drawRect(r, Paint()..color = accent.withValues(alpha: 0.08));
      canvas.drawRect(r, Paint()
        ..color = accent.withValues(alpha: 0.7)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1);
    }
    if (s.rangeDraft != null) {
      final r = view.rectToScreen(s.rangeDraft!);
      final rr = RRect.fromRectAndRadius(r, const Radius.circular(8));
      canvas.drawRRect(rr, Paint()..color = accent.withValues(alpha: 0.16));
      canvas.drawRRect(rr, Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4);
    }
    if (s.linkFrom != null && s.linkTo != null && boxes[s.linkFrom] != null) {
      final from = view.rectToScreen(boxes[s.linkFrom]!.anchorRect);
      final target = s.linkTarget == null ? null : boxes[s.linkTarget];
      final toRect = target != null
          ? view.rectToScreen(target.anchorRect)
          : Rect.fromCenter(center: view.toScreen(s.linkTo!), width: 2, height: 2);
      final path = LinkPath.between(from, toRect);
      final paint = Paint()
        ..color = accent
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2
        ..strokeCap = StrokeCap.round;
      canvas.drawPath(path.toPath(), paint);
      canvas.drawCircle(path.end, 4, Paint()..color = accent);
      if (target != null) {
        canvas.drawRRect(RRect.fromRectAndRadius(toRect.inflate(3), const Radius.circular(12)), Paint()
          ..color = accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2);
      }
    }
  }

  @override
  bool shouldRepaint(InteractionPainter old) => old.palette != palette || old.readOnly != readOnly;
}

/// Keeps a timescale bar's title readable when the bar starts off the left
/// edge of the screen: the title (and time) ride along that edge, inside the
/// bar, as in a calendar. Drawn over the bar in its own fill colour.
class StickyLabelsPainter extends CustomPainter {
  StickyLabelsPainter({required this.view, required this.layout, required this.nodes, required this.analysis, required this.palette})
    : super(repaint: Listenable.merge([view, layout]));

  final CanvasView view;
  final ValueNotifier<CanvasLayout> layout;
  final Map<String, PlanNode> nodes;
  final PlanAnalysis analysis;
  final Palette palette;

  static const _inset = 9.0;

  @override
  void paint(Canvas canvas, Size size) {
    final p = palette;
    canvas.clipRect(Offset.zero & size);
    for (final b in layout.value.boxes.values) {
      if (b.shape != NodeShape.bar) continue;
      final r = view.rectToScreen(b.rect);
      if (r.left >= 0 || r.right < 22 || r.bottom < 0 || r.top > size.height) continue;
      final n = nodes[b.id];
      if (n == null) continue;
      final o = NodeCard.opacityOf(n, NodeFlags.of(n.id, analysis));
      final hue = p.kind(n.kind);
      final fill = Color.lerp(p.canvas, NodeCard.barFill(p, hue), o)!;
      final ink = Color.lerp(p.canvas, p.text, o)!;
      final muted = Color.lerp(p.canvas, p.muted, o)!;
      // Whole steps, so a slow pan reuses laid-out text.
      final room = ((r.right - _inset - 6) / 8).floorToDouble() * 8;
      if (room < 16) continue;
      final title = _text.get(n.title.isEmpty ? 'Untitled' : n.title, 12, ink,
          weight: FontWeight.w600, maxWidth: room, spacing: 0);
      final time = r.right >= 72
          ? _text.get(formatSpan(n.startAt!, n.endAt, withDay: false), 10, muted, weight: FontWeight.w400, maxWidth: room, spacing: 0)
          : null;
      // Cover whatever of the bar's own label is still on screen.
      final cover = math.min(r.right - 1, _inset + math.max(title.width, time?.width ?? 0) + 8);
      canvas.drawRect(Rect.fromLTRB(0, r.top + 1, cover, r.bottom - 1), Paint()..color = fill);
      title.paint(canvas, Offset(_inset, r.top + 5));
      time?.paint(canvas, Offset(_inset, r.top + 5 + 14.4 + 2));
    }
  }

  @override
  bool shouldRepaint(StickyLabelsPainter old) => old.nodes != nodes || old.analysis != analysis || old.palette != palette;
}
