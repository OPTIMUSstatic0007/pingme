import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show Uint8List;
import 'package:google_sign_in/google_sign_in.dart';

import '../../core/app_config.dart';
import '../api/api_client.dart';
import 'token_storage.dart';

/// The signed-in PingMe account.
class PingMeUser {
  PingMeUser({
    required this.id,
    required this.username,
    this.displayName,
    this.about,
    this.avatarUrl,
    this.readReceipts,
    this.photoVisibility,
    this.notifyMessages,
    this.showLastSeen,
    this.identityKey,
  });

  factory PingMeUser.fromJson(Map<String, dynamic> json) => PingMeUser(
        id: json['id'] as String,
        username: json['username'] as String,
        displayName: json['display_name'] as String?,
        about: json['about'] as String?,
        avatarUrl: json['avatar_url'] as String?,
        readReceipts: json['read_receipts'] as bool?,
        photoVisibility: json['photo_visibility'] as String?,
        notifyMessages: json['notify_messages'] as bool?,
        showLastSeen: json['show_last_seen'] as bool?,
        identityKey: json['identity_key'] as String?,
      );

  final String id;
  final String username;
  final String? displayName;

  /// Short status line ("Available").
  final String? about;

  /// Server path of the profile photo (changes when the photo does), or null.
  final String? avatarUrl;

  /// Your own settings (null for other people).
  final bool? readReceipts;
  final String? photoVisibility; // "everyone" or "nobody"
  final bool? notifyMessages;
  final bool? showLastSeen;

  /// Public identity key (base64), or null if their app hasn't made one yet.
  final String? identityKey;

  /// What to show as the person's name.
  String get name => displayName ?? username;

  Map<String, dynamic> toJson() => {
        'id': id,
        'username': username,
        'display_name': displayName,
        'about': about,
        'avatar_url': avatarUrl,
        if (readReceipts != null) 'read_receipts': readReceipts,
        if (photoVisibility != null) 'photo_visibility': photoVisibility,
        if (notifyMessages != null) 'notify_messages': notifyMessages,
        if (showLastSeen != null) 'show_last_seen': showLastSeen,
        if (identityKey != null) 'identity_key': identityKey,
      };
}

/// Sign-in result shown to the user when something goes wrong.
class AuthFailure implements Exception {
  AuthFailure(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Google sign-in, session restore, token refresh and logout.
class AuthService extends ChangeNotifier {
  AuthService({ApiClient? api, TokenStorage? storage})
      : _api = api ?? ApiClient(),
        _storage = storage ?? TokenStorage();

  final ApiClient _api;
  final TokenStorage _storage;
  bool _googleReady = false;

  PingMeUser? _user;
  PingMeUser? get user => _user;
  bool get isSignedIn => _user != null;

  /// Try the saved tokens; returns true if a session was restored.
  Future<bool> restoreSession() async {
    try {
      if (await _storage.refreshToken == null) return false;
      await _loadMe();
      return true;
    } on AuthFailure {
      return false;
    } on ApiException {
      await _storage.clear();
      return false;
    } catch (_) {
      // Server unreachable (offline): open with the saved profile and let
      // the connection catch up later. A revoked session still signs out
      // as soon as the server can say so.
      return _restoreOffline();
    }
  }

  Future<bool> _restoreOffline() async {
    try {
      final saved = await _storage.user;
      if (saved == null) return false;
      _user = PingMeUser.fromJson(jsonDecode(saved) as Map<String, dynamic>);
      notifyListeners();
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> signInWithGoogle() async {
    final google = GoogleSignIn.instance;
    if (!_googleReady) {
      await google.initialize(serverClientId: AppConfig.googleServerClientId);
      _googleReady = true;
    }

    final String? idToken;
    try {
      final account = await google.authenticate();
      idToken = account.authentication.idToken;
    } on GoogleSignInException catch (e) {
      if (e.code == GoogleSignInExceptionCode.canceled) {
        throw AuthFailure('Sign-in cancelled');
      }
      throw AuthFailure('Google sign-in failed: ${e.description ?? e.code.name}');
    }
    if (idToken == null) throw AuthFailure('Google did not return an ID token');

    final tokens = await _call(() => _api.post('/auth/google', body: {'id_token': idToken}));
    await _storeTokens(tokens as Map<String, dynamic>);
    await _loadMe();
  }

  /// Email + password login. Shown only in debug builds, for testing on
  /// emulators without a Google account.
  Future<void> signInWithPassword(String email, String password) async {
    final tokens = await _call(
      () => _api.post('/auth/login', body: {'email': email, 'password': password}),
    );
    await _storeTokens(tokens as Map<String, dynamic>);
    await _loadMe();
  }

  /// A usable access token, refreshing it once if the server says it expired.
  Future<String> validAccessToken() async {
    final access = await _storage.accessToken;
    if (access != null) {
      try {
        await _api.get('/users/me', token: access);
        return access;
      } on ApiException catch (e) {
        if (e.statusCode != 401) rethrow;
      }
    }
    return _refresh();
  }

  /// GET with the signed-in user's token (refreshes once on 401).
  Future<dynamic> authorizedGet(String path, {Map<String, String>? query}) async {
    try {
      return await _api.get(path, token: await _storage.accessToken, query: query);
    } on ApiException catch (e) {
      if (e.statusCode != 401) rethrow;
      return _api.get(path, token: await _refresh(), query: query);
    }
  }

  /// POST with the signed-in user's token (refreshes once on 401).
  Future<dynamic> authorizedPost(String path, {Object? body}) =>
      _authorized((token) => _api.post(path, body: body, token: token));

  /// Raw bytes (e.g. a profile photo), with the signed-in user's token.
  Future<Uint8List> authorizedBytes(String path, {Duration timeout = const Duration(seconds: 20)}) =>
      _authorized((token) => _api.getBytes(path, token: token, timeout: timeout));

  /// Upload raw bytes (a photo or PDF), with the signed-in user's token.
  Future<dynamic> authorizedPostBytes(String path, Uint8List bytes, {Map<String, String>? query}) =>
      _authorized((token) => _api.postBytes(path, bytes, token: token, query: query));

  Future<T> _authorized<T>(Future<T> Function(String? token) request) async {
    try {
      return await request(await _storage.accessToken);
    } on ApiException catch (e) {
      if (e.statusCode != 401) rethrow;
      return request(await _refresh());
    }
  }

  // --- your profile ---------------------------------------------------------

  /// Change name, about line or username. Only the given fields change;
  /// an empty about clears it.
  Future<void> updateProfile({String? displayName, String? about, String? username}) async {
    final body = {
      if (displayName != null) 'display_name': displayName,
      if (about != null) 'about': about,
      if (username != null) 'username': username,
    };
    if (body.isEmpty) return;
    final me = await _call(() => _authorized((t) => _api.patch('/users/me', body: body, token: t)));
    await _setUser(PingMeUser.fromJson(me as Map<String, dynamic>));
  }

  /// Change privacy and notification settings (only the given ones).
  Future<void> updateSettings({
    bool? readReceipts,
    String? photoVisibility,
    bool? notifyMessages,
    bool? showLastSeen,
  }) async {
    final body = {
      if (showLastSeen != null) 'show_last_seen': showLastSeen,
      if (readReceipts != null) 'read_receipts': readReceipts,
      if (photoVisibility != null) 'photo_visibility': photoVisibility,
      if (notifyMessages != null) 'notify_messages': notifyMessages,
    };
    if (body.isEmpty) return;
    final me = await _call(() => _authorized((t) => _api.patch('/users/me', body: body, token: t)));
    await _setUser(PingMeUser.fromJson(me as Map<String, dynamic>));
  }

  /// Publish this phone's public identity key.
  Future<void> publishIdentityKey(String publicKey) async {
    final me = await _call(
      () => _authorized((t) => _api.put('/users/me/identity-key', body: {'public_key': publicKey}, token: t)),
    );
    await _setUser(PingMeUser.fromJson(me as Map<String, dynamic>));
  }

  /// End every session on every phone (the caller then signs out here).
  Future<void> signOutEverywhere() =>
      _call(() => _authorized((t) => _api.post('/auth/logout-all', token: t)));

  /// Delete the account and all its data on the server. Cannot be undone.
  Future<void> deleteAccount(String confirmUsername) => _call(
        () => _authorized(
          (t) => _api.delete('/users/me', token: t, body: {'confirm_username': confirmUsername}),
        ),
      );

  /// DELETE with the signed-in user's token (refreshes once on 401).
  Future<dynamic> authorizedDelete(String path) => _authorized((t) => _api.delete(path, token: t));

  /// PUT with the signed-in user's token (refreshes once on 401).
  Future<dynamic> authorizedPut(String path, {Object? body}) =>
      _authorized((t) => _api.put(path, token: t, body: body));

  /// PATCH with the signed-in user's token (refreshes once on 401).
  Future<dynamic> authorizedPatch(String path, {Object? body}) =>
      _authorized((t) => _api.patch(path, token: t, body: body));

  /// Upload a new profile photo (JPEG/PNG bytes).
  Future<void> setAvatar(Uint8List photo) async {
    final me = await _call(() => _authorized((t) => _api.putBytes('/users/me/avatar', photo, token: t)));
    await _setUser(PingMeUser.fromJson(me as Map<String, dynamic>));
  }

  Future<void> removeAvatar() async {
    final me = await _call(() => _authorized((t) => _api.delete('/users/me/avatar', token: t)));
    await _setUser(PingMeUser.fromJson(me as Map<String, dynamic>));
  }

  Future<void> _setUser(PingMeUser user) async {
    _user = user;
    await _storage.saveUser(jsonEncode(user.toJson()));
    notifyListeners();
  }

  /// Turn a username into the user's ID (for calling them).
  Future<PingMeUser> lookupUser(String username) async {
    final json = await _call(() => authorizedGet('/users/lookup', query: {'username': username}));
    return PingMeUser.fromJson(json as Map<String, dynamic>);
  }

  Future<void> signOut({String? deviceToken}) async {
    final refresh = await _storage.refreshToken;
    if (refresh != null) {
      try {
        await _api.post('/auth/logout', body: {
          'refresh_token': refresh,
          // Stop pushes for this account on this phone.
          if (deviceToken != null) 'device_token': deviceToken,
        });
      } catch (_) {
        // Offline: still sign out locally.
      }
    }
    await _storage.clear();
    if (_googleReady) await GoogleSignIn.instance.signOut();
    _user = null;
    notifyListeners();
  }

  Future<String> _refresh() async {
    final refresh = await _storage.refreshToken;
    if (refresh == null) throw AuthFailure('Signed out');
    try {
      final tokens = await _api.post('/auth/refresh', body: {'refresh_token': refresh});
      await _storeTokens(tokens as Map<String, dynamic>);
      return tokens['access_token'] as String;
    } on ApiException {
      await _storage.clear();
      _user = null;
      notifyListeners();
      throw AuthFailure('Session expired. Please sign in again.');
    }
  }

  Future<void> _storeTokens(Map<String, dynamic> tokens) => _storage.save(
        access: tokens['access_token'] as String,
        refresh: tokens['refresh_token'] as String,
      );

  Future<void> _loadMe() async {
    final me = await authorizedGet('/users/me') as Map<String, dynamic>;
    await _setUser(PingMeUser.fromJson(me));
  }

  /// Turn API and network errors into a message for the user.
  Future<dynamic> _call(Future<dynamic> Function() request) async {
    try {
      return await request();
    } on ApiException catch (e) {
      throw AuthFailure(e.message);
    } on AuthFailure {
      rethrow;
    } catch (e) {
      throw AuthFailure('Cannot reach the PingMe server (${AppConfig.apiBaseUrl})');
    }
  }
}
