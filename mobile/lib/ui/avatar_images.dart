import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import '../services/auth/auth_service.dart';

/// Loads profile photos with the signed-in user's token and keeps them in
/// memory and on the phone, so avatars show instantly and offline.
///
/// Photo URLs change whenever a photo changes (?v=...), so a cached file
/// never goes stale.
class AvatarImages {
  AvatarImages._();
  static final instance = AvatarImages._();

  /// Set when someone signs in (AuthService.authorizedBytes); null in tests.
  Future<Uint8List> Function(String path)? fetch;

  final _memory = <String, Uint8List>{};
  final _pending = <String, Future<Uint8List?>>{};
  Directory? _dir;

  Uint8List? cached(String url) => _memory[url];

  /// Your own new photo: show it straight away without downloading it.
  void put(String url, Uint8List bytes) {
    _memory[url] = bytes;
    _write(url, bytes);
  }

  Future<Uint8List?> load(String url) {
    final hit = _memory[url];
    if (hit != null) return SynchronousFuture(hit);
    // Block body on purpose: returning the removed future from whenComplete
    // would make this future wait for itself.
    return _pending[url] ??= _load(url).whenComplete(() {
      _pending.remove(url);
    });
  }

  /// Forget everything (sign-out).
  Future<void> clear() async {
    _memory.clear();
    try {
      final dir = await _folder();
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  Future<Uint8List?> _load(String url) async {
    try {
      final file = File('${(await _folder()).path}/${_fileName(url)}');
      if (await file.exists()) {
        return _memory[url] = await file.readAsBytes();
      }
    } catch (_) {
      // No disk cache (tests, odd platforms): fall through to the network.
    }
    final fetch = this.fetch;
    if (fetch == null) return null;
    try {
      final bytes = await fetch(url);
      _memory[url] = bytes;
      _write(url, bytes);
      return bytes;
    } catch (e) {
      debugPrint('[Avatar] could not load $url: $e');
      return null;
    }
  }

  Future<void> _write(String url, Uint8List bytes) async {
    try {
      final dir = await _folder();
      await dir.create(recursive: true);
      await File('${dir.path}/${_fileName(url)}').writeAsBytes(bytes, flush: true);
    } catch (_) {}
  }

  Future<Directory> _folder() async => _dir ??= Directory('${(await getTemporaryDirectory()).path}/avatars');

  static String _fileName(String url) => base64Url.encode(utf8.encode(url)).replaceAll('=', '');

  /// The photo URL for a person, if they have one.
  static String? urlOf(PingMeUser? user) => user?.avatarUrl;
}
