import 'dart:convert';
import 'dart:math';

import 'package:pinenacl/digests.dart';
import 'package:pinenacl/x25519.dart';

import '../identity/identity_crypto.dart';

/// The secure part of a phone-to-phone link on the same Wi-Fi: who is on the
/// other end, and encryption of everything sent after that.
///
/// Handshake (two messages, then encrypted frames):
///
/// 1. The phone that connects sends `hello`: its user id, the user id it
///    wants, a fresh X25519 key and a random nonce, signed with its identity
///    key (Phase 10A).
/// 2. The other phone answers only if the sender is a contact whose key it
///    has pinned and the signature checks out. Its `welcome` carries its own
///    fresh X25519 key and signs everything both sides sent.
/// 3. Both derive the same box key from the two fresh keys. Frames are
///    encrypted and authenticated (XSalsa20-Poly1305), numbered per
///    direction, and a frame that is replayed or out of order is refused.
///
/// A copied `hello` is useless: without the fresh private key nobody can
/// read or write frames. Fresh keys per link mean old links can't be read
/// later even if an identity key leaks.
class LocalSession {
  LocalSession._({
    required this.myId,
    required this.peerId,
    required this.initiator,
    required PrivateKey ephemeral,
  }) : _ephemeral = ephemeral;

  static const version = 1;
  static const _context = 'pingme-local-v1';

  final String myId;
  final String peerId;

  /// This phone opened the connection.
  final bool initiator;
  final PrivateKey _ephemeral;
  Box? _box;
  int _sent = 0;
  int _received = 0;

  bool get ready => _box != null;

  // --- handshake --------------------------------------------------------------

  /// Phone that connects: start the handshake with [peerId].
  static (LocalSession, Map<String, dynamic>) hello({
    required String myId,
    required String peerId,
    required String Function(Uint8List bytes) sign,
  }) {
    final session = LocalSession._(myId: myId, peerId: peerId, initiator: true, ephemeral: PrivateKey.generate());
    final eph = base64Encode(session._ephemeral.publicKey.asTypedList);
    final random = Random.secure();
    final nonce = base64Encode(Uint8List.fromList(List.generate(16, (_) => random.nextInt(256))));
    session._helloEph = eph;
    session._helloNonce = nonce;
    return (
      session,
      {
        't': 'hello',
        'v': version,
        'from': myId,
        'to': peerId,
        'eph': eph,
        'n': nonce,
        'sig': sign(_helloBytes(myId, peerId, eph, nonce)),
      }
    );
  }

  String? _helloEph;
  String? _helloNonce;

  /// Phone that was connected to: check a `hello` and answer it.
  /// Throws [LocalHandshakeError] if it isn't from a known contact.
  static (LocalSession, Map<String, dynamic>) welcome({
    required String myId,
    required Map<String, dynamic> hello,
    required String? Function(String userId) pinnedKeyOf,
    required String Function(Uint8List bytes) sign,
  }) {
    final from = _str(hello, 'from');
    final eph = _str(hello, 'eph');
    final nonce = _str(hello, 'n');
    if (hello['t'] != 'hello' || hello['v'] != version) throw const LocalHandshakeError('not a hello');
    if (_str(hello, 'to') != myId) throw const LocalHandshakeError('hello is for someone else');
    if (from == myId) throw const LocalHandshakeError('hello from myself');
    final key = pinnedKeyOf(from);
    if (key == null) throw const LocalHandshakeError('not a contact');
    if (!verifySignature(publicKey: key, signature: _str(hello, 'sig'), message: _helloBytes(from, myId, eph, nonce))) {
      throw const LocalHandshakeError('bad hello signature');
    }
    final theirEph = _publicKey(eph);

    final session = LocalSession._(myId: myId, peerId: from, initiator: false, ephemeral: PrivateKey.generate());
    final myEph = base64Encode(session._ephemeral.publicKey.asTypedList);
    session._box = Box(myPrivateKey: session._ephemeral, theirPublicKey: theirEph);
    return (
      session,
      {
        't': 'welcome',
        'v': version,
        'from': myId,
        'to': from,
        'eph': myEph,
        'sig': sign(_welcomeBytes(myId, from, myEph, eph, nonce)),
      }
    );
  }

  /// Phone that connects: check the `welcome`. Throws [LocalHandshakeError].
  void accept(Map<String, dynamic> welcome, {required String? Function(String userId) pinnedKeyOf}) {
    if (!initiator || ready) throw const LocalHandshakeError('unexpected welcome');
    if (welcome['t'] != 'welcome' || welcome['v'] != version) throw const LocalHandshakeError('not a welcome');
    if (_str(welcome, 'from') != peerId || _str(welcome, 'to') != myId) {
      throw const LocalHandshakeError('welcome from the wrong person');
    }
    final key = pinnedKeyOf(peerId);
    if (key == null) throw const LocalHandshakeError('not a contact');
    final eph = _str(welcome, 'eph');
    if (!verifySignature(
      publicKey: key,
      signature: _str(welcome, 'sig'),
      message: _welcomeBytes(peerId, myId, eph, _helloEph!, _helloNonce!),
    )) {
      throw const LocalHandshakeError('bad welcome signature');
    }
    _box = Box(myPrivateKey: _ephemeral, theirPublicKey: _publicKey(eph));
  }

  // --- frames -------------------------------------------------------------------

  /// Encrypt one frame (a JSON object) for the other phone.
  Uint8List seal(Map<String, dynamic> frame) {
    final box = _box;
    if (box == null) throw StateError('handshake not finished');
    _sent++;
    final sealed = box.encrypt(
      Uint8List.fromList(utf8.encode(jsonEncode(frame))),
      nonce: _nonce(initiator ? 1 : 2, _sent),
    );
    return Uint8List.fromList(sealed.asTypedList);
  }

  /// Decrypt a frame from the other phone. Throws [LocalFrameError] if it
  /// was changed, replayed, reordered or sent by us.
  Map<String, dynamic> open(Uint8List data) {
    final box = _box;
    if (box == null) throw StateError('handshake not finished');
    if (data.length < EncryptedMessage.nonceLength + 16) throw const LocalFrameError('too short');
    final nonce = data.sublist(0, EncryptedMessage.nonceLength);
    if (nonce[0] != (initiator ? 2 : 1)) throw const LocalFrameError('wrong direction');
    var counter = 0;
    for (var i = 1; i <= 8; i++) {
      counter = counter * 256 + nonce[i];
    }
    if (counter <= _received) throw const LocalFrameError('replayed or out of order');
    final Uint8List plain;
    try {
      plain = box.decrypt(EncryptedMessage.fromList(data));
    } catch (_) {
      throw const LocalFrameError('could not decrypt');
    }
    _received = counter;
    final decoded = jsonDecode(utf8.decode(plain));
    if (decoded is! Map) throw const LocalFrameError('not a JSON object');
    return decoded.cast<String, dynamic>();
  }

  // --- helpers --------------------------------------------------------------------

  static Uint8List _nonce(int direction, int counter) {
    final n = Uint8List(EncryptedMessage.nonceLength);
    n[0] = direction;
    var c = counter;
    for (var i = 8; i >= 1; i--) {
      n[i] = c & 0xff;
      c >>= 8;
    }
    return n;
  }

  static Uint8List _helloBytes(String from, String to, String eph, String nonce) =>
      Uint8List.fromList(utf8.encode('$_context\nhello\n$from\n$to\n$eph\n$nonce'));

  static Uint8List _welcomeBytes(String from, String to, String eph, String helloEph, String helloNonce) =>
      Uint8List.fromList(utf8.encode('$_context\nwelcome\n$from\n$to\n$eph\n$helloEph\n$helloNonce'));

  static String _str(Map<String, dynamic> m, String key) {
    final v = m[key];
    if (v is! String || v.isEmpty || v.length > 200) throw LocalHandshakeError('missing $key');
    return v;
  }

  static PublicKey _publicKey(String b64) {
    try {
      final bytes = base64Decode(b64);
      if (bytes.length != PublicKey.keyLength) throw const FormatException();
      return PublicKey(bytes);
    } catch (_) {
      throw const LocalHandshakeError('bad key');
    }
  }
}

/// A short tag phones put in their Wi-Fi announcement so contacts can tell
/// who it is. It changes every day and needs the user id to compute, so a
/// stranger on the same Wi-Fi sees only a random-looking value.
String localTag(String userId, DateTime day) {
  final d = day.toUtc();
  final date = '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  final digest = Hash.sha256(Uint8List.fromList(utf8.encode('pingme-local-tag\n$date\n$userId')));
  return digest.sublist(0, 8).map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

class LocalHandshakeError implements Exception {
  const LocalHandshakeError(this.reason);
  final String reason;
  @override
  String toString() => 'LocalHandshakeError: $reason';
}

class LocalFrameError implements Exception {
  const LocalFrameError(this.reason);
  final String reason;
  @override
  String toString() => 'LocalFrameError: $reason';
}
