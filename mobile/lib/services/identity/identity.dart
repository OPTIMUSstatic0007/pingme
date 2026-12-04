import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../auth/auth_service.dart';
import '../chat/chat_models.dart';
import '../local/local_mode.dart';
import 'identity_crypto.dart';

/// What the app knows about a message's signature.
enum SignatureCheck {
  /// Nothing to check: unsigned (older app), deleted, or we have no key for
  /// the sender yet.
  none,

  /// Signed by the key we have for the sender.
  valid,

  /// Signed, but not by any key we have for the sender.
  invalid,
}

/// Where the private key and pinned contact keys are kept.
abstract class IdentityStorage {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
}

/// Android Keystore-backed storage (same as the login tokens).
class SecureIdentityStorage implements IdentityStorage {
  SecureIdentityStorage([FlutterSecureStorage? storage]) : _storage = storage ?? const FlutterSecureStorage();
  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);
  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);
  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}

/// For tests.
class MemoryIdentityStorage implements IdentityStorage {
  final values = <String, String>{};
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<void> delete(String key) async => values.remove(key);
}

/// A contact's key as this phone remembers it ("pinned" on first contact).
class PinnedKey {
  PinnedKey({required this.key, List<String>? previous, this.verified = false, this.changedAt})
      : previous = previous ?? [];

  factory PinnedKey.fromJson(Map<String, dynamic> json) => PinnedKey(
        key: json['key'] as String,
        previous: (json['previous'] as List?)?.cast<String>(),
        verified: json['verified'] == true,
        changedAt: json['changed_at'] == null ? null : DateTime.tryParse(json['changed_at'] as String),
      );

  String key;

  /// Their older keys, so messages signed before a change still check out.
  final List<String> previous;

  /// You compared security codes and marked them as verified.
  bool verified;

  /// Set when their key changed and you haven't dismissed the notice yet.
  DateTime? changedAt;

  Map<String, dynamic> toJson() => {
        'key': key,
        'previous': previous,
        'verified': verified,
        if (changedAt != null) 'changed_at': changedAt!.toUtc().toIso8601String(),
      };
}

/// This phone's identity key and the keys it has pinned for contacts.
///
/// Each phone makes its own Ed25519 key pair and keeps the private half in
/// the Keystore. Messages are signed with it; contacts check the signature
/// with the public half, which the server shares. The first key seen for a
/// contact is remembered; if it later changes (new phone, reinstall) the chat
/// shows a notice, like WhatsApp's "security code changed".
class Identity extends ChangeNotifier implements LocalIdentity {
  Identity._();
  static final instance = Identity._();

  static const _maxPreviousKeys = 5;

  IdentityStorage _storage = SecureIdentityStorage();
  String? _myId;
  IdentityKeyPair? _keys;
  Map<String, PinnedKey> _pins = {};
  final Map<String, SignatureCheck> _checked = {};

  @override
  String? get myId => _myId;
  String? get myPublicKey => _keys?.publicKey;
  bool get ready => _keys != null;

  String get _seedKey => 'pingme_identity_seed_$_myId';
  String get _pinsKey => 'pingme_identity_pins_$_myId';

  /// Load (or, the first time on this phone, create) the key for [myId].
  Future<void> attach(String myId, {IdentityStorage? storage}) async {
    if (storage != null) _storage = storage;
    _myId = myId;
    _keys = null;
    _pins = {};
    _checked.clear();
    final seed = await _storage.read(_seedKey);
    if (_myId != myId) return; // signed out meanwhile
    if (seed != null) {
      _keys = IdentityKeyPair.fromSeed(base64Decode(seed));
    } else {
      _keys = IdentityKeyPair.generate();
      await _storage.write(_seedKey, base64Encode(_keys!.seed));
    }
    final pins = await _storage.read(_pinsKey);
    if (pins != null) {
      final decoded = (jsonDecode(pins) as Map).cast<String, dynamic>();
      _pins = {
        for (final e in decoded.entries) e.key: PinnedKey.fromJson((e.value as Map).cast<String, dynamic>()),
      };
    }
    notifyListeners();
  }

  /// Sign-out: forget the in-memory state. The key stays on the phone, so
  /// signing in again keeps the same security code.
  void detach() {
    _myId = null;
    _keys = null;
    _pins = {};
    _checked.clear();
    notifyListeners();
  }

  /// Make sure the server has this phone's public key.
  Future<void> publish(AuthService auth) async {
    final key = myPublicKey;
    if (key == null || auth.user?.identityKey == key) return;
    try {
      await auth.publishIdentityKey(key);
    } catch (e) {
      debugPrint('[Identity] could not publish key: $e');
    }
  }

  // --- signing ----------------------------------------------------------------

  /// Signature for a message you are sending, or null if the key isn't ready.
  String? sign(ChatMessage message) {
    final keys = _keys;
    if (keys == null || message.senderId != _myId) return null;
    return keys.sign(_bytes(message));
  }

  /// Signature over raw bytes (the Wi-Fi link handshake), or null if the
  /// key isn't ready.
  @override
  String? signBytes(Uint8List bytes) => _keys?.sign(bytes);

  SignatureCheck check(ChatMessage message) {
    final signature = message.signature;
    if (signature == null || message.deleted) return SignatureCheck.none;
    final cacheKey = '${message.senderId}|${message.clientId}|$signature';
    return _checked[cacheKey] ??= _check(message, signature);
  }

  SignatureCheck _check(ChatMessage message, String signature) {
    final keys = message.senderId == _myId
        ? [if (myPublicKey != null) myPublicKey!]
        : [if (_pins[message.senderId] case final pin?) ...[pin.key, ...pin.previous]];
    if (keys.isEmpty) return SignatureCheck.none;
    final bytes = _bytes(message);
    for (final key in keys) {
      if (verifySignature(publicKey: key, signature: signature, message: bytes)) return SignatureCheck.valid;
    }
    return SignatureCheck.invalid;
  }

  Uint8List _bytes(ChatMessage m) => messageSigningBytes(
        conversationId: m.conversationId,
        senderId: m.senderId,
        clientId: m.clientId,
        content: m.content,
        mediaSha256: m.media?.sha256,
      );

  // --- contacts' keys ---------------------------------------------------------

  PinnedKey? pinFor(String userId) => _pins[userId];

  @override
  String? pinnedKeyOf(String userId) => _pins[userId]?.key;

  @override
  Iterable<String> get contactIds => _pins.keys;

  /// Their key changed and the notice hasn't been dismissed.
  bool keyChanged(String userId) => _pins[userId]?.changedAt != null;

  bool isVerified(String userId) => _pins[userId]?.verified ?? false;

  /// Remember the keys of people we chat with; note any that changed.
  void contactsSeen(Iterable<PingMeUser> users) {
    if (_myId == null) return;
    var changed = false;
    for (final user in users) {
      final key = user.identityKey;
      if (key == null || user.id == _myId) continue;
      final pin = _pins[user.id];
      if (pin == null) {
        _pins[user.id] = PinnedKey(key: key);
        changed = true;
      } else if (pin.key != key) {
        pin.previous
          ..remove(key)
          ..insert(0, pin.key);
        if (pin.previous.length > _maxPreviousKeys) pin.previous.removeLast();
        pin
          ..key = key
          ..verified = false
          ..changedAt = DateTime.now();
        changed = true;
      }
    }
    if (changed) {
      _checked.clear();
      _savePins();
      notifyListeners();
    }
  }

  void dismissKeyChange(String userId) {
    final pin = _pins[userId];
    if (pin == null || pin.changedAt == null) return;
    pin.changedAt = null;
    _savePins();
    notifyListeners();
  }

  void setVerified(String userId, bool verified) {
    final pin = _pins[userId];
    if (pin == null) return;
    pin.verified = verified;
    if (verified) pin.changedAt = null;
    _savePins();
    notifyListeners();
  }

  /// Security code with [other], from the key this phone has pinned for them.
  String? safetyNumberWith(PingMeUser other) {
    final myId = _myId;
    if (myId == null) return null;
    return safetyNumber(
      myId: myId,
      myKey: myPublicKey,
      otherId: other.id,
      otherKey: _pins[other.id]?.key ?? other.identityKey,
    );
  }

  void _savePins() {
    if (_myId == null) return;
    _storage
        .write(_pinsKey, jsonEncode({for (final e in _pins.entries) e.key: e.value.toJson()}))
        .catchError((Object e) => debugPrint('[Identity] could not save pins: $e'));
  }

  @visibleForTesting
  void debugReset() {
    detach();
    _storage = SecureIdentityStorage();
  }
}
