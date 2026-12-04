import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pingme/screens/widgets/time_label.dart';

import 'no_group_api.dart';
import 'package:pingme/core/app_config.dart';
import 'package:pingme/main.dart';
import 'package:pingme/screens/call_screen.dart';
import 'package:pingme/screens/chat_screen.dart';
import 'package:pingme/screens/login_screen.dart';
import 'package:pingme/services/auth/auth_service.dart';
import 'package:pingme/services/blocks.dart';
import 'package:pingme/services/call/call_controller.dart';
import 'package:pingme/services/chat/chat_api.dart';
import 'package:pingme/services/chat/chat_cache.dart';
import 'package:pingme/services/chat/chat_models.dart';
import 'package:pingme/services/chat/chat_store.dart';
import 'package:pingme/services/realtime/realtime_service.dart';
import 'package:pingme/ui/theme.dart';

final me = PingMeUser(id: 'me-id', username: 'aditya');

/// AuthService that never touches the network or secure storage.
class FakeAuth extends AuthService {
  FakeAuth({PingMeUser? signedInAs}) : _fakeUser = signedInAs;
  final PingMeUser? _fakeUser;

  @override
  PingMeUser? get user => _fakeUser;
  @override
  bool get isSignedIn => _fakeUser != null;
  @override
  Future<bool> restoreSession() async => isSignedIn;
}

/// Realtime connection that stays offline (no sockets, no timers).
class OfflineRealtime extends RealtimeService {
  OfflineRealtime(AuthService auth) : super(auth: auth);
  @override
  void start() {}
  @override
  Future<void> stop() async {}
  @override
  bool sendFrame(Map<String, dynamic> frame) => false;
}

class FakeChatApi with NoGroupApi implements ChatApi {
  @override
  Future<MediaInfo> uploadMedia(String conversationId, Uint8List bytes, {String? name}) =>
      throw UnimplementedError();
  @override
  Future<Uint8List> downloadMedia(String mediaId) => throw UnimplementedError();

  @override
  Future<List<ConversationSummary>> conversations() async => [
        ConversationSummary(
          id: 'c1',
          otherUser: PingMeUser(id: 'bob-id', username: 'bob', displayName: 'Bob'),
          updatedAt: DateTime.now(),
          lastMessage: ChatMessage(
            id: 'm1',
            clientId: 'm1',
            conversationId: 'c1',
            senderId: 'bob-id',
            content: 'see you at 5',
            createdAt: DateTime.now(),
          ),
          unreadCount: 2,
        ),
      ];

  @override
  Future<List<ChatMessage>> messages(String conversationId, {String? before, int limit = 50}) async => [
        ChatMessage(id: 'm1', clientId: 'm1', conversationId: 'c1', senderId: 'bob-id', content: 'see you at 5', createdAt: DateTime.now()),
      ];

  @override
  Future<String> startConversation(String username) async => 'c1';

  @override
  Future<void> deleteMessage(String messageId, {required bool forEveryone}) async {}
}

void main() {
  // The pulsing call ring would keep pumpAndSettle waiting forever.
  setUpAll(() => Motion.loops = false);

  testWidgets('signed out: shows Continue with Google', (tester) async {
    await tester.pumpWidget(MaterialApp(home: AuthGate(auth: FakeAuth())));
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text('Continue with Google'), findsOneWidget);
    expect(find.text('Log in with email'), findsOneWidget);
  });

  testWidgets('signed in: chat list with unread badge and offline banner', (tester) async {
    final auth = FakeAuth(signedInAs: me);
    await tester.pumpWidget(MaterialApp(
      home: SignedInShell(
        auth: auth,
        chatApi: FakeChatApi(),
        realtime: OfflineRealtime(auth),
        createMedia: () => throw UnimplementedError(),
        chatCache: MemoryChatCache(),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('see you at 5'), findsOneWidget);
    expect(find.text('2'), findsOneWidget); // unread count on the chat
    expect(find.text('1'), findsOneWidget); // chats with unread, on the Chats tab
    expect(find.text('Calls'), findsOneWidget); // bottom tabs
    expect(find.text('You'), findsOneWidget);
    expect(find.text('New chat'), findsOneWidget);
    expect(find.textContaining('Waiting for Wi-Fi'), findsOneWidget);
  });

  testWidgets('chat screen: a message typed offline shows the waiting clock', (tester) async {
    final auth = FakeAuth(signedInAs: me);
    final store = ChatStore(api: FakeChatApi(), myId: me.id, sendFrame: (_) => false);
    await store.loadConversations();

    await tester.pumpWidget(MaterialApp(
      home: ChatScreen(
        conversationId: 'c1',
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
    expect(find.text('see you at 5'), findsOneWidget);
    expect(find.byTooltip('Call Bob'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'on my way');
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();

    expect(find.text('on my way'), findsOneWidget);
    expect(find.byIcon(Icons.schedule), findsOneWidget); // waiting-to-send clock
    expect(find.textContaining('1 message(s) will send'), findsOneWidget);
  });

  testWidgets('chat with someone you blocked: no message box, an Unblock bar', (tester) async {
    final auth = FakeAuth(signedInAs: me);
    final store = ChatStore(api: FakeChatApi(), myId: me.id, sendFrame: (_) => false);
    await store.loadConversations();
    BlockList.instance.debugSet([PingMeUser(id: 'bob-id', username: 'bob', displayName: 'Bob')]);
    addTearDown(() => BlockList.instance.debugSet([]));

    await tester.pumpWidget(MaterialApp(
      home: ChatScreen(
        conversationId: 'c1',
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
    expect(find.text('You blocked Bob'), findsOneWidget);
    expect(find.text('Unblock'), findsOneWidget);
    expect(find.byTooltip('Send'), findsNothing);
  });

  testWidgets('call screen: centred, incoming shows the caller with Accept/Decline', (tester) async {
    final calls = CallController(
      send: (_, __, ___) async {},
      createMedia: () => throw UnimplementedError(),
      iceConfiguration: () async => null,
    );
    await calls.handleMessage({
      'type': 'call',
      'from': 'bob-id',
      'payload': {'call_id': 'c1', 'caller_name': 'bob'},
    });
    await tester.pumpWidget(MaterialApp(home: CallScreen(controller: calls)));

    expect(find.text('bob'), findsOneWidget);
    expect(find.text('Incoming PingMe call'), findsOneWidget);
    expect(find.text('Accept'), findsOneWidget);
    expect(find.text('Decline'), findsOneWidget);
    final screenCentre = tester.getSize(find.byType(Scaffold)).width / 2;
    expect(tester.getCenter(find.text('bob')).dx, closeTo(screenCentre, 1));
  });

  testWidgets('an incoming call opens the call screen from the chat list', (tester) async {
    final auth = FakeAuth(signedInAs: me);
    final realtime = OfflineRealtime(auth);
    await tester.pumpWidget(MaterialApp(
      navigatorKey: navigatorKey,
      home: SignedInShell(
        auth: auth,
        chatApi: FakeChatApi(),
        realtime: realtime,
        createMedia: () => throw UnimplementedError(),
        chatCache: MemoryChatCache(),
      ),
    ));
    await tester.pumpAndSettle();

    await realtime.signaling.onMessage!({
      'type': 'call',
      'from': 'bob-id',
      'payload': {'call_id': 'c1', 'caller_name': 'bob'},
    });
    await tester.pumpAndSettle();

    expect(find.text('Incoming PingMe call'), findsOneWidget);
    expect(find.text('Accept'), findsOneWidget);
  });

  test('server URLs default to the emulator host', () {
    expect(AppConfig.signalingServerUrl, 'ws://10.0.2.2:8000');
    expect(AppConfig.apiBaseUrl, 'http://10.0.2.2:8000');
  });

  // --- stage 3 -----------------------------------------------------------------

  Future<ChatStore> pumpChat(WidgetTester tester, {List<Map<String, dynamic>>? frames}) async {
    final auth = FakeAuth(signedInAs: me);
    final store = ChatStore(
      api: FakeChatApi(),
      myId: me.id,
      sendFrame: (f) {
        frames?.add(f);
        return frames != null;
      },
    );
    await store.loadConversations();
    await tester.pumpWidget(MaterialApp(
      home: ChatScreen(
        conversationId: 'c1',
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

  testWidgets('swipe a message to reply: the reply bar shows, and the reply is quoted', (tester) async {
    final frames = <Map<String, dynamic>>[];
    await pumpChat(tester, frames: frames);

    await tester.drag(find.text('see you at 5'), const Offset(120, 0));
    await tester.pumpAndSettle();
    expect(find.text('Replying to Bob'), findsOneWidget);

    await tester.enterText(find.byType(TextField), 'ok!');
    await tester.tap(find.byTooltip('Send'));
    await tester.pumpAndSettle();

    expect(find.text('Replying to Bob'), findsNothing);
    final send = frames.lastWhere((f) => f['type'] == 'chat.send')['payload'] as Map;
    expect(send['reply_to_id'], 'm1');
    // The new bubble quotes Bob's message above its own text.
    expect(find.text('Bob'), findsWidgets);
    expect(find.text('see you at 5'), findsNWidgets(2));
  });

  testWidgets('long-press Reply, then cancel the reply', (tester) async {
    await pumpChat(tester);
    await tester.longPress(find.text('see you at 5'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Reply'));
    await tester.pumpAndSettle();
    expect(find.text('Replying to Bob'), findsOneWidget);
    await tester.tap(find.byTooltip('Cancel reply'));
    await tester.pumpAndSettle();
    expect(find.text('Replying to Bob'), findsNothing);
  });

  testWidgets("someone else's message offers only Delete for me", (tester) async {
    await pumpChat(tester);
    await tester.longPress(find.text('see you at 5'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    expect(find.text('Delete for me'), findsOneWidget);
    expect(find.text('Delete for everyone'), findsNothing);
    await tester.tap(find.text('Delete for me'));
    await tester.pumpAndSettle();
    expect(find.text('see you at 5'), findsNothing);
  });

  testWidgets('a message deleted for everyone shows as deleted', (tester) async {
    final store = await pumpChat(tester);
    store.handleEvent({
      'type': 'chat.deleted',
      'payload': {'conversation_id': 'c1', 'message_id': 'm1', 'deleted_at': '2026-12-04T10:00:00Z'},
    });
    await tester.pumpAndSettle();
    expect(find.text('see you at 5'), findsNothing);
    expect(find.text('This message was deleted'), findsOneWidget);
  });

  testWidgets('header shows online, then last seen', (tester) async {
    final frames = <Map<String, dynamic>>[];
    final store = await pumpChat(tester, frames: frames);
    expect(frames.where((f) => f['type'] == 'chat.watch'), hasLength(1));
    expect(find.text('@bob'), findsOneWidget);

    store.handleEvent({'type': 'chat.presence', 'payload': {'user_id': 'bob-id', 'online': true}});
    await tester.pumpAndSettle();
    expect(find.text('online'), findsOneWidget);

    final seen = DateTime.now().subtract(const Duration(minutes: 5));
    store.handleEvent({
      'type': 'chat.presence',
      'payload': {'user_id': 'bob-id', 'online': false, 'last_seen_at': seen.toUtc().toIso8601String()},
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('last seen'), findsOneWidget);

    await tester.pumpWidget(const SizedBox());
    expect(frames.where((f) => f['type'] == 'chat.unwatch'), hasLength(1));
  });

  test('last seen labels', () {
    final now = DateTime(2026, 12, 4, 22, 0);
    expect(lastSeenLabel(DateTime(2026, 12, 4, 21, 42), now: now), 'last seen today at 21:42');
    expect(lastSeenLabel(DateTime(2026, 12, 3, 8, 5), now: now), 'last seen yesterday at 08:05');
    expect(lastSeenLabel(DateTime(2026, 11, 30, 14, 5), now: now), 'last seen Mon at 14:05');
    expect(lastSeenLabel(DateTime(2026, 11, 3, 9, 0), now: now), 'last seen 3 Nov');
    expect(lastSeenLabel(DateTime(2025, 11, 3, 9, 0), now: now), 'last seen 3 Nov 2025');
  });
}
