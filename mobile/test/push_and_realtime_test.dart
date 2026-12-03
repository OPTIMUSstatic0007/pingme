import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/services/auth/auth_service.dart';
import 'package:pingme/services/push/push_service.dart';
import 'package:pingme/services/realtime/realtime_service.dart';
import 'package:pingme/services/signaling/signaling_service.dart';

void main() {
  group('RealtimeService', () {
    test('a call message that arrives before the call screen is held and replayed', () async {
      final realtime = RealtimeService(auth: AuthService());
      final waitingCall = {
        'from': 'alice-id',
        'type': 'call',
        'payload': {'call_id': 'c-1'},
      };

      // Server hands over the waiting call right after connecting.
      await realtime.signaling.onMessage!(waitingCall);

      final received = <Map<String, dynamic>>[];
      realtime.callHandler = (m) async => received.add(m);
      expect(received, [waitingCall]);

      // Once listening, messages go straight through and are not held.
      await realtime.signaling.onMessage!({'from': 'alice-id', 'type': 'hangup', 'payload': {}});
      expect(received.map((m) => m['type']), ['call', 'hangup']);
    });

    test('chat events go to chat, server notices are not treated as calls', () async {
      final realtime = RealtimeService(auth: AuthService());
      final chat = <String>[];
      final calls = <String>[];
      realtime.chatHandler = (e) => chat.add(e['type'] as String);
      realtime.callHandler = (m) async => calls.add(m['type'] as String);

      await realtime.signaling.onMessage!({'from': 'server', 'type': 'chat.sent', 'payload': {}});
      await realtime.signaling.onMessage!({'from': 'server', 'type': 'connected', 'payload': {}});
      await realtime.signaling.onMessage!({'from': 'bob-id', 'type': 'offer', 'payload': {}});

      expect(chat, ['chat.sent']);
      expect(calls, ['offer']);
    });
  });

  test('the call screen waits for a connection already under way', () async {
    final signaling = SlowSignaling();
    final realtime = RealtimeService(auth: SignedInAuth(), signaling: signaling);
    realtime.start(); // the app starts connecting at launch
    await realtime.ensureConnected(); // the call screen opens meanwhile

    expect(realtime.isConnected, isTrue);
    expect(signaling.connects, 1, reason: 'one connection, not two');
  });

  group('incoming-call screen', () {
    test('built from the incoming_call push', () {
      final params = incomingCallParams({
        'type': 'incoming_call',
        'call_id': 'call-42',
        'caller_id': 'alice-id',
        'caller_name': 'alice',
        'is_video': 'false',
      });
      expect(params.id, 'call-42');
      expect(params.nameCaller, 'alice');
      expect(params.handle, '@alice');
      expect(params.type, 0);
      expect(params.duration, 45000);
      expect(params.extra?['caller_id'], 'alice-id');
      expect(params.android?.isShowFullLockedScreen, isTrue);
    });

    test('video calls are marked as video', () {
      expect(incomingCallParams({'call_id': 'x', 'is_video': 'true'}).type, 1);
    });
  });
}

class SlowSignaling extends SignalingService {
  int connects = 0;
  bool _open = false;

  @override
  bool get isConnected => _open;

  @override
  Future<void> connect({required String userId, required String serverUrl, String? accessToken}) async {
    connects++;
    await Future<void>.delayed(const Duration(milliseconds: 50));
    _open = true;
  }
}

class SignedInAuth extends AuthService {
  @override
  PingMeUser? get user => PingMeUser(id: 'me', username: 'me');
  @override
  Future<String> validAccessToken() async => 'token';
}

