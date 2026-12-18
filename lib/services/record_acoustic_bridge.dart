import 'dart:async';
import 'dart:io';

import 'package:path_provider/path_provider.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:record/record.dart';

import 'hazard_background_shield.dart';

class RecordAcousticBridge {
  RecordAcousticBridge._();
  static final RecordAcousticBridge instance = RecordAcousticBridge._();

  AudioRecorder? _recorder;
  Timer? _pollTimer;
  bool _listening = false;
  double _lastDb = 0;

  bool get isListening => _listening;
  double get lastDb => _lastDb;

  Future<bool> start({
    double blastThresholdDb = 108.0,
    Duration pollInterval = const Duration(milliseconds: 220),
    void Function(double db)? onPeak,
  }) async {
    if (_listening) return true;

    final micStatus = await Permission.microphone.request();
    if (!micStatus.isGranted) return false;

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
          sampleRate: 16000,
          numChannels: 1,
        ),
        path: tempPath,
      );
    } catch (_) {
      await recorder.dispose();
      return false;
    }

    _recorder = recorder;
    _listening = true;

    _pollTimer?.cancel();
    _pollTimer = Timer.periodic(pollInterval, (_) async {
      if (!_listening || _recorder == null) return;
      try {
        final amp = await _recorder!.getAmplitude();
        final normalizedDb = (amp.current + 96.0).clamp(0.0, 140.0);
        _lastDb = normalizedDb;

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
  }
}
