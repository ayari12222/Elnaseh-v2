import 'dart:async';
import 'dart:math';

import 'package:audioplayers/audioplayers.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  static const _bgDark = Color(0xFF121212);
  static const _surfaceDark = Color(0xFF181818);
  static const _cardDark = Color(0xFF1E1E1E);
  static const _accentBlue = Color(0xFF1E88E5);
  static const _accentCyan = Color(0xFF00E5FF);
  static const _safeGreen = Color(0xFF22C55E);
  static const _warnAmber = Color(0xFFF59E0B);
  static const _dangerRed = Color(0xFFEF4444);
  static const _sosSoundAsset = 'war-alarm-sound-long.mp3';

  final AudioPlayer _alarmPlayer = AudioPlayer();
  final Random _rng = Random();

  Timer? _telemetryTimer;
  Timer? _countdownTimer;
  Timer? _flashTimer;
  Timer? _vibrationTimer;

  bool _pocketMode = true;
  bool _micEnabled = true;
  bool _dmsEnabled = false;
  bool _sosArmed = false;
  bool _beaconActive = false;
  bool _torchOn = false;
  bool _torchBusy = false;
  bool _sendingDispatch = false;
  bool _syncingQueue = false;
  int _countdownSec = 0;

  double _dbLevel = 38.0;
  double _accelG = 1.00;
  double _riskScore = 12.0;
  int _dispatchesCount = 0;
  String _statusLabel = 'مستقر';
  String _lastAction = 'المراقبة جاهزة — لا توجد بلاغات نشطة';
  String _coordsText = '35.74212, 10.58485';

  final List _pendingMeshPayloads = [];
  final List _recentLogs = [];

  @override
  void initState() {
    super.initState();
    _telemetryTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!mounted) return;
      setState(() {
        _accelG = 0.97 + _rng.nextDouble() * 0.08;
        _dbLevel = _micEnabled ? (34 + _rng.nextDouble() * 14) : 0.0;
      });
    });
  }

  @override
  void dispose() {
    _telemetryTimer?.cancel();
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

  ShieldDispatchLocation? _parseCoordsLocation() {
    final parts = _coordsText.split(',');
    final lat = parts.isNotEmpty ? double.tryParse(parts[0].trim()) : null;
    final lng = parts.length > 1 ? double.tryParse(parts[1].trim()) : null;
    if (lat == null || lng == null) return null;
    return ShieldDispatchLocation(latitude: lat, longitude: lng, accuracy: 26.0);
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
      _pushLog('تشغيل الصفارة والفلاش');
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
    return {
      'kind': kind,
      'coords': _coordsText,
      'riskScore': _riskScore.round(),
      'dbLevel': _dbLevel.round(),
      'accelG': double.parse(_accelG.toStringAsFixed(2)),
      'pocketMode': _pocketMode,
      'dmsEnabled': _dmsEnabled,
      'userId': _senderId,
      'userName': _senderName,
      'authUid': uid,
      'channel': 'firebase',
      'createdAt': FieldValue.serverTimestamp(),
    };
  }

  Future<void> _dispatchAlert({required String kind}) async {
    if (_sendingDispatch) return;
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
      _pendingMeshPayloads.add(payload);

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
              location: _parseCoordsLocation(),
            ),
          );
        } catch (_) {}
      }

      setState(() {
        _dispatchesCount++;
        _lastAction = sentViaMesh
            ? 'أُرسل بلاغ $kind عبر Mesh مباشرة'
            : 'بلاغ $kind محفوظ في Mesh بانتظار المزامنة';
        _pushLog(sentViaMesh ? 'إرسال $kind (Mesh)' : 'حفظ $kind في Mesh');
      });
      _toast(sentViaMesh ? 'تم إرسال $kind عبر Mesh' : 'حُفظ في طابور Mesh');
    } finally {
      if (mounted) setState(() => _sendingDispatch = false);
    }
  }

  Future<void> _syncPendingMeshQueue() async {
    if (_syncingQueue || _pendingMeshPayloads.isEmpty) return;
    setState(() => _syncingQueue = true);

    var synced = 0;
    final snapshot = List.from(_pendingMeshPayloads);
    final remaining = [];

    for (final raw in snapshot) {
      final item = Map<String, dynamic>.from(raw as Map);
      try {
        item['channel'] = 'mesh_synced';
        item['createdAt'] = FieldValue.serverTimestamp();
        await FirebaseFirestore.instance
            .collection('sos_alerts')
            .add(item)
            .timeout(const Duration(seconds: 6));
        synced++;
      } catch (_) {
        remaining.add(item);
      }
    }

    if (!mounted) return;
    setState(() {
      _pendingMeshPayloads
        ..clear()
        ..addAll(remaining);
      _syncingQueue = false;
      if (synced > 0) {
        _lastAction = 'تمت مزامنة $synced بلاغ من Mesh إلى Firebase';
        _pushLog('مزامنة $synced بلاغ');
      }
    });

    _toast(
      synced > 0 ? 'تمت مزامنة $synced بلاغ' : 'الاتصال غير متاح للمزامنة',
    );
  }

  void _refreshSampleCoords() {
    final lat = (35.73 + _rng.nextDouble() * 0.04).toStringAsFixed(5);
    final lng = (10.57 + _rng.nextDouble() * 0.04).toStringAsFixed(5);
    setState(() {
      _coordsText = '$lat, $lng';
      _pushLog('تحديث الإحداثيات');
    });
    _toast('تم تحديث الإحداثيات');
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
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _surfaceDark,
          elevation: 0,
          title: const Text(
            'درع الطوارئ',
            style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
          ),
          actions: [
            IconButton(
              tooltip: 'تحديث الإحداثيات',
              onPressed: _refreshSampleCoords,
              icon: const Icon(Icons.refresh_rounded, color: _accentCyan),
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
            _buildSummaryCard(),
            const SizedBox(height: 10),
            _buildActionsBar(),
            if (_pendingMeshPayloads.isNotEmpty) ...[
              const SizedBox(height: 10),
              _buildMeshSyncCard(),
            ],
            const SizedBox(height: 12),
            _buildDispatchPacketCard(),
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

  Widget _buildSummaryCard() {
    final pct = (_riskScore / 100).clamp(0.0, 1.0);
    final channelText =
        _pendingMeshPayloads.isNotEmpty ? 'Mesh معلق' : 'Firebase جاهز';
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _cardDark,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: _riskColor.withValues(alpha: 0.55)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: _riskColor.withValues(alpha: 0.16),
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Text(
                  _statusLabel,
                  style: TextStyle(
                    color: _riskColor,
                    fontSize: 12,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                channelText,
                style: const TextStyle(color: _accentCyan, fontSize: 12),
              ),
              const Spacer(),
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
          const SizedBox(height: 8),
          Text(
            _lastAction,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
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
          const SizedBox(height: 10),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              _kv('المرسلة', '$_dispatchesCount'),
              _kv('المعلق Mesh', '${_pendingMeshPayloads.length}'),
              _kv(
                'الصوت',
                _micEnabled ? '${_dbLevel.toStringAsFixed(0)} dB' : 'مغلق',
              ),
              _kv('التسارع', '${_accelG.toStringAsFixed(2)} g'),
            ],
          ),
        ],
      ),
    );
  }

  Widget _kv(String k, String v) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(k, style: const TextStyle(color: Colors.white54, fontSize: 10.5)),
        Text(
          v,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12.5,
            fontWeight: FontWeight.w800,
          ),
        ),
      ],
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

  Widget _buildDispatchPacketCard() {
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
          _rowInfo('الإحداثيات', _coordsText),
          _rowInfo(
            'الأوضاع',
            'الجيب: ${_pocketMode ? "نعم" : "لا"} • DMS: ${_dmsEnabled ? "نعم" : "لا"}',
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
              'بلاغات معلقة في Mesh: ${_pendingMeshPayloads.length}',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          TextButton(
            onPressed: _syncingQueue ? null : _syncPendingMeshQueue,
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
            onChanged: (v) => setState(() {
              _micEnabled = v;
              if (!v) _dbLevel = 0;
            }),
            activeTrackColor: _accentBlue,
            title: const Text(
              'تحليل الصوت عبر الميكروفون',
              style: TextStyle(color: Colors.white, fontSize: 13.5),
            ),
          ),
          const Divider(height: 1, color: Colors.white10),
          SwitchListTile.adaptive(
            value: _dmsEnabled,
            onChanged: (v) => setState(() => _dmsEnabled = v),
            activeTrackColor: _accentBlue,
            title: const Text(
              'DMS الذكي (حركة وسقوط)',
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
