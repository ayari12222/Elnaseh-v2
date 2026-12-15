import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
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

  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final List _incoming = [];
  final List _outgoing = [];
  final _changesController = StreamController.broadcast();

  StreamSubscription? _meshSubscription;
  StreamSubscription? _cloudInSub;
  StreamSubscription? _cloudOutSub;
  UserAccount? _currentAccount;

  Stream get onChanges => _changesController.stream;
  List get incomingRequests => List.unmodifiable(_incoming);
  List get outgoingRequests => List.unmodifiable(_outgoing);

  String _normId(String id) => id.trim().toUpperCase();

  String _pairDocId(String a, String b) => '${_normId(a)}__${_normId(b)}';

  FriendRequestStatus _parseStatus(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'accepted':
        return FriendRequestStatus.accepted;
      case 'rejected':
        return FriendRequestStatus.rejected;
      default:
        return FriendRequestStatus.pending;
    }
  }

  String _extractAvatarUrl(Map data) {
    final candidates = [
      data['photoUrl'],
      data['avatarUrl'],
      data['imageUrl'],
      data['profileImageUrl'],
      data['photo'],
      data['avatar'],
    ];
    for (final c in candidates) {
      final val = (c ?? '').toString().trim();
      if (val.isNotEmpty) return val;
    }
    return '';
  }

  Future findAccountByNameOrId(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return null;

    final upperId = _normId(clean);

    try {
      final byDoc = await _firestore
          .collection('users')
          .doc(upperId)
          .get()
          .timeout(const Duration(seconds: 8));
      if (byDoc.exists && byDoc.data() != null) {
        final d = byDoc.data()!;
        final uid = _normId((d['userId'] ?? byDoc.id).toString());
        final name = (d['displayName'] ?? d['name'] ?? uid).toString().trim();
        return {
          'userId': uid,
          'displayName': name.isNotEmpty ? name : uid,
          'avatarUrl': _extractAvatarUrl(d),
        };
      }

      final byIdField = await _firestore
          .collection('users')
          .where('userId', isEqualTo: upperId)
          .limit(1)
          .get()
          .timeout(const Duration(seconds: 8));
      if (byIdField.docs.isNotEmpty) {
        final doc = byIdField.docs.first;
        final d = doc.data();
        final uid = _normId((d['userId'] ?? doc.id).toString());
        final name = (d['displayName'] ?? d['name'] ?? uid).toString().trim();
        return {
          'userId': uid,
          'displayName': name.isNotEmpty ? name : uid,
          'avatarUrl': _extractAvatarUrl(d),
        };
      }

      final byNameField = await _firestore
          .collection('users')
          .where('displayName', isEqualTo: clean)
          .limit(1)
          .get()
          .timeout(const Duration(seconds: 8));
      if (byNameField.docs.isNotEmpty) {
        final doc = byNameField.docs.first;
        final d = doc.data();
        final uid = _normId((d['userId'] ?? doc.id).toString());
        final name = (d['displayName'] ?? d['name'] ?? clean).toString().trim();
        return {
          'userId': uid,
          'displayName': name.isNotEmpty ? name : uid,
          'avatarUrl': _extractAvatarUrl(d),
        };
      }
    } catch (e) {
      debugPrint('FriendRequestsService findAccountByNameOrId error: $e');
    }

    return null;
  }

  void attachToMesh(UserAccount account) {
    _currentAccount = account;
    final me = _normId(account.userId);

    _meshSubscription ??= _listenMesh();
    _cloudInSub?.cancel();
    _cloudOutSub?.cancel();

    if (me.isEmpty) return;

    _cloudInSub = _firestore
        .collection('friend_requests')
        .where('toUserId', isEqualTo: me)
        .snapshots()
        .listen((snap) {
      for (final doc in snap.docs) {
        final d = doc.data();
        final fromId = _normId((d['fromUserId'] ?? '').toString());
        final fromName = (d['fromUserName'] ?? fromId).toString().trim();
        final toId = _normId((d['toUserId'] ?? '').toString());
        if (fromId.isEmpty || fromId == me) continue;

        final ms = d['sentAtMs'] is int
            ? d['sentAtMs'] as int
            : int.tryParse('${d['sentAtMs'] ?? 0}') ?? 0;

        final item = FriendRequestItem(
          fromUserId: fromId,
          fromUserName: fromName.isNotEmpty ? fromName : fromId,
          toUserId: toId,
          status: _parseStatus((d['status'] ?? 'pending').toString()),
          timestamp: ms > 0
              ? DateTime.fromMillisecondsSinceEpoch(ms)
              : DateTime.now(),
        );

        _incoming.removeWhere((r) => r.fromUserId == fromId);
        _incoming.insert(0, item);
      }
      _changesController.add(null);
    }, onError: (e) {
      debugPrint('FriendRequestsService incoming cloud error: $e');
    });

    _cloudOutSub = _firestore
        .collection('friend_requests')
        .where('fromUserId', isEqualTo: me)
        .snapshots()
        .listen((snap) {
      for (final doc in snap.docs) {
        final d = doc.data();
        final fromId = _normId((d['fromUserId'] ?? '').toString());
        final fromName = (d['fromUserName'] ?? fromId).toString().trim();
        final toId = _normId((d['toUserId'] ?? '').toString());
        if (toId.isEmpty || toId == me) continue;

        final ms = d['sentAtMs'] is int
            ? d['sentAtMs'] as int
            : int.tryParse('${d['sentAtMs'] ?? 0}') ?? 0;

        final item = FriendRequestItem(
          fromUserId: fromId,
          fromUserName: fromName.isNotEmpty ? fromName : fromId,
          toUserId: toId,
          status: _parseStatus((d['status'] ?? 'pending').toString()),
          timestamp: ms > 0
              ? DateTime.fromMillisecondsSinceEpoch(ms)
              : DateTime.now(),
        );

        _outgoing.removeWhere((r) => r.toUserId == toId);
        _outgoing.insert(0, item);
      }
      _changesController.add(null);
    }, onError: (e) {
      debugPrint('FriendRequestsService outgoing cloud error: $e');
    });
  }

  StreamSubscription? _listenMesh() {
    try {
      final dynamic net = meshNetwork;
      return (net.onMessage as Stream).listen((msg) {
        unawaited(_handleRawMessage(msg));
      });
    } catch (e) {
      debugPrint('FriendRequestsService listen error: $e');
      return null;
    }
  }

  Future sendFriendRequest({
    required String targetUserId,
    required String suggestedName,
  }) async {
    final me = _currentAccount;
    if (me == null) {
      return {'ok': false, 'reason': 'لا يوجد حساب نشط'};
    }

    final myId = _normId(me.userId);
    final queryText = targetUserId.trim().isNotEmpty
        ? targetUserId.trim()
        : suggestedName.trim();
    if (myId.isEmpty || queryText.isEmpty) {
      return {'ok': false, 'reason': 'لا يوجد حساب'};
    }

    final foundAccount = await findAccountByNameOrId(queryText);
    if (foundAccount == null || foundAccount is! Map) {
      return {'ok': false, 'reason': 'لا يوجد حساب'};
    }

    final cleanTarget = _normId((foundAccount['userId'] ?? '').toString());
    final resolvedName =
        (foundAccount['displayName'] ?? suggestedName).toString().trim();
    final resolvedAvatar = (foundAccount['avatarUrl'] ?? '').toString().trim();

    if (cleanTarget.isEmpty || cleanTarget == myId) {
      return {'ok': false, 'reason': 'لا يوجد حساب'};
    }

    final now = DateTime.now();
    final item = FriendRequestItem(
      fromUserId: myId,
      fromUserName: me.displayName,
      toUserId: cleanTarget,
      status: FriendRequestStatus.pending,
      timestamp: now,
    );

    _outgoing.removeWhere((r) => r.toUserId == cleanTarget);
    _outgoing.insert(0, item);
    _changesController.add(null);

    try {
      await _firestore
          .collection('friend_requests')
          .doc(_pairDocId(myId, cleanTarget))
          .set({
        'id': _pairDocId(myId, cleanTarget),
        'fromUserId': myId,
        'fromUserName': me.displayName,
        'toUserId': cleanTarget,
        'suggestedName': resolvedName,
        'status': 'pending',
        'sentAtMs': now.millisecondsSinceEpoch,
        'createdAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true)).timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('Friend request cloud write error: $e');
    }

    final envelope = jsonEncode({
      'type': 'friend_request',
      'fromUserId': myId,
      'fromUserName': me.displayName,
      'toUserId': cleanTarget,
      'suggestedName': resolvedName,
      'sentAt': now.toIso8601String(),
    });

    await _rawSend('$_reqPrefix$envelope');

    return {
      'ok': true,
      'userId': cleanTarget,
      'displayName': resolvedName,
      'avatarUrl': resolvedAvatar,
    };
  }

  Future acceptRequest(FriendRequestItem request) async {
    final me = _currentAccount;
    if (me == null) return;

    final myId = _normId(me.userId);
    final peerId = _normId(request.fromUserId);
    if (myId.isEmpty || peerId.isEmpty) return;

    await ContactsService.instance.addOrUpdateContact(
      ownerUserId: myId,
      friendId: peerId,
      displayName: request.fromUserName,
      isTrusted: true,
    );

    final index = _incoming.indexWhere(
      (r) => _normId(r.fromUserId) == peerId && _normId(r.toUserId) == myId,
    );
    if (index != -1) {
      _incoming[index] = _incoming[index].copyWith(
        status: FriendRequestStatus.accepted,
      );
    }
    _changesController.add(null);

    final nowMs = DateTime.now().millisecondsSinceEpoch;
    try {
      final batch = _firestore.batch();
      batch.set(
        _firestore.collection('friend_requests').doc(_pairDocId(peerId, myId)),
        {
          'status': 'accepted',
          'respondedAtMs': nowMs,
        },
        SetOptions(merge: true),
      );
      batch.set(
        _firestore
            .collection('users')
            .doc(myId)
            .collection('friends')
            .doc(peerId),
        {
          'friendId': peerId,
          'friendName': request.fromUserName,
          'status': 'accepted',
          'acceptedAtMs': nowMs,
        },
        SetOptions(merge: true),
      );
      batch.set(
        _firestore
            .collection('users')
            .doc(peerId)
            .collection('friends')
            .doc(myId),
        {
          'friendId': myId,
          'friendName': me.displayName,
          'status': 'accepted',
          'acceptedAtMs': nowMs,
        },
        SetOptions(merge: true),
      );
      await batch.commit().timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('Friend accept cloud batch error: $e');
    }

    final envelope = jsonEncode({
      'type': 'friend_accept',
      'fromUserId': myId,
      'fromUserName': me.displayName,
      'toUserId': peerId,
      'acceptedAt': DateTime.now().toIso8601String(),
    });

    await _rawSend('$_accPrefix$envelope');
  }

  Future rejectRequest(FriendRequestItem request) async {
    final me = _currentAccount;
    final myId = _normId(me?.userId ?? request.toUserId);
    final peerId = _normId(request.fromUserId);

    final index = _incoming.indexWhere(
      (r) => _normId(r.fromUserId) == peerId && _normId(r.toUserId) == myId,
    );
    if (index != -1) {
      _incoming[index] = _incoming[index].copyWith(
        status: FriendRequestStatus.rejected,
      );
      _changesController.add(null);
    }

    if (myId.isNotEmpty && peerId.isNotEmpty) {
      try {
        await _firestore
            .collection('friend_requests')
            .doc(_pairDocId(peerId, myId))
            .set({
          'status': 'rejected',
          'respondedAtMs': DateTime.now().millisecondsSinceEpoch,
        }, SetOptions(merge: true)).timeout(const Duration(seconds: 6));
      } catch (e) {
        debugPrint('Friend reject cloud update error: $e');
      }
    }
  }

  Future _rawSend(String payload) async {
    try {
      final dynamic net = meshNetwork;
      if (net.sendMessage != null) {
        await net.sendMessage(payload);
      } else if (net.send != null) {
        await net.send(payload);
      }
    } catch (e) {
      debugPrint('Friend request send error: $e');
    }
  }

  Future _handleRawMessage(dynamic msg) async {
    final me = _currentAccount;
    if (me == null || msg == null) return;

    final myId = _normId(me.userId);
    final String payload = (msg.payload ?? '').toString();
    if (payload.startsWith(_reqPrefix)) {
      try {
        final data = jsonDecode(payload.substring(_reqPrefix.length));
        if (data is! Map) return;
        final toUserId = _normId((data['toUserId'] ?? '').toString());
        if (toUserId != myId) return;

        final fromUserId =
            _normId((data['fromUserId'] ?? msg.senderId ?? '').toString());
        final fromUserName =
            (data['fromUserName'] ?? msg.senderName ?? 'صديق').toString();

        if (fromUserId.isEmpty || fromUserId == myId) return;

        final item = FriendRequestItem(
          fromUserId: fromUserId,
          fromUserName: fromUserName,
          toUserId: toUserId,
          status: FriendRequestStatus.pending,
          timestamp: DateTime.now(),
        );

        _incoming.removeWhere((r) => _normId(r.fromUserId) == fromUserId);
        _incoming.insert(0, item);
        _changesController.add(null);
      } catch (e) {
        debugPrint('Parse incoming friend request error: $e');
      }
    } else if (payload.startsWith(_accPrefix)) {
      try {
        final data = jsonDecode(payload.substring(_accPrefix.length));
        if (data is! Map) return;
        final toUserId = _normId((data['toUserId'] ?? '').toString());
        if (toUserId != myId) return;

        final fromUserId =
            _normId((data['fromUserId'] ?? msg.senderId ?? '').toString());
        final fromUserName =
            (data['fromUserName'] ?? msg.senderName ?? 'صديق').toString();

        if (fromUserId.isEmpty) return;

        await ContactsService.instance.addOrUpdateContact(
          ownerUserId: myId,
          friendId: fromUserId,
          displayName: fromUserName,
          isTrusted: true,
        );

        final outIndex =
            _outgoing.indexWhere((r) => _normId(r.toUserId) == fromUserId);
        if (outIndex != -1) {
          _outgoing[outIndex] = _outgoing[outIndex].copyWith(
            status: FriendRequestStatus.accepted,
          );
        }
        _changesController.add(null);
      } catch (e) {
        debugPrint('Parse friend accept error: $e');
      }
    }
  }
}
