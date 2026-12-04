import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../services/auth/auth_service.dart';
import '../services/call/call_controller.dart';
import '../services/chat/chat_models.dart';
import '../services/chat/chat_store.dart';
import '../services/realtime/realtime_service.dart';
import '../ui/theme.dart';
import '../ui/widgets.dart';
import 'chat_screen.dart';
import 'group_screens.dart';
import 'widgets/connection_banner.dart';
import 'widgets/time_label.dart';

/// Chats tab: search, then your chats, newest first.
class ChatListScreen extends StatefulWidget {
  const ChatListScreen({
    super.key,
    required this.auth,
    required this.realtime,
    required this.store,
    required this.calls,
  });

  final AuthService auth;
  final RealtimeService realtime;
  final ChatStore store;
  final CallController calls;

  @override
  State<ChatListScreen> createState() => _ChatListScreenState();
}

class _ChatListScreenState extends State<ChatListScreen> {
  final _search = TextEditingController();
  String _query = '';

  ChatStore get store => widget.store;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  Future<void> _newChat() async {
    final username = await showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      builder: (context) => const _NewChatSheet(),
    );
    if (username == null || username.isEmpty || !mounted) return;
    try {
      final id = await store.startConversation(username);
      if (mounted) _openChat(id);
    } on AuthFailure catch (e) {
      _snack('@$username: ${e.message}');
    } catch (_) {
      _snack('Could not start a chat with @$username');
    }
  }

  Future<void> _newGroup() async {
    final id = await Navigator.of(context).push<String>(
      MaterialPageRoute(builder: (_) => GroupPeopleScreen.create(store: store)),
    );
    if (id != null && mounted) _openChat(id);
  }

  void _openChat(String conversationId) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          conversationId: conversationId,
          store: store,
          realtime: widget.realtime,
          calls: widget.calls,
        ),
      ),
    );
  }

  void _snack(String text) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));
  }

  bool _matches(ConversationSummary chat) {
    if (_query.isEmpty) return true;
    final q = _query.toLowerCase();
    return chat.title.toLowerCase().contains(q) ||
        (chat.otherUser?.username.toLowerCase().contains(q) ?? false);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 64,
        title: Text('Chats', style: theme.textTheme.headlineMedium),
        actions: [
          IconButton(
            tooltip: 'New group',
            icon: const Icon(Icons.group_add_outlined),
            onPressed: _newGroup,
          ),
          const SizedBox(width: Space.xs),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _newChat,
        icon: const Icon(Icons.edit_outlined),
        label: const Text('New chat'),
      ),
      body: ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final all = store.conversations;
          final chats = all.where(_matches).toList();
          return Column(
            children: [
              ConnectionBanner(realtime: widget.realtime, pending: store.pendingCount),
              if (all.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.fromLTRB(Space.lg, Space.xs, Space.lg, Space.sm),
                  child: TextField(
                    controller: _search,
                    onChanged: (v) => setState(() => _query = v.trim()),
                    textInputAction: TextInputAction.search,
                    decoration: InputDecoration(
                      hintText: 'Search chats',
                      prefixIcon: const Icon(Icons.search_rounded),
                      isDense: true,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(Radii.pill),
                        borderSide: BorderSide.none,
                      ),
                      enabledBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(Radii.pill),
                        borderSide: BorderSide.none,
                      ),
                      focusedBorder: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(Radii.pill),
                        borderSide: BorderSide(color: theme.colorScheme.primary, width: 1.5),
                      ),
                      suffixIcon: _query.isEmpty
                          ? null
                          : IconButton(
                              tooltip: 'Clear search',
                              icon: const Icon(Icons.close_rounded),
                              onPressed: () {
                                _search.clear();
                                setState(() => _query = '');
                              },
                            ),
                    ),
                  ),
                ),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: store.loadConversations,
                  child: all.isEmpty
                      ? ListView(
                          children: [
                            const SizedBox(height: 80),
                            store.loadingConversations
                                ? const Center(child: CircularProgressIndicator(strokeWidth: 2.5))
                                : EmptyState(
                                    icon: Icons.forum_outlined,
                                    title: 'No chats yet',
                                    message: 'Start a chat with someone by their PingMe username.',
                                    action: FilledButton.icon(
                                      onPressed: _newChat,
                                      icon: const Icon(Icons.person_add_alt_1_rounded),
                                      label: const Text('Find someone'),
                                    ),
                                  ),
                          ],
                        )
                      : chats.isEmpty
                          ? ListView(
                              children: [
                                const SizedBox(height: 60),
                                EmptyState(
                                  icon: Icons.search_off_rounded,
                                  title: 'No matches',
                                  message: 'Nobody called "$_query" in your chats.',
                                ),
                              ],
                            )
                          : ListView.builder(
                              padding: const EdgeInsets.only(bottom: 96),
                              itemCount: chats.length,
                              itemBuilder: (context, i) => _ChatTile(
                                chat: chats[i],
                                myId: store.myId,
                                senderName: chats[i].isGroup
                                    ? (id) => store.senderName(chats[i].id, id)
                                    : null,
                                typing: store.isTyping(chats[i].id),
                                onTap: () => _openChat(chats[i].id),
                              ),
                            ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _ChatTile extends StatelessWidget {
  const _ChatTile({
    required this.chat,
    required this.myId,
    this.senderName,
    required this.typing,
    required this.onTap,
  });

  final ConversationSummary chat;
  final String myId;

  /// Groups: the name for a sender id, shown before the last message.
  final String Function(String userId)? senderName;
  final bool typing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final last = chat.lastMessage;
    final mine = last != null && last.senderId == myId;
    final preview = typing
        ? 'typing…'
        : last == null
            ? 'Say hi 👋'
            : last.deleted
                ? (mine ? 'You deleted this message' : 'This message was deleted')
                : senderName == null
                    ? last.preview
                    : '${mine ? 'You' : senderName!(last.senderId)}: ${last.preview}';
    final unread = chat.unreadCount > 0;

    return InkWell(
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: Space.lg, vertical: 10),
        child: Row(
          children: [
            if (chat.isGroup)
              const GroupAvatar(size: 52)
            else
              Avatar(name: chat.title, size: 52, imageUrl: chat.otherUser?.avatarUrl),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          chat.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleMedium?.copyWith(
                            fontWeight: unread ? FontWeight.w800 : FontWeight.w600,
                          ),
                        ),
                      ),
                      if (last != null)
                        Text(
                          shortTime(last.createdAt),
                          style: theme.textTheme.labelSmall?.copyWith(
                            color: unread ? scheme.primary : scheme.onSurfaceVariant,
                            fontWeight: unread ? FontWeight.w700 : FontWeight.w500,
                          ),
                        ),
                    ],
                  ),
                  const SizedBox(height: 3),
                  Row(
                    children: [
                      if (mine && !typing) ...[
                        Icon(
                          last.status == MessageStatus.read
                              ? Icons.done_all_rounded
                              : last.status == MessageStatus.delivered
                                  ? Icons.done_all_rounded
                                  : last.status == MessageStatus.pending
                                      ? Icons.schedule_rounded
                                      : Icons.check_rounded,
                          size: 16,
                          color: last.status == MessageStatus.read ? scheme.primary : scheme.onSurfaceVariant,
                        ),
                        const SizedBox(width: 3),
                      ],
                      Expanded(
                        child: Text(
                          preview,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.bodyMedium?.copyWith(
                            color: typing
                                ? scheme.primary
                                : unread
                                    ? scheme.onSurface
                                    : scheme.onSurfaceVariant,
                            fontStyle: typing ? FontStyle.italic : null,
                            fontWeight: unread ? FontWeight.w600 : null,
                          ),
                        ),
                      ),
                      if (unread) ...[
                        const SizedBox(width: Space.sm),
                        CountPill(count: chat.unreadCount),
                      ],
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Bottom sheet: type a username to start a chat.
class _NewChatSheet extends StatefulWidget {
  const _NewChatSheet();

  @override
  State<_NewChatSheet> createState() => _NewChatSheetState();
}

class _NewChatSheetState extends State<_NewChatSheet> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final name = _controller.text.trim().replaceFirst('@', '');
    if (name.isEmpty) return;
    HapticFeedback.lightImpact();
    Navigator.of(context).pop(name);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: EdgeInsets.fromLTRB(
        Space.xl,
        0,
        Space.xl,
        MediaQuery.viewInsetsOf(context).bottom + Space.xl,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text('New chat', style: theme.textTheme.headlineSmall),
          const SizedBox(height: Space.xs),
          Text(
            'Ask your friend for their PingMe username.',
            style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant),
          ),
          const SizedBox(height: Space.lg),
          TextField(
            controller: _controller,
            autofocus: true,
            autocorrect: false,
            textInputAction: TextInputAction.go,
            decoration: const InputDecoration(
              hintText: 'username',
              prefixIcon: Icon(Icons.alternate_email_rounded),
            ),
            onSubmitted: (_) => _submit(),
          ),
          const SizedBox(height: Space.lg),
          FilledButton(onPressed: _submit, child: const Text('Start chat')),
        ],
      ),
    );
  }
}
