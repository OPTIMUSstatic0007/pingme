import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../webrtc/webrtc_service.dart';

/// The audio side of one call. An interface so CallController can be
/// tested without a microphone.
abstract class CallMedia {
  /// A local ICE candidate to send to the other person.
  void Function(Map<String, dynamic> candidate)? onLocalCandidate;

  /// Audio is flowing both ways.
  void Function()? onConnected;

  /// The connection failed (e.g. Wi-Fi gone for good).
  void Function()? onFailed;

  /// Open the mic and create the peer connection.
  Future<void> prepare(Map<String, dynamic>? iceConfiguration);
  Future<Map<String, dynamic>> createOffer();
  Future<Map<String, dynamic>> createAnswer();
  Future<void> setRemoteDescription(Map<String, dynamic> description);
  Future<void> addRemoteCandidate(Map<String, dynamic> candidate);
  bool toggleMute();
  Future<bool> toggleSpeaker();

  /// Hang up and release the microphone.
  Future<void> close();
}

class WebRtcCallMedia implements CallMedia {
  WebRtcCallMedia({WebRTCService? webrtc}) : _webrtc = webrtc ?? WebRTCService();

  final WebRTCService _webrtc;

  @override
  void Function(Map<String, dynamic> candidate)? onLocalCandidate;
  @override
  void Function()? onConnected;
  @override
  void Function()? onFailed;

  @override
  Future<void> prepare(Map<String, dynamic>? iceConfiguration) async {
    await _webrtc.initialize();
    await _webrtc.initializePeerConnection(configuration: iceConfiguration);
    _webrtc.onIceCandidate = (RTCIceCandidate c) => onLocalCandidate?.call({
          'candidate': c.candidate,
          'sdpMid': c.sdpMid,
          'sdpMLineIndex': c.sdpMLineIndex,
        });
    _webrtc.onRemoteTrack = (RTCTrackEvent event) {
      if (event.track.kind == 'audio') _webrtc.setAudioRouteToEarpiece();
    };
    _webrtc.onPeerConnectionState = (RTCPeerConnectionState state) {
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        onConnected?.call();
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        onFailed?.call();
      }
    };
  }

  @override
  Future<Map<String, dynamic>> createOffer() => _webrtc.createOffer();
  @override
  Future<Map<String, dynamic>> createAnswer() => _webrtc.createAnswer();
  @override
  Future<void> setRemoteDescription(Map<String, dynamic> d) => _webrtc.setRemoteDescription(d);

  @override
  Future<void> addRemoteCandidate(Map<String, dynamic> c) => _webrtc.addIceCandidate(
        RTCIceCandidate(c['candidate'] as String?, c['sdpMid'] as String?, c['sdpMLineIndex'] as int?),
      );

  @override
  bool toggleMute() => _webrtc.toggleMute();
  @override
  Future<bool> toggleSpeaker() => _webrtc.toggleSpeaker();

  @override
  Future<void> close() async {
    await _webrtc.endCall();
    await _webrtc.dispose(); // stop the mic so the "in use" indicator goes off
  }
}
