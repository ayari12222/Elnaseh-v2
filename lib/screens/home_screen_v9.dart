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

class RadioChannelPreset {
  final String name;
  final String url;
  const RadioChannelPreset({required this.name, required this.url});
}

class HomeScreenV10 extends StatefulWidget {
  const HomeScreenV10({super.key});

  @override
  State<HomeScreenV10> createState() => _HomeScreenV10State();
}

class _HomeScreenV10State extends State<HomeScreenV10>
    with SingleTickerProviderStateMixin {
  static const _bgDark = Color(0xFF121212);
  static const _surfaceDark = Color(0xFF181818);
  static const _cardDark = Color(0xFF1E1E1E);
  static const _accentBlue = Color(0xFF1E88E5);
  static const _accentCyan = Color(0xFF00E5FF);
  static const _sosRed = Color(0xFFD32F2F);

  static const _sosSoundAsset = 'war-alarm-sound-long.mp3';
  static const _postsLimit = 20;
  static const _maxAvatarBytes = 1500000;
  static const _maxCommentLength = 500;
  static const _maxCacheBytes = 52428800;
  static const _commentCooldown = Duration(seconds: 4);
  static const _fbTimeout = Duration(seconds: 8);

  static const _kRadioNames = 'elnaseh_v10_radio_names';
  static const _kRadioUrls = 'elnaseh_v10_radio_urls';
  static const _kRadioIdx = 'elnaseh_v10_radio_idx';
  static const _kDraft = 'elnaseh_post_draft_v1';
  static const _kFriends = 'elnaseh_friends_list_v1';
  static const _kBlocked = 'elnaseh_blocked_users_v1';
  static const _kLiked = 'elnaseh_liked_posts_v1';
  static const _kUserName = 'elnaseh_user_name_v1';
  static const _kAvatar = 'elnaseh_user_avatar_b64_v1';
  static const _kAccountCreated = 'elnaseh_account_created_v1';
  static const _kAdminHash = 'elnaseh_sec_admin_pin_hash_v1';
  static const _kAccountHash = 'elnaseh_sec_account_pin_hash_v1';

  static const _presets = <RadioChannelPreset>[
    RadioChannelPreset(
      name: 'إذاعة القرآن الكريم - السعودية',
      url: 'https://stream.radiojar.com/8s5u5t6tvzuvv',
    ),
    RadioChannelPreset(
      name: 'إذاعة الرياض',
      url: 'https://stream.radiojar.com/2x5z8n9tvzuvv',
    ),
    RadioChannelPreset(
      name: 'موزاييك FM - تونس',
      url: 'https://radio.mosaiquefm.net/mosalive',
    ),
    RadioChannelPreset(
      name: 'الإذاعة الوطنية - تونس',
      url: 'https://rtstream.radionationale.tn/live',
    ),
  ];

  final _firestore = FirebaseFirestore.instance;
  final _auth = FirebaseAuth.instance;
  final _audioSos = AudioPlayer();
  final _audioRadio = AudioPlayer();
  final _picker = ImagePicker();
  final _secureStorage = const FlutterSecureStorage();
  final _friendSync = FriendSyncService();

  late final AnimationController _hudController;
  final Map<String, PageController> _pageControllers = {};

  StreamSubscription? _messagesSub;
  Timer? _flashTimer;
  Timer? _vibTimer;
  Timer? _heartTimer;
  Timer? _sosElapsedTimer;
  DateTime? _lastCommentAt;
  DateTime? _sosStartedAt;

  int _navIndex = 0;
  int _sosSeconds = 0;
  String _selectedCategory = 'الكل';
  List<String> _categories = ['الكل'];

  String _userId = 'NS-6844';
  String _userName = '';
  String _authUid = '';
  Uint8List? _avatarBytes;
  bool _isAdmin = false;
  bool _hasDraft = false;
  bool _missingPerm = false;
  bool _showHeart = false;

  bool _sosActive = false;
  bool _sosBusy = false;
  bool _flashOn = false;
  bool _torchBusy = false;
  int _flashFailures = 0;

  bool _radioActive = false;
  bool _radioLoading = false;
  int _radioIndex = 0;
  int _playToken = 0;
  List<String> _radioNames = _presets.map((e) => e.name).toList();
  List<String> _radioUrls = _presets.map((e) => e.url).toList();

  List<String> _friends = [];
  List<String> _blocked = [];
  List<String> _likedPosts = [];
  int _unreadCount = 0;
  String? _latestSender;
  String? _latestPreview;

  @override
  void initState() {
    super.initState();
    PaintingBinding.instance.imageCache.maximumSizeBytes = _maxCacheBytes;
    _hudController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 7),
    )..repeat();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    await _ensureAuth();
    await _loadPrefsAndIdentity();
    await _loadCategories();
    await _checkDraft();
    await _checkPermissions();
    _listenUnreadMessages();
  }

  Future<void> _ensureAuth() async {
    try {
      var user = _auth.currentUser;
      if (user == null) {
        final cred = await _auth.signInAnonymously().timeout(_fbTimeout);
        user = cred.user;
      }
      if (user != null && mounted) {
        setState(() => _authUid = user!.uid);
      }
    } catch (_) {}
  }

  Future<void> _loadPrefsAndIdentity() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final account =
          await GuestIdentityService.instance.loadOrCreateAudienceAccount();
      final raw = await GuestIdentityService.instance.readRawIdentity();
      final map = raw is Map ? raw : const {};

      final name =
          '${map['displayName'] ?? prefs.getString(_kUserName) ?? ''}'.trim();
      final avatarB64 =
          '${map['avatarBase64'] ?? prefs.getString(_kAvatar) ?? ''}'.trim();
      final decodedAvatar = _decodeImage(avatarB64);

      final savedNames = prefs.getStringList(_kRadioNames);
      final savedUrls = prefs.getStringList(_kRadioUrls);
      final savedIdx = prefs.getInt(_kRadioIdx) ?? 0;

      if (!mounted) return;
      final resolvedId =
          '${map['userId'] ?? account.userId}'.trim().toUpperCase();
      setState(() {
        _userId = resolvedId;
        _userName = name;
        _avatarBytes = decodedAvatar;
        _friends = prefs.getStringList(_kFriends) ?? [];
        _blocked = prefs.getStringList(_kBlocked) ?? [];
        _likedPosts = prefs.getStringList(_kLiked) ?? [];
        if (savedNames != null &&
            savedUrls != null &&
            savedNames.isNotEmpty &&
            savedNames.length == savedUrls.length) {
          _radioNames = savedNames;
          _radioUrls = savedUrls;
          _radioIndex = savedIdx.clamp(0, _radioNames.length - 1);
        }
      });

      _friendSync.updateAccountIdentity(
        accountId: resolvedId,
        accountName: name.isEmpty ? 'مستخدم' : name,
      );
    } catch (_) {}
  }

  Future<void> _loadCategories() async {
    try {
      final snap = await _firestore
          .collection('categories')
          .orderBy('createdAt')
          .get();
      final list = <String>['الكل'];
      for (final d in snap.docs) {
        final name = '${d.data()['name'] ?? ''}'.trim();
        if (name.isNotEmpty && !list.contains(name)) list.add(name);
      }
      if (mounted) {
        setState(() {
          _categories = list;
          if (!_categories.contains(_selectedCategory)) {
            _selectedCategory = 'الكل';
          }
        });
      }
    } catch (_) {}
  }

  Future<void> _checkDraft() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_kDraft);
      var has = false;
      if (raw != null && raw.trim().isNotEmpty) {
        final data = jsonDecode(raw);
        if (data is Map) {
          has = '${data['content'] ?? ''}'.trim().isNotEmpty ||
              '${data['title'] ?? ''}'.trim().isNotEmpty ||
              '${data['image_url'] ?? ''}'.trim().isNotEmpty ||
              '${data['image'] ?? ''}'.trim().isNotEmpty;
        }
      }
      if (mounted) setState(() => _hasDraft = has);
    } catch (_) {}
  }

  Future<void> _checkPermissions() async {
    try {
      final perms = [
        Permission.locationWhenInUse,
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.nearbyWifiDevices,
      ];
      var missing = false;
      for (final p in perms) {
        var st = await p.status;
        if (st.isDenied || st.isLimited) st = await p.request();
        if (st.isPermanentlyDenied || st.isRestricted) missing = true;
      }
      if (mounted) setState(() => _missingPerm = missing);
    } catch (_) {}
  }

  void _listenUnreadMessages() {
    _messagesSub?.cancel();
    try {
      _messagesSub = _firestore
          .collection('friend_messages')
          .where('receiverId', isEqualTo: _userId)
          .snapshots()
          .listen((snap) {
        var unread = 0;
        String? sender;
        String? preview;
        var latestMs = -1;
        for (final doc in snap.docs) {
          final data = doc.data();
          final isRead = data['isRead'] == true || data['read'] == true;
          if (isRead) continue;
          unread++;
          final ts = data['createdAt'];
          final ms = ts is Timestamp
              ? ts.millisecondsSinceEpoch
              : int.tryParse('${data['createdAtMs'] ?? 0}') ?? 0;
          if (ms >= latestMs) {
            latestMs = ms;
            sender = '${data['senderName'] ?? 'صديق'}'.trim();
            preview = '${data['text'] ?? ''}'.trim();
          }
        }
        if (mounted) {
          setState(() {
            _unreadCount = unread;
            _latestSender = unread > 0 ? sender : null;
            _latestPreview = unread > 0 ? preview : null;
          });
        }
      });
    } catch (_) {}
  }

  Uint8List? _decodeImage(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      final b64 = raw.contains(',') ? raw.split(',').last : raw;
      final bytes = base64Decode(b64);
      return bytes.isNotEmpty ? bytes : null;
    } catch (_) {
      return null;
    }
  }

  bool _validUrl(String url) {
    final uri = Uri.tryParse(url.trim());
    if (uri == null) return false;
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'http' || scheme == 'https') && uri.host.isNotEmpty;
  }

  void _snack(String msg, {Color color = _cardDark}) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg), backgroundColor: color));
  }

  PageController _controllerFor(String cat) {
    return _pageControllers.putIfAbsent(cat, () => PageController());
  }

  String _formatDuration(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  Future<void> _toggleSos() async {
    if (_sosBusy) return;
    if (!_sosActive) {
      final ok = await showDialog<bool>(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            backgroundColor: _cardDark,
            title: const Text(
              'تأكيد نداء الاستغاثة SOS',
              style: TextStyle(color: Colors.white),
            ),
            content: const Text(
              'تشغيل الصوت والاهتزاز والفلاش الآن؟',
              style: TextStyle(color: Colors.white70),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('إلغاء'),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _sosRed),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('تشغيل', style: TextStyle(color: Colors.white)),
              ),
            ],
          ),
        ),
      );
      if (ok != true) return;
    }

    _sosBusy = true;
    try {
      if (!_sosActive) {
        await _stopRadio();
        await _audioSos.stop();
        await _audioSos.setReleaseMode(ReleaseMode.loop);
        await _audioSos.setVolume(1.0);
        await _audioSos.play(AssetSource(_sosSoundAsset));
        _sosStartedAt = DateTime.now();
        _sosSeconds = 0;
        if (mounted) setState(() => _sosActive = true);
        _startSosLoops();
      } else {
        _flashTimer?.cancel();
        _vibTimer?.cancel();
        _sosElapsedTimer?.cancel();
        _sosStartedAt = null;
        _sosSeconds = 0;
        await _audioSos.stop();
        await Vibration.cancel();
        try {
          await TorchLight.disableTorch();
        } catch (_) {}
        _flashOn = false;
        _flashFailures = 0;
        if (mounted) setState(() => _sosActive = false);
      }
    } catch (_) {
      _snack('تعذر تشغيل وضع الطوارئ', color: _sosRed);
    } finally {
      _sosBusy = false;
    }
  }

  void _startSosLoops() {
    _flashTimer?.cancel();
    _vibTimer?.cancel();
    _sosElapsedTimer?.cancel();
    _flashFailures = 0;

    _sosElapsedTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!_sosActive || _sosStartedAt == null || !mounted) return;
      setState(() {
        _sosSeconds = DateTime.now().difference(_sosStartedAt!).inSeconds;
      });
    });

    Vibration.vibrate(duration: 800);
    _vibTimer = Timer.periodic(const Duration(milliseconds: 1050), (_) {
      if (_sosActive) Vibration.vibrate(duration: 800);
    });

    _flashTimer = Timer.periodic(const Duration(milliseconds: 360), (_) async {
      if (!_sosActive || _torchBusy) return;
      _torchBusy = true;
      try {
        if (_flashOn) {
          await TorchLight.disableTorch();
          _flashOn = false;
        } else {
          await TorchLight.enableTorch();
          _flashOn = true;
        }
        _flashFailures = 0;
      } catch (_) {
        _flashFailures++;
        if (_flashFailures >= 5) _flashTimer?.cancel();
      } finally {
        _torchBusy = false;
      }
    });
  }

  Future<void> _stopRadio() async {
    _playToken++;
    try {
      await _audioRadio.stop();
    } catch (_) {}
    if (mounted) {
      setState(() {
        _radioActive = false;
        _radioLoading = false;
      });
    }
  }

  Future<void> _playRadio(int idx) async {
    if (idx < 0 || idx >= _radioUrls.length) return;
    final token = ++_playToken;
    final url = _radioUrls[idx].trim();
    final name = _radioNames[idx].trim();
    if (_sosActive) await _toggleSos();
    if (!_validUrl(url)) {
      _snack('رابط البث غير صالح: $name', color: _sosRed);
      return;
    }
    setState(() {
      _radioIndex = idx;
      _radioActive = true;
      _radioLoading = true;
    });
    try {
      await _audioRadio.stop();
      await _audioRadio.setVolume(1.0);
      await _audioRadio
          .play(UrlSource(url))
          .timeout(const Duration(seconds: 12));
      if (mounted && token == _playToken) {
        setState(() => _radioLoading = false);
      }
    } catch (_) {
      if (mounted && token == _playToken) {
        setState(() => _radioLoading = false);
      }
      _snack('تعذر تشغيل $name', color: _sosRed);
    }
  }

  void _openRadioSheet() {
    var tempIdx = _radioIndex;
    var tempActive = _radioActive;
    final nameCtrls = List.generate(
      _radioNames.length,
      (i) => TextEditingController(text: _radioNames[i]),
    );
    final urlCtrls = List.generate(
      _radioUrls.length,
      (i) => TextEditingController(text: _radioUrls[i]),
    );

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModal) => Directionality(
          textDirection: TextDirection.rtl,
          child: SafeArea(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                16,
                16,
                16,
                MediaQuery.of(context).viewInsets.bottom + 18,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'الراديو المباشر',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      Switch(
                        value: tempActive,
                        onChanged: (v) => setModal(() => tempActive = v),
                      ),
                    ],
                  ),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: _presets
                        .map(
                          (p) => ActionChip(
                            backgroundColor: _bgDark,
                            label: Text(
                              p.name,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                              ),
                            ),
                            onPressed: () {
                              setModal(() {
                                nameCtrls[tempIdx].text = p.name;
                                urlCtrls[tempIdx].text = p.url;
                                tempActive = true;
                              });
                            },
                          ),
                        )
                        .toList(),
                  ),
                  const SizedBox(height: 12),
                  ...List.generate(
                    nameCtrls.length,
                    (i) => Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: _bgDark,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: tempIdx == i ? _accentBlue : Colors.white12,
                        ),
                      ),
                      child: Column(
                        children: [
                          Row(
                            children: [
                              Radio<int>(
                                value: i,
                                groupValue: tempIdx,
                                onChanged: (v) {
                                  if (v != null) setModal(() => tempIdx = v);
                                },
                              ),
                              Expanded(
                                child: TextField(
                                  controller: nameCtrls[i],
                                  style: const TextStyle(color: Colors.white),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    border: InputBorder.none,
                                    hintText: 'اسم القناة',
                                  ),
                                ),
                              ),
                            ],
                          ),
                          TextField(
                            controller: urlCtrls[i],
                            style: const TextStyle(
                              color: _accentCyan,
                              fontSize: 12,
                            ),
                            decoration: const InputDecoration(
                              isDense: true,
                              border: InputBorder.none,
                              hintText: 'https://...',
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _accentBlue,
                      ),
                      onPressed: () async {
                        final names =
                            nameCtrls.map((c) => c.text.trim()).toList();
                        final urls = urlCtrls.map((c) => c.text.trim()).toList();
                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setStringList(_kRadioNames, names);
                        await prefs.setStringList(_kRadioUrls, urls);
                        await prefs.setInt(_kRadioIdx, tempIdx);
                        if (mounted) {
                          setState(() {
                            _radioNames = names;
                            _radioUrls = urls;
                            _radioIndex = tempIdx;
                          });
                        }
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (tempActive) {
                          await _playRadio(tempIdx);
                        } else {
                          await _stopRadio();
                        }
                      },
                      child: Text(
                        tempActive ? 'حفظ وتشغيل' : 'حفظ وإيقاف',
                        style: const TextStyle(color: Colors.white),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      for (final c in nameCtrls) {
        c.dispose();
      }
      for (final c in urlCtrls) {
        c.dispose();
      }
    });
  }

  void _openShieldQuickSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Row(
                  children: [
                    Icon(Icons.shield_rounded, color: _accentCyan),
                    SizedBox(width: 8),
                    Text(
                      'تحكم سريع بالدرع والحماية',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    _sosActive
                        ? Icons.warning_amber_rounded
                        : Icons.verified_user,
                    color: _sosActive ? _sosRed : Colors.lightGreenAccent,
                  ),
                  title: const Text(
                    'وضع الاستغاثة SOS',
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  subtitle: Text(
                    _sosActive
                        ? 'نشط (${_formatDuration(_sosSeconds)})'
                        : 'في وضع الاستعداد',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    _missingPerm ? Icons.lock_outline : Icons.lock_open,
                    color: _missingPerm ? Colors.amberAccent : _accentCyan,
                  ),
                  title: const Text(
                    'أذونات الموقع والبلوتوث والاتصال القريب',
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  subtitle: Text(
                    _missingPerm
                        ? 'توجد أذونات مقيّدة'
                        : 'جميع الأذونات مفعلة',
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () async {
                          Navigator.pop(ctx);
                          await _checkPermissions();
                          _snack('تم تحديث فحص الأذونات');
                        },
                        child: const Text('فحص الأذونات'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _accentBlue,
                        ),
                        onPressed: () {
                          Navigator.pop(ctx);
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const HazardShieldScreen(),
                            ),
                          );
                        },
                        child: const Text(
                          'فتح الدرع',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _openFamilyPulseScreen() async {
    final states = family_pulse.PulseState.values;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            backgroundColor: _bgDark,
            appBar: AppBar(
              backgroundColor: _surfaceDark,
              title: const Text(
                'نبض العائلة',
                style: TextStyle(color: Colors.white, fontSize: 16),
              ),
              actions: [
                IconButton(
                  icon: const Icon(Icons.radar, color: _accentCyan),
                  onPressed: () {
                    Navigator.pop(ctx);
                    Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const RadarScreen()),
                    );
                  },
                ),
              ],
            ),
            body: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: _cardDark,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(
                      color: _accentCyan.withValues(alpha: 0.35),
                    ),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.family_restroom,
                        color: _accentCyan,
                        size: 32,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              _userName.isNotEmpty ? _userName : _userId,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 15,
                              ),
                            ),
                            Text(
                              'الأصدقاء المحفوظون: ${_friends.length} • حالات النبض: ${states.length}',
                              style: const TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                ...states.map(
                  (state) => Container(
                    margin: const EdgeInsets.only(bottom: 10),
                    decoration: BoxDecoration(
                      color: _cardDark,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: ListTile(
                      leading: const Icon(
                        Icons.sensors,
                        color: _accentCyan,
                      ),
                      title: Text(
                        state.name,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      subtitle: const Text(
                        'متصل بوحدة family_pulse_all.dart',
                        style: TextStyle(color: Colors.white54, fontSize: 12),
                      ),
                      trailing: TextButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _openChat();
                        },
                        child: const Text(
                          'مراسلة',
                          style: TextStyle(color: _accentCyan),
                        ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 8),
                ElevatedButton.icon(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _accentBlue,
                    padding: const EdgeInsets.symmetric(vertical: 13),
                  ),
                  icon: const Icon(Icons.people_alt, color: Colors.white),
                  label: const Text(
                    'إدارة الحسابات والأصدقاء',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  onPressed: () {
                    Navigator.pop(ctx);
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => SocialAccountsScreen(
                          initialAccountId: _userId,
                          initialAccountName: _userName,
                        ),
                      ),
                    );
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await _loadPrefsAndIdentity();
  }

  void _openAdminDialog() {
    final pinCtrl = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _cardDark,
          title: const Text(
            'صلاحيات الإدارة',
            style: TextStyle(color: _accentCyan),
          ),
          content: TextField(
            controller: pinCtrl,
            obscureText: true,
            style: const TextStyle(color: Colors.white),
            decoration: const InputDecoration(hintText: 'أدخل رمز الإدارة'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: _accentBlue),
              onPressed: () async {
                final raw = pinCtrl.text.trim();
                if (raw.length < 4) return;
                final hash = sha256.convert(utf8.encode(raw)).toString();
                final saved = await _secureStorage.read(key: _kAdminHash);
                var ok = false;
                if (saved == null) {
                  await _secureStorage.write(key: _kAdminHash, value: hash);
                  ok = true;
                } else {
                  ok = saved == hash;
                }
                if (mounted && ok) setState(() => _isAdmin = true);
                if (ctx.mounted) Navigator.pop(ctx);
                _snack(
                  ok ? 'تم تفعيل وضع الإدارة' : 'رمز خاطئ',
                  color: ok ? Colors.green.shade700 : _sosRed,
                );
              },
              child: const Text('دخول', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    ).whenComplete(pinCtrl.dispose);
  }

  Future<void> _openAccountEditor() async {
    final nameCtrl = TextEditingController(text: _userName);
    final pinCtrl = TextEditingController();
    var tempAvatar = _avatarBytes;

    await Navigator.push(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (ctx) => StatefulBuilder(
          builder: (context, setModal) => Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              backgroundColor: _bgDark,
              appBar: AppBar(
                backgroundColor: _surfaceDark,
                title: const Text(
                  'حسابي والتحكم',
                  style: TextStyle(color: Colors.white),
                ),
                actions: [
                  TextButton(
                    onPressed: () async {
                      final name = nameCtrl.text.trim();
                      if (name.length < 2) return;
                      final b64 =
                          tempAvatar != null ? base64Encode(tempAvatar!) : '';
                      await GuestIdentityService.instance.saveIdentityDetails(
                        displayName: name,
                        avatarBase64: b64,
                        secretPin: pinCtrl.text.trim(),
                      );
                      final prefs = await SharedPreferences.getInstance();
                      await prefs.setBool(_kAccountCreated, true);
                      await prefs.setString(_kUserName, name);
                      if (b64.isNotEmpty) await prefs.setString(_kAvatar, b64);
                      if (pinCtrl.text.trim().length >= 4) {
                        await _secureStorage.write(
                          key: _kAccountHash,
                          value: sha256
                              .convert(utf8.encode(pinCtrl.text.trim()))
                              .toString(),
                        );
                      }
                      _friendSync.updateAccountIdentity(
                        accountId: _userId,
                        accountName: name,
                      );
                      if (mounted) {
                        setState(() {
                          _userName = name;
                          _avatarBytes = tempAvatar;
                        });
                      }
                      if (ctx.mounted) Navigator.pop(ctx);
                      _snack('تم حفظ الحساب');
                    },
                    child: const Text(
                      'حفظ',
                      style: TextStyle(color: _accentCyan),
                    ),
                  ),
                ],
              ),
              body: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Center(
                    child: GestureDetector(
                      onTap: () async {
                        final file = await _picker.pickImage(
                          source: ImageSource.gallery,
                          imageQuality: 75,
                          maxWidth: 600,
                        );
                        if (file == null) return;
                        final len = await File(file.path).length();
                        if (len > _maxAvatarBytes) return;
                        final bytes = await file.readAsBytes();
                        setModal(() => tempAvatar = bytes);
                      },
                      child: CircleAvatar(
                        radius: 44,
                        backgroundColor: _cardDark,
                        backgroundImage:
                            tempAvatar != null ? MemoryImage(tempAvatar!) : null,
                        child: tempAvatar == null
                            ? const Icon(
                                Icons.camera_alt,
                                color: _accentCyan,
                                size: 32,
                              )
                            : null,
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                  TextField(
                    controller: nameCtrl,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(
                      labelText: 'اسم الحساب',
                      labelStyle: TextStyle(color: _accentCyan),
                    ),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: pinCtrl,
                    obscureText: true,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(
                      labelText: 'رمز سري جديد (اختياري)',
                      labelStyle: TextStyle(color: _accentCyan),
                    ),
                  ),
                  const SizedBox(height: 20),
                  ListTile(
                    tileColor: _cardDark,
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                    leading: const Icon(Icons.people_alt, color: _accentCyan),
                    title: Text(
                      'الأصدقاء (${_friends.length})',
                      style: const TextStyle(color: Colors.white),
                    ),
                    trailing: const Icon(
                      Icons.arrow_back_ios,
                      color: Colors.white54,
                      size: 16,
                    ),
                    onTap: () {
                      Navigator.pop(ctx);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => SocialAccountsScreen(
                            initialAccountId: _userId,
                            initialAccountName: _userName,
                          ),
                        ),
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ).whenComplete(() {
      nameCtrl.dispose();
      pinCtrl.dispose();
    });
  }

  Future<void> _openChat() async {
    final contacts = await ContactsService.instance.loadContacts(_userId);
    if (!mounted) return;
    if (contacts.isEmpty) {
      _snack('لا يوجد أصدقاء محفوظون لبدء الدردشة');
      return;
    }
    final TrustedContact friend = contacts.first;
    await Navigator.push(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            backgroundColor: _bgDark,
            appBar: AppBar(
              backgroundColor: _surfaceDark,
              title: Text(
                friend.displayName,
                style: const TextStyle(color: Colors.white),
              ),
            ),
            body: FriendsChatScreen(
              ownerUserId: _userId,
              ownerName: _userName,
              friend: friend,
              allowMessages: true,
              messagesFromFriendsOnly: false,
              blockedUsers: _blocked,
            ),
          ),
        ),
      ),
    );
  }

  void _openDevicesSheet() {
    showModalBottomSheet(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                ListTile(
                  leading: const Icon(Icons.badge, color: _accentCyan),
                  title: const Text(
                    'معرف الحساب',
                    style: TextStyle(color: Colors.white70),
                  ),
                  subtitle: Text(
                    _userId,
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
                ListTile(
                  leading: Icon(
                    _missingPerm ? Icons.warning : Icons.verified_user,
                    color: _missingPerm
                        ? Colors.amberAccent
                        : Colors.lightGreenAccent,
                  ),
                  title: const Text(
                    'أذونات الموقع والبلوتوث',
                    style: TextStyle(color: Colors.white70),
                  ),
                  subtitle: Text(
                    _missingPerm ? 'تحتاج مراجعة' : 'مفعلة',
                    style: const TextStyle(color: Colors.white),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          openAppSettings();
                        },
                        child: const Text('إعدادات النظام'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _accentBlue,
                        ),
                        onPressed: () {
                          Navigator.pop(ctx);
                          Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => const RadarScreen(),
                            ),
                          );
                        },
                        child: const Text(
                          'الرادار',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _openCommentsSheet(Map<String, dynamic> post) {
    final postId = '${post['id'] ?? ''}'.trim();
    if (postId.isEmpty) return;
    final ctrl = TextEditingController();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              14,
              14,
              14,
              MediaQuery.of(ctx).viewInsets.bottom + 14,
            ),
            child: SizedBox(
              height: MediaQuery.of(ctx).size.height * 0.55,
              child: Column(
                children: [
                  const Text(
                    'التعليقات',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const Divider(color: Colors.white12),
                  Expanded(
                    child: StreamBuilder<QuerySnapshot>(
                      stream: _firestore
                          .collection('announcements')
                          .doc(postId)
                          .collection('comments')
                          .orderBy('createdAt', descending: false)
                          .limit(100)
                          .snapshots(),
                      builder: (context, snap) {
                        final items = >[];
                        if (snap.hasData) {
                          for (final d in snap.data!.docs) {
                            final raw = d.data();
                            if (raw is Map<String, dynamic>) {
                              items.add({'id': d.id, ...raw});
                            }
                          }
                        }
                        if (items.isEmpty) {
                          return const Center(
                            child: Text(
                              'لا توجد تعليقات بعد',
                              style: TextStyle(color: Colors.white54),
                            ),
                          );
                        }
                        return ListView.builder(
                          itemCount: items.length,
                          itemBuilder: (_, i) {
                            final c = items[i];
                            final canDel = _isAdmin ||
                                ('${c['authUid'] ?? ''}' == _authUid &&
                                    _authUid.isNotEmpty);
                            return ListTile(
                              title: Text(
                                '${c['text'] ?? ''}',
                                style: const TextStyle(color: Colors.white),
                              ),
                              subtitle: Text(
                                '${c['userName'] ?? 'مستخدم'}',
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 11,
                                ),
                              ),
                              trailing: canDel
                                  ? IconButton(
                                      icon: const Icon(
                                        Icons.delete_outline,
                                        color: Colors.redAccent,
                                      ),
                                      onPressed: () async {
                                        final postRef = _firestore
                                            .collection('announcements')
                                            .doc(postId);
                                        await postRef
                                            .collection('comments')
                                            .doc('${c['id']}')
                                            .delete();
                                        await _firestore
                                            .runTransaction((tx) async {
                                          final snapDoc = await tx.get(postRef);
                                          if (!snapDoc.exists) return;
                                          final cur = snapDoc.data()?['comments'];
                                          final n = cur is int
                                              ? cur
                                              : int.tryParse('$cur') ?? 0;
                                          tx.update(postRef, {
                                            'comments': n > 0 ? n - 1 : 0,
                                          });
                                        });
                                      },
                                    )
                                  : null,
                            );
                          },
                        );
                      },
                    ),
                  ),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: ctrl,
                          maxLength: _maxCommentLength,
                          style: const TextStyle(color: Colors.white),
                          decoration: const InputDecoration(
                            counterText: '',
                            hintText: 'اكتب تعليقاً...',
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.send, color: _accentCyan),
                        onPressed: () async {
                          final txt = ctrl.text.trim();
                          if (txt.isEmpty) return;
                          final now = DateTime.now();
                          if (_lastCommentAt != null &&
                              now.difference(_lastCommentAt!) <
                                  _commentCooldown) {
                            return;
                          }
                          _lastCommentAt = now;
                          final id = '${now.microsecondsSinceEpoch}';
                          final ref = _firestore
                              .collection('announcements')
                              .doc(postId);
                          await ref.collection('comments').doc(id).set({
                            'text': txt,
                            'userId': _userId,
                            'authUid': _authUid,
                            'userName': _userName,
                            'createdAt': FieldValue.serverTimestamp(),
                          });
                          await ref.set(
                            {'comments': FieldValue.increment(1)},
                            SetOptions(merge: true),
                          );
                          ctrl.clear();
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ).whenComplete(ctrl.dispose);
  }

  Future<void> _toggleLike(Map<String, dynamic> post) async {
    final id = '${post['id'] ?? ''}'.trim();
    if (id.isEmpty) return;
    _heartTimer?.cancel();
    setState(() => _showHeart = true);
    _heartTimer = Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _showHeart = false);
    });
    if (_likedPosts.contains(id)) return;
    final updated = [..._likedPosts, id];
    setState(() => _likedPosts = updated);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kLiked, updated);
    await _firestore
        .collection('announcements')
        .doc(id)
        .set({'likes': FieldValue.increment(1)}, SetOptions(merge: true));
  }

  Future<void> _deletePost(Map<String, dynamic> post) async {
    final id = '${post['id'] ?? ''}'.trim();
    if (id.isEmpty) return;
    final authorUid = '${post['authorUid'] ?? post['author_uid'] ?? ''}'.trim();
    if (!_isAdmin && (authorUid.isEmpty || authorUid != _authUid)) {
      _snack('لا تملك صلاحية الحذف', color: _sosRed);
      return;
    }
    await _firestore.collection('announcements').doc(id).delete();
    _snack('تم حذف المنشور');
  }

  void _sharePost(Map<String, dynamic> post) {
    final title = '${post['title'] ?? ''}'.trim();
    final tag = '${post['tag'] ?? ''}'.trim();
    final content = '${post['content'] ?? ''}'.trim();
    final parts = <String>[
      if (title.isNotEmpty) title,
      if (tag.isNotEmpty) '#$tag',
      if (content.isNotEmpty) content,
    ];
    if (parts.isNotEmpty) Share.share(parts.join('\n'));
  }

  Widget _pillButton({
    required IconData icon,
    required Color color,
    required String label,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
        decoration: BoxDecoration(
          color: _cardDark,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: color.withValues(alpha: 0.7)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: color, size: 17),
            const SizedBox(width: 4),
            Text(
              label,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 11,
                fontWeight: FontWeight.bold,
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  void dispose() {
    _messagesSub?.cancel();
    _flashTimer?.cancel();
    _vibTimer?.cancel();
    _heartTimer?.cancel();
    _sosElapsedTimer?.cancel();
    _hudController.dispose();
    for (final c in _pageControllers.values) {
      c.dispose();
    }
    _audioSos.dispose();
    _audioRadio.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final controller = _controllerFor(_selectedCategory);
    final station =
        _radioNames.isEmpty ? 'الراديو' : _radioNames[_radioIndex];
    final cacheW = (MediaQuery.of(context).size.width *
            MediaQuery.of(context).devicePixelRatio)
        .round();

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _surfaceDark,
          elevation: 0,
          leading: PopupMenuButton<String>(
            icon: const Icon(Icons.menu, color: Colors.white),
            onSelected: (v) => setState(() => _selectedCategory = v),
            itemBuilder: (_) => _categories
                .map((c) => PopupMenuItem<String>(value: c, child: Text(c)))
                .toList(),
          ),
          title: GestureDetector(
            onLongPress: _openAdminDialog,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _pillButton(
                    icon: Icons.warning_amber_rounded,
                    color: _sosActive ? Colors.greenAccent : _sosRed,
                    label: _sosActive
                        ? 'SOS ${_formatDuration(_sosSeconds)}'
                        : 'SOS',
                    onTap: _toggleSos,
                  ),
                  const SizedBox(width: 6),
                  _pillButton(
                    icon: Icons.radar,
                    color: _accentCyan,
                    label: 'الرادار',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(builder: (_) => const RadarScreen()),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _pillButton(
                    icon: Icons.radio,
                    color: _radioActive ? _accentCyan : _accentBlue,
                    label: 'الراديو',
                    onTap: _openRadioSheet,
                  ),
                  const SizedBox(width: 6),
                  GestureDetector(
                    onLongPress: _openShieldQuickSheet,
                    child: _pillButton(
                      icon: Icons.shield_rounded,
                      color: _missingPerm
                          ? Colors.amberAccent
                          : const Color(0xFF94A3B8),
                      label: 'الدرع',
                      onTap: () => Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const HazardShieldScreen(),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  GestureDetector(
                    onLongPress: _openChat,
                    child: _pillButton(
                      icon: Icons.family_restroom,
                      color: _accentCyan,
                      label:
                          'العائلة (${family_pulse.PulseState.values.length})',
                      onTap: _openFamilyPulseScreen,
                    ),
                  ),
                  const SizedBox(width: 6),
                  _pillButton(
                    icon: Icons.hub_outlined,
                    color: _accentBlue,
                    label: 'Accounts',
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => SocialAccountsScreen(
                          initialAccountId: _userId,
                          initialAccountName: _userName,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            IconButton(
              icon: _avatarBytes != null
                  ? CircleAvatar(
                      radius: 15,
                      backgroundImage: MemoryImage(_avatarBytes!),
                    )
                  : const Icon(Icons.account_circle, color: _accentCyan),
              onPressed: _openAccountEditor,
            ),
            if (_isAdmin) ...[
              IconButton(
                icon: Icon(
                  Icons.drafts,
                  color: _hasDraft ? Colors.amberAccent : Colors.white70,
                ),
                onPressed: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const PostStudioScreen()),
                  );
                  _checkDraft();
                },
              ),
              IconButton(
                icon: const Icon(Icons.add_circle, color: _accentCyan),
                onPressed: () async {
                  await Navigator.push(
                    context,
                    MaterialPageRoute(builder: (_) => const PostStudioScreen()),
                  );
                  _checkDraft();
                },
              ),
            ],
          ],
        ),
        bottomNavigationBar: BottomNavigationBar(
          currentIndex: _navIndex,
          backgroundColor: _surfaceDark,
          selectedItemColor: _accentBlue,
          unselectedItemColor: Colors.grey,
          type: BottomNavigationBarType.fixed,
          onTap: (i) {
            setState(() => _navIndex = i);
            if (i == 1) _openChat();
            if (i == 2) _openDevicesSheet();
          },
          items: [
            const BottomNavigationBarItem(
              icon: Icon(Icons.campaign),
              label: 'المنشورات',
            ),
            BottomNavigationBarItem(
              icon: Badge(
                isLabelVisible: _unreadCount > 0,
                label: Text('$_unreadCount'),
                child: const Icon(Icons.chat),
              ),
              label: 'الدردشة',
            ),
            BottomNavigationBarItem(
              icon: Icon(
                Icons.devices,
                color: _missingPerm ? Colors.amberAccent : null,
              ),
              label: 'الأجهزة',
            ),
          ],
        ),
        body: Stack(
          children: [
            StreamBuilder<QuerySnapshot>(
              stream: _firestore
                  .collection('announcements')
                  .orderBy('created_at', descending: true)
                  .limit(_postsLimit)
                  .snapshots(),
              builder: (context, snap) {
                if (snap.connectionState == ConnectionState.waiting) {
                  return const Center(
                    child: CircularProgressIndicator(color: _accentCyan),
                  );
                }
                final posts = >[];
                for (final doc in snap.data?.docs ?? const []) {
                  final data = doc.data();
                  final map = <String, dynamic>{
                    if (data is Map<String, dynamic>) ...data,
                    'id': doc.id,
                  };
                  if (_selectedCategory == 'الكل' ||
                      '${map['tag'] ?? 'الكل'}' == _selectedCategory) {
                    posts.add(map);
                  }
                }
                if (posts.isEmpty) {
                  return const Center(
                    child: Text(
                      'لا توجد منشورات',
                      style: TextStyle(color: Colors.white70),
                    ),
                  );
                }
                return PageView.builder(
                  controller: controller,
                  scrollDirection: Axis.vertical,
                  itemCount: posts.length,
                  itemBuilder: (_, i) => _PostCard(
                    post: posts[i],
                    cacheWidth: cacheW,
                    liked: _likedPosts.contains('${posts[i]['id']}'),
                    canDelete: _isAdmin ||
                        ('${posts[i]['authorUid'] ?? ''}' == _authUid &&
                            _authUid.isNotEmpty),
                    onLike: () => _toggleLike(posts[i]),
                    onComment: () => _openCommentsSheet(posts[i]),
                    onShare: () => _sharePost(posts[i]),
                    onDelete: () => _deletePost(posts[i]),
                    decodeImage: _decodeImage,
                    validUrl: _validUrl,
                  ),
                );
              },
            ),
            Positioned(
              top: 10,
              left: 12,
              right: 12,
              child: SizedBox(
                height: 34,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _categories.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (_, i) {
                    final cat = _categories[i];
                    final selected = cat == _selectedCategory;
                    return GestureDetector(
                      onTap: () => setState(() => _selectedCategory = cat),
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12),
                        decoration: BoxDecoration(
                          color: selected ? _accentBlue : _cardDark,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: selected ? _accentCyan : Colors.white12,
                          ),
                        ),
                        child: Center(
                          child: Text(
                            cat,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
            if (_radioActive)
              Positioned(
                top: 52,
                left: 12,
                right: 12,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 7,
                  ),
                  decoration: BoxDecoration(
                    color: _cardDark,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(color: _accentBlue),
                  ),
                  child: Row(
                    children: [
                      if (_radioLoading)
                        const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: _accentCyan,
                          ),
                        )
                      else
                        const Icon(Icons.radio, color: _accentCyan, size: 16),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'الإذاعة: $station',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                          ),
                        ),
                      ),
                      GestureDetector(
                        onTap: _stopRadio,
                        child: const Icon(
                          Icons.stop_circle,
                          color: Colors.redAccent,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (_unreadCount > 0 && _latestSender != null)
              Positioned(
                top: _radioActive ? 96 : 52,
                left: 12,
                right: 12,
                child: GestureDetector(
                  onTap: _openChat,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: _cardDark,
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: _accentCyan),
                    ),
                    child: Text(
                      'رسالة من $_latestSender: ${_latestPreview ?? ''}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                      ),
                    ),
                  ),
                ),
              ),
            if (_sosActive)
              Positioned(
                bottom: 18,
                left: 14,
                right: 14,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 10,
                  ),
                  decoration: BoxDecoration(
                    color: _sosRed,
                    borderRadius: BorderRadius.circular(16),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.warning, color: Colors.white),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          'وضع الطوارئ SOS نشط (${_formatDuration(_sosSeconds)})',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: _toggleSos,
                        child: const Text(
                          'إيقاف',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            if (_showHeart)
              const Center(
                child: Icon(Icons.favorite, color: Colors.redAccent, size: 76),
              ),
          ],
        ),
      ),
    );
  }
}

class _PostCard extends StatelessWidget {
  final Map<String, dynamic> post;
  final int cacheWidth;
  final bool liked;
  final bool canDelete;
  final VoidCallback onLike;
  final VoidCallback onComment;
  final VoidCallback onShare;
  final VoidCallback onDelete;
  final Uint8List? Function(String) decodeImage;
  final bool Function(String) validUrl;

  const _PostCard({
    required this.post,
    required this.cacheWidth,
    required this.liked,
    required this.canDelete,
    required this.onLike,
    required this.onComment,
    required this.onShare,
    required this.onDelete,
    required this.decodeImage,
    required this.validUrl,
  });

  @override
  Widget build(BuildContext context) {
    final title = '${post['title'] ?? ''}'.trim();
    final content = '${post['content'] ?? ''}'.trim();
    final tag = '${post['tag'] ?? ''}'.trim();
    final likes = post['likes'] is int
        ? post['likes'] as int
        : int.tryParse('${post['likes'] ?? 0}') ?? 0;
    final comments = post['comments'] is int
        ? post['comments'] as int
        : int.tryParse('${post['comments'] ?? 0}') ?? 0;

    final bytes = decodeImage('${post['image'] ?? ''}');
    final url = '${post['image_url'] ?? ''}'.trim();

    return Stack(
      fit: StackFit.expand,
      children: [
        if (bytes != null)
          Image.memory(
            bytes,
            fit: BoxFit.cover,
            cacheWidth: cacheWidth > 0 ? cacheWidth : null,
          )
        else if (validUrl(url))
          Image.network(
            url,
            fit: BoxFit.cover,
            cacheWidth: cacheWidth > 0 ? cacheWidth : null,
            errorBuilder: (_, __, ___) =>
                Container(color: const Color(0xFF1E1E1E)),
          )
        else
          Container(
            decoration: const BoxDecoration(
              gradient: RadialGradient(
                colors: [Color(0xFF0E383A), Color(0xFF121212)],
              ),
            ),
          ),
        DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.black.withValues(alpha: 0.45),
                Colors.transparent,
                Colors.black.withValues(alpha: 0.92),
              ],
            ),
          ),
        ),
        Positioned(
          left: 14,
          bottom: 24,
          child: Column(
            children: [
              IconButton(
                onPressed: onLike,
                icon: Icon(
                  liked ? Icons.favorite : Icons.favorite_border,
                  color: liked ? Colors.redAccent : Colors.white,
                ),
              ),
              Text('$likes', style: const TextStyle(color: Colors.white)),
              IconButton(
                onPressed: onComment,
                icon: const Icon(Icons.comment, color: Colors.white),
              ),
              Text('$comments', style: const TextStyle(color: Colors.white)),
              IconButton(
                onPressed: onShare,
                icon: const Icon(Icons.share, color: Color(0xFF00E5FF)),
              ),
              if (canDelete)
                IconButton(
                  onPressed: onDelete,
                  icon: const Icon(Icons.delete_outline, color: Colors.redAccent),
                ),
            ],
          ),
        ),
        Positioned(
          right: 14,
          left: 74,
          bottom: 24,
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF1E1E1E).withValues(alpha: 0.9),
              borderRadius: BorderRadius.circular(16),
              border: Border.all(
                color: const Color(0xFF00E5FF).withValues(alpha: 0.35),
              ),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                if (tag.isNotEmpty)
                  Text(
                    '#$tag',
                    style: const TextStyle(
                      color: Color(0xFF00E5FF),
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                if (title.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    title,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
                if (content.isNotEmpty) ...[
                  const SizedBox(height: 6),
                  Text(
                    content,
                    style: const TextStyle(color: Colors.white70, fontSize: 13),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }
}
