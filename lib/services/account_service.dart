// ============================================================================
// ELNASEH - ACCOUNT SERVICE (FINAL - NO MAIN.DART CHANGES NEEDED)
// ============================================================================
// - Self-initializing (لا يحتاج استدعاء من main.dart)
// - Auto-lock via internal WidgetsBindingObserver (لا يحتاج تعديل main.dart)
// - PBKDF2-SHA256 (200,000) + Salt 32 bytes
// - HMAC-SHA256 Integrity (Anti-Tamper)
// - Constant-Time Compare
// - Rate Limiting (5د → 15د → 1س → 24س)
// - Audit Log (100 entries)
// - PIN only (NO BIOMETRIC)
// - PIN: 6+ chars, letters+digits, reject simple patterns
// - Avatar required (max 2MB)
// - Integrity check on load & verify
// ============================================================================

import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart' as crypto;
import 'package:cryptography/cryptography.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

// ============================================================================
// SECURITY CONFIG
// ============================================================================

class SecurityConfig {
  SecurityConfig._();

  // PIN Policy
  static const int minPinLength = 6;
  static const int maxPinLength = 32;
  static const bool requireLetters = true;
  static const bool requireDigits = true;
  static const bool forbidRepeatedChars = true;
  static const bool forbidSequential = true;

  // Name Policy
  static const int minNameLength = 2;
  static const int maxNameLength = 40;

  // Avatar Policy
  static const int maxAvatarBytes = 2 * 1024 * 1024;

  // Crypto
  static const int pbkdf2Iterations = 200000;
  static const int saltLengthBytes = 32;
  static const int aesKeyLengthBits = 256;

  // Rate Limiting
  static const int maxAttemptsBeforeLock = 5;
  static const List<int> lockDurationsSeconds = [
    300,    // 5 دقائق
    900,    // 15 دقيقة
    3600,   // 1 ساعة
    86400,  // 24 ساعة
  ];

  // Session
  static const int autoLockAfterMinutes = 5;

  // Storage Keys
  static const String accountKey = 'elnaseh_account_v2';
  static const String deviceLockKey = 'elnaseh_device_lock_v2';
  static const String failedAttemptsKey = 'elnaseh_failed_attempts_v2';
  static const String lockStateKey = 'elnaseh_lock_state_v2';
  static const String lockLevelKey = 'elnaseh_lock_level_v2';
  static const String auditLogKey = 'elnaseh_audit_log_v2';

  // Audit Log
  static const int maxAuditLogEntries = 100;
}

// ============================================================================
// EXCEPTIONS
// ============================================================================

class SecurityException implements Exception {
  final String code;
  final String message;
  final Object? cause;

  const SecurityException(this.code, this.message, {this.cause});

  @override
  String toString() => 'SecurityException[$code]: $message';
}

class IntegrityException extends SecurityException {
  IntegrityException(String message) : super('INTEGRITY', message);
}

// ============================================================================
// ENUMS
// ============================================================================

enum PinVerifyStatus {
  success,
  wrong,
  locked,
  noAccount,
  noPin,
  integrityFailed,
}

enum AccountCreateError {
  none,
  emptyName,
  nameTooShort,
  nameTooLong,
  nameInvalid,
  emptyPin,
  pinTooShort,
  pinTooLong,
  pinNeedsLetters,
  pinNeedsDigits,
  pinTooSimple,
  avatarMissing,
  avatarTooLarge,
  invalidAvatarFormat,
  unknown,
}

enum AuditEventType {
  accountCreated,
  accountDeleted,
  pinVerified,
  pinFailed,
  pinChanged,
  accountLocked,
  accountUnlocked,
  integrityFailed,
  sessionUnlocked,
  sessionLocked,
  sessionAutoLocked,
}

// ============================================================================
// MODELS
// ============================================================================

class UserAccount {
  final String userId;
  final String displayName;
  final String deviceLockId;
  final String pinHash;
  final String pinSalt;
  final String avatarBase64;
  final DateTime createdAt;
  final DateTime updatedAt;
  final String integrityTag;

  const UserAccount({
    required this.userId,
    required this.displayName,
    required this.deviceLockId,
    required this.pinHash,
    required this.pinSalt,
    required this.avatarBase64,
    required this.createdAt,
    required this.updatedAt,
    required this.integrityTag,
  });

  UserAccount copyWith({
    String? userId,
    String? displayName,
    String? deviceLockId,
    String? pinHash,
    String? pinSalt,
    String? avatarBase64,
    DateTime? createdAt,
    DateTime? updatedAt,
    String? integrityTag,
  }) {
    return UserAccount(
      userId: userId ?? this.userId,
      displayName: displayName ?? this.displayName,
      deviceLockId: deviceLockId ?? this.deviceLockId,
      pinHash: pinHash ?? this.pinHash,
      pinSalt: pinSalt ?? this.pinSalt,
      avatarBase64: avatarBase64 ?? this.avatarBase64,
      createdAt: createdAt ?? this.createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      integrityTag: integrityTag ?? this.integrityTag,
    );
  }

  Map<String, dynamic> _payloadForIntegrity() => {
        'userId': userId,
        'displayName': displayName,
        'deviceLockId': deviceLockId,
        'pinHash': pinHash,
        'pinSalt': pinSalt,
        'avatarBase64': avatarBase64,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
      };

  String integrityPayload() => jsonEncode(_payloadForIntegrity());

  String toJson() => jsonEncode({
        ..._payloadForIntegrity(),
        'integrityTag': integrityTag,
      });

  static UserAccount fromJson(String rawJson) {
    final map = jsonDecode(rawJson) as Map<String, dynamic>;
    return UserAccount(
      userId: (map['userId'] ?? '').toString(),
      displayName: (map['displayName'] ?? '').toString(),
      deviceLockId: (map['deviceLockId'] ?? '').toString(),
      pinHash: (map['pinHash'] ?? '').toString(),
      pinSalt: (map['pinSalt'] ?? '').toString(),
      avatarBase64: (map['avatarBase64'] ?? '').toString(),
      createdAt:
          DateTime.tryParse((map['createdAt'] ?? '').toString()) ??
              DateTime.now(),
      updatedAt:
          DateTime.tryParse((map['updatedAt'] ?? '').toString()) ??
              DateTime.now(),
      integrityTag: (map['integrityTag'] ?? '').toString(),
    );
  }

  Map<String, dynamic> toSafeJson() => {
        'userId': userId,
        'displayName': displayName,
        'deviceLockId': deviceLockId,
        'avatarBase64': avatarBase64,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
      };
}

class AccountCreateResult {
  final bool success;
  final AccountCreateError error;
  final String message;
  final UserAccount? account;

  const AccountCreateResult._({
    required this.success,
    required this.error,
    required this.message,
    this.account,
  });

  factory AccountCreateResult.ok(UserAccount account) => AccountCreateResult._(
        success: true,
        error: AccountCreateError.none,
        message: 'تم إنشاء الحساب بنجاح',
        account: account,
      );

  factory AccountCreateResult.fail(AccountCreateError error, String message) =>
      AccountCreateResult._(
        success: false,
        error: error,
        message: message,
      );
}

class PinVerifyResult {
  final PinVerifyStatus status;
  final int remainingAttempts;
  final Duration lockDuration;
  final int lockLevel;

  const PinVerifyResult._(
    this.status, {
    this.remainingAttempts = 0,
    this.lockDuration = Duration.zero,
    this.lockLevel = 0,
  });

  const PinVerifyResult.success() : this._(PinVerifyStatus.success);
  const PinVerifyResult.noAccount() : this._(PinVerifyStatus.noAccount);
  const PinVerifyResult.noPin() : this._(PinVerifyStatus.noPin);
  const PinVerifyResult.integrityFailed()
      : this._(PinVerifyStatus.integrityFailed);

  PinVerifyResult.wrong({
    required int remainingAttempts,
    required int lockLevel,
  }) : this._(
          PinVerifyStatus.wrong,
          remainingAttempts: remainingAttempts,
          lockLevel: lockLevel,
        );

  PinVerifyResult.locked(Duration d, {int level = 1})
      : this._(
          PinVerifyStatus.locked,
          lockDuration: d.isNegative ? Duration.zero : d,
          lockLevel: level,
        );

  bool get isSuccess => status == PinVerifyStatus.success;
  bool get isLocked => status == PinVerifyStatus.locked;
  bool get isWrong => status == PinVerifyStatus.wrong;
}

class AuditLogEntry {
  final AuditEventType type;
  final DateTime timestamp;
  final String? details;
  final bool success;

  const AuditLogEntry({
    required this.type,
    required this.timestamp,
    this.details,
    this.success = true,
  });

  Map<String, dynamic> toJson() => {
        'type': type.name,
        'timestamp': timestamp.toIso8601String(),
        'details': details,
        'success': success,
      };

  static AuditLogEntry? fromJson(dynamic raw) {
    if (raw is! Map) return null;
    final typeStr = (raw['type'] ?? '').toString();
    AuditEventType type;
    try {
      type = AuditEventType.values.firstWhere((e) => e.name == typeStr);
    } catch (_) {
      return null;
    }
    return AuditLogEntry(
      type: type,
      timestamp:
          DateTime.tryParse((raw['timestamp'] ?? '').toString()) ??
              DateTime.now(),
      details: raw['details']?.toString(),
      success: (raw['success'] as bool?) ?? true,
    );
  }
}

// ============================================================================
// SERVICE
// ============================================================================

class AccountService with WidgetsBindingObserver {
  AccountService._();
  static final AccountService instance = AccountService._();

  final FlutterSecureStorage _storage = const FlutterSecureStorage(
    aOptions: AndroidOptions(encryptedSharedPreferences: true),
  );

  UserAccount? _cachedAccount;
  UserAccount? get currentAccount => _cachedAccount;

  bool _sessionUnlocked = false;
  bool get isSessionUnlocked => _sessionUnlocked;

  // Self-init
  bool _initialized = false;
  Future<void>? _initFuture;

  // Auto-lock
  DateTime? _lastBackgroundAt;
  Timer? _autoLockTimer;
  bool _observerAttached = false;

  // ==========================================================================
  // SELF-INITIALIZATION (تلقائي - بدون main.dart)
  // ==========================================================================

  Future<void> _ensureInitialized() async {
    if (_initialized) return;
    _initFuture ??= _doInitialize();
    await _initFuture;
  }

  Future<void> _doInitialize() async {
    try {
      // 1. ربط مراقب دورة الحياة (للقفل التلقائي)
      _attachLifecycleObserver();

      // 2. بدء المؤقت الدوري
      _startAutoLockTimer();

      // 3. تحميل الحساب
      await _loadAccount();
    } finally {
      _initialized = true;
    }
  }

  void _attachLifecycleObserver() {
    if (_observerAttached) return;
    try {
      final binding = WidgetsFlutterBinding.ensureInitialized();
      binding.addObserver(this);
      _observerAttached = true;
    } catch (_) {
      // إذا لم يكن Flutter مُهيّأ بعد، سنحاول لاحقاً
    }
  }

  void _startAutoLockTimer() {
    _autoLockTimer?.cancel();
    _autoLockTimer = Timer.periodic(
      const Duration(seconds: 30),
      (_) => _checkAutoLock(),
    );
  }

  void _checkAutoLock() {
    if (!_sessionUnlocked || _lastBackgroundAt == null) return;
    final elapsed = DateTime.now().difference(_lastBackgroundAt!);
    if (elapsed.inMinutes >= SecurityConfig.autoLockAfterMinutes) {
      _autoLockSession(reason: 'auto');
    }
  }

  Future<void> _autoLockSession({required String reason}) async {
    if (!_sessionUnlocked) return;
    _sessionUnlocked = false;
    if (reason == 'auto') {
      await _recordAudit(AuditEventType.sessionAutoLocked);
    } else {
      await _recordAudit(AuditEventType.sessionLocked);
    }
  }

  // ==========================================================================
  // WidgetsBindingObserver - دورة حياة التطبيق (تلقائي)
  // ==========================================================================

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.inactive) {
      _lastBackgroundAt = DateTime.now();
    } else if (state == AppLifecycleState.resumed) {
      _checkAutoLock();
      _lastBackgroundAt = null;
    }
  }

  // ==========================================================================
  // ACCOUNT LOADING
  // ==========================================================================

  Future<void> _loadAccount() async {
    final rawJson = await _storage.read(key: SecurityConfig.accountKey);
    if (rawJson == null || rawJson.trim().isEmpty) {
      _cachedAccount = null;
      return;
    }

    try {
      final account = UserAccount.fromJson(rawJson);

      if (!await _verifyIntegrity(account)) {
        await _recordAudit(
          AuditEventType.integrityFailed,
          details: 'تم اكتشاف تلاعب في بيانات الحساب',
          success: false,
        );
        await _storage.delete(key: SecurityConfig.accountKey);
        _cachedAccount = null;
        throw IntegrityException('تم اكتشاف تلاعب في بيانات الحساب');
      }

      _cachedAccount = account;
    } on IntegrityException {
      rethrow;
    } catch (_) {
      await _storage.delete(key: SecurityConfig.accountKey);
      _cachedAccount = null;
    }
  }

  Future<UserAccount?> loadExistingAccount() async {
    await _ensureInitialized();
    return _cachedAccount;
  }

  // ==========================================================================
  // SESSION MANAGEMENT
  // ==========================================================================

  Future<void> lockSession() async {
    await _autoLockSession(reason: 'manual');
  }

  void _unlockSession() {
    _sessionUnlocked = true;
    _lastBackgroundAt = null;
  }

  void _requireUnlocked() {
    if (!_sessionUnlocked) {
      throw const SecurityException(
        'NOT_UNLOCKED',
        'يجب التحقق من الرمز السري أولاً',
      );
    }
  }

  // ==========================================================================
  // CREATE ACCOUNT
  // ==========================================================================

  Future<AccountCreateResult> createAccountOnce({
    required String displayName,
    required String pin,
    required String avatarBase64,
  }) async {
    await _ensureInitialized();

    final existing = _cachedAccount;
    if (existing != null) {
      return AccountCreateResult.ok(existing);
    }

    final cleanedName = displayName.trim();
    final cleanedPin = pin.trim();

    final nameError = _validateName(cleanedName);
    if (nameError != AccountCreateError.none) {
      return AccountCreateResult.fail(nameError, _nameErrorMessage(nameError));
    }

    final avatarError = _validateAvatar(avatarBase64);
    if (avatarError != AccountCreateError.none) {
      return AccountCreateResult.fail(
        avatarError,
        _avatarErrorMessage(avatarError),
      );
    }

    final pinError = _validatePin(cleanedPin);
    if (pinError != AccountCreateError.none) {
      return AccountCreateResult.fail(pinError, _pinErrorMessage(pinError));
    }

    final deviceLockId = await _getOrCreateDeviceLockId();
    final salt = _randomBytesBase64(SecurityConfig.saltLengthBytes);
    final hash = await _hashPin(cleanedPin, salt);
    final now = DateTime.now();

    var account = UserAccount(
      userId: _generateUniqueUserId(),
      displayName: cleanedName,
      deviceLockId: deviceLockId,
      pinHash: hash,
      pinSalt: salt,
      avatarBase64: avatarBase64,
      createdAt: now,
      updatedAt: now,
      integrityTag: '',
    );

    account = account.copyWith(
      integrityTag: await _computeIntegrity(account),
    );

    await _storage.write(
      key: SecurityConfig.accountKey,
      value: account.toJson(),
    );
    await _storage.write(key: SecurityConfig.failedAttemptsKey, value: '0');
    await _storage.delete(key: SecurityConfig.lockStateKey);
    await _storage.delete(key: SecurityConfig.lockLevelKey);

    _cachedAccount = account;

    await _recordAudit(
      AuditEventType.accountCreated,
      details: 'تم إنشاء حساب جديد: ${account.userId}',
    );

    return AccountCreateResult.ok(account);
  }

  // ==========================================================================
  // VERIFY PIN (إلزامي)
  // ==========================================================================

  Future<PinVerifyResult> verifyPin(String pin) async {
    await _ensureInitialized();

    final lockResult = await _checkLockState();
    if (lockResult != null) return lockResult;

    final account = _cachedAccount;
    if (account == null) return const PinVerifyResult.noAccount();

    if (!await _verifyIntegrity(account)) {
      await _recordAudit(
        AuditEventType.integrityFailed,
        details: 'فشل التحقق من السلامة أثناء verifyPin',
        success: false,
      );
      await _storage.delete(key: SecurityConfig.accountKey);
      _cachedAccount = null;
      return const PinVerifyResult.integrityFailed();
    }

    if (account.pinHash.isEmpty || account.pinSalt.isEmpty) {
      return const PinVerifyResult.noPin();
    }

    final cleanedPin = pin.trim();
    if (cleanedPin.isEmpty) {
      return await _handleFailedAttempt(account);
    }

    final candidateHash = await _hashPin(cleanedPin, account.pinSalt);
    if (_constantTimeEquals(candidateHash, account.pinHash)) {
      await _storage.write(key: SecurityConfig.failedAttemptsKey, value: '0');
      await _storage.delete(key: SecurityConfig.lockStateKey);
      await _storage.delete(key: SecurityConfig.lockLevelKey);
      _unlockSession();
      await _recordAudit(AuditEventType.pinVerified);
      await _recordAudit(AuditEventType.sessionUnlocked);
      return const PinVerifyResult.success();
    }

    return await _handleFailedAttempt(account);
  }

  Future<PinVerifyResult> _handleFailedAttempt(UserAccount account) async {
    final attemptsStr =
        await _storage.read(key: SecurityConfig.failedAttemptsKey) ?? '0';
    final attempts = (int.tryParse(attemptsStr) ?? 0) + 1;

    await _recordAudit(
      AuditEventType.pinFailed,
      details: 'محاولة فاشلة #$attempts',
      success: false,
    );

    if (attempts >= SecurityConfig.maxAttemptsBeforeLock) {
      return await _applyLock();
    }

    await _storage.write(
      key: SecurityConfig.failedAttemptsKey,
      value: attempts.toString(),
    );

    final levelStr =
        await _storage.read(key: SecurityConfig.lockLevelKey) ?? '0';
    final level = int.tryParse(levelStr) ?? 0;

    return PinVerifyResult.wrong(
      remainingAttempts: SecurityConfig.maxAttemptsBeforeLock - attempts,
      lockLevel: level,
    );
  }

  Future<PinVerifyResult> _applyLock() async {
    final levelStr =
        await _storage.read(key: SecurityConfig.lockLevelKey) ?? '0';
    var level = int.tryParse(levelStr) ?? 0;

    final durations = SecurityConfig.lockDurationsSeconds;
    final idx = level.clamp(0, durations.length - 1);
    final lockSeconds = durations[idx];

    final until = DateTime.now().add(Duration(seconds: lockSeconds));
    await _storage.write(
      key: SecurityConfig.lockStateKey,
      value: until.toIso8601String(),
    );
    await _storage.write(key: SecurityConfig.failedAttemptsKey, value: '0');

    if (level < durations.length - 1) {
      level++;
    } else {
      level = 0;
    }
    await _storage.write(
      key: SecurityConfig.lockLevelKey,
      value: level.toString(),
    );

    await _recordAudit(
      AuditEventType.accountLocked,
      details: 'حظر مستوى ${idx + 1} لمدة $lockSeconds ثانية',
      success: false,
    );

    return PinVerifyResult.locked(
      Duration(seconds: lockSeconds),
      level: idx + 1,
    );
  }

  Future<PinVerifyResult?> _checkLockState() async {
    final lockStr = await _storage.read(key: SecurityConfig.lockStateKey);
    if (lockStr == null) return null;

    final until = DateTime.tryParse(lockStr);
    if (until == null) {
      await _storage.delete(key: SecurityConfig.lockStateKey);
      return null;
    }

    final remaining = until.difference(DateTime.now());
    if (remaining.isNegative) {
      await _storage.delete(key: SecurityConfig.lockStateKey);
      await _storage.write(key: SecurityConfig.failedAttemptsKey, value: '0');
      await _recordAudit(AuditEventType.accountUnlocked);
      return null;
    }

    final levelStr =
        await _storage.read(key: SecurityConfig.lockLevelKey) ?? '1';
    final level = int.tryParse(levelStr) ?? 1;

    return PinVerifyResult.locked(remaining, level: level);
  }

  Future<Duration> remainingLockTime() async {
    await _ensureInitialized();
    final lockStr = await _storage.read(key: SecurityConfig.lockStateKey);
    if (lockStr == null) return Duration.zero;
    final until = DateTime.tryParse(lockStr);
    if (until == null) return Duration.zero;
    final remaining = until.difference(DateTime.now());
    return remaining.isNegative ? Duration.zero : remaining;
  }

  Future<bool> isLocked() async {
    final d = await remainingLockTime();
    return d > Duration.zero;
  }

  // ==========================================================================
  // CHANGE PIN
  // ==========================================================================

  Future<bool> changePin({
    required String currentPin,
    required String newPin,
  }) async {
    await _ensureInitialized();
    _requireUnlocked();

    final account = _cachedAccount;
    if (account == null) return false;
    if (account.pinHash.isEmpty || account.pinSalt.isEmpty) return false;

    final cleanedCurrent = currentPin.trim();
    final cleanedNew = newPin.trim();

    if (cleanedCurrent.isEmpty) return false;
    if (cleanedCurrent == cleanedNew) return false;
    if (_validatePin(cleanedNew) != AccountCreateError.none) return false;

    final currentHash = await _hashPin(cleanedCurrent, account.pinSalt);
    if (!_constantTimeEquals(currentHash, account.pinHash)) return false;

    final newSalt = _randomBytesBase64(SecurityConfig.saltLengthBytes);
    final newHash = await _hashPin(cleanedNew, newSalt);

    var updated = account.copyWith(
      pinHash: newHash,
      pinSalt: newSalt,
      updatedAt: DateTime.now(),
    );
    updated = updated.copyWith(integrityTag: await _computeIntegrity(updated));

    await _storage.write(
      key: SecurityConfig.accountKey,
      value: updated.toJson(),
    );
    await _storage.write(key: SecurityConfig.failedAttemptsKey, value: '0');
    await _storage.delete(key: SecurityConfig.lockStateKey);
    await _storage.delete(key: SecurityConfig.lockLevelKey);

    _cachedAccount = updated;
    await _recordAudit(AuditEventType.pinChanged);
    return true;
  }

  // ==========================================================================
  // PROFILE UPDATES
  // ==========================================================================

  Future<UserAccount?> updateDisplayName(String newDisplayName) async {
    await _ensureInitialized();
    _requireUnlocked();

    final current = _cachedAccount;
    if (current == null) return null;

    final cleaned = newDisplayName.trim();
    if (cleaned.isEmpty) return current;

    final err = _validateName(cleaned);
    if (err != AccountCreateError.none) {
      throw ArgumentError(_nameErrorMessage(err));
    }

    var updated = current.copyWith(
      displayName: cleaned,
      updatedAt: DateTime.now(),
    );
    updated = updated.copyWith(integrityTag: await _computeIntegrity(updated));

    await _storage.write(
      key: SecurityConfig.accountKey,
      value: updated.toJson(),
    );
    _cachedAccount = updated;
    return updated;
  }

  Future<UserAccount?> updateAvatar(String? avatarBase64) async {
    await _ensureInitialized();
    _requireUnlocked();

    final current = _cachedAccount;
    if (current == null) return null;

    final cleaned = (avatarBase64 ?? '').trim();
    if (cleaned.isEmpty) {
      throw ArgumentError(_avatarErrorMessage(AccountCreateError.avatarMissing));
    }

    final err = _validateAvatar(cleaned);
    if (err != AccountCreateError.none) {
      throw ArgumentError(_avatarErrorMessage(err));
    }

    var updated = current.copyWith(
      avatarBase64: cleaned,
      updatedAt: DateTime.now(),
    );
    updated = updated.copyWith(integrityTag: await _computeIntegrity(updated));

    await _storage.write(
      key: SecurityConfig.accountKey,
      value: updated.toJson(),
    );
    _cachedAccount = updated;
    return updated;
  }

  // ==========================================================================
  // AUDIT LOG
  // ==========================================================================

  Future<List<AuditLogEntry>> getAuditLog() async {
    final raw = await _storage.read(key: SecurityConfig.auditLogKey);
    if (raw == null || raw.isEmpty) return const [];
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const [];
      final result = <AuditLogEntry>[];
      for (final item in decoded) {
        final parsed = AuditLogEntry.fromJson(item);
        if (parsed != null) result.add(parsed);
      }
      return result;
    } catch (_) {
      return const [];
    }
  }

  Future<void> _recordAudit(
    AuditEventType type, {
    String? details,
    bool success = true,
  }) async {
    try {
      final entry = AuditLogEntry(
        type: type,
        timestamp: DateTime.now(),
        details: details,
        success: success,
      );

      final raw = await _storage.read(key: SecurityConfig.auditLogKey);
      final list = <Map<String, dynamic>>[];
      if (raw != null && raw.isNotEmpty) {
        try {
          final decoded = jsonDecode(raw);
          if (decoded is List) {
            for (final item in decoded) {
              if (item is Map) {
                list.add(Map<String, dynamic>.from(item));
              }
            }
          }
        } catch (_) {}
      }

      list.insert(0, entry.toJson());
      if (list.length > SecurityConfig.maxAuditLogEntries) {
        list.removeRange(SecurityConfig.maxAuditLogEntries, list.length);
      }

      await _storage.write(
        key: SecurityConfig.auditLogKey,
        value: jsonEncode(list),
      );
    } catch (_) {}
  }

  // ==========================================================================
  // CLEANUP
  // ==========================================================================

  Future<void> clearAccount({bool keepDeviceId = true}) async {
    await _ensureInitialized();
    _requireUnlocked();

    await _storage.delete(key: SecurityConfig.accountKey);
    await _storage.delete(key: SecurityConfig.failedAttemptsKey);
    await _storage.delete(key: SecurityConfig.lockStateKey);
    await _storage.delete(key: SecurityConfig.lockLevelKey);
    await _storage.delete(key: SecurityConfig.auditLogKey);
    if (!keepDeviceId) {
      await _storage.delete(key: SecurityConfig.deviceLockKey);
    }
    _cachedAccount = null;
    _sessionUnlocked = false;
    await _recordAudit(AuditEventType.accountDeleted);
  }

  // ==========================================================================
  // PUBLIC VALIDATION (UI)
  // ==========================================================================

  bool isValidPin(String pin) =>
      _validatePin(pin.trim()) == AccountCreateError.none;

  bool isValidName(String name) =>
      _validateName(name.trim()) == AccountCreateError.none;

  String? validateNameForUi(String name) {
    final err = _validateName(name.trim());
    return err == AccountCreateError.none ? null : _nameErrorMessage(err);
  }

  String? validatePinForUi(String pin) {
    final err = _validatePin(pin.trim());
    return err == AccountCreateError.none ? null : _pinErrorMessage(err);
  }

  String? validateAvatarForUi(String avatarBase64) {
    final err = _validateAvatar(avatarBase64.trim());
    return err == AccountCreateError.none ? null : _avatarErrorMessage(err);
  }

  // ==========================================================================
  // CRYPTO
  // ==========================================================================

  Future<String> _hashPin(String pin, String saltBase64) async {
    final pbkdf2 = Pbkdf2(
      macAlgorithm: Hmac.sha256(),
      iterations: SecurityConfig.pbkdf2Iterations,
      bits: SecurityConfig.aesKeyLengthBits,
    );

    final key = await pbkdf2.deriveKey(
      secretKey: SecretKey(utf8.encode(pin)),
      nonce: base64Decode(saltBase64),
    );

    final bytes = await key.extractBytes();
    return base64Encode(bytes);
  }

  Future<String> _computeIntegrity(UserAccount account) async {
    final keyBytes = utf8.encode('${account.deviceLockId}:${account.pinSalt}');
    final hmac = crypto.Hmac(crypto.sha256, keyBytes);
    final digest = hmac.convert(utf8.encode(account.integrityPayload()));
    return base64Encode(digest.bytes);
  }

  Future<bool> _verifyIntegrity(UserAccount account) async {
    if (account.integrityTag.isEmpty) return false;
    final expected = await _computeIntegrity(account);
    return _constantTimeEquals(expected, account.integrityTag);
  }

  bool _constantTimeEquals(String a, String b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a.codeUnitAt(i) ^ b.codeUnitAt(i);
    }
    return diff == 0;
  }

  // ==========================================================================
  // VALIDATION (INTERNAL)
  // ==========================================================================

  AccountCreateError _validateName(String name) {
    if (name.isEmpty) return AccountCreateError.emptyName;
    if (name.length < SecurityConfig.minNameLength) {
      return AccountCreateError.nameTooShort;
    }
    if (name.length > SecurityConfig.maxNameLength) {
      return AccountCreateError.nameTooLong;
    }
    final regex = RegExp(r'^[\u0600-\u06FFa-zA-Z0-9 _\-]+$');
    if (!regex.hasMatch(name)) return AccountCreateError.nameInvalid;
    return AccountCreateError.none;
  }

  AccountCreateError _validateAvatar(String avatarBase64) {
    if (avatarBase64.trim().isEmpty) {
      return AccountCreateError.avatarMissing;
    }
    final cleaned = avatarBase64.trim();
    final base64Regex = RegExp(r'^[A-Za-z0-9+/=\r\n]+$');
    if (!base64Regex.hasMatch(cleaned)) {
      return AccountCreateError.invalidAvatarFormat;
    }
    try {
      final bytes = base64Decode(cleaned);
      if (bytes.length > SecurityConfig.maxAvatarBytes) {
        return AccountCreateError.avatarTooLarge;
      }
    } catch (_) {
      return AccountCreateError.invalidAvatarFormat;
    }
    return AccountCreateError.none;
  }

  AccountCreateError _validatePin(String pin) {
    if (pin.isEmpty) return AccountCreateError.emptyPin;
    if (pin.length < SecurityConfig.minPinLength) {
      return AccountCreateError.pinTooShort;
    }
    if (pin.length > SecurityConfig.maxPinLength) {
      return AccountCreateError.pinTooLong;
    }
    if (SecurityConfig.requireLetters &&
        !RegExp(r'[A-Za-z\u0600-\u06FF]').hasMatch(pin)) {
      return AccountCreateError.pinNeedsLetters;
    }
    if (SecurityConfig.requireDigits && !RegExp(r'\d').hasMatch(pin)) {
      return AccountCreateError.pinNeedsDigits;
    }
    if (SecurityConfig.forbidRepeatedChars &&
        pin.split('').toSet().length == 1) {
      return AccountCreateError.pinTooSimple;
    }
    if (SecurityConfig.forbidSequential && _isSequential(pin)) {
      return AccountCreateError.pinTooSimple;
    }
    return AccountCreateError.none;
  }

  bool _isSequential(String s) {
    if (s.length < 2) return false;
    final lower = s.toLowerCase();
    var asc = true;
    for (var i = 1; i < lower.length; i++) {
      if (lower.codeUnitAt(i) - lower.codeUnitAt(i - 1) != 1) {
        asc = false;
        break;
      }
    }
    if (asc) return true;
    var desc = true;
    for (var i = 1; i < lower.length; i++) {
      if (lower.codeUnitAt(i - 1) - lower.codeUnitAt(i) != 1) {
        desc = false;
        break;
      }
    }
    return desc;
  }

  String _nameErrorMessage(AccountCreateError e) {
    switch (e) {
      case AccountCreateError.emptyName:
        return 'الاسم مطلوب';
      case AccountCreateError.nameTooShort:
        return 'الاسم قصير جداً (الحد الأدنى ${SecurityConfig.minNameLength})';
      case AccountCreateError.nameTooLong:
        return 'الاسم طويل جداً (الحد الأقصى ${SecurityConfig.maxNameLength})';
      case AccountCreateError.nameInvalid:
        return 'الاسم يحتوي على رموز غير مسموحة';
      default:
        return 'خطأ في الاسم';
    }
  }

  String _avatarErrorMessage(AccountCreateError e) {
    switch (e) {
      case AccountCreateError.avatarMissing:
        return 'الصورة الرمزية مطلوبة';
      case AccountCreateError.avatarTooLarge:
        return 'حجم الصورة كبير جداً (الحد الأقصى 2MB)';
      case AccountCreateError.invalidAvatarFormat:
        return 'صيغة الصورة غير صحيحة';
      default:
        return 'خطأ في الصورة';
    }
  }

  String _pinErrorMessage(AccountCreateError e) {
    switch (e) {
      case AccountCreateError.emptyPin:
        return 'الرمز السري مطلوب';
      case AccountCreateError.pinTooShort:
        return 'الرمز السري يجب أن يكون ${SecurityConfig.minPinLength} خانات على الأقل';
      case AccountCreateError.pinTooLong:
        return 'الرمز السري طويل جداً';
      case AccountCreateError.pinNeedsLetters:
        return 'الرمز السري يجب أن يحتوي على حروف';
      case AccountCreateError.pinNeedsDigits:
        return 'الرمز السري يجب أن يحتوي على أرقام';
      case AccountCreateError.pinTooSimple:
        return 'الرمز السري بسيط جداً، اختر رمزاً أقوى';
      default:
        return 'خطأ في الرمز السري';
    }
  }

  // ==========================================================================
  // DEVICE / ID HELPERS
  // ==========================================================================

  Future<String> _getOrCreateDeviceLockId() async {
    final existing = await _storage.read(key: SecurityConfig.deviceLockKey);
    if (existing != null && existing.isNotEmpty) return existing;
    final newId = 'DEV-${_randomCode(10)}';
    await _storage.write(key: SecurityConfig.deviceLockKey, value: newId);
    return newId;
  }

  String _generateUniqueUserId() => 'NS-${_randomCode(6)}';

  String _randomCode(int length) {
    const chars = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    final rand = Random.secure();
    return List.generate(length, (_) => chars[rand.nextInt(chars.length)]).join();
  }

  String _randomBytesBase64(int length) {
    final rand = Random.secure();
    final bytes = List<int>.generate(length, (_) => rand.nextInt(256));
    return base64Encode(bytes);
  }
}
