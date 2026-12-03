import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:pingme/services/api/api_client.dart';
import 'package:pingme/services/auth/auth_service.dart';
import 'package:pingme/services/auth/token_storage.dart';

/// TokenStorage kept in memory instead of the Android Keystore.
class MemoryTokenStorage extends TokenStorage {
  final values = <String, String>{};
  @override
  Future<void> save({required String access, required String refresh}) async =>
      values..['a'] = access..['r'] = refresh;
  @override
  Future<String?> get accessToken async => values['a'];
  @override
  Future<String?> get refreshToken async => values['r'];
  @override
  Future<void> saveUser(String json) async => values['u'] = json;
  @override
  Future<String?> get user async => values['u'];
  @override
  Future<void> clear() async => values.clear();
}

void main() {
  late MemoryTokenStorage storage;
  setUp(() => storage = MemoryTokenStorage());

  AuthService authWith(http.Client client) =>
      AuthService(api: ApiClient(client: client, baseUrl: 'http://server'), storage: storage);

  test('online sign-in saves the profile; offline start opens with it', () async {
    await storage.save(access: 'a', refresh: 'r');
    final online = authWith(MockClient((_) async =>
        http.Response('{"id":"me-id","username":"alice","display_name":"Alice"}', 200)));
    expect(await online.restoreSession(), isTrue);
    expect(storage.values['u'], contains('alice'));

    final offline = authWith(MockClient((_) async => throw const SocketException('no network')));
    expect(await offline.restoreSession(), isTrue);
    expect(offline.user?.username, 'alice');
    expect(offline.user?.id, 'me-id');
  });

  test('offline with no saved profile shows the login screen', () async {
    await storage.save(access: 'a', refresh: 'r');
    final offline = authWith(MockClient((_) async => throw const SocketException('no network')));
    expect(await offline.restoreSession(), isFalse);
  });

  test('a session the server rejects is still signed out', () async {
    await storage.save(access: 'a', refresh: 'r');
    await storage.saveUser('{"id":"me-id","username":"alice"}');
    final rejected = authWith(MockClient((_) async => http.Response('{"detail":"Invalid token"}', 401)));
    expect(await rejected.restoreSession(), isFalse);
    expect(storage.values, isEmpty, reason: 'tokens and saved profile are wiped');
  });
}
