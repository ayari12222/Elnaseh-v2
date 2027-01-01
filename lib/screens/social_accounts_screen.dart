import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show Random;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:cryptography/cryptography.dart';
import 'package:elnaseh_app/peer_chat_screen.dart';
import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:uuid/uuid.dart';

import '../services/freind_sync.dart';
import '../services/friend_crypto_service.dart';
import '../mesh/mesh_service.dart';

/// اجعلها true فقط أثناء التجريب على هاتفك، ثم أعدها إلى false قبل النشر.
const bool kAllowTestAccountSwitch = true;

class SocialAccountsScreen extends StatefulWidget {
  final String? initialAccountId;
  final String? initialAccountName;
  final void Function(String peerName, String peerId)? onOpenPeerPosts;

  const SocialAccountsScreen({
    super.key,
    this.initialAccountId,
    this.initialAccountName,
    this.onOpenPeerPosts,
  });

  @override
  State<SocialAccountsScreen> createState() => _SocialAccountsScreenState();
}

class _SocialAccountsScreenState extends State<SocialAccountsScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  static const Color _bgDark = Color(0xFF0F1115);
  static const Color _surfaceDark = Color(0xFF161920);
  static const Color _cardDark = Color(0xFF1D212B);
  static const Color _accentBlue = Color(0xFF1E88E5);
  static const Color _accentCyan = Color(0xFF00E5FF);
  static const Color _accentRed = Color(0xFFFE2C55);
  static const Color _accentGreen = Color(0xFF2ECC71);
  static const Color _accentAmber = Color(0xFFFFB300);
  static const int _maxDdmFriends = 10;
  static const Duration _requestMaxAge = Duration(days: 30);
  static const String _offlineQueueKey = 'elnaseh_offline_queue_v1';
  static const String _knownAccountsCacheKey = 'elnaseh_known_accounts_v1';
  static const String _testAccountsKey = 'elnaseh_test_accounts_v1';
  static const String _accountLockedKey = 'elnaseh_account_locked';

  static const String _friendsEncryptedFile = 'elnaseh_friends.enc';
  static const String _fileKeyStorageKey = 'elnaseh_friends_file_key_v1';
  static const Duration _persistDebounceDuration = Duration(milliseconds: 500);
  static const Duration _keyRotationNoticeCooldown = Duration(minutes: 5);
  static const Duration _internetCacheTtl = Duration(seconds: 30);

  static final RegExp _diacriticsRegex = RegExp(
    r'[\u064B-\u065F\u0670\u06D6-\u06ED]',
  );

  final Map<String, Future<void>> _locks = {};
  static const _uuid = Uuid();

  Future<T> _runLocked<T>(String key, Future<T> Function() action) async {
    final existing = _locks[key];
    if (existing != null) {
      try {
        await existing;
      } catch (_) {}
    }
    final completer = Completer<void>();
    _locks[key] = completer.future;
    try {
      return await action();
    } finally {
      completer.complete();
      _locks.remove(key);
    }
  }

  late final TabController _tabController;
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _quickAddCtrl = TextEditingController();

  String _accountId = '';
  String _accountName = '';
  String _persistedAccountId = '';

  String _searchQuery = '';
  String _addQuery = '';
  String? _lookupBanner;
  bool _lookupBannerError = false;
  bool _loading = true;
  bool _lookupBusy = false;
  bool _radarSettingsExpanded = false;
  bool _flushingQueue = false;
  bool _accountLocked = true;
  int _pendingQueueCount = 0;
  DateTime? _lastRequestActionAt;
  Timer? _bannerTimer;
  Timer? _searchDebounce;

  Timer? _persistDebounce;
  bool _persistCloudPending = false;

  DateTime? _lastInternetCheckAt;
  bool _lastInternetCheckResult = false;

  final Map<String, DateTime> _keyRotationNotifiedAt = {};
  final Map<String, void Function(String, Map<String, dynamic>)>
      _meshCallbacksByThread = {};

  final List<Map<String, dynamic>> _friends = [];
  final List<Map<String, dynamic>> _friendRequests = [];
  final List<Map<String, dynamic>> _blocked = [];
  final Map<String, List<Map<String, dynamic>>> _messagesByPeer = {};
  final List<Map<String, dynamic>> _offlineQueue = [];
  final Map<String, Map<String, dynamic>> _knownAccountsCache = {};
  final List<Map<String, dynamic>> _searchSuggestions = [];
  final List<Map<String, dynamic>> _testAccounts = [];
  String _visibilityMode = 'all';

  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _requestsSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _incomingReqSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _acceptsSub;
  StreamSubscription<MeshMessage>? _meshChatSub;

  List<Map<String, dynamic>> get _incomingRequests =>
      _friendRequests.where((r) => r['outgoing'] != true).toList();

  List<Map<String, dynamic>> get _outgoingRequests =>
      _friendRequests.where((r) => r['outgoing'] == true).toList();

  bool get _canSwitchAccount => kAllowTestAccountSwitch || !_accountLocked;

  bool _isSelfAccount(String name, String id) {
    final upperId = id.trim().toUpperCase();
    final myId = _accountId.trim().toUpperCase();
    if (upperId.isNotEmpty && myId.isNotEmpty && upperId == myId) return true;
    final normName = _normKey(name);
    final myNorm = _normKey(_accountName);
    return normName.isNotEmpty && myNorm.isNotEmpty && normName == myNorm;
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tabController = TabController(length: 5, vsync: this);
    final initId = widget.initialAccountId;
    final initName = widget.initialAccountName;
    if (initId != null && initId.trim().isNotEmpty) {
      _accountId = initId.trim().toUpperCase();
    }
    if (initName != null && initName.trim().isNotEmpty) {
      _accountName = initName.trim();
    }
    unawaited(_bindCryptoScope());
    _startMeshChatListener();
    unawaited(_loadData());
  }

  Future<void> _bindCryptoScope() async {
    try {
      final targetId = _accountId.trim().toUpperCase();
      if (targetId.isNotEmpty) {
        await FriendCryptoService.instance.bindAccountScope(targetId);
      } else {
        await FriendCryptoService.instance.ensureInitialized();
      }
    } catch (e) {
      debugPrint('[SocialAccounts] _bindCryptoScope error: $e');
      try {
        await FriendCryptoService.instance.ensureInitialized();
      } catch (_) {}
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(FriendCryptoService.instance.ensureInitialized());
      unawaited(_syncOfflineQueue(silent: true));
      unawaited(_refreshPeerRadarStatuses());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _bannerTimer?.cancel();
    _searchDebounce?.cancel();
    _persistDebounce?.cancel();
    unawaited(_requestsSub?.cancel());
    unawaited(_incomingReqSub?.cancel());
    unawaited(_acceptsSub?.cancel());
    unawaited(_meshChatSub?.cancel());
    _tabController.dispose();
    _searchCtrl.dispose();
    _quickAddCtrl.dispose();
    super.dispose();
  }

  void _schedulePersist({bool syncCloud = false}) {
    _persistCloudPending = _persistCloudPending || syncCloud;
    _persistDebounce?.cancel();
    final capturedAccountId = _accountId;
    _persistDebounce = Timer(_persistDebounceDuration, () {
      if (_accountId != capturedAccountId) {
        debugPrint(
            '[Persist] skipping stale persist: captured=$capturedAccountId current=$_accountId');
        return;
      }
      final cloud = _persistCloudPending;
      _persistCloudPending = false;
      unawaited(_persistAndSync(syncCloud: cloud));
    });
  }

  Future<bool> _hasInternetReachability({bool forceRefresh = false}) async {
    final now = DateTime.now();
    if (!forceRefresh &&
        _lastInternetCheckAt != null &&
        now.difference(_lastInternetCheckAt!) < _internetCacheTtl) {
      return _lastInternetCheckResult;
    }
    try {
      final res = await InternetAddress.lookup('firestore.googleapis.com')
          .timeout(const Duration(seconds: 3));
      final ok = res.isNotEmpty && res.first.rawAddress.isNotEmpty;
      _lastInternetCheckAt = now;
      _lastInternetCheckResult = ok;
      return ok;
    } catch (_) {
      _lastInternetCheckAt = now;
      _lastInternetCheckResult = false;
      return false;
    }
  }

  String _extractPhotoUrl(Map<String, dynamic> d) {
    for (final k in const [
      'photoUrl',
      'avatarUrl',
      'imageUrl',
      'photo',
      'avatarBase64',
      'avatar_base64',
      'avatar',
    ]) {
      final v = (d[k] ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  ImageProvider? _resolveAvatarProvider(String raw) {
    final s = raw.trim();
    if (s.isEmpty) return null;

    if (s.startsWith('http://') || s.startsWith('https://')) {
      return NetworkImage(s);
    }

    try {
      final clean = s.contains(',') ? s.split(',').last.trim() : s;
      final normalized = clean.replaceAll(RegExp(r'\s+'), '');
      if (normalized.length < 32) return null;
      final bytes = base64Decode(normalized);
      if (bytes.isEmpty) return null;
      return MemoryImage(bytes);
    } catch (_) {
      return null;
    }
  }

  String _scopedKey(String baseKey) {
    final id = _persistedAccountId.trim().toUpperCase();
    return id.isEmpty ? baseKey : '${baseKey}_$id';
  }

  /// 🔧 FIX: مفتاح مستند الحساب — يستخدم ID (فريد) بدلاً من الاسم
  String _profileDocKey(String? accountId) {
    final cleanId = (accountId ?? _accountId).trim().toUpperCase();
    if (cleanId.isEmpty) return '';
    return _normKey(cleanId); // "ns-1111"
  }

  /// 🔧 FIX: مفتاح بحث آمن — ID أولاً، ثم الاسم (fallback)
  String _accountDocKey(String name, String id) {
    final cleanId = id.trim().toUpperCase();
    if (cleanId.isNotEmpty) return _normKey(cleanId);
    return _normKey(name);
  }

  Future<void> _wipeScopedAccountData(String accountId) async {
    final upper = accountId.trim().toUpperCase();
    if (upper.isEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final keys = [
      'radarVisibilityMode_$upper',
      'elnaseh_friends_list_v1_$upper',
      'elnaseh_radar_open_friends_v1_$upper',
      'allowedRadarFriendIds_$upper',
      'elnaseh_blocked_users_v2_$upper',
      'elnaseh_friend_requests_v1_$upper',
      'elnaseh_peer_messages_v1_$upper',
      '${_knownAccountsCacheKey}_$upper',
      '${_offlineQueueKey}_$upper',
    ];
    for (final k in keys) {
      await prefs.remove(k);
    }
    try {
      const storage = FlutterSecureStorage();
      await storage.delete(key: '${_fileKeyStorageKey}_$upper');
    } catch (_) {}
    try {
      final dir = await getApplicationDocumentsDirectory();
      final encFile = File('${dir.path}/${_friendsEncryptedFile}_$upper');
      if (await encFile.exists()) {
        await encFile.delete();
      }
    } catch (_) {}
  }

  Future<void> _saveTestAccountToList(String id, String name) async {
    return _runLocked('test_accounts', () async {
      final cleanId = id.trim().toUpperCase();
      final cleanName = name.trim().isNotEmpty ? name.trim() : cleanId;
      if (cleanId.isEmpty) return;

      _testAccounts
          .removeWhere((e) => (e['id'] ?? '').toUpperCase() == cleanId);
      _testAccounts.insert(0, {'id': cleanId, 'name': cleanName});

      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_testAccountsKey, jsonEncode(_testAccounts));
      } catch (_) {}
    });
  }

  Future<void> _switchTestAccount({
    required String newId,
    required String newName,
  }) async {
    if (!_canSwitchAccount) {
      _setLookupNotice('وضع تبديل الحسابات مقفل (حساب واحد لكل شخص)',
          isError: true);
      return;
    }

    final cleanId = newId.trim().toUpperCase();
    final cleanName = newName.trim().isNotEmpty ? newName.trim() : cleanId;
    if (cleanId.isEmpty) return;

    _persistDebounce?.cancel();
    _persistDebounce = null;
    _persistCloudPending = false;

    if (_offlineQueue.isNotEmpty) {
      final online = await _hasInternetReachability();
      if (online) {
        await _syncOfflineQueue(silent: true);
      } else {
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(
            _scopedKey(_offlineQueueKey),
            jsonEncode(_offlineQueue),
          );
        } catch (_) {}
      }
    }

    await _runLocked('persist', () async {
      await _persistAndSync(syncCloud: false);
    });

    await _requestsSub?.cancel();
    await _incomingReqSub?.cancel();
    await _acceptsSub?.cancel();
    _requestsSub = null;
    _incomingReqSub = null;
    _acceptsSub = null;

    await _meshChatSub?.cancel();
    _meshChatSub = null;

    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('elnaseh_user_id_v1', cleanId);
    await prefs.setString('elnaseh_user_name_v1', cleanName);
    await _saveTestAccountToList(cleanId, cleanName);

    if (!mounted) return;
    setState(() {
      _accountId = cleanId;
      _persistedAccountId = cleanId;
      _accountName = cleanName;
      _loading = true;
      _visibilityMode = 'all';
      _friends.clear();
      _friendRequests.clear();
      _blocked.clear();
      _messagesByPeer.clear();
      _searchSuggestions.clear();
      _searchQuery = '';
      _addQuery = '';
    });
    _searchCtrl.clear();
    _quickAddCtrl.clear();

    try {
      await FriendCryptoService.instance.bindAccountScope(cleanId);
    } catch (e) {
      debugPrint('[SocialAccounts] bindAccountScope on switch failed: $e');
    }

    _startMeshChatListener();

    await _loadData(fromAccountSwitch: true);
    _setLookupNotice('تم التبديل (وضع التجريب) إلى $cleanName ($cleanId)');
  }

  Future<void> _openTestAccountSwitcherDialog() async {
    if (!_canSwitchAccount || !mounted) return;
    final idCtrl = TextEditingController();
    final nameCtrl = TextEditingController();
    String? errorText;

    await showDialog<void>(
      context: context,
      barrierDismissible: true,
      builder: (ctx) => StatefulBuilder(
        builder: (dialogCtx, setDialogState) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            backgroundColor: _cardDark,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: BorderSide(color: _accentAmber.withOpacity(0.45)),
            ),
            title: const Row(
              children: [
                Icon(Icons.science_outlined, color: _accentAmber, size: 20),
                SizedBox(width: 8),
                Text(
                  'مبدّل حسابات التجريب',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 15.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ],
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (_testAccounts.isNotEmpty) ...[
                    const Text(
                      'الحسابات المحفوظة:',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                    const SizedBox(height: 6),
                    ..._testAccounts.map((acc) {
                      final aid = (acc['id'] ?? '').toString().toUpperCase();
                      final aname = (acc['name'] ?? aid).toString();
                      final isCurrent = aid == _accountId.toUpperCase();
                      return ListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          isCurrent
                              ? Icons.radio_button_checked
                              : Icons.account_circle_outlined,
                          color: isCurrent ? _accentGreen : _accentCyan,
                          size: 20,
                        ),
                        title: Text(
                          aname,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        subtitle: Text(
                          aid,
                          style: const TextStyle(
                            color: _accentCyan,
                            fontSize: 11,
                          ),
                        ),
                        onTap: () {
                          Navigator.of(dialogCtx).pop();
                          Future.microtask(() {
                            if (!mounted) return;
                            unawaited(
                              _switchTestAccount(newId: aid, newName: aname),
                            );
                          });
                        },
                      );
                    }),
                    const Divider(color: Colors.white12),
                  ],
                  const Text(
                    'إضافة / التبديل إلى حساب تجريبي:',
                    style: TextStyle(color: Colors.white70, fontSize: 12),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: nameCtrl,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'اسم الحساب (مثال: سمير)',
                      hintStyle: const TextStyle(color: Colors.white38),
                      filled: true,
                      fillColor: _surfaceDark,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: idCtrl,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    decoration: InputDecoration(
                      isDense: true,
                      hintText: 'المعرّف (مثال: NS-3904)',
                      hintStyle: const TextStyle(color: Colors.white38),
                      errorText: errorText,
                      filled: true,
                      fillColor: _surfaceDark,
                      border: OutlineInputBorder(
                        borderRadius: BorderRadius.circular(10),
                        borderSide: BorderSide.none,
                      ),
                    ),
                  ),
                  if (_accountId.trim().isNotEmpty) ...[
                    const SizedBox(height: 8),
                    TextButton.icon(
                      onPressed: () async {
                        final targetId = _accountId.trim().toUpperCase();
                        Navigator.of(dialogCtx).pop();

                        try {
                          await FriendCryptoService.instance
                              .bindAccountScope(targetId);
                        } catch (e) {
                          debugPrint(
                              '[SocialAccounts] bindAccountScope before reset failed: $e');
                        }

                        await _wipeScopedAccountData(targetId);

                        try {
                          await FriendCryptoService.instance.resetAll();
                        } catch (e) {
                          debugPrint('[SocialAccounts] resetAll failed: $e');
                        }

                        if (!mounted) return;
                        setState(() {
                          _friends.clear();
                          _friendRequests.clear();
                          _blocked.clear();
                          _messagesByPeer.clear();
                          _knownAccountsCache.clear();
                          _offlineQueue.clear();
                          _pendingQueueCount = 0;
                          _visibilityMode = 'all';
                        });
                        await _persistAndSync(syncCloud: false);
                        _setLookupNotice(
                          'تم تصفير بيانات الحساب $targetId بالكامل',
                        );
                      },
                      icon: const Icon(Icons.delete_sweep_outlined,
                          size: 16, color: _accentRed),
                      label: const Text(
                        'تصفير بيانات الحساب الحالي فقط',
                        style: TextStyle(color: _accentRed, fontSize: 12),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(dialogCtx).pop(),
                child: const Text(
                  'إغلاق',
                  style: TextStyle(color: Colors.white54),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _accentAmber),
                onPressed: () {
                  final newId = idCtrl.text.trim().toUpperCase();
                  final newName = nameCtrl.text.trim();
                  if (newId.isEmpty) {
                    setDialogState(() => errorText = 'أدخل المعرّف أولاً');
                    return;
                  }
                  Navigator.of(dialogCtx).pop();
                  Future.microtask(() {
                    if (!mounted) return;
                    unawaited(
                      _switchTestAccount(
                        newId: newId,
                        newName: newName.isNotEmpty ? newName : newId,
                      ),
                    );
                  });
                },
                child: const Text(
                  'تبديل',
                  style: TextStyle(
                    color: Colors.black,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    idCtrl.dispose();
    nameCtrl.dispose();
  }

  Future<void> _saveKnownAccountCache(Map<String, dynamic> account) async {
    final name = (account['name'] ?? '').toString().trim();
    final id = (account['id'] ?? '').toString().trim().toUpperCase();
    if (_isSelfAccount(name, id)) return;
    final key = id.isNotEmpty ? id : _normKey(name);
    if (key.isEmpty) return;
    final photo = (account['photoUrl'] ?? '').toString().trim();
    _knownAccountsCache[key] = {
      'id': id,
      'name': name.isNotEmpty ? name : id,
      'photoUrl': photo,
      'cachedAtMs': DateTime.now().millisecondsSinceEpoch,
    };
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          _scopedKey(_knownAccountsCacheKey), jsonEncode(_knownAccountsCache));
    } catch (_) {}
  }

  Future<void> _clearStaleAccountCache() async {
    _knownAccountsCache.clear();
    _searchSuggestions.clear();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_scopedKey(_knownAccountsCacheKey));
    } catch (_) {}
    if (mounted) {
      setState(() {});
      _setLookupNotice('تم مسح الكاش المحلي للحساب الحالي');
    }
  }

  Future<void> _enqueueOfflineOp(Map<String, dynamic> op) async {
    final opId = (op['opId'] ?? _uuid.v4()).toString();
    op['opId'] = opId;
    op['queuedAtMs'] = DateTime.now().millisecondsSinceEpoch;

    _offlineQueue.removeWhere((existing) =>
        (existing['dedupeKey'] ?? '') == (op['dedupeKey'] ?? opId));
    _offlineQueue.add(op);
    _pendingQueueCount = _offlineQueue.length;

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          _scopedKey(_offlineQueueKey), jsonEncode(_offlineQueue));
    } catch (e) {
      debugPrint('_enqueueOfflineOp error: $e');
    }
    if (mounted) setState(() {});
  }

  Future<void> _syncOfflineQueue({bool silent = false}) async {
    if (_offlineQueue.isEmpty) return;
    return _runLocked('offline_queue_flush', () async {
      if (_flushingQueue || _offlineQueue.isEmpty) return;
      final online = await _hasInternetReachability();
      if (!online) return;

      _flushingQueue = true;
      final remaining = <Map<String, dynamic>>[];
      int synced = 0;
      String? lastErr;

      try {
        final db = FirebaseFirestore.instance;
        final cryptoSvc = FriendCryptoService.instance;
        await cryptoSvc.ensureInitialized();

        for (final op in List<Map<String, dynamic>>.from(_offlineQueue)) {
          final type = (op['type'] ?? '').toString();
          bool ok = false;

          try {
            if (type == 'friend_request_send') {
              final targetKey = (op['targetDocKey'] ?? '').toString();
              final fromId = (op['fromId'] ?? '').toString();
              final fromName = (op['fromName'] ?? '').toString();
              if (targetKey.isNotEmpty && fromId.isNotEmpty) {
                final sig = await cryptoSvc.signHandshake(
                  fromId: fromId,
                  targetKey: targetKey,
                );
                await db
                    .collection('elnaseh_usernames')
                    .doc(targetKey)
                    .collection('friend_requests')
                    .doc(fromId)
                    .set({
                  'fromId': fromId,
                  'fromName': fromName,
                  'fromPubKeyX25519':
                      (op['fromPubKeyX25519'] ?? cryptoSvc.myX25519PublicKeyB64)
                          .toString(),
                  'fromPubKeyEd25519':
                      (op['fromPubKeyEd25519'] ?? cryptoSvc.myEd25519PublicKeyB64)
                          .toString(),
                  'handshakeSig': (op['handshakeSig'] ?? sig).toString(),
                  'createdAt': FieldValue.serverTimestamp(),
                }).timeout(const Duration(seconds: 5));
                ok = true;
              } else {
                ok = true;
              }
            } else if (type == 'friend_request_reject') {
              final outgoing = op['outgoing'] == true;
              if (outgoing) {
                final targetKey = (op['targetKey'] ?? '').toString();
                final fromId = (op['fromId'] ?? '').toString();
                if (targetKey.isNotEmpty && fromId.isNotEmpty) {
                  await db
                      .collection('elnaseh_usernames')
                      .doc(targetKey)
                      .collection('friend_requests')
                      .doc(fromId)
                      .delete()
                      .timeout(const Duration(seconds: 4));
                }
              } else {
                final myDocKey = (op['myDocKey'] ?? '').toString();
                final fromDocId = (op['fromDocId'] ?? '').toString();
                if (myDocKey.isNotEmpty && fromDocId.isNotEmpty) {
                  await db
                      .collection('elnaseh_usernames')
                      .doc(myDocKey)
                      .collection('friend_requests')
                      .doc(fromDocId)
                      .delete()
                      .timeout(const Duration(seconds: 4));
                }
              }
              ok = true;
            } else if (type == 'chat_message') {
              final threadId = (op['threadId'] ?? '').toString();
              final messageId = (op['messageId'] ?? '').toString();
              if (threadId.isNotEmpty && messageId.isNotEmpty) {
                final vVal = (op['v'] ?? 1);
                final payload = <String, dynamic>{
                  'v': vVal,
                  'fromId': op['fromId'] ?? '',
                  'fromName': op['fromName'] ?? '',
                  'timeLabel': op['timeLabel'] ?? '',
                  'timestampMs': op['timestampMs'] ?? 0,
                  'createdAt': FieldValue.serverTimestamp(),
                };
                if (vVal == 2 || vVal == 3) {
                  payload.addAll({
                    'threadId': threadId,
                    'messageId': messageId,
                    'ciphertext': op['ciphertext'] ?? '',
                    'nonce': op['nonce'] ?? '',
                    'mac': op['mac'] ?? '',
                    'sig': op['sig'] ?? '',
                    'senderEdPub': op['senderEdPub'] ?? '',
                    'senderX25519': op['senderX25519'] ?? '',
                  });
                  if (vVal == 3 && op['ratchetCount'] != null) {
                    payload['ratchetCount'] = op['ratchetCount'];
                  }
                } else {
                  payload['text'] = op['text'] ?? '';
                  if (op['senderX25519'] != null) {
                    payload['senderX25519'] = op['senderX25519'];
                  }
                  if (op['senderEd25519'] != null) {
                    payload['senderEd25519'] = op['senderEd25519'];
                  }
                }
                await db
                    .collection('elnaseh_chats')
                    .doc(threadId)
                    .collection('messages')
                    .doc(messageId)
                    .set(payload, SetOptions(merge: true))
                    .timeout(const Duration(seconds: 5));
                ok = true;
              } else {
                ok = true;
              }
            } else if (type == 'profile_sync') {
              final docKey = _profileDocKey(_accountId);
              if (docKey.isNotEmpty) {
                await _writeProfileDoc(docKey);
                ok = true;
              } else {
                ok = true;
              }
            } else {
              ok = true;
            }
          } catch (e) {
            ok = false;
            lastErr = e.toString();
          }

          if (ok) {
            synced++;
          } else {
            remaining.add(op);
          }
        }

        _offlineQueue
          ..clear()
          ..addAll(remaining);
        _pendingQueueCount = _offlineQueue.length;

        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
            _scopedKey(_offlineQueueKey), jsonEncode(_offlineQueue));

        if (!silent) {
          if (synced > 0) {
            _setLookupNotice('تمت مزامنة $synced عملية كانت بانتظار الاتصال');
          } else if (lastErr != null && _pendingQueueCount > 0) {
            _setLookupNotice('تعذرت المزامنة: $lastErr', isError: true);
          }
        }
        if (mounted) setState(() {});
      } finally {
        _flushingQueue = false;
      }
    });
  }

  Future<void> _writeProfileDoc(String docKey) async {
    final openNames = _friends
        .where((e) => e['radarOpen'] == true)
        .map((e) => (e['name'] ?? '').toString().trim())
        .where((e) => e.isNotEmpty)
        .toList();
    final allowedIds = _friends
        .where((e) => e['radarOpen'] == true)
        .map((e) => (e['id'] ?? '').toString().trim().toUpperCase())
        .where((e) => e.isNotEmpty)
        .toList();
    final sosIds = _friends
        .where((e) => e['sosEnabled'] == true)
        .map((e) => (e['id'] ?? '').toString().trim().toUpperCase())
        .where((e) => e.isNotEmpty)
        .toList();
    final ddmIds = _friends
        .where((e) => e['deadManSwitchEnabled'] == true)
        .map((e) => (e['id'] ?? '').toString().trim().toUpperCase())
        .where((e) => e.isNotEmpty)
        .take(_maxDdmFriends)
        .toList();

    await FirebaseFirestore.instance
        .collection('elnaseh_usernames')
        .doc(docKey)
        .set({
      'userId': _accountId,
      'displayName': _accountName,
      'normalizedName': _normKey(_accountName),
      'profileDocKey': docKey,
      'radarVisibilityMode': _visibilityMode,
      'allowedRadarFriendIds': allowedIds,
      'allowedRadarFriendNames': openNames.map((e) => _normKey(e)).toList(),
      'blockedUsers': _blocked
          .expand((b) => [
                if ((b['name'] ?? '').toString().isNotEmpty)
                  _normKey((b['name'] ?? '').toString()),
                if ((b['id'] ?? '').toString().isNotEmpty)
                  _normKey((b['id'] ?? '').toString()),
              ])
          .toList(),
      'sosFriendIds': sosIds,
      'ddmFriendIds': ddmIds,
      'updatedAt': FieldValue.serverTimestamp(),
    }, SetOptions(merge: true)).timeout(const Duration(seconds: 5));
  }

  /// 🔧 FIX: ترحيل المستند من الاسم (قديم) إلى ID (جديد)
  Future<void> _migrateProfileDocIfNeeded() async {
    try {
      final idKey = _profileDocKey(_accountId);
      final nameKey = _normKey(_accountName);
      if (idKey.isEmpty || nameKey.isEmpty || idKey == nameKey) return;

      final db = FirebaseFirestore.instance;
      final oldDoc = await db
          .collection('elnaseh_usernames')
          .doc(nameKey)
          .get()
          .timeout(const Duration(seconds: 5));
      if (!oldDoc.exists) return;

      final newDoc = await db
          .collection('elnaseh_usernames')
          .doc(idKey)
          .get()
          .timeout(const Duration(seconds: 5));

      if (newDoc.exists) {
        debugPrint('[Migration] new doc exists, deleting old: $nameKey');
        await db
            .collection('elnaseh_usernames')
            .doc(nameKey)
            .delete()
            .timeout(const Duration(seconds: 5));
        return;
      }

      final data = oldDoc.data()!;
      await db
          .collection('elnaseh_usernames')
          .doc(idKey)
          .set(data, SetOptions(merge: true))
          .timeout(const Duration(seconds: 5));

      await db
          .collection('elnaseh_usernames')
          .doc(nameKey)
          .delete()
          .timeout(const Duration(seconds: 5));

      debugPrint('[Migration] profile migrated: $nameKey → $idKey');
    } catch (e) {
      debugPrint('[Migration] error: $e');
    }
  }

  String _messageFingerprint(Map<String, dynamic> m) {
    final id = (m['id'] ?? '').toString().trim();
    if (id.isNotEmpty) return 'id:$id';
    final fromId = (m['fromId'] ?? '').toString().trim().toUpperCase();
    final text = (m['text'] ?? '').toString().trim();
    final ts = (m['timestampMs'] ?? m['timestamp'] ?? '').toString();
    return 'fb:$fromId|$text|$ts';
  }

  List<Map<String, dynamic>> _mergeMessages(
    List<Map<String, dynamic>> primary,
    List<Map<String, dynamic>> secondary,
  ) {
    final Map<String, Map<String, dynamic>> unique = {};
    for (final m in primary) {
      unique[_messageFingerprint(m)] = Map<String, dynamic>.from(m);
    }
    for (final m in secondary) {
      final k = _messageFingerprint(m);
      final incoming = Map<String, dynamic>.from(m)..['pendingCloud'] = false;
      if (!unique.containsKey(k)) {
        unique[k] = incoming;
      } else {
        final exMap = unique[k]!;
        exMap['pendingCloud'] = false;
        final ex = (exMap['via'] ?? '').toString();
        final inc = (incoming['via'] ?? '').toString();
        if (ex.isEmpty && inc.isNotEmpty) {
          exMap['via'] = inc;
        }
      }
    }
    final list = unique.values.toList();
    int toInt(dynamic v) {
      if (v is int) return v;
      if (v is num) return v.toInt();
      if (v is Timestamp) return v.millisecondsSinceEpoch;
      return int.tryParse('$v') ?? 0;
    }

    list.sort((a, b) {
      final ta = toInt(a['timestampMs']);
      final tb = toInt(b['timestampMs']);
      return ta.compareTo(tb);
    });
    return list;
  }

  Future<bool> _trySavePeerKeysSafely({
    required String peerId,
    required String x25519PubB64,
    required String ed25519PubB64,
    required String peerName,
  }) async {
    if (peerId.isEmpty || x25519PubB64.isEmpty || ed25519PubB64.isEmpty) {
      return false;
    }
    final cryptoSvc = FriendCryptoService.instance;
    await cryptoSvc.ensureInitialized();

    try {
      await cryptoSvc.savePeerKeys(
        peerId: peerId,
        x25519PubB64: x25519PubB64,
        ed25519PubB64: ed25519PubB64,
      );
      return true;
    } on StateError catch (e) {
      if (e.message != 'KEY_CHANGED_MITM_WARNING') {
        debugPrint('_trySavePeerKeysSafely unexpected: $e');
        return false;
      }
      final now = DateTime.now();
      final lastNotified = _keyRotationNotifiedAt[peerId];
      if (lastNotified != null &&
          now.difference(lastNotified) < _keyRotationNoticeCooldown) {
        return false;
      }
      _keyRotationNotifiedAt[peerId] = now;
      _setLookupNotice(
        'تحذير أمني: تغيّر مفتاح ${peerName.isNotEmpty ? peerName : peerId} — قد يكون هناك اعتراض. لم يُقبل المفتاح الجديد.',
        isError: true,
        duration: const Duration(seconds: 8),
      );
      return false;
    }
  }

  void _startMeshChatListener() {
    unawaited(_meshChatSub?.cancel());
    _meshChatSub = FriendSyncService.instance.meshMessages.listen((msg) async {
      if (!mounted) return;
      if (msg.type != 'chat') return;

      final capturedAccountId = _accountId;
      final capturedPersistedId = _persistedAccountId;
      if (capturedAccountId.isEmpty) return;

      final fromId = msg.fromId.trim().toUpperCase();
      final fromName = msg.fromName.trim();
      final rawText = msg.text.trim();
      if (rawText.isEmpty) return;
      if (_isSelfAccount(fromName, fromId)) return;
      if (_isBlockedLocally(fromName, fromId)) return;

      String displayText = rawText;
      String incomingId = (msg.messageId ?? '').trim();

      if (rawText.startsWith('{') &&
          (rawText.contains('"v":2') || rawText.contains('"v":3'))) {
        try {
          final decoded = jsonDecode(rawText);
          if (decoded is Map) {
            final env = Map<String, dynamic>.from(decoded);
            final peerX = (env['senderX25519'] ?? '').toString().trim();
            final peerEd = (env['senderEdPub'] ?? '').toString().trim();
            final cryptoSvc = FriendCryptoService.instance;
            await cryptoSvc.ensureInitialized();
            if (fromId.isNotEmpty && peerX.isNotEmpty) {
              final saved = await _trySavePeerKeysSafely(
                peerId: fromId,
                x25519PubB64: peerX,
                ed25519PubB64: peerEd,
                peerName: fromName,
              );
              if (!saved) {
                debugPrint('[Mesh] rejected key from $fromId');
                return;
              }
            }
            final decrypted = await cryptoSvc.tryDecryptEnvelope(
              peerId: fromId,
              envelope: env,
            );
            if (decrypted != null) {
              displayText = decrypted;
              incomingId = (env['messageId'] ?? incomingId).toString().trim();
            }
          }
        } catch (_) {}
      }

      if (_accountId != capturedAccountId ||
          _persistedAccountId != capturedPersistedId) {
        debugPrint('[Mesh] account changed during processing, dropping message');
        return;
      }

      final tKey = _peerThreadKey(name: fromName, id: fromId);
      final existing = _messagesByPeer[tKey] ?? [];

      if (incomingId.isNotEmpty &&
          existing.any((m) => (m['id'] ?? '').toString() == incomingId)) {
        return;
      }

      final timeLabel = msg.timestamp.isNotEmpty
          ? msg.timestamp
          : TimeOfDay.now().format(context);

      final entry = <String, dynamic>{
        'id': incomingId.isNotEmpty ? incomingId : _uuid.v4(),
        'text': displayText,
        'fromId': fromId,
        'fromName': fromName.isNotEmpty ? fromName : fromId,
        'time': timeLabel,
        'timestampMs': DateTime.now().millisecondsSinceEpoch,
        'via': 'mesh',
      };

      existing.add(entry);
      _messagesByPeer[tKey] = existing;
      _schedulePersist(syncCloud: false);

      final cb = _meshCallbacksByThread[tKey];
      if (cb != null) {
        cb(tKey, entry);
      } else if (mounted) {
        setState(() {});
      }
    }, onError: (Object e) {
      debugPrint('_startMeshChatListener error: $e');
    });
  }

  void _startFriendAcceptsListener() {
    unawaited(_acceptsSub?.cancel());
    if (_accountId.trim().isEmpty) return;
    final myId = _accountId.trim().toUpperCase();
    final myProfileKey = _profileDocKey(_accountId);
    final myNameKey = _normKey(_accountName);
    final capturedAccountId = _accountId;

    _acceptsSub = FirebaseFirestore.instance
        .collection('elnaseh_usernames')
        .doc(myProfileKey)
        .collection('friend_accepts')
        .snapshots()
        .listen((snap) async {
      if (_accountId != capturedAccountId) return;
      if (!mounted) return;
      final cryptoSvc = FriendCryptoService.instance;
      await cryptoSvc.ensureInitialized();
      bool changed = false;

      for (final change in snap.docChanges) {
        if (_accountId != capturedAccountId) return;
        if (change.type == DocumentChangeType.removed) continue;
        final data = change.doc.data();
        if (data == null) continue;
        final peerId = (data['acceptedById'] ?? change.doc.id)
            .toString()
            .trim()
            .toUpperCase();
        final peerName = (data['acceptedByName'] ?? peerId).toString().trim();
        if (_isSelfAccount(peerName, peerId)) continue;

        final peerX = (data['pubKeyX25519'] ?? '').toString().trim();
        final peerEd = (data['pubKeyEd25519'] ?? '').toString().trim();
        final sig = (data['handshakeSig'] ?? '').toString().trim();
        if (peerId.isEmpty || peerX.isEmpty || peerEd.isEmpty || sig.isEmpty) {
          continue;
        }

        final okById = await cryptoSvc.verifyHandshake(
          fromId: peerId,
          targetKey: myId,
          x25519PubB64: peerX,
          ed25519PubB64: peerEd,
          sigB64: sig,
          expectedTargetKey: myId,
        );
        final okByProfile = !okById && myProfileKey.isNotEmpty
            ? await cryptoSvc.verifyHandshake(
                fromId: peerId,
                targetKey: myProfileKey,
                x25519PubB64: peerX,
                ed25519PubB64: peerEd,
                sigB64: sig,
                expectedTargetKey: myProfileKey,
              )
            : false;
        final okByName = !okById && !okByProfile && myNameKey.isNotEmpty
            ? await cryptoSvc.verifyHandshake(
                fromId: peerId,
                targetKey: myNameKey,
                x25519PubB64: peerX,
                ed25519PubB64: peerEd,
                sigB64: sig,
                expectedTargetKey: myNameKey,
              )
            : false;
        if (!okById && !okByProfile && !okByName) {
          debugPrint('[Accepts] invalid handshake from $peerId');
          continue;
        }

        final saved = await _trySavePeerKeysSafely(
          peerId: peerId,
          x25519PubB64: peerX,
          ed25519PubB64: peerEd,
          peerName: peerName,
        );
        if (!saved) {
          debugPrint('[Accepts] pinning rejected for $peerId');
          continue;
        }

        if (_accountId != capturedAccountId) return;

        final existsFriend = _friends.any(
          (f) => (f['id'] ?? '').toString().toUpperCase() == peerId,
        );
        if (!existsFriend && !_isBlockedLocally(peerName, peerId)) {
          _friends.add({
            'id': peerId,
            'name': peerName.isNotEmpty ? peerName : peerId,
            'photoUrl': '',
            'radarOpen': true,
            'friendAllowedMe': true,
            'friendBlockedMe': false,
            'sosEnabled': false,
            'deadManSwitchEnabled': false,
          });
        }
        _friendRequests.removeWhere(
          (r) =>
              r['outgoing'] == true &&
              (r['id'] ?? '').toString().toUpperCase() == peerId,
        );
        changed = true;
      }

      if (changed && mounted && _accountId == capturedAccountId) {
        _friends.sort((a, b) => _normKey((a['name'] ?? '').toString())
            .compareTo(_normKey((b['name'] ?? '').toString())));
        setState(() {});
        _schedulePersist(syncCloud: true);
      }
    }, onError: (Object e) {
      debugPrint('_startFriendAcceptsListener error: $e');
    });
  }

  Future<File> _friendsJsonFile() async {
    final dir = await getApplicationDocumentsDirectory();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File('${dir.path}/elnaseh_friends.json');
  }

  Future<File> _friendsEncryptedFileHandle() async {
    final dir = await getApplicationDocumentsDirectory();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File('${dir.path}/${_scopedKey(_friendsEncryptedFile)}');
  }

  Future<String> _getOrCreateFileKey() async {
    const storage = FlutterSecureStorage();
    final keyName = _scopedKey(_fileKeyStorageKey);
    try {
      final existing = await storage.read(key: keyName);
      if (existing != null && existing.isNotEmpty) return existing;
    } catch (_) {}

    final random = Random.secure();
    final bytes = List<int>.generate(32, (_) => random.nextInt(256));
    final keyB64 = base64Encode(bytes);
    try {
      await storage.write(key: keyName, value: keyB64);
    } catch (e) {
      debugPrint('_getOrCreateFileKey storage write failed: $e');
    }
    return keyB64;
  }

  Future<void> _writeFriendsFileEncrypted(String jsonPayload) async {
    final keyB64 = await _getOrCreateFileKey();
    final key = SecretKey(base64Decode(keyB64));
    final aes = AesGcm.with256bits();
    final nonce = aes.newNonce();
    final box = await aes.encrypt(
      utf8.encode(jsonPayload),
      secretKey: key,
      nonce: nonce,
    );
    final file = await _friendsEncryptedFileHandle();
    final blob = <String, dynamic>{
      'v': 1,
      'nonce': base64Encode(box.nonce),
      'ct': base64Encode(box.cipherText),
      'mac': base64Encode(box.mac.bytes),
    };
    await file.writeAsString(jsonEncode(blob), flush: true);
  }

  Future<String?> _readFriendsFileEncrypted() async {
    try {
      final file = await _friendsEncryptedFileHandle();
      if (!await file.exists()) return null;
      final raw = await file.readAsString();
      if (raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      if ((decoded['v'] ?? 0) != 1) return null;
      final keyB64 = await _getOrCreateFileKey();
      final key = SecretKey(base64Decode(keyB64));
      final aes = AesGcm.with256bits();
      final box = SecretBox(
        base64Decode(decoded['ct'].toString()),
        nonce: base64Decode(decoded['nonce'].toString()),
        mac: Mac(base64Decode(decoded['mac'].toString())),
      );
      final clear = await aes.decrypt(box, secretKey: key);
      return utf8.decode(clear);
    } catch (e) {
      debugPrint('_readFriendsFileEncrypted error: $e');
      return null;
    }
  }

  String _normKey(String raw) {
    return raw
        .trim()
        .toLowerCase()
        .replaceAll(_diacriticsRegex, '')
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ة', 'ه')
        .replaceAll('ؤ', 'و')
        .replaceAll('ئ', 'ي')
        .replaceAll(RegExp(r'\s+'), ' ');
  }

  String _accountKey(String name, String id) {
    final cleanId = id.trim().toUpperCase();
    if (cleanId.isNotEmpty) return 'ID:$cleanId';
    final norm = _normKey(name);
    if (norm.isEmpty) return '';
    return 'N:${norm.hashCode.toRadixString(16)}';
  }

  String _peerThreadKey({required String name, required String id}) {
    final cleanId = id.trim().toUpperCase();
    if (cleanId.isNotEmpty) return cleanId;
    return _normKey(name);
  }

  int _findFriendIndex(Map<String, dynamic> target) {
    final targetId = (target['id'] ?? '').toString().trim().toUpperCase();
    final targetName = _normKey((target['name'] ?? '').toString());

    for (int i = 0; i < _friends.length; i++) {
      final current = _friends[i];
      final curId = (current['id'] ?? '').toString().trim().toUpperCase();
      if (targetId.isNotEmpty && curId.isNotEmpty) {
        if (targetId == curId) return i;
        continue;
      }
      final curName = _normKey((current['name'] ?? '').toString());
      if (targetName.isNotEmpty &&
          curName.isNotEmpty &&
          targetName == curName) {
        return i;
      }
    }
    return -1;
  }

  int _rankMatch({
    required String query,
    required String name,
    required String id,
  }) {
    final q = _normKey(query);
    if (q.isEmpty) return 0;
    final n = _normKey(name);
    final i = _normKey(id);
    if (n == q || i == q) return 400;
    if (n.startsWith(q) || i.startsWith(q)) return 300;
    if (n.contains(' $q') || n.contains(q) || i.contains(q)) return 200;
    return -1;
  }

  void _setLookupNotice(
    String msg, {
    bool isError = false,
    Duration duration = const Duration(seconds: 5),
  }) {
    _bannerTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _lookupBanner = msg;
      _lookupBannerError = isError;
    });
    _bannerTimer = Timer(duration, () {
      if (mounted) setState(() => _lookupBanner = null);
    });
  }

  bool _isBlockedLocally(String name, String id) {
    final nKey = _normKey(name);
    final iKey = _normKey(id);
    if (nKey.isEmpty && iKey.isEmpty) return false;
    for (final b in _blocked) {
      final bName = _normKey((b['name'] ?? '').toString());
      final bId = _normKey((b['id'] ?? '').toString());
      if (nKey.isNotEmpty && (bName == nKey || bId == nKey)) return true;
      if (iKey.isNotEmpty && (bName == iKey || bId == iKey)) return true;
    }
    return false;
  }

  bool _isFriendRadarOpenForMe(Map<String, dynamic> friend) {
    if (_visibilityMode == 'none') return false;
    final name = (friend['name'] ?? '').toString();
    final id = (friend['id'] ?? '').toString();
    if (_isSelfAccount(name, id)) return false;
    if (_isBlockedLocally(name, id)) return false;
    if (friend['friendBlockedMe'] == true) return false;
    final friendAllowsMe = friend['friendAllowedMe'] != false;
    if (!friendAllowsMe) return false;
    if (_visibilityMode == 'all') return true;
    return friend['radarOpen'] == true;
  }

  int _countActiveSos() {
    int count = 0;
    for (final f in _friends) {
      final name = (f['name'] ?? '').toString();
      final id = (f['id'] ?? '').toString();
      if (_isSelfAccount(name, id)) continue;
      if (_isBlockedLocally(name, id) || f['friendBlockedMe'] == true) {
        continue;
      }
      if (f['sosEnabled'] == true && id.trim().isNotEmpty) {
        count++;
      }
    }
    return count;
  }

  int _countActiveDdm({String? excludeId, bool clamp = true}) {
    int count = 0;
    for (final f in _friends) {
      final name = (f['name'] ?? '').toString();
      final id = (f['id'] ?? '').toString().trim().toUpperCase();
      if (_isSelfAccount(name, id)) continue;
      if (excludeId != null && id == excludeId) continue;
      if (_isBlockedLocally(name, id) || f['friendBlockedMe'] == true) {
        continue;
      }
      if (f['deadManSwitchEnabled'] == true && id.isNotEmpty) {
        count++;
      }
    }
    if (clamp && count > _maxDdmFriends) return _maxDdmFriends;
    return count;
  }

  bool _isExpiredRequest(Map<String, dynamic> req) {
    final rawTs = req['createdAtMs'];
    final int? ts = rawTs is int
        ? rawTs
        : (rawTs is num ? rawTs.toInt() : int.tryParse('$rawTs'));
    if (ts != null) {
      final created = DateTime.fromMillisecondsSinceEpoch(ts);
      return DateTime.now().difference(created) > _requestMaxAge;
    }
    return false;
  }

  Future<void> _refreshPeerRadarStatuses() async {
    final capturedAccountId = _accountId;
    final online = await _hasInternetReachability();
    if (!online) return;
    try {
      final db = FirebaseFirestore.instance;
      final Map<String, Map<String, dynamic>> cacheBatch = {};

      for (final friend in _friends) {
        if (_accountId != capturedAccountId) return;
        final name = (friend['name'] ?? '').toString().trim();
        final id = (friend['id'] ?? '').toString().trim().toUpperCase();
        if (_isSelfAccount(name, id)) continue;
        final docKey = _accountDocKey(name, id);
        if (docKey.isEmpty) continue;

        final snap = await db
            .collection('elnaseh_usernames')
            .doc(docKey)
            .get()
            .timeout(const Duration(seconds: 4));

        if (_accountId != capturedAccountId) return;

        if (snap.exists && snap.data() != null) {
          final data = snap.data()!;
          final photoUrl = _extractPhotoUrl(data);
          if (photoUrl.isNotEmpty) friend['photoUrl'] = photoUrl;

          final peerMode =
              (data['radarVisibilityMode'] ?? 'all').toString().trim();
          final rawAllowedIds = data['allowedRadarFriendIds'];
          final allowedIds =
              (rawAllowedIds is Iterable ? rawAllowedIds : const [])
                  .map((e) => e.toString().trim().toUpperCase())
                  .toSet();
          final rawAllowedNames = data['allowedRadarFriendNames'];
          final allowedNames =
              (rawAllowedNames is Iterable ? rawAllowedNames : const [])
                  .map((e) => _normKey(e.toString()))
                  .toSet();
          final rawBlockedNames = data['blockedUsers'];
          final blockedNames =
              (rawBlockedNames is Iterable ? rawBlockedNames : const [])
                  .map((e) => _normKey(e.toString()))
                  .toSet();

          final myNormName = _normKey(_accountName);
          final myUpperId = _accountId.trim().toUpperCase();

          final bool isBlockedByPeer =
              (myNormName.isNotEmpty && blockedNames.contains(myNormName)) ||
                  (myUpperId.isNotEmpty &&
                      blockedNames.contains(_normKey(myUpperId)));

          bool peerAllowsMe;
          if (isBlockedByPeer || peerMode == 'none') {
            peerAllowsMe = false;
          } else if (peerMode == 'selected') {
            peerAllowsMe =
                (myUpperId.isNotEmpty && allowedIds.contains(myUpperId)) ||
                    (myNormName.isNotEmpty && allowedNames.contains(myNormName));
          } else {
            peerAllowsMe = true;
          }

          friend['friendBlockedMe'] = isBlockedByPeer;
          friend['friendAllowedMe'] = peerAllowsMe;
          if (isBlockedByPeer) {
            friend['radarOpen'] = false;
            friend['sosEnabled'] = false;
            friend['deadManSwitchEnabled'] = false;
          }

          cacheBatch[id.isNotEmpty ? id : _normKey(name)] = {
            'id': id,
            'name': name.isNotEmpty ? name : id,
            'photoUrl': photoUrl,
            'cachedAtMs': DateTime.now().millisecondsSinceEpoch,
          };
        }
      }

      if (_accountId == capturedAccountId && cacheBatch.isNotEmpty) {
        if (_persistedAccountId != capturedAccountId) {
          debugPrint('[Refresh] persisted id changed, skipping cache write');
          return;
        }
        cacheBatch.forEach((k, v) => _knownAccountsCache[k] = v);
        try {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(
              _scopedKey(_knownAccountsCacheKey),
              jsonEncode(_knownAccountsCache));
        } catch (_) {}
      }

      if (mounted && _accountId == capturedAccountId) setState(() {});
    } catch (e) {
      debugPrint('_refreshPeerRadarStatuses error: $e');
    }
  }

  Future<void> _loadData({bool fromAccountSwitch = false}) async {
    try {
      final prefs = await SharedPreferences.getInstance();

      if (!prefs.containsKey(_accountLockedKey)) {
        await prefs.setBool(_accountLockedKey, false);
      }
      _accountLocked = prefs.getBool(_accountLockedKey) ?? false;

      if (!fromAccountSwitch) {
        final prefName = (prefs.getString('elnaseh_user_name_v1') ??
                prefs.getString('userName') ??
                '')
            .trim();
        if (prefName.isNotEmpty) _accountName = prefName;

        final prefId = (prefs.getString('elnaseh_user_id_v1') ??
                prefs.getString('userId') ??
                '')
            .trim()
            .toUpperCase();
        if (prefId.isNotEmpty) _accountId = prefId;

        if (widget.initialAccountId != null &&
            widget.initialAccountId!.trim().isNotEmpty &&
            _accountId.isEmpty) {
          _accountId = widget.initialAccountId!.trim().toUpperCase();
        }
        if (widget.initialAccountName != null &&
            widget.initialAccountName!.trim().isNotEmpty &&
            _accountName.isEmpty) {
          _accountName = widget.initialAccountName!.trim();
        }
      }

      final targetId = _accountId.trim().toUpperCase();
      if (targetId.isNotEmpty) {
        try {
          await FriendCryptoService.instance.bindAccountScope(targetId);
        } catch (e) {
          debugPrint('[SocialAccounts] bindAccountScope in _loadData: $e');
          await FriendCryptoService.instance.ensureInitialized();
        }
      } else {
        await FriendCryptoService.instance.ensureInitialized();
      }

      _persistedAccountId = _accountId.trim().toUpperCase();

      // 🔧 FIX: ترحيل المستند إذا لزم الأمر
      if (!fromAccountSwitch) {
        await _migrateProfileDocIfNeeded();
      }

      if (_accountId.isNotEmpty) {
        await _saveTestAccountToList(_accountId, _accountName);
      }

      _testAccounts.clear();
      final rawTestAccs = prefs.getString(_testAccountsKey);
      if (rawTestAccs != null && rawTestAccs.trim().isNotEmpty) {
        try {
          final decodedT = jsonDecode(rawTestAccs);
          if (decodedT is Iterable) {
            for (final item in decodedT) {
              if (item is Map) {
                final aid = (item['id'] ?? '').toString().trim().toUpperCase();
                final aname = (item['name'] ?? aid).toString().trim();
                if (aid.isNotEmpty) {
                  _testAccounts.add({'id': aid, 'name': aname});
                }
              }
            }
          }
        } catch (_) {}
      }

      final hasScopedId = _persistedAccountId.isNotEmpty;

      _visibilityMode =
          (prefs.getString(_scopedKey('radarVisibilityMode')) ??
                  (hasScopedId
                      ? 'all'
                      : (prefs.getString('radarVisibilityMode') ?? 'all')))
              .trim();

      _knownAccountsCache.clear();
      final rawCache = prefs.getString(_scopedKey(_knownAccountsCacheKey)) ??
          (hasScopedId ? null : prefs.getString(_knownAccountsCacheKey));
      if (rawCache != null && rawCache.trim().isNotEmpty) {
        try {
          final decodedC = jsonDecode(rawCache);
          if (decodedC is Map) {
            decodedC.forEach((k, v) {
              if (v is Map) {
                _knownAccountsCache[k.toString()] =
                    Map<String, dynamic>.from(v);
              }
            });
          }
        } catch (_) {}
      }

      _offlineQueue.clear();
      final rawQueue = prefs.getString(_scopedKey(_offlineQueueKey)) ??
          (hasScopedId ? null : prefs.getString(_offlineQueueKey));
      if (rawQueue != null && rawQueue.trim().isNotEmpty) {
        try {
          final decodedQ = jsonDecode(rawQueue);
          if (decodedQ is Iterable) {
            for (final q in decodedQ) {
              if (q is Map) _offlineQueue.add(Map<String, dynamic>.from(q));
            }
          }
        } catch (_) {}
      }
      _pendingQueueCount = _offlineQueue.length;

      _blocked.clear();
      final rawBlocked =
          prefs.getString(_scopedKey('elnaseh_blocked_users_v2')) ??
              (hasScopedId
                  ? null
                  : prefs.getString('elnaseh_blocked_users_v2'));
      if (rawBlocked != null && rawBlocked.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawBlocked);
          if (decoded is Iterable) {
            for (final m in decoded) {
              if (m is Map) {
                final name = (m['name'] ?? '').toString().trim();
                final id = (m['id'] ?? '').toString().trim();
                if (name.isEmpty && id.isEmpty) continue;
                if (_isSelfAccount(name, id)) continue;
                _blocked.add({'name': name, 'id': id});
              }
            }
          }
        } catch (e) {
          debugPrint('_loadData blocked decode error: $e');
        }
      } else if (!hasScopedId) {
        final legacy = prefs.getStringList('elnaseh_blocked_users_v1') ?? [];
        for (final b in legacy) {
          final label = b.toString().trim();
          if (label.isEmpty || _isSelfAccount(label, label)) continue;
          _blocked.add({'name': label, 'id': ''});
        }
      }

      final openRadar = (prefs.getStringList(
                  _scopedKey('elnaseh_radar_open_friends_v1')) ??
              (hasScopedId
                  ? const <String>[]
                  : (prefs.getStringList('elnaseh_radar_open_friends_v1') ??
                      const <String>[])))
          .map((e) => _normKey(e.toString()))
          .toSet();

      final Map<String, Map<String, dynamic>> merged = {};
      int ddmKept = 0;

      String? rawFriendsJson = await _readFriendsFileEncrypted();

      if (rawFriendsJson == null && !hasScopedId && _accountId.isEmpty) {
        try {
          final legacy = await _friendsJsonFile();
          if (await legacy.exists()) {
            rawFriendsJson = await legacy.readAsString();
            if (rawFriendsJson.trim().isNotEmpty) {
              debugPrint('[SocialAccounts] migrating legacy friends JSON');
            }
            try {
              await legacy.delete();
              debugPrint('[SocialAccounts] legacy file deleted');
            } catch (_) {}
          }
        } catch (e) {
          debugPrint('_loadData legacy read error: $e');
        }
      }

      if (rawFriendsJson != null && rawFriendsJson.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawFriendsJson);
          if (decoded is Iterable) {
            for (final item in decoded) {
              if (item is Map) {
                final id = (item['id'] ?? '').toString().trim().toUpperCase();
                final name = (item['name'] ?? id).toString().trim();
                if (id.isEmpty && name.isEmpty) continue;
                if (_isSelfAccount(name, id)) continue;
                final key = (id.isNotEmpty ? id : name).toUpperCase();
                final blockedLocally = _isBlockedLocally(name, id);
                final wantsDdm = item['deadManSwitchEnabled'] == true;
                final keepDdm = !blockedLocally &&
                    item['friendBlockedMe'] != true &&
                    wantsDdm &&
                    ddmKept < _maxDdmFriends;
                if (keepDdm) ddmKept++;

                merged[key] = {
                  'id': id.isNotEmpty
                      ? id
                      : 'NS-${(key.hashCode.abs() % 9000) + 1000}',
                  'name': name.isNotEmpty ? name : id,
                  'photoUrl': (item['photoUrl'] ?? '').toString().trim(),
                  'radarOpen': blockedLocally
                      ? false
                      : (item['canSeeMeOnRadar'] is bool
                          ? item['canSeeMeOnRadar'] == true
                          : (openRadar.contains(_normKey(name)) ||
                              openRadar.contains(_normKey(id)))),
                  'friendAllowedMe':
                      !blockedLocally && (item['friendAllowedMe'] != false),
                  'friendBlockedMe': item['friendBlockedMe'] == true,
                  'sosEnabled': !blockedLocally && (item['sosEnabled'] == true),
                  'deadManSwitchEnabled': keepDdm,
                };
              }
            }
          }
        } catch (e) {
          debugPrint('_loadData friends json corrupt: $e');
        }
      }

      final prefFriends =
          prefs.getStringList(_scopedKey('elnaseh_friends_list_v1')) ??
              (hasScopedId
                  ? const <String>[]
                  : (prefs.getStringList('elnaseh_friends_list_v1') ??
                      const <String>[]));
      for (final rawFriend in prefFriends) {
        final name = rawFriend.toString().trim();
        if (name.isEmpty) continue;
        final key = name.toUpperCase();
        if (_isSelfAccount(name, key)) continue;
        if (!merged.containsKey(key) && !_isBlockedLocally(name, key)) {
          merged[key] = {
            'id': key.startsWith('NS-') ? key : 'FR-$key',
            'name': name,
            'photoUrl': '',
            'radarOpen': openRadar.contains(_normKey(name)),
            'friendAllowedMe': true,
            'friendBlockedMe': false,
            'sosEnabled': false,
            'deadManSwitchEnabled': false,
          };
        }
      }

      if (!fromAccountSwitch && !hasScopedId) {
        final syncSvc = FriendSyncService.instance;
        for (final rawId in syncSvc.radarFriendIds) {
          final id = rawId.toString().trim().toUpperCase();
          if (id.isEmpty || _isSelfAccount(id, id)) continue;
          if (!merged.containsKey(id) && !_isBlockedLocally(id, id)) {
            merged[id] = {
              'id': id,
              'name': id,
              'photoUrl': '',
              'radarOpen': true,
              'friendAllowedMe': true,
              'friendBlockedMe': false,
              'sosEnabled': false,
              'deadManSwitchEnabled': false,
            };
          }
        }
      }

      final rawRequests =
          prefs.getString(_scopedKey('elnaseh_friend_requests_v1')) ??
              (hasScopedId
                  ? null
                  : prefs.getString('elnaseh_friend_requests_v1'));
      _friendRequests.clear();
      if (rawRequests != null && rawRequests.trim().isNotEmpty) {
        try {
          final decodedReq = jsonDecode(rawRequests);
          if (decodedReq is Iterable) {
            for (final m in decodedReq) {
              if (m is Map) {
                final copy = Map<String, dynamic>.from(m);
                final rName = (copy['name'] ?? '').toString();
                final rId = (copy['id'] ?? '').toString();
                if (_isSelfAccount(rName, rId)) continue;
                copy['createdAtMs'] ??= DateTime.now().millisecondsSinceEpoch;
                if (!_isExpiredRequest(copy)) {
                  _friendRequests.add(copy);
                }
              }
            }
          }
        } catch (e) {
          debugPrint('_loadData friend requests decode error: $e');
        }
      }

      final rawMessages =
          prefs.getString(_scopedKey('elnaseh_peer_messages_v1')) ??
              (hasScopedId
                  ? null
                  : prefs.getString('elnaseh_peer_messages_v1'));
      _messagesByPeer.clear();
      if (rawMessages != null && rawMessages.trim().isNotEmpty) {
        try {
          final decodedMsgs = jsonDecode(rawMessages);
          if (decodedMsgs is Map) {
            decodedMsgs.forEach((k, v) {
              final threadKey = k.toString();
              if (_isSelfAccount(threadKey, threadKey)) return;
              if (v is Iterable) {
                _messagesByPeer[threadKey] = v
                    .whereType<Map>()
                    .map((item) => Map<String, dynamic>.from(item))
                    .toList();
              }
            });
          }
        } catch (e) {
          debugPrint('_loadData peer messages decode error: $e');
        }
      }

      _friends
        ..clear()
        ..addAll(merged.values);

      _friends.removeWhere((f) {
        final fname = (f['name'] ?? '').toString();
        final fid = (f['id'] ?? '').toString();
        return _isSelfAccount(fname, fid) || fname.trim().startsWith('FR-');
      });
      _friendRequests.removeWhere((r) {
        return _isSelfAccount(
          (r['name'] ?? '').toString(),
          (r['id'] ?? '').toString(),
        );
      });
      _messagesByPeer.removeWhere((key, _) => _isSelfAccount(key, key));

      _friends.sort((a, b) => _normKey((a['name'] ?? '').toString())
          .compareTo(_normKey((b['name'] ?? '').toString())));

      for (final f in _friends) {
        unawaited(_saveKnownAccountCache(f));
      }

      await _persistAndSync(syncCloud: false);
      if (mounted) setState(() => _loading = false);

      unawaited(_syncOfflineQueue(silent: true));
      unawaited(_refreshPeerRadarStatuses());
      _startIncomingRequestsListener();
      _startOutgoingRequestsListener();
      _startFriendAcceptsListener();
    } catch (e) {
      debugPrint('_loadData error: $e');
      if (mounted) setState(() => _loading = false);
    }
  }

  void _startIncomingRequestsListener() {
    final docKey = _profileDocKey(_accountId);
    if (docKey.isEmpty) return;
    final capturedAccountId = _accountId;
    unawaited(_incomingReqSub?.cancel());
    _incomingReqSub = FirebaseFirestore.instance
        .collection('elnaseh_usernames')
        .doc(docKey)
        .collection('friend_requests')
        .snapshots()
        .listen((snap) async {
      if (_accountId != capturedAccountId) return;
      if (!mounted) return;
      final cryptoSvc = FriendCryptoService.instance;
      await cryptoSvc.ensureInitialized();
      bool changed = false;
      for (final doc in snap.docs) {
        if (_accountId != capturedAccountId) return;
        final data = doc.data();
        final fromId = (data['fromId'] ?? '').toString().trim().toUpperCase();
        final fromName = (data['fromName'] ?? '').toString().trim();
        if (fromName.isEmpty && fromId.isEmpty) continue;
        if (_isSelfAccount(fromName, fromId)) continue;
        if (_isBlockedLocally(fromName, fromId)) continue;

        final peerX = (data['fromPubKeyX25519'] ?? '').toString().trim();
        final peerEd = (data['fromPubKeyEd25519'] ?? '').toString().trim();

        if (fromId.isNotEmpty && peerX.isNotEmpty && peerEd.isNotEmpty) {
          final sig = (data['handshakeSig'] ?? '').toString().trim();
          if (sig.isEmpty) {
            debugPrint(
                '[Incoming] missing handshakeSig from $fromId, skipping');
            continue;
          }

          // جرّب docKey (ID) أولاً، ثم الاسم القديم (fallback)
          bool ok = await cryptoSvc.verifyHandshake(
            fromId: fromId,
            targetKey: docKey,
            x25519PubB64: peerX,
            ed25519PubB64: peerEd,
            sigB64: sig,
            expectedTargetKey: docKey,
          );
          if (!ok) {
            final legacyNameKey = _normKey(_accountName);
            if (legacyNameKey.isNotEmpty && legacyNameKey != docKey) {
              ok = await cryptoSvc.verifyHandshake(
                fromId: fromId,
                targetKey: legacyNameKey,
                x25519PubB64: peerX,
                ed25519PubB64: peerEd,
                sigB64: sig,
                expectedTargetKey: legacyNameKey,
              );
            }
          }
          if (!ok) {
            debugPrint('[Incoming] bad handshake from $fromId, skipping');
            continue;
          }
          final saved = await _trySavePeerKeysSafely(
            peerId: fromId,
            x25519PubB64: peerX,
            ed25519PubB64: peerEd,
            peerName: fromName,
          );
          if (!saved) {
            debugPrint('[Incoming] pinning rejected for $fromId');
            continue;
          }
        }

        if (_accountId != capturedAccountId) return;

        final exists = _friendRequests.any((r) =>
            _normKey((r['name'] ?? '').toString()) == _normKey(fromName) ||
            (fromId.isNotEmpty &&
                (r['id'] ?? '').toString().toUpperCase() == fromId));
        if (!exists) {
          final createdAt = data['createdAt'];
          final createdAtMs = createdAt is Timestamp
              ? createdAt.millisecondsSinceEpoch
              : DateTime.now().millisecondsSinceEpoch;
          _friendRequests.add({
            'id': fromId,
            'name': fromName,
            'photoUrl': _extractPhotoUrl(data),
            'fromPubKeyX25519': peerX,
            'fromPubKeyEd25519': peerEd,
            'handshakeSig': (data['handshakeSig'] ?? '').toString().trim(),
            'outgoing': false,
            'createdAtMs': createdAtMs,
          });
          changed = true;
        }
      }
      if (changed && _accountId == capturedAccountId) {
        setState(() {});
        _schedulePersist(syncCloud: false);
      }
    }, onError: (Object e) {
      debugPrint('_startIncomingRequestsListener error: $e');
    });
  }

  void _startOutgoingRequestsListener() {
    unawaited(_requestsSub?.cancel());
    if (_accountId.trim().isEmpty) return;
    final myUpperId = _accountId.trim().toUpperCase();
    final capturedAccountId = _accountId;

    _requestsSub = FirebaseFirestore.instance
        .collectionGroup('friend_requests')
        .where('fromId', isEqualTo: myUpperId)
        .snapshots()
        .listen((snap) {
      if (_accountId != capturedAccountId) return;
      if (!mounted) return;
      final activeTargetKeys = <String>{};
      for (final doc in snap.docs) {
        final parentUserDoc = doc.reference.parent.parent;
        if (parentUserDoc != null) {
          activeTargetKeys.add(_normKey(parentUserDoc.id));
        }
      }

      bool changed = false;
      final remaining = <Map<String, dynamic>>[];
      for (final req in _friendRequests) {
        final isOutgoing = req['outgoing'] == true;
        if (!isOutgoing) {
          remaining.add(req);
          continue;
        }
        final reqName = (req['name'] ?? '').toString().trim();
        final reqId = (req['id'] ?? '').toString().trim().toUpperCase();
        if (_isSelfAccount(reqName, reqId)) continue;
        final storedDocKey = _normKey((req['targetDocKey'] ?? '').toString());
        final stillPending = storedDocKey.isNotEmpty
            ? activeTargetKeys.contains(storedDocKey)
            : activeTargetKeys.contains(_normKey(reqName));
        final hasPendingSendOp = _offlineQueue.any((op) =>
            (op['type'] ?? '') == 'friend_request_send' &&
            _normKey((op['targetDocKey'] ?? '').toString()) ==
                (storedDocKey.isNotEmpty ? storedDocKey : _normKey(reqName)));

        if (!stillPending && !hasPendingSendOp) {
          changed = true;
        } else {
          remaining.add(req);
        }
      }

      if (changed && _accountId == capturedAccountId) {
        _friendRequests
          ..clear()
          ..addAll(remaining);
        if (mounted) setState(() {});
        _schedulePersist(syncCloud: false);
      }
    }, onError: (Object e) {
      debugPrint('_startOutgoingRequestsListener error: $e');
    });
  }

  Future<void> _persistAndSync({bool syncCloud = true}) async {
    return _runLocked('persist', () async {
      try {
        final capturedId = _persistedAccountId;
        if (capturedId.isEmpty) {
          debugPrint('[Persist] skipped: no persisted account id');
          return;
        }
        final prefs = await SharedPreferences.getInstance();
        final names = _friends
            .map((e) => (e['name'] ?? '').toString().trim())
            .where((e) => e.isNotEmpty)
            .toList();
        final openNames = _friends
            .where((e) => e['radarOpen'] == true)
            .map((e) => (e['name'] ?? '').toString().trim())
            .where((e) => e.isNotEmpty)
            .toList();
        final allowedIds = _friends
            .where((e) => e['radarOpen'] == true)
            .map((e) => (e['id'] ?? '').toString().trim().toUpperCase())
            .where((e) => e.isNotEmpty)
            .toList();

        await prefs.setString(
            _scopedKey('radarVisibilityMode'), _visibilityMode);
        await prefs.setStringList(
            _scopedKey('elnaseh_friends_list_v1'), names);
        await prefs.setStringList(
            _scopedKey('elnaseh_radar_open_friends_v1'), openNames);
        await prefs.setString(
            _scopedKey('allowedRadarFriendIds'), jsonEncode(allowedIds));
        await prefs.setString(
            _scopedKey('elnaseh_blocked_users_v2'), jsonEncode(_blocked));
        await prefs.setString(_scopedKey('elnaseh_friend_requests_v1'),
            jsonEncode(_friendRequests));
        await prefs.setString(_scopedKey('elnaseh_peer_messages_v1'),
            jsonEncode(_messagesByPeer));

        final jsonList = _friends
            .map((e) => {
                  'id': e['id'],
                  'name': e['name'],
                  'photoUrl': (e['photoUrl'] ?? '').toString().trim(),
                  'canSeeMeOnRadar': e['radarOpen'] == true,
                  'friendAllowedMe': e['friendAllowedMe'] != false,
                  'friendBlockedMe': e['friendBlockedMe'] == true,
                  'sosEnabled': e['sosEnabled'] == true,
                  'deadManSwitchEnabled': e['deadManSwitchEnabled'] == true,
                  'blocked': false,
                })
            .toList();
        await _writeFriendsFileEncrypted(jsonEncode(jsonList));

        final syncSvc = FriendSyncService.instance;
        if (_accountId.isNotEmpty || _accountName.isNotEmpty) {
          syncSvc.updateAccountIdentity(
            accountId: _accountId,
            accountName: _accountName,
          );
        }
        final payload = _friends.map((e) {
          final id = (e['id'] ?? '').toString().toUpperCase();
          final visibleNow = _isFriendRadarOpenForMe(e);
          return {
            'id': id,
            'name': e['name'],
            'radarVisible': visibleNow,
            'friendAllowedMe': e['friendAllowedMe'] != false,
            'sosEnabled': e['sosEnabled'] == true,
            'deadManSwitchEnabled': e['deadManSwitchEnabled'] == true,
          };
        }).toList();
        await syncSvc.syncFriendsToRadar(
          externalFriends: payload.isEmpty ? null : payload,
        );

        if (syncCloud) {
          final docKey = _profileDocKey(_accountId);
          if (docKey.isNotEmpty) {
            try {
              await _writeProfileDoc(docKey);
            } catch (_) {
              await _enqueueOfflineOp({
                'type': 'profile_sync',
                'dedupeKey': 'profile_sync_$docKey',
              });
            }
          }
        }
      } catch (e) {
        debugPrint('_persistAndSync error: $e');
      }
    });
  }

  Future<List<Map<String, dynamic>>> _searchVerifiedAccounts(
      String rawQuery) async {
    final q = rawQuery.trim();
    if (q.isEmpty) return const [];
    final upper = q.toUpperCase();
    final norm = _normKey(q);

    final Map<String, MapEntry<int, Map<String, dynamic>>> bestByKey = {};

    void addCandidate(
      Map<String, dynamic> acc, {
      required bool inFriends,
      required int sourceBoost,
    }) {
      final name = (acc['name'] ?? '').toString().trim();
      final id = (acc['id'] ?? '').toString().trim().toUpperCase();
      if (name.isEmpty && id.isEmpty) return;
      if (_isSelfAccount(name, id)) return;
      if (_isBlockedLocally(name, id) || acc['friendBlockedMe'] == true) return;
      final score = _rankMatch(query: q, name: name, id: id);
      if (score < 0) return;

      final key = _accountKey(name, id);
      if (key.isEmpty) return;
      final photo = (acc['photoUrl'] ?? '').toString().trim();
      final totalScore = score + sourceBoost;

      final candidate = <String, dynamic>{
        'id': id,
        'name': name.isNotEmpty ? name : id,
        'photoUrl': photo,
        'inFriends': inFriends,
      };
      final prev = bestByKey[key];
      if (prev == null) {
        bestByKey[key] = MapEntry(totalScore, candidate);
      } else {
        final prevPhoto = (prev.value['photoUrl'] ?? '').toString().trim();
        final mergedPhoto = photo.isNotEmpty ? photo : prevPhoto;
        final merged = <String, dynamic>{
          'id': prev.value['id'].toString().isNotEmpty ? prev.value['id'] : id,
          'name': prev.value['name'].toString().isNotEmpty
              ? prev.value['name']
              : name,
          'photoUrl': mergedPhoto,
          'inFriends': (prev.value['inFriends'] == true) || inFriends,
        };
        bestByKey[key] = MapEntry(
          totalScore > prev.key ? totalScore : prev.key,
          merged,
        );
      }
    }

    for (final f in _friends) {
      addCandidate(f, inFriends: true, sourceBoost: 30);
    }

    final online = await _hasInternetReachability();
    if (online) {
      try {
        final db = FirebaseFirestore.instance;

        final results = await Future.wait([
          db.collection('elnaseh_usernames').doc(norm).get()
              .timeout(const Duration(seconds: 4)),
          db
              .collection('elnaseh_usernames')
              .where('userId', isEqualTo: upper)
              .limit(3)
              .get()
              .timeout(const Duration(seconds: 4)),
          db
              .collection('elnaseh_usernames')
              .orderBy('normalizedName')
              .startAt([norm])
              .endAt(['$norm\uf8ff'])
              .limit(6)
              .get()
              .timeout(const Duration(seconds: 4)),
        ]);

        final byDoc = results[0] as DocumentSnapshot<Map<String, dynamic>>;
        final byId = results[1] as QuerySnapshot<Map<String, dynamic>>;
        final byPrefix = results[2] as QuerySnapshot<Map<String, dynamic>>;

        // 🔧 FIX: جرّب ID أولاً إذا كانت byDoc فارغة
        DocumentSnapshot<Map<String, dynamic>>? resolvedByDoc = byDoc;
        if (!resolvedByDoc.exists) {
          final idKey = _normKey(upper);
          if (idKey.isNotEmpty && idKey != norm) {
            final byIdDoc = await db
                .collection('elnaseh_usernames')
                .doc(idKey)
                .get()
                .timeout(const Duration(seconds: 4));
            if (byIdDoc.exists) resolvedByDoc = byIdDoc;
          }
        }

        if (resolvedByDoc.exists && resolvedByDoc.data() != null) {
          final d = resolvedByDoc.data()!;
          final id = (d['userId'] ?? '').toString().trim().toUpperCase();
          final name = (d['displayName'] ?? q).toString().trim();
          final blockedNames = (d['blockedUsers'] is Iterable)
              ? (d['blockedUsers'] as Iterable)
                  .map((e) => _normKey(e.toString()))
                  .toSet()
              : <String>{};
          final blockedByPeer =
              (_normKey(_accountName).isNotEmpty &&
                      blockedNames.contains(_normKey(_accountName))) ||
                  (_normKey(_accountId).isNotEmpty &&
                      blockedNames.contains(_normKey(_accountId)));
          if (!blockedByPeer) {
            final acc = <String, dynamic>{
              'id': id,
              'name': name.isNotEmpty ? name : q,
              'photoUrl': _extractPhotoUrl(d),
            };
            unawaited(_saveKnownAccountCache(acc));
            final inFriends = _friends.any(
              (f) =>
                  (id.isNotEmpty &&
                      (f['id'] ?? '').toString().toUpperCase() == id) ||
                  _normKey((f['name'] ?? '').toString()) == _normKey(name),
            );
            addCandidate(acc, inFriends: inFriends, sourceBoost: 100);
          }
        }

        for (final doc in byId.docs) {
          final d = doc.data();
          final id = (d['userId'] ?? '').toString().trim().toUpperCase();
          final name = (d['displayName'] ?? q).toString().trim();
          final acc = <String, dynamic>{
            'id': id,
            'name': name.isNotEmpty ? name : q,
            'photoUrl': _extractPhotoUrl(d),
          };
          unawaited(_saveKnownAccountCache(acc));
          final inFriends = _friends.any(
            (f) =>
                (id.isNotEmpty &&
                    (f['id'] ?? '').toString().toUpperCase() == id) ||
                _normKey((f['name'] ?? '').toString()) == _normKey(name),
          );
          addCandidate(acc, inFriends: inFriends, sourceBoost: 90);
        }

        for (final doc in byPrefix.docs) {
          final d = doc.data();
          final id = (d['userId'] ?? '').toString().trim().toUpperCase();
          final name = (d['displayName'] ?? '').toString().trim();
          final acc = <String, dynamic>{
            'id': id,
            'name': name.isNotEmpty ? name : id,
            'photoUrl': _extractPhotoUrl(d),
          };
          unawaited(_saveKnownAccountCache(acc));
          final inFriends = _friends.any(
            (f) =>
                (id.isNotEmpty &&
                    (f['id'] ?? '').toString().toUpperCase() == id) ||
                _normKey((f['name'] ?? '').toString()) == _normKey(name),
          );
          addCandidate(acc, inFriends: inFriends, sourceBoost: 80);
        }
      } catch (e) {
        debugPrint('_searchVerifiedAccounts error: $e');
      }
    } else {
      for (final c in _knownAccountsCache.values) {
        final id = (c['id'] ?? '').toString().trim().toUpperCase();
        final name = (c['name'] ?? '').toString().trim();
        final inFriends = _friends.any(
          (f) =>
              (id.isNotEmpty &&
                  (f['id'] ?? '').toString().toUpperCase() == id) ||
              _normKey((f['name'] ?? '').toString()) == _normKey(name),
        );
        addCandidate(c, inFriends: inFriends, sourceBoost: 0);
      }
    }

    final sorted = bestByKey.values.toList()
      ..sort((a, b) => b.key.compareTo(a.key));
    return sorted.map((e) => e.value).take(6).toList();
  }

  void _onAddQueryChanged(String value) {
    setState(() => _addQuery = value.trim());
    _searchDebounce?.cancel();
    if (_addQuery.isEmpty) {
      setState(() => _searchSuggestions.clear());
      return;
    }
    _searchDebounce = Timer(const Duration(milliseconds: 280), () async {
      final results = await _searchVerifiedAccounts(_addQuery);
      if (!mounted) return;
      setState(() {
        _searchSuggestions
          ..clear()
          ..addAll(results);
      });
    });
  }

  Future<void> _openPeerChatSheet({
    required String peerName,
    required String peerId,
    String peerPhotoUrl = '',
  }) async {
    if (!mounted) return;
    final cleanName = peerName.trim();
    final cleanId = peerId.trim().toUpperCase();
    if (_isBlockedLocally(cleanName, cleanId)) {
      _setLookupNotice('المراسلة متوقفة بسبب الحظر المتبادل', isError: true);
      return;
    }

    final tKey = _peerThreadKey(name: cleanName, id: cleanId);
    final isBase64Avatar = peerPhotoUrl.isNotEmpty &&
        !peerPhotoUrl.startsWith('http://') &&
        !peerPhotoUrl.startsWith('https://');

    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => PeerChatScreen(
          accountId: _accountId,
          accountName: _accountName,
          peerName: cleanName,
          peerId: cleanId,
          threadKey: tKey,
          peerPhotoUrl: isBase64Avatar ? null : peerPhotoUrl,
          peerAvatarBase64: isBase64Avatar ? peerPhotoUrl : null,
          initialLocalMessages:
              List<Map<String, dynamic>>.from(_messagesByPeer[tKey] ?? const []),
          isBlockedCheck: () => _isBlockedLocally(cleanName, cleanId),
          onMessagesUpdated: (threadKey, updatedMessages) {
            if (!mounted) return;
            final merged = _mergeMessages(
              _messagesByPeer[threadKey] ?? <Map<String, dynamic>>[],
              List<Map<String, dynamic>>.from(updatedMessages),
            );
            _messagesByPeer[threadKey] = merged;
            _schedulePersist(syncCloud: false);
          },
          onNotice: (msg, {bool isError = false}) {
            _setLookupNotice(msg, isError: isError);
          },
          avatarBuilder: (label) => _buildAccountAvatar(
            label: label,
            photoUrl: peerPhotoUrl,
          ),
          onSendMeshMessage: ({
            required String peerId,
            required String peerName,
            required String text,
          }) async {
            try {
              return await FriendSyncService.instance.sendMeshMessage(
                peerId: peerId,
                peerName: peerName,
                text: text,
              );
            } catch (e) {
              debugPrint('[SocialAccounts] sendMeshMessage error: $e');
              return false;
            }
          },
        ),
      ),
    );
    _meshCallbacksByThread.remove(tKey);
    if (mounted) setState(() {});
  }

  Future<void> _showFoundAccountDialog(Map<String, dynamic> found) async {
    if (!mounted) return;
    final name = (found['name'] ?? '').toString().trim();
    final id = (found['id'] ?? '').toString().trim().toUpperCase();
    final photoUrl = (found['photoUrl'] ?? '').toString().trim();
    final inFriends = found['inFriends'] == true;

    await showDialog<void>(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _cardDark,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
            side: BorderSide(color: _accentCyan.withOpacity(0.35)),
          ),
          title: Row(
            children: [
              _buildAccountAvatar(
                label: name.isNotEmpty ? name : id,
                photoUrl: photoUrl,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name.isNotEmpty ? name : id,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (id.isNotEmpty)
                      Text(
                        id,
                        style: const TextStyle(
                          color: _accentCyan,
                          fontSize: 12,
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
          content: Text(
            inFriends ? 'حساب مؤكد ضمن قائمة الأصدقاء' : 'حساب مؤكد على التطبيق',
            style: const TextStyle(
              color: _accentGreen,
              fontSize: 12.5,
              fontWeight: FontWeight.bold,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                if (ctx.mounted) Navigator.pop(ctx);
              },
              child: const Text(
                'إغلاق',
                style: TextStyle(color: Colors.white54),
              ),
            ),
            TextButton(
              onPressed: () async {
                if (ctx.mounted) Navigator.pop(ctx);
                await _openPeerChatSheet(
                  peerName: name,
                  peerId: id,
                  peerPhotoUrl: photoUrl,
                );
              },
              child: const Text(
                'مراسلة',
                style: TextStyle(color: _accentBlue),
              ),
            ),
            if (!inFriends)
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _accentRed),
                onPressed: () async {
                  if (ctx.mounted) Navigator.pop(ctx);
                  await _sendFriendRequestToAccount(found);
                },
                child: const Text(
                  'إرسال طلب',
                  style: TextStyle(color: Colors.white),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Future<void> _lookupAccountOnEnter([String? submittedValue]) async {
    if (_lookupBusy) return;
    final raw = (submittedValue ?? _quickAddCtrl.text).trim();
    if (raw.isEmpty) {
      _setLookupNotice('أدخل اسم أو معرّف الحساب', isError: true);
      return;
    }

    setState(() => _lookupBusy = true);
    final results = await _searchVerifiedAccounts(raw);
    if (!mounted) return;
    setState(() {
      _lookupBusy = false;
      _searchSuggestions
        ..clear()
        ..addAll(results);
    });

    if (results.isEmpty) {
      final online = await _hasInternetReachability();
      if (!mounted) return;
      _setLookupNotice(
        online
            ? 'الحساب غير موجود على التطبيق'
            : 'غير متوفر في الكاش المحلي — يتطلب اتصالاً للتحقق',
        isError: true,
      );
      return;
    }

    final found = results.first;
    final foundName = (found['name'] ?? raw).toString();
    final foundId = (found['id'] ?? '').toString();
    if (!mounted) return;
    _setLookupNotice(
      foundId.isNotEmpty
          ? 'تم العثور على الحساب: $foundName ($foundId)'
          : 'تم العثور على الحساب: $foundName',
      isError: false,
    );
    await _showFoundAccountDialog(found);
  }

  Future<void> _sendFriendRequestToAccount(Map<String, dynamic> found) async {
    if (!mounted) return;
    final resolvedName = (found['name'] ?? '').toString().trim();
    final resolvedId = (found['id'] ?? '').toString().trim().toUpperCase();
    final photoUrl = (found['photoUrl'] ?? '').toString().trim();
    if (resolvedName.isEmpty && resolvedId.isEmpty) return;
    if (_isSelfAccount(resolvedName, resolvedId)) {
      _setLookupNotice('لا يمكنك إرسال طلب صداقة لحسابك الحالي', isError: true);
      return;
    }

    if (resolvedId.isEmpty) {
      _setLookupNotice(
        'لا يمكن إرسال طلب: الحساب بدون معرّف فريد',
        isError: true,
      );
      return;
    }

    final alreadyFriend = _friends.any(
      (f) =>
          _normKey((f['name'] ?? '').toString()) == _normKey(resolvedName) ||
          (resolvedId.isNotEmpty &&
              (f['id'] ?? '').toString().toUpperCase() == resolvedId),
    );
    if (alreadyFriend) {
      _setLookupNotice('الحساب موجود بالفعل في قائمة الأصدقاء');
      return;
    }

    final existsReq = _friendRequests.any(
      (r) =>
          _normKey((r['name'] ?? '').toString()) == _normKey(resolvedName) ||
          (resolvedId.isNotEmpty &&
              (r['id'] ?? '').toString().toUpperCase() == resolvedId),
    );
    if (existsReq) {
      _setLookupNotice('يوجد طلب صداقة بالفعل مع هذا الحساب');
      return;
    }

    // 🔧 FIX: targetDocKey = ID (فريد) بدلاً من الاسم
    final targetDocKey = _accountDocKey(resolvedName, resolvedId);
    final cryptoSvc = FriendCryptoService.instance;
    await cryptoSvc.ensureInitialized();
    final handshakeSig = targetDocKey.isNotEmpty && _accountId.isNotEmpty
        ? await cryptoSvc.signHandshake(
            fromId: _accountId,
            targetKey: targetDocKey,
          )
        : '';

    final online = await _hasInternetReachability();
    if (!mounted) return;
    bool sentCloud = false;
    if (targetDocKey.isNotEmpty && _accountId.isNotEmpty && online) {
      try {
        await FirebaseFirestore.instance
            .collection('elnaseh_usernames')
            .doc(targetDocKey)
            .collection('friend_requests')
            .doc(_accountId)
            .set({
          'fromId': _accountId,
          'fromName': _accountName,
          'fromPubKeyX25519': cryptoSvc.myX25519PublicKeyB64,
          'fromPubKeyEd25519': cryptoSvc.myEd25519PublicKeyB64,
          'handshakeSig': handshakeSig,
          'createdAt': FieldValue.serverTimestamp(),
        }).timeout(const Duration(seconds: 5));
        sentCloud = true;
      } catch (_) {
        sentCloud = false;
      }
    }

    if (!sentCloud && targetDocKey.isNotEmpty && _accountId.isNotEmpty) {
      await _enqueueOfflineOp({
        'type': 'friend_request_send',
        'dedupeKey': 'req_${targetDocKey}_$_accountId',
        'targetDocKey': targetDocKey,
        'fromId': _accountId,
        'fromName': _accountName,
        'fromPubKeyX25519': cryptoSvc.myX25519PublicKeyB64,
        'fromPubKeyEd25519': cryptoSvc.myEd25519PublicKeyB64,
        'handshakeSig': handshakeSig,
      });
    }

    if (!mounted) return;
    setState(() {
      _friendRequests.add({
        'id': resolvedId,
        'name': resolvedName,
        'photoUrl': photoUrl,
        'targetDocKey': targetDocKey,
        'outgoing': true,
        'createdAtMs': DateTime.now().millisecondsSinceEpoch,
      });
      _searchSuggestions.clear();
      _addQuery = '';
      _tabController.animateTo(3);
    });
    _quickAddCtrl.clear();
    _schedulePersist(syncCloud: false);
    _setLookupNotice(
      sentCloud
          ? 'تم إرسال طلب صداقة إلى $resolvedName'
          : 'تم حفظ الطلب محلياً وسيُرسل عند توفر الإنترنت',
    );
  }

  Future<void> _sendFriendRequest() async {
    if (_lookupBusy) return;

    final raw = _quickAddCtrl.text.trim();
    if (raw.isEmpty) {
      _setLookupNotice('أدخل اسم أو معرّف الحساب', isError: true);
      return;
    }
    if (_isSelfAccount(raw, raw)) {
      _setLookupNotice('لا يمكنك إرسال طلب صداقة لحسابك الحالي', isError: true);
      return;
    }
    if (_isBlockedLocally(raw, raw.toUpperCase())) {
      _setLookupNotice('الحساب محظور محلياً', isError: true);
      return;
    }

    final now = DateTime.now();
    if (_lastRequestActionAt != null &&
        now.difference(_lastRequestActionAt!) <
            const Duration(milliseconds: 900)) {
      return;
    }
    _lastRequestActionAt = now;

    setState(() => _lookupBusy = true);
    final results = await _searchVerifiedAccounts(raw);
    if (!mounted) return;
    setState(() => _lookupBusy = false);

    if (results.isEmpty) {
      final online = await _hasInternetReachability();
      if (!mounted) return;
      _setLookupNotice(
        online
            ? 'الحساب غير موجود على التطبيق'
            : 'غير متوفر في الكاش المحلي — لا يمكن إرسال طلب لحساب غير مؤكد',
        isError: true,
      );
      return;
    }

    await _sendFriendRequestToAccount(results.first);
  }

  Future<void> _acceptFriendRequest(Map<String, dynamic> req) async {
    final name = (req['name'] ?? '').toString().trim();
    final id = (req['id'] ?? '').toString().trim().toUpperCase();
    if (name.isEmpty && id.isEmpty) return;
    if (_isSelfAccount(name, id)) return;

    await _runLocked('friend_req_$id', () async {
      // 🔧 FIX: myDocKey = ID
      final myDocKey = _profileDocKey(_accountId);
      final cryptoSvc = FriendCryptoService.instance;
      await cryptoSvc.ensureInitialized();

      String peerX = (req['fromPubKeyX25519'] ?? '').toString().trim();
      String peerEd = (req['fromPubKeyEd25519'] ?? '').toString().trim();
      String handshakeSig = (req['handshakeSig'] ?? '').toString().trim();

      if (myDocKey.isNotEmpty && id.isNotEmpty) {
        try {
          final snap = await FirebaseFirestore.instance
              .collection('elnaseh_usernames')
              .doc(myDocKey)
              .collection('friend_requests')
              .doc(id)
              .get()
              .timeout(const Duration(seconds: 4));
          final d = snap.data();
          if (d != null) {
            peerX = (d['fromPubKeyX25519'] ?? peerX).toString().trim();
            peerEd = (d['fromPubKeyEd25519'] ?? peerEd).toString().trim();
            handshakeSig = (d['handshakeSig'] ?? handshakeSig).toString().trim();
          }
        } catch (_) {}

        try {
          await FirebaseFirestore.instance.runTransaction((tx) async {
            final reqRef = FirebaseFirestore.instance
                .collection('elnaseh_usernames')
                .doc(myDocKey)
                .collection('friend_requests')
                .doc(id);
            final reqSnap = await tx.get(reqRef);
            if (!reqSnap.exists) return;
            final userRef = FirebaseFirestore.instance
                .collection('elnaseh_usernames')
                .doc(myDocKey);
            final userSnap = await tx.get(userRef);
            final friends =
                List<String>.from(userSnap.data()?['friendIds'] ?? []);
            if (!friends.contains(id)) friends.add(id);
            tx.delete(reqRef);
            tx.update(userRef, {
              'friendIds': friends,
              'updatedAt': FieldValue.serverTimestamp(),
            });
          }).timeout(const Duration(seconds: 4));
        } catch (e) {
          debugPrint('_acceptFriendRequest tx error: $e');
        }
      }

      if (id.isNotEmpty && peerX.isNotEmpty && peerEd.isNotEmpty) {
        if (handshakeSig.isEmpty) {
          _setLookupNotice(
            'لا يمكن قبول الطلب: توقيع المصافحة مفقود',
            isError: true,
          );
          return;
        }
        final ok = await cryptoSvc.verifyHandshake(
          fromId: id,
          targetKey: myDocKey,
          x25519PubB64: peerX,
          ed25519PubB64: peerEd,
          sigB64: handshakeSig,
          expectedTargetKey: myDocKey,
        );
        if (!ok) {
          _setLookupNotice(
            'فشل التحقق من توقيع الطلب — قد يكون الطلب مزوّرًا',
            isError: true,
          );
          return;
        }
        final saved = await _trySavePeerKeysSafely(
          peerId: id,
          x25519PubB64: peerX,
          ed25519PubB64: peerEd,
          peerName: name,
        );
        if (!saved) {
          _setLookupNotice(
            'تم رفض المفتاح — قد يكون هناك اعتراض على الاتصال',
            isError: true,
          );
          return;
        }
      }

      if (id.isNotEmpty && _accountId.isNotEmpty) {
        final acceptSig = await cryptoSvc.signHandshake(
          fromId: _accountId,
          targetKey: id,
        );
        try {
          await FirebaseFirestore.instance
              .collection('elnaseh_usernames')
              .doc(id)
              .collection('friend_accepts')
              .doc(_accountId)
              .set({
            'acceptedById': _accountId,
            'acceptedByName': _accountName,
            'pubKeyX25519': cryptoSvc.myX25519PublicKeyB64,
            'pubKeyEd25519': cryptoSvc.myEd25519PublicKeyB64,
            'handshakeSig': acceptSig,
            'acceptedAt': FieldValue.serverTimestamp(),
          }).timeout(const Duration(seconds: 4));
        } catch (_) {}
      }

      if (!mounted) return;
      setState(() {
        _friendRequests.remove(req);
        _blocked.removeWhere((b) =>
            _normKey((b['name'] ?? '').toString()) == _normKey(name) ||
            (id.isNotEmpty &&
                _normKey((b['id'] ?? '').toString()) == _normKey(id)));
        final exists = _friends.any(
          (f) =>
              _normKey((f['name'] ?? '').toString()) == _normKey(name) ||
              (id.isNotEmpty &&
                  (f['id'] ?? '').toString().toUpperCase() == id),
        );
        if (!exists) {
          _friends.add({
            'id': id,
            'name': name,
            'photoUrl': (req['photoUrl'] ?? '').toString().trim(),
            'radarOpen': true,
            'friendAllowedMe': true,
            'friendBlockedMe': false,
            'sosEnabled': false,
            'deadManSwitchEnabled': false,
          });
          _friends.sort((a, b) => _normKey((a['name'] ?? '').toString())
              .compareTo(_normKey((b['name'] ?? '').toString())));
        }
      });
      _schedulePersist(syncCloud: true);
      _setLookupNotice('تمت إضافة $name إلى الأصدقاء');
    });
  }

  Future<void> _rejectFriendRequest(Map<String, dynamic> req) async {
    final outgoing = req['outgoing'] == true;
    final name = (req['name'] ?? '').toString().trim();
    final id = (req['id'] ?? '').toString().trim().toUpperCase();

    await _runLocked('friend_req_$id', () async {
      bool deletedCloud = false;
      final targetKey = _accountDocKey(name, id);
      // 🔧 FIX: myDocKey = ID
      final myDocKey = _profileDocKey(_accountId);
      final fromDocId = id.isNotEmpty ? id : _normKey(name);

      try {
        if (outgoing) {
          if (targetKey.isNotEmpty && _accountId.isNotEmpty) {
            await FirebaseFirestore.instance
                .collection('elnaseh_usernames')
                .doc(targetKey)
                .collection('friend_requests')
                .doc(_accountId)
                .delete()
                .timeout(const Duration(seconds: 4));
            deletedCloud = true;
          }
        } else {
          if (myDocKey.isNotEmpty && fromDocId.isNotEmpty) {
            await FirebaseFirestore.instance
                .collection('elnaseh_usernames')
                .doc(myDocKey)
                .collection('friend_requests')
                .doc(fromDocId)
                .delete()
                .timeout(const Duration(seconds: 4));
            deletedCloud = true;
          }
        }
      } catch (_) {
        deletedCloud = false;
      }

      if (!deletedCloud) {
        await _enqueueOfflineOp({
          'type': 'friend_request_reject',
          'dedupeKey': 'del_req_${outgoing ? targetKey : myDocKey}_$fromDocId',
          'outgoing': outgoing,
          'targetKey': targetKey,
          'fromId': _accountId,
          'myDocKey': myDocKey,
          'fromDocId': fromDocId,
        });
      }

      if (!mounted) return;
      setState(() {
        _friendRequests.remove(req);
      });
      _schedulePersist(syncCloud: false);
      _setLookupNotice(outgoing ? 'تم إلغاء الطلب الصادر' : 'تم رفض الطلب');
    });
  }

  Future<void> _blockFromRequest(Map<String, dynamic> req) async {
    final name = (req['name'] ?? '').toString().trim();
    final id = (req['id'] ?? '').toString().trim().toUpperCase();
    await _rejectFriendRequest(req);
    await _blockFriend({'name': name, 'id': id});
  }

  Future<void> _toggleAllow(Map<String, dynamic> friend) async {
    final idx = _findFriendIndex(friend);
    if (idx < 0) return;
    final bound = _friends[idx];
    final name = (bound['name'] ?? '').toString();
    final id = (bound['id'] ?? '').toString().trim().toUpperCase();
    if (_isBlockedLocally(name, id) || bound['friendBlockedMe'] == true) {
      _setLookupNotice('ارفع الحظر أولاً لتفعيل السماح', isError: true);
      return;
    }
    await _runLocked('allow_$id', () async {
      final nextState = !(bound['radarOpen'] == true);
      if (!mounted) return;
      setState(() {
        bound['radarOpen'] = nextState;
      });
      await _persistAndSync(syncCloud: true);
      _setLookupNotice(
        nextState ? 'تم تفعيل السماح لـ $name' : 'تم إيقاف السماح عن $name',
      );
    });
  }

  Future<void> _toggleDdm(Map<String, dynamic> friend) async {
    final idx = _findFriendIndex(friend);
    if (idx < 0) return;
    final bound = _friends[idx];
    final name = (bound['name'] ?? '').toString();
    final id = (bound['id'] ?? '').toString().trim().toUpperCase();
    if (_isBlockedLocally(name, id) || bound['friendBlockedMe'] == true) {
      _setLookupNotice('ارفع الحظر أولاً لتفعيل DDM', isError: true);
      return;
    }
    if (id.isEmpty) {
      _setLookupNotice('لا يمكن تفعيل DDM بدون معرّف حساب', isError: true);
      return;
    }

    await _runLocked('ddm_$id', () async {
      final currentlyOn = bound['deadManSwitchEnabled'] == true;
      if (!currentlyOn) {
        final activeOthers = _countActiveDdm(excludeId: id, clamp: false);
        if (activeOthers >= _maxDdmFriends) {
          _setLookupNotice(
            'الحد الأقصى لـ DDM هو $_maxDdmFriends أصدقاء فقط',
            isError: true,
          );
          return;
        }
      }

      if (!mounted) return;
      setState(() {
        bound['deadManSwitchEnabled'] = !currentlyOn;
      });
      _schedulePersist(syncCloud: false);

      // 🔧 FIX: docKey = ID
      final docKey = _profileDocKey(_accountId);
      if (docKey.isNotEmpty) {
        try {
          await FirebaseFirestore.instance.runTransaction((tx) async {
            final userRef = FirebaseFirestore.instance
                .collection('elnaseh_usernames')
                .doc(docKey);
            final snap = await tx.get(userRef);
            if (!snap.exists) return;
            final ddm = List<String>.from(snap.data()?['ddmFriendIds'] ?? []);
            if (!currentlyOn) {
              if (!ddm.contains(id)) ddm.add(id);
            } else {
              ddm.remove(id);
            }
            tx.update(userRef, {
              'ddmFriendIds': ddm,
              'updatedAt': FieldValue.serverTimestamp(),
            });
          }).timeout(const Duration(seconds: 4));
        } catch (_) {
          await _enqueueOfflineOp({
            'type': 'profile_sync',
            'dedupeKey': 'profile_sync_$docKey',
          });
        }
      }

      final totalNow = _countActiveDdm();
      _setLookupNotice(
        !currentlyOn
            ? 'تم تفعيل DDM لـ $name ($totalNow/$_maxDdmFriends)'
            : 'تم إيقاف DDM عن $name ($totalNow/$_maxDdmFriends)',
      );
    });
  }

  Future<void> _openMessageForFriend(Map<String, dynamic> friend) async {
    final idx = _findFriendIndex(friend);
    final bound = idx >= 0 ? _friends[idx] : friend;
    final name = (bound['name'] ?? '').toString();
    final id = (bound['id'] ?? '').toString().trim().toUpperCase();
    final photoUrl = (bound['photoUrl'] ?? '').toString().trim();
    await _openPeerChatSheet(
      peerName: name,
      peerId: id,
      peerPhotoUrl: photoUrl,
    );
  }

  Future<void> _blockFriend(Map<String, dynamic> friend) async {
    final idx = _findFriendIndex(friend);
    final bound = idx >= 0 ? _friends[idx] : friend;
    final name = (bound['name'] ?? '').toString().trim();
    final id = (bound['id'] ?? '').toString().trim().toUpperCase();
    if (_isSelfAccount(name, id)) return;
    final label = name.isNotEmpty ? name : id;

    await _runLocked('block_$id', () async {
      if (!mounted) return;
      setState(() {
        bound['radarOpen'] = false;
        bound['sosEnabled'] = false;
        bound['deadManSwitchEnabled'] = false;
        if (idx >= 0) _friends.removeAt(idx);
        final already = _blocked.any((b) =>
            _normKey((b['name'] ?? '').toString()) == _normKey(name) ||
            (id.isNotEmpty &&
                _normKey((b['id'] ?? '').toString()) == _normKey(id)));
        if (!already && (name.isNotEmpty || id.isNotEmpty)) {
          _blocked.add({'name': name, 'id': id});
        }
      });
      _schedulePersist(syncCloud: true);
      _setLookupNotice('تم حظر $label');
    });
  }

  Future<void> _unblockUser(Map<String, dynamic> entry) async {
    final name = (entry['name'] ?? '').toString().trim();
    final id = (entry['id'] ?? '').toString().trim().toUpperCase();

    await _runLocked('block_$id', () async {
      if (!mounted) return;
      setState(() {
        _blocked.removeWhere((b) =>
            _normKey((b['name'] ?? '').toString()) == _normKey(name) &&
            _normKey((b['id'] ?? '').toString()) == _normKey(id));
        final displayName = name.isNotEmpty ? name : id;
        if (displayName.isEmpty || _isSelfAccount(displayName, id)) return;
        final exists = _friends.any(
          (f) =>
              _normKey((f['name'] ?? '').toString()) ==
                  _normKey(displayName) ||
              (id.isNotEmpty &&
                  (f['id'] ?? '').toString().toUpperCase() == id.toUpperCase()),
        );
        if (!exists) {
          _friends.add({
            'id': id,
            'name': displayName,
            'photoUrl': '',
            'radarOpen': false,
            'friendAllowedMe': true,
            'friendBlockedMe': false,
            'sosEnabled': false,
            'deadManSwitchEnabled': false,
          });
        }
      });
      _schedulePersist(syncCloud: true);
      unawaited(_refreshPeerRadarStatuses());
      _setLookupNotice('تم فك الحظر عن ${name.isNotEmpty ? name : id}');
    });
  }

  Future<void> _changeVisibilityMode(String mode) async {
    await _runLocked('visibility', () async {
      if (!mounted) return;
      setState(() => _visibilityMode = mode);
      await _persistAndSync(syncCloud: true);
      _setLookupNotice('تم تغيير وضع الظهور إلى: ${_visibilityLabel(mode)}');
    });
  }

  String _visibilityLabel(String mode) {
    switch (mode) {
      case 'none':
        return 'لا أحد';
      case 'selected':
        return 'محددون فقط';
      default:
        return 'الجميع';
    }
  }

  Widget _buildAccountAvatar({
    required String label,
    String? photoUrl,
    double radius = 20,
    Color borderColor = _accentCyan,
  }) {
    final cleanLabel = label.trim();
    final initial = cleanLabel.isNotEmpty ? cleanLabel[0] : '?';
    final provider = _resolveAvatarProvider(photoUrl ?? '');

    return Container(
      padding: const EdgeInsets.all(1.5),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: borderColor.withOpacity(0.55), width: 1.2),
      ),
      child: CircleAvatar(
        radius: radius,
        backgroundColor: _accentBlue.withOpacity(0.22),
        backgroundImage: provider,
        onBackgroundImageError: provider != null ? (_, __) {} : null,
        child: provider == null
            ? Text(
                initial,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              )
            : null,
      ),
    );
  }

  Widget _buildMetricChip(String label, Color color, {IconData? icon}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: color.withOpacity(0.11),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withOpacity(0.32)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[
            Icon(icon, size: 13, color: color),
            const SizedBox(width: 5),
          ],
          Text(
            label,
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              color: color,
              fontSize: 11,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRadarPanel(int ddmCount, int sosCount) {
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 10, 14, 6),
      decoration: BoxDecoration(
        color: _surfaceDark,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white12),
      ),
      child: Column(
        children: [
          InkWell(
            borderRadius: BorderRadius.circular(16),
            onTap: () => setState(
                () => _radarSettingsExpanded = !_radarSettingsExpanded),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  const Icon(Icons.radar, color: _accentCyan, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _pendingQueueCount > 0
                          ? 'الرادار • ${_visibilityLabel(_visibilityMode)} • بانتظار المزامنة ($_pendingQueueCount)'
                          : 'الرادار والخصوصية • ${_visibilityLabel(_visibilityMode)}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  Icon(
                    _radarSettingsExpanded
                        ? Icons.keyboard_arrow_up
                        : Icons.keyboard_arrow_down,
                    color: Colors.white54,
                  ),
                ],
              ),
            ),
          ),
          if (_radarSettingsExpanded) ...[
            const Divider(height: 1, color: Colors.white10),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SegmentedButton<String>(
                    style: SegmentedButton.styleFrom(
                      backgroundColor: _cardDark,
                      foregroundColor: Colors.white70,
                      selectedForegroundColor: Colors.white,
                      selectedBackgroundColor: _accentCyan.withOpacity(0.24),
                      side: const BorderSide(color: Colors.white24),
                      textStyle: const TextStyle(fontSize: 11.5),
                      visualDensity: VisualDensity.compact,
                    ),
                    segments: const [
                      ButtonSegment(value: 'all', label: Text('الجميع')),
                      ButtonSegment(value: 'selected', label: Text('محددون')),
                      ButtonSegment(value: 'none', label: Text('لا أحد')),
                    ],
                    selected: {_visibilityMode},
                    onSelectionChanged: (s) =>
                        unawaited(_changeVisibilityMode(s.first)),
                  ),
                  const SizedBox(height: 10),
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        _buildMetricChip(
                          'DDM $ddmCount/$_maxDdmFriends',
                          _accentAmber,
                          icon: Icons.health_and_safety,
                        ),
                        const SizedBox(width: 8),
                        _buildMetricChip(
                          'الاستغاثة $sosCount',
                          _accentRed,
                          icon: Icons.sos,
                        ),
                        const SizedBox(width: 8),
                        _buildMetricChip(
                          'المحظورون ${_blocked.length}',
                          _accentCyan,
                          icon: Icons.block,
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 10),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton.icon(
                      onPressed: () => unawaited(_clearStaleAccountCache()),
                      icon: const Icon(Icons.cleaning_services_outlined,
                          size: 15, color: Colors.white70),
                      label: const Text(
                        'مسح كاش الحسابات المحلي',
                        style: TextStyle(color: Colors.white70, fontSize: 11.5),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildSearchSuggestionsBox() {
    if (_addQuery.isEmpty || _searchSuggestions.isEmpty) {
      return const SizedBox.shrink();
    }
    return Container(
      margin: const EdgeInsets.fromLTRB(14, 0, 14, 6),
      constraints: const BoxConstraints(maxHeight: 210),
      decoration: BoxDecoration(
        color: _surfaceDark,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: _accentCyan.withOpacity(0.32)),
      ),
      child: ListView.separated(
        shrinkWrap: true,
        padding: const EdgeInsets.symmetric(vertical: 6),
        itemCount: _searchSuggestions.length,
        separatorBuilder: (_, __) =>
            const Divider(height: 1, color: Colors.white10),
        itemBuilder: (_, i) {
          final acc = _searchSuggestions[i];
          final name = (acc['name'] ?? '').toString();
          final id = (acc['id'] ?? '').toString();
          final photoUrl = (acc['photoUrl'] ?? '').toString();
          final inFriends = acc['inFriends'] == true;
          return ListTile(
            dense: true,
            leading: _buildAccountAvatar(
              label: name.isNotEmpty ? name : id,
              photoUrl: photoUrl,
              radius: 17,
            ),
            title: Text(
              name.isNotEmpty ? name : id,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 13,
                fontWeight: FontWeight.bold,
              ),
            ),
            subtitle: Text(
              id.isNotEmpty ? id : 'حساب مؤكد',
              style: const TextStyle(color: _accentCyan, fontSize: 11),
            ),
            trailing: inFriends
                ? _buildMetricChip('صديق', _accentGreen)
                : TextButton(
                    onPressed: () =>
                        unawaited(_sendFriendRequestToAccount(acc)),
                    child: const Text(
                      'إرسال طلب',
                      style: TextStyle(color: _accentBlue, fontSize: 11.5),
                    ),
                  ),
            onTap: () => unawaited(_showFoundAccountDialog(acc)),
          );
        },
      ),
    );
  }

  Widget _buildEmptyState({
    required IconData icon,
    required String title,
    required String subtitle,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 28),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: _cardDark,
                shape: BoxShape.circle,
                border: Border.all(color: Colors.white12),
              ),
              child: Icon(icon, color: _accentCyan, size: 28),
            ),
            const SizedBox(height: 12),
            Text(
              title,
              textAlign: TextAlign.center,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 14.5,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 4),
            Text(
              subtitle,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white54, fontSize: 12),
            ),
            if (actionLabel != null && onAction != null) ...[
              const SizedBox(height: 14),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  side: BorderSide(color: _accentCyan.withOpacity(0.55)),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12),
                  ),
                ),
                onPressed: onAction,
                child: Text(
                  actionLabel,
                  style: const TextStyle(
                    color: _accentCyan,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFriendsList({required bool onlyRadarOpen}) {
    final q = _searchQuery.trim();
    final scored = <MapEntry<int, Map<String, dynamic>>>[];

    for (final f in _friends) {
      final name = (f['name'] ?? '').toString();
      final id = (f['id'] ?? '').toString();
      if (_isSelfAccount(name, id)) continue;
      if (_isBlockedLocally(name, id) || f['friendBlockedMe'] == true) {
        continue;
      }
      final radarVisible = _isFriendRadarOpenForMe(f);
      if (onlyRadarOpen && !radarVisible) {
        continue;
      }
      if (q.isEmpty) {
        scored.add(MapEntry(0, f));
      } else {
        final rank = _rankMatch(query: q, name: name, id: id);
        if (rank >= 0) {
          scored.add(MapEntry(rank, f));
        }
      }
    }

    if (q.isNotEmpty) {
      scored.sort((a, b) => b.key.compareTo(a.key));
    }
    final items = scored.map((e) => e.value).toList();

    if (items.isEmpty) {
      return _buildEmptyState(
        icon: onlyRadarOpen ? Icons.radar : Icons.people_outline,
        title: onlyRadarOpen
            ? 'لا يوجد أصدقاء ظاهرون على الرادار'
            : 'لا توجد حسابات مطابقة',
        subtitle: onlyRadarOpen
            ? 'فعّل السماح لصديق أو غيّر وضع الظهور إلى الجميع.'
            : 'ابحث عن حساب مؤكد من الحقل العلوي لإرسال طلب صداقة.',
        actionLabel: onlyRadarOpen ? 'إعدادات الرادار' : null,
        onAction: onlyRadarOpen
            ? () => setState(() => _radarSettingsExpanded = true)
            : null,
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 22),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (_, idx) {
        final item = items[idx];
        final name = (item['name'] ?? '').toString();
        final id = (item['id'] ?? '').toString();
        final photoUrl = (item['photoUrl'] ?? '').toString();
        final allowOn = item['radarOpen'] == true;
        final ddmOn = item['deadManSwitchEnabled'] == true;
        final msgCount =
            (_messagesByPeer[_peerThreadKey(name: name, id: id)] ?? const [])
                .length;

        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: _cardDark,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(
              color: ddmOn
                  ? _accentAmber.withOpacity(0.45)
                  : (allowOn
                      ? _accentCyan.withOpacity(0.24)
                      : Colors.white10),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _buildAccountAvatar(
                    label: name,
                    photoUrl: photoUrl,
                    borderColor: ddmOn ? _accentAmber : _accentCyan,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        if (id.isNotEmpty)
                          Text(
                            id,
                            style: const TextStyle(
                              color: _accentCyan,
                              fontSize: 11.5,
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (widget.onOpenPeerPosts != null)
                    IconButton(
                      tooltip: 'منشورات الحساب',
                      icon: const Icon(
                        Icons.article_outlined,
                        color: Colors.white70,
                        size: 20,
                      ),
                      onPressed: () => widget.onOpenPeerPosts!(name, id),
                    ),
                  if (ddmOn) _buildMetricChip('DDM', _accentAmber),
                ],
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      backgroundColor: _accentBlue.withOpacity(0.12),
                      side: const BorderSide(color: _accentBlue),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () => unawaited(_openMessageForFriend(item)),
                    icon: const Icon(
                      Icons.chat_bubble_outline,
                      size: 15,
                      color: _accentBlue,
                    ),
                    label: Text(
                      msgCount > 0 ? 'مراسلة ($msgCount)' : 'مراسلة',
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      backgroundColor:
                          allowOn ? _accentCyan.withOpacity(0.1) : null,
                      side: BorderSide(
                        color: allowOn ? _accentCyan : Colors.white24,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () => unawaited(_toggleAllow(item)),
                    icon: Icon(
                      allowOn ? Icons.check_circle : Icons.radar,
                      size: 15,
                      color: allowOn ? _accentCyan : Colors.white54,
                    ),
                    label: Text(
                      allowOn ? 'السماح: مفعل' : 'السماح',
                      style: TextStyle(
                        color: allowOn ? _accentCyan : Colors.white70,
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      backgroundColor:
                          ddmOn ? _accentAmber.withOpacity(0.12) : null,
                      side: BorderSide(
                        color: ddmOn ? _accentAmber : Colors.white24,
                      ),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () => unawaited(_toggleDdm(item)),
                    icon: Icon(
                      ddmOn
                          ? Icons.health_and_safety
                          : Icons.health_and_safety_outlined,
                      size: 15,
                      color: ddmOn ? _accentAmber : Colors.white54,
                    ),
                    label: Text(
                      ddmOn ? 'DDM: مفعل' : 'DDM',
                      style: TextStyle(
                        color: ddmOn ? _accentAmber : Colors.white70,
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      backgroundColor: _accentRed.withOpacity(0.08),
                      side: const BorderSide(color: _accentRed),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () => unawaited(_blockFriend(item)),
                    icon: const Icon(Icons.block, size: 15, color: _accentRed),
                    label: const Text(
                      'حظر',
                      style: TextStyle(
                        color: _accentRed,
                        fontSize: 11.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildRequestsList({required bool outgoingOnly}) {
    final q = _searchQuery.trim();
    final source = outgoingOnly ? _outgoingRequests : _incomingRequests;
    final items = source.where((req) {
      if (q.isEmpty) return true;
      final n = (req['name'] ?? '').toString();
      final id = (req['id'] ?? '').toString();
      return _rankMatch(query: q, name: n, id: id) >= 0;
    }).toList();

    if (items.isEmpty) {
      return _buildEmptyState(
        icon: outgoingOnly ? Icons.outbox_outlined : Icons.move_to_inbox,
        title: outgoingOnly ? 'لا توجد طلبات صادرة' : 'لا توجد طلبات واردة',
        subtitle: outgoingOnly
            ? 'الطلبات التي ترسلها تظهر هنا حتى يتم قبولها أو إلغاؤها.'
            : 'الطلبات الواردة من الحسابات الأخرى ستظهر هنا.',
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 22),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, idx) {
        final req = items[idx];
        final name = (req['name'] ?? '').toString();
        final id = (req['id'] ?? '').toString();
        final photoUrl = (req['photoUrl'] ?? '').toString();

        return Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: _cardDark,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: outgoingOnly
                  ? Colors.white12
                  : _accentBlue.withOpacity(0.32),
            ),
          ),
          child: Row(
            children: [
              _buildAccountAvatar(
                label: name,
                photoUrl: photoUrl,
                borderColor: outgoingOnly ? Colors.white38 : _accentBlue,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      id.isNotEmpty
                          ? (outgoingOnly ? '$id • قيد الانتظار' : '$id • وارد')
                          : (outgoingOnly ? 'قيد الانتظار' : 'طلب وارد'),
                      style: TextStyle(
                        color: outgoingOnly ? Colors.white54 : _accentCyan,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              if (!outgoingOnly) ...[
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _accentBlue,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: () => unawaited(_acceptFriendRequest(req)),
                  child: const Text(
                    'قبول',
                    style: TextStyle(color: Colors.white, fontSize: 11.5),
                  ),
                ),
                const SizedBox(width: 6),
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: _accentRed),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: () => unawaited(_rejectFriendRequest(req)),
                  child: const Text(
                    'رفض',
                    style: TextStyle(color: _accentRed, fontSize: 11.5),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: 'حظر',
                  visualDensity: VisualDensity.compact,
                  icon: const Icon(Icons.block, color: _accentRed, size: 18),
                  onPressed: () => unawaited(_blockFromRequest(req)),
                ),
              ] else ...[
                OutlinedButton(
                  style: OutlinedButton.styleFrom(
                    side: const BorderSide(color: Colors.white38),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(10),
                    ),
                  ),
                  onPressed: () => unawaited(_rejectFriendRequest(req)),
                  child: const Text(
                    'إلغاء',
                    style: TextStyle(color: Colors.white70, fontSize: 11.5),
                  ),
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildBlockedList() {
    final q = _searchQuery.trim();
    final items = _blocked.where((b) {
      if (q.isEmpty) return true;
      final name = (b['name'] ?? '').toString();
      final id = (b['id'] ?? '').toString();
      return _rankMatch(query: q, name: name, id: id) >= 0;
    }).toList();

    if (items.isEmpty) {
      return _buildEmptyState(
        icon: Icons.verified_user_outlined,
        title: 'لا توجد حسابات محظورة',
        subtitle: 'الحسابات التي تحظرها تُعزل هنا وتُمنع من الظهور والطلبات.',
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 22),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, idx) {
        final b = items[idx];
        final name = (b['name'] ?? '').toString();
        final id = (b['id'] ?? '').toString();
        final label = name.isNotEmpty ? name : id;
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: _cardDark,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: _accentRed.withOpacity(0.28)),
          ),
          child: Row(
            children: [
              _buildAccountAvatar(label: label, borderColor: _accentRed),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    if (id.isNotEmpty)
                      Text(
                        id,
                        style: const TextStyle(
                          color: _accentCyan,
                          fontSize: 11.5,
                        ),
                      ),
                  ],
                ),
              ),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: _accentCyan),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => unawaited(_unblockUser(b)),
                child: const Text(
                  'فك الحظر',
                  style: TextStyle(
                    color: _accentCyan,
                    fontSize: 12,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final openCount = _friends.where((f) => _isFriendRadarOpenForMe(f)).length;
    final incomingCount = _incomingRequests.length;
    final outgoingCount = _outgoingRequests.length;
    final ddmCount = _countActiveDdm();
    final sosCount = _countActiveSos();

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _surfaceDark,
          elevation: 0,
          actions: [
            if (_canSwitchAccount)
              IconButton(
                tooltip: 'تبديل حساب (تجريب)',
                icon: const Icon(Icons.science_outlined, color: _accentAmber),
                onPressed: () => unawaited(_openTestAccountSwitcherDialog()),
              ),
            IconButton(
              tooltip: 'مزامنة وتحديث',
              icon: const Icon(Icons.refresh, color: _accentCyan),
              onPressed: () async {
                setState(() => _loading = true);
                await _syncOfflineQueue(silent: false);
                await _refreshPeerRadarStatuses();
                await _persistAndSync(syncCloud: true);
                if (mounted) setState(() => _loading = false);
              },
            ),
          ],
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (_accountName.isNotEmpty)
                Text(
                  _accountName,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              if (_accountId.isNotEmpty)
                Text(
                  _accountId,
                  style: const TextStyle(color: _accentCyan, fontSize: 11),
                ),
            ],
          ),
          bottom: TabBar(
            controller: _tabController,
            isScrollable: true,
            tabAlignment: TabAlignment.start,
            indicatorColor: _accentCyan,
            labelColor: Colors.white,
            unselectedLabelColor: Colors.white54,
            tabs: [
              Tab(text: 'الأصدقاء ${_friends.length}'),
              Tab(text: 'الرادار $openCount'),
              Tab(text: 'الوارد $incomingCount'),
              Tab(text: 'الصادر $outgoingCount'),
              Tab(text: 'المحظورون ${_blocked.length}'),
            ],
          ),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator(color: _accentCyan))
            : Column(
                children: [
                  _buildRadarPanel(ddmCount, sosCount),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _searchQuery = v),
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'تصفية القائمة بالاسم أو المعرّف...',
                        hintStyle: const TextStyle(color: Colors.white38),
                        prefixIcon:
                            const Icon(Icons.search, color: Colors.white54),
                        suffixIcon: _searchQuery.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear,
                                    color: Colors.white54, size: 18),
                                onPressed: () {
                                  _searchCtrl.clear();
                                  setState(() => _searchQuery = '');
                                },
                              )
                            : null,
                        filled: true,
                        fillColor: _cardDark,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                          borderSide: BorderSide.none,
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _quickAddCtrl,
                            textInputAction: TextInputAction.search,
                            onChanged: _onAddQueryChanged,
                            onSubmitted: (val) =>
                                unawaited(_lookupAccountOnEnter(val)),
                            style: const TextStyle(
                                color: Colors.white, fontSize: 13),
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: 'بحث عن حساب مؤكد (اسم أو معرّف)...',
                              hintStyle: const TextStyle(color: Colors.white38),
                              filled: true,
                              fillColor: _cardDark,
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: _accentBlue,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: _lookupBusy
                              ? null
                              : () => unawaited(_sendFriendRequest()),
                          child: _lookupBusy
                              ? const SizedBox(
                                  width: 16,
                                  height: 16,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2,
                                    color: Colors.white,
                                  ),
                                )
                              : const Text(
                                  'إرسال طلب',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                    fontSize: 12,
                                  ),
                                ),
                        ),
                      ],
                    ),
                  ),
                  _buildSearchSuggestionsBox(),
                  if (_lookupBanner != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
                      child: GestureDetector(
                        onTap: () {
                          _bannerTimer?.cancel();
                          if (mounted) setState(() => _lookupBanner = null);
                        },
                        child: Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: (_lookupBannerError
                                    ? _accentRed
                                    : _accentGreen)
                                .withOpacity(0.14),
                            borderRadius: BorderRadius.circular(10),
                            border: Border.all(
                              color: (_lookupBannerError
                                      ? _accentRed
                                      : _accentGreen)
                                  .withOpacity(0.42),
                            ),
                          ),
                          child: Text(
                            _lookupBanner!,
                            style: TextStyle(
                              color: _lookupBannerError
                                  ? _accentRed
                                  : _accentGreen,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ),
                    ),
                  Expanded(
                    child: TabBarView(
                      controller: _tabController,
                      children: [
                        _buildFriendsList(onlyRadarOpen: false),
                        _buildFriendsList(onlyRadarOpen: true),
                        _buildRequestsList(outgoingOnly: false),
                        _buildRequestsList(outgoingOnly: true),
                        _buildBlockedList(),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
