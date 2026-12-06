import 'package:pingme/services/auth/auth_service.dart';
import 'package:pingme/services/chat/chat_api.dart';
import 'package:pingme/services/chat/chat_models.dart';

/// For fake ChatApis in tests that don't use groups.
mixin NoGroupApi implements ChatApi {
  @override
  Future<PingMeUser> lookupUser(String username) => throw UnimplementedError();
  @override
  Future<String> createGroup(String title, List<String> userIds) => throw UnimplementedError();
  @override
  Future<GroupDetail> group(String conversationId) => throw UnimplementedError();
  @override
  Future<GroupDetail> renameGroup(String conversationId, String title) => throw UnimplementedError();
  @override
  Future<GroupDetail> addMembers(String conversationId, List<String> userIds) =>
      throw UnimplementedError();
  @override
  Future<void> removeMember(String conversationId, String userId) => throw UnimplementedError();
  @override
  Future<GroupDetail> setRole(String conversationId, String userId, {required bool admin}) =>
      throw UnimplementedError();
  @override
  Future<void> deleteChat(String conversationId) => throw UnimplementedError();
  @override
  Future<void> deleteGroup(String conversationId) => throw UnimplementedError();
}
