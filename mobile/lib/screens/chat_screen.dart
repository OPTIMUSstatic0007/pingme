import 'dart:async';

import 'package:flutter/material.dart';

import '../services/call/call_controller.dart';
import '../services/chat/chat_models.dart';
import '../services/chat/chat_store.dart';
import '../services/realtime/realtime_service.dart';
import 'widgets/connection_banner.dart';
import 'widgets/time_label.dart';

/// One conversation: bubbles, ticks, typing indicator, older messages on scroll.
class ChatScreen extends StatefulWidget {
  const ChatScreen({
    super.key,
    required this.conversationId,
    required this.store,
    required this.realtime,
    required this.calls,
  });

  final String conversationId;
  final ChatStore store;
  final RealtimeService realtime;
  final CallController calls;

  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  Timer? _typingIdle;
  bool _sentTyping = false;
  bool _loadingOlder = false;

  ChatStore get _store => widget.store;

  @override
  void initState() {
    super.initState();
    _store.open(widget.conversationId);
    _scroll.addListener(_onScroll);
  }

  void _onScroll() {
    // The list is reversed: the top (oldest) is the max scroll extent.
    if (_scroll.position.pixels > _scroll.position.maxScrollExtent - 200 && !_loadingOlder) {
      _loadingOlder = true;
      _store.loadOlder(widget.conversationId).whenComplete(() => _loadingOlder = false);
    }
  }

  void _onTextChanged(String text) {
    if (text.trim().isEmpty) {
      _stopTyping();
      return;
    }
    if (!_sentTyping) {
      _store.sendTyping(widget.conversationId, true);
      _sentTyping = true;
    }
    _typingIdle?.cancel();
    _typingIdle = Timer(const Duration(seconds: 3), _stopTyping);
  }

  void _stopTyping() {
    _typingIdle?.cancel();
    if (_sentTyping) {
      _store.sendTyping(widget.conversationId, false);
      _sentTyping = false;
    }
  }

  void _send() {
    final text = _input.text;
    if (text.trim().isEmpty) return;
    _store.send(widget.conversationId, text);
    _input.clear();
    _stopTyping();
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  @override
  void dispose() {
    _stopTyping();
    _store.close(widget.conversationId);
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: _store,
      builder: (context, _) {
        final chat = _store.conversation(widget.conversationId);
        final messages = _store.messagesFor(widget.conversationId);
        final typing = _store.isTyping(widget.conversationId);
        final theme = Theme.of(context);

        return Scaffold(
          appBar: AppBar(
            title: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(chat?.title ?? 'Chat'),
                if (typing)
                  Text('typing…', style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.primary))
                else if (chat != null)
                  Text('@${chat.otherUser.username}', style: theme.textTheme.bodySmall),
              ],
            ),
            actions: [
              if (chat != null)
                IconButton(
                  tooltip: 'Call ${chat.title}',
                  icon: const Icon(Icons.call),
                  onPressed: () => widget.calls.start(
                    CallPeer(id: chat.otherUser.id, name: chat.title),
                  ),
                ),
            ],
          ),
          body: Column(
            children: [
              ConnectionBanner(realtime: widget.realtime, pending: _store.pendingCount),
              Expanded(
                child: messages.isEmpty
                    ? const Center(child: Text('No messages yet. Say hi!'))
                    : ListView.builder(
                        controller: _scroll,
                        reverse: true,
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        itemCount: messages.length,
                        itemBuilder: (context, i) {
                          final message = messages[messages.length - 1 - i];
                          return _Bubble(
                            message: message,
                            mine: message.senderId == _store.myId,
                            onRetry: () => _store.retry(message),
                          );
                        },
                      ),
              ),
              SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 4, 8, 8),
                  child: Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _input,
                          minLines: 1,
                          maxLines: 5,
                          maxLength: 4000,
                          textCapitalization: TextCapitalization.sentences,
                          onChanged: _onTextChanged,
                          decoration: const InputDecoration(
                            hintText: 'Message',
                            counterText: '',
                            border: OutlineInputBorder(borderRadius: BorderRadius.all(Radius.circular(24))),
                            isDense: true,
                            contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 10),
                          ),
                        ),
                      ),
                      const SizedBox(width: 4),
                      IconButton.filled(
                        tooltip: 'Send',
                        onPressed: _send,
                        icon: const Icon(Icons.send),
                      ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({required this.message, required this.mine, required this.onRetry});

  final ChatMessage message;
  final bool mine;
  final VoidCallback onRetry;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final background = mine ? scheme.primaryContainer : scheme.surfaceContainerHighest;
    final foreground = mine ? scheme.onPrimaryContainer : scheme.onSurface;

    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: GestureDetector(
        onTap: message.status == MessageStatus.failed ? onRetry : null,
        child: Container(
          constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.78),
          margin: const EdgeInsets.symmetric(vertical: 3),
          padding: const EdgeInsets.fromLTRB(12, 8, 10, 6),
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(16),
              topRight: const Radius.circular(16),
              bottomLeft: Radius.circular(mine ? 16 : 4),
              bottomRight: Radius.circular(mine ? 4 : 16),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(message.content, style: TextStyle(color: foreground, fontSize: 15)),
              const SizedBox(height: 2),
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    clockTime(message.createdAt),
                    style: TextStyle(color: foreground.withValues(alpha: 0.7), fontSize: 11),
                  ),
                  if (mine) ...[
                    const SizedBox(width: 4),
                    _Ticks(status: message.status, color: foreground.withValues(alpha: 0.7)),
                  ],
                ],
              ),
              if (message.status == MessageStatus.failed)
                Text(
                  '${message.error ?? 'Not sent'}. Tap to retry.',
                  style: TextStyle(color: scheme.error, fontSize: 11),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _Ticks extends StatelessWidget {
  const _Ticks({required this.status, required this.color});

  final MessageStatus status;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final (icon, tint, label) = switch (status) {
      MessageStatus.pending => (Icons.schedule, color, 'Waiting to send'),
      MessageStatus.sent => (Icons.check, color, 'Sent'),
      MessageStatus.delivered => (Icons.done_all, color, 'Delivered'),
      MessageStatus.read => (Icons.done_all, Colors.lightBlueAccent, 'Read'),
      MessageStatus.failed => (Icons.error_outline, Theme.of(context).colorScheme.error, 'Failed'),
    };
    return Icon(icon, size: 14, color: tint, semanticLabel: label);
  }
}
