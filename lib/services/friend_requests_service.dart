import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../main.dart';
import '../models/user_account.dart';
import 'contacts_service.dart';

enum FriendRequestStatus { pending, accepted, rejected }

class FriendRequestItem {
  final String fromUserId;
  final String fromUserName;
  final String toUserId;
  final FriendRequestStatus status;
  final DateTime timestamp;

  const FriendRequestItem({
    required this.fromUserId,
    required this.fromUserName,
    required this.toUserId,
    required this.status,
    required this.timestamp,
  });

  FriendRequestItem copyWith({
    FriendRequestStatus? status,
  }) {
    return FriendRequestItem(
      fromUserId: fromUserId,
      fromUserName: fromUserName,
      toUserId: toUserId,
      status: status ?? this.status,
      timestamp: timestamp,
    );
  }
}

class FriendRequestsService {
  FriendRequestsService._();
  static final FriendRequestsService instance = FriendRequestsService._();

  static const String _reqPrefix = 'NS_FRIEND_REQ:';
  static const String _accPrefix = 'NS_FRIEND_ACC:';

  final List<FriendRequestItem> _incoming = [];
  final List<FriendRequestItem> _outgoing = [];
  final StreamController<void> _changesController =
      StreamController<void>.broadcast();

  StreamSubscription? _meshSubscription;
  UserAccount? _currentAccount;

  Stream<void> get onChanges => _changesController.stream;
  List<FriendRequestItem> get incomingRequests => List.unmodifiable(_incoming);
  List<FriendRequestItem> get outgoingRequests => List.unmodifiable(_outgoing);

  void attachToMesh(UserAccount account) {
    _currentAccount = account;
    if (_meshSubscription != null) return;

    try {
      final dynamic net = meshNetwork;
      _meshSubscription = (net.onMessage as Stream).listen((msg) {
        _handleRawMessage(msg);
      });
    } catch (e) {
      debugPrint('❌ FriendRequestsService listen error: $e');
    }
  }

  Future<void> sendFriendRequest({
    required String targetUserId,
    required String suggestedName,
  }) async {
    final me = _currentAccount;
    if (me == null) return;

    final cleanTarget = targetUserId.trim().toUpperCase();
    if (cleanTarget.isEmpty || cleanTarget == me.userId.toUpperCase()) return;

    final item = FriendRequestItem(
      fromUserId: me.userId,
      fromUserName: me.displayName,
      toUserId: cleanTarget,
      status: FriendRequestStatus.pending,
      timestamp: DateTime.now(),
    );

    _outgoing.removeWhere((r) => r.toUserId == cleanTarget);
    _outgoing.insert(0, item);
    _changesController.add(null);

    final envelope = jsonEncode({
      'type': 'friend_request',
      'fromUserId': me.userId,
      'fromUserName': me.displayName,
      'toUserId': cleanTarget,
      'suggestedName': suggestedName.trim(),
      'sentAt': DateTime.now().toIso8601String(),
    });

    await _rawSend('$_reqPrefix$envelope');
  }

  Future<void> acceptRequest(FriendRequestItem request) async {
    final me = _currentAccount;
    if (me == null) return;

    await ContactsService.instance.addOrUpdateContact(
      ownerUserId: me.userId,
      friendId: request.fromUserId,
      displayName: request.fromUserName,
      isTrusted: true,
    );

    final index = _incoming.indexWhere(
      (r) => r.fromUserId == request.fromUserId && r.toUserId == request.toUserId,
    );
    if (index != -1) {
      _incoming[index] = _incoming[index].copyWith(
        status: FriendRequestStatus.accepted,
      );
    }
    _changesController.add(null);

    final envelope = jsonEncode({
      'type': 'friend_accept',
      'fromUserId': me.userId,
      'fromUserName': me.displayName,
      'toUserId': request.fromUserId,
      'acceptedAt': DateTime.now().toIso8601String(),
    });

    await _rawSend('$_accPrefix$envelope');
  }

  void rejectRequest(FriendRequestItem request) {
    final index = _incoming.indexWhere(
      (r) => r.fromUserId == request.fromUserId && r.toUserId == request.toUserId,
    );
    if (index != -1) {
      _incoming[index] = _incoming[index].copyWith(
        status: FriendRequestStatus.rejected,
      );
      _changesController.add(null);
    }
  }

  Future<void> _rawSend(String payload) async {
    try {
      final dynamic net = meshNetwork;
      if (net.sendMessage != null) {
        await net.sendMessage(payload);
      } else if (net.send != null) {
        await net.send(payload);
      }
    } catch (e) {
      debugPrint('❌ Friend request send error: $e');
    }
  }

  Future<void> _handleRawMessage(dynamic msg) async {
    final me = _currentAccount;
    if (me == null || msg == null) return;

    final String payload = (msg.payload ?? '').toString();
    if (payload.startsWith(_reqPrefix)) {
      try {
        final data = jsonDecode(payload.substring(_reqPrefix.length))
            as Map<String, dynamic>;
        final toUserId = (data['toUserId'] ?? '').toString().toUpperCase();
        if (toUserId != me.userId.toUpperCase()) return;

        final fromUserId =
            (data['fromUserId'] ?? msg.senderId ?? '').toString().toUpperCase();
        final fromUserName =
            (data['fromUserName'] ?? msg.senderName ?? 'صديق').toString();

        if (fromUserId.isEmpty || fromUserId == me.userId.toUpperCase()) return;

        final item = FriendRequestItem(
          fromUserId: fromUserId,
          fromUserName: fromUserName,
          toUserId: toUserId,
          status: FriendRequestStatus.pending,
          timestamp: DateTime.now(),
        );

        _incoming.removeWhere((r) => r.fromUserId == fromUserId);
        _incoming.insert(0, item);
        _changesController.add(null);
      } catch (e) {
        debugPrint('❌ Parse incoming friend request error: $e');
      }
    } else if (payload.startsWith(_accPrefix)) {
      try {
        final data = jsonDecode(payload.substring(_accPrefix.length))
            as Map<String, dynamic>;
        final toUserId = (data['toUserId'] ?? '').toString().toUpperCase();
        if (toUserId != me.userId.toUpperCase()) return;

        final fromUserId =
            (data['fromUserId'] ?? msg.senderId ?? '').toString().toUpperCase();
        final fromUserName =
            (data['fromUserName'] ?? msg.senderName ?? 'صديق').toString();

        if (fromUserId.isEmpty) return;

        await ContactsService.instance.addOrUpdateContact(
          ownerUserId: me.userId,
          friendId: fromUserId,
          displayName: fromUserName,
          isTrusted: true,
        );

        final outIndex = _outgoing.indexWhere((r) => r.toUserId == fromUserId);
        if (outIndex != -1) {
          _outgoing[outIndex] = _outgoing[outIndex].copyWith(
            status: FriendRequestStatus.accepted,
          );
        }
        _changesController.add(null);
      } catch (e) {
        debugPrint('❌ Parse friend accept error: $e');
      }
    }
  }
}
