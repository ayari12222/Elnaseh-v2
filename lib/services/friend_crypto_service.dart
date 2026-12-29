import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class FriendCryptoService {
  FriendCryptoService._();
  static final FriendCryptoService instance = FriendCryptoService._();

  static const _storage = FlutterSecureStorage();
  static const _kX25519Seed = 'elnaseh_x25519_seed_v1';
  static const _kEd25519Seed = 'elnaseh_ed25519_seed_v1';
  static const _kPeerKeysPrefs = 'elnaseh_peer_pubkeys_v1';

  final X25519 _x25519 = X25519();
  final Ed25519 _ed25519 = Ed25519();
  final AesGcm _aesGcm = AesGcm.with256bits();

  SimpleKeyPair? _x25519Pair;
  SimpleKeyPair? _ed25519Pair;
  String? _myX25519PubB64;
  String? _myEd25519PubB64;

  final Map<String, Map<String, String>> _peerKeysCache = {};

  Future<String?> _readSecret(String key) async {
    try {
      final v = await _storage.read(key: key);
      if (v != null && v.isNotEmpty) return v;
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(key);
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeSecret(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
    } catch (_) {}
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(key, value);
    } catch (_) {}
  }

  Future<void> ensureInitialized() async {
    if (_x25519Pair != null && _ed25519Pair != null) return;

    final savedX = await _readSecret(_kX25519Seed);
    if (savedX != null && savedX.isNotEmpty) {
      final seed = base64Decode(savedX);
      _x25519Pair = await _x25519.newKeyPairFromSeed(seed);
    } else {
      _x25519Pair = await _x25519.newKeyPair();
      final extracted = await _x25519Pair!.extract();
      await _writeSecret(_kX25519Seed, base64Encode(extracted.bytes));
    }
    final xPub = await _x25519Pair!.extractPublicKey();
    _myX25519PubB64 = base64Encode(xPub.bytes);

    final savedEd = await _readSecret(_kEd25519Seed);
    if (savedEd != null && savedEd.isNotEmpty) {
      final seed = base64Decode(savedEd);
      _ed25519Pair = await _ed25519.newKeyPairFromSeed(seed);
    } else {
      _ed25519Pair = await _ed25519.newKeyPair();
      final extracted = await _ed25519Pair!.extract();
      await _writeSecret(_kEd25519Seed, base64Encode(extracted.bytes));
    }
    final edPub = await _ed25519Pair!.extractPublicKey();
    _myEd25519PubB64 = base64Encode(edPub.bytes);

    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kPeerKeysPrefs);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((peerKey, val) {
            if (val is Map) {
              _peerKeysCache[peerKey.toString().toUpperCase()] = {
                'x25519': (val['x25519'] ?? '').toString(),
                'ed25519': (val['ed25519'] ?? '').toString(),
              };
            }
          });
        }
      }
    } catch (_) {}
  }

  String get myX25519PublicKeyB64 => _myX25519PubB64 ?? '';
  String get myEd25519PublicKeyB64 => _myEd25519PubB64 ?? '';

  Future<String> signHandshake({
    required String fromId,
    required String targetKey,
  }) async {
    await ensureInitialized();
    final payload = utf8.encode(
      'HANDSHAKE|${fromId.toUpperCase()}|$targetKey|$_myX25519PubB64|$_myEd25519PubB64',
    );
    final sig = await _ed25519.sign(payload, keyPair: _ed25519Pair!);
    return base64Encode(sig.bytes);
  }

  Future<bool> verifyHandshake({
    required String fromId,
    required String targetKey,
    required String x25519PubB64,
    required String ed25519PubB64,
    required String sigB64,
  }) async {
    try {
      final pub = SimplePublicKey(
        base64Decode(ed25519PubB64),
        type: KeyPairType.ed25519,
      );
      final payload = utf8.encode(
        'HANDSHAKE|${fromId.toUpperCase()}|$targetKey|$x25519PubB64|$ed25519PubB64',
      );
      return await _ed25519.verify(
        payload,
        signature: Signature(base64Decode(sigB64), publicKey: pub),
      );
    } catch (_) {
      return false;
    }
  }

  Future<void> savePeerKeys({
    required String peerId,
    required String x25519PubB64,
    required String ed25519PubB64,
    bool allowSilentRotate = true,
  }) async {
    await ensureInitialized();
    final id = peerId.trim().toUpperCase();
    if (id.isEmpty || x25519PubB64.isEmpty) return;

    final existing = _peerKeysCache[id];
    if (!allowSilentRotate &&
        existing != null &&
        (existing['ed25519'] ?? '').isNotEmpty &&
        ed25519PubB64.isNotEmpty &&
        existing['ed25519'] != ed25519PubB64) {
      throw StateError('KEY_CHANGED_MITM_WARNING');
    }

    if (existing != null &&
        (existing['ed25519'] ?? '').isNotEmpty &&
        ed25519PubB64.isNotEmpty &&
        existing['ed25519'] != ed25519PubB64) {
      debugPrint('[FriendCryptoService] Silent key rotation for $id');
    }

    _peerKeysCache[id] = {
      'x25519': x25519PubB64,
      'ed25519': ed25519PubB64,
    };

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPeerKeysPrefs, jsonEncode(_peerKeysCache));
    } catch (_) {}
  }

  bool hasPeerSessionKey(String peerId) {
    final k = _peerKeysCache[peerId.trim().toUpperCase()];
    return k != null && (k['x25519'] ?? '').isNotEmpty;
  }

  Future<String> safetyNumberFor(String peerId) async {
    await ensureInitialized();
    final peer = _peerKeysCache[peerId.trim().toUpperCase()];
    final peerX = peer?['x25519'] ?? '';
    if (peerX.isEmpty) return 'غير متوفر';
    final pair = [myX25519PublicKeyB64, peerX]..sort();
    final hash = await Sha256().hash(utf8.encode(pair.join(':')));
    final hex = hash.bytes
        .take(10)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    return hex.replaceAllMapped(RegExp(r'.{4}'), (m) => '${m.group(0)} ').trim();
  }

  Future<SecretKey> _deriveSessionKey(String peerId) async {
    await ensureInitialized();
    final peer = _peerKeysCache[peerId.trim().toUpperCase()];
    final peerX = peer?['x25519'] ?? '';
    if (peerX.isEmpty) throw StateError('NO_PEER_KEY');

    final remotePub = SimplePublicKey(
      base64Decode(peerX),
      type: KeyPairType.x25519,
    );
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: _x25519Pair!,
      remotePublicKey: remotePub,
    );
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final infoIds = [myX25519PublicKeyB64, peerX]..sort();
    return hkdf.deriveKey(
      secretKey: sharedSecret,
      nonce: Uint8List(0),
      info: utf8.encode('elnaseh_e2ee_v2|${infoIds.join('|')}'),
    );
  }

  Future> encryptForPeer({
    required String peerId,
    required String plaintext,
    required String threadId,
    required String messageId,
    required int timestampMs,
  }) async {
    final sessionKey = await _deriveSessionKey(peerId);
    final nonce = _aesGcm.newNonce();
    final aad = utf8.encode('$threadId|$messageId|$timestampMs');
    final box = await _aesGcm.encrypt(
      utf8.encode(plaintext),
      secretKey: sessionKey,
      nonce: nonce,
      aad: aad,
    );

    final cipherB64 = base64Encode(box.cipherText);
    final nonceB64 = base64Encode(box.nonce);
    final macB64 = base64Encode(box.mac.bytes);

    final sigPayload = utf8.encode(
      'MSG_V2|$threadId|$messageId|$timestampMs|$nonceB64|$cipherB64|$macB64',
    );
    final sig = await _ed25519.sign(sigPayload, keyPair: _ed25519Pair!);

    return {
      'v': 2,
      'ciphertext': cipherB64,
      'nonce': nonceB64,
      'mac': macB64,
      'sig': base64Encode(sig.bytes),
      'senderEdPub': myEd25519PublicKeyB64,
      'senderX25519': myX25519PublicKeyB64,
    };
  }

  Future<String?> decryptFromPeer({
    required String peerId,
    required Map<String, dynamic> doc,
    required String threadId,
    required String messageId,
  }) async {
    if ((doc['v'] ?? 1) != 2) return null;
    final cipherB64 = (doc['ciphertext'] ?? '').toString();
    final nonceB64 = (doc['nonce'] ?? '').toString();
    final macB64 = (doc['mac'] ?? '').toString();
    final sigB64 = (doc['sig'] ?? '').toString();
    final ts = (doc['timestampMs'] ?? 0).toString();
    if (cipherB64.isEmpty || nonceB64.isEmpty || macB64.isEmpty) return null;

    final pinnedEd =
        _peerKeysCache[peerId.trim().toUpperCase()]?['ed25519'] ?? '';
    final claimedEd = (doc['senderEdPub'] ?? '').toString();
    final verifyKeyB64 = pinnedEd.isNotEmpty ? pinnedEd : claimedEd;
    if (sigB64.isNotEmpty && verifyKeyB64.isNotEmpty) {
      try {
        final pub = SimplePublicKey(
          base64Decode(verifyKeyB64),
          type: KeyPairType.ed25519,
        );
        final sigPayload = utf8.encode(
          'MSG_V2|$threadId|$messageId|$ts|$nonceB64|$cipherB64|$macB64',
        );
        final valid = await _ed25519.verify(
          sigPayload,
          signature: Signature(base64Decode(sigB64), publicKey: pub),
        );
        if (!valid) return null;
      } catch (_) {
        return null;
      }
    }

    try {
      final sessionKey = await _deriveSessionKey(peerId);
      final aad = utf8.encode('$threadId|$messageId|$ts');
      final box = SecretBox(
        base64Decode(cipherB64),
        nonce: base64Decode(nonceB64),
        mac: Mac(base64Decode(macB64)),
      );
      final clear = await _aesGcm.decrypt(box, secretKey: sessionKey, aad: aad);
      return utf8.decode(clear);
    } catch (_) {
      return null;
    }
  }

  Future<String?> tryDecryptEnvelope({
    required String peerId,
    required Map<String, dynamic> envelope,
  }) async {
    if ((envelope['v'] ?? 1) != 2) return null;
    final threadId = (envelope['threadId'] ?? '').toString();
    final messageId = (envelope['messageId'] ?? '').toString();
    if (threadId.isEmpty || messageId.isEmpty) return null;
    return decryptFromPeer(
      peerId: peerId,
      doc: envelope,
      threadId: threadId,
      messageId: messageId,
    );
  }
}
