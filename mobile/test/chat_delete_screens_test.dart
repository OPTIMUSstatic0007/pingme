import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/screens/chat_list_screen.dart';
import 'package:pingme/screens/chat_screen.dart';
import 'package:pingme/services/api/api_client.dart';
import 'package:pingme/services/auth/auth_service.dart';
import 'package:pingme/services/call/call_controller.dart';
import 'package:pingme/services/chat/chat_models.dart';
import 'package:pingme/services/chat/chat_store.dart';
import 'package:pingme/ui/theme.dart';
import 'delete_api.dart';
import 'fake_shell.dart';

void main() {
  setUpAll(() => Motion.loops = false);

  late DeleteApi api;
  late ChatStore store;
  late FakeAuth auth;
  late CallController calls;

  setUp(() async {
    api = DeleteApi();
    store = ChatStore(api: api, myId: me, sendFrame: (_) => false);
    await store.loadConversations();
    auth = FakeAuth(signedInAs: PingMeUser(id: me, username: 'me'));
    calls = CallController(
      send: (_, __, ___) async {},
      createMedia: () => throw UnimplementedError(),
      iceConfiguration: () async => null,
    );
  });

  Future<void> pumpList(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: ChatListScreen(auth: auth, realtime: OfflineRealtime(auth), store: store, calls: calls),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('long-press a chat, Delete chat, confirm: it leaves the list', (tester) async {
    await pumpList(tester);

    await tester.longPress(find.text('Bob'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete chat'));
    await tester.pumpAndSettle();
    expect(find.text('Delete chat with Bob?'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(api.calls, ['deleteChat $chat']);
    expect(find.text('Bob'), findsNothing);
  });

  testWidgets('long-press a group, Delete group, confirm: it leaves the list', (tester) async {
    await pumpList(tester);

    await tester.longPress(find.text('Trip'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete group'));
    await tester.pumpAndSettle();
    expect(find.text('Delete Trip?'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(api.calls, ['deleteChat $tripId']);
    expect(find.text('Trip'), findsNothing);
  });

  testWidgets('cancel keeps the chat', (tester) async {
    await pumpList(tester);

    await tester.longPress(find.text('Bob'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete chat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(api.calls, isEmpty);
    expect(find.text('Bob'), findsOneWidget);
  });

  testWidgets('a failed delete shows the server message and keeps the chat', (tester) async {
    api.error = ApiException(500, 'Server is busy');
    await pumpList(tester);

    await tester.longPress(find.text('Bob'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete chat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(find.text('Server is busy'), findsOneWidget);
    expect(find.text('Bob'), findsOneWidget);
  });

  testWidgets('chat screen menu: Delete chat goes back to the list', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => ChatScreen(
              conversationId: chat,
              store: store,
              realtime: OfflineRealtime(auth),
              calls: calls,
            ),
          )),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('More'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete chat'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(api.calls, ['deleteChat $chat']);
    expect(find.byType(ChatScreen), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('an open chat closes when it is deleted somewhere else', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(MaterialPageRoute(
            builder: (_) => ChatScreen(
              conversationId: tripId,
              store: store,
              realtime: OfflineRealtime(auth),
              calls: calls,
            ),
          )),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.byType(ChatScreen), findsOneWidget);

    store.handleEvent({'type': 'chat.group_deleted', 'payload': {'conversation_id': tripId}});
    await tester.pumpAndSettle();

    expect(find.byType(ChatScreen), findsNothing);
    expect(find.text('open'), findsOneWidget);
  });

  testWidgets('a quote of a message I deleted shows as not available', (tester) async {
    api.history[chat] = [
      ChatMessage(
        id: 'r1',
        clientId: 'r1',
        conversationId: chat,
        senderId: bob,
        content: 'remember this?',
        createdAt: DateTime.now(),
        replyTo: ReplyPreview(id: 'old', senderId: bob, content: '', hidden: true),
      ),
    ];
    await tester.pumpWidget(MaterialApp(
      home: ChatScreen(conversationId: chat, store: store, realtime: OfflineRealtime(auth), calls: calls),
    ));
    await tester.pumpAndSettle();

    expect(find.text('remember this?'), findsOneWidget);
    expect(find.text('Message not available'), findsOneWidget);
  });
}
