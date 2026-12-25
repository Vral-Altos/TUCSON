import 'dart:async';

import 'package:chat_mesh/chat_mesh.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/platform/browser.dart';
import '../../data/providers.dart';
import '../app.dart';
import '../format.dart';
import '../theme.dart';
import 'floating.dart';

/// [chatThreadProvider] value for "a new conversation on the next message".
const newChat = '';

/// Where TUCSON's conversations live in Genie's tree.
const tucsonFolder = 'area/mission-control';
const _genieUrl = 'https://genie.vraltos.dev/';

/// The context TUCSON gets with each message: where the operator is.
const tucsonContextMarker = '\n\n— TUCSON app context: ';

/// Chat with TUCSON beside the canvas: the standard VA chat (chat_mesh) in a
/// panel. Conversations are Genie's (Mission Control folder, same mailbox),
/// so TUCSON answers from the Mac or the cloud and edits the plan as it goes;
/// the canvas shows its edits live. Each message carries where the operator
/// is (canvas, selection) unless they leave it out.
class ChatPanel extends ConsumerStatefulWidget {
  const ChatPanel({super.key, required this.canvas, required this.onClose, this.width = 400, this.height});
  final PlanCanvas canvas;

  /// Null: a floating panel's.
  final double? height;
  final VoidCallback onClose;
  final double width;

  @override
  ConsumerState<ChatPanel> createState() => ChatPanelState();
}

class ChatPanelState extends ConsumerState<ChatPanel> {
  bool _withContext = true;
  final _composer = GlobalKey<ComposerState>();

  /// Puts the cursor in the message box.
  void focusInput() => _composer.currentState?.focus();

  @override
  void initState() {
    super.initState();
    // The canvas holds the focus when the panel opens (autofocus would not
    // take it from there): hand it to the message box.
    WidgetsBinding.instance.addPostFrameCallback((_) => focusInput());
  }

  /// The conversation shown: the chosen one, else the most recent open one.
  ChatThread? _thread(List<ChatThread> threads) {
    final chosen = ref.watch(chatThreadProvider);
    if (chosen == newChat) return null;
    if (chosen != null) return threads.where((t) => t.id == chosen).firstOrNull ?? ChatThread(id: chosen, agent: 'tucson', title: '', folder: tucsonFolder);
    return threads.where((t) => !t.closed && !t.archived).firstOrNull;
  }

  /// Where the operator is, for TUCSON: the canvas and the selection.
  String contextLine() {
    final data = ref.read(planProvider);
    final sel = ref.read(selectionProvider).nodes.where(data.nodes.containsKey).toList();
    final c = widget.canvas;
    final parts = ['canvas "${c.name}" (${c.kind.name}, id ${c.id})'];
    if (sel.isNotEmpty) {
      final shown = sel.take(12).map((id) {
        final n = data.nodes[id]!;
        return '${n.label} "${n.title}" (id $id)';
      });
      parts.add('selected: ${shown.join(', ')}${sel.length > 12 ? ' and ${sel.length - 12} more' : ''}');
    }
    return parts.join('; ');
  }

  String _withContextLine(String text) => _withContext ? '$text$tucsonContextMarker${contextLine()}' : text;

  @override
  Widget build(BuildContext context) {
    final threads = ref.watch(tucsonThreadsProvider).value ?? const <ChatThread>[];
    final thread = _thread(threads);
    final selected = ref.watch(selectionProvider).nodes.length;
    final height = MediaQuery.sizeOf(context).height;
    final where = selected == 0 ? widget.canvas.name : '${widget.canvas.name} · $selected selected';
    final chip = Tooltip(
      message: _withContext
          ? 'TUCSON is told which canvas you are on and what is selected. Click to leave it out.'
          : 'Click to tell TUCSON which canvas you are on and what is selected.',
      child: InkWell(
        borderRadius: BorderRadius.circular(VaRadius.sm),
        onTap: () => setState(() => _withContext = !_withContext),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            Icon(_withContext ? Icons.my_location_rounded : Icons.location_disabled_rounded,
                size: 14, color: _withContext ? VaColors.accentText : VaColors.faint),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                _withContext ? where : 'No context',
                overflow: TextOverflow.ellipsis,
                style: VaType.labelSmall.copyWith(
                  color: _withContext ? VaColors.muted : VaColors.faint,
                  decoration: _withContext ? null : TextDecoration.lineThrough,
                ),
              ),
            ),
          ]),
        ),
      ),
    );

    return Container(
      width: widget.width,
      height: widget.height ?? (height - 120).clamp(320.0, 720.0),
      decoration: vaOverlayDecoration(radius: 14),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        _header(threads, thread),
        Padding(padding: const EdgeInsets.fromLTRB(30, 0, 8, 6), child: Align(alignment: Alignment.centerLeft, child: _model(thread))),
        const Divider(height: 1, color: VaColors.border),
        Expanded(
          child: thread == null || thread.closed
              ? _NewConversation(
                  closed: thread?.closed == true,
                  leading: chip,
                  beforeSend: _withContextLine,
                  onEscape: widget.onClose,
                  composerKey: _composer,
                  onStarted: (id) => ref.read(chatThreadProvider.notifier).open(id),
                )
              : ConversationView(
                  key: ValueKey(thread.id),
                  threadId: thread.id,
                  tabKey: 'tucson:${thread.id}',
                  embedded: true,
                  beforeSend: _withContextLine,
                  composerLeading: chip,
                  onEscape: widget.onClose,
                  composerKey: _composer,
                ),
        ),
      ]),
    );
  }

  Widget _model(ChatThread? thread) => ModelEffortPicker(
    key: const ValueKey('chat-model'),
    agent: 'tucson',
    compact: true,
    model: thread == null || thread.closed ? ref.watch(chatModelProvider).model : thread.model,
    effort: thread == null || thread.closed ? ref.watch(chatModelProvider).effort : thread.effort,
    onChanged: ({model, effort}) {
      if (thread == null || thread.closed) {
        ref.read(chatModelProvider.notifier).set(model: model, effort: effort);
      } else {
        ref.read(chatRepositoryProvider)!.setModelEffort(thread.id, model: model, effort: effort);
      }
    },
  );

  Widget _header(List<ChatThread> threads, ChatThread? thread) => PanelDragArea(
    child: Padding(
    padding: const EdgeInsets.fromLTRB(8, 8, 6, 0),
    child: Row(children: [
      const PanelGripIcon(),
      const TucsonMark(size: 18),
      const SizedBox(width: 8),
      Expanded(
        child: PopupMenuButton<String>(
          tooltip: 'Conversations',
          position: PopupMenuPosition.under,
          onSelected: (id) => ref.read(chatThreadProvider.notifier).open(id),
          itemBuilder: (_) => [
            const PopupMenuItem(value: newChat, child: Text('New conversation')),
            if (threads.isNotEmpty) const PopupMenuDivider(),
            for (final t in threads.where((t) => !t.archived).take(15))
              PopupMenuItem(
                value: t.id,
                child: SizedBox(
                  width: 300,
                  child: Row(children: [
                    Expanded(child: Text(ChatNaming.topic(t), maxLines: 1, overflow: TextOverflow.ellipsis)),
                    if (t.updatedAt != null) Text('  ${formatAgo(t.updatedAt!)}', style: VaType.labelSmall),
                  ]),
                ),
              ),
          ],
          child: Row(children: [
            Flexible(
              child: Text(thread == null ? 'New conversation' : ChatNaming.topic(thread),
                  maxLines: 1, overflow: TextOverflow.ellipsis, style: VaType.titleSmall),
            ),
            const Icon(Icons.expand_more_rounded, size: 18, color: VaColors.muted),
          ]),
        ),
      ),
      IconButton(
        tooltip: 'New conversation',
        visualDensity: VisualDensity.compact,
        icon: const Icon(Icons.edit_square, size: 17),
        onPressed: () => ref.read(chatThreadProvider.notifier).open(newChat),
      ),
      IconButton(
        tooltip: 'Open in Genie',
        visualDensity: VisualDensity.compact,
        icon: const Icon(Icons.open_in_new_rounded, size: 17),
        onPressed: () => openUrl(thread == null ? _genieUrl : '$_genieUrl?t=${thread.id}'),
      ),
      IconButton(
        tooltip: 'Close (Esc)',
        visualDensity: VisualDensity.compact,
        icon: const Icon(Icons.close_rounded, size: 18),
        onPressed: widget.onClose,
      ),
    ]),
    ),
  );
}

/// No conversation yet (or the last one is closed): what TUCSON can do, a
/// few starters, and the composer that starts one.
class _NewConversation extends ConsumerStatefulWidget {
  const _NewConversation({
    required this.closed,
    required this.leading,
    required this.beforeSend,
    required this.onStarted,
    required this.onEscape,
    required this.composerKey,
  });
  final GlobalKey<ComposerState> composerKey;
  final bool closed;
  final Widget leading;
  final String Function(String) beforeSend;
  final void Function(String id) onStarted;
  final VoidCallback onEscape;

  @override
  ConsumerState<_NewConversation> createState() => _NewConversationState();
}

class _NewConversationState extends ConsumerState<_NewConversation> {
  GlobalKey<ComposerState> get _composer => widget.composerKey;

  @override
  Widget build(BuildContext context) {
    const prompts = ['What should I do next?', 'Plan my week around my calendar', 'Break the selected node down'];
    return Column(children: [
      Expanded(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Ask TUCSON', style: VaType.titleMedium),
            const SizedBox(height: 6),
            Text(
              '${widget.closed ? 'That conversation is closed; this starts a new one. ' : ''}'
              'TUCSON reads the plan and your calendar and edits the plan directly; you see its edits on the canvas, '
              'and each one is listed under TUCSON\'s changes (⌘K) to revert. Calendar changes show on the canvas first while you are here.',
              style: VaType.bodySmall,
            ),
            const SizedBox(height: 14),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final t in prompts) ActionChip(label: Text(t), onPressed: () => _composer.currentState?.insert(t)),
            ]),
          ]),
        ),
      ),
      Composer(
        key: _composer,
        tabKey: 'tucson:new',
        agent: 'tucson',
        autofocus: true,
        hint: 'Message TUCSON…',
        leading: widget.leading,
        onEscape: widget.onEscape,
        onSend: (text, attachments, mentions, _) async {
          // As Genie does: it opens at once, the write finishes there.
          final repo = ref.read(chatRepositoryProvider)!, model = ref.read(chatModelProvider);
          final id = repo.newThreadId(), messageId = repo.newMessageId();
          final said = widget.beforeSend(text);
          final sent = ref.read(outboxProvider.notifier).send(OutboxEntry(
            id: messageId, threadId: id, text: said, attachments: attachments, mentions: mentions,
            write: (retry) => repo.startThread(
              agent: 'tucson', folder: tucsonFolder, folderSet: true, title: text, text: said, attachments: attachments, mentions: mentions,
              id: id, messageId: messageId, model: model.model, effort: model.effort, retry: retry,
            ),
          ));
          unawaited(sent.catchError((Object _) {}));
          widget.onStarted(id);
        },
      ),
    ]);
  }
}
