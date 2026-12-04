import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'chat_models.dart';

/// What the phone keeps between app starts.
class ChatSnapshot {
  ChatSnapshot({
    this.conversations = const [],
    this.messages = const {},
    this.outbox = const [],
  });

  final List<ConversationSummary> conversations;

  /// Latest messages per conversation, oldest first.
  final Map<String, List<ChatMessage>> messages;

  /// client_ids of messages not yet confirmed by the server.
  final List<String> outbox;

  bool get isEmpty => conversations.isEmpty && messages.isEmpty;
}

/// Storage for [ChatSnapshot]. An interface so tests can keep it in memory.
abstract class ChatCache {
  Future<ChatSnapshot> load();
  Future<void> save(ChatSnapshot snapshot);
  Future<void> clear();
}

/// JSON file in the app's private storage, one per account.
///
/// Writes go to a temp file that is then renamed over the real one, so a
/// crash mid-write never leaves a half-written cache. A missing or broken
/// file just means "start empty".
class FileChatCache implements ChatCache {
  FileChatCache(Directory directory, String userId)
      : _file = File('${directory.path}${Platform.pathSeparator}chat_cache_$userId.json');

  static const _version = 1;
  static const messagesPerConversation = 200;

  final File _file;

  @override
  Future<ChatSnapshot> load() async {
    try {
      if (!await _file.exists()) return ChatSnapshot();
      final json = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
      if (json['version'] != _version) return ChatSnapshot();
      return ChatSnapshot(
        conversations: [
          for (final c in json['conversations'] as List)
            ConversationSummary.fromCache(c as Map<String, dynamic>),
        ],
        messages: {
          for (final entry in (json['messages'] as Map<String, dynamic>).entries)
            entry.key: [
              for (final m in entry.value as List) ChatMessage.fromCache(m as Map<String, dynamic>),
            ],
        },
        outbox: (json['outbox'] as List).cast<String>(),
      );
    } catch (e) {
      debugPrint('[ChatCache] unreadable cache, starting empty: $e');
      return ChatSnapshot();
    }
  }

  @override
  Future<void> save(ChatSnapshot snapshot) async {
    final json = {
      'version': _version,
      'conversations': [for (final c in snapshot.conversations) c.toJson()],
      'messages': {
        for (final entry in snapshot.messages.entries)
          entry.key: [
            for (final m in _latest(entry.value)) m.toJson(),
          ],
      },
      'outbox': snapshot.outbox,
    };
    final temp = File('${_file.path}.tmp');
    await temp.writeAsString(jsonEncode(json), flush: true);
    await temp.rename(_file.path);
  }

  @override
  Future<void> clear() async {
    for (final f in [_file, File('${_file.path}.tmp')]) {
      if (await f.exists()) await f.delete();
    }
  }

  /// Keep the newest messages, but never drop one that is still unsent.
  static List<ChatMessage> _latest(List<ChatMessage> list) {
    if (list.length <= messagesPerConversation) return list;
    final cut = list.length - messagesPerConversation;
    return [
      ...list.take(cut).where((m) => m.id == null),
      ...list.skip(cut),
    ];
  }
}

class MemoryChatCache implements ChatCache {
  ChatSnapshot stored = ChatSnapshot();
  int saves = 0;

  @override
  Future<ChatSnapshot> load() async => stored;
  @override
  Future<void> save(ChatSnapshot snapshot) async {
    stored = snapshot;
    saves++;
  }

  @override
  Future<void> clear() async => stored = ChatSnapshot();
}
