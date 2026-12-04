import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/call_settings.dart';
import '../webrtc/webrtc_service.dart';

/// The audio and video side of one call. An interface so CallController can
/// be tested without a microphone or camera.
abstract class CallMedia {
  /// A local ICE candidate to send to the other person.
  void Function(Map<String, dynamic> candidate)? onLocalCandidate;

  /// Audio is flowing both ways.
  void Function()? onConnected;

  /// The connection failed (e.g. Wi-Fi gone for good).
  void Function()? onFailed;

  /// The other person's audio/video stream arrived (or changed).
  void Function()? onRemoteStream;

  /// Open the mic and create the peer connection.
  Future<void> prepare(Map<String, dynamic>? iceConfiguration);
  Future<Map<String, dynamic>> createOffer();
  Future<Map<String, dynamic>> createAnswer();
  Future<void> setRemoteDescription(Map<String, dynamic> description);
  Future<void> addRemoteCandidate(Map<String, dynamic> candidate);
  bool toggleMute();
  Future<bool> toggleSpeaker();
  Future<void> setSpeaker(bool on);

  /// Turn the camera on or off. Returns whether it is on afterwards (false
  /// if the camera permission was refused).
  Future<bool> setCamera(bool on, VideoQuality quality);

  /// Front and back camera. Returns true when the front one is in use.
  Future<bool> switchCamera();

  /// Your camera (for the small preview) and the other person's stream.
  MediaStream? get localVideo;
  MediaStream? get remoteStream;

  /// Hang up and release the microphone and camera.
  Future<void> close();
}

/// Video ceiling while the call goes through a TURN relay. The free relay
/// allowances are counted in megabytes, and 300 kbps is still a clear
/// picture on a phone screen. Voice is tiny and isn't touched.
const relayedVideoBitrate = 300000;

/// Whether the connection WebRTC picked runs through a TURN relay, on either
/// side, from `getStats()` reports.
bool usesRelay(List<StatsReport> reports) {
  final byId = {for (final r in reports) r.id: r};
  StatsReport? pair;
  // The transport report names the pair in use (newer WebRTC)...
  for (final r in reports) {
    final id = r.type == 'transport' ? r.values['selectedCandidatePairId'] : null;
    if (id != null && byId[id] != null) pair = byId[id];
  }
  // ...otherwise the nominated, working pair.
  pair ??= reports
      .where((r) =>
          r.type == 'candidate-pair' &&
          r.values['state'] == 'succeeded' &&
          (r.values['nominated'] == true || r.values['selected'] == true))
      .firstOrNull;
  if (pair == null) return false;
  bool relay(Object? candidateId) => byId[candidateId]?.values['candidateType'] == 'relay';
  return relay(pair.values['localCandidateId']) || relay(pair.values['remoteCandidateId']);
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
  void Function()? onRemoteStream;

  MediaStream? _camera;
  MediaStream? _remote;
  RTCRtpSender? _videoSender;
  VideoQuality _quality = VideoQuality.p720;
  bool _front = true;
  bool _speakerForced = false;
  bool _relayed = false;
  Timer? _relayCheck;

  @override
  MediaStream? get localVideo => _camera;
  @override
  MediaStream? get remoteStream => _remote;

  @override
  Future<void> prepare(Map<String, dynamic>? iceConfiguration) async {
    await _webrtc.initialize();
    await _webrtc.initializePeerConnection(configuration: iceConfiguration);
    _webrtc.onIceCandidate = (RTCIceCandidate c) => onLocalCandidate?.call({
          'candidate': c.candidate,
          'sdpMid': c.sdpMid,
          'sdpMLineIndex': c.sdpMLineIndex,
        });
    _webrtc.onRemoteTrack = (RTCTrackEvent event) async {
      if (event.track.kind == 'audio') {
        if (!_speakerForced) _webrtc.setAudioRouteToEarpiece();
        return; // audio plays by itself
      }
      if (event.track.kind != 'video') return;
      // The answering phone's video slot has no stream attached: wrap the
      // track in one so the call screen can show it.
      if (event.streams.isNotEmpty) {
        _remote = event.streams.first;
      } else {
        final stream = await createLocalMediaStream('remote-video');
        await stream.addTrack(event.track);
        _remote = stream;
      }
      onRemoteStream?.call();
    };
    _webrtc.onPeerConnectionState = (RTCPeerConnectionState state) {
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        onConnected?.call();
        // The path can change mid-call (Wi-Fi to mobile data), so keep checking.
        _checkRelay();
        _relayCheck ??= Timer.periodic(const Duration(seconds: 10), (_) => _checkRelay());
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        onFailed?.call();
      }
    };
  }

  RTCPeerConnection get _pc => _webrtc.peerConnection!;

  /// Every call carries a video slot, so the camera can be switched on or off
  /// later without renegotiating. The caller adds it before the offer...
  @override
  Future<Map<String, dynamic>> createOffer() async {
    if (_videoSender == null) {
      final track = _camera?.getVideoTracks().firstOrNull;
      final transceiver = track == null
          ? await _pc.addTransceiver(
              kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
              init: RTCRtpTransceiverInit(direction: TransceiverDirection.SendRecv),
            )
          : await _pc.addTransceiver(
              track: track,
              kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
              init: RTCRtpTransceiverInit(direction: TransceiverDirection.SendRecv, streams: [_camera!]),
            );
      _videoSender = transceiver.sender;
      await _capBitrate();
    }
    return _webrtc.createOffer();
  }

  /// ...and the answering phone opens the slot the offer brought.
  @override
  Future<Map<String, dynamic>> createAnswer() async {
    if (_videoSender == null) {
      for (final transceiver in await _pc.getTransceivers()) {
        if (transceiver.receiver.track?.kind == 'video') {
          await transceiver.setDirection(TransceiverDirection.SendRecv);
          _videoSender = transceiver.sender;
          final track = _camera?.getVideoTracks().firstOrNull;
          if (track != null) await _videoSender!.replaceTrack(track);
          await _capBitrate();
          break;
        }
      }
    }
    return _webrtc.createAnswer();
  }

  @override
  Future<void> setRemoteDescription(Map<String, dynamic> d) => _webrtc.setRemoteDescription(d);

  @override
  Future<void> addRemoteCandidate(Map<String, dynamic> c) => _webrtc.addIceCandidate(
        RTCIceCandidate(c['candidate'] as String?, c['sdpMid'] as String?, c['sdpMLineIndex'] as int?),
      );

  @override
  bool toggleMute() => _webrtc.toggleMute();
  @override
  Future<bool> toggleSpeaker() async {
    final on = await _webrtc.toggleSpeaker();
    _speakerForced = on;
    return on;
  }

  @override
  Future<void> setSpeaker(bool on) async {
    if (_webrtc.isSpeakerOn != on) await toggleSpeaker();
    _speakerForced = on;
  }

  @override
  Future<bool> setCamera(bool on, VideoQuality quality) async {
    _quality = quality;
    if (!on) {
      await _stopCamera();
      return false;
    }
    if (_camera != null) return true;
    final status = await Permission.camera.request();
    if (!status.isGranted) {
      debugPrint('[CallMedia] camera permission refused');
      return false;
    }
    try {
      _camera = await navigator.mediaDevices.getUserMedia(quality.constraints(front: _front));
    } catch (e) {
      debugPrint('[CallMedia] camera failed: $e');
      return false;
    }
    final track = _camera!.getVideoTracks().firstOrNull;
    if (_videoSender != null && track != null) {
      await _videoSender!.replaceTrack(track);
      await _capBitrate();
    }
    return true;
  }

  Future<void> _stopCamera() async {
    final camera = _camera;
    _camera = null;
    if (camera == null) return;
    try {
      await _videoSender?.replaceTrack(null);
    } catch (e) {
      debugPrint('[CallMedia] could not detach the camera: $e');
    }
    for (final track in camera.getTracks()) {
      await track.stop();
    }
    await camera.dispose();
  }

  Future<void> _checkRelay() async {
    final pc = _webrtc.peerConnection;
    if (pc == null) return;
    try {
      final relayed = usesRelay(await pc.getStats());
      if (relayed == _relayed) return;
      _relayed = relayed;
      debugPrint('[CallMedia] ${relayed ? 'going through a TURN relay: video capped' : 'direct connection'}');
      await _capBitrate();
    } catch (e) {
      debugPrint('[CallMedia] could not read call stats: $e');
    }
  }

  /// Keep the video within the chosen quality's data budget, and lower still
  /// while relayed.
  Future<void> _capBitrate() async {
    final sender = _videoSender;
    if (sender == null) return;
    final maxBitrate =
        _relayed && _quality.maxBitrate > relayedVideoBitrate ? relayedVideoBitrate : _quality.maxBitrate;
    try {
      final params = sender.parameters;
      final encodings = params.encodings;
      if (encodings == null || encodings.isEmpty) {
        params.encodings = [RTCRtpEncoding(maxBitrate: maxBitrate, maxFramerate: 30)];
      } else {
        for (final e in encodings) {
          e.maxBitrate = maxBitrate;
          e.maxFramerate = 30;
        }
      }
      await sender.setParameters(params);
    } catch (e) {
      debugPrint('[CallMedia] bitrate cap not applied: $e');
    }
  }

  @override
  Future<bool> switchCamera() async {
    final track = _camera?.getVideoTracks().firstOrNull;
    if (track == null) return _front;
    try {
      await Helper.switchCamera(track);
      _front = !_front;
    } catch (e) {
      debugPrint('[CallMedia] switch camera failed: $e');
    }
    return _front;
  }

  @override
  Future<void> close() async {
    _relayCheck?.cancel();
    _relayCheck = null;
    _relayed = false;
    await _stopCamera();
    _remote = null;
    await _webrtc.endCall();
    await _webrtc.dispose(); // stop the mic so the "in use" indicator goes off
  }
}
