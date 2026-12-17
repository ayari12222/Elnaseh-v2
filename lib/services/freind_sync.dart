import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'mesh/mesh_service.dart';
import 'models/friend.dart';

class FriendSyncService {
  FriendSyncService._();
  static final FriendSyncService _instance = FriendSyncService._();
  static FriendSyncService get instance => _instance;

  static const String _prefsKeyRadarFriends = 'elnaseh_radar_friends_v1';

  String _accountId = '';
  String _accountName = '';

  final List<String> _radarFriendIds = [];
  final List<Map<String, dynamic>> _radarFriends = []; // ✅ تم الإصلاح

  StreamSubscription<MeshMessage>? _meshSub;
  bool _started = false;

  List<String> get radarFriendIds => List<String>.unmodifiable(_radarFriendIds);
  List<Map<String, dynamic>> get radarFriends =>
      List<Map<String, dynamic>>.unmodifiable(_radarFriends); // ✅ تم الإصلاح

  bool get isStarted => _started;
  bool get isMeshRunning => MeshService.instance.isRunning;

  Stream<MeshMessage> get meshMessages => MeshService.instance.messages;
  Stream<MeshMessage> get meshChatMessages => MeshService.instance.chatMessages;

  // ===== الهوية =====
  void updateAccountIdentity({
    required String accountId,
    required String accountName,
  }) {
    _accountId = accountId.trim().toUpperCase();
    _accountName = accountName.trim();
    unawaited(MeshService.instance.updateIdentity(
      accountId: _accountId,
      accountName: _accountName,
    ));
  }

  String get accountId => _accountId;
  String get accountName => _accountName;

  // ===== التحميل من التخزين =====
  Future<void> load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_prefsKeyRadarFriends) ?? [];
      _radarFriendIds
        ..clear()
        ..addAll(
          saved
              .map((e) => e.trim().toUpperCase())
              .where((e) => e.isNotEmpty),
        );
    } catch (e) {
      debugPrint('FriendSyncService.load error: $e');
    }
  }

  // ===== الحفظ في التخزين =====
  Future<void> _persist() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_prefsKeyRadarFriends, _radarFriendIds);
    } catch (e) {
      debugPrint('FriendSyncService._persist error: $e');
    }
  }

  // ===== مزامنة الأصدقاء إلى الرادار =====
  Future<void> syncFriendsToRadar({
    List<Map<String, dynamic>>? externalFriends, // ✅ تم الإصلاح
    String radarMode = 'all',
  }) async {
    try {
      // 1) بدء Mesh
      await MeshService.instance.updateIdentity(
        accountId: _accountId,
        accountName: _accountName,
      );
      await MeshService.instance.start();

      // 2) تحديث قائمة الأصدقاء
      if (externalFriends != null) {
        _radarFriendIds
          ..clear()
          ..addAll(
            externalFriends
                .map((e) => (e['id'] ?? '').toString().trim().toUpperCase())
                .where((e) => e.isNotEmpty),
          );
        _radarFriends
          ..clear()
          ..addAll(externalFriends.map((e) => Map<String, dynamic>.from(e)));

        await _persist();
      }

      // 3) بث وجودنا
      if (_accountId.isNotEmpty) {
        await MeshService.instance.broadcastPresence();
      }

      // 4) بدء الاستماع لرسائل Mesh
      _startMeshListener();

      _started = true;
    } catch (e) {
      debugPrint('FriendSyncService.syncFriendsToRadar error: $e');
    }
  }

  void _startMeshListener() {
    unawaited(_meshSub?.cancel());
    _meshSub = MeshService.instance.messages.listen((msg) {
      debugPrint('Mesh msg: ${msg.type} from ${msg.fromName}: ${msg.text}');
    });
  }

  // ===== إرسال رسالة Mesh =====
  Future<bool> sendMeshMessage({
    required String peerId,
    required String peerName,
    required String text,
  }) async {
    try {
      if (!_started) {
        await MeshService.instance.start();
      }
      return await MeshService.instance.sendChat(
        peerId: peerId,
        peerName: peerName,
        text: text,
      );
    } catch (e) {
      debugPrint('FriendSyncService.sendMeshMessage error: $e');
      return false;
    }
  }

  // ===== إرسال طلب صداقة Mesh =====
  Future<bool> sendMeshFriendRequest({
    required String peerId,
    required String peerName,
  }) async {
    try {
      if (!_started) {
        await MeshService.instance.start();
      }
      return await MeshService.instance.sendFriendRequest(
        peerId: peerId,
        peerName: peerName,
      );
    } catch (e) {
      debugPrint('FriendSyncService.sendMeshFriendRequest error: $e');
      return false;
    }
  }

  // ===== بث وجودنا =====
  Future<void> broadcastPresence() async {
    try {
      await MeshService.instance.broadcastPresence();
    } catch (e) {
      debugPrint('FriendSyncService.broadcastPresence error: $e');
    }
  }

  // ===== إيقاف =====
  Future<void> stop() async {
    await _meshSub?.cancel();
    _meshSub = null;
    await MeshService.instance.stop();
    _started = false;
  }

  Future<void> dispose() async {
    await stop();
  }
}

// Alias للتوافق مع الكود القديم
typedef FriendSync = FriendSyncService;
