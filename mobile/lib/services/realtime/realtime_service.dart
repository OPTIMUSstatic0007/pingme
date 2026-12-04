import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import '../../core/app_config.dart';
import '../auth/auth_service.dart';
import '../signaling/signaling_service.dart';

enum RealtimeStatus { offline, connecting, connected }

/// The one live connection to the server for the signed-in user.
///
/// The server keeps a single connection per user (a new one replaces the
/// old), so chat and calls share this. It reconnects by itself with backoff
/// (1, 2, 4 ... 30 s) whenever the connection drops, e.g. Wi-Fi goes away.
class RealtimeService extends ChangeNotifier {
  RealtimeService({required this.auth, SignalingService? signaling})
      : signaling = signaling ?? SignalingService() {
    this.signaling.onMessage = _dispatch;
    this.signaling.onDisconnected = _onDropped;
  }

  final AuthService auth;
  final SignalingService signaling;

  /// Call signaling messages (everything that is not chat). Messages that
  /// arrive while nobody listens (e.g. the waiting call handed over right
  /// after connecting, before the call screen opened) are held for 60 s and
  /// replayed when a handler is set.
  Future<void> Function(Map<String, dynamic> message)? get callHandler => _callHandler;
  set callHandler(Future<void> Function(Map<String, dynamic> message)? handler) {
    _callHandler = handler;
    if (handler == null) return;
    final cutoff = DateTime.now().subtract(const Duration(seconds: 60));
    final held = _heldCallMessages.where((m) => m.$1.isAfter(cutoff)).map((m) => m.$2).toList();
    _heldCallMessages.clear();
    for (final message in held) {
      handler(message);
    }
  }

  Future<void> Function(Map<String, dynamic> message)? _callHandler;
  final List<(DateTime, Map<String, dynamic>)> _heldCallMessages = [];

  /// `chat.*` events.
  void Function(Map<String, dynamic> event)? chatHandler;

  /// Runs each time the connection is (re)established.
  void Function()? onConnected;

  RealtimeStatus _status = RealtimeStatus.offline;
  RealtimeStatus get status => _status;
  bool get isConnected => _status == RealtimeStatus.connected;

  bool _running = false;
  Future<void>? _connecting;
  int _attempt = 0;
  Timer? _retry;

  void start() {
    if (_running) return;
    _running = true;
    _connect();
  }

  Future<void> stop() async {
    _running = false;
    _retry?.cancel();
    await signaling.disconnect();
    _setStatus(RealtimeStatus.offline);
  }

  /// Connect now if not connected, waiting for an attempt already under way
  /// (used by the call screen, which may open while the app is connecting).
  Future<void> ensureConnected() async {
    if (!_running) _running = true;
    if (!isConnected) await _connect();
  }

  /// The server address changed: drop the old connection and connect again
  /// right away instead of waiting for the next retry.
  Future<void> reconnectNow() async {
    if (!_running) return;
    _retry?.cancel();
    _attempt = 0;
    await signaling.disconnect();
    _setStatus(RealtimeStatus.offline);
    await _connect();
  }

  /// Send a frame; false when offline (the caller keeps it queued).
  bool sendFrame(Map<String, dynamic> frame) => isConnected && signaling.sendRaw(frame);

  Future<void> _connect() {
    if (signaling.isConnected || !_running) return Future.value();
    return _connecting ??= _attemptConnect().whenComplete(() => _connecting = null);
  }

  Future<void> _attemptConnect() async {
    _retry?.cancel();
    _setStatus(RealtimeStatus.connecting);
    try {
      final user = auth.user;
      if (user == null) throw StateError('Not signed in');
      await signaling.connect(
        userId: user.id,
        serverUrl: AppConfig.signalingServerUrl,
        accessToken: await auth.validAccessToken(),
      );
      _attempt = 0;
      _setStatus(RealtimeStatus.connected);
      onConnected?.call();
    } on AuthFailure {
      // Signed out or session expired: AuthService tells the app.
      _running = false;
      _setStatus(RealtimeStatus.offline);
    } catch (e) {
      debugPrint('[Realtime] connect failed: $e');
      _setStatus(RealtimeStatus.offline);
      _scheduleRetry();
    }
  }

  void _onDropped() {
    _setStatus(RealtimeStatus.offline);
    _scheduleRetry();
  }

  void _scheduleRetry() {
    if (!_running) return;
    _retry?.cancel();
    final seconds = min(30, pow(2, _attempt).toInt());
    _attempt++;
    _retry = Timer(Duration(seconds: seconds), _connect);
  }

  Future<void> _dispatch(Map<String, dynamic> message) async {
    final type = message['type'];
    if (type is String && type.startsWith('chat.')) {
      chatHandler?.call(message);
    } else if (message['from'] != 'server') {
      final handler = _callHandler;
      if (handler != null) {
        await handler(message);
      } else {
        _heldCallMessages.add((DateTime.now(), message));
      }
    }
  }

  void _setStatus(RealtimeStatus value) {
    if (_status == value) return;
    _status = value;
    notifyListeners();
  }

  @override
  void dispose() {
    _running = false;
    _retry?.cancel();
    signaling.disconnect();
    super.dispose();
  }
}
