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
}

class RestChatApi implements ChatApi {
  RestChatApi(this.auth);

  final AuthService auth;

  @override
  Future<List<ConversationSummary>> conversations() async {
    final rows = await auth.authorizedGet('/conversations/') as List<dynamic>;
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
}
