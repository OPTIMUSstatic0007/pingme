import 'dart:async';
import 'dart:typed_data';

import 'package:pingme/services/auth/auth_service.dart';
import 'package:pingme/services/chat/chat_api.dart';
import 'package:pingme/services/chat/chat_models.dart';
import 'no_group_api.dart';

const me = 'me-id';
const bob = 'bob-id';
const chat = 'chat-1';
const tripId = 'group-1';

/// A 1:1 chat with Bob and a group, until they are deleted.
class DeleteApi with NoGroupApi implements ChatApi {
  final calls = <String>[];

  /// Thrown by the delete calls when set.
  Object? error;
  bool chatListed = true;
  bool groupListed = true;

  /// When set, conversations() waits on these, oldest call first.
  final pending = <Completer<List<ConversationSummary>>>[];
  bool holdLists = false;

  @override
  Future<List<ConversationSummary>> conversations() {
    if (holdLists) {
      final c = Completer<List<ConversationSummary>>();
      pending.add(c);
      return c.future;
    }
    return Future.value(listed());
  }

  List<ConversationSummary> listed() => [
        if (chatListed)
          ConversationSummary(
            id: chat,
            otherUser: PingMeUser(id: bob, username: 'bob', displayName: 'Bob'),
            updatedAt: DateTime(2026, 1, 2),
          ),
        if (groupListed)
          ConversationSummary(id: tripId, kind: 'group', groupTitle: 'Trip', updatedAt: DateTime(2026, 1, 1)),
      ];

  @override
  Future<GroupDetail> group(String conversationId) async => GroupDetail(id: tripId, title: 'Trip', members: []);

  @override
  Future<void> deleteChat(String conversationId) async {
    if (error != null) throw error!;
    calls.add('deleteChat $conversationId');
  }

  @override
  Future<void> deleteGroup(String conversationId) async {
    if (error != null) throw error!;
    calls.add('deleteGroup $conversationId');
  }

  /// What the server returns when a chat is opened.
  final history = <String, List<ChatMessage>>{};

  /// When set, the next messages() call waits on this.
  Completer<List<ChatMessage>>? holdMessages;

  @override
  Future<List<ChatMessage>> messages(String conversationId, {String? before, int limit = 50}) async {
    final hold = holdMessages;
    if (hold != null) {
      holdMessages = null;
      return hold.future;
    }
    return history[conversationId] ?? [];
  }
  @override
  Future<String> startConversation(String username) async => chat;
  @override
  Future<void> deleteMessage(String messageId, {required bool forEveryone}) async {}
  @override
  Future<MediaInfo> uploadMedia(String conversationId, Uint8List bytes, {String? name}) =>
      throw UnimplementedError();
  @override
  Future<Uint8List> downloadMedia(String mediaId) => throw UnimplementedError();
}
