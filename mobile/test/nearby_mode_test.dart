import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:pingme/services/local/local_mode.dart';
import 'package:pingme/services/local/local_session.dart';
import 'package:pingme/services/local/nearby_mode.dart';

import 'local_mode_test.dart' show FakeIdentity, alice, aliceKeys, bob, bobKeys, mallory, malloryKeys, pinsFor, until;

/// Radio range shared by fake phones: everyone hears everyone.
class FakeAir {
  final Map<String, FakeRadio> radios = {};
}

class FakeRadio implements NearbyTransport {
  FakeRadio(this.air, this.endpointId, {this.discovers = true, this.allowed = true});
  final FakeAir air;
  final String endpointId;
  final bool discovers;
  bool allowed;
  NearbyEvents? events;
  String? name;
  final Set<String> accepted = {};
  final Set<String> connected = {};
  final List<String> rejected = [];
  int requests = 0;

  bool askResult = true;
  int asked = 0;

  @override
  Future<bool> permitted() async => allowed;

  @override
  Future<bool> askPermission() async {
    asked++;
    allowed = askResult;
    return allowed;
  }

  @override
  Future<bool> start(String name, NearbyEvents events) async {
    this.name = name;
    this.events = events;
    air.radios[endpointId] = this;
    for (final other in air.radios.values) {
      if (other == this || other.events == null) continue;
      if (discovers) scheduleMicrotask(() => events.onFound(other.endpointId, other.name!));
      if (other.discovers) scheduleMicrotask(() => other.events?.onFound(endpointId, name));
    }
    return true;
  }

  @override
  Future<void> stop() async {
    for (final id in List.of(connected)) {
      await disconnect(id);
    }
    air.radios.remove(endpointId);
    events = null;
  }

  @override
  Future<void> request(String endpointId, String myName) async {
    requests++;
    final other = air.radios[endpointId];
    if (other == null) return;
    scheduleMicrotask(() {
      events?.onInitiated(endpointId, other.name!, incoming: false);
      other.events?.onInitiated(this.endpointId, myName, incoming: true);
    });
  }

  @override
  Future<void> accept(String endpointId) async {
    accepted.add(endpointId);
    final other = air.radios[endpointId];
    if (other != null && other.accepted.contains(this.endpointId)) {
      connected.add(endpointId);
      other.connected.add(this.endpointId);
      scheduleMicrotask(() {
        events?.onConnected(endpointId);
        other.events?.onConnected(this.endpointId);
      });
    }
  }

  @override
  Future<void> reject(String endpointId) async {
    rejected.add(endpointId);
    final other = air.radios[endpointId];
    scheduleMicrotask(() {
      events?.onDisconnected(endpointId);
      other?.events?.onDisconnected(this.endpointId);
    });
  }

  @override
  Future<void> send(String endpointId, Uint8List bytes) async {
    final other = air.radios[endpointId];
    if (other == null || !connected.contains(endpointId)) throw StateError('not connected');
    scheduleMicrotask(() => other.events?.onBytes(this.endpointId, bytes));
  }

  @override
  Future<void> disconnect(String endpointId) async {
    final other = air.radios[endpointId];
    final was = connected.remove(endpointId);
    other?.connected.remove(this.endpointId);
    accepted.remove(endpointId);
    if (was) {
      scheduleMicrotask(() {
        events?.onDisconnected(endpointId);
        other?.events?.onDisconnected(this.endpointId);
      });
    }
  }
}

class Phone {
  Phone(FakeAir air, String id, {Map<String, String>? pins, FakeIdentity? identity, bool discovers = true, bool allowed = true}) {
    radio = FakeRadio(air, 'ep-$id', discovers: discovers, allowed: allowed);
    mode = NearbyMode(
      identity: identity ?? FakeIdentity(id, _keys[id]!, pins ?? pinsFor(id)),
      transport: radio,
      fallbackDelay: const Duration(milliseconds: 100),
      handshakeTimeout: const Duration(seconds: 2),
    )
      ..onFrame = ((peer, frame) { frames.add((peer, frame)); })
      ..onPeerLost = lost.add;
  }

  static final _keys = {alice: aliceKeys, bob: bobKeys, mallory: malloryKeys};
  late final FakeRadio radio;
  late final NearbyMode mode;
  final frames = <(String, Map<String, dynamic>)>[];
  final lost = <String>[];
}

class FakeChannel implements LocalChannel {
  FakeChannel(this.peers);
  final Set<String> peers;
  final sent = <String>[];

  @override
  bool isConnected(String userId) => peers.contains(userId);

  @override
  bool send(String userId, Map<String, dynamic> frame) {
    if (!peers.contains(userId)) return false;
    sent.add(userId);
    return true;
  }
}

void main() {
  late FakeAir air;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    air = FakeAir();
  });

  test('two contacts find each other, connect once and talk both ways', () async {
    final a = Phone(air, alice);
    final b = Phone(air, bob);
    await a.mode.want(true);
    await b.mode.want(true);
    await until(() => a.mode.isConnected(bob) && b.mode.isConnected(alice));

    expect(a.radio.requests + b.radio.requests, 1, reason: 'only the lower id asks');
    expect(a.radio.requests, 1);

    expect(a.mode.send(bob, {'type': 'local.message', 'n': 1}), isTrue);
    expect(b.mode.send(alice, {'type': 'local.read', 'n': 2}), isTrue);
    await until(() => a.frames.isNotEmpty && b.frames.isNotEmpty);
    expect(b.frames.single.$1, alice);
    expect(b.frames.single.$2['n'], 1);
    expect(a.frames.single.$2['n'], 2);
  });

  test('the phone announces a daily tag, never the user id', () async {
    final a = Phone(air, alice);
    await a.mode.want(true);
    expect(a.radio.name, localTag(alice, DateTime.now()));
    expect(a.radio.name, isNot(contains(alice)));
  });

  test('if the lower id never sees us, the other phone asks after a while', () async {
    final a = Phone(air, alice, discovers: false);
    final b = Phone(air, bob);
    await a.mode.want(true);
    await b.mode.want(true);
    await until(() => a.mode.isConnected(bob) && b.mode.isConnected(alice));
    expect(b.radio.requests, 1);
  });

  test('strangers are refused', () async {
    final a = Phone(air, alice);
    // Mallory has pinned Alice, but Alice has never chatted with Mallory.
    final m = Phone(air, mallory, pins: {alice: aliceKeys.publicKey});
    await a.mode.want(true);
    await m.mode.want(true);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(a.mode.connectedPeers, isEmpty);
    expect(m.mode.connectedPeers, isEmpty);
    expect(a.radio.rejected, contains('ep-$mallory'));
  });

  test("someone using a contact's tag without their key can't connect", () async {
    final a = Phone(air, alice);
    // Mallory pretends to be Bob: Bob's id and tag, but Mallory's key.
    final fake = Phone(air, bob, identity: FakeIdentity(bob, malloryKeys, pinsFor(bob)));
    await a.mode.want(true);
    await fake.mode.want(true);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(a.mode.isConnected(bob), isFalse);
    expect(a.frames, isEmpty);
  });

  test('frames too big for a Nearby payload are not sent (they wait for the server)', () async {
    final a = Phone(air, alice);
    final b = Phone(air, bob);
    await a.mode.want(true);
    await b.mode.want(true);
    await until(() => a.mode.isConnected(bob));
    expect(a.mode.send(bob, {'type': 'local.message', 'pad': 'x' * 40000}), isFalse);
  });

  test('stopping (server back) closes the links', () async {
    final a = Phone(air, alice);
    final b = Phone(air, bob);
    await a.mode.want(true);
    await b.mode.want(true);
    await until(() => a.mode.isConnected(bob));
    await a.mode.want(false);
    expect(a.mode.running, isFalse);
    expect(a.mode.connectedPeers, isEmpty);
    expect(a.lost, [bob]);
    await until(() => !b.mode.isConnected(alice));
  });

  test('no permission yet: nearby never shows the dialog by itself, only on a tap', () async {
    final a = Phone(air, alice, allowed: false);
    await a.mode.want(true);
    expect(a.mode.running, isFalse);
    expect(a.mode.needsPermission, isTrue);
    expect(a.radio.asked, 0, reason: 'no surprise dialog when the internet drops');
    expect(air.radios, isEmpty);

    await a.mode.askPermission(); // the user tapped the banner
    expect(a.radio.asked, 1);
    expect(a.mode.running, isTrue);
    expect(a.mode.needsPermission, isFalse);
  });

  test('refused on the tap: stays off and keeps offering', () async {
    final a = Phone(air, alice, allowed: false);
    a.radio.askResult = false;
    await a.mode.want(true);
    expect(await a.mode.askPermission(), isFalse);
    expect(a.mode.running, isFalse);
    expect(a.mode.needsPermission, isTrue);
  });

  test('switched off in settings: no radios at all', () async {
    final a = Phone(air, alice);
    await a.mode.setEnabled(false);
    await a.mode.want(true);
    expect(a.mode.running, isFalse);
    expect(air.radios, isEmpty);
  });

  test('LocalLinks uses the same Wi-Fi first, then nearby', () {
    final wifi = FakeChannel({bob});
    final radio = FakeChannel({bob, 'carol-id'});
    final links = LocalLinks([wifi, radio]);
    expect(links.send(bob, const {'type': 'x'}), isTrue);
    expect(links.send('carol-id', const {'type': 'x'}), isTrue);
    expect(wifi.sent, [bob]);
    expect(radio.sent, ['carol-id']);
    expect(links.isConnected('dave-id'), isFalse);
    expect(links.send('dave-id', const {'type': 'x'}), isFalse);
  });
}
