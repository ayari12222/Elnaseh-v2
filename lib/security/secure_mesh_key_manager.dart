import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SecureMeshKeyManager {
  static const _secKeyName = 'elnaseh_mesh_master_key_v1';
  static const _legacyKey = 'pairedMeshKey';
  static final _rng = Random.secure();
  static const _storage = FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  static Timer? _clipTimer;
  static String? _copiedValue;

  static String generateRawKey() {
    final bytes = List<int>.generate(32, (_) => _rng.nextInt(256));
    return base64UrlEncode(bytes);
  }

  static String? deriveMasterKey(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return null;
    String c = t;
    final uri = Uri.tryParse(t);
    if (uri != null && uri.queryParameters['key'] != null) {
      c = uri.queryParameters['key']!.trim();
    } else if (t.contains('key=')) {
      final idx = t.indexOf('key=') + 4;
      final rest = t.substring(idx);
      final amp = rest.indexOf('&');
      c = (amp == -1 ? rest : rest.substring(0, amp)).trim();
    }
    if (c.length < 16) return null;
    try {
      final b = base64Url.decode(base64Url.normalize(c));
      if (b.length == 32) return base64Encode(b);
    } catch (_) {}
    final d = Hmac(sha256, utf8.encode('elnaseh:kdf:v1'))
        .convert(utf8.encode('elnaseh:master:$c'))
        .bytes;
    return base64Encode(d);
  }

  static bool isValidMasterKey(String k) {
    try {
      return base64.decode(base64.normalize(k.trim())).length == 32;
    } catch (_) {
      return false;
    }
  }

  static String fingerprintOf(String masterKey) {
    final hex = Hmac(sha256, utf8.encode(masterKey.trim()))
        .convert(utf8.encode('elnaseh:fp:96bit:v1'))
        .toString()
        .toUpperCase()
        .substring(0, 24);
    return [
      for (int i = 0; i < 24; i += 4) hex.substring(i, i + 4),
    ].join('-');
  }

  static String channelIdOf(String masterKey) {
    final hex = Hmac(sha256, utf8.encode(masterKey.trim()))
        .convert(utf8.encode('elnaseh:ch:v1'))
        .toString();
    return 'elnaseh_g_${hex.substring(0, 24)}';
  }

  static Future<String?> loadKey() async {
    try {
      final saved = (await _storage.read(key: _secKeyName))?.trim();
      if (saved != null && isValidMasterKey(saved)) return saved;

      final prefs = await SharedPreferences.getInstance();
      final old = (prefs.getString(_legacyKey) ?? '').trim();
      if (old.isNotEmpty) {
        final k = deriveMasterKey(old) ?? old;
        await prefs.remove(_legacyKey);
        if (isValidMasterKey(k)) {
          await _storage.write(key: _secKeyName, value: k);
          return k;
        }
      }
    } catch (_) {}
    return null;
  }

  static Future<void> saveKey(String masterKey) async {
    final k = masterKey.trim();
    if (!isValidMasterKey(k)) {
      throw ArgumentError('المفتاح غير صالح أو قصير');
    }
    await _storage.write(key: _secKeyName, value: k);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_legacyKey);
  }

  static Future<void> clearKey() async {
    await _storage.delete(key: _secKeyName);
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_legacyKey);
  }

  static Future<void> copyWithAutoClear(
    String text, {
    Duration ttl = const Duration(seconds: 20),
  }) async {
    if (text.isEmpty) return;
    _clipTimer?.cancel();
    _copiedValue = text;
    await Clipboard.setData(ClipboardData(text: text));
    _clipTimer = Timer(ttl, () async {
      final expected = _copiedValue;
      _clipTimer = null;
      if (expected == null) return;
      // ✅ التعديل: kTextPlain بدلاً من textPlain
      final cur = (await Clipboard.getData(Clipboard.kTextPlain))?.text;
      if (cur == expected) {
        await Clipboard.setData(const ClipboardData(text: ''));
        _copiedValue = null;
      }
    });
  }

  static void disposeClipboardTimer() {
    _clipTimer?.cancel();
    _clipTimer = null;
    _copiedValue = null;
  }
}
