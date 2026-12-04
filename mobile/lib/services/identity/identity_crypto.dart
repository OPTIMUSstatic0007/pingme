import 'dart:convert';

import 'package:pinenacl/digests.dart';
import 'package:pinenacl/ed25519.dart';

/// This phone's identity key pair (Ed25519). The private half never leaves
/// the phone; the public half is published so others can check signatures.
class IdentityKeyPair {
  IdentityKeyPair._(this._signing);

  factory IdentityKeyPair.generate() => IdentityKeyPair._(SigningKey.generate());

  factory IdentityKeyPair.fromSeed(Uint8List seed) => IdentityKeyPair._(SigningKey.fromSeed(seed));

  final SigningKey _signing;

  /// The 32 private bytes the key pair is rebuilt from (kept in the Keystore).
  Uint8List get seed => Uint8List.fromList(_signing.seed.asTypedList);

  /// Public key, base64 (what the server stores and others see).
  String get publicKey => base64Encode(_signing.verifyKey.asTypedList);

  /// Base64 signature over [message].
  String sign(Uint8List message) => base64Encode(_signing.sign(message).signature.asTypedList);
}

/// True only if [signature] is a valid signature of [message] by [publicKey].
/// Any malformed input counts as not valid.
bool verifySignature({
  required String publicKey,
  required String signature,
  required Uint8List message,
}) {
  try {
    final key = base64Decode(publicKey);
    final sig = base64Decode(signature);
    if (key.length != 32 || sig.length != 64) return false;
    return VerifyKey(key).verify(signature: Signature(sig), message: message);
  } catch (_) {
    return false;
  }
}

/// The exact bytes a chat message signature covers. The content goes last
/// because it is the only field that can contain a newline.
///
/// Signed: which chat, who sent it, the phone's message id, and the text.
/// The server can't change any of these without the signature breaking.
/// A message with a photo or PDF also signs the file's SHA-256 (v2), so the
/// server can't swap the file either.
Uint8List messageSigningBytes({
  required String conversationId,
  required String senderId,
  required String clientId,
  required String content,
  String? mediaSha256,
}) =>
    Uint8List.fromList(utf8.encode(mediaSha256 == null
        ? 'pingme-msg-v1\n$conversationId\n$senderId\n$clientId\n$content'
        : 'pingme-msg-v2\n$conversationId\n$senderId\n$clientId\n$mediaSha256\n$content'));

/// The 60-digit security code two people compare to be sure they have each
/// other's real keys. Both phones get the same digits, in the same order.
/// Returns null if either person has no key yet.
String? safetyNumber({
  required String myId,
  required String? myKey,
  required String otherId,
  required String? otherKey,
}) {
  if (myKey == null || otherKey == null) return null;
  final mine = _fingerprint(myId, myKey);
  final theirs = _fingerprint(otherId, otherKey);
  if (mine == null || theirs == null) return null;
  // Same order on both phones: the smaller half first.
  return mine.compareTo(theirs) <= 0 ? '$mine$theirs' : '$theirs$mine';
}

/// The code split into 12 groups of 5 digits, for display.
List<String> safetyNumberGroups(String number) =>
    [for (var i = 0; i < number.length; i += 5) number.substring(i, i + 5)];

const _fingerprintRounds = 1024;

/// 30 digits for one person, from their user id and public key. Repeated
/// hashing makes it costly to find a different key with the same digits.
String? _fingerprint(String userId, String publicKey) {
  final Uint8List key;
  try {
    key = base64Decode(publicKey);
  } catch (_) {
    return null;
  }
  if (key.length != 32) return null;
  var digest = Hash.sha512(Uint8List.fromList([...utf8.encode('pingme-sn-v1'), ...key, ...utf8.encode(userId)]));
  for (var i = 0; i < _fingerprintRounds; i++) {
    digest = Hash.sha512(Uint8List.fromList([...digest, ...key]));
  }
  final out = StringBuffer();
  for (var chunk = 0; chunk < 6; chunk++) {
    var value = 0;
    for (var b = 0; b < 5; b++) {
      value = value * 256 + digest[chunk * 5 + b];
    }
    out.write((value % 100000).toString().padLeft(5, '0'));
  }
  return out.toString();
}
