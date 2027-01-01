import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// خدمة التشفير المتقدمة لتطبيق الناصح
///
/// تستخدم:
/// - X25519 لتبادل المفاتيح
/// - Ed25519 للتوقيع الرقمي
/// - AES-GCM 256 للتشفير المتماثل
/// - HKDF لتوليد مفاتيح الجلسة
/// - Forward Secrecy مبسط (مفتاح فريد لكل رسالة)
class FriendCryptoService {
  FriendCryptoService._();
  static final FriendCryptoService instance = FriendCryptoService._();

  static const _storage = FlutterSecureStorage();
  static const _baseX25519Seed = 'elnaseh_x25519_seed_v1';
  static const _baseEd25519Seed = 'elnaseh_ed25519_seed_v1';
  static const _basePeerKeysPrefs = 'elnaseh_peer_pubkeys_v1';
  static const _baseRatchetStatePrefs = 'elnaseh_ratchet_state_v1';

  static const int _kMaxClockSkewMs = 5 * 60 * 1000;
  static const int _kSafetyNumberBytes = 16;
  static const int _kSeedLength = 32;

  /// الحد الأقصى لعدد العدادات المحفوظة لكل طرف (لمنع إعادة التشغيل).
  static const int _kMaxSeenCounts = 40;

  /// نافذة السماح للرسائل المتأخرة (خارج الترتيب).
  static const int _kMaxOutOfOrderWindow = 30;

  final X25519 _x25519 = X25519();
  final Ed25519 _ed25519 = Ed25519();
  final AesGcm _aesGcm = AesGcm.with256bits();

  String _accountScope = '';

  String get _kX25519Seed => _accountScope.isEmpty
      ? _baseX25519Seed
      : '${_baseX25519Seed}_$_accountScope';
  String get _kEd25519Seed => _accountScope.isEmpty
      ? _baseEd25519Seed
      : '${_baseEd25519Seed}_$_accountScope';
  String get _kPeerKeysPrefs => _accountScope.isEmpty
      ? _basePeerKeysPrefs
      : '${_basePeerKeysPrefs}_$_accountScope';
  String get _kRatchetStatePrefs => _accountScope.isEmpty
      ? _baseRatchetStatePrefs
      : '${_baseRatchetStatePrefs}_$_accountScope';

  SimpleKeyPair? _x25519Pair;
  SimpleKeyPair? _ed25519Pair;
  String? _myX25519PubB64;
  String? _myEd25519PubB64;

  final Map<String, Map<String, String>> _peerKeysCache = {};
  final Map<String, Map<String, dynamic>> _ratchetState = {};
  final Map<String, Set<int>> _seenRecvCounts = {};

  Future<void>? _initFuture;
  Future<void> _writeLock = Future<void>.value();

  // ---------------------------------------------------------------------------
  // Account scope binding
  // ---------------------------------------------------------------------------

  /// ربط الخدمة بنطاق حساب محدد (عزل مفاتيح الحسابات التجريبية).
  Future<void> bindAccountScope(String accountId) async {
    final normalized = accountId.trim().toUpperCase();
    if (normalized == _accountScope && _initFuture != null) return;

    // 🔧 FIX: ensureInitialized داخل القفل لتفادي race condition
    await _withWriteLock<void>(() async {
      _accountScope = normalized;
      _x25519Pair = null;
      _ed25519Pair = null;
      _myX25519PubB64 = null;
      _myEd25519PubB64 = null;
      _peerKeysCache.clear();
      _ratchetState.clear();
      _seenRecvCounts.clear();
      _initFuture = null;
      await _doInitialize();
    });
  }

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
          debugPrint(
              '[FriendCryptoService] invalid X25519 seed, regenerating: $e');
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
          debugPrint(
              '[FriendCryptoService] invalid Ed25519 seed, regenerating: $e');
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

    // --- Load ratchet state ---
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kRatchetStatePrefs);
      if (raw != null && raw.isNotEmpty) {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          decoded.forEach((peerKey, val) {
            if (val is Map) {
              final id = peerKey.toString().toUpperCase();
              final state = Map<String, dynamic>.from(val);
              _ratchetState[id] = state;
              final seenList = state['seenCounts'];
              if (seenList is List) {
                _seenRecvCounts[id] = seenList
                    .map((e) => _asInt(e, fallback: -1))
                    .where((n) => n >= 0)
                    .toSet();
              }
            }
          });
        }
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[FriendCryptoService] load ratchet failed: $e');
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
        if (targetKey != expectedTargetKey) return false;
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
      final oldX = existing?['x25519'] ?? '';

      final changedEd = oldEd.isNotEmpty &&
          ed25519PubB64.isNotEmpty &&
          oldEd != ed25519PubB64;
      final changedX = oldX.isNotEmpty &&
          x25519PubB64.isNotEmpty &&
          oldX != x25519PubB64;

      if ((changedEd || changedX) && !allowSilentRotate) {
        throw StateError('KEY_CHANGED_MITM_WARNING');
      }

      _peerKeysCache[id] = {
        'x25519': x25519PubB64,
        'ed25519': ed25519PubB64,
      };

      if (changedEd || changedX) {
        _ratchetState.remove(id);
        _seenRecvCounts.remove(id);
      }
    });

    if (persist) {
      await _persistPeerKeys();
      await _persistRatchetState();
    }
    return true;
  }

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

  Future<void> _persistRatchetState() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final serializable = <String, dynamic>{};
      _ratchetState.forEach((id, state) {
        final copy = Map<String, dynamic>.from(state);
        final seen = _seenRecvCounts[id];
        if (seen != null) {
          copy['seenCounts'] = seen.toList()..sort();
        }
        serializable[id] = copy;
      });
      await prefs.setString(_kRatchetStatePrefs, jsonEncode(serializable));
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[FriendCryptoService] persist ratchet failed: $e');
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

  Future<SecretKey> _deriveBaseKey(String peerId) async {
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

  Map<String, dynamic> _getOrCreateRatchet(String peerId) {
    final id = peerId.trim().toUpperCase();
    return _ratchetState.putIfAbsent(id, () {
      return {
        'sendCount': 0,
        'recvCount': 0,
        'maxRecvCount': -1,
        'lastSentAt': 0,
        'lastRecvAt': 0,
      };
    });
  }

  Future<SecretKey> _deriveMessageKey({
    required SecretKey baseKey,
    required int count,
    required String direction,
  }) async {
    final info = utf8.encode('elnaseh_msg_v3|$direction|$count');
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    return hkdf.deriveKey(
      secretKey: baseKey,
      nonce: utf8.encode('$count'),
      info: info,
    );
  }

  Future<void> _rotateSendKey(String peerId) async {
    await _withWriteLock<void>(() async {
      final ratchet = _getOrCreateRatchet(peerId);
      ratchet['sendCount'] = _asInt(ratchet['sendCount']) + 1;
      ratchet['lastSentAt'] = DateTime.now().millisecondsSinceEpoch;
    });
    await _persistRatchetState();
  }

  Future<void> _recordRecvCount(String peerId, int count) async {
    final id = peerId.trim().toUpperCase();
    await _withWriteLock<void>(() async {
      final ratchet = _getOrCreateRatchet(id);
      final prevMax = _asInt(ratchet['maxRecvCount'], fallback: -1);
      final seen = _seenRecvCounts.putIfAbsent(id, () => <int>{});
      seen.add(count);

      final nextMax = count > prevMax ? count : prevMax;
      final minKeep = nextMax - _kMaxOutOfOrderWindow;
      seen.removeWhere((n) => n < minKeep);

      if (seen.length > _kMaxSeenCounts) {
        final sorted = seen.toList()..sort();
        _seenRecvCounts[id] =
            sorted.skip(sorted.length - _kMaxSeenCounts).toSet();
      }

      ratchet['maxRecvCount'] = nextMax;
      ratchet['recvCount'] = _asInt(ratchet['recvCount']) + 1;
      ratchet['lastRecvAt'] = DateTime.now().millisecondsSinceEpoch;
    });
    await _persistRatchetState();
  }

  /// 🔧 FIX: لا تُنشئ حالة ratchet جديدة إذا لم تكن موجودة.
  bool _isReplayOrStaleCount(String peerId, int count) {
    if (count < 0) return true;
    final id = peerId.trim().toUpperCase();
    final ratchet = _ratchetState[id];
    if (ratchet == null) return false;
    final maxRecv = _asInt(ratchet['maxRecvCount'], fallback: -1);
    final seen = _seenRecvCounts[id];
    if (seen != null && seen.contains(count)) return true;
    if (maxRecv >= 0 && count < (maxRecv - _kMaxOutOfOrderWindow)) {
      return true;
    }
    return false;
  }

  // ---------------------------------------------------------------------------
  // Encryption
  // ---------------------------------------------------------------------------

  /// 🔧 FIX: نوع الإرجاع الصحيح `Future<Map<String, dynamic>>`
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

    final baseKey = await _deriveBaseKey(peerId);
    final ratchet = _getOrCreateRatchet(peerId);
    final sendCount = _asInt(ratchet['sendCount']);

    final sessionKey = await _deriveMessageKey(
      baseKey: baseKey,
      count: sendCount,
      direction: 'send',
    );

    final nonce = _aesGcm.newNonce();
    final aad = utf8.encode('$threadId|$messageId|$timestampMs|$sendCount');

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
      'MSG_V3|$threadId|$messageId|$timestampMs|$sendCount|'
      '$nonceB64|$cipherB64|$macB64|$senderX|$senderEd',
    );
    final sig = await _ed25519.sign(sigPayload, keyPair: edPair);

    await _rotateSendKey(peerId);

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
      'ratchetCount': sendCount,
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
    if (v is Map) {
      final ms = v['_seconds'] ?? v['seconds'];
      if (ms is int) return ms * 1000;
    }
    try {
      final dynamic ts = v;
      if (ts.millisecondsSinceEpoch is int) {
        return ts.millisecondsSinceEpoch as int;
      }
    } catch (_) {}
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

    if (v == 3 && sigB64.isEmpty) return null;

    final tsRaw = doc['timestampMs'];
    if (tsRaw == null) return null;
    final tsInt = _asInt(tsRaw, fallback: 0);
    if (tsInt <= 0) return null;
    final tsStr = tsInt.toString();

    if (cipherB64.isEmpty || nonceB64.isEmpty || macB64.isEmpty) return null;

    final now = DateTime.now().millisecondsSinceEpoch;
    if ((now - tsInt).abs() > _kMaxClockSkewMs) {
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

    final ratchetCount = _asInt(doc['ratchetCount'], fallback: 0);
    if (v == 3 && _isReplayOrStaleCount(id, ratchetCount)) {
      return null;
    }

    if (sigB64.isNotEmpty) {
      try {
        final pub = SimplePublicKey(
          base64Decode(verifyKeyB64),
          type: KeyPairType.ed25519,
        );

        final String sigString = v == 3
            ? 'MSG_V3|$threadId|$messageId|$tsStr|$ratchetCount|'
                '$nonceB64|$cipherB64|$macB64|$claimedX|$claimedEd'
            : 'MSG_V2|$threadId|$messageId|$tsStr|'
                '$nonceB64|$cipherB64|$macB64';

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
      final baseKey = await _deriveBaseKey(peerId);
      // 🔧 FIX: v==2 يستخدم المفتاح الأساسي مباشرة، v==3 يستخدم ratchetCount
      final SecretKey sessionKey;
      if (v == 3) {
        sessionKey = await _deriveMessageKey(
          baseKey: baseKey,
          count: ratchetCount,
          direction: 'send',
        );
      } else {
        sessionKey = baseKey;
      }

      final String aadStr;
      if (v == 3) {
        aadStr = '$threadId|$messageId|$tsStr|$ratchetCount';
      } else {
        aadStr = '$threadId|$messageId|$tsStr';
      }
      final aad = utf8.encode(aadStr);

      final box = SecretBox(
        base64Decode(cipherB64),
        nonce: base64Decode(nonceB64),
        mac: Mac(base64Decode(macB64)),
      );
      final clear =
          await _aesGcm.decrypt(box, secretKey: sessionKey, aad: aad);

      if (v == 3) {
        await _recordRecvCount(id, ratchetCount);
      }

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

  // ---------------------------------------------------------------------------
  // Reset / Cleanup
  // ---------------------------------------------------------------------------

  Future<void> resetRatchet(String peerId) async {
    final id = peerId.trim().toUpperCase();
    _ratchetState.remove(id);
    _seenRecvCounts.remove(id);
    await _persistRatchetState();
  }

  Future<void> resetAll() async {
    _peerKeysCache.clear();
    _ratchetState.clear();
    _seenRecvCounts.clear();
    try {
      await _storage.delete(key: _kX25519Seed);
      await _storage.delete(key: _kEd25519Seed);
    } catch (_) {}
    _x25519Pair = null;
    _ed25519Pair = null;
    _myX25519PubB64 = null;
    _myEd25519PubB64 = null;
    _initFuture = null;
    await _persistPeerKeys();
    await _persistRatchetState();
  }
}
