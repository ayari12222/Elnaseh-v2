import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';

import '../main.dart';
import '../models/user_account.dart';
import '../mesh/mesh_service.dart';
import 'contacts_service.dart';
import 'freind_sync.dart';
import 'friend_crypto_service.dart';

enum FriendRequestStatus { pending, accepted, rejected }

class FriendRequestItem {
  final String fromUserId;
  final String fromUserName;
  final String toUserId;
  final FriendRequestStatus status;
  final DateTime timestamp;
  final String? handshakeSig;
  final String? pubKeyX25519;
  final String? pubKeyEd25519;

  const FriendRequestItem({
    required this.fromUserId,
    required this.fromUserName,
    required this.toUserId,
    required this.status,
    required this.timestamp,
    this.handshakeSig,
    this.pubKeyX25519,
    this.pubKeyEd25519,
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
      handshakeSig: handshakeSig,
      pubKeyX25519: pubKeyX25519,
      pubKeyEd25519: pubKeyEd25519,
    );
  }
}

class FriendRequestsService {
  FriendRequestsService._();
  static final FriendRequestsService instance = FriendRequestsService._();

  static const String _reqPrefix = 'NS_FRIEND_REQ:';
  static const String _accPrefix = 'NS_FRIEND_ACC:';

  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final List<FriendRequestItem> _incoming = [];
  final List<FriendRequestItem> _outgoing = [];
  final StreamController<void> _changesController =
      StreamController<void>.broadcast();

  // 🔧 تصحيح الأنواع العامة (Generic Types)
  StreamSubscription<MeshMessage>? _meshSubscription;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _cloudInSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _cloudOutSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _acceptsSub;
  UserAccount? _currentAccount;

  Stream<void> get onChanges => _changesController.stream;
  List<FriendRequestItem> get incomingRequests =>
      List<FriendRequestItem>.unmodifiable(_incoming);
  List<FriendRequestItem> get outgoingRequests =>
      List<FriendRequestItem>.unmodifiable(_outgoing);

  String _normId(String id) => id.trim().toUpperCase();

  String _normKey(String raw) {
    return raw
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'[\u064B-\u065F\u0670\u06D6-\u06ED]'), '')
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ة', 'ه')
        .replaceAll('ؤ', 'و')
        .replaceAll('ئ', 'ي')
        .replaceAll(RegExp(r'\s+'), ' ');
  }

  FriendRequestStatus parseStatus(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'accepted':
        return FriendRequestStatus.accepted;
      case 'rejected':
        return FriendRequestStatus.rejected;
      default:
        return FriendRequestStatus.pending;
    }
  }

  String _extractAvatarUrl(Map<String, dynamic> data) {
    const candidates = [
      'photoUrl',
      'avatarUrl',
      'imageUrl',
      'profileImageUrl',
      'photo',
      'avatar',
    ];
    for (final key in candidates) {
      final val = (data[key] ?? '').toString().trim();
      if (val.isNotEmpty) return val;
    }
    return '';
  }

  // 🔧 تصحيح النوع: Future<Map<String, dynamic>?>
  Future<Map<String, dynamic>?> findAccountByNameOrId(String query) async {
    final clean = query.trim();
    if (clean.isEmpty) return null;

    final upperId = _normId(clean);
    final norm = _normKey(clean);

    try {
      final byDoc = await _firestore
          .collection('elnaseh_usernames')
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

      if (norm.isNotEmpty) {
        final byNorm = await _firestore
            .collection('elnaseh_usernames')
            .doc(norm)
            .get()
            .timeout(const Duration(seconds: 8));
        if (byNorm.exists && byNorm.data() != null) {
          final d = byNorm.data()!;
          final uid = _normId((d['userId'] ?? byNorm.id).toString());
          final name =
              (d['displayName'] ?? d['name'] ?? uid).toString().trim();
          return {
            'userId': uid,
            'displayName': name.isNotEmpty ? name : uid,
            'avatarUrl': _extractAvatarUrl(d),
          };
        }
      }

      final byIdField = await _firestore
          .collection('elnaseh_usernames')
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
          .collection('elnaseh_usernames')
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

  Future<void> attachToMesh(UserAccount account) async {
    _currentAccount = account;
    final me = _normId(account.userId);

    await FriendCryptoService.instance.bindAccountScope(me);
    await FriendCryptoService.instance.ensureInitialized();

    _meshSubscription ??= _listenMesh();
    unawaited(_cloudInSub?.cancel());
    unawaited(_cloudOutSub?.cancel());
    unawaited(_acceptsSub?.cancel());

    if (me.isEmpty) return;

    final myDocKey = _normKey(account.displayName).isNotEmpty
        ? _normKey(account.displayName)
        : me;

    // الاستماع لطلبات الصداقة الواردة من Firestore
    _cloudInSub = _firestore
        .collection('elnaseh_usernames')
        .doc(myDocKey)
        .collection('friend_requests')
        .snapshots()
        .listen((snap) async {
      for (final doc in snap.docs) {
        final d = doc.data();
        final fromId = _normId((d['fromId'] ?? '').toString());
        final fromName = (d['fromName'] ?? fromId).toString().trim();
        if (fromId.isEmpty || fromId == me) continue;

        final peerX = (d['fromPubKeyX25519'] ?? '').toString().trim();
        final peerEd = (d['fromPubKeyEd25519'] ?? '').toString().trim();
        final sig = (d['handshakeSig'] ?? '').toString().trim();

        if (peerX.isNotEmpty && peerEd.isNotEmpty) {
          if (sig.isEmpty) {
            debugPrint(
                '[FriendRequests] missing handshakeSig from $fromId, skipping');
            continue;
          }
          final ok = await FriendCryptoService.instance.verifyHandshake(
            fromId: fromId,
            targetKey: myDocKey,
            x25519PubB64: peerX,
            ed25519PubB64: peerEd,
            sigB64: sig,
            expectedTargetKey: myDocKey,
          );
          if (!ok) {
            debugPrint('[FriendRequests] bad handshake from $fromId');
            continue;
          }
          await FriendCryptoService.instance.savePeerKeys(
            peerId: fromId,
            x25519PubB64: peerX,
            ed25519PubB64: peerEd,
          );
        }

        final status = parseStatus((d['status'] ?? 'pending').toString());
        final item = FriendRequestItem(
          fromUserId: fromId,
          fromUserName: fromName.isNotEmpty ? fromName : fromId,
          toUserId: me,
          status: status,
          timestamp: DateTime.now(),
          handshakeSig: sig,
          pubKeyX25519: peerX,
          pubKeyEd25519: peerEd,
        );

        _incoming.removeWhere((r) => _normId(r.fromUserId) == fromId);
        _incoming.insert(0, item);
      }
      _changesController.add(null);
    }, onError: (Object e) {
      debugPrint('FriendRequestsService incoming cloud error: $e');
    });

    // الاستماع للطلبات الصادرة مع الحفاظ على حالة القبول المحلية
    _cloudOutSub = _firestore
        .collectionGroup('friend_requests')
        .where('fromId', isEqualTo: me)
        .snapshots()
        .listen((snap) {
      for (final doc in snap.docs) {
        final d = doc.data();
        final fromId = _normId((d['fromId'] ?? '').toString());
        final fromName = (d['fromName'] ?? fromId).toString().trim();
        if (fromId.isEmpty) continue;

        final parentDoc = doc.reference.parent.parent;
        final targetDocKey = parentDoc?.id ?? '';
        final targetUserId = _normId((d['toUserId'] ?? targetDocKey).toString());

        if (targetUserId.isEmpty || targetUserId == me) continue;

        FriendRequestStatus existingStatus = FriendRequestStatus.pending;
        for (final existing in _outgoing) {
          if (_normId(existing.toUserId) == targetUserId) {
            existingStatus = existing.status;
            break;
          }
        }

        final remoteStatus = parseStatus((d['status'] ?? 'pending').toString());
        final finalStatus = existingStatus == FriendRequestStatus.accepted
            ? FriendRequestStatus.accepted
            : remoteStatus;

        final item = FriendRequestItem(
          fromUserId: fromId,
          fromUserName: fromName.isNotEmpty ? fromName : fromId,
          toUserId: targetUserId,
          status: finalStatus,
          timestamp: DateTime.now(),
        );

        _outgoing.removeWhere((r) => _normId(r.toUserId) == targetUserId);
        _outgoing.insert(0, item);
      }
      _changesController.add(null);
    }, onError: (Object e) {
      debugPrint('FriendRequestsService outgoing cloud error: $e');
    });

    // الاستماع لقبولات الصداقة
    _acceptsSub = _firestore
        .collection('elnaseh_usernames')
        .doc(me)
        .collection('friend_accepts')
        .snapshots()
        .listen((snap) async {
      for (final change in snap.docChanges) {
        if (change.type == DocumentChangeType.removed) continue;
        final d = change.doc.data();
        if (d == null) continue;

        final peerId = _normId((d['acceptedById'] ?? change.doc.id).toString());
        final peerName = (d['acceptedByName'] ?? peerId).toString().trim();
        if (peerId.isEmpty) continue;

        final peerX = (d['pubKeyX25519'] ?? '').toString().trim();
        final peerEd = (d['pubKeyEd25519'] ?? '').toString().trim();
        final sig = (d['handshakeSig'] ?? '').toString().trim();

        if (peerX.isNotEmpty && peerEd.isNotEmpty && sig.isNotEmpty) {
          final ok = await FriendCryptoService.instance.verifyHandshake(
            fromId: peerId,
            targetKey: me,
            x25519PubB64: peerX,
            ed25519PubB64: peerEd,
            sigB64: sig,
            expectedTargetKey: me,
          );
          if (!ok) continue;
          await FriendCryptoService.instance.savePeerKeys(
            peerId: peerId,
            x25519PubB64: peerX,
            ed25519PubB64: peerEd,
          );
        }

        await ContactsService.instance.addOrUpdateContact(
          ownerUserId: me,
          friendId: peerId,
          displayName: peerName,
          isTrusted: true,
        );

        final outIndex = _outgoing.indexWhere(
          (r) => _normId(r.toUserId) == peerId,
        );
        if (outIndex != -1) {
          _outgoing[outIndex] = _outgoing[outIndex].copyWith(
            status: FriendRequestStatus.accepted,
          );
        }
        _changesController.add(null);
      }
    }, onError: (Object e) {
      debugPrint('FriendRequestsService accepts cloud error: $e');
    });
  }

  StreamSubscription<MeshMessage>? _listenMesh() {
    try {
      return FriendSyncService.instance.meshMessages.listen((msg) {
        if (msg.type == 'chat') return;
        unawaited(_handleRawMeshMessage(msg));
      });
    } catch (e) {
      debugPrint('FriendRequestsService listen error: $e');
      return null;
    }
  }

  // 🔧 تصحيح النوع: Future<Map<String, dynamic>>
  Future<Map<String, dynamic>> sendFriendRequest({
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
    if (foundAccount == null) {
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
    final targetDocKey = _normKey(resolvedName).isNotEmpty
        ? _normKey(resolvedName)
        : cleanTarget;

    await FriendCryptoService.instance.ensureInitialized();
    final sig = await FriendCryptoService.instance.signHandshake(
      fromId: myId,
      targetKey: targetDocKey,
    );

    final item = FriendRequestItem(
      fromUserId: myId,
      fromUserName: me.displayName,
      toUserId: cleanTarget,
      status: FriendRequestStatus.pending,
      timestamp: now,
      handshakeSig: sig,
      pubKeyX25519: FriendCryptoService.instance.myX25519PublicKeyB64,
      pubKeyEd25519: FriendCryptoService.instance.myEd25519PublicKeyB64,
    );

    _outgoing.removeWhere((r) => _normId(r.toUserId) == cleanTarget);
    _outgoing.insert(0, item);
    _changesController.add(null);

    try {
      await _firestore
          .collection('elnaseh_usernames')
          .doc(targetDocKey)
          .collection('friend_requests')
          .doc(myId)
          .set({
        'fromId': myId,
        'fromName': me.displayName,
        'toUserId': cleanTarget,
        'status': 'pending',
        'fromPubKeyX25519': FriendCryptoService.instance.myX25519PublicKeyB64,
        'fromPubKeyEd25519': FriendCryptoService.instance.myEd25519PublicKeyB64,
        'handshakeSig': sig,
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
      'handshakeSig': sig,
      'pubKeyX25519': FriendCryptoService.instance.myX25519PublicKeyB64,
      'pubKeyEd25519': FriendCryptoService.instance.myEd25519PublicKeyB64,
      'sentAt': now.toIso8601String(),
    });

    await _rawSendMesh('$_reqPrefix$envelope', cleanTarget);

    return {
      'ok': true,
      'userId': cleanTarget,
      'displayName': resolvedName,
      'avatarUrl': resolvedAvatar,
    };
  }

  Future<void> acceptRequest(FriendRequestItem request) async {
    final me = _currentAccount;
    if (me == null) return;

    final myId = _normId(me.userId);
    final peerId = _normId(request.fromUserId);
    if (myId.isEmpty || peerId.isEmpty) return;

    final myDocKey = _normKey(me.displayName).isNotEmpty
        ? _normKey(me.displayName)
        : myId;

    if (request.pubKeyX25519 != null && request.pubKeyEd25519 != null) {
      await FriendCryptoService.instance.savePeerKeys(
        peerId: peerId,
        x25519PubB64: request.pubKeyX25519!,
        ed25519PubB64: request.pubKeyEd25519!,
      );
    }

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
    final acceptSig = await FriendCryptoService.instance.signHandshake(
      fromId: myId,
      targetKey: peerId,
    );

    try {
      final batch = _firestore.batch();

      batch.delete(
        _firestore
            .collection('elnaseh_usernames')
            .doc(myDocKey)
            .collection('friend_requests')
            .doc(peerId),
      );

      batch.set(
        _firestore
            .collection('elnaseh_usernames')
            .doc(peerId)
            .collection('friend_accepts')
            .doc(myId),
        {
          'acceptedById': myId,
          'acceptedByName': me.displayName,
          'pubKeyX25519': FriendCryptoService.instance.myX25519PublicKeyB64,
          'pubKeyEd25519': FriendCryptoService.instance.myEd25519PublicKeyB64,
          'handshakeSig': acceptSig,
          'acceptedAt': FieldValue.serverTimestamp(),
        },
        SetOptions(merge: true),
      );

      batch.set(
        _firestore
            .collection('elnaseh_usernames')
            .doc(myDocKey)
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
            .collection('elnaseh_usernames')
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
      'handshakeSig': acceptSig,
      'pubKeyX25519': FriendCryptoService.instance.myX25519PublicKeyB64,
      'pubKeyEd25519': FriendCryptoService.instance.myEd25519PublicKeyB64,
      'acceptedAt': DateTime.now().toIso8601String(),
    });

    await _rawSendMesh('$_accPrefix$envelope', peerId);
  }

  Future<void> rejectRequest(FriendRequestItem request) async {
    final me = _currentAccount;
    final myId = _normId(me?.userId ?? request.toUserId);
    final peerId = _normId(request.fromUserId);
    final myDocKey = _normKey(me?.displayName ?? '').isNotEmpty
        ? _normKey(me?.displayName ?? '')
        : myId;

    final index = _incoming.indexWhere(
      (r) => _normId(r.fromUserId) == peerId && _normId(r.toUserId) == myId,
    );
    if (index != -1) {
      _incoming[index] = _incoming[index].copyWith(
        status: FriendRequestStatus.rejected,
      );
      _changesController.add(null);
    }

    if (myDocKey.isNotEmpty && peerId.isNotEmpty) {
      try {
        await _firestore
            .collection('elnaseh_usernames')
            .doc(myDocKey)
            .collection('friend_requests')
            .doc(peerId)
            .delete()
            .timeout(const Duration(seconds: 6));
      } catch (e) {
        debugPrint('Friend reject cloud delete error: $e');
      }
    }
  }

  Future<void> _rawSendMesh(String payload, String targetPeerId) async {
    try {
      await MeshService.instance.start();
      await MeshService.instance.sendChat(
        peerId: targetPeerId,
        peerName: targetPeerId,
        text: payload,
      );
    } catch (e) {
      debugPrint('Friend request mesh send error: $e');
    }
  }

  Future<void> _handleRawMeshMessage(MeshMessage msg) async {
    final me = _currentAccount;
    if (me == null) return;

    final myId = _normId(me.userId);
    final payload = msg.text.trim();
    final senderId = _normId(msg.fromId);
    final senderName = msg.fromName.trim();

    if (payload.startsWith(_reqPrefix)) {
      try {
        final data = jsonDecode(payload.substring(_reqPrefix.length));
        if (data is! Map) return;
        final toUserId = _normId((data['toUserId'] ?? '').toString());
        if (toUserId != myId) return;

        final fromUserId =
            _normId((data['fromUserId'] ?? senderId).toString());
        final fromUserName =
            (data['fromUserName'] ?? senderName).toString();

        if (fromUserId.isEmpty || fromUserId == myId) return;

        final sig = (data['handshakeSig'] ?? '').toString().trim();
        final peerX = (data['pubKeyX25519'] ?? '').toString().trim();
        final peerEd = (data['pubKeyEd25519'] ?? '').toString().trim();

        if (peerX.isNotEmpty && peerEd.isNotEmpty) {
          if (sig.isEmpty) {
            debugPrint('[Mesh] missing handshakeSig from $fromUserId');
            return;
          }
          final myDocKey = _normKey(me.displayName).isNotEmpty
              ? _normKey(me.displayName)
              : myId;
          final ok = await FriendCryptoService.instance.verifyHandshake(
            fromId: fromUserId,
            targetKey: myDocKey,
            x25519PubB64: peerX,
            ed25519PubB64: peerEd,
            sigB64: sig,
            expectedTargetKey: myDocKey,
          );
          if (!ok) return;
          await FriendCryptoService.instance.savePeerKeys(
            peerId: fromUserId,
            x25519PubB64: peerX,
            ed25519PubB64: peerEd,
          );
        }

        final item = FriendRequestItem(
          fromUserId: fromUserId,
          fromUserName: fromUserName,
          toUserId: myId,
          status: FriendRequestStatus.pending,
          timestamp: DateTime.now(),
          handshakeSig: sig,
          pubKeyX25519: peerX,
          pubKeyEd25519: peerEd,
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
            _normId((data['fromUserId'] ?? senderId).toString());
        final fromUserName =
            (data['fromUserName'] ?? senderName).toString();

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
