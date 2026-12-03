import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/core/app_config.dart';
import 'package:pingme/main.dart';

void main() {
  testWidgets('PingMe app starts on the call test screen', (tester) async {
    await tester.pumpWidget(const PingMeApp());

    expect(find.byType(MaterialApp), findsOneWidget);
    expect(find.text('Initialize'), findsOneWidget);
    expect(find.text('Connect'), findsOneWidget);
  });

  test('signaling URL points at /ws/<userId>', () {
    final url = AppConfig.signalingUrl('user1');

    expect(url, startsWith('ws://'));
    expect(url, endsWith('/ws/user1'));
  });
}
