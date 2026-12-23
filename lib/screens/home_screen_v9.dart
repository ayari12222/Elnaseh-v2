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
import 'package:shared_preferences/shared_preferences.dart';
import 'package:torch_light/torch_light.dart';
import 'package:vibration/vibration.dart';

import '../family_pulse_all.dart' as family_pulse;
import '../models/trusted_contact.dart';
import '../peer_chat_screen.dart';
import '../post_studio_screen.dart';
import '../services/contacts_service.dart';
import '../services/guest_identity_service.dart';
import 'friend_sync_service.dart';
import 'social_accounts_screen.dart';
import 'widgets/hazard_shield_screen.dart';

class HomeScreenV9 extends StatefulWidget {
  const HomeScreenV9({super.key});

  @override
  State<HomeScreenV9> createState() => _HomeScreenV9State();
}

class _HomeScreenV9State extends State<HomeScreenV9>
    with WidgetsBindingObserver {
  static const _bg = Color(0xFF0B0E14);
  static const _surface = Color(0xFF11161F);
  static const _card = Color(0xFF18202C);
  static const _blue = Color(0xFF1E88E5);
  static const _cyan = Color(0xFF00E5FF);
  static const _red = Color(0xFFD32F2F);

  static const _sosAsset = 'war-alarm-sound-long.mp3';
  static const _kRadioIdx = 'elnaseh_v9_radio_idx';
  static const _kLiked = 'elnaseh_v9_liked_posts';
  static const _kBlocked = 'elnaseh_v9_blocked_users';
  static const _kUserName = 'elnaseh_v9_user_name';
  static const _kAvatar = 'elnaseh_v9_avatar_b64';
  static const _kSecretPin = 'elnaseh_v9_secret_pin';
  static const _kAdminHash = 'elnaseh_v9_admin_pin_hash';
  static const _kCategories = 'elnaseh_v9_categories';
  static const _kManageValue = '__manage_categories__';

  final _scaffoldKey = GlobalKey<ScaffoldState>();
  final _friendSearchCtrl = TextEditingController();
  final _firestore = FirebaseFirestore.instance;
  final _auth = FirebaseAuth.instance;
  final _sosPlayer = AudioPlayer();
  final _radioPlayer = AudioPlayer();
  final _picker = ImagePicker();
  final _storage = const FlutterSecureStorage();
  final _friendSync = FriendSyncService();

  StreamSubscription? _messagesSub;
  StreamSubscription? _categoriesSub;
  Timer? _flashTimer;
  Timer? _vibTimer;
  Timer? _sosClock;
  Timer? _heartTimer;
  DateTime? _sosStart;
  DateTime? _lastCommentAt;

  bool _disposed = false;
  int _tab = 0;
  int _sosSec = 0;
  bool _sosActive = false;
  bool _torchOn = false;
  bool _torchBusy = false;
  bool _radioActive = false;
  int _radioIndex = 0;

  bool _isAdmin = false;
  bool _missingPerm = false;
  bool _meshReady = false;
  bool _showHeart = false;
  String _authUid = '';
  String _userId = 'NS-6844';
  String _userName = 'مستخدم الناصح';
  String _secretPin = '';
  Uint8List? _avatar;
  List<String> _liked = [];
  List<String> _blocked = [];
  List<TrustedContact> _contacts = [];
  String _friendQuery = '';

  int _unreadCount = 0;
  String? _latestSender;
  String? _latestSenderId;
  String? _latestPreview;
  String _lastNotifiedMsgKey = '';

  static const _defaultCategories = ['الكل', 'عاجل', 'ميداني', 'إرشاد'];
  List<String> _categories = List<String>.from(_defaultCategories);
  String _selectedTag = 'الكل';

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
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      if (_torchOn) _safeDisableTorch();
    }
  }

  Future<void> _safeDisableTorch() async {
    try {
      await TorchLight.disableTorch();
      _torchOn = false;
    } catch (_) {}
  }

  Future<void> _bootstrap() async {
    try {
      var u = _auth.currentUser;
      if (u == null) {
        final cred = await _auth
            .signInAnonymously()
            .timeout(const Duration(seconds: 8));
        u = cred.user;
      }
      if (u != null && mounted && !_disposed) {
        setState(() => _authUid = u!.uid);
      }
    } catch (_) {}

    await _loadIdentityAndContacts();
    await _loadCategoriesCache();
    _listenCategories();
    await _checkPermissions();
    _listenUnreadMessages();
  }

  Future<List<TrustedContact>> _loadContactsSafe(String ownerId) async {
    final raw = await ContactsService.instance.loadContacts(ownerId);
    if (raw is List) {
      return raw.whereType<TrustedContact>().toList();
    }
    return const <TrustedContact>[];
  }

  List<String> _normalizeCategories(Iterable<dynamic> raw) {
    final out = <String>['الكل'];
    for (final item in raw) {
      final tag = '$item'.trim();
      if (tag.isEmpty || tag == 'الكل' || out.contains(tag)) continue;
      out.add(tag);
    }
    return out.length == 1 ? List<String>.from(_defaultCategories) : out;
  }

  Future<void> _loadCategoriesCache() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_kCategories);
      if (saved == null || saved.isEmpty || !mounted || _disposed) return;
      final list = _normalizeCategories(saved);
      setState(() {
        _categories = list;
        if (!_categories.contains(_selectedTag)) _selectedTag = 'الكل';
      });
    } catch (_) {}
  }

  void _listenCategories() {
    _categoriesSub?.cancel();
    try {
      _categoriesSub = _firestore
          .collection('announcements_meta')
          .doc('categories')
          .snapshots()
          .listen(
            (snap) async {
              if (!snap.exists || !mounted || _disposed) return;
              final data = snap.data();
              final raw = data?['items'];
              if (raw is! List) return;
              final list = _normalizeCategories(raw);
              setState(() {
                _categories = list;
                if (!_categories.contains(_selectedTag)) _selectedTag = 'الكل';
              });
              try {
                final prefs = await SharedPreferences.getInstance();
                await prefs.setStringList(_kCategories, list);
              } catch (_) {}
            },
            onError: (_) {},
          );
    } catch (_) {}
  }

  Future<void> _saveCategories(List<String> next) async {
    final clean = _normalizeCategories(next);
    if (mounted && !_disposed) {
      setState(() {
        _categories = clean;
        if (!clean.contains(_selectedTag)) _selectedTag = 'الكل';
      });
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kCategories, clean);
    } catch (_) {}
    try {
      await _firestore.collection('announcements_meta').doc('categories').set({
        'items': clean,
        'updatedBy': _authUid,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true));
      _toast('تم حفظ ونشر التصنيفات');
    } catch (_) {
      _toast('تم الحفظ محلياً؛ تحقق من صلاحيات التحديث', bg: _red);
    }
  }

  Future<void> _openCategoriesManager() async {
    if (!_isAdmin) {
      _toast('فعّل وضع المشرف للتحكم بالتصنيفات');
      return;
    }
    final ctrl = TextEditingController();
    var working = List<String>.from(_categories);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModal) => Directionality(
          textDirection: TextDirection.rtl,
          child: SafeArea(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                16,
                18,
                16,
                MediaQuery.of(ctx).viewInsets.bottom + 24,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Text(
                    'إدارة التصنيفات (صاحب التطبيق)',
                    style: TextStyle(
                      color: _cyan,
                      fontSize: 16,
                      fontWeight: FontWeight.bold,
                      fontFamily: 'Cairo',
                    ),
                  ),
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: ctrl,
                          style: const TextStyle(color: Colors.white),
                          decoration: const InputDecoration(
                            hintText: 'اسم تصنيف جديد (مثال: طقس)',
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(backgroundColor: _blue),
                        onPressed: () {
                          final tag = ctrl.text.trim();
                          if (tag.isEmpty || tag == 'الكل') return;
                          if (!working.contains(tag)) {
                            setModal(() => working = [...working, tag]);
                          }
                          ctrl.clear();
                        },
                        child: const Text(
                          'إضافة',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: working.map((tag) {
                      final locked = tag == 'الكل';
                      return Chip(
                        backgroundColor: _surface,
                        side: BorderSide(color: _cyan.withValues(alpha: 0.45)),
                        label: Text(
                          tag,
                          style: const TextStyle(
                            color: Colors.white,
                            fontFamily: 'Cairo',
                          ),
                        ),
                        onDeleted: locked
                            ? null
                            : () => setModal(
                                  () => working =
                                      working.where((e) => e != tag).toList(),
                                ),
                      );
                    }).toList(),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    height: 48,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(backgroundColor: _cyan),
                      onPressed: () async {
                        Navigator.pop(ctx);
                        await _saveCategories(working);
                      },
                      child: const Text(
                        'حفظ ونشر التصنيفات',
                        style: TextStyle(
                          color: _bg,
                          fontWeight: FontWeight.bold,
                          fontFamily: 'Cairo',
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ).whenComplete(ctrl.dispose);
  }

  Future<void> _loadIdentityAndContacts() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final account =
          await GuestIdentityService.instance.loadOrCreateAudienceAccount();
      final raw = await GuestIdentityService.instance.readRawIdentity();
      final map = raw is Map ? raw : const {};

      final resolvedId =
          '${map['userId'] ?? account.userId}'.trim().toUpperCase();

      final accountName = '${account.displayName}'.trim();
      final mapName = '${map['displayName'] ?? map['name'] ?? ''}'.trim();
      final prefName = (prefs.getString(_kUserName) ?? '').trim();
      final authName = (_auth.currentUser?.displayName ?? '').trim();

      final rawName = accountName.isNotEmpty ? accountName : mapName;
      final resolvedName = rawName.isNotEmpty
          ? rawName
          : (prefName.isNotEmpty && prefName != 'مستخدم الناصح'
              ? prefName
              : (authName.isNotEmpty
                  ? authName
                  : (prefName.isNotEmpty ? prefName : 'مستخدم الناصح')));

      final b64 =
          '${map['avatarBase64'] ?? prefs.getString(_kAvatar) ?? ''}'.trim();
      Uint8List? av;
      if (b64.isNotEmpty) {
        av = base64Decode(b64.contains(',') ? b64.split(',').last : b64);
      }

      final pinFromSecure = await _storage.read(key: _kSecretPin);
      final pin = (pinFromSecure ??
              '${map['secretPin'] ?? prefs.getString(_kSecretPin) ?? ''}')
          .trim();

      final contacts = await _loadContactsSafe(resolvedId);
      final idx = prefs.getInt(_kRadioIdx) ?? 0;
      final savedBlocked = prefs.getStringList(_kBlocked) ?? const <String>[];

      if (!mounted || _disposed) return;
      setState(() {
        _userId = resolvedId.isEmpty ? 'NS-6844' : resolvedId;
        _userName = resolvedName;
        _secretPin = pin;
        _avatar = av;
        _radioIndex = idx.clamp(0, _radioNames.length - 1);
        _liked = prefs.getStringList(_kLiked) ?? [];
        _blocked = savedBlocked;
        _contacts = contacts;
      });

      _friendSync.updateAccountIdentity(
        accountId: _userId,
        accountName: _userName,
      );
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
      var grantedAll = true;
      for (final p in perms) {
        final st = await p.status;
        if (st.isPermanentlyDenied || st.isRestricted) missing = true;
        if (!st.isGranted) grantedAll = false;
      }
      if (mounted && !_disposed) {
        setState(() {
          _missingPerm = missing;
          _meshReady = grantedAll && !missing;
        });
      }
    } catch (_) {}
  }

  void _listenUnreadMessages() {
    _messagesSub?.cancel();
    if (_userId.trim().isEmpty) return;
    try {
      _messagesSub = _firestore
          .collection('friend_messages')
          .where('receiverId', isEqualTo: _userId)
          .snapshots()
          .listen(
            (snap) {
              if (!mounted || _disposed) return;
              var unread = 0;
              String? sender;
              String? senderIdOut;
              String? preview;
              String latestDocId = '';
              var latestMs = -1;

              for (final doc in snap.docs) {
                final data = doc.data();
                final senderId =
                    '${data['senderId'] ?? ''}'.trim().toUpperCase();
                if (senderId.isNotEmpty && _blocked.contains(senderId)) {
                  continue;
                }
                final isRead = data['isRead'] == true || data['read'] == true;
                if (isRead) continue;
                unread++;
                final ts = data['createdAt'];
                final ms = ts is Timestamp
                    ? ts.millisecondsSinceEpoch
                    : int.tryParse('${data['createdAtMs'] ?? 0}') ?? 0;
                if (ms >= latestMs) {
                  latestMs = ms;
                  latestDocId = doc.id;
                  senderIdOut = senderId;
                  sender = '${data['senderName'] ?? 'قريب'}'.trim();
                  preview = '${data['text'] ?? ''}'.trim();
                }
              }

              final notifyKey = '$latestDocId:$latestMs';
              final shouldAlert = unread > 0 &&
                  latestDocId.isNotEmpty &&
                  notifyKey != _lastNotifiedMsgKey;
              if (shouldAlert) {
                _lastNotifiedMsgKey = notifyKey;
                _toast(
                  'رسالة جديدة من ${sender ?? 'قريب'}: ${preview ?? ''}',
                  bg: _blue,
                );
              }

              setState(() {
                _unreadCount = unread;
                _latestSender = unread > 0 ? sender : null;
                _latestSenderId = unread > 0 ? senderIdOut : null;
                _latestPreview = unread > 0 ? preview : null;
              });
            },
            onError: (_) {},
          );
    } catch (_) {}
  }

  Future<void> _markIncomingReadForSender(String? senderId) async {
    final sid = (senderId ?? '').trim().toUpperCase();
    if (sid.isEmpty || _userId.trim().isEmpty) return;
    try {
      final snap = await _firestore
          .collection('friend_messages')
          .where('receiverId', isEqualTo: _userId)
          .where('senderId', isEqualTo: sid)
          .get();
      for (final d in snap.docs) {
        final data = d.data();
        if (data['isRead'] != true || data['read'] != true) {
          await d.reference.set(
            {'isRead': true, 'read': true},
            SetOptions(merge: true),
          );
        }
      }
    } catch (_) {}
  }

  Future<void> _pushFullScreenChat({
    required String peerId,
    required String peerName,
  }) async {
    final cleanPeerId = peerId.trim().toUpperCase();
    if (cleanPeerId.isEmpty) return;
    final pair = [_userId.trim().toUpperCase(), cleanPeerId]..sort();
    unawaited(_markIncomingReadForSender(cleanPeerId));

    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => PeerChatScreen(
          accountId: _userId,
          accountName: _userName,
          peerName: peerName.trim().isEmpty ? cleanPeerId : peerName.trim(),
          peerId: cleanPeerId,
          threadKey: pair.join('_'),
          initialLocalMessages: const [],
          isBlockedCheck: () => _blocked.contains(cleanPeerId),
          onMessagesUpdated: (_, __) {},
          onNotice: (msg, {bool isError = false}) =>
              _toast(msg, bg: isError ? _red : _card),
        ),
      ),
    );
    await _loadIdentityAndContacts();
  }

  Future<void> _openPeerChat(TrustedContact friend) async {
    await _pushFullScreenChat(
      peerId: friend.friendId,
      peerName: friend.displayName,
    );
  }

  Future<void> _openLatestNotificationChat() async {
    final sid = (_latestSenderId ?? '').trim().toUpperCase();
    if (sid.isEmpty) return;

    TrustedContact? match;
    for (final c in _contacts) {
      if (c.friendId.trim().toUpperCase() == sid) {
        match = c;
        break;
      }
    }
    if (match != null) {
      await _openPeerChat(match);
      return;
    }

    await _pushFullScreenChat(
      peerId: sid,
      peerName: _latestSender ?? sid,
    );
  }

  Future<void> _openRadarSheet() async {
    final visible = _contacts
        .where((c) => !_blocked.contains(c.friendId.trim().toUpperCase()))
        .toList();

    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text(
                      'رادار القرب والشبكة',
                      style: TextStyle(
                        color: _cyan,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        fontFamily: 'Cairo',
                      ),
                    ),
                    Text(
                      _meshReady ? 'نشط' : 'فحص مطلوب',
                      style: TextStyle(
                        color: _meshReady
                            ? Colors.lightGreenAccent
                            : Colors.amberAccent,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                if (visible.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 12),
                    child: Text(
                      'لا يوجد أقارب ظاهرون في الرادار حالياً',
                      style: TextStyle(color: Colors.white54, fontSize: 12),
                    ),
                  )
                else
                  ...visible.map((f) {
                    final dist = f.lastKnownDistanceMeters;
                    final distLabel = dist != null
                        ? '${dist.round()} م'
                        : 'قريب';
                    return ListTile(
                      leading: const Icon(Icons.radar, color: _cyan),
                      title: Text(
                        f.displayName,
                        style: const TextStyle(
                          color: Colors.white,
                          fontFamily: 'Cairo',
                        ),
                      ),
                      subtitle: Text(
                        '${f.friendId} • $distLabel',
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 11,
                        ),
                      ),
                      trailing: TextButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          _openPeerChat(f);
                        },
                        child: const Text(
                          'مراسلة',
                          style: TextStyle(color: _cyan),
                        ),
                      ),
                    );
                  }),
                const SizedBox(height: 8),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: _blue),
                  onPressed: () async {
                    Navigator.pop(ctx);
                    await [
                      Permission.locationWhenInUse,
                      Permission.bluetoothScan,
                      Permission.bluetoothConnect,
                      Permission.nearbyWifiDevices,
                    ].request();
                    await _checkPermissions();
                    _toast('تم تحديث رادار القرب');
                  },
                  child: const Text(
                    'تحديث المسح',
                    style: TextStyle(color: Colors.white, fontFamily: 'Cairo'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _pulseLabel(family_pulse.PulseState state) {
    switch (state.name.toLowerCase()) {
      case 'safe':
        return 'آمن ومستقر';
      case 'help':
      case 'needhelp':
        return 'بحاجة لمساعدة';
      case 'moving':
      case 'onway':
        return 'في الطريق';
      case 'sos':
      case 'emergency':
        return 'حالة طوارئ';
      default:
        return 'متصل بالشبكة';
    }
  }

  String _fmtSec(int sec) {
    final m = (sec ~/ 60).toString().padLeft(2, '0');
    final s = (sec % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }

  void _toast(String msg, {Color? bg}) {
    if (!mounted || _disposed) return;
    ScaffoldMessenger.of(context)
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          margin: const EdgeInsets.all(14),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
          ),
          content: Text(msg, style: const TextStyle(fontFamily: 'Cairo')),
          backgroundColor: bg ?? _card,
        ),
      );
  }

  Future<void> _stopRadio() async {
    try {
      await _radioPlayer.stop();
    } catch (_) {}
    if (mounted && !_disposed) setState(() => _radioActive = false);
  }

  Future<void> _toggleRadio() async {
    if (_radioActive) {
      await _stopRadio();
      return;
    }
    if (_sosActive) await _toggleSos();
    if (mounted && !_disposed) setState(() => _radioActive = true);
    try {
      await _radioPlayer.stop();
      await _radioPlayer.setVolume(1.0);
      await _radioPlayer.play(UrlSource(_radioUrls[_radioIndex]));
    } catch (_) {
      _toast('تعذر تشغيل الإذاعة الآن', bg: _red);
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
      if (mounted && !_disposed) setState(() => _sosActive = true);

      _sosClock?.cancel();
      _sosClock = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_sosActive || _sosStart == null || !mounted || _disposed) return;
        setState(
          () => _sosSec = DateTime.now().difference(_sosStart!).inSeconds,
        );
      });

      try {
        Vibration.vibrate(duration: 800);
      } catch (_) {}
      _vibTimer?.cancel();
      _vibTimer = Timer.periodic(const Duration(milliseconds: 1050), (_) {
        if (!_sosActive || _disposed) return;
        try {
          Vibration.vibrate(duration: 800);
        } catch (_) {}
      });

      _flashTimer?.cancel();
      _flashTimer = Timer.periodic(const Duration(milliseconds: 380), (_) async {
        if (!_sosActive || _torchBusy || _disposed) return;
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
      try {
        await _sosPlayer.stop();
      } catch (_) {}
      try {
        await Vibration.cancel();
      } catch (_) {}
      await _safeDisableTorch();
      if (mounted && !_disposed) setState(() => _sosActive = false);
    }
  }

  Future<void> _openAdminDialog() async {
    final ctrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _card,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          title: const Text(
            'وضع المشرف',
            style: TextStyle(color: _cyan, fontFamily: 'Cairo'),
          ),
          content: TextField(
            controller: ctrl,
            obscureText: true,
            style: const TextStyle(color: Colors.white),
            decoration: const InputDecoration(hintText: 'أدخل كلمة المرور'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('إلغاء'),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: _blue),
              onPressed: () async {
                final raw = ctrl.text.trim();
                if (raw.length < 4) return;
                final hash = sha256.convert(utf8.encode(raw)).toString();
                final saved = await _storage.read(key: _kAdminHash);
                var ok = false;
                if (saved == null) {
                  await _storage.write(key: _kAdminHash, value: hash);
                  ok = true;
                } else {
                  ok = saved == hash;
                }
                if (mounted && !_disposed && ok) {
                  setState(() => _isAdmin = true);
                }
                if (ctx.mounted) Navigator.pop(ctx);
                _toast(ok ? 'تم تفعيل وضع المشرف' : 'كلمة المرور غير صحيحة');
              },
              child: const Text('دخول', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    ).whenComplete(ctrl.dispose);
  }

  Future<void> _editAccount() async {
    final nameCtrl = TextEditingController(text: _userName);
    final pinCtrl = TextEditingController(text: _secretPin);
    var tempAvatar = _avatar;
    var removeAvatar = false;
    var pinVisible = false;
    var contacts = List<TrustedContact>.from(_contacts);
    var blocked = List<String>.from(_blocked);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModal) => Directionality(
          textDirection: TextDirection.rtl,
          child: SafeArea(
            child: SingleChildScrollView(
              padding: EdgeInsets.fromLTRB(
                16,
                18,
                16,
                MediaQuery.of(ctx).viewInsets.bottom + 24,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'إدارة الحساب والأصدقاء',
                        style: TextStyle(
                          color: _cyan,
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          fontFamily: 'Cairo',
                        ),
                      ),
                      Text(
                        _userId,
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Center(
                    child: Column(
                      children: [
                        GestureDetector(
                          onTap: () async {
                            final f = await _picker.pickImage(
                              source: ImageSource.gallery,
                              imageQuality: 70,
                              maxWidth: 512,
                            );
                            if (f == null) return;
                            final bytes = await File(f.path).readAsBytes();
                            setModal(() {
                              tempAvatar = bytes;
                              removeAvatar = false;
                            });
                          },
                          child: CircleAvatar(
                            radius: 40,
                            backgroundColor: _bg,
                            backgroundImage: tempAvatar != null
                                ? MemoryImage(tempAvatar!)
                                : null,
                            child: tempAvatar == null
                                ? const Icon(Icons.camera_alt, color: _cyan)
                                : null,
                          ),
                        ),
                        if (tempAvatar != null)
                          TextButton(
                            onPressed: () => setModal(() {
                              tempAvatar = null;
                              removeAvatar = true;
                            }),
                            child: const Text(
                              'إزالة الصورة',
                              style: TextStyle(
                                color: Colors.redAccent,
                                fontSize: 12,
                                fontFamily: 'Cairo',
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: nameCtrl,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(labelText: 'الاسم الظاهر'),
                  ),
                  const SizedBox(height: 12),
                  TextField(
                    controller: pinCtrl,
                    obscureText: !pinVisible,
                    style: const TextStyle(color: Colors.white),
                    decoration: InputDecoration(
                      labelText: 'الرمز السري',
                      suffixIcon: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            icon: Icon(
                              pinVisible
                                  ? Icons.visibility_off
                                  : Icons.visibility,
                              color: _cyan,
                            ),
                            onPressed: () =>
                                setModal(() => pinVisible = !pinVisible),
                          ),
                          IconButton(
                            icon: const Icon(Icons.copy, color: Colors.white70),
                            onPressed: () async {
                              final v = pinCtrl.text.trim();
                              if (v.isEmpty) return;
                              await Clipboard.setData(ClipboardData(text: v));
                              _toast('تم نسخ الرمز السري');
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'قائمة الأصدقاء',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                          fontFamily: 'Cairo',
                        ),
                      ),
                      TextButton.icon(
                        onPressed: () async {
                          await Navigator.push(
                            context,
                            MaterialPageRoute(
                              builder: (_) => SocialAccountsScreen(
                                initialAccountId: _userId,
                                initialAccountName: nameCtrl.text.trim().isEmpty
                                    ? _userName
                                    : nameCtrl.text.trim(),
                              ),
                            ),
                          );
                          final updated = await _loadContactsSafe(_userId);
                          setModal(() => contacts = updated);
                        },
                        icon: const Icon(
                          Icons.person_add,
                          color: _cyan,
                          size: 18,
                        ),
                        label: const Text(
                          'إدارة / إضافة',
                          style: TextStyle(color: _cyan, fontFamily: 'Cairo'),
                        ),
                      ),
                    ],
                  ),
                  if (contacts.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text(
                        'لا يوجد أصدقاء محفوظون حالياً',
                        style: TextStyle(color: Colors.white54, fontSize: 12),
                      ),
                    )
                  else
                    ...contacts.map((f) {
                      final fid = f.friendId.trim().toUpperCase();
                      final isBlocked = blocked.contains(fid);
                      return Container(
                        margin: const EdgeInsets.only(bottom: 6),
                        decoration: BoxDecoration(
                          color: _surface,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: ListTile(
                          dense: true,
                          title: Text(
                            f.displayName,
                            style: TextStyle(
                              color: isBlocked ? Colors.white38 : Colors.white,
                              fontFamily: 'Cairo',
                            ),
                          ),
                          subtitle: Text(
                            isBlocked ? 'محظور من الدردشة' : fid,
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 11,
                            ),
                          ),
                          trailing: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              IconButton(
                                icon: Icon(
                                  isBlocked ? Icons.lock_open : Icons.block,
                                  color: isBlocked
                                      ? Colors.amberAccent
                                      : Colors.orangeAccent,
                                  size: 20,
                                ),
                                onPressed: () {
                                  setModal(() {
                                    if (isBlocked) {
                                      blocked = blocked
                                          .where((id) => id != fid)
                                          .toList();
                                    } else {
                                      blocked = [...blocked, fid];
                                    }
                                  });
                                },
                              ),
                              IconButton(
                                icon: const Icon(
                                  Icons.delete_outline,
                                  color: Colors.redAccent,
                                  size: 20,
                                ),
                                onPressed: () async {
                                  await ContactsService.instance.removeContact(
                                    ownerUserId: _userId,
                                    friendId: fid,
                                  );
                                  final updated =
                                      await _loadContactsSafe(_userId);
                                  setModal(() => contacts = updated);
                                },
                              ),
                            ],
                          ),
                        ),
                      );
                    }),
                  const SizedBox(height: 16),
                  SizedBox(
                    height: 48,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _blue,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: () async {
                        final name = nameCtrl.text.trim();
                        if (name.isEmpty) return;
                        final pin = pinCtrl.text.trim();
                        final b64 = removeAvatar
                            ? ''
                            : (tempAvatar != null
                                ? base64Encode(tempAvatar!)
                                : '');

                        await GuestIdentityService.instance
                            .saveIdentityDetails(
                          displayName: name,
                          avatarBase64: b64,
                          secretPin: pin,
                        );

                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setString(_kUserName, name);
                        if (removeAvatar) {
                          await prefs.remove(_kAvatar);
                        } else if (b64.isNotEmpty) {
                          await prefs.setString(_kAvatar, b64);
                        }
                        await prefs.setString(_kSecretPin, pin);
                        await prefs.setStringList(_kBlocked, blocked);
                        await _storage.write(key: _kSecretPin, value: pin);
                        try {
                          await _auth.currentUser?.updateDisplayName(name);
                        } catch (_) {}

                        _friendSync.updateAccountIdentity(
                          accountId: _userId,
                          accountName: name,
                        );

                        if (mounted && !_disposed) {
                          setState(() {
                            _userName = name;
                            _secretPin = pin;
                            _avatar = removeAvatar ? null : tempAvatar;
                            _blocked = blocked;
                            _contacts = contacts;
                          });
                        }
                        _listenUnreadMessages();
                        if (ctx.mounted) Navigator.pop(ctx);
                        _toast('تم حفظ الحساب وقائمة الأصدقاء');
                      },
                      child: const Text(
                        'حفظ',
                        style: TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontFamily: 'Cairo',
                        ),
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
      nameCtrl.dispose();
      pinCtrl.dispose();
    });
  }

  Future<void> _openFamilyPulseSheet() async {
    final states = family_pulse.PulseState.values;
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: _card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Text(
                  'نبض العائلة',
                  style: TextStyle(
                    color: _cyan,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    fontFamily: 'Cairo',
                  ),
                ),
                const SizedBox(height: 10),
                ...states.map(
                  (s) => ListTile(
                    leading: const Icon(Icons.sensors, color: _cyan),
                    title: Text(
                      _pulseLabel(s),
                      style: const TextStyle(color: Colors.white),
                    ),
                    trailing: TextButton(
                      onPressed: () {
                        Navigator.pop(ctx);
                        final visible = _contacts
                            .where(
                              (c) => !_blocked
                                  .contains(c.friendId.trim().toUpperCase()),
                            )
                            .toList();
                        if (visible.isNotEmpty) {
                          _openPeerChat(visible.first);
                        } else {
                          setState(() => _tab = 1);
                        }
                      },
                      child: const Text(
                        'مراسلة',
                        style: TextStyle(color: _cyan),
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

  Future<void> _toggleLike(String id) async {
    if (id.isEmpty) return;
    _heartTimer?.cancel();
    if (mounted && !_disposed) setState(() => _showHeart = true);
    _heartTimer = Timer(const Duration(milliseconds: 650), () {
      if (mounted && !_disposed) setState(() => _showHeart = false);
    });
    if (_liked.contains(id)) return;
    final next = [..._liked, id];
    if (mounted && !_disposed) setState(() => _liked = next);
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_kLiked, next);
    await _firestore
        .collection('announcements')
        .doc(id)
        .set({'likes': FieldValue.increment(1)}, SetOptions(merge: true));
  }

  void _openComments(String postId) {
    final ctrl = TextEditingController();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _card,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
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
                      fontFamily: 'Cairo',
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
                        final docs = snap.data?.docs ?? const [];
                        if (docs.isEmpty) {
                          return const Center(
                            child: Text(
                              'لا توجد تعليقات بعد',
                              style: TextStyle(color: Colors.white54),
                            ),
                          );
                        }
                        return ListView.builder(
                          itemCount: docs.length,
                          itemBuilder: (_, i) {
                            final d = docs[i];
                            final m =
                                d.data() as Map<String, dynamic>? ?? const {};
                            final canDel = _isAdmin ||
                                ('${m['authUid'] ?? ''}' == _authUid &&
                                    _authUid.isNotEmpty);
                            return ListTile(
                              title: Text(
                                '${m['text'] ?? ''}',
                                style: const TextStyle(color: Colors.white),
                              ),
                              subtitle: Text(
                                '${m['userName'] ?? 'عضو'}',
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
                                            .doc(d.id)
                                            .delete();
                                        await _firestore
                                            .runTransaction((tx) async {
                                          final s = await tx.get(postRef);
                                          if (!s.exists) return;
                                          final cur = s.data()?['comments'];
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
                          maxLength: 500,
                          style: const TextStyle(color: Colors.white),
                          decoration: const InputDecoration(
                            counterText: '',
                            hintText: 'اكتب تعليقاً...',
                          ),
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.send, color: _cyan),
                        onPressed: () async {
                          final txt = ctrl.text.trim();
                          if (txt.isEmpty) return;
                          final now = DateTime.now();
                          if (_lastCommentAt != null &&
                              now.difference(_lastCommentAt!) <
                                  const Duration(seconds: 3)) {
                            return;
                          }
                          _lastCommentAt = now;
                          final ref = _firestore
                              .collection('announcements')
                              .doc(postId);
                          await ref
                              .collection('comments')
                              .doc('${now.microsecondsSinceEpoch}')
                              .set({
                            'text': txt,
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

  Widget _circleBtn({
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
    bool active = false,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 38,
        height: 38,
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: active ? color.withValues(alpha: 0.28) : _card,
          border: Border.all(
            color: color.withValues(alpha: active ? 1 : 0.72),
            width: 1.5,
          ),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: active ? 0.45 : 0.16),
              blurRadius: 10,
            ),
          ],
        ),
        child: Icon(icon, color: color, size: 19),
      ),
    );
  }

  Widget _roundAction({
    required IconData icon,
    required String label,
    required Color color,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 48,
            height: 48,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _surface.withValues(alpha: 0.9),
              border: Border.all(color: color.withValues(alpha: 0.75)),
            ),
            child: Icon(icon, color: color, size: 22),
          ),
          const SizedBox(height: 4),
          Text(
            label,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  Widget _topBar() {
    return Container(
      color: _surface,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Row(
        children: [
          GestureDetector(
            onTap: _editAccount,
            child: CircleAvatar(
              radius: 19,
              backgroundColor: _card,
              backgroundImage: _avatar != null ? MemoryImage(_avatar!) : null,
              child: _avatar == null
                  ? const Icon(Icons.person, color: _cyan, size: 20)
                  : null,
            ),
          ),
          const Spacer(),
          _circleBtn(
            icon: Icons.radar,
            color: _meshReady ? Colors.lightGreenAccent : _cyan,
            active: _meshReady,
            onTap: _openRadarSheet,
          ),
          const SizedBox(width: 8),
          _circleBtn(
            icon: Icons.family_restroom,
            color: _cyan,
            onTap: _openFamilyPulseSheet,
          ),
          const SizedBox(width: 8),
          _circleBtn(
            icon: Icons.shield,
            color: _missingPerm ? Colors.amberAccent : const Color(0xFF94A3B8),
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const HazardShieldScreen()),
            ),
          ),
          const SizedBox(width: 8),
          _circleBtn(
            icon: Icons.radio,
            color: _radioActive ? Colors.lightGreenAccent : _blue,
            active: _radioActive,
            onTap: _toggleRadio,
          ),
          const SizedBox(width: 8),
          _circleBtn(
            icon: Icons.warning_amber_rounded,
            color: _sosActive ? Colors.greenAccent : _red,
            active: _sosActive,
            onTap: _toggleSos,
          ),
          const Spacer(),
          IconButton(
            onPressed: () => _scaffoldKey.currentState?.openEndDrawer(),
            icon: const Icon(Icons.menu_rounded, color: Colors.white),
          ),
        ],
      ),
    );
  }

  Widget _categoriesDropdown() {
    final items = <DropdownMenuItem<String>>[
      ..._categories.map(
        (t) => DropdownMenuItem<String>(
          value: t,
          child: Text(
            t,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 12,
              fontWeight: FontWeight.bold,
              fontFamily: 'Cairo',
            ),
          ),
        ),
      ),
      if (_isAdmin)
        const DropdownMenuItem<String>(
          value: _kManageValue,
          child: Row(
            children: [
              Icon(Icons.edit, color: _cyan, size: 15),
              SizedBox(width: 6),
              Text(
                'إدارة التصنيفات',
                style: TextStyle(
                  color: _cyan,
                  fontSize: 12,
                  fontWeight: FontWeight.bold,
                  fontFamily: 'Cairo',
                ),
              ),
            ],
          ),
        ),
    ];

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12),
      decoration: BoxDecoration(
        color: _blue,
        borderRadius: BorderRadius.circular(18),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: _categories.contains(_selectedTag) ? _selectedTag : 'الكل',
          dropdownColor: _card,
          icon: const Icon(Icons.expand_more, color: Colors.white),
          items: items,
          onChanged: (v) {
            if (v == null) return;
            if (v == _kManageValue) {
              _openCategoriesManager();
              return;
            }
            setState(() => _selectedTag = v);
          },
        ),
      ),
    );
  }

  Widget _feedBody() {
    return Stack(
      children: [
        StreamBuilder<QuerySnapshot>(
          stream: _firestore.collection('announcements').limit(30).snapshots(),
          builder: (context, snap) {
            if (snap.hasError) {
              return Center(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Text(
                    'تعذر جلب المنشورات: ${snap.error}',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.redAccent,
                      fontFamily: 'Cairo',
                    ),
                  ),
                ),
              );
            }

            final rawDocs = List<QueryDocumentSnapshot>.from(
              snap.data?.docs ?? const [],
            );
            rawDocs.sort((a, b) {
              final ma = a.data() as Map<String, dynamic>? ?? const {};
              final mb = b.data() as Map<String, dynamic>? ?? const {};
              final ta = ma['created_at'] ?? ma['createdAt'];
              final tb = mb['created_at'] ?? mb['createdAt'];
              final sa = ta is Timestamp ? ta.millisecondsSinceEpoch : 0;
              final sb = tb is Timestamp ? tb.millisecondsSinceEpoch : 0;
              return sb.compareTo(sa);
            });

            final docs = rawDocs.where((d) {
              if (_selectedTag == 'الكل') return true;
              final m = d.data() as Map<String, dynamic>? ?? const {};
              return '${m['tag'] ?? ''}'.trim() == _selectedTag;
            }).toList();

            if (docs.isEmpty) {
              return Container(
                decoration: const BoxDecoration(
                  gradient: RadialGradient(
                    colors: [Color(0xFF3A4B5C), _bg],
                    radius: 1.0,
                  ),
                ),
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 22,
                      vertical: 10,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xFF8C5219),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Text(
                      'الناصح يرحب بكم',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 22,
                        fontWeight: FontWeight.bold,
                        fontFamily: 'Cairo',
                      ),
                    ),
                  ),
                ),
              );
            }

            return PageView.builder(
              scrollDirection: Axis.vertical,
              itemCount: docs.length,
              itemBuilder: (_, i) {
                final d = docs[i];
                final m = d.data() as Map<String, dynamic>? ?? const {};
                final title = '${m['title'] ?? 'الناصح يرحب بكم'}'.trim();
                final content = '${m['content'] ?? ''}'.trim();
                final likes = m['likes'] is int
                    ? m['likes'] as int
                    : int.tryParse('${m['likes'] ?? 0}') ?? 0;
                final comments = m['comments'] is int
                    ? m['comments'] as int
                    : int.tryParse('${m['comments'] ?? 0}') ?? 0;
                final isLiked = _liked.contains(d.id);

                return GestureDetector(
                  onDoubleTap: () => _toggleLike(d.id),
                  child: Container(
                    decoration: const BoxDecoration(
                      gradient: RadialGradient(
                        colors: [Color(0xFF3A4B5C), _bg],
                        radius: 1.05,
                      ),
                    ),
                    child: Stack(
                      children: [
                        Center(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 22,
                                  vertical: 10,
                                ),
                                decoration: BoxDecoration(
                                  color: const Color(0xFF8C5219),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  title,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 20,
                                    fontWeight: FontWeight.bold,
                                    fontFamily: 'Cairo',
                                  ),
                                ),
                              ),
                              if (content.isNotEmpty) ...[
                                const SizedBox(height: 12),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 24,
                                  ),
                                  child: Text(
                                    content,
                                    textAlign: TextAlign.center,
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 13.5,
                                      fontFamily: 'Cairo',
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                        Positioned(
                          left: 14,
                          bottom: 112,
                          child: Column(
                            children: [
                              _roundAction(
                                icon: Icons.hub,
                                label: 'النبض',
                                color: _cyan,
                                onTap: _openFamilyPulseSheet,
                              ),
                              const SizedBox(height: 12),
                              _roundAction(
                                icon: isLiked
                                    ? Icons.favorite
                                    : Icons.favorite_border,
                                label: '$likes',
                                color: isLiked ? Colors.redAccent : Colors.white,
                                onTap: () => _toggleLike(d.id),
                              ),
                              const SizedBox(height: 12),
                              _roundAction(
                                icon: Icons.chat_bubble_outline,
                                label: '$comments',
                                color: Colors.white,
                                onTap: () => _openComments(d.id),
                              ),
                            ],
                          ),
                        ),
                        Positioned(
                          left: 12,
                          right: 12,
                          bottom: 14,
                          child: Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 12,
                            ),
                            decoration: BoxDecoration(
                              color: _surface.withValues(alpha: 0.94),
                              borderRadius: BorderRadius.circular(24),
                              border: Border.all(color: _cyan),
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    _sosActive
                                        ? 'نداء طوارئ ${_fmtSec(_sosSec)}'
                                        : title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12.5,
                                      fontFamily: 'Cairo',
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                Container(
                                  width: 8,
                                  height: 8,
                                  decoration: BoxDecoration(
                                    color: _sosActive ? _red : _cyan,
                                    shape: BoxShape.circle,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        ),
        Positioned(
          top: 10,
          left: 12,
          child: _categoriesDropdown(),
        ),
        if (_radioActive)
          Positioned(
            top: 62,
            right: 12,
            left: 12,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: _card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: _blue),
              ),
              child: Row(
                children: [
                  const Icon(Icons.radio, color: _cyan, size: 16),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _radioNames[_radioIndex],
                      style: const TextStyle(color: Colors.white, fontSize: 12),
                    ),
                  ),
                  GestureDetector(
                    onTap: _stopRadio,
                    child: const Icon(Icons.stop_circle, color: Colors.redAccent),
                  ),
                ],
              ),
            ),
          ),
        if (_unreadCount > 0 && _latestSender != null)
          Positioned(
            top: _radioActive ? 106 : 62,
            right: 12,
            left: 12,
            child: GestureDetector(
              onTap: _openLatestNotificationChat,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                decoration: BoxDecoration(
                  color: _card,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: _cyan),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.notifications_active,
                      color: _cyan,
                      size: 17,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        'رسالة من $_latestSender: ${_latestPreview ?? ''}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontFamily: 'Cairo',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        if (_showHeart)
          const Center(
            child: Icon(Icons.favorite, color: Colors.redAccent, size: 84),
          ),
      ],
    );
  }

  Widget _chatBody() {
    final q = _friendQuery.trim().toLowerCase();
    final filteredContacts = _contacts.where((f) {
      final fid = f.friendId.trim().toUpperCase();
      if (_blocked.contains(fid)) return false;
      if (q.isEmpty) return true;
      return f.displayName.toLowerCase().contains(q) ||
          fid.toLowerCase().contains(q);
    }).toList();

    return ListView(
      padding: const EdgeInsets.all(12),
      children: [
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: _unreadCount > 0 ? _blue.withValues(alpha: 0.22) : _card,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: _unreadCount > 0 ? _cyan : Colors.white12,
            ),
          ),
          child: InkWell(
            onTap: _unreadCount > 0 ? _openLatestNotificationChat : null,
            child: Row(
              children: [
                Icon(
                  _unreadCount > 0
                      ? Icons.notifications_active
                      : Icons.notifications_none,
                  color: _unreadCount > 0 ? _cyan : Colors.white54,
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        _unreadCount > 0
                            ? 'إشعار: $_unreadCount رسالة جديدة'
                            : 'لا توجد رسائل جديدة حالياً',
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                          fontFamily: 'Cairo',
                        ),
                      ),
                      if (_unreadCount > 0 && _latestSender != null)
                        Text(
                          '$_latestSender: ${_latestPreview ?? ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                            fontFamily: 'Cairo',
                          ),
                        ),
                    ],
                  ),
                ),
                if (_unreadCount > 0)
                  const Icon(Icons.chevron_left, color: _cyan),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: TextField(
                controller: _friendSearchCtrl,
                onChanged: (v) => setState(() => _friendQuery = v),
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: 'ابحث عن صديق بالاسم أو الرمز...',
                  hintStyle: const TextStyle(color: Colors.white38),
                  prefixIcon: const Icon(Icons.search, color: _cyan),
                  filled: true,
                  fillColor: _card,
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14),
                    borderSide: BorderSide.none,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            ElevatedButton.icon(
              style: ElevatedButton.styleFrom(
                backgroundColor: _blue,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 12,
                ),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              onPressed: () async {
                await Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => SocialAccountsScreen(
                      initialAccountId: _userId,
                      initialAccountName: _userName,
                    ),
                  ),
                );
                await _loadIdentityAndContacts();
              },
              icon: const Icon(Icons.person_add, color: Colors.white, size: 18),
              label: const Text(
                'إضافة',
                style: TextStyle(color: Colors.white, fontFamily: 'Cairo'),
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (filteredContacts.isEmpty)
          Container(
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(16),
            ),
            child: const Center(
              child: Text(
                'لا يوجد أصدقاء مطابقون؛ أضف صديقاً للبدء بالمراسلة',
                style: TextStyle(color: Colors.white54, fontFamily: 'Cairo'),
              ),
            ),
          )
        else
          ...filteredContacts.map((f) {
            final fid = f.friendId.trim().toUpperCase();
            final hasUnreadFromFriend =
                _unreadCount > 0 && (_latestSenderId ?? '') == fid;
            return Card(
              color: _card,
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: CircleAvatar(
                  backgroundColor: _surface,
                  child: const Icon(Icons.person, color: _cyan),
                ),
                title: Text(
                  f.displayName,
                  style: const TextStyle(
                    color: Colors.white,
                    fontFamily: 'Cairo',
                  ),
                ),
                subtitle: Text(
                  fid,
                  style: const TextStyle(color: Colors.white54, fontSize: 12),
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (hasUnreadFromFriend)
                      Container(
                        margin: const EdgeInsets.only(left: 6),
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: _cyan,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          '$_unreadCount',
                          style: const TextStyle(
                            color: _bg,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    const Icon(Icons.chat_bubble_outline, color: _cyan),
                  ],
                ),
                onTap: () => _openPeerChat(f),
              ),
            );
          }),
      ],
    );
  }

  Widget _devicesBody() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          color: _card,
          child: ListTile(
            leading: Icon(
              Icons.hub,
              color: _meshReady ? Colors.lightGreenAccent : _cyan,
            ),
            title: const Text(
              'الشبكة القريبة',
              style: TextStyle(color: Colors.white, fontFamily: 'Cairo'),
            ),
            subtitle: Text(
              _meshReady
                  ? 'جاهزة للربط القريب (${_contacts.length} قريب)'
                  : 'تحتاج تفعيل صلاحيات القرب',
              style: const TextStyle(color: Colors.white70),
            ),
          ),
        ),
        Card(
          color: _card,
          child: ListTile(
            leading: const Icon(Icons.badge, color: _cyan),
            title: const Text(
              'رمز النداء',
              style: TextStyle(color: Colors.white70, fontFamily: 'Cairo'),
            ),
            subtitle: Text(
              _userId,
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            Expanded(
              child: OutlinedButton(
                onPressed: () async {
                  await [
                    Permission.locationWhenInUse,
                    Permission.bluetoothScan,
                    Permission.bluetoothConnect,
                    Permission.nearbyWifiDevices,
                  ].request();
                  await _checkPermissions();
                  _toast('تم تحديث حالة الشبكة');
                },
                child: const Text('فحص الشبكة'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _blue),
                onPressed: openAppSettings,
                child: const Text(
                  'إعدادات الهاتف',
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ),
          ],
        ),
      ],
    );
  }

  @override
  void dispose() {
    _disposed = true;
    WidgetsBinding.instance.removeObserver(this);
    _friendSearchCtrl.dispose();
    _messagesSub?.cancel();
    _categoriesSub?.cancel();
    _flashTimer?.cancel();
    _vibTimer?.cancel();
    _sosClock?.cancel();
    _heartTimer?.cancel();
    _sosPlayer.dispose();
    _radioPlayer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        key: _scaffoldKey,
        backgroundColor: _bg,
        endDrawer: Drawer(
          backgroundColor: _surface,
          child: SafeArea(
            child: ListView(
              children: [
                ListTile(
                  leading: const Icon(Icons.person, color: _cyan),
                  title: Text(
                    _userName,
                    style: const TextStyle(
                      color: Colors.white,
                      fontFamily: 'Cairo',
                    ),
                  ),
                  subtitle: Text(
                    _userId,
                    style: const TextStyle(color: Colors.white54),
                  ),
                  onTap: () {
                    Navigator.pop(context);
                    _editAccount();
                  },
                ),
                const Divider(color: Colors.white12),
                ListTile(
                  leading: const Icon(Icons.group, color: _cyan),
                  title: const Text(
                    'الأقارب',
                    style: TextStyle(color: Colors.white, fontFamily: 'Cairo'),
                  ),
                  onTap: () async {
                    Navigator.pop(context);
                    await Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => SocialAccountsScreen(
                          initialAccountId: _userId,
                          initialAccountName: _userName,
                        ),
                      ),
                    );
                    await _loadIdentityAndContacts();
                  },
                ),
                ListTile(
                  leading: const Icon(Icons.admin_panel_settings, color: _blue),
                  title: Text(
                    _isAdmin ? 'وضع المشرف مفعل' : 'تفعيل وضع المشرف',
                    style: const TextStyle(
                      color: Colors.white,
                      fontFamily: 'Cairo',
                    ),
                  ),
                  onTap: () {
                    Navigator.pop(context);
                    _openAdminDialog();
                  },
                ),
                if (_isAdmin) ...[
                  ListTile(
                    leading: const Icon(Icons.category, color: _cyan),
                    title: const Text(
                      'إدارة التصنيفات',
                      style: TextStyle(
                        color: Colors.white,
                        fontFamily: 'Cairo',
                      ),
                    ),
                    onTap: () {
                      Navigator.pop(context);
                      _openCategoriesManager();
                    },
                  ),
                  ListTile(
                    leading: const Icon(Icons.add_circle, color: _cyan),
                    title: const Text(
                      'إضافة تنبيه',
                      style: TextStyle(
                        color: Colors.white,
                        fontFamily: 'Cairo',
                      ),
                    ),
                    onTap: () {
                      Navigator.pop(context);
                      Navigator.push(
                        context,
                        MaterialPageRoute(
                          builder: (_) => const PostStudioScreen(),
                        ),
                      );
                    },
                  ),
                ],
              ],
            ),
          ),
        ),
        body: SafeArea(
          child: Column(
            children: [
              _topBar(),
              Expanded(
                child: _tab == 0
                    ? _feedBody()
                    : _tab == 1
                        ? _chatBody()
                        : _devicesBody(),
              ),
            ],
          ),
        ),
        bottomNavigationBar: BottomNavigationBar(
          currentIndex: _tab,
          backgroundColor: _surface,
          selectedItemColor: _cyan,
          unselectedItemColor: Colors.white60,
          onTap: (i) => setState(() => _tab = i),
          items: [
            const BottomNavigationBarItem(
              icon: Icon(Icons.campaign_outlined),
              label: 'المنشورات',
            ),
            BottomNavigationBarItem(
              icon: Badge(
                isLabelVisible: _unreadCount > 0,
                label: Text('$_unreadCount'),
                child: const Icon(Icons.chat_bubble_outline),
              ),
              label: 'الدردشة',
            ),
            BottomNavigationBarItem(
              icon: Icon(
                Icons.devices,
                color: _missingPerm
                    ? Colors.amberAccent
                    : (_meshReady ? Colors.lightGreenAccent : null),
              ),
              label: 'الاجهزة',
            ),
          ],
        ),
      ),
    );
  }
}
