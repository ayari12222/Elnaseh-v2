import 'dart:async';
import 'dart:typed_data';

import 'package:geolocator/geolocator.dart';

import 'mesh_engine.dart'; // ✅ الملف الذي أرسلته لي (MeshEngine)

/// نموذج رسالة موحد (متوافق مع ما يستدعيه freind_sync.dart)
class MeshMessage {
  final String type;
  final String fromId;
  final String fromName;
  final String text;
  final String timestamp;
  final String? messageId;

  const MeshMessage({
    required this.type,
    required this.fromId,
    required this.fromName,
    required this.text,
    required this.timestamp,
    this.messageId,
  });

  factory MeshMessage.fromRelayEvent(MeshRelayEvent ev) => MeshMessage(
        type: ev.type,
        fromId: ev.senderId,
        fromName: ev.senderName,
        text: ev.text,
        timestamp: DateTime.fromMillisecondsSinceEpoch(ev.timestampMs)
            .toIso8601String(),
        messageId: ev.messageId,
      );
}

/// واجهة (Wrapper) حول MeshEngine الموجود فعلاً
class MeshService {
  MeshService._();
  static final MeshService instance = MeshService._();

  final _messagesController = StreamController<MeshMessage>.broadcast();
  final _chatController = StreamController<MeshMessage>.broadcast();

  MeshEngine? _engine;
  bool _running = false;
  String _accountId = '';
  String _accountName = '';
  String _sharedKey = '';

  Stream<MeshMessage> get messages => _messagesController.stream;
  Stream<MeshMessage> get chatMessages => _chatController.stream;
  bool get isRunning => _running;

  Future<void> updateIdentity({
    required String accountId,
    required String accountName,
  }) async {
    _accountId = accountId.trim().toUpperCase();
    _accountName = accountName.trim();
  }

  Future<void> start() async {
    if (_running) return;
    _running = true;

    // ✅ أنشئ MeshEngine إذا لم يكن موجوداً
    _engine ??= MeshEngine(
      serviceId: 'com.elnaseh.app',
      onMessageReceived: (ev) {
        final msg = MeshMessage.fromRelayEvent(ev);
        _messagesController.add(msg);
        if (msg.type == 'chat') {
          _chatController.add(msg);
        }
      },
      onPeerUpdated: (id, name, connected, {lat, lng}) {
        // يمكن إضافة منطق لتتبع الأجهزة
      },
      onToast: (msg) {
        // يمكن عرض رسالة
      },
      onStateChanged: () {
        // يمكن تحديث الحالة
      },
    );

    // ✅ كوّن المحرك
    _engine!.configure(
      deviceId: _accountId,
      userName: _accountName.isNotEmpty ? _accountName : _accountId,
      sharedKey: _sharedKey.isNotEmpty ? _sharedKey : null,
      visibilityMode: 'all',
    );

    // ✅ ابدأ الإعلان والاكتشاف
    await _engine!.restartMesh(force: true);
  }

  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    await _engine?.dispose();
    _engine = null;
  }

  Future<void> broadcastPresence() async {
    if (!_running || _engine == null) return;
    await _engine!.sendPresencePing(force: true);
  }

  Future<bool> sendChat({
    required String peerId,
    required String peerName,
    required String text,
    String? messageId,
  }) async {
    if (!_running || _engine == null) return false;
    try {
      final pkt = await _engine!.createBroadcastPacket(
        text: text,
        type: 'chat',
      );
      return pkt != null;
    } catch (e) {
      print('[MeshService] sendChat error: $e');
      return false;
    }
  }

  Future<bool> sendFriendRequest({
    required String peerId,
    required String peerName,
  }) async {
    if (!_running || _engine == null) return false;
    try {
      final pkt = await _engine!.createBroadcastPacket(
        text: 'friend_request',
        type: 'friend_request',
      );
      return pkt != null;
    } catch (e) {
      print('[MeshService] sendFriendRequest error: $e');
      return false;
    }
  }

  void dispose() {
    _messagesController.close();
    _chatController.close();
    _engine?.dispose();
  }
}
