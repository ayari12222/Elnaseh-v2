import 'package:flutter/foundation.dart';

class FriendSyncService {
  static final FriendSyncService _instance = FriendSyncService._internal();
  factory FriendSyncService() => _instance;
  FriendSyncService._internal();

  var _radarFriendIds = [];
  List get radarFriendIds => _radarFriendIds.cast();

  Future<void> syncFriendsToRadar() async {
    try {
      final friends = [
        {'id': 'NS-6844', 'name': 'احمد 11', 'radarVisible': true},
        {'id': 'NS-9921', 'name': 'سارة', 'radarVisible': true},
      ];

      final allowedIds = [];
      for (final f in friends) {
        final visible = f['radarVisible'] == true;
        final rawId = f['id'];
        if (visible && rawId != null) {
          final cleanId = rawId.toString().trim().toUpperCase();
          if (cleanId.isNotEmpty) {
            allowedIds.add(cleanId);
          }
        }
      }

      _radarFriendIds = allowedIds;
      if (kDebugMode) {
        debugPrint('Synced ${_radarFriendIds.length} friends to radar');
      }
    } catch (e) {
      if (kDebugMode) {
        debugPrint('Error syncing friends to radar: $e');
      }
    }
  }
}
