import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'local_mode.dart';

/// Calls over the same Wi-Fi (offline mode).
///
/// Call signalling (call, accept, offer, answer, ICE candidates, hang up)
/// normally goes through the server, which also adds the call id and the
/// caller's name, answers "busy" for someone already on a call and ends a
/// call nobody picks up. Between two phones on the same Wi-Fi this class
/// does those jobs, and the messages travel over the encrypted local link.
/// The audio and video themselves go phone to phone with WebRTC, as always;
/// on a local network no internet is needed for that.
///
/// A call is routed locally from its first message to its end, even if the
/// server comes back in the middle, so both phones keep talking the same way.
class LocalCallRelay extends ChangeNotifier {
  LocalCallRelay({
    required this.local,
    required this.myName,
    required this.isFree,
    required this.ringing,
    required this.deliver,
    this.ringTimeout = const Duration(seconds: 45),
    Random? random,
  }) : _random = random ?? Random.secure();

  final LocalChannel local;

  /// Shown on the other phone's incoming call screen.
  final String Function() myName;

  /// Not in a call (the CallController's own view).
  final bool Function() isFree;

  /// The call is still ringing or connecting (not yet talking).
  final bool Function() ringing;

  /// Hand a signalling message to the CallController, in the server's shape.
  final Future<void> Function(Map<String, dynamic> message) deliver;
  final Duration ringTimeout;
  final Random _random;

  String? _peer;
  Timer? _ringTimer;

  /// The person in the call routed over Wi-Fi, if any.
  String? get activePeer => _peer;
  bool get active => _peer != null;

  /// Should a signalling message to [to] go over Wi-Fi?
  bool routes(String to, {required bool serverUp}) =>
      active ? _peer == to : !serverUp && local.isConnected(to);

  /// Send a signalling message over Wi-Fi. False if the link is down.
  bool send(String to, String type, Map<String, dynamic> payload) {
    var body = payload;
    if (type == 'call') {
      _peer = to;
      body = {...payload, 'call_id': _newCallId(), 'caller_name': myName()};
      _ringTimer?.cancel();
      _ringTimer = Timer(ringTimeout, () => _noAnswer(to));
      notifyListeners();
    }
    final sent = local.send(to, {
      'type': 'local.call',
      'payload': {'type': type, 'payload': body},
    });
    _afterSignal(type);
    return sent;
  }

  /// A signalling message from [from] over the Wi-Fi link (identity proven
  /// by the link's handshake).
  Future<void> handleFrame(String from, Map<String, dynamic> payload) async {
    final type = payload['type'];
    final body = payload['payload'];
    if (type is! String || body is! Map) return;
    if (type == 'call') {
      if (!isFree() || (active && _peer != from)) {
        local.send(from, {
          'type': 'local.call',
          'payload': {
            'type': 'reject',
            'payload': {'reason': 'busy'},
          },
        });
        return;
      }
      _peer = from;
      notifyListeners();
    } else if (_peer != from) {
      return; // not the person we are in a call with
    }
    _afterSignal(type);
    await deliver({'type': type, 'from': from, 'payload': body.cast<String, dynamic>()});
  }

  /// The Wi-Fi link to [peerId] dropped. A call still ringing can't go on;
  /// a call already talking is left to WebRTC, which may well keep going.
  void peerLost(String peerId) {
    if (_peer != peerId || !ringing()) return;
    deliver({
      'type': 'hangup',
      'from': peerId,
      'payload': {'reason': 'disconnected'},
    });
    callEnded();
  }

  /// The CallController finished the call (any reason).
  void callEnded() {
    if (_peer == null) return;
    _ringTimer?.cancel();
    _ringTimer = null;
    _peer = null;
    notifyListeners();
  }

  void _afterSignal(String type) {
    if (type != 'call') {
      _ringTimer?.cancel();
      _ringTimer = null;
    }
    if (type == 'reject' || type == 'cancel' || type == 'hangup') callEnded();
  }

  /// Nobody answered in time: missed call on both phones, like the server.
  void _noAnswer(String to) {
    if (_peer != to || !ringing()) return;
    local.send(to, {
      'type': 'local.call',
      'payload': {
        'type': 'cancel',
        'payload': {'reason': 'no-answer'},
      },
    });
    deliver({
      'type': 'reject',
      'from': to,
      'payload': {'reason': 'no-answer'},
    });
    callEnded();
  }

  String _newCallId() =>
      'local-${List.generate(12, (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0')).join()}';

  @override
  void dispose() {
    _ringTimer?.cancel();
    super.dispose();
  }
}
