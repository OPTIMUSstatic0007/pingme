import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:web_socket_channel/web_socket_channel.dart';
import 'package:web_socket_channel/io.dart';

/// WebSocket signaling service for WebRTC call negotiation.
///
/// Sprint 6.3 — Connects to the FastAPI WebSocket server and relays
/// SDP offer/answer messages between peers.
///
/// Message format (send):
/// ```json
/// { "to": "user2", "type": "offer"|"answer", "payload": { "sdp": "...", "type": "offer"|"answer" } }
/// ```
///
/// Message format (receive):
/// ```json
/// { "from": "user1", "type": "offer"|"answer", "payload": { "sdp": "...", "type": "offer"|"answer" } }
/// ```
class SignalingService {
  WebSocketChannel? _channel;
  StreamSubscription? _subscription;

  /// Callback for incoming signaling messages.
  /// The map will contain: { "from": ..., "type": ..., "payload": ... }
  ///
  /// Changed to Future-returning to properly handle async message processing.
  Future<void> Function(Map<String, dynamic> message)? onMessage;

  /// Whether the WebSocket is currently connected.
  bool get isConnected => _channel != null;

  /// Connect to the signaling server as [userId].
  ///
  /// [serverUrl] should be the base WebSocket URL, e.g. `ws://10.0.2.2:8000`.
  /// For Android emulator, use `10.0.2.2` to reach the host machine's localhost.
  Future<void> connect({
    required String userId,
    required String serverUrl,
  }) async {
    final uri = Uri.parse('$serverUrl/ws/$userId');
    print('[SignalingService] Connecting to $uri …');

    try {
      // Connect using dart:io WebSocket directly to disable compression
      final socket = await WebSocket.connect(
        uri.toString(),
        compression: CompressionOptions.compressionOff,
      );
      
      _channel = IOWebSocketChannel(socket);

      // Wait for the connection to be established.
      await _channel!.ready;
      print('[SignalingService] Connected as "$userId".');
    } catch (e) {
      print('[SignalingService] Connection failed: $e');
      _channel = null;
      rethrow;
    }

    _subscription = _channel!.stream.listen(
      (data) {
         print('[SignalingService] Raw data received: ${(data as String).substring(0, (data.length > 100 ? 100 : data.length))}…');
        try {
          final message = jsonDecode(data) as Map<String, dynamic>;
          print('[SignalingService] Received: ${message['type']} from ${message['from']}');
          // Call the async handler and catch any errors.
          onMessage?.call(message).catchError((error, stackTrace) {
            print('[SignalingService] Error in onMessage handler: $error');
            print('[SignalingService] Stack trace: $stackTrace');
          });
        } catch (e) {
           print('[SignalingService] Failed to parse message: $e');
        }
      },
      onError: (error) {
        print('[SignalingService] Stream error: $error');
      },
      onDone: () {
        print('[SignalingService] Stream closed. closeCode=${_channel?.closeCode}, closeReason=${_channel?.closeReason}');
        _channel = null;
      },
    );
  }

  /// Send a signaling message to [recipientId].
  void send({
    required String recipientId,
    required String type,
    required Map<String, dynamic> payload,
  }) {
    if (_channel == null) {
      print('[SignalingService] Cannot send — not connected.');
      return;
    }

    final message = {
      'to': recipientId,
      'type': type,
      'payload': payload,
    };

    final encoded = jsonEncode(message);
    print('[SignalingService] Sending: $type to $recipientId (${encoded.length} bytes)');
    _channel!.sink.add(encoded);
    print('[SignalingService] Sent successfully.');
  }

  /// Disconnect from the signaling server.
  Future<void> disconnect() async {
    print('[SignalingService] Disconnecting…');
    await _subscription?.cancel();
    _subscription = null;
    await _channel?.sink.close();
    _channel = null;
    print('[SignalingService] Disconnected.');
  }
}
