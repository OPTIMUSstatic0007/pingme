import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

/// WebSocket signaling service for WebRTC call negotiation.
///
/// Client-to-server messages contain `to`, `type`, and `payload`. Relayed
/// server-to-client messages contain `from`, `type`, and `payload`.
class SignalingService {
  WebSocketChannel? _channel;
  WebSocket? _socket;
  StreamSubscription<dynamic>? _subscription;
  String? _userId;

  /// Callback for incoming signaling messages.
  Future<void> Function(Map<String, dynamic> message)? onMessage;

  /// Called when the connection drops on its own (not via [disconnect]).
  void Function()? onDisconnected;

  /// True only while the underlying dart:io socket is open.
  bool get isConnected => _socket?.readyState == WebSocket.open;

  /// Connect to the signaling server as [userId].
  ///
  /// With [accessToken] it uses the secure `/ws` route (the server takes the
  /// user ID from the token). Without it, the dev-only `/ws/<userId>` route,
  /// which the server only allows when ALLOW_INSECURE_DEV_WS=true.
  Future<void> connect({
    required String userId,
    required String serverUrl,
    String? accessToken,
  }) async {
    if (isConnected) {
      throw StateError('[SignalingService] Already connected as $_userId.');
    }

    final uri = accessToken != null
        ? Uri.parse('$serverUrl/ws')
        : Uri.parse('$serverUrl/ws/$userId');
    print('[SignalingService] Connecting to $uri...');

    try {
      // Compression remains disabled because it was already ruled out during
      // investigation. The trace below records the negotiated extension.
      final socket = await WebSocket.connect(
        uri.toString(),
        headers: accessToken != null
            ? <String, dynamic>{'Authorization': 'Bearer $accessToken'}
            : null,
        compression: CompressionOptions.compressionOff,
      );
      socket.pingInterval = const Duration(seconds: 15);

      _socket = socket;
      _userId = userId;
      _channel = IOWebSocketChannel(socket);
      await _channel!.ready;

      print(
        '[SignalingService] Connected as "$userId". '
        'state=${socket.readyState}, protocol=${socket.protocol}, '
        'extensions="${socket.extensions}", pingInterval=${socket.pingInterval}',
      );
    } catch (error, stackTrace) {
      print('[SignalingService] Connection failed: $error');
      print('[SignalingService] Connection stack trace: $stackTrace');
      _channel = null;
      _socket = null;
      _userId = null;
      rethrow;
    }

    _subscription = _channel!.stream.listen(
      (data) {
        print(
          '[SignalingService] Inbound frame: '
          'runtimeType=${data.runtimeType}, '
          'utf8Bytes=${data is String ? utf8.encode(data).length : 'n/a'}',
        );
        try {
          if (data is! String) {
            throw FormatException('Expected a text frame, got ${data.runtimeType}');
          }
          final decoded = jsonDecode(data);
          if (decoded is! Map) {
            throw const FormatException('Expected a JSON object');
          }
          final message = Map<String, dynamic>.from(decoded);
          print(
            '[SignalingService] Received: ${message['type']} '
            'from ${message['from']}',
          );
          onMessage?.call(message).catchError((error, stackTrace) {
            print('[SignalingService] Error in onMessage handler: $error');
            print('[SignalingService] Handler stack trace: $stackTrace');
          });
        } catch (error, stackTrace) {
          print('[SignalingService] Failed to parse message: $error');
          print('[SignalingService] Parse stack trace: $stackTrace');
        }
      },
      onError: (Object error, StackTrace stackTrace) {
        print('[SignalingService] Stream error: $error');
        print('[SignalingService] Stream error stack trace: $stackTrace');
      },
      onDone: () {
        final socket = _socket;
        print(
          '[SignalingService] Stream closed. '
          'user=$_userId, state=${socket?.readyState}, '
          'closeCode=${socket?.closeCode}, closeReason=${socket?.closeReason}',
        );
        _channel = null;
        _socket = null;
        _userId = null;
        onDisconnected?.call();
      },
    );
  }

  /// Send any JSON frame (used for `chat.*` frames, which have no `to`).
  /// Returns false when not connected.
  bool sendRaw(Map<String, dynamic> frame) {
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) return false;
    try {
      _channel!.sink.add(jsonEncode(frame));
      return true;
    } catch (error) {
      print('[SignalingService] sendRaw failed: $error');
      return false;
    }
  }

  /// Send one text JSON signaling message.
  ///
  Future<void> send({
    required String recipientId,
    required String type,
    required Map<String, dynamic> payload,
  }) async {
    final socket = _socket;
    if (socket == null || socket.readyState != WebSocket.open) {
      print('[SignalingService] Cannot send - not connected.');
      return;
    }

    final encoded = jsonEncode({
      'to': recipientId,
      'type': type,
      'payload': payload,
    });
    print(
      '[SignalingService] Outbound frame: type=$type, to=$recipientId, '
      'utf8Bytes=${utf8.encode(encoded).length}, state=${socket.readyState}',
    );
    try {
      _channel!.sink.add(encoded);
      print('[SignalingService] Outbound frame queued for dart:io.');
    } catch (error, stackTrace) {
      print('[SignalingService] Send failed: $error');
      print('[SignalingService] Send stack trace: $stackTrace');
      rethrow;
    }
  }

  /// Disconnect from the signaling server intentionally.
  Future<void> disconnect() async {
    final socket = _socket;
    print(
      '[SignalingService] Disconnecting intentionally. '
      'user=$_userId, state=${socket?.readyState}',
    );
    await _subscription?.cancel();
    _subscription = null;
    await socket?.close(WebSocketStatus.normalClosure, 'client dispose');
    _channel = null;
    _socket = null;
    _userId = null;
    print('[SignalingService] Disconnected.');
  }
}
