import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' show MediaStream;

import 'package:pingme/core/call_settings.dart';

import 'package:pingme/services/call/call_controller.dart';
import 'package:pingme/services/call/call_media.dart';

class FakeMedia implements CallMedia {
  final calls = <String>[];
  Map<String, dynamic>? preparedWith;

  @override
  void Function(Map<String, dynamic> candidate)? onLocalCandidate;
  @override
  void Function()? onConnected;
  @override
  void Function()? onFailed;
  @override
  void Function()? onRemoteStream;

  bool camera = false;
  bool cameraAllowed = true;
  bool speakerOn = false;
  VideoQuality? cameraQuality;
  bool front = true;

  @override
  Future<void> prepare(Map<String, dynamic>? ice) async {
    preparedWith = ice;
    calls.add('prepare');
  }

  @override
  Future<Map<String, dynamic>> createOffer() async => {'type': 'offer', 'sdp': 'o'};
  @override
  Future<Map<String, dynamic>> createAnswer() async => {'type': 'answer', 'sdp': 'a'};
  @override
  Future<void> setRemoteDescription(Map<String, dynamic> d) async => calls.add('remote:${d['type']}');
  @override
  Future<void> addRemoteCandidate(Map<String, dynamic> c) async => calls.add('ice');
  @override
  bool toggleMute() => true;
  @override
  Future<bool> toggleSpeaker() async => true;
  @override
  Future<void> setSpeaker(bool on) async => speakerOn = on;
  @override
  Future<bool> setCamera(bool on, VideoQuality quality) async {
    cameraQuality = quality;
    camera = on && cameraAllowed;
    calls.add('camera:$camera');
    return camera;
  }

  @override
  Future<bool> switchCamera() async => front = !front;
  @override
  MediaStream? get localVideo => null;
  @override
  MediaStream? get remoteStream => null;

  @override
  Future<void> close() async => calls.add('close');
}

const bob = CallPeer(id: 'bob-id', name: 'bob');

void main() {
  late List<(String, String, Map<String, dynamic>)> sent;
  late FakeMedia media;
  late CallController call;
  late int uiClosed;

  setUp(() {
    sent = [];
    media = FakeMedia();
    uiClosed = 0;
    call = CallController(
      send: (to, type, payload) async => sent.add((to, type, payload)),
      createMedia: () => media,
      iceConfiguration: () async => {'iceServers': [{'urls': ['turn:relay']}]},
      onCallUiShouldClose: () => uiClosed++,
      endedScreenDuration: const Duration(milliseconds: 10),
    );
  });

  tearDown(() => call.dispose());

  List<String> sentTypes() => sent.map((s) => s.$2).toList();

  Map<String, dynamic> msg(String type, {String from = 'bob-id', Map<String, dynamic>? payload}) =>
      {'type': type, 'from': from, 'payload': payload ?? <String, dynamic>{}};

  test('outgoing call: ring, accepted, offer, connected, hang up', () async {
    await call.start(bob);
    expect(call.phase, CallPhase.outgoing);
    expect(media.preparedWith?['iceServers'], isNotEmpty, reason: 'server TURN list used');
    expect(sentTypes(), ['call']);

    await call.handleMessage(msg('accept'));
    expect(call.phase, CallPhase.connecting);
    expect(sentTypes(), ['call', 'offer']);

    await call.handleMessage(msg('answer', payload: {'type': 'answer', 'sdp': 'a'}));
    await call.handleMessage(msg('ice-candidate', payload: {'candidate': 'c'}));
    media.onConnected!();
    expect(call.phase, CallPhase.connected);

    await call.hangUp();
    expect(sentTypes().last, 'hangup');
    expect(call.phase, CallPhase.ended);
    expect(call.endReason, startsWith('Call ended'));
    expect(media.calls, contains('close'), reason: 'mic released');

    await Future<void>.delayed(const Duration(milliseconds: 30));
    expect(call.phase, CallPhase.idle);
  });

  test('incoming call shows the caller name, accept answers the offer', () async {
    await call.handleMessage(msg('call', payload: {'call_id': 'c1', 'caller_name': 'bob'}));
    expect(call.phase, CallPhase.incoming);
    expect(call.peer?.name, 'bob');
    expect(media.calls, isEmpty, reason: 'no mic until answered');

    await call.accept();
    expect(call.phase, CallPhase.connecting);
    expect(media.calls, ['prepare']);
    expect(sentTypes(), ['accept']);

    await call.handleMessage(msg('offer', payload: {'type': 'offer', 'sdp': 'o'}));
    expect(sentTypes(), ['accept', 'answer']);
  });

  test('server reasons become readable endings', () async {
    final cases = {
      'busy': 'Busy on another call',
      'unavailable': 'Not reachable right now',
      'no-answer': 'No answer',
      'declined': 'Declined',
    };
    for (final entry in cases.entries) {
      await call.start(bob);
      await call.handleMessage(msg('reject', payload: {'reason': entry.key}));
      expect(call.endReason, entry.value);
      await Future<void>.delayed(const Duration(milliseconds: 30));
    }
  });

  test('caller giving up while it rings: missed call, lock-screen UI closed', () async {
    await call.handleMessage(msg('call', payload: {'call_id': 'c1', 'caller_name': 'bob'}));
    await call.handleMessage(msg('cancel', payload: {'reason': 'no-answer'}));
    expect(call.endReason, 'Missed call');
    expect(uiClosed, 1);
  });

  test('accepted on the lock screen: answers as soon as the call arrives', () async {
    call.expectAcceptedCall('c9');
    await call.handleMessage(msg('call', payload: {'call_id': 'c9', 'caller_name': 'bob'}));
    expect(call.phase, CallPhase.connecting);
    expect(sentTypes(), ['accept']);
  });

  test('messages from someone else are ignored during a call', () async {
    await call.start(bob);
    await call.handleMessage(msg('accept', from: 'mallory'));
    await call.handleMessage(msg('hangup', from: 'mallory'));
    expect(call.phase, CallPhase.outgoing);
  });

  test('a second incoming call is ignored while busy, accepted once free', () async {
    await call.start(bob);
    await call.handleMessage(msg('call', from: 'carol', payload: {'call_id': 'x', 'caller_name': 'carol'}));
    expect(call.peer?.id, 'bob-id');

    await call.hangUp();
    // During the short "Call ended" screen a new call still comes through.
    await call.handleMessage(msg('call', from: 'carol', payload: {'call_id': 'y', 'caller_name': 'carol'}));
    expect(call.phase, CallPhase.incoming);
    expect(call.peer?.name, 'carol');
  });

  test('connection failure before audio: clear reason, other phone told', () async {
    await call.start(bob);
    await call.handleMessage(msg('accept'));
    media.onFailed!();
    await Future<void>.delayed(Duration.zero);
    expect(call.endReason, contains("Couldn't connect"));
    expect(sentTypes().last, 'hangup');
  });

  test('connection lost during the call', () async {
    await call.start(bob);
    await call.handleMessage(msg('accept'));
    media.onConnected!();
    media.onFailed!();
    await Future<void>.delayed(Duration.zero);
    expect(call.endReason, 'Connection lost');
    expect(sentTypes().last, 'hangup');
  });

  test('stuck on connecting: gives up after the timeout and hangs up', () async {
    final quick = CallController(
      send: (to, type, payload) async => sent.add((to, type, payload)),
      createMedia: () => media,
      iceConfiguration: () async => null,
      endedScreenDuration: const Duration(milliseconds: 10),
      connectTimeout: const Duration(milliseconds: 50),
    );
    addTearDown(quick.dispose);
    await quick.start(bob);
    await quick.handleMessage(msg('accept'));
    expect(quick.phase, CallPhase.connecting);
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(quick.phase, isNot(CallPhase.connecting));
    expect(quick.endReason, contains("Couldn't connect"));
    expect(sentTypes().last, 'hangup');
  });

  test('connected in time: the timeout does nothing', () async {
    final quick = CallController(
      send: (to, type, payload) async => sent.add((to, type, payload)),
      createMedia: () => media,
      iceConfiguration: () async => null,
      connectTimeout: const Duration(milliseconds: 50),
    );
    addTearDown(quick.dispose);
    await quick.start(bob);
    await quick.handleMessage(msg('accept'));
    media.onConnected!();
    await Future<void>.delayed(const Duration(milliseconds: 120));
    expect(quick.phase, CallPhase.connected);
  });

  test('server ICE list is converted to flutter_webrtc format', () {
    final config = iceConfigurationFrom({
      'ice_servers': [
        {'urls': ['stun:a'], 'username': null, 'credential': null},
        {'urls': ['turn:b'], 'username': 'u', 'credential': 'p'},
      ],
    });
    expect(config['iceServers'], [
      {'urls': ['stun:a']},
      {'urls': ['turn:b'], 'username': 'u', 'credential': 'p'},
    ]);
  });

  group('video calls', () {
    test('a video call opens the camera at 720p, rings as video, starts on the speaker', () async {
      await call.start(bob, video: true);
      expect(call.video, isTrue);
      expect(call.cameraOn, isTrue);
      expect(media.cameraQuality, VideoQuality.p720);
      expect(media.speakerOn, isTrue);
      expect(sent.first.$2, 'call');
      expect(sent.first.$3, {'video': true});
    });

    test('an incoming video call is marked as video and opens the camera on accept', () async {
      await call.handleMessage(msg('call', payload: {'call_id': 'c1', 'caller_name': 'bob', 'video': true}));
      expect(call.video, isTrue);
      expect(call.remoteCameraOn, isTrue);
      expect(media.camera, isFalse, reason: 'camera stays off until answered');
      await call.accept();
      expect(media.camera, isTrue);
      expect(sentTypes(), ['accept']);
    });

    test('turning the camera on in a voice call makes it video and tells the other phone', () async {
      await call.start(bob);
      await call.handleMessage(msg('accept'));
      media.onConnected!();
      expect(call.video, isFalse);

      await call.toggleCamera();
      expect(call.video, isTrue);
      expect(call.cameraOn, isTrue);
      expect(sent.last.$2, 'video-state');
      expect(sent.last.$3, {'on': true});

      await call.toggleCamera();
      expect(call.cameraOn, isFalse);
      expect(sent.last.$3, {'on': false});
    });

    test('camera permission refused: stays a voice call', () async {
      media.cameraAllowed = false;
      await call.start(bob);
      await call.handleMessage(msg('accept'));
      await call.toggleCamera();
      expect(call.cameraOn, isFalse);
      expect(call.video, isFalse);
    });

    test("the other person's camera state follows video-state", () async {
      await call.start(bob);
      await call.handleMessage(msg('accept'));
      await call.handleMessage(msg('video-state', payload: {'on': true}));
      expect(call.remoteCameraOn, isTrue);
      expect(call.video, isTrue, reason: 'switches to the video screen');
      await call.handleMessage(msg('video-state', payload: {'on': false}));
      expect(call.remoteCameraOn, isFalse);
    });

    test('the chosen quality is used for the camera', () async {
      final settings = CallSettings.instance;
      await settings.setQuality(VideoQuality.p1080);
      addTearDown(() => settings.setQuality(VideoQuality.p720));
      await call.start(bob, video: true);
      expect(media.cameraQuality, VideoQuality.p1080);
    });

    test('ending the call turns the camera off and resets video', () async {
      await call.start(bob, video: true);
      await call.hangUp();
      expect(call.cameraOn, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(call.video, isFalse, reason: 'reset for the next call');
    });
  });
}
