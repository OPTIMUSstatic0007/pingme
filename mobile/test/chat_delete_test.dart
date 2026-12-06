import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/services/chat/chat_cache.dart';
import 'package:pingme/services/chat/chat_models.dart';
import 'package:pingme/services/chat/chat_store.dart';
import 'delete_api.dart';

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

  test('an older chat list arriving late does not wipe a chat the newer one has', () async {
    api.holdLists = true;
    final older = store.loadConversations(); // asked before the group existed
    final newer = store.loadConversations();
    final withoutGroup = api.listed().where((c) => c.id != tripId).toList();

    api.pending[1].complete(api.listed()); // newer answer first
    await newer;
    api.pending[0].complete(withoutGroup); // then the stale one
    await older;

    expect(listed(), contains(tripId));
    expect(store.messagesFor(tripId), isNotEmpty);
  });

  test('a chat still loading when it is deleted is not written back', () async {
    final late = Completer<List<ChatMessage>>();
    api.holdMessages = late;
    final opening = store.open(chat);

    await store.deleteChat(chat);
    late.complete([ChatMessage.fromJson((incoming('m9', chat)['payload'] as Map)['message'] as Map<String, dynamic>)]);
    await opening;
    await store.saveNow();

    expect(store.messagesFor(chat), isEmpty);
    expect((await cache.load()).messages.containsKey(chat), isFalse);
  });

  test('a hidden quote comes through and survives the phone copy', () {
    final quote = ReplyPreview.fromJson({'id': 'q1', 'sender_id': bob, 'content': '', 'hidden': true});
    expect(quote.hidden, isTrue);
    expect(ReplyPreview.fromJson(quote.toJson()).hidden, isTrue);
    expect(ReplyPreview.fromJson({'id': 'q2', 'sender_id': bob, 'content': 'hi'}).hidden, isFalse);
  });
}
