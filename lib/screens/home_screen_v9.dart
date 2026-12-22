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

class HomeScreenV11 extends StatefulWidget {
  const HomeScreenV11({super.key});

  @override
  State<HomeScreenV11> createState() => _HomeScreenV11State();
}

class _HomeScreenV11State extends State<HomeScreenV11> {
  static const _bg = Color(0xFF121212);
  static const _surface = Color(0xFF181818);
  static const _card = Color(0xFF1E1E1E);
  static const _blue = Color(0xFF1E88E5);
  static const _cyan = Color(0xFF00E5FF);
  static const _red = Color(0xFFD32F2F);

  static const _sosAsset = 'war-alarm-sound-long.mp3';
  static const _kUserName = 'elnaseh_v11_user_name';
  static const _kAvatar = 'elnaseh_v11_avatar_b64';
  static const _kLiked = 'elnaseh_v11_liked_posts';
  static const _kAdminHash = 'admin_pin_hash';

  // رمز الأدمن الافتراضي عند أول إعداد (يمكن تغييره لاحقاً).
  // ⚠️ غيّره أو اجلبه من Remote Config في الإنتاج.
  static const _defaultAdminPin = '0000';

  final _firestore = FirebaseFirestore.instance;
  final _auth = FirebaseAuth.instance;
  final _sosPlayer = AudioPlayer();
  final _radioPlayer = AudioPlayer();
  final _picker = ImagePicker();
  final _storage = const FlutterSecureStorage();

  Timer? _flashTimer;
  Timer? _vibTimer;
  Timer? _sosClock;
  StreamSubscription<User?>? _authSub;
  DateTime? _sosStart;

  int _tab = 0;
  int _sosSec = 0;
  bool _sosActive = false;
  bool _torchOn = false;
  bool _isAdmin = false;
  bool _radioActive = false;
  int _radioIndex = 0;

  String _tag = 'الكل';
  String _userName = 'مستخدم الناصح';
  String _authUid = '';
  Uint8List? _avatar;
  List<String> _liked = [];

  final _radioNames = const [
    'إذاعة القرآن الكريم - السعودية',
    'موزاييك FM - تونس',
    'الإذاعة الوطنية - تونس',
  ];
  final _radioUrls = const [
    'https://stream.radiojar.com/8s5u5t6tvzuvv',
    'https://radio.mosaiquefm.net/mosalive',
    'https://rtstream.radionationale.tn/live',
  ];
  final _tags = const ['الكل', 'عاجل', 'ميداني', 'إرشاد'];

  @override
  void initState() {
    super.initState();
    _initSession();
    _authSub = _auth.authStateChanges().listen((u) {
      if (!mounted) return;
      setState(() => _authUid = u?.uid ?? '');
    });
  }

  Future<void> _initSession() async {
    // 1) تسجيل الدخول المجهول (مرة واحدة)
    try {
      if (_auth.currentUser == null) {
        final cred = await _auth
            .signInAnonymously()
            .timeout(const Duration(seconds: 8));
        if (mounted && cred.user != null) {
          setState(() => _authUid = cred.user!.uid);
        }
      }
    } catch (_) {}

    // 2) تحميل الملف الشخصي والإعجابات
    try {
      final prefs = await SharedPreferences.getInstance();
      final name = (prefs.getString(_kUserName) ?? '').trim();
      final b64 = (prefs.getString(_kAvatar) ?? '').trim();
      Uint8List? av;
      if (b64.isNotEmpty) {
        try {
          av = base64Decode(b64.contains(',') ? b64.split(',').last : b64);
        } catch (_) {
          av = null; // صورة تالفة — تجاهل
        }
      }
      if (!mounted) return;
      setState(() {
        if (name.isNotEmpty) _userName = name;
        _avatar = av;
        _liked = prefs.getStringList(_kLiked) ?? [];
      });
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

  Future<void> _toggleSos() async {
    if (!_sosActive) {
      await _stopRadio();

      try {
        await _sosPlayer.setReleaseMode(ReleaseMode.loop);
        await _sosPlayer.setVolume(1.0);
        await _sosPlayer.play(AssetSource(_sosAsset));
      } catch (_) {
        _toast('تعذر تشغيل صوت الإنذار', bg: _red);
      }

      _sosStart = DateTime.now();
      if (mounted) setState(() => _sosActive = true);

      _sosClock?.cancel();
      _sosClock = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!_sosActive || _sosStart == null || !mounted) return;
        setState(() => _sosSec = DateTime.now().difference(_sosStart!).inSeconds);
      });

      Vibration.vibrate(duration: 800);
      _vibTimer?.cancel();
      _vibTimer = Timer.periodic(const Duration(milliseconds: 1050), (_) {
        if (_sosActive) Vibration.vibrate(duration: 800);
      });

      _flashTimer?.cancel();
      _flashTimer = Timer.periodic(const Duration(milliseconds: 380), (_) async {
        if (!_sosActive) return;
        try {
          if (_torchOn) {
            await TorchLight.disableTorch();
            _torchOn = false;
          } else {
            await TorchLight.enableTorch();
            _torchOn = true;
          }
        } catch (_) {}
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

  Future<void> _stopRadio() async {
    try {
      await _radioPlayer.stop();
    } catch (_) {}
    if (mounted && _radioActive) setState(() => _radioActive = false);
  }

  Future<void> _toggleRadio() async {
    if (_radioActive) {
      await _stopRadio();
      return;
    }
    if (_sosActive) await _toggleSos();

    try {
      await _radioPlayer.stop();
      await _radioPlayer.play(UrlSource(_radioUrls[_radioIndex]));
      if (mounted) setState(() => _radioActive = true);
    } catch (_) {
      if (mounted) setState(() => _radioActive = false);
      _toast('تعذر تشغيل القناة المختارة', bg: _red);
    }
  }

  Future<void> _openAdminPin() async {
    final ctrl = TextEditingController();
    await showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _card,
          title: const Text(
            'وضع الإدارة',
            style: TextStyle(color: _cyan, fontFamily: 'Cairo'),
          ),
          content: TextField(
            controller: ctrl,
            obscureText: true,
            keyboardType: TextInputType.number,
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
                bool ok;

                if (saved == null) {
                  // أول إعداد: قارن بالرمز الافتراضي (أو من Remote Config)
                  final defaultHash = sha256
                      .convert(utf8.encode(_defaultAdminPin))
                      .toString();
                  ok = hash == defaultHash;
                  if (ok) {
                    await _storage.write(key: _kAdminHash, value: hash);
                  }
                } else {
                  ok = saved == hash;
                }

                if (mounted && ok) setState(() => _isAdmin = true);
                if (ctx.mounted) Navigator.pop(ctx);
                _toast(ok ? 'تم تفعيل الإدارة' : 'رمز غير صحيح',
                    bg: ok ? _card : _red);
              },
              child: const Text('دخول', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
  }

  Future<void> _editProfile() async {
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
                    try {
                      final f = await _picker.pickImage(
                        source: ImageSource.gallery,
                        imageQuality: 70,
                        maxWidth: 512,
                      );
                      if (f == null) return;
                      final bytes = await File(f.path).readAsBytes();
                      setModal(() => tempAvatar = bytes);
                    } catch (_) {
                      _toast('تعذر اختيار الصورة', bg: _red);
                    }
                  },
                  child: CircleAvatar(
                    radius: 36,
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
                  decoration: const InputDecoration(labelText: 'الاسم'),
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(backgroundColor: _blue),
                    onPressed: () async {
                      final name = ctrl.text.trim();
                      if (name.isEmpty) return;
                      final prefs = await SharedPreferences.getInstance();
                      await prefs.setString(_kUserName, name);
                      if (tempAvatar != null) {
                        await prefs.setString(
                            _kAvatar, base64Encode(tempAvatar!));
                      }
                      if (mounted) {
                        setState(() {
                          _userName = name;
                          _avatar = tempAvatar;
                        });
                      }
                      if (ctx.mounted) Navigator.pop(ctx);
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

  /// تبديل الإعجاب: يضيف أو يزيل، ويحدّث العدد في Firestore.
  Future<void> _toggleLike(String id) async {
    if (id.isEmpty) return;

    final wasLiked = _liked.contains(id);
    final next = wasLiked
        ? (_liked.where((e) => e != id).toList())
        : ([..._liked, id]);

    setState(() => _liked = next);

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kLiked, next);

      await _firestore
          .collection('announcements')
          .doc(id)
          .set({'likes': FieldValue.increment(wasLiked ? -1 : 1)},
              SetOptions(merge: true));
    } catch (_) {
      // تراجع محلي عند الفشل
      if (!mounted) return;
      setState(() => _liked = wasLiked
          ? [..._liked, id]
          : _liked.where((e) => e != id).toList());
      _toast('فشل تحديث الإعجاب', bg: _red);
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
          // إذا كنت على Flutter < 3.27 استبدلها بـ:
          // border: Border.all(color: color.withOpacity(0.7)),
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

  Future<void> _sharePost(String text) async {
    try {
      final box = context.findRenderObject() as RenderBox?;
      await SharePlus.instance.share(
        ShareParams(
          text: text,
          sharePositionOrigin:
              box != null ? box.localToGlobal(Offset.zero) & box.size : null,
        ),
      );
    } catch (_) {
      // fallback على الإصدارات القديمة من share_plus
      // ignore: deprecated_member_use
      await Share.share(text);
    }
  }

  Widget _feedTab() {
    return Column(
      children: [
        SizedBox(
          height: 46,
          child: ListView.separated(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            itemCount: _tags.length,
            separatorBuilder: (_, __) => const SizedBox(width: 8),
            itemBuilder: (_, i) {
              final t = _tags[i];
              final active = t == _tag;
              return ChoiceChip(
                label: Text(
                  t,
                  style:
                      const TextStyle(color: Colors.white, fontFamily: 'Cairo'),
                ),
                selected: active,
                selectedColor: _blue,
                backgroundColor: _card,
                onSelected: (_) => setState(() => _tag = t),
              );
            },
          ),
        ),
        if (_radioActive)
          Container(
            margin: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            decoration: BoxDecoration(
              color: _card,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(color: _blue),
            ),
            child: Row(
              children: [
                const Icon(Icons.radio, color: _cyan, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    _radioNames[_radioIndex],
                    style: const TextStyle(color: Colors.white, fontSize: 12),
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.stop_circle, color: Colors.redAccent),
                  onPressed: _stopRadio,
                ),
              ],
            ),
          ),
        Expanded(
          child: StreamBuilder<QuerySnapshot>(
            stream: _firestore
                .collection('announcements')
                .orderBy('created_at', descending: true)
                .limit(20)
                .snapshots(),
            builder: (context, snap) {
              if (snap.hasError) {
                return Center(
                  child: Text(
                    'تعذر تحميل المنشورات',
                    style: const TextStyle(
                        color: Colors.white70, fontFamily: 'Cairo'),
                  ),
                );
              }
              if (snap.connectionState == ConnectionState.waiting) {
                return const Center(
                  child: CircularProgressIndicator(color: _cyan),
                );
              }
              final docs = (snap.data?.docs ?? []).where((d) {
                if (_tag == 'الكل') return true;
                final m = d.data() as Map<String, dynamic>? ?? const {};
                return '${m['tag'] ?? ''}' == _tag;
              }).toList();

              if (docs.isEmpty) {
                return const Center(
                  child: Text(
                    'لا توجد منشورات حالياً',
                    style: TextStyle(color: Colors.white70, fontFamily: 'Cairo'),
                  ),
                );
              }

              return ListView.builder(
                padding: const EdgeInsets.all(12),
                itemCount: docs.length,
                itemBuilder: (_, i) {
                  final d = docs[i];
                  final m = d.data() as Map<String, dynamic>? ?? const {};
                  final title = '${m['title'] ?? ''}'.trim();
                  final body = '${m['content'] ?? ''}'.trim();
                  final likes = m['likes'] is int
                      ? m['likes'] as int
                      : int.tryParse('${m['likes'] ?? 0}') ?? 0;
                  final isLiked = _liked.contains(d.id);

                  return Card(
                    color: _card,
                    margin: const EdgeInsets.only(bottom: 12),
                    child: Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          if (title.isNotEmpty)
                            Text(
                              title,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 15,
                                fontFamily: 'Cairo',
                              ),
                            ),
                          if (body.isNotEmpty) ...[
                            const SizedBox(height: 6),
                            Text(
                              body,
                              style: const TextStyle(
                                color: Colors.white70,
                                fontFamily: 'Cairo',
                              ),
                            ),
                          ],
                          const SizedBox(height: 10),
                          Row(
                            children: [
                              IconButton(
                                icon: Icon(
                                  isLiked
                                      ? Icons.favorite
                                      : Icons.favorite_border,
                                  color: isLiked ? Colors.redAccent : _cyan,
                                ),
                                onPressed: () => _toggleLike(d.id),
                              ),
                              Text(
                                '$likes',
                                style: const TextStyle(color: Colors.white),
                              ),
                              const Spacer(),
                              IconButton(
                                icon: const Icon(Icons.share, color: _cyan),
                                onPressed: () =>
                                    _sharePost('$title\n$body'.trim()),
                              ),
                              if (_isAdmin)
                                IconButton(
                                  icon: const Icon(
                                    Icons.delete_outline,
                                    color: Colors.redAccent,
                                  ),
                                  onPressed: () async {
                                    final ok = await showDialog<bool>(
                                      context: context,
                                      builder: (c) => Directionality(
                                        textDirection: TextDirection.rtl,
                                        child: AlertDialog(
                                          backgroundColor: _card,
                                          title: const Text('تأكيد الحذف',
                                              style: TextStyle(
                                                  color: _cyan,
                                                  fontFamily: 'Cairo')),
                                          content: const Text(
                                              'هل تريد حذف هذا المنشور؟',
                                              style: TextStyle(
                                                  color: Colors.white70,
                                                  fontFamily: 'Cairo')),
                                          actions: [
                                            TextButton(
                                              onPressed: () =>
                                                  Navigator.pop(c, false),
                                              child: const Text('إلغاء'),
                                            ),
                                            ElevatedButton(
                                              style: ElevatedButton.styleFrom(
                                                  backgroundColor: _red),
                                              onPressed: () =>
                                                  Navigator.pop(c, true),
                                              child: const Text('حذف',
                                                  style: TextStyle(
                                                      color: Colors.white)),
                                            ),
                                          ],
                                        ),
                                      ),
                                    );
                                    if (ok == true) {
                                      try {
                                        await d.reference.delete();
                                      } catch (_) {
                                        _toast('فشل الحذف', bg: _red);
                                      }
                                    }
                                  },
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  );
                },
              );
            },
          ),
        ),
      ],
    );
  }

  @override
  void dispose() {
    _flashTimer?.cancel();
    _vibTimer?.cancel();
    _sosClock?.cancel();
    _authSub?.cancel();
    _sosPlayer.dispose();
    _radioPlayer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bg,
        appBar: AppBar(
          backgroundColor: _surface,
          title: GestureDetector(
            onLongPress: _openAdminPin,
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
                    label: 'الأذونات',
                    icon: Icons.shield_rounded,
                    color: _cyan,
                    onTap: () async {
                      await [
                        Permission.locationWhenInUse,
                        Permission.bluetoothScan,
                        Permission.bluetoothConnect,
                      ].request();
                      _toast('تم فحص الأذونات');
                    },
                  ),
                ],
              ),
            ),
          ),
          actions: [
            IconButton(
              onPressed: _editProfile,
              icon: _avatar != null
                  ? CircleAvatar(
                      radius: 15, backgroundImage: MemoryImage(_avatar!))
                  : const Icon(Icons.account_circle, color: _cyan),
            ),
          ],
        ),
        body: _tab == 0
            ? _feedTab()
            : Center(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Text(
                    _tab == 1
                        ? 'الدردشة — UID: ${_authUid.isEmpty ? 'غير متصل' : _authUid}'
                        : 'الأجهزة — الحساب: $_userName',
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                        color: Colors.white70,
                        fontFamily: 'Cairo',
                        fontSize: 14),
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
            BottomNavigationBarItem(icon: Icon(Icons.campaign), label: 'المنشورات'),
            BottomNavigationBarItem(icon: Icon(Icons.chat), label: 'الدردشة'),
            BottomNavigationBarItem(icon: Icon(Icons.devices), label: 'الأجهزة'),
          ],
        ),
      ),
    );
  }
}
