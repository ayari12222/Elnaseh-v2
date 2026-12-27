import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import '../main.dart';
import '../models/user_account.dart';

class TrustedChatMessage {
  final String id;
  final String senderId;
  final String senderName;
  final String receiverId;
  final String text;
  final DateTime timestamp;
  final bool isOutgoing;

  TrustedChatMessage({
    required this.id,
    required this.senderId,
    required this.senderName,
    required this.receiverId,
    required this.text,
    required this.timestamp,
    required this.isOutgoing,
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
    };
  }

  factory TrustedChatMessage.fromJson(Map<String, dynamic> json) {
    return TrustedChatMessage(
      id: (json['id'] ?? '').toString(),
      senderId: (json['senderId'] ?? '').toString().toUpperCase(),
      senderName: (json['senderName'] ?? '').toString(),
      receiverId: (json['receiverId'] ?? '').toString().toUpperCase(),
      text: (json['text'] ?? '').toString(),
      timestamp:
          DateTime.tryParse((json['timestamp'] ?? '').toString()) ??
              DateTime.now(),
      isOutgoing: json['isOutgoing'] == true,
    );
  }
}

class TrustedChatService {
  TrustedChatService._();
  static final TrustedChatService instance = TrustedChatService._();

  static const String ownerId = 'NS-OWNER-01';
  static const String ownerName = 'احمد';

  UserAccount? _currentAccount;
  StreamSubscription? _meshSubscription;
  final Map<String, List<TrustedChatMessage>> _threads = {};
  final _threadsController = StreamController.broadcast();

  Stream get threadsStream => _threadsController.stream;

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

  Future<File> _storageFile() async {
    final dir = await getApplicationDocumentsDirectory();
    final idPart = (_currentAccount?.userId ?? ownerId).toLowerCase();
    return File('${dir.path}/elnaseh_trusted_chats_$idPart.json');
  }

  void attachToMesh(UserAccount account) {
    _currentAccount = account;
    unawaited(_loadLocalStorage());

    _meshSubscription?.cancel();
    final mesh = meshNetwork;
    if (mesh == null) {
      debugPrint('TrustedChatService: meshNetwork is null, skipping listen');
      return;
    }

    try {
      _meshSubscription = mesh.onMessage.listen((msg) {
        final rawPayload = msg.payload.toString();
        if (rawPayload.isEmpty) return;

        final senderId = msg.senderName.toString().trim().toUpperCase();
        final senderName = msg.senderName.toString().trim();

        final incoming = TrustedChatMessage(
          id: '${DateTime.now().microsecondsSinceEpoch}_$senderId',
          senderId: senderId.isNotEmpty ? senderId : 'PEER',
          senderName: senderName.isNotEmpty ? senderName : 'مستخدم',
          receiverId: (_currentAccount?.userId ?? ownerId).toUpperCase(),
          text: rawPayload,
          timestamp: DateTime.now(),
          isOutgoing: false,
        );

        _appendMessage(
          threadKey: incoming.senderId,
          message: incoming,
        );
      });
    } catch (e) {
      debugPrint('TrustedChatService listen error: $e');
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
        'threads': threadsMap,
      };
      await file.writeAsString(jsonEncode(payload), flush: true);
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

    final senderId = (_currentAccount?.userId ?? ownerId).toUpperCase();
    final senderName = (_currentAccount?.displayName ?? ownerName).trim();

    final outgoing = TrustedChatMessage(
      id: '${DateTime.now().microsecondsSinceEpoch}_out',
      senderId: senderId,
      senderName: senderName.isNotEmpty ? senderName : ownerName,
      receiverId: cleanTargetId,
      text: cleanText,
      timestamp: DateTime.now(),
      isOutgoing: true,
    );

    _appendMessage(threadKey: cleanTargetId, message: outgoing);

    try {
      final dynamic mesh = meshNetwork;
      if (mesh != null) {
        await mesh.broadcast(cleanText);
      }
    } catch (_) {}

    return true;
  }

  void _emitThreads() {
    if (!_threadsController.isClosed) {
      _threadsController.add(allThreads);
    }
  }

  void dispose() {
    _meshSubscription?.cancel();
    _threadsController.close();
  }
}
