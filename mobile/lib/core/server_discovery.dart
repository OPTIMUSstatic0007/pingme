import 'dart:async';

import 'package:firebase_remote_config/firebase_remote_config.dart';
import 'package:flutter/foundation.dart';

import 'app_config.dart';

/// Finds the public server address that backend/scripts/go_live.py
/// publishes to Firebase Remote Config as `server_url`.
///
/// Builds made with --dart-define=SIGNALING_HOST keep using that host.
class ServerDiscovery {
  ServerDiscovery._();

  static const key = 'server_url';
  static StreamSubscription<RemoteConfigUpdate>? _updates;

  /// Read the address at startup. Uses the last saved value when offline.
  static Future<void> resolve() async {
    if (AppConfig.hostFromBuild) return;
    try {
      final config = FirebaseRemoteConfig.instance;
      await config.setConfigSettings(RemoteConfigSettings(
        fetchTimeout: const Duration(seconds: 8),
        minimumFetchInterval: const Duration(minutes: 1),
      ));
      try {
        await config.fetchAndActivate().timeout(const Duration(seconds: 10));
      } catch (e) {
        await config.activate(); // offline: last fetched value
        debugPrint('[Server] Remote Config fetch failed, using saved value: $e');
      }
      _apply(config.getString(key));
    } catch (e) {
      debugPrint('[Server] Remote Config unavailable: $e');
    }
  }

  /// Call [onChanged] whenever a new address is published (the tunnel was
  /// restarted), so the app reconnects without a restart.
  static void listen(void Function() onChanged) {
    if (AppConfig.hostFromBuild) return;
    try {
      _updates?.cancel();
      _updates = FirebaseRemoteConfig.instance.onConfigUpdated.listen((update) async {
        if (!update.updatedKeys.contains(key)) return;
        await FirebaseRemoteConfig.instance.activate();
        final before = AppConfig.serverUrl;
        _apply(FirebaseRemoteConfig.instance.getString(key));
        if (AppConfig.serverUrl != before) onChanged();
      }, onError: (Object e) => debugPrint('[Server] Remote Config updates: $e'));
    } catch (e) {
      debugPrint('[Server] cannot listen for Remote Config updates: $e');
    }
  }

  static void _apply(String value) {
    if (value.isEmpty) return;
    if (AppConfig.useServerUrl(value)) {
      debugPrint('[Server] using $value');
    } else {
      debugPrint('[Server] ignored invalid server_url: $value');
    }
  }
}
