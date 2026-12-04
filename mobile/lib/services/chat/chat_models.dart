import '../auth/auth_service.dart';

enum MessageStatus { pending, sent, delivered, read, failed }

/// The quoted message shown above a reply.
class ReplyPreview {
  ReplyPreview({required this.id, required this.senderId, required this.content, this.deletedAt});

  factory ReplyPreview.fromJson(Map<String, dynamic> json) => ReplyPreview(
        id: json['id'] as String,
        senderId: json['sender_id'] as String,
        content: json['content'] as String,
        deletedAt: ChatMessage._date(json['deleted_at']),
      );

  factory ReplyPreview.of(ChatMessage message) => ReplyPreview(
        id: message.id!,
        senderId: message.senderId,
        content: message.content.length > 200 ? message.content.substring(0, 200) : message.content,
        deletedAt: message.deletedAt,
      );

  final String id;
  final String senderId;
  String content;
  DateTime? deletedAt;

  bool get deleted => deletedAt != null;

  Map<String, dynamic> toJson() => {
        'id': id,
        'sender_id': senderId,
        'content': content,
        'deleted_at': deletedAt?.toUtc().toIso8601String(),
      };
}

/// Online / last seen of another person. Both empty when hidden.
class Presence {
  const Presence({this.online = false, this.lastSeenAt});

  factory Presence.fromJson(Map<String, dynamic> json) => Presence(
        online: json['online'] == true,
        lastSeenAt: ChatMessage._date(json['last_seen_at']),
      );

  final bool online;
  final DateTime? lastSeenAt;
}

class ChatMessage {
  ChatMessage({
    required this.clientId,
    required this.conversationId,
    required this.senderId,
    required this.content,
    required this.createdAt,
    this.id,
    this.deliveredAt,
    this.readAt,
    this.replyTo,
    this.deletedAt,
    this.signature,
    this.failed = false,
    this.error,
  });

  factory ChatMessage.fromJson(Map<String, dynamic> json) => ChatMessage(
        id: json['id'] as String,
        clientId: (json['client_id'] as String?) ?? json['id'] as String,
        conversationId: json['conversation_id'] as String,
        senderId: json['sender_id'] as String,
        content: json['content'] as String,
        createdAt: DateTime.parse(json['created_at'] as String).toLocal(),
        deliveredAt: _date(json['delivered_at']),
        readAt: _date(json['read_at']),
        replyTo: _reply(json['reply_to']),
        deletedAt: _date(json['deleted_at']),
        signature: json['signature'] as String?,
      );

  /// Server id; null while the message is still waiting to be sent.
  String? id;
  final String clientId;
  final String conversationId;
  final String senderId;
  /// Emptied when the sender deletes it for everyone.
  String content;
  DateTime createdAt;
  DateTime? deliveredAt;
  DateTime? readAt;

  /// The message this one answers, if any.
  ReplyPreview? replyTo;

  /// Set when the sender deleted it for everyone.
  DateTime? deletedAt;

  /// Sender's signature (base64), made on their phone; null from older apps.
  String? signature;
  bool failed;
  String? error;

  /// Same shape as the server's message JSON, plus local-only fields, so
  /// the on-phone cache can store it (id is null while still unsent).
  Map<String, dynamic> toJson() => {
        'id': id,
        'client_id': clientId,
        'conversation_id': conversationId,
        'sender_id': senderId,
        'content': content,
        'created_at': createdAt.toUtc().toIso8601String(),
        'delivered_at': deliveredAt?.toUtc().toIso8601String(),
        'read_at': readAt?.toUtc().toIso8601String(),
        if (replyTo != null) 'reply_to': replyTo!.toJson(),
        if (deletedAt != null) 'deleted_at': deletedAt!.toUtc().toIso8601String(),
        if (signature != null) 'signature': signature,
        if (failed) 'failed': true,
        if (error != null) 'error': error,
      };

  /// Read a message back from the cache (unlike [ChatMessage.fromJson], id
  /// may be null for a message still waiting to be sent).
  factory ChatMessage.fromCache(Map<String, dynamic> json) => ChatMessage(
        id: json['id'] as String?,
        clientId: json['client_id'] as String,
        conversationId: json['conversation_id'] as String,
        senderId: json['sender_id'] as String,
        content: json['content'] as String,
        createdAt: DateTime.parse(json['created_at'] as String).toLocal(),
        deliveredAt: _date(json['delivered_at']),
        readAt: _date(json['read_at']),
        replyTo: _reply(json['reply_to']),
        deletedAt: _date(json['deleted_at']),
        signature: json['signature'] as String?,
        failed: json['failed'] == true,
        error: json['error'] as String?,
      );

  bool get deleted => deletedAt != null;

  /// Mark as deleted for everyone: the text is gone on both phones.
  void markDeleted(DateTime at) {
    deletedAt = at;
    content = '';
    replyTo = null;
    signature = null;
  }

  MessageStatus get status {
    if (failed) return MessageStatus.failed;
    if (readAt != null) return MessageStatus.read;
    if (deliveredAt != null) return MessageStatus.delivered;
    if (id != null) return MessageStatus.sent;
    return MessageStatus.pending;
  }

  static DateTime? _date(Object? value) =>
      value is String ? DateTime.parse(value).toLocal() : null;

  static ReplyPreview? _reply(Object? value) =>
      value is Map ? ReplyPreview.fromJson(value.cast<String, dynamic>()) : null;
}

class ConversationSummary {
  ConversationSummary({
    required this.id,
    required this.otherUser,
    required this.updatedAt,
    this.lastMessage,
    this.unreadCount = 0,
  });

  factory ConversationSummary.fromJson(Map<String, dynamic> json) => ConversationSummary(
        id: json['id'] as String,
        otherUser: PingMeUser.fromJson(json['other_user'] as Map<String, dynamic>),
        updatedAt: DateTime.parse(json['updated_at'] as String).toLocal(),
        lastMessage: json['last_message'] == null
            ? null
            : ChatMessage.fromJson(json['last_message'] as Map<String, dynamic>),
        unreadCount: (json['unread_count'] as int?) ?? 0,
      );

  final String id;
  final PingMeUser otherUser;
  DateTime updatedAt;
  ChatMessage? lastMessage;
  int unreadCount;

  String get title => otherUser.displayName ?? otherUser.username;

  Map<String, dynamic> toJson() => {
        'id': id,
        'other_user': otherUser.toJson(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        'last_message': lastMessage?.toJson(),
        'unread_count': unreadCount,
      };

  factory ConversationSummary.fromCache(Map<String, dynamic> json) => ConversationSummary(
        id: json['id'] as String,
        otherUser: PingMeUser.fromJson(json['other_user'] as Map<String, dynamic>),
        updatedAt: DateTime.parse(json['updated_at'] as String).toLocal(),
        lastMessage: json['last_message'] == null
            ? null
            : ChatMessage.fromCache(json['last_message'] as Map<String, dynamic>),
        unreadCount: (json['unread_count'] as int?) ?? 0,
      );
}
