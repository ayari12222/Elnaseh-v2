import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:torch_light/torch_light.dart';
import 'package:vibration/vibration.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:image_picker/image_picker.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'friend_sync_service.dart';
import 'radar_screen.dart';
import 'social_accounts_screen.dart';
import '../post_studio_screen.dart';
import '../services/guest_identity_service.dart';

// ═══════════════════════════════════════════════════════════════
//  RadioPreset
// ═══════════════════════════════════════════════════════════════
class RadioPreset {
  final String name;
  final String url;
  const RadioPreset({required this.name, required this.url});
}

// ═══════════════════════════════════════════════════════════════
//  HomeScreenV9
// ═══════════════════════════════════════════════════════════════
class HomeScreenV9 extends StatefulWidget {
  const HomeScreenV9({super.key});
  @override
  State<HomeScreenV9> createState() => _HomeScreenV9State();
}

class _HomeScreenV9State extends State<HomeScreenV9> {
  // ── Assets & Keys ────────────────────────────────────────────
  static const String _sosSoundAsset = 'war-alarm-sound-long.mp3';
  static const String _radioFreqsKey = 'elnaseh_user_radio_freqs_v1';
  static const String _radioUrlsKey = 'elnaseh_user_radio_urls_v1';
  static const String _activeRadioIndexKey = 'elnaseh_active_radio_idx_v1';
  static const String _postDraftKey = 'elnaseh_post_draft_v1';
  static const String _allowMessagesKey = 'elnaseh_allow_messages_v1';
  static const String _messagesFromFriendsOnlyKey = 'elnaseh_msg_friends_only_v1';
  static const String _blockedUsersKey = 'elnaseh_blocked_users_v1';
  static const String _friendsListKey = 'elnaseh_friends_list_v1';
  static const String _radarOpenFriendsKey = 'elnaseh_radar_open_friends_v1';
  static const String _avatarKey = 'elnaseh_user_avatar_b64_v1';
  static const String _secretPinKey = 'elnaseh_secret_pin_v1';
  static const String _userNameKey = 'elnaseh_user_name_v1';

  static const String _secAccountPinHashKey = 'elnaseh_sec_account_pin_hash_v1';
  static const String _secAdminPinHashKey = 'elnaseh_sec_admin_pin_hash_v1';
  static const String _secAdminSessionKey = 'elnaseh_sec_admin_session_v1';
  static const String _secAdminSessionExpiryKey = 'elnaseh_sec_admin_session_exp_v1';
  static const String _secAdminSessionUidKey = 'elnaseh_sec_admin_session_uid_v1';

  // ── Limits & Durations ───────────────────────────────────────
  static const int _postsPageLimit = 20;
  static const int _maxAvatarBytes = 1500000;
  static const int _maxDecodedImageBytes = 2500000;
  static const int _maxImageCacheBytes = 52428800;
  static const int _maxFlashFailures = 5;
  static const int _maxCommentLength = 500;
  static const Duration _commentRateLimit = Duration(seconds: 4);
  static const Duration _adminSessionTtl = Duration(hours: 12);
  static const Duration _stopSosMaxWait = Duration(seconds: 5);
  static const Duration _unusedControllerTtl = Duration(minutes: 1);
  static const Duration _fbTimeout = Duration(seconds: 8);

  // ── Colors ───────────────────────────────────────────────────
  static const Color _bgDark = Color(0xFF0C0F14);
  static const Color _surfaceDark = Color(0xFF151A22);
  static const Color _cardDark = Color(0xFF1D2430);
  static const Color _accentBlue = Color(0xFF1E88E5);
  static const Color _accentCyan = Color(0xFF00E5FF);
  static const Color _sosRed = Color(0xFFD32F2F);

  // ── Presets ──────────────────────────────────────────────────
  static const List<RadioPreset> _radioPresets = [
    RadioPreset(name: 'اذاعة القران الكريم - السعودية', url: 'https://stream.radiojar.com/8s5u5t6tvzuvv'),
    RadioPreset(name: 'اذاعة الرياض', url: 'https://stream.radiojar.com/2x5z8n9tvzuvv'),
    RadioPreset(name: 'اذاعة نداء الاسلام', url: 'https://stream.radiojar.com/4g6w9p7tvzuvv'),
    RadioPreset(name: 'موزاييك FM - تونس', url: 'https://radio.mosaiquefm.net/mosalive'),
    RadioPreset(name: 'الاذاعة الوطنية - تونس', url: 'https://rtstream.radionationale.tn/live'),
    RadioPreset(name: 'اذاعة الشباب - تونس', url: 'https://rtstream.radiojeunes.tn/live'),
  ];

  static const List<String> _defaultRadioNames = [
    'اذاعة القران الكريم - السعودية',
    'اذاعة الرياض',
    'موزاييك FM - تونس',
  ];

  static const List<String> _defaultRadioUrls = [
    'https://stream.radiojar.com/8s5u5t6tvzuvv',
    'https://stream.radiojar.com/2x5z8n9tvzuvv',
    'https://radio.mosaiquefm.net/mosalive',
  ];

  // ── State fields ─────────────────────────────────────────────
  int _currentIndex = 0;
  int _activeRadioIndex = 0;
  int _playToken = 0;
  int _flashFailCount = 0;
  String _selectedCategory = 'الكل';
  String _userName = '';
  String _userId = '';
  String _authUid = '';
  bool _isDisposed = false;
  bool _isDialogOpen = false;
  bool _skipAdminDeleteConfirm = false;
  Uint8List? _avatarBytes;
  DateTime? _lastCommentSentAt;

  String _radarVisibilityMode = 'all';
  List<String> _friendsList = [];
  List<String> _radarOpenFriends = [];
  bool _allowMessages = true;
  bool _messagesFriendsOnly = false;
  List<String> _blockedUsers = [];

  final Map<String, PageController> _categoryControllers = {};
  final Map<String, Timer> _controllerCleanupTimers = {};
  final ImagePicker _picker = ImagePicker();
  final FlutterSecureStorage _secureStorage = const FlutterSecureStorage();
  final Random _secureRandom = Random.secure();
  final FriendSyncService _friendSyncService = FriendSyncService();

  bool _isSosActive = false;
  bool _isFlashOn = false;
  bool _torchBusy = false;
  bool _isTogglingSos = false;
  bool _isRadioActive = false;
  bool _isRadioLoading = false;
  bool _hasSavedDraft = false;
  bool _isAdmin = false;   // ← FIX: false افتراضياً

  Future<void>? _activeSosToggleFuture;

  List<String> _radioFrequencies = List<String>.from(_defaultRadioNames);
  List<String> _radioUrls = List<String>.from(_defaultRadioUrls);
  List<String> _dynamicCategories = ['الكل'];

  Timer? _flashTimer;
  Timer? _vibrationTimer;

  final AudioPlayer _audioPlayer = AudioPlayer();
  final AudioPlayer _radioPlayer = AudioPlayer();
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final FirebaseAuth _firebaseAuth = FirebaseAuth.instance;

  late final Stream<List<Map<String, dynamic>>> _postsStream;

  // ═══════════════════════════════════════════════════════════
  //  initState / dispose
  // ═══════════════════════════════════════════════════════════
  @override
  void initState() {
    super.initState();
    PaintingBinding.instance.imageCache.maximumSizeBytes = _maxImageCacheBytes;
    _postsStream = _firestore
        .collection('announcements')
        .orderBy('created_at', descending: true)
        .limit(_postsPageLimit)
        .snapshots()
        .map((snap) {
          final list = <Map<String, dynamic>>[];
          for (final doc in snap.docs) {
            final map = <String, dynamic>{};
            doc.data().forEach((k, v) => map[k.toString()] = v);
            map['id'] = doc.id;
            list.add(map);
          }
          return list;
        })
        .distinct((prev, next) {
          if (prev.length != next.length) return false;
          for (int i = 0; i < prev.length; i++) {
            if (prev[i]['id'] != next[i]['id']) return false;
            if (prev[i]['tag'] != next[i]['tag']) return false;
            if (prev[i]['image'] != next[i]['image']) return false;
            if (prev[i]['image_url'] != next[i]['image_url']) return false;
            if (prev[i]['content'] != next[i]['content']) return false;
            if (prev[i]['likes'] != next[i]['likes']) return false;
            if (prev[i]['comments'] != next[i]['comments']) return false;
          }
          return true;
        });
    _initializeAppState();
  }

  Future<bool> _ensureFirebaseSession() async {
    try {
      User? user = _firebaseAuth.currentUser;
      if (user == null) {
        final cred = await _firebaseAuth.signInAnonymously().timeout(_fbTimeout);
        user = cred.user;
      }
      if (user != null && user.uid.trim().isNotEmpty) {
        _authUid = user.uid.trim();
        return true;
      }
      return false;
    } catch (e, st) {
      _logError('ensureFirebaseSession', e, st);
      return false;
    }
  }

  Future<void> _initializeAppState() async {
    await _ensureFirebaseSession();
    if (_isDisposed || !mounted) return;
    await _loadAccountSettings();
    if (_isDisposed || !mounted) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      await _purgePlainPinFromPrefs(prefs);
    } catch (e, st) {
      _logError('initializeAppState.purgePrefs', e, st);
    }
    if (_isDisposed || !mounted) return;
    if (_authUid.isNotEmpty) {
      await _restoreAdminSession();
    }
    if (_isDisposed || !mounted) return;
    await _fetchCategories();
    if (_isDisposed || !mounted) return;
    await _loadRadioSettings();
    if (_isDisposed || !mounted) return;
    await _checkDraftStatus();
  }

  @override
  void dispose() {
    _isDisposed = true;
    _playToken++;
    _flashTimer?.cancel();
    _vibrationTimer?.cancel();
    for (final t in _controllerCleanupTimers.values) t.cancel();
    _controllerCleanupTimers.clear();
    for (final c in _categoryControllers.values) c.dispose();
    _categoryControllers.clear();
    _audioPlayer.dispose();
    _radioPlayer.dispose();
    Future.microtask(() async {
      try { await TorchLight.disableTorch(); } catch (_) {}
      try { await Vibration.cancel(); } catch (_) {}
    });
    super.dispose();
  }

  // ═══════════════════════════════════════════════════════════
  //  Controllers per category
  // ═══════════════════════════════════════════════════════════
  PageController _controllerForCategory(String category) {
    final existing = _categoryControllers[category];
    if (existing != null) {
      _scheduleControllerCleanup(category);
      return existing;
    }
    final created = PageController();
    _categoryControllers[category] = created;
    _scheduleControllerCleanup(category);
    return created;
  }

  void _scheduleControllerCleanup(String category) {
    _controllerCleanupTimers[category]?.cancel();
    _controllerCleanupTimers[category] = Timer(_unusedControllerTtl, () {
      if (_isDisposed || category == _selectedCategory) return;
      _controllerCleanupTimers.remove(category)?.cancel();
      _categoryControllers.remove(category)?.dispose();
    });
  }

  // ═══════════════════════════════════════════════════════════
  //  Helpers
  // ═══════════════════════════════════════════════════════════
  void _logError(String tag, Object error, StackTrace stackTrace) {
    debugPrint('[HomeScreenV9][$tag] $error');
    debugPrintStack(stackTrace: stackTrace, label: tag);
  }

  void _showSnack(String message, {Color backgroundColor = _cardDark}) {
    if (_isDisposed || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_isDisposed || !mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger == null) return;
      messenger.removeCurrentSnackBar();
      messenger.showSnackBar(SnackBar(content: Text(message), backgroundColor: backgroundColor));
    });
  }

  List<String> _toStringList(List<dynamic> items) {
    final out = <String>[];
    for (final x in items) {
      final s = x.toString().trim();
      if (s.isNotEmpty) out.add(s);
    }
    return out;
  }

  String _currentStationName() {
    if (_radioFrequencies.isEmpty) return 'راديو';
    final idx = _activeRadioIndex.clamp(0, _radioFrequencies.length - 1);
    return _radioFrequencies[idx];
  }

  String _normalizeForSort(String input) {
    return input
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll(RegExp(r'[\u200B-\u200F\u202A-\u202E\uFEFF]'), '')
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ة', 'ه')
        .replaceAll('ؤ', 'و')
        .replaceAll('ئ', 'ي');
  }

  void _sortFriendsAlphabetically(List<String> list) {
    list.sort((a, b) => _normalizeForSort(a).compareTo(_normalizeForSort(b)));
  }

  List<String> _cleanList(dynamic rawList, {bool sortAlpha = false}) {
    if (rawList is! List) return <String>[];
    final cleaned = <String>[];
    for (final item in rawList) {
      final text = item.toString().replaceAll(RegExp(r'[\u200B-\u200F\u202A-\u202E\uFEFF]'), '').trim();
      if (text.isEmpty) continue;
      final norm = _normalizeForSort(text);
      if (!cleaned.any((existing) => _normalizeForSort(existing) == norm)) {
        cleaned.add(text);
      }
    }
    if (sortAlpha) _sortFriendsAlphabetically(cleaned);
    return cleaned;
  }

  String _hashPinValue(String pin) => sha256.convert(utf8.encode(pin.trim())).toString();

  Future<String?> _readSecurePinHash(String key) async {
    try {
      final val = await _secureStorage.read(key: key);
      return (val != null && val.trim().isNotEmpty) ? val.trim() : null;
    } catch (e, st) {
      _logError('readSecurePinHash', e, st);
      return null;
    }
  }

  Future<void> _writeSecurePinHash(String key, String pin) async {
    if (pin.trim().isEmpty) return;
    try {
      await _secureStorage.write(key: key, value: _hashPinValue(pin));
    } catch (e, st) {
      _logError('writeSecurePinHash', e, st);
    }
  }

  // ═══════════════════════════════════════════════════════════
  //  Admin session
  // ═══════════════════════════════════════════════════════════
  String _effectiveOwnerKey() {
    if (_authUid.trim().isNotEmpty) return _authUid.trim();
    if (_userId.trim().isNotEmpty) return _userId.trim().toUpperCase();
    return 'LOCAL_OWNER';
  }

  Future<void> _invalidateAdminSession() async {
    try {
      await _secureStorage.delete(key: _secAdminSessionKey);
      await _secureStorage.delete(key: _secAdminSessionExpiryKey);
      await _secureStorage.delete(key: _secAdminSessionUidKey);
    } catch (e, st) {
      _logError('invalidateAdminSession', e, st);
    }
    if (!_isDisposed && mounted) {
      setState(() => _isAdmin = false);
    }
  }

  Future<void> _restoreAdminSession() async {
    if (_authUid.trim().isEmpty) return;
    try {
      final token = await _secureStorage.read(key: _secAdminSessionKey);
      final adminHash = await _readSecurePinHash(_secAdminPinHashKey);
      final expRaw = await _secureStorage.read(key: _secAdminSessionExpiryKey);
      final savedUid = await _secureStorage.read(key: _secAdminSessionUidKey);
      final currentKey = _effectiveOwnerKey();

      if (token == null || token.trim().isEmpty || adminHash == null || expRaw == null) {
        await _invalidateAdminSession();
        return;
      }
      if (savedUid != null && savedUid.trim().isNotEmpty && savedUid.trim() != currentKey) {
        await _invalidateAdminSession();
        return;
      }
      final expMs = int.tryParse(expRaw.trim());
      if (expMs == null || DateTime.now().millisecondsSinceEpoch > expMs) {
        await _invalidateAdminSession();
        return;
      }
      if (!_isDisposed && mounted) {
        setState(() => _isAdmin = true);
      }
    } catch (e, st) {
      _logError('restoreAdminSession', e, st);
    }
  }

  Future<void> _persistAdminSession(String adminHash) async {
    try {
      final currentKey = _effectiveOwnerKey();
      final expiry = DateTime.now().add(_adminSessionTtl);
      final nonce = base64UrlEncode(List<int>.generate(32, (_) => _secureRandom.nextInt(256)));
      final sessionVal = sha256
          .convert(utf8.encode('$adminHash|$currentKey|${expiry.millisecondsSinceEpoch}|$nonce'))
          .toString();
      await _secureStorage.write(key: _secAdminSessionKey, value: sessionVal);
      await _secureStorage.write(key: _secAdminSessionExpiryKey, value: expiry.millisecondsSinceEpoch.toString());
      await _secureStorage.write(key: _secAdminSessionUidKey, value: currentKey);
    } catch (e, st) {
      _logError('persistAdminSession', e, st);
    }
  }

  Future<void> _purgePlainPinFromPrefs(SharedPreferences prefs) async {
    try {
      await prefs.remove(_secretPinKey);
      await prefs.remove('elnaseh_secret_pin');
      await prefs.remove('secret_pin');
      await prefs.remove('secretPin');
      await prefs.remove('user_pin');
      await prefs.remove('userPin');
      await prefs.remove('account_pin');
      await prefs.remove('accountPin');
      await prefs.remove('pin');
    } catch (e, st) {
      _logError('purgePlainPinFromPrefs', e, st);
    }
  }

  // ═══════════════════════════════════════════════════════════
  //  Peer merge / friend sync
  // ═══════════════════════════════════════════════════════════
  Map<String, dynamic> _mergePeerEntry(
    Map<String, dynamic>? existingPeer, {
    required String id,
    required String name,
    required bool isOnlinePeer,
    required bool radarVisible,
    required bool friendAllowedMe,
  }) {
    final merged = <String, dynamic>{};
    if (existingPeer != null) {
      existingPeer.forEach((k, v) => merged[k.toString()] = v);
    }
    final previousOnline = merged['isOnline'] == true;
    merged['id'] = id;
    merged['name'] = name;
    merged['isOnline'] = isOnlinePeer || previousOnline;
    merged['radarVisible'] = radarVisible;
    merged['friendAllowedMe'] = friendAllowedMe;
    return merged;
  }

  Future<void> _syncHomeWithFriendService({
    required String accountId,
    required String accountName,
    required String visibilityMode,
    required List<String> friends,
    required List<String> openRadarFriends,
    required List<String> blockedUsers,
  }) async {
    if (_isDisposed) return;
    try {
      final cleanId = accountId.trim().isNotEmpty ? accountId.trim().toUpperCase() : 'NS-6844';
      final cleanName = accountName.trim().isNotEmpty ? accountName.trim() : 'مستخدم';

      _friendSyncService.updateAccountIdentity(accountId: cleanId, accountName: cleanName);

      final blockedNormSet = <String>{};
      for (final b in blockedUsers) {
        final n = _normalizeForSort(b);
        if (n.isNotEmpty) blockedNormSet.add(n);
      }
      final openNormSet = <String>{};
      for (final o in openRadarFriends) {
        final n = _normalizeForSort(o);
        if (n.isNotEmpty) openNormSet.add(n);
      }

      final items = <Map<String, dynamic>>[];
      for (final rawFriend in friends) {
        final fName = rawFriend.trim();
        if (fName.isEmpty) continue;
        final norm = _normalizeForSort(fName);
        final isBlocked = blockedNormSet.contains(norm);
        final isExplicitlyOpen = !isBlocked && openNormSet.contains(norm);

        final bool visibleNow;
        if (visibilityMode == 'none' || isBlocked) {
          visibleNow = false;
        } else if (visibilityMode == 'selected') {
          visibleNow = isExplicitlyOpen;
        } else {
          visibleNow = openNormSet.isEmpty ? true : isExplicitlyOpen;
        }

        items.add(_mergePeerEntry(
          null,
          id: norm.toUpperCase(),
          name: fName,
          isOnlinePeer: !isBlocked,
          radarVisible: visibleNow,
          friendAllowedMe: !isBlocked,
        ));
      }

      await _friendSyncService.syncFriendsToRadar(externalFriends: items.isEmpty ? null : items);
    } catch (e, st) {
      _logError('syncHomeWithFriendService', e, st);
    }
  }

  // ═══════════════════════════════════════════════════════════
  //  Claim name (FIX: require authUid)
  // ═══════════════════════════════════════════════════════════
  Future<bool> _claimAccountNameInCloud({
    required String displayName,
    required String userId,
    required String avatarBase64,
  }) async {
    if (_authUid.trim().isEmpty) return false;
    final normalized = _normalizeForSort(displayName);
    if (normalized.isEmpty || userId.trim().isEmpty) return false;
    try {
      return await _firestore.runTransaction((tx) async {
        final docRef = _firestore.collection('elnaseh_usernames').doc(normalized);
        final snap = await tx.get(docRef);
        if (snap.exists) {
          final data = snap.data();
          final ownerAuthUid = (data?['authUid'] ?? '').toString().trim();
          final ownerUserId = (data?['userId'] ?? '').toString().trim().toUpperCase();
          if (ownerAuthUid.isNotEmpty && ownerAuthUid != _authUid.trim()) return false;
          if (ownerAuthUid.isEmpty && ownerUserId.isNotEmpty && ownerUserId != userId.trim().toUpperCase()) {
            return false;
          }
        }
        tx.set(
          docRef,
          {
            'userId': userId.trim().toUpperCase(),
            'authUid': _authUid.trim(),
            'displayName': displayName.trim(),
            'normalizedName': normalized,
            'avatarBase64': avatarBase64,
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        );
        return true;
      }).timeout(_fbTimeout);
    } catch (e, st) {
      _logError('claimAccountNameInCloud', e, st);
      return false;
    }
  }

  // ═══════════════════════════════════════════════════════════
  //  Image validation
  // ═══════════════════════════════════════════════════════════
  bool _hasValidImageMagicBytes(Uint8List bytes) {
    if (bytes.length < 4) return false;
    if (bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47) return true;
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) return true;
    if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38) return true;
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x46 &&
        bytes[8] == 0x57 && bytes[9] == 0x45 && bytes[10] == 0x42 && bytes[11] == 0x50) {
      return true;
    }
    return false;
  }

  Uint8List? _decodeBase64Image(dynamic rawImage) {
    if (rawImage == null) return null;
    final str = rawImage.toString().trim();
    if (str.isEmpty) return null;
    try {
      final cleanBase64 = str.contains(',') ? str.split(',').last : str;
      if (cleanBase64.length < 40) return null;
      final bytes = base64Decode(cleanBase64);
      if (bytes.isEmpty || bytes.length > _maxDecodedImageBytes) return null;
      if (!_hasValidImageMagicBytes(bytes)) return null;
      return bytes;
    } catch (e, st) {
      _logError('decodeBase64Image', e, st);
      return null;
    }
  }

  // ═══════════════════════════════════════════════════════════
  //  Load account settings (FIX: don't purge name/avatar)
  // ═══════════════════════════════════════════════════════════
  Future<void> _loadAccountSettings() async {
    if (_isDisposed) return;
    try {
      final account = await GuestIdentityService.instance.loadOrCreateAudienceAccount();
      final rawIdentity = await GuestIdentityService.instance.readRawIdentity();
      final rawMap = rawIdentity is Map ? rawIdentity : <String, dynamic>{};
      final prefs = await SharedPreferences.getInstance();

      String resolvedName = (rawMap['displayName'] ?? account.displayName).toString().trim();
      if (resolvedName.isEmpty) {
        resolvedName = (prefs.getString(_userNameKey) ?? prefs.getString('userName') ?? '').trim();
      }
      if (resolvedName.isEmpty) resolvedName = 'مستخدم';

      final resolvedId = (rawMap['userId'] ?? account.userId).toString().trim();

      final rawAvatarFromFile = (rawMap['avatarBase64'] ?? '').toString().trim();
      final rawAvatarFromPrefs = (prefs.getString(_avatarKey) ?? '').toString().trim();
      final resolvedAvatar = _decodeBase64Image(rawAvatarFromFile) ??
          _decodeBase64Image(rawAvatarFromPrefs) ??
          _avatarBytes;

      final encodedAvatar = (resolvedAvatar != null && resolvedAvatar.isNotEmpty)
          ? base64Encode(resolvedAvatar)
          : '';

      await GuestIdentityService.instance.saveIdentityDetails(
        displayName: resolvedName,
        avatarBase64: encodedAvatar,
        secretPin: '',
      );
      await prefs.setString(_userNameKey, resolvedName);
      await prefs.setString('userName', resolvedName);
      if (encodedAvatar.isNotEmpty) await prefs.setString(_avatarKey, encodedAvatar);

      final savedVis = (prefs.getString('radarVisibilityMode') ?? 'all').trim();
      final cleanedFriends = _cleanList(prefs.getStringList(_friendsListKey), sortAlpha: true);
      final cleanedOpenRadar = _cleanList(prefs.getStringList(_radarOpenFriendsKey));
      final allowMsg = prefs.getBool(_allowMessagesKey) ?? true;
      final friendsOnly = prefs.getBool(_messagesFromFriendsOnlyKey) ?? false;
      final cleanedBlocked = _cleanList(prefs.getStringList(_blockedUsersKey));
      final resolvedVisMode = (savedVis == 'all' || savedVis == 'selected' || savedVis == 'none')
          ? savedVis
          : 'all';

      await _syncHomeWithFriendService(
        accountId: resolvedId,
        accountName: resolvedName,
        visibilityMode: resolvedVisMode,
        friends: cleanedFriends,
        openRadarFriends: cleanedOpenRadar,
        blockedUsers: cleanedBlocked,
      );

      if (!_isDisposed && mounted) {
        setState(() {
          _userName = resolvedName;
          _userId = resolvedId;
          if (resolvedAvatar != null) _avatarBytes = resolvedAvatar;
          _radarVisibilityMode = resolvedVisMode;
          _friendsList = cleanedFriends;
          _radarOpenFriends = cleanedOpenRadar;
          _allowMessages = allowMsg;
          _messagesFriendsOnly = friendsOnly;
          _blockedUsers = cleanedBlocked;
        });
      }
    } catch (e, st) {
      _logError('loadAccountSettings', e, st);
    }
  }

  Future<Uint8List?> _pickAvatarBytes() async {
    try {
      final XFile? file = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 75,
        maxWidth: 600,
      );
      if (file == null || _isDisposed) return null;
      final byteLen = await File(file.path).length();
      if (byteLen > _maxAvatarBytes) {
        _showSnack('حجم الصورة كبير جدا، اختر صورة اصغر من 1.5 ميجابايت', backgroundColor: _sosRed);
        return null;
      }
      return await file.readAsBytes();
    } catch (e, st) {
      _logError('pickAvatarBytes', e, st);
      return null;
    }
  }

  // ═══════════════════════════════════════════════════════════
//  Account sheet (full screen)
// ═══════════════════════════════════════════════════════════
Future<void> _openFullScreenAccount() async {
  await _loadAccountSettings();
  if (_isDisposed || !mounted) return;

  final nameCtrl = TextEditingController(text: _userName);
  final friendInputCtrl = TextEditingController();
  final blockInputCtrl = TextEditingController();
  final pinCtrl = TextEditingController();

  Uint8List? tempAvatar = _avatarBytes;
  String tempVis = _radarVisibilityMode;
  List<String> tempFriends = _cleanList(_friendsList, sortAlpha: true);
  List<String> tempOpenRadar = _cleanList(_radarOpenFriends);
  bool tempAllowMsg = _allowMessages;
  bool tempFriendsOnly = _messagesFriendsOnly;
  List<String> tempBlocked = _cleanList(_blockedUsers);
  bool obscurePin = true;
  bool isSaving = false;

  Navigator.push(
    context,
    MaterialPageRoute(
      fullscreenDialog: true,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setScreenState) {
          void applyVisibilityMode(String nextMode) {
            setScreenState(() {
              tempVis = nextMode;
              if (nextMode == 'none') {
                tempOpenRadar.clear();
              } else if (nextMode == 'all') {
                tempOpenRadar = _cleanList(tempFriends);
              } else {
                tempOpenRadar.retainWhere(
                  (openName) => tempFriends.any((f) => _normalizeForSort(f) == _normalizeForSort(openName)),
                );
              }
            });
          }

          void addFriendValue() {
            final val = friendInputCtrl.text.trim();
            if (val.isEmpty) return;
            final norm = _normalizeForSort(val);
            if (tempFriends.any((f) => _normalizeForSort(f) == norm)) return;
            setScreenState(() {
              tempFriends.add(val);
              _sortFriendsAlphabetically(tempFriends);
              if (tempVis == 'all' && !tempOpenRadar.any((x) => _normalizeForSort(x) == norm)) {
                tempOpenRadar.add(val);
              }
              friendInputCtrl.clear();
            });
          }

          void removeFriendValue(String friendName) {
            final norm = _normalizeForSort(friendName);
            setScreenState(() {
              tempFriends.removeWhere((f) => _normalizeForSort(f) == norm);
              tempOpenRadar.removeWhere((x) => _normalizeForSort(x) == norm);
            });
          }

          void addBlockedValue(String rawVal) {
            final val = rawVal.trim();
            if (val.isEmpty) return;
            final norm = _normalizeForSort(val);
            if (tempFriends.any((f) => _normalizeForSort(f) == norm)) {
              _showSnack('هذا الاسم ضمن قائمة الاصدقاء، احذفه من الاصدقاء اولا', backgroundColor: _sosRed);
              return;
            }
            if (tempBlocked.any((item) => _normalizeForSort(item) == norm)) return;
            setScreenState(() {
              tempBlocked.add(val);
              tempOpenRadar.removeWhere((f) => _normalizeForSort(f) == norm);
            });
          }

          Future<void> saveAccount() async {
            if (isSaving) return;
            setScreenState(() => isSaving = true);
            try {
              final cleanName = nameCtrl.text.trim().isNotEmpty ? nameCtrl.text.trim() : _userName;
              if (cleanName.trim().length < 2) {
                _showSnack('اكتب اسما لا يقل عن حرفين', backgroundColor: _sosRed);
                return;
              }
              final enteredPin = pinCtrl.text.trim();
              if (enteredPin.isNotEmpty && enteredPin.length < 4) {
                _showSnack('الرمز السري يجب ان يكون 4 رموز على الاقل', backgroundColor: _sosRed);
                return;
              }

              final sessionReady = await _ensureFirebaseSession();
              if (!sessionReady || _authUid.trim().isEmpty) {
                _showSnack('تعذر تهيئة جلسة المصادقة، تحقق من الاتصال', backgroundColor: _sosRed);
                return;
              }

              final cleanFriends = _cleanList(tempFriends, sortAlpha: true);
              final cleanOpenRadar = _cleanList(tempOpenRadar);
              final cleanBlocked = _cleanList(tempBlocked);
              final upperAllowed = cleanOpenRadar
                  .map((e) => _normalizeForSort(e).toUpperCase())
                  .toList();
              final encodedAvatar = (tempAvatar != null && tempAvatar!.isNotEmpty)
                  ? base64Encode(tempAvatar!)
                  : (_avatarBytes != null && _avatarBytes!.isNotEmpty
                      ? base64Encode(_avatarBytes!)
                      : '');

              final claimed = await _claimAccountNameInCloud(
                displayName: cleanName,
                userId: _userId,
                avatarBase64: encodedAvatar,
              );
              if (!claimed) {
                _showSnack('تعذر حجز الاسم، قد يكون محجوزا او حدث خطأ في الاتصال', backgroundColor: _sosRed);
                return;
              }

              if (enteredPin.isNotEmpty) {
                await _writeSecurePinHash(_secAccountPinHashKey, enteredPin);
              }

              await GuestIdentityService.instance.saveIdentityDetails(
                displayName: cleanName,
                avatarBase64: encodedAvatar,
                secretPin: '',
              );

              final prefs = await SharedPreferences.getInstance();
              await prefs.setString(_userNameKey, cleanName);
              await prefs.setString('userName', cleanName);
              if (encodedAvatar.isNotEmpty) await prefs.setString(_avatarKey, encodedAvatar);
              await prefs.setString('radarVisibilityMode', tempVis);
              await prefs.setStringList(_friendsListKey, cleanFriends);
              await prefs.setStringList(_radarOpenFriendsKey, cleanOpenRadar);
              await prefs.setStringList('allowedRadarFriendIds', upperAllowed);
              await prefs.setBool(_allowMessagesKey, tempAllowMsg);
              await prefs.setBool(_messagesFromFriendsOnlyKey, tempFriendsOnly);
              await prefs.setStringList(_blockedUsersKey, cleanBlocked);

              await _syncHomeWithFriendService(
                accountId: _userId,
                accountName: cleanName,
                visibilityMode: tempVis,
                friends: cleanFriends,
                openRadarFriends: cleanOpenRadar,
                blockedUsers: cleanBlocked,
              );

              if (!_isDisposed && mounted) {
                setState(() {
                  _userName = cleanName;
                  if (tempAvatar != null) _avatarBytes = tempAvatar;
                  _radarVisibilityMode = tempVis;
                  _friendsList = cleanFriends;
                  _radarOpenFriends = cleanOpenRadar;
                  _allowMessages = tempAllowMsg;
                  _messagesFriendsOnly = tempFriendsOnly;
                  _blockedUsers = cleanBlocked;
                });
              }
              if (ctx.mounted) Navigator.pop(ctx);
              _showSnack('تم حفظ اعدادات الحساب');
            } finally {
              if (!_isDisposed && mounted) setScreenState(() => isSaving = false);
            }
          }

          return Directionality(
            textDirection: TextDirection.rtl,
            child: Scaffold(
              backgroundColor: _bgDark,
              appBar: AppBar(
                backgroundColor: _surfaceDark,
                elevation: 0,
                leading: IconButton(
                  icon: const Icon(Icons.close, color: Colors.white),
                  onPressed: () => Navigator.pop(ctx),
                ),
                title: const Text(
                  'حسابي والتحكم',
                  style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold),
                ),
                actions: [
                  if (isSaving)
                    const Padding(
                      padding: EdgeInsets.all(14),
                      child: SizedBox(
                        width: 20, height: 20,
                        child: CircularProgressIndicator(strokeWidth: 2, color: _accentCyan),
                      ),
                    )
                  else
                    TextButton(
                      onPressed: saveAccount,
                      child: const Text(
                        'حفظ',
                        style: TextStyle(color: _accentCyan, fontSize: 15, fontWeight: FontWeight.bold),
                      ),
                    ),
                ],
              ),
              body: ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  // ── Avatar + Name + PIN ─────────────────────
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: _cardDark,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      children: [
                        GestureDetector(
                          onTap: () async {
                            final picked = await _pickAvatarBytes();
                            if (picked != null && picked.isNotEmpty) {
                              setScreenState(() => tempAvatar = picked);
                            }
                          },
                          child: Stack(
                            alignment: Alignment.bottomLeft,
                            children: [
                              CircleAvatar(
                                radius: 42,
                                backgroundColor: _bgDark,
                                backgroundImage: tempAvatar != null ? MemoryImage(tempAvatar!) : null,
                                child: tempAvatar == null
                                    ? const Icon(Icons.person, color: _accentCyan, size: 42)
                                    : null,
                              ),
                              Container(
                                padding: const EdgeInsets.all(7),
                                decoration: const BoxDecoration(color: _accentBlue, shape: BoxShape.circle),
                                child: const Icon(Icons.camera_alt, color: Colors.white, size: 16),
                              ),
                            ],
                          ),
                        ),
                        if (_userId.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          Text(
                            'معرف الحساب: $_userId',
                            style: const TextStyle(color: Colors.white54, fontSize: 12),
                          ),
                        ],
                        const SizedBox(height: 12),
                        TextField(
                          controller: nameCtrl,
                          style: const TextStyle(color: Colors.white, fontSize: 15),
                          decoration: const InputDecoration(
                            labelText: 'اسم الحساب',
                            labelStyle: TextStyle(color: _accentCyan),
                            enabledBorder: UnderlineInputBorder(borderSide: BorderSide(color: Colors.white24)),
                            focusedBorder: UnderlineInputBorder(borderSide: BorderSide(color: _accentCyan)),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: pinCtrl,
                          obscureText: obscurePin,
                          style: const TextStyle(color: Colors.white, fontSize: 15),
                          decoration: InputDecoration(
                            labelText: 'رمز سري للحساب (اختياري - 4 رموز على الاقل)',
                            labelStyle: const TextStyle(color: _accentCyan, fontSize: 13),
                            enabledBorder: const UnderlineInputBorder(borderSide: BorderSide(color: Colors.white24)),
                            focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: _accentCyan)),
                            suffixIcon: IconButton(
                              icon: Icon(
                                obscurePin ? Icons.visibility_off : Icons.visibility,
                                color: _accentCyan,
                                size: 20,
                              ),
                              onPressed: () => setScreenState(() => obscurePin = !obscurePin),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // ── Radar visibility ────────────────────────
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: _cardDark,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('التحكم في الرادار',
                            style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold)),
                        const SizedBox(height: 10),
                        DropdownButton<String>(
                          value: tempVis,
                          isExpanded: true,
                          dropdownColor: _cardDark,
                          style: const TextStyle(color: Colors.white, fontSize: 13),
                          items: const [
                            DropdownMenuItem(value: 'all', child: Text('الرادار مفتوح للجميع')),
                            DropdownMenuItem(value: 'selected', child: Text('الرادار حسب اختياري للاصدقاء')),
                            DropdownMenuItem(value: 'none', child: Text('الرادار مغلق للجميع')),
                          ],
                          onChanged: (val) {
                            if (val != null) applyVisibilityMode(val);
                          },
                        ),
                        if (tempVis == 'selected' && tempFriends.isEmpty) ...[
                          const SizedBox(height: 8),
                          const Text('لا اصدقاء، لن يظهر الرادار',
                              style: TextStyle(color: Colors.amberAccent, fontSize: 12)),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // ── Friends list ────────────────────────────
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: _cardDark,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text('قائمة الاصدقاء',
                                style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold)),
                            Text('${tempFriends.length}',
                                style: const TextStyle(color: _accentCyan, fontSize: 13, fontWeight: FontWeight.bold)),
                          ],
                        ),
                        const SizedBox(height: 10),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              side: const BorderSide(color: _accentCyan),
                              padding: const EdgeInsets.symmetric(vertical: 10),
                              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                            ),
                            icon: const Icon(Icons.people_alt, color: _accentCyan, size: 18),
                            label: const Text('فتح قائمة الاصدقاء والرادار',
                                style: TextStyle(color: _accentCyan, fontWeight: FontWeight.bold, fontSize: 13)),
                            onPressed: () async {
                              await Navigator.push(
                                context,
                                MaterialPageRoute(
                                  builder: (_) => SocialAccountsScreen(
                                    initialAccountId: _userId,
                                    initialAccountName: nameCtrl.text.trim().isNotEmpty
                                        ? nameCtrl.text.trim()
                                        : _userName,
                                  ),
                                ),
                              );
                              await _loadAccountSettings();
                              if (!_isDisposed && context.mounted) {
                                setScreenState(() {
                                  if (_userName.isNotEmpty) nameCtrl.text = _userName;
                                  if (_avatarBytes != null) tempAvatar = _avatarBytes;
                                  tempVis = _radarVisibilityMode;
                                  tempFriends = _cleanList(_friendsList, sortAlpha: true);
                                  tempOpenRadar = _cleanList(_radarOpenFriends);
                                  tempBlocked = _cleanList(_blockedUsers);
                                });
                              }
                            },
                          ),
                        ),
                        const SizedBox(height: 10),
                        Row(children: [
                          Expanded(
                            child: TextField(
                              controller: friendInputCtrl,
                              style: const TextStyle(color: Colors.white, fontSize: 13),
                              decoration: const InputDecoration(
                                isDense: true,
                                hintText: 'اضافة صديق للقائمة...',
                                hintStyle: TextStyle(color: Colors.white38),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(backgroundColor: _accentBlue),
                            onPressed: addFriendValue,
                            child: const Text('اضافة', style: TextStyle(color: Colors.white)),
                          ),
                        ]),
                        const SizedBox(height: 12),
                        if (tempFriends.isEmpty)
                          const Text('لا يوجد اصدقاء في القائمة',
                              style: TextStyle(color: Colors.white54, fontSize: 12))
                        else
                          ...tempFriends.map((friendName) {
                            final normFriend = _normalizeForSort(friendName);
                            final isRadarOpen = tempVis == 'all'
                                ? true
                                : (tempVis == 'none'
                                    ? false
                                    : tempOpenRadar.any((x) => _normalizeForSort(x) == normFriend));
                            return Container(
                              key: ValueKey('friend_$friendName'),
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                              decoration: BoxDecoration(
                                color: _bgDark,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(color: Colors.white10),
                              ),
                              child: Row(children: [
                                const Icon(Icons.person_outline, color: _accentCyan, size: 20),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(friendName,
                                      style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13)),
                                ),
                                Text(
                                  isRadarOpen ? 'الرادار مفتوح' : 'الرادار مغلق',
                                  style: TextStyle(
                                    color: isRadarOpen ? Colors.lightGreenAccent : Colors.white54,
                                    fontSize: 11,
                                  ),
                                ),
                                Switch(
                                  value: isRadarOpen,
                                  activeColor: _accentBlue,
                                  onChanged: (opened) {
                                    setScreenState(() {
                                      tempVis = 'selected';
                                      if (opened) {
                                        if (!tempOpenRadar.any((x) => _normalizeForSort(x) == normFriend)) {
                                          tempOpenRadar.add(friendName);
                                        }
                                      } else {
                                        tempOpenRadar.removeWhere((x) => _normalizeForSort(x) == normFriend);
                                      }
                                    });
                                  },
                                ),
                                TextButton(
                                  onPressed: () => removeFriendValue(friendName),
                                  child: const Text('ازالة',
                                      style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold)),
                                ),
                              ]),
                            );
                          }),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),

                  // ── Messages & block ────────────────────────
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: _cardDark,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text('الرسائل والحظر',
                            style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold)),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          value: tempAllowMsg,
                          activeColor: _accentBlue,
                          title: const Text('استقبال الرسائل', style: TextStyle(color: Colors.white, fontSize: 13)),
                          onChanged: (val) => setScreenState(() => tempAllowMsg = val),
                        ),
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          value: tempFriendsOnly,
                          activeColor: _accentBlue,
                          title: const Text('رسائل الاصدقاء فقط', style: TextStyle(color: Colors.white, fontSize: 13)),
                          onChanged: (val) => setScreenState(() => tempFriendsOnly = val),
                        ),
                        const SizedBox(height: 8),
                        Row(children: [
                          Expanded(
                            child: TextField(
                              controller: blockInputCtrl,
                              style: const TextStyle(color: Colors.white, fontSize: 13),
                              decoration: const InputDecoration(
                                isDense: true,
                                hintText: 'حظر اسم او معرف...',
                                hintStyle: TextStyle(color: Colors.white38),
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          ElevatedButton(
                            style: ElevatedButton.styleFrom(backgroundColor: _sosRed),
                            onPressed: () {
                              addBlockedValue(blockInputCtrl.text);
                              blockInputCtrl.clear();
                            },
                            child: const Text('حظر', style: TextStyle(color: Colors.white)),
                          ),
                        ]),
                        const SizedBox(height: 10),
                        if (tempBlocked.isEmpty)
                          const Text('لا توجد حسابات محظورة',
                              style: TextStyle(color: Colors.white54, fontSize: 12))
                        else
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: tempBlocked.map((label) {
                              final normBlocked = _normalizeForSort(label);
                              return Chip(
                                key: ValueKey('blocked_$label'),
                                backgroundColor: _bgDark,
                                side: BorderSide(color: _sosRed.withOpacity(0.6)),
                                label: Text(label, style: const TextStyle(color: Colors.white, fontSize: 12)),
                                deleteIcon: const Icon(Icons.close, size: 16, color: Colors.redAccent),
                                onDeleted: () {
                                  setScreenState(() {
                                    tempBlocked.removeWhere((x) => _normalizeForSort(x) == normBlocked);
                                  });
                                },
                              );
                            }).toList(),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                ],
              ),
            ),
          );
        },
      ),
    ),
  ).then((_) {
    nameCtrl.dispose();
    friendInputCtrl.dispose();
    blockInputCtrl.dispose();
    pinCtrl.dispose();
  });
}

// ═══════════════════════════════════════════════════════════
//  Draft / Post Studio
// ═══════════════════════════════════════════════════════════
Future<void> _checkDraftStatus() async {
  if (_isDisposed) return;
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
        final imageB64 = (decoded['image'] ?? '').toString().trim();
        found = content.isNotEmpty || title.isNotEmpty || imageUrl.isNotEmpty || imageB64.isNotEmpty;
      }
    }
    if (!_isDisposed && mounted) setState(() => _hasSavedDraft = found);
  } catch (e, st) {
    _logError('checkDraftStatus', e, st);
  }
}

Future<void> _openPostStudio() async {
  await Navigator.push(context, MaterialPageRoute(builder: (_) => const PostStudioScreen()));
  await _checkDraftStatus();
}

// ═══════════════════════════════════════════════════════════
//  Delete post (FIX: verify authorUid or admin)
// ═══════════════════════════════════════════════════════════
Future<void> _deletePost(Map<String, dynamic> post) async {
  final postId = post['id']?.toString();
  if (postId == null || postId.isEmpty) return;

  final authorUid = (post['authorUid'] ?? post['author_uid'] ?? '').toString().trim();
  final matchesUid = authorUid.isNotEmpty &&
      _authUid.trim().isNotEmpty &&
      authorUid == _authUid.trim();

  if (!_isAdmin && !matchesUid) {
    _showSnack('لا تملك صلاحية حذف هذا المنشور', backgroundColor: _sosRed);
    return;
  }

  bool confirmed = _isAdmin && _skipAdminDeleteConfirm;

  if (!confirmed) {
    if (_isDialogOpen || _isDisposed || !mounted) return;
    _isDialogOpen = true;
    bool dontAskAgain = _skipAdminDeleteConfirm;
    bool? dialogResult;
    try {
      dialogResult = await showDialog<bool>(
        context: context,
        builder: (ctx) => StatefulBuilder(
          builder: (context, setDialogState) => Directionality(
            textDirection: TextDirection.rtl,
            child: AlertDialog(
              backgroundColor: _cardDark,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              title: const Text('حذف المنشور',
                  style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
              content: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text('هل انت متاكد من حذف هذا المنشور نهائيا؟',
                      style: TextStyle(color: Colors.white70)),
                  if (_isAdmin) ...[
                    const SizedBox(height: 10),
                    Row(children: [
                      Checkbox(
                        value: dontAskAgain,
                        activeColor: _accentBlue,
                        onChanged: (val) => setDialogState(() => dontAskAgain = val == true),
                      ),
                      const Expanded(
                        child: Text('عدم السؤال مرة اخرى في هذه الجلسة',
                            style: TextStyle(color: Colors.white70, fontSize: 12)),
                      ),
                    ]),
                  ],
                ],
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(ctx, false),
                  child: const Text('الغاء', style: TextStyle(color: Colors.grey)),
                ),
                ElevatedButton(
                  style: ElevatedButton.styleFrom(backgroundColor: _sosRed, foregroundColor: Colors.white),
                  onPressed: () => Navigator.pop(ctx, true),
                  child: const Text('حذف'),
                ),
              ],
            ),
          ),
        ),
      );
      if (_isAdmin && dontAskAgain) _skipAdminDeleteConfirm = true;
    } finally {
      _isDialogOpen = false;
    }
    confirmed = dialogResult == true;
  }

  if (!confirmed) return;

  try {
    await _firestore.collection('announcements').doc(postId).delete();
    _showSnack('تم حذف المنشور بنجاح');
  } catch (e, st) {
    _logError('deletePost', e, st);
    _showSnack('تعذر حذف المنشور: $e', backgroundColor: _sosRed);
  }
}

// ═══════════════════════════════════════════════════════════
//  Radio settings
// ═══════════════════════════════════════════════════════════
bool _isValidStreamUrl(String url) {
  final trimmed = url.trim();
  if (trimmed.isEmpty) return false;
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasAbsolutePath) return false;
  final scheme = uri.scheme.toLowerCase();
  return (scheme == 'https' || scheme == 'http') && uri.host.trim().isNotEmpty;
}

Future<void> _loadRadioSettings() async {
  if (_isDisposed) return;
  try {
    final prefs = await SharedPreferences.getInstance();
    final savedList = prefs.getStringList(_radioFreqsKey);
    final savedUrls = prefs.getStringList(_radioUrlsKey);
    final savedIndex = prefs.getInt(_activeRadioIndexKey);

    final resolvedFreqs = (savedList != null && savedList.isNotEmpty)
        ? _toStringList(savedList)
        : List<String>.from(_defaultRadioNames);

    final resolvedUrls = <String>[];
    for (int i = 0; i < resolvedFreqs.length; i++) {
      final candidate = (savedUrls != null && i < savedUrls.length) ? savedUrls[i].trim() : '';
      if (_isValidStreamUrl(candidate)) {
        resolvedUrls.add(candidate);
      } else if (i < _defaultRadioUrls.length && _isValidStreamUrl(_defaultRadioUrls[i])) {
        resolvedUrls.add(_defaultRadioUrls[i]);
      } else {
        resolvedUrls.add('');
      }
    }

    if (!_isDisposed && mounted) {
      setState(() {
        _radioFrequencies = resolvedFreqs;
        _radioUrls = resolvedUrls;
        _activeRadioIndex = (savedIndex != null && savedIndex >= 0 && savedIndex < resolvedFreqs.length)
            ? savedIndex
            : 0;
      });
    }
  } catch (e, st) {
    _logError('loadRadioSettings', e, st);
  }
}

Future<void> _saveRadioSettings(List<String> freqs, List<String> urls, int activeIdx) async {
  try {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_radioFreqsKey, _toStringList(freqs));
    await prefs.setStringList(_radioUrlsKey, urls.map((u) => u.trim()).toList());
    await prefs.setInt(_activeRadioIndexKey, activeIdx);
  } catch (e, st) {
    _logError('saveRadioSettings', e, st);
  }
}

Future<void> _stopRadioPlayback() async {
  _playToken++;
  try {
    await _radioPlayer.stop();
  } catch (e, st) {
    _logError('stopRadioPlayback', e, st);
  }
  if (!_isDisposed && mounted) {
    setState(() {
      _isRadioActive = false;
      _isRadioLoading = false;
    });
  }
}

Future<void> _playSelectedRadio(int index) async {
  if (index < 0 || index >= _radioUrls.length || index >= _radioFrequencies.length || _isDisposed) return;

  final token = ++_playToken;
  final streamUrl = _radioUrls[index].trim();
  final stationName = _radioFrequencies[index].trim();

  if (_isSosActive || _isTogglingSos || _activeSosToggleFuture != null) {
    await _stopSosExplicit();
  }
  if (_isDisposed || token != _playToken) return;

  if (mounted) {
    setState(() {
      _activeRadioIndex = index;
      _isRadioActive = true;
      _isRadioLoading = true;
    });
  }

  if (!_isValidStreamUrl(streamUrl)) {
    if (_isDisposed || token != _playToken) return;
    if (mounted) setState(() => _isRadioLoading = false);
    _showSnack('رابط البث غير صالح: $stationName', backgroundColor: _sosRed);
    return;
  }

  try {
    await _radioPlayer.stop();
    await _radioPlayer.setVolume(1.0);
    await _radioPlayer.play(UrlSource(streamUrl)).timeout(const Duration(seconds: 12));
    if (_isDisposed || token != _playToken) return;
    if (mounted) setState(() => _isRadioLoading = false);
    _showSnack('جاري تشغيل: $stationName', backgroundColor: _accentBlue);
  } catch (e, st) {
    _logError('playSelectedRadio', e, st);
    if (_isDisposed || token != _playToken) return;
    if (mounted) setState(() => _isRadioLoading = false);
    _showSnack('تعذر تشغيل بث "$stationName"', backgroundColor: _sosRed);
  }
}

// ═══════════════════════════════════════════════════════════
//  Categories
// ═══════════════════════════════════════════════════════════
Future<void> _fetchCategories() async {
  if (_isDisposed) return;
  try {
    final snapshot = await _firestore.collection('categories').orderBy('createdAt').get();
    if (_isDisposed) return;
    final fetchedCats = <String>['الكل'];
    for (final doc in snapshot.docs) {
      final name = (doc.data()['name'] ?? '').toString().trim();
      if (name.isNotEmpty && !fetchedCats.contains(name)) fetchedCats.add(name);
    }
    if (!_isDisposed && mounted) {
      setState(() {
        _dynamicCategories = fetchedCats;
        if (!_dynamicCategories.contains(_selectedCategory)) _selectedCategory = 'الكل';
      });
    }
  } catch (e, st) {
    _logError('fetchCategories', e, st);
  }
}

// ═══════════════════════════════════════════════════════════
//  Admin login dialog
// ═══════════════════════════════════════════════════════════
void _showAdminLoginDialog() {
  if (_isDialogOpen || _isDisposed || !mounted) return;
  _isDialogOpen = true;

  final pinCtrl = TextEditingController();
  final currentPinCtrl = TextEditingController();
  bool recoveryMode = false;
  bool isProcessing = false;

  showDialog(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (context, setDialogState) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _cardDark,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: Text(
            recoveryMode ? 'تغيير رمز الادارة' : 'دخول الادارة',
            style: const TextStyle(color: _accentCyan, fontWeight: FontWeight.bold),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (!recoveryMode) ...[
                TextField(
                  controller: pinCtrl,
                  obscureText: true,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    hintText: 'ادخل رمز الادارة (4 رموز على الاقل)',
                    hintStyle: TextStyle(color: Colors.white38),
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => setDialogState(() => recoveryMode = true),
                    child: const Text('تغيير رمز الادارة الحالي؟',
                        style: TextStyle(color: _accentCyan, fontSize: 11)),
                  ),
                ),
              ] else ...[
                TextField(
                  controller: currentPinCtrl,
                  obscureText: true,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    hintText: 'ادخل رمز الادارة الحالي',
                    hintStyle: TextStyle(color: Colors.white38),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: pinCtrl,
                  obscureText: true,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    hintText: 'ادخل رمز الادارة الجديد',
                    hintStyle: TextStyle(color: Colors.white38),
                  ),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: TextButton(
                    onPressed: () => setDialogState(() => recoveryMode = false),
                    child: const Text('العودة', style: TextStyle(color: Colors.white54, fontSize: 11)),
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: isProcessing ? null : () => Navigator.pop(ctx),
              child: const Text('الغاء', style: TextStyle(color: Colors.white54)),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: _accentBlue),
              onPressed: isProcessing
                  ? null
                  : () async {
                      setDialogState(() => isProcessing = true);
                      try {
                        final ready = await _ensureFirebaseSession();
                        if (!ready || _authUid.isEmpty) {
                          _showSnack('تعذر تهيئة الجلسة', backgroundColor: _sosRed);
                          return;
                        }

                        final entered = pinCtrl.text.trim();
                        if (entered.length < 4) {
                          _showSnack('ادخل 4 رموز على الاقل', backgroundColor: _sosRed);
                          return;
                        }

                        final storedAdminHash = await _readSecurePinHash(_secAdminPinHashKey);
                        final storedAccountHash = await _readSecurePinHash(_secAccountPinHashKey);
                        final enteredHash = _hashPinValue(entered);
                        bool isValid = false;
                        String message = 'رمز خاطئ';

                        if (recoveryMode) {
                          final currentEntered = currentPinCtrl.text.trim();
                          if (stored
