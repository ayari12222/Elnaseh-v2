import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../main.dart';
import '../models/user_account.dart';
import 'contacts_service.dart';

class SavedFriend {
  final String friendId;
  final String displayName;
  final DateTime addedAt;

  const SavedFriend({
    required this.friendId,
    required this.displayName,
    required this.addedAt,
  });

  Map<String, dynamic> toJson() => {
        'friendId': friendId,
        'displayName': displayName,
        'addedAt': addedAt.toIso8601String(),
      };

  factory SavedFriend.fromJson(Map<String, dynamic> json) => SavedFriend(
        friendId: (json['friendId'] ?? '').toString().toUpperCase(),
        displayName: (json['displayName'] ?? 'صديق').toString(),
        addedAt: DateTime.tryParse((json['addedAt'] ?? '').toString()) ??
            DateTime.now(),
      );
}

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

  Map<String, dynamic> toJson() => {
        'id': id,
        'senderId': senderId,
        'senderName': senderName,
        'receiverId': receiverId,
        'text': text,
        'sentAt': sentAt.toIso8601String(),
        'isOutgoing': isOutgoing,
      };

  factory TrustedChatMessage.fromJson(Map<String, dynamic> json) =>
      TrustedChatMessage(
        id: (json['id'] ?? '').toString(),
        senderId: (json['senderId'] ?? '').toString(),
        senderName: (json['senderName'] ?? '').toString(),
        receiverId: (json['receiverId'] ?? '').toString(),
        text: (json['text'] ?? '').toString(),
        sentAt: DateTime.tryParse((json['sentAt'] ?? '').toString()) ??
            DateTime.now(),
        isOutgoing: (json['isOutgoing'] ?? false) == true,
      );
}

class TrustedChatService {
  TrustedChatService._();
  static final TrustedChatService instance = TrustedChatService._();

  static const String _chatPrefix = 'NS_ENC_DM:';
  static const List<int> _cipherKey = <int>[
    0x4E, 0x53, 0x2D, 0x45, 0x4C, 0x4E, 0x41, 0x53,
    0x45, 0x48, 0x2D, 0x4B, 0x45, 0x59, 0x21, 0x39,
  ];

  final Map<String, SavedFriend> _savedFriends = {};
  final Map<String, List<TrustedChatMessage>> _threads = {};
  final StreamController<String> _threadUpdatedController =
      StreamController<String>.broadcast();
  final StreamController<void> _friendsUpdatedController =
      StreamController<void>.broadcast();

  StreamSubscription? _meshSubscription;
  UserAccount? _currentAccount;
  bool _storageLoaded = false;

  Stream<String> get onThreadUpdated => _threadUpdatedController.stream;
  Stream<void> get onFriendsUpdated => _friendsUpdatedController.stream;

  List<SavedFriend> get savedFriends {
    final list = _savedFriends.values.toList();
    list.sort((a, b) => b.addedAt.compareTo(a.addedAt));
    return List.unmodifiable(list);
  }

  Future<File> _storageFile() async {
    final dir = await getApplicationDocumentsDirectory();
    final ownerSuffix =
        (_currentAccount?.userId ?? 'default').replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_');
    return File('${dir.path}/elnaseh_trusted_chat_$ownerSuffix.json');
  }

  Future<void> _loadLocalStorage() async {
    if (_storageLoaded) return;
    _storageLoaded = true;
    try {
      final file = await _storageFile();
      if (!await file.exists()) return;

      final content = await file.readAsString();
      if (content.trim().isEmpty) return;

      final decoded = jsonDecode(content);
      if (decoded is! Map<String, dynamic>) return;

      final friendsRaw = decoded['friends'];
      if (friendsRaw is List) {
        for (final item in friendsRaw) {
          if (item is Map<String, dynamic>) {
            final friend = SavedFriend.fromJson(item);
            if (friend.friendId.isNotEmpty) {
              _savedFriends[friend.friendId] = friend;
            }
          }
        }
      }

      final threadsRaw = decoded['threads'];
      if (threadsRaw is Map<String, dynamic>) {
        threadsRaw.forEach((friendId, msgsRaw) {
          if (msgsRaw is List) {
            final key = friendId.toUpperCase();
            _threads[key] = msgsRaw
                .whereType>()
                .map(TrustedChatMessage.fromJson)
                .toList();
          }
        });
      }

      _friendsUpdatedController.add(null);
    } catch (e) {
      debugPrint('❌ TrustedChatService load error: $e');
    }
  }

  Future<void> _saveLocalStorage() async {
    try {
      final file = await _storageFile();
      final threadsJson = <String, dynamic>{};
      _threads.forEach((key, list) {
        threadsJson[key] = list.map((m) => m.toJson()).toList();
      });

      final payload = jsonEncode({
        'friends': _savedFriends.values.map((f) => f.toJson()).toList(),
        'threads': threadsJson,
      });
      await file.writeAsString(payload, flush: true);
    } catch (e) {
      debugPrint('❌ TrustedChatService save error: $e');
    }
  }

  Future<void> saveFriend({
    required String friendId,
    required String displayName,
  }) async {
    final me = _currentAccount;
    final cleanId = friendId.trim().toUpperCase();
    if (cleanId.isEmpty) return;
    if (me != null && cleanId == me.userId.toUpperCase()) return;

    await _loadLocalStorage();

    final existing = _savedFriends[cleanId];
    final cleanName = displayName.trim().isNotEmpty
        ? displayName.trim()
        : (existing?.displayName ?? cleanId);

    _savedFriends[cleanId] = SavedFriend(
      friendId: cleanId,
      displayName: cleanName,
      addedAt: existing?.addedAt ?? DateTime.now(),
    );

    if (me != null) {
      try {
        await ContactsService.instance.addOrUpdateContact(
          ownerUserId: me.userId,
          friendId: cleanId,
          displayName: cleanName,
          isTrusted: true,
        );
      } catch (_) {}
    }

    await _saveLocalStorage();
    _friendsUpdatedController.add(null);
  }

  void attachToMesh(UserAccount account) {
    final accountChanged = _currentAccount?.userId != account.userId;
    _currentAccount = account;
    if (accountChanged) {
      _storageLoaded = false;
      _savedFriends.clear();
      _threads.clear();
    }
    _loadLocalStorage();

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

    await _loadLocalStorage();
    if (_savedFriends.containsKey(cleanFriendId)) {
      return true;
    }

    try {
      final dynamic contactsSvc = ContactsService.instance;
      if (contactsSvc.isTrustedFriend != null) {
        final res = await contactsSvc.isTrustedFriend(
          ownerUserId: me.userId,
          friendId: cleanFriendId,
        );
        if (res == true) return true;
      }
      if (contactsSvc.getContacts != null) {
        final List list = await contactsSvc.getContacts(me.userId);
        final found = list.any((c) {
          final id = (c.friendId ?? c.userId ?? '').toString().toUpperCase();
          final trusted = (c.isTrusted ?? true) == true;
          return id == cleanFriendId && trusted;
        });
        if (found) return true;
      }
    } catch (_) {}

    return false;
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
    await _saveLocalStorage();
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
      return true;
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

    await saveFriend(friendId: senderId, displayName: senderName);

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
    await _saveLocalStorage();
    _threadUpdatedController.add(senderId);
  }
}
