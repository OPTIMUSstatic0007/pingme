import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';

import 'package:pingme/screens/edit_profile_screen.dart';
import 'package:pingme/screens/profile_screen.dart';
import 'package:pingme/services/auth/auth_service.dart';
import 'package:pingme/services/call/call_controller.dart';
import 'package:pingme/services/chat/chat_models.dart';
import 'package:pingme/ui/avatar_images.dart';
import 'package:pingme/ui/people.dart';
import 'package:pingme/ui/widgets.dart';

/// Signed in, no network: records profile changes.
class ProfileAuth extends AuthService {
  ProfileAuth(this._me);
  PingMeUser _me;
  final updates = <Map<String, String?>>[];
  Uint8List? uploaded;
  String? failWith;

  @override
  PingMeUser? get user => _me;
  @override
  bool get isSignedIn => true;

  @override
  Future<void> updateProfile({String? displayName, String? about, String? username}) async {
    if (failWith != null) throw AuthFailure(failWith!);
    updates.add({'display_name': displayName, 'about': about, 'username': username});
    _me = PingMeUser(
      id: _me.id,
      username: username ?? _me.username,
      displayName: displayName ?? _me.displayName,
      about: about ?? _me.about,
      avatarUrl: _me.avatarUrl,
    );
    notifyListeners();
  }

  @override
  Future<void> setAvatar(Uint8List photo) async {
    uploaded = photo;
    _me = PingMeUser(id: _me.id, username: _me.username, avatarUrl: '/users/${_me.id}/avatar?v=1');
    notifyListeners();
  }
}

void main() {
  final me = PingMeUser(id: 'me', username: 'aditya', displayName: 'Aditya', about: 'Available');

  test('profile fields survive the chat cache', () {
    final chat = ConversationSummary(
      id: 'c1',
      otherUser: PingMeUser(id: 'b', username: 'bob', about: 'At work', avatarUrl: '/users/b/avatar?v=5'),
      updatedAt: DateTime(2026, 12, 3),
    );
    final back = ConversationSummary.fromCache(chat.toJson());
    expect(back.otherUser!.about, 'At work');
    expect(back.otherUser!.avatarUrl, '/users/b/avatar?v=5');
  });

  test('people directory updates when a photo changes', () {
    final people = People.instance..clear();
    var notified = 0;
    void count() => notified++;
    people.addListener(count);
    addTearDown(() => people.removeListener(count));

    people.addAll([PingMeUser(id: 'b', username: 'bob')]);
    people.addAll([PingMeUser(id: 'b', username: 'bob')]); // same: no change
    people.addAll([PingMeUser(id: 'b', username: 'bob', avatarUrl: '/users/b/avatar?v=2')]);
    expect(notified, 2);
    expect(people.byId('b')?.avatarUrl, '/users/b/avatar?v=2');
  });

  testWidgets('an avatar shows the downloaded photo, fetched once', (tester) async {
    var fetched = 0;
    AvatarImages.instance.fetch = (path) async {
      fetched++;
      return Uint8List.fromList(List.filled(16, 1));
    };
    addTearDown(() => AvatarImages.instance.fetch = null);
    await tester.pumpWidget(const MaterialApp(
      home: Column(children: [
        Avatar(name: 'Bob', imageUrl: '/users/b/avatar?v=9'),
        Avatar(name: 'Bob', imageUrl: '/users/b/avatar?v=9'),
      ]),
    ));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pump();
    expect(find.byType(Image), findsNWidgets(2));
    expect(fetched, 1, reason: 'one download shared by both avatars');
  });

  testWidgets('edit profile sends only what changed', (tester) async {
    final auth = ProfileAuth(me);
    await tester.pumpWidget(MaterialApp(home: EditProfileScreen(auth: auth)));

    await tester.tap(find.text('At work')); // about suggestion chip
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(auth.updates, [
      {'display_name': null, 'about': 'At work', 'username': null},
    ]);
  });

  testWidgets('edit profile checks the username before saving', (tester) async {
    final auth = ProfileAuth(me);
    await tester.pumpWidget(MaterialApp(home: EditProfileScreen(auth: auth)));

    await tester.enterText(find.byType(TextField).last, 'no spaces allowed');
    await tester.tap(find.text('Save'));
    await tester.pump();
    expect(find.text('3 to 50 letters, numbers, _ or .'), findsOneWidget);
    expect(auth.updates, isEmpty);
  });

  testWidgets('a taken username is shown under the field', (tester) async {
    final auth = ProfileAuth(me)..failWith = 'Username already taken';
    await tester.pumpWidget(MaterialApp(home: EditProfileScreen(auth: auth)));

    await tester.enterText(find.byType(TextField).last, 'bob');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Username already taken'), findsOneWidget);
  });

  testWidgets('choosing a photo uploads it', (tester) async {
    final auth = ProfileAuth(me);
    final photo = Uint8List.fromList([0xff, 0xd8, 0xff, 0xe0]);
    ImageSource? asked;
    await tester.pumpWidget(MaterialApp(
      home: EditProfileScreen(
        auth: auth,
        pickImage: (source) async {
          asked = source;
          return photo;
        },
      ),
    ));

    await tester.tap(find.text('Change photo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Choose from gallery'));
    await tester.pumpAndSettle();

    expect(asked, ImageSource.gallery);
    expect(auth.uploaded, photo);
    expect(auth.user!.avatarUrl, isNotNull);
  });

  testWidgets("someone's profile shows their status and starts calls", (tester) async {
    final sent = <(String, String, Map<String, dynamic>)>[];
    final calls = CallController(
      send: (to, type, payload) async => sent.add((to, type, payload)),
      createMedia: () => throw UnimplementedError(),
      iceConfiguration: () async => null,
    );
    addTearDown(calls.dispose);
    final bob = PingMeUser(id: 'bob-id', username: 'bob', displayName: 'Bob', about: 'Sleeping 😴');

    await tester.pumpWidget(MaterialApp(home: ProfileScreen(user: bob, calls: calls)));
    expect(find.text('Bob'), findsOneWidget);
    expect(find.text('@bob'), findsOneWidget);
    expect(find.text('Sleeping 😴'), findsOneWidget);
    expect(find.text('Message'), findsNothing, reason: 'no chat callback given');

    await tester.tap(find.text('Call'));
    await tester.pump();
    expect(calls.peer?.id, 'bob-id');
    await tester.pump(const Duration(seconds: 3)); // let the "call ended" screen time out
  });
}
