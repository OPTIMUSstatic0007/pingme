import 'dart:convert';

/// What a PingMe QR code carries: a username, and the person's identity key
/// so scanning it can also verify them (like comparing security codes).
///
/// Format: `pingme://u/<username>?k=<public key, base64url without padding>`
class ContactCode {
  const ContactCode({required this.username, this.publicKey});

  final String username;

  /// Base64 (standard) Ed25519 public key, as the server and Identity use it.
  final String? publicKey;

  static final _username = RegExp(r'^[A-Za-z0-9_.]{3,50}$');

  String encode() {
    final key = publicKey;
    final k = key == null ? '' : '?k=${base64Url.encode(base64Decode(key)).replaceAll('=', '')}';
    return 'pingme://u/$username$k';
  }

  /// Null for anything that isn't a PingMe code (someone else's QR, a URL).
  static ContactCode? parse(String raw) {
    final uri = Uri.tryParse(raw.trim());
    if (uri == null || uri.scheme != 'pingme' || uri.host != 'u' || uri.pathSegments.length != 1) return null;
    final username = uri.pathSegments.single;
    if (!_username.hasMatch(username)) return null;
    String? key;
    final k = uri.queryParameters['k'];
    if (k != null && k.isNotEmpty) {
      try {
        final bytes = base64Url.decode(base64Url.normalize(k));
        if (bytes.length == 32) key = base64Encode(bytes);
      } catch (_) {
        // A bad key just means no verification; the username still works.
      }
    }
    return ContactCode(username: username, publicKey: key);
  }
}

/// How someone appears to others on the "Add nearby" screen: the Bluetooth
/// endpoint name. Kept short (Nearby Connections names are small).
class NearbyCard {
  const NearbyCard({required this.username, required this.name});

  final String username;
  final String name;

  static const _prefix = 'pm1:';

  String encode() {
    final shortName = name.length > 40 ? name.substring(0, 40) : name;
    return '$_prefix$username:$shortName';
  }

  static NearbyCard? parse(String raw) {
    if (!raw.startsWith(_prefix)) return null;
    final rest = raw.substring(_prefix.length);
    final colon = rest.indexOf(':');
    if (colon < 0) return null;
    final username = rest.substring(0, colon);
    if (!ContactCode._username.hasMatch(username)) return null;
    final name = rest.substring(colon + 1).trim();
    return NearbyCard(username: username, name: name.isEmpty ? username : name);
  }
}
