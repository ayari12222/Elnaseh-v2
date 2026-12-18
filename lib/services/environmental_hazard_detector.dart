import 'dart:async';
import 'dart:math';

import 'package:sensors_plus/sensors_plus.dart';

enum HazardKind {
  earthquakeTremor,
  explosionCandidate,
}

class EnvironmentalHazardEvent {
  final HazardKind kind;
  final double intensity; // m/s^2 للزلزال، أو dB تقريبي للصوت
  final DateTime timestamp;
  final bool corroborated; // تأكد بإشارة ثانية قريبة زمنياً

  const EnvironmentalHazardEvent({
    required this.kind,
    required this.intensity,
    required this.timestamp,
    this.corroborated = false,
  });
}

/// كاشف مستقل لاهتزاز الزلازل + مدخل لصوت الانفجار (عبر طبقة ميكروفون خارجية)
class EnvironmentalHazardDetector {
  EnvironmentalHazardDetector._();
  static final EnvironmentalHazardDetector instance =
      EnvironmentalHazardDetector._();

  static const double _gravity = 9.81;

  // إعدادات قابلة للتعديل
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
  bool _running = false;
  bool _disposed = false;

  Stream<EnvironmentalHazardEvent> get events => _controller.stream;
  bool get isRunning => _running && !_disposed;

  void start() {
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
        final delta = (mag - _gravity).abs();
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

  /// تُستدعى من طبقة الميكروفون الخارجية عند رصد قفزة صوتية حادة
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
