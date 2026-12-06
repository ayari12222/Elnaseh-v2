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

  Future<File> _identityFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/elnaseh_audience_identity.json');
  }

  String _generateAudienceId() {
    final random = Random.secure();
    final digits = List.generate(4, (_) => random.nextInt(10)).join();
    return 'NS-$digits';
  }

  Future<UserAccount> loadOrCreateAudienceAccount({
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
      final file = await _identityFile();
      if (await file.exists()) {
        final raw = await file.readAsString();
        if (raw.trim().isNotEmpty) {
          final map = jsonDecode(raw);
          if (map is Map<String, dynamic>) {
            final savedId = (map['userId'] ?? '').toString().trim().toUpperCase();
            final savedName = (map['displayName'] ?? '').toString().trim();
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

      await file.writeAsString(
        jsonEncode({
          'userId': newAccount.userId,
          'displayName': newAccount.displayName,
          'createdAt': now.toIso8601String(),
        }),
        flush: true,
      );

      _cachedAccount = newAccount;
      return newAccount;
    } catch (e) {
      debugPrint('❌ GuestIdentityService error: $e');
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
