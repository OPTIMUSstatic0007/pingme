import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/services/auth/auth_service.dart';
import 'package:pingme/services/chat/chat_api.dart';
import 'package:pingme/services/chat/chat_cache.dart';
import 'package:pingme/services/chat/chat_models.dart';
import 'package:pingme/services/chat/chat_store.dart';
import 'no_group_api.dart';

const me = 'me-id';
const bob = 'bob-id';
const chat = 'chat-1';
const tripId = 'group-1';

/// A 1:1 chat with Bob and a group, until they are deleted.
class DeleteApi with NoGroupApi implements ChatApi {
  final calls = <String>[];
  bool chatListed = true;
  bool groupListed = true;

  @override
  Future<List<ConversationSummary>> conversations() async => [
        if (chatListed)
          ConversationSummary(
            id: chat,
            otherUser: PingMeUser(id: bob, username: 'bob'),
            updatedAt: DateTime(2026, 1, 2),
          ),
        if (groupListed)
          ConversationSummary(id: tripId, kind: 'group', groupTitle: 'Trip', updatedAt: DateTime(2026, 1, 1)),
      ];

  @override
  Future<GroupDetail> group(String conversationId) async => GroupDetail(id: tripId, title: 'Trip', members: []);

  @override
  Future<void> deleteChat(String conversationId) async => calls.add('deleteChat $conversationId');

  @override
  Future<void> deleteGroup(String conversationId) async => calls.add('deleteGroup $conversationId');

  /// What the server returns when a chat is opened.
  final history = <String, List<ChatMessage>>{};

  @override
  Future<List<ChatMessage>> messages(String conversationId, {String? before, int limit = 50}) async =>
      history[conversationId] ?? [];
  @override
  Future<String> startConversation(String username) async => chat;
  @override
  Future<void> deleteMessage(String messageId, {required bool forEveryone}) async {}
  @override
  Future<MediaInfo> uploadMedia(String conversationId, Uint8List bytes, {String? name}) =>
      throw UnimplementedError();
  @override
  Future<Uint8List> downloadMedia(String mediaId) => throw UnimplementedError();
}

Map<String, dynamic> incoming(String id, String conversationId, {String content = 'hi'}) => {
      'type': 'chat.message',
      'payload': {
        'message': {
          'id': id,
          'conversation_id': conversationId,
          'sender_id': bob,
          'content': content,
          'client_id': null,
          'created_at': DateTime.now().toUtc().toIso8601String(),
          'delivered_at': null,
          'read_at': null,
        },
      },
    };

void main() {
  late DeleteApi api;
  late MemoryChatCache cache;
  late List<Map<String, dynamic>> frames;
  late bool online;
  late ChatStore store;

  setUp(() async {
    api = DeleteApi();
    cache = MemoryChatCache();
    frames = [];
    online = false;
    store = ChatStore(
      api: api,
      myId: me,
      cache: cache,
      sendFrame: (frame) {
        if (!online) return false;
        frames.add(frame);
        return true;
      },
    );
    await store.loadConversations();
    await store.open(chat);
    await store.open(tripId);
    store.handleEvent(incoming('m1', chat));
    store.handleEvent(incoming('g1', tripId));
    expect(store.messagesFor(chat), isNotEmpty);
    expect(store.messagesFor(tripId), isNotEmpty);
  });

  List<String> listed() => store.conversations.map((c) => c.id).toList();

  test('deleteChat removes the chat, its messages and its unsent messages', () async {
    store.send(chat, 'not sent yet');
    expect(store.pendingCount, 1);

    await store.deleteChat(chat);

    expect(api.calls, ['deleteChat $chat']);
    expect(listed(), [tripId]);
    expect(store.messagesFor(chat), isEmpty);
    expect(store.pendingCount, 0);
    online = true;
    store.flushOutbox();
    expect(frames.where((f) => f['type'] == 'chat.send'), isEmpty);
  });

  test('deleteGroupForEveryone calls the group endpoint and forgets the group', () async {
    await store.deleteGroupForEveryone(tripId);

    expect(api.calls, ['deleteGroup $tripId']);
    expect(listed(), [chat]);
    expect(store.messagesFor(tripId), isEmpty);
    expect(store.groupOf(tripId), isNull);
  });

  test('chat.cleared and chat.group_deleted events forget the conversation', () {
    store.handleEvent({'type': 'chat.cleared', 'payload': {'conversation_id': chat}});
    store.handleEvent({'type': 'chat.group_deleted', 'payload': {'conversation_id': tripId}});

    expect(listed(), isEmpty);
    expect(store.messagesFor(chat), isEmpty);
    expect(store.messagesFor(tripId), isEmpty);
  });

  test('a new message after a delete brings the chat back', () async {
    await store.deleteChat(chat);

    final back = incoming('m2', chat, content: 'back');
    store.handleEvent(back);
    await pumpEventQueue();
    expect(listed(), contains(chat));

    // Opening it shows only what the server still has for me.
    api.history[chat] = [ChatMessage.fromJson((back['payload'] as Map)['message'] as Map<String, dynamic>)];
    await store.open(chat);
    expect(store.messagesFor(chat).map((m) => m.content), ['back']);
  });

  test('loadConversations drops chats the server no longer returns', () async {
    api.groupListed = false; // deleted while this phone was offline

    await store.loadConversations();

    expect(listed(), [chat]);
    expect(store.messagesFor(tripId), isEmpty);
    expect(store.groupOf(tripId), isNull);
  });

  test('the phone copy is saved after a delete', () async {
    await store.deleteChat(chat);

    final saved = await cache.load();
    expect(saved.conversations.map((c) => c.id), [tripId]);
    expect(saved.messages.containsKey(chat), isFalse);
  });
}
