import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:share_plus/share_plus.dart';
import 'package:font_awesome_flutter/font_awesome_flutter.dart';
import 'package:torch_light/torch_light.dart';
import 'package:vibration/vibration.dart';
import 'package:audioplayers/audioplayers.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_crashlytics/firebase_crashlytics.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:image_picker/image_picker.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'friend_sync_service.dart';
import 'radar_screen.dart';
import 'social_accounts_screen.dart';
import '../post_studio_screen.dart';
import '../services/guest_identity_service.dart';

class RadioPreset {
  final String name;
  final String url;

  const RadioPreset({required this.name, required this.url});
}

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

  static const Color _bgDark = Color(0xFF0C0F14);
  static const Color _surfaceDark = Color(0xFF151A22);
  static const Color _cardDark = Color(0xFF1D2430);
  static const Color _accentBlue = Color(0xFF1E88E5);
  static const Color _accentCyan = Color(0xFF00E5FF);
  static const Color _sosRed = Color(0xFFD32F2F);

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

  int _currentIndex = 0;
  int _activeRadioIndex = 0;
  int _playToken = 0;
  int _flashFailCount = 0;
  String _selectedCategory = 'الكل';
  String _userName = '';
  String _userId = '';
  String _authUid = '';
  bool _hasAccountPin = false;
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
  bool _isAdmin = false;

  List<String> _radioFrequencies = List<String>.from(_defaultRadioNames);
  List<String> _radioUrls = List<String>.from(_defaultRadioUrls);
  List<String> _dynamicCategories = ['الكل'];

  Timer? _flashTimer;
  Timer? _vibrationTimer;

  final AudioPlayer _audioPlayer = AudioPlayer();
  final AudioPlayer _radioPlayer = AudioPlayer();
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final FirebaseAuth _firebaseAuth = FirebaseAuth.instance;

  late final Stream<List>> _postsStream;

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
          final list = >[];
          for (final doc in snap.docs) {
            final map = <String, dynamic>{};
            doc.data().forEach((k, v) {
              map[k.toString()] = v;
            });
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
          }
          return true;
        });
    _initializeAppState();
  }

  Future<void> _ensureFirebaseSession() async {
    try {
      User? user = _firebaseAuth.currentUser;
      if (user == null) {
        final cred = await _firebaseAuth.signInAnonymously().timeout(const Duration(seconds: 8));
        user = cred.user;
      }
      if (user != null && user.uid.trim().isNotEmpty) {
        _authUid = user.uid.trim();
      }
    } catch (e, st) {
      _logError('ensureFirebaseSession', e, st);
    }
  }

  String _effectiveOwnerKey() {
    if (_authUid.trim().isNotEmpty) return _authUid.trim();
    if (_userId.trim().isNotEmpty) return _userId.trim().toUpperCase();
    return 'LOCAL_OWNER';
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
    await _migrateLegacyUsernameClaimIfNeeded();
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
    for (final timer in _controllerCleanupTimers.values) {
      timer.cancel();
    }
    _controllerCleanupTimers.clear();
    for (final ctrl in _categoryControllers.values) {
      ctrl.dispose();
    }
    _categoryControllers.clear();
    _audioPlayer.dispose();
    _radioPlayer.dispose();
    Future.microtask(() async {
      try {
        await TorchLight.disableTorch();
      } catch (_) {}
      try {
        await Vibration.cancel();
      } catch (_) {}
    });
    super.dispose();
  }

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

  void _logError(String tag, Object error, StackTrace stackTrace) {
    debugPrint('[HomeScreenV9][$tag] $error');
    debugPrintStack(stackTrace: stackTrace, label: tag);
    try {
      FirebaseCrashlytics.instance.recordError(error, stackTrace, reason: tag);
    } catch (_) {}
  }

  void _showSnack(String message, {Color backgroundColor = _cardDark}) {
    if (_isDisposed || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_isDisposed || !mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger == null) return;
      messenger.removeCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(content: Text(message), backgroundColor: backgroundColor),
      );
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
    final safeIdx = _activeRadioIndex.clamp(0, _radioFrequencies.length - 1);
    return _radioFrequencies[safeIdx];
  }

  String _normalizeForSort(String input) {
    return input
        .trim()
        .toLowerCase()
        .replaceAll(RegExp(r'\s+'), ' ')
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ة', 'ه')
        .replaceAll('ؤ', 'و')
        .replaceAll('ئ', 'ي');
  }

  void _sortFriendsAlphabetically(List<String> list) {
    list.sort((a, b) {
      final sa = _normalizeForSort(a);
      final sb = _normalizeForSort(b);
      return sa.compareTo(sb);
    });
  }

  List<String> _cleanList(dynamic rawList, {bool sortAlpha = false}) {
    if (rawList is! List) return <String>[];
    final cleaned = <String>[];
    for (final item in rawList) {
      final text = item.toString().trim();
      if (text.isNotEmpty) {
        final norm = _normalizeForSort(text);
        final alreadyExists = cleaned.any((existing) => _normalizeForSort(existing) == norm);
        if (!alreadyExists) {
          cleaned.add(text);
        }
      }
    }
    if (sortAlpha) {
      _sortFriendsAlphabetically(cleaned);
    }
    return cleaned;
  }

  String _hashPinValue(String pin) {
    return sha256.convert(utf8.encode(pin.trim())).toString();
  }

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
      final nonceBytes = List<int>.generate(32, (_) => _secureRandom.nextInt(256));
      final nonce = base64UrlEncode(nonceBytes);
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
      existingPeer.forEach((k, v) {
        merged[k.toString()] = v;
      });
    }
    final bool previousOnline = merged['isOnline'] == true;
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
      final cleanName = accountName.trim().isNotEmpty ? accountName.trim() : 'احمد 12';

      _friendSyncService.updateAccountIdentity(
        accountId: cleanId,
        accountName: cleanName,
      );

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

      final items = >[];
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

        items.add(
          _mergePeerEntry(
            null,
            id: norm.toUpperCase(),
            name: fName,
            isOnlinePeer: !isBlocked,
            radarVisible: visibleNow,
            friendAllowedMe: !isBlocked,
          ),
        );
      }

      await _friendSyncService.syncFriendsToRadar(
        externalFriends: items.isEmpty ? null : items,
      );
    } catch (e, st) {
      _logError('syncHomeWithFriendService', e, st);
    }
  }

  String _normalizeAccountName(String name) {
    return _normalizeForSort(name);
  }

  Future<void> _migrateLegacyUsernameClaimIfNeeded() async {
    if (_authUid.trim().isEmpty || _userName.trim().isEmpty || _userId.trim().isEmpty) return;
    final normalized = _normalizeAccountName(_userName);
    if (normalized.isEmpty) return;
    try {
      final docRef = _firestore.collection('elnaseh_usernames').doc(normalized);
      final snap = await docRef.get().timeout(const Duration(seconds: 8));
      if (!snap.exists) return;
      final data = snap.data();
      if (data == null) return;
      final existingAuthUid = (data['authUid'] ?? '').toString().trim();
      final existingUserId = (data['userId'] ?? '').toString().trim().toUpperCase();
      if (existingAuthUid.isEmpty && existingUserId == _userId.trim().toUpperCase()) {
        await docRef.set(
          {
            'authUid': _authUid.trim(),
            'updatedAt': FieldValue.serverTimestamp(),
          },
          SetOptions(merge: true),
        ).timeout(const Duration(seconds: 8));
      }
    } catch (e, st) {
      _logError('migrateLegacyUsernameClaimIfNeeded', e, st);
    }
  }

  Future<bool> _claimAccountNameInCloud({
    required String displayName,
    required String userId,
    required String avatarBase64,
  }) async {
    if (_authUid.trim().isEmpty) return false;
    final normalized = _normalizeAccountName(displayName);
    if (normalized.isEmpty || userId.trim().isEmpty) return false;
    try {
      return await _firestore.runTransaction((tx) async {
        final docRef = _firestore.collection('elnaseh_usernames').doc(normalized);
        final snap = await tx.get(docRef);
        if (snap.exists) {
          final data = snap.data();
          final ownerAuthUid = (data != null ? (data['authUid'] ?? '') : '').toString().trim();
          final ownerUserId = (data != null ? (data['userId'] ?? '') : '').toString().trim().toUpperCase();
          if (ownerAuthUid.isNotEmpty && ownerAuthUid != _authUid.trim()) {
            return false;
          }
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
      }).timeout(const Duration(seconds: 8));
    } catch (e, st) {
      _logError('claimAccountNameInCloud', e, st);
      return false;
    }
  }

  bool _hasValidImageMagicBytes(Uint8List bytes) {
    if (bytes.length < 4) return false;
    if (bytes[0] == 0x89 && bytes[1] == 0x50 && bytes[2] == 0x4E && bytes[3] == 0x47) return true;
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) return true;
    if (bytes[0] == 0x47 && bytes[1] == 0x49 && bytes[2] == 0x46 && bytes[3] == 0x38) return true;
    if (bytes.length >= 12 &&
        bytes[0] == 0x52 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x46 &&
        bytes[8] == 0x57 &&
        bytes[9] == 0x45 &&
        bytes[10] == 0x42 &&
        bytes[11] == 0x50) {
      return true;
    }
    return false;
  }

  Uint8List? _decodeBase64Image(dynamic rawImage) {
    if (rawImage == null) return null;
    final String str = rawImage.toString().trim();
    if (str.isEmpty) return null;
    try {
      final String cleanBase64 = str.contains(',') ? str.split(',').last : str;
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
      if (resolvedName.isEmpty) {
        resolvedName = 'احمد';
      }

      final String resolvedId = (rawMap['userId'] ?? account.userId).toString().trim();
      final bool hasPin = (await _readSecurePinHash(_secAccountPinHashKey)) != null;

      final String rawAvatarFromFile = (rawMap['avatarBase64'] ?? '').toString().trim();
      final String rawAvatarFromPrefs = (prefs.getString(_avatarKey) ?? '').toString().trim();
      final Uint8List? resolvedAvatar =
          _decodeBase64Image(rawAvatarFromFile) ??
          _decodeBase64Image(rawAvatarFromPrefs) ??
          _avatarBytes;

      final String encodedAvatar = (resolvedAvatar != null && resolvedAvatar.isNotEmpty)
          ? base64Encode(resolvedAvatar)
          : '';

      await GuestIdentityService.instance.saveIdentityDetails(
        displayName: resolvedName,
        avatarBase64: encodedAvatar,
        secretPin: '',
      );
      await prefs.setString(_userNameKey, resolvedName);
      await prefs.setString('userName', resolvedName);
      if (encodedAvatar.isNotEmpty) {
        await prefs.setString(_avatarKey, encodedAvatar);
      }

      final savedVis = (prefs.getString('radarVisibilityMode') ?? 'all').trim();
      final cleanedFriends = _cleanList(prefs.getStringList(_friendsListKey), sortAlpha: true);
      final cleanedOpenRadar = _cleanList(prefs.getStringList(_radarOpenFriendsKey));
      final allowMsg = prefs.getBool(_allowMessagesKey) ?? true;
      final friendsOnly = prefs.getBool(_messagesFromFriendsOnlyKey) ?? false;
      final cleanedBlocked = _cleanList(prefs.getStringList(_blockedUsersKey));
      final resolvedVisMode =
          (savedVis == 'all' || savedVis == 'selected' || savedVis == 'none')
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
          _hasAccountPin = hasPin;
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
      final int byteLen = await File(file.path).length();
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
              final exists = tempFriends.any((f) => _normalizeForSort(f) == norm);
              if (!exists) {
                setScreenState(() {
                  tempFriends.add(val);
                  _sortFriendsAlphabetically(tempFriends);
                  if (tempVis == 'all' && !tempOpenRadar.any((x) => _normalizeForSort(x) == norm)) {
                    tempOpenRadar.add(val);
                  }
                  friendInputCtrl.clear();
                });
              }
            }

            void removeFriendValue(String friendName) {
              final norm = _normalizeForSort(friendName);
              setScreenState(() {
                tempFriends.removeWhere((f) => _normalizeForSort(f) == norm);
                tempOpenRadar.removeWhere((x) => _normalizeForSort(x) == norm);
              });
              _showSnack('تمت ازالة $friendName من قائمة الاصدقاء');
            }

            void addBlockedValue(String rawVal) {
              final val = rawVal.trim();
              if (val.isEmpty) return;
              final norm = _normalizeForSort(val);
              final isFriend = tempFriends.any((f) => _normalizeForSort(f) == norm);
              if (isFriend) {
                _showSnack('هذا الاسم ضمن قائمة الاصدقاء، احذفه من الاصدقاء اولا قبل الحظر', backgroundColor: _sosRed);
                return;
              }
              final exists = tempBlocked.any((item) => _normalizeForSort(item) == norm);
              if (!exists) {
                setScreenState(() {
                  tempBlocked.add(val);
                  tempOpenRadar.removeWhere((f) => _normalizeForSort(f) == norm);
                });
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
                    tooltip: 'اغلاق',
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: () => Navigator.pop(ctx),
                  ),
                  title: const Text(
                    'حسابي والتحكم',
                    style: TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () async {
                        await _ensureFirebaseSession();
                        final cleanName = nameCtrl.text.trim().isNotEmpty
                            ? nameCtrl.text.trim()
                            : _userName;

                        if (cleanName.trim().length < 2) {
                          _showSnack('اكتب اسما لا يقل عن حرفين', backgroundColor: _sosRed);
                          return;
                        }

                        final enteredPin = pinCtrl.text.trim();
                        if (enteredPin.isNotEmpty && enteredPin.length < 4) {
                          _showSnack('الرمز السري يجب ان يكون 4 رموز على الاقل', backgroundColor: _sosRed);
                          return;
                        }

                        final cleanFriends = _cleanList(tempFriends, sortAlpha: true);
                        final cleanOpenRadar = _cleanList(tempOpenRadar);
                        final cleanBlocked = _cleanList(tempBlocked);
                        final upperAllowed = <String>[];
                        for (final e in cleanOpenRadar) {
                          upperAllowed.add(_normalizeForSort(e).toUpperCase());
                        }
                        final encodedAvatar = (tempAvatar != null && tempAvatar!.isNotEmpty)
                            ? base64Encode(tempAvatar!)
                            : (_avatarBytes != null && _avatarBytes!.isNotEmpty
                                ? base64Encode(_avatarBytes!)
                                : '');

                        final bool claimed = await _claimAccountNameInCloud(
                          displayName: cleanName,
                          userId: _userId,
                          avatarBase64: encodedAvatar,
                        );
                        if (!claimed) {
                          _showSnack('تعذر حجز الاسم، تاكد من الاتصال او اختر اسما اخر', backgroundColor: _sosRed);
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
                        if (encodedAvatar.isNotEmpty) {
                          await prefs.setString(_avatarKey, encodedAvatar);
                        }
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
                            if (tempAvatar != null) {
                              _avatarBytes = tempAvatar;
                            }
                            if (enteredPin.isNotEmpty) _hasAccountPin = true;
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
                      },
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
                                  decoration: const BoxDecoration(
                                    color: _accentBlue,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(Icons.camera_alt, color: Colors.white, size: 16),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 8),
                          TextButton.icon(
                            onPressed: () async {
                              final picked = await _pickAvatarBytes();
                              if (picked != null && picked.isNotEmpty) {
                                setScreenState(() => tempAvatar = picked);
                              }
                            },
                            icon: const Icon(Icons.photo_library, color: _accentCyan, size: 18),
                            label: const Text(
                              'تغيير صورة الحساب',
                              style: TextStyle(color: _accentCyan, fontWeight: FontWeight.bold),
                            ),
                          ),
                          if (_userId.isNotEmpty) ...[
                            const SizedBox(height: 4),
                            Text(
                              'معرف الحساب: $_userId',
                              style: const TextStyle(color: Colors.white54, fontSize: 12),
                            ),
                          ],
                          const SizedBox(height: 8),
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
                              labelText: _hasAccountPin
                                  ? 'تغيير الرمز السري للحساب (اتركه فارغا للابقاء عليه)'
                                  : 'تعيين رمز سري للحساب',
                              hintText: '4 رموز على الاقل',
                              hintStyle: const TextStyle(color: Colors.white38, fontSize: 12),
                              labelStyle: const TextStyle(color: _accentCyan, fontSize: 13),
                              enabledBorder: const UnderlineInputBorder(borderSide: BorderSide(color: Colors.white24)),
                              focusedBorder: const UnderlineInputBorder(borderSide: BorderSide(color: _accentCyan)),
                              suffixIcon: IconButton(
                                tooltip: 'اظهار او اخفاء الرمز',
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
                          const Text(
                            'التحكم في الرادار',
                            style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold),
                          ),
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
                            const Text(
                              'لا اصدقاء، لن يظهر الرادار',
                              style: TextStyle(color: Colors.amberAccent, fontSize: 12, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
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
                              const Text(
                                'قائمة الاصدقاء',
                                style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold),
                              ),
                              Text(
                                '${tempFriends.length}',
                                style: const TextStyle(color: _accentCyan, fontSize: 13, fontWeight: FontWeight.bold),
                              ),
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
                              label: const Text(
                                'فتح قائمة الاصدقاء والرادار',
                                style: TextStyle(color: _accentCyan, fontWeight: FontWeight.bold, fontSize: 13),
                              ),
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
                                    if (_userName.isNotEmpty) {
                                      nameCtrl.text = _userName;
                                    }
                                    if (_avatarBytes != null) {
                                      tempAvatar = _avatarBytes;
                                    }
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
                          Row(
                            children: [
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
                            ],
                          ),
                          const SizedBox(height: 12),
                          if (tempFriends.isEmpty)
                            const Text(
                              'لا يوجد اصدقاء في القائمة حاليا',
                              style: TextStyle(color: Colors.white54, fontSize: 12),
                            )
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
                                child: Row(
                                  children: [
                                    const Icon(Icons.person_outline, color: _accentCyan, size: 20),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        friendName,
                                        style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 13),
                                      ),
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
                                      child: const Text(
                                        'ازالة',
                                        style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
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
                          const Text(
                            'الرسائل والحظر',
                            style: TextStyle(color: Colors.white, fontSize: 15, fontWeight: FontWeight.bold),
                          ),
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
                          Row(
                            children: [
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
                            ],
                          ),
                          const SizedBox(height: 10),
                          if (tempBlocked.isEmpty)
                            const Text('لا توجد حسابات محظورة', style: TextStyle(color: Colors.white54, fontSize: 12))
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
    await Navigator.push(context, MaterialPageRoute(builder: (context) => const PostStudioScreen()));
    await _checkDraftStatus();
  }

  Future<void> _deletePost(Map<String, dynamic> post) async {
    final String? postId = post['id']?.toString();
    if (postId == null || postId.isEmpty) return;

    final authorUid = (post['authorUid'] ?? post['author_uid'] ?? '').toString().trim();
    final bool matchesUid = authorUid.isNotEmpty &&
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
                title: const Text('حذف المنشور', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text('هل انت متاكد من حذف هذا المنشور نهائيا؟', style: TextStyle(color: Colors.white70)),
                    if (_isAdmin) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Checkbox(
                            value: dontAskAgain,
                            activeColor: _accentBlue,
                            onChanged: (val) => setDialogState(() => dontAskAgain = val == true),
                          ),
                          const Expanded(
                            child: Text(
                              'عدم السؤال مرة اخرى خلال هذه الجلسة',
                              style: TextStyle(color: Colors.white70, fontSize: 12),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
                actions: [
                  TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('الغاء', style: TextStyle(color: Colors.grey))),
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
        if (_isAdmin && dontAskAgain) {
          _skipAdminDeleteConfirm = true;
        }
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
      if (savedUrls != null && savedUrls.isNotEmpty) {
        for (int i = 0; i < resolvedFreqs.length; i++) {
          final candidate = i < savedUrls.length ? savedUrls[i].trim() : '';
          if (_isValidStreamUrl(candidate)) {
            resolvedUrls.add(candidate);
          } else if (i < _defaultRadioUrls.length && _isValidStreamUrl(_defaultRadioUrls[i])) {
            resolvedUrls.add(_defaultRadioUrls[i]);
          } else {
            resolvedUrls.add('');
          }
        }
      } else {
        for (int i = 0; i < resolvedFreqs.length; i++) {
          resolvedUrls.add(i < _defaultRadioUrls.length ? _defaultRadioUrls[i] : '');
        }
      }

      if (!_isDisposed && mounted) {
        setState(() {
          _radioFrequencies = resolvedFreqs;
          _radioUrls = resolvedUrls;
          if (savedIndex != null && savedIndex >= 0 && savedIndex < resolvedFreqs.length) {
            _activeRadioIndex = savedIndex;
          } else {
            _activeRadioIndex = 0;
          }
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

    final int token = ++_playToken;
    final String streamUrl = _radioUrls[index].trim();
    final String stationName = _radioFrequencies[index].trim();

    if (_isSosActive || _isTogglingSos) {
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
      _showSnack('رابط البث غير صالح للاذاعة: $stationName', backgroundColor: _sosRed);
      return;
    }

    try {
      await _radioPlayer.stop();
      await _radioPlayer.setVolume(1.0);
      await _radioPlayer.play(UrlSource(streamUrl)).timeout(const Duration(seconds: 12));
      if (_isDisposed || token != _playToken) return;
      if (mounted) setState(() => _isRadioLoading = false);
      _showSnack('جاري تشغيل اذاعة: $stationName', backgroundColor: _accentBlue);
    } catch (e, st) {
      _logError('playSelectedRadio', e, st);
      if (_isDisposed || token != _playToken) return;
      if (mounted) setState(() => _isRadioLoading = false);
      _showSnack('تعذر تشغيل بث "$stationName"', backgroundColor: _sosRed);
    }
  }

  Future<void> _fetchCategories() async {
    if (_isDisposed) return;
    try {
      final snapshot = await _firestore.collection('categories').orderBy('createdAt').get();
      if (_isDisposed) return;
      final fetchedCats = <String>['الكل'];
      for (final doc in snapshot.docs) {
        final data = doc.data();
        final rawName = data['name'];
        if (rawName != null) {
          final catName = rawName.toString().trim();
          if (catName.isNotEmpty && !fetchedCats.contains(catName)) {
            fetchedCats.add(catName);
          }
        }
      }
      if (!_isDisposed && mounted) {
        setState(() {
          _dynamicCategories = fetchedCats;
          if (!_dynamicCategories.contains(_selectedCategory)) {
            _selectedCategory = 'الكل';
          }
        });
      }
    } catch (e, st) {
      _logError('fetchCategories', e, st);
    }
  }

  void _showAdminLoginDialog() {
    if (_isDialogOpen || _isDisposed || !mounted) return;
    _isDialogOpen = true;
    final controller = TextEditingController();
    final recoveryCtrl = TextEditingController();
    bool recoveryMode = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            backgroundColor: _cardDark,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: Text(
              recoveryMode ? 'تحديث رمز الادارة' : 'دخول الادارة',
              style: const TextStyle(color: _accentCyan, fontWeight: FontWeight.bold),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (!recoveryMode) ...[
                  TextField(
                    controller: controller,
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
                      child: const Text(
                        'تغيير رمز الادارة الحالي؟',
                        style: TextStyle(color: _accentCyan, fontSize: 11),
                      ),
                    ),
                  ),
                ] else ...[
                  TextField(
                    controller: recoveryCtrl,
                    obscureText: true,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(
                      hintText: 'ادخل رمز الادارة الحالي للتحقق',
                      hintStyle: TextStyle(color: Colors.white38),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: controller,
                    obscureText: true,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(
                      hintText: 'ادخل رمز الادارة الجديد (4 رموز على الاقل)',
                      hintStyle: TextStyle(color: Colors.white38),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: TextButton(
                      onPressed: () => setDialogState(() => recoveryMode = false),
                      child: const Text(
                        'العودة لدخول الادارة',
                        style: TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('الغاء', style: TextStyle(color: Colors.white54)),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _accentBlue),
                onPressed: () async {
                  await _ensureFirebaseSession();
                  final String entered = controller.text.trim();
                  bool isValid = false;
                  String message = 'رمز خاطئ';

                  if (entered.length < 4) {
                    message = 'ادخل رمزا لا يقل عن 4 رموز';
                  } else {
                    final storedAdminHash = await _readSecurePinHash(_secAdminPinHashKey);
                    final storedAccountHash = await _readSecurePinHash(_secAccountPinHashKey);
                    final enteredHash = _hashPinValue(entered);

                    if (recoveryMode) {
                      final currentAdminEntered = recoveryCtrl.text.trim();
                      if (storedAdminHash == null || currentAdminEntered.isEmpty) {
                        message = 'يجب ادخال رمز الادارة الحالي للتحقق';
                      } else if (_hashPinValue(currentAdminEntered) != storedAdminHash) {
                        message = 'رمز الادارة الحالي غير صحيح';
                      } else if (storedAccountHash != null && storedAccountHash == enteredHash) {
                        message = 'اختر رمزا مختلفا عن رمز الحساب';
                      } else {
                        await _writeSecurePinHash(_secAdminPinHashKey, entered);
                        await _persistAdminSession(enteredHash);
                        isValid = true;
                        message = 'تم تحديث رمز الادارة بنجاح';
                      }
                    } else if (storedAdminHash == null) {
                      if (storedAccountHash != null && storedAccountHash == enteredHash) {
                        message = 'لا يفضل استخدام نفس رمز الحساب كرمز ادارة لاول مرة';
                      } else {
                        await _writeSecurePinHash(_secAdminPinHashKey, entered);
                        await _persistAdminSession(enteredHash);
                        isValid = true;
                        message = 'تم تعيين رمز الادارة وتفعيل الصلاحيات';
                      }
                    } else if (enteredHash == storedAdminHash) {
                      await _persistAdminSession(enteredHash);
                      isValid = true;
                      message = 'تم تفعيل صلاحيات الادارة';
                    }
                  }

                  if (isValid && !_isDisposed && mounted) {
                    setState(() => _isAdmin = true);
                  }
                  if (ctx.mounted) Navigator.pop(ctx);
                  if (isValid) await _checkDraftStatus();
                  _showSnack(message, backgroundColor: isValid ? Colors.green.shade700 : _sosRed);
                },
                child: Text(recoveryMode ? 'تحديث' : 'دخول', style: const TextStyle(color: Colors.white)),
              ),
            ],
          ),
        ),
      ),
    ).whenComplete(() {
      _isDialogOpen = false;
      controller.dispose();
      recoveryCtrl.dispose();
    });
  }

  void _startFlashLoop() {
    _flashTimer?.cancel();
    _flashFailCount = 0;
    _flashTimer = Timer.periodic(const Duration(milliseconds: 350), (_) async {
      if (_isDisposed || !_isSosActive || _torchBusy) return;
      _torchBusy = true;
      try {
        if (_isFlashOn) {
          await TorchLight.disableTorch();
          _flashFailCount = 0;
          if (!_isDisposed && mounted) {
            setState(() => _isFlashOn = false);
          } else {
            _isFlashOn = false;
          }
        } else {
          await TorchLight.enableTorch();
          _flashFailCount = 0;
          if (!_isDisposed && mounted) {
            setState(() => _isFlashOn = true);
          } else {
            _isFlashOn = true;
          }
        }
      } catch (e, st) {
        _flashFailCount++;
        _logError('startFlashLoop', e, st);
        if (_flashFailCount >= _maxFlashFailures) {
          _flashTimer?.cancel();
          _flashTimer = null;
          _isFlashOn = false;
          _showSnack('تعذر تشغيل فلاش الكاميرا على هذا الجهاز، استمرار الصوت والاهتزاز', backgroundColor: Colors.orange.shade800);
        }
      } finally {
        _torchBusy = false;
      }
    });
  }

  Future<void> _pulseVibration() async {
    if (_isDisposed || !_isSosActive) return;
    try {
      await Vibration.vibrate(duration: 850);
    } catch (e, st) {
      _logError('pulseVibration', e, st);
    }
  }

  void _startVibrationLoop() {
    _vibrationTimer?.cancel();
    _pulseVibration();
    _vibrationTimer = Timer.periodic(const Duration(milliseconds: 1050), (_) {
      if (_isDisposed || !_isSosActive) return;
      _pulseVibration();
    });
  }

  Future<void> _stopSosExplicit() async {
    final deadline = DateTime.now().add(_stopSosMaxWait);
    while (_isTogglingSos && !_isDisposed && DateTime.now().isBefore(deadline)) {
      await Future.delayed(const Duration(milliseconds: 50));
    }
    if (_isTogglingSos) {
      _isTogglingSos = false;
    }
    if (!_isSosActive || _isDisposed) return;
    await _performSosToggle();
  }

  Future<void> _performSosToggle() async {
    if (_isTogglingSos || _isDisposed) return;
    _isTogglingSos = true;

    try {
      if (!_isSosActive) {
        final bool wasRadioActive = _isRadioActive;
        final int previousRadioIdx = _activeRadioIndex;
        if (wasRadioActive) {
          await _stopRadioPlayback();
        }
        if (_isDisposed) return;

        bool audioStarted = false;
        try {
          await _audioPlayer.stop();
          await _audioPlayer.setReleaseMode(ReleaseMode.loop);
          await _audioPlayer.setVolume(1.0);
          await _audioPlayer.play(AssetSource(_sosSoundAsset));
          audioStarted = true;
        } catch (e, st) {
          _logError('sosAudioPlay', e, st);
        }

        if (!audioStarted) {
          try {
            await _audioPlayer.stop();
          } catch (_) {}
          _showSnack('تعذر تشغيل صوت الاستغاثة، لم يتم تفعيل وضع الطوارئ', backgroundColor: _sosRed);
          if (wasRadioActive && !_isDisposed) {
            await _playSelectedRadio(previousRadioIdx);
          }
          return;
        }

        if (mounted) setState(() => _isSosActive = true);
        _startVibrationLoop();
        _startFlashLoop();
      } else {
        _flashTimer?.cancel();
        _flashTimer = null;
        _vibrationTimer?.cancel();
        _vibrationTimer = null;

        try {
          await _audioPlayer.stop();
        } catch (e, st) {
          _logError('sosAudioStop', e, st);
        }
        try {
          await Vibration.cancel();
        } catch (e, st) {
          _logError('sosVibrationCancel', e, st);
        }
        try {
          await TorchLight.disableTorch();
        } catch (e, st) {
          _logError('sosTorchDisable', e, st);
        }

        _isFlashOn = false;
        _torchBusy = false;
        _flashFailCount = 0;
        if (!_isDisposed && mounted) setState(() => _isSosActive = false);
      }
    } finally {
      _isTogglingSos = false;
    }
  }

  Future<void> _toggleSos() async {
    if (_isSosActive) {
      await _performSosToggle();
      return;
    }

    if (_isDialogOpen || _isDisposed || !mounted) return;
    _isDialogOpen = true;
    bool? confirmed;
    try {
      confirmed = await showDialog<bool>(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            backgroundColor: _cardDark,
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
            title: const Text('تاكيد نداء الاستغاثة', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
            content: const Text('هل تريد تشغيل وضع الطوارئ والصوت والفلاش الان؟', style: TextStyle(color: Colors.white70)),
            actions: [
              TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('الغاء', style: TextStyle(color: Colors.grey))),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _sosRed, foregroundColor: Colors.white),
                onPressed: () => Navigator.pop(ctx, true),
                child: const Text('تشغيل'),
              ),
            ],
          ),
        ),
      );
    } finally {
      _isDialogOpen = false;
    }

    if (confirmed == true) {
      await _performSosToggle();
    }
  }

  void _openRadioModal() {
    final int channelCount = _radioFrequencies.length;
    final nameControllers = List.generate(
      channelCount,
      (i) => TextEditingController(text: i < _radioFrequencies.length ? _radioFrequencies[i] : ''),
    );
    final urlControllers = List.generate(
      channelCount,
      (i) => TextEditingController(text: i < _radioUrls.length ? _radioUrls[i] : ''),
    );
    int tempSelected = _activeRadioIndex.clamp(0, channelCount - 1);
    bool tempActive = _isRadioActive;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(22))),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return Directionality(
              textDirection: TextDirection.rtl,
              child: SingleChildScrollView(
                padding: EdgeInsets.fromLTRB(18, 18, 18, MediaQuery.of(context).viewInsets.bottom + 20),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.radio, color: _accentBlue, size: 25),
                            const SizedBox(width: 8),
                            Text(
                              'اذاعات السعودية وتونس ($channelCount قنوات)',
                              style: const TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold),
                            ),
                          ],
                        ),
                        Switch(
                          value: tempActive,
                          activeColor: _accentBlue,
                          onChanged: (val) => setModalState(() => tempActive = val),
                        ),
                      ],
                    ),
                    const SizedBox(height: 8),
                    const Text('اختيار سريع لاذاعة في القناة المحددة:', style: TextStyle(color: Colors.white70, fontSize: 12)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _radioPresets.map((preset) {
                        return ActionChip(
                          key: ValueKey('preset_${preset.name}'),
                          backgroundColor: _bgDark,
                          side: const BorderSide(color: _accentBlue),
                          label: Text(
                            preset.name,
                            style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                          ),
                          onPressed: () {
                            setModalState(() {
                              nameControllers[tempSelected].text = preset.name;
                              urlControllers[tempSelected].text = preset.url;
                              tempActive = true;
                            });
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 14),
                    ...List.generate(channelCount, (index) {
                      final bool isChosen = tempSelected == index;
                      return Container(
                        key: ValueKey('radio_channel_box_$index'),
                        margin: const EdgeInsets.only(bottom: 10),
                        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                        decoration: BoxDecoration(
                          color: _bgDark,
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: isChosen ? _accentBlue : Colors.white12, width: isChosen ? 1.6 : 1),
                        ),
                        child: Column(
                          children: [
                            Row(
                              children: [
                                Radio<int>(
                                  value: index,
                                  groupValue: tempSelected,
                                  activeColor: _accentBlue,
                                  onChanged: (val) {
                                    if (val != null) {
                                      setModalState(() {
                                        tempSelected = val;
                                      });
                                    }
                                  },
                                ),
                                Text(
                                  'قناة ${index + 1}',
                                  style: TextStyle(color: isChosen ? _accentBlue : Colors.white70, fontWeight: FontWeight.bold, fontSize: 13),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: TextField(
                                    key: ValueKey('radio_name_$index'),
                                    controller: nameControllers[index],
                                    style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold),
                                    decoration: const InputDecoration(
                                      isDense: true,
                                      hintText: 'اسم الاذاعة او الموجة...',
                                      hintStyle: TextStyle(color: Colors.white38),
                                      border: InputBorder.none,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            Padding(
                              padding: const EdgeInsets.only(right: 12, left: 6),
                              child: TextField(
                                key: ValueKey('radio_url_$index'),
                                controller: urlControllers[index],
                                style: const TextStyle(color: _accentCyan, fontSize: 12),
                                decoration: const InputDecoration(
                                  isDense: true,
                                  hintText: 'رابط البث المباشر (https://...)',
                                  hintStyle: TextStyle(color: Colors.white24),
                                  border: InputBorder.none,
                                ),
                              ),
                            ),
                          ],
                        ),
                      );
                    }),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton.icon(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _accentBlue,
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 13),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                        ),
                        icon: const Icon(Icons.play_arrow),
                        label: Text(
                          tempActive ? 'حفظ وتشغيل الاذاعة المختارة' : 'حفظ الاختيار وايقاف البث',
                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        onPressed: () async {
                          final updatedNames = List<String>.generate(channelCount, (i) {
                            final txt = nameControllers[i].text.trim();
                            if (txt.isNotEmpty) return txt;
                            if (i < _radioFrequencies.length && _radioFrequencies[i].trim().isNotEmpty) {
                              return _radioFrequencies[i].trim();
                            }
                            return 'قناة ${i + 1}';
                          });

                          final updatedUrls = <String>[];
                          for (int i = 0; i < channelCount; i++) {
                            final txt = urlControllers[i].text.trim();
                            if (txt.isEmpty) {
                              updatedUrls.add('');
                            } else if (_isValidStreamUrl(txt)) {
                              updatedUrls.add(txt);
                            } else {
                              _showSnack('الرابط في القناة ${i + 1} غير صالح (يجب ان يبدا بـ http او https)', backgroundColor: _sosRed);
                              return;
                            }
                          }

                          final bool shouldPlayNow = tempActive && _isRadioActive;

                          if (!_isDisposed && mounted) {
                            setState(() {
                              _radioFrequencies = updatedNames;
                              _radioUrls = updatedUrls;
                              _activeRadioIndex = tempSelected;
                            });
                          }
                          await _saveRadioSettings(updatedNames, updatedUrls, tempSelected);
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (shouldPlayNow) {
                            await _playSelectedRadio(tempSelected);
                          } else {
                            await _stopRadioPlayback();
                          }
                        },
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(() {
      for (final c in nameControllers) {
        c.dispose();
      }
      for (final c in urlControllers) {
        c.dispose();
      }
    });
  }

  String _formatCommentDisplay(dynamic rawItem) {
    if (rawItem is String) {
      return rawItem.trim();
    }
    if (rawItem is Map) {
      final text = (rawItem['text'] ?? rawItem['comment'] ?? '').toString().trim();
      final author = (rawItem['userName'] ?? rawItem['userId'] ?? '').toString().trim();
      final timeStr = (rawItem['createdAtIso'] ?? '').toString().trim();
      final parts = <String>[];
      if (author.isNotEmpty) parts.add(author);
      if (timeStr.isNotEmpty) parts.add(timeStr);
      final meta = parts.isNotEmpty ? ' (${parts.join(' - ')})' : '';
      return '$text$meta'.trim();
    }
    if (rawItem is List) {
      return rawItem.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).join('، ');
    }
    if (rawItem == null) return '';
    return rawItem.toString().trim();
  }

  void _showComments(Map<String, dynamic> post) {
    final String postId = (post['id'] ?? '').toString().trim();
    if (postId.isEmpty) {
      _showSnack('تعذر فتح التعليقات لهذا المنشور', backgroundColor: _sosRed);
      return;
    }

    final TextEditingController commentController = TextEditingController();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (context) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: Padding(
            padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
            child: Container(
              height: MediaQuery.of(context).size.height * 0.6,
              padding: const EdgeInsets.all(16),
              child: Column(
                children: [
                  const Text('التعليقات', style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.bold)),
                  const Divider(color: Colors.white12),
                  Expanded(
                    child: StreamBuilder<QuerySnapshot>>(
                      stream: _firestore
                          .collection('announcements')
                          .doc(postId)
                          .collection('comments')
                          .orderBy('createdAt', descending: false)
                          .limit(100)
                          .snapshots(),
                      builder: (context, subSnap) {
                        return StreamBuilder<DocumentSnapshot>>(
                          stream: _firestore.collection('announcements').doc(postId).snapshots(),
                          builder: (context, docSnap) {
                            if (docSnap.connectionState == ConnectionState.waiting &&
                                subSnap.connectionState == ConnectionState.waiting) {
                              return const Center(child: CircularProgressIndicator(color: _accentCyan));
                            }

                            final mergedComments = <String>[];

                            final rawData = docSnap.data?.data();
                            if (rawData != null) {
                              final rawStructured = rawData['comments_entries'];
                              if (rawStructured is List && rawStructured.isNotEmpty) {
                                for (final item in rawStructured) {
                                  final formatted = _formatCommentDisplay(item);
                                  if (formatted.isNotEmpty && !mergedComments.contains(formatted)) {
                                    mergedComments.add(formatted);
                                  }
                                }
                              } else {
                                final rawList = rawData['comments_list'];
                                if (rawList is List) {
                                  for (final item in rawList) {
                                    final formatted = _formatCommentDisplay(item);
                                    if (formatted.isNotEmpty && !mergedComments.contains(formatted)) {
                                      mergedComments.add(formatted);
                                    }
                                  }
                                }
                              }
                            }

                            if (subSnap.hasData) {
                              for (final d in subSnap.data!.docs) {
                                final formatted = _formatCommentDisplay(d.data());
                                if (formatted.isNotEmpty && !mergedComments.contains(formatted)) {
                                  mergedComments.add(formatted);
                                }
                              }
                            }

                            if (mergedComments.isEmpty) {
                              return const Center(child: Text('لا توجد تعليقات بعد', style: TextStyle(color: Colors.white54)));
                            }
                            return ListView.builder(
                              itemCount: mergedComments.length,
                              itemBuilder: (context, index) {
                                return ListTile(
                                  key: ValueKey('comment_$index'),
                                  leading: const Icon(Icons.person, color: _accentCyan),
                                  title: Text(mergedComments[index], style: const TextStyle(color: Colors.white)),
                                );
                              },
                            );
                          },
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      Expanded(
                        child: TextField(
                          controller: commentController,
                          maxLength: _maxCommentLength,
                          style: const TextStyle(color: Colors.white),
                          decoration: InputDecoration(
                            counterText: '',
                            hintText: 'اضف تعليقا...',
                            hintStyle: const TextStyle(color: Colors.white38),
                            border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                            filled: true,
                            fillColor: _bgDark,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      IconButton(
                        tooltip: 'ارسال التعليق',
                        icon: const Icon(Icons.send, color: _accentCyan),
                        onPressed: () async {
                          final text = commentController.text.trim();
                          if (text.isEmpty) return;
                          if (text.length > _maxCommentLength) {
                            _showSnack('الحد الاقصى للتعليق $_maxCommentLength حرف', backgroundColor: _sosRed);
                            return;
                          }
                          final now = DateTime.now();
                          if (_lastCommentSentAt != null && now.difference(_lastCommentSentAt!) < _commentRateLimit) {
                            _showSnack('انتظر بضع ثوان قبل ارسال تعليق اخر', backgroundColor: Colors.orange.shade800);
                            return;
                          }
                          _lastCommentSentAt = now;
                          await _ensureFirebaseSession();

                          final nowIso = now.toUtc().toIso8601String();
                          final commentData = <String, dynamic>{
                            'text': text,
                            'userId': _userId.trim().isNotEmpty ? _userId.trim() : 'guest',
                            'authUid': _authUid,
                            'userName': _userName.trim().isNotEmpty ? _userName.trim() : 'مستخدم',
                            'createdAtIso': nowIso,
                            'createdAt': FieldValue.serverTimestamp(),
                          };

                          final postRef = _firestore.collection('announcements').doc(postId);
                          await postRef.collection('comments').add(commentData);
                          await postRef.update({
                            'comments': FieldValue.increment(1),
                          });
                          commentController.clear();
                        },
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ).whenComplete(() => commentController.dispose());
  }

  @override
  Widget build(BuildContext context) {
    final String badgeName = _userName;
    final String activeStation = _currentStationName();
    final mediaQuery = MediaQuery.of(context);
    final int targetCacheWidth = (mediaQuery.size.width * mediaQuery.devicePixelRatio).round();
    final activePageController = _controllerForCategory(_selectedCategory);

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _surfaceDark,
          elevation: 0,
          leading: PopupMenuButton<String>(
            tooltip: 'الاقسام',
            icon: const Icon(Icons.menu, color: Colors.white),
            onSelected: (value) => setState(() => _selectedCategory = value),
            itemBuilder: (context) => _dynamicCategories
                .map((cat) => PopupMenuItem<String>(value: cat, child: Text(cat)))
                .toList(),
          ),
          title: GestureDetector(
            onLongPress: _showAdminLoginDialog,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildCircleIcon(Icons.warning, Colors.redAccent, _toggleSos, label: 'تنبيه الطوارئ'),
                const SizedBox(width: 8),
                _buildCircleIcon(Icons.radar, _accentCyan, () {
                  Navigator.push(context, MaterialPageRoute(builder: (context) => const RadarScreen()));
                }, label: 'الرادار'),
              ],
            ),
          ),
          actions: [
            Semantics(
              label: 'الحساب',
              child: IconButton(
                tooltip: 'الحساب',
                icon: _avatarBytes != null
                    ? CircleAvatar(
                        radius: 15,
                        backgroundImage: MemoryImage(_avatarBytes!),
                      )
                    : const Icon(Icons.account_circle, color: _accentCyan, size: 28),
                onPressed: _openFullScreenAccount,
              ),
            ),
            if (_isAdmin) ...[
              Semantics(
                label: 'المسودة',
                child: IconButton(
                  tooltip: 'المسودة',
                  icon: Icon(Icons.drafts, color: _hasSavedDraft ? Colors.amberAccent : Colors.white70, size: 24),
                  onPressed: _openPostStudio,
                ),
              ),
              Semantics(
                label: 'نشر جديد',
                child: IconButton(
                  tooltip: 'نشر جديد',
                  icon: const Icon(Icons.add_circle, color: _accentCyan, size: 28),
                  onPressed: _openPostStudio,
                ),
              ),
            ],
          ],
        ),
        bottomNavigationBar: BottomNavigationBar(
          currentIndex: _currentIndex,
          onTap: (index) => setState(() => _currentIndex = index),
          backgroundColor: _surfaceDark,
          selectedItemColor: _accentBlue,
          unselectedItemColor: Colors.grey,
          type: BottomNavigationBarType.fixed,
          items: const [
            BottomNavigationBarItem(icon: Icon(Icons.campaign), label: 'المنشورات'),
            BottomNavigationBarItem(icon: Icon(Icons.chat), label: 'الدردشة'),
            BottomNavigationBarItem(icon: Icon(Icons.devices), label: 'الاجهزة'),
          ],
        ),
        body: Stack(
          children: [
            StreamBuilder<List>>(
              stream: _postsStream,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator(color: _accentCyan));
                }
                final postsList = snapshot.data ?? const >[];
                if (postsList.isEmpty) {
                  return const Center(child: Text('لا توجد منشورات', style: TextStyle(color: Colors.white70)));
                }

                final filteredPosts = >[];
                for (final post in postsList) {
                  if (_selectedCategory == 'الكل') {
                    filteredPosts.add(post);
                  } else {
                    final tag = ((post['tag']) ?? 'الكل').toString();
                    if (tag == _selectedCategory) {
                      filteredPosts.add(post);
                    }
                  }
                }

                if (filteredPosts.isEmpty) {
                  return const Center(child: Text('لا توجد منشورات في هذا القسم', style: TextStyle(color: Colors.white70)));
                }

                return PageView.builder(
                  key: ValueKey('posts_pageview_$_selectedCategory'),
                  controller: activePageController,
                  scrollDirection: Axis.vertical,
                  itemCount: filteredPosts.length,
                  itemBuilder: (context, index) {
                    final post = filteredPosts[index];
                    final docId = (post['id'] ?? index).toString();
                    return _buildPost(
                      post,
                      key: ValueKey('post_$docId'),
                      cacheWidth: targetCacheWidth,
                    );
                  },
                );
              },
            ),
            Positioned(
              top: 10,
              right: 12,
              child: GestureDetector(
                onTap: _openFullScreenAccount,
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
                  decoration: BoxDecoration(
                    color: _surfaceDark.withOpacity(0.92),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: _accentCyan.withOpacity(0.25)),
                    boxShadow: [
                      BoxShadow(color: Colors.black.withOpacity(0.4), blurRadius: 8),
                    ],
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      _avatarBytes != null
                          ? CircleAvatar(
                              radius: 10,
                              backgroundImage: MemoryImage(_avatarBytes!),
                            )
                          : const Icon(Icons.person, color: _accentCyan, size: 15),
                      if (badgeName.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Text(
                          badgeName,
                          style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                        ),
                      ],
                      if (_selectedCategory != 'الكل') ...[
                        const SizedBox(width: 6),
                        Text(
                          '• $_selectedCategory',
                          style: const TextStyle(color: Colors.amberAccent, fontSize: 11),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            if (_isRadioActive)
              Positioned(
                top: 10,
                left: 86,
                right: 120,
                child: GestureDetector(
                  onTap: _openRadioModal,
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                    decoration: BoxDecoration(
                      color: _cardDark.withOpacity(0.95),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: _accentBlue, width: 1.2),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_isRadioLoading)
                          const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(strokeWidth: 2, color: _accentCyan),
                          )
                        else
                          const Icon(Icons.radio, color: _accentCyan, size: 18),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            _isRadioLoading
                                ? 'جاري تشغيل: $activeStation'
                                : 'الاذاعة: $activeStation',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(color: Colors.white, fontSize: 12, fontWeight: FontWeight.bold),
                          ),
                        ),
                        const SizedBox(width: 6),
                        GestureDetector(
                          onTap: _stopRadioPlayback,
                          child: const Icon(Icons.stop_circle_outlined, color: Colors.redAccent, size: 18),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            Positioned(
              left: 14,
              top: 0,
              bottom: 0,
              child: Center(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Semantics(
                      label: _isSosActive ? 'ايقاف نداء الاستغاثة' : 'زر نداء الاستغاثة SOS',
                      child: FloatingActionButton(
                        heroTag: 'sos_btn',
                        onPressed: _toggleSos,
                        backgroundColor: _isSosActive ? Colors.green : _sosRed,
                        child: Container(
                          width: 70,
                          height: 70,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: RadialGradient(
                              colors: _isSosActive
                                  ? [Colors.greenAccent, Colors.green]
                                  : [Colors.redAccent, const Color(0xFFB71C1C)],
                            ),
                          ),
                          child: Center(
                            child: Text(
                              _isSosActive ? 'ايقاف' : 'SOS',
                              style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 19),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    Semantics(
                      label: 'تشغيل وضبط الراديو',
                      child: GestureDetector(
                        onTap: _openRadioModal,
                        child: Container(
                          width: 58,
                          height: 58,
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            color: _isRadioActive ? _accentBlue : _cardDark,
                            border: Border.all(color: _isRadioActive ? _accentCyan : Colors.white24, width: 1.5),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withOpacity(0.55),
                                blurRadius: 10,
                                offset: const Offset(0, 4),
                              ),
                            ],
                          ),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              const Icon(Icons.radio, color: Colors.white, size: 20),
                              const SizedBox(height: 2),
                              Text(
                                _isRadioActive ? activeStation : 'راديو',
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold),
                              ),
                            ],
                          ),
                        ),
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
  }

  Widget _buildCircleIcon(IconData icon, Color color, VoidCallback onPressed, {required String label}) {
    return Semantics(
      label: label,
      child: GestureDetector(
        onTap: onPressed,
        child: Container(
          padding: const EdgeInsets.all(8),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            gradient: LinearGradient(
              colors: [color.withOpacity(0.55), Colors.black.withOpacity(0.85)],
            ),
            border: Border.all(color: Colors.white.withOpacity(0.25)),
          ),
          child: Icon(icon, color: Colors.white, size: 19),
        ),
      ),
    );
  }

  Rect _shareOriginRect(BuildContext btnContext) {
    final renderBox = btnContext.findRenderObject() as RenderBox?;
    if (renderBox != null && renderBox.hasSize) {
      final offset = renderBox.localToGlobal(Offset.zero);
      return offset & renderBox.size;
    }
    return const Rect.fromLTWH(0, 0, 100, 100);
  }

  Widget _buildPost(
    Map<String, dynamic> post, {
    Key? key,
    required int cacheWidth,
  }) {
    final Uint8List? base64Bytes = _decodeBase64Image(post['image']);
    final String imageUrl = (post['image_url'] ?? '').toString().trim();
    final int safeCacheWidth = cacheWidth > 0 ? cacheWidth : 1080;

    Widget rawImage;
    if (imageUrl.isNotEmpty) {
      rawImage = Image.network(
        imageUrl,
        fit: BoxFit.cover,
        cacheWidth: safeCacheWidth,
        filterQuality: FilterQuality.high,
        errorBuilder: (ctx, err, st) => base64Bytes != null
            ? Image.memory(
                base64Bytes,
                fit: BoxFit.cover,
                cacheWidth: safeCacheWidth,
                gaplessPlayback: true,
                filterQuality: FilterQuality.high,
              )
            : const Icon(Icons.broken_image, color: Colors.white54, size: 48),
      );
    } else if (base64Bytes != null) {
      rawImage = Image.memory(
        base64Bytes,
        fit: BoxFit.cover,
        cacheWidth: safeCacheWidth,
        gaplessPlayback: true,
        filterQuality: FilterQuality.high,
      );
    } else {
      rawImage = const Icon(Icons.image_not_supported, color: Colors.white38, size: 48);
    }

    return Stack(
      key: key,
      fit: StackFit.expand,
      children: [
        const ColoredBox(color: _bgDark),
        Positioned.fill(child: rawImage),
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          height: 220,
          child: IgnorePointer(
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    Colors.black.withOpacity(0.75),
                    Colors.transparent,
                  ],
                ),
              ),
            ),
          ),
        ),
        Positioned(
          bottom: 22,
          right: 14,
          child: Column(
            children: [
              GestureDetector(
                onTap: () async {
                  await _firestore.collection('announcements').doc(post['id'].toString()).update({'likes': FieldValue.increment(1)});
                },
                child: _buildActionButton(Icons.favorite, (post['likes'] ?? 0).toString(), Colors.redAccent),
              ),
              const SizedBox(height: 16),
              GestureDetector(
                onTap: () => _showComments(post),
                child: _buildActionButton(Icons.comment, (post['comments'] ?? 0).toString(), Colors.white),
              ),
              const SizedBox(height: 16),
              Builder(
                builder: (shareCtx) => GestureDetector(
                  onTap: () => Share.share(
                    (post['content'] ?? '').toString(),
                    sharePositionOrigin: _shareOriginRect(shareCtx),
                  ),
                  child: _buildActionButton(Icons.share, 'مشاركة', Colors.white),
                ),
              ),
              if (_isAdmin) ...[
                const SizedBox(height: 16),
                GestureDetector(
                  onTap: () => _deletePost(post),
                  child: _buildActionButton(Icons.delete_forever, 'حذف', Colors.redAccent),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildActionButton(IconData icon, String label, Color color) {
    return Column(
      children: [
        Container(
          padding: const EdgeInsets.all(6),
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: Colors.black.withOpacity(0.35),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(0.5),
                blurRadius: 10,
                spreadRadius: 1,
                offset: const Offset(0, 4),
              ),
            ],
          ),
          child: Icon(icon, color: color, size: 30, shadows: const [Shadow(color: Colors.black, blurRadius: 6)]),
        ),
        const SizedBox(height: 4),
        Text(
          label,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 12,
            fontWeight: FontWeight.bold,
            shadows: [Shadow(color: Colors.black, blurRadius: 5)],
          ),
        ),
      ],
    );
  }
}
