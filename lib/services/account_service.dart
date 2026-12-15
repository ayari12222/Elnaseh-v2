import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../models/user_account.dart';

class AccountService {
  AccountService._();
  static final AccountService instance = AccountService._();

  static const String _accountKey = 'elnaseh_single_user_account_v1';
  static const String _deviceLockKey = 'elnaseh_device_lock_id_v1';
  static const String _failedAttemptsKey = 'elnaseh_failed_pin_attempts_v1';
  static const String _lockedUntilKey = 'elnaseh_locked_until_v1';

  static const int _maxFailedAttempts = 5;
  static const Duration _lockDuration = Duration(minutes: 5);

  final FlutterSecureStorage _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  UserAccount? _cachedAccount;
  UserAccount? get currentAccount => _cachedAccount;

  // ============================================================
  // LOAD
  // ============================================================
  Future<UserAccount?> loadExistingAccount() async {
    if (_cachedAccount != null) return _cachedAccount;

    final rawJson = await _storage.read(key: _accountKey);
    if (rawJson == null || rawJson.trim().isEmpty) return null;

    final account = UserAccount.fromJson(rawJson);
    _cachedAccount = account;
    return account;
  }

  // ============================================================
  // CREATE (مرة واحدة فقط)
  // ============================================================
  Future<UserAccount> createAccountOnce({
    required String displayName,
    required String pin,
    String? avatarBase64, // ✅ جديد: صورة الحساب
  }) async {
    final existing = await loadExistingAccount();
    if (existing != null) return existing;

    final cleanedName = displayName.trim();
    final cleanedPin = pin.trim();

    if (cleanedName.isEmpty) {
      throw ArgumentError('اسم الحساب مطلوب');
    }
    if (!isValidPin(cleanedPin)) {
      throw ArgumentError('الرقم السري يجب أن يتكون من 4 إلى 6 أرقام');
    }

    final deviceLockId = await _getOrCreateDeviceLockId();
    final salt = _randomCode(16);
    final hash = await _hashPin(cleanedPin, salt); // ✅ PBKDF2
    final now = DateTime.now();

    final account = UserAccount(
      userId: _generateUniqueUserId(),
      displayName: cleanedName,
      deviceLockId: deviceLockId,
      pinHash: hash,
      pinSalt: salt,
      avatarBase64: avatarBase64 ?? '',
      createdAt: now,
      updatedAt: now,
    );

    await _storage.write(key: _accountKey, value: account.toJson());
    _cachedAccount = account;
    return account;
  }

  // ============================================================
  // VERIFY PIN (مع Rate Limiting)
  // ============================================================
  Future<PinVerifyResult> verifyPin(String pin) async {
    // 1) هل الحساب مقفل؟
    final lockedUntilStr = await _storage.read(key: _lockedUntilKey);
    if (lockedUntilStr != null) {
      final lockedUntil = DateTime.tryParse(lockedUntilStr);
      if (lockedUntil != null && DateTime.now().isBefore(lockedUntil)) {
        final remaining = lockedUntil.difference(DateTime.now());
        return PinVerifyResult.locked(remaining);
      } else {
        await _storage.delete(key: _lockedUntilKey);
        await _storage.write(key: _failedAttemptsKey, value: '0');
      }
    }

    final account = await loadExistingAccount();
    if (account == null) return const PinVerifyResult.noAccount();
    if (account.pinHash.isEmpty || account.pinSalt.isEmpty) {
      return const PinVerifyResult.success();
    }

    final candidateHash = await _hashPin(pin.trim(), account.pinSalt);

    if (candidateHash == account.pinHash) {
      await _storage.write(key: _failedAttemptsKey, value: '0');
      return const PinVerifyResult.success();
    }

    // فشل → زد العداد
    final attemptsStr = await _storage.read(key: _failedAttemptsKey) ?? '0';
    final attempts = (int.tryParse(attemptsStr) ?? 0) + 1;

    if (attempts >= _maxFailedAttempts) {
      final until = DateTime.now().add(_lockDuration);
      await _storage.write(key: _lockedUntilKey, value: until.toIso8601String());
      await _storage.write(key: _failedAttemptsKey, value: '0');
      return PinVerifyResult.locked(_lockDuration);
    }

    await _storage.write(key: _failedAttemptsKey, value: attempts.toString());
    return PinVerifyResult.wrong(remainingAttempts: _maxFailedAttempts - attempts);
  }

  /// نسخة مبسطة للتوافق مع الكود القديم
  Future<bool> verifyPinSimple(String pin) async {
    final result = await verifyPin(pin);
    return result.status == PinVerifyStatus.success;
  }

  // ============================================================
  // UPDATE
  // ============================================================
  Future<UserAccount?> updateDisplayName(String newDisplayName) async {
    final current = await loadExistingAccount();
    if (current == null) return null;

    final cleaned = newDisplayName.trim();
    if (cleaned.isEmpty) return current;

    final updated = current.copyWith(
      displayName: cleaned,
      updatedAt: DateTime.now(),
    );

    await _storage.write(key: _accountKey, value: updated.toJson());
    _cachedAccount = updated;
    return updated;
  }

  Future<UserAccount?> updateAvatar(String? avatarBase64) async {
    final current = await loadExistingAccount();
    if (current == null) return null;

    final updated = current.copyWith(
      avatarBase64: avatarBase64 ?? '',
      updatedAt: DateTime.now(),
    );

    await _storage.write(key: _accountKey, value: updated.toJson());
    _cachedAccount = updated;
    return updated;
  }

  /// تغيير الـ PIN (يتطلب الـ PIN الحالي)
  Future<bool> changePin({
    required String currentPin,
    required String newPin,
  }) async {
    final account = await loadExistingAccount();
    if (account == null) return false;

    // التحقق من الحالي
    final currentHash = await _hashPin(currentPin.trim(), account.pinSalt);
    if (currentHash != account.pinHash) return false;

    if (!isValidPin(newPin.trim())) return false;

    final newSalt = _randomCode(16);
    final newHash = await _hashPin(newPin.trim(), newSalt);

    final updated = account.copyWith(
      pinHash: newHash,
      pinSalt: newSalt,
      updatedAt: DateTime.now(),
    );

    await _storage.write(key: _accountKey, value: updated.toJson());
    _cachedAccount = updated;
    return true;
  }

  // ============================================================
  // VALIDATION
  // ============================================================
  bool isValidPin(String pin) {
    return RegExp(r'^\d{4,6}$').hasMatch(pin.trim());
  }

  // ============================================================
  // PRIVATE HELPERS
  // ============================================================

  /// ✅ PBKDF2 بدلاً من SHA-256 (أقوى ضد brute-force)
  Future<String> _hashPin(String pin, String salt) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: 100000,
      bits: 256,
    );

    final key = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(pin)),
      nonce: utf8.encode(salt),
    );

    final bytes = await key.extractBytes();
    return base64Encode(bytes);
  }

  Future<String> _getOrCreateDeviceLockId() async {
    final existingLock = await _storage.read(key: _deviceLockKey);
    if (existingLock != null && existingLock.isNotEmpty) {
      return existingLock;
    }

    final newLock = 'DEV-${_randomCode(10)}';
    await _storage.write(key: _deviceLockKey, value: newLock);
    return newLock;
  }

  String _generateUniqueUserId() {
    return 'NS-${_randomCode(6)}';
  }

  String _randomCode(int length) {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rand = Random.secure();
    return List.generate(length, (_) => chars[rand.nextInt(chars.length)]).join();
  }

  /// مسح الحساب (للاختبار فقط)
  Future<void> clearAccount() async {
    await _storage.delete(key: _accountKey);
    await _storage.delete(key: _failedAttemptsKey);
    await _storage.delete(key: _lockedUntilKey);
    _cachedAccount = null;
  }
}

// ============================================================
// PinVerifyResult
// ============================================================
enum PinVerifyStatus { success, wrong, locked, noAccount }

class PinVerifyResult {
  final PinVerifyStatus status;
  final int remainingAttempts;
  final Duration lockDuration;

  const PinVerifyResult._(
    this.status, {
    this.remainingAttempts = 0,
    this.lockDuration = Duration.zero,
  });

  const PinVerifyResult.success() : this._(PinVerifyStatus.success);
  const PinVerifyResult.noAccount() : this._(PinVerifyStatus.noAccount);

  PinVerifyResult.wrong({required int remainingAttempts})
      : this._(PinVerifyStatus.wrong, remainingAttempts: remainingAttempts);

  PinVerifyResult.locked(Duration d)
      : this._(PinVerifyStatus.locked, lockDuration: d);

  bool get isSuccess => status == PinVerifyStatus.success;
}
