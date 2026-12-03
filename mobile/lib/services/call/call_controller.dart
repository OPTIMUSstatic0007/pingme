import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show MediaStream;

import '../../core/call_timer.dart';
import '../../core/call_settings.dart';
import 'call_media.dart';

enum CallPhase { idle, outgoing, incoming, connecting, connected, ended }

/// The other person in a call.
class CallPeer {
  const CallPeer({required this.id, required this.name});
  final String id;
  final String name;
}

typedef SendSignal = Future<void> Function(String to, String type, Map<String, dynamic> payload);

/// One call at a time: ringing, answering, connecting, talking, ending.
///
/// Talks to the server through [send] (the shared /ws connection) and
/// receives its messages in [handleMessage]. The audio is a [CallMedia].
class CallController extends ChangeNotifier {
  CallController({
    required SendSignal send,
    required CallMedia Function() createMedia,
    required Future<Map<String, dynamic>?> Function() iceConfiguration,
    void Function()? onCallUiShouldClose,
    CallSettings? settings,
    this.endedScreenDuration = const Duration(seconds: 2),
    this.connectTimeout = const Duration(seconds: 30),
  })  : _send = send,
        _createMedia = createMedia,
        _iceConfiguration = iceConfiguration,
        _closeCallUi = onCallUiShouldClose,
        _settings = settings ?? CallSettings.instance;

  final SendSignal _send;
  final CallMedia Function() _createMedia;
  final Future<Map<String, dynamic>?> Function() _iceConfiguration;
  final void Function()? _closeCallUi;
  final CallSettings _settings;
  final Duration endedScreenDuration;

  /// Give up if the audio has not connected by then (a network blocking
  /// direct calls and no relay that works), instead of "Connecting..." forever.
  final Duration connectTimeout;

  CallPhase _phase = CallPhase.idle;
  CallPhase get phase => _phase;
  bool get isActive => _phase != CallPhase.idle;

  /// Free for a new call (the "Call ended" screen does not block one).
  bool get isFree => _phase == CallPhase.idle || _phase == CallPhase.ended;

  CallPeer? peer;
  String? callId;
  bool outgoing = false;
  bool muted = false;
  bool speaker = false;
  String duration = '00:00';

  /// Video call (or a voice call someone turned their camera on in).
  bool video = false;
  bool cameraOn = false;
  bool remoteCameraOn = false;
  bool frontCamera = true;

  /// Your camera preview and the other person's stream, for the call screen.
  MediaStream? get localVideo => _media?.localVideo;
  MediaStream? get remoteStream => _media?.remoteStream;

  /// Why the call ended, shown for a moment ("Busy", "No answer", ...).
  String? endReason;

  CallMedia? _media;
  final CallTimer _timer = CallTimer();
  Timer? _resetTimer;
  Timer? _connectTimer;
  String? _autoAcceptCallId;

  // --- actions ---------------------------------------------------------------

  /// Call [person]. Returns false if a call is already going on.
  Future<bool> start(CallPeer person, {bool video = false}) async {
    if (!isFree) return false;
    _begin(person, outgoing: true, phase: CallPhase.outgoing);
    this.video = video;
    remoteCameraOn = video;
    notifyListeners();
    try {
      await _prepareMedia(); // mic permission is asked now, not after an answer
      if (video) await _startVideo(); // preview while it rings
      await _send(person.id, 'call', {'video': video});
    } catch (e) {
      await _end('Could not start the call');
    }
    return true;
  }

  Future<void> accept() async {
    if (_phase != CallPhase.incoming) return;
    _setPhase(CallPhase.connecting);
    try {
      await _prepareMedia(); // ready before the caller's offer arrives
      if (video) await _startVideo();
      await _send(peer!.id, 'accept', {});
    } catch (e) {
      await _end('Could not answer');
    }
  }

  Future<void> decline() async {
    if (_phase != CallPhase.incoming) return;
    await _send(peer!.id, 'reject', {});
    await _end('Declined');
  }

  /// Cancel while ringing, or hang up during the call.
  Future<void> hangUp() async {
    switch (_phase) {
      case CallPhase.outgoing:
        await _send(peer!.id, 'cancel', {});
        await _end('Cancelled');
      case CallPhase.incoming:
        await decline();
      case CallPhase.connecting:
      case CallPhase.connected:
        await _send(peer!.id, 'hangup', {});
        await _end(_endedText());
      case CallPhase.idle:
      case CallPhase.ended:
        break;
    }
  }

  void toggleMute() {
    if (_media == null) return;
    muted = _media!.toggleMute();
    notifyListeners();
  }

  Future<void> toggleSpeaker() async {
    if (_media == null) return;
    speaker = await _media!.toggleSpeaker();
    notifyListeners();
  }

  /// Camera on/off; turning it on in a voice call makes it a video call.
  Future<void> toggleCamera() async {
    if (_media == null || !(isActive && _phase != CallPhase.ended)) return;
    if (cameraOn) {
      cameraOn = await _media!.setCamera(false, _settings.quality);
    } else {
      final wasVideo = video;
      video = true;
      cameraOn = await _media!.setCamera(true, _settings.quality);
      if (!cameraOn) video = wasVideo || remoteCameraOn;
      // Holding the phone away to see the screen: switch to the speaker.
      if (cameraOn && !speaker) await _setSpeaker(true);
    }
    notifyListeners();
    await _sendVideoState();
  }

  Future<void> switchCamera() async {
    if (_media == null || !cameraOn) return;
    frontCamera = await _media!.switchCamera();
    notifyListeners();
  }

  Future<void> _startVideo() async {
    cameraOn = await _media!.setCamera(true, _settings.quality);
    if (!speaker) await _setSpeaker(true); // video calls start on the speaker
    notifyListeners();
  }

  Future<void> _setSpeaker(bool on) async {
    await _media?.setSpeaker(on);
    speaker = on;
  }

  Future<void> _sendVideoState() async {
    final to = peer?.id;
    if (to == null) return;
    try {
      await _send(to, 'video-state', {'on': cameraOn});
    } catch (e) {
      debugPrint('[Call] video-state not sent: $e');
    }
  }

  /// Accept was tapped on the phone's incoming-call screen: answer as soon
  /// as the server hands this call over.
  void expectAcceptedCall(String id) {
    _autoAcceptCallId = id;
    if (_phase == CallPhase.incoming && callId == id) accept();
  }

  // --- server messages -------------------------------------------------------

  Future<void> handleMessage(Map<String, dynamic> message) async {
    final type = message['type'] as String?;
    final from = message['from'] as String?;
    final payload = (message['payload'] as Map?)?.cast<String, dynamic>() ?? const {};
    if (type == null || from == null) return;
    if (type == 'call') debugPrint('[Call] incoming from $from (phase $_phase)');

    switch (type) {
      case 'call':
        if (!isFree) return; // the server answers "busy" for us
        _begin(
          CallPeer(id: from, name: (payload['caller_name'] as String?) ?? 'Unknown'),
          outgoing: false,
          phase: CallPhase.incoming,
        );
        callId = payload['call_id'] as String?;
        video = payload['video'] == true;
        remoteCameraOn = video;
        notifyListeners();
        if (callId != null && callId == _autoAcceptCallId) await accept();
      case 'accept':
        if (_phase != CallPhase.outgoing || from != peer?.id) return;
        _setPhase(CallPhase.connecting);
        try {
          await _send(from, 'offer', await _media!.createOffer());
        } catch (e) {
          await _end('Could not connect');
        }
      case 'offer':
        if (from != peer?.id || _media == null) return;
        await _media!.setRemoteDescription(payload);
        await _send(from, 'answer', await _media!.createAnswer());
      case 'answer':
        if (from != peer?.id || _media == null) return;
        await _media!.setRemoteDescription(payload);
      case 'ice-candidate':
        if (from != peer?.id || _media == null) return;
        try {
          await _media!.addRemoteCandidate(payload);
        } catch (e) {
          debugPrint('[Call] bad ICE candidate: $e');
        }
      case 'video-state':
        if (from != peer?.id) return;
        remoteCameraOn = payload['on'] == true;
        if (remoteCameraOn) video = true;
        notifyListeners();
      case 'reject':
        if (from != peer?.id) return;
        await _end(_rejectText(payload['reason'] as String?));
      case 'cancel':
        if (from != peer?.id) return;
        await _end(payload['reason'] == 'no-answer' ? 'Missed call' : 'Call cancelled');
      case 'hangup':
        if (from != peer?.id) return;
        await _end(payload['reason'] == 'disconnected' ? 'Connection lost' : _endedText());
    }
  }

  // --- internals -------------------------------------------------------------

  void _begin(CallPeer person, {required bool outgoing, required CallPhase phase}) {
    _resetTimer?.cancel();
    peer = person;
    this.outgoing = outgoing;
    callId = null;
    muted = false;
    speaker = false;
    video = false;
    cameraOn = false;
    remoteCameraOn = false;
    frontCamera = true;
    duration = '00:00';
    endReason = null;
    _setPhase(phase);
  }

  Future<void> _prepareMedia() async {
    if (_media != null) return;
    final media = _createMedia()
      ..onLocalCandidate = (c) {
        final to = peer?.id;
        if (to != null) _send(to, 'ice-candidate', c);
      }
      ..onConnected = _onConnected
      ..onRemoteStream = notifyListeners
      ..onFailed = () => _failConnection(_phase == CallPhase.connected
          ? 'Connection lost'
          : "Couldn't connect. The network may be blocking calls.");
    _media = media;
    Map<String, dynamic>? ice;
    try {
      ice = await _iceConfiguration();
    } catch (e) {
      debugPrint('[Call] ICE servers unavailable, using default STUN: $e');
    }
    await media.prepare(ice);
  }

  void _onConnected() {
    if (_phase != CallPhase.connecting) return;
    _setPhase(CallPhase.connected);
    if (cameraOn) _sendVideoState(); // the other side knows the camera is live
    _timer.onTick = (formatted) {
      duration = formatted;
      notifyListeners();
    };
    _timer.start();
  }

  /// The audio path failed or never came up: tell the other phone, then end.
  Future<void> _failConnection(String reason) async {
    if (_phase != CallPhase.connecting && _phase != CallPhase.connected) return;
    final to = peer?.id;
    if (to != null) {
      try {
        await _send(to, 'hangup', {});
      } catch (e) {
        debugPrint('[Call] hangup after failure: $e');
      }
    }
    await _end(reason);
  }

  Future<void> _end(String reason) async {
    if (_phase == CallPhase.idle || _phase == CallPhase.ended) return;
    _timer.stop();
    endReason = reason;
    cameraOn = false;
    _setPhase(CallPhase.ended);
    _autoAcceptCallId = null;
    _closeCallUi?.call();
    final media = _media;
    _media = null;
    try {
      await media?.close();
    } catch (e) {
      debugPrint('[Call] media close: $e');
    }
    _resetTimer = Timer(endedScreenDuration, () {
      _timer.reset();
      peer = null;
      callId = null;
      video = false;
      remoteCameraOn = false;
      _setPhase(CallPhase.idle);
    });
  }

  String _endedText() => _phase == CallPhase.connected ? 'Call ended · $duration' : 'Call ended';

  static String _rejectText(String? reason) => switch (reason) {
        'busy' => 'Busy on another call',
        'unavailable' => 'Not reachable right now',
        'no-answer' => 'No answer',
        'declined' => 'Declined',
        'already-in-call' => 'You are already in a call',
        'disconnected' => 'Connection lost',
        _ => 'Declined',
      };

  void _setPhase(CallPhase value) {
    _phase = value;
    _connectTimer?.cancel();
    _connectTimer = null;
    if (value == CallPhase.connecting) {
      _connectTimer = Timer(connectTimeout, () {
        if (_phase == CallPhase.connecting) {
          debugPrint('[Call] audio did not connect within $connectTimeout');
          _failConnection("Couldn't connect. The network may be blocking calls.");
        }
      });
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _resetTimer?.cancel();
    _connectTimer?.cancel();
    _timer.dispose();
    _media?.close();
    super.dispose();
  }
}

/// Server STUN/TURN list (GET /calls/ice-servers) in flutter_webrtc's format.
Map<String, dynamic> iceConfigurationFrom(Map<String, dynamic> serverJson) => {
      'iceServers': [
        for (final s in (serverJson['ice_servers'] as List).cast<Map<String, dynamic>>())
          {
            'urls': s['urls'],
            if (s['username'] != null) 'username': s['username'],
            if (s['credential'] != null) 'credential': s['credential'],
          },
      ],
    };
