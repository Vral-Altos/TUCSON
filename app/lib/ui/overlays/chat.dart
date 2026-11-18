import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown_plus/flutter_markdown_plus.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:plan_core/plan_core.dart';

import '../../data/chat.dart';
import '../../data/platform/browser.dart';
import '../../data/providers.dart';
import '../app.dart';
import '../format.dart';
import '../theme.dart';

/// [chatThreadProvider] value for "a new conversation on the next message".
const newChat = '';

const _consoleUrl = 'https://console.vraltos.dev/';

/// Chat with TUCSON beside the canvas. Conversations are the Console's (same
/// threads, same mailbox), so TUCSON answers from the Mac or the cloud, and
/// edits the plan as it goes; the canvas shows its edits live. Each message
/// carries where the operator is (canvas, selection) unless they leave it out.
class ChatPanel extends ConsumerStatefulWidget {
  const ChatPanel({super.key, required this.canvas, required this.onClose, this.width = 400});
  final PlanCanvas canvas;
  final VoidCallback onClose;
  final double width;

  @override
  ConsumerState<ChatPanel> createState() => ChatPanelState();
}

class ChatPanelState extends ConsumerState<ChatPanel> {
  final input = TextEditingController();
  final inputFocus = FocusNode(debugLabel: 'chat input');
  bool _withContext = true;
  bool _sending = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => inputFocus.requestFocus());
  }

  @override
  void dispose() {
    input.dispose();
    inputFocus.dispose();
    super.dispose();
  }

  /// The conversation shown: the chosen one, else the most recent open one.
  ChatThread? _thread(List<ChatThread> threads) {
    final chosen = ref.watch(chatThreadProvider);
    if (chosen == newChat) return null;
    if (chosen != null) return threads.where((t) => t.id == chosen).firstOrNull;
    return threads.where((t) => !t.closed).firstOrNull;
  }

  /// Where the operator is, for TUCSON: the canvas and the selection.
  String? contextLine() {
    final data = ref.read(planProvider);
    final sel = ref.read(selectionProvider).nodes.where(data.nodes.containsKey).toList();
    final c = widget.canvas;
    final parts = ['canvas "${c.name}" (${c.kind.name}, id ${c.id})'];
    if (sel.isNotEmpty) {
      final shown = sel.take(12).map((id) {
        final n = data.nodes[id]!;
        return '${n.kind.label.toLowerCase()} "${n.title}" (id $id)';
      });
      parts.add('selected: ${shown.join(', ')}${sel.length > 12 ? ' and ${sel.length - 12} more' : ''}');
    }
    return parts.join('; ');
  }

  Future<void> send() async {
    final text = input.text.trim();
    final repo = ref.read(chatRepositoryProvider);
    if (text.isEmpty || repo == null || _sending) return;
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final threads = ref.read(tucsonThreadsProvider).value ?? const <ChatThread>[];
      var thread = _thread(threads);
      final id = thread == null || thread.closed ? await repo.startThread(_titleFrom(text)) : thread.id;
      if (thread == null || thread.closed) ref.read(chatThreadProvider.notifier).open(id);
      final ctx = _withContext ? contextLine() : null;
      await repo.send(id, ctx == null ? text : '$text$appContextMarker$ctx');
      input.clear();
    } catch (e) {
      setState(() => _error = 'Not sent: $e');
    } finally {
      if (mounted) setState(() => _sending = false);
      inputFocus.requestFocus();
    }
  }

  static String _titleFrom(String text) {
    final line = text.split('\n').first.trim();
    return line.length <= 60 ? line : '${line.substring(0, 59)}…';
  }

  KeyEventResult _onInputKey(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent) return KeyEventResult.ignored;
    if (e.logicalKey == LogicalKeyboardKey.enter && !HardwareKeyboard.instance.isShiftPressed) {
      send();
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.escape) {
      widget.onClose();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final threads = ref.watch(tucsonThreadsProvider).value ?? const <ChatThread>[];
    final thread = _thread(threads);
    final messages = thread == null ? const <ChatMessage>[] : (ref.watch(chatMessagesProvider(thread.id)).value ?? const []);
    final selected = ref.watch(selectionProvider).nodes.length;
    final height = MediaQuery.sizeOf(context).height;

    return Container(
      width: widget.width,
      height: (height - 120).clamp(320.0, 680.0),
      decoration: vaOverlayDecoration(radius: 14),
      clipBehavior: Clip.antiAlias,
      child: Column(children: [
        _header(threads, thread),
        Divider(height: 1, color: VaColors.border),
        Expanded(
          child: messages.where((m) => !m.isClose).isEmpty
              ? _empty()
              : _MessageList(messages: [for (final m in messages) if (!m.isClose) m], onStop: _stop),
        ),
        if (thread?.closed == true)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
            child: Text('This conversation is closed; your next message starts a new one.',
                style: TextStyle(fontSize: 12, color: VaColors.muted)),
          ),
        if (_error != null)
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 14, 6),
            child: Text(_error!, style: TextStyle(fontSize: 12, color: VaColors.danger)),
          ),
        _composer(selected),
      ]),
    );
  }

  Future<void> _stop(ChatMessage m) async {
    try {
      await ref.read(chatRepositoryProvider)?.stop(m);
    } catch (e) {
      if (mounted) setState(() => _error = 'Not stopped: $e');
    }
  }

  Widget _header(List<ChatThread> threads, ChatThread? thread) {
    final title = thread?.title ?? 'New conversation';
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 6, 8),
      child: Row(children: [
        const TucsonMark(size: 18),
        const SizedBox(width: 8),
        Expanded(
          child: PopupMenuButton<String>(
            tooltip: 'Conversations',
            position: PopupMenuPosition.under,
            onSelected: (id) {
              ref.read(chatThreadProvider.notifier).open(id);
              inputFocus.requestFocus();
            },
            itemBuilder: (_) => [
              const PopupMenuItem(value: newChat, child: Text('New conversation')),
              if (threads.isNotEmpty) const PopupMenuDivider(),
              for (final t in threads.take(15))
                PopupMenuItem(
                  value: t.id,
                  child: SizedBox(
                    width: 300,
                    child: Row(children: [
                      Expanded(child: Text(t.title, maxLines: 1, overflow: TextOverflow.ellipsis)),
                      if (t.updatedAt != null)
                        Text('  ${formatAgo(t.updatedAt!)}', style: TextStyle(fontSize: 12, color: VaColors.muted)),
                    ]),
                  ),
                ),
            ],
            child: Row(children: [
              Flexible(
                child: Text(title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: VaColors.text)),
              ),
              Icon(Icons.expand_more_rounded, size: 18, color: VaColors.muted),
            ]),
          ),
        ),
        IconButton(
          tooltip: 'New conversation',
          visualDensity: VisualDensity.compact,
          icon: Icon(Icons.edit_square, size: 17, color: VaColors.muted),
          onPressed: () {
            ref.read(chatThreadProvider.notifier).open(newChat);
            inputFocus.requestFocus();
          },
        ),
        IconButton(
          tooltip: 'Open in the Console',
          visualDensity: VisualDensity.compact,
          icon: Icon(Icons.open_in_new_rounded, size: 17, color: VaColors.muted),
          onPressed: () => openUrl(_consoleUrl),
        ),
        IconButton(
          tooltip: 'Close (Esc)',
          visualDensity: VisualDensity.compact,
          icon: Icon(Icons.close_rounded, size: 18, color: VaColors.muted),
          onPressed: widget.onClose,
        ),
      ]),
    );
  }

  Widget _empty() {
    const prompts = ['What should I do next?', 'Plan my week around my calendar', 'Break the selected node down'];
    return Padding(
      padding: const EdgeInsets.fromLTRB(18, 18, 18, 8),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text('Ask TUCSON', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w700, color: VaColors.text)),
        const SizedBox(height: 6),
        Text(
          'It reads the plan and your calendar and edits the plan directly; you see its edits here on the canvas, '
          'and each one is listed under TUCSON\'s changes (⌘K) to revert. Calendar changes still wait for your approval '
          'in the Console.',
          style: TextStyle(fontSize: 12.5, color: VaColors.muted, height: 1.45),
        ),
        const SizedBox(height: 14),
        Wrap(spacing: 6, runSpacing: 6, children: [
          for (final t in prompts)
            ActionChip(
              label: Text(t, style: const TextStyle(fontSize: 12)),
              visualDensity: VisualDensity.compact,
              onPressed: () {
                input.text = t;
                input.selection = TextSelection.collapsed(offset: t.length);
                inputFocus.requestFocus();
              },
            ),
        ]),
      ]),
    );
  }

  Widget _composer(int selected) {
    final where = selected == 0 ? widget.canvas.name : '${widget.canvas.name} · $selected selected';
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 6, 8, 10),
      decoration: BoxDecoration(border: Border(top: BorderSide(color: VaColors.border))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Tooltip(
          message: _withContext
              ? 'TUCSON is told which canvas you are on and what is selected. Click to leave it out.'
              : 'Click to tell TUCSON which canvas you are on and what is selected.',
          child: InkWell(
            borderRadius: BorderRadius.circular(6),
            onTap: () => setState(() => _withContext = !_withContext),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 3),
              child: Row(mainAxisSize: MainAxisSize.min, children: [
                Icon(_withContext ? Icons.my_location_rounded : Icons.location_disabled_rounded,
                    size: 13, color: _withContext ? VaColors.accentText : VaColors.faint),
                const SizedBox(width: 5),
                Text(_withContext ? where : 'No context',
                    style: TextStyle(fontSize: 12, color: _withContext ? VaColors.muted : VaColors.faint,
                        decoration: _withContext ? null : TextDecoration.lineThrough)),
              ]),
            ),
          ),
        ),
        const SizedBox(height: 4),
        Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Expanded(
            child: Focus(
              onKeyEvent: _onInputKey,
              child: TextField(
                key: const ValueKey('chat-input'),
                controller: input,
                focusNode: inputFocus,
                minLines: 1,
                maxLines: 6,
                style: TextStyle(fontSize: 13.5, color: VaColors.text, height: 1.4),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'Message TUCSON  (↵ send, ⇧↵ new line)',
                  hintStyle: TextStyle(fontSize: 13, color: VaColors.faint),
                  filled: true,
                  fillColor: VaColors.canvas.withValues(alpha: 0.6),
                  contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 9),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(9), borderSide: BorderSide(color: VaColors.border)),
                  enabledBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(9), borderSide: BorderSide(color: VaColors.border)),
                  focusedBorder: OutlineInputBorder(borderRadius: BorderRadius.circular(9), borderSide: BorderSide(color: VaColors.accentText)),
                ),
              ),
            ),
          ),
          const SizedBox(width: 6),
          IconButton.filled(
            tooltip: 'Send (↵)',
            onPressed: _sending ? null : send,
            style: IconButton.styleFrom(backgroundColor: VaColors.accentText, minimumSize: const Size(36, 36)),
            icon: _sending
                ? const SizedBox(width: 14, height: 14, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Icon(Icons.arrow_upward_rounded, size: 18, color: Colors.white),
          ),
        ]),
      ]),
    );
  }
}

class _MessageList extends StatelessWidget {
  const _MessageList({required this.messages, required this.onStop});
  final List<ChatMessage> messages;
  final void Function(ChatMessage) onStop;

  @override
  Widget build(BuildContext context) {
    // Newest at the bottom, kept in view: a reversed list.
    final items = <Widget>[];
    for (final m in messages) {
      if (m.role == ChatRole.operator) {
        items.add(OperatorMessage(m));
        if (m.pending) items.add(_Working(m, onStop: () => onStop(m)));
      } else {
        items.add(_AgentMessage(m));
      }
    }
    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
      itemCount: items.length,
      itemBuilder: (_, i) => Padding(padding: const EdgeInsets.only(bottom: 10), child: items[items.length - 1 - i]),
    );
  }
}

class OperatorMessage extends StatelessWidget {
  const OperatorMessage(this.m, {super.key});
  final ChatMessage m;

  @override
  Widget build(BuildContext context) {
    final note = switch (m.status) {
      'failed' => ('Failed: ${m.error ?? 'unknown error'}', VaColors.danger),
      'cancelled' => ('Stopped', VaColors.muted),
      _ => null,
    };
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 320),
        child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 8),
            decoration: BoxDecoration(
              color: Color.alphaBlend(VaColors.accentText.withValues(alpha: 0.22), VaColors.panel),
              borderRadius: BorderRadius.circular(12),
            ),
            child: SelectableText(m.body, style: TextStyle(fontSize: 13.5, color: VaColors.text, height: 1.4)),
          ),
          if (m.appContext != null)
            Padding(
              padding: const EdgeInsets.only(top: 3, right: 2),
              child: Tooltip(
                message: m.appContext!,
                child: Row(mainAxisSize: MainAxisSize.min, children: [
                  Icon(Icons.my_location_rounded, size: 11, color: VaColors.faint),
                  const SizedBox(width: 3),
                  Text(contextSummary(m.appContext!), style: TextStyle(fontSize: 12, color: VaColors.faint)),
                ]),
              ),
            ),
          if (note != null)
            Padding(
              padding: const EdgeInsets.only(top: 3, right: 2),
              child: Text(note.$1, style: TextStyle(fontSize: 12, color: note.$2)),
            ),
        ]),
      ),
    );
  }

  /// "Plan · 2 selected" from the context line.
  @visibleForTesting
  static String contextSummary(String ctx) {
    final name = RegExp(r'canvas "([^"]*)"').firstMatch(ctx)?.group(1) ?? 'canvas';
    final i = ctx.indexOf('selected: ');
    final selected = i < 0 ? 0 : RegExp(r'\(id [^)]*\)').allMatches(ctx.substring(i)).length;
    final more = int.tryParse(RegExp(r'and (\d+) more').firstMatch(ctx)?.group(1) ?? '') ?? 0;
    final n = selected + more;
    return n > 0 ? '$name · $n selected' : name;
  }
}

class _AgentMessage extends StatelessWidget {
  const _AgentMessage(this.m);
  final ChatMessage m;

  @override
  Widget build(BuildContext context) {
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _Markdown(m.text),
      if (m.stopped) Text('Stopped', style: TextStyle(fontSize: 12, color: VaColors.muted)),
    ]);
  }
}

/// TUCSON at work on a message: what it has written so far, what it is
/// doing, and Stop.
class _Working extends StatelessWidget {
  const _Working(this.m, {required this.onStop});
  final ChatMessage m;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    final label = m.status == 'queued'
        ? 'Waiting for TUCSON…'
        : m.cancelRequested
            ? 'Stopping…'
            : (m.activity?.trim().isNotEmpty == true ? m.activity!.trim() : 'Thinking…');
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      if (m.partial?.trim().isNotEmpty == true) _Markdown(m.partial!),
      Row(children: [
        SizedBox(width: 11, height: 11, child: CircularProgressIndicator(strokeWidth: 1.6, color: VaColors.accentText)),
        const SizedBox(width: 8),
        Expanded(
          child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(fontSize: 12, color: VaColors.muted)),
        ),
        if (!m.cancelRequested)
          TextButton(
            onPressed: onStop,
            style: TextButton.styleFrom(visualDensity: VisualDensity.compact, padding: const EdgeInsets.symmetric(horizontal: 8)),
            child: Text('Stop', style: TextStyle(fontSize: 12, color: VaColors.muted)),
          ),
      ]),
    ]);
  }
}

class _Markdown extends StatelessWidget {
  const _Markdown(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final base = TextStyle(fontSize: 13.5, color: VaColors.text, height: 1.45);
    return MarkdownBody(
      data: text,
      selectable: true,
      onTapLink: (_, href, _) {
        if (href != null) openUrl(href);
      },
      styleSheet: MarkdownStyleSheet.fromTheme(Theme.of(context)).copyWith(
        p: base,
        listBullet: base,
        h1: base.copyWith(fontSize: 16, fontWeight: FontWeight.w700),
        h2: base.copyWith(fontSize: 15, fontWeight: FontWeight.w700),
        h3: base.copyWith(fontSize: 14, fontWeight: FontWeight.w700),
        strong: const TextStyle(fontWeight: FontWeight.w700),
        a: TextStyle(color: VaColors.accentText),
        code: TextStyle(fontSize: 12.5, fontFamily: VaType.mono, color: VaColors.text, backgroundColor: VaColors.canvas),
        codeblockDecoration: BoxDecoration(color: VaColors.canvas, borderRadius: BorderRadius.circular(8), border: Border.all(color: VaColors.border)),
        blockquoteDecoration: BoxDecoration(border: Border(left: BorderSide(color: VaColors.border, width: 3))),
        tableBorder: TableBorder.all(color: VaColors.border),
        tableBody: base.copyWith(fontSize: 12.5),
        tableHead: base.copyWith(fontSize: 12.5, fontWeight: FontWeight.w700),
      ),
    );
  }
}
