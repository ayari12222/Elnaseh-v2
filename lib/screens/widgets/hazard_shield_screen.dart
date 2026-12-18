import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:torch_light/torch_light.dart';
import 'package:vibration/vibration.dart';

class ShieldDispatchLocation {
  final double latitude;
  final double longitude;
  final double? accuracy;

  const ShieldDispatchLocation({
    required this.latitude,
    required this.longitude,
    this.accuracy,
  });

  Map<String, dynamic> toJson() => {
        'latitude': latitude,
        'longitude': longitude,
        if (accuracy != null) 'accuracy': accuracy,
      };
}

class ShieldDispatchRecord {
  final String id;
  final String kind;
  final String classificationName;
  final String titleAr;
  final String coords;
  final double intensity;
  final double confidence;
  final int riskScore;
  final String channel;
  final List<String> recipients;
  final DateTime createdAt;
  final ShieldDispatchLocation? location;

  ShieldDispatchRecord({
    String? id,
    required this.kind,
    String? classificationName,
    String? titleAr,
    required this.coords,
    double? intensity,
    double? confidence,
    required this.riskScore,
    required this.channel,
    this.recipients = const [],
    DateTime? createdAt,
    this.location,
  })  : id = id ?? 'SHD-${DateTime.now().millisecondsSinceEpoch}',
        classificationName = classificationName ?? kind,
        titleAr = titleAr ??
            (kind == 'SOS' ? 'نداء استغاثة SOS' : 'إحداثيات طوارئ'),
        intensity = intensity ?? (riskScore / 100.0).clamp(0.0, 1.0),
        confidence = confidence ?? (riskScore / 100.0).clamp(0.0, 1.0),
        createdAt = createdAt ?? DateTime.now();
}

class ShieldOfflineDispatcher {
  ShieldOfflineDispatcher._();
  static final ShieldOfflineDispatcher instance = ShieldOfflineDispatcher._();

  Future<bool> Function(ShieldDispatchRecord record)? offlineMeshSender;
}

class HazardShieldScreen extends StatefulWidget {
  final String userId;
  final String userName;

  const HazardShieldScreen({
    super.key,
    this.userId = '',
    this.userName = '',
  });

  @override
  State<HazardShieldScreen> createState() => _HazardShieldScreenState();
}

class _HazardShieldScreenState extends State<HazardShieldScreen> {
  static const _bgDark = Color(0xFF0E1116);
  static const _surfaceDark = Color(0xFF141922);
  static const _cardDark = Color(0xFF1A212C);
  static const _accentBlue = Color(0xFF1E88E5);
  static const _accentCyan = Color(0xFF00E5FF);
  static const _safeGreen = Color(0xFF22C55E);
  static const _warnAmber = Color(0xFFF59E0B);
  static const _dangerRed = Color(0xFFEF4444);
  static const _sosSoundAsset = 'war-alarm-sound-long.mp3';

  final AudioPlayer _alarmPlayer = AudioPlayer();

  StreamSubscription<AccelerometerEvent>? _accelSub;
  Timer? _countdownTimer;
  Timer? _flashTimer;
  Timer? _vibrationTimer;

  bool _pocketMode = true;
  bool _micEnabled = false;
  bool _dmsEnabled = false;
  bool _sosArmed = false;
  bool _beaconActive = false;
  bool _torchOn = false;
  bool _torchBusy = false;
  bool _sendingDispatch = false;
  bool _syncingQueue = false;
  bool _loadingGps = false;
  bool _accelAvailable = false;
  int _countdownSec = 0;

  double _accelMagnitudeG = 0.0;
  double _riskScore = 12.0;
  int _dispatchesCount = 0;
  String _statusLabel = 'مستقر';
  String _lastAction = 'جاري تهيئة الاستشعارات والموقع...';
  String _coordsText = 'غير محدد بعد';
  double? _lastLat;
  double? _lastLng;
  double? _lastAccuracy;

  final List _pendingMeshPayloads = [];
  final List _recentLogs = [];

  @override
  void initState() {
    super.initState();
    _startAccelerometer();
    unawaited(_bootstrapShield());
  }

  void _startAccelerometer() {
    try {
      _accelSub = accelerometerEventStream().listen(
        (event) {
          if (!mounted) return;
          final mag = _sqrtApprox(
                event.x * event.x + event.y * event.y + event.z * event.z,
              ) /
              9.80665;
          setState(() {
            _accelAvailable = true;
            _accelMagnitudeG = mag;
          });
        },
        onError: (_) {
          if (mounted) setState(() => _accelAvailable = false);
        },
      );
    } catch (_) {
      _accelAvailable = false;
    }
  }

  double _sqrtApprox(double value) {
    if (value <= 0) return 0;
    var x = value;
    for (var i = 0; i < 6; i++) {
      x = 0.5 * (x + value / x);
    }
    return x;
  }

  Future<void> _bootstrapShield() async {
    await _loadPersistedMeshQueue();
    await _refreshRealLocation(silent: true);
    if (mounted && _pendingMeshPayloads.isNotEmpty) {
      await _syncPendingMeshQueue(silent: true);
    }
  }

  @override
  void dispose() {
    _accelSub?.cancel();
    _countdownTimer?.cancel();
    _flashTimer?.cancel();
    _vibrationTimer?.cancel();
    _alarmPlayer.dispose();
    Future.microtask(() async {
      try {
        await TorchLight.disableTorch();
      } catch (_) {}
      try {
        await Vibration.cancel();
      } catch (_) {}
    });
    super.dispose();
  }

  String get _senderId => widget.userId.trim().isNotEmpty
      ? widget.userId.trim().toUpperCase()
      : 'GUEST';

  String get _senderName =>
      widget.userName.trim().isNotEmpty ? widget.userName.trim() : 'مستخدم';

  Color get _riskColor {
    if (_riskScore >= 70 || _sosArmed || _beaconActive) return _dangerRed;
    if (_riskScore >= 35 || _dmsEnabled) return _warnAmber;
    return _safeGreen;
  }

  String get _motionReadingText {
    if (!_accelAvailable) return 'غير متاح';
    final g = _accelMagnitudeG.toStringAsFixed(2);
    if (_accelMagnitudeG > 2.3) return '$g g (صدمة/سقوط)';
    if (_accelMagnitudeG > 1.35) return '$g g (حركة نشطة)';
    return '$g g (ثابت)';
  }

  String get _plainExplanation {
    final gpsOk = _lastLat != null && _lastLng != null;
    final queueTxt = _pendingMeshPayloads.isNotEmpty
        ? 'يوجد ${_pendingMeshPayloads.length} بلاغ بانتظار المزامنة.'
        : 'لا توجد بلاغات معلقة.';
    final gpsTxt = gpsOk
        ? 'موقع GPS محدد بدقة ±${(_lastAccuracy ?? 0).round()}m.'
        : 'لم يُلتقط GPS بعد؛ اضغط أيقونة الموقع.';
    return '$gpsTxt $queueTxt';
  }

  File _queueFile() {
    return File('${Directory.systemTemp.path}/elnaseh_shield_queue.json');
  }

  Future<void> _loadPersistedMeshQueue() async {
    try {
      final file = _queueFile();
      if (!await file.exists()) {
        if (mounted) {
          setState(() => _lastAction = 'المراقبة جاهزة — لا توجد بلاغات معلقة');
        }
        return;
      }
      final decoded = jsonDecode(await file.readAsString());
      if (decoded is List && mounted) {
        setState(() {
          _pendingMeshPayloads
            ..clear()
            ..addAll(decoded);
          if (_pendingMeshPayloads.isNotEmpty) {
            _lastAction =
                'تمت استعادة ${_pendingMeshPayloads.length} بلاغ معلق';
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _savePersistedMeshQueue() async {
    try {
      final serializable = [];
      for (final raw in _pendingMeshPayloads) {
        if (raw is Map) {
          final copy = Map<String, dynamic>.from(raw);
          copy.remove('createdAt');
          copy['queuedAtIso'] ??= DateTime.now().toIso8601String();
          serializable.add(copy);
        }
      }
      await _queueFile().writeAsString(jsonEncode(serializable));
    } catch (_) {}
  }

  Future<void> _refreshRealLocation({bool silent = false}) async {
    if (_loadingGps) return;
    setState(() => _loadingGps = true);

    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (mounted) {
          setState(() => _lastAction = 'خدمة GPS متوقفة على الهاتف');
          _pushLog('GPS متوقف');
        }
        if (!silent) _toast('فعّل خدمة الموقع (GPS) من الهاتف');
        return;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        if (mounted) {
          setState(() => _lastAction = 'إذن الموقع غير ممنوح');
          _pushLog('رفض إذن GPS');
        }
        if (!silent) _toast('امنح التطبيق إذن الموقع من الإعدادات');
        return;
      }

      final pos = await Geolocator.getCurrentPosition(
        desiredAccuracy: LocationAccuracy.high,
        timeLimit: const Duration(seconds: 10),
      );

      if (!mounted) return;
      setState(() {
        _lastLat = pos.latitude;
        _lastLng = pos.longitude;
        _lastAccuracy = pos.accuracy;
        _coordsText =
            '${pos.latitude.toStringAsFixed(5)}, ${pos.longitude.toStringAsFixed(5)}';
        _lastAction = 'GPS محدث (±${pos.accuracy.round()}m)';
        _pushLog('تحديث GPS (±${pos.accuracy.round()}m)');
      });
      if (!silent) _toast('تم تحديث موقع GPS الحقيقي');
    } catch (_) {
      if (!mounted) return;
      setState(() => _lastAction = 'تعذر التقاط إشارة GPS حالياً');
      if (!silent) _toast('تعذر التقاط GPS');
    } finally {
      if (mounted) setState(() => _loadingGps = false);
    }
  }

  ShieldDispatchLocation? _currentLocation() {
    if (_lastLat == null || _lastLng == null) return null;
    return ShieldDispatchLocation(
      latitude: _lastLat!,
      longitude: _lastLng!,
      accuracy: _lastAccuracy,
    );
  }

  void _pushLog(String text) {
    final now = TimeOfDay.now();
    final stamp =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    _recentLogs.insert(0, '$stamp • $text');
    if (_recentLogs.length > 3) _recentLogs.removeLast();
  }

  Future<void> _toggleBeacon() async {
    if (_beaconActive) {
      await _stopBeacon();
      setState(() {
        _lastAction = 'تم إيقاف الصفارة والفلاش والاهتزاز';
        _pushLog('إيقاف المنارة');
      });
      _toast('تم إيقاف المنارة');
      return;
    }

    HapticFeedback.heavyImpact();
    setState(() {
      _beaconActive = true;
      _statusLabel = 'تنبيه صوتي/ضوئي';
      _lastAction = 'الصفارة والفلاش والاهتزاز يعملان الآن';
      _pushLog('تشغيل المنارة');
    });

    try {
      await _alarmPlayer.stop();
      await _alarmPlayer.setReleaseMode(ReleaseMode.loop);
      await _alarmPlayer.setVolume(1.0);
      await _alarmPlayer.play(AssetSource(_sosSoundAsset));
    } catch (_) {}

    _vibrationTimer?.cancel();
    _vibrationTimer = Timer.periodic(
      const Duration(milliseconds: 1050),
      (_) async {
        if (!mounted || !_beaconActive) return;
        try {
          await Vibration.vibrate(duration: 850);
        } catch (_) {}
      },
    );

    _flashTimer?.cancel();
    _flashTimer = Timer.periodic(
      const Duration(milliseconds: 350),
      (_) async {
        if (!mounted || !_beaconActive || _torchBusy) return;
        _torchBusy = true;
        try {
          if (_torchOn) {
            await TorchLight.disableTorch();
            _torchOn = false;
          } else {
            await TorchLight.enableTorch();
            _torchOn = true;
          }
        } catch (_) {
          _flashTimer?.cancel();
        } finally {
          _torchBusy = false;
        }
      },
    );
  }

  Future<void> _stopBeacon() async {
    _flashTimer?.cancel();
    _flashTimer = null;
    _vibrationTimer?.cancel();
    _vibrationTimer = null;
    try {
      await _alarmPlayer.stop();
    } catch (_) {}
    try {
      await Vibration.cancel();
    } catch (_) {}
    try {
      await TorchLight.disableTorch();
    } catch (_) {}
    _torchOn = false;
    _torchBusy = false;
    if (mounted) setState(() => _beaconActive = false);
  }

  void _setPresetLevel(String mode) {
    HapticFeedback.selectionClick();
    if (mode == 'safe') {
      _countdownTimer?.cancel();
      _stopBeacon();
      setState(() {
        _sosArmed = false;
        _countdownSec = 0;
        _riskScore = 12;
        _statusLabel = 'مستقر';
        _lastAction = 'تمت العودة للوضع الآمن';
        _pushLog('الوضع الآمن');
      });
    } else if (mode == 'watch') {
      _countdownTimer?.cancel();
      setState(() {
        _sosArmed = false;
        _countdownSec = 0;
        _riskScore = 52;
        _statusLabel = 'مراقبة';
        _lastAction = 'تم رفع الحساسية للمراقبة المشددة';
        _pushLog('مراقبة مشددة');
      });
    } else {
      setState(() {
        _riskScore = 90;
        _statusLabel = 'طوارئ';
      });
      _startSosCountdown();
    }
  }

  void _startSosCountdown() {
    _countdownTimer?.cancel();
    HapticFeedback.heavyImpact();
    setState(() {
      _sosArmed = true;
      _countdownSec = 5;
      _riskScore = 95;
      _statusLabel = 'عد تنازلي SOS';
      _lastAction = 'سيتم إرسال نداء SOS وتشغيل المنارة تلقائياً';
    });

    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) async {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_countdownSec <= 1) {
        t.cancel();
        setState(() {
          _sosArmed = false;
          _countdownSec = 0;
          _statusLabel = 'طوارئ نشطة';
        });
        await _dispatchAlert(kind: 'SOS');
        if (!_beaconActive) await _toggleBeacon();
      } else {
        setState(() => _countdownSec--);
      }
    });
  }

  void _cancelSos() {
    _countdownTimer?.cancel();
    setState(() {
      _sosArmed = false;
      _countdownSec = 0;
      _riskScore = 15;
      _statusLabel = 'مستقر';
      _lastAction = 'تم إلغاء العد التنازلي قبل الإرسال';
      _pushLog('إلغاء SOS');
    });
    _toast('تم إلغاء النداء');
  }

  Map<String, dynamic> _buildPayload(String kind) {
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    final loc = _currentLocation();
    return {
      'kind': kind,
      'coords': _coordsText,
      'location': loc?.toJson(),
      'accelMagnitudeG': _accelAvailable
          ? double.parse(_accelMagnitudeG.toStringAsFixed(2))
          : null,
      'riskScore': _riskScore.round(),
      'pocketMode': _pocketMode,
      'micToggleEnabled': _micEnabled,
      'dmsEnabled': _dmsEnabled,
      'userId': _senderId,
      'userName': _senderName,
      'authUid': uid,
      'channel': 'firebase',
      'queuedAtIso': DateTime.now().toIso8601String(),
      'createdAt': FieldValue.serverTimestamp(),
    };
  }

  Future<void> _dispatchAlert({required String kind}) async {
    if (_sendingDispatch) return;
    if (_lastLat == null || _lastLng == null) {
      await _refreshRealLocation(silent: true);
    }

    HapticFeedback.mediumImpact();
    setState(() => _sendingDispatch = true);

    final payload = _buildPayload(kind);

    try {
      await FirebaseFirestore.instance
          .collection('sos_alerts')
          .add(payload)
          .timeout(const Duration(seconds: 6));

      if (!mounted) return;
      setState(() {
        _dispatchesCount++;
        _lastAction = 'أُرسل بلاغ $kind عبر Firebase بنجاح';
        _pushLog('إرسال $kind (Firebase)');
      });
      _toast('تم إرسال $kind');
    } catch (_) {
      if (!mounted) return;
      final localCopy = Map<String, dynamic>.from(payload)..remove('createdAt');
      _pendingMeshPayloads.add(localCopy);
      await _savePersistedMeshQueue();

      var sentViaMesh = false;
      final meshSender = ShieldOfflineDispatcher.instance.offlineMeshSender;
      if (meshSender != null) {
        try {
          sentViaMesh = await meshSender(
            ShieldDispatchRecord(
              kind: kind,
              coords: _coordsText,
              riskScore: _riskScore.round(),
              channel: 'mesh',
              location: _currentLocation(),
            ),
          );
        } catch (_) {}
      }

      if (!mounted) return;
      setState(() {
        _dispatchesCount++;
        _lastAction = sentViaMesh
            ? 'أُرسل $kind عبر Mesh وحُفظ محلياً'
            : 'بلاغ $kind محفوظ محلياً بانتظار المزامنة';
        _pushLog(sentViaMesh ? 'إرسال $kind (Mesh)' : 'حفظ $kind محلياً');
      });
      _toast(sentViaMesh ? 'تم إرسال $kind عبر Mesh' : 'حُفظ في التخزين المحلي');
    } finally {
      if (mounted) setState(() => _sendingDispatch = false);
    }
  }

  Future<void> _syncPendingMeshQueue({bool silent = false}) async {
    if (_syncingQueue || _pendingMeshPayloads.isEmpty) return;
    setState(() => _syncingQueue = true);

    var synced = 0;
    final snapshot = List.from(_pendingMeshPayloads);
    final remaining = [];

    for (final raw in snapshot) {
      if (raw is! Map) continue;
      final item = Map<String, dynamic>.from(raw);
      try {
        item['channel'] = 'mesh_synced';
        item['createdAt'] = FieldValue.serverTimestamp();
        await FirebaseFirestore.instance
            .collection('sos_alerts')
            .add(item)
            .timeout(const Duration(seconds: 6));
        synced++;
      } catch (_) {
        item.remove('createdAt');
        remaining.add(item);
      }
    }

    _pendingMeshPayloads
      ..clear()
      ..addAll(remaining);
    await _savePersistedMeshQueue();

    if (!mounted) return;
    setState(() {
      _syncingQueue = false;
      if (synced > 0) {
        _lastAction = 'تمت مزامنة $synced بلاغ إلى Firebase';
        _pushLog('مزامنة $synced بلاغ');
      }
    });

    if (!silent) {
      _toast(
        synced > 0 ? 'تمت مزامنة $synced بلاغ' : 'الاتصال غير متاح للمزامنة',
      );
    }
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg),
          backgroundColor: _cardDark,
          behavior: SnackBarBehavior.floating,
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final accText =
        _lastAccuracy != null ? '±${_lastAccuracy!.round()}m' : '—';
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _surfaceDark,
          elevation: 0,
          title: const Text(
            'رادار درع الطوارئ',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
          ),
          actions: [
            IconButton(
              tooltip: 'تحديث GPS الحقيقي',
              onPressed: _loadingGps ? null : () => _refreshRealLocation(),
              icon: _loadingGps
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: _accentCyan,
                      ),
                    )
                  : const Icon(Icons.my_location_rounded, color: _accentCyan),
            ),
            IconButton(
              tooltip: 'نسخ الإحداثيات',
              onPressed: () {
                Clipboard.setData(ClipboardData(text: _coordsText));
                _toast('تم نسخ الإحداثيات');
              },
              icon: const Icon(Icons.copy_rounded, color: _accentCyan),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.fromLTRB(14, 12, 14, 24),
          children: [
            _buildHeroStatusCard(),
            const SizedBox(height: 10),
            _buildActionsBar(),
            if (_pendingMeshPayloads.isNotEmpty) ...[
              const SizedBox(height: 10),
              _buildMeshSyncCard(),
            ],
            const SizedBox(height: 12),
            _buildSensorsGrid(accText),
            const SizedBox(height: 12),
            _buildDispatchPacketCard(accText),
            const SizedBox(height: 12),
            _buildPresetsRow(),
            const SizedBox(height: 12),
            _buildTogglesCard(),
            if (_recentLogs.isNotEmpty) ...[
              const SizedBox(height: 12),
              _buildLogsCard(),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildHeroStatusCard() {
    final pct = (_riskScore / 100).clamp(0.0, 1.0);
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _cardDark,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _riskColor.withValues(alpha: 0.65)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: _riskColor.withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  _statusLabel,
                  style: TextStyle(
                    color: _riskColor,
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _lastAction,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 13,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                '${_riskScore.toStringAsFixed(0)}%',
                style: TextStyle(
                  color: _riskColor,
                  fontSize: 20,
                  fontWeight: FontWeight.w900,
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          ClipRRect(
            borderRadius: BorderRadius.circular(99),
            child: LinearProgressIndicator(
              value: pct,
              minHeight: 8,
              backgroundColor: Colors.white12,
              valueColor: AlwaysStoppedAnimation<Color>(_riskColor),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            _plainExplanation,
            style: const TextStyle(color: Colors.white70, fontSize: 12),
          ),
        ],
      ),
    );
  }

  Widget _buildSensorsGrid(String accText) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _cardDark,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'قراءات الاستشعار المباشرة',
            style: TextStyle(
              color: Colors.white70,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 10),
          Row(
            children: [
              _sensorTile(
                Icons.gps_fixed_rounded,
                'GPS',
                _lastLat != null ? accText : 'غير مقروء',
                _lastLat != null ? _safeGreen : _warnAmber,
              ),
              const SizedBox(width: 8),
              _sensorTile(
                Icons.vibration_rounded,
                'التسارع',
                _motionReadingText,
                _accelAvailable ? _accentCyan : Colors.white38,
              ),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              _sensorTile(
                Icons.cloud_done_rounded,
                'المرسلة',
                '$_dispatchesCount بلاغ',
                _accentBlue,
              ),
              const SizedBox(width: 8),
              _sensorTile(
                Icons.sd_storage_rounded,
                'طابور Mesh',
                '${_pendingMeshPayloads.length} معلق',
                _pendingMeshPayloads.isNotEmpty ? _warnAmber : _safeGreen,
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _sensorTile(IconData icon, String title, String val, Color color) {
    return Expanded(
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: _surfaceDark,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: color.withValues(alpha: 0.35)),
        ),
        child: Row(
          children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(color: Colors.white54, fontSize: 10.5),
                  ),
                  Text(
                    val,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: color,
                      fontSize: 12,
                      fontWeight: FontWeight.w800,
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

  Widget _buildActionsBar() {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _sosArmed ? _warnAmber : _dangerRed,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: _sosArmed ? _cancelSos : _startSosCountdown,
                icon: Icon(_sosArmed ? Icons.close_rounded : Icons.sos_rounded),
                label: Text(
                  _sosArmed ? 'إلغاء ($_countdownSecث)' : 'نداء SOS',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _accentBlue,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: _sendingDispatch
                    ? null
                    : () => _dispatchAlert(kind: 'LOCATION'),
                icon: const Icon(Icons.my_location_rounded),
                label: Text(
                  _sendingDispatch ? 'إرسال...' : 'إرسال موقع',
                  style: const TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: _beaconActive ? _warnAmber : _accentCyan,
              side: BorderSide(
                color: _beaconActive
                    ? _warnAmber
                    : _accentCyan.withValues(alpha: 0.6),
              ),
              padding: const EdgeInsets.symmetric(vertical: 11),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(14),
              ),
            ),
            onPressed: _toggleBeacon,
            icon: Icon(
              _beaconActive ? Icons.volume_off_rounded : Icons.campaign_rounded,
            ),
            label: Text(
              _beaconActive
                  ? 'إيقاف الصفارة والفلاش والاهتزاز'
                  : 'تشغيل الصفارة + الفلاش + الاهتزاز',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildDispatchPacketCard(String accText) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _cardDark,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'بيانات البلاغ المرفقة',
            style: TextStyle(
              color: Colors.white70,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 8),
          _rowInfo('المرسل', '$_senderName ($_senderId)'),
          _rowInfo('GPS', '$_coordsText ($accText)'),
          _rowInfo(
            'الأوضاع',
            'الجيب: ${_pocketMode ? "نعم" : "لا"} • DMS العادي: ${_dmsEnabled ? "مفعل" : "متوقف"}',
          ),
        ],
      ),
    );
  }

  Widget _rowInfo(String label, String val) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      child: Row(
        children: [
          SizedBox(
            width: 78,
            child: Text(
              label,
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
          ),
          Expanded(
            child: Text(
              val,
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMeshSyncCard() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color: _warnAmber.withValues(alpha: 0.14),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _warnAmber.withValues(alpha: 0.6)),
      ),
      child: Row(
        children: [
          const Icon(Icons.sync_problem_rounded, color: _warnAmber, size: 20),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'بلاغات معلقة محلياً: ${_pendingMeshPayloads.length}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          TextButton(
            onPressed: _syncingQueue ? null : () => _syncPendingMeshQueue(),
            child: Text(
              _syncingQueue ? 'مزامنة...' : 'مزامنة الآن',
              style: const TextStyle(
                color: _warnAmber,
                fontWeight: FontWeight.w800,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildPresetsRow() {
    return Row(
      children: [
        _presetBtn('آمن', 'safe', _safeGreen),
        const SizedBox(width: 8),
        _presetBtn('مراقبة', 'watch', _warnAmber),
        const SizedBox(width: 8),
        _presetBtn('طوارئ', 'alert', _dangerRed),
      ],
    );
  }

  Widget _presetBtn(String label, String key, Color color) {
    return Expanded(
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          foregroundColor: color,
          side: BorderSide(color: color.withValues(alpha: 0.7)),
          padding: const EdgeInsets.symmetric(vertical: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        onPressed: () => _setPresetLevel(key),
        child: Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
      ),
    );
  }

  Widget _buildTogglesCard() {
    return Container(
      decoration: BoxDecoration(
        color: _cardDark,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        children: [
          SwitchListTile.adaptive(
            value: _pocketMode,
            onChanged: (v) => setState(() => _pocketMode = v),
            activeTrackColor: _accentBlue,
            title: const Text(
              'وضع الجيب والعمل بالخلفية',
              style: TextStyle(color: Colors.white, fontSize: 13.5),
            ),
          ),
          const Divider(height: 1, color: Colors.white10),
          SwitchListTile.adaptive(
            value: _micEnabled,
            onChanged: (v) => setState(() => _micEnabled = v),
            activeTrackColor: _accentBlue,
            title: const Text(
              'تفضيل الميكروفون في البلاغ',
              style: TextStyle(color: Colors.white, fontSize: 13.5),
            ),
          ),
          const Divider(height: 1, color: Colors.white10),
          SwitchListTile.adaptive(
            value: _dmsEnabled,
            onChanged: (v) => setState(() => _dmsEnabled = v),
            activeTrackColor: _accentBlue,
            title: const Text(
              'Dead Man\'s Switch (العادي)',
              style: TextStyle(color: Colors.white, fontSize: 13.5),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildLogsCard() {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: _cardDark,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'آخر العمليات',
            style: TextStyle(
              color: Colors.white70,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
          const SizedBox(height: 6),
          ..._recentLogs.map(
            (line) => Padding(
              padding: const EdgeInsets.symmetric(vertical: 2),
              child: Text(
                '$line',
                style: const TextStyle(color: Colors.white60, fontSize: 11.5),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
