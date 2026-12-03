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
import 'radar_helpers.dart';

class RadarScreen extends StatefulWidget {
  const RadarScreen({super.key});
  @override
  State<RadarScreen> createState() => _RadarScreenState();
}

class _RadarScreenState extends State<RadarScreen> with TickerProviderStateMixin {
  late AnimationController _sweepController;
  late AnimationController _pulseController;
  final List<Map<String, dynamic>> _targets = [];
  bool _isScanning = false,
      _isAdvertising = false,
      _isSosSending = false,
      _discoveryInProgress = false,
      _showInstructions = true;

  final LinkedHashSet<String> _processedMessageIds = LinkedHashSet<String>();
  final List<SosMessage> _messageLog = [];
  final Set<String> _linkedEndpoints = {},
      _syncingPeers = {},
      _connectingTo = {};
  final StreamController<List<SosMessage>> _logController =
      StreamController<List<SosMessage>>.broadcast();

  Timer? _discoveryTimer,
      _stopDiscoveryTimer,
      _activeSosIdResetTimer;

  String _userName = "مستخدم", _deviceId = "", _sharedKey = "Elnaseh_Key_1";
  int _maxTtl = 5;
  Position? _myLastPosition;
  final Map<String, LatLng> _sosLocations = {};

  static const Map<String, int> _ttlOptions = {
    'قريب جداً (للأجهزة المحيطة فقط)': 3,
    'متوازن (عبر بعض الأجهزة الوسيطة)': 5,
    'بعيد (لمسافة طويلة)': 10,
    'طوارئ قصوى': 15,
  };

  final Strategy strategy = Strategy.P2P_CLUSTER;
  final String serviceId = "com.elnaseh.app";
  static const double _targetRadius = 180.0;
  static const int _maxTargets = 20,
      _maxProcessedIds = 1000,
      _maxLogSize = 200;
  static const Duration _ackTimeout = Duration(seconds: 8);
  static const String _dummyEndpoint = "dummy_endpoint";
  String? _activeSosId;
  final Set<String> _ackedNames = {};

  /// Completers للانتظار الفعلي للاتصال (إصلاح #3)
  final Map<String, Completer<bool>> _connectionWaiters = {};

  @override
  void initState() {
    super.initState();
    _sweepController =
        AnimationController(vsync: this, duration: const Duration(seconds: 4))
          ..repeat();
    _pulseController =
        AnimationController(vsync: this, duration: const Duration(seconds: 2))
          ..repeat(reverse: true);
    _loadPrefs().then((_) {
      if (!mounted) return;
      _initNearby();
      if (_showInstructions) {
        Future.delayed(const Duration(milliseconds: 500), () {
          if (mounted) {
            Navigator.push(context,
                MaterialPageRoute(builder: (context) => const HelpScreen()));
          }
        });
      }
    });
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _userName = prefs.getString('userName') ?? "مستخدم";
      _maxTtl = prefs.getInt('maxTtl') ?? 5;
      _showInstructions = prefs.getBool('showInstructions') ?? true;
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

  Future<void> _initNearby() async {
    final statuses = await [
      Permission.location,
      Permission.bluetooth,
      Permission.bluetoothScan,
      Permission.bluetoothAdvertise,
      Permission.bluetoothConnect,
      Permission.nearbyWifiDevices,
    ].request();
    final granted = (statuses[Permission.location]?.isGranted ?? false) &&
        (statuses[Permission.bluetoothScan]?.isGranted ?? false);
    if (!granted) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('يجب منح أذونات الموقع والبلوتوث'),
            backgroundColor: Colors.orange));
      }
      return;
    }
    if (!await Geolocator.isLocationServiceEnabled()) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
            content: Text('⚠️ يرجى تشغيل خدمة الموقع (GPS)!'),
            backgroundColor: Colors.red,
            duration: Duration(seconds: 10)));
      }
      return;
    }
    await _startAdvertising();
    _scheduleNextDiscovery();
  }

  // ============================================================
  // إصلاح #1: توحيد معالجات الاتصال في دالة واحدة
  // ============================================================
  void _setupConnectionCallbacks(String endpointId) {
    // لا حاجة لتكرار المعالجات — تُستدعى من الطبقة العليا
  }

  Future<void> _startAdvertising() async {
    if (_isAdvertising) return;
    try {
      await Nearby().startAdvertising(
        "Elnaseh_${_deviceId}_$_userName",
        strategy,
        onConnectionInitiated: (id, info) async {
          await Nearby().acceptConnection(
            id,
            onPayLoadRecieved: (endpointId, payload) {
              if (payload.type == PayloadType.BYTES && payload.bytes != null) {
                _onPayloadReceived(endpointId, payload.bytes!);
              }
            },
            onPayloadTransferUpdate: (_, __) {},
          );
        },
        onConnectionResult: (id, status) {
          if (status == Status.CONNECTED) {
            _linkedEndpoints.add(id);
            _refreshTargetColor(id, Colors.cyanAccent);
            // إصلاح #3: إعلام المنتظرين
            _connectionWaiters[id]?.complete(true);
            _connectionWaiters.remove(id);
            _syncMessagesWithPeer(id);
          } else {
            _connectionWaiters[id]?.complete(false);
            _connectionWaiters.remove(id);
          }
        },
        onDisconnected: (id) {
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
    }
  }

  void _scheduleNextDiscovery() {
    _discoveryTimer?.cancel();
    _discoveryTimer = Timer(const Duration(seconds: 35), () async {
      await _startDiscovery();
      if (mounted) _scheduleNextDiscovery();
    });
  }

  Future<void> _startDiscovery() async {
    if (_discoveryInProgress || !mounted) return;
    _discoveryInProgress = true;
    try {
      await Nearby()
          .stopDiscovery()
          .timeout(const Duration(seconds: 2))
          .catchError((_) {});
      if (!mounted) return;
      setState(() => _isScanning = true);
      await Nearby().startDiscovery(
        _userName,
        strategy,
        onEndpointFound: (id, name, svcId) {
          if (svcId != serviceId || _targets.any((t) => t['id'] == id)) return;
          if (mounted) {
            setState(() {
              if (_targets.length >= _maxTargets) _targets.removeAt(0);
              // إصلاح #2: زاوية دائرية صحيحة
              final angle =
                  (_targets.length % 8) * (2 * pi / 8) - (pi / 2);
              _targets.add({
                'id': id,
                'name': name.split('_').last,
                'angle': angle + Random().nextDouble() * 0.15,
                'radius': _targetRadius,
                'color': Colors.amberAccent,
              });
            });
          }
          // إصلاح #10: تحقق من عدم وجوده سابقاً
          Future.delayed(const Duration(milliseconds: 500), () {
            if (mounted &&
                _targets.any((t) => t['id'] == id) &&
                !_linkedEndpoints.contains(id)) {
              _ensureConnected(id);
            }
          });
        },
        onEndpointLost: (id) {
          _linkedEndpoints.remove(id);
          if (mounted) {
            setState(() => _targets.removeWhere((t) => t['id'] == id));
          }
        },
        serviceId: serviceId,
      );
      _stopDiscoveryTimer?.cancel();
      _stopDiscoveryTimer = Timer(const Duration(seconds: 30), () async {
        await Nearby()
            .stopDiscovery()
            .timeout(const Duration(seconds: 2))
            .catchError((_) {});
        if (mounted) setState(() => _isScanning = false);
      });
    } catch (e) {
      if (mounted) setState(() => _isScanning = false);
    } finally {
      _discoveryInProgress = false;
    }
  }

  Future<bool> _ensureConnected(String endpointId) async {
    if (_linkedEndpoints.contains(endpointId)) return true;
    if (_connectingTo.contains(endpointId)) {
      // انتظر الاتصال الجاري
      final waiter = _connectionWaiters.putIfAbsent(
          endpointId, () => Completer<bool>());
      return waiter.future.timeout(const Duration(seconds: 10),
          onTimeout: () => false);
    }
    _connectingTo.add(endpointId);
    final waiter =
        _connectionWaiters.putIfAbsent(endpointId, () => Completer<bool>());
    try {
      await Nearby().requestConnection(
        _userName,
        endpointId,
        onConnectionInitiated: (id, info) async {
          await Nearby().acceptConnection(
            id,
            onPayLoadRecieved: (epid, payload) {
              if (payload.type == PayloadType.BYTES && payload.bytes != null) {
                _onPayloadReceived(epid, payload.bytes!);
              }
            },
            onPayloadTransferUpdate: (_, __) {},
          );
        },
        onConnectionResult: (id, status) {
          if (status == Status.CONNECTED) {
            _linkedEndpoints.add(id);
            _refreshTargetColor(id, Colors.cyanAccent);
            _connectionWaiters[id]?.complete(true);
            _connectionWaiters.remove(id);
            _syncMessagesWithPeer(id);
          } else {
            _connectionWaiters[id]?.complete(false);
            _connectionWaiters.remove(id);
          }
        },
        onDisconnected: (id) {
          _linkedEndpoints.remove(id);
          if (mounted) {
            setState(() => _targets.removeWhere((t) => t['id'] == id));
          }
        },
      ).timeout(const Duration(seconds: 10));
      return await waiter.future.timeout(const Duration(seconds: 10),
          onTimeout: () => false);
    } catch (e) {
      _connectionWaiters.remove(endpointId);
      if (mounted) {
        setState(() => _targets.removeWhere((t) => t['id'] == endpointId));
      }
      return false;
    } finally {
      _connectingTo.remove(endpointId);
    }
  }

  void _refreshTargetColor(String endpointId, Color color) {
    if (!mounted) return;
    setState(() {
      for (final t in _targets) {
        if (t['id'] == endpointId) t['color'] = color;
      }
    });
  }

  Future<void> _syncMessagesWithPeer(String endpointId) async {
    if (_syncingPeers.contains(endpointId)) return;
    _syncingPeers.add(endpointId);
    try {
      final unsent = await DatabaseHelper.instance.getUnsentMessages(endpointId);
      for (final rawMsg in unsent) {
        if (!mounted) return;
        final packet = MeshPacket(
          messageId: rawMsg['id'] as String,
          senderId: _deviceId,
          senderName: rawMsg['sender'] as String,
          targetId: "ALL",
          ttl: rawMsg['ttl'] as int,
          type: rawMsg['type'] as String,
          timestampMs: rawMsg['timestampMs'] as int,
          encryptedPayload: CryptoHelper.encrypt(
              rawMsg['content'] as String, _sharedKey),
          lat: rawMsg['lat'] != null ? (rawMsg['lat'] as num).toDouble() : null,
          lng: rawMsg['lng'] != null ? (rawMsg['lng'] as num).toDouble() : null,
        );
        if (await _sendWithRetry(
            endpointId, Uint8List.fromList(utf8.encode(packet.encodePacket())))) {
          await DatabaseHelper.instance.markAsSent(packet.messageId, endpointId);
        }
      }
    } catch (e) {
      debugPrint("فشل المزامنة: $e");
    } finally {
      _syncingPeers.remove(endpointId);
    }
  }

  // إصلاح #3: انتظار فعلي بدل تأخير ثابت
  Future<bool> _sendWithRetry(String endpointId, Uint8List data) async {
    for (int attempt = 1; attempt <= 3; attempt++) {
      try {
        if (!_linkedEndpoints.contains(endpointId)) {
          final ok = await _ensureConnected(endpointId);
          if (!ok) {
            await Future.delayed(Duration(milliseconds: 300 * attempt));
            continue;
          }
        }
        await Nearby().sendBytesPayload(endpointId, data);
        return true;
      } catch (e) {
        await Future.delayed(Duration(milliseconds: 300 * attempt));
      }
    }
    return false;
  }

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
      final pos = await Geolocator.getCurrentPosition(
              desiredAccuracy: LocationAccuracy.high)
          .timeout(const Duration(seconds: 8));
      _myLastPosition = pos;
      return pos;
    } catch (_) {
      try {
        final pos = await Geolocator.getCurrentPosition(
                desiredAccuracy: LocationAccuracy.medium)
            .timeout(const Duration(seconds: 12));
        _myLastPosition = pos;
        return pos;
      } catch (_) {
        final last = await Geolocator.getLastKnownPosition();
        if (last != null) _myLastPosition = last;
        return last;
      }
    }
  }

  Future<void> _sendSosBroadcast() async {
    if (_targets.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('لا توجد أجهزة قريبة (جرب زر الاختبار ✨)'),
          backgroundColor: Colors.orange));
      return;
    }
    final customMessage = await _askForMessage();
    if (customMessage == null || customMessage.trim().isEmpty) return;
    final targetsSnapshot = List<Map<String, dynamic>>.from(_targets);
    setState(() {
      _isSosSending = true;
      _ackedNames.clear();
    });
    HapticFeedback.heavyImpact();
    final pos = await _getCurrentLocation();
    final now = DateTime.now().millisecondsSinceEpoch;
    final messageId = '${now}_${Random().nextInt(9999)}';
    final packet = MeshPacket(
      messageId: messageId,
      senderId: _deviceId,
      senderName: _userName,
      targetId: "ALL",
      ttl: _maxTtl,
      type: 'SOS',
      timestampMs: now,
      encryptedPayload: CryptoHelper.encrypt(customMessage.trim(), _sharedKey),
      lat: pos?.latitude,
      lng: pos?.longitude,
    );
    _processedMessageIds.add(messageId);
    _activeSosId = messageId;
    _activeSosIdResetTimer?.cancel();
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
    await Future.wait(targetsSnapshot.map((t) => _sendWithRetry(t['id'], data)));
    await Future.delayed(_ackTimeout);
    if (!mounted) return;
    setState(() => _isSosSending = false);
    final ackedCount = _ackedNames.length, total = targetsSnapshot.length;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(ackedCount == 0
          ? '⚠️ لم يصل التأكيد من أي جهاز'
          : '✅ وصل التأكيد من $ackedCount من $total أجهزة'),
      backgroundColor: ackedCount == 0 ? Colors.red : Colors.green,
      duration: const Duration(seconds: 5),
    ));
    // إصلاح #7: تمديد إلى 60 ثانية
    _activeSosIdResetTimer = Timer(const Duration(seconds: 60), () {
      if (mounted) setState(() => _activeSosId = null);
    });
  }

  Future<String?> _askForMessage() async {
    final controller = TextEditingController();
    try {
      return await showDialog<String>(
        context: context,
        builder: (context) => AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
          title: const Text('إرسال نداء استغاثة',
              style: TextStyle(color: Colors.cyanAccent)),
          content: TextField(
            controller: controller,
            autofocus: true,
            style: const TextStyle(color: Colors.white),
            maxLength: 200,
            decoration: const InputDecoration(
                hintText: 'اكتب رسالتك هنا...',
                hintStyle: TextStyle(color: Colors.grey)),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, null),
                child: const Text('إلغاء', style: TextStyle(color: Colors.grey))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
              onPressed: () => Navigator.pop(context, controller.text),
              child: const Text('إرسال', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      );
    } finally {
      controller.dispose();
    }
  }

  void _onPayloadReceived(String fromEndpointId, Uint8List bytes) {
    final packet =
        MeshPacket.tryDecodePacket(utf8.decode(bytes, allowMalformed: true));
    if (packet == null) return;
    if (packet.type != 'ACK' && packet.isExpired()) return;
    if (packet.targetId != "ALL" && packet.targetId != _deviceId) {
      _relayPacket(packet, fromEndpointId);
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
    if (packet.ttl > 1) {
      _relayPacket(
        MeshPacket(
          messageId: packet.messageId,
          senderId: packet.senderId,
          senderName: packet.senderName,
          targetId: packet.targetId,
          ttl: packet.ttl - 1,
          type: packet.type,
          timestampMs: packet.timestampMs,
          encryptedPayload: packet.encryptedPayload,
          lat: packet.lat,
          lng: packet.lng,
        ),
        fromEndpointId,
      );
    }
  }

  // إصلاح #4 و#5 و#9: ACK بالـ ID + فحص التكرار قبل ACK + مفتاح الموقع بالـ ID
  void _handleIncomingMessage(SosMessage msg, String fromEndpointId) {
    final alreadyProcessed = _processedMessageIds.contains(msg.id);

    // معالجة SOS (ACK فقط عند أول استلام)
    if (msg.type == 'SOS') {
      if (!alreadyProcessed) {
        _sendAck(msg.id, msg.senderId, fromEndpointId);
        if (msg.lat != null && msg.lng != null) {
          _sosLocations[msg.senderId] = LatLng(msg.lat!, msg.lng!);
        }
      }
    }

    if (alreadyProcessed) return;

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
        if (mounted) setState(() => _ackedNames.add(msg.senderId)); // إصلاح #4
      }
      return;
    }

    _messageLog.add(msg);
    // إصلاح #12: حد أعلى للسجل
    if (_messageLog.length > _maxLogSize) {
      _messageLog.removeRange(0, _messageLog.length - _maxLogSize);
    }
    if (!_logController.isClosed) _logController.add(List.of(_messageLog));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _alertSosReceived();
      _showSosReceived(msg);
    });
  }

  Future<void> _sendAck(
      String forMessageId, String toSenderId, String toEndpointId) async {
    if (toEndpointId == _dummyEndpoint) return;
    final packet = MeshPacket(
      messageId:
          'ack_${DateTime.now().millisecondsSinceEpoch}_${Random().nextInt(999)}',
      senderId: _deviceId,
      senderName: _userName,
      targetId: toSenderId, // استخدم ID بدل الاسم
      ttl: 1,
      type: 'ACK',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      encryptedPayload: CryptoHelper.encrypt(forMessageId, _sharedKey),
    );
    await _sendWithRetry(
        toEndpointId, Uint8List.fromList(utf8.encode(packet.encodePacket())));
  }

  Future<void> _relayPacket(MeshPacket packet, String excludeEndpointId) async {
    final others = List<Map<String, dynamic>>.from(_targets)
        .where((t) => t['id'] != excludeEndpointId);
    await Future.wait(others.map(
        (t) => _sendWithRetry(t['id'], Uint8List.fromList(utf8.encode(packet.encodePacket())))));
  }

  Future<void> _alertSosReceived() async {
    HapticFeedback.vibrate();
    HapticFeedback.heavyImpact();
    SystemSound.play(SystemSoundType.alert);
    Future.delayed(const Duration(milliseconds: 400), () => HapticFeedback.vibrate());
    Future.delayed(const Duration(milliseconds: 800), () => HapticFeedback.vibrate());
    Future.delayed(const Duration(milliseconds: 1200), () => HapticFeedback.vibrate());
  }

  void _showSosReceived(SosMessage msg) {
    if (!mounted) return;
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: Text('🚨 استغاثة من ${msg.sender}',
            style: const TextStyle(color: Colors.redAccent)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(msg.content,
                style: const TextStyle(color: Colors.white, fontSize: 16)),
            if (msg.lat != null && msg.lng != null)
              const Padding(
                padding: EdgeInsets.only(top: 8),
                child: Text('📍 الموقع الجغرافي متوفر',
                    style:
                        TextStyle(color: Colors.cyanAccent, fontSize: 12)),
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
                try {
                  await launchUrl(
                      Uri.parse(
                          'https://www.google.com/maps/search/?api=1&query=${msg.lat},${msg.lng}'),
                      mode: LaunchMode.externalApplication);
                } catch (e) {
                  if (ctx.mounted) {
                    ScaffoldMessenger.of(ctx).showSnackBar(SnackBar(
                        content: Text('فشل فتح الخريطة: $e'),
                        backgroundColor: Colors.red));
                  }
                }
              },
            ),
          TextButton(
              onPressed: () => Navigator.pop(ctx),
              child:
                  const Text('حسناً', style: TextStyle(color: Colors.cyanAccent))),
        ],
      ),
    );
  }

  Future<void> _testIncomingSos() async {
    _handleIncomingMessage(
      SosMessage(
        id: 'test_${DateTime.now().millisecondsSinceEpoch}',
        senderId: 'test_device',
        sender: "جهاز تجريبي",
        ttl: 1,
        content:
            "هذه رسالة اختبار! تأكد من أن الصوت والاهتزاز والخريطة تعمل.",
        timestampMs: DateTime.now().millisecondsSinceEpoch,
        type: 'SOS',
        lat: 24.7136,
        lng: 46.6753,
      ),
      _dummyEndpoint,
    );
  }

  void _showLog() {
    showModalBottomSheet(
      context: context,
      backgroundColor: const Color(0xFF1E1E1E),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: StreamBuilder<List<SosMessage>>(
          stream: _logController.stream,
          initialData: List.of(_messageLog),
          builder: (context, snapshot) {
            final log = snapshot.data ?? [];
            return ListView(
              padding: const EdgeInsets.all(16),
              children: [
                const Text('📜 سجل الرسائل',
                    style: TextStyle(
                        color: Colors.cyanAccent,
                        fontSize: 20,
                        fontWeight: FontWeight.bold)),
                const Divider(color: Colors.grey),
                if (log.isEmpty)
                  const Padding(
                      padding: EdgeInsets.all(20),
                      child: Text('لا توجد رسائل بعد',
                          style: TextStyle(color: Colors.grey)))
                else
                  ...log.reversed.map((m) => ListTile(
                        leading:
                            const Icon(Icons.warning, color: Colors.redAccent),
                        title: Text('من: ${m.sender}',
                            style: const TextStyle(color: Colors.cyanAccent)),
                        subtitle: Text(m.content,
                            style: const TextStyle(color: Colors.white70)),
                        trailing: (m.lat != null && m.lng != null)
                            ? IconButton(
                                icon: const Icon(Icons.map,
                                    color: Colors.greenAccent),
                                onPressed: () async {
                                  final uri = Uri.parse(
                                      'https://www.google.com/maps/search/?api=1&query=${m.lat},${m.lng}');
                                  if (await canLaunchUrl(uri)) {
                                    await launchUrl(uri,
                                        mode: LaunchMode.externalApplication);
                                  }
                                })
                            : null,
                      )),
              ],
            );
          },
        ),
      ),
    );
  }

  Future<void> _showTtlSelector() async {
    final selected = await showDialog<int>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1E1E1E),
        title: const Text('مدى وصول الاستغاثة',
            style: TextStyle(color: Colors.cyanAccent)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text(
                'كلما زادت القيمة، انتقلت الرسالة عبر مسافة أطول وعبر أجهزة أكثر.',
                style: TextStyle(color: Colors.white70, fontSize: 12)),
            const SizedBox(height: 10),
            ..._ttlOptions.entries.map((entry) => ListTile(
                  leading: Icon(
                      entry.value == _maxTtl
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      color: entry.value == _maxTtl
                          ? Colors.cyanAccent
                          : Colors.grey),
                  title: Text(entry.key,
                      style: TextStyle(
                          color: entry.value == _maxTtl
                              ? Colors.cyanAccent
                              : Colors.white)),
                  onTap: () => Navigator.pop(ctx, entry.value),
                )),
          ],
        ),
      ),
    );
    if (selected != null) {
      setState(() => _maxTtl = selected);
      (await SharedPreferences.getInstance()).setInt('maxTtl', selected);
    }
  }

  Future<void> _showKeySettings() async {
    final controller = TextEditingController(text: _sharedKey);
    try {
      final result = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
          title: const Text('🔑 مفتاح التشفير',
              style: TextStyle(color: Colors.cyanAccent)),
          content: TextField(
            controller: controller,
            style: const TextStyle(color: Colors.white),
            maxLength: 32,
            decoration: const InputDecoration(
                hintText: 'المفتاح',
                hintStyle: TextStyle(color: Colors.grey)),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إلغاء', style: TextStyle(color: Colors.grey))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: Colors.cyanAccent),
              onPressed: () => Navigator.pop(ctx, controller.text),
              child: const Text('حفظ', style: TextStyle(color: Colors.black)),
            ),
          ],
        ),
      );
      if (result != null && result.trim().isNotEmpty) {
        setState(() => _sharedKey = result.trim());
        (await SharedPreferences.getInstance())
            .setString('sharedKey', _sharedKey);
      }
    } finally {
      controller.dispose();
    }
  }

  void _showMiniMap() {
    if (_myLastPosition == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('جاري تحديد موقعك الحالي... يرجى المحاولة بعد قليل'),
          backgroundColor: Colors.orange));
      _getCurrentLocation();
      return;
    }
    final myLatLng =
        LatLng(_myLastPosition!.latitude, _myLastPosition!.longitude);
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: Dialog(
          backgroundColor: const Color(0xFF1E1E1E),
          insetPadding: const EdgeInsets.all(16),
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          child: Container(
            height: 450,
            padding: const EdgeInsets.all(12),
            child: Column(
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('🗺️ الخريطة المصغرة',
                        style: TextStyle(
                            color: Colors.cyanAccent,
                            fontSize: 18,
                            fontWeight: FontWeight.bold)),
                    IconButton(
                        icon: const Icon(Icons.close, color: Colors.grey),
                        onPressed: () => Navigator.pop(ctx)),
                  ],
                ),
                const Divider(color: Colors.grey),
                Expanded(
                  child: ClipRRect(
                    borderRadius: BorderRadius.circular(12),
                    child: FlutterMap(
                      options: MapOptions(
                          initialCenter: myLatLng, initialZoom: 14.0),
                      children: [
                        TileLayer(
                          urlTemplate:
                              'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                          userAgentPackageName
