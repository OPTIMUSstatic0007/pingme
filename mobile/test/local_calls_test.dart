import 'dart:async';

import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/services/call/call_controller.dart';
import 'package:pingme/services/local/local_call_relay.dart';
import 'package:pingme/services/local/local_mode.dart';

import 'call_controller_test.dart' show FakeMedia;

const aliceId = 'alice-id';
const bobId = 'bob-id';
const carolId = 'carol-id';

/// An in-memory Wi-Fi link between phones, delivered asynchronously.
class FakeWifi {
  final Map<String, LocalCallRelay> relays = {};
  final Set<String> down = {};
}

class FakeLink implements LocalChannel {
  FakeLink(this.wifi, this.me);
  final FakeWifi wifi;
  final String me;
  final sent = <Map<String, dynamic>>[];

  @override
  bool isConnected(String userId) =>
      wifi.relays.containsKey(userId) && !wifi.down.contains(userId) && !wifi.down.contains(me);

  @override
  bool send(String userId, Map<String, dynamic> frame) {
    if (!isConnected(userId)) return false;
    sent.add(frame);
    final target = wifi.relays[userId]!;
    scheduleMicrotask(() => target.handleFrame(me, (frame['payload'] as Map).cast<String, dynamic>()));
    return true;
  }
}

/// One phone: a CallController whose signalling goes over [FakeWifi] when
/// the server is down, wired the same way as the app's SignedInShell.
class Phone {
  Phone(this.wifi, this.id, this.name, {this.serverUp = false}) {
    link = FakeLink(wifi, id);
    calls = CallController(
      send: (to, type, payload) async {
        if (relay.routes(to, serverUp: serverUp) && relay.send(to, type, payload)) return;
        server.add((to, type));
      },
      createMedia: () => media,
      iceConfiguration: () async {
        final peer = calls.peer?.id;
        if (peer != null && relay.routes(peer, serverUp: serverUp)) return {'iceServers': <Map<String, dynamic>>[]};
        return {'iceServers': [{'urls': ['stun:internet-only']}]};
      },
      endedScreenDuration: const Duration(seconds: 2),
    );
    relay = LocalCallRelay(
      local: link,
      myName: () => name,
      isFree: () => calls.isFree,
      ringing: () => const {CallPhase.outgoing, CallPhase.incoming, CallPhase.connecting}.contains(calls.phase),
      deliver: calls.handleMessage,
      ringTimeout: const Duration(milliseconds: 200),
    );
    calls.addListener(() {
      if (calls.isFree) relay.callEnded();
    });
    wifi.relays[id] = relay;
  }

  final FakeWifi wifi;
  final String id;
  final String name;
  bool serverUp;
  late final FakeLink link;
  late final CallController calls;
  late final LocalCallRelay relay;
  final media = FakeMedia();

  /// Signalling that went to the server instead of Wi-Fi.
  final server = <(String, String)>[];
}

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 20));

void main() {
  late FakeWifi wifi;
  late Phone alice;
  late Phone bob;

  setUp(() {
    wifi = FakeWifi();
    alice = Phone(wifi, aliceId, 'Alice');
    bob = Phone(wifi, bobId, 'Bob');
  });

  test('a call over Wi-Fi rings, connects and hangs up without the server', () async {
    await alice.calls.start(const CallPeer(id: bobId, name: 'Bob'));
    await settle();
    expect(bob.calls.phase, CallPhase.incoming);
    expect(bob.calls.peer!.name, 'Alice', reason: 'caller name added by the relay');
    expect(bob.calls.callId, startsWith('local-'));

    await bob.calls.accept();
    await settle();
    // Offer and answer went across.
    expect(alice.media.calls, contains('remote:answer'));
    expect(bob.media.calls, contains('remote:offer'));
    // No internet servers for a call on the same Wi-Fi.
    expect(alice.media.preparedWith, {'iceServers': <Map<String, dynamic>>[]});
    expect(bob.media.preparedWith, {'iceServers': <Map<String, dynamic>>[]});

    alice.media.onConnected!();
    bob.media.onConnected!();
    expect(alice.calls.phase, CallPhase.connected);

    alice.media.onLocalCandidate!({'candidate': 'host 192.168.43.10'});
    await settle();
    expect(bob.media.calls, contains('ice'));

    await alice.calls.hangUp();
    await settle();
    expect(bob.calls.phase, CallPhase.ended);
    expect(alice.relay.active, isFalse);
    expect(bob.relay.active, isFalse);
    expect(alice.server, isEmpty);
    expect(bob.server, isEmpty);
  });

  test('declining over Wi-Fi tells the caller', () async {
    await alice.calls.start(const CallPeer(id: bobId, name: 'Bob'));
    await settle();
    await bob.calls.decline();
    await settle();
    expect(alice.calls.phase, CallPhase.ended);
    expect(alice.calls.endReason, 'Declined');
    expect(alice.relay.active, isFalse);
  });

  test('nobody answers: missed call on both phones', () async {
    await alice.calls.start(const CallPeer(id: bobId, name: 'Bob'));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(alice.calls.phase, CallPhase.ended);
    expect(alice.calls.endReason, 'No answer');
    expect(bob.calls.phase, CallPhase.ended);
    expect(bob.calls.endReason, 'Missed call');
  });

  test('calling someone already on a call: busy', () async {
    final carol = Phone(wifi, carolId, 'Carol');
    await alice.calls.start(const CallPeer(id: bobId, name: 'Bob'));
    await settle();
    await carol.calls.start(const CallPeer(id: bobId, name: 'Bob'));
    await settle();
    expect(carol.calls.endReason, 'Busy on another call');
    expect(bob.calls.peer!.id, aliceId, reason: "Bob's call with Alice is untouched");
  });

  test('the Wi-Fi link drops while ringing: the call ends on both phones', () async {
    await alice.calls.start(const CallPeer(id: bobId, name: 'Bob'));
    await settle();
    wifi.down.add(bobId);
    alice.relay.peerLost(bobId);
    bob.relay.peerLost(aliceId);
    await settle();
    expect(alice.calls.phase, CallPhase.ended);
    expect(bob.calls.phase, CallPhase.ended);
  });

  test('a link drop during a connected call is left to WebRTC', () async {
    await alice.calls.start(const CallPeer(id: bobId, name: 'Bob'));
    await settle();
    await bob.calls.accept();
    await settle();
    alice.media.onConnected!();
    alice.relay.peerLost(bobId);
    await settle();
    expect(alice.calls.phase, CallPhase.connected);
  });

  test('server back in the middle: the call stays on Wi-Fi to the end', () async {
    await alice.calls.start(const CallPeer(id: bobId, name: 'Bob'));
    await settle();
    alice.serverUp = true;
    bob.serverUp = true;
    await bob.calls.accept();
    await settle();
    await alice.calls.hangUp();
    await settle();
    expect(alice.server, isEmpty);
    expect(bob.server, isEmpty);
    expect(bob.calls.phase, CallPhase.ended);
  });

  test('with the server up, calls go through the server as before', () async {
    alice.serverUp = true;
    await alice.calls.start(const CallPeer(id: bobId, name: 'Bob'));
    await settle();
    expect(alice.server, [(bobId, 'call')]);
    expect(bob.calls.phase, CallPhase.idle);
    expect(alice.media.preparedWith, isNot({'iceServers': <Map<String, dynamic>>[]}));
  });

  test('signalling from someone not in the call is ignored', () async {
    await alice.calls.start(const CallPeer(id: bobId, name: 'Bob'));
    await settle();
    await bob.relay.handleFrame(carolId, {'type': 'hangup', 'payload': <String, dynamic>{}});
    await settle();
    expect(bob.calls.phase, CallPhase.incoming);
  });
}
