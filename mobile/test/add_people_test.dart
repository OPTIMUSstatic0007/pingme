import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/screens/add_nearby_screen.dart';
import 'package:pingme/services/contacts/contact_code.dart';
import 'package:pingme/services/contacts/nearby_finder.dart';
import 'package:pingme/services/identity/identity_crypto.dart';

class FakeFinder implements NearbyFinder {
  bool allowed = true;
  bool askResult = true;
  bool startResult = true;
  int asked = 0;
  NearbyCard? announced;
  bool stopped = false;
  void Function(String id, NearbyCard card)? found;
  void Function(String id)? lost;

  @override
  Future<bool> permitted() async => allowed;

  @override
  Future<bool> askPermission() async {
    asked++;
    return allowed = askResult;
  }

  @override
  Future<bool> start(NearbyCard me,
      {required void Function(String id, NearbyCard card) found, required void Function(String id) lost}) async {
    announced = me;
    this.found = found;
    this.lost = lost;
    return startResult;
  }

  @override
  Future<void> stop() async => stopped = true;
}

void main() {
  group('QR code', () {
    final key = IdentityKeyPair.generate().publicKey;

    test('round trip with the identity key', () {
      final raw = ContactCode(username: 'aditya_07', publicKey: key).encode();
      expect(raw, startsWith('pingme://u/aditya_07?k='));
      expect(raw.split('k=').last, isNot(contains('=')), reason: 'no base64 padding in the link');
      final code = ContactCode.parse(raw)!;
      expect(code.username, 'aditya_07');
      expect(code.publicKey, key);
    });

    test('a code without a key still gives the username', () {
      final code = ContactCode.parse('pingme://u/bob.smith')!;
      expect(code.username, 'bob.smith');
      expect(code.publicKey, isNull);
    });

    test("other QR codes and bad usernames aren't PingMe codes", () {
      for (final raw in [
        'https://example.com/u/bob',
        'WIFI:S:home;P:secret;;',
        'pingme://x/bob',
        'pingme://u/',
        'pingme://u/a',
        'pingme://u/bob/extra',
        'pingme://u/bad name',
        '',
      ]) {
        expect(ContactCode.parse(raw), isNull, reason: raw);
      }
    });

    test('a damaged key is ignored, the username still works', () {
      final short = base64Url.encode(List.filled(10, 1)).replaceAll('=', '');
      final code = ContactCode.parse('pingme://u/bob?k=$short')!;
      expect(code.username, 'bob');
      expect(code.publicKey, isNull);
      expect(ContactCode.parse('pingme://u/bob?k=%%%')!.publicKey, isNull);
    });
  });

  group('nearby card', () {
    test('round trip; long names are shortened', () {
      final card = NearbyCard.parse(const NearbyCard(username: 'bob', name: 'Bob: the builder').encode())!;
      expect((card.username, card.name), ('bob', 'Bob: the builder'));
      final long = NearbyCard.parse(NearbyCard(username: 'bob', name: 'x' * 100).encode())!;
      expect(long.name.length, 40);
    });

    test('names from other apps are ignored', () {
      expect(NearbyCard.parse('Galaxy Buds'), isNull);
      expect(NearbyCard.parse('pm1:no colon'), isNull);
      expect(NearbyCard.parse('pm1:bad name:Bob'), isNull);
    });
  });

  group('people nearby', () {
    const me = NearbyCard(username: 'alice', name: 'Alice');

    test('lists others once, skips yourself, drops people who leave', () async {
      final finder = FakeFinder();
      final people = NearbyPeople(finder);
      await people.start(me);
      expect(finder.announced?.username, 'alice');

      finder.found!('e1', const NearbyCard(username: 'bob', name: 'Bob'));
      finder.found!('e2', const NearbyCard(username: 'bob', name: 'Bob')); // same phone, new endpoint
      finder.found!('e3', const NearbyCard(username: 'alice', name: 'Alice')); // your other phone
      finder.found!('e4', const NearbyCard(username: 'carol', name: 'Carol'));
      expect(people.people.map((p) => p.username), ['bob', 'carol']);

      finder.lost!('e4');
      expect(people.people.map((p) => p.username), ['bob']);

      await people.stop();
      expect(finder.stopped, isTrue);
      expect(people.people, isEmpty);
    });

    test('asks for permission only from the button', () async {
      final finder = FakeFinder()..allowed = false;
      final people = NearbyPeople(finder);
      await people.start(me);
      expect(people.needsPermission, isTrue);
      expect(finder.asked, 0);
      expect(finder.announced, isNull);

      await people.askPermission(me);
      expect(finder.asked, 1);
      expect(people.running, isTrue);
    });
  });

  testWidgets('Add nearby: tap a person to pick them, leaving stops Bluetooth', (tester) async {
    final finder = FakeFinder();
    String? picked;
    await tester.pumpWidget(MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () async {
            picked = await Navigator.of(context).push<String>(MaterialPageRoute(
              builder: (_) => AddNearbyScreen(me: const NearbyCard(username: 'alice', name: 'Alice'), finder: finder),
            ));
          },
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.textContaining('Nobody yet'), findsOneWidget);

    finder.found!('e1', const NearbyCard(username: 'bob', name: 'Bob'));
    await tester.pump();
    expect(find.text('@bob'), findsOneWidget);

    await tester.tap(find.text('Bob'));
    await tester.pumpAndSettle();
    expect(picked, 'bob');
    expect(finder.stopped, isTrue);
  });
}
