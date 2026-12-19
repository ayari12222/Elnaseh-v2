import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:noise_meter/noise_meter.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vibration/vibration.dart';

/// زر الدرع: بوابة إلزامية لتفعيل الميكروفون قبل الدخول إلى HazardShieldScreen
class ShieldGateButton extends StatefulWidget {
  const ShieldGateButton({
    super.key,
    this.senderId = 'USER',
    this.senderName = 'مستخدم الناصح',
    this.label = 'دخول درع الطوارئ',
  });

  final String senderId;
  final String senderName;
  final String label;

  @override
  State<ShieldGateButton> createState() => _ShieldGateButtonState();
}

class _ShieldGateButtonState extends State<ShieldGateButton> {
  bool _checking = false;

  Future<void> _openShield() async {
    if (_checking) return;
    setState(() => _checking = true);

    try {
      var status = await Permission.microphone.status;
      if (!status.isGranted) {
        status = await Permission.microphone.request();
      }
      if (!mounted) return;

      if (status.isGranted) {
        await Navigator.of(context).push(
          MaterialPageRoute<void>(
            builder: (_) => HazardShieldScreen(
              senderId: widget.senderId,
              senderName: widget.senderName,
            ),
          ),
        );
        return;
      }

      final message = status.isPermanentlyDenied
          ? 'الدخول للدرع مقفل: فعّل إذن الميكروفون من إعدادات الجهاز.'
          : 'لا يمكن فتح الدرع إلا بعد تفعيل الميكروفون لقياس الصوت الحقيقي.';

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(message),
          action: status.isPermanentlyDenied
              ? SnackBarAction(
                  label: 'الإعدادات',
                  onPressed: () {
                    openAppSettings();
                  },
                )
              : null,
        ),
      );
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return ElevatedButton.icon(
      style: ElevatedButton.styleFrom(
        backgroundColor: const Color(0xFFEF4444),
        foregroundColor: Colors.white,
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      ),
      onPressed: _checking ? null : _openShield,
      icon: _checking
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
            )
          : const Icon(Icons.shield_rounded),
      label: Text(
        widget.label,
        style: const TextStyle(fontWeight: FontWeight.w800),
      ),
    );
  }
}

/// شاشة درع الطوارئ الكاملة - الناصح
class HazardShieldScreen extends StatefulWidget {
  const HazardShieldScreen({
    super.key,
    this.senderId = 'USER',
    this.senderName = 'مستخدم الناصح',
  });

  final String senderId;
  final String senderName;

  @override
  State<HazardShieldScreen> createState() => _HazardShieldScreenState();
}

class _HazardShieldScreenState extends State<HazardShieldScreen> {
  static const String _queuePrefsKey = 'elnaseh_pending_sos_queue_v1';

  static const Color _bgDark = Color(0xFF060A11);
  static const Color _cardDark = Color(0xFF0E1624);
  static const Color _surfaceDark = Color(0xFF152136);
  static const Color _accentCyan = Color(0xFF22D3EE);
  static const Color _safeGreen = Color(0xFF22C55E);
  static const Color _warnAmber = Color(0xFFF59E0B);
  static const Color _dangerRed = Color(0xFFEF4444);

  // اشتراكات وحساسات
  StreamSubscription? _accelSub;
  StreamSubscription? _noiseSub;
  Timer? _countdownTimer;
  NoiseMeter? _noiseMeter;

  // حالة القراءات الحقيقية
  bool _micReady = false;
  bool _accelAvailable = false;
  double _liveDb = 0.0;
  double _accelMagnitudeG = 0.0;
  final List<double> _dbHistory = <double>[];

  // الموقع
  double? _lastLat;
  double? _lastLng;
  double? _lastAccuracy;
  DateTime? _lastLocationAt;

  // قواعد التشغيل والعتبات
  bool _autoTriggerEnabled = true;
  bool _dryRunTest = false;
  bool _sawFreeFall = false;
  int _freeFallAtMs = 0;
  int _lastAutoFireMs = 0;
  int _lastUiUpdateMs = 0;

  double _autoDbTrigger = 100.0;
  final double _fallLowG = 0.45;
  final double _fallImpactG = 3.2;
  final double _blastDbTrigger = 110.0;
  final double _blastAccelTrigger = 3.0;

  // حالات العرض والإثبات
  String _fallStateLabel = 'طبيعي';
  String _blastStateLabel = 'لا يوجد';
  String _statusLabel = 'مستقر';
  String _lastAction = 'جاهز للمراقبة الحية';
  String _lastReportText = '';
  String? _lastMapsUrl;
  int _sentCount = 0;
  int _queuedCount = 0;
  final List<String> _logs = <String>[];

  // العد التنازلي والمنارة والإرسال
  bool _sosArmed = false;
  int _countdownSec = 5;
  bool _beaconActive = false;
  bool _sendingDispatch = false;
  bool _flushing = false;
  String _modeTab = 'مراقبة'; // آمن | مراقبة | طوارئ

  @override
  void initState() {
    super.initState();
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    unawaited(_accelSub?.cancel());
    unawaited(_noiseSub?.cancel());
    unawaited(_stopVibrationQuietly());
    super.dispose();
  }

  Future<void> _stopVibrationQuietly() async {
    try {
      await Vibration.cancel();
    } catch (_) {}
  }

  Future<void> _bootstrap() async {
    await _loadPendingQueueCount();
    await _flushPendingQueue();
    await _startAccelStream();
    await _startNoiseStream();
    await _refreshLocation();
  }

  Future<void> _loadPendingQueueCount() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawList = prefs.getStringList(_queuePrefsKey) ?? <String>[];
      if (!mounted) return;
      setState(() => _queuedCount = rawList.length);
    } catch (_) {}
  }

  Future<void> _enqueuePendingPayload(
    Map<String, dynamic> serializablePayload,
  ) async {
    final prefs = await SharedPreferences.getInstance();
    final rawList = prefs.getStringList(_queuePrefsKey) ?? <String>[];
    rawList.add(jsonEncode(serializablePayload));
    await prefs.setStringList(_queuePrefsKey, rawList);
    if (!mounted) return;
    setState(() => _queuedCount = rawList.length);
  }

  Future<void> _flushPendingQueue() async {
    if (_flushing) return;
    _flushing = true;
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawList = prefs.getStringList(_queuePrefsKey) ?? <String>[];
      if (rawList.isEmpty) return;

      final remaining = <String>[];
      int flushed = 0;

      for (final item in rawList) {
        try {
          final decoded = jsonDecode(item);
          if (decoded is Map<String, dynamic>) {
            final doc = Map<String, dynamic>.from(decoded);
            doc['channel'] = 'synced_queue';
            doc['createdAt'] = FieldValue.serverTimestamp();
            await FirebaseFirestore.instance.collection('sos_alerts').add(doc);
            flushed += 1;
          }
        } catch (_) {
          remaining.add(item);
        }
      }

      await prefs.setStringList(_queuePrefsKey, remaining);
      if (!mounted) return;
      setState(() {
        _queuedCount = remaining.length;
        _sentCount += flushed;
        if (flushed > 0) {
          _pushLog('تمت مزامنة $flushed بلاغ معلّق إلى Firebase');
        }
      });
    } catch (_) {
    } finally {
      _flushing = false;
    }
  }

  Future<void> _startAccelStream() async {
    try {
      _accelSub = accelerometerEventStream().listen(
        (AccelerometerEvent event) {
          final totalG = math.sqrt(
                event.x * event.x + event.y * event.y + event.z * event.z,
              ) /
              9.80665;
          _onAccelSample(totalG);
        },
        onError: (_) {
          if (!mounted) return;
          setState(() => _accelAvailable = false);
        },
      );
      if (!mounted) return;
      setState(() => _accelAvailable = true);
    } catch (_) {
      if (!mounted) return;
      setState(() => _accelAvailable = false);
    }
  }

  Future<void> _startNoiseStream() async {
    final status = await Permission.microphone.status;
    if (!status.isGranted) {
      if (!mounted) return;
      setState(() => _micReady = false);
      return;
    }

    try {
      _noiseMeter ??= NoiseMeter();
      _noiseSub = _noiseMeter!.noise.listen(
        (NoiseReading reading) {
          final db = reading.meanDecibel.isFinite
              ? reading.meanDecibel.clamp(0.0, 140.0)
              : 0.0;
          _onDbSample(db);
        },
        onError: (_) {
          if (!mounted) return;
          setState(() => _micReady = false);
        },
      );
    } catch (_) {
      if (!mounted) return;
      setState(() => _micReady = false);
    }
  }

  void _onAccelSample(double totalG) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _accelMagnitudeG = totalG;

    if (totalG < _fallLowG) {
      _sawFreeFall = true;
      _freeFallAtMs = now;
    } else if (_sawFreeFall &&
        (now - _freeFallAtMs) <= 900 &&
        totalG >= _fallImpactG) {
      _sawFreeFall = false;
      _fallStateLabel = 'رصد مبدئي';
      _tryAutoTrigger(
        kind: 'FALL',
        reason:
            'هبوط (< ${_fallLowG}g) ثم صدمة (${totalG.toStringAsFixed(1)}g)',
        nowMs: now,
      );
    } else if (_sawFreeFall && (now - _freeFallAtMs) > 900) {
      _sawFreeFall = false;
    }

    if (_micReady && _liveDb >= _blastDbTrigger && totalG >= _blastAccelTrigger) {
      _blastStateLabel = 'مؤشر ذروة';
      _tryAutoTrigger(
        kind: 'BLAST',
        reason:
            'صوت ${_liveDb.toStringAsFixed(0)} dB + اهتزاز ${totalG.toStringAsFixed(1)} g',
        nowMs: now,
      );
    } else {
      _blastStateLabel = 'لا يوجد';
    }

    if (mounted && now - _lastUiUpdateMs >= 100) {
      _lastUiUpdateMs = now;
      setState(() {});
    }
  }

  void _onDbSample(double db) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _liveDb = db;

    if (!_micReady && mounted) {
      setState(() => _micReady = true);
    }

    _dbHistory.add(db);
    if (_dbHistory.length > 36) _dbHistory.removeAt(0);

    if (db >= _autoDbTrigger) {
      _tryAutoTrigger(
        kind: 'SOS',
        reason:
            'تجاوز عتبة الصوت (${db.toStringAsFixed(0)} / ${_autoDbTrigger.round()} dB)',
        nowMs: now,
      );
    }

    if (mounted && now - _lastUiUpdateMs >= 100) {
      _lastUiUpdateMs = now;
      setState(() {});
    }
  }

  void _tryAutoTrigger({
    required String kind,
    required String reason,
    required int nowMs,
  }) {
    if (!_autoTriggerEnabled || _modeTab == 'آمن') return;
    if (_sosArmed || _sendingDispatch) return;
    if (nowMs - _lastAutoFireMs < 15000) return;
    _lastAutoFireMs = nowMs;

    if (!mounted) return;
    setState(() {
      _modeTab = 'طوارئ';
      _statusLabel = 'تشغيل تلقائي';
      _lastAction = reason;
      _pushLog('تلقائي ($kind): $reason');
    });

    if (_dryRunTest) {
      _toast('وضع الاختبار: تم رصد ($reason) ولم يُرسل بلاغ');
      return;
    }

    _startSosCountdown(kind: kind);
  }

  Future<void> _refreshLocation() async {
    try {
      final enabled = await Geolocator.isLocationServiceEnabled();
      if (!enabled) return;

      var perm = await Geolocator.checkPermission();
      if (perm == LocationPermission.denied) {
        perm = await Geolocator.requestPermission();
      }
      if (perm == LocationPermission.denied ||
          perm == LocationPermission.deniedForever) {
        return;
      }

      final pos = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(accuracy: LocationAccuracy.high),
      );
      if (!mounted) return;
      setState(() {
        _lastLat = pos.latitude;
        _lastLng = pos.longitude;
        _lastAccuracy = pos.accuracy;
        _lastLocationAt = DateTime.now();
      });
    } catch (_) {}
  }

  void _startSosCountdown({String kind = 'SOS'}) {
    _countdownTimer?.cancel();
    final capturedReason = _lastAction == 'جاهز للمراقبة الحية'
        ? 'نداء $kind بعد عدّ تنازلي'
        : _lastAction;

    setState(() {
      _sosArmed = true;
      _countdownSec = 5;
      _statusLabel = 'عدّ تنازلي ($kind)';
      _lastAction = capturedReason;
    });

    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (Timer t) {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_countdownSec <= 1) {
        t.cancel();
        setState(() {
          _sosArmed = false;
          _countdownSec = 5;
        });
        unawaited(_dispatchAlert(kind: kind, reasonOverride: capturedReason));
        unawaited(_activateBeaconIfNeeded());
      } else {
        setState(() => _countdownSec -= 1);
      }
    });
  }

  void _cancelCountdown() {
    _countdownTimer?.cancel();
    setState(() {
      _sosArmed = false;
      _countdownSec = 5;
      _statusLabel = 'أُلغي العد';
      _pushLog('إلغاء العد التنازلي');
    });
  }

  Future<void> _triggerFireAlert() async {
    HapticFeedback.heavyImpact();
    setState(() {
      _modeTab = 'طوارئ';
      _statusLabel = 'بلاغ حريق يدوي';
      _lastAction = 'بلاغ حريق يدوي (بدون حساس دخان في الهاتف)';
      _pushLog('بلاغ حريق يدوي');
    });
    _toast('بلاغ حريق يدوي: لا يوجد حساس دخان في الهاتف');
    await _dispatchAlert(kind: 'FIRE');
    await _activateBeaconIfNeeded();
  }

  Future<void> _activateBeaconIfNeeded() async {
    if (_beaconActive) return;
    setState(() => _beaconActive = true);
    try {
      final hasVib = await Vibration.hasVibrator();
      if (hasVib == true) {
        await Vibration.vibrate(pattern: [0, 600, 300, 600, 300], repeat: 0);
      }
    } catch (_) {}
  }

  Future<void> _toggleBeacon() async {
    final next = !_beaconActive;
    setState(() => _beaconActive = next);
    if (next) {
      await _activateBeaconIfNeeded();
    } else {
      await _stopVibrationQuietly();
    }
  }

  String _coordsText() {
    if (_lastLat == null || _lastLng == null) return 'غير محدد';
    return '${_lastLat!.toStringAsFixed(5)}, ${_lastLng!.toStringAsFixed(5)}';
  }

  String _summaryMessageAr(String kind, String reason) {
    final gps = (_lastLat != null && _lastLng != null)
        ? '${_coordsText()} (±${(_lastAccuracy ?? 0).round()}m)'
        : 'غير محدد';
    final accel = _accelAvailable
        ? '${_accelMagnitudeG.toStringAsFixed(2)} g'
        : 'غير متاح';
    final sound = _micReady ? '${_liveDb.toStringAsFixed(0)} dB' : 'غير مفعل';

    switch (kind) {
      case 'FIRE':
        return 'بلاغ حريق (يدوي - بدون حساس دخان) من ${widget.senderName} (${widget.senderId}). الموقع: $gps. الحركة: $accel. الصوت: $sound.';
      case 'FALL':
        return 'تنبيه سقوط (رصد مبدئي: هبوط ثم صدمة) من ${widget.senderName} (${widget.senderId}). السبب: $reason. الموقع: $gps. الحركة: $accel. الصوت: $sound.';
      case 'BLAST':
        return 'مؤشر ذروة صوتية/اهتزازية (رصد مبدئي) من ${widget.senderName} (${widget.senderId}). السبب: $reason. الموقع: $gps. الحركة: $accel. الصوت: $sound.';
      case 'SOS':
        return 'نداء استغاثة SOS من ${widget.senderName} (${widget.senderId}). السبب: $reason. الموقع: $gps. الحركة: $accel. الصوت: $sound.';
      default:
        return 'تحديث موقع من ${widget.senderName} (${widget.senderId}). الموقع: $gps. الحركة: $accel. الصوت: $sound.';
    }
  }

  String _transparencyNote(String kind) {
    switch (kind) {
      case 'FIRE':
        return 'يدوي: لا يملك الهاتف حساس دخان أو حرارة حقيقياً.';
      case 'FALL':
        return 'رصد مبدئي عبر التسارع (هبوط + صدمة)؛ أداة مساعدة وليست بديلاً عن الطوارئ.';
      case 'BLAST':
        return 'مؤشر تزامن صوتي/حركي وليس تشخيصاً جازماً لانفجار.';
      default:
        return 'أداة مساعدة وليست بديلاً عن الطوارئ الرسمية.';
    }
  }

  Future<void> _dispatchAlert({
    required String kind,
    String? reasonOverride,
  }) async {
    if (_sendingDispatch) return;
    setState(() => _sendingDispatch = true);

    final reason = reasonOverride ?? _lastAction;
    await _refreshLocation();
    final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
    final hasCoords = _lastLat != null && _lastLng != null;
    final mapsUrl = hasCoords
        ? 'https://maps.google.com/?q=${_lastLat!.toStringAsFixed(6)},${_lastLng!.toStringAsFixed(6)}'
        : null;
    final messageAr = _summaryMessageAr(kind, reason);

    final serializablePayload = <String, dynamic>{
      'kind': kind,
      'messageAr': messageAr,
      'coords': _coordsText(),
      'location': hasCoords
          ? {'lat': _lastLat, 'lng': _lastLng, 'accuracy': _lastAccuracy}
          : null,
      'mapsUrl': mapsUrl,
      'gpsAccuracyMeters': _lastAccuracy,
      'locationCapturedAtIso': _lastLocationAt?.toIso8601String(),
      'accelMagnitudeG': _accelAvailable
          ? double.parse(_accelMagnitudeG.toStringAsFixed(2))
          : null,
      'soundDb': _micReady ? double.parse(_liveDb.toStringAsFixed(1)) : null,
      'triggerReason': reason,
      'transparencyNote': _transparencyNote(kind),
      'userId': widget.senderId,
      'userName': widget.senderName,
      'authUid': uid,
      'channel': 'firebase',
      'queuedAtIso': DateTime.now().toIso8601String(),
    };

    final firestorePayload = <String, dynamic>{
      ...serializablePayload,
      'createdAt': FieldValue.serverTimestamp(),
    };

    try {
      await FirebaseFirestore.instance.collection('sos_alerts').add(firestorePayload);
      if (!mounted) return;
      setState(() {
        _sentCount += 1;
        _lastReportText = messageAr;
        _lastMapsUrl = mapsUrl;
        _statusLabel = 'تم الإرسال';
        _pushLog('أُرسل $kind إلى Firebase');
      });
      _toast('تم إرسال بلاغ $kind بنجاح');
      await _flushPendingQueue();
    } catch (_) {
      await _enqueuePendingPayload(serializablePayload);
      if (!mounted) return;
      setState(() {
        _lastReportText = messageAr;
        _lastMapsUrl = mapsUrl;
        _statusLabel = 'محفوظ محلياً';
        _pushLog('حُفظ $kind محلياً للمزامنة');
      });
      _toast('لا يوجد اتصال — حُفظ البلاغ محلياً');
    } finally {
      if (mounted) setState(() => _sendingDispatch = false);
    }
  }

  void _pushLog(String entry) {
    final now = TimeOfDay.now();
    final stamp =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    _logs.insert(0, '[$stamp] $entry');
    if (_logs.length > 8) _logs.removeLast();
  }

  void _toast(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), duration: const Duration(seconds: 2)),
    );
  }

  @override
  Widget build(BuildContext context) {
    final remainingDb = math.max(0.0, _autoDbTrigger - _liveDb);

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _bgDark,
          surfaceTintColor: Colors.transparent,
          title: const Text(
            'الناصح • درع الطوارئ الحي',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
          ),
          actions: [
            IconButton(
              tooltip: 'مزامنة الطابور',
              onPressed: _flushPendingQueue,
              icon: const Icon(Icons.sync_rounded, color: _safeGreen),
            ),
            IconButton(
              tooltip: 'تحديث الموقع',
              onPressed: _refreshLocation,
              icon: const Icon(Icons.my_location_rounded, color: _accentCyan),
            ),
          ],
        ),
        body: SafeArea(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(14, 6, 14, 28),
            children: [
              _buildRuleBanner(),
              const SizedBox(height: 12),
              _buildLivePulseCard(remainingDb),
              const SizedBox(height: 12),
              _buildMetricsGrid(),
              const SizedBox(height: 12),
              _buildThresholdsAndControls(),
              const SizedBox(height: 12),
              _buildActionsSection(),
              const SizedBox(height: 12),
              _buildProofReceiptCard(),
              const SizedBox(height: 12),
              _buildModeSelector(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRuleBanner() {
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
          Row(
            children: [
              Icon(
                _dryRunTest ? Icons.science_rounded : Icons.verified_user_rounded,
                size: 18,
                color: _dryRunTest ? _warnAmber : _safeGreen,
              ),
              const SizedBox(width: 6),
              Text(
                _dryRunTest
                    ? 'وضع الاختبار نشط: لا يُرسل بلاغاً لـ Firebase'
                    : 'وضع التشغيل الفعلي: يرسل لـ Firebase أو يحفظ محلياً',
                style: TextStyle(
                  color: _dryRunTest ? _warnAmber : _safeGreen,
                  fontWeight: FontWeight.w800,
                  fontSize: 12.5,
                ),
              ),
            ],
          ),
          const SizedBox(height: 6),
          Text(
            'متى يعمل تلقائياً؟ إذا وصل الصوت إلى ${_autoDbTrigger.round()} dB، أو سقوط (هبوط < $_fallLowG g ثم صدمة > $_fallImpactG g)، أو ذروة (>= ${_blastDbTrigger.round()} dB مع اهتزاز >= ${_blastAccelTrigger.toStringAsFixed(1)} g).',
            style: const TextStyle(color: Colors.white70, fontSize: 11.5, height: 1.4),
          ),
          const SizedBox(height: 4),
          const Text(
            'تنبيه شفافية: أداة مساعدة وليست بديلاً عن الطوارئ الرسمية؛ الهاتف لا يملك حساس دخان.',
            style: TextStyle(color: Colors.white54, fontSize: 11),
          ),
        ],
      ),
    );
  }

  Widget _buildLivePulseCard(double remainingDb) {
    final ratio = (_liveDb / _autoDbTrigger).clamp(0.0, 1.0);
    final ringColor = _sosArmed
        ? _dangerRed
        : ratio >= 0.85
            ? _warnAmber
            : _accentCyan;

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [Color(0xFF111C2E), Color(0xFF0B121D)],
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: ringColor.withValues(alpha: 0.45)),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 96,
            height: 96,
            child: Stack(
              alignment: Alignment.center,
              children: [
                SizedBox(
                  width: 92,
                  height: 92,
                  child: CircularProgressIndicator(
                    value: _sosArmed ? 1.0 : ratio,
                    strokeWidth: 8,
                    color: ringColor,
                    backgroundColor: Colors.white12,
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _sosArmed
                          ? '$_countdownSec'
                          : (_micReady ? '${_liveDb.round()}' : '--'),
                      style: TextStyle(
                        color: ringColor,
                        fontSize: 24,
                        fontWeight: FontWeight.w900,
                      ),
                    ),
                    Text(
                      _sosArmed ? 'ثانية' : 'dB',
                      style: const TextStyle(color: Colors.white60, fontSize: 11),
                    ),
                  ],
                ),
              ],
            ),
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  _sosArmed
                      ? 'سيُرسل النداء خلال $_countdownSec ثوانٍ'
                      : (_micReady
                          ? 'متبقي ${remainingDb.round()} dB للتشغيل التلقائي'
                          : 'الميكروفون غير مفعّل'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                  ),
                ),
                const SizedBox(height: 6),
                SizedBox(
                  height: 36,
                  width: double.infinity,
                  child: CustomPaint(
                    painter: _WaveformPainter(samples: _dbHistory, color: ringColor),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'الحالة: $_statusLabel • GPS: ${_coordsText()}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white60, fontSize: 11),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMetricsGrid() {
    return GridView.count(
      crossAxisCount: 2,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      mainAxisSpacing: 8,
      crossAxisSpacing: 8,
      childAspectRatio: 1.85,
      children: [
        _metricTile(
          title: 'الصوت (مباشر)',
          value: _micReady ? '${_liveDb.toStringAsFixed(0)} dB' : 'إذن مطلوب',
          color: _liveDb >= _autoDbTrigger ? _dangerRed : _accentCyan,
        ),
        _metricTile(
          title: 'الاهتزاز (مباشر)',
          value: _accelAvailable
              ? '${_accelMagnitudeG.toStringAsFixed(2)} g'
              : 'غير متاح',
          color: _accelMagnitudeG >= _blastAccelTrigger ? _warnAmber : _safeGreen,
        ),
        _metricTile(
          title: 'السقوط (مبدئي)',
          value: _fallStateLabel,
          color: _fallStateLabel == 'طبيعي' ? _safeGreen : _dangerRed,
        ),
        _metricTile(
          title: 'الذروة / الانفجار',
          value: _blastStateLabel,
          color: _blastStateLabel == 'لا يوجد' ? Colors.white70 : _dangerRed,
        ),
      ],
    );
  }

  Widget _metricTile({
    required String title,
    required String value,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _surfaceDark,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Text(title, style: const TextStyle(color: Colors.white60, fontSize: 11)),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(color: color, fontSize: 15, fontWeight: FontWeight.w900),
          ),
        ],
      ),
    );
  }

  Widget _buildThresholdsAndControls() {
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
          Row(
            children: [
              const Expanded(
                child: Text(
                  'عتبة الصوت للتشغيل التلقائي',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w700,
                    fontSize: 12.5,
                  ),
                ),
              ),
              for (final db in const [90.0, 100.0, 110.0])
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: ChoiceChip(
                    label: Text('${db.round()}'),
                    selected: (_autoDbTrigger - db).abs() < 0.1,
                    onSelected: (_) => setState(() => _autoDbTrigger = db),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 6),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'التشغيل التلقائي',
              style: TextStyle(color: Colors.white, fontSize: 13),
            ),
            value: _autoTriggerEnabled,
            onChanged: (v) => setState(() => _autoTriggerEnabled = v),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'وضع الاختبار (بدون إرسال)',
              style: TextStyle(color: Colors.white, fontSize: 13),
            ),
            value: _dryRunTest,
            onChanged: (v) => setState(() => _dryRunTest = v),
          ),
        ],
      ),
    );
  }

  Widget _buildActionsSection() {
    return Column(
      children: [
        Row(
          children: [
            Expanded(
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _sosArmed ? Colors.white24 : _dangerRed,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: _sendingDispatch
                    ? null
                    : (_sosArmed
                        ? _cancelCountdown
                        : () => _startSosCountdown(kind: 'SOS')),
                icon: Icon(_sosArmed ? Icons.close_rounded : Icons.sos_rounded),
                label: Text(
                  _sosArmed ? 'إلغاء ($_countdownSec)' : 'نداء SOS',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton.icon(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _surfaceDark,
                  foregroundColor: _accentCyan,
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: _sendingDispatch
                    ? null
                    : () => _dispatchAlert(kind: 'LOCATION'),
                icon: const Icon(Icons.location_on_rounded),
                label: const Text(
                  'إرسال موقع',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: ElevatedButton.icon(
            style: ElevatedButton.styleFrom(
              backgroundColor: _warnAmber,
              foregroundColor: Colors.black,
              padding: const EdgeInsets.symmetric(vertical: 12),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: _sendingDispatch ? null : _triggerFireAlert,
            icon: const Icon(Icons.local_fire_department_rounded),
            label: const Text(
              'بلاغ حريق (يدوي + موقع + منارة)',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: OutlinedButton.icon(
            style: OutlinedButton.styleFrom(
              foregroundColor: _beaconActive ? _dangerRed : Colors.white,
              side: BorderSide(color: _beaconActive ? _dangerRed : Colors.white24),
              padding: const EdgeInsets.symmetric(vertical: 11),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: _toggleBeacon,
            icon: Icon(
              _beaconActive
                  ? Icons.notifications_active_rounded
                  : Icons.notifications_none_rounded,
            ),
            label: Text(
              _beaconActive ? 'إيقاف المنارة والاهتزاز' : 'تشغيل المنارة والاهتزاز',
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildProofReceiptCard() {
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
          Row(
            children: [
              Text(
                'المرسل: $_sentCount • المعلق: $_queuedCount',
                style: const TextStyle(
                  color: _accentCyan,
                  fontWeight: FontWeight.w800,
                  fontSize: 12,
                ),
              ),
              const Spacer(),
              if (_lastReportText.isNotEmpty)
                TextButton(
                  onPressed: () {
                    final text = _lastMapsUrl == null
                        ? _lastReportText
                        : '$_lastReportText\n$_lastMapsUrl';
                    Clipboard.setData(ClipboardData(text: text));
                    _toast('تم نسخ التقرير');
                  },
                  child: const Text('نسخ التقرير'),
                ),
            ],
          ),
          Text(
            _lastReportText.isEmpty
                ? 'لم يُرسل بلاغ بعد في هذه الجلسة.'
                : _lastReportText,
            style: const TextStyle(color: Colors.white70, fontSize: 11.5, height: 1.4),
          ),
          if (_logs.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final line in _logs.take(3))
              Text(line, style: const TextStyle(color: Colors.white54, fontSize: 11)),
          ],
        ],
      ),
    );
  }

  Widget _buildModeSelector() {
    return SegmentedButton<String>(
      segments: const [
        ButtonSegment(value: 'آمن', label: Text('آمن')),
        ButtonSegment(value: 'مراقبة', label: Text('مراقبة')),
        ButtonSegment(value: 'طوارئ', label: Text('طوارئ')),
      ],
      selected: <String>{_modeTab},
      onSelectionChanged: (Set<String> s) {
        setState(() {
          _modeTab = s.first;
          _autoTriggerEnabled = _modeTab != 'آمن';
        });
      },
    );
  }
}

class _WaveformPainter extends CustomPainter {
  _WaveformPainter({required this.samples, required this.color});

  final List<double> samples;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 2.0
      ..style = PaintingStyle.stroke;

    if (samples.length < 2) {
      canvas.drawLine(
        Offset(0, size.height),
        Offset(size.width, size.height),
        paint..color = Colors.white24,
      );
      return;
    }

    final path = Path();
    for (int i = 0; i < samples.length; i++) {
      final x = (i / (samples.length - 1)) * size.width;
      final norm = (samples[i] / 120.0).clamp(0.0, 1.0);
      final y = size.height - (norm * (size.height - 4)) - 2;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(path, paint);
  }

  @override
  bool shouldRepaint(covariant _WaveformPainter oldDelegate) => true;
}
