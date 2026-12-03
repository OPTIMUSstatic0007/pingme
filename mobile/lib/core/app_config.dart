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

  /// True when the build was given --dart-define=SIGNALING_HOST=...; that
  /// always wins over the address published in Firebase Remote Config.
  static const bool hostFromBuild = bool.hasEnvironment('SIGNALING_HOST');

  /// Public server address found at runtime (e.g. the Cloudflare tunnel,
  /// published by backend/scripts/go_live.py). Null = use the build values.
  static Uri? _serverUrl;

  /// Use [url] (an https:// address) as the server. Returns false if invalid.
  static bool useServerUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null || !(uri.scheme == 'https' || uri.scheme == 'http') || uri.host.isEmpty) {
      return false;
    }
    _serverUrl = uri;
    return true;
  }

  static Uri? get serverUrl => _serverUrl;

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
    final runtime = _serverUrl;
    if (runtime != null) {
      final scheme = runtime.scheme == 'https' ? 'wss' : 'ws';
      return '$scheme://${runtime.host}${runtime.hasPort ? ':${runtime.port}' : ''}';
    }
    final defaultPort = signalingScheme == 'wss' ? 443 : 80;
    final port = signalingPort == defaultPort ? '' : ':$signalingPort';
    return '$signalingScheme://$signalingHost$port';
  }

  /// REST API base URL: same host and port as signaling, http(s) scheme.
  static String get apiBaseUrl {
    final runtime = _serverUrl;
    if (runtime != null) {
      return '${runtime.scheme}://${runtime.host}${runtime.hasPort ? ':${runtime.port}' : ''}';
    }
    final scheme = signalingScheme == 'wss' ? 'https' : 'http';
    final defaultPort = scheme == 'https' ? 443 : 80;
    final port = signalingPort == defaultPort ? '' : ':$signalingPort';
    return '$scheme://$signalingHost$port';
  }

  /// Google sign-in "Web client" ID (client_type 3 in google-services.json),
  /// used as serverClientId so Google issues an ID token the server accepts.
  /// OAuth client IDs are public by design; this is not a secret.
  static const String googleServerClientId = String.fromEnvironment(
    'GOOGLE_SERVER_CLIENT_ID',
    defaultValue: '229966833672-01eoasvm4ait71075kh1hbvue9l0gbq6.apps.googleusercontent.com',
  );

  /// Complete dev signaling endpoint for a given [userId].
  static String signalingUrl(String userId) => '$signalingServerUrl/ws/$userId';
}
