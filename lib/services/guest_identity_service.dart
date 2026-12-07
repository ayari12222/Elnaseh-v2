import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../models/user_account.dart';

class GuestIdentityService {
  GuestIdentityService._();
  static final GuestIdentityService instance = GuestIdentityService._();

  static const String ownerId = 'NS-OWNER-01';
  static const String ownerName = 'أحمد';

  UserAccount? _cachedAccount;
  String? _cachedAvatarBase64;
  String? _cachedSecretPin;

  String? get cachedAvatarBase64 => _cachedAvatarBase64;
  String? get cachedSecretPin => _cachedSecretPin;

  Future _identityFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/elnaseh_audience_identity.json');
  }

  String _generateAudienceId() {
    final random = Random.secure();
    final digits = List.generate(4, (_) => random.nextInt(10)).join();
    return 'NS-$digits';
  }

  String _pickPinFromMap(Map map) {
    const keys = [
      'secretPin',
      'secret_pin',
      'pin',
      'userPin',
      'user_pin',
      'accountPin',
      'account_pin',
      'password',
    ];
    for (final k in keys) {
      final v = (map[k] ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  Future readRawIdentity() async {
    try {
      final File file = await _identityFile();
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            final map = Map.from(decoded);
            final avatar = (map['avatarBase64'] ?? '').toString().trim();
            final pin = _pickPinFromMap(map);
            if (avatar.isNotEmpty) _cachedAvatarBase64 = avatar;
            if (pin.isNotEmpty) {
              _cachedSecretPin = pin;
              map['secretPin'] = pin;
            }
            return map;
          }
        }
      }
    } catch (e) {
      debugPrint('GuestIdentityService readRawIdentity error: $e');
    }
    return {};
  }

  Future saveIdentityDetails({
    String? displayName,
    String? avatarBase64,
    String? secretPin,
  }) async {
    try {
      final UserAccount currentAccount = await loadOrCreateAudienceAccount();
      final rawExisting = await readRawIdentity();
      final Map existingMap = rawExisting is Map ? rawExisting : const {};

      final cleanName = (displayName != null && displayName.trim().isNotEmpty)
          ? displayName.trim()
          : currentAccount.displayName;

      final cleanAvatar = avatarBase64 != null
          ? avatarBase64.trim()
          : (existingMap['avatarBase64'] ?? _cachedAvatarBase64 ?? '').toString().trim();

      final String incomingPin = (secretPin ?? '').trim();
      final String fallbackPin = _pickPinFromMap(existingMap).isNotEmpty
          ? _pickPinFromMap(existingMap)
          : (_cachedSecretPin ?? '').trim();
      final String cleanPin = incomingPin.isNotEmpty ? incomingPin : fallbackPin;

      final createdAtStr =
          (existingMap['createdAt'] ?? currentAccount.createdAt.toIso8601String()).toString();
      final now = DateTime.now();

      final updatedAccount = UserAccount(
        userId: currentAccount.userId,
        displayName: cleanName,
        pinHash: currentAccount.pinHash,
        pinSalt: currentAccount.pinSalt,
        deviceLockId: currentAccount.deviceLockId,
        createdAt: DateTime.tryParse(createdAtStr) ?? currentAccount.createdAt,
        updatedAt: now,
      );

      final File file = await _identityFile();
      await file.writeAsString(
        jsonEncode({
          'userId': updatedAccount.userId,
          'displayName': updatedAccount.displayName,
          'avatarBase64': cleanAvatar,
          'secretPin': cleanPin,
          'createdAt': createdAtStr,
          'updatedAt': now.toIso8601String(),
        }),
        flush: true,
      );

      _cachedAccount = updatedAccount;
      _cachedAvatarBase64 = cleanAvatar;
      _cachedSecretPin = cleanPin;
    } catch (e) {
      debugPrint('GuestIdentityService saveIdentityDetails error: $e');
    }
  }

  Future loadOrCreateAudienceAccount({
    bool forceOwner = false,
  }) async {
    if (forceOwner) {
      final account = UserAccount(
        userId: ownerId,
        displayName: ownerName,
        pinHash: 'local-owner-direct',
        pinSalt: 'local-salt-owner',
        deviceLockId: 'local-device-owner',
        createdAt: DateTime(2026, 1, 1),
        updatedAt: DateTime(2026, 1, 1),
      );
      _cachedAccount = account;
      return account;
    }

    if (_cachedAccount != null) {
      return _cachedAccount!;
    }

    try {
      final File file = await _identityFile();
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            final map = Map.from(decoded);
            final savedId = (map['userId'] ?? '').toString().trim().toUpperCase();
            final savedName = (map['displayName'] ?? '').toString().trim();
            _cachedAvatarBase64 = (map['avatarBase64'] ?? '').toString().trim();
            final pin = _pickPinFromMap(map);
            if (pin.isNotEmpty) _cachedSecretPin = pin;

            if (savedId.isNotEmpty) {
              final account = UserAccount(
                userId: savedId,
                displayName: savedName.isNotEmpty ? savedName : 'مستخدم الناصح',
                pinHash: 'local-direct-access',
                pinSalt: 'local-salt-direct',
                deviceLockId: 'local-device-direct',
                createdAt: DateTime.tryParse((map['createdAt'] ?? '').toString()) ??
                    DateTime.now(),
                updatedAt: DateTime.now(),
              );
              _cachedAccount = account;
              return account;
            }
          }
        }
      }

      final newId = _generateAudienceId();
      final now = DateTime.now();
      final newAccount = UserAccount(
        userId: newId,
        displayName: 'مستخدم الناصح',
        pinHash: 'local-direct-access',
        pinSalt: 'local-salt-direct',
        deviceLockId: 'local-device-direct',
        createdAt: now,
        updatedAt: now,
      );

      final initialPin = (_cachedSecretPin ?? '').trim();

      await file.writeAsString(
        jsonEncode({
          'userId': newAccount.userId,
          'displayName': newAccount.displayName,
          'avatarBase64': '',
          'secretPin': initialPin,
          'createdAt': now.toIso8601String(),
        }),
        flush: true,
      );

      _cachedAccount = newAccount;
      _cachedAvatarBase64 = '';
      _cachedSecretPin = initialPin;
      return newAccount;
    } catch (e) {
      debugPrint('GuestIdentityService error: $e');
      final fallback = UserAccount(
        userId: _generateAudienceId(),
        displayName: 'مستخدم الناصح',
        pinHash: 'local-direct-access',
        pinSalt: 'local-salt-direct',
        deviceLockId: 'local-device-direct',
        createdAt: DateTime.now(),
        updatedAt: DateTime.now(),
      );
      _cachedAccount = fallback;
      return fallback;
    }
  }
}
