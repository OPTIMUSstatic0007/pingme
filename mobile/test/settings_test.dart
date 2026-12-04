import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/screens/profile_screen.dart';
import 'package:pingme/screens/settings_sections.dart';
import 'package:pingme/services/auth/auth_service.dart';
import 'package:pingme/services/blocks.dart';
import 'package:pingme/services/call/call_controller.dart';

/// Signed in, no network: records account actions.
class SettingsAuth extends AuthService {
  SettingsAuth();
  PingMeUser _me = PingMeUser(
    id: 'me',
    username: 'aditya',
    readReceipts: true,
    photoVisibility: 'everyone',
    notifyMessages: true,
  );
  final calls = <String>[];

  @override
  PingMeUser? get user => _me;
  @override
  bool get isSignedIn => true;

  @override
  Future<void> updateSettings({
    bool? readReceipts,
    String? photoVisibility,
    bool? notifyMessages,
    bool? showLastSeen,
  }) async {
    calls.add(showLastSeen != null
        ? 'last_seen:$showLastSeen'
        : 'settings:$readReceipts,$photoVisibility,$notifyMessages');
    _me = PingMeUser(
      id: _me.id,
      username: _me.username,
      readReceipts: readReceipts ?? _me.readReceipts,
      photoVisibility: photoVisibility ?? _me.photoVisibility,
      notifyMessages: notifyMessages ?? _me.notifyMessages,
      showLastSeen: showLastSeen ?? _me.showLastSeen,
    );
    notifyListeners();
  }

  @override
  Future<void> signOutEverywhere() async => calls.add('everywhere');

  @override
  Future<void> deleteAccount(String confirmUsername) async => calls.add('delete:$confirmUsername');
}

Future<void> pumpSettings(WidgetTester tester, SettingsAuth auth, List<String> log) async {
  await tester.pumpWidget(MaterialApp(
    home: Scaffold(
      body: SingleChildScrollView(
        child: SettingsSections(auth: auth, onSignOut: () async => log.add('local sign-out')),
      ),
    ),
  ));
}

void main() {
  tearDown(() => BlockList.instance.debugSet([]));

  testWidgets('switches change the settings on the server', (tester) async {
    final auth = SettingsAuth();
    await pumpSettings(tester, auth, []);

    await tester.tap(find.text('Read receipts'));
    await tester.pump();
    await tester.tap(find.text('Last seen & online'));
    await tester.pump();
    await tester.tap(find.text('Nobody'));
    await tester.pump();
    await tester.tap(find.text('Message notifications'));
    await tester.pump();

    expect(auth.calls, [
      'settings:false,null,null',
      'last_seen:false',
      'settings:null,nobody,null',
      'settings:null,null,false',
    ]);
    expect(auth.user!.readReceipts, isFalse);
    expect(auth.user!.showLastSeen, isFalse);
  });

  testWidgets('sign out on all phones ends every session, then this one', (tester) async {
    final auth = SettingsAuth();
    final log = <String>[];
    await pumpSettings(tester, auth, log);

    await tester.ensureVisible(find.text('Sign out on all phones'));
    await tester.tap(find.text('Sign out on all phones'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign out everywhere'));
    await tester.pumpAndSettle();
    expect(auth.calls, ['everywhere']);
    expect(log, ['local sign-out']);
  });

  testWidgets('delete account needs the username typed exactly', (tester) async {
    final auth = SettingsAuth();
    final log = <String>[];
    await pumpSettings(tester, auth, log);

    await tester.ensureVisible(find.text('Delete account'));
    await tester.tap(find.text('Delete account'));
    await tester.pumpAndSettle();

    final deleteButton = find.widgetWithText(FilledButton, 'Delete forever');
    expect(tester.widget<FilledButton>(deleteButton).onPressed, isNull);
    await tester.enterText(find.byType(TextField), 'adity');
    await tester.pump();
    expect(tester.widget<FilledButton>(deleteButton).onPressed, isNull);

    await tester.enterText(find.byType(TextField), 'aditya');
    await tester.pump();
    await tester.tap(deleteButton);
    await tester.pumpAndSettle();
    expect(auth.calls, ['delete:aditya']);
    expect(log, ['local sign-out']);
  });

  testWidgets('blocked people list shows who you blocked', (tester) async {
    BlockList.instance.debugSet([PingMeUser(id: 'b', username: 'bob', displayName: 'Bob')]);
    await tester.pumpWidget(const MaterialApp(home: BlockedScreen()));
    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('Unblock'), findsOneWidget);

    BlockList.instance.debugSet([]);
    await tester.pump();
    expect(find.text('Nobody blocked'), findsOneWidget);
  });

  testWidgets('profile offers Block, or Unblock when blocked', (tester) async {
    final calls = CallController(
      send: (_, __, ___) async {},
      createMedia: () => throw UnimplementedError(),
      iceConfiguration: () async => null,
    );
    addTearDown(calls.dispose);
    final bob = PingMeUser(id: 'b', username: 'bob', displayName: 'Bob');

    await tester.pumpWidget(MaterialApp(home: ProfileScreen(user: bob, calls: calls)));
    expect(find.text('Block Bob'), findsOneWidget);

    BlockList.instance.debugSet([bob]);
    await tester.pump();
    expect(find.text('Unblock Bob'), findsOneWidget);
  });
}
