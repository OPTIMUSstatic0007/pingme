import 'dart:typed_data';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/services/auth/auth_service.dart';
import 'no_group_api.dart';
import 'package:pingme/services/chat/chat_api.dart';
import 'package:pingme/services/chat/chat_cache.dart';
import 'package:pingme/services/chat/chat_models.dart';
import 'package:pingme/services/chat/chat_store.dart';

const me = 'me-id';
const conv = 'conv-1';

ConversationSummary chat() => ConversationSummary(
      id: conv,
      otherUser: PingMeUser(id: 'bob-id', username: 'bob', displayName: 'Bob'),
      updatedAt: DateTime(2026, 12, 3, 10),
      unreadCount: 1,
    );

ChatMessage message(String? id, String text, {String sender = 'bob-id', String? clientId}) => ChatMessage(
      id: id,
      clientId: clientId ?? id ?? 'local-$text',
      conversationId: conv,
      senderId: sender,
      content: text,
      createdAt: DateTime(2026, 12, 3, 10, int.parse(text.replaceAll(RegExp(r'\D'), '0')) % 60),
    );

/// The network is down: every call fails.
class OfflineApi with NoGroupApi implements ChatApi {
  @override
  Future<MediaInfo> uploadMedia(String conversationId, Uint8List bytes, {String? name}) =>
      throw UnimplementedError();
  @override
  Future<Uint8List> downloadMedia(String mediaId) => throw UnimplementedError();

  int calls = 0;
  @override
  Future<List<ConversationSummary>> conversations() async {
    calls++;
    throw const SocketException('offline');
  }

  @override
  Future<List<ChatMessage>> messages(String conversationId, {String? before, int limit = 50}) async {
    calls++;
    throw const SocketException('offline');
  }

  @override
  Future<String> startConversation(String username) async => throw const SocketException('offline');

  @override
  Future<void> deleteMessage(String messageId, {required bool forEveryone}) async =>
      throw const SocketException('offline');
}

void main() {
  group('FileChatCache', () {
    late Directory dir;
    setUp(() => dir = Directory.systemTemp.createTempSync('pingme_cache_test'));
    tearDown(() => dir.deleteSync(recursive: true));

    test('round-trips chats, messages (sent and unsent) and the outbox', () async {
      final cache = FileChatCache(dir, me);
      final unsent = message(null, 'm9', sender: me, clientId: 'c-9');
      await cache.save(ChatSnapshot(
        conversations: [chat()..lastMessage = message('m1', 'm1')],
        messages: {conv: [message('m1', 'm1'), unsent]},
        outbox: ['c-9'],
      ));

      final back = await FileChatCache(dir, me).load();
      expect(back.conversations.single.title, 'Bob');
      expect(back.conversations.single.lastMessage?.content, 'm1');
      expect(back.messages[conv]!.map((m) => m.content), ['m1', 'm9']);
      expect(back.messages[conv]!.last.id, isNull);
      expect(back.outbox, ['c-9']);
      expect(dir.listSync().where((f) => f.path.endsWith('.tmp')), isEmpty);
    });

    test('a broken or missing file means starting empty, not crashing', () async {
      expect((await FileChatCache(dir, me).load()).isEmpty, isTrue);
      File('${dir.path}${Platform.pathSeparator}chat_cache_$me.json').writeAsStringSync('{not json');
      expect((await FileChatCache(dir, me).load()).isEmpty, isTrue);
    });

    test('keeps the newest 200 messages but never drops an unsent one', () async {
      final cache = FileChatCache(dir, me);
      final old = [
        message(null, 'u0', sender: me, clientId: 'unsent-old'),
        for (var i = 0; i < 250; i++)
          ChatMessage(
            id: 'm$i',
            clientId: 'm$i',
            conversationId: conv,
            senderId: 'bob-id',
            content: 'msg $i',
            createdAt: DateTime(2026).add(Duration(minutes: i)),
          ),
      ];
      await cache.save(ChatSnapshot(messages: {conv: old}));
      final kept = (await cache.load()).messages[conv]!;
      expect(kept.length, 201);
      expect(kept.first.clientId, 'unsent-old');
      expect(kept.last.content, 'msg 249');
    });

    test('accounts do not share a cache, and sign-out clears it', () async {
      await FileChatCache(dir, me).save(ChatSnapshot(conversations: [chat()]));
      expect((await FileChatCache(dir, 'someone-else').load()).isEmpty, isTrue);
      await FileChatCache(dir, me).clear();
      expect((await FileChatCache(dir, me).load()).isEmpty, isTrue);
    });
  });

  group('ChatStore with a cache', () {
    test('opens offline: saved chats and messages show without the network', () async {
      final cache = MemoryChatCache()
        ..stored = ChatSnapshot(
          conversations: [chat()],
          messages: {conv: [message('m1', 'm1'), message('m2', 'm2')]},
        );
      final store = ChatStore(api: OfflineApi(), myId: me, sendFrame: (_) => false, cache: cache);

      await store.restore();
      await store.loadConversations(); // fails offline, keeps the saved list
      await store.open(conv);

      expect(store.conversations.single.title, 'Bob');
      expect(store.messagesFor(conv).map((m) => m.content), ['m1', 'm2']);
    });

    test('a message typed offline survives an app restart and sends with the same id', () async {
      final cache = MemoryChatCache();
      final first = ChatStore(
        api: OfflineApi(),
        myId: me,
        sendFrame: (_) => false,
        cache: cache,
        saveDelay: Duration.zero,
      );
      first.send(conv, 'still here?');
      final clientId = first.messagesFor(conv).single.clientId;
      await first.saveNow();
      first.dispose(); // app killed

      final sent = <Map<String, dynamic>>[];
      final second = ChatStore(
        api: OfflineApi(),
        myId: me,
        sendFrame: (f) {
          sent.add(f);
          return true;
        },
        cache: cache,
      );
      await second.restore();
      expect(second.messagesFor(conv).single.status, MessageStatus.pending);
      expect(second.pendingCount, 1);

      second.flushOutbox(); // connection is back
      final payload = sent.firstWhere((f) => f['type'] == 'chat.send')['payload'] as Map;
      expect(payload['client_id'], clientId, reason: 'server sees a retry, not a new message');
      expect(payload['content'], 'still here?');
    });

    test('changes are saved shortly after they happen', () async {
      final cache = MemoryChatCache();
      final store = ChatStore(
        api: OfflineApi(),
        myId: me,
        sendFrame: (_) => false,
        cache: cache,
        saveDelay: const Duration(milliseconds: 10),
      );
      store.send(conv, 'hello');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(cache.saves, greaterThan(0));
      expect(cache.stored.outbox, hasLength(1));
    });
  });
}
