import 'package:flutter/material.dart';

import '../../services/api/api_client.dart';
import '../../services/chat/chat_models.dart';
import '../../services/chat/chat_store.dart';

/// Long-press on a chat in the list: one action, Delete chat / Delete group.
Future<void> showChatActions(BuildContext context, ChatStore store, ConversationSummary chat) async {
  final scheme = Theme.of(context).colorScheme;
  final delete = await showModalBottomSheet<bool>(
    context: context,
    showDragHandle: true,
    builder: (context) => SafeArea(
      child: ListTile(
        leading: Icon(Icons.delete_outline_rounded, color: scheme.error),
        title: Text(chat.isGroup ? 'Delete group' : 'Delete chat', style: TextStyle(color: scheme.error)),
        onTap: () => Navigator.of(context).pop(true),
      ),
    ),
  );
  if (delete == true && context.mounted) await confirmDeleteChat(context, store, chat);
}

/// Ask, then delete the chat from my phones (a group: leave it). True if deleted.
Future<bool> confirmDeleteChat(BuildContext context, ChatStore store, ConversationSummary chat) {
  return _confirmAndRun(
    context,
    title: chat.isGroup ? 'Delete ${chat.title}?' : 'Delete chat with ${chat.title}?',
    body: chat.isGroup
        ? "You'll leave the group and it will be removed from your phones."
        : 'Messages are removed from your phones only. ${chat.title} keeps theirs.',
    run: () => store.deleteChat(chat.id),
  );
}

/// Admins: ask, then delete the group for every member. True if deleted.
Future<bool> confirmDeleteGroupForEveryone(
  BuildContext context,
  ChatStore store,
  String conversationId,
  String title,
) {
  return _confirmAndRun(
    context,
    title: 'Delete $title for everyone?',
    body: 'The group and all its messages are removed for every member.',
    run: () => store.deleteGroupForEveryone(conversationId),
  );
}

Future<bool> _confirmAndRun(
  BuildContext context, {
  required String title,
  required String body,
  required Future<void> Function() run,
}) async {
  final scheme = Theme.of(context).colorScheme;
  final ok = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(title),
      content: Text(body),
      actions: [
        TextButton(onPressed: () => Navigator.of(context).pop(false), child: const Text('Cancel')),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: scheme.error, foregroundColor: scheme.onError),
          onPressed: () => Navigator.of(context).pop(true),
          child: const Text('Delete'),
        ),
      ],
    ),
  );
  if (ok != true || !context.mounted) return false;
  final messenger = ScaffoldMessenger.maybeOf(context);
  try {
    await run();
    return true;
  } catch (e) {
    messenger?.showSnackBar(SnackBar(
      content: Text(
        e is ApiException && e.message.isNotEmpty ? e.message : "Couldn't delete. Check your connection.",
      ),
    ));
    return false;
  }
}
