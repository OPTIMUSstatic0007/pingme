import 'package:flutter/material.dart';

import '../services/auth/auth_service.dart';
import '../services/call/call_controller.dart';
import '../services/chat/chat_models.dart';
import '../services/chat/chat_store.dart';
import '../services/realtime/realtime_service.dart';
import 'calls_screen.dart';
import 'chat_screen.dart';
import 'widgets/connection_banner.dart';
import 'widgets/time_label.dart';

/// Home screen: your chats, newest first.
class ChatListScreen extends StatelessWidget {
  const ChatListScreen({
    super.key,
    required this.auth,
    required this.realtime,
    required this.store,
    required this.calls,
    this.onSignOut,
  });

  final AuthService auth;
  final RealtimeService realtime;
  final ChatStore store;
  final CallController calls;

  /// Signs out (and unregisters this phone from pushes).
  final Future<void> Function()? onSignOut;

  Future<void> _newChat(BuildContext context) async {
    final username = await showDialog<String>(
      context: context,
      builder: (context) => const _UsernameDialog(),
    );
    if (username == null || username.isEmpty || !context.mounted) return;
    try {
      final id = await store.startConversation(username);
      if (context.mounted) _openChat(context, id);
    } on AuthFailure catch (e) {
      if (context.mounted) _snack(context, '@$username: ${e.message}');
    } catch (_) {
      if (context.mounted) _snack(context, 'Could not start a chat with @$username');
    }
  }

  void _openChat(BuildContext context, String conversationId) {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => ChatScreen(
          conversationId: conversationId,
          store: store,
          realtime: realtime,
          calls: calls,
        ),
      ),
    );
  }

  void _snack(BuildContext context, String text) =>
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('PingMe'),
        actions: [
          IconButton(
            tooltip: 'Calls',
            icon: const Icon(Icons.call),
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute(builder: (_) => CallsScreen(auth: auth, calls: calls)),
            ),
          ),
          PopupMenuButton<String>(
            onSelected: (value) async {
              if (value == 'signout') {
                if (onSignOut != null) {
                  await onSignOut!();
                } else {
                  await realtime.stop();
                  await auth.signOut();
                }
              }
            },
            itemBuilder: (_) => [
              PopupMenuItem(
                enabled: false,
                child: Text('Signed in as @${auth.user?.username ?? ''}'),
              ),
              const PopupMenuItem(value: 'signout', child: Text('Sign out')),
            ],
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _newChat(context),
        icon: const Icon(Icons.edit),
        label: const Text('New chat'),
      ),
      body: ListenableBuilder(
        listenable: store,
        builder: (context, _) {
          final chats = store.conversations;
          return Column(
            children: [
              ConnectionBanner(realtime: realtime, pending: store.pendingCount),
              Expanded(
                child: RefreshIndicator(
                  onRefresh: store.loadConversations,
                  child: chats.isEmpty
                      ? ListView(
                          children: [
                            const SizedBox(height: 120),
                            Center(
                              child: Text(
                                store.loadingConversations
                                    ? 'Loading chats…'
                                    : 'No chats yet.\nTap "New chat" and type a username.',
                                textAlign: TextAlign.center,
                              ),
                            ),
                          ],
                        )
                      : ListView.separated(
                          itemCount: chats.length,
                          separatorBuilder: (_, __) => const Divider(height: 1, indent: 72),
                          itemBuilder: (context, i) => _ChatTile(
                            chat: chats[i],
                            myId: store.myId,
                            typing: store.isTyping(chats[i].id),
                            onTap: () => _openChat(context, chats[i].id),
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
    required this.typing,
    required this.onTap,
  });

  final ConversationSummary chat;
  final String myId;
  final bool typing;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final last = chat.lastMessage;
    final preview = typing
        ? 'typing…'
        : last == null
            ? 'Say hi 👋'
            : (last.senderId == myId ? 'You: ' : '') + last.content;
    final unread = chat.unreadCount > 0;

    return ListTile(
      onTap: onTap,
      leading: CircleAvatar(child: Text(chat.title.characters.first.toUpperCase())),
      title: Text(chat.title, style: TextStyle(fontWeight: unread ? FontWeight.bold : null)),
      subtitle: Text(
        preview,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: typing ? theme.colorScheme.primary : null,
          fontStyle: typing ? FontStyle.italic : null,
        ),
      ),
      trailing: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          if (last != null) Text(shortTime(last.createdAt), style: theme.textTheme.bodySmall),
          if (unread) ...[
            const SizedBox(height: 4),
            Badge(label: Text('${chat.unreadCount}')),
          ],
        ],
      ),
    );
  }
}

class _UsernameDialog extends StatefulWidget {
  const _UsernameDialog();

  @override
  State<_UsernameDialog> createState() => _UsernameDialogState();
}

class _UsernameDialogState extends State<_UsernameDialog> {
  final _controller = TextEditingController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    void submit() => Navigator.of(context).pop(_controller.text.trim().replaceFirst('@', ''));
    return AlertDialog(
      title: const Text('New chat'),
      content: TextField(
        controller: _controller,
        autofocus: true,
        decoration: const InputDecoration(labelText: 'Username', prefixText: '@'),
        onSubmitted: (_) => submit(),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(), child: const Text('Cancel')),
        FilledButton(onPressed: submit, child: const Text('Start chat')),
      ],
    );
  }
}
