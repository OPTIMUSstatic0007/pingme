import '../auth/auth_service.dart';

enum MessageStatus { pending, sent, delivered, read, failed }

/// The quoted message shown above a reply.
class ReplyPreview {
  ReplyPreview({
    required this.id,
    required this.senderId,
    required this.content,
    this.deletedAt,
    this.mediaKind,
    this.hidden = false,
  });

  factory ReplyPreview.fromJson(Map<String, dynamic> json) => ReplyPreview(
        id: json['id'] as String,
        senderId: json['sender_id'] as String,
        content: json['content'] as String,
        deletedAt: ChatMessage._date(json['deleted_at']),
        mediaKind: json['media_kind'] as String?,
        hidden: json['hidden'] == true,
      );

  factory ReplyPreview.of(ChatMessage message) => ReplyPreview(
        id: message.id!,
        senderId: message.senderId,
        content: message.content.length > 200 ? message.content.substring(0, 200) : message.content,
        deletedAt: message.deletedAt,
        mediaKind: message.media?.kind,
      );

  final String id;
  final String senderId;
  String content;
  DateTime? deletedAt;

  /// "image" or "pdf" when the quoted message has a file.
  final String? mediaKind;

  /// I deleted the quoted message for myself, so the server sent no text.
  final bool hidden;

  bool get deleted => deletedAt != null;

  /// What to show for the quoted message.
  String get preview => content.isNotEmpty ? content : MediaInfo.label(mediaKind, null);

  Map<String, dynamic> toJson() => {
        'id': id,
        'sender_id': senderId,
        'content': content,
        'deleted_at': deletedAt?.toUtc().toIso8601String(),
        if (mediaKind != null) 'media_kind': mediaKind,
        if (hidden) 'hidden': true,
      };
}

/// A photo or PDF sent with a message.
///
/// The server keeps the file for 48 hours; each phone keeps its own copy at
/// [localPath] (the sender's from the start, the other phone's once it has
/// downloaded it).
class MediaInfo {
  MediaInfo({
    required this.kind,
    required this.contentType,
    required this.size,
    required this.sha256,
    this.id,
    this.name,
    this.expiresAt,
    this.available = true,
    this.localPath,
  });

  factory MediaInfo.fromJson(Map<String, dynamic> json) => MediaInfo(
        id: json['id'] as String?,
        kind: json['kind'] as String,
        contentType: json['content_type'] as String,
        size: (json['size'] as num).toInt(),
        name: json['name'] as String?,
        sha256: json['sha256'] as String,
        expiresAt: ChatMessage._date(json['expires_at']),
        available: json['available'] != false,
        localPath: json['local_path'] as String?,
      );

  /// Server id; null until uploaded.
  String? id;
  final String kind; // "image" or "pdf"
  final String contentType;
  final int size;
  final String? name;

  /// Hex SHA-256 of the bytes; covered by the sender's signature.
  final String sha256;
  DateTime? expiresAt;

  /// Still downloadable from the server.
  bool available;

  /// This phone's copy, if it has one.
  String? localPath;

  bool get isImage => kind == 'image';

  /// "Photo", or the PDF's name.
  static String label(String? kind, String? name) =>
      kind == 'image' ? '📷 Photo' : '📄 ${name ?? 'PDF'}';

  String get displayLabel => label(kind, name);

  /// The server's newer details, keeping this phone's copy.
  void adopt(MediaInfo server) {
    id = server.id;
    expiresAt = server.expiresAt;
    available = server.available;
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'kind': kind,
        'content_type': contentType,
        'size': size,
        'name': name,
        'sha256': sha256,
        'expires_at': expiresAt?.toUtc().toIso8601String(),
        'available': available,
        if (localPath != null) 'local_path': localPath,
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
    this.media,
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
        media: _media(json['media']),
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

  /// A photo or PDF; [content] is then an optional caption.
  MediaInfo? media;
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
        if (media != null) 'media': media!.toJson(),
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
        media: _media(json['media']),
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
    media = null;
  }

  /// What the chat list shows for this message.
  String get preview => content.isNotEmpty ? content : (media?.displayLabel ?? '');

  MessageStatus get status {
    if (failed) return MessageStatus.failed;
    if (readAt != null) return MessageStatus.read;
    if (deliveredAt != null) return MessageStatus.delivered;
    if (id != null) return MessageStatus.sent;
    return MessageStatus.pending;
  }

  static DateTime? _date(Object? value) =>
      value is String ? DateTime.parse(value).toLocal() : null;

  static MediaInfo? _media(Object? value) =>
      value is Map ? MediaInfo.fromJson(value.cast<String, dynamic>()) : null;

  static ReplyPreview? _reply(Object? value) =>
      value is Map ? ReplyPreview.fromJson(value.cast<String, dynamic>()) : null;
}

class ConversationSummary {
  ConversationSummary({
    required this.id,
    this.otherUser,
    required this.updatedAt,
    this.lastMessage,
    this.unreadCount = 0,
    this.kind = 'direct',
    this.groupTitle,
    this.memberCount,
    this.myRole,
  });

  factory ConversationSummary.fromJson(Map<String, dynamic> json) => ConversationSummary(
        id: json['id'] as String,
        otherUser: _user(json['other_user']),
        updatedAt: DateTime.parse(json['updated_at'] as String).toLocal(),
        lastMessage: json['last_message'] == null
            ? null
            : ChatMessage.fromJson(json['last_message'] as Map<String, dynamic>),
        unreadCount: (json['unread_count'] as int?) ?? 0,
        kind: (json['kind'] as String?) ?? 'direct',
        groupTitle: json['title'] as String?,
        memberCount: json['member_count'] as int?,
        myRole: json['my_role'] as String?,
      );

  factory ConversationSummary.fromCache(Map<String, dynamic> json) => ConversationSummary(
        id: json['id'] as String,
        otherUser: _user(json['other_user']),
        updatedAt: DateTime.parse(json['updated_at'] as String).toLocal(),
        lastMessage: json['last_message'] == null
            ? null
            : ChatMessage.fromCache(json['last_message'] as Map<String, dynamic>),
        unreadCount: (json['unread_count'] as int?) ?? 0,
        kind: (json['kind'] as String?) ?? 'direct',
        groupTitle: json['title'] as String?,
        memberCount: json['member_count'] as int?,
        myRole: json['my_role'] as String?,
      );

  static PingMeUser? _user(Object? value) =>
      value is Map ? PingMeUser.fromJson(value.cast<String, dynamic>()) : null;

  final String id;

  /// The other person in a 1-to-1 chat; null for groups.
  final PingMeUser? otherUser;
  DateTime updatedAt;
  ChatMessage? lastMessage;
  int unreadCount;

  /// "direct" or "group".
  final String kind;
  final String? groupTitle;
  final int? memberCount;

  /// Groups: "admin" or "member".
  final String? myRole;

  bool get isGroup => kind == 'group';
  bool get iAmAdmin => myRole == 'admin';

  String get title => isGroup
      ? (groupTitle ?? 'Group')
      : (otherUser?.displayName ?? otherUser?.username ?? 'Chat');

  Map<String, dynamic> toJson() => {
        'id': id,
        'other_user': otherUser?.toJson(),
        'updated_at': updatedAt.toUtc().toIso8601String(),
        'last_message': lastMessage?.toJson(),
        'unread_count': unreadCount,
        'kind': kind,
        'title': groupTitle,
        'member_count': memberCount,
        'my_role': myRole,
      };
}

/// The most people a group can have, you included (the server enforces it).
const maxGroupMembers = 10;

class GroupMember {
  GroupMember({required this.user, required this.role});

  factory GroupMember.fromJson(Map<String, dynamic> json) => GroupMember(
        user: PingMeUser.fromJson((json['user'] as Map).cast<String, dynamic>()),
        role: json['role'] as String,
      );

  final PingMeUser user;
  final String role;

  bool get isAdmin => role == 'admin';
}

class GroupDetail {
  GroupDetail({required this.id, required this.title, required this.members});

  factory GroupDetail.fromJson(Map<String, dynamic> json) => GroupDetail(
        id: json['id'] as String,
        title: json['title'] as String,
        members: [
          for (final m in json['members'] as List) GroupMember.fromJson((m as Map).cast<String, dynamic>()),
        ],
      );

  final String id;
  final String title;
  final List<GroupMember> members;

  GroupMember? member(String userId) => members.where((m) => m.user.id == userId).firstOrNull;
  bool isAdmin(String userId) => member(userId)?.isAdmin ?? false;
}
