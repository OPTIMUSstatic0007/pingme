import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/call/call_controller.dart';
import '../services/chat/chat_models.dart';
import '../services/chat/chat_store.dart';
import '../services/realtime/realtime_service.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'widgets/connection_banner.dart';
import 'widgets/time_label.dart';
import 'profile_screen.dart';
import '../services/blocks.dart';

/// One conversation: grouped bubbles with day headers, ticks, typing,
/// older messages on scroll.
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
  bool _showJump = false;
  bool _hasText = false;

  ChatStore get _store => widget.store;

  @override
  void initState() {
    super.initState();
    _store.open(widget.conversationId);
    _scroll.addListener(_onScroll);
  }

  void _onScroll() {
    final position = _scroll.position;
    // The list is reversed: the top (oldest) is the max scroll extent.
    if (position.pixels > position.maxScrollExtent - 200 && !_loadingOlder) {
      _loadingOlder = true;
      _store.loadOlder(widget.conversationId).whenComplete(() => _loadingOlder = false);
    }
    final jump = position.pixels > 400;
    if (jump != _showJump) setState(() => _showJump = jump);
  }

  void _onTextChanged(String text) {
    final hasText = text.trim().isNotEmpty;
    if (hasText != _hasText) setState(() => _hasText = hasText);
    if (!hasText) {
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

  void _send([String? quick]) {
    final text = quick ?? _input.text;
    if (text.trim().isEmpty) return;
    HapticFeedback.lightImpact();
    _store.send(widget.conversationId, text);
    if (quick == null) {
      _input.clear();
      setState(() => _hasText = false);
    }
    _stopTyping();
    _jumpToLatest();
  }

  void _jumpToLatest() {
    if (!_scroll.hasClients) return;
    if (_scroll.offset > 1500) {
      _scroll.jumpTo(0);
    } else {
      _scroll.animateTo(0, duration: Motion.medium, curve: Curves.easeOutCubic);
    }
  }

  Future<void> _showActions(ChatMessage message) async {
    HapticFeedback.mediumImpact();
    final failed = message.status == MessageStatus.failed;
    final action = await showModalBottomSheet<String>(
      context: context,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.copy_rounded),
              title: const Text('Copy'),
              onTap: () => Navigator.pop(context, 'copy'),
            ),
            if (failed)
              ListTile(
                leading: const Icon(Icons.refresh_rounded),
                title: const Text('Send again'),
                onTap: () => Navigator.pop(context, 'retry'),
              ),
            const SizedBox(height: Space.sm),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'copy':
        await Clipboard.setData(ClipboardData(text: message.content));
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Copied'), duration: Duration(seconds: 1)),
          );
        }
      case 'retry':
        _store.retry(message);
    }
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
      listenable: Listenable.merge([_store, BlockList.instance]),
      builder: (context, _) {
        final chat = _store.conversation(widget.conversationId);
        final blocked = chat != null && BlockList.instance.isBlocked(chat.otherUser.id);
        final messages = _store.messagesFor(widget.conversationId);
        final typing = _store.isTyping(widget.conversationId);
        final theme = Theme.of(context);
        final scheme = theme.colorScheme;
        final title = chat?.title ?? 'Chat';
        final rows = _rows(messages);

        return Scaffold(
          appBar: AppBar(
            titleSpacing: 0,
            title: InkWell(
              borderRadius: BorderRadius.circular(Radii.sm),
              onTap: chat == null
                  ? null
                  : () => Navigator.of(context).push(
                        MaterialPageRoute(
                          builder: (_) => ProfileScreen(
                            user: chat.otherUser,
                            calls: widget.calls,
                            onMessage: () => Navigator.of(context).pop(),
                          ),
                        ),
                      ),
              child: Row(
                children: [
                  Avatar(name: title, size: 40, imageUrl: chat?.otherUser.avatarUrl),
                  const SizedBox(width: Space.md),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(title, style: theme.textTheme.titleMedium, maxLines: 1, overflow: TextOverflow.ellipsis),
                        AnimatedSwitcher(
                          duration: Motion.fast,
                          child: typing
                              ? Text(
                                  'typing…',
                                  key: const ValueKey('typing'),
                                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.primary),
                                )
                              : Text(
                                  chat == null ? '' : '@${chat.otherUser.username}',
                                  key: const ValueKey('username'),
                                  style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                                ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            actions: [
              if (chat != null)
                IconButton(
                  tooltip: 'Video call ${chat.title}',
                  icon: const Icon(Icons.videocam_outlined),
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    widget.calls.start(CallPeer(id: chat.otherUser.id, name: chat.title), video: true);
                  },
                ),
              if (chat != null)
                IconButton(
                  tooltip: 'Call ${chat.title}',
                  icon: const Icon(Icons.call_outlined),
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    widget.calls.start(CallPeer(id: chat.otherUser.id, name: chat.title));
                  },
                ),
              const SizedBox(width: Space.xs),
            ],
          ),
          body: Column(
            children: [
              ConnectionBanner(realtime: widget.realtime, pending: _store.pendingCount),
              Expanded(
                child: messages.isEmpty
                    ? Center(
                        child: SingleChildScrollView(
                          child: EmptyState(
                            icon: Icons.waving_hand_outlined,
                            title: 'Say hi to $title',
                            message: 'Messages and calls go over Wi-Fi or mobile data. No SIM needed.',
                            action: FilledButton.tonalIcon(
                              onPressed: () => _send('👋'),
                              icon: const Text('👋', style: TextStyle(fontSize: 18)),
                              label: const Text('Wave'),
                            ),
                          ),
                        ),
                      )
                    : Stack(
                        children: [
                          ListView.builder(
                            controller: _scroll,
                            reverse: true,
                            padding: const EdgeInsets.fromLTRB(Space.md, Space.sm, Space.md, Space.sm),
                            itemCount: rows.length,
                            itemBuilder: (context, i) {
                              final row = rows[rows.length - 1 - i];
                              if (row.day != null) return _DayChip(day: row.day!);
                              final message = row.message!;
                              return _Bubble(
                                message: message,
                                mine: message.senderId == _store.myId,
                                firstInGroup: row.first,
                                lastInGroup: row.last,
                                onRetry: () => _store.retry(message),
                                onLongPress: () => _showActions(message),
                              );
                            },
                          ),
                          Positioned(
                            right: Space.lg,
                            bottom: Space.md,
                            child: AnimatedScale(
                              scale: _showJump ? 1 : 0,
                              duration: Motion.fast,
                              child: FloatingActionButton.small(
                                heroTag: null,
                                tooltip: 'Latest messages',
                                backgroundColor: scheme.surfaceContainerHighest,
                                foregroundColor: scheme.onSurface,
                                onPressed: _jumpToLatest,
                                child: const Icon(Icons.keyboard_arrow_down_rounded),
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
              if (blocked)
                _BlockedBar(name: title, onUnblock: () => BlockList.instance.unblock(chat.otherUser.id))
              else
                _Composer(
                  controller: _input,
                  hasText: _hasText,
                  onChanged: _onTextChanged,
                  onSend: _send,
                ),
            ],
          ),
        );
      },
    );
  }

  /// Messages with a header for each day, and grouping of consecutive
  /// messages from the same person.
  static List<_Row> _rows(List<ChatMessage> messages) {
    final rows = <_Row>[];
    DateTime? lastDay;
    for (var i = 0; i < messages.length; i++) {
      final m = messages[i];
      final day = DateTime(m.createdAt.year, m.createdAt.month, m.createdAt.day);
      if (day != lastDay) {
        rows.add(_Row.day(day));
        lastDay = day;
      }
      bool sameGroup(ChatMessage? other) =>
          other != null &&
          other.senderId == m.senderId &&
          other.createdAt.difference(m.createdAt).inMinutes.abs() < 5 &&
          DateTime(other.createdAt.year, other.createdAt.month, other.createdAt.day) == day;
      final prev = i > 0 ? messages[i - 1] : null;
      final next = i < messages.length - 1 ? messages[i + 1] : null;
      rows.add(_Row.message(m, first: !sameGroup(prev), last: !sameGroup(next)));
    }
    return rows;
  }
}

class _Row {
  _Row.day(this.day)
      : message = null,
        first = false,
        last = false;
  _Row.message(this.message, {required this.first, required this.last}) : day = null;

  final DateTime? day;
  final ChatMessage? message;
  final bool first;
  final bool last;
}

class _DayChip extends StatelessWidget {
  const _DayChip({required this.day});

  final DateTime day;

  static String label(DateTime day, {DateTime? now}) {
    final current = now ?? DateTime.now();
    final today = DateTime(current.year, current.month, current.day);
    final age = today.difference(day).inDays;
    if (age == 0) return 'Today';
    if (age == 1) return 'Yesterday';
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    const days = ['Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday'];
    if (age < 7) return days[day.weekday - 1];
    final year = day.year == today.year ? '' : ' ${day.year}';
    return '${day.day} ${months[day.month - 1]}$year';
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Container(
        margin: const EdgeInsets.symmetric(vertical: Space.md),
        padding: const EdgeInsets.symmetric(horizontal: Space.md, vertical: 5),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(Radii.pill),
        ),
        child: Text(
          label(day),
          style: theme.textTheme.labelSmall?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _Bubble extends StatelessWidget {
  const _Bubble({
    required this.message,
    required this.mine,
    required this.firstInGroup,
    required this.lastInGroup,
    required this.onRetry,
    required this.onLongPress,
  });

  final ChatMessage message;
  final bool mine;
  final bool firstInGroup;
  final bool lastInGroup;
  final VoidCallback onRetry;
  final VoidCallback onLongPress;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final failed = message.status == MessageStatus.failed;
    final foreground = mine ? Colors.white : scheme.onSurface;
    const big = Radius.circular(20);
    const small = Radius.circular(6);

    final radius = BorderRadius.only(
      topLeft: !mine && !firstInGroup ? small : big,
      bottomLeft: !mine && !lastInGroup ? small : (!mine ? const Radius.circular(4) : big),
      topRight: mine && !firstInGroup ? small : big,
      bottomRight: mine && !lastInGroup ? small : (mine ? const Radius.circular(4) : big),
    );

    return Align(
      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
      child: Padding(
        padding: EdgeInsets.only(top: firstInGroup ? 6 : 1.5, bottom: lastInGroup ? 2 : 0),
        child: GestureDetector(
          onTap: failed ? onRetry : null,
          onLongPress: onLongPress,
          child: Container(
            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.78),
            padding: const EdgeInsets.fromLTRB(14, 9, 10, 6),
            decoration: BoxDecoration(
              gradient: mine ? Brand.gradient : null,
              color: mine ? null : scheme.surfaceContainerHigh,
              borderRadius: radius,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(
                  message.content,
                  style: TextStyle(color: foreground, fontSize: 15.5, height: 1.3),
                ),
                const SizedBox(height: 3),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      clockTime(message.createdAt),
                      style: TextStyle(
                        color: foreground.withValues(alpha: 0.72),
                        fontSize: 11,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (mine) ...[
                      const SizedBox(width: 4),
                      _Ticks(status: message.status, color: foreground.withValues(alpha: 0.8)),
                    ],
                  ],
                ),
                if (failed)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      '${message.error ?? 'Not sent'}. Tap to retry.',
                      style: TextStyle(
                        color: mine ? Colors.white : scheme.error,
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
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
      MessageStatus.read => (Icons.done_all, Brand.sky, 'Read'),
      MessageStatus.failed => (Icons.error_outline, Colors.white, 'Failed'),
    };
    return Icon(icon, size: 15, color: tint, semanticLabel: label);
  }
}

/// Message box with a send button that lights up when there is text.
class _Composer extends StatelessWidget {
  const _Composer({
    required this.controller,
    required this.hasText,
    required this.onChanged,
    required this.onSend,
  });

  final TextEditingController controller;
  final bool hasText;
  final ValueChanged<String> onChanged;
  final VoidCallback onSend;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surface,
        border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6))),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Space.md, Space.sm, Space.sm, Space.sm),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Expanded(
                child: TextField(
                  controller: controller,
                  minLines: 1,
                  maxLines: 5,
                  maxLength: 4000,
                  textCapitalization: TextCapitalization.sentences,
                  onChanged: onChanged,
                  decoration: InputDecoration(
                    hintText: 'Message',
                    counterText: '',
                    isDense: true,
                    contentPadding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(Radii.lg),
                      borderSide: BorderSide.none,
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(Radii.lg),
                      borderSide: BorderSide.none,
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(Radii.lg),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
              const SizedBox(width: Space.sm),
              Tooltip(
                message: 'Send',
                child: AnimatedContainer(
                  duration: Motion.fast,
                  width: 46,
                  height: 46,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: hasText ? Brand.gradient : null,
                    color: hasText ? null : scheme.surfaceContainerHigh,
                  ),
                  child: Material(
                    type: MaterialType.transparency,
                    child: InkWell(
                      customBorder: const CircleBorder(),
                      onTap: onSend, // ignores an empty box itself
                      child: Icon(
                        Icons.send_rounded,
                        size: 22,
                        color: hasText ? Colors.white : scheme.onSurfaceVariant,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}


/// Shown instead of the message box when you blocked this person.
class _BlockedBar extends StatelessWidget {
  const _BlockedBar({required this.name, required this.onUnblock});

  final String name;
  final VoidCallback onUnblock;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      decoration: BoxDecoration(
        color: scheme.surfaceContainerLow,
        border: Border(top: BorderSide(color: scheme.outlineVariant.withValues(alpha: 0.6))),
      ),
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(Space.lg, Space.md, Space.md, Space.md),
          child: Row(
            children: [
              Icon(Icons.block_rounded, size: 18, color: scheme.onSurfaceVariant),
              const SizedBox(width: Space.sm),
              Expanded(child: Text('You blocked $name', style: TextStyle(color: scheme.onSurfaceVariant))),
              TextButton(onPressed: onUnblock, child: const Text('Unblock')),
            ],
          ),
        ),
      ),
    );
  }
}
