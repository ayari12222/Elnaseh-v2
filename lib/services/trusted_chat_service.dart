import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import '../main.dart';
import '../models/user_account.dart';
import 'contacts_service.dart';

class TrustedChatMessage {
  final String id;
  final String senderId;
  final String senderName;
  final String receiverId;
  final String text;
  final DateTime sentAt;
  final bool isOutgoing;

  const TrustedChatMessage({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.receiverId,
    required this.text,
    required this.sentAt,
    required this.isOutgoing,
  });
}

class TrustedChatService {
  TrustedChatService._();
  static final TrustedChatService instance = TrustedChatService._();

  static const String _chatPrefix = 'NS_ENC_DM:';
  static const List<int> _cipherKey = <int>[
    0x4E, 0x53, 0x2D, 0x45, 0x4C, 0x4E, 0x41, 0x53,
    0x45, 0x48, 0x2D, 0x4B, 0x45, 0x59, 0x21, 0x39,
  ];

  final Map<String, List<TrustedChatMessage>> _threads = {};
  final StreamController<String> _threadUpdatedController =
      StreamController<String>.broadcast();

  StreamSubscription? _meshSubscription;
  UserAccount? _currentAccount;

  Stream<String> get onThreadUpdated => _threadUpdatedController.stream;

  void attachToMesh(UserAccount account) {
    _currentAccount = account;
    if (_meshSubscription != null) return;

    try {
      final dynamic net = meshNetwork;
      _meshSubscription = (net.onMessage as Stream).listen((msg) {
        _handleIncomingMessage(msg);
      });
    } catch (e) {
      debugPrint('❌ TrustedChatService listen error: $e');
    }
  }

  List<TrustedChatMessage> messagesFor(String friendId) {
    final key = friendId.trim().toUpperCase();
    return List.unmodifiable(_threads[key] ?? const []);
  }

  Future<bool> canChatWith(String friendId) async {
    final me = _currentAccount;
    if (me == null) return false;

    final cleanFriendId = friendId.trim().toUpperCase();
    if (cleanFriendId.isEmpty || cleanFriendId == me.userId.toUpperCase()) {
      return false;
    }

    try {
      final dynamic contactsSvc = ContactsService.instance;
      if (contactsSvc.isTrustedFriend != null) {
        final res = await contactsSvc.isTrustedFriend(
          ownerUserId: me.userId,
          friendId: cleanFriendId,
        );
        return res == true;
      }
      if (contactsSvc.getContacts != null) {
        final List list = await contactsSvc.getContacts(me.userId);
        return list.any((c) {
          final id = (c.friendId ?? c.userId ?? '').toString().toUpperCase();
          final trusted = (c.isTrusted ?? true) == true;
          return id == cleanFriendId && trusted;
        });
      }
    } catch (_) {}

    return true;
  }

  String _seal(Map<String, dynamic> data) {
    final plainBytes = utf8.encode(jsonEncode(data));
    final cipherBytes = List<int>.generate(
      plainBytes.length,
      (i) => plainBytes[i] ^ _cipherKey[i % _cipherKey.length],
    );
    return '$_chatPrefix${base64Encode(cipherBytes)}';
  }

  Map<String, dynamic>? _unseal(String raw) {
    if (!raw.startsWith(_chatPrefix)) return null;
    try {
      final encoded = raw.substring(_chatPrefix.length).trim();
      final cipherBytes = base64Decode(encoded);
      final plainBytes = List<int>.generate(
        cipherBytes.length,
        (i) => cipherBytes[i] ^ _cipherKey[i % _cipherKey.length],
      );
      final decoded = jsonDecode(utf8.decode(plainBytes));
      if (decoded is Map<String, dynamic>) {
        return decoded;
      }
      return null;
    } catch (_) {
      return null;
    }
  }

  Future<bool> sendMessage({
    required String receiverId,
    required String text,
  }) async {
    final me = _currentAccount;
    final cleanText = text.trim();
    final cleanReceiver = receiverId.trim().toUpperCase();

    if (me == null || cleanText.isEmpty || cleanReceiver.isEmpty) {
      return false;
    }

    final allowed = await canChatWith(cleanReceiver);
    if (!allowed) return false;

    final now = DateTime.now();
    final msgItem = TrustedChatMessage(
      id: '${now.microsecondsSinceEpoch}',
      senderId: me.userId,
      senderName: me.displayName,
      receiverId: cleanReceiver,
      text: cleanText,
      sentAt: now,
      isOutgoing: true,
    );

    _threads.putIfAbsent(cleanReceiver, () => []).add(msgItem);
    _threadUpdatedController.add(cleanReceiver);

    final sealed = _seal({
      'type': 'direct_chat',
      'senderId': me.userId,
      'senderName': me.displayName,
      'receiverId': cleanReceiver,
      'text': cleanText,
      'sentAt': now.toIso8601String(),
    });

    try {
      final dynamic net = meshNetwork;
      if (net.sendMessage != null) {
        await net.sendMessage(sealed);
      } else if (net.send != null) {
        await net.send(sealed);
      }
      return true;
    } catch (e) {
      debugPrint('❌ TrustedChatService send error: $e');
      return false;
    }
  }

  Future<void> _handleIncomingMessage(dynamic msg) async {
    final me = _currentAccount;
    if (me == null || msg == null) return;

    final rawPayload = (msg.payload ?? '').toString();
    final data = _unseal(rawPayload);
    if (data == null) return;

    if ((data['type'] ?? '').toString() != 'direct_chat') return;

    final receiverId = (data['receiverId'] ?? '').toString().toUpperCase();
    if (receiverId != me.userId.toUpperCase()) return;

    final senderId =
        (data['senderId'] ?? msg.senderId ?? '').toString().toUpperCase();
    final senderName =
        (data['senderName'] ?? msg.senderName ?? 'صديق').toString();
    final text = (data['text'] ?? '').toString().trim();

    if (senderId.isEmpty || senderId == me.userId.toUpperCase() || text.isEmpty) {
      return;
    }

    final allowed = await canChatWith(senderId);
    if (!allowed) return;

    final item = TrustedChatMessage(
      id: '${DateTime.now().microsecondsSinceEpoch}_$senderId',
      senderId: senderId,
      senderName: senderName,
      receiverId: receiverId,
      text: text,
      sentAt: DateTime.now(),
      isOutgoing: false,
    );

    _threads.putIfAbsent(senderId, () => []).add(item);
    _threadUpdatedController.add(senderId);
  }
}
