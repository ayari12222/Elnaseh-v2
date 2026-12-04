import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:battery_plus/battery_plus.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:nearby_connections/nearby_connections.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:torch_light/torch_light.dart';

import '../crypto_helper.dart';
import '../database_helper.dart';

class RadarScreen extends StatefulWidget {
  const RadarScreen({super.key});

  @override
  State<RadarScreen> createState() => _RadarScreenState();
}

class _RadarScreenState extends State<RadarScreen>
    with TickerProviderStateMixin {
  late AnimationController _sweepController;

  final Strategy strategy = Strategy.P2P_CLUSTER;
  final String serviceId = 'com.elnaseh.app';
  final AudioPlayer _alarmPlayer = AudioPlayer();
  final Battery _battery = Battery();
  final Random _rng = Random();

  final targets = List.empty(growable: true);
  final linkedEndpoints = List.empty(growable: true);
  final connectingEndpoints = List.empty(growable: true);
  final connectionAttemptAt = {};
  final processedIds = LinkedHashSet();
  final onlinePeers = {};
  final trustMap = {};
  final messageLog = List.empty(growable: true);

  RealtimeChannel? _channel;
  Timer? _healthTimer;
  Timer? _sendSoundTimer;
  Timer? _receiveRepeatTimer;
  Timer? _torchTimer;

  String _userName = 'مستخدم';
  String _deviceId = '';
  String _sharedKey = 'Elnaseh_Key_1';
  int _maxTtl = 10;
  int _batteryLevel = 100;
  bool _isScanning = false;
  bool _isAdvertising = false;
  bool _isRestartingNearby = false;
  bool _isOnline = false;
  bool _isSending = false;
  bool _dialogOpen = false;
  bool _torchOn = false;
  Position? _myPosition;

  String get _advName {
    final idPart =
        _deviceId.length > 6 ? _deviceId.substring(0, 6) : _deviceId;
    final prefix = 'E_${idPart}_';
    final left = max(0, 17 - prefix.runes.length);
    final namePart = String.fromCharCodes(_userName.runes.take(left));
    return '$prefix$namePart';
  }

  @override
  void initState() {
    super.initState();
    _sweepController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 4),
    )..repeat();
    unawaited(_initAll());
  }

  Future<void> _initAll() async {
    final prefs = await SharedPreferences.getInstance();
    _userName = (prefs.getString('userName') ?? 'مستخدم').trim();
    if (_userName.isEmpty) _userName = 'مستخدم';

    _deviceId = prefs.getString('deviceId') ?? '';
    if (_deviceId.isEmpty) {
      _deviceId = CryptoHelper.generateRandomKey().substring(0, 8);
      await prefs.setString('deviceId', _deviceId);
    }

    _sharedKey = prefs.getString('sharedKey') ?? '';
    if (_sharedKey.isEmpty) {
      _sharedKey = CryptoHelper.generateRandomKey();
      await prefs.setString('sharedKey', _sharedKey);
    }

    _maxTtl = prefs.getInt('maxTtl') ?? 10;

    try {
      _batteryLevel = await _battery.batteryLevel;
    } catch (_) {}

    await [
      Permission.locationWhenInUse,
      Permission.bluetoothScan,
      Permission.bluetoothAdvertise,
      Permission.bluetoothConnect,
      Permission.nearbyWifiDevices,
    ].request();

    unawaited(_fetchLocation());
    await _restartNearby();
    unawaited(_startOnlineChannel());
    _startHealthTimer();
    if (mounted) setState(() {});
  }

  Future<void> _fetchLocation() async {
    try {
      final last = await Geolocator.getLastKnownPosition();
      if (last != null && mounted) {
        setState(() => _myPosition = last);
      }
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.medium,
        timeLimit: const Duration(seconds: 4),
      );
      if (mounted) {
        setState(() => _myPosition = pos);
      }
    } catch (_) {}
  }

  String _formatDistanceTo(LatLng? pt) {
    if (_myPosition == null || pt == null) return '';
    final m = Geolocator.distanceBetween(
      _myPosition!.latitude,
      _myPosition!.longitude,
      pt.latitude,
      pt.longitude,
    );
    return m < 1000
        ? '${m.toStringAsFixed(0)} م'
        : '${(m / 1000).toStringAsFixed(2)} كم';
  }

  Future<void> _restartNearby() async {
    if (_isRestartingNearby) return;
    _isRestartingNearby = true;

    try {
      await Nearby().stopAdvertising().catchError((_) {});
      await Nearby().stopDiscovery().catchError((_) {});
      await Nearby().stopAllEndpoints().catchError((_) {});
    } catch (_) {}

    linkedEndpoints.clear();
    connectingEndpoints.clear();
    connectionAttemptAt.clear();
    for (final rawT in targets) {
      (rawT as Map)['connected'] = false;
    }
    _isAdvertising = false;
    _isScanning = false;

    try {
      await Nearby().startAdvertising(
        _advName,
        strategy,
        onConnectionInitiated: _onConnectInit,
        onConnectionResult: _onConnectResult,
        onDisconnected: _onDisconnect,
        serviceId: serviceId,
      );
      _isAdvertising = true;
    } catch (_) {
      _isAdvertising = false;
    }

    await Future.delayed(const Duration(milliseconds: 400));

    try {
      await Nearby().startDiscovery(
        _advName,
        strategy,
        onEndpointFound: (id, name, svcId) {
          if (svcId != serviceId) return;
          final existed = targets.any((rawT) => (rawT as Map)['id'] == id);
          final peerName = name.contains('_') ? name.split('_').last : name;
          final cleanName = peerName.trim().isEmpty ? 'جهاز' : peerName.trim();
          _upsertPeer(id: id, name: cleanName, connected: false);
          if (!existed) {
            _addTrust(cleanName, 'قريب', 65, 'تم العثور عليه', null);
            _showToast('تم العثور على جهاز: $cleanName');
          }
          _requestLink(id);
        },
        onEndpointLost: (id) {
          if (id != null) {
            targets.removeWhere((rawT) => (rawT as Map)['id'] == id);
            linkedEndpoints.remove(id);
            connectingEndpoints.remove(id);
            connectionAttemptAt.remove(id);
            _recomputeAngles();
            if (mounted) setState(() {});
          }
        },
        serviceId: serviceId,
      );
      _isScanning = true;
    } catch (_) {
      _isScanning = false;
    }

    _isRestartingNearby = false;
    if (mounted) setState(() {});
  }

  void _startHealthTimer() {
    _healthTimer?.cancel();
    _healthTimer = Timer.periodic(const Duration(seconds: 10), (_) async {
      if (!mounted) return;
      try {
        final lvl = await _battery.batteryLevel;
        _batteryLevel = lvl;
      } catch (_) {}

      if (!_isRestartingNearby && (!_isAdvertising || !_isScanning)) {
        await _restartNearby();
        return;
      }

      final now = DateTime.now();
      for (final rawT in List.of(targets)) {
        final t = rawT as Map;
        final id = t['id'] as String;
        if (linkedEndpoints.contains(id)) continue;

        if (connectingEndpoints.contains(id)) {
          final lastTry = connectionAttemptAt[id] as DateTime?;
          if (lastTry != null && now.difference(lastTry).inSeconds > 12) {
            connectingEndpoints.remove(id);
          } else {
            continue;
          }
        }
        _requestLink(id);
      }

      if (mounted) setState(() {});
    });
  }

  void _recomputeAngles() {
    final n = max(1, targets.length);
    for (int i = 0; i < targets.length; i++) {
      final t = targets[i] as Map;
      t['angle'] = (i * (2 * pi / n)) - (pi / 2);
      t['radius'] = 130.0;
    }
  }

  void _upsertPeer({
    required String id,
    required String name,
    required bool connected,
  }) {
    final idx = targets.indexWhere((rawT) => (rawT as Map)['id'] == id);
    if (idx == -1) {
      targets.add({
        'id': id,
        'name': name,
        'connected': connected,
        'angle': 0.0,
        'radius': 130.0,
      });
      _recomputeAngles();
    } else {
      final t = targets[idx] as Map;
      t['name'] = name;
      t['connected'] = connected;
    }
    if (mounted) setState(() {});
  }

  void _addTrust(
    String name,
    String source,
    int score,
    String status,
    LatLng? pt,
  ) {
    final prev = (trustMap[name] as Map?)?['score'] as int? ?? 40;
    final prevPt = (trustMap[name] as Map?)?['point'] as LatLng?;
    trustMap[name] = {
      'name': name,
      'source': source,
      'score': max(prev, score).clamp(0, 100),
      'status': status,
      'point': pt ?? prevPt,
    };
  }

  void _onConnectInit(String id, ConnectionInfo info) async {
    if (!connectingEndpoints.contains(id)) connectingEndpoints.add(id);
    connectionAttemptAt[id] = DateTime.now();

    final peerName = info.endpointName.contains('_')
        ? info.endpointName.split('_').last
        : info.endpointName;
    final cleanName = peerName.trim().isEmpty ? 'جهاز' : peerName.trim();
    _upsertPeer(id: id, name: cleanName, connected: false);

    try {
      await Nearby().acceptConnection(
        id,
        onPayLoadRecieved: (epId, payload) {
          if (payload.type == PayloadType.BYTES && payload.bytes != null) {
            _onBytes(epId, payload.bytes!, isLocal: true);
          }
        },
        onPayloadTransferUpdate: (_, __) {},
      );
    } catch (_) {
      connectingEndpoints.remove(id);
    }
  }

  void _onConnectResult(String id, Status status) {
    connectingEndpoints.remove(id);
    connectionAttemptAt.remove(id);

    final idx = targets.indexWhere((rawT) => (rawT as Map)['id'] == id);
    final name =
        idx != -1 ? ((targets[idx] as Map)['name'] as String) : 'جهاز';

    if (status == Status.CONNECTED) {
      if (!linkedEndpoints.contains(id)) linkedEndpoints.add(id);
      _upsertPeer(id: id, name: name, connected: true);
      _addTrust(name, 'قريب', 90, 'متصل الآن', null);
    } else {
      linkedEndpoints.remove(id);
      _upsertPeer(id: id, name: name, connected: false);
    }
  }

  void _onDisconnect(String id) {
    connectingEndpoints.remove(id);
    connectionAttemptAt.remove(id);
    linkedEndpoints.remove(id);
    final idx = targets.indexWhere((rawT) => (rawT as Map)['id'] == id);
    if (idx != -1) {
      (targets[idx] as Map)['connected'] = false;
    }
    if (mounted) setState(() {});
  }

  void _requestLink(String id) {
    if (linkedEndpoints.contains(id) || connectingEndpoints.contains(id)) {
      return;
    }
    connectingEndpoints.add(id);
    connectionAttemptAt[id] = DateTime.now();

    Nearby()
        .requestConnection(
      _advName,
      id,
      onConnectionInitiated: _onConnectInit,
      onConnectionResult: _onConnectResult,
      onDisconnected: _onDisconnect,
      serviceId: serviceId,
    )
        .catchError((_) {
      connectingEndpoints.remove(id);
      connectionAttemptAt.remove(id);
    });
  }

  Future<void> _startOnlineChannel() async {
    try {
      final client = Supabase.instance.client;
      await _channel?.unsubscribe().catchError((_) {});
      final ch = client.channel('elnaseh_radar_v1');
      ch.onBroadcast(
        event: 'radar_packet',
        callback: (payload) {
          final raw = payload['packet'];
          if (raw is String) {
            final pkt = MeshPacket.tryDecodePacket(raw);
            if (pkt != null) _handlePacket(pkt, fromEpId: null);
          }
        },
      );
      ch.subscribe((status, _) {
        _isOnline = status == RealtimeSubscribeStatus.subscribed;
        if (mounted) setState(() {});
      });
      _channel = ch;
    } catch (_) {
      _isOnline = false;
    }
  }

  void _onBytes(String fromId, Uint8List bytes, {required bool isLocal}) {
    try {
      final pkt = MeshPacket.tryDecodePacket(utf8.decode(bytes));
      if (pkt != null) _handlePacket(pkt, fromEpId: isLocal ? fromId : null);
    } catch (_) {}
  }

  void _handlePacket(MeshPacket pkt, {String? fromEpId}) {
    if (pkt.messageId.isEmpty || pkt.senderId == _deviceId) return;

    final dedupKey = '${pkt.type}_${pkt.messageId}_${pkt.senderId}';
    if (processedIds.contains(dedupKey)) return;
    if (processedIds.length >= 1000) {
      processedIds.remove(processedIds.first);
    }
    processedIds.add(dedupKey);

    final pt = (pkt.lat != null && pkt.lng != null)
        ? LatLng(pkt.lat!, pkt.lng!)
        : null;

    if (fromEpId == null && !onlinePeers.containsKey(pkt.senderId)) {
      onlinePeers[pkt.senderId] = {
        'name': pkt.senderName,
        'point': pt,
        'seenMs': DateTime.now().millisecondsSinceEpoch,
      };
      _showToast('تم العثور على جهاز: ${pkt.senderName}');
    }

    _addTrust(
      pkt.senderName,
      fromEpId != null ? 'قريب' : 'شبكة',
      pkt.type == 'ACK' ? 98 : 80,
      pkt.type == 'ACK' ? 'أكد الاستلام' : 'نشط',
      pt,
    );

    if (pkt.type == 'ACK') {
      if (mounted) setState(() {});
      return;
    }

    final plain = CryptoHelper.decrypt(pkt.encryptedPayload, _sharedKey);
    if (plain == null) return;

    final msg = SosMessage(
      id: pkt.messageId,
      sender: pkt.senderName,
      ttl: pkt.ttl,
      content: plain,
      timestampMs: pkt.timestampMs,
      type: pkt.type,
      lat: pkt.lat,
      lng: pkt.lng,
    );

    if (mounted) setState(() => messageLog.insert(0, msg));
    unawaited(
      DatabaseHelper.instance.saveMessage({
        'id': msg.id,
        'sender': msg.sender,
        'content': msg.content,
        'ttl': msg.ttl,
        'lat': msg.lat,
        'lng': msg.lng,
        'timestampMs': msg.timestampMs,
        'type': msg.type,
      }),
    );

    final ack = MeshPacket(
      messageId: pkt.messageId,
      senderId: _deviceId,
      senderName: _userName,
      targetId: pkt.senderId,
      ttl: _maxTtl,
      type: 'ACK',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      encryptedPayload: CryptoHelper.encrypt('ACK', _sharedKey),
      lat: _myPosition?.latitude,
      lng: _myPosition?.longitude,
    );
    _sendPacketToAll(ack);

    if (fromEpId != null && pkt.ttl > 1) {
      final relay = MeshPacket(
        messageId: pkt.messageId,
        senderId: pkt.senderId,
        senderName: pkt.senderName,
        targetId: pkt.targetId,
        ttl: pkt.ttl - 1,
        type: pkt.type,
        timestampMs: pkt.timestampMs,
        encryptedPayload: pkt.encryptedPayload,
        lat: pkt.lat,
        lng: pkt.lng,
      );
      _sendPacketToAll(relay, skipEpId: fromEpId);
    }

    _showIncomingSosDialog(msg);
  }

  void _sendPacketToAll(MeshPacket pkt, {String? skipEpId}) {
    final encoded = pkt.encodePacket();
    final raw = Uint8List.fromList(utf8.encode(encoded));
    for (final ep in List.of(linkedEndpoints)) {
      if (ep != skipEpId) {
        Nearby().sendBytesPayload(ep as String, raw).catchError((_) {});
      }
    }
    if (_channel != null && _isOnline) {
      _channel!
          .sendBroadcastMessage(
        event: 'radar_packet',
        payload: {'packet': encoded},
      )
          .catchError((_) {});
    }
  }

  Future<void> _playSendSound() async {
    _sendSoundTimer?.cancel();
    try {
      await _alarmPlayer.stop().catchError((_) {});
      await _alarmPlayer.setVolume(1.0);
      await _alarmPlayer.play(AssetSource('war-alarm-sound-long.mp3'));
      _sendSoundTimer = Timer(const Duration(seconds: 2), () {
        _alarmPlayer.stop().catchError((_) {});
      });
    } catch (_) {}
  }

  Future<void> _startReceiveAlert() async {
    _receiveRepeatTimer?.cancel();
    _torchTimer?.cancel();

    Future<void> ringOnce() async {
      if (!_dialogOpen || !mounted) return;
      try {
        HapticFeedback.heavyImpact();
        await _alarmPlayer.stop().catchError((_) {});
        await _alarmPlayer.setVolume(1.0);
        await _alarmPlayer.play(AssetSource('war-alarm-sound-long.mp3'));
      } catch (_) {}
    }

    await ringOnce();
    _receiveRepeatTimer = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_dialogOpen || !mounted) {
        _receiveRepeatTimer?.cancel();
        return;
      }
      ringOnce();
    });

    _torchTimer = Timer.periodic(const Duration(milliseconds: 600), (_) async {
      if (!_dialogOpen || !mounted) return;
      _torchOn = !_torchOn;
      try {
        if (_torchOn) {
          await TorchLight.enableTorch();
        } else {
          await TorchLight.disableTorch();
        }
      } catch (_) {}
    });
  }

  Future<void> _stopAlerts() async {
    _sendSoundTimer?.cancel();
    _receiveRepeatTimer?.cancel();
    _torchTimer?.cancel();
    _torchOn = false;
    try {
      await TorchLight.disableTorch();
    } catch (_) {}
    await _alarmPlayer.stop().catchError((_) {});
  }

  void _showIncomingSosDialog(SosMessage msg) {
    if (_dialogOpen || !mounted) return;
    _dialogOpen = true;
    unawaited(_startReceiveAlert());

    final pt = (msg.lat != null && msg.lng != null)
        ? LatLng(msg.lat!, msg.lng!)
        : null;
    final distStr = _formatDistanceTo(pt);
    final distText = distStr.isNotEmpty ? 'المسافة: $distStr' : '';

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1F2B),
        title: Text(
          'استغاثة من ${msg.sender}',
          style: const TextStyle(color: Colors.white),
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(msg.content, style: const TextStyle(color: Colors.white70)),
            if (distText.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(distText, style: const TextStyle(color: Colors.cyanAccent)),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: _stopAlerts,
            child: const Text(
              'إيقاف الصوت',
              style: TextStyle(color: Colors.amberAccent),
            ),
          ),
          if (pt != null)
            TextButton(
              onPressed: () async {
                await _stopAlerts();
                if (ctx.mounted) Navigator.pop(ctx);
                await _openCurrentLocationMap(
                  target: pt,
                  label: msg.sender,
                );
              },
              child: const Text(
                'خريطة الموقع',
                style: TextStyle(color: Colors.cyanAccent),
              ),
            ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () async {
              await _stopAlerts();
              if (ctx.mounted) Navigator.pop(ctx);
            },
            child: const Text('إغلاق', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    ).then((_) async {
      _dialogOpen = false;
      await _stopAlerts();
    });
  }

  void _showTargetDetails(Map target) {
    final name = (target['name'] as String?) ?? 'جهاز';
    final conn = (target['connected'] as bool?) ?? false;
    final trust = trustMap[name] as Map?;
    final pt = trust?['point'] as LatLng?;
    final score = (trust?['score'] as int?) ?? (conn ? 90 : 65);
    final distStr = _formatDistanceTo(pt);

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1F2B),
        title: Text(name, style: const TextStyle(color: Colors.white)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'الحالة: ${conn ? 'متصل الآن' : 'مكتشف'}',
              style: const TextStyle(color: Colors.white70),
            ),
            const SizedBox(height: 6),
            Text(
              'مستوى الثقة: $score%',
              style: const TextStyle(color: Colors.greenAccent),
            ),
            if (distStr.isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(
                'المسافة: $distStr',
                style: const TextStyle(color: Colors.cyanAccent),
              ),
            ],
          ],
        ),
        actions: [
          if (pt != null)
            TextButton(
              onPressed: () async {
                Navigator.pop(ctx);
                await _openCurrentLocationMap(target: pt, label: name);
              },
              child: const Text(
                'فتح على الخريطة',
                style: TextStyle(color: Colors.cyanAccent),
              ),
            ),
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إغلاق', style: TextStyle(color: Colors.white70)),
          ),
        ],
      ),
    );
  }

  Future<void> _sendSos() async {
    if (_isSending) return;
    final ctrl = TextEditingController();
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1F2B),
        title: const Text(
          'إرسال استغاثة SOS',
          style: TextStyle(color: Colors.white),
        ),
        content: TextField(
          controller: ctrl,
          maxLines: 3,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            hintText: 'اكتب وصف الحالة...',
            hintStyle: TextStyle(color: Colors.white38),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
            child: const Text('إرسال', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    ctrl.dispose();
    if (text == null || text.isEmpty) return;

    setState(() => _isSending = true);
    unawaited(_playSendSound());
    unawaited(_fetchLocation());

    final now = DateTime.now().millisecondsSinceEpoch;
    final id = '${now}_${_rng.nextInt(9999)}';
    final lat = _myPosition?.latitude;
    final lng = _myPosition?.longitude;

    final pkt = MeshPacket(
      messageId: id,
      senderId: _deviceId,
      senderName: _userName,
      targetId: 'ALL',
      ttl: _maxTtl,
      type: 'SOS',
      timestampMs: now,
      encryptedPayload: CryptoHelper.encrypt(text, _sharedKey),
      lat: lat,
      lng: lng,
    );

    messageLog.insert(
      0,
      SosMessage(
        id: id,
        sender: 'أنا',
        ttl: _maxTtl,
        content: text,
        timestampMs: now,
        type: 'SOS',
        lat: lat,
        lng: lng,
      ),
    );

    unawaited(
      DatabaseHelper.instance.saveMessage({
        'id': id,
        'sender': 'أنا',
        'content': text,
        'ttl': _maxTtl,
        'lat': lat,
        'lng': lng,
        'timestampMs': now,
        'type': 'SOS',
      }),
    );

    _sendPacketToAll(pkt);

    await Future.delayed(const Duration(seconds: 2));
    if (mounted) setState(() => _isSending = false);
    _showToast('تم إرسال الاستغاثة');
  }

  Future<void> _openCurrentLocationMap({
    LatLng? target,
    String label = 'الهدف',
  }) async {
    unawaited(_fetchLocation());
    if (!mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _CurrentLocationMapScreen(
          myPos: _myPosition,
          target: target,
          targetLabel: label,
        ),
      ),
    );
  }

  Future<void> _openTrustMap() async {
    if (!mounted) return;
    final list = trustMap.values.map((e) => Map.of(e as Map)).toList();
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => _TrustMapScreen(
          myPos: _myPosition,
          records: list,
          onLocate: (pt, name) => _openCurrentLocationMap(target: pt, label: name),
        ),
      ),
    );
  }

  void _showToast(String txt) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(txt)));
  }

  @override
  void dispose() {
    _healthTimer?.cancel();
    unawaited(_stopAlerts());
    _alarmPlayer.dispose();
    _sweepController.dispose();
    _channel?.unsubscribe().catchError((_) {});
    Nearby().stopAdvertising().catchError((_) {});
    Nearby().stopDiscovery().catchError((_) {});
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final foundCount = targets.length + onlinePeers.length;
    final searchText =
        foundCount == 0 ? 'جاري البحث...' : 'تم العثور على $foundCount';

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF0D1117),
        appBar: AppBar(
          backgroundColor: const Color(0xFF161B22),
          title: Text(
            'الناصح • $_batteryLevel%',
            style: const TextStyle(color: Colors.white, fontSize: 16),
          ),
          actions: [
            IconButton(
              tooltip: 'خريطة الموقع الحالي',
              icon: const Icon(Icons.my_location, color: Colors.cyanAccent),
              onPressed: () => unawaited(_openCurrentLocationMap()),
            ),
            IconButton(
              tooltip: 'خريطة الثقة',
              icon: const Icon(Icons.verified_user, color: Colors.greenAccent),
              onPressed: () => unawaited(_openTrustMap()),
            ),
          ],
        ),
        body: Column(
          children: [
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
              color: const Color(0xFF161B22),
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Text(
                    searchText,
                    style: const TextStyle(
                      color: Colors.cyanAccent,
                      fontSize: 12,
                    ),
                  ),
                  Text(
                    '${_isOnline ? 'شبكة' : 'قريب'} • متصل: ${linkedEndpoints.length}',
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Center(
                child: SizedBox(
                  width: 300,
                  height: 300,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      AnimatedBuilder(
                        animation: _sweepController,
                        builder: (_, __) => CustomPaint(
                          size: const Size(300, 300),
                          painter: _SweepPainter(_sweepController.value * 2 * pi),
                        ),
                      ),
                      GestureDetector(
                        onTap: () => unawaited(_openCurrentLocationMap()),
                        child: const Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              Icons.person_pin,
                              color: Colors.cyanAccent,
                              size: 34,
                            ),
                            Text(
                              'موقعك الحالي',
                              style: TextStyle(
                                color: Colors.cyanAccent,
                                fontSize: 11,
                              ),
                            ),
                          ],
                        ),
                      ),
                      for (final rawT in targets)
                        Builder(
                          builder: (_) {
                            final t = rawT as Map;
                            final ang = (t['angle'] as double?) ?? 0.0;
                            final rad = (t['radius'] as double?) ?? 130.0;
                            final conn = (t['connected'] as bool?) ?? false;
                            final name = (t['name'] as String?) ?? 'جهاز';
                            final col =
                                conn ? Colors.cyanAccent : Colors.amberAccent;
                            return Transform.translate(
                              offset: Offset(cos(ang) * rad, sin(ang) * rad),
                              child: GestureDetector(
                                onTap: () => _showTargetDetails(t),
                                child: Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(Icons.smartphone, color: col, size: 22),
                                    Text(
                                      name,
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 11,
                                      ),
                                    ),
                                    Text(
                                      conn ? 'متصل' : 'مكتشف',
                                      style: TextStyle(color: col, fontSize: 10),
                                    ),
                                  ],
                                ),
                              ),
                            );
                          },
                        ),
                    ],
                  ),
                ),
              ),
            ),
            Container(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 22),
              color: const Color(0xFF161B22),
              child: Row(
                children: [
                  IconButton(
                    icon: const Icon(Icons.refresh, color: Colors.cyanAccent),
                    onPressed: () async {
                      _showToast('جاري البحث...');
                      await _restartNearby();
                    },
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.my_location,
                      color: Colors.cyanAccent,
                    ),
                    onPressed: () => unawaited(_openCurrentLocationMap()),
                  ),
                  IconButton(
                    icon: const Icon(
                      Icons.verified_user,
                      color: Colors.greenAccent,
                    ),
                    onPressed: () => unawaited(_openTrustMap()),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.redAccent,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                      ),
                      onPressed: _isSending ? null : () => unawaited(_sendSos()),
                      icon: const Icon(Icons.sos, color: Colors.white),
                      label: Text(
                        _isSending ? 'جاري الإرسال...' : 'إرسال استغاثة SOS',
                        style: const TextStyle(color: Colors.white),
                      ),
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

class _CurrentLocationMapScreen extends StatelessWidget {
  final Position? myPos;
  final LatLng? target;
  final String targetLabel;

  const _CurrentLocationMapScreen({
    required this.myPos,
    required this.target,
    required this.targetLabel,
  });

  @override
  Widget build(BuildContext context) {
    final center = target ??
        (myPos != null
            ? LatLng(myPos!.latitude, myPos!.longitude)
            : const LatLng(24.7136, 46.6753));
    final markers = List.empty(growable: true);

    if (myPos != null) {
      markers.add(
        Marker(
          point: LatLng(myPos!.latitude, myPos!.longitude),
          width: 80,
          height: 50,
          child: const Column(
            children: [
              Icon(Icons.my_location, color: Colors.cyanAccent, size: 28),
              Text(
                'موقعك',
                style: TextStyle(color: Colors.cyanAccent, fontSize: 10),
              ),
            ],
          ),
        ),
      );
    }

    if (target != null) {
      markers.add(
        Marker(
          point: target!,
          width: 80,
          height: 50,
          child: Column(
            children: [
              const Icon(Icons.sos, color: Colors.redAccent, size: 28),
              Text(
                targetLabel,
                style: const TextStyle(color: Colors.white, fontSize: 10),
              ),
            ],
          ),
        ),
      );
    }

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF0D1117),
        appBar: AppBar(
          backgroundColor: const Color(0xFF161B22),
          title: const Text(
            'خريطة الموقع الحالي',
            style: TextStyle(color: Colors.white, fontSize: 16),
          ),
        ),
        body: FlutterMap(
          options: MapOptions(initialCenter: center, initialZoom: 15),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.elnaseh.app',
            ),
            if (myPos != null && target != null)
              PolylineLayer(
                polylines: [
                  Polyline(
                    points: [
                      LatLng(myPos!.latitude, myPos!.longitude),
                      target!,
                    ],
                    strokeWidth: 3.5,
                    color: Colors.redAccent,
                  ),
                ],
              ),
            MarkerLayer(markers: List.castFrom(markers)),
          ],
        ),
      ),
    );
  }
}

class _TrustMapScreen extends StatelessWidget {
  final Position? myPos;
  final List records;
  final Future<void> Function(LatLng pt, String name) onLocate;

  const _TrustMapScreen({
    required this.myPos,
    required this.records,
    required this.onLocate,
  });

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF0D1117),
        appBar: AppBar(
          backgroundColor: const Color(0xFF161B22),
          title: const Text(
            'خريطة الثقة',
            style: TextStyle(color: Colors.white, fontSize: 16),
          ),
        ),
        body: records.isEmpty
            ? const Center(
                child: Text(
                  'جاري البحث... لا توجد أجهزة بعد',
                  style: TextStyle(color: Colors.white54),
                ),
              )
            : ListView.builder(
                padding: const EdgeInsets.all(12),
                itemCount: records.length,
                itemBuilder: (ctx, i) {
                  final r = records[i] as Map;
                  final score = (r['score'] as int?) ?? 50;
                  final pt = r['point'] as LatLng?;
                  final name = (r['name'] as String?) ?? 'جهاز';
                  return Card(
                    color: const Color(0xFF161B22),
                    child: ListTile(
                      leading: const Icon(
                        Icons.verified_user,
                        color: Colors.greenAccent,
                      ),
                      title: Text(
                        '$name • ثقة $score%',
                        style: const TextStyle(color: Colors.white),
                      ),
                      subtitle: Text(
                        '${r['status'] ?? ''} • ${r['source'] ?? ''}',
                        style: const TextStyle(color: Colors.white70),
                      ),
                      trailing: pt != null
                          ? IconButton(
                              icon: const Icon(
                                Icons.map,
                                color: Colors.cyanAccent,
                              ),
                              onPressed: () async {
                                Navigator.pop(ctx);
                                await onLocate(pt, name);
                              },
                            )
                          : null,
                    ),
                  );
                },
              ),
      ),
    );
  }
}

class _SweepPainter extends CustomPainter {
  final double angle;
  const _SweepPainter(this.angle);

  @override
  void paint(Canvas canvas, Size size) {
    final c = Offset(size.width / 2, size.height / 2);
    final r = size.width / 2;
    final ring = Paint()
      ..color = Colors.cyanAccent.withValues(alpha: 0.2)
      ..style = PaintingStyle.stroke;
    canvas.drawCircle(c, r * 0.4, ring);
    canvas.drawCircle(c, r * 0.75, ring);
    canvas.drawCircle(c, r, ring);

    final sweep = Paint()
      ..shader = SweepGradient(
        center: Alignment.center,
        endAngle: pi / 2,
        colors: [
          Colors.cyanAccent.withValues(alpha: 0.0),
          Colors.cyanAccent.withValues(alpha: 0.3),
        ],
        transform: GradientRotation(angle),
      ).createShader(Rect.fromCircle(center: c, radius: r));
    canvas.drawCircle(c, r, sweep);
  }

  @override
  bool shouldRepaint(covariant _SweepPainter old) => old.angle != angle;
}
