import 'package:pingme/services/auth/auth_service.dart';
import 'package:pingme/services/realtime/realtime_service.dart';

/// AuthService that never touches the network or secure storage.
class FakeAuth extends AuthService {
  FakeAuth({PingMeUser? signedInAs}) : _fakeUser = signedInAs;
  final PingMeUser? _fakeUser;

  @override
  PingMeUser? get user => _fakeUser;
  @override
  bool get isSignedIn => _fakeUser != null;
  @override
  Future<bool> restoreSession() async => isSignedIn;
}

/// Realtime connection that stays offline (no sockets, no timers).
class OfflineRealtime extends RealtimeService {
  OfflineRealtime(AuthService auth) : super(auth: auth);
  @override
  void start() {}
  @override
  Future<void> stop() async {}
  @override
  bool sendFrame(Map<String, dynamic> frame) => false;
}
