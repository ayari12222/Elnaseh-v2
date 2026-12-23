import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:cloud_firestore/firestore.dart';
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

class _HomeScreenV9State extends State<HomeScreenV9>
    with WidgetsBindingObserver {
  static const _bg = Color(0xFF121212);
  static const _surface = Color(0xFF181818);
  static const _card = Color(0xFF1E1E1E);
  static const _blue = Color(0xFF1E88E5);
  static const _cyan = Color(0xFF00E5FF);
  static const _red = Color(0xFFD32F2F);

  static const _sosAsset = 'war-alarm-sound-long.mp3';
  static const _kRadioIdx = 'elnaseh_v9_radio_idx';
  static const _kLiked = 'elnaseh_v9_liked_posts';
  static const _kBlocked = 'elnaseh_v9_blocked_users';
  static const _kUserName = 'elnaseh_v9_user_name';
  static const _kAvatar = 'elnaseh_v9_avatar_b64';
  static const _kAdminHash = 'elnaseh_v9_admin_pin_hash';

  final _firestore = FirebaseFirestore.instance;
  final _auth = FirebaseAuth.instance;
  final _sosPlayer = AudioPlayer();
  final _radioPlayer = AudioPlayer();
  final _picker = ImagePicker();
  final _storage = const FlutterSecureStorage();
  final _friendSync = FriendSyncService();

  StreamSubscription? _messagesSub;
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
  Uint8List? _avatar;
  List<String> _liked = [];
  List<String> _blocked = [];
  List<TrustedContact> _contacts = [];
  int _unreadCount = 0;
  String? _latestSender;
  String? _latestPreview;
  String _selectedTag = 'الكل';

  static const _tags = ['الكل', 'عاجل', 'ميداني', 'إرشاد'];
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
      if (_torchOn) {
        _safeDisableTorch();
      }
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
    await _checkPermissions();
    _listenUnreadMessages();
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
      final name =
          '${map['displayName'] ?? prefs.getString(_kUserName) ?? ''}'.trim();
      final b64 =
          '${map['avatarBase64'] ?? prefs.getString(_kAvatar) ?? ''}'.trim();
      Uint8List? av;
      if (b64.isNotEmpty) {
        av = base64Decode(b64.contains(',') ? b64.split(',').last : b64);
      }

      final contacts = await ContactsService.instance.loadContacts(resolvedId);
      final idx = prefs.getInt(_kRadioIdx) ?? 0;

      if (!mounted || _disposed) return;
      setState(() {
        _userId = resolvedId.isEmpty ? 'NS-6844' : resolvedId;
        if (name.isNotEmpty) _userName = name;
        _avatar = av;
        _radioIndex = idx.clamp(0, _radioNames.length - 1);
        _liked = prefs.getStringList(_kLiked) ?? [];
        _blocked = prefs.getStringList(_kBlocked) ?? [];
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
              setState(() {
                _unreadCount = unread;
                _latestSender = unread > 0 ? sender : null;
                _latestPreview = unread > 0 ? preview : null;
              });
            },
            onError: (_) {},
          );
    } catch (_) {}
  }

  String _contactSubtitle(TrustedContact friend) {
    try {
      final dyn = friend as dynamic;
      final raw =
          '${dyn.id ?? dyn.uid ?? dyn.contactId ?? friend.displayName}'.trim();
      return raw.isEmpty ? friend.displayName : raw;
    } catch (_) {
      return friend.displayName;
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

  void _openShieldQuickSheet() {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: _card,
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
                    Icon(Icons.shield_rounded, color: _cyan),
                    SizedBox(width: 8),
                    Text(
                      'تحكم سريع بالدرع وMesh',
                      style: TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        fontFamily: 'Cairo',
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: Icon(
                    _sosActive
                        ? Icons.warning_amber_rounded
                        : Icons.verified_user,
                    color: _sosActive ? _red : Colors.lightGreenAccent,
                  ),
                  title: const Text(
                    'حالة الطوارئ والشبكة المحلية',
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  subtitle: Text(
                    _sosActive
                        ? 'SOS نشط (${_fmtSec(_sosSec)})'
                        : (_meshReady ? 'Mesh جاهز' : 'Mesh يحتاج أذونات'),
                    style: const TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton(
                        onPressed: () async {
                          Navigator.pop(ctx);
                          await [
                            Permission.locationWhenInUse,
                            Permission.bluetoothScan,
                            Permission.bluetoothConnect,
                            Permission.nearbyWifiDevices,
                          ].request();
                          await _checkPermissions();
                          _toast('تم فحص أذونات Mesh');
                        },
                        child: const Text('فحص Mesh'),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(backgroundColor: _blue),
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
            backgroundColor: _bg,
            appBar: AppBar(
              backgroundColor: _surface,
              title: const Text(
                'نبض العائلة',
                style: TextStyle(color: Colors.white, fontFamily: 'Cairo'),
              ),
              actions: [
                IconButton(
                  icon: const Icon(Icons.radar, color: _cyan),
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
                Card(
                  color: _card,
                  child: ListTile(
                    leading: const Icon(Icons.family_restroom, color: _cyan),
                    title: Text(
                      _userName,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    subtitle: Text(
                      'جهات الاتصال: ${_contacts.length} • الحالات: ${states.length}',
                      style: const TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                ...states.map(
                  (state) => Card(
                    color: _card,
                    margin: const EdgeInsets.only(bottom: 8),
                    child: ListTile(
                      leading: const Icon(Icons.sensors, color: _cyan),
                      title: Text(
                        state.name,
                        style: const TextStyle(color: Colors.white),
                      ),
                      trailing: TextButton(
                        onPressed: () {
                          Navigator.pop(ctx);
                          if (_contacts.isNotEmpty) {
                            _openFriendChat(_contacts.first);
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
                ),
              ],
            ),
          ),
        ),
      ),
    );
    await _loadIdentityAndContacts();
  }

  Future<void> _openAdminDialog() async {
    final ctrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _card,
          title: const Text(
            'صلاحيات الإدارة',
            style: TextStyle(color: _cyan, fontFamily: 'Cairo'),
          ),
          content: TextField(
            controller: ctrl,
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
                _toast(ok ? 'تم تفعيل وضع الإدارة' : 'رمز خاطئ');
              },
              child: const Text('دخول', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
  }

  Future<void> _editAccount() async {
    final ctrl = TextEditingController(text: _userName);
    var tempAvatar = _avatar;
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: _card,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModal) => Directionality(
          textDirection: TextDirection.rtl,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              18,
              16,
              MediaQuery.of(ctx).viewInsets.bottom + 18,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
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
                    setModal(() => tempAvatar = bytes);
                  },
                  child: CircleAvatar(
                    radius: 38,
                    backgroundColor: _bg,
                    backgroundImage:
                        tempAvatar != null ? MemoryImage(tempAvatar!) : null,
                    child: tempAvatar == null
                        ? const Icon(Icons.camera_alt, color: _cyan)
                        : null,
                  ),
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: ctrl,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(labelText: 'اسم الحساب'),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: _blue),
                    onPressed: () async {
                      final name = ctrl.text.trim();
                      if (name.isEmpty) return;
                      final b64 =
                          tempAvatar != null ? base64Encode(tempAvatar!) : '';
                      await GuestIdentityService.instance.saveIdentityDetails(
                        displayName: name,
                        avatarBase64: b64,
                        secretPin: '',
                      );
                      final prefs = await SharedPreferences.getInstance();
                      await prefs.setString(_kUserName, name);
                      if (b64.isNotEmpty) await prefs.setString(_kAvatar, b64);
                      _friendSync.updateAccountIdentity(
                        accountId: _userId,
                        accountName: name,
                      );
                      if (mounted && !_disposed) {
                        setState(() {
                          _userName = name;
                          _avatar = tempAvatar;
                        });
                      }
                      if (ctx.mounted) Navigator.pop(ctx);
                      _toast('تم حفظ الحساب');
                    },
                    child: const Text(
                      'حفظ',
                      style: TextStyle(color: Colors.white),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    ctrl.dispose();
  }

  Future<void> _openFriendChat(TrustedContact friend) async {
    await Navigator.push(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (_) => Directionality(
          textDirection: TextDirection.rtl,
          child: Scaffold(
            backgroundColor: _bg,
            appBar: AppBar(
              backgroundColor: _surface,
              title: Text(
                friend.displayName,
                style: const TextStyle(color: Colors.white, fontFamily: 'Cairo'),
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
    await _loadIdentityAndContacts();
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
                            final m = d.data() as Map<String, dynamic>? ?? const {};
                            final canDel = _isAdmin ||
                                ('${m['authUid'] ?? ''}' == _authUid &&
                                    _authUid.isNotEmpty);
                            return ListTile(
                              title: Text(
                                '${m['text'] ?? ''}',
                                style: const TextStyle(color: Colors.white),
                              ),
                              subtitle: Text(
                                '${m['userName'] ?? 'مستخدم'}',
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

  Widget _pill({
    required String label,
    required IconData icon,
    required Color color,
    required VoidCallback onTap,
    VoidCallback? onLongPress,
  }) {
    return GestureDetector(
      onLongPress: onLongPress,
      child: InkWell(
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
      ),
    );
  }

  Widget _categoryDropdown() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10),
      decoration: BoxDecoration(
        color: _card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _cyan.withValues(alpha: 0.65)),
      ),
      child: DropdownButtonHideUnderline(
        child: DropdownButton<String>(
          value: _selectedTag,
          dropdownColor: _card,
          icon: const Icon(Icons.arrow_drop_down, color: _cyan),
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12,
            fontWeight: FontWeight.bold,
            fontFamily: 'Cairo',
          ),
          items: _tags
              .map(
                (t) => DropdownMenuItem<String>(
                  value: t,
                  child: Text('تصنيف: $t'),
                ),
              )
              .toList(),
          onChanged: (val) {
            if (val == null) return;
            setState(() => _selectedTag = val);
          },
        ),
      ),
    );
  }

  Widget _feedBody() {
    return Stack(
      children: [
        StreamBuilder<QuerySnapshot>(
          stream: _firestore
              .collection('announcements')
              .orderBy('created_at', descending: true)
              .limit(20)
              .snapshots(),
          builder: (context, snap) {
            if (snap.connectionState == ConnectionState.waiting) {
              return const Center(
                child: CircularProgressIndicator(color: _cyan),
              );
            }
            final docs = (snap.data?.docs ?? const []).where((d) {
              if (_selectedTag == 'الكل') return true;
              final m = d.data() as Map<String, dynamic>? ?? const {};
              return '${m['tag'] ?? ''}' == _selectedTag;
            }).toList();

            if (docs.isEmpty) {
              return const Center(
                child: Text(
                  'لا توجد منشورات حالياً',
                  style: TextStyle(color: Colors.white70, fontFamily: 'Cairo'),
                ),
              );
            }

            return PageView.builder(
              scrollDirection: Axis.vertical,
              itemCount: docs.length,
              itemBuilder: (_, i) {
                final d = docs[i];
                final m = d.data() as Map<String, dynamic>? ?? const {};
                final title = '${m['title'] ?? ''}'.trim();
                final content = '${m['content'] ?? ''}'.trim();
                final tag = '${m['tag'] ?? ''}'.trim();
                final likes = m['likes'] is int
                    ? m['likes'] as int
                    : int.tryParse('${m['likes'] ?? 0}') ?? 0;
                final comments = m['comments'] is int
                    ? m['comments'] as int
                    : int.tryParse('${m['comments'] ?? 0}') ?? 0;
                final isLiked = _liked.contains(d.id);
                final authorUid =
                    '${m['authorUid'] ?? m['author_uid'] ?? ''}'.trim();
                final canDel =
                    _isAdmin || (authorUid.isNotEmpty && authorUid == _authUid);

                return GestureDetector(
                  onDoubleTap: () => _toggleLike(d.id),
                  child: Container(
                    decoration: const BoxDecoration(
                      gradient: RadialGradient(
                        colors: [Color(0xFF0E383A), _bg],
                      ),
                    ),
                    child: Stack(
                      children: [
                        Positioned(
                          left: 14,
                          bottom: 28,
                          child: Column(
                            children: [
                              IconButton(
                                icon: Icon(
                                  isLiked
                                      ? Icons.favorite
                                      : Icons.favorite_border,
                                  color: isLiked ? Colors.redAccent : Colors.white,
                                ),
                                onPressed: () => _toggleLike(d.id),
                              ),
                              Text('$likes',
                                  style: const TextStyle(color: Colors.white)),
                              IconButton(
                                icon: const Icon(
                                  Icons.comment,
                                  color: Colors.white,
                                ),
                                onPressed: () => _openComments(d.id),
                              ),
                              Text('$comments',
                                  style: const TextStyle(color: Colors.white)),
                              IconButton(
                                icon: const Icon(Icons.share, color: _cyan),
                                onPressed: () =>
                                    Share.share('$title\n$content'.trim()),
                              ),
                              if (canDel)
                                IconButton(
                                  icon: const Icon(
                                    Icons.delete_outline,
                                    color: Colors.redAccent,
                                  ),
                                  onPressed: () async {
                                    await d.reference.delete();
                                    _toast('تم حذف المنشور');
                                  },
                                ),
                            ],
                          ),
                        ),
                        Positioned(
                          right: 14,
                          left: 74,
                          bottom: 28,
                          child: Container(
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: _card.withValues(alpha: 0.92),
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: _cyan.withValues(alpha: 0.35),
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
                                      color: _cyan,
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
                                      fontFamily: 'Cairo',
                                    ),
                                  ),
                                ],
                                if (content.isNotEmpty) ...[
                                  const SizedBox(height: 6),
                                  Text(
                                    content,
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 13,
                                      fontFamily: 'Cairo',
                                    ),
                                  ),
                                ],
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
          right: 12,
          child: Row(
            children: [
              _categoryDropdown(),
              const SizedBox(width: 8),
              Expanded(
                child: SizedBox(
                  height: 36,
                  child: ListView.separated(
                    scrollDirection: Axis.horizontal,
                    itemCount: _tags.length,
                    separatorBuilder: (_, __) => const SizedBox(width: 6),
                    itemBuilder: (_, i) {
                      final t = _tags[i];
                      final active = t == _selectedTag;
                      return GestureDetector(
                        onTap: () => setState(() => _selectedTag = t),
                        child: Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10),
                          decoration: BoxDecoration(
                            color: active ? _blue : _card,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: active ? _cyan : Colors.white12,
                            ),
                          ),
                          child: Center(
                            child: Text(
                              t,
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                                fontFamily: 'Cairo',
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        if (_radioActive)
          Positioned(
            top: 56,
            left: 12,
            right: 12,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
              decoration: BoxDecoration(
                color: _card,
                borderRadius: BorderRadius.circular(14),
                border: Border.all(color: _blue),
              ),
              child: Row(
                children: [
                  const Icon(Icons.radio, color: _cyan, size: 17),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'الإذاعة: ${_radioNames[_radioIndex]}',
                      style: const TextStyle(color: Colors.white, fontSize: 12),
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
            top: _radioActive ? 100 : 56,
            left: 12,
            right: 12,
            child: GestureDetector(
              onTap: () => setState(() => _tab = 1),
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                decoration: BoxDecoration(
                  color: _card,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: _cyan),
                ),
                child: Text(
                  'رسالة من $_latestSender: ${_latestPreview ?? ''}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white, fontSize: 12),
                ),
              ),
            ),
          ),
        if (_showHeart)
          const Center(
            child: Icon(Icons.favorite, color: Colors.redAccent, size: 76),
          ),
      ],
    );
  }

  Widget _chatBody() {
    if (_contacts.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.people_outline, color: _cyan, size: 42),
            const SizedBox(height: 10),
            const Text(
              'لا يوجد أصدقاء محفوظون بعد',
              style: TextStyle(color: Colors.white70, fontFamily: 'Cairo'),
            ),
            const SizedBox(height: 12),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: _blue),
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
              child: const Text(
                'إدارة الحسابات والأصدقاء',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      );
    }

    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: _contacts.length,
      itemBuilder: (_, i) {
        final friend = _contacts[i];
        return Card(
          color: _card,
          margin: const EdgeInsets.only(bottom: 10),
          child: ListTile(
            leading: const CircleAvatar(
              backgroundColor: _bg,
              child: Icon(Icons.person, color: _cyan),
            ),
            title: Text(
              friend.displayName,
              style: const TextStyle(color: Colors.white, fontFamily: 'Cairo'),
            ),
            subtitle: Text(
              _contactSubtitle(friend),
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
            trailing: const Icon(Icons.chat_bubble_outline, color: _cyan),
            onTap: () => _openFriendChat(friend),
          ),
        );
      },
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
              'وضع Mesh المحلي',
              style: TextStyle(color: Colors.white70, fontFamily: 'Cairo'),
            ),
            subtitle: Text(
              _meshReady
                  ? 'جاهز للاتصال القريب (${_contacts.length} جهة)'
                  : 'يحتاج تفعيل أذونات الموقع/البلوتوث',
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
            trailing: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute(builder: (_) => const RadarScreen()),
              ),
              child: const Text('الرادار', style: TextStyle(color: _cyan)),
            ),
          ),
        ),
        Card(
          color: _card,
          child: ListTile(
            leading: const Icon(Icons.badge, color: _cyan),
            title: const Text(
              'معرف الحساب',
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
        Card(
          color: _card,
          child: ListTile(
            leading: const Icon(Icons.verified_user, color: _blue),
            title: const Text(
              'حالة المصادقة',
              style: TextStyle(color: Colors.white70, fontFamily: 'Cairo'),
            ),
            subtitle: Text(
              _authUid.isEmpty ? 'غير متصل' : _authUid,
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ),
        Card(
          color: _card,
          child: ListTile(
            leading: Icon(
              _missingPerm ? Icons.warning : Icons.check_circle,
              color: _missingPerm ? Colors.amberAccent : Colors.lightGreenAccent,
            ),
            title: const Text(
              'أذونات الموقع والبلوتوث',
              style: TextStyle(color: Colors.white70, fontFamily: 'Cairo'),
            ),
            subtitle: Text(
              _missingPerm ? 'تحتاج مراجعة' : 'مفعلة',
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ),
        const SizedBox(height: 12),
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
                  _toast('تم تحديث فحص الأذونات');
                },
                child: const Text('فحص الأذونات'),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _blue),
                onPressed: openAppSettings,
                child: const Text(
                  'إعدادات النظام',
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
    _messagesSub?.cancel();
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
    final pulseCount = family_pulse.PulseState.values.length;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bg,
        appBar: AppBar(
          backgroundColor: _surface,
          elevation: 0,
          title: GestureDetector(
            onLongPress: _openAdminDialog,
            child: SingleChildScrollView(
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
                    color: _missingPerm
                        ? Colors.amberAccent
                        : const Color(0xFF94A3B8),
                    onLongPress: _openShieldQuickSheet,
                    onTap: () => Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (_) => const HazardShieldScreen(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  _pill(
                    label: 'العائلة ($pulseCount)',
                    icon: Icons.family_restroom,
                    color: _cyan,
                    onLongPress: () {
                      if (_contacts.isNotEmpty) {
                        _openFriendChat(_contacts.first);
                      } else {
                        setState(() => _tab = 1);
                      }
                    },
                    onTap: _openFamilyPulseScreen,
                  ),
                  const SizedBox(width: 6),
                  _pill(
                    label: 'Accounts',
                    icon: Icons.hub_outlined,
                    color: _blue,
                    onTap: () async {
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
                ],
              ),
            ),
          ),
          actions: [
            IconButton(
              onPressed: _editAccount,
              icon: _avatar != null
                  ? CircleAvatar(
                      radius: 15,
                      backgroundImage: MemoryImage(_avatar!),
                    )
                  : const Icon(Icons.account_circle, color: _cyan),
            ),
            if (_isAdmin)
              IconButton(
                icon: const Icon(Icons.add_circle, color: _cyan),
                onPressed: () => Navigator.push(
                  context,
                  MaterialPageRoute(builder: (_) => const PostStudioScreen()),
                ),
              ),
          ],
        ),
        body: _tab == 0
            ? _feedBody()
            : _tab == 1
                ? _chatBody()
                : _devicesBody(),
        bottomNavigationBar: BottomNavigationBar(
          currentIndex: _tab,
          backgroundColor: _surface,
          selectedItemColor: _blue,
          unselectedItemColor: Colors.grey,
          onTap: (i) => setState(() => _tab = i),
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
                color: _missingPerm
                    ? Colors.amberAccent
                    : (_meshReady ? Colors.lightGreenAccent : null),
              ),
              label: 'Mesh',
            ),
          ],
        ),
      ),
    );
  }
}
