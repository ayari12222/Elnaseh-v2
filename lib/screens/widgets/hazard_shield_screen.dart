import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:geolocator/geolocator.dart';
import 'package:noise_meter/noise_meter.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torch_light/torch_light.dart';
import 'package:vibration/vibration.dart';

// ============================================================================
// نموذج منطق الرصد (قابل للاختبار بدون واجهة)
// ============================================================================
class ShieldDetector {
  ShieldDetector({
    this.fallLowG = 0.45,
    this.fallImpactG = 3.2,
    this.fallWindowMs = 900,
    this.blastDbTrigger = 110.0,
    this.blastAccelTrigger = 3.0,
    this.labelHoldMs = 4000,
  });

  final double fallLowG;
  final double fallImpactG;
  final int fallWindowMs;
  final double blastDbTrigger;
  final double blastAccelTrigger;
  final int labelHoldMs;

  bool _sawFreeFall = false;
  int _freeFallAtMs = 0;
  int _lastFallAlertAtMs = 0;
  int _lastBlastAlertAtMs = 0;

  String fallStateLabel = 'طبيعي';
  String blastStateLabel = 'لا يوجد';

  ({String kind, String reason})? onAccel({
    required double totalG,
    required double liveDb,
    required bool micReady,
    required int nowMs,
  }) {
    decayLabelsIfNeeded(nowMs);

    // 1) رصد سقوط مبدئي: هبوط حر ثم صدمة
    if (totalG < fallLowG) {
      _sawFreeFall = true;
      _freeFallAtMs = nowMs;
    } else if (_sawFreeFall &&
        (nowMs - _freeFallAtMs) <= fallWindowMs &&
        totalG >= fallImpactG) {
      _sawFreeFall = false;
      _lastFallAlertAtMs = nowMs;
      fallStateLabel = 'رصد مبدئي';
      return (
        kind: 'FALL',
        reason:
            'هبوط (< ${fallLowG}g) ثم صدمة (${totalG.toStringAsFixed(1)}g)',
      );
    } else if (_sawFreeFall && (nowMs - _freeFallAtMs) > fallWindowMs) {
      _sawFreeFall = false;
    }

    // 2) مؤشر ذروة صوتية/حركية (وليس تشخيصاً جازماً لانفجار)
    if (micReady && liveDb >= blastDbTrigger && totalG >= blastAccelTrigger) {
      _lastBlastAlertAtMs = nowMs;
      blastStateLabel = 'ذروة محتملة';
      return (
        kind: 'BLAST',
        reason:
            'صوت ${liveDb.toStringAsFixed(0)} dB + اهتزاز ${totalG.toStringAsFixed(1)} g',
      );
    }

    return null;
  }

  void decayLabelsIfNeeded(int nowMs) {
    if (_sawFreeFall && (nowMs - _freeFallAtMs) > fallWindowMs) {
      _sawFreeFall = false;
    }
    if (_lastFallAlertAtMs > 0 && (nowMs - _lastFallAlertAtMs) > labelHoldMs) {
      fallStateLabel = 'طبيعي';
      _lastFallAlertAtMs = 0;
    }
    if (_lastBlastAlertAtMs > 0 &&
        (nowMs - _lastBlastAlertAtMs) > labelHoldMs) {
      blastStateLabel = 'لا يوجد';
      _lastBlastAlertAtMs = 0;
    }
  }

  void reset() {
    _sawFreeFall = false;
    _freeFallAtMs = 0;
    _lastFallAlertAtMs = 0;
    _lastBlastAlertAtMs = 0;
    fallStateLabel = 'طبيعي';
    blastStateLabel = 'لا يوجد';
  }
}

// ============================================================================
// زر الدرع: بوابة إلزامية لإذن الميكروفون
// ============================================================================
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
              micAlreadyGranted: true,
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
          backgroundColor: const Color(0xFF152136),
          behavior: SnackBarBehavior.floating,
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
              child:
                  CircularProgressIndicator(strokeWidth: 2, color: Colors.white),
            )
          : const Icon(Icons.shield_rounded),
      label: Text(
        widget.label,
        style: const TextStyle(fontWeight: FontWeight.w800),
      ),
    );
  }
}

// ============================================================================
// نمط التشغيل
// ============================================================================
enum ShieldMode {
  safe('آمن'),
  monitoring('مراقبة'),
  emergency('طوارئ');

  const ShieldMode(this.label);
  final String label;
}

// ============================================================================
// شاشة درع الطوارئ
// ============================================================================
class HazardShieldScreen extends StatefulWidget {
  const HazardShieldScreen({
    super.key,
    this.senderId = 'USER',
    this.senderName = 'مستخدم الناصح',
    this.micAlreadyGranted = false,
  });

  final String senderId;
  final String senderName;
  final bool micAlreadyGranted;

  @override
  State<HazardShieldScreen> createState() => _HazardShieldScreenState();
}

class _HazardShieldScreenState extends State<HazardShieldScreen>
    with WidgetsBindingObserver {
  static const String _queuePrefsKey = 'elnaseh_pending_sos_queue_v1';
  static const String _sirenAssetPath = 'war-alarm-sound-long.mp3';

  static const Color _bgDark = Color(0xFF060A11);
  static const Color _cardDark = Color(0xFF0E1624);
  static const Color _surfaceDark = Color(0xFF152136);
  static const Color _accentCyan = Color(0xFF22D3EE);
  static const Color _safeGreen = Color(0xFF22C55E);
  static const Color _warnAmber = Color(0xFFF59E0B);
  static const Color _dangerRed = Color(0xFFEF4444);

  // Notifiers للقراءات والمنحنيات الحية
  final ValueNotifier<double> _dbNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<double> _accelNotifier = ValueNotifier<double>(0.0);
  final ValueNotifier<List<double>> _dbHistoryNotifier =
      ValueNotifier<List<double>>(<double>[]);
  final ValueNotifier<List<double>> _accelHistoryNotifier =
      ValueNotifier<List<double>>(<double>[]);
  final ValueNotifier<List<double>> _fallHistoryNotifier =
      ValueNotifier<List<double>>(<double>[]);
  final ValueNotifier<String> _fallLabelNotifier =
      ValueNotifier<String>('طبيعي');
  final ValueNotifier<String> _blastLabelNotifier =
      ValueNotifier<String>('لا يوجد');

  // الاشتراكات والمؤقتات
  StreamSubscription<AccelerometerEvent>? _accelSub;
  StreamSubscription<NoiseReading>? _noiseSub;
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;
  Timer? _countdownTimer;
  Timer? _micReadyTimeout;
  Timer? _beaconTimer;
  NoiseMeter? _noiseMeter;
  AudioPlayer? _beaconPlayer;
  final ShieldDetector _detector = ShieldDetector();

  // الحالة
  bool _micReady = false;
  bool _accelAvailable = false;
  double _liveDb = 0.0;
  double _accelMagnitudeG = 0.0;
  bool _bootstrapped = false;
  bool _torchOn = false;
  bool _soundPlaying = false;

  // الموقع
  double? _lastLat;
  double? _lastLng;
  double? _lastAccuracy;
  DateTime? _lastLocationAt;

  // الإعدادات
  bool _autoTriggerEnabled = true;
  bool _dryRunTest = false;
  double _autoDbTrigger = 100.0;
  int _lastAutoFireMs = 0;

  // العرض
  String _statusLabel = 'مستقر';
  String _lastAction = 'جاهز للمراقبة الحية';
  String _lastReportText = '';
  String? _lastMapsUrl;
  int _sentCount = 0;
  int _queuedCount = 0;
  final List<String> _logs = <String>[];

  // SOS / منارة
  bool _sosArmed = false;
  int _countdownSec = 5;
  bool _beaconActive = false;
  bool _sendingDispatch = false;
  bool _flushing = false;
  ShieldMode _mode = ShieldMode.monitoring;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _micReady = widget.micAlreadyGranted;
    unawaited(_bootstrap());
  }

  @override
  void dispose() {
    if (_sosArmed) {
      _pushLog('تحذير: أُغلقت الشاشة أثناء العد التنازلي — أُلغي الإرسال');
    }
    WidgetsBinding.instance.removeObserver(this);
    _countdownTimer?.cancel();
    _micReadyTimeout?.cancel();
    _beaconTimer?.cancel();
    unawaited(_accelSub?.cancel());
    unawaited(_noiseSub?.cancel());
    unawaited(_connectivitySub?.cancel());
    unawaited(_stopNoiseMeterQuietly());
    unawaited(_stopVibrationQuietly());
    unawaited(_stopTorchQuietly());
    unawaited(_stopBeaconAudioQuietly());
    _dbNotifier.dispose();
    _accelNotifier.dispose();
    _dbHistoryNotifier.dispose();
    _accelHistoryNotifier.dispose();
    _fallHistoryNotifier.dispose();
    _fallLabelNotifier.dispose();
    _blastLabelNotifier.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!_bootstrapped) return;
    if (state == AppLifecycleState.paused) {
      unawaited(_pauseSensors());
    } else if (state == AppLifecycleState.resumed) {
      unawaited(_resumeSensors());
    }
  }

  Future<void> _stopNoiseMeterQuietly() async {
    try {
      await _noiseSub?.cancel();
      _noiseSub = null;
    } catch (_) {}
  }

  Future<void> _pauseSensors() async {
    await _accelSub?.cancel();
    _accelSub = null;
    await _stopNoiseMeterQuietly();
    _noiseMeter = null;
    if (mounted) {
      setState(() {
        _accelAvailable = false;
        _micReady = false;
      });
    }
  }

  Future<void> _resumeSensors() async {
    await _startAccelStream();
    await _startNoiseStream();
  }

  Future<void> _stopVibrationQuietly() async {
    try {
      await Vibration.cancel();
    } catch (_) {}
  }

  Future<void> _startVibrationPulse() async {
    try {
      final hasVib = await Vibration.hasVibrator();
      if (hasVib == true) {
        final hasAmp = await Vibration.hasAmplitudeControl() ?? false;
        if (hasAmp) {
          await Vibration.vibrate(
            pattern: [0, 700, 250, 700, 250],
            intensities: [0, 255, 0, 255, 0],
            repeat: 1,
          );
        } else {
          await Vibration.vibrate(
            pattern: [0, 700, 250, 700, 250],
            repeat: 1,
          );
        }
        return;
      }
    } catch (_) {}

    try {
      await HapticFeedback.vibrate();
    } catch (_) {}
  }

  Future<void> _startTorchQuietly() async {
    try {
      await TorchLight.enableTorch();
      _torchOn = true;
    } catch (_) {
      _torchOn = false;
    }
  }

  Future<void> _stopTorchQuietly() async {
    _beaconTimer?.cancel();
    _beaconTimer = null;
    if (!_torchOn) return;
    try {
      await TorchLight.disableTorch();
    } catch (_) {}
    _torchOn = false;
  }

  Future<void> _startBeaconAudioQuietly() async {
    try {
      _beaconPlayer ??= AudioPlayer();
      await _beaconPlayer!.setAudioContext(
        AudioContext(
          android: const AudioContextAndroid(
            isSpeakerphoneOn: true,
            stayAwake: true,
            contentType: AndroidContentType.sonification,
            usageType: AndroidUsageType.alarm,
            audioFocus: AndroidAudioFocus.gainTransientExclusive,
          ),
        ),
      );
      await _beaconPlayer!.setReleaseMode(ReleaseMode.loop);
      await _beaconPlayer!.setVolume(1.0);
      await _beaconPlayer!.stop();
      await _beaconPlayer!.play(AssetSource(_sirenAssetPath));
      _soundPlaying = true;
    } catch (e) {
      _soundPlaying = false;
      if (mounted) {
        setState(() => _pushLog('تعذر تشغيل ملف الصوت: $e'));
      }
      try {
        await SystemSound.play(SystemSoundType.alert);
      } catch (_) {}
    }
  }

  Future<void> _stopBeaconAudioQuietly() async {
    try {
      await _beaconPlayer?.stop();
    } catch (_) {}
    _soundPlaying = false;
    try {
      await _beaconPlayer?.dispose();
    } catch (_) {}
    _beaconPlayer = null;
  }

  Future<void> _bootstrap() async {
    try {
      await _loadPendingQueueCount();
    } catch (_) {}
    try {
      await _flushPendingQueue();
    } catch (_) {}
    try {
      await _startAccelStream();
    } catch (_) {}
    try {
      await _startNoiseStream();
    } catch (_) {}
    try {
      await _startConnectivityListener();
    } catch (_) {}
    try {
      await _refreshLocation();
    } catch (_) {}
    _bootstrapped = true;
  }

  Future<void> _startConnectivityListener() async {
    try {
      _connectivitySub = Connectivity().onConnectivityChanged.listen(
        (List<ConnectivityResult> results) {
          final hasNet = results.any((r) => r != ConnectivityResult.none);
          if (hasNet && _queuedCount > 0) {
            unawaited(_flushPendingQueue());
          }
        },
        onError: (_) {},
      );
    } catch (_) {}
  }

  // ---------- الطابور ----------
  Future<void> _loadPendingQueueCount() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawList = prefs.getStringList(_queuePrefsKey) ?? <String>[];
      if (!mounted) return;
      setState(() => _queuedCount = rawList.length);
    } catch (_) {}
  }

  Future<void> _enqueuePendingPayload(
      Map<String, dynamic> serializablePayload) async {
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
      try {
        final results = await Connectivity().checkConnectivity();
        final hasNet = results.any((r) => r != ConnectivityResult.none);
        if (!hasNet) return;
      } catch (_) {
        return;
      }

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
            doc['channel'] = 'synced_friends';
            doc['createdAt'] = FieldValue.serverTimestamp();
            await FirebaseFirestore.instance
                .collection('sos_alerts')
                .add(doc);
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
          _pushLog('تم إرسال $flushed بلاغ مؤجل إلى أصدقائك');
        }
      });
    } catch (_) {
    } finally {
      _flushing = false;
    }
  }

  // ---------- مستشعر التسارع ----------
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
        onError: (Object _) {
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

  // ---------- الميكروفون (تفعيل تلقائي عند فتح الشاشة) ----------
  Future<void> _startNoiseStream() async {
    var granted = widget.micAlreadyGranted ||
        (await Permission.microphone.status).isGranted;
    if (!granted) {
      final status = await Permission.microphone.request();
      granted = status.isGranted;
      if (!granted) {
        if (!mounted) return;
        setState(() => _micReady = false);
        _toast(
          status.isPermanentlyDenied
              ? 'إذن الميكروفون مرفوض نهائياً — فعّله من إعدادات التطبيق'
              : 'الميكروفون غير مفعّل — اسمح بالوصول لقياس الصوت',
        );
        return;
      }
    }

    try {
      await _stopNoiseMeterQuietly();
      _noiseMeter = NoiseMeter();
      _noiseSub = _noiseMeter!.noise.listen(
        (NoiseReading reading) {
          final db = reading.meanDecibel.isFinite
              ? reading.meanDecibel.clamp(0.0, 140.0)
              : 0.0;
          _onDbSample(db);
        },
        onError: (Object _) {
          if (!mounted) return;
          setState(() => _micReady = false);
        },
        cancelOnError: false,
      );

      _micReadyTimeout?.cancel();
      _micReadyTimeout = Timer(const Duration(seconds: 3), () {
        if (mounted && !_micReady) {
          _pushLog('بانتظار أول قراءة حية من الميكروفون');
        }
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _micReady = false);
    }
  }

  void _onAccelSample(double totalG) {
    _accelMagnitudeG = totalG;
    _accelNotifier.value = totalG;

    final accelHist = List<double>.from(_accelHistoryNotifier.value)
      ..add(totalG.clamp(0.0, 6.0));
    if (accelHist.length > 36) accelHist.removeAt(0);
    _accelHistoryNotifier.value = accelHist;

    final fallHist = List<double>.from(_fallHistoryNotifier.value)
      ..add(totalG.clamp(0.0, 4.5));
    if (fallHist.length > 36) fallHist.removeAt(0);
    _fallHistoryNotifier.value = fallHist;

    final now = DateTime.now().millisecondsSinceEpoch;
    final detection = _detector.onAccel(
      totalG: totalG,
      liveDb: _liveDb,
      micReady: _micReady,
      nowMs: now,
    );

    if (_detector.fallStateLabel != _fallLabelNotifier.value) {
      _fallLabelNotifier.value = _detector.fallStateLabel;
    }
    if (_detector.blastStateLabel != _blastLabelNotifier.value) {
      _blastLabelNotifier.value = _detector.blastStateLabel;
    }

    if (detection != null) {
      _tryAutoTrigger(
        kind: detection.kind,
        reason: detection.reason,
        nowMs: now,
      );
    }
  }

  void _onDbSample(double db) {
    final now = DateTime.now().millisecondsSinceEpoch;
    _liveDb = db;
    _dbNotifier.value = db;

    if (!_micReady && mounted) {
      setState(() => _micReady = true);
    }

    final history = List<double>.from(_dbHistoryNotifier.value)..add(db);
    if (history.length > 36) history.removeAt(0);
    _dbHistoryNotifier.value = history;

    if (db >= _autoDbTrigger) {
      _tryAutoTrigger(
        kind: 'SOS',
        reason:
            'تجاوز مستوى الصوت (${db.toStringAsFixed(0)} / ${_autoDbTrigger.round()} dB)',
        nowMs: now,
      );
    }
  }

  void _tryAutoTrigger({
    required String kind,
    required String reason,
    required int nowMs,
  }) {
    if (!_autoTriggerEnabled) return;
    if (_mode == ShieldMode.safe) return;
    if (_sosArmed || _sendingDispatch) return;
    if (nowMs - _lastAutoFireMs < 15000) return;
    _lastAutoFireMs = nowMs;

    if (!mounted) return;
    setState(() {
      _mode = ShieldMode.emergency;
      _statusLabel = 'تشغيل تلقائي';
      _lastAction = reason;
      _pushLog('تلقائي (${_eventTitleAr(kind)}): $reason');
    });

    if (_dryRunTest) {
      _toast('وضع الاختبار: تم رصد ($reason) ولم يُرسل لأصدقائك');
      return;
    }

    _startSosCountdown(kind: kind, reason: reason);
  }

  // ---------- الموقع ----------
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

      Position? pos;
      try {
        pos = await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.high,
          timeLimit: const Duration(seconds: 10),
        );
      } catch (_) {
        pos = await Geolocator.getLastKnownPosition();
      }
      if (pos == null || !mounted) return;

      setState(() {
        _lastLat = pos!.latitude;
        _lastLng = pos.longitude;
        _lastAccuracy = pos.accuracy;
        _lastLocationAt = DateTime.now();
      });
    } catch (_) {}
  }

  // ---------- العد التنازلي ----------
  void _startSosCountdown({String kind = 'SOS', String? reason}) {
    _countdownTimer?.cancel();
    final capturedReason = reason ?? _lastAction;

    setState(() {
      _sosArmed = true;
      _countdownSec = 5;
      _statusLabel = 'عدّ تنازلي (${_eventTitleAr(kind)})';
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
        unawaited(_dispatchAlert(kind: kind, reason: capturedReason));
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
      if (_mode == ShieldMode.emergency) {
        _mode = ShieldMode.monitoring;
      }
      _pushLog('إلغاء العد التنازلي');
    });
  }

  // ---------- بلاغ الحريق (يدوي فقط مع تأكيد) ----------
  Future<void> _triggerFireAlert() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _cardDark,
          title: const Text(
            'تأكيد بلاغ الحريق',
            style: TextStyle(color: Colors.white),
          ),
          content: const Text(
            'سيُرسل بلاغ حريق يدوي إلى الأصدقاء الذين اخترتهم مع موقعك وساعة الإرسال.\n'
            'تنبيه: الهاتف لا يملك حساس دخان — هذا إرسال يدوي فقط.',
            style: TextStyle(color: Colors.white70),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: const Text('إلغاء'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: _warnAmber),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: const Text('إرسال', style: TextStyle(color: Colors.black)),
            ),
          ],
        ),
      ),
    );
    if (confirmed != true || !mounted) return;

    HapticFeedback.heavyImpact();
    setState(() {
      _mode = ShieldMode.emergency;
      _statusLabel = 'بلاغ حريق يدوي';
      _lastAction = 'بلاغ حريق يدوي (بدون حساس دخان في الهاتف)';
      _pushLog('بلاغ حريق يدوي');
    });
    await _dispatchAlert(kind: 'FIRE', reason: _lastAction);
    await _activateBeaconIfNeeded();
  }

  // ---------- المنارة (اهتزاز + فلاش + صوت) ----------
  Future<void> _activateBeaconIfNeeded() async {
    if (_beaconActive && _beaconTimer != null) return;
    setState(() => _beaconActive = true);

    await _startVibrationPulse();
    await _startBeaconAudioQuietly();
    await _startTorchQuietly();

    _beaconTimer?.cancel();
    bool flashState = true;
    _beaconTimer = Timer.periodic(const Duration(milliseconds: 900), (_) async {
      if (!mounted || !_beaconActive) return;
      if (!_soundPlaying) {
        try {
          await SystemSound.play(SystemSoundType.alert);
        } catch (_) {}
      }
      flashState = !flashState;
      try {
        if (flashState) {
          await TorchLight.enableTorch();
          _torchOn = true;
        } else {
          await TorchLight.disableTorch();
          _torchOn = false;
        }
      } catch (_) {}
    });
  }

  Future<void> _toggleBeacon() async {
    final next = !_beaconActive;
    setState(() => _beaconActive = next);
    if (next) {
      await _activateBeaconIfNeeded();
    } else {
      await _stopVibrationQuietly();
      await _stopTorchQuietly();
      await _stopBeaconAudioQuietly();
    }
  }

  // ---------- النصوص والرسالة الدقيقة ----------
  String _coordsText() {
    if (_lastLat == null || _lastLng == null) return 'غير محدد';
    return '${_lastLat!.toStringAsFixed(5)}, ${_lastLng!.toStringAsFixed(5)}';
  }

  String _formatTimeAr(DateTime dt) {
    final h = dt.hour.toString().padLeft(2, '0');
    final m = dt.minute.toString().padLeft(2, '0');
    final s = dt.second.toString().padLeft(2, '0');
    return '$h:$m:$s';
  }

  String _formatDateAr(DateTime dt) {
    final y = dt.year.toString().padLeft(4, '0');
    final mo = dt.month.toString().padLeft(2, '0');
    final d = dt.day.toString().padLeft(2, '0');
    return '$y/$mo/$d';
  }

  String _eventTitleAr(String kind) {
    switch (kind) {
      case 'FIRE':
        return 'بلاغ حريق (يدوي)';
      case 'FALL':
        return 'رصد سقوط مبدئي';
      case 'BLAST':
        return 'ذروة صوتية وحركية محتملة';
      case 'SOS':
        return 'نداء استغاثة SOS';
      default:
        return 'تحديث موقع';
    }
  }

  String _summaryMessageAr(
    String kind,
    String reason, {
    required DateTime sentAt,
    String? mapsUrl,
  }) {
    final eventName = _eventTitleAr(kind);
    final timeStr = _formatTimeAr(sentAt);
    final dateStr = _formatDateAr(sentAt);
    final gps = (_lastLat != null && _lastLng != null)
        ? '${_coordsText()} (دقة ±${(_lastAccuracy ?? 0).round()} م)'
        : 'غير محدد';
    final sound = _micReady ? '${_liveDb.toStringAsFixed(0)} dB' : 'غير مفعّل';
    final motion = _accelAvailable
        ? '${_accelMagnitudeG.toStringAsFixed(2)} g'
        : 'غير متاح';

    final buffer = StringBuffer()
      ..writeln('المرسل: ${widget.senderName} (${widget.senderId})')
      ..writeln('نوع الحدث: $eventName')
      ..writeln('الساعة والتاريخ: $timeStr — $dateStr')
      ..writeln('المكان: $gps')
      ..writeln('السبب: $reason')
      ..writeln('القراءات وقت الإرسال: الصوت $sound • الحركة $motion');

    if (mapsUrl != null) {
      buffer.writeln('الخريطة: $mapsUrl');
    }
    buffer.write('ملاحظة: ${_transparencyNote(kind)}');
    return buffer.toString().trim();
  }

  String _transparencyNote(String kind) {
    switch (kind) {
      case 'FIRE':
        return 'إرسال يدوي؛ الهاتف لا يملك حساس دخان أو حرارة.';
      case 'FALL':
        return 'مؤشر أولي عبر الحركة؛ قد يحدث خطأ وقد لا يغني عن الطوارئ.';
      case 'BLAST':
        return 'ذروة صوتية/حركية محتملة وليست تأكيداً جازماً لانفجار.';
      default:
        return 'أداة مساعدة وليست بديلاً عن الطوارئ الرسمية.';
    }
  }

  // ---------- الإرسال ----------
  Future<void> _dispatchAlert({
    required String kind,
    required String reason,
  }) async {
    if (_sendingDispatch) return;
    _lastAutoFireMs = DateTime.now().millisecondsSinceEpoch;
    setState(() => _sendingDispatch = true);

    try {
      await _refreshLocation();
      final sentAt = DateTime.now();
      final uid = FirebaseAuth.instance.currentUser?.uid ?? '';
      final hasCoords = _lastLat != null && _lastLng != null;
      final mapsUrl = hasCoords
          ? 'https://maps.google.com/?q=${_lastLat!.toStringAsFixed(6)},'
              '${_lastLng!.toStringAsFixed(6)}'
          : null;
      final messageAr = _summaryMessageAr(
        kind,
        reason,
        sentAt: sentAt,
        mapsUrl: mapsUrl,
      );

      final serializablePayload = <String, dynamic>{
        'kind': kind,
        'eventTitleAr': _eventTitleAr(kind),
        'messageAr': messageAr,
        'sentAtIso': sentAt.toIso8601String(),
        'sentTimeAr': _formatTimeAr(sentAt),
        'sentDateAr': _formatDateAr(sentAt),
        'coords': _coordsText(),
        'location': hasCoords
            ? {
                'lat': _lastLat,
                'lng': _lastLng,
                'accuracy': _lastAccuracy,
              }
            : null,
        'mapsUrl': mapsUrl,
        'gpsAccuracyMeters': _lastAccuracy,
        'locationCapturedAtIso': _lastLocationAt?.toIso8601String(),
        'accelMagnitudeG': _accelAvailable
            ? double.parse(_accelMagnitudeG.toStringAsFixed(2))
            : null,
        'soundDb':
            _micReady ? double.parse(_liveDb.toStringAsFixed(1)) : null,
        'triggerReason': reason,
        'transparencyNote': _transparencyNote(kind),
        'userId': widget.senderId,
        'userName': widget.senderName,
        'authUid': uid,
        'channel': 'selected_friends',
        'queuedAtIso': sentAt.toIso8601String(),
      };

      final firestorePayload = <String, dynamic>{
        ...serializablePayload,
        'createdAt': FieldValue.serverTimestamp(),
      };

      try {
        await FirebaseFirestore.instance
            .collection('sos_alerts')
            .add(firestorePayload);
        if (!mounted) return;
        setState(() {
          _sentCount += 1;
          _lastReportText = messageAr;
          _lastMapsUrl = mapsUrl;
          _statusLabel = 'تم الإرسال لأصدقائك';
          _pushLog(
              'تم إرسال ${_eventTitleAr(kind)} الساعة ${_formatTimeAr(sentAt)} إلى أصدقائك');
        });
        _toast('تم إرسال ${_eventTitleAr(kind)} إلى أصدقائك');
        await _flushPendingQueue();
      } catch (_) {
        await _enqueuePendingPayload(serializablePayload);
        if (!mounted) return;
        setState(() {
          _lastReportText = messageAr;
          _lastMapsUrl = mapsUrl;
          _statusLabel = 'بانتظار الإرسال لأصدقائك';
          _pushLog('سيُرسل ${_eventTitleAr(kind)} لأصدقائك عند عودة الاتصال');
        });
        _toast('لا يوجد اتصال حالياً — سيُرسل لأصدقائك تلقائياً عند عودته');
      }
    } finally {
      if (mounted) setState(() => _sendingDispatch = false);
    }
  }

  void _pushLog(String entry) {
    final now = DateTime.now();
    final stamp =
        '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}:${now.second.toString().padLeft(2, '0')}';
    _logs.insert(0, '[$stamp] $entry');
    if (_logs.length > 8) _logs.removeLast();
  }

  void _toast(String msg) {
    if (!mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    messenger.clearSnackBars();
    messenger.showSnackBar(
      SnackBar(
        content: Text(
          msg,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        backgroundColor: _surfaceDark,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: Colors.white24),
        ),
        margin: const EdgeInsets.fromLTRB(14, 0, 14, 14),
        duration: const Duration(seconds: 2),
      ),
    );
  }

  // ---------- الواجهة ----------
  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _bgDark,
          surfaceTintColor: Colors.transparent,
          title: Row(
            children: [
              const Text(
                'الناصح • درع الطوارئ الحي',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
              ),
              if (_dryRunTest)
                Container(
                  margin: const EdgeInsets.only(right: 8),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                  decoration: BoxDecoration(
                    color: _warnAmber,
                    borderRadius: BorderRadius.circular(4),
                  ),
                  child: const Text(
                    'اختبار',
                    style: TextStyle(
                      color: Colors.black,
                      fontSize: 10,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                ),
            ],
          ),
          actions: [
            IconButton(
              tooltip: 'إرسال البلاغات المؤجلة للأصدقاء',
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
          child: Column(
            children: [
              if (_sendingDispatch)
                const LinearProgressIndicator(
                  color: Color(0xFF22D3EE),
                  backgroundColor: Colors.white12,
                  minHeight: 2,
                ),
              Expanded(
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(14, 6, 14, 28),
                  children: [
                    _buildRuleBanner(),
                    const SizedBox(height: 12),
                    _buildLivePulseCard(),
                    const SizedBox(height: 12),
                    _buildCurvesCard(),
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
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildRuleBanner() {
    final accent = _dryRunTest ? _warnAmber : _safeGreen;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: _cardDark,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: accent.withOpacity(0.35)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: const EdgeInsets.all(6),
                decoration: BoxDecoration(
                  color: accent.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(
                  _dryRunTest
                      ? Icons.science_rounded
                      : Icons.verified_user_rounded,
                  size: 18,
                  color: accent,
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  _dryRunTest
                      ? 'وضع الاختبار نشط — لن يُرسل أي بلاغ للأصدقاء'
                      : 'مفعّل — يُرسل للأصدقاء الذين اخترتهم تلقائياً',
                  style: TextStyle(
                    color: accent,
                    fontWeight: FontWeight.w900,
                    fontSize: 13.5,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: _surfaceDark,
              borderRadius: BorderRadius.circular(12),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'متى يبدأ العدّ قبل الإرسال لأصدقائك؟',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  '• صوت مرتفع يصل إلى ${_autoDbTrigger.round()} dB\n'
                  '• سقوط مبدئي: هبوط < ${_detector.fallLowG} g ثم صدمة >= ${_detector.fallImpactG} g\n'
                  '• ذروة محتملة: صوت >= ${_detector.blastDbTrigger.round()} dB مع اهتزاز >= ${_detector.blastAccelTrigger.toStringAsFixed(1)} g',
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 11.5,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(height: 8),
          const Text(
            'أداة مساعدة وليست بديلاً عن الطوارئ الرسمية؛ الهاتف لا يملك حساس دخان ولا يميّز الانفجار جازماً.',
            style: TextStyle(color: Colors.white60, fontSize: 11, height: 1.35),
          ),
        ],
      ),
    );
  }

  Widget _buildLivePulseCard() {
    return ValueListenableBuilder<double>(
      valueListenable: _dbNotifier,
      builder: (BuildContext context, double db, Widget? _) {
        final ratio = (db / _autoDbTrigger).clamp(0.0, 1.0);
        final ringColor = _sosArmed
            ? _dangerRed
            : ratio >= 0.85
                ? _warnAmber
                : _accentCyan;
        final remainingDb = math.max(0.0, _autoDbTrigger - db);

        return Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              colors: [Color(0xFF111C2E), Color(0xFF0B121D)],
              begin: Alignment.topRight,
              end: Alignment.bottomLeft,
            ),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: ringColor.withOpacity(0.45)),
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
                              : (_micReady ? '${db.round()}' : '--'),
                          style: TextStyle(
                            color: ringColor,
                            fontSize: 24,
                            fontWeight: FontWeight.w900,
                          ),
                        ),
                        Text(
                          _sosArmed ? 'ثانية' : 'dB',
                          style: const TextStyle(
                              color: Colors.white60, fontSize: 11),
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
                          ? 'سيُرسل لأصدقائك خلال $_countdownSec ثوانٍ'
                          : (_micReady
                              ? 'متبقي ${remainingDb.round()} dB للبدء التلقائي'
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
                      child: ValueListenableBuilder<List<double>>(
                        valueListenable: _dbHistoryNotifier,
                        builder: (BuildContext context, List<double> samples,
                                Widget? __) =>
                            CustomPaint(
                          painter: _WaveformPainter(
                              samples: samples, color: ringColor),
                        ),
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'الحالة: $_statusLabel • الموقع: ${_coordsText()}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                          color: Colors.white60, fontSize: 11),
                    ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildCurvesCard() {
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
          _curveRow(
            title: 'منحنى الصوت (تقريبي)',
            notifier: _dbHistoryNotifier,
            maxValue: 130.0,
            triggerValue: _autoDbTrigger,
            triggerLabel:
                'لو وصلت ${_autoDbTrigger.round()} dB سأرسل لأصدقائك',
            color: _accentCyan,
            suffix: 'dB',
            ready: _micReady,
          ),
          const SizedBox(height: 10),
          _curveRow(
            title: 'منحنى الاهتزاز (ذروة محتملة)',
            notifier: _accelHistoryNotifier,
            maxValue: 5.0,
            triggerValue: _detector.blastAccelTrigger,
            triggerLabel:
                'لو وصلت ${_detector.blastAccelTrigger.toStringAsFixed(1)} g سأرسل لأصدقائك',
            color: _safeGreen,
            suffix: 'g',
            ready: _accelAvailable,
          ),
          const SizedBox(height: 10),
          _curveRow(
            title: 'منحنى السقوط (مؤشر أولي)',
            notifier: _fallHistoryNotifier,
            maxValue: 4.5,
            triggerValue: _detector.fallImpactG,
            triggerLabel:
                'هبوط < ${_detector.fallLowG} g ثم صدمة ${_detector.fallImpactG} g سأرسل لأصدقائك',
            color: _warnAmber,
            suffix: 'g',
            ready: _accelAvailable,
          ),
        ],
      ),
    );
  }

  Widget _curveRow({
    required String title,
    required ValueNotifier<List<double>> notifier,
    required double maxValue,
    required double triggerValue,
    required String triggerLabel,
    required Color color,
    required String suffix,
    required bool ready,
  }) {
    return ValueListenableBuilder<List<double>>(
      valueListenable: notifier,
      builder: (BuildContext context, List<double> samples, Widget? _) {
        final latest = samples.isEmpty ? 0.0 : samples.last;
        final reached = ready && samples.isNotEmpty && latest >= triggerValue;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const Spacer(),
                Text(
                  !ready
                      ? 'غير مفعّل'
                      : samples.isEmpty
                          ? 'بانتظار القراءة'
                          : '${latest.toStringAsFixed(1)} $suffix',
                  style: TextStyle(
                    color: reached ? _dangerRed : color,
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Container(
              height: 68,
              width: double.infinity,
              padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 4),
              decoration: BoxDecoration(
                color: _surfaceDark,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(
                  color: reached ? _dangerRed : Colors.white12,
                ),
              ),
              child: Stack(
                children: [
                  Positioned.fill(
                    child: CustomPaint(
                      painter: _CurvePainter(
                        samples: ready ? samples : const <double>[],
                        maxValue: maxValue,
                        triggerValue: triggerValue,
                        color: reached ? _dangerRed : color,
                      ),
                    ),
                  ),
                  Positioned(
                    top: 2,
                    right: 4,
                    child: Text(
                      triggerLabel,
                      style: const TextStyle(
                        color: Color(0xFFFCA5A5),
                        fontSize: 10,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        );
      },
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
        ValueListenableBuilder<double>(
          valueListenable: _dbNotifier,
          builder: (BuildContext _, double db, Widget? __) => _metricTile(
            title: 'الصوت (مباشر)',
            value: _micReady ? '${db.toStringAsFixed(0)} dB' : 'غير مفعّل',
            color: db >= _autoDbTrigger ? _dangerRed : _accentCyan,
          ),
        ),
        ValueListenableBuilder<double>(
          valueListenable: _accelNotifier,
          builder: (BuildContext _, double g, Widget? __) => _metricTile(
            title: 'الاهتزاز (مباشر)',
            value: _accelAvailable ? '${g.toStringAsFixed(2)} g' : 'غير متاح',
            color: g >= _detector.blastAccelTrigger ? _warnAmber : _safeGreen,
          ),
        ),
        ValueListenableBuilder<String>(
          valueListenable: _fallLabelNotifier,
          builder: (BuildContext _, String label, Widget? __) => _metricTile(
            title: 'السقوط (مبدئي)',
            value: label,
            color: label == 'طبيعي' ? _safeGreen : _dangerRed,
          ),
        ),
        ValueListenableBuilder<String>(
          valueListenable: _blastLabelNotifier,
          builder: (BuildContext _, String label, Widget? __) => _metricTile(
            title: 'الذروة المحتملة',
            value: label,
            color: label == 'لا يوجد' ? Colors.white70 : _dangerRed,
          ),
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
          Text(title,
              style: const TextStyle(color: Colors.white60, fontSize: 11)),
          const SizedBox(height: 4),
          Text(
            value,
            style: TextStyle(
                color: color, fontSize: 15, fontWeight: FontWeight.w900),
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
                  'عتبة الصوت للبدء التلقائي',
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
            onChanged: (bool v) => setState(() => _autoTriggerEnabled = v),
          ),
          SwitchListTile.adaptive(
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'وضع الاختبار (بدون إرسال)',
              style: TextStyle(color: Colors.white, fontSize: 13),
            ),
            value: _dryRunTest,
            onChanged: (bool v) => setState(() => _dryRunTest = v),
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
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: _sendingDispatch
                    ? null
                    : (_sosArmed
                        ? _cancelCountdown
                        : () => _startSosCountdown(
                            kind: 'SOS', reason: 'نداء يدوي من المستخدم')),
                icon: Icon(
                    _sosArmed ? Icons.close_rounded : Icons.sos_rounded),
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
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: _sendingDispatch
                    ? null
                    : () => _dispatchAlert(
                        kind: 'LOCATION', reason: 'إرسال موقع يدوي للأصدقاء'),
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
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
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
              side: BorderSide(
                  color: _beaconActive ? _dangerRed : Colors.white24),
              padding: const EdgeInsets.symmetric(vertical: 11),
              shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14)),
            ),
            onPressed: _toggleBeacon,
            icon: Icon(_beaconActive
                ? Icons.notifications_active_rounded
                : Icons.notifications_none_rounded),
            label: Text(_beaconActive
                ? 'إيقاف المنارة والصوت والفلاش'
                : 'تشغيل المنارة والصوت والفلاش'),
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
                'تم الإرسال: $_sentCount • بانتظار الإرسال: $_queuedCount',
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
                    Clipboard.setData(ClipboardData(text: _lastReportText));
                    _toast('تم نسخ الرسالة');
                  },
                  child: const Text('نسخ الرسالة'),
                ),
            ],
          ),
          Text(
            _lastReportText.isEmpty
                ? 'لم يُرسل بلاغ لأصدقائك بعد في هذه الجلسة.'
                : _lastReportText,
            style: const TextStyle(
                color: Colors.white70, fontSize: 11.5, height: 1.45),
          ),
          if (_logs.isNotEmpty) ...[
            const SizedBox(height: 8),
            for (final line in _logs.take(3))
              Text(line,
                  style: const TextStyle(color: Colors.white54, fontSize: 11)),
          ],
        ],
      ),
    );
  }

  Widget _buildModeSelector() {
    return SegmentedButton<ShieldMode>(
      segments: ShieldMode.values
          .map((ShieldMode m) => ButtonSegment<ShieldMode>(
                value: m,
                label: Text(m.label),
              ))
          .toList(),
      selected: <ShieldMode>{_mode},
      onSelectionChanged: (Set<ShieldMode> s) {
        setState(() {
          _mode = s.first;
          _autoTriggerEnabled = _mode != ShieldMode.safe;
          if (_mode == ShieldMode.safe) {
            _detector.reset();
            _fallLabelNotifier.value = 'طبيعي';
            _blastLabelNotifier.value = 'لا يوجد';
          }
        });
      },
    );
  }
}

// ============================================================================
// رسّام المنحنى مع خط العتبة
// ============================================================================
class _CurvePainter extends CustomPainter {
  _CurvePainter({
    required this.samples,
    required this.maxValue,
    required this.triggerValue,
    required this.color,
  });

  final List<double> samples;
  final double maxValue;
  final double triggerValue;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final usableHeight = size.height - 6;
    final triggerNorm = (triggerValue / maxValue).clamp(0.0, 1.0);
    final triggerY = size.height - (triggerNorm * usableHeight) - 3;

    final thresholdPaint = Paint()
      ..color = const Color(0xFFEF4444).withOpacity(0.6)
      ..strokeWidth = 1.2;
    const dashWidth = 6.0;
    const dashGap = 4.0;
    double xDash = 0;
    while (xDash < size.width) {
      canvas.drawLine(
        Offset(xDash, triggerY),
        Offset(math.min(xDash + dashWidth, size.width), triggerY),
        thresholdPaint,
      );
      xDash += dashWidth + dashGap;
    }

    if (samples.length < 2) return;

    final stroke = Paint()
      ..color = color
      ..strokeWidth = 2.2
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;

    final path = Path();
    for (int i = 0; i < samples.length; i++) {
      final x = (i / (samples.length - 1)) * size.width;
      final norm = (samples[i] / maxValue).clamp(0.0, 1.0);
      final y = size.height - (norm * usableHeight) - 3;
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
    }
    canvas.drawPath(path, stroke);
  }

  @override
  bool shouldRepaint(covariant _CurvePainter oldDelegate) =>
      oldDelegate.samples != samples ||
      oldDelegate.maxValue != maxValue ||
      oldDelegate.triggerValue != triggerValue ||
      oldDelegate.color != color;
}

// ============================================================================
// الرسّام الموجي
// ============================================================================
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
  bool shouldRepaint(covariant _WaveformPainter oldDelegate) =>
      oldDelegate.samples != samples || oldDelegate.color != color;
}
