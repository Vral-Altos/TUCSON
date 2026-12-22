import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:plan_core/plan_core.dart';

import '../format.dart';
import '../theme.dart';
import 'context_lane.dart';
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
        text: TextSpan(text: text, style: TextStyle(fontSize: size, color: color, fontWeight: weight, letterSpacing: spacing, fontFamily: VaType.family, height: 1.3, leadingDistribution: TextLeadingDistribution.even)),
        textDirection: TextDirection.ltr,
        maxLines: 1,
        ellipsis: '…',
      )..layout(maxWidth: maxWidth);
    });
  }
}

final _text = _TextCache();

/// The Flow canvas's dot grid; coarser as it zooms out.
class FlowGridPainter extends CustomPainter {
  FlowGridPainter(this.view) : super(repaint: view);
  final CanvasView view;

  @override
  void paint(Canvas canvas, Size size) {
    var step = 24.0 * view.scale;
    while (step < 12) {
      step *= 4;
    }
    final paint = Paint()
      ..color = VaScheduleColors.gridStrong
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
  bool shouldRepaint(FlowGridPainter old) => old.view != view;
}

/// The timescale's background (the shared [VaTimeAxis] grid): a line per
/// tick, stronger at day starts, shaded weekends, faint lanes and the now line.
class TimeGridPainter extends CustomPainter {
  TimeGridPainter(this.view, this.now) : super(repaint: view);
  final CanvasView view;
  final DateTime now;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = view.time;
    if (view.vertical) {
      VaTimeAxis.paintGridVertical(
        canvas,
        size,
        scale: scale,
        y: view.screenPosOf,
        from: view.timeAtScreen(Offset.zero),
        to: view.timeAtScreen(Offset(0, size.height)),
        now: now,
        left: VaTimeAxis.gutterWidth,
      );
      // The all-day and long region, right of the split.
      final r = verticalRegions(size.width);
      final split = (r.shortRight + r.longLeft) / 2;
      canvas.drawRect(Rect.fromLTRB(split, 0, size.width, size.height), Paint()..color = VaScheduleColors.weekend);
      canvas.drawRect(Rect.fromLTWH(split - 0.5, 0, 1, size.height), Paint()..color = VaScheduleColors.gridStrong);
      return;
    }
    VaTimeAxis.paintGrid(
      canvas,
      size,
      scale: scale,
      x: (t) => view.toScreen(Offset(scale.xOf(t), 0)).dx,
      from: scale.timeAt(view.toWorld(Offset.zero).dx),
      to: scale.timeAt(view.toWorld(Offset(size.width, 0)).dx),
      now: now,
      laneHeight: laneHeight,
      laneOffset: view.pan.dy,
    );
  }

  @override
  bool shouldRepaint(TimeGridPainter old) => old.now != now || old.view != view;
}

/// What a drag is making or moving: its times now, and the time its block
/// began before ([was]; null: a new one).
@immutable
class RulerMark {
  const RulerMark(this.start, this.end, {this.was});
  final DateTime start;
  final DateTime? end;
  final DateTime? was;

  static bool _sameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;
  static bool _midnight(DateTime t) => t.hour == 0 && t.minute == 0;

  /// The two labels, as (day, time): the day only when it isn't the one
  /// already on screen (the block's own day; for the end, the start's).
  ((String?, String), (String?, String)?) get labels {
    final s = start.toLocal(), e = end?.toLocal();
    if (e != null && _midnight(s) && _midnight(e) && !_sameDay(s, e)) {
      return ((null, formatDay(s)), (null, formatDay(e.subtract(const Duration(days: 1)))));
    }
    return (
      (was != null && !_sameDay(was!.toLocal(), s) ? formatDay(s) : null, formatTime(s)),
      e == null ? null : (_sameDay(s, e) ? null : formatDay(e), formatTime(e)),
    );
  }

  @override
  bool operator ==(Object other) => other is RulerMark && other.start == start && other.end == end && other.was == was;

  @override
  int get hashCode => Object.hash(start, end, was);
}

/// The sticky time header (the shared [VaTimeAxis] ruler): day (or month)
/// labels above, ticks below, the current day's label pinned at the left.
/// While something is made, moved or resized, its exact start and end are
/// written at its edges ([RulerMark]).
class RulerPainter extends CustomPainter {
  RulerPainter(this.view, this.now, this.mark, {this.bottomInset = 0, this.contexts}) : _contexts = contexts?.version, super(repaint: Listenable.merge([view, mark]));
  final CanvasView view;
  final DateTime now;

  /// What a drag will schedule.
  final ValueNotifier<RulerMark?> mark;

  /// Vertical: how much of the bottom is under something (tabs, the phone sheet).
  final double bottomInset;

  /// What the background is filled with: the context of each stretch of time.
  final ContextLane? contexts;
  final int? _contexts;

  static const height = VaTimeAxis.rulerHeight;

  static const _background = Color(0xEB080F19);

  /// The fill for [s]: its colour, dark enough for the labels over it.
  static Color contextFill(ContextSegment s) {
    final c = calendarColor(s.shown.color) ?? VaColors.muted;
    // A light colour is laid on thinner, so the labels stay legible.
    return Color.alphaBlend(c.withValues(alpha: (s.context == null ? 0.22 : 0.40) - 0.10 * c.computeLuminance()), const Color(0xFF080F19));
  }

  /// The timescale's own background, contexts and all; what changes one (a
  /// coffee) is a line along its outer edge.
  void _paintBackground(Canvas canvas, Size size) {
    canvas.drawRect(Offset.zero & size, Paint()..color = _background);
    final lane = contexts;
    if (lane == null || view.pxPerHour < ContextLane.minPxPerHour) return;
    final v = view.vertical;
    final length = v ? size.height : size.width;
    final from = view.timeAtScreen(Offset.zero), to = view.timeAtScreen(v ? Offset(0, length) : Offset(length, 0));
    for (final s in lane.segments(from, to)) {
      final a = math.max(0.0, view.screenPosOf(s.start)), b = math.min(length, view.screenPosOf(s.end));
      if (b - a < 0.5) continue;
      Rect rect(double near, double far) => v ? Rect.fromLTRB(near, a, far, b) : Rect.fromLTRB(a, near, b, far);
      canvas.drawRect(rect(0, v ? size.width : size.height), Paint()..color = contextFill(s));
      for (final (i, m) in s.modifiers.indexed) {
        canvas.drawRect(rect(i * 4.0, i * 4.0 + 3), Paint()..color = calendarColor(m.color) ?? VaColors.muted);
      }
    }
  }


  @override
  void paint(Canvas canvas, Size size) {
    final scale = view.time;
    final m = mark.value;
    _paintBackground(canvas, size);
    if (view.vertical) {
      VaTimeAxis.paintGutter(
        canvas,
        size,
        scale: scale,
        y: view.screenPosOf,
        from: view.timeAtScreen(Offset.zero),
        to: view.timeAtScreen(Offset(0, size.height)),
        now: now,
        background: Colors.transparent,
      );
      if (m != null) _paintMarkVertical(canvas, size, m);
      return;
    }
    double x(DateTime t) => view.toScreen(Offset(scale.xOf(t), 0)).dx;
    VaTimeAxis.paintRuler(
      canvas,
      size,
      scale: scale,
      x: x,
      from: scale.timeAt(view.toWorld(Offset.zero).dx),
      to: scale.timeAt(view.toWorld(Offset(size.width, 0)).dx),
      now: now,
      background: Colors.transparent,
    );
    if (m != null) _paintMark(canvas, size, m, x);
  }

  static final _shade = Paint()..color = VaColors.accentText.withValues(alpha: 0.16);
  static final _edge = Paint()..color = VaColors.accentText;

  static List<TextPainter> _lines((String?, String) label) => [
    if (label.$1 != null) _text.get(label.$1!, 11, VaColors.canvas, weight: FontWeight.w600),
    _text.get(label.$2, 13, VaColors.canvas, weight: FontWeight.w700),
  ];

  void _paintMark(Canvas canvas, Size size, RulerMark m, double Function(DateTime) x) {
    final a = x(m.start), b = m.end == null ? a : x(m.end!);
    canvas.drawRect(Rect.fromLTRB(a, 0, math.max(b, a + 2), size.height), _shade);
    canvas.drawRect(Rect.fromLTWH(a - 0.75, 0, 1.5, size.height), _edge);
    if (m.end != null) canvas.drawRect(Rect.fromLTWH(b - 0.75, 0, 1.5, size.height), _edge);
    final (start, end) = m.labels;
    final s = _lines(start), e = end == null ? const <TextPainter>[] : _lines(end);
    // Day and time on one line: the pill sits over the tick labels.
    double width(List<TextPainter> l) => l.fold(0.0, (w, t) => w + t.width) + (l.length - 1) * 5 + 12;
    final sw = width(s), ew = e.isEmpty ? 0.0 : width(e);
    final (sx, ex) = placeMarks(a - sw, sw, b, ew, 2, size.width - 2);
    void pill(List<TextPainter> lines, double left, double w) {
      const h = 21.0;
      final top = size.height - h - 1;
      canvas.drawRRect(RRect.fromLTRBR(left, top, left + w, top + h, const Radius.circular(5)), _edge);
      var dx = left + 6;
      for (final t in lines) {
        t.paint(canvas, Offset(dx, top + (h - t.height) / 2));
        dx += t.width + 5;
      }
    }

    pill(s, sx, sw);
    if (e.isNotEmpty) pill(e, ex, ew);
  }

  void _paintMarkVertical(Canvas canvas, Size size, RulerMark m) {
    final a = view.screenPosOf(m.start), b = m.end == null ? a : view.screenPosOf(m.end!);
    canvas.drawRect(Rect.fromLTRB(0, a, size.width, math.max(b, a + 2)), _shade);
    canvas.drawRect(Rect.fromLTWH(0, a - 0.75, size.width, 1.5), _edge);
    if (m.end != null) canvas.drawRect(Rect.fromLTWH(0, b - 0.75, size.width, 1.5), _edge);
    final (start, end) = m.labels;
    final s = _lines(start), e = end == null ? const <TextPainter>[] : _lines(end);
    double height(List<TextPainter> l) => l.fold(0.0, (h, t) => h + t.height) + 4;
    final sh = height(s), eh = e.isEmpty ? 0.0 : height(e);
    final (sy, ey) = placeMarks(a - sh, sh, b, eh, 2, size.height - bottomInset - 2);
    void pill(List<TextPainter> lines, double top, double h) {
      // A day may reach past the gutter, over the canvas.
      final w = lines.fold(0.0, (w, t) => math.max(w, t.width)) + 12;
      canvas.drawRRect(RRect.fromLTRBR(2, top, 2 + w, top + h, const Radius.circular(5)), _edge);
      var dy = top + 2;
      for (final t in lines) {
        t.paint(canvas, Offset(8, dy));
        dy += t.height;
      }
    }

    pill(s, sy, sh);
    if (e.isNotEmpty) pill(e, ey, eh);
  }

  /// Where the two labels go along the axis: the start's ends at the block's
  /// start and the end's begins at its end, both kept in [lo], [hi] and off
  /// each other, so neither is ever hidden.
  @visibleForTesting
  static (double, double) placeMarks(double start, double startSize, double end, double endSize, double lo, double hi) {
    const gap = 2.0;
    if (endSize == 0) return (math.max(lo, math.min(start, hi - startSize)), end);
    final s = math.max(lo, math.min(start, hi - endSize - gap - startSize));
    final e = math.max(s + startSize + gap, math.min(end, hi - endSize));
    return (s, e);
  }

  @override
  bool shouldRepaint(RulerPainter old) =>
      old.now != now || old.mark != mark || old.view != view || old.bottomInset != bottomInset || old._contexts != _contexts;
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
        LinkKind.breakdown => VaColors.faint,
        LinkKind.dependency => analysis.conflicts.contains(l.id) ? VaColors.danger : VaColors.muted,
        LinkKind.branch => switch (l.outcome) {
          BranchOutcome.pending => VaColors.warning,
          BranchOutcome.taken => VaColors.success,
          BranchOutcome.rejected => VaColors.faint,
        },
      };
      if (sel) color = VaColors.accentText;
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
        final tp = _text.get('$prefix$label', 12, sel ? VaColors.accentText : (faded ? VaColors.faint : VaColors.text),
            weight: FontWeight.w600, maxWidth: 150);
        final rect = Rect.fromCenter(center: mid, width: (tp.width + 16) * px, height: 22 * px);
        final r = RRect.fromRectAndRadius(rect, Radius.circular(11 * px));
        canvas.drawRRect(r, Paint()..color = VaColors.panel);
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
    required this.readOnly,
    required this.resizable,
  }) : super(repaint: Listenable.merge([view, layout, state, selected]));

  /// Whether a node's grips show (a calendar event's times are locked).
  final bool Function(String id) resizable;

  final CanvasView view;
  final ValueNotifier<CanvasLayout> layout;
  final ValueNotifier<InteractionState> state;
  final ValueNotifier<Set<String>> selected;
  final bool readOnly;

  /// The connector handle: a dot just outside a node's right edge (screen),
  /// clear of the edge's resize grip.
  static Offset handleOf(Rect screenRect) => screenRect.centerRight + const Offset(16, 0);

  /// Resize grips: corner squares on a card, end tabs on a bar.
  void _grips(Canvas canvas, NodeBox b, {required bool strong}) {
    if (readOnly || b.shape == NodeShape.point || !resizable(b.id)) return;
    final r = view.rectToScreen(b.rect);
    final accent = VaColors.accentText;
    final stroke = Paint()
      ..color = strong ? accent : accent.withValues(alpha: 0.6)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.4;
    final fill = Paint()..color = VaColors.panel;
    if (b.shape == NodeShape.bar && view.vertical) {
      if (r.height < 18) return;
      final w = math.min(18.0, r.width * 0.5);
      for (final y in [r.top + 4.5, r.bottom - 4.5]) {
        final tab = RRect.fromRectAndRadius(Rect.fromCenter(center: Offset(r.center.dx, y), width: w, height: 5), const Radius.circular(2.5));
        canvas.drawRRect(tab, fill);
        canvas.drawRRect(tab, stroke);
      }
      return;
    }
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
    final accent = VaColors.accentText;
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
      canvas.drawCircle(h, 6, Paint()..color = VaColors.panel);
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
  bool shouldRepaint(InteractionPainter old) => old.readOnly != readOnly;
}

/// Keeps a timescale bar's title readable when the bar starts off the left
/// edge of the screen: the title (and time) ride along that edge, inside the
/// bar, as in a calendar. Drawn over the bar in its own fill colour.
class StickyLabelsPainter extends CustomPainter {
  StickyLabelsPainter({required this.view, required this.layout, required this.nodes, required this.analysis, this.conditions = const {}})
    : super(repaint: Listenable.merge([view, layout]));

  final CanvasView view;
  final ValueNotifier<CanvasLayout> layout;
  final Map<String, PlanNode> nodes;
  final PlanAnalysis analysis;

  /// The preconditions of what is only possible.
  final Map<String, String> conditions;

  static const _inset = 9.0;

  @override
  void paint(Canvas canvas, Size size) {
    canvas.clipRect(Offset.zero & size);
    if (view.vertical) {
      _paintVertical(canvas, size);
      return;
    }
    for (final b in layout.value.boxes.values) {
      if (b.shape != NodeShape.bar) continue;
      final r = view.rectToScreen(b.rect);
      if (r.left >= 0 || r.right < 22 || r.bottom < 0 || r.top > size.height) continue;
      final n = nodes[b.id];
      if (n == null) continue;
      final o = NodeCard.opacityOf(n, NodeFlags.of(n.id, analysis));
      final fill = Color.lerp(VaColors.canvas, NodeCard.scheduleFill(n), o)!;
      final ink = Color.lerp(VaColors.canvas, VaColors.text, o)!;
      final muted = Color.lerp(VaColors.canvas, VaColors.muted, o)!;
      // Whole steps, so a slow pan reuses laid-out text.
      final room = ((r.right - _inset - 6) / 8).floorToDouble() * 8;
      if (room < 16) continue;
      final title = _text.get(n.title.isEmpty ? 'Untitled' : n.title, 12, ink,
          weight: FontWeight.w600, maxWidth: room, spacing: 0);
      final time = r.right >= 72
          ? _text.get([formatSpan(n.startAt!, n.endAt, withDay: false).replaceAll('→', '–'), if (conditions[n.id] case final c?) 'if $c'].join(' · '), 10, muted, weight: FontWeight.w400, maxWidth: room, spacing: 0)
          : null;
      // Cover whatever of the bar's own label is still on screen.
      final cover = math.min(r.right - 1, _inset + math.max(title.width, time?.width ?? 0) + 8);
      canvas.drawRect(Rect.fromLTRB(0, r.top + 1, cover, r.bottom - 1), Paint()..color = fill);
      title.paint(canvas, Offset(_inset, r.top + 5));
      time?.paint(canvas, Offset(_inset, r.top + 5 + 14.4 + 2));
    }
  }

  /// Vertical: a bar that starts above the top edge keeps its title (and
  /// time) at the top, inside it, until its end scrolls up to it.
  void _paintVertical(Canvas canvas, Size size) {
    for (final b in layout.value.boxes.values) {
      if (b.shape != NodeShape.bar) continue;
      final r = view.rectToScreen(b.rect);
      if (r.top >= 0 || r.bottom < 24 || r.right < 0 || r.left > size.width) continue;
      final n = nodes[b.id];
      if (n == null) continue;
      final o = NodeCard.opacityOf(n, NodeFlags.of(n.id, analysis));
      final fill = Color.lerp(VaColors.canvas, NodeCard.scheduleFill(n), o)!;
      final ink = Color.lerp(VaColors.canvas, VaColors.text, o)!;
      final muted = Color.lerp(VaColors.canvas, VaColors.muted, o)!;
      final room = ((r.width - _inset - 6) / 8).floorToDouble() * 8;
      if (room < 16) continue;
      final title = _text.get(n.title.isEmpty ? 'Untitled' : n.title, 12, ink, weight: FontWeight.w600, maxWidth: room, spacing: 0);
      // (The painter's font has no arrow.)
      final span = [formatSpan(n.startAt!, n.endAt).replaceAll('→', '–'), if (conditions[n.id] case final c?) 'if $c'].join(' · ');
      final time = _text.get(span, 10, muted, weight: FontWeight.w400, maxWidth: room, spacing: 0);
      final h = 5 + title.height + 2 + time.height + 5;
      // Pushed up by the bar's end, so the label never leaves it.
      final top = math.min(0.0, r.bottom - h);
      canvas.drawRect(Rect.fromLTRB(r.left + 3, top + 1, r.right - 1, top + h), Paint()..color = fill);
      title.paint(canvas, Offset(r.left + _inset, top + 5));
      time.paint(canvas, Offset(r.left + _inset, top + 5 + title.height + 2));
    }
  }

  @override
  bool shouldRepaint(StickyLabelsPainter old) => old.nodes != nodes || old.analysis != analysis;
}
