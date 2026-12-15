import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../models/trusted_contact.dart';

class FriendDirectMessage {
  final String id;
  final String senderId;
  final String senderName;
  final String receiverId;
  final String text;
  final DateTime sentAt;
  final bool isOutgoing;
  final bool isLiked;
  final bool isSosAlert;
  final bool pendingSync;

  const FriendDirectMessage({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.receiverId,
    required this.text,
    required this.sentAt,
    required this.isOutgoing,
    this.isLiked = false,
    this.isSosAlert = false,
    this.pendingSync = false,
  });

  FriendDirectMessage copyWith({
    bool? isLiked,
    bool? isSosAlert,
    bool? pendingSync,
  }) {
    return FriendDirectMessage(
      id: id,
      senderId: senderId,
      senderName: senderName,
      receiverId: receiverId,
      text: text,
      sentAt: sentAt,
      isOutgoing: isOutgoing,
      isLiked: isLiked ?? this.isLiked,
      isSosAlert: isSosAlert ?? this.isSosAlert,
      pendingSync: pendingSync ?? this.pendingSync,
    );
  }

  Map<String, dynamic> toMap() => {
        'id': id,
        'senderId': senderId,
        'senderName': senderName,
        'receiverId': receiverId,
        'text': text,
        'sentAt': sentAt.toIso8601String(),
        'isLiked': isLiked,
        'isSosAlert': isSosAlert,
        'pendingSync': pendingSync,
      };

  factory FriendDirectMessage.fromMap(
    Map<String, dynamic> map, {
    required String currentUserId,
  }) {
    final sender = (map['senderId'] ?? '').toString().trim().toUpperCase();
    final receiver = (map['receiverId'] ?? '').toString().trim().toUpperCase();
    final me = currentUserId.trim().toUpperCase();
    final parsedDate =
        DateTime.tryParse((map['sentAt'] ?? '').toString()) ?? DateTime.now();
    final text = (map['text'] ?? '').toString();
    final detectedSos = map['isSosAlert'] == true ||
        text.startsWith('🚨') ||
        text.contains('نداء استغاثة');

    return FriendDirectMessage(
      id: (map['id'] ?? '').toString(),
      senderId: sender,
      senderName: (map['senderName'] ?? 'صديق').toString().trim(),
      receiverId: receiver,
      text: text,
      sentAt: parsedDate,
      isOutgoing: sender == me,
      isLiked: map['isLiked'] == true,
      isSosAlert: detectedSos,
      pendingSync: map['pendingSync'] == true,
    );
  }
}

class FriendsChatService {
  FriendsChatService._();
  static final FriendsChatService instance = FriendsChatService._();

  static const String _storagePrefix = 'elnaseh_friend_chat_v1_';
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final StreamController<String> _threadUpdatesController =
      StreamController<String>.broadcast();

  Stream<String> get onThreadUpdated => _threadUpdatesController.stream;

  String buildThreadId(String userA, String userB) {
    final cleanA = userA.trim().toUpperCase();
    final cleanB = userB.trim().toUpperCase();
    final sorted = [cleanA, cleanB]..sort();
    return '${sorted[0]}__${sorted[1]}';
  }

  String _prefsKey(String ownerId, String friendId) {
    return '$_storagePrefix${ownerId.trim().toUpperCase()}_${buildThreadId(ownerId, friendId)}';
  }

  Future<List<FriendDirectMessage>> loadLocalMessages({
    required String ownerUserId,
    required String friendUserId,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey(ownerUserId, friendUserId));
      if (raw == null || raw.trim().isEmpty) return const [];

      final decoded = jsonDecode(raw) as List<dynamic>;
      final list = decoded
          .whereType()
          .map((item) => FriendDirectMessage.fromMap(
                item.map((k, v) => MapEntry('$k', v)),
                currentUserId: ownerUserId,
              ))
          .toList()
        ..sort((a, b) => a.sentAt.compareTo(b.sentAt));

      return list;
    } catch (e) {
      debugPrint('❌ FriendsChatService.loadLocalMessages error: $e');
      return const [];
    }
  }

  Future<void> _saveLocalMessages({
    required String ownerUserId,
    required String friendUserId,
    required List<FriendDirectMessage> messages,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode(messages.map((m) => m.toMap()).toList());
      await prefs.setString(_prefsKey(ownerUserId, friendUserId), encoded);
    } catch (e) {
      debugPrint('❌ FriendsChatService._saveLocalMessages error: $e');
    }
  }

  /// إعادة رفع الرسائل التي حُفظت أثناء غياب الإنترنت بمجرد عودته
  Future<void> flushPendingCloudSync({
    required String ownerUserId,
    required String friendUserId,
    String friendName = '',
  }) async {
    final me = ownerUserId.trim().toUpperCase();
    final peer = friendUserId.trim().toUpperCase();
    if (me.isEmpty || peer.isEmpty) return;

    final current = List<FriendDirectMessage>.from(
      await loadLocalMessages(ownerUserId: me, friendUserId: peer),
    );
    if (current.isEmpty) return;

    final threadId = buildThreadId(me, peer);
    bool changed = false;
    final updated = <FriendDirectMessage>[];

    for (final msg in current) {
      if (!msg.pendingSync) {
        updated.add(msg);
        continue;
      }
      try {
        await _firestore.collection('friend_messages').doc(msg.id).set({
          'id': msg.id,
          'threadId': threadId,
          'senderId': msg.senderId.isNotEmpty ? msg.senderId : me,
          'senderName': msg.senderName.isNotEmpty ? msg.senderName : 'مستخدم',
          'receiverId': msg.receiverId.isNotEmpty ? msg.receiverId : peer,
          'receiverName': friendName.trim().isNotEmpty ? friendName.trim() : peer,
          'text': msg.text,
          'isRead': false,
          'isLiked': msg.isLiked,
          'isSosAlert': msg.isSosAlert,
          'sentAtMs': msg.sentAt.millisecondsSinceEpoch,
          'sentAtIso': msg.sentAt.toUtc().toIso8601String(),
          'createdAt': FieldValue.serverTimestamp(),
        }, SetOptions(merge: true)).timeout(const Duration(seconds: 8));

        updated.add(msg.copyWith(pendingSync: false));
        changed = true;
      } catch (_) {
        updated.add(msg);
      }
    }

    if (changed) {
      await _saveLocalMessages(
        ownerUserId: me,
        friendUserId: peer,
        messages: updated,
      );
      _threadUpdatesController.add(threadId);
    }
  }

  Stream<List<FriendDirectMessage>> watchCloudMessages({
    required String ownerUserId,
    required String friendUserId,
  }) {
    final me = ownerUserId.trim().toUpperCase();
    final peer = friendUserId.trim().toUpperCase();
    final threadId = buildThreadId(me, peer);

    return _firestore
        .collection('friend_messages')
        .where('threadId', isEqualTo: threadId)
        .limit(120)
        .snapshots()
        .map((snap) {
      final list = <FriendDirectMessage>[];
      for (final doc in snap.docs) {
        final data = doc.data();
        final sId = (data['senderId'] ?? '').toString().trim().toUpperCase();
        final rId = (data['receiverId'] ?? '').toString().trim().toUpperCase();
        final isBetweenUs =
            (sId == me && rId == peer) || (sId == peer && rId == me);
        if (!isBetweenUs) continue;

        final ms = data['sentAtMs'] is int
            ? data['sentAtMs'] as int
            : int.tryParse('${data['sentAtMs'] ?? 0}') ?? 0;
        final sentDate = ms > 0
            ? DateTime.fromMillisecondsSinceEpoch(ms)
            : (DateTime.tryParse((data['sentAtIso'] ?? '').toString()) ??
                DateTime.now());

        list.add(
          FriendDirectMessage.fromMap(
            {
              'id': data['id'] ?? doc.id,
              'senderId': sId,
              'senderName': data['senderName'],
              'receiverId': rId,
              'text': data['text'],
              'sentAt': sentDate.toIso8601String(),
              'isLiked': data['isLiked'] == true,
              'isSosAlert': data['isSosAlert'] == true,
              'pendingSync': false,
            },
            currentUserId: me,
          ),
        );
      }

      list.sort((a, b) => a.sentAt.compareTo(b.sentAt));

      if (list.isNotEmpty) {
        unawaited(
          _saveLocalMessages(
            ownerUserId: me,
            friendUserId: peer,
            messages: list,
          ),
        );
      }
      return list;
    });
  }

  Future<bool> sendMessageToFriend({
    required String ownerUserId,
    required String ownerName,
    required TrustedContact friend,
    required String text,
    required bool allowMessages,
    required bool messagesFromFriendsOnly,
    required List<String> blockedUsers,
  }) async {
    final cleanText = text.trim();
    if (cleanText.isEmpty) return false;
    if (!allowMessages) return false;

    final normalizedFriendId = friend.friendId.trim().toUpperCase();
    final normalizedFriendName = friend.displayName.trim().toLowerCase();

    final isBlocked = blockedUsers.any((b) {
      final cleanB = b.trim();
      return cleanB.toUpperCase() == normalizedFriendId ||
          cleanB.toLowerCase() == normalizedFriendName;
    });
    if (isBlocked) return false;

    if (messagesFromFriendsOnly && !friend.isTrusted) {
      return false;
    }

    final now = DateTime.now();
    final msgId = '${now.microsecondsSinceEpoch}';
    final cleanOwnerId = ownerUserId.trim().toUpperCase();
    final cleanOwnerName =
        ownerName.trim().isNotEmpty ? ownerName.trim() : 'مستخدم';
    final threadId = buildThreadId(cleanOwnerId, normalizedFriendId);

    bool syncedToCloud = false;
    try {
      await _firestore.collection('friend_messages').doc(msgId).set({
        'id': msgId,
        'threadId': threadId,
        'senderId': cleanOwnerId,
        'senderName': cleanOwnerName,
        'receiverId': normalizedFriendId,
        'receiverName': friend.displayName,
        'text': cleanText,
        'isRead': false,
        'isLiked': false,
        'isSosAlert': false,
        'sentAtMs': now.millisecondsSinceEpoch,
        'sentAtIso': now.toUtc().toIso8601String(),
        'createdAt': FieldValue.serverTimestamp(),
      }).timeout(const Duration(seconds: 8));
      syncedToCloud = true;
    } catch (e) {
      debugPrint('⚠️ FriendsChatService cloud sync queued/skipped: $e');
    }

    final localMsg = FriendDirectMessage(
      id: msgId,
      senderId: cleanOwnerId,
      senderName: cleanOwnerName,
      receiverId: normalizedFriendId,
      text: cleanText,
      sentAt: now,
      isOutgoing: true,
      isLiked: false,
      isSosAlert: false,
      pendingSync: !syncedToCloud,
    );

    final existing = List<FriendDirectMessage>.from(
      await loadLocalMessages(
        ownerUserId: cleanOwnerId,
        friendUserId: normalizedFriendId,
      ),
    )..add(localMsg);

    await _saveLocalMessages(
      ownerUserId: cleanOwnerId,
      friendUserId: normalizedFriendId,
      messages: existing,
    );
    _threadUpdatesController.add(threadId);

    return true;
  }

  Future<void> toggleMessageLike({
    required String ownerUserId,
    required String friendUserId,
    required String messageId,
    required bool nextLiked,
  }) async {
    final me = ownerUserId.trim().toUpperCase();
    final peer = friendUserId.trim().toUpperCase();

    final currentList = List<FriendDirectMessage>.from(
      await loadLocalMessages(ownerUserId: me, friendUserId: peer),
    );
    final updatedList = currentList
        .map((m) => m.id == messageId ? m.copyWith(isLiked: nextLiked) : m)
        .toList();
    await _saveLocalMessages(
      ownerUserId: me,
      friendUserId: peer,
      messages: updatedList,
    );

    try {
      await _firestore
          .collection('friend_messages')
          .doc(messageId)
          .set({'isLiked': nextLiked}, SetOptions(merge: true));
    } catch (e) {
      debugPrint('⚠️ FriendsChatService toggleMessageLike error: $e');
    }
  }
}
