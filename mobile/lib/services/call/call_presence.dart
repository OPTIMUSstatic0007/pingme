import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'call_controller.dart';

/// The current call, for the parts of the app that live outside the signed-in
/// shell: the "tap to return to call" bar and the screen modes.
class CallPresence {
  CallPresence._();

  /// The call controller of the signed-in user (null when signed out).
  static final controller = ValueNotifier<CallController?>(null);

  /// The full-screen call UI is showing.
  static final screenOpen = ValueNotifier<bool>(false);

  /// Opens the call screen again (set by the shell).
  static VoidCallback? openScreen;
}

/// What the screen should do during a call.
enum CallScreenMode {
  /// No call: normal timeout, no proximity sensor.
  normal,

  /// Voice on the earpiece: dark while the phone is at your ear.
  proximity,

  /// Video: stay on.
  keepOn,
}

CallScreenMode screenModeFor({
  required CallPhase phase,
  required bool speaker,
  required bool cameraOn,
  required bool remoteVideo,
}) {
  // Ringing on this phone: you're looking at it to answer.
  if (phase == CallPhase.idle || phase == CallPhase.ended || phase == CallPhase.incoming) {
    return CallScreenMode.normal;
  }
  if (cameraOn || remoteVideo) return CallScreenMode.keepOn;
  if (speaker) return CallScreenMode.normal;
  return CallScreenMode.proximity;
}

/// Applies [screenModeFor] to the phone as the call changes.
class CallScreenGuard {
  CallScreenGuard(this._call, {MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('pingme/call_screen') {
    _call.addListener(_apply);
  }

  final CallController _call;
  final MethodChannel _channel;
  CallScreenMode _mode = CallScreenMode.normal;

  CallScreenMode get mode => _mode;

  void _apply() {
    final mode = screenModeFor(
      phase: _call.phase,
      speaker: _call.speaker,
      cameraOn: _call.cameraOn,
      remoteVideo: _call.video && _call.remoteCameraOn,
    );
    if (mode == _mode) return;
    _mode = mode;
    _send('proximity', mode == CallScreenMode.proximity);
    _send('keepOn', mode == CallScreenMode.keepOn);
  }

  Future<void> _send(String method, bool on) async {
    try {
      await _channel.invokeMethod(method, on);
    } catch (e) {
      debugPrint('[CallScreen] $method not applied: $e'); // tests, other platforms
    }
  }

  void dispose() {
    _call.removeListener(_apply);
    if (_mode != CallScreenMode.normal) {
      _send('proximity', false);
      _send('keepOn', false);
    }
  }
}
