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
  static const _kAdminHash = 'elnaseh_v9_admin_pin_hash';

  final _scaffoldKey = GlobalKey<ScaffoldState>();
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
  String _userName = 'محمد27';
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
                  sender = '${data['senderName'] ?? 'قريب'}'.trim();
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
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => StatefulBuilder(
        builder: (context, setModal) => Directionality(
          textDirection: TextDirection.rtl,
          child: Padding(
            padding: EdgeInsets.fromLTRB(
              16,
              20,
              16,
              MediaQuery.of(ctx).viewInsets.bottom + 20,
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
                  decoration: const InputDecoration(labelText: 'الاسم الظاهر'),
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
                      _toast('تم حفظ بياناتك');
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
              ],
            ),
          ),
        ),
      ),
    );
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
            icon: Icons.radar,
            color: _cyan,
            onTap: () => Navigator.push(
              context,
              MaterialPageRoute(builder: (_) => const RadarScreen()),
            ),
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
            final docs = (snap.data?.docs ?? const []).where((d) {
              if (_selectedTag == 'الكل') return true;
              final m = d.data() as Map<String, dynamic>? ?? const {};
              return '${m['tag'] ?? ''}' == _selectedTag;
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
                          child: Row(
                            children: [
                              GestureDetector(
                                onTap: _openFamilyPulseSheet,
                                child: Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 18,
                                    vertical: 12,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _card,
                                    borderRadius: BorderRadius.circular(26),
                                    border: Border.all(
                                      color: _cyan,
                                      width: 1.5,
                                    ),
                                  ),
                                  child: const Row(
                                    children: [
                                      Text(
                                        'نبض العائلة',
                                        style: TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.bold,
                                          fontFamily: 'Cairo',
                                        ),
                                      ),
                                      SizedBox(width: 8),
                                      Icon(Icons.hub, color: _cyan, size: 18),
                                    ],
                                  ),
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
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
                                          title,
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
                                        decoration: const BoxDecoration(
                                          color: _cyan,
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
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color: _card.withValues(alpha: 0.94),
                  borderRadius: BorderRadius.circular(22),
                  border: Border.all(color: Colors.white12),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      _userName,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                        fontFamily: 'Cairo',
                      ),
                    ),
                    const SizedBox(width: 6),
                    CircleAvatar(
                      radius: 11,
                      backgroundColor: _bg,
                      backgroundImage:
                          _avatar != null ? MemoryImage(_avatar!) : null,
                      child: _avatar == null
                          ? const Icon(Icons.person, size: 13, color: _cyan)
                          : null,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                decoration: BoxDecoration(
                  color: _blue,
                  borderRadius: BorderRadius.circular(18),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<String>(
                    value: _selectedTag,
                    dropdownColor: _card,
                    icon: const Icon(Icons.expand_more, color: Colors.white),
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
                            child: Text(t),
                          ),
                        )
                        .toList(),
                    onChanged: (v) {
                      if (v != null) setState(() => _selectedTag = v);
                    },
                  ),
                ),
              ),
            ],
          ),
        ),
        if (_radioActive)
          Positioned(
            top: 96,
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
            top: _radioActive ? 140 : 96,
            right: 12,
            left: 12,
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
            child: Icon(Icons.favorite, color: Colors.redAccent, size: 84),
          ),
      ],
    );
  }

  Widget _chatBody() {
    if (_contacts.isEmpty) {
      return Center(
        child: ElevatedButton(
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
            'إضافة أقارب',
            style: TextStyle(color: Colors.white, fontFamily: 'Cairo'),
          ),
        ),
      );
    }
    return ListView.builder(
      padding: const EdgeInsets.all(12),
      itemCount: _contacts.length,
      itemBuilder: (_, i) {
        final f = _contacts[i];
        return Card(
          color: _card,
          child: ListTile(
            leading: const Icon(Icons.person, color: _cyan),
            title: Text(
              f.displayName,
              style: const TextStyle(color: Colors.white, fontFamily: 'Cairo'),
            ),
            subtitle: const Text(
              'متاح للمراسلة المباشرة',
              style: TextStyle(color: Colors.white54, fontSize: 12),
            ),
            onTap: () => _openFriendChat(f),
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
              'الشبكة القريبة',
              style: TextStyle(color: Colors.white, fontFamily: 'Cairo'),
            ),
            subtitle: Text(
              _meshReady
                  ? 'جاهزة للربط القريب (${_contacts.length} قريب)'
                  : 'تحتاج تفعيل صلاحيات القرب',
              style: const TextStyle(color: Colors.white70),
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
                if (_isAdmin)
                  ListTile(
                    leading: const Icon(Icons.add_circle, color: _cyan),
                    title: const Text(
                      'إضافة تنبيه',
                      style: TextStyle(color: Colors.white, fontFamily: 'Cairo'),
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
