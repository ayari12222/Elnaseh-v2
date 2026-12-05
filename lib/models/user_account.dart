import 'dart:convert';

class UserAccount {
  final String userId;
  final String displayName;
  final String deviceLockId;
  final String pinHash;
  final String pinSalt;
  final DateTime createdAt;
  final DateTime updatedAt;

  const UserAccount({
    required this.userId,
    required this.displayName,
    required this.deviceLockId,
    required this.pinHash,
    required this.pinSalt,
    required this.createdAt,
    required this.updatedAt,
  });

  UserAccount copyWith({
    String? userId,
    String? displayName,
    String? deviceLockId,
    String? pinHash,
    String? pinSalt,
    DateTime? createdAt,
    DateTime? updatedAt,
  }) {
    return UserAccount(
      userId: userId ?? this.userId,
      displayName: displayName ?? this.displayName,
      deviceLockId: deviceLockId ?? this.deviceLockId,
      pinHash: pinHash ?? this.pinHash,
      pinSalt: pinSalt ?? this.pinSalt,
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
      'createdAt': createdAt.toIso8601String(),
      'updatedAt': updatedAt.toIso8601String(),
    };
  }

  factory UserAccount.fromMap(Map<String, dynamic> map) {
    return UserAccount(
      userId: map['userId'] as String,
      displayName: map['displayName'] as String,
      deviceLockId: map['deviceLockId'] as String,
      pinHash: (map['pinHash'] as String?) ?? '',
      pinSalt: (map['pinSalt'] as String?) ?? '',
      createdAt: DateTime.parse(map['createdAt'] as String),
      updatedAt: DateTime.parse(map['updatedAt'] as String),
    );
  }

  String toJson() => jsonEncode(toMap());

  factory UserAccount.fromJson(String source) =>
      UserAccount.fromMap(jsonDecode(source) as Map<String, dynamic>);
}
