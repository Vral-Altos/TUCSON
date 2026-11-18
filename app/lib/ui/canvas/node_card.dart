import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:plan_core/plan_core.dart';

import '../format.dart';
import '../theme.dart';
import 'layout.dart';

/// A node's derived state, as the card shows it.
@immutable
class NodeFlags {
  const NodeFlags({
    this.offPath = false,
    this.contingent = false,
    this.blocked = false,
    this.overdue = false,
    this.slipped = false,
    this.openDecision = false,
    this.progress,
  });

  factory NodeFlags.of(String id, PlanAnalysis a) => NodeFlags(
    offPath: a.offPath.contains(id),
    contingent: a.contingent.contains(id),
    blocked: a.isBlocked(id),
    overdue: a.overdue.contains(id),
    slipped: a.slipped.contains(id),
    openDecision: a.openDecisions.contains(id),
    progress: a.progress[id],
  );

  final bool offPath, contingent, blocked, overdue, slipped, openDecision;
  final ({int done, int total})? progress;

  @override
  bool operator ==(Object other) =>
      other is NodeFlags &&
      other.offPath == offPath &&
      other.contingent == contingent &&
      other.blocked == blocked &&
      other.overdue == overdue &&
      other.slipped == slipped &&
      other.openDecision == openDecision &&
      other.progress == progress;

  @override
  int get hashCode => Object.hash(offPath, contingent, blocked, overdue, slipped, openDecision, progress);
}

/// A node as drawn on a canvas: a card (Flow, or untimed on the timescale),
/// a bar spanning its time, or a milestone's diamond.
class NodeCard extends StatelessWidget {
  const NodeCard({super.key, required this.node, required this.flags, required this.shape, required this.size});

  final PlanNode node;
  final NodeFlags flags;
  final NodeShape shape;
  final Size size;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final hue = p.kind(node.kind);
    final opacity = opacityOf(node, flags);
    final child = switch (shape) {
      NodeShape.point => _point(p, hue),
      NodeShape.bar => _bar(p, hue),
      NodeShape.card => _card(p, hue),
    };
    return SizedBox.fromSize(size: size, child: Opacity(opacity: opacity, child: child));
  }

  /// How faded a node is drawn: off plan, dropped, done.
  static double opacityOf(PlanNode node, NodeFlags flags) => flags.offPath
      ? 0.32
      : (node.status == NodeStatus.dropped ? 0.4 : (node.status.isClosed ? 0.62 : 1.0));

  /// A bar's (opaque) fill.
  static Color barFill(Palette p, Color hue) => Color.alphaBlend(hue.withValues(alpha: p.dark ? 0.2 : 0.13), p.surface);

  TextStyle _title(Palette p, double size, {FontWeight weight = FontWeight.w600}) => TextStyle(
    fontSize: size,
    fontWeight: weight,
    color: p.text,
    height: 1.2,
    decoration: node.status == NodeStatus.dropped ? TextDecoration.lineThrough : null,
    decorationColor: p.muted,
  );

  Widget _card(Palette p, Color hue) {
    final big = node.kind == NodeKind.goal || node.kind == NodeKind.project;
    final dashed = flags.contingent && !flags.offPath;
    // A card made taller than its kind's size: the title wraps, then the
    // notes show under the meta line.
    final room = size.height - cardSize(node.kind).height;
    final hasNotes = node.notes.trim().isNotEmpty;
    final lineH = big ? 18.0 : 15.6;
    final titleLines = room < lineH ? 1 : (hasNotes ? 2 : (1 + room ~/ lineH).clamp(1, 8));
    final showNotes = hasNotes && room - (titleLines - 1) * lineH >= 22;
    final body = Container(
      decoration: BoxDecoration(
        color: p.surface,
        borderRadius: BorderRadius.circular(10),
        border: dashed ? null : Border.all(color: flags.openDecision ? p.warning : p.border),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: p.dark ? 0.35 : 0.05), blurRadius: 10, offset: const Offset(0, 3))],
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(left: 0, top: 0, bottom: 0, width: 3, child: ColoredBox(color: hue)),
          Positioned.fill(
            child: Padding(
              padding: EdgeInsets.fromLTRB(13, big ? 11 : 9, 11, 6),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    crossAxisAlignment: titleLines > 1 ? CrossAxisAlignment.start : CrossAxisAlignment.center,
                    children: [
                      _statusIcon(p, hue, big ? 16 : 14),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          node.title.isEmpty ? 'Untitled' : node.title,
                          maxLines: titleLines,
                          overflow: TextOverflow.ellipsis,
                          style: _title(p, big ? 15 : 13, weight: big ? FontWeight.w700 : FontWeight.w600),
                        ),
                      ),
                      if (node.priority > 0) _priority(p),
                    ],
                  ),
                  const SizedBox(height: 5),
                  _meta(p, hue),
                  if (showNotes) ...[
                    const SizedBox(height: 7),
                    Expanded(
                      child: Text(
                        node.notes.trim(),
                        overflow: TextOverflow.fade,
                        style: TextStyle(fontSize: 11.5, color: p.muted, height: 1.35),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
          if (flags.progress != null && flags.progress!.total > 0)
            Positioned(
              left: 3,
              right: 0,
              bottom: 0,
              height: 2.5,
              child: FractionallySizedBox(
                alignment: Alignment.centerLeft,
                widthFactor: flags.progress!.done / flags.progress!.total,
                child: ColoredBox(color: hue.withValues(alpha: 0.8)),
              ),
            ),
        ],
      ),
    );
    if (!dashed) return body;
    return CustomPaint(foregroundPainter: _DashedBorder(p.warning, 10), child: body);
  }

  Widget _statusIcon(Palette p, Color hue, double size) {
    if (node.status == NodeStatus.done) return Icon(Icons.check_circle_rounded, size: size, color: p.success);
    if (flags.blocked) return Icon(Icons.lock_outline_rounded, size: size, color: p.muted);
    if (node.status == NodeStatus.active) return Icon(Icons.play_circle_outline_rounded, size: size, color: hue);
    if (flags.openDecision) return Icon(Icons.help_outline_rounded, size: size, color: p.warning);
    if (node.isFromCalendar) return Icon(Icons.calendar_month_rounded, size: size, color: hue);
    return Icon(kindIcon(node.kind), size: size, color: hue);
  }

  Widget _priority(Palette p) => Padding(
    padding: const EdgeInsets.only(left: 6),
    child: Text('!' * node.priority,
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w800, color: node.priority == 3 ? p.danger : p.warning)),
  );

  /// One line under the title: kind, when, due, progress, state. Never wraps.
  Widget _meta(Palette p, Color hue) {
    final small = TextStyle(fontSize: 10.5, color: p.muted, fontWeight: FontWeight.w500, height: 1.1);
    final parts = <InlineSpan>[
      TextSpan(text: node.kind.label.toUpperCase(),
          style: small.copyWith(color: hue.withValues(alpha: 0.9), letterSpacing: 0.6, fontSize: 9.5, fontWeight: FontWeight.w700)),
      if (node.startAt != null) TextSpan(text: formatSpan(node.startAt!, node.endAt)),
      if (node.dueAt != null)
        TextSpan(text: 'due ${formatDay(node.dueAt!)}',
            style: flags.overdue ? small.copyWith(color: p.danger, fontWeight: FontWeight.w700) : null),
      if (flags.slipped) TextSpan(text: 'slipped', style: small.copyWith(color: p.warning, fontWeight: FontWeight.w700)),
      if (flags.progress != null && flags.progress!.total > 0) TextSpan(text: '${flags.progress!.done}/${flags.progress!.total}'),
      if (flags.offPath) TextSpan(text: 'off plan', style: small.copyWith(fontStyle: FontStyle.italic)),
    ];
    return Text.rich(
      TextSpan(style: small, children: [
        for (var i = 0; i < parts.length; i++) ...[if (i > 0) const TextSpan(text: '  ·  '), parts[i]],
      ]),
      maxLines: 1,
      softWrap: false,
      overflow: TextOverflow.ellipsis,
    );
  }

  /// A bar spanning the node's time. Its title is always inside it, clipped
  /// to the bar: a short bar shows what fits, a sliver shows only its colour.
  Widget _bar(Palette p, Color hue) {
    final w = size.width;
    final label = node.title.isEmpty ? 'Untitled' : node.title;
    final dashed = flags.contingent && !flags.offPath;
    final icon = node.status == NodeStatus.done || flags.blocked || node.isFromCalendar;
    final bar = Container(
      decoration: BoxDecoration(
        color: barFill(p, hue),
        borderRadius: BorderRadius.circular(w < 14 ? 2 : 7),
        border: dashed || w < 8 ? null : Border.all(color: hue.withValues(alpha: flags.overdue ? 0 : 0.45)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(left: 0, top: 0, bottom: 0, width: w < 6 ? w : 3, child: ColoredBox(color: hue)),
          if (w >= 22)
            Positioned(
              left: w < 40 ? 5 : 9,
              right: w < 40 ? 2 : 6,
              top: 5,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    if (icon && w >= 64) ...[_statusIcon(p, hue, 12), const SizedBox(width: 4)],
                    Expanded(
                      child: Text(label,
                          maxLines: 1,
                          softWrap: false,
                          overflow: w < 64 ? TextOverflow.fade : TextOverflow.ellipsis,
                          style: _title(p, 12)),
                    ),
                  ]),
                  if (w >= 72) ...[
                    const SizedBox(height: 2),
                    Text(
                      formatSpan(node.startAt!, node.endAt, withDay: false),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.clip,
                      style: TextStyle(fontSize: 10, color: p.muted, height: 1.1),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
    return dashed ? CustomPaint(foregroundPainter: _DashedBorder(p.warning, 7), child: bar) : bar;
  }

  /// A milestone: a pill starting at its moment, the diamond (on the moment)
  /// and its title inside. Crowded, it shrinks to the diamond.
  Widget _point(Palette p, Color hue) {
    final w = size.width;
    final dashed = flags.contingent && !flags.offPath;
    final pill = Container(
      decoration: BoxDecoration(
        color: Color.alphaBlend(hue.withValues(alpha: p.dark ? 0.16 : 0.1), p.surface),
        borderRadius: BorderRadius.circular(barHeight / 2),
        border: dashed ? null : Border.all(color: hue.withValues(alpha: flags.overdue ? 0 : 0.45)),
      ),
      clipBehavior: Clip.antiAlias,
      padding: const EdgeInsets.only(left: pointInset),
      child: Row(
        children: [
          SizedBox(
            width: 16,
            height: 16,
            child: Transform.rotate(
              angle: math.pi / 4,
              child: Container(
                margin: const EdgeInsets.all(2.5),
                decoration: BoxDecoration(
                  color: node.status == NodeStatus.done ? p.success : hue,
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
            ),
          ),
          if (w >= 40) ...[
            const SizedBox(width: 6),
            Expanded(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(node.title.isEmpty ? 'Untitled' : node.title,
                      maxLines: 1, softWrap: false, overflow: TextOverflow.ellipsis, style: _title(p, 12)),
                  if (w >= 80)
                    Text(formatTime(node.startAt!),
                        maxLines: 1, softWrap: false, overflow: TextOverflow.clip,
                        style: TextStyle(fontSize: 10, color: p.muted, height: 1.2)),
                ],
              ),
            ),
            const SizedBox(width: 12),
          ],
        ],
      ),
    );
    return dashed ? CustomPaint(foregroundPainter: _DashedBorder(p.warning, barHeight / 2), child: pill) : pill;
  }
}

class _DashedBorder extends CustomPainter {
  _DashedBorder(this.color, this.radius);
  final Color color;
  final double radius;

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()..addRRect(RRect.fromRectAndRadius(Offset.zero & size, Radius.circular(radius)).deflate(0.5));
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    for (final m in path.computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 9) {
        canvas.drawPath(m.extractPath(d, math.min(d + 5, m.length)), paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DashedBorder old) => old.color != color;
}
