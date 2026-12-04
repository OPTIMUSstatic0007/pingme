import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/services/auth/auth_service.dart';
import 'no_group_api.dart';
import 'package:pingme/services/chat/chat_api.dart';
import 'package:pingme/services/chat/chat_models.dart';
import 'package:pingme/services/chat/chat_store.dart';

const me = 'me-id';
const bob = 'bob-id';
const conv = 'conv-1';

class FakeChatApi with NoGroupApi implements ChatApi {
  @override
  Future<MediaInfo> uploadMedia(String conversationId, Uint8List bytes, {String? name}) =>
      throw UnimplementedError();
  @override
  Future<Uint8List> downloadMedia(String mediaId) => throw UnimplementedError();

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

  final List<(String, bool)> deleted = [];
  Object? deleteError;

  @override
  Future<void> deleteMessage(String messageId, {required bool forEveryone}) async {
    if (deleteError != null) throw deleteError!;
    deleted.add((messageId, forEveryone));
  }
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

  // --- stage 3: replies, deletes, presence -----------------------------------

  void receive(Map<String, dynamic> message) =>
      store.handleEvent({'type': 'chat.message', 'from': message['sender_id'], 'payload': {'message': message}});

  test('a reply carries the quoted message to the server and on screen', () async {
    online = true;
    api.history = [ChatMessage.fromJson(serverMessage('m1', content: 'lunch at 1?'))];
    await store.open(conv);
    final quoted = store.messagesFor(conv).single;

    store.send(conv, 'yes!', replyTo: quoted);
    final payload = framesOf('chat.send').single['payload'] as Map;
    expect(payload['reply_to_id'], 'm1');
    final mine = store.messagesFor(conv).last;
    expect(mine.replyTo!.id, 'm1');
    expect(mine.replyTo!.content, 'lunch at 1?');
    expect(mine.replyTo!.senderId, bob);
  });

  test('cannot quote a message that is not on the server yet', () {
    store.send(conv, 'first'); // offline: no id yet
    final unsent = store.messagesFor(conv).single;
    store.send(conv, 'second', replyTo: unsent);
    expect(store.messagesFor(conv).last.replyTo, isNull);
  });

  test('chat.deleted empties the message, its quotes and the chat list preview', () async {
    online = true;
    api.history = [
      ChatMessage.fromJson(serverMessage('m1', content: 'oops')),
      ChatMessage.fromJson({
        ...serverMessage('m2', sender: me, content: 'what?'),
        'reply_to': {'id': 'm1', 'sender_id': bob, 'content': 'oops', 'deleted_at': null},
      }),
    ];
    await store.open(conv);
    receive(serverMessage('m3', content: 'wrong chat'));
    expect(store.conversation(conv)!.lastMessage!.content, 'wrong chat');

    store.handleEvent({
      'type': 'chat.deleted',
      'payload': {'conversation_id': conv, 'message_id': 'm1', 'deleted_at': '2026-12-04T10:00:00Z'},
    });
    store.handleEvent({
      'type': 'chat.deleted',
      'payload': {'conversation_id': conv, 'message_id': 'm3', 'deleted_at': '2026-12-04T10:00:00Z'},
    });
    final byId = {for (final m in store.messagesFor(conv)) m.id: m};
    expect(byId['m1']!.deleted, isTrue);
    expect(byId['m1']!.content, '');
    expect(byId['m2']!.replyTo!.deleted, isTrue);
    expect(byId['m2']!.replyTo!.content, '');
    expect(store.conversation(conv)!.lastMessage!.deleted, isTrue);
  });

  test('delete for everyone: only your own recent messages, then marked deleted', () async {
    online = true;
    api.history = [
      ChatMessage.fromJson(serverMessage('m1', sender: me, content: 'mine')),
      ChatMessage.fromJson(serverMessage('m2', content: 'theirs')),
      ChatMessage.fromJson({
        ...serverMessage('m3', sender: me, content: 'old'),
        'created_at': DateTime.now().subtract(const Duration(hours: 2)).toUtc().toIso8601String(),
      }),
    ];
    await store.open(conv);
    final byId = {for (final m in store.messagesFor(conv)) m.id: m};
    expect(store.canDeleteForEveryone(byId['m1']!), isTrue);
    expect(store.canDeleteForEveryone(byId['m2']!), isFalse);
    expect(store.canDeleteForEveryone(byId['m3']!), isFalse);

    await store.deleteForEveryone(byId['m1']!);
    expect(api.deleted, [('m1', true)]);
    expect(byId['m1']!.deleted, isTrue);
    expect(store.canDeleteForEveryone(byId['m1']!), isFalse);
  });

  test('delete for me removes it here; a server error keeps it', () async {
    online = true;
    api.history = [
      ChatMessage.fromJson(serverMessage('m1', content: 'keep')),
      ChatMessage.fromJson(serverMessage('m2', content: 'hide')),
    ];
    await store.open(conv);
    final hide = store.messagesFor(conv).last;

    api.deleteError = Exception('offline');
    await expectLater(store.deleteForMe(hide), throwsException);
    expect(store.messagesFor(conv), hasLength(2));

    api.deleteError = null;
    await store.deleteForMe(hide);
    expect(api.deleted, [('m2', false)]);
    expect(store.messagesFor(conv).map((m) => m.id), ['m1']);
  });

  test('deleting an unsent message needs no server and empties the outbox', () async {
    store.send(conv, 'never mind');
    final unsent = store.messagesFor(conv).single;
    await store.deleteForMe(unsent);
    expect(api.deleted, isEmpty);
    expect(store.pendingCount, 0);
    expect(store.messagesFor(conv), isEmpty);
  });

  test('presence: watch, updates, re-watch after reconnect, unwatch', () {
    online = true;
    store.watchPresence(bob);
    expect((framesOf('chat.watch').single['payload'] as Map)['user_id'], bob);

    store.handleEvent({
      'type': 'chat.presence',
      'payload': {'user_id': bob, 'online': true, 'last_seen_at': null},
    });
    expect(store.presenceOf(bob)!.online, isTrue);

    store.handleEvent({
      'type': 'chat.presence',
      'payload': {'user_id': bob, 'online': false, 'last_seen_at': '2026-12-04T09:42:00Z'},
    });
    expect(store.presenceOf(bob)!.online, isFalse);
    expect(store.presenceOf(bob)!.lastSeenAt, DateTime.parse('2026-12-04T09:42:00Z').toLocal());

    store.flushOutbox(); // reconnected
    expect(framesOf('chat.watch'), hasLength(2));

    store.unwatchPresence(bob);
    expect(framesOf('chat.unwatch'), hasLength(1));
    store.flushOutbox();
    expect(framesOf('chat.watch'), hasLength(2), reason: 'no longer watched');
  });

  test('replies and deletions survive the on-phone cache', () {
    final message = ChatMessage.fromJson({
      ...serverMessage('m2', sender: me, content: 'yes'),
      'reply_to': {'id': 'm1', 'sender_id': bob, 'content': 'lunch?', 'deleted_at': null},
    });
    final back = ChatMessage.fromCache(message.toJson());
    expect(back.replyTo!.content, 'lunch?');

    message.markDeleted(DateTime(2026, 12, 4));
    final gone = ChatMessage.fromCache(message.toJson());
    expect(gone.deleted, isTrue);
    expect(gone.content, '');
    expect(gone.replyTo, isNull);
  });
}
