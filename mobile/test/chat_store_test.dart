import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/services/auth/auth_service.dart';
import 'package:pingme/services/chat/chat_api.dart';
import 'package:pingme/services/chat/chat_models.dart';
import 'package:pingme/services/chat/chat_store.dart';

const me = 'me-id';
const bob = 'bob-id';
const conv = 'conv-1';

class FakeChatApi implements ChatApi {
  List<ConversationSummary> chats = [
    ConversationSummary(
      id: conv,
      otherUser: PingMeUser(id: bob, username: 'bob'),
      updatedAt: DateTime(2026, 1, 1),
    ),
    ConversationSummary(
      id: 'conv-2',
      otherUser: PingMeUser(id: 'carol-id', username: 'carol'),
      updatedAt: DateTime(2026, 1, 2),
    ),
  ];
  List<ChatMessage> history = [];

  @override
  Future<List<ConversationSummary>> conversations() async => chats;

  @override
  Future<List<ChatMessage>> messages(String conversationId, {String? before, int limit = 50}) async =>
      history;

  @override
  Future<String> startConversation(String username) async => conv;
}

Map<String, dynamic> serverMessage(String id, {String sender = bob, String? clientId, String content = 'hi'}) => {
      'id': id,
      'conversation_id': conv,
      'sender_id': sender,
      'content': content,
      'client_id': clientId,
      'created_at': DateTime.now().toUtc().toIso8601String(),
      'delivered_at': null,
      'read_at': null,
    };

void main() {
  late FakeChatApi api;
  late List<Map<String, dynamic>> frames;
  late bool online;
  late ChatStore store;

  setUp(() async {
    api = FakeChatApi();
    frames = [];
    online = false;
    store = ChatStore(
      api: api,
      myId: me,
      sendFrame: (frame) {
        if (!online) return false;
        frames.add(frame);
        return true;
      },
    );
    await store.loadConversations();
  });

  Iterable<Map<String, dynamic>> framesOf(String type) => frames.where((f) => f['type'] == type);

  test('a message typed offline waits, then sends on reconnect and gets ticks', () {
    store.send(conv, 'hello');
    final local = store.messagesFor(conv).single;
    expect(local.status, MessageStatus.pending);
    expect(store.pendingCount, 1);
    expect(frames, isEmpty);

    online = true;
    store.flushOutbox();
    final sent = framesOf('chat.send').single['payload'] as Map;
    expect(sent['client_id'], local.clientId);
    expect(sent['content'], 'hello');

    store.handleEvent({
      'type': 'chat.sent',
      'payload': {'client_id': local.clientId, 'message': serverMessage('m1', sender: me, clientId: local.clientId, content: 'hello')},
    });
    expect(local.status, MessageStatus.sent);
    expect(store.pendingCount, 0);

    store.handleEvent({
      'type': 'chat.delivered',
      'payload': {'conversation_id': conv, 'message_ids': ['m1']},
    });
    expect(local.status, MessageStatus.delivered);

    store.handleEvent({
      'type': 'chat.read',
      'payload': {'conversation_id': conv, 'up_to_message_id': 'm1', 'read_at': DateTime.now().toUtc().toIso8601String()},
    });
    expect(local.status, MessageStatus.read);
  });

  test('resending after a reconnect reuses the same client id', () {
    online = true;
    store.send(conv, 'once');
    store.flushOutbox(); // reconnect before chat.sent arrived
    final ids = framesOf('chat.send').map((f) => (f['payload'] as Map)['client_id']).toSet();
    expect(ids, hasLength(1));
  });

  test('an incoming message is acked as delivered and counted unread', () {
    online = true;
    store.handleEvent({'type': 'chat.message', 'from': bob, 'payload': {'message': serverMessage('m9')}});

    expect((framesOf('chat.delivered').single['payload'] as Map)['message_ids'], ['m9']);
    expect(store.conversation(conv)!.unreadCount, 1);
    expect(store.conversations.first.id, conv, reason: 'newest activity moves to the top');

    // The same message again (e.g. redelivered) is not counted twice.
    store.handleEvent({'type': 'chat.message', 'from': bob, 'payload': {'message': serverMessage('m9')}});
    expect(store.conversation(conv)!.unreadCount, 1);
  });

  test('opening a chat sends a read receipt and clears unread', () async {
    online = true;
    api.history = [ChatMessage.fromJson(serverMessage('m5'))];
    store.conversation(conv)!.unreadCount = 1;

    await store.open(conv);

    final read = framesOf('chat.read').single['payload'] as Map;
    expect(read['up_to_message_id'], 'm5');
    expect(store.conversation(conv)!.unreadCount, 0);

    // While the chat is open, new messages are read straight away.
    store.handleEvent({'type': 'chat.message', 'from': bob, 'payload': {'message': serverMessage('m6')}});
    expect(framesOf('chat.read').last['payload']['up_to_message_id'], 'm6');
    expect(store.conversation(conv)!.unreadCount, 0);
  });

  test('a rejected message is marked failed and can be retried', () {
    online = true;
    store.send(conv, 'x');
    final local = store.messagesFor(conv).single;
    store.handleEvent({
      'type': 'chat.error',
      'payload': {'client_id': local.clientId, 'detail': 'Too many messages. Slow down.'},
    });
    expect(local.status, MessageStatus.failed);
    expect(local.error, 'Too many messages. Slow down.');

    store.retry(local);
    expect(local.status, MessageStatus.pending);
    expect(framesOf('chat.send'), hasLength(2));
  });

  test('typing shows and clears', () {
    store.handleEvent({'type': 'chat.typing', 'from': bob, 'payload': {'conversation_id': conv, 'typing': true}});
    expect(store.isTyping(conv), isTrue);
    store.handleEvent({'type': 'chat.typing', 'from': bob, 'payload': {'conversation_id': conv, 'typing': false}});
    expect(store.isTyping(conv), isFalse);
  });

  test('empty messages are not sent', () {
    store.send(conv, '   ');
    expect(store.messagesFor(conv), isEmpty);
  });
}
