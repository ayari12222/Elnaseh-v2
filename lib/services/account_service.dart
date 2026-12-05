import 'dart:convert';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../models/user_account.dart';

class AccountService {
  AccountService._();
  static final AccountService instance = AccountService._();

  static const String _accountKey = 'elnaseh_single_user_account_v1';
  static const String _deviceLockKey = 'elnaseh_device_lock_id_v1';

  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  UserAccount? _cachedAccount;

  UserAccount? get currentAccount => _cachedAccount;

  Future<UserAccount?> loadExistingAccount() async {
    if (_cachedAccount != null) return _cachedAccount;

    final rawJson = await _storage.read(key: _accountKey);
    if (rawJson == null || rawJson.trim().isEmpty) {
      return null;
    }

    final account = UserAccount.fromJson(rawJson);
    _cachedAccount = account;
    return account;
  }

  /// إنشاء حساب واحد فقط لهذا الهاتف مع اسم الحساب والرقم السري
  Future<UserAccount> createAccountOnce({
    required String displayName,
    required String pin,
  }) async {
    final existing = await loadExistingAccount();
    if (existing != null) {
      return existing;
    }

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
    final hash = _hashPin(cleanedPin, salt);
    final now = DateTime.now();

    final account = UserAccount(
      userId: _generateUniqueUserId(),
      displayName: cleanedName,
      deviceLockId: deviceLockId,
      pinHash: hash,
      pinSalt: salt,
      createdAt: now,
      updatedAt: now,
    );

    await _storage.write(key: _accountKey, value: account.toJson());
    _cachedAccount = account;
    return account;
  }

  /// التحقق من صحة الرقم السري المدخل
  Future<bool> verifyPin(String pin) async {
    final account = await loadExistingAccount();
    if (account == null) return false;
    if (account.pinHash.isEmpty || account.pinSalt.isEmpty) return true;

    final candidateHash = _hashPin(pin.trim(), account.pinSalt);
    return candidateHash == account.pinHash;
  }

  /// تحديث اسم الحساب فقط مع بقاء المعرّف والرقم السري ثابتين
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

  bool isValidPin(String pin) {
    return RegExp(r'^\d{4,6}$').hasMatch(pin.trim());
  }

  String _hashPin(String pin, String salt) {
    final bytes = utf8.encode('$salt:$pin');
    return sha256.convert(bytes).toString();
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
}
