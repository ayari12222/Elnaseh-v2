class Friend {
  final String id;
  final String name;
  final String avatarBase64;
  final bool blocked;
  final bool pinned;
  final bool canSeeMeOnRadar;
  final bool sosEnabled;
  final bool deadManSwitchEnabled;

  const Friend({
    required this.id,
    required this.name,
    this.avatarBase64 = '',
    this.blocked = false,
    this.pinned = false,
    this.canSeeMeOnRadar = true,
    this.sosEnabled = false,
    this.deadManSwitchEnabled = false,
  });

  factory Friend.fromMap(Map<String, dynamic> m) => Friend(
        id: (m['id'] ?? '').toString().trim().toUpperCase(),
        name: (m['name'] ?? m['id'] ?? '').toString().trim(),
        avatarBase64: (m['avatarBase64'] ?? '').toString(),
        blocked: (m['blocked'] as bool?) ?? false,
        pinned: (m['pinned'] as bool?) ?? false,
        canSeeMeOnRadar: (m['canSeeMeOnRadar'] as bool?) ?? true,
        sosEnabled: (m['sosEnabled'] as bool?) ?? false,
        deadManSwitchEnabled:
            (m['deadManSwitchEnabled'] as bool?) ?? false,
      );

  Map<String, dynamic> toMap() => {
        'id': id,
        'name': name,
        'avatarBase64': avatarBase64,
        'blocked': blocked,
        'pinned': pinned,
        'canSeeMeOnRadar': canSeeMeOnRadar,
        'sosEnabled': sosEnabled,
        'deadManSwitchEnabled': deadManSwitchEnabled,
      };

  Friend copyWith({
    String? name,
    String? avatarBase64,
    bool? blocked,
    bool? pinned,
    bool? canSeeMeOnRadar,
    bool? sosEnabled,
    bool? deadManSwitchEnabled,
  }) =>
      Friend(
        id: id,
        name: name ?? this.name,
        avatarBase64: avatarBase64 ?? this.avatarBase64,
        blocked: blocked ?? this.blocked,
        pinned: pinned ?? this.pinned,
        canSeeMeOnRadar: canSeeMeOnRadar ?? this.canSeeMeOnRadar,
        sosEnabled: sosEnabled ?? this.sosEnabled,
        deadManSwitchEnabled:
            deadManSwitchEnabled ?? this.deadManSwitchEnabled,
      );

  bool get isRadarActive => !blocked && canSeeMeOnRadar;
  bool get isSosActive => !blocked && sosEnabled;
  bool get isDeadManActive => !blocked && deadManSwitchEnabled;
}
