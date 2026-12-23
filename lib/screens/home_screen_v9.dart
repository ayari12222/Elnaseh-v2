import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:image_picker/image_picker.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torch_light/torch_light.dart';
import 'package:vibration/vibration.dart';

import '../family_pulse_all.dart' as family_pulse;
import '../models/trusted_contact.dart';
import '../post_studio_screen.dart';
import '../services/contacts_service.dart';
import '../services/friends_chat_service.dart';
import '../services/guest_identity_service.dart';
import 'friend_sync_service.dart';
import 'radar_screen.dart';
import 'social_accounts_screen.dart';
import 'widgets/hazard_shield_screen.dart';

class HomeScreenV9 extends StatefulWidget {
  const HomeScreenV9({super.key});

  @override
  State<HomeScreenV9> createState() => _HomeScreenV9State();
}

class _HomeScreenV9State extends State<HomeScreenV9> {
  static const _bg = Color(0xFF121212);
  static const _surface = Color(0xFF181818);
  static const _card = Color(0xFF1E1E1E);
  static const _blue = Color(0xFF1E88E5);
  static const _cyan = Color(0xFF00E5FF);
  static const _red = Color(0xFFD32F2F);

  static const _sosAsset = 'war-alarm-sound-long.mp3';
  static const _kRadioIdx = 'elnaseh_v9_radio_idx';

  final _sosPlayer = AudioPlayer();
  final _radioPlayer = AudioPlayer();

  Timer? _flashTimer;
  Timer? _vibTimer;
  Timer? _sosClock;
  DateTime? _sosStart;

  int _tab = 0;
  int _sosSec = 0;
  bool _sosActive = false;
  bool _torchOn = false;
  bool _torchBusy = false;
  bool _radioActive = false;
  int _radioIndex = 0;

  static const _radioNames = [
    'إذاعة القرآن الكريم - السعودية',
    'موزاييك FM - تونس',
    'الإذاعة الوطنية - تونس',
  ];
  static const _radioUrls = [
    'https://stream.radiojar.com/8s5u5t6tvzuvv',
    'https://radio.mosaiquefm.net/mosalive',
    'https://rtstream.radionationale.tn/live',
  ];

  @override
  void initState() {
    super.initState();
    _loadRadioIndex();
  }

  Future<void> _loadRadioIndex() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final idx = prefs.getInt(_kRadioIdx) ?? 0;
      if (mounted) {
        setState(() => _radioIndex = idx.clamp(0, _radioNames.length - 1));
      }
    } catch (_) {}
  }

  String _fmtSec(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  void _toast(String msg, {Color? bg}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(msg, style: const TextStyle(fontFamily: 'Cairo')),
          backgroundColor: bg ?? _card,
        ),
      );
  }

  Future<void> _stopRadio() async {
    try {
      await _radioPlayer.stop();
    } catch (_) {}
    if (mounted) setState(() => _radioActive = false);
  }

  Future<void> _toggleRadio() async {
    if (_radioActive) {
      await _stopRadio();
      return;
    }
    if (_sosActive) await _toggleSos();
    setState(() => _radioActive = true);
    try {
      await _radioPlayer.stop();
      await _radioPlayer.setVolume(1.0);
      await _radioPlayer.play(UrlSource(_radioUrls[_radioIndex]));
    } catch (_) {
      _toast('تعذر تشغيل الإذاعة', bg: _red);
    }
  }

  Future<void> _toggleSos() async {
    if (!_sosActive) {
      await _stopRadio();
      try {
        await _sosPlayer.stop();
        await _sosPlayer.setReleaseMode(ReleaseMode.loop);
        await _sosPlayer.setVolume(1.0);
        await _sosPlayer.play(AssetSource(_sosAsset));
      } catch (_) {}

      _sosStart = DateTime.now();
      _sosSec = 0;
      setState(() => _sosActive = true);

      _sosClock?.cancel();
      _sosClock = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_sosActive || _sosStart == null || !mounted) return;
        setState(
          () => _sosSec = DateTime.now().difference(_sosStart!).inSeconds,
        );
      });

      Vibration.vibrate(duration: 800);
      _vibTimer?.cancel();
      _vibTimer = Timer.periodic(const Duration(milliseconds: 1050), (_) {
        if (_sosActive) Vibration.vibrate(duration: 800);
      });

      _flashTimer?.cancel();
      _flashTimer = Timer.periodic(const Duration(milliseconds: 380), (_) async {
        if (!_sosActive || _torchBusy) return;
        _torchBusy = true;
        try {
          if (_torchOn) {
            await TorchLight.disableTorch();
            _torchOn = false;
          } else {
            await TorchLight.enableTorch();
            _torchOn = true;
          }
        } catch (_) {} finally {
          _torchBusy = false;
        }
      });
    } else {
      _flashTimer?.cancel();
      _vibTimer?.cancel();
      _sosClock?.cancel();
      _sosStart = null;
      _sosSec = 0;
      _torchOn = false;
      try {
        await _sosPlayer.stop();
        await Vibration.cancel();
        await TorchLight.disableTorch();
      } catch (_) {}
      if (mounted) setState(() => _sosActive = false);
    }
  }

  Widget _pill({
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
  }) {
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(14),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        decoration: BoxDecoration(
          color: _card,
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.7)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 4),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.bold,
                fontFamily: 'Cairo',
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _flashTimer?.cancel();
    _vibTimer?.cancel();
    _sosClock?.cancel();
    _sosPlayer.dispose();
    _radioPlayer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pulseCount = family_pulse.PulseState.values.length;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bg,
        appBar: AppBar(
          backgroundColor: _surface,
          elevation: 0,
          title: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                _pill(
                  label: _sosActive ? 'SOS ${_fmtSec(_sosSec)}' : 'SOS',
                  icon: Icons.warning_amber_rounded,
                  color: _sosActive ? Colors.greenAccent : _red,
                  onTap: _toggleSos,
                ),
                const SizedBox(width: 6),
                _pill(
                  label: _radioActive ? 'إيقاف الراديو' : 'الراديو',
                  icon: Icons.radio,
                  color: _radioActive ? _cyan : _blue,
                  onTap: _toggleRadio,
                ),
                const SizedBox(width: 6),
                _pill(
                  label: 'الرادار',
                  icon: Icons.radar,
                  color: _cyan,
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const RadarScreen()),
                  ),
                ),
                const SizedBox(width: 6),
                _pill(
                  label: 'الدرع',
                  icon: Icons.shield_rounded,
                  color: const Color(0xFF94A3B8),
                  onTap: () => Navigator.push(
                    context,
                    MaterialPageRoute(
                      builder: (_) => const HazardShieldScreen(),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        body: Center(
          child: Container(
            margin: const EdgeInsets.all(20),
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(18),
              border: Border.all(color: _cyan.withValues(alpha: 0.35)),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.radar, color: _cyan, size: 42),
                const SizedBox(height: 12),
                Text(
                  'الناصح V9 — حالات العائلة: $pulseCount',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 15,
                    fontWeight: FontWeight.bold,
                    fontFamily: 'Cairo',
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  'الإذاعة المختارة: ${_radioNames[_radioIndex]}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 12.5,
                    fontFamily: 'Cairo',
                  ),
                ),
                const SizedBox(height: 14),
                Wrap(
                  spacing: 8,
                  children: List.generate(
                    _radioNames.length,
                    (i) => ChoiceChip(
                      label: Text(
                        'قناة ${i + 1}',
                        style: const TextStyle(
                          color: Colors.white,
                          fontFamily: 'Cairo',
                        ),
                      ),
                      selected: _radioIndex == i,
                      selectedColor: _blue,
                      backgroundColor: _bg,
                      onSelected: (_) async {
                        setState(() => _radioIndex = i);
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setInt(_kRadioIdx, i);
                        if (_radioActive) await _toggleRadio();
                      },
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        bottomNavigationBar: BottomNavigationBar(
          currentIndex: _tab,
          backgroundColor: _surface,
          selectedItemColor: _blue,
          unselectedItemColor: Colors.grey,
          onTap: (i) => setState(() => _tab = i),
          items: const [
            BottomNavigationBarItem(
              icon: Icon(Icons.campaign),
              label: 'المنشورات',
            ),
            BottomNavigationBarItem(icon: Icon(Icons.chat), label: 'الدردشة'),
            BottomNavigationBarItem(icon: Icon(Icons.devices), label: 'الأجهزة'),
          ],
        ),
      ),
    );
  }
}
