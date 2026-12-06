import 'dart:typed_data';

import '../auth/auth_service.dart';
import 'chat_models.dart';

/// REST calls the chat needs. An interface so ChatStore can be unit-tested.
abstract class ChatApi {
  Future<List<ConversationSummary>> conversations();
  Future<List<ChatMessage>> messages(String conversationId, {String? before, int limit});

  /// Find [username] and open (or reuse) a conversation with them.
  Future<String> startConversation(String username);

  /// Delete for everyone (your own, within 1 hour) or only for you.
  Future<void> deleteMessage(String messageId, {required bool forEveryone});

  /// Upload a photo or PDF for one chat (the server keeps it 48 hours).
  Future<MediaInfo> uploadMedia(String conversationId, Uint8List bytes, {String? name});

  /// Download a photo or PDF. Throws ApiException 410 once it is gone.
  Future<Uint8List> downloadMedia(String mediaId);

  /// Find someone by username (to add them to a group).
  Future<PingMeUser> lookupUser(String username);

  // --- groups (up to 10 people) ---

  /// Returns the new group's conversation id. You become its admin.
  Future<String> createGroup(String title, List<String> userIds);
  Future<GroupDetail> group(String conversationId);
  Future<GroupDetail> renameGroup(String conversationId, String title);
  Future<GroupDetail> addMembers(String conversationId, List<String> userIds);

  /// An admin removing someone, or your own id to leave.
  Future<void> removeMember(String conversationId, String userId);
  Future<GroupDetail> setRole(String conversationId, String userId, {required bool admin});

  /// Delete a chat from my list (the others keep theirs). For a group: leave it.
  Future<void> deleteChat(String conversationId);

  /// Admins: delete a group and its messages for everyone.
  Future<void> deleteGroup(String conversationId);
}

class RestChatApi implements ChatApi {
  RestChatApi(this.auth);

  final AuthService auth;

  @override
  Future<List<ConversationSummary>> conversations() async {
    final rows =
        await auth.authorizedGet('/conversations/', query: {'include_groups': 'true'}) as List<dynamic>;
    return rows.map((r) => ConversationSummary.fromJson(r as Map<String, dynamic>)).toList();
  }

  @override
  Future<List<ChatMessage>> messages(String conversationId, {String? before, int limit = 50}) async {
    final rows = await auth.authorizedGet(
      '/messages/$conversationId',
      query: {'limit': '$limit', if (before != null) 'before': before},
    ) as List<dynamic>;
    return rows.map((r) => ChatMessage.fromJson(r as Map<String, dynamic>)).toList();
  }

  @override
  Future<String> startConversation(String username) async {
    final person = await auth.lookupUser(username);
    final conversation =
        await auth.authorizedPost('/conversations/', body: {'user_id': person.id});
    return (conversation as Map<String, dynamic>)['id'] as String;
  }

  @override
  Future<void> deleteMessage(String messageId, {required bool forEveryone}) =>
      auth.authorizedDelete('/messages/$messageId?for_everyone=$forEveryone');

  @override
  Future<MediaInfo> uploadMedia(String conversationId, Uint8List bytes, {String? name}) async {
    final json = await auth.authorizedPostBytes(
      '/media/',
      bytes,
      query: {'conversation_id': conversationId, if (name != null) 'name': name},
    );
    return MediaInfo.fromJson((json as Map).cast<String, dynamic>());
  }

  @override
  Future<Uint8List> downloadMedia(String mediaId) =>
      auth.authorizedBytes('/media/$mediaId', timeout: const Duration(minutes: 3));

  @override
  Future<PingMeUser> lookupUser(String username) => auth.lookupUser(username);

  @override
  Future<String> createGroup(String title, List<String> userIds) async {
    final json = await auth.authorizedPost('/groups/', body: {'title': title, 'member_ids': userIds});
    return (json as Map)['id'] as String;
  }

  GroupDetail _detail(Object? json) => GroupDetail.fromJson((json as Map).cast<String, dynamic>());

  @override
  Future<GroupDetail> group(String conversationId) async =>
      _detail(await auth.authorizedGet('/groups/$conversationId'));

  @override
  Future<GroupDetail> renameGroup(String conversationId, String title) async =>
      _detail(await auth.authorizedPatch('/groups/$conversationId', body: {'title': title}));

  @override
  Future<GroupDetail> addMembers(String conversationId, List<String> userIds) async => _detail(
      await auth.authorizedPost('/groups/$conversationId/members', body: {'user_ids': userIds}));

  @override
  Future<void> removeMember(String conversationId, String userId) =>
      auth.authorizedDelete('/groups/$conversationId/members/$userId');

  @override
  Future<void> deleteChat(String conversationId) => auth.authorizedDelete('/conversations/$conversationId');

  @override
  Future<void> deleteGroup(String conversationId) => auth.authorizedDelete('/groups/$conversationId');

  @override
  Future<GroupDetail> setRole(String conversationId, String userId, {required bool admin}) async =>
      _detail(await auth.authorizedPut('/groups/$conversationId/members/$userId/role',
          body: {'role': admin ? 'admin' : 'member'}));
}
