/// Centralized application configuration.
///
/// All environment-specific values (server hosts, ports, etc.) live here so
/// they can be updated in a single place when switching between emulator,
/// physical-device, and production environments.
class AppConfig {
  AppConfig._(); // non-instantiable

  /// LAN IPv4 address of the development machine running the FastAPI
  /// signaling server. Change this when your network address changes.
  static const String signalingHost = '192.168.1.38';

  /// Port the FastAPI signaling server listens on.
  static const int signalingPort = 8000;

  /// Full WebSocket base URL (without the `/ws/{userId}` path).
  static const String signalingServerUrl =
      'ws://$signalingHost:$signalingPort';

  /// Convenience helper that returns the complete signaling endpoint for a
  /// given [userId].
  static String signalingUrl(String userId) =>
      '$signalingServerUrl/ws/$userId';
}
