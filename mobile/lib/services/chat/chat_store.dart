import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'chat_api.dart';
import 'chat_models.dart';

/// Chat state for the signed-in user: chat list, messages, ticks, typing and
/// the outbox of messages not yet confirmed by the server.
///
/// Messages are added on screen immediately (clock icon) and sent over /ws.
/// If the connection is down they wait in the outbox and are re-sent when it
/// comes back; the same client_id means the server never stores them twice.
class ChatStore extends ChangeNotifier {
  ChatStore({
    required this.api,
    required this.myId,
    required bool Function(Map<String, dynamic> frame) sendFrame,
    Random? random,
  })  : _sendFrame = sendFrame,
        _random = random ?? Random.secure();

  final ChatApi api;
  final String myId;
  final bool Function(Map<String, dynamic> frame) _sendFrame;
  final Random _random;

  static const pageSize = 50;
  static const _typingTimeout = Duration(seconds: 6);

  List<ConversationSummary> _conversations = [];
  final Map<String, List<ChatMessage>> _messages = {};
  final Map<String, bool> _hasMore = {};
  final Map<String, Timer> _typing = {};
  final List<ChatMessage> _outbox = [];

  /// Every server message id we have seen, so a redelivered message is
  /// never shown or counted twice (even before a chat's history is loaded).
  final Set<String> _seenIds = {};
  String? _openConversation;
  bool loadingConversations = false;
  String? lastError;

  List<ConversationSummary> get conversations => List.unmodifiable(_conversations);
  List<ChatMessage> messagesFor(String conversationId) =>
      List.unmodifiable(_messages[conversationId] ?? const []);
  bool hasOlder(String conversationId) => _hasMore[conversationId] ?? true;
  bool isTyping(String conversationId) => _typing.containsKey(conversationId);
  int get pendingCount => _outbox.length;
  ConversationSummary? conversation(String id) =>
      _conversations.where((c) => c.id == id).firstOrNull;

  // --- loading ---------------------------------------------------------------

  Future<void> loadConversations() async {
    loadingConversations = true;
    notifyListeners();
    try {
      _conversations = await api.conversations();
      _sortConversations();
      lastError = null;
    } catch (e) {
      lastError = 'Could not load chats';
      debugPrint('[ChatStore] loadConversations: $e');
    } finally {
      loadingConversations = false;
      notifyListeners();
    }
  }

  Future<void> open(String conversationId) async {
    _openConversation = conversationId;
    if (!_messages.containsKey(conversationId)) {
      try {
        final page = await api.messages(conversationId, limit: pageSize);
        _mergeMessages(conversationId, page);
        _hasMore[conversationId] = page.length == pageSize;
      } catch (e) {
        debugPrint('[ChatStore] open: $e');
      }
    }
    _markRead(conversationId);
    notifyListeners();
  }

  void close(String conversationId) {
    if (_openConversation == conversationId) _openConversation = null;
  }

  Future<void> loadOlder(String conversationId) async {
    final list = _messages[conversationId];
    final oldest = list?.where((m) => m.id != null).firstOrNull;
    if (oldest == null || !hasOlder(conversationId)) return;
    try {
      final page = await api.messages(conversationId, before: oldest.id, limit: pageSize);
      _mergeMessages(conversationId, page);
      _hasMore[conversationId] = page.length == pageSize;
      notifyListeners();
    } catch (e) {
      debugPrint('[ChatStore] loadOlder: $e');
    }
  }

  Future<String> startConversation(String username) async {
    final id = await api.startConversation(username);
    await loadConversations();
    return id;
  }

  // --- sending ---------------------------------------------------------------

  void send(String conversationId, String text) {
    final content = text.trim();
    if (content.isEmpty) return;
    final message = ChatMessage(
      clientId: _newClientId(),
      conversationId: conversationId,
      senderId: myId,
      content: content,
      createdAt: DateTime.now(),
    );
    (_messages[conversationId] ??= []).add(message);
    _outbox.add(message);
    _touchConversation(conversationId, message);
    _trySend(message);
    notifyListeners();
  }

  /// Retry a message that failed (e.g. rejected by the server).
  void retry(ChatMessage message) {
    message.failed = false;
    message.error = null;
    if (!_outbox.contains(message)) _outbox.add(message);
    _trySend(message);
    notifyListeners();
  }

  /// Called each time the connection is (re)established.
  void flushOutbox() {
    for (final message in List.of(_outbox)) {
      _trySend(message);
    }
    // Catch up on anything that changed while we were offline.
    loadConversations();
  }

  void sendTyping(String conversationId, bool typing) {
    _sendFrame({
      'type': 'chat.typing',
      'payload': {'conversation_id': conversationId, 'typing': typing},
    });
  }

  bool _trySend(ChatMessage message) => _sendFrame({
        'type': 'chat.send',
        'payload': {
          'conversation_id': message.conversationId,
          'client_id': message.clientId,
          'content': message.content,
        },
      });

  // --- server events ---------------------------------------------------------

  void handleEvent(Map<String, dynamic> event) {
    final payload = (event['payload'] as Map?)?.cast<String, dynamic>() ?? const {};
    switch (event['type']) {
      case 'chat.sent':
        _onSent(payload);
      case 'chat.message':
        _onIncoming(payload);
      case 'chat.delivered':
        _onDelivered(payload);
      case 'chat.read':
        _onRead(payload);
      case 'chat.typing':
        _onTyping(payload);
      case 'chat.error':
        _onError(payload);
    }
    notifyListeners();
  }

  void _onSent(Map<String, dynamic> payload) {
    final saved = ChatMessage.fromJson((payload['message'] as Map).cast<String, dynamic>());
    final clientId = payload['client_id'] as String?;
    final list = _messages[saved.conversationId] ??= [];
    final local = list.where((m) => m.clientId == clientId).firstOrNull;
    if (local != null) {
      local
        ..id = saved.id
        ..createdAt = saved.createdAt
        ..deliveredAt = saved.deliveredAt
        ..readAt = saved.readAt
        ..failed = false;
      _outbox.remove(local);
    } else if (list.every((m) => m.id != saved.id)) {
      list.add(saved);
    }
    _touchConversation(saved.conversationId, local ?? saved);
  }

  void _onIncoming(Map<String, dynamic> payload) {
    final message = ChatMessage.fromJson((payload['message'] as Map).cast<String, dynamic>());
    final list = _messages[message.conversationId];
    final isNew = _seenIds.add(message.id!) && (list == null || list.every((m) => m.id != message.id));
    if (list != null && isNew) {
      list.add(message);
      list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    }

    // Two ticks for the sender: it is on this phone now.
    _sendFrame({
      'type': 'chat.delivered',
      'payload': {
        'message_ids': [message.id],
      },
    });

    final conversation = this.conversation(message.conversationId);
    if (conversation == null) {
      loadConversations(); // a chat we have not seen yet
      return;
    }
    conversation.lastMessage = message;
    conversation.updatedAt = message.createdAt;
    _typing.remove(message.conversationId)?.cancel();
    if (_openConversation == message.conversationId) {
      _markRead(message.conversationId);
    } else if (isNew) {
      conversation.unreadCount++;
    }
    _sortConversations();
  }

  void _onDelivered(Map<String, dynamic> payload) {
    final ids = (payload['message_ids'] as List).cast<String>().toSet();
    final now = DateTime.now();
    for (final m in _messages[payload['conversation_id']] ?? const <ChatMessage>[]) {
      if (ids.contains(m.id)) m.deliveredAt ??= now;
    }
  }

  void _onRead(Map<String, dynamic> payload) {
    final list = _messages[payload['conversation_id']] ?? const <ChatMessage>[];
    final upTo = list.where((m) => m.id == payload['up_to_message_id']).firstOrNull;
    final readAt = DateTime.tryParse(payload['read_at'] as String? ?? '')?.toLocal() ?? DateTime.now();
    for (final m in list) {
      if (m.senderId == myId && m.id != null && (upTo == null || !m.createdAt.isAfter(upTo.createdAt))) {
        m.readAt ??= readAt;
        m.deliveredAt ??= readAt;
      }
    }
  }

  void _onTyping(Map<String, dynamic> payload) {
    final id = payload['conversation_id'] as String;
    _typing.remove(id)?.cancel();
    if (payload['typing'] == true) {
      _typing[id] = Timer(_typingTimeout, () {
        _typing.remove(id);
        notifyListeners();
      });
    }
  }

  void _onError(Map<String, dynamic> payload) {
    final clientId = payload['client_id'];
    lastError = payload['detail'] as String?;
    if (clientId == null) return;
    for (final list in _messages.values) {
      for (final m in list) {
        if (m.clientId == clientId && m.id == null) {
          m
            ..failed = true
            ..error = lastError;
          _outbox.remove(m);
        }
      }
    }
  }

  // --- helpers ---------------------------------------------------------------

  void _markRead(String conversationId) {
    final list = _messages[conversationId] ?? const <ChatMessage>[];
    final lastIncoming = list.where((m) => m.senderId != myId && m.id != null).lastOrNull;
    if (lastIncoming != null && lastIncoming.readAt == null) {
      final sent = _sendFrame({
        'type': 'chat.read',
        'payload': {'conversation_id': conversationId, 'up_to_message_id': lastIncoming.id},
      });
      if (sent) {
        final now = DateTime.now();
        for (final m in list) {
          if (m.senderId != myId) m.readAt ??= now;
        }
      }
    }
    conversation(conversationId)?.unreadCount = 0;
  }

  void _mergeMessages(String conversationId, List<ChatMessage> page) {
    final list = _messages[conversationId] ??= [];
    final known = list.map((m) => m.id).whereType<String>().toSet();
    list.addAll(page.where((m) => !known.contains(m.id)));
    _seenIds.addAll(page.map((m) => m.id).whereType<String>());
    list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
  }

  void _touchConversation(String conversationId, ChatMessage message) {
    final conversation = this.conversation(conversationId);
    if (conversation == null) return;
    conversation.lastMessage = message;
    conversation.updatedAt = message.createdAt;
    _sortConversations();
  }

  void _sortConversations() =>
      _conversations.sort((a, b) => b.updatedAt.compareTo(a.updatedAt));

  String _newClientId() =>
      List.generate(16, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();

  @override
  void dispose() {
    for (final t in _typing.values) {
      t.cancel();
    }
    super.dispose();
  }
}
