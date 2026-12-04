import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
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
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';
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
  late AnimationController _sweepController;
  late AnimationController _pulseController;
  late AnimationController _recordController;

  final List> _targets = >[];
  final Random _rng = Random();

  bool _isScanning = false;
  bool _isAdvertising = false;
  bool _isSosSending = false;
  bool _discoveryInProgress = false;
  bool _batterySaverMode = false;
  bool _isRecording = false;
  bool _showMapView = false;

  final LinkedHashSet<String> _processedMessageIds = LinkedHashSet<String>();
  final List<SosMessage> _messageLog = <SosMessage>[];
  final Map<String, Uint8List> _voiceCacheByMsgId = <String, Uint8List>{};
  final Set<String> _linkedEndpoints = <String>{};
  final Set<String> _connectingEndpoints = <String>{};
  final Map<String, LatLng> _sosLocations = <String, LatLng>{};
  Position? _myLastPosition;
  int _myBatteryLevel = 100;

  Timer? _discoveryTimer;
  Timer? _stopDiscoveryTimer;
  Timer? _activeSosIdResetTimer;
  Timer? _locationUpdateTimer;
  Timer? _batteryCheckTimer;

  final AudioRecorder _audioRecorder = AudioRecorder();
  final AudioPlayer _audioPlayer = AudioPlayer();
  final AudioPlayer _alarmPlayer = AudioPlayer();
  final Battery _battery = Battery();
  final MapController _mapController = MapController();

  String _userName = "مستخدم";
  String _deviceId = "";
  String _sharedKey = "Elnaseh_Key_1";
  int _maxTtl = 5;

  bool _sosDialogOpen = false;
  final Queue<SosMessage> _pendingSos = Queue<SosMessage>();

  String get _advertiseName {
    final cleanId =
        _deviceId.length > 6 ? _deviceId.substring(0, 6) : _deviceId;
    final prefix = "E_${cleanId}_";
    final remainingChars = max(0, 17 - prefix.runes.length);
    final safeUser = String.fromCharCodes(_userName.runes.take(remainingChars));
    return "$prefix$safeUser";
  }

  static const Map<String, int> _ttlOptions = <String, int>{
    'قريب جداً (3)': 3,
    'متوازن (5)': 5,
    'بعيد (10)': 10,
    'طوارئ قصوى (15)': 15,
  };

  final Strategy strategy = Strategy.P2P_CLUSTER;
  final String serviceId = "com.elnaseh.app";
  static const double _targetRadius = 135.0;
  static const int _maxTargets = 20;
  static const int _maxProcessedIds = 1000;
  static const int _maxLogSize = 200;
  static const int _maxVoiceDuration = 15;
  static const int _maxVoiceBytes = 100 * 1024;
  static const Duration _ackTimeout = Duration(seconds: 5);

  String? _activeSosId;
  final Set<String> _ackedNames = <String>{};
  int _activeSosTargetCount = 0;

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

    _recordController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: _maxVoiceDuration),
    )..addStatusListener((status) {
        if (status == AnimationStatus.completed && _isRecording) {
          _handleVoiceButtonRelease();
        }
      });

    _loadPrefs().then((_) {
      if (!mounted) return;
      _initNearby();
      _startLocationUpdates();
      _startBatteryMonitoring();
    });
  }

  String _generateSafeShortId() {
    final raw = CryptoHelper.generateRandomKey();
    if (raw.length >= 8) return raw.substring(0, 8);
    return raw.padRight(8, '0');
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();

    final userName = prefs.getString('userName') ?? "مستخدم";
    final maxTtl = prefs.getInt('maxTtl') ?? 5;
    final batterySaver = prefs.getBool('batterySaver') ?? false;
    final showInstructions = prefs.getBool('showInstructions') ?? true;

    var savedId = prefs.getString('deviceId');
    if (savedId == null || savedId.isEmpty) {
      savedId = _generateSafeShortId();
      await prefs.setString('deviceId', savedId);
    }

    var savedKey = prefs.getString('sharedKey');
    if (savedKey == null || savedKey.isEmpty) {
      savedKey = CryptoHelper.generateRandomKey();
      await prefs.setString('sharedKey', savedKey);
    }

    if (!mounted) return;
    setState(() {
      _userName = userName;
      _maxTtl = _ttlOptions.values.contains(maxTtl) ? maxTtl : 5;
      _batterySaverMode = batterySaver;
      _deviceId = savedId!;
      _sharedKey = savedKey!;
    });

    if (showInstructions) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        Navigator.push(
          context,
          MaterialPageRoute(builder: (_) => const HelpScreen()),
        );
      });
    }
  }

  void _startBatteryMonitoring() {
    _batteryCheckTimer?.cancel();
    _updateBatteryLevel();
    _batteryCheckTimer = Timer.periodic(const Duration(minutes: 2), (_) {
      _updateBatteryLevel();
    });
  }

  Future<void> _updateBatteryLevel() async {
    try {
      final level = await _battery.batteryLevel;
      if (mounted) setState(() => _myBatteryLevel = level);
    } catch (_) {}
  }

  void _startLocationUpdates() {
    _locationUpdateTimer?.cancel();
    final interval = _batterySaverMode
        ? const Duration(minutes: 5)
        : const Duration(seconds: 60);

    _locationUpdateTimer = Timer.periodic(interval, (_) async {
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
    _batteryCheckTimer?.cancel();
    _audioRecorder.dispose();
    _audioPlayer.dispose();
    _alarmPlayer.dispose();

    Future.microtask(() async {
      try {
        await Nearby().stopAdvertising();
      } catch (_) {}
      try {
        await Nearby().stopDiscovery();
      } catch (_) {}
      try {
        await Nearby().stopAllEndpoints();
      } catch (_) {}
    });

    _sweepController.dispose();
    _pulseController.dispose();
    _recordController.dispose();
    super.dispose();
  }

  Future<void> _initNearby() async {
    final statuses = await <Permission>[
      Permission.locationWhenInUse,
      Permission.bluetoothScan,
      Permission.bluetoothAdvertise,
      Permission.bluetoothConnect,
      Permission.nearbyWifiDevices,
      Permission.microphone,
    ].request();

    final locationGranted =
        statuses[Permission.locationWhenInUse]?.isGranted ?? false;
    final bluetoothGranted =
        (statuses[Permission.bluetoothScan]?.isGranted ?? false) &&
            (statuses[Permission.bluetoothConnect]?.isGranted ?? false);

    if (!locationGranted || !bluetoothGranted) {
      if (!mounted) return;
      final permanentlyDenied =
          (statuses[Permission.locationWhenInUse]?.isPermanentlyDenied ??
                  false) ||
              (statuses[Permission.bluetoothScan]?.isPermanentlyDenied ??
                  false) ||
              (statuses[Permission.bluetoothConnect]?.isPermanentlyDenied ??
                  false);

      _showSnack(
        permanentlyDenied
            ? 'تم رفض أذونات الموقع أو البلوتوث نهائياً؛ يرجى تفعيلها من الإعدادات'
            : 'يجب منح أذونات الموقع والبلوتوث',
        Colors.orange,
      );
      if (permanentlyDenied) {
        await openAppSettings();
      }
      return;
    }

    if (!(statuses[Permission.microphone]?.isGranted ?? false)) {
      if (mounted) {
        _showSnack(
          '⚠️ بدون إذن الميكروفون لن تعمل الرسائل الصوتية',
          Colors.orange,
          duration: const Duration(seconds: 5),
        );
      }
    }

    final serviceEnabled = await Geolocator.isLocationServiceEnabled();
    if (!serviceEnabled) {
      if (mounted) {
        _showSnack(
          '⚠️ يرجى تشغيل خدمة الموقع (GPS)!',
          Colors.red,
          duration: const Duration(seconds: 10),
        );
      }
      return;
    }

    _getCurrentLocation().then((pos) {
      if (pos != null && mounted) setState(() => _myLastPosition = pos);
    });

    await _startAdvertising();
    _startDiscoveryWithTimer();
  }

  void _registerPayloadCallbacks(String endpointId) async {
    try {
      await Nearby().acceptConnection(
        endpointId,
        onPayLoadRecieved: (epid, payload) {
          if (payload.type == PayloadType.BYTES && payload.bytes != null) {
            _onPayloadReceived(epid, payload.bytes!);
          }
        },
        onPayloadTransferUpdate: (_, __) {},
      );
    } catch (e) {
      _connectingEndpoints.remove(endpointId);
      debugPrint("⚠️ تعذر قبول الاتصال من $endpointId: $e");
    }
  }

  Future<void> _startAdvertising() async {
    if (_isAdvertising) return;
    try {
      await Nearby().startAdvertising(
        _advertiseName,
        strategy,
        onConnectionInitiated: (id, info) {
          _connectingEndpoints.add(id);
          _registerPayloadCallbacks(id);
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
      if (mounted) setState(() => _isAdvertising = false);
      Future.delayed(const Duration(seconds: 10), () {
        if (mounted && !_isAdvertising) _startAdvertising();
      });
    }
  }

  void _startDiscoveryWithTimer() {
    _discoveryTimer?.cancel();
    _startDiscovery();
    final interval = _batterySaverMode
        ? const Duration(minutes: 3)
        : const Duration(seconds: 35);

    _discoveryTimer = Timer.periodic(interval, (_) => _startDiscovery());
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

          final parsedName = name.contains('_') ? name.split('_').last : name;
          _ensureTargetEntry(
            id,
            name: parsedName.isNotEmpty ? parsedName : 'جهاز',
            color: _linkedEndpoints.contains(id)
                ? Colors.cyanAccent
                : Colors.amberAccent,
          );

          final jitterMs = 250 + _rng.nextInt(650);
          Future.delayed(Duration(milliseconds: jitterMs), () {
            if (mounted) _ensureConnected(id);
          });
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
        _targets.add(<String, dynamic>{
          'id': id,
          'name': name ?? 'جهاز',
          'angle': angle + _rng.nextDouble() * 0.15,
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

  Future<bool> _ensureConnected(String endpointId) async {
    if (_linkedEndpoints.contains(endpointId)) return true;
    if (_connectingEndpoints.contains(endpointId)) return false;

    _connectingEndpoints.add(endpointId);
    try {
      await Nearby().requestConnection(
        _userName,
        endpointId,
        onConnectionInitiated: (id, info) {
          _registerPayloadCallbacks(id);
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

      for (int i = 0; i < 6; i++) {
        if (_linkedEndpoints.contains(endpointId)) return true;
        if (!_connectingEndpoints.contains(endpointId)) return false;
        await Future.delayed(const Duration(milliseconds: 150));
      }
      return _linkedEndpoints.contains(endpointId);
    } catch (e) {
      _connectingEndpoints.remove(endpointId);
      debugPrint("❌ الاتصال بـ $endpointId فشل: $e");
      return false;
    }
  }

  Future<void> _syncMessagesWithPeer(String endpointId) async {
    try {
      final unsent = await DatabaseHelper.instance.getUnsentMessages(endpointId);
      for (final rawMsg in unsent.take(20)) {
        if (!_linkedEndpoints.contains(endpointId)) break;

        final msgId = rawMsg['id'] as String;
        final cachedVoice = _voiceCacheByMsgId[msgId];

        final encryptedPayload = _encodeSosPayload(
          rawMsg['content'] as String? ?? '',
          voiceBytes: cachedVoice,
        );

        final packet = MeshPacket(
          messageId: msgId,
          senderId: _deviceId,
          senderName: rawMsg['sender'] as String? ?? _userName,
          targetId: "ALL",
          ttl: (rawMsg['ttl'] as num?)?.toInt() ?? _maxTtl,
          type: rawMsg['type'] as String? ?? 'SOS',
          timestampMs: (rawMsg['timestampMs'] as num?)?.toInt() ??
              DateTime.now().millisecondsSinceEpoch,
          encryptedPayload: encryptedPayload,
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
          final connected = await _ensureConnected(endpointId);
          if (!connected) {
            await Future.delayed(Duration(milliseconds: 300 * attempt));
            continue;
          }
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

  String _encodeSosPayload(String content, {Uint8List? voiceBytes}) {
    final map = <String, dynamic>{
      'content': content,
      if (voiceBytes != null) 'voice': base64Encode(voiceBytes),
    };
    return CryptoHelper.encrypt(jsonEncode(map), _sharedKey);
  }

  ({String content, Uint8List? voiceBytes})? _decodeSosPayload(
      String encryptedPayload) {
    final plain = CryptoHelper.decrypt(encryptedPayload, _sharedKey);
    if (plain == null) return null;

    try {
      final decoded = jsonDecode(plain);
      if (decoded is Map<String, dynamic>) {
        final content = decoded['content'] as String? ?? '';
        Uint8List? voiceBytes;
        final v = decoded['voice'] as String?;
        if (v != null && v.isNotEmpty) {
          voiceBytes = base64Decode(v);
        }
        return (content: content, voiceBytes: voiceBytes);
      }
    } catch (_) {}

    return (content: plain, voiceBytes: null);
  }

  void _onPayloadReceived(String fromEndpointId, Uint8List bytes) {
    try {
      final rawStr = utf8.decode(bytes);
      final packet = MeshPacket.tryDecodePacket(rawStr);
      if (packet == null) return;
      if (packet.isExpired()) return;
      if (packet.messageId.isEmpty || packet.senderId.isEmpty) return;

      if (packet.type == 'ACK') {
        if (packet.targetId == _deviceId || packet.messageId == _activeSosId) {
          if (mounted) {
            setState(() => _ackedNames.add(packet.senderName));
          }
        }
        if (!_processedMessageIds.contains(packet.messageId) && packet.ttl > 1) {
          _trackProcessedMessage(packet.messageId);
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
            excludeEndpoint: fromEndpointId,
          );
        }
        return;
      }

      if (packet.senderId == _deviceId) return;
      if (_processedMessageIds.contains(packet.messageId)) return;
      _trackProcessedMessage(packet.messageId);

      final decodedPayload = _decodeSosPayload(packet.encryptedPayload);
      if (decodedPayload == null) return;

      if (decodedPayload.voiceBytes != null) {
        _voiceCacheByMsgId[packet.messageId] = decodedPayload.voiceBytes!;
      }

      if (packet.lat != null && packet.lng != null) {
        _sosLocations[packet.messageId] = LatLng(packet.lat!, packet.lng!);
      }

      final sosMsg = SosMessage(
        id: packet.messageId,
        sender: packet.senderName,
        ttl: packet.ttl,
        content: decodedPayload.content,
        timestampMs: packet.timestampMs,
        type: packet.type,
        lat: packet.lat,
        lng: packet.lng,
      );

      if (mounted) {
        setState(() {
          _messageLog.insert(0, sosMsg);
          if (_messageLog.length > _maxLogSize) {
            _messageLog.removeLast();
          }
        });
      }

      DatabaseHelper.instance.saveMessage(<String, dynamic>{
        'id': sosMsg.id,
        'sender': sosMsg.sender,
        'content': sosMsg.content,
        'ttl': sosMsg.ttl,
        'lat': sosMsg.lat,
        'lng': sosMsg.lng,
        'timestampMs': sosMsg.timestampMs,
        'type': sosMsg.type,
      });

      _sendAckForPacket(packet);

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
          excludeEndpoint: fromEndpointId,
        );
      }

      _enqueueSosAlert(sosMsg);
    } catch (e) {
      debugPrint("⚠️ خطأ عند معالجة الحزمة المستلمة: $e");
    }
  }

  Future<void> _sendAckForPacket(MeshPacket original) async {
    final ackPacket = MeshPacket(
      messageId: original.messageId,
      senderId: _deviceId,
      senderName: _userName,
      targetId: original.senderId,
      ttl: _maxTtl,
      type: 'ACK',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      encryptedPayload: CryptoHelper.encrypt('ACK', _sharedKey),
    );
    final data = Uint8List.fromList(utf8.encode(ackPacket.encodePacket()));
    final peers = _linkedEndpoints.toList();
    for (final ep in peers) {
      await _sendWithRetry(ep, data);
    }
  }

  void _relayPacket(MeshPacket packet, {String? excludeEndpoint}) {
    final data = Uint8List.fromList(utf8.encode(packet.encodePacket()));
    final peers = _linkedEndpoints.where((id) => id != excludeEndpoint).toList();
    for (final ep in peers) {
      _sendWithRetry(ep, data);
    }
  }

  void _enqueueSosAlert(SosMessage msg) {
    if (!mounted) return;
    HapticFeedback.heavyImpact();
    _pendingSos.add(msg);
    _showNextSosDialogIfIdle();
  }

  void _showNextSosDialogIfIdle() {
    if (_sosDialogOpen || _pendingSos.isEmpty || !mounted) return;
    _sosDialogOpen = true;
    final msg = _pendingSos.removeFirst();

    final distMeters = (msg.lat != null && msg.lng != null)
        ? _getDistance(msg.lat!, msg.lng!)
        : null;
    final voiceBytes = _voiceCacheByMsgId[msg.id];

    _alarmPlayer.play(AssetSource('war-alarm-sound-long.mp3')).catchError((_) {});

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1F2B),
        title: Row(
          children: [
            const Icon(Icons.warning_amber_rounded, color: Colors.redAccent),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'استغاثة من ${msg.sender}',
                style: const TextStyle(color: Colors.white, fontSize: 18),
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              msg.content,
              style: const TextStyle(color: Colors.white70, fontSize: 15),
            ),
            const SizedBox(height: 10),
            if (distMeters != null)
              Text(
                'المسافة التقريبية: ${distMeters < 1000 ? '${distMeters.toStringAsFixed(0)} م' : '${(distMeters / 1000).toStringAsFixed(2)} كم'}',
                style: const TextStyle(color: Colors.cyanAccent, fontSize: 13),
              ),
            if (voiceBytes != null) ...[
              const SizedBox(height: 12),
              ElevatedButton.icon(
                onPressed: () {
                  _alarmPlayer.stop().catchError((_) {});
                  _playVoice(voiceBytes);
                },
                icon: const Icon(Icons.play_arrow),
                label: const Text('تشغيل الرسالة الصوتية'),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.cyanAccent,
                  foregroundColor: Colors.black,
                ),
              ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => _alarmPlayer.stop().catchError((_) {}),
            child: const Text('إيقاف الإنذار',
                style: TextStyle(color: Colors.amberAccent)),
          ),
          if (msg.lat != null && msg.lng != null)
            TextButton.icon(
              onPressed: () {
                _alarmPlayer.stop().catchError((_) {});
                Navigator.pop(ctx);
                setState(() => _showMapView = true);
                _mapController.move(LatLng(msg.lat!, msg.lng!), 15);
              },
              icon: const Icon(Icons.map, color: Colors.cyanAccent),
              label: const Text(
                'عرض على الخريطة',
                style: TextStyle(color: Colors.cyanAccent),
              ),
            ),
          ElevatedButton(
            onPressed: () {
              _alarmPlayer.stop().catchError((_) {});
              Navigator.pop(ctx);
            },
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
            child: const Text('إغلاق', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    ).then((_) {
      _alarmPlayer.stop().catchError((_) {});
      _sosDialogOpen = false;
      if (mounted && _pendingSos.isNotEmpty) {
        _showNextSosDialogIfIdle();
      }
    });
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

  Future<void> _startVoiceRecording() async {
    if (_isRecording) return;
    try {
      if (await _audioRecorder.hasPermission()) {
        final dir = await getTemporaryDirectory();
        final path =
            '${dir.path}/sos_voice_${DateTime.now().millisecondsSinceEpoch}.m4a';

        await _audioRecorder.start(
          const RecordConfig(
            encoder: AudioEncoder.aacLc,
            bitRate: 32000,
            sampleRate: 22050,
          ),
          path: path,
        );

        if (!mounted) return;
        setState(() => _isRecording = true);
        _recordController.forward(from: 0);
        HapticFeedback.mediumImpact();
      } else {
        _showSnack('لا يوجد إذن للميكروفون', Colors.orange);
      }
    } catch (e) {
      debugPrint("فشل التسجيل: $e");
      if (mounted) setState(() => _isRecording = false);
      _showSnack('فشل بدء التسجيل: $e', Colors.red);
    }
  }

  Future<Uint8List?> _stopVoiceRecording() async {
    if (!_isRecording) return null;
    try {
      final path = await _audioRecorder.stop();
      if (mounted) setState(() => _isRecording = false);
      _recordController.stop();
      _recordController.reset();

      if (path != null) {
        final file = File(path);
        if (await file.exists()) {
          final bytes = await file.readAsBytes();
          await file.delete().catchError((_) => file);

          if (bytes.length > _maxVoiceBytes) {
            _showSnack('الرسالة الصوتية طويلة جداً', Colors.orange);
            return null;
          }
          return bytes;
        }
      }
      return null;
    } catch (e) {
      debugPrint("فشل إيقاف التسجيل: $e");
      if (mounted) setState(() => _isRecording = false);
      return null;
    }
  }

  Future<void> _handleVoiceButtonRelease() async {
    final bytes = await _stopVoiceRecording();
    if (bytes != null && bytes.isNotEmpty && mounted) {
      await _sendSosBroadcast(voiceData: bytes);
    }
  }

  Future<void> _playVoice(Uint8List bytes) async {
    try {
      final dir = await getTemporaryDirectory();
      final tempFile =
          File('${dir.path}/play_${DateTime.now().millisecondsSinceEpoch}.m4a');
      await tempFile.writeAsBytes(bytes);
      await _audioPlayer.play(DeviceFileSource(tempFile.path));
      _audioPlayer.onPlayerComplete.first.then(
        (_) => tempFile.delete().catchError((_) => tempFile),
      );
    } catch (e) {
      debugPrint("فشل تشغيل الصوت: $e");
    }
  }

  void _trackProcessedMessage(String messageId) {
    if (_processedMessageIds.length >= _maxProcessedIds) {
      _processedMessageIds.remove(_processedMessageIds.first);
    }
    _processedMessageIds.add(messageId);
  }

  Future<String?> _askForMessage({String? targetLabel}) async {
    final controller = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1F2B),
        title: Text(
          targetLabel != null
              ? 'إرسال استغاثة إلى $targetLabel'
              : 'إرسال استغاثة SOS',
          style: const TextStyle(color: Colors.white, fontSize: 18),
        ),
        content: TextField(
          controller: controller,
          maxLines: 3,
          autofocus: true,
          style: const TextStyle(color: Colors.white),
          decoration: const InputDecoration(
            hintText: 'اكتب وصف الحالة أو طلب المساعدة...',
            hintStyle: TextStyle(color: Colors.white38),
            enabledBorder: OutlineInputBorder(
              borderSide: BorderSide(color: Colors.white24),
            ),
            focusedBorder: OutlineInputBorder(
              borderSide: BorderSide(color: Colors.redAccent),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إلغاء', style: TextStyle(color: Colors.white54)),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
            onPressed: () => Navigator.pop(ctx, controller.text),
            child:
                const Text('إرسال الآن', style: TextStyle(color: Colors.white)),
          ),
        ],
      ),
    );
  }

  Future<void> _sendSosBroadcast({
    String? specificTargetId,
    String? targetName,
    Uint8List? voiceData,
  }) async {
    if (_isSosSending) return;

    if (specificTargetId == null && _targets.isEmpty) {
      _showSnack('لا توجد أجهزة قريبة حالياً', Colors.orange);
      return;
    }

    String customMessage = '';
    Uint8List? finalVoice = voiceData;

    if (finalVoice == null) {
      final msg = await _askForMessage(targetLabel: targetName);
      if (msg == null || msg.trim().isEmpty) return;
      customMessage = msg.trim();
    } else {
      customMessage = '🎙️ رسالة صوتية';
    }

    final targetsCopy = >[];
    for (final t in _targets) {
      if (specificTargetId == null || t['id'] == specificTargetId) {
        targetsCopy.add(t);
      }
    }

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
    final messageId = '${now}_${_rng.nextInt(9999)}';

    final encryptedPayload =
        _encodeSosPayload(customMessage, voiceBytes: finalVoice);

    final packet = MeshPacket(
      messageId: messageId,
      senderId: _deviceId,
      senderName: _userName,
      targetId: "ALL",
      ttl: _maxTtl,
      type: finalVoice != null ? 'VOICE_SOS' : 'SOS',
      timestampMs: now,
      encryptedPayload: encryptedPayload,
      lat: pos?.latitude,
      lng: pos?.longitude,
    );

    _trackProcessedMessage(messageId);
    _activeSosId = messageId;
    _activeSosIdResetTimer?.cancel();

    if (finalVoice != null) {
      _voiceCacheByMsgId[messageId] = finalVoice;
    }

    if (pos != null) {
      _sosLocations[messageId] = LatLng(pos.latitude, pos.longitude);
    }

    await DatabaseHelper.instance.saveMessage(<String, dynamic>{
      'id': packet.messageId,
      'sender': packet.senderName,
      'content': customMessage,
      'ttl': packet.ttl,
      'lat': packet.lat,
      'lng': packet.lng,
      'timestampMs': packet.timestampMs,
      'type': packet.type,
    });

    final data = Uint8List.fromList(utf8.encode(packet.encodePacket()));
    final sendFutures = <Future<bool>>[];
    for (final t in targetsCopy) {
      final epId = t['id'] as String;
      sendFutures.add(_sendWithRetry(epId, data));
    }
    await Future.wait(sendFutures);
    await Future.delayed(_ackTimeout);

    if (!mounted) return;
    setState(() => _isSosSending = false);

    final ackedCount = _ackedNames.length;
    final total = _activeSosTargetCount;
    final ackDetails =
        _ackedNames.isEmpty ? '' : ' (${_ackedNames.join('، ')})';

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

  void _showSnack(
    String message,
    Color color, {
    Duration duration = const Duration(seconds: 3),
  }) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(message, style: const TextStyle(color: Colors.white)),
          backgroundColor: color.withOpacity(0.92),
          duration: duration,
        ),
      );
  }

  Future<void> _openSettingsDialog() async {
    final nameCtrl = TextEditingController(text: _userName);
    int selectedTtl = _maxTtl;
    bool saver = _batterySaverMode;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocalState) => AlertDialog(
          backgroundColor: const Color(0xFF1A1F2B),
          title: const Text('إعدادات الرادار والطوارئ',
              style: TextStyle(color: Colors.white)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: nameCtrl,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    labelText: 'اسم المستخدم',
                    labelStyle: TextStyle(color: Colors.cyanAccent),
                  ),
                ),
                const SizedBox(height: 16),
                const Text('مدى انتشار الرسالة (TTL):',
                    style: TextStyle(color: Colors.white70)),
                DropdownButton<int>(
                  value: selectedTtl,
                  dropdownColor: const Color(0xFF1A1F2B),
                  isExpanded: true,
                  style: const TextStyle(color: Colors.white),
                  items: _ttlOptions.entries
                      .map((e) => DropdownMenuItem<int>(
                            value: e.value,
                            child: Text(e.key),
                          ))
                      .toList(),
                  onChanged: (v) {
                    if (v != null) setLocalState(() => selectedTtl = v);
                  },
                ),
                const SizedBox(height: 12),
                SwitchListTile(
                  value: saver,
                  activeColor: Colors.cyanAccent,
                  title: const Text('وضع توفير البطارية',
                      style: TextStyle(color: Colors.white)),
                  subtitle: const Text('تقليل وتيرة المسح وتحديث الموقع',
                      style: TextStyle(color: Colors.white54, fontSize: 12)),
                  onChanged: (v) => setLocalState(() => saver = v),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child:
                  const Text('إلغاء', style: TextStyle(color: Colors.white54)),
            ),
            ElevatedButton(
              style:
                  ElevatedButton.styleFrom(backgroundColor: Colors.cyanAccent),
              onPressed: () async {
                final newName = nameCtrl.text.trim().isEmpty
                    ? 'مستخدم'
                    : nameCtrl.text.trim();
                final prefs = await SharedPreferences.getInstance();
                await prefs.setString('userName', newName);
                await prefs.setInt('maxTtl', selectedTtl);
                await prefs.setBool('batterySaver', saver);

                if (!mounted) return;
                final saverChanged = saver != _batterySaverMode;
                setState(() {
                  _userName = newName;
                  _maxTtl = selectedTtl;
                  _batterySaverMode = saver;
                });

                if (saverChanged) {
                  _startDiscoveryWithTimer();
                  _startLocationUpdates();
                }

                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('حفظ', style: TextStyle(color: Colors.black)),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF0D1117),
        appBar: AppBar(
          backgroundColor: const Color(0xFF161B22),
          title: Row(
            children: [
              const Icon(Icons.radar, color: Colors.cyanAccent),
              const SizedBox(width: 8),
              const Text('الناصح - رادار الطوارئ',
                  style: TextStyle(color: Colors.white, fontSize: 17)),
              const Spacer(),
              Text('🔋 $_myBatteryLevel%',
                  style: const TextStyle(color: Colors.white70, fontSize: 13)),
            ],
          ),
          actions: [
            IconButton(
              tooltip: _showMapView ? 'عرض الرادار' : 'عرض الخريطة',
              icon: Icon(
                _showMapView ? Icons.radar : Icons.map,
                color: Colors.cyanAccent,
              ),
              onPressed: () => setState(() => _showMapView = !_showMapView),
            ),
            IconButton(
              tooltip: 'التعليمات',
              icon: const Icon(Icons.help_outline, color: Colors.white70),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const HelpScreen()),
              ),
            ),
            IconButton(
              tooltip: 'الإعدادات',
              icon: const Icon(Icons.settings, color: Colors.white70),
              onPressed: _openSettingsDialog,
            ),
          ],
        ),
        body: Column(
          children: [
            _buildStatusBar(),
            Expanded(
              child: _showMapView ? _buildMapView() : _buildRadarView(),
            ),
            if (_messageLog.isNotEmpty) _buildRecentLogStrip(),
            _buildBottomControls(),
          ],
        ),
      ),
    );
  }

  Widget _buildStatusBar() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      color: const Color(0xFF161B22).withOpacity(0.7),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            _isScanning ? '🔍 جاري المسح...' : '📡 في وضع الاستعداد',
            style: const TextStyle(color: Colors.cyanAccent, fontSize: 12),
          ),
          Text(
            'الأجهزة المتصلة: ${_linkedEndpoints.length} / ${_targets.length}',
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildRadarView() {
    return Center(
      child: SizedBox(
        width: 310,
        height: 310,
        child: Stack(
          alignment: Alignment.center,
          children: [
            AnimatedBuilder(
              animation: _sweepController,
              builder: (_, __) => CustomPaint(
                size: const Size(310, 310),
                painter: _RadarPainter(
                  sweepAngle: _sweepController.value * 2 * pi,
                  pulseScale: 0.85 + (_pulseController.value * 0.15),
                ),
              ),
            ),
            Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.cyanAccent.withOpacity(0.2),
                border: Border.all(color: Colors.cyanAccent, width: 2),
              ),
              child: const Icon(Icons.person_pin, color: Colors.cyanAccent),
            ),
            ..._targets.map((t) {
              final double angle = t['angle'] as double;
              final double radius = t['radius'] as double;
              final dx = cos(angle) * radius;
              final dy = sin(angle) * radius;
              final Color color = t['color'] as Color;
              final String name = t['name'] as String;
              final String id = t['id'] as String;

              return Transform.translate(
                offset: Offset(dx, dy),
                child: GestureDetector(
                  onTap: () => _sendSosBroadcast(
                    specificTargetId: id,
                    targetName: name,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(6),
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: color.withOpacity(0.25),
                          border: Border.all(color: color, width: 2),
                        ),
                        child: Icon(Icons.smartphone, color: color, size: 18),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        name,
                        style: const TextStyle(color: Colors.white, fontSize: 11),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
              );
            }),
          ],
        ),
      ),
    );
  }

  Widget _buildMapView() {
    final center = _myLastPosition != null
        ? LatLng(_myLastPosition!.latitude, _myLastPosition!.longitude)
        : (_sosLocations.values.isNotEmpty
            ? _sosLocations.values.first
            : const LatLng(35.6781, 10.0963));

    final markers = <Marker>[
      if (_myLastPosition != null)
        Marker(
          point: LatLng(_myLastPosition!.latitude, _myLastPosition!.longitude),
          width: 40,
          height: 40,
          child:
              const Icon(Icons.my_location, color: Colors.cyanAccent, size: 32),
        ),
      ..._sosLocations.entries.map(
        (e) => Marker(
          point: e.value,
          width: 40,
          height: 40,
          child:
              const Icon(Icons.location_on, color: Colors.redAccent, size: 36),
        ),
      ),
    ];

    return Stack(
      children: [
        FlutterMap(
          mapController: _mapController,
          options: MapOptions(
            initialCenter: center,
            initialZoom: 13,
          ),
          children: [
            TileLayer(
              urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
              userAgentPackageName: 'com.elnaseh.app',
            ),
            MarkerLayer(markers: markers),
          ],
        ),
        Positioned(
          bottom: 12,
          left: 12,
          child: FloatingActionButton.small(
            backgroundColor: const Color(0xFF1A1F2B),
            onPressed: () async {
              final uri = Uri.parse(
                  'https://www.openstreetmap.org/?mlat=${center.latitude}&mlon=${center.longitude}#map=15/${center.latitude}/${center.longitude}');
              if (await canLaunchUrl(uri)) {
                await launchUrl(uri, mode: LaunchMode.externalApplication);
              }
            },
            child: const Icon(Icons.open_in_new, color: Colors.cyanAccent),
          ),
        ),
      ],
    );
  }

  Widget _buildRecentLogStrip() {
    final latest = _messageLog.first;
    final voiceBytes = _voiceCacheByMsgId[latest.id];
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      decoration: BoxDecoration(
        color: Colors.redAccent.withOpacity(0.15),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.redAccent.withOpacity(0.4)),
      ),
      child: Row(
        children: [
          const Icon(Icons.sos, color: Colors.redAccent, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              '${latest.sender}: ${latest.content}',
              style: const TextStyle(color: Colors.white, fontSize: 13),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          if (voiceBytes != null)
            IconButton(
              icon: const Icon(Icons.volume_up, color: Colors.cyanAccent),
              onPressed: () => _playVoice(voiceBytes),
            ),
        ],
      ),
    );
  }

  Widget _buildBottomControls() {
    return Container(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 20),
      color: const Color(0xFF161B22),
      child: Row(
        children: [
          Expanded(
            child: ElevatedButton.icon(
              onPressed: _isSosSending ? null : () => _sendSosBroadcast(),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: _isSosSending
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.sos, color: Colors.white),
              label: Text(
                _isSosSending ? 'جاري الإرسال...' : 'إرسال استغاثة SOS',
                style: const TextStyle(
                  color: Colors.white,
                  fontWeight: FontWeight.bold,
                  fontSize: 15,
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          GestureDetector(
            onLongPressStart: (_) => _startVoiceRecording(),
            onLongPressEnd: (_) => _handleVoiceButtonRelease(),
            child: Container(
              width: 54,
              height: 54,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: _isRecording ? Colors.redAccent : Colors.cyanAccent,
              ),
              child: Icon(
                _isRecording ? Icons.mic : Icons.mic_none,
                color: _isRecording ? Colors.white : Colors.black,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _RadarPainter extends CustomPainter {
  final double sweepAngle;
  final double pulseScale;

  const _RadarPainter({
    required this.sweepAngle,
    required this.pulseScale,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxR = size.width / 2;

    final ringPaint = Paint()
      ..color = Colors.cyanAccent.withOpacity(0.18)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    for (final factor in <double>[0.33, 0.66, 1.0]) {
      canvas.drawCircle(center, maxR * factor * pulseScale, ringPaint);
    }

    final sweepPaint = Paint()
      ..shader = SweepGradient(
        center: Alignment.center,
        startAngle: 0,
        endAngle: pi / 2,
        colors: <Color>[
          Colors.cyanAccent.withOpacity(0.0),
          Colors.cyanAccent.withOpacity(0.32),
        ],
        transform: GradientRotation(sweepAngle),
      ).createShader(Rect.fromCircle(center: center, radius: maxR));

    canvas.drawCircle(center, maxR, sweepPaint);
  }

  @override
  bool shouldRepaint(covariant _RadarPainter oldDelegate) =>
      oldDelegate.sweepAngle != sweepAngle || oldDelegate.pulseScale != pulseScale;
}

class HelpScreen extends StatelessWidget {
  const HelpScreen({super.key});

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF0D1117),
        appBar: AppBar(
          backgroundColor: const Color(0xFF161B22),
          title: const Text('التعليمات', style: TextStyle(color: Colors.white)),
          iconTheme: const IconThemeData(color: Colors.white),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'كيفية استخدام تطبيق الناصح للطوارئ',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 30),
              _buildHelpItem(
                '1️⃣',
                'تشغيل الأجهزة',
                'تأكد من تشغيل البلوتوث وخدمة الموقع (GPS) في هاتفك.',
              ),
              _buildHelpItem(
                '2️⃣',
                'الرادار',
                'سيقوم التطبيق بالبحث تلقائياً عن المستخدمين الآخرين القريبين منك وعرضهم على الشاشة.',
              ),
              _buildHelpItem(
                '3️⃣',
                'إرسال الاستغاثة',
                'عند وقوع خطر، اضغط على الزر الأحمر "إرسال استغاثة SOS" واكتب رسالتك.',
              ),
              _buildHelpItem(
                '4️⃣',
                'شبكة الطوارئ (Mesh)',
                'حتى لو كنت بعيداً عن الشخص، سيقوم التطبيق بتمرير الرسالة من هاتف إلى هاتف حتى تصل إليه.',
              ),
              _buildHelpItem(
                '5️⃣',
                'الخريطة',
                'اضغط على أيقونة الخريطة (🗺️) في الأعلى لرؤية موقعك الحالي ومواقع الاستغاثات.',
              ),
              _buildHelpItem(
                '6️⃣',
                'الرسائل الصوتية',
                'إذا لم تستطع الكتابة، اضغط مطولاً على زر الميكروفون 🎙️ وسجل رسالة صوتية سريعة.',
              ),
              _buildHelpItem(
                '7️⃣',
                'بدون إنترنت',
                'التطبيق لا يحتاج إلى شبكة إنترنت أو أبراج اتصال ليعمل إطلاقاً.',
              ),
              const SizedBox(height: 40),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.cyanAccent,
                  padding: const EdgeInsets.symmetric(vertical: 15),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: () async {
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.setBool('showInstructions', false);
                  if (context.mounted) {
                    Navigator.pop(context);
                  }
                },
                child: const Text(
                  'فهمت، العودة للرادار',
                  style: TextStyle(
                    color: Colors.black,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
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
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.cyanAccent,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  description,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
