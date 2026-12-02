import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:torch_light/torch_light.dart';
import 'package:vibration/vibration.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'radar_screen.dart';
import '../post_studio_screen.dart';

class HomeScreenV9 extends StatefulWidget {
  const HomeScreenV9({super.key});
  @override
  State<HomeScreenV9> createState() => _HomeScreenV9State();
}

class _HomeScreenV9State extends State<HomeScreenV9> {
  static const String _sosSoundAsset = 'war-alarm-sound-long.mp3';
  static const String _radioFreqsKey = 'elnaseh_user_radio_freqs_v1';
  static const String _radioUrlsKey = 'elnaseh_user_radio_urls_v1';
  static const String _activeRadioIndexKey = 'elnaseh_active_radio_idx_v1';
  static const String _postDraftKey = 'elnaseh_post_draft_v1';

  static const List> _radioPresets = [
    {
      'name': 'إذاعة القرآن الكريم - السعودية',
      'url': 'https://stream.radiojar.com/8s5u5t6tvzuvv',
    },
    {
      'name': 'إذاعة الرياض',
      'url': 'https://stream.radiojar.com/2x5z8n9tvzuvv',
    },
    {
      'name': 'إذاعة نداء الإسلام',
      'url': 'https://stream.radiojar.com/4g6w9p7tvzuvv',
    },
    {
      'name': 'موزاييك FM - تونس',
      'url': 'https://radio.mosaiquefm.net/mosalive',
    },
    {
      'name': 'الإذاعة الوطنية - تونس',
      'url': 'https://rtstream.radionationale.tn/live',
    },
    {
      'name': 'إذاعة الشباب - تونس',
      'url': 'https://rtstream.radiojeunes.tn/live',
    },
  ];

  int _currentIndex = 0;
  String _selectedCategory = 'الكل';
  final PageController _pageController = PageController();
  bool _isSosActive = false;
  bool _isFlashOn = false;
  bool _isTogglingSos = false;
  bool _isRadioActive = false;
  bool _isRadioLoading = false;
  bool _hasSavedDraft = false;

  List<String> _radioFrequencies = [
    'إذاعة القرآن الكريم - السعودية',
    'إذاعة الرياض',
    'موزاييك FM - تونس',
  ];
  List<String> _radioUrls = [
    'https://stream.radiojar.com/8s5u5t6tvzuvv',
    'https://stream.radiojar.com/2x5z8n9tvzuvv',
    'https://radio.mosaiquefm.net/mosalive',
  ];
  int _activeRadioIndex = 0;

  Timer? _flashTimer;
  Timer? _vibrationTimer;

  final AudioPlayer _audioPlayer = AudioPlayer();
  final AudioPlayer _radioPlayer = AudioPlayer();
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  List<String> _dynamicCategories = ['الكل'];

  bool _isAdmin = false;
  final String _adminCode = "Abiromri2014";

  @override
  void initState() {
    super.initState();
    _fetchCategories();
    _loadRadioSettings();
    _checkDraftStatus();
  }

  @override
  void dispose() {
    _flashTimer?.cancel();
    _vibrationTimer?.cancel();
    _pageController.dispose();
    _audioPlayer.dispose();
    _radioPlayer.dispose();
    TorchLight.disableTorch().catchError((_) {});
    Vibration.cancel().catchError((_) {});
    super.dispose();
  }

  Future<void> _checkDraftStatus() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawDraft = prefs.getString(_postDraftKey);
      bool found = false;
      if (rawDraft != null && rawDraft.trim().isNotEmpty) {
        final decoded = jsonDecode(rawDraft);
        if (decoded is Map) {
          final content = (decoded['content'] ?? '').toString().trim();
          final title = (decoded['title'] ?? '').toString().trim();
          final imageUrl = (decoded['image_url'] ?? '').toString().trim();
          found = content.isNotEmpty || title.isNotEmpty || imageUrl.isNotEmpty;
        }
      }
      if (mounted) {
        setState(() => _hasSavedDraft = found);
      }
    } catch (_) {}
  }

  Future<void> _openPostStudio() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (context) => const PostStudioScreen()),
    );
    await _checkDraftStatus();
  }

  Future<void> _deletePost(Map<String, dynamic> post) async {
    final String? postId = post['id']?.toString();
    if (postId == null || postId.isEmpty) return;

    final bool? confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: const Color(0xFF1E1E1E),
          title: const Text(
            'حذف المنشور',
            style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold),
          ),
          content: const Text(
            'هل أنت متأكد من حذف هذا المنشور نهائياً؟',
            style: TextStyle(color: Colors.white70),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('إلغاء', style: TextStyle(color: Colors.grey)),
