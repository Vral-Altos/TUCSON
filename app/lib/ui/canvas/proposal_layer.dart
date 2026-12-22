import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/proposals.dart';
import '../format.dart';
import '../theme.dart';
import 'layout.dart';
import 'view.dart';

/// Where a [ProposalItem] is drawn, in the canvas's world coordinates: the
/// card it changes, and where it would be.
typedef ProposalMark = ({ProposalItem item, Rect? from, Rect? to});

/// Places every part of [p]: a move keeps its card's lane; what is new takes
/// a lane free of cards and of the other parts.
List<ProposalMark> placeProposal(Proposal p, PlanData data, CanvasLayout layout, CanvasView view) {
  final out = <ProposalMark>[];
  final taken = [for (final b in layout.boxes.values) b.rect];
  for (final i in p.items) {
    if (p.skip.contains(i.index)) continue;
    final from = layout.boxes[i.nodeIn(data)?.id]?.rect;
    Rect? to;
    if (!i.deletes && i.start != null && (i.creates || i.moves || from == null)) {
      final a = view.timePos(i.start!), b = view.timePos(i.end ?? i.start!.add(const Duration(minutes: 30)));
      if (view.vertical) {
        final r = verticalRegions(view.size.width);
        final long = i.end != null && i.end!.difference(i.start!) >= const Duration(hours: 24);
        final (left, right) = long ? (r.longLeft, r.longRight) : from != null ? (from.left, from.right) : ((r.shortLeft + r.shortRight) / 2, r.shortRight);
        to = Rect.fromLTRB(left, a, right, math.max(b, a + verticalMinHeight));
      } else {
        var y = from?.top ?? math.max(0.0, view.toWorld(const Offset(0, RulerHeight.value)).dy / laneHeight).ceilToDouble() * laneHeight;
        Rect at(double y) => Rect.fromLTRB(a, y, math.max(b, a + 6), y + barHeight);
        for (var n = 0; from == null && n < 200 && taken.any((t) => t.overlaps(at(y))); n++) {
          y += laneHeight;
        }
        to = at(y);
      }
      taken.add(to);
    }
    if (from != null || to != null) out.add((item: i, from: from, to: to));
  }
  return out;
}

/// The shown proposal on the timescale: dashed ghosts where things would go,
/// an arrow from where they are, a strike through what would go; ✓ and ✕ on
/// each.
class ProposalLayer extends ConsumerWidget {
  const ProposalLayer({super.key, required this.view, required this.layout, required this.data});
  final CanvasView view;
  final ValueNotifier<CanvasLayout> layout;
  final PlanData data;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final p = ref.watch(shownProposalProvider);
    if (p == null) return const SizedBox.shrink();
    final inset = view.vertical ? const EdgeInsets.only(left: VaTimeAxis.gutterWidth) : const EdgeInsets.only(top: RulerHeight.value);
    return Padding(
      padding: inset,
      child: ClipRect(
        child: ListenableBuilder(
          listenable: Listenable.merge([view, layout]),
          builder: (context, _) {
            final marks = placeProposal(p, data, layout.value, view);
            final shift = Offset(-inset.left, -inset.top);
            Rect screen(Rect r) => view.rectToScreen(r).shift(shift);
            final window = (Offset.zero & view.size).inflate(40);
            return Stack(clipBehavior: Clip.none, children: [
              Positioned.fill(
                child: IgnorePointer(child: CustomPaint(painter: _MarksPainter([for (final m in marks) (item: m.item, from: m.from == null ? null : screen(m.from!), to: m.to == null ? null : screen(m.to!))]))),
              ),
              for (final m in marks)
                if (screen(m.to ?? m.from!) case final r when window.overlaps(r))
                  Positioned.fromRect(rect: r, child: _Ghost(proposal: p, item: m.item, size: r.size)),
            ]);
          },
        ),
      ),
    );
  }
}

class _Ghost extends ConsumerWidget {
  const _Ghost({required this.proposal, required this.item, required this.size});
  final Proposal proposal;
  final ProposalItem item;
  final Size size;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final allowed = proposal.allow.contains(item.index) || !proposal.waiting;
    final roomy = size.width >= 110 && size.height >= 34;
    final label = IgnorePointer(
      child: item.deletes || size.width < 24
          ? const SizedBox.expand()
          : Padding(
              padding: const EdgeInsets.fromLTRB(8, 2, 4, 2),
              child: Column(mainAxisAlignment: size.height > 60 ? MainAxisAlignment.start : MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.start, children: [
                Flexible(child: Text(item.title, maxLines: 1, overflow: TextOverflow.clip, softWrap: false, style: TextStyle(fontSize: 12.5, height: 1.25, fontWeight: FontWeight.w700, color: VaColors.text))),
                if (size.height >= 34)
                  Flexible(
                    child: Text([formatTime(item.start!), if (item.why.isNotEmpty) item.why].join(' · '),
                        maxLines: 1, overflow: TextOverflow.clip, softWrap: false, style: TextStyle(fontSize: 12, height: 1.25, color: VaColors.accentText)),
                  ),
              ]),
            ),
    );
    return Tooltip(
      message: describeItem(item),
      waitDuration: const Duration(milliseconds: 300),
      child: Row(crossAxisAlignment: size.height > 60 ? CrossAxisAlignment.start : CrossAxisAlignment.center, children: [
        Expanded(child: label),
        if (roomy && proposal.waiting && proposal.items.length > 1) ItemAnswer(proposal: proposal, item: item) else if (allowed && roomy) Padding(padding: const EdgeInsets.only(right: 6), child: Icon(Icons.check_rounded, size: 14, color: VaColors.accentText)),
      ]),
    );
  }
}

/// ✓ and ✕ for one part of a proposal.
class ItemAnswer extends ConsumerWidget {
  const ItemAnswer({super.key, required this.proposal, required this.item});
  final Proposal proposal;
  final ProposalItem item;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final allowed = proposal.allow.contains(item.index), skipped = proposal.skip.contains(item.index);
    Widget button(String what, IconData icon, bool on, bool allow) => InkWell(
      key: ValueKey('proposal-$what-${item.index}'),
      borderRadius: BorderRadius.circular(5),
      onTap: on ? null : () => answerProposal(context, () => ref.read(proposalRepositoryProvider)!.answerItem(proposal.id, item.index, allowed: allow)),
      child: Tooltip(
        message: allow ? 'Allow this one' : 'Reject this one',
        child: Padding(padding: const EdgeInsets.all(4), child: Icon(icon, size: 16, color: on ? (allow ? VaColors.accentText : VaColors.danger) : VaColors.muted)),
      ),
    );
    return Material(
      type: MaterialType.transparency,
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        button('allow', Icons.check_rounded, allowed, true),
        button('reject', Icons.close_rounded, skipped, false),
      ]),
    );
  }
}

/// Runs an answer; says so when it came too late or was not saved.
Future<bool> answerProposal(BuildContext context, Future<void> Function() run) async {
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await run();
    return true;
  } catch (e) {
    messenger?.showSnackBar(SnackBar(content: Text(e is ProposalSettled ? '$e' : 'Not saved: $e')));
    return false;
  }
}

/// One line: what happens to it, when, and why.
String describeItem(ProposalItem i) {
  String span(DateTime? a, DateTime? b) => a == null ? 'no time' : formatSpan(a, b);
  final what = i.deletes
      ? 'Removed${i.wasStart == null ? '' : ' (${span(i.wasStart, i.wasEnd)})'}'
      : i.creates
      ? 'New${i.start == null ? '' : ': ${span(i.start, i.end)}'}'
      : i.moves
      ? '${span(i.wasStart, i.wasEnd)} → ${span(i.start, i.end)}'
      : i.what.isEmpty ? 'Changed' : i.what;
  return [what, if (i.why.isNotEmpty) i.why].join('\n');
}

class _MarksPainter extends CustomPainter {
  _MarksPainter(this.marks);
  final List<ProposalMark> marks;

  @override
  void paint(Canvas canvas, Size size) {
    final accent = VaColors.accentText;
    for (final (:item, :from, :to) in marks) {
      if (item.deletes && from != null) {
        final r = RRect.fromRectAndRadius(from, const Radius.circular(7));
        canvas.drawRRect(r, Paint()..color = VaColors.danger.withValues(alpha: 0.18));
        canvas.drawRRect(r, Paint()..color = VaColors.danger..style = PaintingStyle.stroke..strokeWidth = 1.4);
        canvas.drawLine(from.centerLeft, from.centerRight, Paint()..color = VaColors.danger..strokeWidth = 2);
        continue;
      }
      if (to == null) {
        if (from != null) _dashed(canvas, from.inflate(2), accent); // changed in place
        continue;
      }
      if (from != null) {
        // Where it is now, faded; an arrow to where it goes.
        canvas.drawRRect(RRect.fromRectAndRadius(from, const Radius.circular(7)), Paint()..color = VaColors.canvas.withValues(alpha: 0.6));
        final a = from.center, b = to.center;
        if ((b - a).distance > 30 && !to.contains(a)) _arrow(canvas, a, b, to, accent);
      }
      canvas.drawRRect(RRect.fromRectAndRadius(to, const Radius.circular(7)), Paint()..color = Color.alphaBlend(accent.withValues(alpha: 0.16), VaColors.panel.withValues(alpha: 0.92)));
      _dashed(canvas, to, accent);
    }
  }

  void _dashed(Canvas canvas, Rect r, Color c) {
    final paint = Paint()..color = c..style = PaintingStyle.stroke..strokeWidth = 1.6;
    for (final m in (Path()..addRRect(RRect.fromRectAndRadius(r.deflate(0.8), const Radius.circular(7)))).computeMetrics()) {
      for (var d = 0.0; d < m.length; d += 9) {
        canvas.drawPath(m.extractPath(d, math.min(d + 5, m.length)), paint);
      }
    }
  }

  void _arrow(Canvas canvas, Offset a, Offset b, Rect to, Color c) {
    final paint = Paint()..color = c..strokeWidth = 1.6..style = PaintingStyle.stroke..strokeCap = StrokeCap.round;
    // Ends at the ghost's edge.
    final d = b - a;
    final t = math.min(d.dx == 0 ? 1.0 : (to.width / 2) / d.dx.abs(), d.dy == 0 ? 1.0 : (to.height / 2) / d.dy.abs());
    final tip = b - d * math.min(t, 1);
    canvas.drawLine(a, tip, paint);
    final angle = d.direction;
    for (final s in const [2.6, -2.6]) {
      canvas.drawLine(tip, tip + Offset.fromDirection(angle + s, 8), paint);
    }
  }

  @override
  bool shouldRepaint(_MarksPainter old) => true;
}
