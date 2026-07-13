import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';

/// WebRTC service for voice calls.
///
/// Sprint 6.1 — Microphone initialization.
/// Sprint 6.2 — RTCPeerConnection foundation.
///
/// Responsibilities:
///  - Request microphone permission
///  - Initialize a local audio-only [MediaStream]
///  - Create and configure an [RTCPeerConnection]
///  - Attach local audio tracks to the PeerConnection
///  - Log PeerConnection state changes
///
/// Does **not** implement (yet):
///  - Offer / Answer / SDP exchange
///  - ICE candidate exchange
///  - Signaling (WebSocket)
///  - Video capture
class WebRTCService {
  // ---------------------------------------------------------------------------
  // Private state
  // ---------------------------------------------------------------------------

  /// The local audio stream obtained from the device microphone.
  MediaStream? _localStream;

  /// The WebRTC peer connection for audio calls.
  RTCPeerConnection? _peerConnection;

  // ---------------------------------------------------------------------------
  // STUN configuration
  // ---------------------------------------------------------------------------

  /// ICE server configuration using Google's public STUN server.
  static const Map<String, dynamic> _iceServers = {
    'iceServers': [
      {
        'urls': ['stun:stun.l.google.com:19302'],
      },
    ],
  };

  // ---------------------------------------------------------------------------
  // Public getters
  // ---------------------------------------------------------------------------

  /// Read-only access to the current local audio stream.
  ///
  /// Returns `null` if [initialize] has not been called yet or if it failed.
  MediaStream? get localStream => _localStream;

  /// Read-only access to the current peer connection.
  ///
  /// Returns `null` if [initializePeerConnection] has not been called yet.
  RTCPeerConnection? get peerConnection => _peerConnection;

  // ---------------------------------------------------------------------------
  // Sprint 6.1 — Microphone initialization
  // ---------------------------------------------------------------------------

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

  // ---------------------------------------------------------------------------
  // Sprint 6.2 — PeerConnection initialization
  // ---------------------------------------------------------------------------

  /// Create an [RTCPeerConnection], attach local audio tracks, and register
  /// logging-only callbacks for state changes.
  ///
  /// Must be called **after** [initialize] so that [_localStream] is available.
  ///
  /// Throws if the local stream has not been initialized.
  Future<void> initializePeerConnection() async {
    if (_localStream == null) {
      throw StateError(
        '[WebRTCService] Cannot create PeerConnection — '
        'local stream not initialized. Call initialize() first.',
      );
    }

    try {
      // 1. Create the PeerConnection with STUN configuration.
      _peerConnection = await createPeerConnection(_iceServers);
      print('[WebRTCService] PeerConnection created.');

      // 2. Add every audio track from the local stream.
      final audioTracks = _localStream!.getAudioTracks();
      for (final track in audioTracks) {
        await _peerConnection!.addTrack(track, _localStream!);
        print('[WebRTCService] Added audio track: ${track.label}');
      }

      // 3. Register logging-only callbacks.
      _registerCallbacks();

      print(
        '[WebRTCService] PeerConnection initialized — '
        '${audioTracks.length} audio track(s) attached.',
      );
    } catch (e) {
      print('[WebRTCService] PeerConnection initialization failed: $e');
      rethrow;
    }
  }

  /// Register PeerConnection callbacks that log state changes.
  ///
  /// Sprint 6.2: logging only — no signaling or ICE exchange.
  void _registerCallbacks() {
    final pc = _peerConnection!;

    pc.onIceCandidate = (RTCIceCandidate candidate) {
      print(
        '[WebRTCService] onIceCandidate: ${candidate.candidate}',
      );
    };

    pc.onTrack = (RTCTrackEvent event) {
      print(
        '[WebRTCService] onTrack: '
        'kind=${event.track.kind}, id=${event.track.id}',
      );
    };

    pc.onConnectionState = (RTCPeerConnectionState state) {
      print('[WebRTCService] onConnectionState: $state');
    };

    pc.onIceConnectionState = (RTCIceConnectionState state) {
      print('[WebRTCService] onIceConnectionState: $state');
    };

    pc.onSignalingState = (RTCSignalingState state) {
      print('[WebRTCService] onSignalingState: $state');
    };
  }

  // ---------------------------------------------------------------------------
  // Resource cleanup
  // ---------------------------------------------------------------------------

  /// Close the PeerConnection and release the local media stream.
  ///
  /// Safe to call even if [initialize] or [initializePeerConnection] was
  /// never called.
  Future<void> dispose() async {
    // 1. Close PeerConnection first.
    if (_peerConnection != null) {
      await _peerConnection!.close();
      _peerConnection = null;
      print('[WebRTCService] PeerConnection closed.');
    }

    // 2. Stop tracks and dispose local stream.
    if (_localStream != null) {
      for (final track in _localStream!.getTracks()) {
        await track.stop();
      }
      await _localStream!.dispose();
      _localStream = null;
      print('[WebRTCService] Local stream disposed.');
    }
  }
}
