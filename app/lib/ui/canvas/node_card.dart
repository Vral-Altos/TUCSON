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
    final closed = node.status.isClosed;
    final opacity = flags.offPath ? 0.32 : (node.status == NodeStatus.dropped ? 0.4 : (closed ? 0.62 : 1.0));
    final child = switch (shape) {
      NodeShape.point => _point(p, hue),
      NodeShape.bar => _bar(p, hue),
      NodeShape.card => _card(p, hue),
    };
    return SizedBox.fromSize(size: size, child: Opacity(opacity: opacity, child: child));
  }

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
          Padding(
            padding: EdgeInsets.fromLTRB(13, big ? 11 : 9, 11, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    _statusIcon(p, hue, big ? 16 : 14),
                    const SizedBox(width: 7),
                    Expanded(
                      child: Text(
                        node.title.isEmpty ? 'Untitled' : node.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: _title(p, big ? 15 : 13, weight: big ? FontWeight.w700 : FontWeight.w600),
                      ),
                    ),
                    if (node.priority > 0) _priority(p),
                  ],
                ),
                const SizedBox(height: 5),
                _meta(p, hue),
              ],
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

  Widget _bar(Palette p, Color hue) {
    final w = size.width;
    final label = node.title.isEmpty ? 'Untitled' : node.title;
    final narrow = w < 90;
    final dashed = flags.contingent && !flags.offPath;
    final bar = Container(
      decoration: BoxDecoration(
        color: Color.alphaBlend(hue.withValues(alpha: p.dark ? 0.2 : 0.13), p.surface),
        borderRadius: BorderRadius.circular(7),
        border: dashed ? null : Border.all(color: hue.withValues(alpha: flags.overdue ? 0 : 0.45)),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(left: 0, top: 0, bottom: 0, width: 3, child: ColoredBox(color: hue)),
          if (!narrow)
            Padding(
              padding: const EdgeInsets.fromLTRB(9, 5, 6, 0),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    if (node.status == NodeStatus.done || flags.blocked || node.isFromCalendar) ...[
                      _statusIcon(p, hue, 12),
                      const SizedBox(width: 4),
                    ],
                    Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: _title(p, 12))),
                  ]),
                  const SizedBox(height: 2),
                  Text(
                    formatSpan(node.startAt!, node.endAt, withDay: false),
                    maxLines: 1,
                    overflow: TextOverflow.clip,
                    style: TextStyle(fontSize: 10, color: p.muted, height: 1.1),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
    return Stack(
      clipBehavior: Clip.none,
      children: [
        Positioned.fill(child: dashed ? CustomPaint(foregroundPainter: _DashedBorder(p.warning, 7), child: bar) : bar),
        // Too narrow for its title: the title sits to its right.
        if (narrow && w > 4)
          Positioned(
            left: w + 6,
            top: 0,
            bottom: 0,
            width: 220,
            child: Align(
              alignment: Alignment.centerLeft,
              child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: _title(p, 12, weight: FontWeight.w500)),
            ),
          ),
      ],
    );
  }

  Widget _point(Palette p, Color hue) => Row(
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
              border: Border.all(color: p.surface, width: 1.5),
            ),
          ),
        ),
      ),
      const SizedBox(width: 6),
      Expanded(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(node.title.isEmpty ? 'Untitled' : node.title, maxLines: 1, overflow: TextOverflow.ellipsis, style: _title(p, 12)),
            Text(formatTime(node.startAt!), style: TextStyle(fontSize: 10, color: p.muted, height: 1.2)),
          ],
        ),
      ),
    ],
  );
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
