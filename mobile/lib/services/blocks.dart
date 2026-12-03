import 'package:flutter/foundation.dart';

import 'auth/auth_service.dart';

/// People you blocked. Loaded after sign-in; screens listen to it.
class BlockList extends ChangeNotifier {
  BlockList._();
  static final instance = BlockList._();

  AuthService? _auth;
  List<PingMeUser> _users = [];
  List<PingMeUser> get users => List.unmodifiable(_users);

  bool isBlocked(String? userId) => userId != null && _users.any((u) => u.id == userId);

  /// Use this account (null on sign-out clears the list).
  void attach(AuthService? auth) {
    _auth = auth;
    _users = [];
    notifyListeners();
  }

  @visibleForTesting
  void debugSet(List<PingMeUser> users) {
    _users = List.of(users);
    notifyListeners();
  }

  Future<void> load() async {
    final auth = _auth;
    if (auth == null) return;
    try {
      final rows = await auth.authorizedGet('/users/me/blocked') as List<dynamic>;
      _users = [for (final r in rows) PingMeUser.fromJson(r as Map<String, dynamic>)];
      notifyListeners();
    } catch (e) {
      debugPrint('[Blocks] could not load: $e');
    }
  }

  Future<void> block(PingMeUser user) async {
    await _auth!.authorizedPut('/users/${user.id}/block');
    if (!isBlocked(user.id)) _users = [user, ..._users];
    notifyListeners();
  }

  Future<void> unblock(String userId) async {
    await _auth!.authorizedDelete('/users/$userId/block');
    _users = _users.where((u) => u.id != userId).toList();
    notifyListeners();
  }
}
