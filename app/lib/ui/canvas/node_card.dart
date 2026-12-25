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
    this.reminds = false,
    this.progress,
    this.condition,
  });

  /// [reminds]: a push reminder is still to come (DECISIONS.md 11/12/26).
  /// [condition]: the precondition of the possible Rollouts it is in.
  factory NodeFlags.of(String id, PlanAnalysis a, {bool reminds = false, String? condition}) => NodeFlags(
    condition: condition,
    offPath: a.offPath.contains(id),
    contingent: a.contingent.contains(id),
    blocked: a.isBlocked(id),
    overdue: a.overdue.contains(id),
    slipped: a.slipped.contains(id),
    openDecision: a.openDecisions.contains(id),
    reminds: reminds,
    progress: a.progress[id],
  );

  final bool offPath, contingent, blocked, overdue, slipped, openDecision, reminds;
  final ({int done, int total})? progress;
  final String? condition;

  @override
  bool operator ==(Object other) =>
      other is NodeFlags &&
      other.offPath == offPath &&
      other.contingent == contingent &&
      other.blocked == blocked &&
      other.overdue == overdue &&
      other.slipped == slipped &&
      other.openDecision == openDecision &&
      other.reminds == reminds &&
      other.condition == condition &&
      other.progress == progress;

  @override
  int get hashCode => Object.hash(offPath, contingent, blocked, overdue, slipped, openDecision, reminds, progress, condition);
}

/// A node as drawn on a canvas: a card (Flow, or untimed on the timescale),
/// a bar spanning its time, or a milestone's diamond.
class NodeCard extends StatelessWidget {
  const NodeCard({super.key, required this.node, required this.flags, required this.shape, required this.size, this.schedule = false});

  final PlanNode node;
  final NodeFlags flags;
  final NodeShape shape;
  final Size size;

  /// On a timescale: coloured by calendar ([calendarColoured]); on Flow,
  /// by kind.
  final bool schedule;

  bool get _neutral => schedule && !calendarColoured(node);

  @override
  Widget build(BuildContext context) {
    final hue = schedule ? nodeHue(node) : workHue(node);
    final opacity = opacityOf(node, flags);
    final child = switch (shape) {
      NodeShape.point => _point(hue),
      NodeShape.bar => _bar(hue),
      NodeShape.card => _card(hue),
    };
    return SizedBox.fromSize(size: size, child: Opacity(opacity: opacity, child: child));
  }

  /// How faded a node is drawn: off plan, dropped, done.
  static double opacityOf(PlanNode node, NodeFlags flags) => flags.offPath
      ? 0.32
      : (node.status == NodeStatus.dropped ? 0.4 : (node.status.isClosed ? 0.62 : 1.0));

  /// A bar's (opaque) fill.
  static Color barFill(Color hue) => Color.alphaBlend(hue.withValues(alpha: 0.2), VaColors.panel);

  /// A timed node's fill on the schedule: its calendar's tint, else neutral.
  static Color scheduleFill(PlanNode n) => calendarColoured(n) ? barFill(nodeHue(n)) : VaColors.panel;

  TextStyle _title(double size, {FontWeight weight = FontWeight.w600}) => TextStyle(
    fontSize: size,
    fontWeight: weight,
    color: VaColors.text,
    height: 1.2,
    decoration: node.status == NodeStatus.dropped ? TextDecoration.lineThrough : null,
    decorationColor: VaColors.muted,
  );

  Widget _card(Color hue) {
    final big = node.kind == NodeKind.goal || node.kind == NodeKind.project;
    final dashed = flags.contingent && !flags.offPath;
    final dash = _dash(hue);
    // A card made taller than its kind's size: the title wraps, then the
    // notes show under the meta line.
    final room = size.height - cardSize(node.kind).height;
    final hasNotes = node.notes.trim().isNotEmpty;
    final lineH = big ? 18.0 : 15.6;
    final titleLines = room < lineH ? 1 : (hasNotes ? 2 : (1 + room ~/ lineH).clamp(1, 8));
    final showNotes = hasNotes && room - (titleLines - 1) * lineH >= 22;
    final body = Container(
      decoration: BoxDecoration(
        color: VaColors.panel,
        borderRadius: BorderRadius.circular(10),
        border: dashed ? null : Border.all(color: flags.openDecision ? VaColors.warning : VaColors.border),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.35), blurRadius: 10, offset: const Offset(0, 3))],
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
                      _statusIcon(hue, big ? 16 : 14),
                      const SizedBox(width: 7),
                      Expanded(
                        child: Text(
                          node.title.isEmpty ? 'Untitled' : node.title,
                          maxLines: titleLines,
                          overflow: TextOverflow.ellipsis,
                          style: _title(big ? 15 : 13, weight: big ? FontWeight.w700 : FontWeight.w600),
                        ),
                      ),
                      if (flags.reminds) _bell(hue),
                      if (node.priority > 0) _priority(),
                    ],
                  ),
                  const SizedBox(height: 5),
                  _meta(hue),
                  if (showNotes) ...[
                    const SizedBox(height: 7),
                    Expanded(
                      child: Text(
                        node.notes.trim(),
                        overflow: TextOverflow.fade,
                        style: TextStyle(fontSize: 12, color: VaColors.muted, height: 1.35),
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
    return CustomPaint(foregroundPainter: _DashedBorder(dash, 10), child: body);
  }

  /// Only possible in a Rollout: dashed in its own colour; behind a pending
  /// branch: in the warning colour.
  Color _dash(Color hue) => flags.condition != null ? hue : VaColors.warning;

  Widget _statusIcon(Color hue, double size) {
    if (node.status == NodeStatus.done) return Icon(Icons.check_circle_rounded, size: size, color: VaColors.success);
    if (flags.blocked) return Icon(Icons.lock_outline_rounded, size: size, color: VaColors.muted);
    if (node.status == NodeStatus.active && !node.isAgentWork) return Icon(Icons.play_circle_outline_rounded, size: size, color: hue);
    if (flags.openDecision) return Icon(Icons.help_outline_rounded, size: size, color: VaColors.warning);
    if (node.isCalendarEvent) return Icon(Icons.calendar_month_rounded, size: size, color: hue);
    return Icon(workIcon(node), key: node.isAgentWork ? const ValueKey('agent-work') : null, size: size, color: hue);
  }

  /// A push reminder is still to come.
  Widget _bell(Color hue) => Padding(
    padding: const EdgeInsets.only(left: 4),
    child: Icon(Icons.notifications_active_outlined, key: const ValueKey('node-bell'), size: 12, color: hue.withValues(alpha: 0.9)),
  );

  Widget _priority() => Padding(
    padding: const EdgeInsets.only(left: 6),
    child: Text('!' * node.priority,
        style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700, color: node.priority == 3 ? VaColors.danger : VaColors.warning)),
  );

  /// One line under the title: kind, when, due, progress, state. Never wraps.
  Widget _meta(Color hue) {
    final small = TextStyle(fontSize: 12, color: VaColors.muted, fontWeight: FontWeight.w500, height: 1.1);
    final parts = <InlineSpan>[
      TextSpan(text: node.label.toUpperCase(),
          style: small.copyWith(color: hue.withValues(alpha: 0.9), letterSpacing: 0.6, fontSize: 12, fontWeight: FontWeight.w700)),
      if (node.isAgentWork && node.status == NodeStatus.active) const TextSpan(text: 'under way'),
      if (node.outcome case final o? when o.result != OutcomeResult.done) TextSpan(text: o.result.label.toLowerCase(), style: small.copyWith(color: VaColors.warning, fontWeight: FontWeight.w700)),
      if (node.startAt != null) TextSpan(text: formatSpan(node.startAt!, node.endAt)),
      if (node.dueAt != null)
        TextSpan(text: 'due ${formatDay(node.dueAt!)}',
            style: flags.overdue ? small.copyWith(color: VaColors.danger, fontWeight: FontWeight.w700) : null),
      if (flags.slipped) TextSpan(text: 'slipped', style: small.copyWith(color: VaColors.warning, fontWeight: FontWeight.w700)),
      if (flags.progress != null && flags.progress!.total > 0) TextSpan(text: '${flags.progress!.done}/${flags.progress!.total}'),
      if (flags.condition != null) TextSpan(text: 'if ${flags.condition}', style: small.copyWith(color: hue, fontWeight: FontWeight.w600)),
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
  Widget _bar(Color hue) {
    final w = size.width;
    final label = node.title.isEmpty ? 'Untitled' : node.title;
    final dashed = flags.contingent && !flags.offPath;
    // Three lines on the horizontal timescale's 40 px: set close.
    final condition = flags.condition == null ? null : 'if ${flags.condition}';
    final three = condition != null && w >= 72 && size.height >= 38;
    final tight = three && size.height < 52;
    final icon = node.status == NodeStatus.done || flags.blocked || node.isCalendarEvent || _neutral;
    final bar = Container(
      decoration: BoxDecoration(
        color: _neutral ? VaColors.panel : barFill(hue),
        borderRadius: BorderRadius.circular(w < 14 ? 2 : 7),
        border: dashed || w < 8 ? null : Border.all(color: hue.withValues(alpha: flags.overdue ? 0 : (_neutral ? 0.8 : 0.45))),
      ),
      clipBehavior: Clip.antiAlias,
      child: Stack(
        children: [
          Positioned(left: 0, top: 0, bottom: 0, width: w < 6 ? w : 3, child: ColoredBox(color: hue)),
          if (w >= 22)
            Positioned(
              left: w < 40 ? 5 : 9,
              right: w < 40 ? 2 : 6,
              // A short bar (the vertical timescale) centres its one line.
              top: size.height < 30 ? math.max(0, (size.height - 15) / 2) : tight ? 0 : 5,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(children: [
                    if (icon && w >= 64) ...[_statusIcon(hue, 12), const SizedBox(width: 4)],
                    Expanded(
                      child: Text(label,
                          maxLines: 1,
                          softWrap: false,
                          overflow: w < 64 ? TextOverflow.fade : TextOverflow.ellipsis,
                          style: tight ? _title(12).copyWith(height: 1.05) : _title(12)),
                    ),
                    // Too low for a line of its own: beside the title.
                    if (condition != null && !three && w >= 160)
                      Flexible(child: Text('  $condition', maxLines: 1, softWrap: false, overflow: TextOverflow.ellipsis, style: _conditionStyle(hue))),
                    if (flags.reminds && w >= 64) _bell(hue),
                  ]),
                  if (w >= 72 && size.height >= 36) ...[
                    if (!tight) const SizedBox(height: 2),
                    Text(
                      formatSpan(node.startAt!, node.endAt, withDay: false),
                      maxLines: 1,
                      softWrap: false,
                      overflow: TextOverflow.clip,
                      style: TextStyle(fontSize: 12, color: VaColors.muted, height: tight ? 1 : 1.1),
                    ),
                    if (three)
                      Text(condition, maxLines: tight ? 1 : (size.height >= 70 ? 2 : 1), overflow: TextOverflow.ellipsis,
                          style: _conditionStyle(hue).copyWith(height: tight ? 1 : 1.15)),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
    return dashed ? CustomPaint(foregroundPainter: _DashedBorder(_dash(hue), w < 14 ? 2 : 7), child: bar) : bar;
  }

  TextStyle _conditionStyle(Color hue) => TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: Color.lerp(hue, VaColors.text, 0.35));

  /// A milestone: a pill starting at its moment, the diamond (on the moment)
  /// and its title inside. Crowded, it shrinks to the diamond.
  Widget _point(Color hue) {
    final w = size.width;
    final dashed = flags.contingent && !flags.offPath;
    final pill = Container(
      decoration: BoxDecoration(
        color: _neutral ? VaColors.panel : Color.alphaBlend(hue.withValues(alpha: 0.16), VaColors.panel),
        borderRadius: BorderRadius.circular(barHeight / 2),
        border: dashed ? null : Border.all(color: hue.withValues(alpha: flags.overdue ? 0 : (_neutral ? 0.8 : 0.45))),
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
                  color: node.status == NodeStatus.done ? VaColors.success : hue,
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
                      maxLines: 1, softWrap: false, overflow: TextOverflow.ellipsis, style: _title(12)),
                  if (w >= 80 && size.height >= 34)
                    Text(flags.condition == null ? formatTime(node.startAt!) : '${formatTime(node.startAt!)} · if ${flags.condition}',
                        maxLines: 1, softWrap: false, overflow: TextOverflow.clip,
                        style: TextStyle(fontSize: 12, color: VaColors.muted, height: 1.2)),
                ],
              ),
            ),
            const SizedBox(width: 12),
          ],
        ],
      ),
    );
    return dashed ? CustomPaint(foregroundPainter: _DashedBorder(_dash(hue), barHeight / 2), child: pill) : pill;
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
