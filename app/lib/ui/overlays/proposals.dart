import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/providers.dart';
import '../../data/proposals.dart';
import '../actions.dart';
import '../canvas/proposal_layer.dart';
import '../format.dart';
import '../theme.dart';
import 'floating.dart';

/// What TUCSON wants to change, to answer: Allow, Reject or Advise, for the
/// whole or part by part (the canvas draws it). Left alone, it goes through
/// two minutes after he leaves. On a phone it starts as one line.
class ProposalCard extends ConsumerStatefulWidget {
  const ProposalCard({super.key, required this.onShow, this.compact = false, this.width = 430, this.maxHeight = 380});

  /// Shows a part on the timescale.
  final void Function(ProposalItem) onShow;
  final bool compact;
  final double width, maxHeight;

  @override
  ConsumerState<ProposalCard> createState() => _ProposalCardState();
}

class _ProposalCardState extends ConsumerState<ProposalCard> {
  final _advice = TextEditingController();
  late bool _open = !widget.compact;
  bool _advising = false, _busy = false;

  @override
  void dispose() {
    _advice.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function(ProposalRepository r) f) async {
    final repo = ref.read(proposalRepositoryProvider);
    if (repo == null || _busy) return;
    setState(() => _busy = true);
    await answerProposal(context, () => f(repo));
    if (mounted) setState(() => _busy = false);
  }

  /// His words go to TUCSON with the proposal, which is held meanwhile.
  Future<void> _advise(Proposal p) async {
    final text = _advice.text.trim();
    if (text.isEmpty) return;
    final repo = ref.read(proposalRepositoryProvider)!;
    setState(() => _busy = true);
    final ok = await answerProposal(context, () => repo.advise(p.id, text));
    if (ok && mounted) {
      await askTucson(context, ref, title: 'Proposal: ${p.summary}', text: '$text\n\n'
          'This is about your proposal ${p.id} ("${p.summary}"), which is held:\n'
          '${[for (final i in p.items) '- ${i.title}: ${describeItem(i).replaceAll('\n', '; ')}'].join('\n')}\n'
          'Send the better one with calendar_propose (revises: "${p.id}").', sent: 'Sent to TUCSON: a new proposal follows.');
    }
    if (!mounted) return;
    setState(() {
      _busy = _advising = false;
      if (ok) _advice.clear();
    });
  }

  @override
  Widget build(BuildContext context) {
    final p = ref.watch(shownProposalProvider);
    if (p == null) return const SizedBox.shrink();
    final open = ref.watch(openProposalsProvider);
    final at = open.indexWhere((x) => x.id == p.id);
    final several = p.items.length > 1;
    final left = p.items.length - p.skip.length;
    final buttons = !p.waiting
        ? Padding(padding: const EdgeInsets.symmetric(vertical: 10), child: Text('Applying…', style: TextStyle(fontSize: 13, color: VaColors.muted)))
        : Row(children: [
      FilledButton(
        key: const ValueKey('proposal-allow'),
        style: FilledButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 14)),
        onPressed: _busy ? null : () => _run((r) => r.allow(p.id)),
        child: Text(p.skip.isEmpty ? 'Allow' : 'Allow $left'),
      ),
      const SizedBox(width: 6),
      TextButton(key: const ValueKey('proposal-reject'), onPressed: _busy ? null : () => _run((r) => r.reject(p.id)), child: const Text('Reject')),
      TextButton(
        key: const ValueKey('proposal-advise'),
        onPressed: _busy ? null : () => setState(() {
          _advising = !_advising;
          _open = true;
        }),
        child: const Text('Advise'),
      ),
    ]);
    return Container(
      key: const ValueKey('proposal-card'),
      width: widget.width,
      constraints: BoxConstraints(maxHeight: widget.maxHeight),
      decoration: vaOverlayDecoration(radius: 14),
      child: Material(
        type: MaterialType.transparency,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          PanelDragArea(
            child: InkWell(
              key: const ValueKey('proposal-header'),
              onTap: widget.compact ? () => setState(() => _open = !_open) : null,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 10, 8, 4),
                child: Row(children: [
                  Icon(Icons.auto_awesome_rounded, size: 16, color: VaColors.accentText),
                  const SizedBox(width: 8),
                  Expanded(child: Text(p.summary, maxLines: 2, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: VaColors.text))),
                  if (open.length > 1)
                    TextButton(
                      key: const ValueKey('proposal-next'),
                      onPressed: () => ref.read(shownProposalIdProvider.notifier).show(open[(at + 1) % open.length].id),
                      child: Text('${at + 1} of ${open.length}', style: const TextStyle(fontSize: 12)),
                    ),
                  if (widget.compact) Icon(_open ? Icons.expand_more_rounded : Icons.expand_less_rounded, size: 18, color: VaColors.muted),
                ]),
              ),
            ),
          ),
          if (_open)
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(12, 0, 8, 4),
                child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                  if (p.reason.isNotEmpty) Text(p.reason, style: TextStyle(fontSize: 12.5, color: VaColors.muted)),
                  const SizedBox(height: 4),
                  for (final i in p.items)
                    InkWell(
                      key: ValueKey('proposal-item-${i.index}'),
                      borderRadius: BorderRadius.circular(6),
                      onTap: i.start == null && i.wasStart == null ? null : () => widget.onShow(i),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Padding(
                            padding: const EdgeInsets.only(top: 1),
                            child: Icon(i.deletes ? Icons.remove_rounded : i.creates ? Icons.add_rounded : Icons.arrow_forward_rounded, size: 15, color: i.deletes ? VaColors.danger : VaColors.accentText),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                              Text(i.title, style: TextStyle(fontSize: 13, color: p.skip.contains(i.index) ? VaColors.faint : VaColors.text,
                                  decoration: p.skip.contains(i.index) ? TextDecoration.lineThrough : null)),
                              Text(describeItem(i), style: TextStyle(fontSize: 12, color: VaColors.muted)),
                            ]),
                          ),
                          if (several && p.waiting) ItemAnswer(proposal: p, item: i),
                        ]),
                      ),
                    ),
                  if (p.manual.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text('Only you can allow this: ${p.manual.join('; ')}.', style: TextStyle(fontSize: 12, color: VaColors.warning)),
                    )
                  else if (p.waiting)
                    Padding(
                      padding: const EdgeInsets.only(top: 4),
                      child: Text('Goes through by itself two minutes after you leave.', style: TextStyle(fontSize: 12, color: VaColors.faint)),
                    ),
                ]),
              ),
            ),
          if (_open && _advising && p.waiting)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: TextField(
                key: const ValueKey('proposal-advice'),
                controller: _advice,
                autofocus: true,
                minLines: 1,
                maxLines: 4,
                style: TextStyle(fontSize: 13, color: VaColors.text),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'What should it be instead?',
                  suffixIcon: IconButton(key: const ValueKey('proposal-advice-send'), tooltip: 'Send to TUCSON', icon: const Icon(Icons.send_rounded, size: 17), onPressed: _busy ? null : () => _advise(p)),
                ),
                onSubmitted: (_) => _advise(p),
              ),
            ),
          Padding(padding: const EdgeInsets.fromLTRB(12, 2, 8, 10), child: buttons),
        ]),
      ),
    );
  }
}

/// What TUCSON did while his app was closed, once, with Revert; and what
/// could not be done.
class AwayCard extends ConsumerWidget {
  const AwayCard({super.key, this.width = 430, this.maxHeight = 340});
  final double width, maxHeight;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final news = ref.watch(awayProvider);
    if (news.isEmpty) return const SizedBox.shrink();
    final now = ref.watch(nowProvider);
    final repo = ref.read(proposalRepositoryProvider);
    return Container(
      key: const ValueKey('away-card'),
      width: width,
      constraints: BoxConstraints(maxHeight: maxHeight),
      decoration: vaOverlayDecoration(radius: 14),
      child: Material(
        type: MaterialType.transparency,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          PanelDragArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 8, 2),
              child: Row(children: [
                Icon(Icons.auto_awesome_rounded, size: 16, color: VaColors.accentText),
                const SizedBox(width: 8),
                Expanded(child: Text('While you were away', style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, color: VaColors.text))),
                TextButton(key: const ValueKey('away-ok'), onPressed: () => answerProposal(context, () => repo!.markSeen([for (final p in news) p.id])), child: const Text('OK')),
              ]),
            ),
          ),
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(12, 0, 8, 10),
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                for (final p in news)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 5),
                    child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${p.summary} · ${formatAgo((p.appliedAt ?? p.createdAt).toLocal(), now: now)}', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: VaColors.text)),
                          for (final i in p.items.where((i) => !p.skip.contains(i.index)).take(5))
                            Text('${i.title}: ${describeItem(i).split('\n').first}', style: TextStyle(fontSize: 12, color: VaColors.muted)),
                          if (p.items.length - p.skip.length > 5) Text('and ${p.items.length - p.skip.length - 5} more', style: TextStyle(fontSize: 12, color: VaColors.muted)),
                          if (p.error != null) Text('Not ${p.status == 'committed' ? 'reverted' : 'applied'}: ${p.error}', style: TextStyle(fontSize: 12, color: VaColors.danger)),
                        ]),
                      ),
                      if (p.status == 'reverted' || p.revertAsked)
                        Padding(
                          padding: const EdgeInsets.fromLTRB(8, 6, 8, 0),
                          child: Text(p.status == 'reverted' ? 'Reverted' : 'Reverting…', style: TextStyle(fontSize: 12, color: VaColors.muted)),
                        )
                      else if (p.status == 'committed')
                        TextButton(key: ValueKey('away-revert-${p.id}'), onPressed: () => answerProposal(context, () => repo!.revert(p.id)), child: const Text('Revert')),
                    ]),
                  ),
              ]),
            ),
          ),
        ]),
      ),
    );
  }
}
