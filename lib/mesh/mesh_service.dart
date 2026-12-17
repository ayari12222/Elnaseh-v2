import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:nearby_connections/nearby_connections.dart';

import '../security/secure_mesh_key_manager.dart';

/// نموذج رسالة موحد
class MeshMessage {
  final String type;
  final String fromId;
  final String fromName;
  final String text;
  final String timestamp;
  final String? messageId;
  final String? targetId;

  const MeshMessage({
    required this.type,
    required this.fromId,
    required this.fromName,
    required this.text,
    required this.timestamp,
    this.messageId,
    this.targetId,
  });
}

/// خدمة Mesh مستقلة بالكامل عن شاشة الرادار
class MeshService {
  MeshService._();
  static final MeshService instance = MeshService._();

  static const String _serviceId = 'com.elnaseh.app';
  static const Strategy _strategy = Strategy.P2P_CLUSTER;

  final Random _rng = Random.secure();
  final StreamController<MeshMessage> _messagesController =
      StreamController<MeshMessage>.broadcast();
  final StreamController<MeshMessage> _chatController =
      StreamController<MeshMessage>.broadcast();

  final Set<String> _connectedEndpoints = <String>{};
  final Set<String> _connectingEndpoints = <String>{};
  final Set<String> _seenMessageIds = <String>{};

  bool _running = false;
  bool _disposed = false;
  String _accountId = '';
  String _accountName = '';
  String _sharedKey = '';

  Stream<MeshMessage> get messages => _messagesController.stream;
  Stream<MeshMessage> get chatMessages => _chatController.stream;
  bool get isRunning => _running && !_disposed;

  String get _endpointName {
    final cleanName = _accountName.trim().isNotEmpty
        ? _accountName.trim()
        : (_accountId.isNotEmpty ? _accountId : 'peer');
    final prefix = _accountId.isNotEmpty
        ? '${_accountId.substring(0, min(6, _accountId.length))}_'
        : '';
    return '$prefix$cleanName';
  }

  void _emitMessage(MeshMessage msg) {
    if (_disposed) return;
    if (!_messagesController.isClosed) {
      _messagesController.add(msg);
    }
    if (msg.type == 'chat' && !_chatController.isClosed) {
      _chatController.add(msg);
    }
  }

  String _nextMessageId() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return '${now}_${_rng.nextInt(999999)}';
  }

  void _markSeen(String id) {
    if (_seenMessageIds.length >= 2000) {
      _seenMessageIds.remove(_seenMessageIds.first);
    }
    _seenMessageIds.add(id);
  }

  Future<void> updateIdentity({
    required String accountId,
    required String accountName,
  }) async {
    _accountId = accountId.trim().toUpperCase();
    _accountName = accountName.trim();
  }

  Future<void> start() async {
    if (_disposed || _running) return;
    if (_accountId.isEmpty) {
      print('[MeshService] cannot start: accountId is empty');
      return;
    }

    try {
      final saved = await SecureMeshKeyManager.loadKey();
      _sharedKey = (saved ?? '').trim();
    } catch (e) {
      print('[MeshService] load key error: $e');
      _sharedKey = '';
    }

    if (_sharedKey.isEmpty) {
      print('[MeshService] cannot start: no saved key found');
      return;
    }

    _running = true;
    await _restartNearby();
  }

  Future<void> _restartNearby() async {
    try {
      await Nearby().stopAdvertising().catchError((_) {});
      await Nearby().stopDiscovery().catchError((_) {});
      await Nearby().stopAllEndpoints().catchError((_) {});
    } catch (_) {}

    _connectedEndpoints.clear();
    _connectingEndpoints.clear();
    if (!_running || _disposed) return;

    try {
      await Nearby().startAdvertising(
        _endpointName,
        _strategy,
        onConnectionInitiated: _onConnectionInitiated,
        onConnectionResult: _onConnectionResult,
        onDisconnected: _onDisconnected,
        serviceId: _serviceId,
      );
    } catch (e) {
      print('[MeshService] advertising error: $e');
    }

    try {
      await Nearby().startDiscovery(
        _endpointName,
        _strategy,
        onEndpointFound: (endpointId, endpointName, serviceId) {
          if (!_running || _disposed || serviceId != _serviceId) return;
          if (_connectedEndpoints.contains(endpointId) ||
              _connectingEndpoints.contains(endpointId)) {
            return;
          }
          _connectingEndpoints.add(endpointId);
          Nearby()
              .requestConnection(
            _endpointName,
            endpointId,
            onConnectionInitiated: _onConnectionInitiated,
            onConnectionResult: _onConnectionResult,
            onDisconnected: _onDisconnected,
          )
              .catchError((_) {
            _connectingEndpoints.remove(endpointId);
          });
        },
        onEndpointLost: (endpointId) {
          if (endpointId == null) return;
          _connectingEndpoints.remove(endpointId);
          _connectedEndpoints.remove(endpointId);
        },
        serviceId: _serviceId,
      );
    } catch (e) {
      print('[MeshService] discovery error: $e');
    }
  }

  void _onConnectionInitiated(String endpointId, ConnectionInfo info) async {
    if (!_running || _disposed) {
      _connectingEndpoints.remove(endpointId);
      await Nearby().disconnectFromEndpoint(endpointId).catchError((_) {});
      return;
    }
    _connectingEndpoints.add(endpointId);
    try {
      await Nearby().acceptConnection(
        endpointId,
        onPayLoadRecieved: (epId, payload) {
          if (!_running || _disposed) return;
          if (payload.type == PayloadType.BYTES && payload.bytes != null) {
            _handleIncomingBytes(epId, payload.bytes!);
          }
        },
        onPayloadTransferUpdate: (_, __) {},
      );
    } catch (_) {
      _connectingEndpoints.remove(endpointId);
    }
  }

  void _onConnectionResult(String endpointId, Status status) {
    _connectingEndpoints.remove(endpointId);
    if (status == Status.CONNECTED) {
      _connectedEndpoints.add(endpointId);
      unawaited(broadcastPresence());
    } else {
      _connectedEndpoints.remove(endpointId);
    }
  }

  void _onDisconnected(String endpointId) {
    _connectingEndpoints.remove(endpointId);
    _connectedEndpoints.remove(endpointId);
  }

  void _handleIncomingBytes(String fromEndpointId, Uint8List bytes) {
    try {
      final decoded = jsonDecode(utf8.decode(bytes));
      // ✅ إصلاح: التحقق من Map أولاً ثم التحويل
      if (decoded is! Map) return;
      final data = Map<String, dynamic>.from(decoded);

      // التحقق من تطابق بصمة المفتاح المشترك
      final keyTag = (data['keyTag'] ?? '').toString();
      if (_sharedKey.isNotEmpty && keyTag != _keyTagFor(_sharedKey)) {
        return;
      }

      final msgId = (data['messageId'] ?? '').toString();
      final fromId = (data['fromId'] ?? '').toString();
      if (msgId.isEmpty || fromId == _accountId) return;
      if (_seenMessageIds.contains(msgId)) return;
      _markSeen(msgId);

      final type = (data['type'] ?? 'chat').toString();
      final fromName = (data['fromName'] ?? fromId).toString();
      final text = (data['text'] ?? '').toString();
      final targetId = data['targetId']?.toString();
      final timestamp = (data['timestamp'] ??
              DateTime.now().toIso8601String())
          .toString();

      // إعادة توجيه الرسالة للأجهزة المتصلة الأخرى لتوسيع نطاق Mesh
      _relayRawBytes(bytes, skipEndpointId: fromEndpointId);

      if (targetId != null &&
          targetId.isNotEmpty &&
          targetId != 'ALL' &&
          targetId != _accountId) {
        return;
      }

      _emitMessage(
        MeshMessage(
          type: type,
          fromId: fromId,
          fromName: fromName,
          text: text,
          timestamp: timestamp,
          messageId: msgId,
          targetId: targetId,
        ),
      );
    } catch (_) {}
  }

  String _keyTagFor(String key) {
    final bytes = utf8.encode(key);
    int hash = 2166136261;
    for (final b in bytes) {
      hash ^= b;
      hash = (hash * 16777619) & 0x7fffffff;
    }
    return hash.toRadixString(16);
  }

  void _relayRawBytes(Uint8List raw, {String? skipEndpointId}) {
    if (!isRunning || _connectedEndpoints.isEmpty) return;
    for (final ep in [..._connectedEndpoints]) {
      if (ep == skipEndpointId) continue;
      unawaited(Nearby().sendBytesPayload(ep, raw).catchError((_) {}));
    }
  }

  Future<bool> _sendPayload({
    required String type,
    required String text,
    String targetId = 'ALL',
    String? messageId,
  }) async {
    if (!isRunning || _sharedKey.isEmpty) return false;
    final id = (messageId != null && messageId.trim().isNotEmpty)
        ? messageId.trim()
        : _nextMessageId();
    _markSeen(id);

    final payloadMap = <String, dynamic>{
      'messageId': id,
      'keyTag': _keyTagFor(_sharedKey),
      'type': type,
      'fromId': _accountId,
      'fromName': _accountName.isNotEmpty ? _accountName : _accountId,
      'targetId': targetId,
      'text': text,
      'timestamp': DateTime.now().toIso8601String(),
    };

    final raw = Uint8List.fromList(utf8.encode(jsonEncode(payloadMap)));
    if (_connectedEndpoints.isEmpty) return true;

    for (final ep in [..._connectedEndpoints]) {
      try {
        await Nearby().sendBytesPayload(ep, raw);
      } catch (e) {
        print('[MeshService] send error to $ep: $e');
      }
    }
    return true;
  }

  Future<void> stop() async {
    if (!_running && _connectedEndpoints.isEmpty) return;
    _running = false;
    _connectedEndpoints.clear();
    _connectingEndpoints.clear();
    try {
      await Nearby().stopAdvertising().catchError((_) {});
      await Nearby().stopDiscovery().catchError((_) {});
      await Nearby().stopAllEndpoints().catchError((_) {});
    } catch (_) {}
  }

  Future<void> broadcastPresence() async {
    if (!isRunning) return;
    await _sendPayload(
      type: 'presence',
      text: 'online',
      targetId: 'ALL',
    );
  }

  Future<bool> sendChat({
    required String peerId,
    required String peerName,
    required String text,
    String? messageId,
  }) async {
    final cleanText = text.trim();
    if (!isRunning || cleanText.isEmpty) return false;
    return _sendPayload(
      type: 'chat',
      text: cleanText,
      targetId: peerId.trim().isNotEmpty ? peerId.trim() : 'ALL',
      messageId: messageId,
    );
  }

  Future<bool> sendFriendRequest({
    required String peerId,
    required String peerName,
  }) async {
    if (!isRunning) return false;
    return _sendPayload(
      type: 'friend_request',
      text: 'friend_request',
      targetId: peerId.trim().isNotEmpty ? peerId.trim() : 'ALL',
    );
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await stop();
    if (!_messagesController.isClosed) {
      await _messagesController.close();
    }
    if (!_chatController.isClosed) {
      await _chatController.close();
    }
  }
}
