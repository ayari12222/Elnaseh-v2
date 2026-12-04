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
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torch_light/torch_light.dart';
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

  final _targets = List.empty(growable: true);
  final _messageLog = List.empty(growable: true);
  final _sosLocations = {};
  final _senderLocations = {};
  final _voiceCache = {};
  final _linkedEndpoints = List.empty(growable: true);
  final _connectingEndpoints = List.empty(growable: true);
  final _connectQueue = Queue();
  final _failCooldownUntil = {};
  final _processedIds = LinkedHashSet();
  final _recentRelayPackets = {};
  final _ackedNames = List.empty(growable: true);
  final _pendingSos = Queue();

  final Random _rng = Random();
  final AudioPlayer _alarmPlayer = AudioPlayer();
  final AudioPlayer _voicePlayer = AudioPlayer();
  final Battery _battery = Battery();

  static const int _maxConcurrentConnects = 4;
  static const int _maxActiveLinks = 10;
  static const int _staleGraceMs = 60000;
  static const int _defaultLongRangeTtl = 10;
  static const int _archiveRetentionMs = 24 * 60 * 60 * 1000;

  bool _isScanning = false;
  bool _isAdvertising = false;
  bool _isSosSending = false;
  bool _discoveryBusy = false;
  bool _fetchingLocation = false;
  bool _dialogOpen = false;
  bool _batterySaver = false;
  bool _isPlayingVoice = false;
  bool _torchOn = false;

  int _batteryLevel = 100;
  int _activeConnectWorkers = 0;
  int _healthTicks = 0;
  int _torchBlinkCycles = 0;
  int _lastDiscoveryRefreshMs = 0;
  Position? _myPosition;

  String? _trackedSenderName;
  LatLng? _trackedTargetPoint;
  double? _lastTrackedDistanceMeters;
  String _movementTrendText = 'بانتظار الحركة';

  Timer? _healthTimer;
  Timer? _resetSosTimer;
  Timer? _batteryTimer;
  Timer? _sendSoundStopTimer;
  Timer? _alarmRepeatTimer;
  Timer? _torchTimer;
  StreamSubscription<Position>? _livePositionSub;

  String _userName = '';
  String _deviceId = '';
  String _sharedKey = 'Elnaseh_Key_1';
  int _maxTtl = _defaultLongRangeTtl;
  String? _activeSosId;
  int _activeSosCount = 0;

  final Strategy strategy = Strategy.P2P_CLUSTER;
  final String serviceId = 'com.elnaseh.app';

  String get _effectiveName =>
      _userName.trim().isEmpty ? 'مستخدم' : _userName.trim();

  String get _advertiseName {
    final shortId =
        _deviceId.length > 6 ? _deviceId.substring(0, 6) : _deviceId;
    final prefix = 'E_${shortId}_';
    final left = max(0, 17 - prefix.runes.length);
    final safeName = String.fromCharCodes(_effectiveName.runes.take(left));
    return '$prefix$safeName';
  }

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

    _voicePlayer.onPlayerComplete.listen((_) {
      if (mounted) setState(() => _isPlayingVoice = false);
    });

    _initializeApp();
  }

  Future<void> _initializeApp() async {
    await _loadSettings();
    _pruneExpiredArchiveMessages();
    if (!mounted) return;
    _startBatteryWatch();
    unawaited(_startSystem());
  }

  bool _isOlderThan24Hours(int timestampMs) {
    final now = DateTime.now().millisecondsSinceEpoch;
    return (now - timestampMs) > _archiveRetentionMs;
  }

  void _pruneExpiredArchiveMessages() {
    final cutoffMs = DateTime.now().millisecondsSinceEpoch - _archiveRetentionMs;
    if (mounted) {
      setState(() {
        _messageLog.removeWhere((rawMsg) {
          final m = rawMsg as SosMessage;
          return _isOlderThan24Hours(m.timestampMs);
        });
      });
    }
    try {
      (DatabaseHelper.instance as dynamic).deleteMessagesOlderThan(cutoffMs);
    } catch (_) {}
  }

  Future<void> _loadSettings() async {
    final prefs = await SharedPreferences.getInstance();
    var id = prefs.getString('deviceId');
    if (id == null || id.isEmpty) {
      final raw = CryptoHelper.generateRandomKey();
      id = raw.length >= 8 ? raw.substring(0, 8) : raw.padRight(8, '0');
      await prefs.setString('deviceId', id);
    }

    var key = prefs.getString('sharedKey');
    if (key == null || key.isEmpty) {
      key = CryptoHelper.generateRandomKey();
      await prefs.setString('sharedKey', key);
    }

    final savedTtl = prefs.getInt('maxTtl');
    final effectiveTtl =
        (savedTtl == null || savedTtl < _defaultLongRangeTtl)
            ? _defaultLongRangeTtl
            : savedTtl;

    if (!mounted) return;
    setState(() {
      _userName = (prefs.getString('userName') ?? '').trim();
      _maxTtl = effectiveTtl;
      _batterySaver = prefs.getBool('batterySaver') ?? false;
      _deviceId = id!;
      _sharedKey = key!;
    });
  }

  void _startBatteryWatch() {
    _batteryTimer?.cancel();
    unawaited(_refreshBattery());
    _batteryTimer = Timer.periodic(
      const Duration(minutes: 2),
      (_) => unawaited(_refreshBattery()),
    );
  }

  Future<void> _refreshBattery() async {
    try {
      final lvl = await _battery.batteryLevel;
      if (mounted) setState(() => _batteryLevel = lvl);
    } catch (_) {}
  }

  String _formatTime(int timestampMs) {
    final dt = DateTime.fromMillisecondsSinceEpoch(timestampMs);
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  String _formatMeters(double meters) {
    if (meters < 1000) {
      return '${meters.toStringAsFixed(0)} م';
    }
    return '${(meters / 1000).toStringAsFixed(2)} كم';
  }

  String _bearingToArabicDirection(double bearingDeg) {
    final normalized = (bearingDeg + 360) % 360;
    if (normalized >= 337.5 || normalized < 22.5) return 'شمال';
    if (normalized >= 22.5 && normalized < 67.5) return 'شمال شرق';
    if (normalized >= 67.5 && normalized < 112.5) return 'شرق';
    if (normalized >= 112.5 && normalized < 157.5) return 'جنوب شرق';
    if (normalized >= 157.5 && normalized < 202.5) return 'جنوب';
    if (normalized >= 202.5 && normalized < 247.5) return 'جنوب غرب';
    if (normalized >= 247.5 && normalized < 292.5) return 'غرب';
    return 'شمال غرب';
  }

  void _updateTrackingMetrics(Position newPos) {
    if (_trackedTargetPoint == null) return;
    final currentDist = Geolocator.distanceBetween(
      newPos.latitude,
      newPos.longitude,
      _trackedTargetPoint!.latitude,
      _trackedTargetPoint!.longitude,
    );

    String trend = _movementTrendText;
    if (_lastTrackedDistanceMeters != null) {
      final diff = _lastTrackedDistanceMeters! - currentDist;
      if (diff > 3.0) {
        trend = 'تقترب نحوه (-${_formatMeters(diff)})';
      } else if (diff < -3.0) {
        trend = 'تبتعد عنه (+${_formatMeters(diff.abs())})';
      } else {
        trend = 'ثابت حاليًا';
      }
    }

    _lastTrackedDistanceMeters = currentDist;
    _movementTrendText = trend;
  }

  void _startLiveTrackingForSos({
    required String senderName,
    required LatLng targetPoint,
  }) {
    _trackedSenderName = senderName;
    _trackedTargetPoint = targetPoint;
    if (_myPosition != null) {
      _lastTrackedDistanceMeters = Geolocator.distanceBetween(
        _myPosition!.latitude,
        _myPosition!.longitude,
        targetPoint.latitude,
        targetPoint.longitude,
      );
    } else {
      _lastTrackedDistanceMeters = null;
    }
    _movementTrendText = 'جاري تتبّع المسافة والاتجاه...';

    _livePositionSub?.cancel();
    try {
      _livePositionSub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 3,
        ),
      ).listen((pos) {
        if (!mounted) return;
        _updateTrackingMetrics(pos);
        setState(() => _myPosition = pos);
      });
    } catch (_) {}
  }

  void _stopLiveTracking() {
    _livePositionSub?.cancel();
    _livePositionSub = null;
    if (!mounted) return;
    setState(() {
      _trackedSenderName = null;
      _trackedTargetPoint = null;
      _lastTrackedDistanceMeters = null;
      _movementTrendText = 'بانتظار الحركة';
    });
  }

  String _describeDistance(double? lat, double? lng, {bool isElnaseh = true}) {
    if (lat == null || lng == null) {
      return isElnaseh ? 'بدون موقع GPS' : 'جهاز بلوتوث';
    }
    if (_myPosition == null) {
      if (!_fetchingLocation) {
        unawaited(_fetchLocation());
      }
      return 'جاري تحديد موقعك...';
    }
    final meters = Geolocator.distanceBetween(
      _myPosition!.latitude,
      _myPosition!.longitude,
      lat,
      lng,
    );
    return _formatMeters(meters);
  }

  int _estimateHops(int packetTtl) {
    final base = max(_maxTtl, packetTtl);
    return max(1, base - packetTtl + 1);
  }

  bool _isPacketTooOld(MeshPacket packet) {
    final ageMs =
        DateTime.now().millisecondsSinceEpoch - packet.timestampMs;
    return ageMs > 15 * 60 * 1000;
  }

  Future<void> _setTorchSafe(bool enable) async {
    try {
      if (enable) {
        await TorchLight.enableTorch();
        _torchOn = true;
      } else {
        await TorchLight.disableTorch();
        _torchOn = false;
      }
    } catch (_) {
      _torchOn = false;
    }
  }

  void _startRemoteAttentionTorch() {
    _torchTimer?.cancel();
    _torchBlinkCycles = 0;

    _torchTimer = Timer.periodic(const Duration(milliseconds: 600),
        (timer) async {
      if (!mounted || !_dialogOpen || _torchBlinkCycles >= 40) {
        timer.cancel();
        await _setTorchSafe(false);
        return;
      }
      _torchBlinkCycles++;
      await _setTorchSafe(!_torchOn);
    });
  }

  Future<void> _playSendAlertSound({bool hasVoice = false}) async {
    _sendSoundStopTimer?.cancel();
    try {
      await _voicePlayer.stop().catchError((_) {});
      if (mounted) setState(() => _isPlayingVoice = false);
      await _alarmPlayer.stop().catchError((_) {});
      await _alarmPlayer.setVolume(1.0).catchError((_) {});
      await _alarmPlayer.play(AssetSource('war-alarm-sound-long.mp3'));
      final duration = Duration(seconds: hasVoice ? 4 : 2);
      _sendSoundStopTimer = Timer(duration, () async {
        await _alarmPlayer.stop().catchError((_) {});
      });
    } catch (_) {}
  }

  Future<void> _playReceiveAlertSound({bool hasVoice = false}) async {
    _sendSoundStopTimer?.cancel();
    _alarmRepeatTimer?.cancel();
    _startRemoteAttentionTorch();

    Future<void> triggerOnce() async {
      if (!mounted || !_dialogOpen) return;
      try {
        HapticFeedback.heavyImpact();
        await _voicePlayer.stop().catchError((_) {});
        if (mounted) setState(() => _isPlayingVoice = false);
        await _alarmPlayer.stop().catchError((_) {});
        await _alarmPlayer.setVolume(1.0).catchError((_) {});
        await _alarmPlayer.play(AssetSource('war-alarm-sound-long.mp3'));
        if (hasVoice) {
          _sendSoundStopTimer?.cancel();
          _sendSoundStopTimer = Timer(const Duration(seconds: 2), () async {
            await _alarmPlayer.stop().catchError((_) {});
          });
        }
      } catch (_) {}
    }

    await triggerOnce();

    _alarmRepeatTimer = Timer.periodic(const Duration(seconds: 5), (_) async {
      if (!mounted || !_dialogOpen) {
        _alarmRepeatTimer?.cancel();
        return;
      }
      await triggerOnce();
    });
  }

  Future<void> _stopAllSounds() async {
    _sendSoundStopTimer?.cancel();
    _alarmRepeatTimer?.cancel();
    _torchTimer?.cancel();
    await _setTorchSafe(false);
    await _alarmPlayer.stop().catchError((_) {});
    await _voicePlayer.stop().catchError((_) {});
    if (mounted) setState(() => _isPlayingVoice = false);
  }

  Future<void> _openMapScreen({
    LatLng? focusPoint,
    String? senderName,
  }) async {
    if (!mounted) return;
    if (_myPosition == null && !_fetchingLocation) {
      unawaited(_fetchLocation());
    }

    final targetPt = focusPoint ?? _trackedTargetPoint;
    final nameLabel = senderName ?? _trackedSenderName ?? 'الهدف';

    final mapTargets = List.empty(growable: true);
    for (final rawT in _targets) {
      final t = rawT as Map;
      if (t['lat'] != null && t['lng'] != null) {
        mapTargets.add({
          'name': (t['name'] ?? 'جهاز').toString(),
          'lat': t['lat'] as double,
          'lng': t['lng'] as double,
          'color': (t['color'] as Color?) ?? Colors.amberAccent,
        });
      }
    }

    final sosPts = List.empty(growable: true);
    for (final v in _sosLocations.values) {
      if (v is LatLng) sosPts.add(v);
    }

    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => MapTrackingScreen(
          myPosition: _myPosition,
          targetPoint: targetPt,
          targetName: nameLabel,
          movementTrendText: _movementTrendText,
          targetsWithLocation: mapTargets,
          sosLocations: sosPts,
        ),
      ),
    );
  }

  void _openMessageArchive() {
    _pruneExpiredArchiveMessages();
    final validMessages = _messageLog
        .where((rawMsg) => !_isOlderThan24Hours((rawMsg as SosMessage).timestampMs))
        .toList();

    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: const Color(0xFF1A1F2B),
          title: Row(
            children: [
              const Icon(Icons.history, color: Colors.cyanAccent, size: 22),
              const SizedBox(width: 8),
              const Expanded(
                child: Text(
                  'أرشيف الرسائل (24 ساعة)',
                  style: TextStyle(color: Colors.white, fontSize: 16),
                ),
              ),
              Text(
                '${validMessages.length}',
                style: const TextStyle(color: Colors.cyanAccent, fontSize: 14),
              ),
            ],
          ),
          content: SizedBox(
            width: double.maxFinite,
            height: 360,
            child: validMessages.isEmpty
                ? const Center(
                    child: Text(
                      'لا توجد رسائل مرسلة أو مستقبلة خلال آخر 24 ساعة',
                      textAlign: TextAlign.center,
                      style: TextStyle(color: Colors.white54, fontSize: 13),
                    ),
                  )
                : ListView.separated(
                    itemCount: validMessages.length,
                    separatorBuilder: (_, __) =>
                        const Divider(color: Colors.white12, height: 10),
                    itemBuilder: (_, idx) {
                      final m = validMessages[idx] as SosMessage;
                      final isSentByMe = m.sender.startsWith('أنا');
                      final timeStr = _formatTime(m.timestampMs);
                      final distStr =
                          _describeDistance(m.lat, m.lng, isElnaseh: true);
                      final hasVoice = _voiceCache[m.id] != null;

                      return Container(
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: isSentByMe
                              ? Colors.cyanAccent.withValues(alpha: 0.08)
                              : Colors.redAccent.withValues(alpha: 0.10),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isSentByMe
                                ? Colors.cyanAccent.withValues(alpha: 0.25)
                                : Colors.redAccent.withValues(alpha: 0.25),
                          ),
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Icon(
                                  isSentByMe ? Icons.outbox : Icons.move_to_inbox,
                                  size: 16,
                                  color: isSentByMe
                                      ? Colors.cyanAccent
                                      : Colors.redAccent,
                                ),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    m.sender,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                Text(
                                  timeStr,
                                  style: const TextStyle(
                                    color: Colors.white54,
                                    fontSize: 11,
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 6),
                            Text(
                              m.content,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 13,
                              ),
                            ),
                            if (hasVoice) ...[
                              const SizedBox(height: 8),
                              TextButton.icon(
                                style: TextButton.styleFrom(
                                  padding: EdgeInsets.zero,
                                  minimumSize: const Size(0, 28),
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                ),
                                onPressed: () =>
                                    unawaited(_playOrStopVoice(m.id)),
                                icon: const Icon(
                                  Icons.volume_up,
                                  color: Colors.cyanAccent,
                                  size: 16,
                                ),
                                label: const Text(
                                  'تشغيل / إيقاف الصوت',
                                  style: TextStyle(
                                    color: Colors.cyanAccent,
                                    fontSize: 11,
                                  ),
                                ),
                              ),
                            ],
                            const SizedBox(height: 6),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              children: [
                                Text(
                                  '📏 $distStr',
                                  style: const TextStyle(
                                    color: Colors.cyanAccent,
                                    fontSize: 11,
                                  ),
                                ),
                                if (m.lat != null && m.lng != null)
                                  InkWell(
                                    onTap: () async {
                                      final pt = LatLng(m.lat!, m.lng!);
                                      _startLiveTrackingForSos(
                                        senderName: m.sender,
                                        targetPoint: pt,
                                      );
                                      if (ctx.mounted) Navigator.pop(ctx);
                                      await _openMapScreen(
                                        focusPoint: pt,
                                        senderName: m.sender,
                                      );
                                    },
                                    child: const Text(
                                      'فتح الخريطة',
                                      style: TextStyle(
                                        color: Colors.amberAccent,
                                        fontSize: 11,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                                  ),
                              ],
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إغلاق',
                  style: TextStyle(color: Colors.cyanAccent)),
            ),
          ],
        ),
      ),
    );
  }

  String _packPayload(String text, {Uint8List? voiceBytes}) {
    final obj = {
      'text': text,
      if (voiceBytes != null) 'voice': base64Encode(voiceBytes),
    };
    return CryptoHelper.encrypt(jsonEncode(obj), _sharedKey);
  }

  ({String text, Uint8List? voiceBytes})? _unpackPayload(String encrypted) {
    final plain = CryptoHelper.decrypt(encrypted, _sharedKey);
    if (plain == null) return null;
    try {
      final decoded = jsonDecode(plain);
      if (decoded is Map) {
        final text = (decoded['text'] ?? '').toString();
        Uint8List? voice;
        final rawVoice = decoded['voice'];
        if (rawVoice is String && rawVoice.isNotEmpty) {
          voice = base64Decode(rawVoice);
        }
        return (text: text, voiceBytes: voice);
      }
    } catch (_) {}
    return (text: plain, voiceBytes: null);
  }

  Future<void> _playOrStopVoice(String msgId) async {
    if (_isPlayingVoice) {
      await _voicePlayer.stop().catchError((_) {});
      if (mounted) setState(() => _isPlayingVoice = false);
      return;
    }

    final bytes = _voiceCache[msgId] as Uint8List?;
    if (bytes == null || bytes.isEmpty) {
      _showToast('لا يوجد مقطع صوتي لهذه الرسالة', Colors.orange);
      return;
    }

    try {
      _sendSoundStopTimer?.cancel();
      _alarmRepeatTimer?.cancel();
      await _alarmPlayer.stop().catchError((_) {});
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/sos_voice_$msgId.m4a');
      await file.writeAsBytes(bytes, flush: true);
      if (mounted) setState(() => _isPlayingVoice = true);
      await _voicePlayer.play(DeviceFileSource(file.path));
    } catch (_) {
      if (mounted) setState(() => _isPlayingVoice = false);
      _showToast('تعذر تشغيل المقطع الصوتي', Colors.red);
    }
  }

  @override
  void dispose() {
    _healthTimer?.cancel();
    _resetSosTimer?.cancel();
    _batteryTimer?.cancel();
    _sendSoundStopTimer?.cancel();
    _alarmRepeatTimer?.cancel();
    _torchTimer?.cancel();
    _livePositionSub?.cancel();
    _setTorchSafe(false);
    _alarmPlayer.dispose();
    _voicePlayer.dispose();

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
    super.dispose();
  }

  Future<void> _startSystem() async {
    // 1. أولوية مطلقة لتشغيل الإعلان والمسح فورًا
    final locStatus = await Permission.locationWhenInUse.status;
    final scanStatus = await Permission.bluetoothScan.status;
    final connStatus = await Permission.bluetoothConnect.status;

    final hasBasicPerms = locStatus.isGranted &&
        scanStatus.isGranted &&
        connStatus.isGranted;

    if (hasBasicPerms) {
      await Future.wait([
        _ensureAdvertising(forceRestart: false),
        _ensureDiscovery(forceRestart: false),
      ]);
    } else {
      final perms = await [
        Permission.locationWhenInUse,
        Permission.bluetoothScan,
        Permission.bluetoothAdvertise,
        Permission.bluetoothConnect,
        Permission.nearbyWifiDevices,
      ].request();

      final locOk = perms[Permission.locationWhenInUse]?.isGranted ?? false;
      final btOk = (perms[Permission.bluetoothScan]?.isGranted ?? false) &&
          (perms[Permission.bluetoothConnect]?.isGranted ?? false);

      if (!locOk || !btOk) {
        _showToast('يرجى تفعيل أذونات الموقع والبلوتوث', Colors.orange);
        return;
      }

      await Future.wait([
        _ensureAdvertising(forceRestart: false),
        _ensureDiscovery(forceRestart: false),
      ]);
    }

    // 2. المراقب الدوري وتحديد الموقع في الخلفية بعد بدء الاكتشاف
    _startHealthMonitor();
    unawaited(_fetchLocation());
  }

  Future<void> _manualRefreshRadar() async {
    _failCooldownUntil.clear();
    _pruneExpiredArchiveMessages();

    await Future.wait([
      _ensureAdvertising(forceRestart: !_isAdvertising),
      _ensureDiscovery(forceRestart: true),
    ]);

    for (final rawT in List.of(_targets)) {
      final t = rawT as Map;
      final id = t['id'] as String;
      if (!_linkedEndpoints.contains(id)) {
        _enqueueConnect(id, highPriority: t['isElnaseh'] == true);
      }
    }
    _pumpConnectQueue();
    _forwardRecentRelaysToNewLinks();
    unawaited(_fetchLocation());
    unawaited(_broadcastSilentLocationPing());
  }

  Future<Position?> _fetchLocation() async {
    if (_fetchingLocation) return _myPosition;
    _fetchingLocation = true;
    try {
      try {
        if (!await Geolocator.isLocationServiceEnabled()) {
          return _myPosition;
        }
      } catch (_) {}

      final last = await Geolocator.getLastKnownPosition();
      if (last != null && mounted && _myPosition == null) {
        _updateTrackingMetrics(last);
        setState(() => _myPosition = last);
      }

      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.medium,
        timeLimit: const Duration(seconds: 3),
      );
      if (mounted) {
        _updateTrackingMetrics(pos);
        setState(() => _myPosition = pos);
      }
      return pos;
    } catch (_) {
      return _myPosition;
    } finally {
      _fetchingLocation = false;
    }
  }

  Future<void> _broadcastSilentLocationPing() async {
    if (_linkedEndpoints.isEmpty) return;
    final pos = _myPosition;
    if (pos == null) return;

    final now = DateTime.now().millisecondsSinceEpoch;
    final ping = MeshPacket(
      messageId: 'loc_${_deviceId}_$now',
      senderId: _deviceId,
      senderName: _effectiveName,
      targetId: 'ALL',
      ttl: 3,
      type: 'LOC',
      timestampMs: now,
      encryptedPayload: CryptoHelper.encrypt('LOC', _sharedKey),
      lat: pos.latitude,
      lng: pos.longitude,
    );
    final bytes = Uint8List.fromList(utf8.encode(ping.encodePacket()));
    for (final ep in List.of(_linkedEndpoints)) {
      unawaited(_sendBytes(ep as String, bytes));
    }
  }

  Future<void> _ensureAdvertising({bool forceRestart = false}) async {
    if (_isAdvertising && !forceRestart) return;
    try {
      if (forceRestart) {
        await Nearby().stopAdvertising().catchError((_) {});
        _isAdvertising = false;
      }
      await Nearby().startAdvertising(
        _advertiseName,
        strategy,
        onConnectionInitiated: _onConnectInit,
        onConnectionResult: _onConnectResult,
        onDisconnected: _onDisconnect,
        serviceId: serviceId,
      );
      if (mounted) setState(() => _isAdvertising = true);
    } catch (_) {
      if (mounted) setState(() => _isAdvertising = false);
    }
  }

  Future<void> _ensureDiscovery({bool forceRestart = false}) async {
    if (_discoveryBusy || !mounted) return;
    if (_isScanning && !forceRestart) return;
    _discoveryBusy = true;
    try {
      if (forceRestart) {
        await Nearby().stopDiscovery().catchError((_) {});
        _isScanning = false;
      }
      await Nearby().startDiscovery(
        _advertiseName,
        strategy,
        onEndpointFound: (id, name, svcId) {
          if (svcId != serviceId) return;
          final isAppPeer = name.startsWith('E_');
          final peerName = name.contains('_') ? name.split('_').last : name;
          final connected = _linkedEndpoints.contains(id);
          _upsertTarget(
            id: id,
            name: peerName.isEmpty ? 'جهاز' : peerName,
            color: connected ? Colors.cyanAccent : Colors.amberAccent,
            state: connected ? 'connected' : 'discovered',
            isElnaseh: isAppPeer,
          );
          if (!connected) {
            _enqueueConnect(id, highPriority: isAppPeer);
            _pumpConnectQueue();
          }
        },
        onEndpointLost: (id) {
          if (id != null) {
            _markTargetStaleOrRemove(id);
          }
        },
        serviceId: serviceId,
      );
      _lastDiscoveryRefreshMs = DateTime.now().millisecondsSinceEpoch;
      if (mounted) setState(() => _isScanning = true);
    } catch (_) {
      if (mounted) setState(() => _isScanning = false);
    } finally {
      _discoveryBusy = false;
    }
  }

  void _startHealthMonitor() {
    _healthTimer?.cancel();
    _healthTicks = 0;
    final period = _batterySaver
        ? const Duration(seconds: 15)
        : const Duration(seconds: 6);

    _healthTimer = Timer.periodic(period, (_) async {
      if (!mounted) return;
      _healthTicks++;
      _pruneStaleTargets();
      _pruneOldRelayPackets();
      if (_healthTicks % 15 == 0) {
        _pruneExpiredArchiveMessages();
      }

      if (!_isAdvertising) {
        await _ensureAdvertising(forceRestart: false);
      }

      final now = DateTime.now().millisecondsSinceEpoch;
      final discoveryStale =
          (now - _lastDiscoveryRefreshMs) > (_batterySaver ? 90000 : 45000);
      if (!_isScanning || (discoveryStale && _targets.isEmpty)) {
        await _ensureDiscovery(forceRestart: true);
      }

      for (final rawT in List.of(_targets)) {
        final t = rawT as Map;
        final id = t['id'] as String;
        if (!_linkedEndpoints.contains(id) && t['state'] != 'stale') {
          _enqueueConnect(id, highPriority: t['isElnaseh'] == true);
        }
      }
      _pumpConnectQueue();

      if (_healthTicks % 2 == 0) {
        unawaited(_fetchLocation());
        unawaited(_broadcastSilentLocationPing());
      }
    });
  }

  void _pruneStaleTargets() {
    final now = DateTime.now().millisecondsSinceEpoch;
    final toRemove = List.empty(growable: true);
    for (final rawT in _targets) {
      final t = rawT as Map;
      final id = t['id'] as String;
      final lastSeen = (t['lastSeenMs'] as int?) ?? now;
      if (!_linkedEndpoints.contains(id) && (now - lastSeen) > _staleGraceMs) {
        toRemove.add(id);
      }
    }
    if (toRemove.isEmpty || !mounted) return;
    setState(() {
      _targets.removeWhere((rawT) => toRemove.contains((rawT as Map)['id']));
      _recomputeRadarAngles();
    });
  }

  void _pruneOldRelayPackets() {
    final now = DateTime.now().millisecondsSinceEpoch;
    _recentRelayPackets.removeWhere(
      (_, pkt) => (now - (pkt as MeshPacket).timestampMs) > 10 * 60 * 1000,
    );
  }

  void _forwardRecentRelaysToNewLinks() {
    if (_linkedEndpoints.isEmpty || _recentRelayPackets.isEmpty) return;
    for (final rawPkt in List.of(_recentRelayPackets.values)) {
      final pkt = rawPkt as MeshPacket;
      if (pkt.ttl > 1) {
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
        final relayBytes = Uint8List.fromList(utf8.encode(relay.encodePacket()));
        for (final ep in List.of(_linkedEndpoints)) {
          unawaited(_sendBytes(ep as String, relayBytes));
        }
      }
    }
  }

  void _markTargetStaleOrRemove(String id) {
    if (!mounted) return;
    if (_linkedEndpoints.contains(id)) {
      _setTargetVisual(id, Colors.amberAccent, 'stale');
      return;
    }
    setState(() {
      for (final rawT in _targets) {
        final t = rawT as Map;
        if (t['id'] == id) {
          t['color'] = Colors.white38;
          t['state'] = 'stale';
        }
      }
    });
  }

  void _recomputeRadarAngles() {
    final count = max(1, _targets.length);
    for (int i = 0; i < _targets.length; i++) {
      final t = _targets[i] as Map;
      t['angle'] = (i * (2 * pi / count)) - (pi / 2);
      t['radius'] =
          _targets.length > 8 ? (i.isEven ? 115.0 : 142.0) : 135.0;
    }
  }

  void _upsertTarget({
    required String id,
    required String name,
    required Color color,
    required String state,
    String? senderId,
    double? lat,
    double? lng,
    bool? isElnaseh,
  }) {
    if (!mounted) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final isConnected = _linkedEndpoints.contains(id);
    final resolvedColor = isConnected ? Colors.cyanAccent : color;
    final resolvedState = isConnected ? 'connected' : state;

    double? resolvedLat = lat;
    double? resolvedLng = lng;
    if ((resolvedLat == null || resolvedLng == null) &&
        senderId != null &&
        _senderLocations.containsKey(senderId)) {
      final savedPt = _senderLocations[senderId] as LatLng;
      resolvedLat ??= savedPt.latitude;
      resolvedLng ??= savedPt.longitude;
    }

    setState(() {
      final idx = _targets.indexWhere((rawT) => (rawT as Map)['id'] == id);
      if (idx != -1) {
        final t = _targets[idx] as Map;
        if (name.isNotEmpty) t['name'] = name;
        t['color'] = resolvedColor;
        t['state'] = resolvedState;
        t['lastSeenMs'] = now;
        if (senderId != null) t['senderId'] = senderId;
        if (resolvedLat != null) t['lat'] = resolvedLat;
        if (resolvedLng != null) t['lng'] = resolvedLng;
        if (isElnaseh == true) t['isElnaseh'] = true;
      } else {
        if (_targets.length >= 28) {
          _targets.removeAt(0);
        }
        _targets.add({
          'id': id,
          'senderId': senderId,
          'name': name,
          'angle': 0.0,
          'radius': 135.0,
          'color': resolvedColor,
          'state': resolvedState,
          'lastSeenMs': now,
          'lat': resolvedLat,
          'lng': resolvedLng,
          'isElnaseh': isElnaseh ?? false,
        });
        _recomputeRadarAngles();
      }
    });
  }

  void _enqueueConnect(String id, {bool highPriority = false}) {
    if (_linkedEndpoints.contains(id) || _connectingEndpoints.contains(id)) {
      return;
    }
    if (_linkedEndpoints.length >= _maxActiveLinks) return;
    final now = DateTime.now().millisecondsSinceEpoch;
    final cooldown = (_failCooldownUntil[id] as int?) ?? 0;
    if (now < cooldown) return;
    if (!_connectQueue.contains(id)) {
      if (highPriority) {
        _connectQueue.addFirst(id);
      } else {
        _connectQueue.addLast(id);
      }
    }
  }

  void _pumpConnectQueue() {
    while (_activeConnectWorkers < _maxConcurrentConnects &&
        _connectQueue.isNotEmpty &&
        _linkedEndpoints.length < _maxActiveLinks &&
        mounted) {
      final nextId = _connectQueue.removeFirst() as String;
      if (_linkedEndpoints.contains(nextId) ||
          _connectingEndpoints.contains(nextId)) {
        continue;
      }
      _activeConnectWorkers++;
      unawaited(() async {
        try {
          await _connectTo(nextId);
        } finally {
          _activeConnectWorkers = max(0, _activeConnectWorkers - 1);
          if (mounted) _pumpConnectQueue();
        }
      }());
    }
  }

  void _onConnectInit(String id, ConnectionInfo info) async {
    if (!_connectingEndpoints.contains(id)) _connectingEndpoints.add(id);
    final isAppPeer = info.endpointName.startsWith('E_');
    final name = info.endpointName.contains('_')
        ? info.endpointName.split('_').last
        : info.endpointName;
    _upsertTarget(
      id: id,
      name: name.isEmpty ? 'جهاز' : name,
      color: Colors.amberAccent,
      state: 'discovered',
      isElnaseh: isAppPeer,
    );

    try {
      await Nearby().acceptConnection(
        id,
        onPayLoadRecieved: (epId, payload) {
          if (payload.type == PayloadType.BYTES && payload.bytes != null) {
            _handleIncomingBytes(epId, payload.bytes!);
          }
        },
        onPayloadTransferUpdate: (_, __) {},
      );
    } catch (_) {
      _connectingEndpoints.remove(id);
    }
  }

  void _onConnectResult(String id, Status status) {
    _connectingEndpoints.remove(id);
    if (status == Status.CONNECTED) {
      if (!_linkedEndpoints.contains(id)) _linkedEndpoints.add(id);
      _failCooldownUntil.remove(id);
      _setTargetVisual(id, Colors.cyanAccent, 'connected');
      _forwardRecentRelaysToNewLinks();
      unawaited(_broadcastSilentLocationPing());
    } else {
      _linkedEndpoints.remove(id);
      _failCooldownUntil[id] =
          DateTime.now().millisecondsSinceEpoch + 2000;
      _setTargetVisual(id, Colors.amberAccent, 'discovered');
    }
  }

  void _onDisconnect(String id) {
    _connectingEndpoints.remove(id);
    _linkedEndpoints.remove(id);
    if (!mounted) return;
    setState(() {
      final idx = _targets.indexWhere((rawT) => (rawT as Map)['id'] == id);
      if (idx != -1) {
        final t = _targets[idx] as Map;
        t['color'] = Colors.amberAccent;
        t['state'] = 'discovered';
        t['lastSeenMs'] = DateTime.now().millisecondsSinceEpoch;
      }
    });
    _enqueueConnect(id, highPriority: true);
    _pumpConnectQueue();
  }

  void _setTargetVisual(String id, Color color, String state) {
    if (!mounted) return;
    setState(() {
      for (final rawT in _targets) {
        final t = rawT as Map;
        if (t['id'] == id) {
          t['color'] = color;
          t['state'] = state;
          t['lastSeenMs'] = DateTime.now().millisecondsSinceEpoch;
        }
      }
    });
  }

  Future<bool> _connectTo(String id) async {
    if (_linkedEndpoints.contains(id)) return true;
    if (_connectingEndpoints.contains(id)) return false;
    _connectingEndpoints.add(id);
    try {
      await Nearby().requestConnection(
        _advertiseName,
        id,
        onConnectionInitiated: _onConnectInit,
        onConnectionResult: _onConnectResult,
        onDisconnected: _onDisconnect,
      );
      for (int i = 0; i < 8; i++) {
        if (_linkedEndpoints.contains(id)) return true;
        await Future.delayed(const Duration(milliseconds: 150));
      }
      return _linkedEndpoints.contains(id);
    } catch (_) {
      _connectingEndpoints.remove(id);
      _failCooldownUntil[id] =
          DateTime.now().millisecondsSinceEpoch + 2000;
      return false;
    }
  }

  Future<bool> _sendBytes(String epId, Uint8List bytes) async {
    for (int i = 0; i < 2; i++) {
      try {
        if (!_linkedEndpoints.contains(epId)) {
          final ok = await _connectTo(epId);
          if (!ok) {
            await Future.delayed(const Duration(milliseconds: 200));
            continue;
          }
        }
        await Nearby().sendBytesPayload(epId, bytes);
        return true;
      } catch (_) {
        await Future.delayed(const Duration(milliseconds: 200));
      }
    }
    return false;
  }

  void _handleIncomingBytes(String fromId, Uint8List bytes) {
    try {
      final raw = utf8.decode(bytes);
      final packet = MeshPacket.tryDecodePacket(raw);
      if (packet == null || _isPacketTooOld(packet)) return;
      if (packet.messageId.isEmpty || packet.senderId.isEmpty) return;

      if (packet.lat != null && packet.lng != null) {
        _senderLocations[packet.senderId] = LatLng(packet.lat!, packet.lng!);
      }

      _upsertTarget(
        id: fromId,
        senderId: packet.senderId,
        name: packet.senderName,
        color: _linkedEndpoints.contains(fromId)
            ? Colors.cyanAccent
            : Colors.amberAccent,
        state: _linkedEndpoints.contains(fromId) ? 'connected' : 'discovered',
        lat: packet.lat,
        lng: packet.lng,
        isElnaseh: true,
      );

      if (packet.lat != null &&
          packet.lng != null &&
          _trackedSenderName == packet.senderName &&
          _trackedTargetPoint != null) {
        _trackedTargetPoint = LatLng(packet.lat!, packet.lng!);
        if (_myPosition != null) {
          _updateTrackingMetrics(_myPosition!);
        }
      }

      if (packet.type == 'LOC') {
        if (!_processedIds.contains(packet.messageId)) {
          _processedIds.add(packet.messageId);
          if (packet.ttl > 1) {
            final relayLoc = MeshPacket(
              messageId: packet.messageId,
              senderId: packet.senderId,
              senderName: packet.senderName,
              targetId: packet.targetId,
              ttl: packet.ttl - 1,
              type: 'LOC',
              timestampMs: packet.timestampMs,
              encryptedPayload: packet.encryptedPayload,
              lat: packet.lat,
              lng: packet.lng,
            );
            final locBytes =
                Uint8List.fromList(utf8.encode(relayLoc.encodePacket()));
            for (final ep in List.of(_linkedEndpoints)) {
              if (ep != fromId) unawaited(_sendBytes(ep as String, locBytes));
            }
          }
        }
        return;
      }

      if (packet.type == 'ACK') {
        if (packet.targetId == _deviceId || packet.messageId == _activeSosId) {
          if (mounted) {
            setState(() {
              if (!_ackedNames.contains(packet.senderName)) {
                _ackedNames.add(packet.senderName);
              }
            });
          }
        }
        final ackKey = 'ack_${packet.messageId}_${packet.senderId}';
        if (!_processedIds.contains(ackKey) && packet.ttl > 1) {
          _processedIds.add(ackKey);
          final relayAck = MeshPacket(
            messageId: packet.messageId,
            senderId: packet.senderId,
            senderName: packet.senderName,
            targetId: packet.targetId,
            ttl: packet.ttl - 1,
            type: 'ACK',
            timestampMs: packet.timestampMs,
            encryptedPayload: packet.encryptedPayload,
          );
          final ackBytes =
              Uint8List.fromList(utf8.encode(relayAck.encodePacket()));
          for (final ep in List.of(_linkedEndpoints)) {
            if (ep != fromId) unawaited(_sendBytes(ep as String, ackBytes));
          }
        }
        return;
      }

      if (packet.senderId == _deviceId) return;

      if (_processedIds.contains(packet.messageId)) {
        if (packet.ttl > 1) {
          final relay = MeshPacket(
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
          );
          final relayBytes =
              Uint8List.fromList(utf8.encode(relay.encodePacket()));
          for (final ep in List.of(_linkedEndpoints)) {
            if (ep != fromId) unawaited(_sendBytes(ep as String, relayBytes));
          }
        }
        return;
      }

      if (_processedIds.length >= 1500) {
        _processedIds.remove(_processedIds.first);
      }
      _processedIds.add(packet.messageId);
      _recentRelayPackets[packet.messageId] = packet;

      final unpacked = _unpackPayload(packet.encryptedPayload);
      if (unpacked == null) return;

      if (unpacked.voiceBytes != null) {
        _voiceCache[packet.messageId] = unpacked.voiceBytes!;
      }

      if (packet.lat != null && packet.lng != null) {
        final targetPt = LatLng(packet.lat!, packet.lng!);
        _sosLocations[packet.messageId] = targetPt;
        _startLiveTrackingForSos(
          senderName: packet.senderName,
          targetPoint: targetPt,
        );
      }

      final hopsCount = _estimateHops(packet.ttl);
      final baseText = unpacked.text.isNotEmpty
          ? unpacked.text
          : (unpacked.voiceBytes != null ? 'رسالة صوتية طارئة' : '');
      final displayText =
          hopsCount > 1 ? '$baseText • [قفزة $hopsCount]' : baseText;

      final msg = SosMessage(
        id: packet.messageId,
        sender: packet.senderName,
        ttl: packet.ttl,
        content: displayText,
        timestampMs: packet.timestampMs,
        type: packet.type,
        lat: packet.lat,
        lng: packet.lng,
      );

      if (mounted) {
        setState(() {
          _messageLog.insert(0, msg);
          if (_messageLog.length > 200) _messageLog.removeLast();
        });
      }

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

      unawaited(_sendAck(packet));

      if (packet.ttl > 1) {
        final relay = MeshPacket(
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
        );
        final relayBytes = Uint8List.fromList(utf8.encode(relay.encodePacket()));
        for (final ep in List.of(_linkedEndpoints)) {
          if (ep != fromId) unawaited(_sendBytes(ep as String, relayBytes));
        }
      }

      _pushAlert(msg);
    } catch (_) {}
  }

  Future<void> _sendAck(MeshPacket original) async {
    final pos = _myPosition;
    final ack = MeshPacket(
      messageId: original.messageId,
      senderId: _deviceId,
      senderName: _effectiveName,
      targetId: original.senderId,
      ttl: _maxTtl,
      type: 'ACK',
      timestampMs: DateTime.now().millisecondsSinceEpoch,
      encryptedPayload: CryptoHelper.encrypt('ACK', _sharedKey),
      lat: pos?.latitude,
      lng: pos?.longitude,
    );
    final bytes = Uint8List.fromList(utf8.encode(ack.encodePacket()));
    for (final ep in List.of(_linkedEndpoints)) {
      unawaited(_sendBytes(ep as String, bytes));
    }
  }

  void _pushAlert(SosMessage msg) {
    if (!mounted) return;
    HapticFeedback.heavyImpact();
    _pendingSos.add(msg);
    _showNextAlert();
  }

  void _showNextAlert() {
    if (_dialogOpen || _pendingSos.isEmpty || !mounted) return;
    _dialogOpen = true;
    final msg = _pendingSos.removeFirst() as SosMessage;

    final distText = _describeDistance(msg.lat, msg.lng, isElnaseh: true);
    final timeText = _formatTime(msg.timestampMs);
    final hopsText = 'قفزة ${_estimateHops(msg.ttl)}';
    final hasVoice = _voiceCache[msg.id] != null;

    String dirSummary = '';
    if (msg.lat != null && msg.lng != null && _myPosition != null) {
      final bearing = Geolocator.bearingBetween(
        _myPosition!.latitude,
        _myPosition!.longitude,
        msg.lat!,
        msg.lng!,
      );
      dirSummary =
          '🧭 الاتجاه نحوه: ${_bearingToArabicDirection(bearing)} (${bearing.toStringAsFixed(0)}°)';
    }

    unawaited(_playReceiveAlertSound(hasVoice: hasVoice));

    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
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
              const SizedBox(height: 10),
              Text(
                '🕒 الوقت: $timeText  •  🔀 $hopsText',
                style: const TextStyle(color: Colors.amberAccent, fontSize: 12),
              ),
              const SizedBox(height: 4),
              Text(
                '📏 المسافة الآن: $distText',
                style: const TextStyle(color: Colors.cyanAccent, fontSize: 12),
              ),
              if (dirSummary.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  dirSummary,
                  style:
                      const TextStyle(color: Colors.greenAccent, fontSize: 12),
                ),
              ],
              if (hasVoice) ...[
                const SizedBox(height: 12),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: Colors.cyanAccent,
                  ),
                  onPressed: () async {
                    await _playOrStopVoice(msg.id);
                    setLocal(() {});
                  },
                  icon: Icon(
                    _isPlayingVoice ? Icons.stop : Icons.play_arrow,
                    color: Colors.black,
                  ),
                  label: Text(
                    _isPlayingVoice
                        ? 'إيقاف الرسالة الصوتية'
                        : 'تشغيل الرسالة الصوتية',
                    style: const TextStyle(color: Colors.black),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: _stopAllSounds,
              child: const Text('إيقاف الصوت والفلاش',
                  style: TextStyle(color: Colors.amberAccent)),
            ),
            if (msg.lat != null && msg.lng != null)
              TextButton(
                onPressed: () async {
                  await _stopAllSounds();
                  final pt = LatLng(msg.lat!, msg.lng!);
                  _startLiveTrackingForSos(
                    senderName: msg.sender,
                    targetPoint: pt,
                  );
                  if (ctx.mounted) Navigator.pop(ctx);
                  await _openMapScreen(
                    focusPoint: pt,
                    senderName: msg.sender,
                  );
                },
                child: const Text('فتح الخريطة',
                    style: TextStyle(color: Colors.cyanAccent)),
              ),
            ElevatedButton(
              style:
                  ElevatedButton.styleFrom(backgroundColor: Colors.redAccent),
              onPressed: () async {
                await _stopAllSounds();
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text('إغلاق', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    ).then((_) async {
      _alarmRepeatTimer?.cancel();
      _torchTimer?.cancel();
      await _setTorchSafe(false);
      await _alarmPlayer.stop().catchError((_) {});
      _dialogOpen = false;
      if (mounted && _pendingSos.isNotEmpty) _showNextAlert();
    });
  }

  Future<void> _sendSos({String? targetId, String? targetName}) async {
    if (_isSosSending) return;
    if (targetId == null && _targets.isEmpty) {
      _showToast('لا توجد أجهزة قريبة حالياً', Colors.orange);
      return;
    }

    final ctrl = TextEditingController();

    final result = await showDialog<String>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A1F2B),
        title: Text(
          targetName != null ? 'استغاثة إلى $targetName' : 'إرسال استغاثة SOS',
          style: const TextStyle(color: Colors.white),
        ),
        content: TextField(
          controller: ctrl,
          maxLines: 3,
          autofocus: true,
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

    if (result == null) return;
    final cleanText = result.trim();
    if (cleanText.isEmpty) {
      _showToast('اكتب وصف الحالة قبل الإرسال', Colors.orange);
      return;
    }

    final list = targetId == null
        ? List.of(_targets)
        : _targets
            .where((rawT) => (rawT as Map)['id'] == targetId)
            .toList();
    if (list.isEmpty) return;

    setState(() {
      _isSosSending = true;
      _ackedNames.clear();
      _activeSosCount = list.length;
    });

    unawaited(_playSendAlertSound(hasVoice: false));

    final pos = _myPosition;
    final now = DateTime.now().millisecondsSinceEpoch;
    final sentTimeText = _formatTime(now);
    final msgId = '${now}_${_rng.nextInt(9999)}';
    final longRangeTtl = max(_maxTtl, _defaultLongRangeTtl);
    _activeSosId = msgId;
    _resetSosTimer?.cancel();

    final packet = MeshPacket(
      messageId: msgId,
      senderId: _deviceId,
      senderName: _effectiveName,
      targetId: targetId ?? 'ALL',
      ttl: longRangeTtl,
      type: 'SOS',
      timestampMs: now,
      encryptedPayload: _packPayload(cleanText),
      lat: pos?.latitude,
      lng: pos?.longitude,
    );

    _processedIds.add(msgId);
    _recentRelayPackets[msgId] = packet;
    if (pos != null) {
      _sosLocations[msgId] = LatLng(pos.latitude, pos.longitude);
    }

    final sentMsg = SosMessage(
      id: msgId,
      sender: 'أنا ($sentTimeText)',
      ttl: longRangeTtl,
      content: cleanText,
      timestampMs: now,
      type: 'SOS',
      lat: pos?.latitude,
      lng: pos?.longitude,
    );

    setState(() {
      _messageLog.insert(0, sentMsg);
      if (_messageLog.length > 200) _messageLog.removeLast();
    });

    unawaited(
      DatabaseHelper.instance.saveMessage({
        'id': packet.messageId,
        'sender': packet.senderName,
        'content': cleanText,
        'ttl': packet.ttl,
        'lat': packet.lat,
        'lng': packet.lng,
        'timestampMs': packet.timestampMs,
        'type': packet.type,
      }),
    );

    final bytes = Uint8List.fromList(utf8.encode(packet.encodePacket()));

    final sendIds = List.empty(growable: true);
    for (final rawT in list) {
      final epId = (rawT as Map)['id'] as String;
      if (!sendIds.contains(epId)) sendIds.add(epId);
    }
    for (final epId in _linkedEndpoints) {
      if (!sendIds.contains(epId)) sendIds.add(epId);
    }
    for (final epId in sendIds) {
      unawaited(_sendBytes(epId as String, bytes));
    }

    await Future.delayed(const Duration(seconds: 3));
    if (!mounted) return;
    setState(() => _isSosSending = false);

    _showToast(
      _ackedNames.isEmpty
          ? 'أُرسلت الساعة $sentTimeText (مدى متعدد القفزات • بانتظار التأكيد)'
          : 'أُرسلت الساعة $sentTimeText • تأكيد من ${_ackedNames.length}/$_activeSosCount',
      _ackedNames.isEmpty ? Colors.orange : Colors.green,
    );

    _resetSosTimer = Timer(const Duration(seconds: 30), () {
      if (mounted) setState(() => _activeSosId = null);
    });
  }

  void _showToast(String msg, Color color) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg, style: const TextStyle(color: Colors.white)),
          backgroundColor: color,
        ),
      );
  }

  Future<void> _openSettings() async {
    final nameCtrl = TextEditingController(text: _effectiveName);
    int ttl = _maxTtl;
    bool saver = _batterySaver;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          backgroundColor: const Color(0xFF1A1F2B),
          title: const Text('الإعدادات', style: TextStyle(color: Colors.white)),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                style: const TextStyle(color: Colors.white),
                decoration: const InputDecoration(
                  labelText: 'الاسم الظاهر على الرادار',
                  labelStyle: TextStyle(color: Colors.cyanAccent),
                ),
              ),
              const SizedBox(height: 12),
              DropdownButton<int>(
                value: ttl,
                dropdownColor: const Color(0xFF1A1F2B),
                isExpanded: true,
                style: const TextStyle(color: Colors.white),
                items: const [
                  DropdownMenuItem(value: 8, child: Text('مدى متوسط (8 قفزات)')),
                  DropdownMenuItem(value: 10, child: Text('مدى طويل (10 قفزات)')),
                  DropdownMenuItem(value: 15, child: Text('طوارئ قصوى (15 قفزة)')),
                ],
                onChanged: (v) {
                  if (v != null) setLocal(() => ttl = v);
                },
              ),
              SwitchListTile(
                value: saver,
                activeColor: Colors.cyanAccent,
                title: const Text('توفير البطارية',
                    style: TextStyle(color: Colors.white)),
                onChanged: (v) => setLocal(() => saver = v),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء', style: TextStyle(color: Colors.white54)),
            ),
            ElevatedButton(
              style:
                  ElevatedButton.styleFrom(backgroundColor: Colors.cyanAccent),
              onPressed: () async {
                final prefs = await SharedPreferences.getInstance();
                final cleanName = nameCtrl.text.trim().isEmpty
                    ? 'مستخدم'
                    : nameCtrl.text.trim();
                await prefs.setString('userName', cleanName);
                await prefs.setInt('maxTtl', ttl);
                await prefs.setBool('batterySaver', saver);
                if (!mounted) return;
                final changed = saver != _batterySaver;
                setState(() {
                  _userName = cleanName;
                  _maxTtl = ttl;
                  _batterySaver = saver;
                });
                unawaited(_ensureAdvertising(forceRestart: true));
                unawaited(_ensureDiscovery(forceRestart: true));
                if (changed) _startHealthMonitor();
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
              const Icon(Icons.shield_moon, color: Colors.cyanAccent, size: 20),
              const SizedBox(width: 6),
              const Text(
                'الناصح',
                style: TextStyle(color: Colors.white, fontSize: 17),
              ),
              const Spacer(),
              Text(
                '🔋 $_batteryLevel%',
                style: const TextStyle(color: Colors.white70, fontSize: 13),
              ),
            ],
          ),
          actions: [
            IconButton(
              tooltip: 'أرشيف الرسائل (24 ساعة)',
              icon: const Icon(Icons.history, color: Colors.amberAccent),
              onPressed: _openMessageArchive,
            ),
            IconButton(
              tooltip: 'شاشة الخريطة',
              icon: const Icon(Icons.map, color: Colors.cyanAccent),
              onPressed: () => unawaited(_openMapScreen()),
            ),
            IconButton(
              tooltip: 'الإعدادات',
              icon: const Icon(Icons.settings, color: Colors.white70),
              onPressed: _openSettings,
            ),
            IconButton(
              tooltip: 'التعليمات',
              icon: const Icon(Icons.help_outline, color: Colors.white70),
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const HelpScreen()),
              ),
            ),
          ],
        ),
        body: SafeArea(
          child: Column(
            children: [
              _buildStatusBar(),
              if (_trackedTargetPoint != null && _trackedSenderName != null)
                _buildLivePursuitBanner(),
              Expanded(child: _buildRadar()),
              if (_messageLog.isNotEmpty) _buildLatestCard(),
              _buildBottomBar(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLivePursuitBanner() {
    final target = _trackedTargetPoint!;
    String distNow = 'جاري الحساب...';
    String dirText = 'بانتظار الموقع';

    if (_myPosition != null) {
      final meters = Geolocator.distanceBetween(
        _myPosition!.latitude,
        _myPosition!.longitude,
        target.latitude,
        target.longitude,
      );
      distNow = _formatMeters(meters);
      final bearing = Geolocator.bearingBetween(
        _myPosition!.latitude,
        _myPosition!.longitude,
        target.latitude,
        target.longitude,
      );
      dirText =
          '${_bearingToArabicDirection(bearing)} (${bearing.toStringAsFixed(0)}°)';
    }

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF1A2234),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.cyanAccent.withValues(alpha: 0.45)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.navigation, color: Colors.cyanAccent, size: 20),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  'تتبّع استغاثة $_trackedSenderName',
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                    fontSize: 13,
                  ),
                ),
              ),
              InkWell(
                onTap: () => unawaited(
                  _openMapScreen(
                    focusPoint: target,
                    senderName: _trackedSenderName,
                  ),
                ),
                child: const Text(
                  'خريطة • ',
                  style: TextStyle(color: Colors.cyanAccent, fontSize: 11),
                ),
              ),
              InkWell(
                onTap: _stopLiveTracking,
                child: const Text(
                  'إنهاء',
                  style: TextStyle(color: Colors.amberAccent, fontSize: 11),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Text(
                '📏 المتبقي: $distNow',
                style: const TextStyle(
                  color: Colors.cyanAccent,
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                ),
              ),
              Text(
                '🧭 الاتجاه: $dirText',
                style: const TextStyle(
                  color: Colors.greenAccent,
                  fontSize: 12,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '🚶 $_movementTrendText',
            style: const TextStyle(color: Colors.white70, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildStatusBar() {
    final appPeersCount = _targets
        .where((rawT) => (rawT as Map)['isElnaseh'] == true)
        .length;

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
      color: const Color(0xFF161B22),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            _isScanning
                ? '📡 Multi-Hop نشط (حتى $_maxTtl قفزات)'
                : '🔒 مشفّر • جاهز',
            style: const TextStyle(color: Colors.cyanAccent, fontSize: 12),
          ),
          Text(
            'متصل: ${_linkedEndpoints.length} • الناصح: $appPeersCount/${_targets.length}',
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildLatestCard() {
    final latest = _messageLog.first as SosMessage;
    final distText =
        _describeDistance(latest.lat, latest.lng, isElnaseh: true);
    final timeText = _formatTime(latest.timestampMs);
    final hasVoice = _voiceCache[latest.id] != null;

    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.redAccent.withValues(alpha: 0.15),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: Colors.redAccent.withValues(alpha: 0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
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
              if (hasVoice)
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  icon: Icon(
                    _isPlayingVoice
                        ? Icons.stop_circle
                        : Icons.play_circle_fill,
                    color: Colors.cyanAccent,
                  ),
                  onPressed: () => unawaited(_playOrStopVoice(latest.id)),
                ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            '🕒 $timeText  •  📏 $distText',
            style: const TextStyle(color: Colors.cyanAccent, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomBar() {
    return Container(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 24),
      color: const Color(0xFF161B22),
      child: Row(
        children: [
          IconButton(
            tooltip: 'تحديث البحث',
            style: IconButton.styleFrom(
              backgroundColor: const Color(0xFF21262D),
              padding: const EdgeInsets.all(12),
            ),
            onPressed: () => unawaited(_manualRefreshRadar()),
            icon: const Icon(Icons.refresh, color: Colors.cyanAccent),
          ),
          const SizedBox(width: 10),
          Expanded(
            child: ElevatedButton.icon(
              onPressed: _isSosSending ? null : () => unawaited(_sendSos()),
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.redAccent,
                padding: const EdgeInsets.symmetric(vertical: 14),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
              icon: const Icon(Icons.sos, color: Colors.white),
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
        ],
      ),
    );
  }

  Widget _buildRadar() {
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
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: Colors.cyanAccent.withValues(alpha: 0.2),
                border: Border.all(color: Colors.cyanAccent, width: 2),
              ),
              child: const Icon(Icons.person_pin, color: Colors.cyanAccent),
            ),
            for (final rawT in _targets)
              Builder(
                builder: (_) {
                  final t = rawT as Map;
                  final angle = t['angle'] as double;
                  final radius = t['radius'] as double;
                  final id = t['id'] as String;
                  final isConnected = _linkedEndpoints.contains(id);
                  final color =
                      isConnected ? Colors.cyanAccent : Colors.amberAccent;
                  final name = t['name'] as String;
                  final lat = t['lat'] as double?;
                  final lng = t['lng'] as double?;
                  final isElnaseh = (t['isElnaseh'] as bool?) ?? false;
                  final distLabel = _describeDistance(
                    lat,
                    lng,
                    isElnaseh: isElnaseh,
                  );
                  final statusTag = isConnected ? 'متصل' : 'مكتشف';

                  return Transform.translate(
                    offset: Offset(cos(angle) * radius, sin(angle) * radius),
                    child: GestureDetector(
                      onTap: () => unawaited(
                        _sendSos(targetId: id, targetName: name),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Container(
                            padding: const EdgeInsets.all(6),
                            decoration: BoxDecoration(
                              shape: BoxShape.circle,
                              color: color.withValues(alpha: 0.25),
                              border: Border.all(color: color, width: 2),
                            ),
                            child: Icon(
                              isElnaseh ? Icons.smartphone : Icons.bluetooth,
                              color: color,
                              size: 18,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            name,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 11),
                          ),
                          Text(
                            '$distLabel • $statusTag',
                            style: TextStyle(
                              color: color,
                              fontSize: 10,
                            ),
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
    );
  }
}

class MapTrackingScreen extends StatefulWidget {
  final Position? myPosition;
  final LatLng? targetPoint;
  final String targetName;
  final String movementTrendText;
  final List targetsWithLocation;
  final List sosLocations;

  MapTrackingScreen({
    super.key,
    required this.myPosition,
    required this.targetPoint,
    required this.targetName,
    required this.movementTrendText,
    required this.targetsWithLocation,
    required this.sosLocations,
  });

  @override
  State<MapTrackingScreen> createState() => _MapTrackingScreenState();
}

class _MapTrackingScreenState extends State<MapTrackingScreen> {
  final MapController _mapController = MapController();
  Position? _currentPos;
  bool _locating = false;

  @override
  void initState() {
    super.initState();
    _currentPos = widget.myPosition;
    if (_currentPos == null) {
      unawaited(_refreshMyLocation());
    }
  }

  Future<void> _refreshMyLocation() async {
    if (_locating) return;
    setState(() => _locating = true);
    try {
      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.medium,
        timeLimit: const Duration(seconds: 4),
      );
      if (!mounted) return;
      setState(() => _currentPos = pos);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        try {
          _mapController.move(LatLng(pos.latitude, pos.longitude), 15);
        } catch (_) {}
      });
    } catch (_) {
    } finally {
      if (mounted) setState(() => _locating = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final center = widget.targetPoint ??
        (_currentPos != null
            ? LatLng(_currentPos!.latitude, _currentPos!.longitude)
            : const LatLng(35.6781, 10.0963));

    final markers = List.empty(growable: true);
    if (_currentPos != null) {
      markers.add(
        Marker(
          point: LatLng(_currentPos!.latitude, _currentPos!.longitude),
          width: 56,
          height: 54,
          child: const Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.my_location, color: Colors.cyanAccent, size: 30),
              Text(
                'أنا',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  backgroundColor: Colors.black54,
                ),
              ),
            ],
          ),
        ),
      );
    }
    if (widget.targetPoint != null) {
      markers.add(
        Marker(
          point: widget.targetPoint!,
          width: 82,
          height: 56,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.sos, color: Colors.redAccent, size: 30),
              Text(
                widget.targetName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  backgroundColor: Colors.redAccent,
                ),
              ),
            ],
          ),
        ),
      );
    }
    for (final rawT in widget.targetsWithLocation) {
      final t = rawT as Map;
      markers.add(
        Marker(
          point: LatLng(t['lat'] as double, t['lng'] as double),
          width: 68,
          height: 54,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                Icons.person_pin_circle,
                color: (t['color'] as Color?) ?? Colors.amberAccent,
                size: 28,
              ),
              Text(
                (t['name'] ?? 'جهاز').toString(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 10,
                  backgroundColor: Colors.black54,
                ),
              ),
            ],
          ),
        ),
      );
    }
    for (final rawPt in widget.sosLocations) {
      markers.add(
        Marker(
          point: rawPt as LatLng,
          width: 40,
          height: 40,
          child:
              const Icon(Icons.location_on, color: Colors.redAccent, size: 36),
        ),
      );
    }

    final lines = List.empty(growable: true);
    if (_currentPos != null && widget.targetPoint != null) {
      lines.add(
        Polyline(
          points: [
            LatLng(_currentPos!.latitude, _currentPos!.longitude),
            widget.targetPoint!,
          ],
          strokeWidth: 3.5,
          color: Colors.redAccent,
        ),
      );
    }
    if (_currentPos != null) {
      for (final rawT in widget.targetsWithLocation) {
        final t = rawT as Map;
        lines.add(
          Polyline(
            points: [
              LatLng(_currentPos!.latitude, _currentPos!.longitude),
              LatLng(t['lat'] as double, t['lng'] as double),
            ],
            strokeWidth: 2.0,
            color: Colors.cyanAccent.withValues(alpha: 0.65),
          ),
        );
      }
    }

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF0D1117),
        appBar: AppBar(
          backgroundColor: const Color(0xFF161B22),
          title: const Text(
            'خريطة تتبّع الاستغاثة',
            style: TextStyle(color: Colors.white, fontSize: 16),
          ),
          iconTheme: const IconThemeData(color: Colors.white),
        ),
        body: Stack(
          children: [
            FlutterMap(
              mapController: _mapController,
              options: MapOptions(initialCenter: center, initialZoom: 15),
              children: [
                TileLayer(
                  urlTemplate: 'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                  userAgentPackageName: 'com.elnaseh.app',
                ),
                if (lines.isNotEmpty)
                  PolylineLayer(polylines: List.castFrom(lines)),
                MarkerLayer(markers: List.castFrom(markers)),
              ],
            ),
            if (_locating)
              Positioned(
                top: 12,
                right: 12,
                left: 12,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1A1F2B).withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.cyanAccent,
                        ),
                      ),
                      SizedBox(width: 8),
                      Text(
                        'جاري تحديد موقعك الحالي...',
                        style: TextStyle(color: Colors.white, fontSize: 12),
                      ),
                    ],
                  ),
                ),
              ),
            Positioned(
              bottom: 14,
              right: 14,
              child: FloatingActionButton.small(
                tooltip: 'موقعي الآن',
                backgroundColor: const Color(0xFF1A1F2B),
                onPressed: () => unawaited(_refreshMyLocation()),
                child: const Icon(Icons.my_location, color: Colors.cyanAccent),
              ),
            ),
            Positioned(
              bottom: 14,
              left: 14,
              child: FloatingActionButton.small(
                tooltip: 'فتح في الخرائط الخارجية',
                backgroundColor: const Color(0xFF1A1F2B),
                onPressed: () async {
                  final uri = Uri.parse(
                    'https://www.openstreetmap.org/?mlat=${center.latitude}&mlon=${center.longitude}#map=15/${center.latitude}/${center.longitude}',
                  );
                  if (await canLaunchUrl(uri)) {
                    await launchUrl(uri, mode: LaunchMode.externalApplication);
                  }
                },
                child: const Icon(Icons.open_in_new, color: Colors.cyanAccent),
              ),
            ),
          ],
        ),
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
      ..color = Colors.cyanAccent.withValues(alpha: 0.18)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;

    for (final factor in [0.33, 0.66, 1.0]) {
      canvas.drawCircle(center, maxR * factor * pulseScale, ringPaint);
    }

    final sweepPaint = Paint()
      ..shader = SweepGradient(
        center: Alignment.center,
        startAngle: 0,
        endAngle: pi / 2,
        colors: [
          Colors.cyanAccent.withValues(alpha: 0.0),
          Colors.cyanAccent.withValues(alpha: 0.32),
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
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Text(
              'كيفية استخدام تطبيق الناصح للطوارئ',
              style: TextStyle(
                color: Colors.white,
                fontSize: 20,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 20),
            const Text(
              '1. يبدأ التطبيق باكتشاف الأجهزة أولًا ثم ينقل الاستغاثات والتأكيدات عبر عدة قفزات (Multi-Hop) لتوسيع المدى دون إنترنت.\n'
              '2. يحتفظ الأرشيف بالرسائل المرسلة والمستقبلة لمدة 24 ساعة فقط ثم يحذف القديم تلقائيًا.\n'
              '3. عند وصول استغاثة يتكرر صوت الإنذار والاهتزاز مع وميض مؤقت للفلاش، وتظهر المسافة والاتجاه أثناء الحركة.\n'
              '4. تُفتح الخريطة في شاشة مستقلة بعد التواصل أو الاستغاثة لتخفيف الضغط عن الرادار.',
              style: TextStyle(color: Colors.white70, fontSize: 15, height: 1.7),
            ),
            const SizedBox(height: 30),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.cyanAccent,
                padding: const EdgeInsets.symmetric(vertical: 14),
              ),
              onPressed: () async {
                final prefs = await SharedPreferences.getInstance();
                await prefs.setBool('showInstructions', false);
                if (context.mounted) Navigator.pop(context);
              },
              child: const Text(
                'فهمت، العودة للرادار',
                style: TextStyle(color: Colors.black, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
