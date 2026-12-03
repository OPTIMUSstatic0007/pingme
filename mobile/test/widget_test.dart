import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/core/app_config.dart';
import 'package:pingme/main.dart';
import 'package:pingme/screens/login_screen.dart';
import 'package:pingme/services/auth/auth_service.dart';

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

Widget _app(Widget home) => MaterialApp(home: home);

void main() {
  testWidgets('signed out: shows Continue with Google', (tester) async {
    await tester.pumpWidget(_app(AuthGate(auth: FakeAuth())));
    await tester.pumpAndSettle();

    expect(find.byType(LoginScreen), findsOneWidget);
    expect(find.text('Continue with Google'), findsOneWidget);
    // Debug test builds also show the developer email login.
    expect(find.text('Log in with email'), findsOneWidget);
  });

  testWidgets('signed in: shows the call screen with your username', (tester) async {
    final me = PingMeUser(id: '00000000-0000-0000-0000-000000000001', username: 'aditya');
    await tester.pumpWidget(_app(AuthGate(auth: FakeAuth(signedInAs: me))));
    await tester.pumpAndSettle();

    expect(find.text('@aditya'), findsOneWidget);
    expect(find.text('Initialize'), findsOneWidget);
    expect(find.text('Username to call'), findsOneWidget);
  });

  test('server URLs default to the emulator host', () {
    expect(AppConfig.signalingServerUrl, 'ws://10.0.2.2:8000');
    expect(AppConfig.apiBaseUrl, 'http://10.0.2.2:8000');
    expect(AppConfig.googleServerClientId, endsWith('.apps.googleusercontent.com'));
  });
}
