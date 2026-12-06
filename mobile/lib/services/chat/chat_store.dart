import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'chat_api.dart';
import 'chat_cache.dart';
import 'chat_models.dart';
import 'media_files.dart';
import '../api/api_client.dart' show ApiException;
import '../../ui/people.dart';
import '../blocks.dart';
import '../identity/identity.dart';
import '../local/local_mode.dart';

/// Chat state for the signed-in user: chat list, messages, ticks, typing and
/// the outbox of messages not yet confirmed by the server.
///
/// Messages are added on screen immediately (clock icon) and sent over /ws.
/// If the connection is down they wait in the outbox and are re-sent when it
/// comes back; the same client_id means the server never stores them twice.
///
/// Offline mode: while the server can't be reached, messages also go
/// straight to the other phone if it is on the same Wi-Fi ([LocalChannel]).
/// They stay in the outbox and still go to the server later; the other
/// phone matches the server's copy to its local one by sender + client_id.
class ChatStore extends ChangeNotifier {
  ChatStore({
    required this.api,
    required this.myId,
    required bool Function(Map<String, dynamic> frame) sendFrame,
    Random? random,
    ChatCache? cache,
    MediaFiles? mediaFiles,
    this.saveDelay = const Duration(milliseconds: 500),
  })  : _sendFrame = sendFrame,
        _random = random ?? Random.secure(),
        _cache = cache,
        mediaFiles = mediaFiles ?? AppMediaFiles();

  final ChatApi api;
  final String myId;
  final bool Function(Map<String, dynamic> frame) _sendFrame;
  final Random _random;

  /// On-phone copy of chats and the outbox (survives app restarts).
  ChatCache? _cache;
  final Duration saveDelay;
  Timer? _saveTimer;

  /// Phone-to-phone link on the same Wi-Fi (offline mode), if running.
  LocalChannel? _local;

  /// Photos and PDFs on this phone.
  final MediaFiles mediaFiles;

  /// Messages whose file is being uploaded (by client id).
  final Set<String> _uploading = {};

  /// Downloads in progress (by client id).
  final Map<String, Future<String?>> _downloads = {};

  /// Why a file couldn't be shown (by client id).
  final Map<String, String> _mediaErrors = {};

  static const pageSize = 50;
  static const _typingTimeout = Duration(seconds: 6);

  /// Same limit as the server: your own messages, up to an hour after sending.
  static const deleteForEveryoneWindow = Duration(hours: 1);

  List<ConversationSummary> _conversations = [];
  final Map<String, List<ChatMessage>> _messages = {};
  final Map<String, bool> _hasMore = {};
  final Map<String, Timer> _typing = {};
  final List<ChatMessage> _outbox = [];

  /// Online / last seen of people whose chat is open (by user id).
  final Map<String, Presence> _presence = {};
  final Set<String> _watching = {};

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
  Presence? presenceOf(String userId) => _presence[userId];
  ConversationSummary? conversation(String id) =>
      _conversations.where((c) => c.id == id).firstOrNull;

  // --- on-phone cache --------------------------------------------------------

  void attachCache(ChatCache cache) => _cache = cache;

  void attachLocal(LocalChannel local) => _local = local;

  /// Show what the phone saved last time, before the network answers.
  Future<void> restore() async {
    final cache = _cache;
    if (cache == null) return;
    final snapshot = await cache.load();
    if (snapshot.isEmpty) return;

    if (_conversations.isEmpty) {
      _conversations = List.of(snapshot.conversations);
      _sortConversations();
      People.instance.addAll(_conversations.map((c) => c.otherUser).nonNulls);
      Identity.instance.contactsSeen(_conversations.map((c) => c.otherUser).nonNulls);
    }
    final waiting = snapshot.outbox.toSet();
    snapshot.messages.forEach((conversationId, cached) {
      final list = _messages[conversationId] ??= [];
      final known = list.map((m) => m.clientId).toSet();
      for (final m in cached) {
        if (known.contains(m.clientId)) continue;
        list.add(m);
        if (m.id != null) _seenIds.add(m.id!);
        if (m.id == null && !m.failed && waiting.contains(m.clientId)) _outbox.add(m);
      }
      list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    });
    super.notifyListeners();
  }

  /// Save now (e.g. when the app goes to the background).
  Future<void> saveNow() async {
    _saveTimer?.cancel();
    final cache = _cache;
    if (cache == null) return;
    try {
      await cache.save(ChatSnapshot(
        conversations: List.of(_conversations),
        messages: {for (final e in _messages.entries) e.key: List.of(e.value)},
        outbox: [for (final m in _outbox) m.clientId],
      ));
    } catch (e) {
      debugPrint('[ChatStore] cache save failed: $e');
    }
  }

  /// Forget everything stored on the phone (sign out).
  Future<void> clearCache() async {
    _saveTimer?.cancel();
    await _cache?.clear();
  }

  @override
  void notifyListeners() {
    super.notifyListeners();
    if (_cache == null) return;
    _saveTimer?.cancel();
    _saveTimer = Timer(saveDelay, saveNow);
  }

  // --- loading ---------------------------------------------------------------

  /// Counts chat list requests, so an answer that arrives after a newer one
  /// is ignored (it could be missing a chat made in between).
  int _listRequest = 0;

  Future<void> loadConversations() async {
    final request = ++_listRequest;
    loadingConversations = true;
    notifyListeners();
    try {
      final fresh = await api.conversations();
      if (request != _listRequest) return;
      // Chats deleted while this phone was away (or from another phone).
      final kept = fresh.map((c) => c.id).toSet();
      for (final gone in _conversations.map((c) => c.id).where((id) => !kept.contains(id)).toList()) {
        _forgetConversation(gone);
      }
      _conversations = fresh;
      _forgotten.removeAll(kept); // back in the list (new message, or started again)
      _sortConversations();
      // Names for "Bob: …" previews and message labels.
      for (final chat in _conversations) {
        if (chat.isGroup && !_groups.containsKey(chat.id)) unawaited(loadGroup(chat.id));
      }
      People.instance.addAll(_conversations.map((c) => c.otherUser).nonNulls);
      Identity.instance.contactsSeen(_conversations.map((c) => c.otherUser).nonNulls);
      lastError = null;
    } catch (e) {
      if (request != _listRequest) return;
      lastError = 'Could not load chats';
      debugPrint('[ChatStore] loadConversations: $e');
    } finally {
      if (request == _listRequest) {
        loadingConversations = false;
        notifyListeners();
      }
    }
  }

  Future<void> open(String conversationId) async {
    _openConversation = conversationId;
    final hadCached = _messages[conversationId]?.isNotEmpty ?? false;
    if (hadCached) {
      _markRead(conversationId);
      notifyListeners(); // show the saved messages right away
    }
    try {
      // Always refresh the newest page; saved messages may be out of date.
      final page = await api.messages(conversationId, limit: pageSize);
      _mergeMessages(conversationId, page);
      if (!hadCached) _hasMore[conversationId] = page.length == pageSize;
    } catch (e) {
      debugPrint('[ChatStore] open (offline?): $e');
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

  bool isUploading(ChatMessage message) => _uploading.contains(message.clientId);
  bool isDownloading(ChatMessage message) => _downloads.containsKey(message.clientId);
  String? mediaError(ChatMessage message) => _mediaErrors[message.clientId];

  /// Send a photo or PDF from [path] (a picked file), with an optional
  /// caption. The file is copied into the app first, so it stays on this
  /// phone. Throws [MediaFileError] for a file that can't be sent.
  Future<void> sendMedia(
    String conversationId,
    String path, {
    String? name,
    String caption = '',
    ChatMessage? replyTo,
  }) async {
    final file = await mediaFiles.import(path);
    final message = ChatMessage(
      clientId: _newClientId(),
      conversationId: conversationId,
      senderId: myId,
      content: caption.trim(),
      createdAt: DateTime.now(),
      replyTo: replyTo?.id == null || replyTo!.deleted ? null : ReplyPreview.of(replyTo),
      media: MediaInfo(
        kind: file.kind,
        contentType: file.contentType,
        size: file.size,
        sha256: file.sha256,
        name: file.kind == 'pdf' ? name : null,
        localPath: file.path,
      ),
    );
    (_messages[conversationId] ??= []).add(message);
    _outbox.add(message);
    _touchConversation(conversationId, message);
    _trySend(message);
    notifyListeners();
  }

  Future<void> _upload(ChatMessage message) async {
    final media = message.media!;
    if (!_uploading.add(message.clientId)) return;
    notifyListeners();
    try {
      final bytes = await mediaFiles.read(media.localPath!);
      final saved = await api.uploadMedia(message.conversationId, bytes, name: media.name);
      if (saved.sha256 != media.sha256) throw ApiException(422, 'The upload was damaged. Try again.');
      media.adopt(saved);
      _uploading.remove(message.clientId);
      if (_outbox.contains(message)) _trySend(message);
    } on ApiException catch (e) {
      // The server refused the file: retrying won't help (401 is retried
      // by the auth layer; 408/429 and 5xx are temporary).
      if (e.statusCode >= 400 && e.statusCode < 500 && e.statusCode != 408 && e.statusCode != 429) {
        message
          ..failed = true
          ..error = e.message;
        _outbox.remove(message);
      }
    } catch (e) {
      // No connection: it stays in the outbox and is retried on reconnect.
      debugPrint('[ChatStore] upload waiting: $e');
    } finally {
      _uploading.remove(message.clientId);
      notifyListeners();
    }
  }

  /// This phone's copy of a message's photo or PDF, downloading it if
  /// needed. Null if it can't be had ([mediaError] says why).
  Future<String?> mediaPath(ChatMessage message) async {
    final media = message.media;
    if (media == null) return null;
    final local = media.localPath;
    if (local != null && await mediaFiles.exists(local)) return local;
    if (media.id == null) return null;
    if (!media.available) {
      _mediaErrors[message.clientId] = 'No longer on the server. Files are kept there for 48 hours.';
      return null;
    }
    return _downloads[message.clientId] ??= _download(message).whenComplete(() {
      _downloads.remove(message.clientId);
      notifyListeners();
    });
  }

  Future<String?> _download(ChatMessage message) async {
    final media = message.media!;
    _mediaErrors.remove(message.clientId);
    notifyListeners();
    try {
      final bytes = await api.downloadMedia(media.id!);
      if (sha256Hex(bytes) != media.sha256) {
        // Not the file the sender signed.
        _mediaErrors[message.clientId] = 'This file was changed on the way, so it was not saved.';
        return null;
      }
      final path = await mediaFiles.save(media.id!, media.kind, bytes);
      media.localPath = path;
      return path;
    } on ApiException catch (e) {
      if (e.statusCode == 410) media.available = false;
      _mediaErrors[message.clientId] = e.statusCode == 410
          ? 'No longer on the server. Files are kept there for 48 hours.'
          : 'Couldn\'t download. Tap to try again.';
      return null;
    } catch (_) {
      _mediaErrors[message.clientId] = 'Couldn\'t download. Tap to try again.';
      return null;
    }
  }

  void send(String conversationId, String text, {ChatMessage? replyTo}) {
    final content = text.trim();
    if (content.isEmpty) return;
    final message = ChatMessage(
      clientId: _newClientId(),
      conversationId: conversationId,
      senderId: myId,
      content: content,
      createdAt: DateTime.now(),
      replyTo: replyTo?.id == null || replyTo!.deleted ? null : ReplyPreview.of(replyTo),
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
    // A new connection starts with no watches on the server.
    for (final userId in _watching) {
      _sendWatch(userId, true);
    }
    // Catch up on anything that changed while we were offline.
    loadConversations();
  }

  // --- online / last seen ----------------------------------------------------

  /// Get online / last seen updates for [userId] (while their chat is open).
  void watchPresence(String userId) {
    _watching.add(userId);
    _sendWatch(userId, true);
  }

  void unwatchPresence(String userId) {
    if (_watching.remove(userId)) _sendWatch(userId, false);
  }

  void _sendWatch(String userId, bool watch) => _sendFrame({
        'type': watch ? 'chat.watch' : 'chat.unwatch',
        'payload': {'user_id': userId},
      });

  // --- deleting --------------------------------------------------------------

  bool canDeleteForEveryone(ChatMessage message) =>
      message.senderId == myId &&
      message.id != null &&
      !message.deleted &&
      DateTime.now().difference(message.createdAt) < deleteForEveryoneWindow;

  /// Remove it from this phone only. Throws if the server can't be reached.
  Future<void> deleteForMe(ChatMessage message) async {
    if (message.id != null) {
      await api.deleteMessage(message.id!, forEveryone: false);
    }
    _outbox.remove(message);
    final list = _messages[message.conversationId];
    list?.remove(message);
    final chat = conversation(message.conversationId);
    if (chat != null && chat.lastMessage?.clientId == message.clientId) {
      chat.lastMessage = list?.lastOrNull;
    }
    notifyListeners();
  }

  /// Remove the text for both people. Throws with the server's reason.
  Future<void> deleteForEveryone(ChatMessage message) async {
    await api.deleteMessage(message.id!, forEveryone: true);
    _applyDeleted(message.conversationId, message.id!, DateTime.now());
    notifyListeners();
  }

  void _applyDeleted(String conversationId, String messageId, DateTime at) {
    for (final m in _messages[conversationId] ?? const <ChatMessage>[]) {
      if (m.id == messageId) {
        // The sender took it back: remove this phone's copy of the file too.
        final file = m.media?.localPath;
        if (file != null) mediaFiles.delete(file);
        m.markDeleted(at);
      }
      final quoted = m.replyTo;
      if (quoted != null && quoted.id == messageId) {
        quoted
          ..content = ''
          ..deletedAt = at;
      }
    }
    final last = conversation(conversationId)?.lastMessage;
    if (last != null && last.id == messageId && !last.deleted) last.markDeleted(at);
  }

  void sendTyping(String conversationId, bool typing) {
    final frame = {
      'type': 'chat.typing',
      'payload': {'conversation_id': conversationId, 'typing': typing},
    };
    if (!_sendFrame(frame)) _sendToPeer(conversationId, {...frame, 'type': 'local.typing'});
  }

  bool _trySend(ChatMessage message) {
    // Signed when first sent (the key may still be loading right after start).
    message.signature ??= Identity.instance.sign(message);
    final media = message.media;
    if (media != null && media.id == null) {
      // The file goes up first; the message follows once it has an id.
      _upload(message);
      return false;
    }
    final sent = _sendFrameFor(message);
    if (!sent && message.deliveredAt == null) _sendLocal(message);
    return sent;
  }

  bool _sendFrameFor(ChatMessage message) {
    return _sendFrame({
      'type': 'chat.send',
      'payload': {
        'conversation_id': message.conversationId,
        'client_id': message.clientId,
        'content': message.content,
        if (message.replyTo != null) 'reply_to_id': message.replyTo!.id,
        if (message.signature != null) 'signature': message.signature,
        if (message.media?.id != null) 'media_id': message.media!.id,
      },
    });
  }

  // --- offline mode: same Wi-Fi --------------------------------------------------

  /// The other person in a 1-to-1 chat.
  String? _peerOf(String conversationId) => conversation(conversationId)?.otherUser?.id;

  bool _sendToPeer(String conversationId, Map<String, dynamic> frame) {
    final local = _local;
    final peer = _peerOf(conversationId);
    if (local == null || peer == null || !local.isConnected(peer)) return false;
    if (BlockList.instance.isBlocked(peer)) return false;
    return local.send(peer, frame);
  }

  void _sendLocal(ChatMessage message) {
    // Files don't go over the Wi-Fi link yet; they wait for the server.
    if (message.media != null) return;
    final json = message.toJson()
      ..remove('id')
      ..remove('failed')
      ..remove('error')
      ..remove('delivered_at')
      ..remove('read_at');
    _sendToPeer(message.conversationId, {
      'type': 'local.message',
      'payload': {'message': json},
    });
  }

  /// A contact on the same Wi-Fi just connected: give them what is waiting
  /// for them, and tell them what we have read.
  void localPeerConnected(String peerId) {
    for (final m in List.of(_outbox)) {
      if (m.deliveredAt == null && _peerOf(m.conversationId) == peerId) _sendLocal(m);
    }
    final open = _openConversation;
    if (open != null && _peerOf(open) == peerId) _markRead(open);
    notifyListeners();
  }

  /// A frame from a contact over the Wi-Fi link. [peerId] is proven by the
  /// link's handshake, so anything claiming to be from someone else, or for
  /// a chat that isn't with them, is ignored.
  void handleLocal(String peerId, Map<String, dynamic> frame) {
    if (BlockList.instance.isBlocked(peerId)) return;
    final payload = (frame['payload'] as Map?)?.cast<String, dynamic>() ?? const {};
    try {
      switch (frame['type']) {
        case 'local.message':
          _onLocalMessage(peerId, (payload['message'] as Map).cast<String, dynamic>());
        case 'local.delivered':
        case 'local.read':
          final conversationId = payload['conversation_id'] as String;
          if (_peerOf(conversationId) != peerId) return;
          final ids = (payload['client_ids'] as List).cast<String>().toSet();
          final now = DateTime.now();
          for (final m in _messages[conversationId] ?? const <ChatMessage>[]) {
            if (m.senderId != myId || !ids.contains(m.clientId)) continue;
            m.deliveredAt ??= now;
            if (frame['type'] == 'local.read') m.readAt ??= now;
          }
        case 'local.typing':
          if (_peerOf(payload['conversation_id'] as String) != peerId) return;
          _onTyping(payload);
        default:
          return;
      }
    } catch (e) {
      debugPrint('[ChatStore] bad local frame from $peerId: $e');
      return;
    }
    notifyListeners();
  }

  void _onLocalMessage(String peerId, Map<String, dynamic> json) {
    final message = ChatMessage.fromCache({...json, 'id': null, 'failed': false})
      ..deliveredAt = null
      ..readAt = null;
    final conversationId = message.conversationId;
    if (message.senderId != peerId || _peerOf(conversationId) != peerId) return;
    final list = _messages[conversationId] ??= [];
    final isNew = list.every((m) => !(m.senderId == peerId && m.clientId == message.clientId));
    if (isNew) {
      list.add(message);
      list.sort((a, b) => a.createdAt.compareTo(b.createdAt));
    }
    _sendToPeer(conversationId, {
      'type': 'local.delivered',
      'payload': {
        'conversation_id': conversationId,
        'client_ids': [message.clientId],
      },
    });
    if (!isNew) return;
    final chat = conversation(conversationId)!;
    chat.lastMessage = message;
    chat.updatedAt = message.createdAt;
    _typing.remove(conversationId)?.cancel();
    if (_openConversation == conversationId) {
      _markRead(conversationId);
    } else {
      chat.unreadCount++;
    }
    _sortConversations();
  }

  /// The server's copy of a message we first got over Wi-Fi.
  ChatMessage? _localCopyOf(ChatMessage fromServer) =>
      (_messages[fromServer.conversationId] ?? const <ChatMessage>[])
          .where((m) => m.id == null && m.senderId == fromServer.senderId && m.clientId == fromServer.clientId)
          .firstOrNull;

  /// Give a Wi-Fi copy its server id. If it was already read here, tell the
  /// server, so the sender's ticks are right on the server too.
  void _adoptServerCopy(ChatMessage local, ChatMessage fromServer) {
    local
      ..id = fromServer.id
      ..createdAt = fromServer.createdAt;
    _seenIds.add(fromServer.id!);
    if (local.readAt != null && fromServer.readAt == null) {
      _sendFrame({
        'type': 'chat.read',
        'payload': {'conversation_id': local.conversationId, 'up_to_message_id': local.id},
      });
    }
  }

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
      case 'chat.deleted':
        _applyDeleted(
          payload['conversation_id'] as String,
          payload['message_id'] as String,
          DateTime.tryParse(payload['deleted_at'] as String? ?? '')?.toLocal() ?? DateTime.now(),
        );
      case 'chat.presence':
        _presence[payload['user_id'] as String] = Presence.fromJson(payload);
      case 'chat.group_updated':
        _onGroupUpdated(payload['conversation_id'] as String);
      case 'chat.cleared' || 'chat.group_deleted':
        // Deleted on another phone of mine, or an admin deleted the group.
        _forgetConversation(payload['conversation_id'] as String);
    }
    notifyListeners();
  }

  // --- groups ----------------------------------------------------------------

  final _groups = <String, GroupDetail>{};

  /// Members and admins of a group, once loaded (see [loadGroup]).
  GroupDetail? groupOf(String conversationId) => _groups[conversationId];

  /// The name to show above someone's message in a group.
  String senderName(String conversationId, String userId) {
    final user = _groups[conversationId]?.member(userId)?.user ?? People.instance.byId(userId);
    return user == null ? 'Someone' : (user.displayName ?? user.username);
  }

  Future<GroupDetail?> loadGroup(String conversationId) async {
    try {
      final detail = await api.group(conversationId);
      _keepGroup(detail);
      return detail;
    } on ApiException catch (e) {
      if (e.statusCode == 404) _forgetConversation(conversationId); // removed, or left
      return null;
    } catch (e) {
      debugPrint('[ChatStore] loadGroup: $e');
      return _groups[conversationId];
    } finally {
      notifyListeners();
    }
  }

  void _keepGroup(GroupDetail detail) {
    _groups[detail.id] = detail;
    People.instance.addAll(detail.members.map((m) => m.user));
  }

  void _onGroupUpdated(String conversationId) {
    loadConversations();
    if (_groups.containsKey(conversationId) || _openConversation == conversationId) {
      loadGroup(conversationId);
    }
  }

  /// Chats deleted on this phone (or elsewhere) that the server has not
  /// listed again since.
  final _forgotten = <String>{};

  void _forgetConversation(String conversationId) {
    _forgotten.add(conversationId);
    _conversations.removeWhere((c) => c.id == conversationId);
    _messages.remove(conversationId);
    _groups.remove(conversationId);
    _outbox.removeWhere((m) => m.conversationId == conversationId);
  }

  /// New group with you as admin. Returns its conversation id.
  Future<String> createGroup(String title, List<String> userIds) async {
    final id = await api.createGroup(title, userIds);
    await loadConversations();
    await loadGroup(id);
    return id;
  }

  Future<void> renameGroup(String conversationId, String title) async {
    _keepGroup(await api.renameGroup(conversationId, title));
    await loadConversations();
  }

  Future<void> addGroupMembers(String conversationId, List<String> userIds) async {
    _keepGroup(await api.addMembers(conversationId, userIds));
    await loadConversations();
  }

  Future<void> removeGroupMember(String conversationId, String userId) async {
    await api.removeMember(conversationId, userId);
    if (userId == myId) {
      _forgetConversation(conversationId);
      notifyListeners();
    } else {
      await loadGroup(conversationId);
      await loadConversations();
    }
  }

  Future<void> leaveGroup(String conversationId) => removeGroupMember(conversationId, myId);

  /// Delete a chat (or leave a group) and wipe it from this phone. The other
  /// people keep their copy; a new message brings a 1:1 chat back.
  Future<void> deleteChat(String conversationId) async {
    await api.deleteChat(conversationId);
    await _dropConversation(conversationId);
  }

  /// Admins: delete a group for every member.
  Future<void> deleteGroupForEveryone(String conversationId) async {
    await api.deleteGroup(conversationId);
    await _dropConversation(conversationId);
  }

  Future<void> _dropConversation(String conversationId) async {
    _forgetConversation(conversationId);
    notifyListeners();
    await saveNow();
  }

  Future<void> setGroupAdmin(String conversationId, String userId, {required bool admin}) async {
    _keepGroup(await api.setRole(conversationId, userId, admin: admin));
    await loadConversations();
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
        // Keep ticks from the Wi-Fi link if the server has none yet.
        ..deliveredAt = saved.deliveredAt ?? local.deliveredAt
        ..readAt = saved.readAt ?? local.readAt
        ..failed = false;
      if (saved.media != null) local.media?.adopt(saved.media!);
      _outbox.remove(local);
    } else if (list.every((m) => m.id != saved.id)) {
      list.add(saved);
    }
    _touchConversation(saved.conversationId, local ?? saved);
  }

  void _onIncoming(Map<String, dynamic> payload) {
    final message = ChatMessage.fromJson((payload['message'] as Map).cast<String, dynamic>());
    final list = _messages[message.conversationId];
    final localCopy = _localCopyOf(message);
    if (localCopy != null) _adoptServerCopy(localCopy, message);
    final isNew = localCopy == null &&
        _seenIds.add(message.id!) &&
        (list == null || list.every((m) => m.id != message.id));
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
    if (localCopy != null) return; // already shown and counted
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
    // Messages that came over Wi-Fi have no server id yet: tell the phone.
    final unreadLocal = [
      for (final m in list)
        if (m.senderId != myId && m.id == null && m.readAt == null) m,
    ];
    if (unreadLocal.isNotEmpty &&
        _sendToPeer(conversationId, {
          'type': 'local.read',
          'payload': {
            'conversation_id': conversationId,
            'client_ids': [for (final m in unreadLocal) m.clientId],
          },
        })) {
      final now = DateTime.now();
      for (final m in unreadLocal) {
        m.readAt = now;
      }
    }
    conversation(conversationId)?.unreadCount = 0;
  }

  void _mergeMessages(String conversationId, List<ChatMessage> page) {
    // Deleted while this page was loading: don't bring it back.
    if (_forgotten.contains(conversationId)) return;
    final list = _messages[conversationId] ??= [];
    final byId = {for (final m in list) if (m.id != null) m.id!: m};
    for (final fresh in page) {
      final mine = byId[fresh.id];
      final localCopy = mine == null ? _localCopyOf(fresh) : null;
      if (localCopy != null) {
        _adoptServerCopy(localCopy, fresh);
      } else if (mine == null) {
        list.add(fresh);
      } else {
        // The server's ticks are newer than the saved copy.
        mine
          ..deliveredAt = fresh.deliveredAt ?? mine.deliveredAt
          ..readAt = fresh.readAt ?? mine.readAt
          ..replyTo = fresh.replyTo ?? mine.replyTo;
        if (fresh.media != null) mine.media?.adopt(fresh.media!);
        if (fresh.deleted && !mine.deleted) mine.markDeleted(fresh.deletedAt!);
      }
    }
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
    if (_saveTimer?.isActive ?? false) saveNow();
    _saveTimer?.cancel();
    super.dispose();
  }
}
