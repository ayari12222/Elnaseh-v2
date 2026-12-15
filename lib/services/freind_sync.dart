import '../models/friend.dart';

class FriendSync {
  FriendSync._();
  static final FriendSync instance = FriendSync._();

  String _accountId = '';
  String _accountName = '';

  void updateAccountIdentity({
    required String accountId,
    required String accountName,
  }) {
    _accountId = accountId;
    _accountName = accountName;
  }

  Future<void> syncFriendsToRadar({
    List<Friend>? friends,
    String radarMode = 'all',
  }) async {
    // TODO: ربطها بـ Mesh لاحقاً
  }
}
