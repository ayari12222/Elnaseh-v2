import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:sensors_plus/sensors_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// نتيجة تقييم الخطر
enum RiskLevel {
  safe,
  suspicious,
  dangerous,
  critical,
}

/// حدث كشف الخطر
class SmartDmsAlert {
  final RiskLevel level;
  final String reason;
  final DateTime timestamp;
  final Map<String, dynamic> details;

  SmartDmsAlert({
    required this.level,
    required this.reason,
    required this.timestamp,
    this.details = const {},
  });
}

/// خدمة DMS الذكي مع منع الإنذارات الكاذبة وتتبع التفاعل ودورة الحياة
class SmartDmsService {
  SmartDmsService._();
  static final SmartDmsService instance = SmartDmsService._();

  // ==================== الحالة ====================
  bool _running = false;
  bool _disposed = false;
  AppLifecycleState? _lifecycleState;

  StreamSubscription<AccelerometerEvent>? _accelSub;
  StreamSubscription<GyroscopeEvent>? _gyroSub;

  Timer? _inactivityTimer;
  Timer? _fallConfirmTimer;
  Timer? _alertEscalationTimer;

  DateTime _lastMovement = DateTime.now();
  DateTime? _lastFallTime;
  double _lastAccelMagnitude = 0;
  double _lastGyroMagnitude = 0;

  String _activity = 'unknown';

  int? _bedtimeStartMinutes;
  int? _bedtimeEndMinutes;
  bool _isNightTime = false;

  int _alertLevel = 0; // 0=آمن, 1=خفيف, 2=قوي, 3=SOS
  DateTime? _lastEscalationAt;
  final List<String> _alertReasons = [];

  final StreamController<SmartDmsAlert> _alertController =
      StreamController<SmartDmsAlert>.broadcast();
  Stream<SmartDmsAlert> get alerts => _alertController.stream;

  // ==================== الإعدادات ====================
  static const double _gravity = 9.81;
  static const double _fallAccelThreshold = 24.5;
  static const double _fallGyroThreshold = 4.5;

  static const double _movementDeltaThreshold = 1.2;
  static const double _highMovementDeltaThreshold = 6.5;

  static const Duration _inactivityThreshold = Duration(minutes: 30);
  static const Duration _fallConfirmDelay = Duration(seconds: 30);
  static const Duration _alertEscalationDelay = Duration(seconds: 30);
  static const Duration _sosDelay = Duration(seconds: 60);

  // ==================== التشغيل ====================
  Future<void> start() async {
    if (_running || _disposed) return;

    _running = true;
    _lastMovement = DateTime.now();
    _lastFallTime = null;
    _alertLevel = 0;
    _alertReasons.clear();
    _lastEscalationAt = null;

    await _loadPreferences();
    _isNightTime = computeIsNightTime();

    _startAccelListener();
    _startGyroListener();
    _startInactivityCheck();
    _startAlertTimer();

    debugPrint('[SmartDms] started');
  }

  Future<void> stop() async {
    if (!_running) return;
    _running = false;
    await _cancelSubscriptionsAndTimers();
    debugPrint('[SmartDms] stopped');
  }

  Future<void> _cancelSubscriptionsAndTimers() async {
    await _accelSub?.cancel();
    await _gyroSub?.cancel();
    _accelSub = null;
    _gyroSub = null;

    _inactivityTimer?.cancel();
    _fallConfirmTimer?.cancel();
    _alertEscalationTimer?.cancel();
    _inactivityTimer = null;
    _fallConfirmTimer = null;
    _alertEscalationTimer = null;
  }

  Future<void> _loadPreferences() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final bedtimeStart = prefs.getString('smart_dms_bedtime_start');
      final bedtimeEnd = prefs.getString('smart_dms_bedtime_end');
      if (bedtimeStart != null && bedtimeEnd != null) {
        _bedtimeStartMinutes = _parseMinutes(bedtimeStart);
        _bedtimeEndMinutes = _parseMinutes(bedtimeEnd);
      }
    } catch (e) {
      debugPrint('[SmartDms] load prefs error: $e');
    }
  }

  int? _parseMinutes(String s) {
    try {
      final parts = s.split(':');
      if (parts.length != 2) return null;
      final h = int.parse(parts[0]);
      final m = int.parse(parts[1]);
      if (h < 0 || h > 23 || m < 0 || m > 59) return null;
      return h * 60 + m;
    } catch (_) {
      return null;
    }
  }

  // ==================== مستشعرات ====================
  void _startAccelListener() {
    if (!_running || _disposed) return;
    _accelSub = accelerometerEventStream(
      samplingPeriod: const Duration(milliseconds: 200),
    ).listen(
      (event) {
        if (!_running || _disposed) return;
        final magnitude = sqrt(
          event.x * event.x + event.y * event.y + event.z * event.z,
        );
        _lastAccelMagnitude = magnitude;
        final delta = (magnitude - _gravity).abs();

        if (delta > _movementDeltaThreshold &&
            delta < _highMovementDeltaThreshold) {
          _lastMovement = DateTime.now();
          _activity = 'walking';
        } else if (delta >= _highMovementDeltaThreshold) {
          _lastMovement = DateTime.now();
          _activity = 'running';
        } else {
          _activity = 'still';
        }

        if (magnitude >= _fallAccelThreshold) {
          _onFallDetected(
            'تسارع مفاجئ (${(magnitude / _gravity).toStringAsFixed(1)}g)',
          );
        }
      },
      onError: (e) {
        debugPrint('[SmartDms] accel error: $e');
      },
      cancelOnError: false,
    );
  }

  void _startGyroListener() {
    if (!_running || _disposed) return;
    _gyroSub = gyroscopeEventStream(
      samplingPeriod: const Duration(milliseconds: 200),
    ).listen(
      (event) {
        if (!_running || _disposed) return;
        final magnitude = sqrt(
          event.x * event.x + event.y * event.y + event.z * event.z,
        );
        _lastGyroMagnitude = magnitude;

        if (magnitude >= _fallGyroThreshold) {
          _lastMovement = DateTime.now();
        }
      },
      onError: (e) {
        debugPrint('[SmartDms] gyro error: $e');
      },
      cancelOnError: false,
    );
  }

  // ==================== كشف السقوط ====================
  void _onFallDetected(String reason) {
    final now = DateTime.now();
    if (_lastFallTime != null &&
        now.difference(_lastFallTime!) < const Duration(seconds: 10)) {
      return;
    }
    _lastFallTime = now;

    _fallConfirmTimer?.cancel();
    _fallConfirmTimer = Timer(_fallConfirmDelay, () {
      if (!_running || _disposed) return;
      final stillDuration = DateTime.now().difference(_lastMovement);
      if (stillDuration >= _fallConfirmDelay) {
        _raiseAlert(
          RiskLevel.suspicious,
          'سقوط محتمل + عدم حركة',
          details: {
            'reason': reason,
            'accel': _lastAccelMagnitude.toStringAsFixed(2),
            'stillDuration': stillDuration.inSeconds,
          },
        );
      }
    });
  }

  // ==================== كشف عدم الحركة ====================
  void _startInactivityCheck() {
    if (!_running || _disposed) return;
    _inactivityTimer?.cancel();
    _inactivityTimer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (!_running || _disposed) return;
      _isNightTime = computeIsNightTime();

      final inactiveDuration = DateTime.now().difference(_lastMovement);
      final baseThreshold = _lifecycleState == AppLifecycleState.paused ||
              _lifecycleState == AppLifecycleState.detached
          ? _inactivityThreshold * 2
          : _inactivityThreshold;
      final threshold = _isNightTime ? baseThreshold * 2 : baseThreshold;

      if (inactiveDuration > threshold) {
        _raiseAlert(
          RiskLevel.suspicious,
          'عدم حركة مطول',
          details: {
            'inactiveMinutes': inactiveDuration.inMinutes,
            'activity': _activity,
            'isNightTime': _isNightTime,
            'lifecycleState': _lifecycleState?.name ?? 'unknown',
          },
        );
      }
    });
  }

  // ==================== تصعيد التنبيه ====================
  void _startAlertTimer() {
    if (!_running || _disposed) return;
    _alertEscalationTimer?.cancel();
    _alertEscalationTimer = Timer.periodic(const Duration(seconds: 10), (_) {
      if (!_running || _disposed || _alertLevel == 0) return;
      _escalateAlert();
    });
  }

  void _raiseAlert(
    RiskLevel level,
    String reason, {
    Map<String, dynamic> details = const {},
  }) {
    if (_alertReasons.contains(reason)) return;

    _alertReasons.add(reason);
    final now = DateTime.now();
    _lastEscalationAt ??= now;

    final newLevel = _levelToInt(level);
    if (newLevel > _alertLevel) {
      _alertLevel = newLevel;
      _lastEscalationAt = now;
      _emitAlert(level, reason, details);
    }
  }

  void _escalateAlert() {
    if (_lastEscalationAt == null) return;
    final now = DateTime.now();
    final sinceLast = now.difference(_lastEscalationAt!);

    if (_alertLevel == 1 && sinceLast >= _alertEscalationDelay) {
      _alertLevel = 2;
      _lastEscalationAt = now;
      _emitAlert(RiskLevel.dangerous, 'تصعيد إلى تنبيه قوي', const {});
    } else if (_alertLevel == 2 && sinceLast >= _sosDelay) {
      _alertLevel = 3;
      _lastEscalationAt = now;
      _emitAlert(RiskLevel.critical, 'تصعيد إلى SOS', const {});
    }
  }

  void _emitAlert(
    RiskLevel level,
    String reason,
    Map<String, dynamic> details,
  ) {
    if (_disposed || _alertController.isClosed) return;
    final alert = SmartDmsAlert(
      level: level,
      reason: reason,
      timestamp: DateTime.now(),
      details: {
        'level': _alertLevel,
        'reasons': List<String>.from(_alertReasons),
        'activity': _activity,
        'accel': _lastAccelMagnitude.toStringAsFixed(2),
        'gyro': _lastGyroMagnitude.toStringAsFixed(2),
        'isNightTime': _isNightTime,
        'lifecycleState': _lifecycleState?.name ?? 'unknown',
        ...details,
      },
    );
    _alertController.add(alert);
    debugPrint('[SmartDms] ALERT [${level.name}]: $reason');
  }

  int _levelToInt(RiskLevel level) {
    switch (level) {
      case RiskLevel.safe:
        return 0;
      case RiskLevel.suspicious:
        return 1;
      case RiskLevel.dangerous:
        return 2;
      case RiskLevel.critical:
        return 3;
    }
  }

  // ==================== التفاعل ودورة الحياة ====================
  void recordInteraction() {
    if (_disposed) return;
    _lastMovement = DateTime.now();
    _lastFallTime = null;
    _fallConfirmTimer?.cancel();
  }

  void updateLifecycleState(AppLifecycleState state) {
    if (_disposed) return;
    _lifecycleState = state;
    if (state == AppLifecycleState.resumed) {
      _lastMovement = DateTime.now();
      _isNightTime = computeIsNightTime();
    }
  }

  // ==================== تأكيد "أنا بخير" ====================
  void confirmAlive() {
    _alertLevel = 0;
    _alertReasons.clear();
    _lastEscalationAt = null;
    _lastMovement = DateTime.now();
    _lastFallTime = null;
    _fallConfirmTimer?.cancel();
    debugPrint('[SmartDms] confirmed alive - reset');
  }

  // ==================== السياق ====================
  void updateContext({
    bool? isNightTime,
    DateTime? bedtimeStart,
    DateTime? bedtimeEnd,
  }) {
    if (isNightTime != null) _isNightTime = isNightTime;
    if (bedtimeStart != null) {
      _bedtimeStartMinutes = bedtimeStart.hour * 60 + bedtimeStart.minute;
    }
    if (bedtimeEnd != null) {
      _bedtimeEndMinutes = bedtimeEnd.hour * 60 + bedtimeEnd.minute;
    }
  }

  bool computeIsNightTime() {
    if (_bedtimeStartMinutes == null || _bedtimeEndMinutes == null) {
      final hour = DateTime.now().hour;
      return hour >= 22 || hour < 6;
    }
    final now = DateTime.now();
    final currentMinutes = now.hour * 60 + now.minute;

    if (_bedtimeStartMinutes! <= _bedtimeEndMinutes!) {
      return currentMinutes >= _bedtimeStartMinutes! &&
          currentMinutes < _bedtimeEndMinutes!;
    } else {
      return currentMinutes >= _bedtimeStartMinutes! ||
          currentMinutes < _bedtimeEndMinutes!;
    }
  }

  // ==================== الحالة ====================
  bool get isRunning => _running;
  int get alertLevel => _alertLevel;
  String get activity => _activity;
  double get lastAccelMagnitude => _lastAccelMagnitude;
  AppLifecycleState? get lifecycleState => _lifecycleState;
  List<String> get alertReasons => List.unmodifiable(_alertReasons);

  Future<void> dispose() async {
    if (_disposed) return;
    _running = false;
    _disposed = true;
    await _cancelSubscriptionsAndTimers();
    if (!_alertController.isClosed) {
      await _alertController.close();
    }
  }
}
