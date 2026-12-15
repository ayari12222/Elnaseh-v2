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

  const FriendDirectMessage({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.receiverId,
    required this.text,
    required this.sentAt,
    required this.isOutgoing,
    this.isLiked = false,
  });

  FriendDirectMessage copyWith({bool? isLiked}) {
    return FriendDirectMessage(
      id: id,
      senderId: senderId,
      senderName: senderName,
      receiverId: receiverId,
      text: text,
      sentAt: sentAt,
      isOutgoing: isOutgoing,
      isLiked: isLiked ?? this.isLiked,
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

    return FriendDirectMessage(
      id: (map['id'] ?? '').toString(),
      senderId: sender,
      senderName: (map['senderName'] ?? 'صديق').toString().trim(),
      receiverId: receiver,
      text: (map['text'] ?? '').toString(),
      sentAt: parsedDate,
      isOutgoing: sender == me,
      isLiked: map['isLiked'] == true,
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
      debugPrint('FriendsChatService.loadLocalMessages error: $e');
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
      debugPrint('FriendsChatService._saveLocalMessages error: $e');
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

    final localMsg = FriendDirectMessage(
      id: msgId,
      senderId: cleanOwnerId,
      senderName: cleanOwnerName,
      receiverId: normalizedFriendId,
      text: cleanText,
      sentAt: now,
      isOutgoing: true,
      isLiked: false,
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
        'sentAtMs': now.millisecondsSinceEpoch,
        'sentAtIso': now.toUtc().toIso8601String(),
        'createdAt': FieldValue.serverTimestamp(),
      }).timeout(const Duration(seconds: 8));
    } catch (e) {
      debugPrint('FriendsChatService cloud sync queued/skipped: $e');
    }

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
      debugPrint('FriendsChatService toggleMessageLike error: $e');
    }
  }

  Future<void> retryUnsentMessages({
    required String ownerUserId,
    required String friendUserId,
  }) async {
    final me = ownerUserId.trim().toUpperCase();
    final peer = friendUserId.trim().toUpperCase();
    if (me.isEmpty || peer.isEmpty) return;

    final list = await loadLocalMessages(
      ownerUserId: me,
      friendUserId: peer,
    );
    for (final m in list) {
      if (!m.isOutgoing) continue;
      try {
        await _firestore.collection('friend_messages').doc(m.id).set({
          'id': m.id,
          'threadId': buildThreadId(me, peer),
          'senderId': m.senderId,
          'senderName': m.senderName,
          'receiverId': m.receiverId,
          'text': m.text,
          'isLiked': m.isLiked,
          'sentAtMs': m.sentAt.millisecondsSinceEpoch,
        }, SetOptions(merge: true));
      } catch (_) {}
    }
  }
}

class FriendsChatScreen extends StatefulWidget {
  final String ownerUserId;
  final String ownerName;
  final TrustedContact friend;
  final bool allowMessages;
  final bool messagesFromFriendsOnly;
  final List<String> blockedUsers;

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
  State<FriendsChatScreen> createState() => _FriendsChatScreenState();
}

class _FriendsChatScreenState extends State<FriendsChatScreen> {
  static const Color _bgDark = Color(0xFF121212);
  static const Color _surfaceDark = Color(0xFF181818);
  static const Color _cardDark = Color(0xFF1E1E1E);
  static const Color _accentBlue = Color(0xFF1E88E5);
  static const Color _accentCyan = Color(0xFF00E5FF);
  static const Color _sosRed = Color(0xFFD32F2F);

  final TextEditingController _msgCtrl = TextEditingController();
  final ScrollController _scrollCtrl = ScrollController();

  List<FriendDirectMessage> _localMessages = const [];
  bool _isSending = false;

  @override
  void initState() {
    super.initState();
    _loadCached();
  }

  Future<void> _loadCached() async {
    final msgs = await FriendsChatService.instance.loadLocalMessages(
      ownerUserId: widget.ownerUserId,
      friendUserId: widget.friend.friendId,
    );
    if (!mounted) return;
    setState(() => _localMessages = msgs);
    _scrollToBottom();
  }

  void _scrollToBottom() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_scrollCtrl.hasClients) return;
      _scrollCtrl.animateTo(
        _scrollCtrl.position.maxScrollExtent + 120,
        duration: const Duration(milliseconds: 250),
        curve: Curves.easeOut,
      );
    });
  }

  Future<void> _handleSend() async {
    final text = _msgCtrl.text.trim();
    if (text.isEmpty || _isSending) return;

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
      );

      if (!mounted) return;
      if (!ok) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('تعذر الإرسال بسبب إعدادات الرسائل أو الحظر'),
            backgroundColor: _sosRed,
          ),
        );
        return;
      }

      _msgCtrl.clear();
      await _loadCached();
    } finally {
      if (mounted) setState(() => _isSending = false);
    }
  }

  @override
  void dispose() {
    _msgCtrl.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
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
              Text(
                widget.friend.displayName,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(
                'معرف الصديق: ${widget.friend.friendId}',
                style: const TextStyle(color: _accentCyan, fontSize: 11),
              ),
            ],
          ),
        ),
        body: Column(
          children: [
            Expanded(
              child: StreamBuilder<List<FriendDirectMessage>>(
                stream: FriendsChatService.instance.watchCloudMessages(
                  ownerUserId: widget.ownerUserId,
                  friendUserId: widget.friend.friendId,
                ),
                builder: (context, snapshot) {
                  final messages =
                      (snapshot.hasData && snapshot.data!.isNotEmpty)
                          ? snapshot.data!
                          : _localMessages;

                  if (messages.isEmpty) {
                    return const Center(
                      child: Text(
                        'ابدأ المحادثة مع صديقك الآن',
                        style: TextStyle(color: Colors.white54, fontSize: 14),
                      ),
                    );
                  }

                  return ListView.builder(
                    controller: _scrollCtrl,
                    padding: const EdgeInsets.all(14),
                    itemCount: messages.length,
                    itemBuilder: (context, index) {
                      final m = messages[index];
                      final outgoing = m.isOutgoing;
                      return Align(
                        alignment: outgoing
                            ? Alignment.centerRight
                            : Alignment.centerLeft,
                        child: GestureDetector(
                          onDoubleTap: () {
                            FriendsChatService.instance.toggleMessageLike(
                              ownerUserId: widget.ownerUserId,
                              friendUserId: widget.friend.friendId,
                              messageId: m.id,
                              nextLiked: !m.isLiked,
                            );
                          },
                          child: Column(
                            crossAxisAlignment: outgoing
                                ? CrossAxisAlignment.start
                                : CrossAxisAlignment.end,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                margin: const EdgeInsets.only(bottom: 4),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 14,
                                  vertical: 10,
                                ),
                                constraints: BoxConstraints(
                                  maxWidth:
                                      MediaQuery.of(context).size.width * 0.76,
                                ),
                                decoration: BoxDecoration(
                                  color: outgoing
                                      ? _accentBlue.withValues(alpha: 0.28)
                                      : _cardDark,
                                  borderRadius: BorderRadius.circular(16),
                                  border: Border.all(
                                    color: outgoing
                                        ? _accentCyan.withValues(alpha: 0.5)
                                        : Colors.white12,
                                  ),
                                ),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      m.text,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 14,
                                        height: 1.4,
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      '${m.sentAt.hour.toString().padLeft(2, '0')}:${m.sentAt.minute.toString().padLeft(2, '0')}',
                                      style: const TextStyle(
                                        color: Colors.white54,
                                        fontSize: 10,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  GestureDetector(
                                    onTap: () {
                                      FriendsChatService.instance
                                          .toggleMessageLike(
                                        ownerUserId: widget.ownerUserId,
                                        friendUserId: widget.friend.friendId,
                                        messageId: m.id,
                                        nextLiked: !m.isLiked,
                                      );
                                    },
                                    child: Icon(
                                      m.isLiked
                                          ? Icons.favorite
                                          : Icons.favorite_border,
                                      size: 16,
                                      color: m.isLiked
                                          ? Colors.redAccent
                                          : Colors.white38,
                                    ),
                                  ),
                                ],
                              ),
                              const SizedBox(height: 8),
                            ],
                          ),
                        ),
                      );
                    },
                  );
                },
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
                      style: const TextStyle(color: Colors.white, fontSize: 14),
                      decoration: InputDecoration(
                        hintText: 'اكتب رسالة لصديقك...',
                        hintStyle: const TextStyle(color: Colors.white38),
                        filled: true,
                        fillColor: _cardDark,
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 14,
                          vertical: 10,
                        ),
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(16),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  CircleAvatar(
                    backgroundColor: _accentBlue,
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
