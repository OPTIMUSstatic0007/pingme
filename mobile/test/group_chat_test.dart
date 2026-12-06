import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/screens/group_screens.dart';
import 'package:pingme/services/api/api_client.dart';
import 'package:pingme/services/auth/auth_service.dart';
import 'package:pingme/services/chat/chat_api.dart';
import 'package:pingme/services/chat/chat_models.dart';
import 'package:pingme/services/chat/chat_store.dart';

const me = 'me-id';
const gid = 'group-1';

PingMeUser person(String id, [String? name]) => PingMeUser(id: id, username: id, displayName: name);

GroupMember member(String id, String name, {bool admin = false}) =>
    GroupMember(user: person(id, name), role: admin ? 'admin' : 'member');

class GroupApi implements ChatApi {
  GroupApi() {
    detail = GroupDetail(id: gid, title: 'Trip', members: [
      member(me, 'Me', admin: true),
      member('bob', 'Bob'),
      member('carol', 'Carol'),
    ]);
  }

  late GroupDetail detail;
  bool removed = false;
  final calls = <String>[];
  final friends = [for (var i = 0; i < 12; i++) person('friend$i', 'Friend $i')];

  @override
  Future<List<ConversationSummary>> conversations() async => [
        if (!removed)
          ConversationSummary(
            id: gid,
            updatedAt: DateTime(2026, 1, 1),
            kind: 'group',
            groupTitle: detail.title,
            memberCount: detail.members.length,
            myRole: detail.isAdmin(me) ? 'admin' : 'member',
          ),
        for (final f in friends)
          ConversationSummary(id: 'dm-${f.id}', otherUser: f, updatedAt: DateTime(2025, 1, 1)),
      ];

  @override
  Future<GroupDetail> group(String conversationId) async {
    calls.add('group');
    if (removed) throw ApiException(404, 'Group not found');
    return detail;
  }

  @override
  Future<String> createGroup(String title, List<String> userIds) async {
    calls.add('create $title ${userIds.join(',')}');
    return gid;
  }

  @override
  Future<GroupDetail> addMembers(String conversationId, List<String> userIds) async {
    calls.add('add ${userIds.join(',')}');
    return detail;
  }

  @override
  Future<void> removeMember(String conversationId, String userId) async {
    calls.add('remove $userId');
    if (userId == me) removed = true;
  }

  @override
  Future<void> deleteChat(String conversationId) async {
    calls.add('deleteChat');
    removed = true;
  }

  @override
  Future<void> deleteGroup(String conversationId) async {
    calls.add('deleteGroup');
    removed = true;
  }

  @override
  Future<GroupDetail> renameGroup(String conversationId, String title) async => detail;

  @override
  Future<GroupDetail> setRole(String conversationId, String userId, {required bool admin}) async {
    calls.add('role $userId $admin');
    return detail;
  }

  @override
  Future<PingMeUser> lookupUser(String username) async => person('found', 'Found');

  @override
  Future<List<ChatMessage>> messages(String conversationId, {String? before, int limit = 50}) async => [];
  @override
  Future<String> startConversation(String username) async => throw UnimplementedError();
  @override
  Future<void> deleteMessage(String messageId, {required bool forEveryone}) async {}
  @override
  Future<MediaInfo> uploadMedia(String conversationId, Uint8List bytes, {String? name}) =>
      throw UnimplementedError();
  @override
  Future<Uint8List> downloadMedia(String mediaId) => throw UnimplementedError();
}

void main() {
  late GroupApi api;
  late ChatStore store;

  setUp(() async {
    api = GroupApi();
    store = ChatStore(api: api, myId: me, sendFrame: (_) => true);
    await store.loadConversations();
  });

  test('a group row from the server has a title and no other person', () {
    final row = ConversationSummary.fromJson({
      'id': 'g',
      'kind': 'group',
      'title': 'Weekend',
      'updated_at': '2026-12-04T10:00:00Z',
      'other_user': null,
      'member_count': 4,
      'my_role': 'admin',
      'unread_count': 2,
    });
    expect(row.isGroup, isTrue);
    expect(row.iAmAdmin, isTrue);
    expect(row.title, 'Weekend');
    expect(row.otherUser, isNull);

    final back = ConversationSummary.fromCache(row.toJson());
    expect(back.isGroup, isTrue);
    expect(back.title, 'Weekend');
    expect(back.memberCount, 4);

    // Rows from before groups existed still read as 1-to-1 chats.
    final old = ConversationSummary.fromCache({
      'id': 'd',
      'other_user': {'id': 'bob', 'username': 'bob'},
      'updated_at': '2026-12-04T10:00:00Z',
    });
    expect(old.isGroup, isFalse);
    expect(old.title, 'bob');
  });

  test('messages in a group are labelled with the sender name', () async {
    await pumpEventQueue(); // members load along with the chat list
    expect(store.senderName(gid, 'bob'), 'Bob');
    expect(store.senderName(gid, 'stranger'), 'Someone');
  });

  test('a group update from the server reloads the group', () async {
    await store.loadGroup(gid);
    api.calls.clear();
    store.handleEvent({
      'type': 'chat.group_updated',
      'payload': {'conversation_id': gid},
    });
    await pumpEventQueue();
    expect(api.calls, contains('group'));
  });

  test('removed from a group: it disappears from the list', () async {
    await store.loadGroup(gid);
    api.removed = true;
    store.handleEvent({
      'type': 'chat.group_updated',
      'payload': {'conversation_id': gid},
    });
    await pumpEventQueue();
    expect(store.conversation(gid), isNull);
    expect(store.groupOf(gid), isNull);
  });

  test('leaving removes the group on this phone', () async {
    await store.leaveGroup(gid);
    expect(api.calls, contains('remove $me'));
    expect(store.conversation(gid), isNull);
  });

  Future<void> pumpScreen(WidgetTester tester, Widget screen) async {
    await tester.pumpWidget(MaterialApp(home: screen));
    await tester.pumpAndSettle();
  }

  testWidgets('new group: name plus people, at most 9 others', (tester) async {
    await pumpScreen(tester, GroupPeopleScreen.create(store: store));
    expect(find.text('1 of 10 people, you included'), findsOneWidget);

    for (var i = 0; i < 10; i++) {
      final tile = find.text('Friend $i');
      await tester.scrollUntilVisible(tile, 200, scrollable: find.byType(Scrollable).first);
      await tester.tap(tile);
      await tester.pump();
    }
    expect(find.text('A group can have up to 10 people'), findsOneWidget);
    await tester.scrollUntilVisible(
      find.textContaining('of 10 people'),
      -200,
      scrollable: find.byType(Scrollable).first,
    );
    expect(find.text('10 of 10 people, you included'), findsOneWidget);

    await tester.tap(find.text('Create group'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600)); // the last snackbar slides away first
    expect(find.text('Give the group a name'), findsOneWidget);
    expect(api.calls.where((c) => c.startsWith('create')), isEmpty);

    final nameField = find.widgetWithText(TextField, 'Group name');
    await tester.scrollUntilVisible(nameField, -200, scrollable: find.byType(Scrollable).first);
    await tester.enterText(nameField, 'Trip');
    await tester.tap(find.text('Create group'));
    await tester.pumpAndSettle();
    final create = api.calls.firstWhere((c) => c.startsWith('create'));
    expect(create, startsWith('create Trip friend0,'));
    expect(create.split(',').length, 9);
  });

  testWidgets('group info: admins manage members, everyone can leave', (tester) async {
    await pumpScreen(tester, GroupInfoScreen(store: store, conversationId: gid));
    expect(find.text('Trip'), findsOneWidget);
    expect(find.text('3 of 10 people'), findsOneWidget);
    expect(find.text('Add people'), findsOneWidget);
    expect(find.text('Admin'), findsOneWidget);

    await tester.tap(find.text('Bob'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Make admin'));
    await tester.pumpAndSettle();
    expect(api.calls, contains('role bob true'));

    await tester.tap(find.text('Carol'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove from group'));
    await tester.pumpAndSettle();
    expect(api.calls, contains('remove carol'));
    expect(find.text('Leave group'), findsOneWidget);
  });

  testWidgets('group info: admins can delete the group for everyone', (tester) async {
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => Navigator.of(context).push(
            MaterialPageRoute(builder: (_) => GroupInfoScreen(store: store, conversationId: gid)),
          ),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    final delete = find.text('Delete group for everyone');
    await tester.scrollUntilVisible(delete, 200, scrollable: find.byType(Scrollable).first);
    await tester.tap(delete);
    await tester.pumpAndSettle();
    expect(find.text('Delete Trip for everyone?'), findsOneWidget);
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();

    expect(api.calls, contains('deleteGroup'));
    expect(store.conversation(gid), isNull);
    expect(find.byType(GroupInfoScreen), findsNothing);
  });

  testWidgets('group info: members see the list but no admin actions', (tester) async {
    api.detail = GroupDetail(id: gid, title: 'Trip', members: [
      member('bob', 'Bob', admin: true),
      member(me, 'Me'),
    ]);
    await pumpScreen(tester, GroupInfoScreen(store: store, conversationId: gid));
    expect(find.text('Add people'), findsNothing);
    expect(find.byTooltip('Rename group'), findsNothing);
    await tester.tap(find.text('Bob'));
    await tester.pumpAndSettle();
    expect(find.text('Make admin'), findsNothing);
    expect(find.text('Leave group'), findsOneWidget);
    expect(find.text('Delete group for everyone'), findsNothing);
  });
}
