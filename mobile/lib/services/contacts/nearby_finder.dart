import 'package:flutter/foundation.dart';
import 'package:nearby_connections/nearby_connections.dart';

import '../local/nearby_mode.dart';
import 'contact_code.dart';

/// Bluetooth discovery for "Add nearby": phones on that screen show each
/// other's name and username. Nothing connects; tapping a name starts a
/// chat through the server like typing the username would.
abstract class NearbyFinder {
  Future<bool> permitted();
  Future<bool> askPermission();

  /// Announce [me] and report others. False if Bluetooth couldn't start.
  Future<bool> start(NearbyCard me,
      {required void Function(String id, NearbyCard card) found, required void Function(String id) lost});
  Future<void> stop();
}

/// People seen on the Add nearby screen, newest last.
class NearbyPeople extends ChangeNotifier {
  NearbyPeople(this._finder);

  final NearbyFinder _finder;
  final Map<String, NearbyCard> _byEndpoint = {};
  bool _running = false;
  bool needsPermission = false;
  bool failed = false;

  /// One entry per username (a phone can show up twice while reconnecting).
  List<NearbyCard> get people {
    final seen = <String>{};
    return [
      for (final card in _byEndpoint.values)
        if (seen.add(card.username)) card,
    ];
  }

  bool get running => _running;

  Future<void> start(NearbyCard me) async {
    if (_running) return;
    if (!await _finder.permitted()) {
      needsPermission = true;
      notifyListeners();
      return;
    }
    needsPermission = false;
    _running = true;
    failed = !await _finder.start(
      me,
      found: (id, card) {
        if (card.username == me.username) return; // our own other phone
        _byEndpoint[id] = card;
        notifyListeners();
      },
      lost: (id) {
        if (_byEndpoint.remove(id) != null) notifyListeners();
      },
    );
    if (failed) _running = false;
    notifyListeners();
  }

  /// From a tap on "Allow": show Android's dialog, then start.
  Future<void> askPermission(NearbyCard me) async {
    if (await _finder.askPermission()) {
      await start(me);
    } else {
      needsPermission = true;
      notifyListeners();
    }
  }

  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    _byEndpoint.clear();
    await _finder.stop();
  }

  @override
  void dispose() {
    stop();
    super.dispose();
  }
}

class PluginNearbyFinder implements NearbyFinder {
  // Separate from offline chat's service, so the two never see each other.
  static const _serviceId = 'io.github.optimusstatic0007.pingme.add';
  static const _strategy = Strategy.P2P_CLUSTER;

  Nearby get _nearby => Nearby();

  @override
  Future<bool> permitted() => NearbyPermissions.granted();

  @override
  Future<bool> askPermission() => NearbyPermissions.ask();

  @override
  Future<bool> start(
    NearbyCard me, {
    required void Function(String id, NearbyCard card) found,
    required void Function(String id) lost,
  }) async {
    try {
      final name = me.encode();
      final advertising = await _nearby.startAdvertising(
        name,
        _strategy,
        serviceId: _serviceId,
        // Nobody connects on this screen.
        onConnectionInitiated: (id, _) => _nearby.rejectConnection(id),
        onConnectionResult: (_, __) {},
        onDisconnected: (_) {},
      );
      final discovering = await _nearby.startDiscovery(
        name,
        _strategy,
        serviceId: _serviceId,
        onEndpointFound: (id, endpointName, _) {
          final card = NearbyCard.parse(endpointName);
          if (card != null) found(id, card);
        },
        onEndpointLost: (id) {
          if (id != null) lost(id);
        },
      );
      return advertising || discovering;
    } catch (e) {
      debugPrint('[AddNearby] could not start: $e');
      return false;
    }
  }

  @override
  Future<void> stop() async {
    try {
      await _nearby.stopAdvertising();
      await _nearby.stopDiscovery();
    } catch (e) {
      debugPrint('[AddNearby] stop: $e');
    }
  }
}
