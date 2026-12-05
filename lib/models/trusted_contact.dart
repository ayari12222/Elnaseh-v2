import 'dart:convert';

class TrustedContact {
  final String friendId;
  final String ownerUserId;
  final String displayName;
  final bool isTrusted;
  final DateTime addedAt;
  final DateTime? lastSeenAt;
  final double? lastKnownDistanceMeters;

  const TrustedContact({
    required this.friendId,
    required this.ownerUserId,
    required this.displayName,
    this.isTrusted = true,
    required this.addedAt,
    this.lastSeenAt,
    this.lastKnownDistanceMeters,
  });

  TrustedContact copyWith({
    String? friendId,
    String? ownerUserId,
    String? displayName,
    bool? isTrusted,
    DateTime? addedAt,
    DateTime? lastSeenAt,
    double? lastKnownDistanceMeters,
  }) {
    return TrustedContact(
      friendId: friendId ?? this.friendId,
      ownerUserId: ownerUserId ?? this.ownerUserId,
      displayName: displayName ?? this.displayName,
      isTrusted: isTrusted ?? this.isTrusted,
      addedAt: addedAt ?? this.addedAt,
      lastSeenAt: lastSeenAt ?? this.lastSeenAt,
      lastKnownDistanceMeters:
          lastKnownDistanceMeters ?? this.lastKnownDistanceMeters,
    );
  }

  Map<String, dynamic> toMap() {
    return {
      'friendId': friendId,
      'ownerUserId': ownerUserId,
      'displayName': displayName,
      'isTrusted': isTrusted,
      'addedAt': addedAt.toIso8601String(),
      'lastSeenAt': lastSeenAt?.toIso8601String(),
      'lastKnownDistanceMeters': lastKnownDistanceMeters,
    };
  }

  factory TrustedContact.fromMap(Map<String, dynamic> map) {
    return TrustedContact(
      friendId: map['friendId'] as String,
      ownerUserId: map['ownerUserId'] as String,
      displayName: map['displayName'] as String,
      isTrusted: (map['isTrusted'] as bool?) ?? true,
      addedAt: DateTime.parse(map['addedAt'] as String),
      lastSeenAt: map['lastSeenAt'] != null
          ? DateTime.parse(map['lastSeenAt'] as String)
          : null,
      lastKnownDistanceMeters: (map['lastKnownDistanceMeters'] as num?)?.toDouble(),
    );
  }

  String toJson() => jsonEncode(toMap());

  factory TrustedContact.fromJson(String source) =>
      TrustedContact.fromMap(jsonDecode(source) as Map<String, dynamic>);
}
