import 'dart:async';
import 'dart:convert';

import 'package:device_info_plus/device_info_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:nearby_connections/nearby_connections.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'local_mode.dart';
import 'local_session.dart';

/// What the radio layer tells [NearbyMode].
abstract class NearbyEvents {
  void onFound(String endpointId, String name);
  void onLost(String endpointId);

  /// A connection is being set up (either side asked).
  void onInitiated(String endpointId, String name, {required bool incoming});
  void onConnected(String endpointId);
  void onDisconnected(String endpointId);
  void onBytes(String endpointId, Uint8List bytes);
}

/// Bluetooth / Wi-Fi Direct links between phones, without any network.
/// An interface so [NearbyMode] can be tested without radios.
abstract class NearbyTransport {
  /// Advertise [name] and look for others. False if the radios can't start.
  Future<bool> start(String name, NearbyEvents events);
  Future<void> stop();
  Future<void> request(String endpointId, String myName);
  Future<void> accept(String endpointId);
  Future<void> reject(String endpointId);
  Future<void> send(String endpointId, Uint8List bytes);
  Future<void> disconnect(String endpointId);

  /// Has the user already allowed what Nearby needs? (Never asks.)
  Future<bool> permitted();

  /// Ask for it (shows Android's dialog). False if refused.
  Future<bool> askPermission();
}

/// Chat with contacts nearby when there is no network at all: no internet
/// and no shared Wi-Fi or hotspot. Phones find each other over Bluetooth
/// and Wi-Fi Direct (Google Nearby Connections, roughly 10-100 m).
///
/// Same rules as [LocalMode]: the phone announces a tag that changes every
/// day (never the user id), only contacts connect, the link starts with the
/// same signed handshake, and every frame is encrypted and numbered.
class NearbyMode extends ChangeNotifier implements LocalChannel {
  NearbyMode({
    required this.identity,
    NearbyTransport? transport,
    this.handshakeTimeout = const Duration(seconds: 10),
    this.fallbackDelay = const Duration(seconds: 8),
    DateTime Function()? clock,
  })  : _transport = transport ?? PluginNearbyTransport(),
        _clock = clock ?? DateTime.now;

  /// The signed-in user's instance (null when signed out or in tests).
  static NearbyMode? current;

  static const _prefsKey = 'nearby_mode_enabled';

  /// Nearby Connections caps a bytes payload at 32 KB.
  static const maxFrameBytes = 32 * 1024;

  static const _handshake = 1;
  static const _sealed = 2;

  final LocalIdentity identity;
  final NearbyTransport _transport;
  final Duration handshakeTimeout;

  /// The phone with the lower id asks to connect; the other one waits this
  /// long and then asks too (in case it was never seen).
  final Duration fallbackDelay;
  final DateTime Function() _clock;

  void Function(String peerId, Map<String, dynamic> frame)? onFrame;
  void Function(String peerId)? onPeerConnected;
  void Function(String peerId)? onPeerLost;

  bool _enabled = true;
  bool _wanted = false;
  bool _running = false;
  bool _needsPermission = false;
  final _endpoints = <String, _Endpoint>{};
  final Map<String, _Endpoint> _peers = {};
  final Map<String, Timer> _fallbacks = {};

  bool get enabled => _enabled;
  bool get running => _running;

  /// Nearby would start, but the user hasn't allowed it yet. The app never
  /// shows the permission dialog by itself: the banner and the settings
  /// switch offer it.
  bool get needsPermission => _needsPermission;

  /// Show Android's permission dialog (from a tap), then start if allowed.
  Future<bool> askPermission() async {
    final ok = await _transport.askPermission();
    _needsPermission = !ok;
    notifyListeners();
    if (ok) await _apply();
    return ok;
  }
  Set<String> get connectedPeers => {
        for (final e in _peers.entries)
          if (e.value.ready) e.key
      };

  @override
  bool isConnected(String userId) => _peers[userId]?.ready ?? false;

  Future<void> load() async {
    try {
      _enabled = (await SharedPreferences.getInstance()).getBool(_prefsKey) ?? true;
    } catch (_) {}
  }

  Future<void> setEnabled(bool value) async {
    _enabled = value;
    notifyListeners();
    if (value && !await _transport.permitted()) {
      await askPermission(); // turned on by hand: ask now
    } else {
      await _apply();
    }
    try {
      await (await SharedPreferences.getInstance()).setBool(_prefsKey, value);
    } catch (_) {}
  }

  /// Run (true) or stop (false), e.g. server unreachable and app open.
  Future<void> want(bool value) async {
    _wanted = value;
    await _apply();
  }

  Future<void> _apply() async {
    final run = _wanted && _enabled && identity.myId != null;
    if (run && !_running) {
      await _start();
    } else if (!run && _running) {
      await _stop();
    }
  }

  @override
  bool send(String userId, Map<String, dynamic> frame) {
    final peer = _peers[userId];
    if (peer == null || !peer.ready) return false;
    final sealed = peer.session!.seal(frame);
    if (sealed.length + 1 > maxFrameBytes) return false; // too big for this link
    _transport.send(peer.id, _wrap(_sealed, sealed)).catchError((Object e) {
      debugPrint('[Nearby] send to $userId failed: $e');
      _drop(peer);
    });
    return true;
  }

  // --- start / stop -------------------------------------------------------------

  Future<void> _start() async {
    _running = true;
    try {
      if (!await _transport.permitted()) {
        _needsPermission = true;
        _running = false;
        notifyListeners();
        return;
      }
      _needsPermission = false;
      if (!_running) return;
      final ok = await _transport.start(_myTag, _Events(this));
      if (!ok) throw StateError('radios did not start');
      debugPrint('[Nearby] looking for contacts nearby');
    } catch (e) {
      debugPrint('[Nearby] could not start: $e');
      // A permission taken away in Android settings: offer it again.
      if ('$e'.contains('MISSING_PERMISSION')) _needsPermission = true;
      await _stop();
    }
    notifyListeners();
  }

  Future<void> _stop() async {
    _running = false;
    for (final t in _fallbacks.values) {
      t.cancel();
    }
    _fallbacks.clear();
    for (final e in List.of(_endpoints.values)) {
      _drop(e, notify: false);
    }
    try {
      await _transport.stop();
    } catch (_) {}
    notifyListeners();
  }

  String get _myTag => localTag(identity.myId!, _clock());

  /// Which contact (if any) a tag belongs to (today's or yesterday's).
  String? _contactFor(String tag) {
    final now = _clock();
    final yesterday = now.subtract(const Duration(days: 1));
    for (final id in identity.contactIds) {
      if (localTag(id, now) == tag || localTag(id, yesterday) == tag) return id;
    }
    return null;
  }

  // --- radio events ---------------------------------------------------------------

  void _found(String endpointId, String name) {
    if (!_running) return;
    final peerId = _contactFor(name);
    final myId = identity.myId;
    if (peerId == null || myId == null || peerId == myId) return;
    if (isConnected(peerId) || _endpoints.values.any((e) => e.claimed == peerId)) return;
    if (myId.compareTo(peerId) < 0) {
      _request(endpointId, peerId);
    } else {
      // The other phone asks; if it hasn't after a while, ask ourselves.
      _fallbacks[endpointId]?.cancel();
      _fallbacks[endpointId] = Timer(fallbackDelay, () {
        _fallbacks.remove(endpointId);
        if (_running && !isConnected(peerId) && !_endpoints.values.any((e) => e.claimed == peerId)) {
          _request(endpointId, peerId);
        }
      });
    }
  }

  void _request(String endpointId, String peerId) {
    _endpoints[endpointId] = _Endpoint(endpointId, claimed: peerId, initiator: true);
    _transport.request(endpointId, _myTag).catchError((Object e) {
      debugPrint('[Nearby] request to $peerId failed: $e');
      _endpoints.remove(endpointId);
    });
  }

  void _initiated(String endpointId, String name, {required bool incoming}) {
    if (!_running) {
      _transport.reject(endpointId);
      return;
    }
    final peerId = _contactFor(name);
    if (peerId == null || peerId == identity.myId) {
      _transport.reject(endpointId); // not a contact
      return;
    }
    _fallbacks.remove(endpointId)?.cancel();
    final endpoint = _endpoints[endpointId] ??= _Endpoint(endpointId, claimed: peerId, initiator: !incoming);
    endpoint.claimed = peerId;
    _transport.accept(endpointId);
  }

  void _connected(String endpointId) {
    final endpoint = _endpoints[endpointId];
    final myId = identity.myId;
    if (endpoint == null || myId == null || !_running) {
      _transport.disconnect(endpointId);
      return;
    }
    endpoint.timer = Timer(handshakeTimeout, () {
      if (!endpoint.ready) _drop(endpoint);
    });
    if (!endpoint.initiator) return; // wait for their hello
    try {
      final (session, hello) = LocalSession.hello(
        myId: myId,
        peerId: endpoint.claimed!,
        sign: (b) => identity.signBytes(b) ?? (throw const LocalHandshakeError('no key yet')),
      );
      endpoint.session = session;
      _transport.send(endpointId, _wrap(_handshake, utf8.encode(jsonEncode(hello))));
    } catch (e) {
      debugPrint('[Nearby] hello failed: $e');
      _drop(endpoint);
    }
  }

  void _bytes(String endpointId, Uint8List bytes) {
    final endpoint = _endpoints[endpointId];
    if (endpoint == null || bytes.isEmpty || bytes.length > maxFrameBytes) return;
    final body = Uint8List.sublistView(bytes, 1);
    try {
      if (bytes[0] == _handshake && !endpoint.ready) {
        if (body.length > 4096) throw const LocalHandshakeError('handshake too big');
        final json = (jsonDecode(utf8.decode(body)) as Map).cast<String, dynamic>();
        if (endpoint.initiator) {
          endpoint.session!.accept(json, pinnedKeyOf: identity.pinnedKeyOf);
        } else {
          final (session, welcome) = LocalSession.welcome(
            myId: identity.myId!,
            hello: json,
            pinnedKeyOf: identity.pinnedKeyOf,
            sign: (b) => identity.signBytes(b) ?? (throw const LocalHandshakeError('no key yet')),
          );
          endpoint.session = session;
          _transport.send(endpointId, _wrap(_handshake, utf8.encode(jsonEncode(welcome))));
        }
        // The tag said one contact; the signed handshake must agree.
        if (endpoint.session!.peerId != endpoint.claimed) throw const LocalHandshakeError('wrong person');
        _adopt(endpoint);
      } else if (bytes[0] == _sealed && endpoint.ready) {
        final frame = endpoint.session!.open(body);
        onFrame?.call(endpoint.session!.peerId, frame);
      } else {
        throw const LocalFrameError('unexpected frame');
      }
    } catch (e) {
      debugPrint('[Nearby] dropped link: $e');
      _drop(endpoint);
    }
  }

  void _adopt(_Endpoint endpoint) {
    endpoint.timer?.cancel();
    final peerId = endpoint.session!.peerId;
    final existing = _peers[peerId];
    if (existing != null && existing != endpoint) {
      // Two links to the same person: keep the one the lower id opened.
      final keepNew = endpoint.initiator == (identity.myId!.compareTo(peerId) < 0);
      if (!keepNew) {
        _drop(endpoint);
        return;
      }
      _drop(existing, notify: false);
    }
    _peers[peerId] = endpoint;
    debugPrint('[Nearby] connected to $peerId');
    notifyListeners();
    onPeerConnected?.call(peerId);
  }

  void _gone(String endpointId) {
    _fallbacks.remove(endpointId)?.cancel();
    final endpoint = _endpoints[endpointId];
    if (endpoint != null) _drop(endpoint, disconnect: false);
  }

  void _drop(_Endpoint endpoint, {bool notify = true, bool disconnect = true}) {
    endpoint.timer?.cancel();
    if (_endpoints[endpoint.id] == endpoint) _endpoints.remove(endpoint.id);
    if (disconnect) _transport.disconnect(endpoint.id).catchError((Object _) {});
    final peerId = endpoint.session?.peerId;
    if (peerId != null && _peers[peerId] == endpoint) {
      _peers.remove(peerId);
      onPeerLost?.call(peerId);
      if (notify) notifyListeners();
    }
  }

  static Uint8List _wrap(int kind, List<int> body) => Uint8List(body.length + 1)
    ..[0] = kind
    ..setRange(1, body.length + 1, body);

  @override
  void dispose() {
    _stop();
    super.dispose();
  }
}

class _Endpoint {
  _Endpoint(this.id, {required this.claimed, required this.initiator});
  final String id;

  /// The contact its tag points to; the handshake must prove it.
  String? claimed;
  final bool initiator;
  LocalSession? session;
  Timer? timer;
  bool get ready => session?.ready ?? false;
}

class _Events implements NearbyEvents {
  _Events(this.mode);
  final NearbyMode mode;

  @override
  void onFound(String endpointId, String name) => mode._found(endpointId, name);
  @override
  void onLost(String endpointId) => mode._fallbacks.remove(endpointId)?.cancel();
  @override
  void onInitiated(String endpointId, String name, {required bool incoming}) =>
      mode._initiated(endpointId, name, incoming: incoming);
  @override
  void onConnected(String endpointId) => mode._connected(endpointId);
  @override
  void onDisconnected(String endpointId) => mode._gone(endpointId);
  @override
  void onBytes(String endpointId, Uint8List bytes) => mode._bytes(endpointId, bytes);
}

/// Google Nearby Connections (Android, through Play Services).
/// The permissions Nearby Connections needs (offline chat and "Add nearby").
class NearbyPermissions {
  NearbyPermissions._();

  /// What Nearby Connections needs on this Android version: the Bluetooth
  /// permissions (Android 12+), "Nearby devices" (13+), and on every
  /// version location, which Play Services still checks (it refuses to
  /// start with MISSING_PERMISSION_ACCESS_COARSE_LOCATION otherwise).
  /// "Approximate" is enough; PingMe never reads the location.
  static Future<List<Permission>> _needed() async {
    final sdk = (await DeviceInfoPlugin().androidInfo).version.sdkInt;
    return [
      if (sdk >= 31) ...[Permission.bluetoothScan, Permission.bluetoothAdvertise, Permission.bluetoothConnect],
      if (sdk >= 33) Permission.nearbyWifiDevices,
      Permission.locationWhenInUse,
    ];
  }

  /// Already allowed? (Never shows a dialog.)
  static Future<bool> granted() async {
    for (final p in await _needed()) {
      if (!await p.isGranted) return false;
    }
    return true;
  }

  /// Show Android's dialog. False if anything was refused.
  static Future<bool> ask() async {
    final results = await (await _needed()).request();
    return results.values.every((s) => s.isGranted);
  }
}

class PluginNearbyTransport implements NearbyTransport {
  static const _serviceId = 'io.github.optimusstatic0007.pingme.nearby';
  static const _strategy = Strategy.P2P_CLUSTER;
  NearbyEvents? _events;

  Nearby get _nearby => Nearby();

  @override
  Future<bool> permitted() => NearbyPermissions.granted();

  @override
  Future<bool> askPermission() => NearbyPermissions.ask();

  @override
  Future<bool> start(String name, NearbyEvents events) async {
    _events = events;
    void initiated(String id, ConnectionInfo info) =>
        events.onInitiated(id, info.endpointName, incoming: info.isIncomingConnection);
    void result(String id, Status status) {
      if (status == Status.CONNECTED) {
        events.onConnected(id);
      } else {
        events.onDisconnected(id);
      }
    }

    final advertising = await _nearby.startAdvertising(
      name,
      _strategy,
      serviceId: _serviceId,
      onConnectionInitiated: initiated,
      onConnectionResult: result,
      onDisconnected: events.onDisconnected,
    );
    final discovering = await _nearby.startDiscovery(
      name,
      _strategy,
      serviceId: _serviceId,
      onEndpointFound: (id, endpointName, _) => events.onFound(id, endpointName),
      onEndpointLost: (id) {
        if (id != null) events.onLost(id);
      },
    );
    return advertising && discovering;
  }

  @override
  Future<void> stop() async {
    _events = null;
    await _nearby.stopAllEndpoints();
    await _nearby.stopDiscovery();
    await _nearby.stopAdvertising();
  }

  @override
  Future<void> request(String endpointId, String myName) async {
    final events = _events;
    if (events == null) return;
    await _nearby.requestConnection(
      myName,
      endpointId,
      onConnectionInitiated: (id, info) =>
          events.onInitiated(id, info.endpointName, incoming: info.isIncomingConnection),
      onConnectionResult: (id, status) {
        if (status == Status.CONNECTED) {
          events.onConnected(id);
        } else {
          events.onDisconnected(id);
        }
      },
      onDisconnected: events.onDisconnected,
    );
  }

  @override
  Future<void> accept(String endpointId) async {
    final events = _events;
    if (events == null) return;
    await _nearby.acceptConnection(
      endpointId,
      onPayLoadRecieved: (id, payload) {
        final bytes = payload.bytes;
        if (payload.type == PayloadType.BYTES && bytes != null) events.onBytes(id, bytes);
      },
    );
  }

  @override
  Future<void> reject(String endpointId) => _nearby.rejectConnection(endpointId);

  @override
  Future<void> send(String endpointId, Uint8List bytes) => _nearby.sendBytesPayload(endpointId, bytes);

  @override
  Future<void> disconnect(String endpointId) => _nearby.disconnectFromEndpoint(endpointId);
}
