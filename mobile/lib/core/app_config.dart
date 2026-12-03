/// Centralized application configuration.
///
/// Server values come from `--dart-define` at build/run time, so nothing
/// needs editing when the PC's IP changes:
///
///   Emulator (default, no flags needed):
///     flutter run
///   Real phone on the same Wi-Fi:
///     flutter run --dart-define=SIGNALING_HOST=192.168.1.42
///   Behind Cloudflare Tunnel (later):
///     flutter run --dart-define=SIGNALING_SCHEME=wss
///                 --dart-define=SIGNALING_HOST=pingme.example.com
///                 --dart-define=SIGNALING_PORT=443
///
/// Or put the values in a JSON file and use --dart-define-from-file
/// (see mobile/config/*.example.json).
class AppConfig {
  AppConfig._(); // non-instantiable

  /// Host of the FastAPI server. The default 10.0.2.2 is how an Android
  /// emulator reaches the PC it runs on.
  static const String signalingHost = String.fromEnvironment(
    'SIGNALING_HOST',
    defaultValue: '10.0.2.2',
  );

  /// Port the FastAPI server listens on.
  static const int signalingPort = int.fromEnvironment(
    'SIGNALING_PORT',
    defaultValue: 8000,
  );

  /// `ws` for local development, `wss` once the server is behind HTTPS.
  static const String signalingScheme = String.fromEnvironment(
    'SIGNALING_SCHEME',
    defaultValue: 'ws',
  );

  /// Full WebSocket base URL (without the `/ws/...` path). The port is left
  /// out when it is the default for the scheme (80 for ws, 443 for wss).
  static String get signalingServerUrl {
    final defaultPort = signalingScheme == 'wss' ? 443 : 80;
    final port = signalingPort == defaultPort ? '' : ':$signalingPort';
    return '$signalingScheme://$signalingHost$port';
  }

  /// Complete dev signaling endpoint for a given [userId].
  static String signalingUrl(String userId) => '$signalingServerUrl/ws/$userId';
}
