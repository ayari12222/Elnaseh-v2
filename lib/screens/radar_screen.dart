import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:nearby_connections/nearby_connections.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import '../crypto_helper.dart';
import '../database_helper.dart';

class RadarScreen extends StatefulWidget {
  const RadarScreen({super.key});
  @override
  State<RadarScreen> createState() => _RadarScreenState();
}

class _RadarScreenState extends State<RadarScreen>
    with TickerProviderStateMixin {
  // ═══════════════════════ Animation ═══════════════════════
  late AnimationController _sweepController;
  late AnimationController _pulseController;

  // ═══════════════════════ State ═══════════════════════
  final List<Map<String, dynamic>> _targets = [];
  bool _isScanning = false;
  bool _isAdvertising = false;
  bool _isSosSending = false;
  bool _discoveryInProgress = false;

  final LinkedHashSet<String> _processedMessageIds = LinkedHashSet<String>();
  final List<SosMessage> _messageLog = [];
  final Set<String> _linkedEndpoints = {};
  final Set<String> _connectingEndpoints = {};
  final Map<String, LatLng> _sosLocations = {};
  Position? _myLastPosition;

  Timer? _discoveryTimer;
  Timer? _stopDiscoveryTimer;
  Timer? _activeSosIdResetTimer;
  Timer? _locationUpdateTimer;

  String _userName = "مستخدم";
  String _deviceId = "";
  String _sharedKey = "Elnaseh_Key_1";
  int _maxTtl = 5;

  // طابور حوارات SOS لمنع التراكم
  bool _sosDialogOpen = false;
  final Queue<SosMessage> _pendingSos = Queue<SosMessage>();

  // اسم الإعلان (حد 17 حرف لتوافق BLE)
  String get _advertiseName {
    final raw = "Elnaseh_${_deviceId}_$_userName";
    return raw.length > 17 ? raw.substring(0, 17) : raw;
  }

  static const Map<String, int> _ttlOptions = {
    'قريب جداً (3)': 3,
    'متوازن (5)': 5,
    'بعيد (10)': 10,
    'طوارئ قصوى (15)': 15,
  };

  final Strategy strategy = Strategy.P2P_CLUSTER;
  final String serviceId = "com.elnaseh.app";
  static const double _targetRadius = 180.0;
  static const int _maxTargets = 20;
  static const int _maxProcessedIds = 1000;
  static const int _maxLogSize = 200;
  static const Duration _ackTimeout = Duration(seconds: 5);
  static const String _dummyEndpoint = "dummy_endpoint";

  String? _activeSosId;
  final Set<String> _ackedNames = {};
  int _activeSosTargetCount = 0;

  // ═══════════════════════ Lifecycle ═══════════════════════
  @override
  void initState() {
    super.initState();
    _sweepController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 4),
    )..repeat();
    _pulseController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 2),
    )..repeat(reverse: true);

    _loadPrefs().then((_) {
      if (!mounted) return;
      _initNearby();
      _startLocationUpdates();
    });
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _userName = prefs.getString('userName') ?? "مستخدم";
      _maxTtl = prefs.getInt('maxTtl') ?? 5;

      var savedId = prefs.getString('deviceId');
      if (savedId == null || savedId.isEmpty) {
        savedId = CryptoHelper.generateRandomKey().substring(0, 8);
        prefs.setString('deviceId', savedId);
      }
      _deviceId = savedId;

      final savedKey = prefs.getString('sharedKey');
      if (savedKey == null || savedKey.isEmpty) {
        _sharedKey = CryptoHelper.generateRandomKey();
        prefs.setString('sharedKey', _sharedKey);
      } else {
        _sharedKey = savedKey;
      }
    });
  }

  void _startLocationUpdates() {
    _locationUpdateTimer?.cancel();
    _locationUpdateTimer = Timer.periodic(const Duration(seconds: 30), (_) async {
      final pos = await _getCurrentLocation();
      if (pos != null && mounted) {
        setState(() => _myLastPosition = pos);
      }
    });
  }

  @override
  void dispose() {
    _discoveryTimer?.cancel();
    _stopDiscoveryTimer?.cancel();
    _activeSosIdResetTimer?.cancel();
    _locationUpdateTimer?.cancel();
    Future.microtask(() async {
      try { await Nearby().stopAdvertising(); } catch (_) {}
      try { await Nearby().stopDiscovery(); } catch (_) {}
      try { await Nearby().stopAllEndpoints(); } catch (_) {}
    });
    _sweepController.dispose();
    _pulseController.dispose();
    super.dispose();
  }

  // ═══════════════════════ Permissions ═══════════════════════
  Future<void> _initNearby() async {
    final statuses = await [
      Permission.locationWhenInUse,
      Permission.bluetooth,
      Permission.bluetoothScan,
      Permission.bluetoothAdvertise,
      Permission.bluetoothConnect,
      Permission.nearbyWifiDevices,
    ].request();

    final granted = (statuses[Permission.locationWhenInUse]?.isGranted ?? false) &&
        (statuses[Permission.bluetoothScan]?.isGranted ?? false);

    if (!granted) {
      if (mounted) _showSnack('يجب منح أذونات الموقع والبلوتوث', Colors.orange);
      return;
    }

    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      if (mounted) {
        _showSnack('⚠️ يرجى تشغيل خدمة الموقع (GPS)!', Colors.red,
            duration: const Duration(seconds: 10));
      }
      return;
    }

    // جلب الموقع الأولي
    _getCurrentLocation().then((pos) {
      if (pos != null && mounted) setState(() => _myLastPosition = pos);
    });

    await _startAdvertising();
    _startDiscoveryWithTimer();
  }

  // ═══════════════════════ Advertising ═══════════════════════
  Future<void> _startAdvertising() async {
    if (_isAdvertising) return;
    try {
      await Nearby().startAdvertising(
        _advertiseName,
        strategy,
        onConnectionInitiated: (id, info) async {
          _connectingEndpoints.add(id);
          try {
            await Nearby().acceptConnection(
              id,
              onPayLoadRecieved: (endpointId, payload) {
                if (payload.type == PayloadType.BYTES && payload.bytes != null) {
                  _onPayloadReceived(endpointId, payload.bytes!);
                }
              },
              onPayloadTransferUpdate: (_, __) {},
            );
          } catch (e) {
            _connectingEndpoints.remove(id);
          }
        },
        onConnectionResult: (id, status) {
          _connectingEndpoints.remove(id);
          if (status == Status.CONNECTED) {
            _linkedEndpoints.add(id);
            _refreshTargetColor(id, Colors.cyanAccent);
            _syncMessagesWithPeer(id);
          } else {
            _refreshTargetColor(id, Colors.amberAccent);
          }
        },
        onDisconnected: (id) {
          _connectingEndpoints.remove(id);
          _linkedEndpoints.remove(id);
          if (mounted) {
            setState(() => _targets.removeWhere((t) => t['id'] == id));
          }
        },
        serviceId: serviceId,
      );
      if (mounted) setState(() => _isAdvertising = true);
    } catch (e) {
      debugPrint("❌ فشل الإعلان: $e");
      Future.delayed(const Duration(seconds: 10), () {
        if (mounted && !_isAdvertising) _startAdvertising();
      });
    }
  }

  // ═══════════════════════ Discovery ═══════════════════════
  void _startDiscoveryWithTimer() {
    _discoveryTimer?.cancel();
    _startDiscovery();
    _discoveryTimer = Timer.periodic(
      const Duration(seconds: 35),
      (_) => _startDiscovery(),
    );
  }

  Future<void> _startDiscovery() async {
    if (_discoveryInProgress || !mounted) return;
    _discoveryInProgress = true;
    try {
      await Nearby().stopDiscovery().catchError((_) {});
      if (mounted) setState(() => _isScanning = true);

      await Nearby().startDiscovery(
        _userName,
        strategy,
        onEndpointFound: (id, name, svcId) {
          if (svcId != serviceId) return;
          if (_targets.any((t) => t['id'] == id)) return;

          _ensureTargetEntry(
            id,
            name: name.split('_').last,
            color: _linkedEndpoints.contains(id)
                ? Colors.cyanAccent
                : Colors.amberAccent,
          );

          Future.delayed(
            const Duration(milliseconds: 500),
            () => _ensureConnected(id),
          );
        },
        onEndpointLost: (id) {
          _connectingEndpoints.remove(id);
          _linkedEndpoints.remove(id);
          if (mounted) {
            setState(() => _targets.removeWhere((t) => t['id'] == id));
          }
        },
        serviceId: serviceId,
      );

      _stopDiscoveryTimer?.cancel();
      _stopDiscoveryTimer = Timer(const Duration(seconds: 30), () async {
        await Nearby().stopDiscovery().catchError((_) {});
        if (mounted) setState(() => _isScanning = false);
      });
    } catch (e) {
      debugPrint("❌ الاكتشاف فشل: $e");
      if (mounted) setState(() => _isScanning = false);
    } finally {
      _discoveryInProgress = false;
    }
  }

  void _ensureTargetEntry(String id, {String? name, required Color color}) {
    if (!mounted) return;
    setState(() {
      final idx = _targets.indexWhere((t) => t['id'] == id);
      if (idx != -1) {
        _targets[idx]['color'] = color;
        if (name != null && name.isNotEmpty) _targets[idx]['name'] = name;
      } else {
        if (_targets.length >= _maxTargets) {
          final removeIdx = _targets.indexWhere(
            (t) => !_linkedEndpoints.contains(t['id']),
          );
          _targets.removeAt(removeIdx >= 0 ? removeIdx : 0);
        }
        final angle = (_targets.length * (2 * pi / 8)) - (pi / 2);
        _targets.add({
          'id': id,
          'name': name ?? 'جهاز',
          'angle': angle + Random().nextDouble() * 0.15,
          'radius': _targetRadius,
          'color': color,
        });
      }
    });
  }

  void _refreshTargetColor(String endpointId, Color color) {
    if (!mounted) return;
    setState(() {
      for (final t in _targets) {
        if (t['id'] == endpointId) t['color'] = color;
      }
    });
  }

  // ═══════════════════════ Connection ═══════════════════════
  Future<void> _ensureConnected(String endpointId) async {
    if (_linkedEndpoints.contains(endpointId) ||
        _connectingEndpoints.contains(endpointId)) return;

    _connectingEndpoints.add(endpointId);
    try {
      await Nearby().requestConnection(
        _userName,
        endpointId,
        onConnectionInitiated: (id, info) async {
          try {
            await Nearby().acceptConnection(
              id,
              onPayLoadRecieved: (epid, payload) {
                if (payload.type == PayloadType.BYTES && payload.bytes != null) {
                  _onPayloadReceived(epid, payload.bytes!);
                }
              },
              onPayloadTransferUpdate: (_, __) {},
            );
          } catch (e) {
            _connectingEndpoints.remove(id);
          }
        },
        onConnectionResult: (id, status) {
          _connectingEndpoints.remove(id);
          if (status == Status.CONNECTED) {
            _linkedEndpoints.add(id);
            _refreshTargetColor(id, Colors.cyanAccent);
            _syncMessagesWithPeer(id);
          } else {
            _refreshTargetColor(id, Colors.amberAccent);
          }
        },
        onDisconnected: (id) {
          _connectingEndpoints.remove(id);
          _linkedEndpoints.remove(id);
          if (mounted) {
            setState(() => _targets.removeWhere((t) => t['id'] == id));
          }
        },
      );
    } catch (e) {
      _connectingEndpoints.remove(endpointId);
      debugPrint("❌ الاتصال بـ $endpointId فشل: $e");
    }
  }

  // ═══════════════════════ Sync ═══════════════════════
  Future<void> _syncMessagesWithPeer(String endpointId) async {
    try {
      final unsent = await DatabaseHelper.instance.getUnsentMessages(endpointId);
      for (final rawMsg in unsent.take(20)) {
        final encryptedContent =
            CryptoHelper.encrypt(rawMsg['content'] as String, _sharedKey);
        final packet = MeshPacket(
          messageId: rawMsg['id'] as String,
          senderId: _deviceId,
          senderName: rawMsg['sender'] as String,
          targetId: "ALL",
          ttl: rawMsg['ttl'] as int,
          type: rawMsg['type'] as String,
          timestampMs: rawMsg['timestampMs'] as int,
          encryptedPayload: encryptedContent,
          lat: rawMsg['lat'] != null ? (rawMsg['lat'] as num).toDouble() : null,
          lng: rawMsg['lng'] != null ? (rawMsg['lng'] as num).toDouble() : null,
        );
        final data = Uint8List.fromList(utf8.encode(packet.encodePacket()));
        final ok = await _sendWithRetry(endpointId, data);
        if (ok) {
          await DatabaseHelper.instance.markAsSent(packet.messageId, endpointId);
        }
      }
    } catch (e) {
      debugPrint("فشل المزامنة: $e");
    }
  }

  Future<bool> _sendWithRetry(String endpointId, Uint8List data) async {
    for (int attempt = 1; attempt <= 3; attempt++) {
      try {
        if (!_linkedEndpoints.contains(endpointId)) {
          await _ensureConnected(endpointId);
          await Future.delayed(const Duration(milliseconds: 400));
        }
        await Nearby().sendBytesPayload(endpointId, data);
        return true;
      } catch (e) {
        debugPrint("محاولة $attempt فشلت: $e");
        await Future.delayed(Duration(milliseconds: 300 * attempt));
      }
    }
    return false;
  }

  // ═══════════════════════ Location ═══════════════════════
  Future<Position?> _getCurrentLocation() async {
    if (!await Geolocator.isLocationServiceEnabled()) return null;
    var permission = await Geolocator.checkPermission();
    if (permission == LocationPermission.denied) {
      permission = await Geolocator.requestPermission();
    }
    if (permission == LocationPermission.denied ||
        permission == LocationPermission.deniedForever) {
      return null;
    }
    try {
      return await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 5),
      );
    } catch (_) {
      try {
        return await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.medium,
          timeLimit: const Duration(seconds: 10),
        );
      } catch (_) {
        return await Geolocator.getLastKnownPosition();
      }
    }
  }

  double? _getDistance(double lat, double lng) {
    if (_myLastPosition == null) return null;
    return Geolocator.distanceBetween(
      _myLastPosition!.latitude,
      _myLastPosition!.longitude,
      lat,
      lng,
    );
  }

  // ═══════════════════════ SOS Send ═══════════════════════
  Future<void> _sendSosBroadcast({String? specificTargetId, String? targetName}) async {
    if (_isSosSending) return;

    if (specificTargetId == null && _targets.isEmpty) {
      _showSnack('لا توجد أجهزة قريبة (جرب رسالة تجريبية ✨)', Colors.orange);
      return;
    }

    final customMessage = await _askForMessage(targetLabel: targetName);
    if (customMessage == null || customMessage.trim().isEmpty) return;

    final targetsCopy = specificTargetId != null
        ? _targets.where((t) => t['id'] == specificTargetId).toList()
        : List<Map<String, dynamic>>.from(_targets);

    if (targetsCopy.isEmpty) return;

    setState(() {
      _isSosSending = true;
      _ackedNames.clear();
      _activeSosTargetCount = targetsCopy.length;
    });
    HapticFeedback.heavyImpact();

    final pos = await _getCurrentLocation();
    if (!mounted) return;

    final now = DateTime.now().millisecondsSinceEpoch;
    final messageId = '${now}_${Random().nextInt(9999)}';

    final encryptedContent =
        CryptoHelper.encrypt(customMessage.trim(), _sharedKey);
    final packet = MeshPacket(
      messageId: messageId,
      senderId: _deviceId,
      senderName: _userName,
      targetId: "ALL",
      ttl: _maxTtl,
      type: 'SOS',
      timestampMs: now,
      encryptedPayload: encryptedContent,
      lat: pos?.latitude,
      lng: pos?.longitude,
    );

    _processedMessageIds.add(messageId);
    _activeSosId = messageId;
    _activeSosIdResetTimer?.cancel();

    if (pos != null) {
      _sosLocations[messageId] = LatLng(pos.latitude, pos.longitude);
    }

    await DatabaseHelper.instance.saveMessage({
      'id': packet.messageId,
      'sender': packet.senderName,
      'content': customMessage.trim(),
      'ttl': packet.ttl,
      'lat': packet.lat,
      'lng': packet.lng,
      'timestampMs': packet.timestampMs,
      'type': packet.type,
    });

    final data = Uint8List.fromList(utf8.encode(packet.encodePacket()));
    await Future.wait(targetsCopy.map((t) => _sendWithRetry(t['id'], data)));
    await Future.delayed(_ackTimeout);

    if (!mounted) return;
    setState(() => _isSosSending = false);

    final ackedCount = _ackedNames.length;
    final total = _activeSosTargetCount;
    final ackDetails = _ackedNames.isEmpty ? '' : ' (${_ackedNames.join('، ')})';

    _showSnack(
      ackedCount == 0
          ? '⚠️ لم يصل التأكيد من أي جهاز'
          : '✅ وصل التأكيد من $ackedCount من $total أجهزة$ackDetails',
      ackedCount == 0 ? Colors.red : Colors.green,
      duration: const Duration(seconds: 5),
    );

    _activeSosIdResetTimer = Timer(const Duration(seconds: 30), () {
      if (mounted) setState(() => _activeSosId = null);
    });
  }

  Future<String?> _askForMessage({String? targetLabel}) async {
    final controller = TextEditingController();
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: Colors.cyanAccent, width: 1)),
        title: Row(
          children: [
            const Icon(Icons.warning_amber, color: Colors.redAccent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                targetLabel != null
                    ? 'إرسال استغاثة إلى $targetLabel'
                    : 'إرسال نداء استغاثة',
                style: const TextStyle(color: Colors.cyanAccent, fontSize: 16),
              ),
            ),
          ],
        ),
        content: TextField(
          controller: controller,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          maxLength: 200,
          maxLines: 3,
          decoration: InputDecoration(
            hintText: 'اكتب رسالتك هنا...',
            hintStyle: const TextStyle(color: Colors.grey),
            filled: true,
            fillColor: Colors.black26,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
              borderSide: BorderSide.none,
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, null),
            child: const Text('إلغاء', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.redAccent,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () => Navigator.pop(context, controller.text),
            child: const Text('إرسال', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
    controller.dispose();
    return result;
  }

  // ═══════════════════════ Receive ═══════════════════════
  void _onPayloadReceived(String fromEndpointId, Uint8List bytes) {
    final raw = utf8.decode(bytes, allowMalformed: true);
    final packet = MeshPacket.tryDecodePacket(raw);

    if (packet == null) return;
    if (packet.senderId == _deviceId) return;
    if (packet.type != 'ACK' && packet.isExpired()) return;

    if (packet.targetId != "ALL" && packet.targetId != _deviceId) {
      if (packet.ttl > 1) {
        _relayPacket(packet.copyWithTtl(packet.ttl - 1), fromEndpointId);
      }
      return;
    }

    final decryptedContent =
        CryptoHelper.decrypt(packet.encryptedPayload, _sharedKey);
    if (decryptedContent == null) return;

    final msg = SosMessage(
      id: packet.messageId,
      senderId: packet.senderId,
      sender: packet.senderName,
      ttl: packet.ttl,
      content: decryptedContent,
      timestampMs: packet.timestampMs,
      type: packet.type,
      lat: packet.lat,
      lng: packet.lng,
    );

    _handleIncomingMessage(msg, fromEndpointId);

    if (packet.ttl > 1 && packet.type != 'ACK') {
      _relayPacket(packet.copyWithTtl(packet.ttl - 1), fromEndpointId);
    }
  }

  void _handleIncomingMessage(SosMessage msg, String fromEndpointId) {
    if (msg.type == 'SOS') {
      _sendAck(msg.id, msg.senderId, fromEndpointId);
      if (msg.lat != null && msg.lng != null) {
        _sosLocations[msg.id] = LatLng(msg.lat!, msg.lng!);
      }
    }

    if (_processedMessageIds.contains(msg.id)) return;
    _processedMessageIds.add(msg.id);

    if (_processedMessageIds.length > _maxProcessedIds) {
      _processedMessageIds.remove(_processedMessageIds.first);
    }

    DatabaseHelper.instance.saveMessage({
      'id': msg.id,
      'sender': msg.sender,
      'content': msg.content,
      'ttl': msg.ttl,
      'lat': msg.lat,
      'lng': msg.lng,
      'timestampMs': msg.timestampMs,
      'type': msg.type,
    });

    if (fromEndpointId != _dummyEndpoint) {
      DatabaseHelper.instance.markAsSent(msg.id, fromEndpointId);
    }

    if (msg.type == 'ACK') {
      if (_activeSosId != null && msg.content == _activeSosId) {
        if (mounted) setState(() => _ackedNames.add(msg.sender));
      }
      return;
    }

    if (_messageLog.length >= _maxLogSize) _messageLog.removeAt(0);
    _messageLog.add(msg);

    if (mounted) {
      _alertSosReceived();
      _enqueueSosDialog(msg);
    }
  }

  Future<void> _sendAck(
      String forMessageId, String toSenderId, String toEndpointId) async {
    if (toEndpointId == _dummyEndpoint) return;

    final encryptedContent = CryptoHelper.encrypt(forMessageId, _sharedKey);
    final packet = MeshPacket(
      messageId:
          'ack_${DateTime.now().millisecondsSinceEpoch}_${Random().nextInt(999)}',
      senderId: _deviceId,
      senderName: _userName,
      targetId: toSenderId,
      ttl: 3,
      type: 'ACK',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      encryptedPayload: encryptedContent,
    );

    await _sendWithRetry(
      toEndpointId,
      Uint8List.fromList(utf8.encode(packet.encodePacket())),
    );
  }

  Future<void> _relayPacket(MeshPacket packet, String excludeEndpointId) async {
    final data = Uint8List.fromList(utf8.encode(packet.encodePacket()));
    final candidates = List<Map<String, dynamic>>.from(_targets)
        .where((t) => t['id'] != excludeEndpointId);

    await Future.wait(candidates.map((t) => _sendWithRetry(t['id'], data)));
  }

  // ═══════════════════════ Alerts ═══════════════════════
  Future<void> _alertSosReceived() async {
    HapticFeedback.vibrate();
    HapticFeedback.heavyImpact();
    SystemSound.play(SystemSoundType.alert);
    Future.delayed(const Duration(milliseconds: 400), () => HapticFeedback.vibrate());
    Future.delayed(const Duration(milliseconds: 800), () => HapticFeedback.vibrate());
    Future.delayed(const Duration(milliseconds: 1200), () => HapticFeedback.vibrate());
  }

  void _enqueueSosDialog(SosMessage msg) {
    if (_sosDialogOpen) {
      _pendingSos.add(msg);
      return;
    }
    _showSosDialog(msg);
  }

  void _showSosDialog(SosMessage msg) {
    if (!mounted) return;
    _sosDialogOpen = true;

    final distance = (msg.lat != null && msg.lng != null)
        ? _getDistance(msg.lat!, msg.lng!)
        : null;

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(20),
          side: const BorderSide(color: Colors.redAccent, width: 2),
        ),
        title: Row(
          children: [
            const Icon(Icons.emergency, color: Colors.redAccent, size: 28),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'استغاثة من ${msg.sender}',
                style: const TextStyle(
                  color: Colors.redAccent,
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.black26,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                msg.content,
                style: const TextStyle(color: Colors.white, fontSize: 16),
              ),
            ),
            if (msg.lat != null && msg.lng != null)
              Padding(
                padding: const EdgeInsets.only(top: 12),
                child: Row(
                  children: [
                    const Icon(Icons.location_on,
                        color: Colors.cyanAccent, size: 16),
                    const SizedBox(width: 4),
                    Flexible(
                      child: Text(
                        distance != null
                            ? 'يبعد عنك ${distance.toStringAsFixed(0)} متر'
                            : '${msg.lat!.toStringAsFixed(4)}, ${msg.lng!.toStringAsFixed(4)}',
                        style: const TextStyle(
                            color: Colors.cyanAccent, fontSize: 12),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
        actions: [
          if (msg.lat != null && msg.lng != null)
            TextButton.icon(
              icon: const Icon(Icons.map, color: Colors.greenAccent),
              label: const Text('عرض على الخريطة',
                  style: TextStyle(color: Colors.greenAccent)),
              onPressed: () async {
                final url = Uri.parse(
                  'https://www.google.com/maps/search/?api=1&query=${msg.lat},${msg.lng}',
                );
                try {
                  await launchUrl(url, mode: LaunchMode.externalApplication);
                } catch (e) {
                  if (ctx.mounted) _showSnack('فشل فتح الخريطة: $e', Colors.red);
                }
              },
            ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.cyanAccent,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () => Navigator.pop(ctx),
            child: const Text('حسناً',
                style: TextStyle(
                    color: Colors.black, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    ).then((_) {
      _sosDialogOpen = false;
      if (_pendingSos.isNotEmpty) _showSosDialog(_pendingSos.removeFirst());
    });
  }

  // ═══════════════════════ Test ═══════════════════════
  Future<void> _testIncomingSos() async {
    final msg = SosMessage(
      id: 'test_${DateTime.now().millisecondsSinceEpoch}',
      senderId: "test_device_id",
      sender: "جهاز تجريبي",
      ttl: 1,
      content: "هذه رسالة اختبار! تأكد من أن الصوت والاهتزاز والخريطة تعمل.",
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      type: 'SOS',
      lat: 24.7136,
      lng: 46.6753,
    );
    _handleIncomingMessage(msg, _dummyEndpoint);
  }

  // ═══════════════════════ Helpers ═══════════════════════
  void _showSnack(String msg, Color color,
      {Duration duration = const Duration(seconds: 3)}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
        content: Text(msg),
        backgroundColor: color,
        duration: duration,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      ));
  }
    // ═══════════════════════ MAP ═══════════════════════
  Future<void> _showMap() async {
    // 1. مؤشر تحميل أثناء جلب الموقع
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => const Center(
        child: CircularProgressIndicator(color: Colors.cyanAccent),
      ),
    );

    // 2. جلب أحدث موقع
    final pos = await _getCurrentLocation();

    // 3. إغلاق مؤشر التحميل
    if (mounted) Navigator.pop(context);
    if (!mounted) return;

    if (pos == null) {
      _showSnack('تعذر جلب الموقع الحالي. تأكد من تشغيل GPS.', Colors.red);
      return;
    }

    setState(() => _myLastPosition = pos);

    // 4. فتح الخريطة
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => SizedBox(
        height: MediaQuery.of(ctx).size.height * 0.75,
        child: Column(
          children: [
            // شريط علوي
            Container(
              margin: const EdgeInsets.only(top: 8, bottom: 4),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(16),
              child: Row(
                children: [
                  const Icon(Icons.map, color: Colors.greenAccent),
                  const SizedBox(width: 8),
                  const Text(
                    '🗺️ خريطة الاستغاثات',
                    style: TextStyle(
                      color: Colors.cyanAccent,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const Spacer(),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                    decoration: BoxDecoration(
                      color: Colors.cyanAccent.withOpacity(0.15),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Text(
                      '$_userName (${_deviceId.substring(0, 4)})',
                      style: const TextStyle(
                          color: Colors.cyanAccent,
                          fontSize: 11,
                          fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
            ),
            const Divider(color: Colors.grey, height: 1),

            // الخريطة
            Expanded(
              child: FlutterMap(
                options: MapOptions(
                  initialCenter: LatLng(pos.latitude, pos.longitude),
                  initialZoom: 15,
                ),
                children: [
                  TileLayer(
                    urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                    userAgentPackageName: 'com.elnaseh.app',
                  ),

                  // ─── علامات الاستغاثات الواردة ───
                  MarkerLayer(
                    markers: _sosLocations.entries.map((e) {
                      return Marker(
                        point: e.value,
                        width: 50,
                        height: 50,
                        child: GestureDetector(
                          onTap: () {
                            _showSnack(
                              'استغاثة عند ${e.value.latitude.toStringAsFixed(4)}, ${e.value.longitude.toStringAsFixed(4)}',
                              Colors.redAccent,
                            );
                          },
                          child: Container(
                            decoration: BoxDecoration(
                              color: Colors.redAccent.withOpacity(0.9),
                              shape: BoxShape.circle,
                              boxShadow: [
                                BoxShadow(
                                  color: Colors.redAccent.withOpacity(0.5),
                                  blurRadius: 12,
                                  spreadRadius: 2,
                                ),
                              ],
                            ),
                            child: const Icon(Icons.warning,
                                color: Colors.white, size: 28),
                          ),
                        ),
                      );
                    }).toList(),
                  ),

                  // ─── علامة موقعي الحالي (أنت) ───
                  MarkerLayer(
                    markers: [
                      Marker(
                        point: LatLng(pos.latitude, pos.longitude),
                        width: 130,
                        height: 75,
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            // النبضة حول الموقع
                            Container(
                              width: 44,
                              height: 44,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: Colors.cyanAccent.withOpacity(0.2),
                                border: Border.all(
                                  color: Colors.cyanAccent,
                                  width: 2,
                                ),
                              ),
                              child: const Icon(
                                Icons.my_location,
                                color: Colors.cyanAccent,
                                size: 22,
                              ),
                            ),
                            const SizedBox(height: 4),
                            // البطاقة السفلية بالاسم والمعرف
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 6, vertical: 3),
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.85),
                                borderRadius: BorderRadius.circular(6),
                                border: Border.all(
                                    color: Colors.cyanAccent, width: 1),
                              ),
                              child: Text(
                                '$_userName\n#${_deviceId.substring(0, 4)}',
                                textAlign: TextAlign.center,
                                style: const TextStyle(
                                  color: Colors.cyanAccent,
                                  fontSize: 9,
                                  fontWeight: FontWeight.bold,
                                  height: 1.2,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),

            // شريط سفلي بمعلومات الموقع
            Container(
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: Colors.black26,
                border: Border(
                    top: BorderSide(color: Colors.cyanAccent.withOpacity(0.3))),
              ),
              child: Row(
                children: [
                  const Icon(Icons.gps_fixed,
                      color: Colors.cyanAccent, size: 16),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      'موقعك: ${pos.latitude.toStringAsFixed(5)}, ${pos.longitude.toStringAsFixed(5)}',
                      style: const TextStyle(
                          color: Colors.white70, fontSize: 11),
                    ),
                  ),
                  TextButton.icon(
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 4),
                      minimumSize: Size.zero,
                    ),
                    icon: const Icon(Icons.refresh,
                        color: Colors.cyanAccent, size: 16),
                    label: const Text('تحديث',
                        style:
                            TextStyle(color: Colors.cyanAccent, fontSize: 11)),
                    onPressed: () {
                      Navigator.pop(ctx);
                      _showMap();
                    },
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  // ═══════════════════════ LOG ═══════════════════════
  void _showLog() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        maxChildSize: 0.95,
        minChildSize: 0.4,
        builder: (_, controller) => Column(
          children: [
            Container(
              margin: const EdgeInsets.only(top: 8, bottom: 4),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text('📜 سجل الرسائل',
                  style: TextStyle(
                    color: Colors.cyanAccent,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                  )),
            ),
            const Divider(color: Colors.grey, height: 1),
            Expanded(
              child: _messageLog.isEmpty
                  ? const Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Icon(Icons.inbox, color: Colors.grey, size: 60),
                          SizedBox(height: 12),
                          Text('لا توجد رسائل بعد',
                              style:
                                  TextStyle(color: Colors.grey, fontSize: 16)),
                        ],
                      ),
                    )
                  : ListView.builder(
                      controller: controller,
                      padding: const EdgeInsets.all(12),
                      itemCount: _messageLog.length,
                      itemBuilder: (_, i) {
                        final m = _messageLog.reversed.elementAt(i);
                        final dist = (m.lat != null && m.lng != null)
                            ? _getDistance(m.lat!, m.lng!)
                            : null;
                        return Card(
                          color: Colors.black26,
                          margin: const EdgeInsets.symmetric(vertical: 6),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                            side: BorderSide(
                                color: Colors.cyanAccent.withOpacity(0.3)),
                          ),
                          child: ListTile(
                            leading: Container(
                              width: 40,
                              height: 40,
                              decoration: BoxDecoration(
                                color: Colors.redAccent.withOpacity(0.2),
                                shape: BoxShape.circle,
                              ),
                              child: const Icon(Icons.warning,
                                  color: Colors.redAccent),
                            ),
                            title: Text(
                              'من: ${m.sender}',
                              style: const TextStyle(
                                  color: Colors.cyanAccent,
                                  fontWeight: FontWeight.bold),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const SizedBox(height: 4),
                                Text(m.content,
                                    style: const TextStyle(
                                        color: Colors.white70)),
                                if (dist != null)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 4),
                                    child: Row(
                                      children: [
                                        const Icon(Icons.near_me,
                                            color: Colors.greenAccent,
                                            size: 12),
                                        const SizedBox(width: 4),
                                        Text(
                                          'على بعد ${dist.toStringAsFixed(0)} متر',
                                          style: const TextStyle(
                                              color: Colors.greenAccent,
                                              fontSize: 11),
                                        ),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                            trailing: (m.lat != null && m.lng != null)
                                ? IconButton(
                                    icon: const Icon(Icons.map,
                                        color: Colors.greenAccent),
                                    onPressed: () async {
                                      final url = Uri.parse(
                                        'https://www.google.com/maps/search/?api=1&query=${m.lat},${m.lng}',
                                      );
                                      if (await canLaunchUrl(url)) {
                                        await launchUrl(url,
                                            mode: LaunchMode
                                                .externalApplication);
                                      }
                                    },
                                  )
                                : null,
                          ),
                        );
                      },
                    ),
            ),
          ],
        ),
      ),
    );
  }

  // ═══════════════════════ TTL ═══════════════════════
  Future<void> _showTtlSelector() async {
    final selected = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: Colors.cyanAccent, width: 1)),
        title: Row(
          children: const [
            Icon(Icons.wifi_tethering, color: Colors.cyanAccent),
            SizedBox(width: 8),
            Text('مدى وصول الاستغاثة',
                style: TextStyle(color: Colors.cyanAccent, fontSize: 16)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'كلما زادت القيمة، انتقلت الرسالة عبر مسافة أطول وعبر أجهزة أكثر (يستهلك بطارية أكثر).',
              style: TextStyle(color: Colors.white70, fontSize: 12),
            ),
            const SizedBox(height: 10),
            ..._ttlOptions.entries.map((entry) {
              final sel = entry.value == _maxTtl;
              return ListTile(
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
                leading: Icon(
                  sel
                      ? Icons.radio_button_checked
                      : Icons.radio_button_unchecked,
                  color: sel ? Colors.cyanAccent : Colors.grey,
                ),
                title: Text(entry.key,
                    style: TextStyle(
                        color: sel ? Colors.cyanAccent : Colors.white)),
                onTap: () => Navigator.pop(ctx, entry.value),
              );
            }),
          ],
        ),
      ),
    );
    if (selected != null) {
      setState(() => _maxTtl = selected);
      (await SharedPreferences.getInstance()).setInt('maxTtl', selected);
      _showSnack('✅ تم تحديث مدى الوصول إلى $selected', Colors.green);
    }
  }

  // ═══════════════════════ KEY ═══════════════════════
  Future<void> _showKeySettings() async {
    final controller = TextEditingController(text: _sharedKey);
    final result = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: Colors.cyanAccent, width: 1)),
        title: Row(
          children: const [
            Icon(Icons.vpn_key, color: Colors.cyanAccent),
            SizedBox(width: 8),
            Text('مفتاح التشفير',
                style: TextStyle(color: Colors.cyanAccent, fontSize: 16)),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
              'يجب أن يكون نفس المفتاح على جميع الأجهزة لفك التشفير.',
              style: TextStyle(color: Colors.white70, fontSize: 12),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              style: const TextStyle(color: Colors.white),
              maxLength: 32,
              decoration: InputDecoration(
                hintText: 'المفتاح السري',
                hintStyle: const TextStyle(color: Colors.grey),
                filled: true,
                fillColor: Colors.black26,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء', style: TextStyle(color: Colors.grey)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.cyanAccent,
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () => Navigator.pop(ctx, controller.text),
            child: const Text('حفظ',
                style:
                    TextStyle(color: Colors.black, fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
    controller.dispose();
    if (result != null && result.trim().isNotEmpty) {
      setState(() => _sharedKey = result.trim());
      (await SharedPreferences.getInstance()).setString('sharedKey', _sharedKey);
      _showSnack('✅ تم حفظ المفتاح', Colors.green);
    }
  }

  // ═══════════════════════ BUILD ═══════════════════════
  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0E17),
      appBar: AppBar(
        title: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            const Icon(Icons.shield_moon, color: Colors.cyanAccent, size: 26),
            const SizedBox(width: 8),
            ShaderMask(
              shaderCallback: (bounds) => const LinearGradient(
                colors: [Colors.cyanAccent, Colors.white, Colors.cyanAccent],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ).createShader(bounds),
              child: const Text(
                'الناصح',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.5,
                ),
              ),
            ),
          ],
        ),
        centerTitle: true,
        backgroundColor: Colors.transparent,
        elevation: 0,
        iconTheme: const IconThemeData(color: Colors.cyanAccent),
        actions: [
          // زر الخريطة (منفصل - الأهم)
          IconButton(
            icon: const Icon(Icons.map, color: Colors.greenAccent),
            tooltip: 'الخريطة',
            onPressed: _showMap,
          ),
          // قائمة منسدلة منظمة للباقي
          PopupMenuButton<String>(
            icon: const Icon(Icons.more_vert, color: Colors.cyanAccent),
            color: const Color(0xFF1E1E1E),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: Colors.cyanAccent.withOpacity(0.3)),
            ),
            onSelected: (value) {
              switch (value) {
                case 'test':
                  _testIncomingSos();
                  break;
                case 'log':
                  _showLog();
                  break;
                case 'ttl':
                  _showTtlSelector();
                  break;
                case 'key':
                  _showKeySettings();
                  break;
              }
            },
            itemBuilder: (ctx) => [
              const PopupMenuItem(
                value: 'test',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.auto_awesome, color: Colors.amberAccent),
                  title: Text('رسالة تجريبية',
                      style: TextStyle(color: Colors.white, fontSize: 14)),
                ),
              ),
              const PopupMenuItem(
                value: 'log',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.history, color: Colors.cyanAccent),
                  title: Text('سجل الرسائل',
                      style: TextStyle(color: Colors.white, fontSize: 14)),
                ),
              ),
              const PopupMenuItem(
                value: 'ttl',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading:
                      Icon(Icons.wifi_tethering, color: Colors.cyanAccent),
                  title: Text('مدى الوصول',
                      style: TextStyle(color: Colors.white, fontSize: 14)),
                ),
              ),
              const PopupMenuItem(
                value: 'key',
                child: ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(Icons.vpn_key, color: Colors.cyanAccent),
                  title: Text('مفتاح التشفير',
                      style: TextStyle(color: Colors.white, fontSize: 14)),
                ),
              ),
            ],
          ),
        ],
      ),
      body: LayoutBuilder(
        builder: (context, constraints) {
          final size =
              max(0.0, min(constraints.maxWidth, constraints.maxHeight - 180));
          final center = size / 2;
          final radius = size * 0.36;

          return Column(
            children: [
              // ─── شريط المعلومات العلوي ───
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E1E1E).withOpacity(0.85),
                    borderRadius: BorderRadius.circular(12),
                    border:
                        Border.all(color: Colors.cyanAccent.withOpacity(0.25)),
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      _buildStatusChip(
                        icon: Icons.devices,
                        label: '${_targets.length}',
                        color: Colors.cyanAccent,
                      ),
                      _buildStatusChip(
                        icon: Icons.link,
                        label: '${_linkedEndpoints.length}',
                        color: Colors.greenAccent,
                      ),
                      _buildStatusChip(
                        icon: Icons.wifi_tethering,
                        label: 'TTL $_maxTtl',
                        color: Colors.amberAccent,
                      ),
                      Row(
                        children: [
                          Icon(
                            _isScanning ? Icons.radar : Icons.pause_circle,
                            color: _isScanning
                                ? Colors.cyanAccent
                                : Colors.grey,
                            size: 14,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            _isScanning ? 'مسح' : 'متوقف',
                            style: TextStyle(
                              color: _isScanning
                                  ? Colors.cyanAccent
                                  : Colors.grey,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),

              // ─── الرادار ───
              Expanded(
                child: Center(
                  child: SizedBox(
                    width: size,
                    height: size,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        // حلقات النبض
                        ...List.generate(
                          4,
                          (i) => AnimatedBuilder(
                            animation: _pulseController,
                            builder: (context, child) => Container(
                              width: (size / 4) * (i + 1),
                              height: (size / 4) * (i + 1),
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                border: Border.all(
                                  color: Colors.cyanAccent.withOpacity(
                                      0.1 + (_pulseController.value * 0.2)),
                                  width: 1.5,
                                ),
                              ),
                            ),
                          ),
                        ),
                        // شبكة الرادار
                        CustomPaint(
                            size: Size(size, size),
                            painter: RadarGridPainter()),
                        // المسح الدوّار
                        AnimatedBuilder(
                          animation: _sweepController,
                          builder: (context, child) => Container(
                            width: size * 0.5,
                            height: size * 0.5,
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              gradient: SweepGradient(
                                colors: [
                                  Colors.cyanAccent.withOpacity(0.0),
                                  Colors.cyanAccent.withOpacity(0.4),
                                  Colors.cyanAccent.withOpacity(0.0),
                                ],
                                stops: const [0.0, 0.5, 1.0],
                                transform: GradientRotation(
                                    _sweepController.value * 2 * pi),
                              ),
                            ),
                          ),
                        ),
                        // الأهداف
                        ..._targets.map((t) {
                          final double a = t['angle'] as double;
                          return Positioned(
                            left: center + radius * cos(a) - 24,
                            top: center + radius * sin(a) - 12,
                            child: GestureDetector(
                              onTap: () => _onTargetTap(t),
                              child: SizedBox(
                                width: 48,
                                child: Column(
                                  children: [
                                    Container(
                                      width: 24,
                                      height: 24,
                                      decoration: BoxDecoration(
                                        color: t['color'] as Color,
                                        shape: BoxShape.circle,
                                        boxShadow: [
                                          BoxShadow(
                                            color: (t['color'] as Color)
                                                .withOpacity(0.8),
                                            blurRadius: 15,
                                            spreadRadius: 2,
                                          ),
                                        ],
                                        border: Border.all(
                                            color: Colors.white, width: 1.5),
                                      ),
                                    ),
                                    const SizedBox(height: 4),
                                    Text(
                                      t['name'] as String,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      textAlign: TextAlign.center,
                                      style: TextStyle(
                                        color: t['color'] as Color,
                                        fontSize: 10,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          );
                        }).toList(),
                        // نقطة المركز (أنت)
                        Container(
                          width: 16,
                          height: 16,
                          decoration: const BoxDecoration(
                            color: Colors.white,
                            shape: BoxShape.circle,
                            boxShadow: [
                              BoxShadow(
                                  color: Colors.cyanAccent,
                                  blurRadius: 20,
                                  spreadRadius: 5),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),

              // ─── الشعار السفلي ───
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(
                  'الناصح يقدم الحل',
                  style: TextStyle(
                    color: Colors.cyanAccent.withOpacity(0.7),
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                    letterSpacing: 1.5,
                    shadows: [
                      Shadow(
                          color: Colors.cyanAccent.withOpacity(0.5),
                          blurRadius: 10)
                    ],
                  ),
                ),
              ),

              // ─── زر SOS الرئيسي ───
              Padding(
                padding: const EdgeInsets.only(bottom: 24),
                child: FloatingActionButton.extended(
                  onPressed: _isSosSending ? null : () => _sendSosBroadcast(),
                  backgroundColor:
                      _isSosSending ? Colors.grey : Colors.redAccent,
                  icon: _isSosSending
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                              color: Colors.white, strokeWidth: 2),
                        )
                      : const Icon(Icons.warning, color: Colors.white),
                  label: Text(
                    _isSosSending ? 'جاري الإرسال...' : 'إرسال استغاثة SOS',
                    style: const TextStyle(
                        color: Colors.white, fontWeight: FontWeight.bold),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }

  // ─── شريحة حالة صغيرة في الشريط العلوي ───
  Widget _buildStatusChip({
    required IconData icon,
    required String label,
    required Color color,
  }) {
    return Row(
      children: [
        Icon(icon, color: color, size: 14),
        const SizedBox(width: 4),
        Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 11,
            fontWeight: FontWeight.bold,
          ),
        ),
      ],
    );
  }

  // ─── عند الضغط على هدف في الرادار ───
  void _onTargetTap(Map<String, dynamic> target) {
    final id = target['id'] as String;
    final name = target['name'] as String;
    final connected = _linkedEndpoints.contains(id);

    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              width: 40,
              height: 4,
              decoration: BoxDecoration(
                color: Colors.grey,
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            Row(
              children: [
                Icon(
                  connected ? Icons.link : Icons.radar,
                  color: connected ? Colors.cyanAccent : Colors.amberAccent,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    name,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: (connected
                            ? Colors.cyanAccent
                            : Colors.amberAccent)
                        .withOpacity(0.15),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    connected ? 'متصل' : 'مكتشف',
                    style: TextStyle(
                      color:
                          connected ? Colors.cyanAccent : Colors.amberAccent,
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 20),
            if (!connected)
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Colors.cyanAccent),
                    padding: const EdgeInsets.symmetric(vertical: 12),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12)),
                  ),
                  icon: const Icon(Icons.cable, color: Colors.cyanAccent),
                  label: const Text(
                    'إعادة محاولة الاتصال',
                    style: TextStyle(color: Colors.cyanAccent),
                  ),
                  onPressed: () {
                    Navigator.pop(ctx);
                    _ensureConnected(id);
                  },
                ),
              ),
            if (!connected) const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.redAccent,
                  padding: const EdgeInsets.symmetric(vertical: 12),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12)),
                ),
                icon: const Icon(Icons.warning, color: Colors.white),
                label: const Text(
                  'إرسال استغاثة لهذا الجهاز',
                  style: TextStyle(color: Colors.white),
                ),
                onPressed: () {
                  Navigator.pop(ctx);
                  _sendSosBroadcast(
                      specificTargetId: id, targetName: name);
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}

// ═══════════════════════ Radar Painter ═══════════════════════
class RadarGridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.cyanAccent.withOpacity(0.15)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;

    canvas.drawLine(
        Offset(center.dx, 0), Offset(center.dx, size.height), paint);
    canvas.drawLine(
        Offset(0, center.dy), Offset(size.width, center.dy), paint);
    canvas.drawLine(Offset(0, 0), Offset(size.width, size.height), paint);
    canvas.drawLine(Offset(size.width, 0), Offset(0, size.height), paint);
    canvas.drawCircle(center, radius, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

// ═══════════════════════ Help Screen ═══════════════════════
class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFF0A0E17),
      appBar: AppBar(
        title: const Text('كيف يعمل التطبيق؟',
            style: TextStyle(color: Colors.cyanAccent)),
        backgroundColor: Colors.transparent,
        iconTheme: const IconThemeData(color: Colors.cyanAccent),
      ),
      body: ListView(
        padding: const EdgeInsets.all(20),
        children: [
          const Icon(Icons.shield_moon, color: Colors.cyanAccent, size: 80),
          const SizedBox(height: 20),
          const Text(
            'مرحباً بك في تطبيق الناصح',
            textAlign: TextAlign.center,
            style: TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 30),
          _buildHelpItem('1️⃣', 'تشغيل الأجهزة',
              'تأكد من تشغيل البلوتوث وخدمة الموقع (GPS) في هاتفك.'),
          _buildHelpItem('2️⃣', 'الرادار',
              'سيقوم التطبيق بالبحث تلقائياً عن المستخدمين الآخرين القريبين منك وعرضهم على الشاشة.'),
          _buildHelpItem('3️⃣', 'إرسال الاستغاثة',
              'عند وقوع خطر، اضغط على الزر الأحمر "إرسال استغاثة SOS" واكتب رسالتك.'),
          _buildHelpItem('4️⃣', 'شبكة الطوارئ (Mesh)',
              'حتى لو كنت بعيداً عن الشخص، سيقوم التطبيق بتمرير الرسالة من هاتف إلى هاتف حتى تصل إليه.'),
          _buildHelpItem('5️⃣', 'الخريطة',
              'اضغط على أيقونة الخريطة (🗺️) في الأعلى لرؤية موقعك الحالي ومواقع الاستغاثات.'),
          _buildHelpItem('6️⃣', 'بدون إنترنت',
              'التطبيق لا يحتاج إلى شبكة إنترنت أو أبراج اتصال ليعمل إطلاقاً.'),
          const SizedBox(height: 40),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.cyanAccent,
              padding: const EdgeInsets.symmetric(vertical: 15),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12)),
            ),
            onPressed: () {
              Navigator.pop(context);
              SharedPreferences.getInstance()
                  .then((prefs) => prefs.setBool('showInstructions', false));
            },
            child: const Text('فهمت، العودة للرادار',
                style: TextStyle(
                    color: Colors.black,
                    fontSize: 16,
                    fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }

  Widget _buildHelpItem(String number, String title, String description) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(number, style: const TextStyle(fontSize: 24)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title,
                    style: const TextStyle(
                        color: Colors.cyanAccent,
                        fontSize: 18,
                        fontWeight: FontWeight.bold)),
                const SizedBox(height: 5),
                Text(description,
                    style: const TextStyle(
                        color: Colors.white70, fontSize: 14, height: 1.5)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
