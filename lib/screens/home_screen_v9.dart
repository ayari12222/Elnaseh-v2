import 'dart:async';
import 'package:flutter/material.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:torch_light/torch_light.dart';
import 'package:vibration/vibration.dart';

class HomeScreenV9 extends StatefulWidget {
  const HomeScreenV9({super.key});

  @override
  State<HomeScreenV9> createState() => _HomeScreenV9State();
}

class _HomeScreenV9State extends State<HomeScreenV9> {
  // اسم الملف داخل مجلد assets/ (Audioplayers يضيف assets/ تلقائياً مع AssetSource)
  static const String _sosSoundAsset = 'war-alarm-sound-long.mp3';

  final AudioPlayer _audioPlayer = AudioPlayer();
  Timer? _flashTimer;
  Timer? _vibrationTimer;

  bool _isSosActive = false;
  bool _isFlashOn = false;
  bool _isTogglingSos = false;

  @override
  void initState() {
    super.initState();
    _initAudioPlayer();
  }

  Future<void> _initAudioPlayer() async {
    try {
      await _audioPlayer.setReleaseMode(ReleaseMode.loop);
      await _audioPlayer.setVolume(1.0);
    } catch (_) {}
  }

  Future<void> _toggleSos() async {
    if (_isTogglingSos) return;
    _isTogglingSos = true;

    try {
      if (_isSosActive) {
        await _stopSos();
      } else {
        await _startSos();
      }
    } finally {
      _isTogglingSos = false;
    }
  }

  Future<void> _startSos() async {
    setState(() {
      _isSosActive = true;
    });

    // 1. تشغيل صوت الإنذار بشكل متكرر
    try {
      await _audioPlayer.stop();
      await _audioPlayer.setReleaseMode(ReleaseMode.loop);
      await _audioPlayer.setVolume(1.0);
      await _audioPlayer.play(AssetSource(_sosSoundAsset));
    } catch (e) {
      _showSnack('تعذر تشغيل صوت الطوارئ: $e');
    }

    // 2. تشغيل وميض الفلاش (Strobe)
    _startFlashLoop();

    // 3. تشغيل نمط الاهتزاز المتكرر
    _startVibrationLoop();
  }

  void _startFlashLoop() {
    _flashTimer?.cancel();
    _flashTimer = Timer.periodic(const Duration(milliseconds: 350), (_) async {
      if (!_isSosActive) return;
      try {
        if (_isFlashOn) {
          await TorchLight.disableTorch();
          _isFlashOn = false;
        } else {
          await TorchLight.enableTorch();
          _isFlashOn = true;
        }
      } catch (_) {
        // بعض الأجهزة لا تدعم الفلاش أو تكون الكاميرا مشغولة
      }
    });
  }

  void _startVibrationLoop() {
    _vibrationTimer?.cancel();
    _triggerSingleVibration();
    _vibrationTimer = Timer.periodic(const Duration(milliseconds: 1200), (_) {
      if (!_isSosActive) return;
      _triggerSingleVibration();
    });
  }

  Future<void> _triggerSingleVibration() async {
    try {
      final hasVibrator = await Vibration.hasVibrator();
      if (hasVibrator == true) {
        await Vibration.vibrate(duration: 700, amplitude: 255);
      }
    } catch (_) {}
  }

  Future<void> _stopSos() async {
    _flashTimer?.cancel();
    _flashTimer = null;

    _vibrationTimer?.cancel();
    _vibrationTimer = null;

    try {
      await _audioPlayer.stop();
    } catch (_) {}

    try {
      await Vibration.cancel();
    } catch (_) {}

    try {
      await TorchLight.disableTorch();
    } catch (_) {}

    _isFlashOn = false;

    if (mounted) {
      setState(() {
        _isSosActive = false;
      });
    }
  }

  void _showSnack(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message, textDirection: TextDirection.rtl),
        backgroundColor: const Color(0xFF1E1E1E),
      ),
    );
  }

  @override
  void dispose() {
    _flashTimer?.cancel();
    _vibrationTimer?.cancel();
    _audioPlayer.dispose();
    TorchLight.disableTorch().catchError((_) {});
    Vibration.cancel().catchError((_) {});
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF121212),
        appBar: AppBar(
          backgroundColor: const Color(0xFF1E1E1E),
          elevation: 0,
          title: const Text(
            'الناصح - الرئيسية',
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
        ),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                // بطاقة زر الطوارئ SOS (صوت + فلاش + اهتزاز)
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: const Color(0xFF1E1E1E),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: _isSosActive
                          ? const Color(0xFFD32F2F)
                          : Colors.white12,
                      width: _isSosActive ? 2 : 1,
                    ),
                  ),
                  child: Column(
                    children: [
                      SizedBox(
                        width: double.infinity,
                        height: 60,
                        child: ElevatedButton.icon(
                          onPressed: _toggleSos,
                          style: ElevatedButton.styleFrom(
                            backgroundColor: const Color(0xFFD32F2F),
                            foregroundColor: Colors.white,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          icon: Icon(
                            _isSosActive
                                ? Icons.stop_circle_outlined
                                : Icons.sos,
                            size: 28,
                          ),
                          label: Text(
                            _isSosActive
                                ? 'إيقاف نداء الطوارئ SOS'
                                : 'تفعيل نداء الطوارئ SOS',
                            style: const TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Text(
                        _isSosActive
                            ? 'وضع الطوارئ نشط: صافرة الإنذار، وميض الفلاش، والاهتزاز يعملون الآن'
                            : 'ضغطة واحدة لتشغيل الإنذار الصوتي، وميض الفلاش، والاهتزاز',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 13,
                          color: _isSosActive
                              ? const Color(0xFFFF8A80)
                              : Colors.white70,
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 16),

                // باقي محتوى الشاشة (المحادثات، الخرائط، الشبكة، المنشورات...)
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: const Color(0xFF1E1E1E),
                      borderRadius: BorderRadius.circular(16),
                    ),
                    child: const Center(
                      child: Text(
                        'هنا تبقى بقية أقسام وميزات الشاشة الرئيسية كما هي',
                        style: TextStyle(color: Colors.white70),
                      ),
                    ),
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
