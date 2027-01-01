import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../main.dart';
import '../mesh/mesh_service.dart';
import '../models/user_account.dart';
import 'freind_sync.dart';
import 'friend_crypto_service.dart';

class TrustedChatMessage {
  final String id;
  final String senderId;
  final String senderName;
  final String receiverId;
  final String text;
  final DateTime timestamp;
  final bool isOutgoing;
  final String? via; // 'mesh' أو 'cloud' أو null
  final String? originalEnvelope; // للرسائل المشفرة

  TrustedChatMessage({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.receiverId,
    required this.text,
    required this.timestamp,
    required this.isOutgoing,
    this.via,
    this.originalEnvelope,
  });

  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'senderId': senderId,
      'senderName': senderName,
      'receiverId': receiverId,
      'text': text,
      'timestamp': timestamp.toIso8601String(),
      'isOutgoing': isOutgoing,
      'via': via,
      'originalEnvelope': originalEnvelope,
    };
  }

  factory TrustedChatMessage.fromJson(Map<String, dynamic> json) {
    return TrustedChatMessage(
      id: (json['id'] ?? '').toString(),
      senderId: (json['senderId'] ?? '').toString().toUpperCase(),
      senderName: (json['senderName'] ?? '').toString(),
      receiverId: (json['receiverId'] ?? '').toString().toUpperCase(),
      text: (json['text'] ?? '').toString(),
      timestamp: DateTime.tryParse((json['timestamp'] ?? '').toString()) ??
          DateTime.now(),
      isOutgoing: json['isOutgoing'] == true,
      via: json['via']?.toString(),
      originalEnvelope: json['originalEnvelope']?.toString(),
    );
  }
}

class TrustedChatService {
  TrustedChatService._();
  static final TrustedChatService instance = TrustedChatService._();

  static const String _fallbackOwnerId = 'NS-OWNER-01';
  static const String _fallbackOwnerName = 'أحمد';

  UserAccount? _currentAccount;
  StreamSubscription<MeshMessage>? _meshSubscription;
  final Map<String, List<TrustedChatMessage>> _threads = {};
  final StreamController<Map<String, List<TrustedChatMessage>>>
      _threadsController =
      StreamController<Map<String, List<TrustedChatMessage>>>.broadcast();

  final Set<String> _seenMessageIds = {};

  String get _accountId {
    final id = (_currentAccount?.userId ?? _fallbackOwnerId).trim().toUpperCase();
    return id;
  }

  String get _accountName {
    final name = (_currentAccount?.displayName ?? _fallbackOwnerName).trim();
    return name.isNotEmpty ? name : _fallbackOwnerName;
  }

  Stream<Map<String, List<TrustedChatMessage>>> get threadsStream =>
      _threadsController.stream;

  Map<String, List<TrustedChatMessage>> get allThreads {
    final copy = <String, List<TrustedChatMessage>>{};
    _threads.forEach((key, value) {
      copy[key] = List.unmodifiable(value);
    });
    return copy;
  }

  List<TrustedChatMessage> messagesFor(String peerId) {
    final cleanId = peerId.trim().toUpperCase();
    return List.unmodifiable(_threads[cleanId] ?? []);
  }

  // 🔧 تخزين محلي معزول بمعرف الحساب
  Future<File> _storageFile() async {
    final dir = await getApplicationDocumentsDirectory();
    final idPart = _accountId.toLowerCase();
    return File('${dir.path}/elnaseh_trusted_chats_$idPart.json');
  }

  // 🔧 مفتاح prefs معزول بمعرف الحساب
  String _prefsKey(String base) => '${base}_$_accountId';

  Future<void> attachToMesh(UserAccount account) async {
    _currentAccount = account;

    // 1. ربط نطاق التشفير بالحساب الحالي
    try {
      await FriendCryptoService.instance.bindAccountScope(_accountId);
      await FriendCryptoService.instance.ensureInitialized();
    } catch (e) {
      debugPrint('TrustedChatService bindAccountScope error: $e');
    }

    // 2. تحميل المحادثات المحلية للحساب الحالي
    await _loadLocalStorage();

    // 3. إلغاء الاستماع القديم وبدء الاستماع للرسائل الجديدة
    _meshSubscription?.cancel();
    _meshSubscription = _listenMesh();

    // 4. محاولة بدء Mesh في الخلفية (لا نعطل التطبيق لو فشل)
    try {
      await FriendSyncService.instance.syncFriendsToRadar();
    } catch (e) {
      debugPrint('TrustedChatService start mesh error: $e');
    }
  }

  StreamSubscription<MeshMessage>? _listenMesh() {
    try {
      return FriendSyncService.instance.meshMessages.listen(
        (msg) async {
          if (msg.type != 'chat') return;

          final fromId = msg.fromId.trim().toUpperCase();
          final myId = _accountId;

          // تجاهل الرسائل المرسلة من الحساب نفسه (echo)
          if (fromId.isNotEmpty && fromId == myId) return;

          String rawText = msg.text.trim();
          if (rawText.isEmpty) return;

          String incomingId = (msg.messageId ?? '').trim();
          String? originalEnvelope;

          // 🔧 فك تشفير الرسائل v2/v3 إذا كانت JSON
          if (rawText.startsWith('{') &&
              (rawText.contains('"v":2') || rawText.contains('"v":3'))) {
            originalEnvelope = rawText;
            try {
              final decoded = jsonDecode(rawText);
              if (decoded is Map) {
                final env = Map<String, dynamic>.from(decoded);
                final cryptoSvc = FriendCryptoService.instance;
                await cryptoSvc.ensureInitialized();

                // حفظ مفاتيح الطرف الآخر إذا لم تكن محفوظة
                final peerX = (env['senderX25519'] ?? '').toString().trim();
                final peerEd = (env['senderEdPub'] ?? '').toString().trim();
                if (fromId.isNotEmpty && peerX.isNotEmpty && peerEd.isNotEmpty) {
                  try {
                    await cryptoSvc.savePeerKeys(
                      peerId: fromId,
                      x25519PubB64: peerX,
                      ed25519PubB64: peerEd,
                    );
                  } catch (_) {}
                }

                final decrypted = await cryptoSvc.tryDecryptEnvelope(
                  peerId: fromId,
                  envelope: env,
                );
                if (decrypted != null) {
                  rawText = decrypted;
                  incomingId =
                      (env['messageId'] ?? incomingId).toString().trim();
                } else {
                  debugPrint('[TrustedChat] failed to decrypt envelope');
                  return;
                }
              }
            } catch (e) {
              debugPrint('[TrustedChat] decrypt error: $e');
              return;
            }
          }

          // منع التكرار
          if (incomingId.isNotEmpty) {
            if (_seenMessageIds.contains(incomingId)) return;
            _seenMessageIds.add(incomingId);
          }

          final incoming = TrustedChatMessage(
            id: incomingId.isNotEmpty
                ? incomingId
                : '${DateTime.now().microsecondsSinceEpoch}_$fromId',
            senderId: fromId.isNotEmpty ? fromId : 'PEER',
            senderName: msg.fromName.trim().isNotEmpty
                ? msg.fromName.trim()
                : (fromId.isNotEmpty ? fromId : 'مستخدم'),
            receiverId: myId,
            text: rawText,
            timestamp: DateTime.now(),
            isOutgoing: false,
            via: 'mesh',
            originalEnvelope: originalEnvelope,
          );

          _appendMessage(
            threadKey: incoming.senderId,
            message: incoming,
          );
        },
        onError: (Object e) {
          debugPrint('TrustedChatService mesh listener error: $e');
        },
      );
    } catch (e) {
      debugPrint('TrustedChatService _listenMesh error: $e');
      return null;
    }
  }

  Future<void> _loadLocalStorage() async {
    try {
      final file = await _storageFile();
      if (!await file.exists()) {
        _emitThreads();
        return;
      }

      final raw = await file.readAsString();
      if (raw.trim().isEmpty) {
        _emitThreads();
        return;
      }

      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) {
        _emitThreads();
        return;
      }

      _threads.clear();
      final threadsRaw = decoded['threads'];
      if (threadsRaw is Map) {
        threadsRaw.forEach((friendId, msgsRaw) {
          if (msgsRaw is List) {
            final key = friendId.toString().toUpperCase();
            final parsedList = <TrustedChatMessage>[];
            for (final item in msgsRaw) {
              if (item is Map<String, dynamic>) {
                parsedList.add(TrustedChatMessage.fromJson(item));
              } else if (item is Map) {
                parsedList.add(
                  TrustedChatMessage.fromJson(
                    Map<String, dynamic>.from(item),
                  ),
                );
              }
            }
            _threads[key] = parsedList;
          }
        });
      }

      _emitThreads();
    } catch (e) {
      debugPrint('TrustedChatService load error: $e');
    }
  }

  Future<void> _saveLocalStorage() async {
    try {
      final file = await _storageFile();
      final threadsMap = <String, dynamic>{};
      _threads.forEach((key, list) {
        threadsMap[key] = list.map((item) => item.toJson()).toList();
      });

      final payload = {
        'updatedAt': DateTime.now().toIso8601String(),
        'accountId': _accountId,
        'threads': threadsMap,
      };
      await file.writeAsString(jsonEncode(payload), flush: true);

      // نسخة احتياطية في SharedPreferences (معزولة)
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
          _prefsKey('elnaseh_trusted_chats_backup_v1'),
          jsonEncode(payload),
        );
      } catch (_) {}
    } catch (e) {
      debugPrint('TrustedChatService save error: $e');
    }
  }

  void _appendMessage({
    required String threadKey,
    required TrustedChatMessage message,
  }) {
    final key = threadKey.trim().toUpperCase();
    if (key.isEmpty) return;

    final list = _threads.putIfAbsent(key, () => []);
    list.add(message);
    _emitThreads();
    unawaited(_saveLocalStorage());
  }

  Future<bool> sendMessage({
    required String targetUserId,
    required String text,
  }) async {
    final cleanTargetId = targetUserId.trim().toUpperCase();
    final cleanText = text.trim();
    if (cleanTargetId.isEmpty || cleanText.isEmpty) {
      return false;
    }

    final myId = _accountId;
    final myName = _accountName;

    final now = DateTime.now();
    final localId = 'local_${now.microsecondsSinceEpoch}';

    // 1. إنشاء الرسالة المحلية
    final outgoing = TrustedChatMessage(
      id: localId,
      senderId: myId,
      senderName: myName,
      receiverId: cleanTargetId,
      text: cleanText,
      timestamp: now,
      isOutgoing: true,
    );

    _appendMessage(threadKey: cleanTargetId, message: outgoing);

    // 2. إرسال عبر Mesh (مع تشفير إذا توفرت المفاتيح)
    bool sentMesh = false;
    try {
      String meshText = cleanText;
      final cryptoSvc = FriendCryptoService.instance;
      try {
        await cryptoSvc.ensureInitialized();
        if (cryptoSvc.hasPeerSessionKey(cleanTargetId)) {
          final envelope = await cryptoSvc.encryptForPeer(
            peerId: cleanTargetId,
            plaintext: cleanText,
            threadId: _threadPairId(myId, cleanTargetId),
            messageId: localId,
            timestampMs: now.millisecondsSinceEpoch,
          );
          meshText = jsonEncode(envelope);
        }
      } catch (encErr) {
        debugPrint('TrustedChatService encrypt error: $encErr');
      }

      await MeshService.instance.start();
      sentMesh = await MeshService.instance.sendChat(
        peerId: cleanTargetId,
        peerName: cleanTargetId,
        text: meshText,
        messageId: localId,
      );
    } catch (e) {
      debugPrint('TrustedChatService mesh send error: $e');
    }

    // 3. إرسال عبر Firestore (Hybrid — يعمل أيضاً إذا كان هناك إنترنت)
    bool sentCloud = false;
    try {
      final threadId = _threadPairId(myId, cleanTargetId);
      await FirebaseFirestore.instance
          .collection('elnaseh_chats')
          .doc(threadId)
          .collection('messages')
          .doc(localId)
          .set({
        'v': 1,
        'text': cleanText,
        'fromId': myId,
        'fromName': myName,
        'timeLabel': TimeOfDay.now().format(context != null ? context : _dummyContext()),
        'timestampMs': now.millisecondsSinceEpoch,
        'createdAt': FieldValue.serverTimestamp(),
        'status': 'sent',
      }, SetOptions(merge: true)).timeout(const Duration(seconds: 5));
      sentCloud = true;
    } catch (e) {
      debugPrint('TrustedChatService cloud send error: $e');
    }

    return sentMesh || sentCloud;
  }

  // 🔧 اسم thread موحد (مرتب أبجدياً)
  String _threadPairId(String a, String b) {
    final pair = [a.trim().toUpperCase(), b.trim().toUpperCase()]..sort();
    return pair.join('_');
  }

  void _emitThreads() {
    if (!_threadsController.isClosed) {
      _threadsController.add(allThreads);
    }
  }

  Future<void> detach() async {
    await _meshSubscription?.cancel();
    _meshSubscription = null;
    _currentAccount = null;
    _threads.clear();
    _seenMessageIds.clear();
    _emitThreads();
  }

  Future<void> dispose() async {
    await detach();
    await _threadsController.close();
  }
}
