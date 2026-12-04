import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:pingme/screens/widgets/ongoing_call_bar.dart';
import 'package:pingme/services/call/call_controller.dart';
import 'package:pingme/services/call/call_presence.dart';

import 'call_controller_test.dart' show FakeMedia, bob;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Map<String, dynamic> msg(String type, {Map<String, dynamic>? payload}) =>
      {'type': type, 'from': 'bob-id', 'payload': payload ?? <String, dynamic>{}};

  late FakeMedia media;
  late CallController call;
  late List<MethodCall> native;
  const channel = MethodChannel('pingme/call_screen_test');

  setUp(() {
    media = FakeMedia();
    call = CallController(
      send: (to, type, payload) async {},
      createMedia: () => media,
      iceConfiguration: () async => null,
      endedScreenDuration: const Duration(milliseconds: 10),
    );
    native = [];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      native.add(c);
      return null;
    });
  });
  tearDown(() => call.dispose());

  Future<void> connect({bool video = false}) async {
    await call.start(bob, video: video);
    await call.handleMessage(msg('accept'));
    media.onConnected!();
  }

  group('screen mode', () {
    test('voice on the earpiece uses the proximity sensor', () {
      expect(
        screenModeFor(phase: CallPhase.connected, speaker: false, cameraOn: false, remoteVideo: false),
        CallScreenMode.proximity,
      );
      expect(
        screenModeFor(phase: CallPhase.outgoing, speaker: false, cameraOn: false, remoteVideo: false),
        CallScreenMode.proximity,
        reason: 'you hold it to your ear while it rings',
      );
    });

    test('speaker, ringing on this phone and no call: normal screen', () {
      expect(
        screenModeFor(phase: CallPhase.connected, speaker: true, cameraOn: false, remoteVideo: false),
        CallScreenMode.normal,
      );
      expect(
        screenModeFor(phase: CallPhase.incoming, speaker: false, cameraOn: false, remoteVideo: false),
        CallScreenMode.normal,
      );
      expect(
        screenModeFor(phase: CallPhase.ended, speaker: false, cameraOn: false, remoteVideo: false),
        CallScreenMode.normal,
      );
    });

    test('video keeps the screen on', () {
      expect(
        screenModeFor(phase: CallPhase.connected, speaker: true, cameraOn: true, remoteVideo: false),
        CallScreenMode.keepOn,
      );
      expect(
        screenModeFor(phase: CallPhase.connected, speaker: false, cameraOn: false, remoteVideo: true),
        CallScreenMode.keepOn,
      );
    });
  });

  test('the guard turns the sensor on for the call and off when it ends', () async {
    final guard = CallScreenGuard(call, channel: channel);
    addTearDown(guard.dispose);
    await connect();
    expect(guard.mode, CallScreenMode.proximity);
    expect(native.map((c) => '${c.method}:${c.arguments}'), ['proximity:true', 'keepOn:false']);

    await call.toggleSpeaker(); // speaker on: no sensor
    expect(guard.mode, CallScreenMode.normal);

    await call.hangUp();
    expect(guard.mode, CallScreenMode.normal);
    expect(native.last.method, 'keepOn');
  });

  group('return-to-call bar', () {
    late ValueNotifier<bool> open;
    setUp(() => open = ValueNotifier(false));

    Widget app() => MaterialApp(
          home: OngoingCallBar(call: call, screenOpen: open, child: const Scaffold(body: Text('Chats'))),
        );

    testWidgets('hidden with no call, shown while the call screen is closed', (tester) async {
      await tester.pumpWidget(app());
      expect(find.textContaining('Tap to return'), findsNothing);

      await tester.runAsync(connect);
      await tester.pump();
      expect(find.textContaining('bob · 00:00 · Tap to return to call'), findsOneWidget);
      expect(find.text('Chats'), findsOneWidget, reason: 'the app stays usable under the bar');

      open.value = true; // back on the call screen
      await tester.pump();
      expect(find.textContaining('Tap to return'), findsNothing);
    });

    testWidgets('gone when the call ends', (tester) async {
      await tester.pumpWidget(app());
      await tester.runAsync(connect);
      await tester.pump();
      await tester.runAsync(call.hangUp);
      await tester.pump();
      expect(find.textContaining('Tap to return'), findsNothing);
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await tester.pump();
    });
  });
}
