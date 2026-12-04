import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:bonsoir/bonsoir.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'local_session.dart';

/// What [LocalMode] needs to know about this user and their contacts.
abstract class LocalIdentity {
  String? get myId;

  /// Sign with this phone's identity key; null if the key isn't ready.
  String? signBytes(Uint8List bytes);

  /// The key this phone pinned for [userId]; null if not a contact.
  String? pinnedKeyOf(String userId);

  /// People this phone has pinned keys for (contacts we can talk to).
  Iterable<String> get contactIds;
}

/// A direct link to contacts on the same Wi-Fi, as the chat sees it.
abstract class LocalChannel {
  bool isConnected(String userId);
  bool send(String userId, Map<String, dynamic> frame);
}

/// Several direct links as one: the same Wi-Fi first, then nearby
/// (Bluetooth / Wi-Fi Direct). A contact reachable both ways gets the
/// faster Wi-Fi link.
class LocalLinks implements LocalChannel {
  LocalLinks(this.links);
  final List<LocalChannel> links;

  @override
  bool isConnected(String userId) => links.any((l) => l.isConnected(userId));

  @override
  bool send(String userId, Map<String, dynamic> frame) {
    for (final link in links) {
      if (link.isConnected(userId) && link.send(userId, frame)) return true;
    }
    return false;
  }
}

/// A PingMe phone announced on the local network.
class LocalAnnouncement {
  const LocalAnnouncement({required this.name, required this.tag, required this.host, required this.port});
  final String name;
  final String tag;
  final String host;
  final int port;
}

/// Announces this phone and finds others on the same Wi-Fi or hotspot (mDNS).
abstract class LocalDiscovery {
  Future<void> start({required String name, required int port, required String tag});
  Future<void> stop();
  Stream<LocalAnnouncement> get found;
}

/// Chat without internet: when the server can't be reached, PingMe phones on
/// the same Wi-Fi (or one phone's hotspot) find each other and talk
/// directly, over an encrypted link that only works between contacts.
///
/// Runs only while the app is open and the server is unreachable. Messages
/// sent this way still go to the server once it is back, so nothing is lost
/// and nothing shows twice.
class LocalMode extends ChangeNotifier implements LocalChannel {
  LocalMode({
    required this.identity,
    LocalDiscovery? discovery,
    this.handshakeTimeout = const Duration(seconds: 5),
    this.retryDelay = const Duration(seconds: 10),
    DateTime Function()? clock,
  })  : _discovery = discovery ?? BonsoirLocalDiscovery(),
        _clock = clock ?? DateTime.now;

  /// The signed-in user's instance (null when signed out or in tests).
  static LocalMode? current;

  static const _prefsKey = 'local_mode_enabled';
  static const maxFrameBytes = 256 * 1024;
  static const _maxPeers = 16;

  final LocalIdentity identity;
  final LocalDiscovery _discovery;
  final Duration handshakeTimeout;
  final Duration retryDelay;
  final DateTime Function() _clock;

  /// Called for every frame a contact sends us.
  void Function(String peerId, Map<String, dynamic> frame)? onFrame;

  /// Called when a contact connects (so waiting messages can go to them).
  void Function(String peerId)? onPeerConnected;

  /// Called when a contact's link closes.
  void Function(String peerId)? onPeerLost;

  bool _enabled = true;
  bool _wanted = false;
  bool _running = false;
  HttpServer? _server;
  StreamSubscription<LocalAnnouncement>? _foundSub;
  final Map<String, _Peer> _peers = {};
  final Set<String> _dialing = {};
  final Map<String, DateTime> _lastDial = {};

  /// User setting: find people on the same Wi-Fi when offline.
  bool get enabled => _enabled;
  bool get running => _running;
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
    await _apply();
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

  /// Send a frame to a connected contact. False if not connected.
  @override
  bool send(String userId, Map<String, dynamic> frame) {
    final peer = _peers[userId];
    if (peer == null || !peer.ready) return false;
    try {
      peer.socket.add(peer.session!.seal(frame));
      return true;
    } catch (e) {
      debugPrint('[Local] send to $userId failed: $e');
      _drop(peer);
      return false;
    }
  }

  // --- start / stop -------------------------------------------------------------

  Future<void> _start() async {
    _running = true;
    try {
      final server = await HttpServer.bind(InternetAddress.anyIPv4, 0);
      _server = server;
      server.listen(_onHttpRequest, onError: (Object e) => debugPrint('[Local] server: $e'));
      _foundSub = _discovery.found.listen(_onFound);
      await _discovery.start(
        name: 'pingme-${Random.secure().nextInt(1 << 32).toRadixString(16)}',
        port: server.port,
        tag: localTag(identity.myId!, _clock()),
      );
      debugPrint('[Local] listening on port ${server.port}');
    } catch (e) {
      debugPrint('[Local] could not start: $e');
      await _stop();
    }
    notifyListeners();
  }

  Future<void> _stop() async {
    _running = false;
    await _foundSub?.cancel();
    _foundSub = null;
    try {
      await _discovery.stop();
    } catch (_) {}
    await _server?.close(force: true);
    _server = null;
    for (final peer in List.of(_peers.values)) {
      _drop(peer, notify: false);
    }
    _dialing.clear();
    _lastDial.clear();
    notifyListeners();
  }

  // --- connecting to others ------------------------------------------------------

  /// Which contact (if any) an announcement belongs to. Tags change daily,
  /// so yesterday's is accepted too in case clocks straddle midnight.
  String? _contactFor(String tag) {
    final now = _clock();
    final yesterday = now.subtract(const Duration(days: 1));
    for (final id in identity.contactIds) {
      if (localTag(id, now) == tag || localTag(id, yesterday) == tag) return id;
    }
    return null;
  }

  void _onFound(LocalAnnouncement found) {
    if (!_running) return;
    final peerId = _contactFor(found.tag);
    if (peerId == null || peerId == identity.myId) return;
    if (isConnected(peerId) || _dialing.contains(peerId)) return;
    final last = _lastDial[peerId];
    if (last != null && _clock().difference(last) < retryDelay) return;
    _dial(peerId, found.host, found.port);
  }

  Future<void> _dial(String peerId, String host, int port) async {
    final myId = identity.myId;
    if (myId == null) return;
    _dialing.add(peerId);
    _lastDial[peerId] = _clock();
    try {
      final address = host.contains(':') ? '[$host]' : host;
      final socket = await WebSocket.connect('ws://$address:$port/pingme').timeout(handshakeTimeout);
      if (!_running) {
        await socket.close();
        return;
      }
      final (session, hello) = LocalSession.hello(
        myId: myId,
        peerId: peerId,
        sign: (b) => identity.signBytes(b) ?? (throw const LocalHandshakeError('no key yet')),
      );
      final peer = _Peer(socket, initiator: true)..session = session;
      final welcomed = Completer<void>();
      peer.subscription = socket.listen(
        (data) {
          if (!session.ready) {
            try {
              if (data is! String || data.length > 4096) throw const LocalHandshakeError('bad welcome');
              session.accept((jsonDecode(data) as Map).cast<String, dynamic>(), pinnedKeyOf: identity.pinnedKeyOf);
              welcomed.complete();
              _adopt(peer);
            } catch (e) {
              if (!welcomed.isCompleted) welcomed.completeError(e);
              _drop(peer);
            }
            return;
          }
          _onData(peer, data);
        },
        onDone: () {
          if (!welcomed.isCompleted) welcomed.completeError(const LocalHandshakeError('closed'));
          _drop(peer);
        },
        onError: (Object _) => _drop(peer),
        cancelOnError: true,
      );
      socket.add(jsonEncode(hello));
      await welcomed.future.timeout(handshakeTimeout, onTimeout: () {
        _drop(peer);
        throw const LocalHandshakeError('no welcome');
      });
    } catch (e) {
      debugPrint('[Local] connect to $peerId failed: $e');
    } finally {
      _dialing.remove(peerId);
    }
  }

  // --- others connecting to us ---------------------------------------------------

  Future<void> _onHttpRequest(HttpRequest request) async {
    if (request.uri.path != '/pingme' || !WebSocketTransformer.isUpgradeRequest(request)) {
      request.response.statusCode = HttpStatus.notFound;
      await request.response.close();
      return;
    }
    if (_peers.length >= _maxPeers) {
      request.response.statusCode = HttpStatus.serviceUnavailable;
      await request.response.close();
      return;
    }
    final socket = await WebSocketTransformer.upgrade(request);
    _handshakeIncoming(socket);
  }

  void _handshakeIncoming(WebSocket socket) {
    final myId = identity.myId;
    if (myId == null) {
      socket.close();
      return;
    }
    late final _Peer peer;
    peer = _Peer(socket, initiator: false);
    final timer = Timer(handshakeTimeout, () {
      if (!peer.ready) socket.close(WebSocketStatus.policyViolation);
    });
    peer.subscription = socket.listen(
      (data) {
        if (!peer.ready) {
          timer.cancel();
          try {
            if (data is! String || data.length > 4096) throw const LocalHandshakeError('bad hello');
            final (session, welcome) = LocalSession.welcome(
              myId: myId,
              hello: (jsonDecode(data) as Map).cast<String, dynamic>(),
              pinnedKeyOf: identity.pinnedKeyOf,
              sign: (b) => identity.signBytes(b) ?? (throw const LocalHandshakeError('no key yet')),
            );
            socket.add(jsonEncode(welcome));
            peer.session = session;
            _adopt(peer);
          } catch (e) {
            debugPrint('[Local] refused a connection: $e');
            socket.close(WebSocketStatus.policyViolation);
          }
          return;
        }
        _onData(peer, data);
      },
      onDone: () => _drop(peer),
      onError: (Object _) => _drop(peer),
      cancelOnError: true,
    );
  }

  // --- links ------------------------------------------------------------------------

  void _adopt(_Peer peer) {
    final peerId = peer.session!.peerId;
    if (!_running) {
      // Finished connecting after we stopped (server came back).
      _drop(peer, notify: false);
      return;
    }
    final existing = _peers[peerId];
    if (existing != null && existing != peer) {
      // Both phones dialled at once: keep the link opened by the lower id,
      // so both sides make the same choice.
      final myId = identity.myId!;
      final keepNew = peer.initiator == (myId.compareTo(peerId) < 0);
      if (!keepNew) {
        peer.socket.close();
        return;
      }
      _drop(existing, notify: false);
    }
    _peers[peerId] = peer;
    debugPrint('[Local] connected to $peerId');
    notifyListeners();
    onPeerConnected?.call(peerId);
  }

  void _onData(_Peer peer, dynamic data) {
    try {
      if (data is! List<int> || data.length > maxFrameBytes) throw const LocalFrameError('bad frame');
      final frame = peer.session!.open(Uint8List.fromList(data));
      onFrame?.call(peer.session!.peerId, frame);
    } catch (e) {
      debugPrint('[Local] dropped link: $e');
      _drop(peer);
    }
  }

  void _drop(_Peer peer, {bool notify = true}) {
    peer.subscription?.cancel();
    peer.socket.close();
    final id = peer.session?.peerId;
    if (id != null && _peers[id] == peer) {
      _peers.remove(id);
      onPeerLost?.call(id);
      if (notify) notifyListeners();
    }
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }
}

class _Peer {
  _Peer(this.socket, {required this.initiator});
  final WebSocket socket;
  final bool initiator;
  LocalSession? session;
  StreamSubscription<dynamic>? subscription;
  bool get ready => session?.ready ?? false;
}

/// mDNS (Android NSD) through the bonsoir plugin.
class BonsoirLocalDiscovery implements LocalDiscovery {
  static const type = '_pingme._tcp';
  BonsoirBroadcast? _broadcast;
  BonsoirDiscovery? _discovery;
  StreamSubscription<BonsoirDiscoveryEvent>? _sub;
  final _found = StreamController<LocalAnnouncement>.broadcast();
  String? _myName;

  @override
  Stream<LocalAnnouncement> get found => _found.stream;

  @override
  Future<void> start({required String name, required int port, required String tag}) async {
    _myName = name;
    final broadcast = BonsoirBroadcast(
      service: BonsoirService(name: name, type: type, port: port, attributes: {'v': '1', 'h': tag}),
    );
    _broadcast = broadcast;
    await broadcast.initialize();
    await broadcast.start();

    final discovery = BonsoirDiscovery(type: type);
    _discovery = discovery;
    await discovery.initialize();
    _sub = discovery.eventStream!.listen((event) {
      switch (event) {
        case BonsoirDiscoveryServiceFoundEvent():
          if (event.service.name != _myName) event.service.resolve(discovery.serviceResolver);
        case BonsoirDiscoveryServiceResolvedEvent():
          _announce(event.service);
        case BonsoirDiscoveryServiceUpdatedEvent():
          _announce(event.service);
        default:
      }
    });
    await discovery.start();
  }

  void _announce(BonsoirService s) {
    final host = s.hostAddresses.where((a) => !a.contains(':')).firstOrNull ?? s.hostAddress;
    final tag = s.attributes['h'];
    if (s.name != _myName && host != null && tag != null) {
      _found.add(LocalAnnouncement(name: s.name, tag: tag, host: host, port: s.port));
    }
  }

  @override
  Future<void> stop() async {
    await _sub?.cancel();
    _sub = null;
    await _discovery?.stop();
    _discovery = null;
    await _broadcast?.stop();
    _broadcast = null;
  }
}
