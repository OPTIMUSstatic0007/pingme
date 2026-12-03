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

  test('signaling URL defaults to the emulator host', () {
    // No --dart-define in tests, so the defaults apply.
    expect(AppConfig.signalingServerUrl, 'ws://10.0.2.2:8000');
    expect(AppConfig.signalingUrl('user1'), 'ws://10.0.2.2:8000/ws/user1');
  });
}
