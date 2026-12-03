import 'dart:async';

/// Tracks call duration with second-precision ticks.
///
/// Sprint 7.3 — Call Duration Timer.
///
/// Usage:
///   1. Call [start] when the PeerConnection reaches the connected state.
///   2. Read [formattedDuration] for UI display (e.g. "02:34").
///   3. Call [stop] when the call ends.
///   4. Call [reset] before the next call (or after [stop]).
///
/// The orchestration layer is responsible for calling [start], [stop], and
/// [reset] from a single path to avoid duplicate lifecycle management.
class CallTimer {
  Timer? _timer;
  final Stopwatch _stopwatch = Stopwatch();

  /// Called every second while the timer is running.
  /// The orchestration layer should call `setState` in this callback.
  void Function(String formattedDuration)? onTick;

  /// Whether the timer is currently running.
  bool get isRunning => _stopwatch.isRunning;

  /// Current elapsed duration.
  Duration get elapsed => _stopwatch.elapsed;

  /// Formatted duration string: "MM:SS" or "H:MM:SS" for calls > 1 hour.
  String get formattedDuration {
    final total = _stopwatch.elapsed;
    final hours = total.inHours;
    final minutes = total.inMinutes.remainder(60);
    final seconds = total.inSeconds.remainder(60);

    if (hours > 0) {
      return '$hours:${minutes.toString().padLeft(2, '0')}:'
          '${seconds.toString().padLeft(2, '0')}';
    }
    return '${minutes.toString().padLeft(2, '0')}:'
        '${seconds.toString().padLeft(2, '0')}';
  }

  /// Start the timer. Safe to call if already running (no-op).
  void start() {
    if (_stopwatch.isRunning) return;

    _stopwatch.start();
    _timer = Timer.periodic(const Duration(seconds: 1), (_) {
      onTick?.call(formattedDuration);
    });

    print('[CallTimer] Started.');
  }

  /// Stop the timer and cancel the periodic tick.
  void stop() {
    _timer?.cancel();
    _timer = null;
    _stopwatch.stop();
    print('[CallTimer] Stopped at $formattedDuration.');
  }

  /// Reset the timer for the next call.
  void reset() {
    stop();
    _stopwatch.reset();
    print('[CallTimer] Reset.');
  }

  /// Release resources. Call from widget dispose.
  void dispose() {
    _timer?.cancel();
    _timer = null;
    _stopwatch.stop();
  }
}
