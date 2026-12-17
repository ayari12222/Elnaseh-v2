import 'dart:async';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:uuid/uuid.dart';

/// نظام منع التضارب الموحد على مستوى التطبيق بالكامل
class ConflictPrevention {
  ConflictPrevention._();
  static final ConflictPrevention instance = ConflictPrevention._();

  final FirebaseFirestore _db = FirebaseFirestore.instance;
  final Map<String, Future<void>> _locks = {};
  static const _uuid = Uuid();

  // ==================== 1. القفل التسلسلي المحلي ====================
  /// يمنع تداخل عمليتين متزامنتين على نفس المفتاح (محادثة، قائمة، مزامنة...)
  Future<T> runLocked<T>(String key, Future<T> Function() action) async {
    final existing = _locks[key];
    if (existing != null) {
      try {
        await existing;
      } catch (_) {}
    }
    final completer = Completer<void>();
    _locks[key] = completer.future;
    try {
      return await action();
    } finally {
      completer.complete();
      _locks.remove(key);
    }
  }

  // ==================== 2. الهوية الفريدة والدمج الخالي من التكرار ====================
  String newMessageId() => _uuid.v4();

  String messageFingerprint(Map<String, dynamic> m) {
    final id = (m['id'] ?? m['msgId'] ?? '').toString().trim();
    if (id.isNotEmpty) return 'id:$id';
    final fromId = (m['fromId'] ?? '').toString().trim().toUpperCase();
    final text = (m['text'] ?? '').toString().trim();
    final time = (m['time'] ?? m['timeLabel'] ?? '').toString().trim();
    return 'fb:$fromId|$text|$time';
  }

  bool isSameMessage(Map<String, dynamic> a, Map<String, dynamic> b) {
    return messageFingerprint(a) == messageFingerprint(b);
  }

  /// ✅ تم تصحيح الأنواع هنا
  List<Map<String, dynamic>> mergeMessages(
    List<Map<String, dynamic>> primary,
    List<Map<String, dynamic>> secondary,
  ) {
    final Map<String, Map<String, dynamic>> uniqueMap = {};

    for (final m in primary) {
      final key = messageFingerprint(m);
      uniqueMap[key] = Map<String, dynamic>.from(m);
    }

    for (final m in secondary) {
      final key = messageFingerprint(m);
      if (!uniqueMap.containsKey(key)) {
        uniqueMap[key] = Map<String, dynamic>.from(m);
      } else {
        final existingVia = (uniqueMap[key]!['via'] ?? '').toString();
        final incomingVia = (m['via'] ?? '').toString();
        if (existingVia.isEmpty && incomingVia.isNotEmpty) {
          uniqueMap[key]!['via'] = incomingVia;
        }
      }
    }

    final result = uniqueMap.values.toList();
    result.sort((a, b) {
      final ta = _extractTimestampMs(a);
      final tb = _extractTimestampMs(b);
      if (ta != tb) return ta.compareTo(tb);
      return messageFingerprint(a).compareTo(messageFingerprint(b));
    });
    return result;
  }

  int _extractTimestampMs(Map<String, dynamic> m) {
    final raw = m['timestampMs'] ?? m['timestamp'];
    if (raw is int) return raw;
    if (raw is num) return raw.toInt();
    if (raw is Timestamp) return raw.millisecondsSinceEpoch;
    return 0;
  }

  // ==================== 3. معاملات ذرية (Firestore) ====================

  Future<bool> blockFriend({
    required String myDocKey,
    required String friendId,
    required String friendName,
  }) async {
    if (myDocKey.trim().isEmpty) return false;
    return runLocked('block_$myDocKey', () async {
      try {
        return await _db.runTransaction<bool>((tx) async {
          final userRef = _db.collection('elnaseh_usernames').doc(myDocKey);
          final snap = await tx.get(userRef);
          if (!snap.exists) return false;

          final data = snap.data() ?? {};
          final blocked = List<String>.from(data['blockedUsers'] ?? []);
          final normId = friendId.trim().toUpperCase();
          final normName = friendName.trim().toLowerCase();

          final alreadyBlocked = blocked.any((b) =>
              (normId.isNotEmpty && b.toUpperCase() == normId) ||
              (normName.isNotEmpty && b.toLowerCase() == normName));
          if (alreadyBlocked) return true;

          if (normId.isNotEmpty) blocked.add(normId);
          if (normName.isNotEmpty) blocked.add(normName);

          tx.update(userRef, {
            'blockedUsers': blocked,
            'updatedAt': FieldValue.serverTimestamp(),
          });
          return true;
        });
      } catch (e) {
        print('ConflictPrevention.blockFriend: $e');
        return false;
      }
    });
  }

  Future<bool> unblockFriend({
    required String myDocKey,
    required String friendId,
    required String friendName,
  }) async {
    if (myDocKey.trim().isEmpty) return false;
    return runLocked('block_$myDocKey', () async {
      try {
        return await _db.runTransaction<bool>((tx) async {
          final userRef = _db.collection('elnaseh_usernames').doc(myDocKey);
          final snap = await tx.get(userRef);
          if (!snap.exists) return false;

          final data = snap.data() ?? {};
          final blocked = List<String>.from(data['blockedUsers'] ?? []);
          final normId = friendId.trim().toUpperCase();
          final normName = friendName.trim().toLowerCase();

          blocked.removeWhere((b) =>
              (normId.isNotEmpty && b.toUpperCase() == normId) ||
              (normName.isNotEmpty && b.toLowerCase() == normName));

          tx.update(userRef, {
            'blockedUsers': blocked,
            'updatedAt': FieldValue.serverTimestamp(),
          });
          return true;
        });
      } catch (e) {
        print('ConflictPrevention.unblockFriend: $e');
        return false;
      }
    });
  }

  Future<bool> setDdm({
    required String myDocKey,
    required String friendId,
    required bool enabled,
    int maxAllowed = 10,
  }) async {
    if (myDocKey.trim().isEmpty || friendId.trim().isEmpty) return false;
    return runLocked('ddm_$myDocKey', () async {
      try {
        return await _db.runTransaction<bool>((tx) async {
          final userRef = _db.collection('elnaseh_usernames').doc(myDocKey);
          final snap = await tx.get(userRef);
          if (!snap.exists) return false;

          final data = snap.data() ?? {};
          final ddm = List<String>.from(data['ddmFriendIds'] ?? []);
          final normId = friendId.trim().toUpperCase();

          if (enabled) {
            if (ddm.any((d) => d.toUpperCase() == normId)) return true;
            if (ddm.length >= maxAllowed) return false;
            ddm.add(normId);
          } else {
            ddm.removeWhere((d) => d.toUpperCase() == normId);
          }

          tx.update(userRef, {
            'ddmFriendIds': ddm,
            'updatedAt': FieldValue.serverTimestamp(),
          });
          return true;
        });
      } catch (e) {
        print('ConflictPrevention.setDdm: $e');
        return false;
      }
    });
  }

  Future<bool> acceptFriendRequest({
    required String myDocKey,
    required String requesterId,
    required String requesterName,
  }) async {
    if (myDocKey.trim().isEmpty || requesterId.trim().isEmpty) return false;
    return runLocked('friend_req_$myDocKey', () async {
      try {
        return await _db.runTransaction<bool>((tx) async {
          final reqRef = _db
              .collection('elnaseh_usernames')
              .doc(myDocKey)
              .collection('friend_requests')
              .doc(requesterId);
          final reqSnap = await tx.get(reqRef);
          if (!reqSnap.exists) return false;

          final userRef = _db.collection('elnaseh_usernames').doc(myDocKey);
          final userSnap = await tx.get(userRef);
          final data = userSnap.data() ?? {};
          final friends = List<String>.from(data['friendIds'] ?? []);
          final normId = requesterId.trim().toUpperCase();

          if (!friends.any((f) => f.toUpperCase() == normId)) {
            friends.add(normId);
          }

          tx.delete(reqRef);
          tx.update(userRef, {
            'friendIds': friends,
            'updatedAt': FieldValue.serverTimestamp(),
          });
          return true;
        });
      } catch (e) {
        print('ConflictPrevention.acceptFriendRequest: $e');
        return false;
      }
    });
  }

  Future<bool> saveMessage({
    required String threadId,
    required String messageId,
    required Map<String, dynamic> data,
  }) async {
    if (threadId.trim().isEmpty || messageId.trim().isEmpty) return false;
    return runLocked('msg_$threadId', () async {
      try {
        await _db
            .collection('elnaseh_chats')
            .doc(threadId)
            .collection('messages')
            .doc(messageId)
            .set(data, SetOptions(merge: true))
            .timeout(const Duration(seconds: 5));
        return true;
      } catch (e) {
        print('ConflictPrevention.saveMessage: $e');
        return false;
      }
    });
  }
}
