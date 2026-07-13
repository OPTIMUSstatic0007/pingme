import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';

/// WebRTC microphone initialization service.
///
/// Sprint 6.1 — Foundation layer for voice calls.
///
/// Responsibilities:
///  - Request microphone permission
///  - Initialize a local audio-only [MediaStream]
///  - Expose the stream via a getter
///
/// Does **not** implement:
///  - RTCPeerConnection
///  - Offer / Answer / ICE
///  - Signaling (WebSocket)
///  - Video capture
class WebRTCService {
  /// The local audio stream obtained from the device microphone.
  MediaStream? _localStream;

  /// Read-only access to the current local audio stream.
  ///
  /// Returns `null` if [initialize] has not been called yet or if it failed.
  MediaStream? get localStream => _localStream;

  /// Request microphone permission and store the resulting audio stream.
  ///
  /// Throws an exception if permission is denied or the device has no
  /// microphone available.
  Future<void> initialize() async {
    // 1. Request runtime microphone permission.
    final status = await Permission.microphone.request();

    if (status.isPermanentlyDenied) {
      print('[WebRTCService] Microphone permission permanently denied.');
      await openAppSettings();
      throw Exception('Microphone permission permanently denied');
    }

    if (!status.isGranted) {
      print('[WebRTCService] Microphone permission denied.');
      throw Exception('Microphone permission denied');
    }

    // 2. Permission granted — acquire the audio stream.
    try {
      final stream = await navigator.mediaDevices.getUserMedia({
        'audio': true,
        'video': false,
      });

      _localStream = stream;

      final audioTracks = stream.getAudioTracks();
      print(
        '[WebRTCService] Microphone initialized successfully '
        '— ${audioTracks.length} audio track(s): '
        '${audioTracks.map((t) => t.label).join(", ")}',
      );
    } catch (e) {
      print('[WebRTCService] Microphone initialization failed: $e');
      rethrow;
    }
  }

  /// Release the local media stream and free device resources.
  ///
  /// Safe to call even if [initialize] was never called.
  Future<void> dispose() async {
    if (_localStream != null) {
      // Stop all tracks to release the microphone.
      for (final track in _localStream!.getTracks()) {
        await track.stop();
      }
      await _localStream!.dispose();
      _localStream = null;
      print('[WebRTCService] Local stream disposed.');
    }
  }
}
