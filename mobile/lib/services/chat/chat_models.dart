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
}
