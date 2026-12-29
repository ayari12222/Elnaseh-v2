import 'dart:async';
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

  /// النافذة الزمنية المقبولة للرسائل (5 دقائق).
  static const int _kMaxClockSkewMs = 5 * 60 * 1000;

  /// حجم رقم الأمان بالبايت (16 بايت = 128 بت).
  static const int _kSafetyNumberBytes = 16;

  /// طول بذرة المفتاح (بايت) لكل من X25519 و Ed25519.
  static const int _kSeedLength = 32;

  final X25519 _x25519 = X25519();
  final Ed25519 _ed25519 = Ed25519();
  final AesGcm _aesGcm = AesGcm.with256bits();

  SimpleKeyPair? _x25519Pair;
  SimpleKeyPair? _ed25519Pair;
  String? _myX25519PubB64;
  String? _myEd25519PubB64;

  final Map<String, Map<String, String>> _peerKeysCache = {};

  /// يمنع تشغيل `ensureInitialized` مرتين بالتوازي.
  Future<void>? _initFuture;

  /// قفل بسيط لعمليات الكتابة على `_peerKeysCache`.
  Future<void> _writeLock = Future<void>.value();

  // ---------------------------------------------------------------------------
  // Secure storage helpers
  // ---------------------------------------------------------------------------

  Future<String?> _readSecret(String key) async {
    try {
      final v = await _storage.read(key: key);
      if (v != null && v.isNotEmpty) return v;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[FriendCryptoService] secure read failed: $e');
      }
    }
    return null;
  }

  Future<void> _writeSecret(String key, String value) async {
    try {
      await _storage.write(key: key, value: value);
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[FriendCryptoService] secure write failed: $e');
      }
      rethrow;
    }
  }

  // ---------------------------------------------------------------------------
  // Initialization
  // ---------------------------------------------------------------------------

  Future<void> ensureInitialized() {
    return _initFuture ??= _doInitialize();
  }

  Future<void> _doInitialize() async {
    // --- X25519 ---
    final savedX = await _readSecret(_kX25519Seed);
    SimpleKeyPair? loadedX;
    if (savedX != null && savedX.isNotEmpty) {
      try {
        final bytes = base64Decode(savedX);
        if (bytes.length == _kSeedLength) {
          loadedX = await _x25519.newKeyPairFromSeed(bytes);
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[FriendCryptoService] invalid X25519 seed, regenerating: $e');
        }
      }
    }
    if (loadedX == null) {
      loadedX = await _x25519.newKeyPair();
      final extracted = await loadedX.extract();
      await _writeSecret(_kX25519Seed, base64Encode(extracted.bytes));
    }
    _x25519Pair = loadedX;
    final xPub = await loadedX.extractPublicKey();
    _myX25519PubB64 = base64Encode(xPub.bytes);

    // --- Ed25519 ---
    final savedEd = await _readSecret(_kEd25519Seed);
    SimpleKeyPair? loadedEd;
    if (savedEd != null && savedEd.isNotEmpty) {
      try {
        final bytes = base64Decode(savedEd);
        if (bytes.length == _kSeedLength) {
          loadedEd = await _ed25519.newKeyPairFromSeed(bytes);
        }
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[FriendCryptoService] invalid Ed25519 seed, regenerating: $e');
        }
      }
    }
    if (loadedEd == null) {
      loadedEd = await _ed25519.newKeyPair();
      final extracted = await loadedEd.extract();
      await _writeSecret(_kEd25519Seed, base64Encode(extracted.bytes));
    }
    _ed25519Pair = loadedEd;
    final edPub = await loadedEd.extractPublicKey();
    _myEd25519PubB64 = base64Encode(edPub.bytes);

    // --- Load cached peer keys ---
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
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[FriendCryptoService] load peers failed: $e');
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Public key getters
  // ---------------------------------------------------------------------------

  String get myX25519PublicKeyB64 {
    final v = _myX25519PubB64;
    if (v == null) {
      throw StateError('NOT_INITIALIZED: call ensureInitialized() first');
    }
    return v;
  }

  String get myEd25519PublicKeyB64 {
    final v = _myEd25519PubB64;
    if (v == null) {
      throw StateError('NOT_INITIALIZED: call ensureInitialized() first');
    }
    return v;
  }

  // ---------------------------------------------------------------------------
  // Handshake
  // ---------------------------------------------------------------------------

  Future<String> signHandshake({
    required String fromId,
    required String targetKey,
  }) async {
    await ensureInitialized();
    final edPair = _ed25519Pair;
    if (edPair == null) {
      throw StateError('NOT_INITIALIZED: Ed25519 key pair is missing');
    }

    final payload = utf8.encode(
      'HANDSHAKE|${fromId.toUpperCase()}|$targetKey|'
      '$myX25519PublicKeyB64|$myEd25519PublicKeyB64',
    );
    final sig = await _ed25519.sign(payload, keyPair: edPair);
    return base64Encode(sig.bytes);
  }

  Future<bool> verifyHandshake({
    required String fromId,
    required String targetKey,
    required String x25519PubB64,
    required String ed25519PubB64,
    required String sigB64,
    String? expectedTargetKey,
  }) async {
    try {
      final pub = SimplePublicKey(
        base64Decode(ed25519PubB64),
        type: KeyPairType.ed25519,
      );
      final payload = utf8.encode(
        'HANDSHAKE|${fromId.toUpperCase()}|$targetKey|'
        '$x25519PubB64|$ed25519PubB64',
      );
      final ok = await _ed25519.verify(
        payload,
        signature: Signature(base64Decode(sigB64), publicKey: pub),
      );
      if (!ok) return false;

      if (expectedTargetKey != null && expectedTargetKey.isNotEmpty) {
        await ensureInitialized();
        if (targetKey != expectedTargetKey &&
            targetKey != myX25519PublicKeyB64) {
          return false;
        }
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  // ---------------------------------------------------------------------------
  // Peer keys management
  // ---------------------------------------------------------------------------

  Future<bool> savePeerKeys({
    required String peerId,
    required String x25519PubB64,
    required String ed25519PubB64,
    bool allowSilentRotate = false,
    bool persist = true,
  }) async {
    await ensureInitialized();
    final id = peerId.trim().toUpperCase();
    if (id.isEmpty || x25519PubB64.isEmpty) return false;

    await _withWriteLock<void>(() async {
      final existing = _peerKeysCache[id];
      final oldEd = existing?['ed25519'] ?? '';

      final changed = oldEd.isNotEmpty &&
          ed25519PubB64.isNotEmpty &&
          oldEd != ed25519PubB64;

      if (changed && !allowSilentRotate) {
        throw StateError('KEY_CHANGED_MITM_WARNING');
      }

      if (changed && kDebugMode) {
        debugPrint('[FriendCryptoService] Silent key rotation for $id');
      }

      _peerKeysCache[id] = {
        'x25519': x25519PubB64,
        'ed25519': ed25519PubB64,
      };
    });

    if (persist) {
      await _persistPeerKeys();
    }
    return true;
  }

  /// قفل كتابة آمن: يضمن تسلسل العمليات ولا يترك القفل معلقاً عند الفشل.
  Future<T> _withWriteLock<T>(Future<T> Function() action) async {
    final previous = _writeLock;
    final completer = Completer<void>();
    _writeLock = completer.future;
    try {
      await previous;
      return await action();
    } finally {
      completer.complete();
    }
  }

  Future<void> _persistPeerKeys() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_kPeerKeysPrefs, jsonEncode(_peerKeysCache));
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[FriendCryptoService] persist peers failed: $e');
      }
    }
  }

  bool hasPeerSessionKey(String peerId) {
    final k = _peerKeysCache[peerId.trim().toUpperCase()];
    return k != null &&
        (k['x25519'] ?? '').isNotEmpty &&
        (k['ed25519'] ?? '').isNotEmpty;
  }

  Future<String> safetyNumberFor(String peerId) async {
    await ensureInitialized();
    final peer = _peerKeysCache[peerId.trim().toUpperCase()];
    final peerX = peer?['x25519'] ?? '';
    if (peerX.isEmpty) return 'غير متوفر';

    final pair = [myX25519PublicKeyB64, peerX]..sort();
    final hash = await Sha256().hash(utf8.encode(pair.join(':')));
    final hex = hash.bytes
        .take(_kSafetyNumberBytes)
        .map((b) => b.toRadixString(16).padLeft(2, '0'))
        .join()
        .toUpperCase();
    return hex
        .replaceAllMapped(RegExp(r'.{4}'), (m) => '${m.group(0)} ')
        .trim();
  }

  // ---------------------------------------------------------------------------
  // Key derivation
  // ---------------------------------------------------------------------------

  Future<SecretKey> _deriveSessionKey(String peerId) async {
    await ensureInitialized();
    final xPair = _x25519Pair;
    if (xPair == null) {
      throw StateError('NOT_INITIALIZED: X25519 key pair is missing');
    }

    final peer = _peerKeysCache[peerId.trim().toUpperCase()];
    final peerX = peer?['x25519'] ?? '';
    if (peerX.isEmpty) throw StateError('NO_PEER_KEY');

    final remotePub = SimplePublicKey(
      base64Decode(peerX),
      type: KeyPairType.x25519,
    );
    final sharedSecret = await _x25519.sharedSecretKey(
      keyPair: xPair,
      remotePublicKey: remotePub,
    );

    final infoIds = [myX25519PublicKeyB64, peerX]..sort();
    final salt = utf8.encode(infoIds.join('|'));
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);

    return hkdf.deriveKey(
      secretKey: sharedSecret,
      nonce: salt,
      info: utf8.encode('elnaseh_e2ee_v3|${infoIds.join('|')}'),
    );
  }

  // ---------------------------------------------------------------------------
  // Encryption
  // ---------------------------------------------------------------------------

  Future<Map<String, dynamic>> encryptForPeer({
    required String peerId,
    required String plaintext,
    required String threadId,
    required String messageId,
    required int timestampMs,
  }) async {
    await ensureInitialized();
    final edPair = _ed25519Pair;
    if (edPair == null) {
      throw StateError('NOT_INITIALIZED: Ed25519 key pair is missing');
    }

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
    final senderX = myX25519PublicKeyB64;
    final senderEd = myEd25519PublicKeyB64;

    final sigPayload = utf8.encode(
      'MSG_V3|$threadId|$messageId|$timestampMs|'
      '$nonceB64|$cipherB64|$macB64|$senderX|$senderEd',
    );
    final sig = await _ed25519.sign(sigPayload, keyPair: edPair);

    return <String, dynamic>{
      'v': 3,
      'ciphertext': cipherB64,
      'nonce': nonceB64,
      'mac': macB64,
      'sig': base64Encode(sig.bytes),
      'senderEdPub': senderEd,
      'senderX25519': senderX,
      'threadId': threadId,
      'messageId': messageId,
      'timestampMs': timestampMs,
    };
  }

  // ---------------------------------------------------------------------------
  // Decryption
  // ---------------------------------------------------------------------------

  /// تحويل آمن لأي قيمة JSON إلى int.
  int _asInt(dynamic v, {int fallback = 0}) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    if (v is String) return int.tryParse(v) ?? fallback;
    return fallback;
  }

  Future<String?> decryptFromPeer({
    required String peerId,
    required Map<String, dynamic> doc,
    required String threadId,
    required String messageId,
  }) async {
    await ensureInitialized();

    final v = _asInt(doc['v'], fallback: 1);
    if (v != 2 && v != 3) return null;

    final cipherB64 = (doc['ciphertext'] ?? '').toString();
    final nonceB64 = (doc['nonce'] ?? '').toString();
    final macB64 = (doc['mac'] ?? '').toString();
    final sigB64 = (doc['sig'] ?? '').toString();

    // timestampMs يجب أن يكون موجوداً ومطابقاً لما استُخدم في AAD.
    final tsRaw = doc['timestampMs'];
    if (tsRaw == null) return null;
    final tsStr = tsRaw.toString();
    final tsInt = int.tryParse(tsStr);
    if (tsInt == null) return null;

    if (cipherB64.isEmpty || nonceB64.isEmpty || macB64.isEmpty) return null;

    final now = DateTime.now().millisecondsSinceEpoch;
    if (tsInt <= 0 || (now - tsInt).abs() > _kMaxClockSkewMs) {
      return null;
    }

    final id = peerId.trim().toUpperCase();
    final pinned = _peerKeysCache[id];
    final pinnedEd = pinned?['ed25519'] ?? '';
    final pinnedX = pinned?['x25519'] ?? '';

    final claimedEd = (doc['senderEdPub'] ?? '').toString();
    final claimedX = (doc['senderX25519'] ?? '').toString();

    final verifyKeyB64 = pinnedEd.isNotEmpty ? pinnedEd : claimedEd;
    if (verifyKeyB64.isEmpty) return null;

    if (pinnedEd.isNotEmpty && claimedEd.isNotEmpty && claimedEd != pinnedEd) {
      return null;
    }
    if (pinnedX.isNotEmpty && claimedX.isNotEmpty && claimedX != pinnedX) {
      return null;
    }

    if (sigB64.isNotEmpty) {
      try {
        final pub = SimplePublicKey(
          base64Decode(verifyKeyB64),
          type: KeyPairType.ed25519,
        );

        final String sigString;
        if (v == 3) {
          sigString = 'MSG_V3|$threadId|$messageId|$tsStr|'
              '$nonceB64|$cipherB64|$macB64|$claimedX|$claimedEd';
        } else {
          sigString = 'MSG_V2|$threadId|$messageId|$tsStr|'
              '$nonceB64|$cipherB64|$macB64';
        }

        final valid = await _ed25519.verify(
          utf8.encode(sigString),
          signature: Signature(base64Decode(sigB64), publicKey: pub),
        );
        if (!valid) return null;
      } catch (_) {
        return null;
      }
    }

    try {
      final sessionKey = await _deriveSessionKey(peerId);
      final aad = utf8.encode('$threadId|$messageId|$tsStr');
      final box = SecretBox(
        base64Decode(cipherB64),
        nonce: base64Decode(nonceB64),
        mac: Mac(base64Decode(macB64)),
      );
      final clear =
          await _aesGcm.decrypt(box, secretKey: sessionKey, aad: aad);
      return utf8.decode(clear);
    } catch (_) {
      return null;
    }
  }

  Future<String?> tryDecryptEnvelope({
    required String peerId,
    required Map<String, dynamic> envelope,
  }) async {
    final v = _asInt(envelope['v'], fallback: 1);
    if (v != 2 && v != 3) return null;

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
