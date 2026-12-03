import 'package:flutter/foundation.dart';

import '../services/auth/auth_service.dart';

/// Everyone the app knows about (from your chats), by user ID, so screens
/// that only have an ID (calls, call history) can show the right photo.
class People extends ChangeNotifier {
  People._();
  static final instance = People._();

  final _byId = <String, PingMeUser>{};

  PingMeUser? byId(String? id) => id == null ? null : _byId[id];

  void addAll(Iterable<PingMeUser> users) {
    var changed = false;
    for (final user in users) {
      final known = _byId[user.id];
      if (known == null ||
          known.avatarUrl != user.avatarUrl ||
          known.name != user.name ||
          known.about != user.about) {
        _byId[user.id] = user;
        changed = true;
      }
    }
    if (changed) notifyListeners();
  }

  void clear() => _byId.clear();
}
