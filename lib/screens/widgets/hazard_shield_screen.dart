import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_background_service/flutter_background_service.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:geolocator/geolocator.dart';
import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../services/smart_dms_service.dart';

// ============================================================================
// 1) النماذج
// ============================================================================

enum HazardKind { earthquakeTremor, explosionCandidate }

enum HazardClassification {
  none,
  earthquake,
  explosion,
  compoundEmergency,
}

enum DispatchChannel { offlineMesh, onlineFallback, queuedRetry }

class ShieldGeoPoint {
  final double latitude;
  final double longitude;
  final double accuracyMeters;
  final DateTime capturedAt;

  const ShieldGeoPoint({
    required this.latitude,
    required this.longitude,
    required this.accuracyMeters,
    required this.capturedAt,
  });

  String get mapsUrl =>
      'https://maps.google.com/?q=${latitude.toStringAsFixed(6)},${longitude.toStringAsFixed(6)}';

  Map<String, dynamic> toJson() => {
        'latitude': latitude,
        'longitude': longitude,
        'accuracyMeters': accuracyMeters,
        'capturedAt': capturedAt.toIso8601String(),
        'mapsUrl': mapsUrl,
      };

  factory ShieldGeoPoint.fromJson(Map<String, dynamic> json) => ShieldGeoPoint(
        latitude: (json['latitude'] as num?)?.toDouble() ?? 0,
        longitude: (json['longitude'] as num?)?.toDouble() ?? 0,
        accuracyMeters: (json['accuracyMeters'] as num?)?.toDouble() ?? 0,
        capturedAt:
            DateTime.tryParse(json['capturedAt'] as String? ?? '') ?? DateTime.now(),
      );
}

class EnvironmentalHazardEvent {
  final HazardKind kind;
  final double intensity;
  final DateTime timestamp;
  final bool corroborated;

  const EnvironmentalHazardEvent({
    required this.kind,
    required this.intensity,
    required this.timestamp,
    this.corroborated = false,
  });

  Map<String, dynamic> toJson() => {
        'kind': kind.name,
        'intensity': intensity,
        'timestamp': timestamp.toIso8601String(),
        'corroborated': corroborated,
      };

  factory EnvironmentalHazardEvent.fromJson(Map<String, dynamic> json) {
    final kindName = json['kind'] as String?;
    return EnvironmentalHazardEvent(
      kind: kindName == HazardKind.explosionCandidate.name
          ? HazardKind.explosionCandidate
          : HazardKind.earthquakeTremor,
      intensity: (json['intensity'] as num?)?.toDouble() ?? 0,
      timestamp:
          DateTime.tryParse(json['timestamp'] as String? ?? '') ?? DateTime.now(),
      corroborated: json['corroborated'] as bool? ?? false,
    );
  }
}

class HazardClassificationResult {
  final HazardClassification classification;
  final String titleAr;
  final double confidence;
  final double peakAccelDelta;
  final double peakDb;
  final double dominantFreqHz;
  final DateTime timestamp;

  const HazardClassificationResult({
    required this.classification,
    required this.titleAr,
    required this.confidence,
    required this.peakAccelDelta,
    required this.peakDb,
    this.dominantFreqHz = 0,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
        'classification': classification.name,
        'titleAr': titleAr,
        'confidence': confidence,
        'peakAccelDelta': peakAccelDelta,
        'peakDb': peakDb,
        'dominantFreqHz': dominantFreqHz,
        'timestamp': timestamp.toIso8601String(),
      };

  factory HazardClassificationResult.fromJson(Map<String, dynamic> json) {
    final name = json['classification'] as String?;
    final cls = HazardClassification.values.firstWhere(
      (e) => e.name == name,
      orElse: () => HazardClassification.none,
    );
    return HazardClassificationResult(
      classification: cls,
      titleAr: json['titleAr'] as String? ?? 'غير محدد',
      confidence: (json['confidence'] as num?)?.toDouble() ?? 0,
      peakAccelDelta: (json['peakAccelDelta'] as num?)?.toDouble() ?? 0,
      peakDb: (json['peakDb'] as num?)?.toDouble() ?? 0,
      dominantFreqHz: (json['dominantFreqHz'] as num?)?.toDouble() ?? 0,
      timestamp:
          DateTime.tryParse(json['timestamp'] as String? ?? '') ?? DateTime.now(),
    );
  }
}

class ShieldDispatchRecord {
  final String id;
  final String classificationName;
  final String titleAr;
  final double intensity;
  final double confidence;
  final List<String> recipients;
  final DateTime createdAt;
  final ShieldGeoPoint? location;
  final bool deliveredOffline;
  final bool deliveredOnline;

  const ShieldDispatchRecord({
    required this.id,
    required this.classificationName,
    required this.titleAr,
    required this.intensity,
    required this.confidence,
    required this.recipients,
    required this.createdAt,
    this.location,
    this.deliveredOffline = false,
    this.deliveredOnline = false,
  });

  ShieldDispatchRecord copyWith({
    ShieldGeoPoint? location,
    bool? deliveredOffline,
    bool? deliveredOnline,
  }) =>
      ShieldDispatchRecord(
        id: id,
        classificationName: classificationName,
        titleAr: titleAr,
        intensity: intensity,
        confidence: confidence,
        recipients: recipients,
        createdAt: createdAt,
        location: location ?? this.location,
        deliveredOffline: deliveredOffline ?? this.deliveredOffline,
        deliveredOnline: deliveredOnline ?? this.deliveredOnline,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'classificationName': classificationName,
        'titleAr': titleAr,
        'intensity': intensity,
        'confidence': confidence,
        'recipients': recipients,
        'createdAt': createdAt.toIso8601String(),
        'location': location?.toJson(),
        'deliveredOffline': deliveredOffline,
        'deliveredOnline': deliveredOnline,
      };

  factory ShieldDispatchRecord.fromJson(Map<String, dynamic> json) {
    final locJson = json['location'];
    return ShieldDispatchRecord(
      id: json['id'] as String? ?? '',
      classificationName: json['classificationName'] as String? ?? 'unknown',
      titleAr: json['titleAr'] as String? ?? 'تنبيه خطر',
      intensity: (json['intensity'] as num?)?.toDouble() ?? 0,
      confidence: (json['confidence'] as num?)?.toDouble() ?? 0,
      recipients: (json['recipients'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList(),
      createdAt:
          DateTime.tryParse(json['createdAt'] as String? ?? '') ?? DateTime.now(),
      location: locJson is Map<String, dynamic>
          ? ShieldGeoPoint.fromJson(locJson)
          : null,
      deliveredOffline: json['deliveredOffline'] as bool? ?? false,
      deliveredOnline: json['deliveredOnline'] as bool? ?? false,
    );
  }
}

typedef OfflineMeshSender = Future<bool> Function(ShieldDispatchRecord record);
typedef OnlineFallbackSender = Future<bool> Function(ShieldDispatchRecord record);

// ============================================================================
// 2) مفاتيح التخزين والثوابت
// ============================================================================

class HazardShieldPrefs {
  static const enabled = 'shield_bg_enabled_v1';
  static const manualStop = 'shield_manual_stop_v1';
  static const lastAccelG = 'shield_last_accel_g_v1';
  static const alertCount = 'shield_alert_count_v1';
  static const lastEventJson = 'shield_last_event_json_v1';
  static const pendingSosJson = 'shield_pending_sos_json_v1';
  static const alarmActive = 'shield_alarm_active_v1';
  static const lastHeartbeat = 'shield_last_heartbeat_v1';
  static const lastAlertAt = 'shield_last_alert_at_v1';
  static const trustedFriends = 'shield_trusted_friends_v1';
  static const lastClassification = 'shield_last_classification_v1';
  static const dispatchQueue = 'shield_dispatch_queue_v1';
  static const lastGeoJson = 'shield_last_geo_json_v1';
}

const String _kShieldChannelId = 'elnaseh_hazard_shield_channel';
const String _kShieldAlertChannelId = 'elnaseh_hazard_alert_channel';
const int _kShieldFgNotifId = 9101;
const int _kShieldAlertNotifId = 9102;

final FlutterLocalNotificationsPlugin _shieldNotifs =
    FlutterLocalNotificationsPlugin();

// ============================================================================
// 3) FFT بسيط (Cooley-Tukey)
// ============================================================================

class SimpleFFT {
  static ({List<double> magnitudes, int fftSize}) transform(List<double> samples) {
    final n = samples.length;
    if (n < 2) return (magnitudes: const <double>[], fftSize: 0);

    var size = 1;
    while (size < n) {
      size <<= 1;
    }
    final real = List<double>.filled(size, 0);
    final imag = List<double>.filled(size, 0);
    for (var i = 0; i < n; i++) {
      real[i] = samples[i];
    }

    _fft(real, imag);

    final out = List<double>.filled(size ~/ 2, 0);
    for (var i = 0; i < size ~/ 2; i++) {
      out[i] = sqrt(real[i] * real[i] + imag[i] * imag[i]);
    }
    return (magnitudes: out, fftSize: size);
  }

  static void _fft(List<double> real, List<double> imag) {
    final n = real.length;

    var j = 0;
    for (var i = 0; i < n; i++) {
      if (i < j) {
        final tr = real[i];
        real[i] = real[j];
        real[j] = tr;
        final ti = imag[i];
        imag[i] = imag[j];
        imag[j] = ti;
      }
      var m = n >> 1;
      while (m >= 1 && j >= m) {
        j -= m;
        m >>= 1;
      }
      j += m;
    }

    var len = 2;
    while (len <= n) {
      final ang = -2 * pi / len;
      final wr = cos(ang);
      final wi = sin(ang);
      for (var i = 0; i < n; i += len) {
        var cr = 1.0;
        var ci = 0.0;
        for (var k = 0; k < len ~/ 2; k++) {
          final ur = real[i + k];
          final ui = imag[i + k];
          final vr = real[i + k + len ~/ 2] * cr - imag[i + k + len ~/ 2] * ci;
          final vi = real[i + k + len ~/ 2] * ci + imag[i + k + len ~/ 2] * cr;
          real[i + k] = ur + vr;
          imag[i + k] = ui + vi;
          real[i + k + len ~/ 2] = ur - vr;
          imag[i + k + len ~/ 2] = ui - vi;
          final ncr = cr * wr - ci * wi;
          ci = cr * wi + ci * wr;
          cr = ncr;
        }
      }
      len <<= 1;
    }
  }
}

// ============================================================================
// 4) مزوّد الإحداثيات
// ============================================================================

class ShieldLocationProvider {
  ShieldLocationProvider._();
  static final ShieldLocationProvider instance = ShieldLocationProvider._();

  Future<ShieldGeoPoint?> captureCurrentLocation({
    bool requestPermissionIfMissing = false,
  }) async {
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) return loadCachedLocation();

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied &&
          requestPermissionIfMissing) {
        permission = await Geolocator.requestPermission();
      }
      if (permission == LocationPermission.denied ||
          permission == LocationPermission.deniedForever) {
        return loadCachedLocation();
      }

      Position? pos;
      try {
        pos = await Geolocator.getCurrentPosition(
          desiredAccuracy: LocationAccuracy.high,
          timeLimit: const Duration(seconds: 8),
        );
      } catch (_) {
        pos = await Geolocator.getLastKnownPosition();
      }

      if (pos == null) return loadCachedLocation();

      final point = ShieldGeoPoint(
        latitude: pos.latitude,
        longitude: pos.longitude,
        accuracyMeters: pos.accuracy,
        capturedAt: DateTime.now(),
      );
      await saveCachedLocation(point);
      return point;
    } catch (_) {
      return loadCachedLocation();
    }
  }

  Future<void> saveCachedLocation(ShieldGeoPoint point) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      HazardShieldPrefs.lastGeoJson,
      jsonEncode(point.toJson()),
    );
  }

  Future<ShieldGeoPoint?> loadCachedLocation() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString(HazardShieldPrefs.lastGeoJson);
    if (raw == null || raw.isEmpty) return null;
    try {
      return ShieldGeoPoint.fromJson(jsonDecode(raw) as Map<String, dynamic>);
    } catch (_) {
      return null;
    }
  }
}

// ============================================================================
// 5) محرك التصنيف (مع FFT + peakDb صحيح)
// ============================================================================

class HazardClassifierEngine {
  HazardClassifierEngine._();
  static final HazardClassifierEngine instance = HazardClassifierEngine._();

  final List<({DateTime t, double delta})> _accelSamples = [];
  final List<({DateTime t, double db})> _blastSamples = [];
  final List<({DateTime t, double delta})> _fftWindow = [];

  double _lastAccelDelta = 0;
  double _lastDb = 0;
  double _baselineAccel = 0.25;

  HazardClassificationResult? _lastResult;

  double get lastAccelDelta => _lastAccelDelta;
  double get lastDb => _lastDb;
  HazardClassificationResult? get lastResult => _lastResult;

  HazardClassificationResult feedSensorSample({
    double? accelDelta,
    double? decibels,
    double samplingHz = 10.0,
  }) {
    final now = DateTime.now();

    if (accelDelta != null) {
      _lastAccelDelta = accelDelta;
      _accelSamples.add((t: now, delta: accelDelta));
      _fftWindow.add((t: now, delta: accelDelta));

      final clamped = accelDelta.clamp(0.0, 1.0);
      _baselineAccel = (_baselineAccel * 0.96) + (clamped * 0.04);
    }

    if (decibels != null) {
      _lastDb = decibels;
      if (decibels >= 100.0) {
        _blastSamples.add((t: now, db: decibels));
      }
    }

    _accelSamples
        .removeWhere((s) => now.difference(s.t) > const Duration(seconds: 8));
    _blastSamples
        .removeWhere((s) => now.difference(s.t) > const Duration(seconds: 4));
    _fftWindow
        .removeWhere((s) => now.difference(s.t) > const Duration(seconds: 2));

    final recentAccel = _accelSamples
        .where((s) => now.difference(s.t) <= const Duration(seconds: 6))
        .toList();

    final highHits = recentAccel.where((s) => s.delta >= 2.0).length;
    final peakDelta = recentAccel.isEmpty
        ? _lastAccelDelta
        : recentAccel.map((s) => s.delta).reduce(max);

    final staLtaRatio = peakDelta / max(0.2, _baselineAccel);

    final spanSec = recentAccel.length >= 2
        ? recentAccel.last.t.difference(recentAccel.first.t).inMilliseconds /
            1000.0
        : 0.0;

    final peakDb = _blastSamples.isEmpty
        ? _lastDb
        : _blastSamples.map((s) => s.db).reduce(max);

    final dominantFreq = _computeDominantFrequency(samplingHz);

    final isQuakeFreq = dominantFreq >= 0.5 && dominantFreq <= 10.0;
    final isBlastFreq = dominantFreq > 10.0;

    final isExplosionBlast = peakDb >= 114.0 ||
        (peakDb >= 108.0 && staLtaRatio >= 4.5 && spanSec <= 2.5) ||
        (peakDb >= 105.0 && isBlastFreq && staLtaRatio >= 3.0);

    final isSustainedQuake =
        highHits >= 9 && spanSec >= 2.8 && peakDb < 114.0 && isQuakeFreq;

    HazardClassification cls = HazardClassification.none;
    String title = 'الرادار يراقب الاهتزاز والصوت';
    double confidence = 0.0;

    if (isSustainedQuake && isExplosionBlast) {
      cls = HazardClassification.compoundEmergency;
      title = 'زلزال + انفجار محتمل';
      confidence = 0.96;
    } else if (isExplosionBlast) {
      cls = HazardClassification.explosion;
      title = 'انفجار (موجة صوتية / صدمة)';
      confidence = min(0.95, 0.78 + ((peakDb - 108) * 0.015));
    } else if (isSustainedQuake) {
      cls = HazardClassification.earthquake;
      title = 'زلزال (اهتزاز مستمر)';
      confidence = min(0.95, 0.65 + (highHits * 0.02));
    }

    final res = HazardClassificationResult(
      classification: cls,
      titleAr: title,
      confidence: confidence,
      peakAccelDelta: peakDelta,
      peakDb: peakDb,
      dominantFreqHz: dominantFreq,
      timestamp: now,
    );

    if (cls != HazardClassification.none) {
      _lastResult = res;
      unawaited(_persistResult(res));
    }
    return res;
  }

  double _computeDominantFrequency(double samplingHz) {
    if (_fftWindow.length < 8) return 0;

    final values = _fftWindow.map((e) => e.delta).toList();
    final spec = SimpleFFT.transform(values);
    if (spec.magnitudes.isEmpty || spec.fftSize == 0) return 0;

    final binHz = samplingHz / spec.fftSize;
    var bestIdx = 0;
    var bestMag = 0.0;
    for (var i = 1; i < spec.magnitudes.length; i++) {
      final freq = i * binHz;
      if (freq < 0.5 || freq > 25.0) continue;
      if (spec.magnitudes[i] > bestMag) {
        bestMag = spec.magnitudes[i];
        bestIdx = i;
      }
    }
    return bestIdx * binHz;
  }

  Future<void> _persistResult(HazardClassificationResult res) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      HazardShieldPrefs.lastClassification,
      jsonEncode(res.toJson()),
    );
  }

  Future<HazardClassificationResult?> loadLastResult() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString(HazardShieldPrefs.lastClassification);
    if (raw == null || raw.isEmpty) return null;
    try {
      final res = HazardClassificationResult.fromJson(
        jsonDecode(raw) as Map<String, dynamic>,
      );
      _lastResult = res;
      return res;
    } catch (_) {
      return null;
    }
  }

  Future<List<String>> loadTrustedFriends() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    return prefs.getStringList(HazardShieldPrefs.trustedFriends) ?? <String>[];
  }

  Future<void> saveTrustedFriends(List<String> friends) async {
    final cleaned = friends
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(HazardShieldPrefs.trustedFriends, cleaned);
  }
}

// ============================================================================
// 6) كاشف الاهتزازات — stream واحد فقط عبر onSample callback
// ============================================================================

class EnvironmentalHazardDetector {
  EnvironmentalHazardDetector._();
  static final EnvironmentalHazardDetector instance =
      EnvironmentalHazardDetector._();

  static const double _gravity = 9.81;

  double tremorDeltaThreshold = 2.2;
  int minTremorSamplesInWindow = 10;
  Duration windowDuration = const Duration(seconds: 6);
  Duration cooldown = const Duration(seconds: 25);
  double explosionDbThreshold = 108.0;

  final StreamController<EnvironmentalHazardEvent> _controller =
      StreamController<EnvironmentalHazardEvent>.broadcast();

  StreamSubscription<AccelerometerEvent>? _accelSub;
  final List<DateTime> _tremorHits = <DateTime>[];

  DateTime? _lastAcousticPeakAt;
  DateTime? _lastTriggeredAt;
  double _lastAccelG = 1.0;
  EnvironmentalHazardEvent? _lastEvent;
  bool _running = false;
  bool _disposed = false;

  Stream<EnvironmentalHazardEvent> get events => _controller.stream;
  bool get isRunning => _running && !_disposed;
  double get lastAccelG => _lastAccelG;
  EnvironmentalHazardEvent? get lastEvent => _lastEvent;

  void start({void Function(double delta, double g)? onSample}) {
    if (_running || _disposed) return;
    _running = true;
    _tremorHits.clear();

    _accelSub = accelerometerEventStream(
      samplingPeriod: const Duration(milliseconds: 100),
    ).listen(
      (event) {
        if (!_running || _disposed) return;

        final mag = sqrt(
          event.x * event.x + event.y * event.y + event.z * event.z,
        );
        _lastAccelG = mag / _gravity;
        final delta = (mag - _gravity).abs();
        onSample?.call(delta, _lastAccelG);

        final now = DateTime.now();
        if (delta >= tremorDeltaThreshold) {
          _tremorHits.add(now);
        }
        _tremorHits.removeWhere((t) => now.difference(t) > windowDuration);

        if (_tremorHits.length >= minTremorSamplesInWindow &&
            _canTrigger(now)) {
          _lastTriggeredAt = now;
          _tremorHits.clear();

          final hasRecentBlast = _lastAcousticPeakAt != null &&
              now.difference(_lastAcousticPeakAt!) <=
                  const Duration(seconds: 3);

          _emit(
            EnvironmentalHazardEvent(
              kind: HazardKind.earthquakeTremor,
              intensity: delta,
              timestamp: now,
              corroborated: hasRecentBlast,
            ),
          );
        }
      },
      onError: (_) {},
      cancelOnError: false,
    );
  }

  void reportAcousticPeak(double decibels) {
    if (!_running || _disposed) return;
    final now = DateTime.now();
    _lastAcousticPeakAt = now;

    if (decibels >= explosionDbThreshold && _canTrigger(now)) {
      _lastTriggeredAt = now;
      final hasRecentTremor = _tremorHits.length >= 4;

      _emit(
        EnvironmentalHazardEvent(
          kind: HazardKind.explosionCandidate,
          intensity: decibels,
          timestamp: now,
          corroborated: hasRecentTremor,
        ),
      );
    }
  }

  bool _canTrigger(DateTime now) {
    if (_lastTriggeredAt == null) return true;
    return now.difference(_lastTriggeredAt!) >= cooldown;
  }

  void _emit(EnvironmentalHazardEvent ev) {
    if (_disposed || _controller.isClosed) return;
    _lastEvent = ev;
    _controller.add(ev);
  }

  Future<void> stop() async {
    _running = false;
    await _accelSub?.cancel();
    _accelSub = null;
    _tremorHits.clear();
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await stop();
    if (!_controller.isClosed) {
      await _controller.close();
    }
  }
}

// ============================================================================
// 7) التقاط الصوت
// ============================================================================

class RecordAcousticBridge {
  RecordAcousticBridge._();
  static final RecordAcousticBridge instance = RecordAcousticBridge._();

  AudioRecorder? _recorder;
  Timer? _pollTimer;
  bool _listening = false;
  double _lastDb = 0;
  String? _tempPath;

  bool get isListening => _listening;
  double get lastDb => _lastDb;

  Future<bool> start({
    double blastThresholdDb = 108.0,
    Duration pollInterval = const Duration(milliseconds: 320),
    bool requestPermissionIfMissing = true,
    void Function(double db)? onPeak,
  }) async {
    if (_listening) return true;

    if (requestPermissionIfMissing) {
      final micStatus = await Permission.microphone.request();
      if (!micStatus.isGranted) return false;
    }

    final recorder = AudioRecorder();
    final hasPerm = await recorder.hasPermission();
    if (!hasPerm) {
      await recorder.dispose();
      return false;
    }

    final dir = await getTemporaryDirectory();
    final tempPath =
        '${dir.path}${Platform.pathSeparator}shield_mic_probe.m4a';

    try {
      await recorder.start(
        const RecordConfig(
          encoder: AudioEncoder.aacLc,
          sampleRate: 44100,
          numChannels: 1,
        ),
        path: tempPath,
      );
    } catch (_) {
      await recorder.dispose();
      return false;
    }

    _recorder = recorder;
    _tempPath = tempPath;
    _listening = true;

    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(pollInterval, (_) async {
      if (!_listening || _recorder == null) return;
      try {
        final amp = await _recorder!.getAmplitude();
        final normalizedDb = (amp.current + 96.0).clamp(0.0, 140.0);
        _lastDb = normalizedDb;
        HazardClassifierEngine.instance.feedSensorSample(decibels: normalizedDb);

        if (normalizedDb >= blastThresholdDb) {
          EnvironmentalHazardDetector.instance.reportAcousticPeak(normalizedDb);
          onPeak?.call(normalizedDb);
        }
      } catch (_) {}
    });

    return true;
  }

  Future<void> stop() async {
    _listening = false;
    _pollTimer?.cancel();
    _pollTimer = null;

    final recorder = _recorder;
    _recorder = null;
    if (recorder != null) {
      try {
        await recorder.stop();
      } catch (_) {}
      try {
        await recorder.dispose();
      } catch (_) {}
    }

    final path = _tempPath;
    _tempPath = null;
    if (path != null) {
      try {
        final f = File(path);
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }
}

// ============================================================================
// 8) المرسل الأوفلاين + Firebase + الطابور
// ============================================================================

class ShieldOfflineDispatcher {
  ShieldOfflineDispatcher._();
  static final ShieldOfflineDispatcher instance = ShieldOfflineDispatcher._();

  OfflineMeshSender? offlineMeshSender;
  OnlineFallbackSender? onlineFallbackSender;

  Future<DispatchChannel> dispatchHazard({
    required EnvironmentalHazardEvent event,
    required HazardClassificationResult classification,
    required List<String> recipients,
    ShieldGeoPoint? location,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (prefs.getBool(HazardShieldPrefs.manualStop) ?? false) {
      return DispatchChannel.queuedRetry;
    }

    final cleanRecipients = recipients
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (cleanRecipients.isEmpty) return DispatchChannel.queuedRetry;

    final resolvedGeo = location ??
        await ShieldLocationProvider.instance.captureCurrentLocation();

    var record = ShieldDispatchRecord(
      id: DateTime.now().microsecondsSinceEpoch.toString(),
      classificationName: classification.classification.name,
      titleAr: classification.titleAr,
      intensity: event.intensity,
      confidence: classification.confidence,
      recipients: cleanRecipients,
      createdAt: DateTime.now(),
      location: resolvedGeo,
    );

    await _upsertRecord(record);

    bool meshOk = false;
    final mesh = offlineMeshSender;
    if (mesh != null) {
      try {
        meshOk = await mesh(record);
      } catch (_) {
        meshOk = false;
      }
    }
    if (meshOk) {
      record = record.copyWith(deliveredOffline: true);
      await _upsertRecord(record);
    }

    bool onlineOk = false;
    final online = onlineFallbackSender;
    if (online != null) {
      try {
        onlineOk = await online(record);
      } catch (_) {
        onlineOk = false;
      }
    } else {
      onlineOk = await _sendToFirebaseFallback(record);
    }

    if (onlineOk) {
      record = record.copyWith(deliveredOnline: true);
      await _upsertRecord(record);
    }

    if (meshOk) return DispatchChannel.offlineMesh;
    if (onlineOk) return DispatchChannel.onlineFallback;
    return DispatchChannel.queuedRetry;
  }

  Future<bool> _sendToFirebaseFallback(ShieldDispatchRecord record) async {
    try {
      if (Firebase.apps.isEmpty) return false;
      final uid = FirebaseAuth.instance.currentUser?.uid ?? 'anonymous';
      await FirebaseFirestore.instance
          .collection('hazard_alerts')
          .doc(record.id)
          .set(
        <String, dynamic>{
          'id': record.id,
          'senderUid': uid,
          'classification': record.classificationName,
          'titleAr': record.titleAr,
          'intensity': record.intensity,
          'confidence': record.confidence,
          'recipients': record.recipients,
          'location': record.location?.toJson(),
          'deliveredOffline': record.deliveredOffline,
          'createdAt': record.createdAt.toIso8601String(),
          'serverTimestamp': FieldValue.serverTimestamp(),
          'source': 'elnaseh_hazard_shield_all_in_one',
        },
        SetOptions(merge: true),
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<List<ShieldDispatchRecord>> loadQueue() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final raw = prefs.getString(HazardShieldPrefs.dispatchQueue);
    if (raw == null || raw.isEmpty) return <ShieldDispatchRecord>[];
    try {
      final list = jsonDecode(raw) as List<dynamic>;
      return list
          .map((e) => ShieldDispatchRecord.fromJson(e as Map<String, dynamic>))
          .toList();
    } catch (_) {
      return <ShieldDispatchRecord>[];
    }
  }

  Future<void> retryPending() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    if (prefs.getBool(HazardShieldPrefs.manualStop) ?? false) return;

    final queue = await loadQueue();
    for (var item in queue) {
      if (item.deliveredOffline && item.deliveredOnline) continue;

      if (!item.deliveredOffline && offlineMeshSender != null) {
        try {
          final ok = await offlineMeshSender!(item);
          if (ok) {
            item = item.copyWith(deliveredOffline: true);
            await _upsertRecord(item);
          }
        } catch (_) {}
      }

      if (!item.deliveredOnline) {
        final ok = onlineFallbackSender != null
            ? await onlineFallbackSender!(item)
            : await _sendToFirebaseFallback(item);
        if (ok) {
          item = item.copyWith(deliveredOnline: true);
          await _upsertRecord(item);
        }
      }
    }
  }

  Future<void> _upsertRecord(ShieldDispatchRecord record) async {
    final current = await loadQueue();
    final idx = current.indexWhere((e) => e.id == record.id);
    if (idx >= 0) {
      current[idx] = record;
    } else {
      current.insert(0, record);
    }
    final trimmed = current.take(50).toList();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      HazardShieldPrefs.dispatchQueue,
      jsonEncode(trimmed.map((e) => e.toJson()).toList()),
    );
  }
}

// ============================================================================
// 9) خدمة الخلفية — stream واحد + حفظ آخر إنذار + ميكروفون اختياري
// ============================================================================

class HazardBackgroundShield {
  HazardBackgroundShield._();
  static final HazardBackgroundShield instance = HazardBackgroundShield._();

  bool _configured = false;

  Future<void> initAndStart() async {
    await _ensureChannels();
    unawaited(
      ShieldLocationProvider.instance.captureCurrentLocation(
        requestPermissionIfMissing: true,
      ),
    );

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(HazardShieldPrefs.enabled, true);
    await prefs.setBool(HazardShieldPrefs.manualStop, false);

    final service = FlutterBackgroundService();
    if (!_configured) {
      await service.configure(
        androidConfiguration: AndroidConfiguration(
          onStart: _onShieldServiceStart,
          autoStart: true,
          autoStartOnBoot: true,
          isForegroundMode: true,
          foregroundServiceTypes: [
            AndroidForegroundType.dataSync,
            AndroidForegroundType.location,
          ],
          notificationChannelId: _kShieldChannelId,
          initialNotificationTitle: 'الناصح • درع الزلازل والانفجار',
          initialNotificationContent: 'المراقبة نشطة والهاتف في الجيب',
          foregroundServiceNotificationId: _kShieldFgNotifId,
        ),
        iosConfiguration: IosConfiguration(
          autoStart: true,
          onForeground: _onShieldServiceStart,
          onBackground: _onIosShieldBg,
        ),
      );
      _configured = true;
    }

    if (!await service.isRunning()) {
      await service.startService();
    } else {
      service.invoke('syncConfig');
    }
  }

  Future<void> stop() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(HazardShieldPrefs.enabled, false);
    await prefs.setBool(HazardShieldPrefs.manualStop, true);
    await prefs.setBool(HazardShieldPrefs.alarmActive, false);

    final service = FlutterBackgroundService();
    if (await service.isRunning()) {
      service.invoke('stopShield');
    }
    await RecordAcousticBridge.instance.stop();
    await _shieldNotifs.cancel(_kShieldAlertNotifId);
  }

  Future<void> acknowledgeSafe() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    await prefs.setBool(HazardShieldPrefs.alarmActive, false);
    await prefs.remove(HazardShieldPrefs.pendingSosJson);

    final service = FlutterBackgroundService();
    if (await service.isRunning()) {
      service.invoke('ackSafe');
    }
    await _shieldNotifs.cancel(_kShieldAlertNotifId);
  }

  Future<bool> isRunning() async {
    try {
      return await FlutterBackgroundService().isRunning();
    } catch (_) {
      return false;
    }
  }
}

Future<void> _ensureChannels() async {
  const init = InitializationSettings(
    android: AndroidInitializationSettings('@mipmap/ic_launcher'),
  );
  await _shieldNotifs.initialize(init);

  final android = _shieldNotifs.resolvePlatformSpecificImplementation<
      AndroidFlutterLocalNotificationsPlugin>();
  if (android != null) {
    await android.createNotificationChannel(
      const AndroidNotificationChannel(
        _kShieldChannelId,
        'درع الزلازل (خلفية)',
        description: 'إشعار ثابت لمراقبة الاهتزازات والهاتف في الجيب',
        importance: Importance.low,
        playSound: false,
        enableVibration: false,
      ),
    );
    await android.createNotificationChannel(
      const AndroidNotificationChannel(
        _kShieldAlertChannelId,
        'إنذار خطر بيئي',
        description: 'تنبيه فوري عند رصد اهتزاز أو انفجار',
        importance: Importance.max,
        playSound: true,
        enableVibration: true,
      ),
    );
  }
}

@pragma('vm:entry-point')
Future<bool> _onIosShieldBg(ServiceInstance service) async {
  WidgetsFlutterBinding.ensureInitialized();
  DartPluginRegistrant.ensureInitialized();
  return true;
}

@pragma('vm:entry-point')
void _onShieldServiceStart(ServiceInstance service) async {
  DartPluginRegistrant.ensureInitialized();
  if (service is AndroidServiceInstance) {
    await service.setAsForegroundService();
  }
  await _ensureChannels();

  unawaited(
    RecordAcousticBridge.instance.start(
      blastThresholdDb: 108.0,
      requestPermissionIfMissing: false,
    ),
  );

  final detector = EnvironmentalHazardDetector.instance;

  detector.start(onSample: (delta, g) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();

    final manualStop = prefs.getBool(HazardShieldPrefs.manualStop) ?? false;
    final enabled = prefs.getBool(HazardShieldPrefs.enabled) ?? true;
    if (manualStop || !enabled) return;

    final now = DateTime.now();

    HazardClassifierEngine.instance.feedSensorSample(
      accelDelta: delta,
      samplingHz: 10.0,
    );

    await prefs.setDouble(HazardShieldPrefs.lastAccelG, g);
    await prefs.setString(
      HazardShieldPrefs.lastHeartbeat,
      now.toIso8601String(),
    );
  });

  final eventSub = detector.events.listen((event) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();

    final manualStop = prefs.getBool(HazardShieldPrefs.manualStop) ?? false;
    final enabled = prefs.getBool(HazardShieldPrefs.enabled) ?? true;
    if (manualStop || !enabled) return;

    final now = DateTime.now();
    final lastAlertRaw = prefs.getString(HazardShieldPrefs.lastAlertAt);
    final lastAlert = lastAlertRaw != null ? DateTime.tryParse(lastAlertRaw) : null;
    if (lastAlert != null && now.difference(lastAlert) < detector.cooldown) {
      return;
    }
    await prefs.setString(HazardShieldPrefs.lastAlertAt, now.toIso8601String());

    final cls = HazardClassifierEngine.instance.lastResult;
    final resolvedCls = (cls == null ||
            cls.classification == HazardClassification.none)
        ? HazardClassificationResult(
            classification: event.kind == HazardKind.explosionCandidate
                ? HazardClassification.explosion
                : HazardClassification.earthquake,
            titleAr: event.kind == HazardKind.explosionCandidate
                ? 'انفجار (موجة صوتية / صدمة)'
                : 'زلزال (اهتزاز مستمر)',
            confidence: 0.85,
            peakAccelDelta: event.intensity,
            peakDb: event.kind == HazardKind.explosionCandidate
                ? event.intensity
                : 0,
            timestamp: now,
          )
        : cls;

    final count = (prefs.getInt(HazardShieldPrefs.alertCount) ?? 0) + 1;
    await prefs.setInt(HazardShieldPrefs.alertCount, count);
    await prefs.setBool(HazardShieldPrefs.alarmActive, true);
    await prefs.setString(
      HazardShieldPrefs.lastEventJson,
      jsonEncode(event.toJson()),
    );
    await prefs.setString(
      HazardShieldPrefs.pendingSosJson,
      jsonEncode(event.toJson()),
    );

    final geo = await ShieldLocationProvider.instance.captureCurrentLocation();
    final friends =
        prefs.getStringList(HazardShieldPrefs.trustedFriends) ?? <String>[];

    if (friends.isNotEmpty) {
      await ShieldOfflineDispatcher.instance.dispatchHazard(
        event: event,
        classification: resolvedCls,
        recipients: friends,
        location: geo,
      );
    }

    final locText = geo == null
        ? 'بدون إحداثيات'
        : '${geo.latitude.toStringAsFixed(4)}, ${geo.longitude.toStringAsFixed(4)}';

    await _shieldNotifs.show(
      _kShieldAlertNotifId,
      resolvedCls.titleAr,
      'الشدة ${event.intensity.toStringAsFixed(1)} • الموقع: $locText',
      const NotificationDetails(
        android: AndroidNotificationDetails(
          _kShieldAlertChannelId,
          'إنذار خطر بيئي',
          importance: Importance.max,
          priority: Priority.high,
          fullScreenIntent: true,
        ),
      ),
    );

    service.invoke('hazardDetected', event.toJson());
  });

  service.on('ackSafe').listen((_) async {
    await _shieldNotifs.cancel(_kShieldAlertNotifId);
  });

  service.on('syncConfig').listen((_) async {
    if (service is AndroidServiceInstance) {
      await service.setForegroundNotificationInfo(
        title: 'الناصح • درع الزلازل والانفجار',
        content: 'المراقبة نشطة والهاتف في الجيب',
      );
    }
  });

  service.on('stopShield').listen((_) async {
    await eventSub.cancel();
    await detector.stop();
    await RecordAcousticBridge.instance.stop();
    await _shieldNotifs.cancel(_kShieldAlertNotifId);
    await service.stopSelf();
  });
}

// ============================================================================
// 10) زر الشاشة الرئيسية
// ============================================================================

class HazardShieldHomeButton extends StatelessWidget {
  final String label;
  final int countdownSeconds;

  const HazardShieldHomeButton({
    super.key,
    this.label = 'درع الزلازل والانفجار',
    this.countdownSeconds = 15,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: const LinearGradient(
          colors: [Color(0xFF091224), Color(0xFF172554), Color(0xFF0F172A)],
          begin: Alignment.topRight,
          end: Alignment.bottomLeft,
        ),
        border: Border.all(
          color: const Color(0xFF38BDF8).withValues(alpha: 0.75),
        ),
        boxShadow: [
          BoxShadow(
            color: const Color(0xFF0284C7).withValues(alpha: 0.32),
            blurRadius: 20,
            offset: const Offset(0, 8),
          ),
        ],
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () {
            Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => HazardShieldScreen(
                  countdownSeconds: countdownSeconds,
                ),
              ),
            );
          },
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 14),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Container(
                  padding: const EdgeInsets.all(9),
                  decoration: BoxDecoration(
                    color: const Color(0xFF38BDF8).withValues(alpha: 0.18),
                    borderRadius: BorderRadius.circular(13),
                  ),
                  child: const Icon(
                    Icons.radar_rounded,
                    color: Color(0xFF38BDF8),
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Text(
                  label,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: 14.5,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

// ============================================================================
// 11) شاشة الدرع
// ============================================================================

class HazardShieldScreen extends StatefulWidget {
  final int countdownSeconds;

  const HazardShieldScreen({
    super.key,
    this.countdownSeconds = 15,
  });

  @override
  State<HazardShieldScreen> createState() => _HazardShieldScreenState();
}

class _HazardShieldScreenState extends State<HazardShieldScreen>
    with SingleTickerProviderStateMixin {
  final TextEditingController _friendController = TextEditingController();

  late final AnimationController _radarCtrl;
  StreamSubscription<AccelerometerEvent>? _liveAccelSub;
  StreamSubscription? _serviceEventSub;
  StreamSubscription<SmartDmsAlert>? _dmsSub;
  Timer? _pollTimer;
  Timer? _countdownTimer;

  bool _bgActive = false;
  bool _micActive = false;
  bool _dmsActive = false;
  bool _alarmActive = false;
  bool _dispatched = false;

  String _dmsActivity = 'unknown';
  RiskLevel _dmsRisk = RiskLevel.safe;

  double _accelG = 1.0;
  double _lastDb = 0;
  int _alertCount = 0;
  int _countdown = 0;
  String _heartbeat = '—';

  ShieldGeoPoint? _geo;
  EnvironmentalHazardEvent? _lastEvent;
  HazardClassificationResult? _classification;
  List<String> _trustedFriends = <String>[];
  List<ShieldDispatchRecord> _queue = <ShieldDispatchRecord>[];

  @override
  void initState() {
    super.initState();
    _radarCtrl = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 3),
    )..repeat();
    _dmsActive = SmartDmsService.instance.isRunning;
    _dmsActivity = SmartDmsService.instance.activity;
    _dmsSub = SmartDmsService.instance.alerts.listen((alert) {
      if (!mounted) return;
      setState(() {
        _dmsRisk = alert.level;
        _dmsActivity = (alert.details['activity'] as String?) ??
            SmartDmsService.instance.activity;
      });
    });
    _loadInitialAndSync();
    _startLivePocketPreview();
    _listenToServiceEvents();
    _pollTimer = Timer.periodic(const Duration(milliseconds: 1500), (_) {
      unawaited(_syncState());
    });
  }

  void _startLivePocketPreview() {
    _liveAccelSub = accelerometerEventStream(
      samplingPeriod: const Duration(milliseconds: 140),
    ).listen((ev) {
      final mag = sqrt(ev.x * ev.x + ev.y * ev.y + ev.z * ev.z);
      final delta = (mag - 9.81).abs();
      final res = HazardClassifierEngine.instance.feedSensorSample(
        accelDelta: delta,
      );
      if (!mounted) return;
      setState(() {
        _accelG = mag / 9.81;
        if (res.classification != HazardClassification.none) {
          _classification = res;
        }
      });
    }, onError: (_) {});
  }

  void _listenToServiceEvents() {
    final service = FlutterBackgroundService();
    _serviceEventSub = service.on('hazardDetected').listen((_) {
      if (!mounted) return;
      unawaited(_syncState());
    });
  }

  Future<void> _loadInitialAndSync() async {
    final friends = await HazardClassifierEngine.instance.loadTrustedFriends();
    final savedCls = await HazardClassifierEngine.instance.loadLastResult();
    final queue = await ShieldOfflineDispatcher.instance.loadQueue();
    final cachedGeo = await ShieldLocationProvider.instance.loadCachedLocation();
    if (!mounted) return;
    setState(() {
      _trustedFriends = friends;
      _classification = savedCls;
      _queue = queue;
      _geo = cachedGeo;
    });
    unawaited(_refreshGeo());
    await _syncState();
  }

  Future<void> _refreshGeo() async {
    final p = await ShieldLocationProvider.instance.captureCurrentLocation(
      requestPermissionIfMissing: true,
    );
    if (!mounted || p == null) return;
    setState(() => _geo = p);
  }

  Future<void> _syncState() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();

    final running = await HazardBackgroundShield.instance.isRunning();
    final alarm = prefs.getBool(HazardShieldPrefs.alarmActive) ?? false;
    final accel = prefs.getDouble(HazardShieldPrefs.lastAccelG) ?? _accelG;
    final count = prefs.getInt(HazardShieldPrefs.alertCount) ?? 0;
    final hbRaw = prefs.getString(HazardShieldPrefs.lastHeartbeat);
    final queue = await ShieldOfflineDispatcher.instance.loadQueue();
    final cachedGeo = await ShieldLocationProvider.instance.loadCachedLocation();

    EnvironmentalHazardEvent? ev;
    final evRaw = prefs.getString(HazardShieldPrefs.lastEventJson);
    if (evRaw != null && evRaw.isNotEmpty) {
      try {
        ev = EnvironmentalHazardEvent.fromJson(
          jsonDecode(evRaw) as Map<String, dynamic>,
        );
      } catch (_) {}
    }

    final micDb = RecordAcousticBridge.instance.lastDb;
    if (micDb > 0) {
      final cls = HazardClassifierEngine.instance.feedSensorSample(
        decibels: micDb,
      );
      if (cls.classification != HazardClassification.none) {
        _classification = cls;
      }
    }

    if (!mounted) return;
    setState(() {
      _bgActive = running;
      _micActive = RecordAcousticBridge.instance.isListening;
      _dmsActive = SmartDmsService.instance.isRunning;
      _dmsActivity = SmartDmsService.instance.activity;
      _lastDb = micDb;
      _alarmActive = alarm;
      _accelG = accel;
      _alertCount = count;
      _lastEvent = ev;
      _queue = queue;
      if (cachedGeo != null) _geo = cachedGeo;
      if (hbRaw != null) {
        final dt = DateTime.tryParse(hbRaw);
        if (dt != null) {
          _heartbeat =
              '${dt.hour.toString().padLeft(2, '0')}:${dt.minute.toString().padLeft(2, '0')}:${dt.second.toString().padLeft(2, '0')}';
        }
      }
    });

    if (alarm && !_dispatched && _countdown == 0 && ev != null) {
      _startCountdown(ev);
    }
  }

  void _startCountdown(EnvironmentalHazardEvent ev) {
    _countdownTimer?.cancel();
    setState(() => _countdown = widget.countdownSeconds);

    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (t) async {
      if (!mounted) {
        t.cancel();
        return;
      }
      if (_countdown <= 1) {
        t.cancel();
        setState(() {
          _countdown = 0;
          _dispatched = true;
        });
        await _dispatchNow(ev);
      } else {
        setState(() => _countdown--);
      }
    });
  }

  Future<void> _dispatchNow(EnvironmentalHazardEvent ev) async {
    final geo = _geo ??
        await ShieldLocationProvider.instance.captureCurrentLocation(
          requestPermissionIfMissing: true,
        );
    final cls = _classification ??
        HazardClassifierEngine.instance.feedSensorSample(
          accelDelta: ev.kind == HazardKind.earthquakeTremor ? ev.intensity : 0,
          decibels: ev.kind == HazardKind.explosionCandidate ? ev.intensity : 0,
        );
    final channel = await ShieldOfflineDispatcher.instance.dispatchHazard(
      event: ev,
      classification: cls,
      recipients: _trustedFriends,
      location: geo,
    );
    await _syncState();
    if (!mounted) return;
    final msg = switch (channel) {
      DispatchChannel.offlineMesh => 'تم الإرسال أوفلاين عبر Mesh مع الإحداثيات',
      DispatchChannel.onlineFallback => 'تم الإرسال عبر Firebase مع الإحداثيات',
      DispatchChannel.queuedRetry => 'حُفظ في الطابور لإعادة المحاولة تلقائياً',
    };
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _addFriend() async {
    final val = _friendController.text.trim();
    if (val.isEmpty) return;
    final updated = <String>[..._trustedFriends, val];
    await HazardClassifierEngine.instance.saveTrustedFriends(updated);
    _friendController.clear();
    final reloaded = await HazardClassifierEngine.instance.loadTrustedFriends();
    if (!mounted) return;
    setState(() => _trustedFriends = reloaded);
  }

  Future<void> _removeFriend(String target) async {
    final updated = _trustedFriends.where((e) => e != target).toList();
    await HazardClassifierEngine.instance.saveTrustedFriends(updated);
    if (!mounted) return;
    setState(() => _trustedFriends = updated);
  }

  Future<void> _toggleBackground(bool value) async {
    if (value) {
      await HazardBackgroundShield.instance.initAndStart();
    } else {
      _countdownTimer?.cancel();
      await HazardBackgroundShield.instance.stop();
    }
    await _syncState();
  }

  Future<void> _toggleMic(bool value) async {
    if (value) {
      final ok = await RecordAcousticBridge.instance.start(
        blastThresholdDb: 108.0,
        onPeak: (db) {
          final cls = HazardClassifierEngine.instance.feedSensorSample(
            decibels: db,
          );
          if (mounted) setState(() => _classification = cls);
        },
      );
      if (!ok && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تعذّر تشغيل الميكروفون، تحقق من الإذن')),
        );
      }
    } else {
      await RecordAcousticBridge.instance.stop();
    }
    await _syncState();
  }

  Future<void> _toggleSmartDms(bool value) async {
    if (value) {
      await SmartDmsService.instance.start();
    } else {
      await SmartDmsService.instance.stop();
    }
    if (!mounted) return;
    setState(() {
      _dmsActive = SmartDmsService.instance.isRunning;
      _dmsActivity = SmartDmsService.instance.activity;
      if (!value) _dmsRisk = RiskLevel.safe;
    });
  }

  Future<void> _confirmSafe() async {
    _countdownTimer?.cancel();
    SmartDmsService.instance.confirmAlive();
    await HazardBackgroundShield.instance.acknowledgeSafe();
    if (!mounted) return;
    setState(() {
      _alarmActive = false;
      _dispatched = false;
      _countdown = 0;
      _dmsRisk = RiskLevel.safe;
    });
  }

  @override
  void dispose() {
    _radarCtrl.dispose();
    _friendController.dispose();
    _countdownTimer?.cancel();
    _pollTimer?.cancel();
    unawaited(_liveAccelSub?.cancel());
    unawaited(_serviceEventSub?.cancel());
    unawaited(_dmsSub?.cancel());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final danger = _alarmActive || _countdown > 0;
    final accent = danger ? const Color(0xFFEF4444) : const Color(0xFF38BDF8);
    final clsText = _classification?.titleAr ?? 'الرادار يراقب الاهتزاز والصوت';
    final confPct = ((_classification?.confidence ?? 0) * 100).toStringAsFixed(0);
    final latestRec = _queue.isNotEmpty ? _queue.first : null;
    final freqHz = (_classification?.dominantFreqHz ?? 0).toStringAsFixed(1);

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF050811),
        appBar: AppBar(
          backgroundColor: Colors.transparent,
          elevation: 0,
          title: const Text(
            'درع الزلازل والانفجار',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.w800),
          ),
          iconTheme: const IconThemeData(color: Colors.white),
          actions: [
            Padding(
              padding: const EdgeInsets.only(left: 12),
              child: Chip(
                backgroundColor: const Color(0xFF0F172A),
                side: BorderSide(color: accent.withValues(alpha: 0.6)),
                label: Text(
                  _bgActive ? 'وضع الجيب نشط' : 'استعداد',
                  style: TextStyle(
                    color: accent,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(18),
          children: [
            Container(
              padding: const EdgeInsets.all(22),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  colors: [
                    accent.withValues(alpha: 0.18),
                    const Color(0xFF0B1324),
                    const Color(0xFF060911),
                  ],
                  begin: Alignment.topRight,
                  end: Alignment.bottomLeft,
                ),
                borderRadius: BorderRadius.circular(28),
                border: Border.all(color: accent.withValues(alpha: 0.65)),
              ),
              child: Column(
                children: [
                  RepaintBoundary(
                    child: SizedBox(
                      width: 118,
                      height: 118,
                      child: AnimatedBuilder(
                        animation: _radarCtrl,
                        builder: (_, __) {
                          return CustomPaint(
                            painter: _RadarPulsePainter(
                              progress: _radarCtrl.value,
                              color: accent,
                            ),
                            child: Center(
                              child: Icon(
                                danger
                                    ? Icons.warning_amber_rounded
                                    : Icons.shield_rounded,
                                color: Colors.white,
                                size: 40,
                              ),
                            ),
                          );
                        },
                      ),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    clsText,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 19,
                      fontWeight: FontWeight.w900,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'الثقة $confPct% • التردد $freqHz Hz • Mesh + Firebase',
                    style: TextStyle(color: accent, fontWeight: FontWeight.w700),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.white12),
              ),
              child: Row(
                children: [
                  const Icon(Icons.my_location_rounded, color: Color(0xFF38BDF8)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'إحداثيات الطوارئ المرفقة بالبلاغ',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 13,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          _geo == null
                              ? 'جاري التقاط الإحداثيات...'
                              : '${_geo!.latitude.toStringAsFixed(5)}, ${_geo!.longitude.toStringAsFixed(5)} (±${_geo!.accuracyMeters.toStringAsFixed(0)}m)',
                          style: const TextStyle(
                            color: Color(0xFF94A3B8),
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'تحديث الإحداثيات',
                    onPressed: _refreshGeo,
                    icon: const Icon(Icons.refresh_rounded, color: Colors.white70),
                  ),
                  if (_geo != null)
                    IconButton(
                      tooltip: 'نسخ الإحداثيات',
                      onPressed: () async {
                        await Clipboard.setData(
                          ClipboardData(text: _geo!.mapsUrl),
                        );
                        if (!context.mounted) return;
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(content: Text('تم نسخ رابط الموقع')),
                        );
                      },
                      icon: const Icon(Icons.copy_rounded, color: Color(0xFF38BDF8)),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _MetricTile(
                    title: 'التسارع',
                    value: '${_accelG.toStringAsFixed(2)} g',
                    icon: Icons.vibration_rounded,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _MetricTile(
                    title: 'الصوت',
                    value: '${_lastDb.toStringAsFixed(0)} dB',
                    icon: Icons.graphic_eq_rounded,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            Row(
              children: [
                Expanded(
                  child: _MetricTile(
                    title: 'التنبيهات',
                    value: '$_alertCount',
                    icon: Icons.notifications_active_rounded,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _MetricTile(
                    title: 'آخر نبض',
                    value: _heartbeat,
                    icon: Icons.favorite_rounded,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            _SwitchCard(
              title: 'العمل في الخلفية (والهاتف في الجيب)',
              subtitle: 'إرسال تلقائي مع الإحداثيات ما لم تُوقف الخدمة يدوياً',
              value: _bgActive,
              onChanged: _toggleBackground,
            ),
            const SizedBox(height: 10),
            _SwitchCard(
              title: 'التقاط الصوت عبر الميكروفون',
              subtitle: 'تمييز موجة الزلزال عن قمة الانفجار (FFT)',
              value: _micActive,
              onChanged: _toggleMic,
            ),
            const SizedBox(height: 10),
            _SwitchCard(
              title: 'DMS الذكي (حركة وسقوط)',
              subtitle: 'النشاط: $_dmsActivity • المستوى: ${_dmsRisk.name}',
              value: _dmsActive,
              onChanged: _toggleSmartDms,
            ),
            const SizedBox(height: 14),
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFF0F172A),
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: Colors.white12),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'قائمة الأصدقاء المستهدفين بالإرسال',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: _friendController,
                          style: const TextStyle(color: Colors.white),
                          decoration: InputDecoration(
                            hintText: 'معرّف صديق أو رقم/رمز Mesh',
                            hintStyle: const TextStyle(color: Colors.white38),
                            filled: true,
                            fillColor: const Color(0xFF050811),
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                            contentPadding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 10,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        onPressed: _addFriend,
                        child: const Text('إضافة'),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  if (_trustedFriends.isEmpty)
                    const Text(
                      'لم تضف أصدقاء بعد',
                      style: TextStyle(color: Colors.white54, fontSize: 12.5),
                    )
                  else
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _trustedFriends
                          .map(
                            (f) => Chip(
                              label: Text(f),
                              onDeleted: () => _removeFriend(f),
                            ),
                          )
                          .toList(),
                    ),
                ],
              ),
            ),
            if (latestRec != null) ...[
              const SizedBox(height: 12),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFF0F172A),
                  borderRadius: BorderRadius.circular(20),
                  border: Border.all(color: Colors.white12),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'آخر بلاغ: ${latestRec.titleAr}',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            latestRec.deliveredOffline
                                ? 'أوفلاين Mesh: تم'
                                : latestRec.deliveredOnline
                                    ? 'Firebase: تم'
                                    : 'في الطابور بانتظار الإرسال',
                            style: const TextStyle(
                              color: Color(0xFF38BDF8),
                              fontSize: 12,
                            ),
                          ),
                          if (latestRec.location != null)
                            Text(
                              'GPS: ${latestRec.location!.latitude.toStringAsFixed(4)}, ${latestRec.location!.longitude.toStringAsFixed(4)}',
                              style: const TextStyle(
                                color: Colors.white54,
                                fontSize: 11.5,
                              ),
                            ),
                        ],
                      ),
                    ),
                    TextButton(
                      onPressed: () async {
                        await ShieldOfflineDispatcher.instance.retryPending();
                        await _syncState();
                      },
                      child: const Text('إعادة محاولة'),
                    ),
                  ],
                ),
              ),
            ],
            if (_countdown > 0) ...[
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(14),
                decoration: BoxDecoration(
                  color: const Color(0xFFEF4444).withValues(alpha: 0.18),
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: const Color(0xFFEF4444)),
                ),
                child: Text(
                  'إرسال نداء مع الإحداثيات خلال $_countdown ثانية',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 14),
            if (_lastEvent != null && _trustedFriends.isNotEmpty)
              OutlinedButton.icon(
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF38BDF8),
                  side: const BorderSide(color: Color(0xFF38BDF8)),
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                  ),
                ),
                onPressed: () => _dispatchNow(_lastEvent!),
                icon: const Icon(Icons.send_rounded),
                label: Text(
                  'إرسال فوري بالإحداثيات إلى ${_trustedFriends.length} صديق',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            const SizedBox(height: 10),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFF22C55E),
                foregroundColor: const Color(0xFF052E16),
                padding: const EdgeInsets.symmetric(vertical: 15),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
              onPressed: _confirmSafe,
              icon: const Icon(Icons.check_circle_outline),
              label: const Text(
                'أنا بخير • إلغاء التنبيه وإعادة الضبط',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 15),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _RadarPulsePainter extends CustomPainter {
  final double progress;
  final Color color;

  const _RadarPulsePainter({required this.progress, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxR = size.width / 2;

    for (var i = 0; i < 2; i++) {
      final p = (progress + i * 0.5) % 1.0;
      final paint = Paint()
        ..color = color.withValues(alpha: (1 - p) * 0.42)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2.2;
      canvas.drawCircle(center, maxR * (0.35 + p * 0.65), paint);
    }

    final fillPaint = Paint()..color = color.withValues(alpha: 0.16);
    canvas.drawCircle(center, maxR * 0.36, fillPaint);
  }

  @override
  bool shouldRepaint(covariant _RadarPulsePainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
}

class _MetricTile extends StatelessWidget {
  final String title;
  final String value;
  final IconData icon;

  const _MetricTile({
    required this.title,
    required this.value,
    required this.icon,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, color: const Color(0xFF38BDF8), size: 20),
          const SizedBox(height: 8),
          Text(title, style: const TextStyle(color: Colors.white60, fontSize: 12)),
          const SizedBox(height: 2),
          Text(
            value,
            style: const TextStyle(
              color: Colors.white,
              fontWeight: FontWeight.w800,
              fontSize: 16,
            ),
          ),
        ],
      ),
    );
  }
}

class _SwitchCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final bool value;
  final ValueChanged<bool> onChanged;

  const _SwitchCard({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    return Container(
      decoration: BoxDecoration(
        color: const Color(0xFF0F172A),
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.white12),
      ),
      child: SwitchListTile(
        value: value,
        onChanged: onChanged,
        activeColor: const Color(0xFF38BDF8),
        title: Text(
          title,
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w700),
        ),
        subtitle: Text(
          subtitle,
          style: const TextStyle(color: Colors.white60, fontSize: 12),
        ),
      ),
    );
  }
}
