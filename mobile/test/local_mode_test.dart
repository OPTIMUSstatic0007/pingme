import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pingme/services/auth/auth_service.dart';
import 'no_group_api.dart';
import 'package:pingme/services/chat/chat_api.dart';
import 'package:pingme/services/chat/chat_models.dart';
import 'package:pingme/services/chat/chat_store.dart';
import 'package:pingme/services/identity/identity_crypto.dart';
import 'package:pingme/services/local/local_mode.dart';
import 'package:pingme/services/local/local_session.dart';

const alice = 'alice-id';
const bob = 'bob-id';
const mallory = 'mallory-id';
const conv = 'conv-ab';

final aliceKeys = IdentityKeyPair.generate();
final bobKeys = IdentityKeyPair.generate();
final malloryKeys = IdentityKeyPair.generate();

/// Pinned keys as each person's phone knows them.
Map<String, String> pinsFor(String who) => {
      if (who != alice) alice: aliceKeys.publicKey,
      if (who != bob) bob: bobKeys.publicKey,
      // Nobody has chatted with Mallory.
    };

class FakeIdentity implements LocalIdentity {
  FakeIdentity(this.id, this.keys, this.pins);
  final String id;
  final IdentityKeyPair keys;
  final Map<String, String> pins;

  @override
  String? get myId => id;
  @override
  String? signBytes(Uint8List bytes) => keys.sign(bytes);
  @override
  String? pinnedKeyOf(String userId) => pins[userId];
  @override
  Iterable<String> get contactIds => pins.keys;
}

/// A shared "Wi-Fi": every phone's announcement reaches every other phone.
class FakeNetwork {
  final List<FakeDiscovery> phones = [];
}

class FakeDiscovery implements LocalDiscovery {
  FakeDiscovery(this.net) {
    net.phones.add(this);
  }
  final FakeNetwork net;
  final _found = StreamController<LocalAnnouncement>.broadcast();
  LocalAnnouncement? me;

  @override
  Stream<LocalAnnouncement> get found => _found.stream;

  @override
  Future<void> start({required String name, required int port, required String tag}) async {
    me = LocalAnnouncement(name: name, tag: tag, host: '127.0.0.1', port: port);
    for (final other in net.phones) {
      if (other == this) continue;
      if (other.me != null) _found.add(other.me!);
      other._found.add(me!);
    }
  }

  @override
  Future<void> stop() async => me = null;
}

Future<void> until(bool Function() done, {Duration timeout = const Duration(seconds: 5)}) async {
  final end = DateTime.now().add(timeout);
  while (!done()) {
    if (DateTime.now().isAfter(end)) throw TimeoutException('condition not met');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  SharedPreferences.setMockInitialValues({});

  group('handshake and encryption', () {
    (LocalSession, LocalSession) link() {
      final (a, hello) = LocalSession.hello(myId: alice, peerId: bob, sign: aliceKeys.sign);
      final (b, welcome) = LocalSession.welcome(
        myId: bob,
        hello: hello,
        pinnedKeyOf: (id) => pinsFor(bob)[id],
        sign: bobKeys.sign,
      );
      a.accept(welcome, pinnedKeyOf: (id) => pinsFor(alice)[id]);
      return (a, b);
    }

    test('two contacts connect and exchange frames both ways', () {
      final (a, b) = link();
      expect(a.ready && b.ready, isTrue);
      expect(b.peerId, alice);
      expect(b.open(a.seal({'type': 'x', 'n': 1})), {'type': 'x', 'n': 1});
      expect(a.open(b.seal({'type': 'y'})), {'type': 'y'});
      expect(b.open(a.seal({'type': 'x', 'n': 2})), {'type': 'x', 'n': 2});
    });

    test('a changed frame is refused', () {
      final (a, b) = link();
      final frame = a.seal({'text': 'meet at 5'});
      frame[frame.length - 1] ^= 1;
      expect(() => b.open(frame), throwsA(isA<LocalFrameError>()));
    });

    test('a replayed frame is refused', () {
      final (a, b) = link();
      final frame = a.seal({'text': 'once'});
      b.open(frame);
      expect(() => b.open(frame), throwsA(isA<LocalFrameError>()));
    });

    test('a frame bounced back to its sender is refused', () {
      final (a, _) = link();
      expect(() => a.open(a.seal({'x': 1})), throwsA(isA<LocalFrameError>()));
    });

    test('someone who is not a contact is refused', () {
      final (_, hello) = LocalSession.hello(myId: mallory, peerId: bob, sign: malloryKeys.sign);
      expect(
        () => LocalSession.welcome(myId: bob, hello: hello, pinnedKeyOf: (id) => pinsFor(bob)[id], sign: bobKeys.sign),
        throwsA(isA<LocalHandshakeError>()),
      );
    });

    test("pretending to be Alice without Alice's key is refused", () {
      final (_, hello) = LocalSession.hello(myId: alice, peerId: bob, sign: malloryKeys.sign);
      expect(
        () => LocalSession.welcome(myId: bob, hello: hello, pinnedKeyOf: (id) => pinsFor(bob)[id], sign: bobKeys.sign),
        throwsA(isA<LocalHandshakeError>()),
      );
    });

    test('a hello meant for someone else is refused', () {
      final (_, hello) = LocalSession.hello(myId: alice, peerId: 'carol-id', sign: aliceKeys.sign);
      expect(
        () => LocalSession.welcome(myId: bob, hello: hello, pinnedKeyOf: (id) => pinsFor(bob)[id], sign: bobKeys.sign),
        throwsA(isA<LocalHandshakeError>()),
      );
    });

    test("a phone pretending to be Bob is refused by Alice", () {
      final (a, hello) = LocalSession.hello(myId: alice, peerId: bob, sign: aliceKeys.sign);
      // Mallory answers in Bob's name, signing with her own key.
      final (_, fake) = LocalSession.welcome(
        myId: bob,
        hello: hello,
        pinnedKeyOf: (id) => pinsFor(bob)[id],
        sign: malloryKeys.sign,
      );
      expect(() => a.accept(fake, pinnedKeyOf: (id) => pinsFor(alice)[id]), throwsA(isA<LocalHandshakeError>()));
    });

    test('announcement tags change daily and differ per person', () {
      final day = DateTime.utc(2026, 12, 4);
      expect(localTag(alice, day), localTag(alice, day));
      expect(localTag(alice, day), isNot(localTag(bob, day)));
      expect(localTag(alice, day), isNot(localTag(alice, day.add(const Duration(days: 1)))));
      expect(localTag(alice, day), isNot(contains('alice')));
    });
  });

  group('phones on the same Wi-Fi (real sockets on this machine)', () {
    late FakeNetwork net;
    final modes = <LocalMode>[];

    LocalMode phone(String id, IdentityKeyPair keys, {Map<String, String>? pins}) {
      final mode = LocalMode(
        identity: FakeIdentity(id, keys, pins ?? pinsFor(id)),
        discovery: FakeDiscovery(net),
        retryDelay: Duration.zero,
      );
      modes.add(mode);
      return mode;
    }

    setUp(() => net = FakeNetwork());
    tearDown(() async {
      for (final m in modes) {
        await m.want(false);
      }
      modes.clear();
    });

    test('two contacts find each other, connect and talk', () async {
      final a = phone(alice, aliceKeys);
      final b = phone(bob, bobKeys);
      final gotByBob = <(String, Map<String, dynamic>)>[];
      final gotByAlice = <(String, Map<String, dynamic>)>[];
      b.onFrame = (from, f) => gotByBob.add((from, f));
      a.onFrame = (from, f) => gotByAlice.add((from, f));

      await a.want(true);
      await b.want(true);
      await until(() => a.isConnected(bob) && b.isConnected(alice));

      expect(a.send(bob, {'type': 'hello-bob'}), isTrue);
      expect(b.send(alice, {'type': 'hello-alice'}), isTrue);
      await until(() => gotByBob.isNotEmpty && gotByAlice.isNotEmpty);
      expect(gotByBob.single.$1, alice);
      expect(gotByBob.single.$2, {'type': 'hello-bob'});
      expect(gotByAlice.single.$1, bob);
      expect(gotByAlice.single.$2, {'type': 'hello-alice'});
      expect(a.connectedPeers, {bob});
    });

    test('a stranger on the same Wi-Fi cannot connect', () async {
      final b = phone(bob, bobKeys);
      // Mallory knows Bob's id and pins him, but Bob has never chatted with her.
      final m = phone(mallory, malloryKeys, pins: {bob: bobKeys.publicKey});
      await b.want(true);
      await m.want(true);
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(m.isConnected(bob), isFalse);
      expect(b.connectedPeers, isEmpty);
    });

    test('stopping (server back) closes the links', () async {
      final a = phone(alice, aliceKeys);
      final b = phone(bob, bobKeys);
      await a.want(true);
      await b.want(true);
      await until(() => a.isConnected(bob) && b.isConnected(alice));
      await a.want(false);
      expect(a.running, isFalse);
      expect(a.send(bob, {'x': 1}), isFalse);
      await until(() => !b.isConnected(alice));
    });

    test('turned off in settings: does not run', () async {
      final a = phone(alice, aliceKeys);
      await a.setEnabled(false);
      await a.want(true);
      expect(a.running, isFalse);
      await a.setEnabled(true);
      expect(a.running, isTrue);
    });
  });

  group('chat over Wi-Fi', () {
    late ChatStore aliceStore;
    late ChatStore bobStore;
    late FakeLocal aliceLink;
    late FakeLocal bobLink;
    late List<Map<String, dynamic>> aliceServer;
    late List<Map<String, dynamic>> bobServer;
    var serverUp = false;

    setUp(() async {
      serverUp = false;
      aliceServer = [];
      bobServer = [];
      aliceStore = ChatStore(
        api: OneChatApi(PingMeUser(id: bob, username: 'bob')),
        myId: alice,
        sendFrame: (f) => serverUp && (aliceServer..add(f)).isNotEmpty,
      );
      bobStore = ChatStore(
        api: OneChatApi(PingMeUser(id: alice, username: 'alice')),
        myId: bob,
        sendFrame: (f) => serverUp && (bobServer..add(f)).isNotEmpty,
      );
      await aliceStore.loadConversations();
      await bobStore.loadConversations();
      aliceLink = FakeLocal(alice, bobStore);
      bobLink = FakeLocal(bob, aliceStore);
      aliceStore.attachLocal(aliceLink);
      bobStore.attachLocal(bobLink);
    });

    Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

    test('offline, a message goes straight to the other phone with ticks', () async {
      aliceStore.send(conv, 'no internet here');
      await settle();

      final got = bobStore.messagesFor(conv).single;
      expect(got.content, 'no internet here');
      expect(got.senderId, alice);
      expect(got.id, isNull);
      expect(bobStore.conversation(conv)!.unreadCount, 1);

      final sent = aliceStore.messagesFor(conv).single;
      expect(sent.status, MessageStatus.delivered);
      expect(aliceStore.pendingCount, 1, reason: 'still goes to the server later');

      await bobStore.open(conv);
      await settle();
      expect(bobStore.conversation(conv)!.unreadCount, 0);
      expect(sent.status, MessageStatus.read);
    });

    test('messages written before the contact connected are sent when they do', () async {
      aliceLink.up = false;
      aliceStore.send(conv, 'written alone');
      await settle();
      expect(bobStore.messagesFor(conv), isEmpty);

      aliceLink.up = true;
      aliceStore.localPeerConnected(bob);
      await settle();
      expect(bobStore.messagesFor(conv).single.content, 'written alone');
    });

    test('when the server is back nothing shows twice and ticks are kept', () async {
      aliceStore.send(conv, 'hello');
      await settle();
      await bobStore.open(conv);
      await settle();
      final local = aliceStore.messagesFor(conv).single;
      expect(local.status, MessageStatus.read);

      // Server back: Alice's outbox goes up.
      serverUp = true;
      aliceStore.flushOutbox();
      final send = aliceServer.firstWhere((f) => f['type'] == 'chat.send');
      final clientId = (send['payload'] as Map)['client_id'] as String;
      final saved = {
        'id': 'srv-1',
        'conversation_id': conv,
        'sender_id': alice,
        'client_id': clientId,
        'content': 'hello',
        'created_at': DateTime.now().toUtc().toIso8601String(),
        'delivered_at': null,
        'read_at': null,
      };
      aliceStore.handleEvent({
        'type': 'chat.sent',
        'payload': {'client_id': clientId, 'message': saved},
      });
      expect(local.id, 'srv-1');
      expect(local.status, MessageStatus.read, reason: 'Wi-Fi ticks kept');
      expect(aliceStore.pendingCount, 0);

      // Bob's phone gets the server's copy of the same message.
      bobStore.handleEvent({
        'type': 'chat.message',
        'payload': {'message': saved},
      });
      final bobs = bobStore.messagesFor(conv);
      expect(bobs, hasLength(1));
      expect(bobs.single.id, 'srv-1');
      expect(bobStore.conversation(conv)!.unreadCount, 0);
      // Already read over Wi-Fi: the server is told so.
      expect(
        bobServer.where((f) => f['type'] == 'chat.read' && (f['payload'] as Map)['up_to_message_id'] == 'srv-1'),
        hasLength(1),
      );
    });

    test('the server copy in a history page is matched too', () async {
      aliceStore.send(conv, 'from history');
      await settle();
      final clientId = bobStore.messagesFor(conv).single.clientId;
      final api = OneChatApi(PingMeUser(id: alice, username: 'alice'))
        ..history = [
          ChatMessage.fromJson({
            'id': 'srv-9',
            'conversation_id': conv,
            'sender_id': alice,
            'client_id': clientId,
            'content': 'from history',
            'created_at': DateTime.now().toUtc().toIso8601String(),
          }),
        ];
      final store = ChatStore(api: api, myId: bob, sendFrame: (_) => true);
      await store.loadConversations();
      store.attachLocal(FakeLocal(bob, aliceStore));
      store.handleLocal(alice, {
        'type': 'local.message',
        'payload': {'message': bobStore.messagesFor(conv).single.toJson()},
      });
      await store.open(conv);
      expect(store.messagesFor(conv), hasLength(1));
      expect(store.messagesFor(conv).single.id, 'srv-9');
    });

    test('a message claiming to be from someone else is ignored', () async {
      bobStore.handleLocal(alice, {
        'type': 'local.message',
        'payload': {
          'message': {
            'client_id': 'x1',
            'conversation_id': conv,
            'sender_id': 'carol-id',
            'content': 'I am Carol',
            'created_at': DateTime.now().toUtc().toIso8601String(),
          },
        },
      });
      bobStore.handleLocal(alice, {
        'type': 'local.message',
        'payload': {
          'message': {
            'client_id': 'x2',
            'conversation_id': 'some-other-chat',
            'sender_id': alice,
            'content': 'wrong chat',
            'created_at': DateTime.now().toUtc().toIso8601String(),
          },
        },
      });
      expect(bobStore.messagesFor(conv), isEmpty);
      expect(bobStore.messagesFor('some-other-chat'), isEmpty);
    });

    test('garbage frames are ignored', () {
      bobStore.handleLocal(alice, {
        'type': 'local.message',
        'payload': {'message': 'nope'}
      });
      bobStore.handleLocal(alice, {'type': 'local.read', 'payload': {}});
      bobStore.handleLocal(alice, {'type': 'unknown'});
      expect(bobStore.messagesFor(conv), isEmpty);
    });

    test('typing shows over Wi-Fi when the server is down', () async {
      aliceStore.sendTyping(conv, true);
      await settle();
      expect(bobStore.isTyping(conv), isTrue);
    });
  });
}

/// One chat between the store's user and [other].
class OneChatApi with NoGroupApi implements ChatApi {
  @override
  Future<MediaInfo> uploadMedia(String conversationId, Uint8List bytes, {String? name}) =>
      throw UnimplementedError();
  @override
  Future<Uint8List> downloadMedia(String mediaId) => throw UnimplementedError();

  OneChatApi(this.other);
  final PingMeUser other;
  List<ChatMessage> history = [];

  @override
  Future<List<ConversationSummary>> conversations() async =>
      [ConversationSummary(id: conv, otherUser: other, updatedAt: DateTime(2026, 1, 1))];

  @override
  Future<List<ChatMessage>> messages(String conversationId, {String? before, int limit = 50}) async => history;

  @override
  Future<String> startConversation(String username) async => conv;

  @override
  Future<void> deleteMessage(String messageId, {required bool forEveryone}) async {}
}

/// An in-memory Wi-Fi link from [me] to the phone running [other].
class FakeLocal implements LocalChannel {
  FakeLocal(this.me, this.other);
  final String me;
  final ChatStore other;
  bool up = true;

  @override
  bool isConnected(String userId) => up;

  @override
  bool send(String userId, Map<String, dynamic> frame) {
    if (!up) return false;
    // Delivered asynchronously, like a real socket.
    scheduleMicrotask(() => other.handleLocal(me, frame));
    return true;
  }
}
