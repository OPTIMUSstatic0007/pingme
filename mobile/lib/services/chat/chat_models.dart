import '../auth/auth_service.dart';

enum MessageStatus { pending, sent, delivered, read, failed }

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
      );

  /// Server id; null while the message is still waiting to be sent.
  String? id;
  final String clientId;
  final String conversationId;
  final String senderId;
  final String content;
  DateTime createdAt;
  DateTime? deliveredAt;
  DateTime? readAt;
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
        failed: json['failed'] == true,
        error: json['error'] as String?,
      );

  MessageStatus get status {
    if (failed) return MessageStatus.failed;
    if (readAt != null) return MessageStatus.read;
    if (deliveredAt != null) return MessageStatus.delivered;
    if (id != null) return MessageStatus.sent;
    return MessageStatus.pending;
  }

  static DateTime? _date(Object? value) =>
      value is String ? DateTime.parse(value).toLocal() : null;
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
        'other_user': {
          'id': otherUser.id,
          'username': otherUser.username,
          'display_name': otherUser.displayName,
        },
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
