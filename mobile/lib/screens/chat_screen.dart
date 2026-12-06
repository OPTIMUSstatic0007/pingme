import 'dart:async';

import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';

import '../services/call/call_controller.dart';
import '../services/chat/chat_models.dart';
import '../services/chat/chat_store.dart';
import '../services/chat/media_files.dart';
import 'widgets/media_view.dart';
import '../services/realtime/realtime_service.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'widgets/connection_banner.dart';
import 'widgets/delete_chat.dart';
import 'widgets/time_label.dart';
import 'group_screens.dart';
import 'profile_screen.dart';
import '../services/blocks.dart';
import '../services/api/api_client.dart';
import '../services/auth/auth_service.dart';
import '../services/identity/identity.dart';
import 'security_code_screen.dart';

/// One conversation: grouped bubbles with day headers, ticks, typing,
/// older messages on scroll, swipe to reply, delete, online / last seen.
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

  /// The message being answered (shown above the message box).
  ChatMessage? _replyTo;

  /// Keys of built bubbles, to scroll to a quoted message.
  final Map<String, GlobalKey> _bubbleKeys = {};
  String? _highlighted;
  Timer? _highlightTimer;
  String? _watchedUser;
  bool _groupLoaded = false;

  ChatStore get _store => widget.store;

  @override
  void initState() {
    super.initState();
    _store.open(widget.conversationId);
    _scroll.addListener(_onScroll);
    _hadChat = _store.conversation(widget.conversationId) != null;
    _store.addListener(_closeIfDeleted);
    _watchOtherPerson();
  }

  bool _hadChat = false;

  /// Deleted on another phone, or an admin deleted the group: leave the screen.
  void _closeIfDeleted() {
    final exists = _store.conversation(widget.conversationId) != null;
    if (exists) {
      _hadChat = true;
      return;
    }
    if (!_hadChat || !mounted) return;
    _hadChat = false;
    final route = ModalRoute.of(context);
    if (route != null && route.isActive) Navigator.of(context).removeRoute(route);
  }

  /// Online / last seen updates while this chat is open.
  void _watchOtherPerson() {
    if (_watchedUser != null || _groupLoaded) return;
    final chat = _store.conversation(widget.conversationId);
    if (chat == null) return;
    if (chat.isGroup) {
      _groupLoaded = true; // members and admins, for names on messages
      _store.loadGroup(widget.conversationId);
      return;
    }
    _watchedUser = chat.otherUser?.id;
    if (_watchedUser != null) _store.watchPresence(_watchedUser!);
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
    _store.send(widget.conversationId, text, replyTo: _replyTo);
    if (quick == null) {
      _input.clear();
      setState(() {
        _hasText = false;
        _replyTo = null;
      });
    }
    _stopTyping();
    _jumpToLatest();
  }

  /// Pick a photo (gallery or camera) or a PDF and send it. Text already in
  /// the box goes with it as the caption.
  Future<void> _attach() async {
    final choice = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: const Icon(Icons.photo_library_outlined),
              title: const Text('Photo from gallery'),
              onTap: () => Navigator.pop(context, 'gallery'),
            ),
            ListTile(
              leading: const Icon(Icons.photo_camera_outlined),
              title: const Text('Take a photo'),
              onTap: () => Navigator.pop(context, 'camera'),
            ),
            ListTile(
              leading: const Icon(Icons.picture_as_pdf_outlined),
              title: const Text('PDF document'),
              onTap: () => Navigator.pop(context, 'pdf'),
            ),
            const SizedBox(height: Space.sm),
          ],
        ),
      ),
    );
    if (choice == null || !mounted) return;
    String? path;
    String? name;
    try {
      if (choice == 'pdf') {
        const pdf = XTypeGroup(
          label: 'PDF',
          extensions: ['pdf'],
          mimeTypes: ['application/pdf'],
          uniformTypeIdentifiers: ['com.adobe.pdf'],
        );
        final file = await openFile(acceptedTypeGroups: const [pdf]);
        path = file?.path;
        name = file?.name;
      } else {
        if (choice == 'camera' && !await Permission.camera.request().isGranted) {
          _toast('PingMe needs the camera to take a photo.');
          return;
        }
        // Resized and compressed on the phone, so it sends quickly.
        final file = await ImagePicker().pickImage(
          source: choice == 'camera' ? ImageSource.camera : ImageSource.gallery,
          maxWidth: 2048,
          maxHeight: 2048,
          imageQuality: 82,
        );
        path = file?.path;
      }
    } on PlatformException catch (e) {
      _toast(e.message ?? "Couldn't open that.");
      return;
    }
    if (path == null || !mounted) return;
    try {
      await _store.sendMedia(widget.conversationId, path, name: name, caption: _input.text, replyTo: _replyTo);
    } on MediaFileError catch (e) {
      _toast(e.message);
      return;
    }
    HapticFeedback.lightImpact();
    _input.clear();
    setState(() {
      _hasText = false;
      _replyTo = null;
    });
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

  bool _canReply(ChatMessage message) => message.id != null && !message.deleted;

  void _startReply(ChatMessage message) {
    if (!_canReply(message)) return;
    HapticFeedback.selectionClick();
    setState(() => _replyTo = message);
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
            if (_canReply(message))
              ListTile(
                leading: const Icon(Icons.reply_rounded),
                title: const Text('Reply'),
                onTap: () => Navigator.pop(context, 'reply'),
              ),
            if (!message.deleted)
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
            ListTile(
              leading: Icon(Icons.delete_outline_rounded, color: Theme.of(context).colorScheme.error),
              title: Text('Delete', style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onTap: () => Navigator.pop(context, 'delete'),
            ),
            const SizedBox(height: Space.sm),
          ],
        ),
      ),
    );
    if (!mounted) return;
    switch (action) {
      case 'reply':
        _startReply(message);
      case 'copy':
        await Clipboard.setData(ClipboardData(text: message.content));
        _toast('Copied');
      case 'retry':
        _store.retry(message);
      case 'delete':
        await _confirmDelete(message);
    }
  }

  Future<void> _confirmDelete(ChatMessage message) async {
    final forEveryone = _store.canDeleteForEveryone(message);
    final choice = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete message?'),
        content: Text(
          forEveryone
              ? 'Delete for everyone removes it from both phones.'
              : 'It will be removed from this phone only.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
          TextButton(onPressed: () => Navigator.pop(context, 'me'), child: const Text('Delete for me')),
          if (forEveryone)
            TextButton(
              onPressed: () => Navigator.pop(context, 'everyone'),
              child: const Text('Delete for everyone'),
            ),
        ],
      ),
    );
    if (choice == null || !mounted) return;
    try {
      if (choice == 'everyone') {
        await _store.deleteForEveryone(message);
      } else {
        await _store.deleteForMe(message);
      }
      if (_replyTo?.clientId == message.clientId) setState(() => _replyTo = null);
    } catch (e) {
      _toast(e is ApiException ? e.message : "Couldn't delete. Check your connection.");
    }
  }

  void _toast(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), duration: const Duration(seconds: 2)),
    );
  }

  /// Scroll to the quoted message and flash it.
  Future<void> _jumpToMessage(String messageId) async {
    final loaded = _store.messagesFor(widget.conversationId).any((m) => m.id == messageId);
    if (!loaded) {
      _toast('Scroll up to find the original message');
      return;
    }
    // Older bubbles are only built once near the screen: scroll up until it is.
    for (var i = 0; i < 40 && _bubbleKeys[messageId]?.currentContext == null; i++) {
      if (!_scroll.hasClients) return;
      final position = _scroll.position;
      if (position.pixels >= position.maxScrollExtent) break;
      _scroll.jumpTo((position.pixels + position.viewportDimension * 0.8).clamp(0, position.maxScrollExtent));
      await WidgetsBinding.instance.endOfFrame;
    }
    final target = _bubbleKeys[messageId]?.currentContext;
    if (target == null || !target.mounted) return;
    await Scrollable.ensureVisible(target, alignment: 0.5, duration: Motion.medium, curve: Curves.easeOutCubic);
    if (!mounted) return;
    setState(() => _highlighted = messageId);
    _highlightTimer?.cancel();
    _highlightTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) setState(() => _highlighted = null);
    });
  }

  @override
  void dispose() {
    _stopTyping();
    _highlightTimer?.cancel();
    if (_watchedUser != null) _store.unwatchPresence(_watchedUser!);
    _store.removeListener(_closeIfDeleted);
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
        if (_watchedUser == null && !_groupLoaded && chat != null) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _watchOtherPerson());
        }
        final other = chat?.otherUser;
        final isGroup = chat?.isGroup ?? false;
        final group = isGroup ? _store.groupOf(widget.conversationId) : null;
        final presence = other == null ? null : _store.presenceOf(other.id);
        final blocked = other != null && BlockList.instance.isBlocked(other.id);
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
                  : isGroup
                      ? () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => GroupInfoScreen(store: _store, conversationId: chat.id),
                            ),
                          )
                      : () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => ProfileScreen(
                                user: other!,
                                calls: widget.calls,
                                onMessage: () => Navigator.of(context).pop(),
                              ),
                            ),
                          ),
              child: Row(
                children: [
                  if (isGroup)
                    const GroupAvatar(size: 40)
                  else
                    Avatar(name: title, size: 40, imageUrl: other?.avatarUrl),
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
                              : isGroup
                                  ? Text(
                                      _groupSubtitle(chat!, group),
                                      key: const ValueKey('members'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.onSurfaceVariant),
                                    )
                                  : presence?.online == true && !blocked
                                  ? Text(
                                      'online',
                                      key: const ValueKey('online'),
                                      style: theme.textTheme.bodySmall?.copyWith(color: scheme.primary),
                                    )
                                  : Text(
                                      chat == null
                                          ? ''
                                          : presence?.lastSeenAt != null && !blocked
                                              ? lastSeenLabel(presence!.lastSeenAt!)
                                              : '@${other?.username ?? ''}',
                                      key: ValueKey('status-${presence?.lastSeenAt}'),
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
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
              if (other != null)
                IconButton(
                  tooltip: 'Video call ${chat!.title}',
                  icon: const Icon(Icons.videocam_outlined),
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    widget.calls.start(CallPeer(id: other.id, name: chat.title), video: true);
                  },
                ),
              if (other != null)
                IconButton(
                  tooltip: 'Call ${chat!.title}',
                  icon: const Icon(Icons.call_outlined),
                  onPressed: () {
                    HapticFeedback.selectionClick();
                    widget.calls.start(CallPeer(id: other.id, name: chat.title));
                  },
                ),
              if (isGroup)
                IconButton(
                  tooltip: 'Group info',
                  icon: const Icon(Icons.info_outline_rounded),
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => GroupInfoScreen(store: _store, conversationId: widget.conversationId),
                    ),
                  ),
                ),
              if (chat != null)
                PopupMenuButton<String>(
                  tooltip: 'More',
                  onSelected: (_) async {
                    final navigator = Navigator.of(context);
                    if (await confirmDeleteChat(context, _store, chat)) {
                      navigator.popUntil((route) => route.isFirst);
                    }
                  },
                  itemBuilder: (_) => [
                    PopupMenuItem(value: 'delete', child: Text(isGroup ? 'Delete group' : 'Delete chat')),
                  ],
                ),
              const SizedBox(width: Space.xs),
            ],
          ),
          body: Column(
            children: [
              ConnectionBanner(realtime: widget.realtime, pending: _store.pendingCount, peerId: other?.id),
              if (other != null) _KeyChangedBanner(user: other),
              Expanded(
                child: messages.isEmpty
                    ? Center(
                        child: SingleChildScrollView(
                          child: EmptyState(
                            icon: Icons.waving_hand_outlined,
                            title: isGroup ? 'Say hi to the group' : 'Say hi to $title',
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
                              final bubble = _Bubble(
                                key: message.id == null
                                    ? null
                                    : _bubbleKeys.putIfAbsent(message.id!, () => GlobalKey()),
                                message: message,
                                mine: message.senderId == _store.myId,
                                otherName: title,
                                senderName: isGroup && message.senderId != _store.myId
                                    ? _store.senderName(widget.conversationId, message.senderId)
                                    : null,
                                myId: _store.myId,
                                store: _store,
                                highlighted: message.id != null && message.id == _highlighted,
                                firstInGroup: row.first,
                                lastInGroup: row.last,
                                onRetry: () => _store.retry(message),
                                onLongPress: () => _showActions(message),
                                onQuoteTap: message.replyTo == null
                                    ? null
                                    : () => _jumpToMessage(message.replyTo!.id),
                              );
                              if (blocked || !_canReply(message)) return bubble;
                              return _SwipeToReply(
                                key: ValueKey('swipe-${message.clientId}'),
                                onReply: () => _startReply(message),
                                child: bubble,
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
                _BlockedBar(name: title, onUnblock: () => BlockList.instance.unblock(other.id))
              else
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    AnimatedSize(
                      duration: Motion.fast,
                      child: _replyTo == null
                          ? const SizedBox(width: double.infinity)
                          : _ReplyBar(
                              name: _replyTo!.senderId == _store.myId ? 'yourself' : title,
                              text: _replyTo!.preview,
                              onClose: () => setState(() => _replyTo = null),
                            ),
                    ),
                    _Composer(
                      controller: _input,
                      hasText: _hasText,
                      onChanged: _onTextChanged,
                      onSend: _send,
                      onAttach: _attach,
                    ),
                  ],
                ),
            ],
          ),
        );
      },
    );
  }

  /// Messages with a header for each day, and grouping of consecutive
  /// messages from the same person.
  /// "You, Alice, Bob" (or the member count until the list loads).
  String _groupSubtitle(ConversationSummary chat, GroupDetail? group) {
    if (group == null) return '${chat.memberCount ?? ''} members'.trim();
    final names = [
      for (final m in group.members)
        if (m.user.id != _store.myId) m.user.displayName ?? m.user.username,
    ];
    return ['You', ...names].join(', ');
  }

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
    super.key,
    required this.message,
    required this.mine,
    required this.otherName,
    this.senderName,
    required this.myId,
    required this.store,
    required this.highlighted,
    required this.firstInGroup,
    required this.lastInGroup,
    required this.onRetry,
    required this.onLongPress,
    this.onQuoteTap,
  });

  final ChatMessage message;
  final bool mine;
  final String otherName;

  /// Groups: who sent it (not shown on your own messages).
  final String? senderName;
  final String myId;
  final ChatStore store;
  final bool highlighted;
  final bool firstInGroup;
  final bool lastInGroup;
  final VoidCallback onRetry;
  final VoidCallback onLongPress;
  final VoidCallback? onQuoteTap;

  /// With a name on top, size the bubble to its content (the name row
  /// would otherwise stretch it to full width).
  Widget _fitIfNamed(Widget column) =>
      senderName != null && firstInGroup ? IntrinsicWidth(child: column) : column;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final failed = message.status == MessageStatus.failed;
    final deleted = message.deleted;
    final foreground = mine ? Colors.white : scheme.onSurface;
    final quote = message.replyTo;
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
          child: AnimatedContainer(
            duration: Motion.medium,
            constraints: BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.78),
            padding: const EdgeInsets.fromLTRB(14, 9, 10, 6),
            foregroundDecoration: BoxDecoration(
              color: highlighted ? scheme.primary.withValues(alpha: 0.22) : Colors.transparent,
              borderRadius: radius,
            ),
            decoration: BoxDecoration(
              gradient: mine && !deleted ? Brand.gradient : null,
              color: mine && !deleted
                  ? null
                  : deleted
                      ? scheme.surfaceContainerLow
                      : scheme.surfaceContainerHigh,
              border: deleted ? Border.all(color: scheme.outlineVariant) : null,
              borderRadius: radius,
            ),
            child: _fitIfNamed(Column(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (senderName != null && firstInGroup)
                  Align(
                    alignment: Alignment.centerLeft,
                    child: Padding(
                      padding: const EdgeInsets.only(bottom: 2),
                      child: Text(
                        senderName!,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.labelMedium?.copyWith(
                              fontWeight: FontWeight.w600,
                              color: personColor(message.senderId, Theme.of(context).brightness),
                            ),
                      ),
                    ),
                  ),
                if (quote != null && !deleted)
                  _Quote(
                    quote: quote,
                    name: quote.senderId == myId
                        ? 'You'
                        : senderName != null
                            ? store.senderName(message.conversationId, quote.senderId)
                            : otherName,
                    onMine: mine,
                    onTap: onQuoteTap,
                  ),
                if (deleted)
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(Icons.block_rounded, size: 15, color: scheme.onSurfaceVariant),
                      const SizedBox(width: 6),
                      Flexible(
                        child: Text(
                          mine ? 'You deleted this message' : 'This message was deleted',
                          style: TextStyle(
                            color: scheme.onSurfaceVariant,
                            fontSize: 14.5,
                            fontStyle: FontStyle.italic,
                          ),
                        ),
                      ),
                    ],
                  )
                else ...[
                  if (message.media != null)
                    Padding(
                      padding: EdgeInsets.only(bottom: message.content.isEmpty ? 2 : 6),
                      child: MediaView(message: message, store: store, mine: mine),
                    ),
                  if (message.content.isNotEmpty)
                    Text(
                      message.content,
                      style: TextStyle(color: foreground, fontSize: 15.5, height: 1.3),
                    ),
                ],
                const SizedBox(height: 3),
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      clockTime(message.createdAt),
                      style: TextStyle(
                        color: (deleted ? scheme.onSurfaceVariant : foreground).withValues(alpha: 0.72),
                        fontSize: 11,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    if (mine && !deleted) ...[
                      const SizedBox(width: 4),
                      _Ticks(status: message.status, color: foreground.withValues(alpha: 0.8)),
                    ],
                    if (!mine && Identity.instance.check(message) == SignatureCheck.invalid) ...[
                      const SizedBox(width: 4),
                      Tooltip(
                        message: "Couldn't confirm who sent this",
                        child: Icon(
                          Icons.gpp_maybe_rounded,
                          key: const ValueKey('unverified-sender'),
                          size: 14,
                          color: scheme.error,
                          semanticLabel: "Couldn't confirm who sent this",
                        ),
                      ),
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
            )),
          ),
        ),
      ),
    );
  }
}

/// The quoted message inside a reply bubble. Tap to jump to it.
class _Quote extends StatelessWidget {
  const _Quote({required this.quote, required this.name, required this.onMine, this.onTap});

  final ReplyPreview quote;
  final String name;
  final bool onMine;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final accent = onMine ? Colors.white : scheme.primary;
    final text = onMine ? Colors.white.withValues(alpha: 0.85) : scheme.onSurfaceVariant;
    return GestureDetector(
      onTap: onTap,
      child: Container(
        margin: const EdgeInsets.only(bottom: 6),
        padding: const EdgeInsets.fromLTRB(10, 6, 10, 6),
        decoration: BoxDecoration(
          color: onMine ? Colors.white.withValues(alpha: 0.16) : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(10),
          border: Border(left: BorderSide(color: accent, width: 3)),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(name, style: TextStyle(color: accent, fontWeight: FontWeight.w700, fontSize: 12.5)),
            const SizedBox(height: 1),
            Text(
              quote.hidden
                  ? 'Message not available'
                  : quote.deleted
                      ? 'This message was deleted'
                      : quote.preview,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: text,
                fontSize: 13.5,
                fontStyle: quote.deleted || quote.hidden ? FontStyle.italic : FontStyle.normal,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Drag a bubble to the right to answer it (it springs back).
class _SwipeToReply extends StatefulWidget {
  const _SwipeToReply({super.key, required this.onReply, required this.child});

  final VoidCallback onReply;
  final Widget child;

  @override
  State<_SwipeToReply> createState() => _SwipeToReplyState();
}

class _SwipeToReplyState extends State<_SwipeToReply> with SingleTickerProviderStateMixin {
  static const _trigger = 64.0;
  static const _max = 90.0;
  late final AnimationController _back;
  double _dx = 0;
  double _from = 0;
  bool _armed = false;

  @override
  void initState() {
    super.initState();
    _back = AnimationController(vsync: this, duration: Motion.fast)
      ..addListener(() => setState(() => _dx = _from * (1 - _back.value)));
  }

  void _update(DragUpdateDetails d) {
    setState(() => _dx = (_dx + d.delta.dx).clamp(0, _max));
    final armed = _dx >= _trigger;
    if (armed && !_armed) HapticFeedback.selectionClick();
    _armed = armed;
  }

  void _end([DragEndDetails? _]) {
    if (_armed) widget.onReply();
    _armed = false;
    _from = _dx;
    _back.forward(from: 0);
  }

  @override
  void dispose() {
    _back.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final progress = (_dx / _trigger).clamp(0.0, 1.0);
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onHorizontalDragUpdate: _update,
      onHorizontalDragEnd: _end,
      onHorizontalDragCancel: _end,
      child: Stack(
        alignment: Alignment.centerLeft,
        children: [
          if (_dx > 0)
            Positioned(
              left: 4,
              child: Opacity(
                opacity: progress,
                child: Transform.scale(
                  scale: 0.6 + 0.4 * progress,
                  child: CircleAvatar(
                    radius: 15,
                    backgroundColor: scheme.surfaceContainerHigh,
                    child: Icon(Icons.reply_rounded, size: 18, color: scheme.primary),
                  ),
                ),
              ),
            ),
          Transform.translate(offset: Offset(_dx, 0), child: widget.child),
        ],
      ),
    );
  }
}

/// Shown at the top of a chat when the other person's key changed (new
/// phone or reinstall), like WhatsApp's "security code changed".
class _KeyChangedBanner extends StatelessWidget {
  const _KeyChangedBanner({required this.user});

  final PingMeUser user;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Identity.instance,
      builder: (context, _) {
        if (!Identity.instance.keyChanged(user.id)) return const SizedBox.shrink();
        final scheme = Theme.of(context).colorScheme;
        return Material(
          color: scheme.secondaryContainer,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(Space.lg, Space.sm, Space.xs, Space.sm),
            child: Row(
              children: [
                Icon(Icons.shield_outlined, size: 20, color: scheme.onSecondaryContainer),
                const SizedBox(width: Space.md),
                Expanded(
                  child: Text(
                    "${user.name}'s security code changed. This happens when they reinstall PingMe or use a new phone.",
                    style: TextStyle(color: scheme.onSecondaryContainer, fontSize: 13),
                  ),
                ),
                TextButton(
                  onPressed: () => Navigator.of(context).push(
                    MaterialPageRoute(builder: (_) => SecurityCodeScreen(user: user)),
                  ),
                  child: const Text('View'),
                ),
                IconButton(
                  tooltip: 'Dismiss',
                  visualDensity: VisualDensity.compact,
                  icon: Icon(Icons.close_rounded, size: 18, color: scheme.onSecondaryContainer),
                  onPressed: () => Identity.instance.dismissKeyChange(user.id),
                ),
              ],
            ),
          ),
        );
      },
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
      MessageStatus.read => (Icons.done_all, Brand.lime, 'Read'),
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
    required this.onAttach,
  });

  final TextEditingController controller;
  final bool hasText;
  final ValueChanged<String> onChanged;
  final VoidCallback onSend;
  final VoidCallback onAttach;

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
          padding: const EdgeInsets.fromLTRB(Space.xs, Space.sm, Space.sm, Space.sm),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              IconButton(
                tooltip: 'Send a photo or PDF',
                onPressed: onAttach,
                icon: Icon(Icons.attach_file_rounded, color: scheme.onSurfaceVariant),
              ),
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


/// "Replying to Bob" strip above the message box.
class _ReplyBar extends StatelessWidget {
  const _ReplyBar({required this.name, required this.text, required this.onClose});

  final String name;
  final String text;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.fromLTRB(Space.md, Space.sm, Space.xs, 0),
      color: scheme.surface,
      child: Container(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        decoration: BoxDecoration(
          color: scheme.surfaceContainerHigh,
          borderRadius: BorderRadius.circular(Radii.sm),
          border: Border(left: BorderSide(color: scheme.primary, width: 3)),
        ),
        child: Row(
          children: [
            Icon(Icons.reply_rounded, size: 18, color: scheme.primary),
            const SizedBox(width: Space.sm),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Replying to $name',
                    style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w700, fontSize: 12.5),
                  ),
                  Text(text, maxLines: 1, overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: scheme.onSurfaceVariant, fontSize: 13.5)),
                ],
              ),
            ),
            IconButton(
              tooltip: 'Cancel reply',
              visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close_rounded, size: 20),
              onPressed: onClose,
            ),
          ],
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
