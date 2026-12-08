import 'package:flutter/foundation.dart';

class FriendSyncService {
  static final FriendSyncService _instance = FriendSyncService._internal();
  factory FriendSyncService() => _instance;
  FriendSyncService._internal();

  var _radarFriendIds = [];
  var _mutualFriendIds = [];
  String _currentAccountId = 'NS-6844';
  String _currentAccountName = 'احمد 11';

  List get radarFriendIds => _radarFriendIds.cast();
  List get mutualFriendIds => _mutualFriendIds.cast();
  String get currentAccountId => _currentAccountId;
  String get currentAccountName => _currentAccountName;

  void updateAccountIdentity({String? accountId, String? accountName}) {
    if (accountId != null && accountId.trim().isNotEmpty) {
      _currentAccountId = accountId.trim().toUpperCase();
    }
    if (accountName != null && accountName.trim().isNotEmpty) {
      _currentAccountName = accountName.trim();
    }
  }

  Future<void> syncFriendsToRadar({List? externalFriends}) async {
    try {
      final friends = externalFriends ??
          [
            {
              'id': _currentAccountId,
              'name': _currentAccountName,
              'radarVisible': true,
              'friendAllowedMe': true,
            },
          ];

      final allowedIds = [];
      final mutualIds = [];

      for (final item in friends) {
        if (item is Map) {
          final iAllowedFriend = item['radarVisible'] == true;
          final friendAllowedMe = item['friendAllowedMe'] == true;
          final rawId = item['id'];
          if (rawId != null) {
            final cleanId = rawId.toString().trim().toUpperCase();
            if (cleanId.isNotEmpty) {
              if (iAllowedFriend) {
                allowedIds.add(cleanId);
              }
              if (iAllowedFriend && friendAllowedMe) {
                mutualIds.add(cleanId);
              }
            }
          }
        } else if (item != null) {
          final cleanId = item.toString().trim().toUpperCase();
          if (cleanId.isNotEmpty) {
            allowedIds.add(cleanId);
            mutualIds.add(cleanId);
          }
        }
      }

      _radarFriendIds = allowedIds;
      _mutualFriendIds = mutualIds;

      if (kDebugMode) {
        debugPrint(
          'Account $_currentAccountId synced ${_radarFriendIds.length} friends (${_mutualFriendIds.length} mutual)',
        );
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Error syncing friends to radar: $e');
      }
    }
  }

  bool canShowMutualPeer(String peerId) {
    final clean = peerId.trim().toUpperCase();
    if (clean.isEmpty) return false;
    return _mutualFriendIds.contains(clean);
  }
}
