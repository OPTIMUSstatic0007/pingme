import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/screens/chat_screen.dart';
import 'no_group_api.dart';
import 'package:pingme/screens/security_code_screen.dart';
import 'package:pingme/services/auth/auth_service.dart';
import 'package:pingme/services/call/call_controller.dart';
import 'package:pingme/services/chat/chat_api.dart';
import 'package:pingme/services/chat/chat_models.dart';
import 'package:pingme/services/chat/chat_store.dart';
import 'package:pingme/services/identity/identity.dart';
import 'package:pingme/services/identity/identity_crypto.dart';
import 'package:pingme/services/realtime/realtime_service.dart';

const me = 'me-id';
const bob = 'bob-id';
const conv = 'c1';

ChatMessage message({
  String sender = bob,
  String clientId = 'cid-1',
  String content = 'hello',
  String? signature,
}) =>
    ChatMessage(
      id: 'm-$clientId',
      clientId: clientId,
      conversationId: conv,
      senderId: sender,
      content: content,
      createdAt: DateTime.now(),
      signature: signature,
    );

/// Sign [m] the way the sender's phone does.
String signAs(IdentityKeyPair keys, ChatMessage m) => keys.sign(messageSigningBytes(
      conversationId: m.conversationId,
      senderId: m.senderId,
      clientId: m.clientId,
      content: m.content,
    ));

class FakeAuth extends AuthService {
  FakeAuth(this._fakeUser);
  final PingMeUser _fakeUser;
  @override
  PingMeUser? get user => _fakeUser;
  @override
  bool get isSignedIn => true;
}

class OfflineRealtime extends RealtimeService {
  OfflineRealtime(AuthService auth) : super(auth: auth);
  @override
  void start() {}
  @override
  Future<void> stop() async {}
  @override
  bool sendFrame(Map<String, dynamic> frame) => false;
}

class OneChatApi with NoGroupApi implements ChatApi {
  @override
  Future<MediaInfo> uploadMedia(String conversationId, Uint8List bytes, {String? name}) =>
      throw UnimplementedError();
  @override
  Future<Uint8List> downloadMedia(String mediaId) => throw UnimplementedError();

  OneChatApi(this.bobUser, [this.history = const []]);
  PingMeUser bobUser;
  List<ChatMessage> history;

  @override
  Future<List<ConversationSummary>> conversations() async =>
      [ConversationSummary(id: conv, otherUser: bobUser, updatedAt: DateTime.now())];
  @override
  Future<List<ChatMessage>> messages(String conversationId, {String? before, int limit = 50}) async => history;
  @override
  Future<String> startConversation(String username) async => conv;
  @override
  Future<void> deleteMessage(String messageId, {required bool forEveryone}) async {}
}

void main() {
  final identity = Identity.instance;
  late MemoryIdentityStorage storage;

  setUp(() async {
    storage = MemoryIdentityStorage();
    await identity.attach(me, storage: storage);
  });
  tearDown(identity.debugReset);

  group('signatures', () {
    test('a signed message checks out with the right key', () {
      final keys = IdentityKeyPair.generate();
      final bytes = messageSigningBytes(conversationId: conv, senderId: bob, clientId: 'a', content: 'hi');
      final sig = keys.sign(bytes);
      expect(verifySignature(publicKey: keys.publicKey, signature: sig, message: bytes), isTrue);
    });

    test('changing any signed field breaks the signature', () {
      final keys = IdentityKeyPair.generate();
      final sig = keys.sign(messageSigningBytes(conversationId: conv, senderId: bob, clientId: 'a', content: 'hi'));
      for (final tampered in [
        messageSigningBytes(conversationId: 'c2', senderId: bob, clientId: 'a', content: 'hi'),
        messageSigningBytes(conversationId: conv, senderId: 'eve', clientId: 'a', content: 'hi'),
        messageSigningBytes(conversationId: conv, senderId: bob, clientId: 'b', content: 'hi'),
        messageSigningBytes(conversationId: conv, senderId: bob, clientId: 'a', content: 'hi!'),
      ]) {
        expect(verifySignature(publicKey: keys.publicKey, signature: sig, message: tampered), isFalse);
      }
    });

    test('another key or junk input is not valid', () {
      final keys = IdentityKeyPair.generate();
      final other = IdentityKeyPair.generate();
      final bytes = messageSigningBytes(conversationId: conv, senderId: bob, clientId: 'a', content: 'hi');
      final sig = keys.sign(bytes);
      expect(verifySignature(publicKey: other.publicKey, signature: sig, message: bytes), isFalse);
      expect(verifySignature(publicKey: 'nope', signature: sig, message: bytes), isFalse);
      expect(verifySignature(publicKey: keys.publicKey, signature: 'AAAA', message: bytes), isFalse);
    });

    test('a key pair rebuilt from its seed is the same key', () {
      final keys = IdentityKeyPair.generate();
      expect(IdentityKeyPair.fromSeed(keys.seed).publicKey, keys.publicKey);
    });
  });

  group('security code', () {
    final a = IdentityKeyPair.generate().publicKey;
    final b = IdentityKeyPair.generate().publicKey;

    test('both people see the same 60 digits', () {
      final mine = safetyNumber(myId: 'alice', myKey: a, otherId: 'bob', otherKey: b)!;
      final theirs = safetyNumber(myId: 'bob', myKey: b, otherId: 'alice', otherKey: a)!;
      expect(mine, theirs);
      expect(mine, matches(RegExp(r'^\d{60}$')));
      expect(safetyNumberGroups(mine), hasLength(12));
    });

    test('a different key gives a different code', () {
      final c = IdentityKeyPair.generate().publicKey;
      expect(
        safetyNumber(myId: 'alice', myKey: a, otherId: 'bob', otherKey: b),
        isNot(safetyNumber(myId: 'alice', myKey: a, otherId: 'bob', otherKey: c)),
      );
    });

    test('no code while someone has no key', () {
      expect(safetyNumber(myId: 'alice', myKey: a, otherId: 'bob', otherKey: null), isNull);
    });
  });

  group('Identity', () {
    test('creates a key once and keeps it across restarts', () async {
      final first = identity.myPublicKey;
      expect(first, isNotNull);
      await identity.attach(me, storage: storage);
      expect(identity.myPublicKey, first);
    });

    test('signs only your own messages', () {
      expect(identity.sign(message(sender: me)), isNotNull);
      expect(identity.sign(message(sender: bob)), isNull);
    });

    test('checks contacts\' messages against the pinned key', () {
      final bobKeys = IdentityKeyPair.generate();
      final eve = IdentityKeyPair.generate();
      identity.contactsSeen([PingMeUser(id: bob, username: 'bob', identityKey: bobKeys.publicKey)]);

      final good = message();
      good.signature = signAs(bobKeys, good);
      expect(identity.check(good), SignatureCheck.valid);

      final forged = message(clientId: 'cid-2');
      forged.signature = signAs(eve, forged);
      expect(identity.check(forged), SignatureCheck.invalid);

      expect(identity.check(message(clientId: 'cid-3')), SignatureCheck.none); // older app
    });

    test('nothing to check before we know the sender\'s key', () {
      final m = message();
      m.signature = signAs(IdentityKeyPair.generate(), m);
      expect(identity.check(m), SignatureCheck.none);
    });

    test('first key is pinned quietly; a new key shows the notice', () {
      final k1 = IdentityKeyPair.generate();
      final k2 = IdentityKeyPair.generate();
      identity.contactsSeen([PingMeUser(id: bob, username: 'bob', identityKey: k1.publicKey)]);
      expect(identity.keyChanged(bob), isFalse);

      identity.setVerified(bob, true);
      identity.contactsSeen([PingMeUser(id: bob, username: 'bob', identityKey: k2.publicKey)]);
      expect(identity.keyChanged(bob), isTrue);
      expect(identity.isVerified(bob), isFalse, reason: 'a new key needs checking again');

      // Messages signed with the old key still check out.
      final old = message();
      old.signature = signAs(k1, old);
      expect(identity.check(old), SignatureCheck.valid);

      identity.dismissKeyChange(bob);
      expect(identity.keyChanged(bob), isFalse);
    });

    test('pins and verified marks survive a restart', () async {
      final k1 = IdentityKeyPair.generate();
      identity.contactsSeen([PingMeUser(id: bob, username: 'bob', identityKey: k1.publicKey)]);
      identity.setVerified(bob, true);
      await Future<void>.delayed(Duration.zero); // let the save finish
      await identity.attach(me, storage: storage);
      expect(identity.pinFor(bob)?.key, k1.publicKey);
      expect(identity.isVerified(bob), isTrue);
    });

    test('a deleted message has nothing to check', () {
      final bobKeys = IdentityKeyPair.generate();
      identity.contactsSeen([PingMeUser(id: bob, username: 'bob', identityKey: bobKeys.publicKey)]);
      final m = message();
      m.signature = signAs(bobKeys, m);
      m.markDeleted(DateTime.now());
      expect(identity.check(m), SignatureCheck.none);
    });
  });

  group('ChatStore', () {
    test('sent messages carry a signature that checks out', () {
      final frames = <Map<String, dynamic>>[];
      final store = ChatStore(api: OneChatApi(PingMeUser(id: bob, username: 'bob')), myId: me, sendFrame: (f) {
        frames.add(f);
        return true;
      });
      store.send(conv, 'signed hello');
      final payload = frames.single['payload'] as Map<String, dynamic>;
      expect(payload['signature'], isNotNull);

      final sent = store.messagesFor(conv).single;
      expect(identity.check(sent), SignatureCheck.valid);
      store.dispose();
    });

    test('loading chats pins contacts\' keys', () async {
      final bobKeys = IdentityKeyPair.generate();
      final store = ChatStore(
        api: OneChatApi(PingMeUser(id: bob, username: 'bob', identityKey: bobKeys.publicKey)),
        myId: me,
        sendFrame: (_) => true,
      );
      await store.loadConversations();
      expect(identity.pinFor(bob)?.key, bobKeys.publicKey);
      store.dispose();
    });
  });

  group('screens', () {
    final bobKeys = IdentityKeyPair.generate();
    final bobUser = PingMeUser(id: bob, username: 'bob', displayName: 'Bob', identityKey: bobKeys.publicKey);

    testWidgets('security code screen shows 12 groups and can be marked verified', (tester) async {
      identity.contactsSeen([bobUser]);
      await tester.pumpWidget(MaterialApp(home: SecurityCodeScreen(user: bobUser)));
      await tester.pump();

      final groups = safetyNumberGroups(identity.safetyNumberWith(bobUser)!);
      for (final g in groups) {
        expect(find.byKey(ValueKey('code-$g')), findsOneWidget);
      }
      expect(identity.isVerified(bob), isFalse);
      await tester.tap(find.text('Mark as verified'));
      await tester.pump();
      expect(identity.isVerified(bob), isTrue);
      expect(find.text('You checked this code'), findsOneWidget);
    });

    testWidgets('security code screen explains when the contact has no key yet', (tester) async {
      final noKey = PingMeUser(id: 'dan-id', username: 'dan', displayName: 'Dan');
      await tester.pumpWidget(MaterialApp(home: SecurityCodeScreen(user: noKey)));
      await tester.pump();
      expect(find.text('No security code yet'), findsOneWidget);
      expect(find.textContaining('Dan needs to update PingMe'), findsOneWidget);
    });

    Future<ChatStore> openChat(WidgetTester tester, ChatStore store) async {
      final auth = FakeAuth(PingMeUser(id: me, username: 'me'));
      await tester.pumpWidget(MaterialApp(
        home: ChatScreen(
          conversationId: conv,
          store: store,
          realtime: OfflineRealtime(auth),
          calls: CallController(
            send: (_, __, ___) async {},
            createMedia: () => throw UnimplementedError(),
            iceConfiguration: () async => null,
          ),
        ),
      ));
      await tester.pumpAndSettle();
      return store;
    }

    testWidgets('chat shows the key-changed notice until dismissed', (tester) async {
      identity.contactsSeen([PingMeUser(id: bob, username: 'bob', identityKey: IdentityKeyPair.generate().publicKey)]);
      final store = ChatStore(api: OneChatApi(bobUser), myId: me, sendFrame: (_) => false);
      await store.loadConversations(); // Bob now has a different key
      await openChat(tester, store);

      expect(find.textContaining("Bob's security code changed"), findsOneWidget);
      await tester.tap(find.byTooltip('Dismiss'));
      await tester.pumpAndSettle();
      expect(find.textContaining("Bob's security code changed"), findsNothing);
      store.dispose();
    });

    testWidgets('a message that fails the check gets a warning icon', (tester) async {
      final good = message(clientId: 'g1', content: 'real bob');
      good.signature = signAs(bobKeys, good);
      final forged = message(clientId: 'f1', content: 'fake bob');
      forged.signature = signAs(IdentityKeyPair.generate(), forged);

      final store = ChatStore(api: OneChatApi(bobUser, [good, forged]), myId: me, sendFrame: (_) => false);
      await store.loadConversations();
      await store.open(conv);
      await openChat(tester, store);

      expect(find.text('real bob'), findsOneWidget);
      expect(find.text('fake bob'), findsOneWidget);
      expect(find.byKey(const ValueKey('unverified-sender')), findsOneWidget);
      store.dispose();
    });
  });
}
