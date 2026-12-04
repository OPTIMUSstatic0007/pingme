import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Keeps the PingMe access + refresh tokens in Android Keystore-backed
/// storage (never in plain shared preferences).
class TokenStorage {
  TokenStorage({FlutterSecureStorage? storage})
      : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  static const _accessKey = 'pingme_access_token';
  static const _refreshKey = 'pingme_refresh_token';
  static const _userKey = 'pingme_user';

  Future<void> save({required String access, required String refresh}) async {
    await _storage.write(key: _accessKey, value: access);
    await _storage.write(key: _refreshKey, value: refresh);
  }

  Future<String?> get accessToken => _storage.read(key: _accessKey);
  Future<String?> get refreshToken => _storage.read(key: _refreshKey);

  /// The signed-in profile as JSON, so the app can open offline.
  Future<void> saveUser(String json) => _storage.write(key: _userKey, value: json);
  Future<String?> get user => _storage.read(key: _userKey);

  Future<void> clear() async {
    await _storage.delete(key: _userKey);
    await _storage.delete(key: _accessKey);
    await _storage.delete(key: _refreshKey);
  }
}
