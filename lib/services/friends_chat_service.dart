import 'dart:async';
import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  final String? reaction;
  final String? replyToId;
  final String? replyToSender;
  final String? replyToText;
  final bool isPinned;
  final bool isDeletedForMe;
  final bool isUnsent;
  final bool isRead;
  final bool isHiddenRequest;

  const FriendDirectMessage({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.receiverId,
    required this.text,
    required this.sentAt,
    required this.isOutgoing,
    this.isLiked = false,
    this.reaction,
    this.replyToId,
    this.replyToSender,
    this.replyToText,
    this.isPinned = false,
    this.isDeletedForMe = false,
    this.isUnsent = false,
    this.isRead = false,
    this.isHiddenRequest = false,
  });

  FriendDirectMessage copyWith({
    bool? isLiked,
    String? reaction,
    bool clearReaction = false,
    String? replyToId,
    String? replyToSender,
    String? replyToText,
    bool? isPinned,
    bool? isDeletedForMe,
    bool? isUnsent,
    bool? isRead,
    bool? isHiddenRequest,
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
      reaction: clearReaction ? null : (reaction ?? this.reaction),
      replyToId: replyToId ?? this.replyToId,
      replyToSender: replyToSender ?? this.replyToSender,
      replyToText: replyToText ?? this.replyToText,
      isPinned: isPinned ?? this.isPinned,
      isDeletedForMe: isDeletedForMe ?? this.isDeletedForMe,
      isUnsent: isUnsent ?? this.isUnsent,
      isRead: isRead ?? this.isRead,
      isHiddenRequest: isHiddenRequest ?? this.isHiddenRequest,
    );
  }

  Map toMap() => {
        'id': id,
        'senderId': senderId,
        'senderName': senderName,
        'receiverId': receiverId,
        'text': text,
        'sentAt': sentAt.toIso8601String(),
        'isLiked': isLiked,
        'reaction': reaction,
        'replyToId': replyToId,
        'replyToSender': replyToSender,
        'replyToText': replyToText,
        'isPinned': isPinned,
        'isDeletedForMe': isDeletedForMe,
        'isUnsent': isUnsent,
        'isRead': isRead,
        'isHiddenRequest': isHiddenRequest,
      };

  factory FriendDirectMessage.fromMap(
    Map map, {
    required String currentUserId,
  }) {
    final sender = (map['senderId'] ?? '').toString().trim().toUpperCase();
    final receiver = (map['receiverId'] ?? '').toString().trim().toUpperCase();
    final me = currentUserId.trim().toUpperCase();
    final parsedDate =
        DateTime.tryParse((map['sentAt'] ?? '').toString()) ?? DateTime.now();

    final rawReaction = (map['reaction'] ?? '').toString().trim();
    final likedFlag = map['isLiked'] == true || rawReaction == 'like';

    return FriendDirectMessage(
      id: (map['id'] ?? '').toString(),
      senderId: sender,
      senderName: (map['senderName'] ?? 'صديق').toString().trim(),
      receiverId: receiver,
      text: (map['text'] ?? '').toString(),
      sentAt: parsedDate,
      isOutgoing: sender == me,
      isLiked: likedFlag,
      reaction: rawReaction.isNotEmpty
          ? rawReaction
          : (likedFlag ? 'like' : null),
      replyToId: (map['replyToId'] ?? '').toString().trim().isEmpty
          ? null
          : (map['replyToId'] ?? '').toString().trim(),
      replyToSender: (map['replyToSender'] ?? '').toString().trim().isEmpty
          ? null
          : (map['replyToSender'] ?? '').toString().trim(),
      replyToText: (map['replyToText'] ?? '').toString().trim().isEmpty
          ? null
          : (map['replyToText'] ?? '').toString().trim(),
      isPinned: map['isPinned'] == true,
      isDeletedForMe: map['isDeletedForMe'] == true,
      isUnsent: map['isUnsent'] == true,
      isRead: map['isRead'] == true,
      isHiddenRequest: map['isHiddenRequest'] == true,
    );
  }
}

class FriendsChatService {
  FriendsChatService._();
  static final FriendsChatService instance = FriendsChatService._();

  static const String _storagePrefix = 'elnaseh_friend_chat_v1_';
  static const String _metaPrefix = 'elnaseh_friend_chat_meta_v1_';
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final _threadUpdatesController = StreamController.broadcast();

  Stream get onThreadUpdated => _threadUpdatesController.stream;

  String buildThreadId(String userA, String userB) {
    final cleanA = userA.trim().toUpperCase();
    final cleanB = userB.trim().toUpperCase();
    final sorted = [cleanA, cleanB]..sort();
    return '${sorted[0]}__${sorted[1]}';
  }

  String _prefsKey(String ownerId, String friendId) {
    return '$_storagePrefix${ownerId.trim().toUpperCase()}_${buildThreadId(ownerId, friendId)}';
  }

  String _metaKey(String ownerId, String friendId) {
    return '$_metaPrefix${ownerId.trim().toUpperCase()}_${buildThreadId(ownerId, friendId)}';
  }

  Future loadThreadPreferences({
    required String ownerUserId,
    required String friendUserId,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_metaKey(ownerUserId, friendUserId));
      if (raw == null || raw.trim().isEmpty) {
        return {
          'bubbleColor': 0xFF1E88E5,
          'muted': false,
          'pinnedTop': false,
        };
      }
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return {
          'bubbleColor': decoded['bubbleColor'] is int
              ? decoded['bubbleColor'] as int
              : 0xFF1E88E5,
          'muted': decoded['muted'] == true,
          'pinnedTop': decoded['pinnedTop'] == true,
        };
      }
    } catch (_) {}
    return {
      'bubbleColor': 0xFF1E88E5,
      'muted': false,
      'pinnedTop': false,
    };
  }

  Future saveThreadPreferences({
    required String ownerUserId,
    required String friendUserId,
    required int bubbleColor,
    required bool muted,
    required bool pinnedTop,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _metaKey(ownerUserId, friendUserId),
        jsonEncode({
          'bubbleColor': bubbleColor,
          'muted': muted,
          'pinnedTop': pinnedTop,
        }),
      );
    } catch (_) {}
  }

  List _parseMessagesList(
    String raw, {
    required String ownerUserId,
  }) {
    final decoded = jsonDecode(raw);
    if (decoded is! List) return const [];

    final list = [];
    for (final item in decoded) {
      if (item is Map) {
        final normalizedMap = {};
        item.forEach((k, v) {
          normalizedMap['$k'] = v;
        });
        list.add(
          FriendDirectMessage.fromMap(
            normalizedMap,
            currentUserId: ownerUserId,
          ),
        );
      }
    }
    return list;
  }

  Future loadLocalMessages({
    required String ownerUserId,
    required String friendUserId,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey(ownerUserId, friendUserId));
      if (raw == null || raw.trim().isEmpty) return const [];

      final list = _parseMessagesList(raw, ownerUserId: ownerUserId)
          .where((m) => !m.isDeletedForMe && !m.isHiddenRequest)
          .toList()
        ..sort((a, b) => a.sentAt.compareTo(b.sentAt));

      return list;
    } catch (e) {
      debugPrint('FriendsChatService.loadLocalMessages error: $e');
      return const [];
    }
  }

  Future _saveLocalMessages({
    required String ownerUserId,
    required String friendUserId,
    required List messages,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode(messages.map((m) => m.toMap()).toList());
      await prefs.setString(_prefsKey(ownerUserId, friendUserId), encoded);
    } catch (e) {
      debugPrint('FriendsChatService._saveLocalMessages error: $e');
    }
  }

  Stream watchCloudMessages({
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
        .asyncMap((snap) async {
      final localList = await loadLocalMessages(
        ownerUserId: me,
        friendUserId: peer,
      );
      final localDeletedIds = localList
          .where((m) => m.isDeletedForMe)
          .map((m) => m.id)
          .toSet();

      final list = [];
      for (final doc in snap.docs) {
        final data = doc.data();
        final sId = (data['senderId'] ?? '').toString().trim().toUpperCase();
        final rId = (data['receiverId'] ?? '').toString().trim().toUpperCase();
        final isBetweenUs =
            (sId == me && rId == peer) || (sId == peer && rId == me);
        if (!isBetweenUs) continue;
        if (data['isHiddenRequest'] == true) continue;

        final msgId = (data['id'] ?? doc.id).toString();
        if (localDeletedIds.contains(msgId)) continue;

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
              'id': msgId,
              'senderId': sId,
              'senderName': data['senderName'],
              'receiverId': rId,
              'text': data['text'],
              'sentAt': sentDate.toIso8601String(),
              'isLiked': data['isLiked'] == true,
              'reaction': data['reaction'],
              'replyToId': data['replyToId'],
              'replyToSender': data['replyToSender'],
              'replyToText': data['replyToText'],
              'isPinned': data['isPinned'] == true,
              'isUnsent': data['isUnsent'] == true,
              'isRead': data['isRead'] == true,
              'isHiddenRequest': false,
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

  Stream watchHiddenRequests({
    required String receiverUserId,
  }) {
    final me = receiverUserId.trim().toUpperCase();
    return _firestore
        .collection('message_requests')
        .where('receiverId', isEqualTo: me)
        .where('status', isEqualTo: 'pending')
        .snapshots()
        .map((snap) {
      final items = [];
      for (final doc in snap.docs) {
        final d = doc.data();
        items.add({
          'id': (d['id'] ?? doc.id).toString(),
          'senderId': (d['senderId'] ?? '').toString().trim().toUpperCase(),
          'senderName': (d['senderName'] ?? 'مستخدم').toString().trim(),
          'receiverId': me,
          'text': (d['text'] ?? '').toString(),
          'sentAtMs': d['sentAtMs'] ?? 0,
        });
      }
      return items;
    });
  }

  Future acceptHiddenRequest(Map req) async {
    final id = (req['id'] ?? '').toString();
    final senderId = (req['senderId'] ?? '').toString().trim().toUpperCase();
    final senderName = (req['senderName'] ?? 'مستخدم').toString().trim();
    final receiverId =
        (req['receiverId'] ?? '').toString().trim().toUpperCase();
    final text = (req['text'] ?? '').toString();
    if (id.isEmpty || senderId.isEmpty || receiverId.isEmpty) return;

    final threadId = buildThreadId(receiverId, senderId);
    final now = DateTime.now();

    try {
      await _firestore.collection('message_requests').doc(id).set({
        'status': 'accepted',
        'acceptedAtMs': now.millisecondsSinceEpoch,
      }, SetOptions(merge: true));

      await _firestore.collection('friend_messages').doc(id).set({
        'id': id,
        'threadId': threadId,
        'senderId': senderId,
        'senderName': senderName,
        'receiverId': receiverId,
        'text': text,
        'isHiddenRequest': false,
        'isRead': true,
        'sentAtMs': now.millisecondsSinceEpoch,
        'sentAtIso': now.toUtc().toIso8601String(),
        'createdAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  Future rejectHiddenRequest(String requestId) async {
    if (requestId.trim().isEmpty) return;
    try {
      await _firestore
          .collection('message_requests')
          .doc(requestId.trim())
          .set({
        'status': 'rejected',
        'respondedAtMs': DateTime.now().millisecondsSinceEpoch,
      }, SetOptions(merge: true));
    } catch (_) {}
  }

  String? validateSendConditions({
    required String text,
    required TrustedContact friend,
    required bool allowMessages,
    required bool messagesFromFriendsOnly,
    required List blockedUsers,
  }) {
    if (text.trim().isEmpty) return 'اكتب نص الرسالة أولا';
    if (!allowMessages) return 'استقبال وإرسال الرسائل متوقف في الإعدادات';

    final normalizedFriendId = friend.friendId.trim().toUpperCase();
    final normalizedFriendName = friend.displayName.trim().toLowerCase();

    final isBlocked = blockedUsers.any((b) {
      final cleanB = b.toString().trim();
      return cleanB.toUpperCase() == normalizedFriendId ||
          cleanB.toLowerCase() == normalizedFriendName;
    });
    if (isBlocked) return 'هذا المستخدم موجود في قائمة الحظر';

    return null;
  }

  Future sendMessageToFriend({
    required String ownerUserId,
    required String ownerName,
    required TrustedContact friend,
    required String text,
    required bool allowMessages,
    required bool messagesFromFriendsOnly,
    required List blockedUsers,
    FriendDirectMessage? replyTo,
  }) async {
    final validationError = validateSendConditions(
      text: text,
      friend: friend,
      allowMessages: allowMessages,
      messagesFromFriendsOnly: messagesFromFriendsOnly,
      blockedUsers: blockedUsers,
    );
    if (validationError != null) return false;

    final cleanText = text.trim();
    final normalizedFriendId = friend.friendId.trim().toUpperCase();
    final now = DateTime.now();
    final msgId = '${now.microsecondsSinceEpoch}';
    final cleanOwnerId = ownerUserId.trim().toUpperCase();
    final cleanOwnerName =
        ownerName.trim().isNotEmpty ? ownerName.trim() : 'مستخدم';
    final threadId = buildThreadId(cleanOwnerId, normalizedFriendId);
    final goesToHiddenBox = !friend.isTrusted;

    final replySender = replyTo == null
        ? null
        : (replyTo.isOutgoing ? cleanOwnerName : replyTo.senderName);
    final replyText = replyTo == null
        ? null
        : (replyTo.isUnsent ? 'تم سحب الرسالة' : replyTo.text);

    if (goesToHiddenBox) {
      try {
        await _firestore.collection('message_requests').doc(msgId).set({
          'id': msgId,
          'threadId': threadId,
          'senderId': cleanOwnerId,
          'senderName': cleanOwnerName,
          'receiverId': normalizedFriendId,
          'receiverName': friend.displayName,
          'text': cleanText,
          'status': 'pending',
          'box': 'hidden_requests',
          'sentAtMs': now.millisecondsSinceEpoch,
          'sentAtIso': now.toUtc().toIso8601String(),
          'createdAt': FieldValue.serverTimestamp(),
        }).timeout(const Duration(seconds: 8));
      } catch (e) {
        debugPrint('FriendsChatService hidden request sync error: $e');
      }
      _threadUpdatesController.add(threadId);
      return true;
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
      replyToId: replyTo?.id,
      replyToSender: replySender,
      replyToText: replyText,
      isHiddenRequest: false,
    );

    final existing = List.from(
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
        'reaction': null,
        'replyToId': replyTo?.id,
        'replyToSender': replySender,
        'replyToText': replyText,
        'isPinned': false,
        'isUnsent': false,
        'isHiddenRequest': false,
        'sentAtMs': now.millisecondsSinceEpoch,
        'sentAtIso': now.toUtc().toIso8601String(),
        'createdAt': FieldValue.serverTimestamp(),
      }).timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('FriendsChatService cloud sync queued/skipped: $e');
    }

    return true;
  }

  Future setMessageReaction({
    required String ownerUserId,
    required String friendUserId,
    required String messageId,
    required String? reaction,
  }) async {
    final me = ownerUserId.trim().toUpperCase();
    final peer = friendUserId.trim().toUpperCase();
    final cleanReaction =
        (reaction != null && reaction.trim().isNotEmpty) ? reaction.trim() : null;
    final liked = cleanReaction == 'like';

    final currentList = List.from(
      await loadLocalMessages(ownerUserId: me, friendUserId: peer),
    );
    final updatedList = currentList
        .map(
          (m) => m.id == messageId
              ? m.copyWith(
                  reaction: cleanReaction,
                  clearReaction: cleanReaction == null,
                  isLiked: liked,
                )
              : m,
        )
        .toList();
    await _saveLocalMessages(
      ownerUserId: me,
      friendUserId: peer,
      messages: updatedList,
    );

    try {
      await _firestore.collection('friend_messages').doc(messageId).set({
        'reaction': cleanReaction,
        'isLiked': liked,
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('FriendsChatService setMessageReaction error: $e');
    }
  }

  Future toggleMessageLike({
    required String ownerUserId,
    required String friendUserId,
    required String messageId,
    required bool nextLiked,
  }) async {
    await setMessageReaction(
      ownerUserId: ownerUserId,
      friendUserId: friendUserId,
      messageId: messageId,
      reaction: nextLiked ? 'like' : null,
    );
  }

  Future togglePinMessage({
    required String ownerUserId,
    required String friendUserId,
    required String messageId,
    required bool nextPinned,
  }) async {
    final me = ownerUserId.trim().toUpperCase();
    final peer = friendUserId.trim().toUpperCase();

    final currentList = List.from(
      await loadLocalMessages(ownerUserId: me, friendUserId: peer),
    );
    final updatedList = currentList
        .map((m) => m.id == messageId ? m.copyWith(isPinned: nextPinned) : m)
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
          .set({'isPinned': nextPinned}, SetOptions(merge: true));
    } catch (e) {
      debugPrint('FriendsChatService togglePinMessage error: $e');
    }
  }

  Future deleteMessageForMe({
    required String ownerUserId,
    required String friendUserId,
    required String messageId,
  }) async {
    final me = ownerUserId.trim().toUpperCase();
    final peer = friendUserId.trim().toUpperCase();

    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_prefsKey(me, peer));
    if (raw != null && raw.trim().isNotEmpty) {
      try {
        final updated = _parseMessagesList(raw, ownerUserId: me)
            .map(
              (m) => m.id == messageId ? m.copyWith(isDeletedForMe: true) : m,
            )
            .toList();
        await prefs.setString(
          _prefsKey(me, peer),
          jsonEncode(updated.map((m) => m.toMap()).toList()),
        );
      } catch (e) {
        debugPrint('FriendsChatService deleteMessageForMe local error: $e');
      }
    }
  }

  Future unsendMessage({
    required String ownerUserId,
    required String friendUserId,
    required String messageId,
  }) async {
    final me = ownerUserId.trim().toUpperCase();
    final peer = friendUserId.trim().toUpperCase();

    final currentList = List.from(
      await loadLocalMessages(ownerUserId: me, friendUserId: peer),
    );
    final updatedList = currentList
        .map(
          (m) => m.id == messageId
              ? m.copyWith(
                  isUnsent: true,
                  isPinned: false,
                  clearReaction: true,
                  isLiked: false,
                )
              : m,
        )
        .toList();
    await _saveLocalMessages(
      ownerUserId: me,
      friendUserId: peer,
      messages: updatedList,
    );

    try {
      await _firestore.collection('friend_messages').doc(messageId).set({
        'isUnsent': true,
        'isPinned': false,
        'reaction': null,
        'isLiked': false,
        'text': '',
      }, SetOptions(merge: true));
    } catch (e) {
      debugPrint('FriendsChatService unsendMessage error: $e');
    }
  }

  Future retryUnsentMessages({
    required String ownerUserId,
    required String friendUserId,
  }) async {
    final me = ownerUserId.trim().toUpperCase();
    final peer = friendUserId.trim().toUpperCase();
    if (me.isEmpty || peer.isEmpty) {
      return;
    }

    final list = await loadLocalMessages(
      ownerUserId: me,
      friendUserId: peer,
    );
    for (final m in list) {
      if (!m.isOutgoing || m.isUnsent) continue;
      try {
        await _firestore.collection('friend_messages').doc(m.id).set({
          'id': m.id,
          'threadId': buildThreadId(me, peer),
          'senderId': m.senderId,
          'senderName': m.senderName,
          'receiverId': m.receiverId,
          'text': m.text,
          'isLiked': m.isLiked,
          'reaction': m.reaction,
          'replyToId': m.replyToId,
          'replyToSender': m.replyToSender,
          'replyToText': m.replyToText,
          'isPinned': m.isPinned,
          'sentAtMs': m.sentAt.millisecondsSinceEpoch,
        }, SetOptions(merge: true));
      } catch (_) {}
    }
  }
}

class _ReactionOption {
  final String key;
  final String label;
  final IconData icon;

  const _ReactionOption({
    required this.key,
    required this.label,
    required this.icon,
  });
}

class FriendsChatScreen extends StatefulWidget {
  final String ownerUserId;
  final String ownerName;
  final TrustedContact friend;
  final bool allowMessages;
  final bool messagesFromFriendsOnly;
  final List blockedUsers;

  const FriendsChatScreen({
    super.key,
    required this.ownerUserId,
    required this.ownerName,
    required this.friend,
    this.allowMessages = true,
    this.messagesFromFriendsOnly = false,
    this.blockedUsers = const [],
  });

  @override
  State createState() => _FriendsChatScreenState();
}

class _FriendsChatScreenState extends State {
  static const Color _bgDark = Color(0xFF121212);
  static const Color _surfaceDark = Color(0xFF181818);
  static const Color _cardDark = Color(0xFF1E1E1E);
  static const Color _accentCyan = Color(0xFF00E5FF);
  static const Color _sosRed = Color(0xFFD32F2F);
  static const List _quickReactions = [
    _ReactionOption(key: 'like', label: 'إعجاب', icon: Icons.favorite),
    _ReactionOption(
      key: 'laugh',
      label: 'مضحك',
      icon: Icons.sentiment_satisfied_alt,
    ),
    _ReactionOption(
      key: 'sad',
      label: 'تأثر',
      icon: Icons.sentiment_dissatisfied,
    ),
    _ReactionOption(key: 'agree', label: 'تأييد', icon: Icons.thumb_up),
    _ReactionOption(
      key: 'angry',
      label: 'غضب',
      icon: Icons.sentiment_very_dissatisfied,
    ),
    _ReactionOption(key: 'think', label: 'تفكير', icon: Icons.help_outline),
  ];
  static const List _bubbleColors = [
    0xFF1E88E5,
    0xFF6A1B9A,
    0xFF00838F,
    0xFF2E7D32,
  ];

  final TextEditingController _msgCtrl = TextEditingController();
  final TextEditingController _searchCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();

  List _localMessages = const [];
  FriendDirectMessage? _replyingTo;
  int _lastRenderedCount = 0;
  int _bubbleColorValue = 0xFF1E88E5;
  bool _muted = false;
  bool _pinnedTop = false;
  bool _searching = false;
  String _searchQuery = '';
  bool _isSending = false;

  @override
  void initState() {
    super.initState();
    _loadCached();
    _loadThreadPrefs();
  }

  _ReactionOption? _findReaction(String? key) {
    if (key == null || key.trim().isEmpty) return null;
    for (final opt in _quickReactions) {
      if (opt.key == key.trim()) return opt;
    }
    return null;
  }

  Future _loadThreadPrefs() async {
    final prefs = await FriendsChatService.instance.loadThreadPreferences(
      ownerUserId: widget.ownerUserId,
      friendUserId: widget.friend.friendId,
    );
    if (!mounted) return;
    setState(() {
      _bubbleColorValue = (prefs['bubbleColor'] as int?) ?? 0xFF1E88E5;
      _muted = prefs['muted'] == true;
      _pinnedTop = prefs['pinnedTop'] == true;
    });
  }

  Future _updateThreadPrefs({
    int? bubbleColor,
    bool? muted,
    bool? pinnedTop,
  }) async {
    final nextColor = bubbleColor ?? _bubbleColorValue;
    final nextMuted = muted ?? _muted;
    final nextPinned = pinnedTop ?? _pinnedTop;
    setState(() {
      _bubbleColorValue = nextColor;
      _muted = nextMuted;
      _pinnedTop = nextPinned;
    });
    await FriendsChatService.instance.saveThreadPreferences(
      ownerUserId: widget.ownerUserId,
      friendUserId: widget.friend.friendId,
      bubbleColor: nextColor,
      muted: nextMuted,
      pinnedTop: nextPinned,
    );
  }

  Future _loadCached() async {
    final msgs = await FriendsChatService.instance.loadLocalMessages(
      ownerUserId: widget.ownerUserId,
      friendUserId: widget.friend.friendId,
    );
    if (!mounted) return;
    setState(() {
      _localMessages = msgs;
      _lastRenderedCount = msgs.length;
    });
    _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollCtrl.hasClients) return;
      _scrollCtrl.animateTo(
        _scrollCtrl.position.maxScrollExtent + 140,
        duration: const Duration(milliseconds: 240),
        curve: Curves.easeOut,
      );
    });
  }

  String _formatDateBadge(DateTime dt) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final msgDay = DateTime(dt.year, dt.month, dt.day);
    if (msgDay == today) return 'اليوم';
    if (msgDay == today.subtract(const Duration(days: 1))) return 'أمس';
    return '${dt.year}/${dt.month.toString().padLeft(2, '0')}/${dt.day.toString().padLeft(2, '0')}';
  }

  bool _isSameDay(DateTime a, DateTime b) =>
      a.year == b.year && a.month == b.month && a.day == b.day;

  void _showNotice(String text, {Color bg = _cardDark}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(text), backgroundColor: bg),
    );
  }

  Future _openThreadDropdownMenu() async {
    if (!mounted) return;
    await showModalBottomSheet(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setSheetState) {
            return Directionality(
              textDirection: TextDirection.rtl,
              child: SafeArea(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 18),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.account_circle,
                        size: 56,
                        color: _accentCyan,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        widget.friend.displayName,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Text(
                        widget.friend.friendId,
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                      const SizedBox(height: 12),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                        children: [
                          _QuickActionCircle(
                            icon: Icons.person_outline,
                            label: 'الملف',
                            onTap: () {
                              Navigator.pop(ctx);
                              _showNotice(
                                '${widget.friend.displayName} - ${widget.friend.friendId}',
                              );
                            },
                          ),
                          _QuickActionCircle(
                            icon: Icons.search,
                            label: 'بحث',
                            onTap: () {
                              Navigator.pop(ctx);
                              setState(() => _searching = !_searching);
                            },
                          ),
                        ],
                      ),
                      const Divider(color: Colors.white12, height: 22),
                      ListTile(
                        leading: const Icon(Icons.palette, color: _accentCyan),
                        title: const Text(
                          'لون فقاعة الدردشة',
                          style: TextStyle(color: Colors.white),
                        ),
                        subtitle: Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Row(
                            children: _bubbleColors.map((cVal) {
                              final isSelected = _bubbleColorValue == cVal;
                              return GestureDetector(
                                onTap: () async {
                                  await _updateThreadPrefs(bubbleColor: cVal);
                                  setSheetState(() {});
                                },
                                child: Container(
                                  margin: const EdgeInsets.only(left: 10),
                                  width: 28,
                                  height: 28,
                                  decoration: BoxDecoration(
                                    color: Color(cVal),
                                    shape: BoxShape.circle,
                                    border: Border.all(
                                      color: isSelected
                                          ? Colors.white
                                          : Colors.transparent,
                                      width: 2,
                                    ),
                                  ),
                                ),
                              );
                            }).toList(),
                          ),
                        ),
                      ),
                      SwitchListTile(
                        value: _muted,
                        activeColor: _accentCyan,
                        secondary: const Icon(
                          Icons.notifications_off_outlined,
                          color: _accentCyan,
                        ),
                        title: const Text(
                          'كتم الرسائل',
                          style: TextStyle(color: Colors.white),
                        ),
                        onChanged: (val) async {
                          await _updateThreadPrefs(muted: val);
                          setSheetState(() {});
                        },
                      ),
                      SwitchListTile(
                        value: _pinnedTop,
                        activeColor: _accentCyan,
                        secondary: const Icon(
                          Icons.push_pin_outlined,
                          color: _accentCyan,
                        ),
                        title: const Text(
                          'تثبيت في الأعلى',
                          style: TextStyle(color: Colors.white),
                        ),
                        onChanged: (val) async {
                          await _updateThreadPrefs(pinnedTop: val);
                          setSheetState(() {});
                        },
                      ),
                      ListTile(
                        leading: const Icon(
                          Icons.flag_outlined,
                          color: _sosRed,
                        ),
                        title: const Text(
                          'إبلاغ',
                          style: TextStyle(
                            color: _sosRed,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        onTap: () {
                          Navigator.pop(ctx);
                          _showNotice('تم تسجيل ملاحظة الإبلاغ لهذه المحادثة');
                        },
                      ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future _handleSend() async {
    final text = _msgCtrl.text.trim();
    if (_isSending) return;

    final reason = FriendsChatService.instance.validateSendConditions(
      text: text,
      friend: widget.friend,
      allowMessages: widget.allowMessages,
      messagesFromFriendsOnly: widget.messagesFromFriendsOnly,
      blockedUsers: widget.blockedUsers,
    );

    if (reason != null) {
      _showNotice(reason, bg: _sosRed);
      return;
    }

    final currentReply = _replyingTo;
    setState(() => _isSending = true);
    try {
      final ok = await FriendsChatService.instance.sendMessageToFriend(
        ownerUserId: widget.ownerUserId,
        ownerName: widget.ownerName,
        friend: widget.friend,
        text: text,
        allowMessages: widget.allowMessages,
        messagesFromFriendsOnly: widget.messagesFromFriendsOnly,
        blockedUsers: widget.blockedUsers,
        replyTo: currentReply,
      );

      if (!mounted) return;
      if (!ok) {
        _showNotice(
          'تعذر إرسال الرسالة، تحقق من إعدادات المحادثة',
          bg: _sosRed,
        );
        return;
      }

      _msgCtrl.clear();
      setState(() => _replyingTo = null);
      await _loadCached();
      if (!widget.friend.isTrusted) {
        _showNotice('تم إرسال الرسالة إلى الصندوق المخفي (طلبات الرسائل)');
      }
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  Future _openMessageActionSheet(FriendDirectMessage msg) async {
    if (!mounted) return;
    final currentReaction = msg.reaction;

    await showModalBottomSheet(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 16, 16),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (!msg.isUnsent) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 10,
                        vertical: 8,
                      ),
                      decoration: BoxDecoration(
                        color: _bgDark,
                        borderRadius: BorderRadius.circular(18),
                        border: Border.all(color: Colors.white12),
                      ),
                      child: Row(
                        mainAxisAlignment: MainAxisAlignment.spaceAround,
                        children: _quickReactions.map((opt) {
                          final selected = currentReaction == opt.key;
                          return GestureDetector(
                            onTap: () async {
                              Navigator.pop(ctx);
                              await FriendsChatService.instance
                                  .setMessageReaction(
                                ownerUserId: widget.ownerUserId,
                                friendUserId: widget.friend.friendId,
                                messageId: msg.id,
                                reaction: selected ? null : opt.key,
                              );
                              await _loadCached();
                            },
                            child: Container(
                              padding: const EdgeInsets.all(8),
                              decoration: BoxDecoration(
                                color: selected
                                    ? Color(_bubbleColorValue)
                                        .withValues(alpha: 0.35)
                                    : Colors.transparent,
                                shape: BoxShape.circle,
                              ),
                              child: Icon(
                                opt.icon,
                                size: 20,
                                color: selected ? _accentCyan : Colors.white70,
                              ),
                            ),
                          );
                        }).toList(),
                      ),
                    ),
                    const SizedBox(height: 10),
                  ],
                  if (!msg.isUnsent)
                    ListTile(
                      leading: const Icon(Icons.reply, color: _accentCyan),
                      title: const Text(
                        'رد',
                        style: TextStyle(color: Colors.white),
                      ),
                      onTap: () {
                        Navigator.pop(ctx);
                        setState(() => _replyingTo = msg);
                      },
                    ),
                  if (!msg.isUnsent && msg.text.trim().isNotEmpty)
                    ListTile(
                      leading: const Icon(Icons.copy, color: _accentCyan),
                      title: const Text(
                        'نسخ',
                        style: TextStyle(color: Colors.white),
                      ),
                      onTap: () async {
                        Navigator.pop(ctx);
                        await Clipboard.setData(ClipboardData(text: msg.text));
                        _showNotice('تم نسخ الرسالة');
                      },
                    ),
                  if (!msg.isUnsent)
                    ListTile(
                      leading: Icon(
                        msg.isPinned ? Icons.push_pin : Icons.push_pin_outlined,
                        color: _accentCyan,
                      ),
                      title: Text(
                        msg.isPinned ? 'إلغاء التثبيت' : 'تثبيت',
                        style: const TextStyle(color: Colors.white),
                      ),
                      onTap: () async {
                        Navigator.pop(ctx);
                        await FriendsChatService.instance.togglePinMessage(
                          ownerUserId: widget.ownerUserId,
                          friendUserId: widget.friend.friendId,
                          messageId: msg.id,
                          nextPinned: !msg.isPinned,
                        );
                        await _loadCached();
                      },
                    ),
                  ListTile(
                    leading: const Icon(
                      Icons.delete_outline,
                      color: Colors.orangeAccent,
                    ),
                    title: const Text(
                      'حذف لي',
                      style: TextStyle(color: Colors.white),
                    ),
                    onTap: () async {
                      Navigator.pop(ctx);
                      await FriendsChatService.instance.deleteMessageForMe(
                        ownerUserId: widget.ownerUserId,
                        friendUserId: widget.friend.friendId,
                        messageId: msg.id,
                      );
                      await _loadCached();
                      _showNotice('تم حذف الرسالة من جهازك');
                    },
                  ),
                  if (msg.isOutgoing && !msg.isUnsent)
                    ListTile(
                      leading: const Icon(
                        Icons.undo_rounded,
                        color: _sosRed,
                      ),
                      title: const Text(
                        'سحب الرسالة',
                        style: TextStyle(
                          color: _sosRed,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      onTap: () async {
                        Navigator.pop(ctx);
                        await FriendsChatService.instance.unsendMessage(
                          ownerUserId: widget.ownerUserId,
                          friendUserId: widget.friend.friendId,
                          messageId: msg.id,
                        );
                        await _loadCached();
                        _showNotice('تم سحب الرسالة');
                      },
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  void dispose() {
    _msgCtrl.dispose();
    _searchCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final activeBubbleColor = Color(_bubbleColorValue);
    final activeRestriction = FriendsChatService.instance.validateSendConditions(
      text: 'check',
      friend: widget.friend,
      allowMessages: widget.allowMessages,
      messagesFromFriendsOnly: widget.messagesFromFriendsOnly,
      blockedUsers: widget.blockedUsers,
    );

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _surfaceDark,
          elevation: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Flexible(
                    child: Text(
                      widget.friend.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  if (_muted) ...[
                    const SizedBox(width: 6),
                    const Icon(
                      Icons.notifications_off,
                      color: Colors.white54,
                      size: 14,
                    ),
                  ],
                  if (_pinnedTop) ...[
                    const SizedBox(width: 4),
                    const Icon(
                      Icons.push_pin,
                      color: _accentCyan,
                      size: 14,
                    ),
                  ],
                ],
              ),
              Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(
                      color: activeRestriction == null
                          ? Colors.lightGreenAccent
                          : Colors.amberAccent,
                      shape: BoxShape.circle,
                    ),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: Text(
                      'معرف الصديق: ${widget.friend.friendId}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: _accentCyan,
                        fontSize: 11,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
          actions: [
            IconButton(
              icon: const Icon(Icons.more_vert, color: Colors.white),
              onPressed: _openThreadDropdownMenu,
            ),
          ],
        ),
        body: Column(
          children: [
            if (_searching)
              Container(
                color: _surfaceDark,
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
                child: TextField(
                  controller: _searchCtrl,
                  onChanged: (val) =>
                      setState(() => _searchQuery = val.trim().toLowerCase()),
                  style: const TextStyle(color: Colors.white, fontSize: 13),
                  decoration: InputDecoration(
                    hintText: 'ابحث داخل هذه المحادثة...',
                    hintStyle: const TextStyle(color: Colors.white38),
                    prefixIcon: const Icon(Icons.search, color: _accentCyan),
                    suffixIcon: IconButton(
                      icon: const Icon(Icons.close, color: Colors.white54),
                      onPressed: () {
                        _searchCtrl.clear();
                        setState(() {
                          _searching = false;
                          _searchQuery = '';
                        });
                      },
                    ),
                    filled: true,
                    fillColor: _cardDark,
                    contentPadding: const EdgeInsets.symmetric(vertical: 8),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(14),
                      borderSide: BorderSide.none,
                    ),
                  ),
                ),
              ),
            if (activeRestriction != null)
              Container(
                width: double.infinity,
                color: _sosRed.withValues(alpha: 0.18),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 8,
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.info_outline,
                      color: Colors.amberAccent,
                      size: 16,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        activeRestriction,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            Expanded(
              child: StreamBuilder(
                stream: FriendsChatService.instance.watchCloudMessages(
                  ownerUserId: widget.ownerUserId,
                  friendUserId: widget.friend.friendId,
                ),
                builder: (
                  BuildContext context,
                  snapshot,
                ) {
                  final List rawList =
                      (snapshot.hasData && snapshot.data is List && (snapshot.data as List).isNotEmpty)
                          ? (snapshot.data as List)
                          : _localMessages;
                  final List messages = rawList.where((m) {
                    if (m is! FriendDirectMessage) return false;
                    if (m.isDeletedForMe) return false;
                    if (_searchQuery.isEmpty) return true;
                    return m.text.toLowerCase().contains(_searchQuery);
                  }).toList();

                  if (messages.length != _lastRenderedCount) {
                    _lastRenderedCount = messages.length;
                    _scrollToBottom();
                  }

                  FriendDirectMessage? pinnedMsg;
                  for (final m in messages) {
                    if (m is FriendDirectMessage && m.isPinned && !m.isUnsent) {
                      pinnedMsg = m;
                    }
                  }

                  if (messages.isEmpty) {
                    return Center(
                      child: Padding(
                        padding: const EdgeInsets.all(24),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              padding: const EdgeInsets.all(16),
                              decoration: BoxDecoration(
                                color: _cardDark,
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: _accentCyan.withValues(alpha: 0.35),
                                ),
                              ),
                              child: const Icon(
                                Icons.forum_outlined,
                                color: _accentCyan,
                                size: 34,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              _searchQuery.isNotEmpty
                                  ? 'لا توجد نتائج مطابقة للبحث'
                                  : 'ابدأ المحادثة مع ${widget.friend.displayName}',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(
                              _searchQuery.isNotEmpty
                                  ? 'جرب كلمة أخرى للبحث'
                                  : 'اضغط مطولا على أي رسالة للتفاعل أو الرد أو النسخ',
                              textAlign: TextAlign.center,
                              style: const TextStyle(
                                color: Colors.white54,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    );
                  }

                  return Column(
                    children: [
                      if (pinnedMsg != null)
                        Container(
                          width: double.infinity,
                          color: _cardDark,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.push_pin,
                                color: _accentCyan,
                                size: 16,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  'مثبت: ${pinnedMsg.text}',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12,
                                  ),
                                ),
                              ),
                              GestureDetector(
                                onTap: () async {
                                  await FriendsChatService.instance
                                      .togglePinMessage(
                                    ownerUserId: widget.ownerUserId,
                                    friendUserId: widget.friend.friendId,
                                    messageId: pinnedMsg!.id,
                                    nextPinned: false,
                                  );
                                  await _loadCached();
                                },
                                child: const Icon(
                                  Icons.close,
                                  color: Colors.white54,
                                  size: 16,
                                ),
                              ),
                            ],
                          ),
                        ),
                      Expanded(
                        child: ListView.builder(
                          controller: _scrollCtrl,
                          padding: const EdgeInsets.fromLTRB(14, 12, 14, 16),
                          itemCount: messages.length,
                          itemBuilder: (context, index) {
                            final FriendDirectMessage m = messages[index];
                            final outgoing = m.isOutgoing;
                            final showDateChip = index == 0 ||
                                !_isSameDay(
                                    messages[index - 1].sentAt, m.sentAt);
                            final hasQuote = !m.isUnsent &&
                                m.replyToText != null &&
                                m.replyToText!.trim().isNotEmpty;
                            final reactionOpt = _findReaction(m.reaction);

                            return Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (showDateChip)
                                  Padding(
                                    padding:
                                        const EdgeInsets.symmetric(vertical: 8),
                                    child: Center(
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 12,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: _cardDark,
                                          borderRadius:
                                              BorderRadius.circular(12),
                                          border:
                                              Border.all(color: Colors.white12),
                                        ),
                                        child: Text(
                                          _formatDateBadge(m.sentAt),
                                          style: const TextStyle(
                                            color: Colors.white70,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                Align(
                                  alignment: outgoing
                                      ? Alignment.centerRight
                                      : Alignment.centerLeft,
                                  child: GestureDetector(
                                    onLongPress: () =>
                                        _openMessageActionSheet(m),
                                    onDoubleTap: m.isUnsent
                                        ? null
                                        : () async {
                                            await FriendsChatService.instance
                                                .toggleMessageLike(
                                              ownerUserId: widget.ownerUserId,
                                              friendUserId:
                                                  widget.friend.friendId,
                                              messageId: m.id,
                                              nextLiked: !m.isLiked,
                                            );
                                            await _loadCached();
                                          },
                                    child: Column(
                                      crossAxisAlignment: outgoing
                                          ? CrossAxisAlignment.start
                                          : CrossAxisAlignment.end,
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Container(
                                          margin:
                                              const EdgeInsets.only(bottom: 4),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 14,
                                            vertical: 10,
                                          ),
                                          constraints: BoxConstraints(
                                            maxWidth: MediaQuery.of(context)
                                                    .size
                                                    .width *
                                                0.76,
                                          ),
                                          decoration: BoxDecoration(
                                            color: m.isUnsent
                                                ? _cardDark.withValues(
                                                    alpha: 0.65)
                                                : (outgoing
                                                    ? activeBubbleColor
                                                    : _cardDark),
                                            borderRadius: BorderRadius.only(
                                              topLeft:
                                                  const Radius.circular(18),
                                              topRight:
                                                  const Radius.circular(18),
                                              bottomLeft: outgoing
                                                  ? const Radius.circular(18)
                                                  : const Radius.circular(4),
                                              bottomRight: outgoing
                                                  ? const Radius.circular(4)
                                                  : const Radius.circular(18),
                                            ),
                                            border: Border.all(
                                              color: outgoing
                                                  ? _accentCyan.withValues(
                                                      alpha: 0.45)
                                                  : Colors.white12,
                                            ),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              if (hasQuote)
                                                Container(
                                                  margin: const EdgeInsets.only(
                                                      bottom: 6),
                                                  padding:
                                                      const EdgeInsets.symmetric(
                                                    horizontal: 10,
                                                    vertical: 6,
                                                  ),
                                                  decoration: BoxDecoration(
                                                    color: Colors.black
                                                        .withValues(alpha: 0.25),
                                                    borderRadius:
                                                        BorderRadius.circular(
                                                            10),
                                                    border: Border(
                                                      right: BorderSide(
                                                        color: outgoing
                                                            ? Colors.white70
                                                            : _accentCyan,
                                                        width: 3,
                                                      ),
                                                    ),
                                                  ),
                                                  child: Column(
                                                    crossAxisAlignment:
                                                        CrossAxisAlignment
                                                            .start,
                                                    children: [
                                                      if (m.replyToSender !=
                                                          null)
                                                        Text(
                                                          m.replyToSender!,
                                                          maxLines: 1,
                                                          overflow: TextOverflow
                                                              .ellipsis,
                                                          style:
                                                              const TextStyle(
                                                            color: Colors.white,
                                                            fontSize: 11,
                                                            fontWeight:
                                                                FontWeight.bold,
                                                          ),
                                                        ),
                                                      Text(
                                                        m.replyToText!,
                                                        maxLines: 2,
                                                        overflow: TextOverflow
                                                            .ellipsis,
                                                        style:
                                                            const TextStyle(
                                                          color: Colors.white70,
                                                          fontSize: 12,
                                                        ),
                                                      ),
                                                    ],
                                                  ),
                                                ),
                                              Text(
                                                m.isUnsent
                                                    ? 'تم سحب الرسالة'
                                                    : m.text,
                                                style: TextStyle(
                                                  color: m.isUnsent
                                                      ? Colors.white54
                                                      : Colors.white,
                                                  fontStyle: m.isUnsent
                                                      ? FontStyle.italic
                                                      : FontStyle.normal,
                                                  fontSize: 14,
                                                  height: 1.42,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  if (m.isPinned &&
                                                      !m.isUnsent) ...[
                                                    const Icon(
                                                      Icons.push_pin,
                                                      size: 12,
                                                      color: Colors.white70,
                                                    ),
                                                    const SizedBox(width: 4),
                                                  ],
                                                  Text(
                                                    '${m.sentAt.hour.toString().padLeft(2, '0')}:${m.sentAt.minute.toString().padLeft(2, '0')}',
                                                    style: const TextStyle(
                                                      color: Colors.white70,
                                                      fontSize: 10,
                                                    ),
                                                  ),
                                                  if (outgoing) ...[
                                                    const SizedBox(width: 4),
                                                    Text(
                                                      m.isRead ? 'Vu' : 'OK',
                                                      style: TextStyle(
                                                        color: m.isRead
                                                            ? Colors.white
                                                            : Colors.white70,
                                                        fontSize: 10,
                                                        fontWeight:
                                                            FontWeight.bold,
                                                      ),
                                                    ),
                                                  ],
                                                ],
                                              ),
                                            ],
                                          ),
                                        ),
                                        if (!m.isUnsent && reactionOpt != null)
                                          Container(
                                            margin: const EdgeInsets.only(
                                                bottom: 4),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 8,
                                              vertical: 3,
                                            ),
                                            decoration: BoxDecoration(
                                              color: _cardDark,
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              border: Border.all(
                                                  color: Colors.white12),
                                            ),
                                            child: Row(
                                              mainAxisSize: MainAxisSize.min,
                                              children: [
                                                Icon(
                                                  reactionOpt.icon,
                                                  size: 13,
                                                  color: _accentCyan,
                                                ),
                                                const SizedBox(width: 4),
                                                Text(
                                                  reactionOpt.label,
                                                  style: const TextStyle(
                                                    color: Colors.white70,
                                                    fontSize: 10,
                                                  ),
                                                ),
                                              ],
                                            ),
                                          ),
                                        const SizedBox(height: 6),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            );
                          },
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
            if (_replyingTo != null)
              Container(
                color: _cardDark,
                padding:
                    const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                child: Row(
                  children: [
                    Container(
                      width: 3,
                      height: 32,
                      color: _accentCyan,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'رد على ${_replyingTo!.isOutgoing ? widget.ownerName : _replyingTo!.senderName}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: _accentCyan,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          Text(
                            _replyingTo!.isUnsent
                                ? 'تم سحب الرسالة'
                                : _replyingTo!.text,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 12,
                            ),
                          ),
                        ],
                      ),
                    ),
                    GestureDetector(
                      onTap: () => setState(() => _replyingTo = null),
                      child: const Icon(
                        Icons.close,
                        color: Colors.white54,
                        size: 18,
                      ),
                    ),
                  ],
                ),
              ),
            Container(
              color: _surfaceDark,
              padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _msgCtrl,
                      textInputAction: TextInputAction.send,
                      onSubmitted: (_) => _handleSend(),
                      style: const TextStyle(color: Colors.white, fontSize: 14),
                      decoration: InputDecoration(
                        hintText: 'Message...',
                        hintStyle: const TextStyle(color: Colors.white38),
                        filled: true,
                        fillColor: _cardDark,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 11,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(18),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  CircleAvatar(
                    backgroundColor: activeRestriction == null
                        ? activeBubbleColor
                        : Colors.white24,
                    child: IconButton(
                      icon: _isSending
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Icon(
                              Icons.send,
                              color: Colors.white,
                              size: 18,
                            ),
                      onPressed: _handleSend,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _QuickActionCircle extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onTap;

  const _QuickActionCircle({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            padding: const EdgeInsets.all(10),
            decoration: const BoxDecoration(
              color: Color(0xFF121212),
              shape: BoxShape.circle,
            ),
            child: Icon(icon, color: const Color(0xFF00E5FF), size: 20),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(color: Colors.white70, fontSize: 11),
          ),
        ],
      ),
    );
  }
}
