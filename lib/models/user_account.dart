import 'dart:convert';
import 'dart:typed_data';

class UserAccount {
  final String userId;
  final String displayName;
  final String deviceLockId;
  final String pinHash;
  final String pinSalt;
  final String avatarBase64; // ✅ جديد: صورة الحساب
  final DateTime createdAt;
  final DateTime updatedAt;

  const UserAccount({
    required this.userId,
    required this.displayName,
    required this.deviceLockId,
    required this.pinHash,
    required this.pinSalt,
    this.avatarBase64 = '', // ✅ قيمة افتراضية
    required this.createdAt,
    required this.updatedAt,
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
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'userId': userId,
      'displayName': displayName,
      'deviceLockId': deviceLockId,
      'pinHash': pinHash,
      'pinSalt': pinSalt,
      'avatarBase64': avatarBase64,
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
    };
  }

  factory UserAccount.fromMap(Map<String, dynamic> map) {
    return UserAccount(
      userId: (map['userId'] ?? '').toString(),
      displayName: (map['displayName'] ?? '').toString(),
      deviceLockId: (map['deviceLockId'] ?? '').toString(),
      pinHash: (map['pinHash'] as String?) ?? '',
      pinSalt: (map['pinSalt'] as String?) ?? '',
      avatarBase64: (map['avatarBase64'] as String?) ?? '',
      createdAt: _parseDate(map['createdAt']),
      updatedAt: _parseDate(map['updatedAt']),
    );
  }

  String toJson() => jsonEncode(toMap());

  factory UserAccount.fromJson(String source) =>
      UserAccount.fromMap(jsonDecode(source) as Map<String, dynamic>);

  // ===== Helpers =====

  /// تحويل avatarBase64 إلى bytes (لعرضها في MemoryImage)
  Uint8List? decodeAvatarBytes() {
    if (avatarBase64.isEmpty) return null;
    try {
      final clean = avatarBase64.contains(',')
          ? avatarBase64.split(',').last.trim()
          : avatarBase64.trim();
      if (clean.isEmpty) return null;
      return base64Decode(clean);
    } catch (_) {
      return null;
    }
  }

  bool get hasAvatar => avatarBase64.trim().isNotEmpty;

  static DateTime _parseDate(dynamic raw) {
    if (raw == null) return DateTime.now();
    try {
      return DateTime.parse(raw.toString());
    } catch (_) {
      return DateTime.now();
    }
  }
}
