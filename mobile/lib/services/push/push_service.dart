import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_callkit_incoming/entities/entities.dart';
import 'package:flutter_callkit_incoming/flutter_callkit_incoming.dart';

import '../auth/auth_service.dart';

StreamSubscription<CallEvent?>? _backgroundCallEvents;

/// Calls the server already ended (cancelled / missed). Closing their
/// ringing screen makes the plugin report a "decline", which must not be
/// sent back to the server as if the user had tapped Decline.
final Set<String> _endedByServer = {};

bool isUserDecline(CallEvent? event) =>
    event is CallEventActionCallDecline && !_endedByServer.contains(event.callKitParams.id);

/// Runs in a background isolate when a push arrives and the app is closed.
@pragma('vm:entry-point')
Future<void> firebaseBackgroundHandler(RemoteMessage message) async {
  await Firebase.initializeApp();
  // Taps on the call UI shown from here come back to this background
  // engine, so listen here too (the app's own listener is not running).
  _backgroundCallEvents ??= FlutterCallkitIncoming.onEvent.listen((event) {
    if (event is CallEventActionCallDecline && isUserDecline(event)) {
      declineCall(AuthService(), event.callKitParams.id);
    }
  });
  await handlePushData(message.data);
}

/// Runs when Accept/Decline is tapped while the app is terminated.
/// Decline is sent to the server here so the caller hears "declined" at
/// once; Accept opens the app, which picks the call up in PushService.start.
@pragma('vm:entry-point')
Future<void> callkitBackgroundHandler(CallEvent event) async {
  if (event is CallEventActionCallDecline && isUserDecline(event)) {
    await declineCall(AuthService(), event.callKitParams.id);
  }
}

Future<void> declineCall(AuthService auth, String callId) async {
  try {
    await auth.authorizedPost('/calls/$callId/decline');
  } catch (e) {
    debugPrint('[Push] decline failed: $e');
  }
}

/// What to do with each push the server sends (see backend README).
Future<void> handlePushData(Map<String, dynamic> data) async {
  switch (data['type']) {
    case 'incoming_call':
      await FlutterCallkitIncoming.showCallkitIncoming(incomingCallParams(data));
    case 'call_ended':
      final id = data['call_id'] as String?;
      if (id == null) return;
      _endedByServer.add(id);
      await FlutterCallkitIncoming.endCall(id);
      await FlutterCallkitIncoming.showMissCallNotification(
        incomingCallParams({...data, 'caller_name': data['caller_name'] ?? 'PingMe'}),
      );
    // new_message pushes carry a notification block; Android shows them itself.
  }
}

/// The full-screen incoming-call UI (works on the lock screen).
CallKitParams incomingCallParams(Map<String, dynamic> data) {
  final caller = (data['caller_name'] as String?) ?? 'Someone';
  return CallKitParams(
    id: data['call_id'] as String,
    nameCaller: caller,
    appName: 'PingMe',
    handle: '@$caller',
    type: data['is_video'] == 'true' ? 1 : 0,
    duration: 45000, // the server gives up after 45 s too
    extra: <String, dynamic>{'caller_id': data['caller_id']},
    missedCallNotification: const NotificationParams(
      showNotification: true,
      subtitle: 'Missed PingMe call',
      isShowCallback: false,
    ),
    android: const AndroidParams(
      isCustomNotification: true,
      isShowLogo: false,
      ringtonePath: 'system_ringtone_default',
      backgroundColor: '#1E1B4B',
      actionColor: '#6366F1',
      incomingCallNotificationChannelName: 'Incoming calls',
      missedCallNotificationChannelName: 'Missed calls',
      isShowFullLockedScreen: true,
      textAccept: 'Accept',
      textDecline: 'Decline',
    ),
  );
}

/// Registers this phone for pushes and reacts to the incoming-call UI.
class PushService {
  PushService(this.auth);

  final AuthService auth;
  String? token;
  final _subscriptions = <StreamSubscription<dynamic>>[];

  /// The user tapped Accept on the incoming-call screen.
  void Function(String callId)? onCallAccepted;

  /// True when Firebase was set up at app start (google-services.json present).
  static bool get available {
    try {
      return Firebase.apps.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<void> start() async {
    final messaging = FirebaseMessaging.instance;
    await messaging.requestPermission();
    try {
      await FlutterCallkitIncoming.requestNotificationPermission(<String, dynamic>{});
      if (!await FlutterCallkitIncoming.canUseFullScreenIntent()) {
        await FlutterCallkitIncoming.requestFullIntentPermission();
      }
    } catch (e) {
      debugPrint('[Push] call permissions: $e');
    }

    token = await messaging.getToken();
    if (token != null) await _register(token!);
    _subscriptions
      ..add(messaging.onTokenRefresh.listen((t) {
        token = t;
        _register(t);
      }))
      // App open but not connected yet (e.g. just woke up): still ring.
      ..add(FirebaseMessaging.onMessage.listen((m) => handlePushData(m.data)))
      ..add(FlutterCallkitIncoming.onEvent.listen(_onCallEvent));

    // Accepted from the lock screen while the app was closed.
    for (final call in await FlutterCallkitIncoming.activeCalls()) {
      if (call.isAccepted == true) onCallAccepted?.call(call.id);
    }
  }

  Future<void> _register(String t) async {
    try {
      await auth.authorizedPost('/devices/', body: {'token': t, 'platform': 'android'});
      debugPrint('[Push] device registered');
    } catch (e) {
      debugPrint('[Push] register failed: $e');
    }
  }

  void _onCallEvent(CallEvent? event) {
    switch (event) {
      case CallEventActionCallAccept(:final callKitParams):
        onCallAccepted?.call(callKitParams.id);
      case CallEventActionCallDecline(:final callKitParams) when isUserDecline(event):
        declineCall(auth, callKitParams.id);
      default:
        break;
    }
  }

  static Future<void> endCallUi() async {
    try {
      await FlutterCallkitIncoming.endAllCalls();
    } catch (_) {
      // Plugin missing (tests) or nothing ringing.
    }
  }

  Future<void> dispose() async {
    for (final s in _subscriptions) {
      await s.cancel();
    }
  }
}
