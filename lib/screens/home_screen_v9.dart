import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
import 'package:permission_handler/permission_handler.dart';

import '../models/trusted_contact.dart';
import '../services/contacts_service.dart';
import '../services/friends_chat_service.dart';
import 'friend_sync_service.dart';
import 'radar_screen.dart';
import 'social_accounts_screen.dart';
import '../post_studio_screen.dart';
import '../services/guest_identity_service.dart';

class RadioPreset {
  final name;
  final url;
  const RadioPreset({required this.name, required this.url});
}

class RadarGridPainter extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.cyanAccent.withValues(alpha: 0.15)
      ..strokeWidth = 1.0
      ..style = PaintingStyle.stroke;

    final center = Offset(size.width / 2, size.height / 2);
    final radius = size.width / 2;

    canvas.drawLine(Offset(center.dx, 0), Offset(center.dx, size.height), paint);
    canvas.drawLine(Offset(0, center.dy), Offset(size.width, center.dy), paint);
    canvas.drawLine(Offset(0, 0), Offset(size.width, size.height), paint);
    canvas.drawLine(Offset(size.width, 0), Offset(0, size.height), paint);
    canvas.drawCircle(center, radius, paint);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}

class HelpScreen extends StatelessWidget {
  final VoidCallback? onFinished;

  const HelpScreen({super.key, this.onFinished});

  Future<void> _completeHelp(BuildContext context) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('showInstructions', false);
    } catch (_) {}

    if (onFinished != null) {
      onFinished!();
    } else if (context.mounted) {
      Navigator.pop(context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: const Color(0xFF0A0E17),
        appBar: AppBar(
          title: const Text(
            'كيف يعمل التطبيق؟',
            style: TextStyle(color: Colors.cyanAccent),
          ),
          backgroundColor: Colors.transparent,
          iconTheme: const IconThemeData(color: Colors.cyanAccent),
        ),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const Icon(Icons.shield_moon, color: Colors.cyanAccent, size: 80),
            const SizedBox(height: 20),
            const Text(
              'مرحباً بك في تطبيق الناصح',
              textAlign: TextAlign.center,
              style: TextStyle(
                color: Colors.white,
                fontSize: 22,
                fontWeight: FontWeight.bold,
              ),
            ),
            const SizedBox(height: 30),
            _buildHelpItem(
              '1️⃣',
              'تشغيل الأجهزة',
              'تأكد من تشغيل البلوتوث وخدمة الموقع (GPS) في هاتفك.',
            ),
            _buildHelpItem(
              '2️⃣',
              'الرادار',
              'سيقوم التطبيق بالبحث تلقائياً عن المستخدمين الآخرين القريبين منك وعرضهم على الشاشة.',
            ),
            _buildHelpItem(
              '3️⃣',
              'إرسال الاستغاثة',
              'عند وقوع خطر، اضغط على الزر الأحمر "إرسال استغاثة SOS" واكتب رسالتك.',
            ),
            _buildHelpItem(
              '4️⃣',
              'شبكة الطوارئ (Mesh)',
              'حتى لو كنت بعيداً عن الشخص، سيقوم التطبيق بتمرير الرسالة من هاتف إلى هاتف حتى تصل إليه.',
            ),
            _buildHelpItem(
              '5️⃣',
              'بدون إنترنت',
              'التطبيق لا يحتاج إلى شبكة إنترنت أو أبراج اتصال ليعمل إطلاقاً.',
            ),
            const SizedBox(height: 40),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: Colors.cyanAccent,
                padding: const EdgeInsets.symmetric(vertical: 15),
              ),
              onPressed: () => _completeHelp(context),
              child: const Text(
                'فهمت، المتابعة',
                style: TextStyle(
                  color: Colors.black,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildHelpItem(String number, String title, String description) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 20),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(number, style: const TextStyle(fontSize: 24)),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  style: const TextStyle(
                    color: Colors.cyanAccent,
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  description,
                  style: const TextStyle(
                    color: Colors.white70,
                    fontSize: 14,
                    height: 1.5,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class HomeScreenV9 extends StatefulWidget {
  const HomeScreenV9({super.key});
  @override
  State<HomeScreenV9> createState() => _HomeScreenV9State();
}

class _HomeScreenV9State extends State<HomeScreenV9>
    with SingleTickerProviderStateMixin {
  static const _sosSoundAsset = 'war-alarm-sound-long.mp3';
  static const _radioFreqsKey = 'elnaseh_user_radio_freqs_v1';
  static const _radioUrlsKey = 'elnaseh_user_radio_urls_v1';
  static const _activeRadioIndexKey = 'elnaseh_active_radio_idx_v1';
  static const _postDraftKey = 'elnaseh_post_draft_v1';
  static const _allowMessagesKey = 'elnaseh_allow_messages_v1';
  static const _messagesFromFriendsOnlyKey = 'elnaseh_msg_friends_only_v1';
  static const _blockedUsersKey = 'elnaseh_blocked_users_v1';
  static const _friendsListKey = 'elnaseh_friends_list_v1';
  static const _radarOpenFriendsKey = 'elnaseh_radar_open_friends_v1';
  static const _avatarKey = 'elnaseh_user_avatar_b64_v1';
  static const _secretPinKey = 'elnaseh_secret_pin_v1';
  static const _userNameKey = 'elnaseh_user_name_v1';
  static const _likedPostsKey = 'elnaseh_liked_posts_v1';
  static const _accountCreatedKey = 'elnaseh_account_created_v1';
  static const _showInstructionsKey = 'showInstructions';

  static const _secAccountPinHashKey = 'elnaseh_sec_account_pin_hash_v1';
  static const _secAccountPinValueKey = 'elnaseh_sec_account_pin_value_v1';
  static const _secAdminPinHashKey = 'elnaseh_sec_admin_pin_hash_v1';
  static const _secAdminSessionKey = 'elnaseh_sec_admin_session_v1';
  static const _secAdminSessionExpiryKey = 'elnaseh_sec_admin_session_exp_v1';
  static const _secAdminSessionUidKey = 'elnaseh_sec_admin_session_uid_v1';

  static const _postsPageLimit = 20;
  static const _maxAvatarBytes = 1500000;
  static const _maxDecodedImageBytes = 2500000;
  static const _maxImageCacheBytes = 52428800;
  static const _maxFlashFailures = 5;
  static const _maxCommentLength = 500;
  static const _commentRateLimit = Duration(seconds: 4);
  static const _adminSessionTtl = Duration(hours: 12);
  static const _stopSosMaxWait = Duration(seconds: 5);
  static const _unusedControllerTtl = Duration(minutes: 1);
  static const _fbTimeout = Duration(seconds: 8);

  static const _bgDark = Color(0xFF121212);
  static const _surfaceDark = Color(0xFF181818);
  static const _cardDark = Color(0xFF1E1E1E);
  static const _accentBlue = Color(0xFF1E88E5);
  static const _accentCyan = Color(0xFF00E5FF);
  static const _sosRed = Color(0xFFD32F2F);

  static const _radioPresets = [
    RadioPreset(
      name: 'اذاعة القران الكريم - السعودية',
      url: 'https://stream.radiojar.com/8s5u5t6tvzuvv',
    ),
    RadioPreset(
      name: 'اذاعة الرياض',
      url: 'https://stream.radiojar.com/2x5z8n9tvzuvv',
    ),
    RadioPreset(
      name: 'اذاعة نداء الاسلام',
      url: 'https://stream.radiojar.com/4g6w9p7tvzuvv',
    ),
    RadioPreset(
      name: 'موزاييك FM - تونس',
      url: 'https://radio.mosaiquefm.net/mosalive',
    ),
    RadioPreset(
      name: 'الاذاعة الوطنية - تونس',
      url: 'https://rtstream.radionationale.tn/live',
    ),
    RadioPreset(
      name: 'اذاعة الشباب - تونس',
      url: 'https://rtstream.radiojeunes.tn/live',
    ),
  ];

  static const _defaultRadioNames = [
    'اذاعة القران الكريم - السعودية',
    'اذاعة الرياض',
    'موزاييك FM - تونس',
  ];

  static const _defaultRadioUrls = [
    'https://stream.radiojar.com/8s5u5t6tvzuvv',
    'https://stream.radiojar.com/2x5z8n9tvzuvv',
    'https://radio.mosaiquefm.net/mosalive',
  ];

  late final _hudSweepController;

  var _currentIndex = 0;
  var _activeRadioIndex = 0;
  var _playToken = 0;
  var _flashFailCount = 0;
  var _selectedCategory = 'الكل';
  var _userName = '';
  var _userId = '';
  var _authUid = '';
  var _isDisposed = false;
  var _isDialogOpen = false;
  var _skipAdminDeleteConfirm = false;
  var _missingCriticalPermission = false;
  var _checkingAccountGate = true;
  var _requiresAccountCreation = false;
  var _checkingOnboarding = true;
  var _showHelpGuide = false;
  Uint8List? _avatarBytes;
  DateTime? _lastCommentSentAt;

  var _sessionSecretPinDisplay = '';
  var _hasAccountPinConfigured = false;

  var _radarVisibilityMode = 'all';
  var _friendsList = [];
  var _radarOpenFriends = [];
  var _likedPostIds = [];
  var _allowMessages = true;
  var _messagesFriendsOnly = false;
  var _blockedUsers = [];

  var _unreadMessagesCount = 0;
  final Map<String, int> _unreadByFriendId = {};
  String? _latestIncomingSenderName;
  String? _latestIncomingPreview;
  StreamSubscription? _incomingMessagesSub;

  final _categoryControllers = {};
  final _controllerCleanupTimers = {};
  final _picker = ImagePicker();
  final _secureStorage = const FlutterSecureStorage();
  final _secureRandom = Random.secure();
  final _friendSyncService = FriendSyncService();

  var _isSosActive = false;
  var _isFlashOn = false;
  var _torchBusy = false;
  var _isTogglingSos = false;
  var _isRadioActive = false;
  var _isRadioLoading = false;
  var _hasSavedDraft = false;
  var _isAdmin = false;

  Future<void>? _activeSosToggleFuture;

  var _radioFrequencies = List.from(_defaultRadioNames);
  var _radioUrls = List.from(_defaultRadioUrls);
  var _dynamicCategories = ['الكل'];

  Timer? _flashTimer;
  Timer? _vibrationTimer;

  final _audioPlayer = AudioPlayer();
  final _radioPlayer = AudioPlayer();
  final _firestore = FirebaseFirestore.instance;
  final _firebaseAuth = FirebaseAuth.instance;

  @override
  void initState() {
    super.initState();
    _hudSweepController = AnimationController(
      vsync: this,
      duration: const Duration(seconds: 7),
    )..repeat();
    PaintingBinding.instance.imageCache.maximumSizeBytes = _maxImageCacheBytes;
    _initializeAppState();
  }

  Future<void> _requestStartupPermissions() async {
    if (_isDisposed || !mounted) return;
    var hasMissing = false;
    try {
      final perms = [
        Permission.locationWhenInUse,
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.bluetoothAdvertise,
        Permission.nearbyWifiDevices,
      ];
      for (final p in perms) {
        if (_isDisposed || !mounted) return;
        final status = await p.status;
        var current = status;
        if (current.isDenied || current.isLimited) {
          current = await p.request();
        }
        if (current.isPermanentlyDenied || current.isRestricted) {
          hasMissing = true;
        }
      }
      if (!_isDisposed && mounted) {
        setState(() => _missingCriticalPermission = hasMissing);
      }
    } catch (e, st) {
      _logError('requestStartupPermissions', e, st);
    }
  }

  Future<bool> _ensureFirebaseSession() async {
    try {
      var user = _firebaseAuth.currentUser;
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

  Future<void> _loadLikedPosts() async {
    if (_isDisposed) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getStringList(_likedPostsKey) ?? const [];
      if (!_isDisposed && mounted) {
        setState(() => _likedPostIds = _toStringList(saved));
      }
    } catch (e, st) {
      _logError('loadLikedPosts', e, st);
    }
  }

  void _listenToIncomingChatNotifications() {
    _incomingMessagesSub?.cancel();
    final ownerKey =
        _userId.trim().isNotEmpty ? _userId.trim().toUpperCase() : 'NS-6844';
    try {
      _incomingMessagesSub = _firestore
          .collection('friend_messages')
          .where('receiverId', isEqualTo: ownerKey)
          .snapshots()
          .listen(
        (snap) {
          if (_isDisposed || !mounted) return;
          final Map<String, int> perFriend = {};
          var totalUnread = 0;
          String? latestSender;
          String? latestText;
          int latestMs = -1;

          for (final doc in snap.docs) {
            final data = doc.data();
            final senderId =
                '${data['senderId'] ?? data['fromId'] ?? ''}'.trim().toUpperCase();
            final senderName =
                '${data['senderName'] ?? data['fromName'] ?? 'صديق'}'.trim();
            final text = '${data['text'] ?? data['message'] ?? ''}'.trim();
            final isRead = data['isRead'] == true || data['read'] == true;

            if (!isRead && senderId.isNotEmpty) {
              perFriend[senderId] = (perFriend[senderId] ?? 0) + 1;
              totalUnread++;
              final ts = data['createdAt'];
              final ms = ts is Timestamp
                  ? ts.millisecondsSinceEpoch
                  : int.tryParse('${data['createdAtMs'] ?? 0}') ?? 0;
              if (ms >= latestMs) {
                latestMs = ms;
                latestSender = senderName;
                latestText = text.isNotEmpty ? text : 'رسالة جديدة';
              }
            }
          }

          final previousTotal = _unreadMessagesCount;
          if (!_isDisposed && mounted) {
            setState(() {
              _unreadByFriendId
                ..clear()
                ..addAll(perFriend);
              _unreadMessagesCount = totalUnread;
              if (totalUnread > 0 && latestSender != null) {
                _latestIncomingSenderName = latestSender;
                _latestIncomingPreview = latestText;
              } else if (totalUnread == 0) {
                _latestIncomingSenderName = null;
                _latestIncomingPreview = null;
              }
            });
          }

          if (totalUnread > previousTotal && latestSender != null) {
            _showSnack(
              'رسالة جديدة من $latestSender${latestText != null && latestText.isNotEmpty ? ": $latestText" : ""}',
              backgroundColor: _accentBlue,
            );
          }
        },
        onError: (e, st) => _logError('listenIncomingMessages', e, st),
      );
    } catch (e, st) {
      _logError('setupIncomingMessagesListener', e, st);
    }
  }

  Future<void> _markFriendMessagesRead(String friendId) async {
    final cleanFriendId = friendId.trim().toUpperCase();
    final ownerKey =
        _userId.trim().isNotEmpty ? _userId.trim().toUpperCase() : 'NS-6844';
    if (cleanFriendId.isEmpty) return;

    if (!_isDisposed && mounted) {
      setState(() {
        final removed = _unreadByFriendId.remove(cleanFriendId) ?? 0;
        _unreadMessagesCount = max(0, _unreadMessagesCount - removed);
        if (_unreadMessagesCount == 0) {
          _latestIncomingSenderName = null;
          _latestIncomingPreview = null;
        }
      });
    }

    try {
      final snap = await _firestore
          .collection('friend_messages')
          .where('receiverId', isEqualTo: ownerKey)
          .where('senderId', isEqualTo: cleanFriendId)
          .get();
      final batch = _firestore.batch();
      var hasUpdates = false;
      for (final d in snap.docs) {
        if (d.data()['isRead'] != true) {
          batch.update(d.reference, {'isRead': true});
          hasUpdates = true;
        }
      }
      if (hasUpdates) {
        await batch.commit();
      }
    } catch (e, st) {
      _logError('markFriendMessagesRead', e, st);
    }
  }

  Future<void> _initializeAppState() async {
    if (_isDisposed || !mounted) return;
    await _ensureFirebaseSession();
    if (_isDisposed || !mounted) return;
    await _loadAccountSettings();
    if (_isDisposed || !mounted) return;

    final prefs = await SharedPreferences.getInstance();
    final shouldShowHelp = prefs.getBool(_showInstructionsKey) ?? true;

    if (!_isDisposed && mounted) {
      setState(() {
        _showHelpGuide = !_requiresAccountCreation && shouldShowHelp;
        _checkingOnboarding = false;
      });
    }

    if (!_requiresAccountCreation && !shouldShowHelp) {
      await _requestStartupPermissions();
    }

    if (_isDisposed || !mounted) return;
    if (!_requiresAccountCreation) {
      _listenToIncomingChatNotifications();
    }
    await _loadLikedPosts();
    if (_isDisposed || !mounted) return;
    try {
      await _purgePlainPinFromPrefs(prefs);
    } catch (e, st) {
      _logError('initializeAppState.purgePrefs', e, st);
    }
    if (_isDisposed || !mounted) return;
    if (!_requiresAccountCreation && _authUid.isNotEmpty) {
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
    _incomingMessagesSub?.cancel();
    _hudSweepController.dispose();
    _flashTimer?.cancel();
    _vibrationTimer?.cancel();
    for (final t in _controllerCleanupTimers.values) {
      t.cancel();
    }
    _controllerCleanupTimers.clear();
    for (final c in _categoryControllers.values) {
      c.dispose();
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

  PageController _controllerForCategory(category) {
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

  void _scheduleControllerCleanup(category) {
    _controllerCleanupTimers[category]?.cancel();
    _controllerCleanupTimers[category] = Timer(_unusedControllerTtl, () {
      if (_isDisposed || category == _selectedCategory) return;
      _controllerCleanupTimers.remove(category)?.cancel();
      _categoryControllers.remove(category)?.dispose();
    });
  }

  void _logError(tag, error, stackTrace) {
    debugPrint('[HomeScreenV9][$tag] $error');
    debugPrintStack(stackTrace: stackTrace, label: tag);
  }

  void _showSnack(message, {backgroundColor = _cardDark}) {
    if (_isDisposed || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_isDisposed || !mounted) return;
      final messenger = ScaffoldMessenger.maybeOf(context);
      if (messenger == null) return;
      messenger.removeCurrentSnackBar();
      messenger.showSnackBar(
        SnackBar(
          content: Text('$message'),
          backgroundColor: backgroundColor,
        ),
      );
    });
  }

  List _toStringList(items) {
    final out = [];
    for (final x in items) {
      final s = '$x'.trim();
      if (s.isNotEmpty) out.add(s);
    }
    return out;
  }

  String _currentStationName() {
    if (_radioFrequencies.isEmpty) return 'راديو';
    final idx = _activeRadioIndex.clamp(0, _radioFrequencies.length - 1);
    return '${_radioFrequencies[idx]}';
  }

  String _normalizeForSort(input) {
    return '$input'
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

  void _sortFriendsAlphabetically(list) {
    list.sort((a, b) => _normalizeForSort(a).compareTo(_normalizeForSort(b)));
  }

  List _cleanList(rawList, {sortAlpha = false}) {
    if (rawList is! List) return [];
    final cleaned = [];
    for (final item in rawList) {
      final text = '$item'
          .replaceAll(RegExp(r'[\u200B-\u200F\u202A-\u202E\uFEFF]'), '')
          .trim();
      if (text.isEmpty) continue;
      final norm = _normalizeForSort(text);
      if (!cleaned.any((existing) => _normalizeForSort(existing) == norm)) {
        cleaned.add(text);
      }
    }
    if (sortAlpha) _sortFriendsAlphabetically(cleaned);
    return cleaned;
  }

  String _hashPinValue(pin) =>
      sha256.convert(utf8.encode('$pin'.trim())).toString();

  Future<String?> _readSecurePinHash(key) async {
    try {
      final val = await _secureStorage.read(key: key);
      return (val != null && val.trim().isNotEmpty) ? val.trim() : null;
    } catch (e, st) {
      _logError('readSecurePinHash', e, st);
      return null;
    }
  }

  Future<void> _writeSecurePinHash(key, pin) async {
    if ('$pin'.trim().isEmpty) return;
    try {
      await _secureStorage.write(key: key, value: _hashPinValue(pin));
    } catch (e, st) {
      _logError('writeSecurePinHash', e, st);
    }
  }

  String _accountPinStorageKey(String userId) {
    final cleanId = userId.trim().toUpperCase();
    return cleanId.isNotEmpty
        ? '${_secAccountPinValueKey}_$cleanId'
        : _secAccountPinValueKey;
  }

  Future<String> _readAccountSecretPin(String userId, Map rawMap) async {
    try {
      final scopedKey = _accountPinStorageKey(userId);
      final fromScoped = await _secureStorage.read(key: scopedKey);
      if (fromScoped != null && fromScoped.trim().isNotEmpty) {
        return fromScoped.trim();
      }
      final fromGeneric = await _secureStorage.read(key: _secAccountPinValueKey);
      if (fromGeneric != null && fromGeneric.trim().isNotEmpty) {
        if (userId.trim().isNotEmpty) {
          await _secureStorage.write(key: scopedKey, value: fromGeneric.trim());
        }
        return fromGeneric.trim();
      }
      final fromMap =
          '${rawMap['secretPin'] ?? rawMap['pin'] ?? ''}'.trim();
      if (fromMap.isNotEmpty) {
        await _writeAccountSecretPin(userId, fromMap);
        return fromMap;
      }
    } catch (e, st) {
      _logError('readAccountSecretPin', e, st);
    }
    return '';
  }

  Future<void> _writeAccountSecretPin(String userId, String pin) async {
    final cleanPin = pin.trim();
    if (cleanPin.isEmpty) return;
    try {
      await _writeSecurePinHash(_secAccountPinHashKey, cleanPin);
      await _secureStorage.write(
        key: _secAccountPinValueKey,
        value: cleanPin,
      );
      if (userId.trim().isNotEmpty) {
        await _secureStorage.write(
          key: _accountPinStorageKey(userId),
          value: cleanPin,
        );
      }
    } catch (e, st) {
      _logError('writeAccountSecretPin', e, st);
    }
  }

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

      if (token == null ||
          token.trim().isEmpty ||
          adminHash == null ||
          expRaw == null) {
        await _invalidateAdminSession();
        return;
      }
      if (savedUid != null &&
          savedUid.trim().isNotEmpty &&
          savedUid.trim() != currentKey) {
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

  Future<void> _persistAdminSession(adminHash) async {
    try {
      final currentKey = _effectiveOwnerKey();
      final expiry = DateTime.now().add(_adminSessionTtl);
      final nonce = base64UrlEncode(
        List.generate(32, (_) => _secureRandom.nextInt(256)),
      );
      final sessionVal = sha256
          .convert(
            utf8.encode(
              '$adminHash|$currentKey|${expiry.millisecondsSinceEpoch}|$nonce',
            ),
          )
          .toString();
      await _secureStorage.write(key: _secAdminSessionKey, value: sessionVal);
      await _secureStorage.write(
        key: _secAdminSessionExpiryKey,
        value: '${expiry.millisecondsSinceEpoch}',
      );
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

  Map _mergePeerEntry(
    existingPeer, {
    required id,
    required name,
    required isOnlinePeer,
    required radarVisible,
    required friendAllowedMe,
  }) {
    final merged = {};
    if (existingPeer != null) {
      existingPeer.forEach((k, v) => merged['$k'] = v);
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
    required accountId,
    required accountName,
    required visibilityMode,
    required friends,
    required openRadarFriends,
    required blockedUsers,
  }) async {
    if (_isDisposed) return;
    try {
      final cleanId = '$accountId'.trim().isNotEmpty
          ? '$accountId'.trim().toUpperCase()
          : 'NS-6844';
      final cleanName = '$accountName'.trim().isNotEmpty
          ? '$accountName'.trim()
          : 'مستخدم';

      _friendSyncService.updateAccountIdentity(
        accountId: cleanId,
        accountName: cleanName,
      );

      final blockedNames = [];
      for (final b in blockedUsers) {
        final n = _normalizeForSort(b);
        if (n.isNotEmpty && !blockedNames.contains(n)) {
          blockedNames.add(n);
        }
      }
      final openNames = [];
      for (final o in openRadarFriends) {
        final n = _normalizeForSort(o);
        if (n.isNotEmpty && !openNames.contains(n)) {
          openNames.add(n);
        }
      }

      final items = [];
      for (final rawFriend in friends) {
        final fName = '$rawFriend'.trim();
        if (fName.isEmpty) continue;
        final norm = _normalizeForSort(fName);
        final isBlocked = blockedNames.contains(norm);
        final isExplicitlyOpen = !isBlocked && openNames.contains(norm);

        final visibleNow;
        if (visibilityMode == 'none' || isBlocked) {
          visibleNow = false;
        } else if (visibilityMode == 'selected') {
          visibleNow = isExplicitlyOpen;
        } else {
          visibleNow = openNames.isEmpty ? true : isExplicitlyOpen;
        }

        final entry = _mergePeerEntry(
          null,
          id: norm.toUpperCase(),
          name: fName,
          isOnlinePeer: !isBlocked,
          radarVisible: visibleNow,
          friendAllowedMe: !isBlocked,
        );
        items.add(entry);
      }

      await _friendSyncService.syncFriendsToRadar(
        externalFriends: items.isEmpty ? null : items,
      );
    } catch (e, st) {
      _logError('syncHomeWithFriendService', e, st);
    }
  }

  Future<bool> _claimAccountNameInCloud({
    required displayName,
    required userId,
    required avatarBase64,
  }) async {
    if (_authUid.trim().isEmpty) return false;
    final normalized = _normalizeForSort(displayName);
    if (normalized.isEmpty || '$userId'.trim().isEmpty) return false;
    try {
      return await _firestore.runTransaction((tx) async {
        final docRef = _firestore
            .collection('elnaseh_usernames')
            .doc(normalized);
        final snap = await tx.get(docRef);
        if (snap.exists) {
          final data = snap.data();
          final ownerAuthUid = '${data?['authUid'] ?? ''}'.trim();
          final ownerUserId = '${data?['userId'] ?? ''}'.trim().toUpperCase();
          if (ownerAuthUid.isNotEmpty && ownerAuthUid != _authUid.trim()) {
            return false;
          }
          if (ownerAuthUid.isEmpty &&
              ownerUserId.isNotEmpty &&
              ownerUserId != '$userId'.trim().toUpperCase()) {
            return false;
          }
        }
        tx.set(
          docRef,
          {
            'userId': '$userId'.trim().toUpperCase(),
            'authUid': _authUid.trim(),
            'displayName': '$displayName'.trim(),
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

  bool _hasValidImageMagicBytes(Uint8List bytes) {
    if (bytes.length < 4) return false;
    if (bytes[0] == 0x89 &&
        bytes[1] == 0x50 &&
        bytes[2] == 0x4E &&
        bytes[3] == 0x47) {
      return true;
    }
    if (bytes[0] == 0xFF && bytes[1] == 0xD8 && bytes[2] == 0xFF) return true;
    if (bytes[0] == 0x47 &&
        bytes[1] == 0x49 &&
        bytes[2] == 0x46 &&
        bytes[3] == 0x38) {
      return true;
    }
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

  Uint8List? _decodeBase64Image(rawImage) {
    if (rawImage == null) return null;
    final str = '$rawImage'.trim();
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

  Future<void> _loadAccountSettings() async {
    if (_isDisposed) return;
    try {
      final account =
          await GuestIdentityService.instance.loadOrCreateAudienceAccount();
      final rawIdentity =
          await GuestIdentityService.instance.readRawIdentity();
      final rawMap = rawIdentity is Map ? rawIdentity : {};
      final prefs = await SharedPreferences.getInstance();

      final explicitlyCreated = prefs.getBool(_accountCreatedKey) ?? false;
      final rawSavedName =
          '${rawMap['displayName'] ?? prefs.getString(_userNameKey) ?? prefs.getString('userName') ?? ''}'
              .trim();
      final resolvedId = '${rawMap['userId'] ?? account.userId}'.trim();
      final loadedPin = await _readAccountSecretPin(resolvedId, rawMap);
      if (loadedPin.isNotEmpty) {
        await _writeAccountSecretPin(resolvedId, loadedPin);
      }

      final rawAvatarFromFile = '${rawMap['avatarBase64'] ?? ''}'.trim();
      final rawAvatarFromPrefs = (prefs.getString(_avatarKey) ?? '').trim();
      final resolvedAvatar = _decodeBase64Image(rawAvatarFromFile) ??
          _decodeBase64Image(rawAvatarFromPrefs) ??
          _avatarBytes;

      final accountHash = await _readSecurePinHash(_secAccountPinHashKey);
      final hasPinNow = accountHash != null || loadedPin.isNotEmpty;
      final hasAvatarNow = resolvedAvatar != null && resolvedAvatar.isNotEmpty;
      final hasValidNameNow =
          rawSavedName.length >= 2 && rawSavedName != 'مستخدم';

      final accountIsComplete =
          (explicitlyCreated || hasPinNow) && hasAvatarNow && hasValidNameNow;

      final resolvedName = hasValidNameNow ? rawSavedName : '';
      final encodedAvatar =
          hasAvatarNow ? base64Encode(resolvedAvatar!) : '';

      if (accountIsComplete) {
        await prefs.setBool(_accountCreatedKey, true);
        await GuestIdentityService.instance.saveIdentityDetails(
          displayName: resolvedName,
          avatarBase64: encodedAvatar,
          secretPin: loadedPin,
        );
        await prefs.setString(_userNameKey, resolvedName);
        await prefs.setString('userName', resolvedName);
        if (encodedAvatar.isNotEmpty) {
          await prefs.setString(_avatarKey, encodedAvatar);
        }
      }

      final savedVis = (prefs.getString('radarVisibilityMode') ?? 'all').trim();
      final cleanedFriends = _cleanList(
        prefs.getStringList(_friendsListKey),
        sortAlpha: true,
      );
      final cleanedOpenRadar =
          _cleanList(prefs.getStringList(_radarOpenFriendsKey));
      final allowMsg = prefs.getBool(_allowMessagesKey) ?? true;
      final friendsOnly = prefs.getBool(_messagesFromFriendsOnlyKey) ?? false;
      final cleanedBlocked = _cleanList(prefs.getStringList(_blockedUsersKey));
      final resolvedVisMode =
          (savedVis == 'all' || savedVis == 'selected' || savedVis == 'none')
              ? savedVis
              : 'all';

      if (accountIsComplete) {
        await _syncHomeWithFriendService(
          accountId: resolvedId,
          accountName: resolvedName,
          visibilityMode: resolvedVisMode,
          friends: cleanedFriends,
          openRadarFriends: cleanedOpenRadar,
          blockedUsers: cleanedBlocked,
        );
      }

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
          if (loadedPin.isNotEmpty) {
            _sessionSecretPinDisplay = loadedPin;
          }
          _hasAccountPinConfigured = hasPinNow;
          _requiresAccountCreation = !accountIsComplete;
          _checkingAccountGate = false;
        });
      }
    } catch (e, st) {
      _logError('loadAccountSettings', e, st);
      if (!_isDisposed && mounted) {
        setState(() {
          _checkingAccountGate = false;
        });
      }
    }
  }

  Future<bool> _completeMandatoryAccountCreation({
    required String name,
    required String pin,
    required Uint8List avatarBytes,
  }) async {
    final sessionReady = await _ensureFirebaseSession();
    if (!sessionReady || _authUid.trim().isEmpty) {
      _showSnack(
        'تعذر تهيئة جلسة المصادقة، تحقق من الاتصال وحاول مرة أخرى',
        backgroundColor: _sosRed,
      );
      return false;
    }

    final cleanName = name.trim();
    final cleanPin = pin.trim();
    final encodedAvatar = base64Encode(avatarBytes);
    final activeId = _userId.trim().isNotEmpty
        ? _userId.trim().toUpperCase()
        : 'NS-${_secureRandom.nextInt(9000) + 1000}';

    final claimed = await _claimAccountNameInCloud(
      displayName: cleanName,
      userId: activeId,
      avatarBase64: encodedAvatar,
    );
    if (!claimed) {
      _showSnack(
        'هذا الاسم محجوز مسبقاً أو تعذر حجزه، اختر اسماً آخر',
        backgroundColor: _sosRed,
      );
      return false;
    }

    await _writeAccountSecretPin(activeId, cleanPin);
    await GuestIdentityService.instance.saveIdentityDetails(
      displayName: cleanName,
      avatarBase64: encodedAvatar,
      secretPin: cleanPin,
    );

    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_accountCreatedKey, true);
    await prefs.setString(_userNameKey, cleanName);
    await prefs.setString('userName', cleanName);
    await prefs.setString(_avatarKey, encodedAvatar);

    await _syncHomeWithFriendService(
      accountId: activeId,
      accountName: cleanName,
      visibilityMode: _radarVisibilityMode,
      friends: _friendsList,
      openRadarFriends: _radarOpenFriends,
      blockedUsers: _blockedUsers,
    );

    final shouldShowHelp = prefs.getBool(_showInstructionsKey) ?? true;

    if (!_isDisposed && mounted) {
      setState(() {
        _userId = activeId;
        _userName = cleanName;
        _avatarBytes = avatarBytes;
        _sessionSecretPinDisplay = cleanPin;
        _hasAccountPinConfigured = true;
        _requiresAccountCreation = false;
        _showHelpGuide = shouldShowHelp;
        _checkingOnboarding = false;
      });
    }
    if (!shouldShowHelp) {
      await _requestStartupPermissions();
    }
    _listenToIncomingChatNotifications();
    _showSnack('تم إنشاء حسابك بنجاح، أهلاً بك يا $cleanName');
    return true;
  }

  Future<Uint8List?> _pickAvatarBytes() async {
    try {
      final file = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 75,
        maxWidth: 600,
      );
      if (file == null || _isDisposed) return null;
      final byteLen = await File(file.path).length();
      if (byteLen > _maxAvatarBytes) {
        _showSnack(
          'حجم الصورة كبير جدا، اختر صورة اصغر من 1.5 ميجابايت',
          backgroundColor: _sosRed,
        );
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
    final pinCtrl = TextEditingController(text: _sessionSecretPinDisplay);

    var tempAvatar = _avatarBytes;
    var tempVis = _radarVisibilityMode;
    var tempFriends = _cleanList(_friendsList, sortAlpha: true);
    var tempOpenRadar = _cleanList(_radarOpenFriends);
    var tempAllowMsg = _allowMessages;
    var tempFriendsOnly = _messagesFriendsOnly;
    var tempBlocked = _cleanList(_blockedUsers);
    var obscurePin = false;
    var isSaving = false;

    Navigator.push(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (ctx) => StatefulBuilder(
          builder: (context, setScreenState) {
            void applyVisibilityMode(nextMode) {
              setScreenState(() {
                tempVis = nextMode;
                if (nextMode == 'none') {
                  tempOpenRadar.clear();
                } else if (nextMode == 'all') {
                  tempOpenRadar = _cleanList(tempFriends);
                } else {
                  tempOpenRadar.retainWhere(
                    (openName) => tempFriends.any(
                      (f) => _normalizeForSort(f) == _normalizeForSort(openName),
                    ),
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
                if (tempVis == 'all' &&
                    !tempOpenRadar.any((x) => _normalizeForSort(x) == norm)) {
                  tempOpenRadar.add(val);
                }
                friendInputCtrl.clear();
              });
            }

            void removeFriendValue(friendName) {
              final norm = _normalizeForSort(friendName);
              setScreenState(() {
                tempFriends.removeWhere((f) => _normalizeForSort(f) == norm);
                tempOpenRadar.removeWhere((x) => _normalizeForSort(x) == norm);
              });
            }

            void addBlockedValue(rawVal) {
              final val = '$rawVal'.trim();
              if (val.isEmpty) return;
              final norm = _normalizeForSort(val);
              if (tempFriends.any((f) => _normalizeForSort(f) == norm)) {
                _showSnack(
                  'هذا الاسم ضمن قائمة الاصدقاء، احذفه من الاصدقاء اولا',
                  backgroundColor: _sosRed,
                );
                return;
              }
              if (tempBlocked.any((item) => _normalizeForSort(item) == norm)) {
                return;
              }
              setScreenState(() {
                tempBlocked.add(val);
                tempOpenRadar.removeWhere((f) => _normalizeForSort(f) == norm);
              });
            }

            Future<void> saveAccount() async {
              if (isSaving) return;
              setScreenState(() => isSaving = true);
              try {
                final cleanName = nameCtrl.text.trim().isNotEmpty
                    ? nameCtrl.text.trim()
                    : _userName;
                if (cleanName.trim().length < 2) {
                  _showSnack(
                    'اكتب اسما لا يقل عن حرفين',
                    backgroundColor: _sosRed,
                  );
                  return;
                }
                final enteredPin = pinCtrl.text.trim();
                final effectivePin = enteredPin.isNotEmpty
                    ? enteredPin
                    : _sessionSecretPinDisplay.trim();
                if (effectivePin.length < 4) {
                  _showSnack(
                    'الرمز السري يجب ان يكون 4 رموز على الاقل',
                    backgroundColor: _sosRed,
                  );
                  return;
                }

                final sessionReady = await _ensureFirebaseSession();
                if (!sessionReady || _authUid.trim().isEmpty) {
                  _showSnack(
                    'تعذر تهيئة جلسة المصادقة، تحقق من الاتصال',
                    backgroundColor: _sosRed,
                  );
                  return;
                }

                final cleanFriends = _cleanList(tempFriends, sortAlpha: true);
                final cleanOpenRadar = _cleanList(tempOpenRadar);
                final cleanBlocked = _cleanList(tempBlocked);
                final upperAllowed = cleanOpenRadar
                    .map((e) => _normalizeForSort(e).toUpperCase())
                    .toList();
                final hasTemp = tempAvatar != null && tempAvatar!.isNotEmpty;
                final hasSaved = _avatarBytes != null && _avatarBytes!.isNotEmpty;
                final encodedAvatar = hasTemp
                    ? base64Encode(tempAvatar!)
                    : (hasSaved ? base64Encode(_avatarBytes!) : '');

                final claimed = await _claimAccountNameInCloud(
                  displayName: cleanName,
                  userId: _userId,
                  avatarBase64: encodedAvatar,
                );
                if (!claimed) {
                  _showSnack(
                    'تعذر حجز الاسم، قد يكون محجوزا او حدث خطأ في الاتصال',
                    backgroundColor: _sosRed,
                  );
                  return;
                }

                await _writeAccountSecretPin(_userId, effectivePin);

                await GuestIdentityService.instance.saveIdentityDetails(
                  displayName: cleanName,
                  avatarBase64: encodedAvatar,
                  secretPin: effectivePin,
                );

                final prefs = await SharedPreferences.getInstance();
                await prefs.setBool(_accountCreatedKey, true);
                await prefs.setString(_userNameKey, cleanName);
                await prefs.setString('userName', cleanName);
                if (encodedAvatar.isNotEmpty) {
                  await prefs.setString(_avatarKey, encodedAvatar);
                }
                await prefs.setString('radarVisibilityMode', tempVis);
                await prefs.setStringList(
                  _friendsListKey,
                  cleanFriends.map((e) => '$e').toList(),
                );
                await prefs.setStringList(
                  _radarOpenFriendsKey,
                  cleanOpenRadar.map((e) => '$e').toList(),
                );
                await prefs.setStringList('allowedRadarFriendIds', upperAllowed);
                await prefs.setBool(_allowMessagesKey, tempAllowMsg);
                await prefs.setBool(_messagesFromFriendsOnlyKey, tempFriendsOnly);
                await prefs.setStringList(
                  _blockedUsersKey,
                  cleanBlocked.map((e) => '$e').toList(),
                );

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
                    _sessionSecretPinDisplay = effectivePin;
                    _hasAccountPinConfigured = true;
                  });
                }
                if (ctx.mounted) Navigator.pop(ctx);
                _showSnack('تم حفظ اعدادات الحساب والرقم السري');
              } finally {
                if (!_isDisposed && mounted) {
                  setScreenState(() => isSaving = false);
                }
              }
            }

            final activePinPreview = pinCtrl.text.trim().isNotEmpty
                ? pinCtrl.text.trim()
                : _sessionSecretPinDisplay.trim();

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
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 17,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  actions: [
                    if (isSaving)
                      const Padding(
                        padding: EdgeInsets.all(14),
                        child: SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: _accentCyan,
                          ),
                        ),
                      )
                    else
                      TextButton(
                        onPressed: saveAccount,
                        child: const Text(
                          'حفظ',
                          style: TextStyle(
                            color: _accentCyan,
                            fontSize: 15,
                            fontWeight: FontWeight.bold,
                          ),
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
                                  backgroundImage: tempAvatar != null
                                      ? MemoryImage(tempAvatar!)
                                      : null,
                                  child: tempAvatar == null
                                      ? const Icon(
                                          Icons.person,
                                          color: _accentCyan,
                                          size: 42,
                                        )
                                      : null,
                                ),
                                Container(
                                  padding: const EdgeInsets.all(7),
                                  decoration: const BoxDecoration(
                                    color: _accentBlue,
                                    shape: BoxShape.circle,
                                  ),
                                  child: const Icon(
                                    Icons.camera_alt,
                                    color: Colors.white,
                                    size: 16,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (_userId.isNotEmpty) ...[
                            const SizedBox(height: 8),
                            Text(
                              'معرف الحساب: $_userId',
                              style: const TextStyle(
                                color: Colors.white54,
                                fontSize: 12,
                              ),
                            ),
                          ],
                          const SizedBox(height: 12),
                          TextField(
                            controller: nameCtrl,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'اسم الحساب',
                              labelStyle: TextStyle(color: _accentCyan),
                              enabledBorder: UnderlineInputBorder(
                                borderSide: BorderSide(color: Colors.white24),
                              ),
                              focusedBorder: UnderlineInputBorder(
                                borderSide: BorderSide(color: _accentCyan),
                              ),
                            ),
                          ),
                          const SizedBox(height: 12),
                          TextField(
                            controller: pinCtrl,
                            obscureText: obscurePin,
                            onChanged: (_) => setScreenState(() {}),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                            ),
                            decoration: InputDecoration(
                              labelText:
                                  'الرمز السري للحساب (يمكنك تغييره وحفظه)',
                              labelStyle: const TextStyle(
                                color: _accentCyan,
                                fontSize: 13,
                              ),
                              enabledBorder: const UnderlineInputBorder(
                                borderSide: BorderSide(color: Colors.white24),
                              ),
                              focusedBorder: const UnderlineInputBorder(
                                borderSide: BorderSide(color: _accentCyan),
                              ),
                              suffixIcon: IconButton(
                                icon: Icon(
                                  obscurePin
                                      ? Icons.visibility_off
                                      : Icons.visibility,
                                  color: _accentCyan,
                                  size: 20,
                                ),
                                onPressed: () =>
                                    setScreenState(() => obscurePin = !obscurePin),
                              ),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 12,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              color: _bgDark,
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color: _accentCyan.withValues(alpha: 0.25),
                              ),
                            ),
                            child: Row(
                              children: [
                                const Icon(
                                  Icons.lock_outline,
                                  color: _accentCyan,
                                  size: 16,
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Text(
                                    activePinPreview.isNotEmpty
                                        ? 'الرمز السري للحساب: $activePinPreview'
                                        : (_hasAccountPinConfigured
                                            ? 'الرمز السري للحساب محفوظ مسبقا'
                                            : 'الرمز السري: غير معين حاليا'),
                                    style: const TextStyle(
                                      color: Colors.white70,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                                if (activePinPreview.isNotEmpty)
                                  GestureDetector(
                                    onTap: () {
                                      Clipboard.setData(
                                        ClipboardData(text: activePinPreview),
                                      );
                                      _showSnack('تم نسخ الرمز السري');
                                    },
                                    child: const Icon(
                                      Icons.copy_rounded,
                                      color: _accentCyan,
                                      size: 16,
                                    ),
                                  ),
                              ],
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
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          const SizedBox(height: 10),
                          DropdownButton(
                            value: tempVis,
                            isExpanded: true,
                            dropdownColor: _cardDark,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                            items: const [
                              DropdownMenuItem(
                                value: 'all',
                                child: Text('الرادار مفتوح للجميع'),
                              ),
                              DropdownMenuItem(
                                value: 'selected',
                                child: Text('الرادار حسب اختياري للاصدقاء'),
                              ),
                              DropdownMenuItem(
                                value: 'none',
                                child: Text('الرادار مغلق للجميع'),
                              ),
                            ],
                            onChanged: (val) {
                              if (val != null) applyVisibilityMode(val);
                            },
                          ),
                          if (tempVis == 'selected' && tempFriends.isEmpty) ...[
                            const SizedBox(height: 8),
                            const Text(
                              'لا اصدقاء، لن يظهر الرادار',
                              style: TextStyle(
                                color: Colors.amberAccent,
                                fontSize: 12,
                              ),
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
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              Text(
                                '${tempFriends.length}',
                                style: const TextStyle(
                                  color: _accentCyan,
                                  fontSize: 13,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                side: const BorderSide(color: _accentCyan),
                                padding: const EdgeInsets.symmetric(
                                  vertical: 10,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              icon: const Icon(
                                Icons.people_alt,
                                color: _accentCyan,
                                size: 18,
                              ),
                              label: const Text(
                                'فتح قائمة الاصدقاء والرادار',
                                style: TextStyle(
                                  color: _accentCyan,
                                  fontWeight: FontWeight.bold,
                                  fontSize: 13,
                                ),
                              ),
                              onPressed: () async {
                                await Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    builder: (_) => SocialAccountsScreen(
                                      initialAccountId: _userId,
                                      initialAccountName:
                                          nameCtrl.text.trim().isNotEmpty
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
                                    if (_sessionSecretPinDisplay.isNotEmpty &&
                                        pinCtrl.text.trim().isEmpty) {
                                      pinCtrl.text = _sessionSecretPinDisplay;
                                    }
                                    if (_avatarBytes != null) {
                                      tempAvatar = _avatarBytes;
                                    }
                                    tempVis = _radarVisibilityMode;
                                    tempFriends = _cleanList(
                                      _friendsList,
                                      sortAlpha: true,
                                    );
                                    tempOpenRadar =
                                        _cleanList(_radarOpenFriends);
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
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                  ),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    hintText: 'اضافة صديق للقائمة...',
                                    hintStyle: TextStyle(color: Colors.white38),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: _accentBlue,
                                ),
                                onPressed: addFriendValue,
                                child: const Text(
                                  'اضافة',
                                  style: TextStyle(color: Colors.white),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          if (tempFriends.isEmpty)
                            const Text(
                              'لا يوجد اصدقاء في القائمة',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 12,
                              ),
                            )
                          else
                            ...tempFriends.map((friendName) {
                              final normFriend = _normalizeForSort(friendName);
                              final isRadarOpen = tempVis == 'all'
                                  ? true
                                  : (tempVis == 'none'
                                      ? false
                                      : tempOpenRadar.any(
                                          (x) =>
                                              _normalizeForSort(x) ==
                                              normFriend,
                                        ));
                              return Container(
                                key: ValueKey('friend_$friendName'),
                                margin: const EdgeInsets.only(bottom: 8),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 8,
                                ),
                                decoration: BoxDecoration(
                                  color: _bgDark,
                                  borderRadius: BorderRadius.circular(12),
                                  border: Border.all(color: Colors.white10),
                                ),
                                child: Row(
                                  children: [
                                    const Icon(
                                      Icons.person_outline,
                                      color: _accentCyan,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 8),
                                    Expanded(
                                      child: Text(
                                        '$friendName',
                                        style: const TextStyle(
                                          color: Colors.white,
                                          fontWeight: FontWeight.bold,
                                          fontSize: 13,
                                        ),
                                      ),
                                    ),
                                    Text(
                                      isRadarOpen
                                          ? 'الرادار مفتوح'
                                          : 'الرادار مغلق',
                                      style: TextStyle(
                                        color: isRadarOpen
                                            ? Colors.lightGreenAccent
                                            : Colors.white54,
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
                                            if (!tempOpenRadar.any(
                                              (x) =>
                                                  _normalizeForSort(x) ==
                                                  normFriend,
                                            )) {
                                              tempOpenRadar.add(friendName);
                                            }
                                          } else {
                                            tempOpenRadar.removeWhere(
                                              (x) =>
                                                  _normalizeForSort(x) ==
                                                  normFriend,
                                            );
                                          }
                                        });
                                      },
                                    ),
                                    TextButton(
                                      onPressed: () =>
                                          removeFriendValue(friendName),
                                      child: const Text(
                                        'ازالة',
                                        style: TextStyle(
                                          color: Colors.redAccent,
                                          fontWeight: FontWeight.bold,
                                        ),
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
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 15,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            value: tempAllowMsg,
                            activeColor: _accentBlue,
                            title: const Text(
                              'استقبال الرسائل',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                              ),
                            ),
                            onChanged: (val) =>
                                setScreenState(() => tempAllowMsg = val),
                          ),
                          SwitchListTile(
                            contentPadding: EdgeInsets.zero,
                            value: tempFriendsOnly,
                            activeColor: _accentBlue,
                            title: const Text(
                              'رسائل الاصدقاء فقط',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                              ),
                            ),
                            onChanged: (val) =>
                                setScreenState(() => tempFriendsOnly = val),
                          ),
                          const SizedBox(height: 8),
                          Row(
                            children: [
                              Expanded(
                                child: TextField(
                                  controller: blockInputCtrl,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                  ),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    hintText: 'حظر اسم او معرف...',
                                    hintStyle: TextStyle(color: Colors.white38),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: _sosRed,
                                ),
                                onPressed: () {
                                  addBlockedValue(blockInputCtrl.text);
                                  blockInputCtrl.clear();
                                },
                                child: const Text(
                                  'حظر',
                                  style: TextStyle(color: Colors.white),
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          if (tempBlocked.isEmpty)
                            const Text(
                              'لا توجد حسابات محظورة',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 12,
                              ),
                            )
                          else
                            Wrap(
                              spacing: 8,
                              runSpacing: 8,
                              children: tempBlocked.map((label) {
                                final normBlocked = _normalizeForSort(label);
                                return Chip(
                                  key: ValueKey('blocked_$label'),
                                  backgroundColor: _bgDark,
                                  side: BorderSide(
                                    color: _sosRed.withValues(alpha: 0.6),
                                  ),
                                  label: Text(
                                    '$label',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 12,
                                    ),
                                  ),
                                  deleteIcon: const Icon(
                                    Icons.close,
                                    size: 16,
                                    color: Colors.redAccent,
                                  ),
                                  onDeleted: () {
                                    setScreenState(() {
                                      tempBlocked.removeWhere(
                                        (x) =>
                                            _normalizeForSort(x) == normBlocked,
                                      );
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

  Future<void> _openFullScreenConversation({
    required String ownerKey,
    required TrustedContact friend,
  }) async {
    if (_isDisposed || !mounted) return;
    await _markFriendMessagesRead(friend.friendId);
    if (_isDisposed || !mounted) return;

    await Navigator.push(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (ctx) => _FullScreenConversationWrapper(
          ownerUserId: ownerKey,
          ownerName: _userName,
          friend: friend,
          allowMessages: _allowMessages,
          messagesFromFriendsOnly: _messagesFriendsOnly,
          blockedUsers: _blockedUsers.map((e) => '$e').toList(),
          onBlockFriend: () async {
            final norm = _normalizeForSort(friend.displayName);
            if (norm.isEmpty) return;
            final updatedBlocked = _cleanList([
              ..._blockedUsers,
              friend.displayName,
            ]);
            final updatedFriends = _friendsList
                .where((f) => _normalizeForSort(f) != norm)
                .toList();
            final prefs = await SharedPreferences.getInstance();
            await prefs.setStringList(
              _blockedUsersKey,
              updatedBlocked.map((e) => '$e').toList(),
            );
            await prefs.setStringList(
              _friendsListKey,
              updatedFriends.map((e) => '$e').toList(),
            );
            if (!_isDisposed && mounted) {
              setState(() {
                _blockedUsers = updatedBlocked;
                _friendsList = updatedFriends;
              });
            }
            _showSnack('تم حظر ${friend.displayName}');
          },
        ),
      ),
    );
    await _markFriendMessagesRead(friend.friendId);
  }

  Future<void> _openFriendsInboxModal() async {
    if (_isDisposed || !mounted) return;
    final ownerKey = _userId.trim().isNotEmpty
        ? _userId.trim().toUpperCase()
        : 'NS-6844';
    final contacts = await ContactsService.instance.loadContacts(ownerKey);
    final searchCtrl = TextEditingController();
    var queryText = '';

    if (!mounted) {
      searchCtrl.dispose();
      return;
    }
    showModalBottomSheet(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            final filteredContacts = contacts.where((item) {
              final TrustedContact c = item;
              if (queryText.trim().isEmpty) return true;
              final q = _normalizeForSort(queryText);
              return _normalizeForSort(c.displayName).contains(q) ||
                  _normalizeForSort(c.friendId).contains(q);
            }).toList();

            return Directionality(
              textDirection: TextDirection.rtl,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.chat_bubble_outline,
                                color: _accentCyan,
                              ),
                              const SizedBox(width: 8),
                              const Text(
                                'رسائل الاصدقاء',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                              if (_unreadMessagesCount > 0) ...[
                                const SizedBox(width: 8),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 8,
                                    vertical: 2,
                                  ),
                                  decoration: BoxDecoration(
                                    color: _sosRed,
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Text(
                                    '$_unreadMessagesCount جديد',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                              ],
                            ],
                          ),
                          Text(
                            '${contacts.length}',
                            style: const TextStyle(
                              color: _accentCyan,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      TextField(
                        controller: searchCtrl,
                        onChanged: (val) =>
                            setModalState(() => queryText = val),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                        ),
                        decoration: InputDecoration(
                          isDense: true,
                          prefixIcon: const Icon(
                            Icons.search,
                            color: _accentCyan,
                            size: 18,
                          ),
                          hintText: 'بحث عن صديق...',
                          hintStyle: const TextStyle(color: Colors.white38),
                          filled: true,
                          fillColor: _bgDark,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                      const SizedBox(height: 12),
                      if (filteredContacts.isEmpty)
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 18),
                          child: Center(
                            child: Column(
                              children: [
                                const Text(
                                  'لا يوجد اصدقاء مطابقون او مضافون بعد',
                                  style: TextStyle(
                                    color: Colors.white54,
                                    fontSize: 13,
                                  ),
                                ),
                                const SizedBox(height: 10),
                                OutlinedButton.icon(
                                  style: OutlinedButton.styleFrom(
                                    side: const BorderSide(color: _accentCyan),
                                  ),
                                  icon: const Icon(
                                    Icons.people_alt,
                                    color: _accentCyan,
                                    size: 18,
                                  ),
                                  label: const Text(
                                    'ادارة الاصدقاء',
                                    style: TextStyle(color: _accentCyan),
                                  ),
                                  onPressed: () {
                                    Navigator.pop(ctx);
                                    _openFullScreenAccount();
                                  },
                                ),
                              ],
                            ),
                          ),
                        )
                      else
                        ConstrainedBox(
                          constraints: BoxConstraints(
                            maxHeight: MediaQuery.of(context).size.height * 0.42,
                          ),
                          child: ListView.separated(
                            shrinkWrap: true,
                            itemCount: filteredContacts.length,
                            separatorBuilder: (_, __) =>
                                const Divider(color: Colors.white10),
                            itemBuilder: (_, idx) {
                              final TrustedContact c = filteredContacts[idx];
                              final friendUnread =
                                  _unreadByFriendId[c.friendId.trim().toUpperCase()] ??
                                      0;
                              return ListTile(
                                leading: Stack(
                                  clipBehavior: Clip.none,
                                  children: [
                                    const CircleAvatar(
                                      backgroundColor: _bgDark,
                                      child: Icon(
                                        Icons.person,
                                        color: _accentCyan,
                                      ),
                                    ),
                                    if (friendUnread > 0)
                                      Positioned(
                                        top: -3,
                                        left: -3,
                                        child: Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 1,
                                          ),
                                          decoration: BoxDecoration(
                                            color: _sosRed,
                                            borderRadius:
                                                BorderRadius.circular(10),
                                          ),
                                          child: Text(
                                            '$friendUnread',
                                            style: const TextStyle(
                                              color: Colors.white,
                                              fontSize: 10,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                      ),
                                  ],
                                ),
                                title: Text(
                                  c.displayName,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                subtitle: Text(
                                  friendUnread > 0
                                      ? '$friendUnread رسالة جديدة • ${c.friendId}'
                                      : c.friendId,
                                  style: TextStyle(
                                    color: friendUnread > 0
                                        ? _accentCyan
                                        : Colors.white54,
                                    fontSize: 11,
                                    fontWeight: friendUnread > 0
                                        ? FontWeight.bold
                                        : FontWeight.normal,
                                  ),
                                ),
                                trailing: const Icon(
                                  Icons.arrow_back_ios_new,
                                  color: _accentCyan,
                                  size: 16,
                                ),
                                onTap: () {
                                  Navigator.pop(ctx);
                                  _openFullScreenConversation(
                                    ownerKey: ownerKey,
                                    friend: c,
                                  );
                                },
                              );
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            );
          },
        );
      },
    ).whenComplete(() => searchCtrl.dispose());
  }

  void _openDevicesStatusSheet() {
    if (_isDisposed || !mounted) return;
    final currentStation = _currentStationName();
    final activeId = _userId.trim().isNotEmpty ? _userId.trim() : 'غير محدد';

    showModalBottomSheet(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return Directionality(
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
                      Icon(Icons.devices, color: _accentCyan),
                      SizedBox(width: 8),
                      Text(
                        'حالة الجهاز والاتصال',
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
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.badge_outlined, color: _accentCyan),
                    title: const Text(
                      'معرف الحساب',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                    subtitle: Text(
                      activeId,
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      _missingCriticalPermission
                          ? Icons.warning_amber_rounded
                          : Icons.verified_user_outlined,
                      color: _missingCriticalPermission
                          ? Colors.amberAccent
                          : Colors.lightGreenAccent,
                    ),
                    title: const Text(
                      'اذونات الموقع والبلوتوث والاتصال القريب',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                    subtitle: Text(
                      _missingCriticalPermission
                          ? 'توجد اذونات تحتاج تفعيل من الاعدادات'
                          : 'جميع الاذونات مفعلة',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(
                      Icons.radio,
                      color: _isRadioActive ? _accentCyan : Colors.white54,
                    ),
                    title: const Text(
                      'حالة الراديو المباشر',
                      style: TextStyle(color: Colors.white70, fontSize: 12),
                    ),
                    subtitle: Text(
                      _isRadioActive ? 'يعمل: $currentStation' : 'متوقف',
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
                        child: OutlinedButton.icon(
                          style: OutlinedButton.styleFrom(
                            side: const BorderSide(color: _accentCyan),
                          ),
                          icon: const Icon(
                            Icons.refresh,
                            color: _accentCyan,
                            size: 18,
                          ),
                          label: const Text(
                            'فحص الاذونات',
                            style: TextStyle(color: _accentCyan),
                          ),
                          onPressed: () async {
                            Navigator.pop(ctx);
                            await _requestStartupPermissions();
                            _showSnack('تم تحديث فحص الاذونات');
                          },
                        ),
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: _accentBlue,
                          ),
                          icon: const Icon(
                            Icons.radar,
                            color: Colors.white,
                            size: 18,
                          ),
                          label: const Text(
                            'فتح الرادار',
                            style: TextStyle(color: Colors.white),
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
                        ),
                      ),
                    ],
                  ),
                  if (_missingCriticalPermission) ...[
                    const SizedBox(height: 8),
                    SizedBox(
                      width: double.infinity,
                      child: TextButton.icon(
                        icon: const Icon(
                          Icons.settings,
                          color: Colors.amberAccent,
                          size: 18,
                        ),
                        label: const Text(
                          'فتح اعدادات النظام لتفعيل الاذونات',
                          style: TextStyle(
                            color: Colors.amberAccent,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        onPressed: () {
                          Navigator.pop(ctx);
                          openAppSettings();
                        },
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Future<void> _checkDraftStatus() async {
    if (_isDisposed) return;
    try {
      final prefs = await SharedPreferences.getInstance();
      final rawDraft = prefs.getString(_postDraftKey);
      var found = false;
      if (rawDraft != null && rawDraft.trim().isNotEmpty) {
        final decoded = jsonDecode(rawDraft);
        if (decoded is Map) {
          final content = '${decoded['content'] ?? ''}'.trim();
          final title = '${decoded['title'] ?? ''}'.trim();
          final imageUrl = '${decoded['image_url'] ?? ''}'.trim();
          final imageB64 = '${decoded['image'] ?? ''}'.trim();
          found = content.isNotEmpty ||
              title.isNotEmpty ||
              imageUrl.isNotEmpty ||
              imageB64.isNotEmpty;
        }
      }
      if (!_isDisposed && mounted) setState(() => _hasSavedDraft = found);
    } catch (e, st) {
      _logError('checkDraftStatus', e, st);
    }
  }

  Future<void> _openPostStudio() async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => const PostStudioScreen()),
    );
    await _checkDraftStatus();
  }

  Future<void> _deletePost(post) async {
    final postId = '${post['id'] ?? ''}';
    if (postId.isEmpty) return;

    final authorUid =
        '${post['authorUid'] ?? post['author_uid'] ?? ''}'.trim();
    final matchesUid = authorUid.isNotEmpty &&
        _authUid.trim().isNotEmpty &&
        authorUid == _authUid.trim();

    if (!_isAdmin && !matchesUid) {
      _showSnack(
        'لا تملك صلاحية حذف هذا المنشور',
        backgroundColor: _sosRed,
      );
      return;
    }

    var confirmed = _isAdmin && _skipAdminDeleteConfirm;

    if (!confirmed) {
      if (_isDialogOpen || _isDisposed || !mounted) return;
      _isDialogOpen = true;
      var dontAskAgain = _skipAdminDeleteConfirm;
      var dialogResult;
      try {
        dialogResult = await showDialog(
          context: context,
          builder: (ctx) => StatefulBuilder(
            builder: (context, setDialogState) => Directionality(
              textDirection: TextDirection.rtl,
              child: AlertDialog(
                backgroundColor: _cardDark,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(16),
                ),
                title: const Text(
                  'حذف المنشور',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                content: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Text(
                      'هل انت متاكد من حذف هذا المنشور نهائيا؟',
                      style: TextStyle(color: Colors.white70),
                    ),
                    if (_isAdmin) ...[
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Checkbox(
                            value: dontAskAgain,
                            activeColor: _accentBlue,
                            onChanged: (val) => setDialogState(
                              () => dontAskAgain = val == true,
                            ),
                          ),
                          const Expanded(
                            child: Text(
                              'عدم السؤال مرة اخرى في هذه الجلسة',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 12,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.pop(ctx, false),
                    child: const Text(
                      'الغاء',
                      style: TextStyle(color: Colors.grey),
                    ),
                  ),
                  ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: _sosRed,
                      foregroundColor: Colors.white,
                    ),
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

  Future<void> _deleteComment(postId, commentId, commentData) async {
    if ('$postId'.trim().isEmpty || '$commentId'.trim().isEmpty) return;
    final commentAuthUid = '${commentData['authUid'] ?? ''}'.trim();
    final canDeleteComment = _isAdmin ||
        (commentAuthUid.isNotEmpty &&
            _authUid.trim().isNotEmpty &&
            commentAuthUid == _authUid.trim());

    if (!canDeleteComment) {
      _showSnack('يمكنك حذف تعليقاتك فقط', backgroundColor: _sosRed);
      return;
    }

    try {
      final postRef = _firestore.collection('announcements').doc('$postId');
      await postRef.collection('comments').doc('$commentId').delete();
      await _firestore.runTransaction((tx) async {
        final snap = await tx.get(postRef);
        if (!snap.exists) return;
        final current = (snap.data()?['comments'] is int)
            ? snap.data()!['comments']
            : int.tryParse('${snap.data()?['comments'] ?? 0}') ?? 0;
        final nextVal = current > 0 ? current - 1 : 0;
        tx.update(postRef, {'comments': nextVal});
      });
      _showSnack('تم حذف التعليق');
    } catch (e, st) {
      _logError('deleteComment', e, st);
      _showSnack('تعذر حذف التعليق', backgroundColor: _sosRed);
    }
  }

  bool _isValidStreamUrl(url) {
    final trimmed = '$url'.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null || !uri.hasAbsolutePath) return false;
    final scheme = uri.scheme.toLowerCase();
    return (scheme == 'https' || scheme == 'http') &&
        uri.host.trim().isNotEmpty;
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
          : List.from(_defaultRadioNames);

      final resolvedUrls = [];
      for (var i = 0; i < resolvedFreqs.length; i++) {
        final candidate =
            (savedUrls != null && i < savedUrls.length) ? savedUrls[i].trim() : '';
        if (_isValidStreamUrl(candidate)) {
          resolvedUrls.add(candidate);
        } else if (i < _defaultRadioUrls.length &&
            _isValidStreamUrl(_defaultRadioUrls[i])) {
          resolvedUrls.add(_defaultRadioUrls[i]);
        } else {
          resolvedUrls.add('');
        }
      }

      if (!_isDisposed && mounted) {
        setState(() {
          _radioFrequencies = resolvedFreqs;
          _radioUrls = resolvedUrls;
          _activeRadioIndex =
              (savedIndex != null && savedIndex >= 0 && savedIndex < resolvedFreqs.length)
                  ? savedIndex
                  : 0;
        });
      }
    } catch (e, st) {
      _logError('loadRadioSettings', e, st);
    }
  }

  Future<void> _saveRadioSettings(freqs, urls, activeIdx) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _radioFreqsKey,
        _toStringList(freqs).map((e) => '$e').toList(),
      );
      await prefs.setStringList(
        _radioUrlsKey,
        (urls as List).map((u) => '$u'.trim()).toList(),
      );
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

  Future<void> _playSelectedRadio(index) async {
    if (index < 0 ||
        index >= _radioUrls.length ||
        index >= _radioFrequencies.length ||
        _isDisposed) {
      return;
    }

    final token = ++_playToken;
    final streamUrl = '${_radioUrls[index]}'.trim();
    final stationName = '${_radioFrequencies[index]}'.trim();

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
      _showSnack(
        'رابط البث غير صالح: $stationName',
        backgroundColor: _sosRed,
      );
      return;
    }

    try {
      await _radioPlayer.stop();
      await _radioPlayer.setVolume(1.0);
      await _radioPlayer
          .play(UrlSource(streamUrl))
          .timeout(const Duration(seconds: 12));
      if (_isDisposed || token != _playToken) return;
      if (mounted) setState(() => _isRadioLoading = false);
      _showSnack(
        'جاري تشغيل: $stationName',
        backgroundColor: _accentBlue,
      );
    } catch (e, st) {
      _logError('playSelectedRadio', e, st);
      if (_isDisposed || token != _playToken) return;
      if (mounted) setState(() => _isRadioLoading = false);
      _showSnack(
        'تعذر تشغيل بث "$stationName"',
        backgroundColor: _sosRed,
      );
    }
  }

  Future<void> _fetchCategories() async {
    if (_isDisposed) return;
    try {
      final snapshot = await _firestore
          .collection('categories')
          .orderBy('createdAt')
          .get();
      if (_isDisposed) return;
      final fetchedCats = ['الكل'];
      for (final doc in snapshot.docs) {
        final name = '${doc.data()['name'] ?? ''}'.trim();
        if (name.isNotEmpty && !fetchedCats.contains(name)) {
          fetchedCats.add(name);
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

    final pinCtrl = TextEditingController();
    final currentPinCtrl = TextEditingController();
    var recoveryMode = false;
    var isProcessing = false;

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            backgroundColor: _cardDark,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            title: Text(
              recoveryMode ? 'تغيير رمز الادارة' : 'دخول الادارة',
              style: const TextStyle(
                color: _accentCyan,
                fontWeight: FontWeight.bold,
              ),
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
                      child: const Text(
                        'تغيير رمز الادارة الحالي؟',
                        style: TextStyle(color: _accentCyan, fontSize: 11),
                      ),
                    ),
                  ),
                ] else ...[
                  TextField(
                    controller: currentPinCtrl,
                    obscureText: true,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(
                      hintText: 'ادخل رمز الادارة الحالي للتحقق',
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
                      onPressed: () =>
                          setDialogState(() => recoveryMode = false),
                      child: const Text(
                        'العودة',
                        style: TextStyle(color: Colors.white54, fontSize: 11),
                      ),
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: isProcessing ? null : () => Navigator.pop(ctx),
                child: const Text(
                  'الغاء',
                  style: TextStyle(color: Colors.white54),
                ),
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
                            _showSnack(
                              'تعذر تهيئة الجلسة',
                              backgroundColor: _sosRed,
                            );
                            return;
                          }

                          final entered = pinCtrl.text.trim();
                          if (entered.length < 4) {
                            _showSnack(
                              'ادخل 4 رموز على الاقل',
                              backgroundColor: _sosRed,
                            );
                            return;
                          }

                          final storedAdminHash =
                              await _readSecurePinHash(_secAdminPinHashKey);
                          final storedAccountHash =
                              await _readSecurePinHash(_secAccountPinHashKey);
                          final enteredHash = _hashPinValue(entered);
                          var isValid = false;
                          var message = 'رمز خاطئ';

                          if (recoveryMode) {
                            final currentEntered = currentPinCtrl.text.trim();
                            if (storedAdminHash == null ||
                                currentEntered.isEmpty) {
                              message =
                                  'يجب ادخال رمز الادارة الحالي للتحقق';
                            } else if (_hashPinValue(currentEntered) !=
                                storedAdminHash) {
                              message = 'رمز الادارة الحالي غير صحيح';
                            } else if (storedAccountHash != null &&
                                storedAccountHash == enteredHash) {
                              message = 'اختر رمزا مختلفا عن رمز الحساب';
                            } else {
                              await _writeSecurePinHash(
                                _secAdminPinHashKey,
                                entered,
                              );
                              await _persistAdminSession(enteredHash);
                              isValid = true;
                              message = 'تم تحديث رمز الادارة بنجاح';
                            }
                          } else if (storedAdminHash == null) {
                            if (storedAccountHash != null &&
                                storedAccountHash == enteredHash) {
                              message =
                                  'لا يفضل استخدام نفس رمز الحساب كرمز ادارة لاول مرة';
                            } else {
                              await _writeSecurePinHash(
                                _secAdminPinHashKey,
                                entered,
                              );
                              await _persistAdminSession(enteredHash);
                              isValid = true;
                              message =
                                  'تم تعيين رمز الادارة وتفعيل الصلاحيات';
                            }
                          } else if (enteredHash == storedAdminHash) {
                            await _persistAdminSession(enteredHash);
                            isValid = true;
                            message = 'تم تفعيل صلاحيات الادارة';
                          }

                          if (isValid && !_isDisposed && mounted) {
                            setState(() => _isAdmin = true);
                          }
                          if (ctx.mounted) Navigator.pop(ctx);
                          if (isValid) await _checkDraftStatus();
                          _showSnack(
                            message,
                            backgroundColor: isValid
                                ? Colors.green.shade700
                                : _sosRed,
                          );
                        } finally {
                          if (mounted && ctx.mounted) {
                            setDialogState(() => isProcessing = false);
                          }
                        }
                      },
                child: isProcessing
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Text(
                        recoveryMode ? 'تحديث' : 'دخول',
                        style: const TextStyle(color: Colors.white),
                      ),
              ),
            ],
          ),
        ),
      ),
    ).whenComplete(() {
      _isDialogOpen = false;
      pinCtrl.dispose();
      currentPinCtrl.dispose();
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
          _showSnack(
            'تعذر تشغيل فلاش الكاميرا، استمرار الصوت والاهتزاز',
            backgroundColor: Colors.orange.shade800,
          );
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
    if (_isDisposed) return;
    final ongoing = _activeSosToggleFuture;
    if (ongoing != null) {
      try {
        await ongoing.timeout(_stopSosMaxWait);
      } catch (e, st) {
        _logError('stopSosExplicit.waitOngoing', e, st);
      }
    }
    if (_isDisposed || !_isSosActive) return;
    await _performSosToggle();
  }

  Future<void> _performSosToggle() {
    if (_isDisposed) return Future.value();
    final ongoing = _activeSosToggleFuture;
    if (ongoing != null) return ongoing;

    final completer = Completer<void>();
    _activeSosToggleFuture = completer.future;
    _isTogglingSos = true;

    () async {
      try {
        if (!_isSosActive) {
          final wasRadioActive = _isRadioActive;
          final previousRadioIdx = _activeRadioIndex;
          if (wasRadioActive) await _stopRadioPlayback();
          if (_isDisposed) return;

          var audioStarted = false;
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
            _showSnack(
              'تعذر تشغيل صوت الاستغاثة، لم يتم تفعيل وضع الطوارئ',
              backgroundColor: _sosRed,
            );
            if (wasRadioActive && !_isDisposed) {
              try {
                await _playSelectedRadio(previousRadioIdx);
              } catch (e, st) {
                _logError('restoreRadio', e, st);
              }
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
          if (!_isDisposed && mounted) {
            setState(() => _isSosActive = false);
          }
        }
      } catch (e, st) {
        _logError('performSosToggle.unhandled', e, st);
      } finally {
        _isTogglingSos = false;
        if (identical(_activeSosToggleFuture, completer.future)) {
          _activeSosToggleFuture = null;
        }
        if (!completer.isCompleted) completer.complete();
      }
    }();

    return completer.future;
  }

  Future<void> _toggleSos() async {
    if (_isSosActive) {
      await _performSosToggle();
      return;
    }

    if (_isDialogOpen || _isDisposed || !mounted) return;
    _isDialogOpen = true;
    var confirmed;
    try {
      confirmed = await showDialog(
        context: context,
        builder: (ctx) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            backgroundColor: _cardDark,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(16),
            ),
            title: const Text(
              'تاكيد نداء الاستغاثة',
              style: TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.bold,
              ),
            ),
            content: const Text(
              'هل تريد تشغيل وضع الطوارئ والصوت والفلاش الان؟',
              style: TextStyle(color: Colors.white70),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text(
                  'الغاء',
                  style: TextStyle(color: Colors.grey),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _sosRed,
                  foregroundColor: Colors.white,
                ),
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
    final channelCount = _radioFrequencies.length;
    final nameControllers = List.generate(
      channelCount,
      (i) => TextEditingController(
        text: i < _radioFrequencies.length ? '${_radioFrequencies[i]}' : '',
      ),
    );
    final urlControllers = List.generate(
      channelCount,
      (i) => TextEditingController(
        text: i < _radioUrls.length ? '${_radioUrls[i]}' : '',
      ),
    );
    var tempSelected = _activeRadioIndex.clamp(0, channelCount - 1);
    var tempActive = _isRadioActive;

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return Directionality(
              textDirection: TextDirection.rtl,
              child: SafeArea(
                child: SingleChildScrollView(
                  padding: EdgeInsets.fromLTRB(
                    18,
                    18,
                    18,
                    MediaQuery.of(context).viewInsets.bottom + 20,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        children: [
                          Row(
                            children: [
                              const Icon(
                                Icons.radio,
                                color: _accentBlue,
                                size: 25,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'اذاعات السعودية وتونس ($channelCount قنوات)',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 16,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ],
                          ),
                          Switch(
                            value: tempActive,
                            activeColor: _accentBlue,
                            onChanged: (val) =>
                                setModalState(() => tempActive = val),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      const Text(
                        'اختيار سريع لاذاعة في القناة المحددة:',
                        style: TextStyle(color: Colors.white70, fontSize: 12),
                      ),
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
                              '${preset.name}',
                              style: const TextStyle(
                                color: Colors.white,
                                fontSize: 11,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            onPressed: () {
                              setModalState(() {
                                nameControllers[tempSelected].text =
                                    '${preset.name}';
                                urlControllers[tempSelected].text =
                                    '${preset.url}';
                                tempActive = true;
                              });
                            },
                          );
                        }).toList(),
                      ),
                      const SizedBox(height: 14),
                      ...List.generate(channelCount, (index) {
                        final isChosen = tempSelected == index;
                        return Container(
                          key: ValueKey('radio_channel_box_$index'),
                          margin: const EdgeInsets.only(bottom: 10),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 10,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: _bgDark,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                              color: isChosen ? _accentBlue : Colors.white12,
                              width: isChosen ? 1.6 : 1,
                            ),
                          ),
                          child: Column(
                            children: [
                              Row(
                                children: [
                                  Radio(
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
                                    style: TextStyle(
                                      color: isChosen
                                          ? _accentBlue
                                          : Colors.white70,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 13,
                                    ),
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: TextField(
                                      key: ValueKey('radio_name_$index'),
                                      controller: nameControllers[index],
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontSize: 14,
                                        fontWeight: FontWeight.bold,
                                      ),
                                      decoration: const InputDecoration(
                                        isDense: true,
                                        hintText: 'اسم الاذاعة او الموجة...',
                                        hintStyle: TextStyle(
                                          color: Colors.white38,
                                        ),
                                        border: InputBorder.none,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                              Padding(
                                padding: const EdgeInsets.only(
                                  right: 12,
                                  left: 6,
                                ),
                                child: TextField(
                                  key: ValueKey('radio_url_$index'),
                                  controller: urlControllers[index],
                                  style: const TextStyle(
                                    color: _accentCyan,
                                    fontSize: 12,
                                  ),
                                  decoration: const InputDecoration(
                                    isDense: true,
                                    hintText:
                                        'رابط البث المباشر (https://...)',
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
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          icon: const Icon(Icons.play_arrow),
                          label: Text(
                            tempActive
                                ? 'حفظ وتشغيل الاذاعة المختارة'
                                : 'حفظ الاختيار وايقاف البث',
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                          onPressed: () async {
                            final updatedNames = List.generate(channelCount, (i) {
                              final txt = nameControllers[i].text.trim();
                              if (txt.isNotEmpty) return txt;
                              if (i < _radioFrequencies.length &&
                                  '${_radioFrequencies[i]}'.trim().isNotEmpty) {
                                return '${_radioFrequencies[i]}'.trim();
                              }
                              return 'قناة ${i + 1}';
                            });

                            final updatedUrls = [];
                            for (var i = 0; i < channelCount; i++) {
                              final txt = urlControllers[i].text.trim();
                              if (txt.isEmpty) {
                                updatedUrls.add('');
                              } else if (_isValidStreamUrl(txt)) {
                                updatedUrls.add(txt);
                              } else {
                                _showSnack(
                                  'الرابط في القناة ${i + 1} غير صالح (يجب ان يبدا بـ http او https)',
                                  backgroundColor: _sosRed,
                                );
                                return;
                              }
                            }

                            if (!_isDisposed && mounted) {
                              setState(() {
                                _radioFrequencies = updatedNames;
                                _radioUrls = updatedUrls;
                                _activeRadioIndex = tempSelected;
                              });
                            }
                            await _saveRadioSettings(
                              updatedNames,
                              updatedUrls,
                              tempSelected,
                            );
                            if (ctx.mounted) Navigator.pop(ctx);
                            if (tempActive) {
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

  String _formatCommentDisplay(rawItem) {
    if (rawItem is String) return rawItem.trim();
    if (rawItem is Map) {
      final text = '${rawItem['text'] ?? rawItem['comment'] ?? ''}'.trim();
      final author = '${rawItem['userName'] ?? rawItem['userId'] ?? ''}'.trim();
      final timeStr = '${rawItem['createdAtIso'] ?? ''}'.trim();
      final parts = [];
      if (author.isNotEmpty) parts.add(author);
      if (timeStr.isNotEmpty) parts.add(timeStr);
      final meta = parts.isNotEmpty ? ' (${parts.join(' - ')})' : '';
      return '$text$meta'.trim();
    }
    return '$rawItem'.trim();
  }

  void _showComments(post) {
    final postId = '${post['id'] ?? ''}'.trim();
    if (postId.isEmpty) {
      _showSnack(
        'تعذر فتح التعليقات لهذا المنشور',
        backgroundColor: _sosRed,
      );
      return;
    }

    final commentController = TextEditingController();

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        final bottomInset = MediaQuery.of(context).viewInsets.bottom;
        final bottomPad = MediaQuery.of(context).viewPadding.bottom;
        return Directionality(
          textDirection: TextDirection.rtl,
          child: SafeArea(
            top: false,
            child: Padding(
              padding: EdgeInsets.only(
                bottom: bottomInset > 0 ? bottomInset : bottomPad + 8,
              ),
              child: SizedBox(
                height: MediaQuery.of(context).size.height * 0.56,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 14, 16, 8),
                  child: Column(
                    children: [
                      const Text(
                        'التعليقات',
                        style: TextStyle(
                          color: Colors.white,
                          fontSize: 17,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const Divider(color: Colors.white12),
                      Expanded(
                        child: StreamBuilder(
                          stream: _firestore
                              .collection('announcements')
                              .doc(postId)
                              .collection('comments')
                              .orderBy('createdAt', descending: false)
                              .limit(100)
                              .snapshots(),
                          builder: (context, subSnap) {
                            final items = [];
                            if (subSnap.hasData) {
                              for (final d in subSnap.data!.docs) {
                                final rawMap = d.data();
                                final formatted = _formatCommentDisplay(rawMap);
                                if (formatted.isNotEmpty) {
                                  items.add({
                                    'id': d.id,
                                    'text': formatted,
                                    'data': rawMap,
                                  });
                                }
                              }
                              if (items.isNotEmpty) {
                                return ListView.builder(
                                  itemCount: items.length,
                                  itemBuilder: (context, index) {
                                    final entry = items[index];
                                    final cId = '${entry['id']}';
                                    final cData = entry['data'];
                                    final cAuth = '${cData['authUid'] ?? ''}'.trim();
                                    final canDel = _isAdmin ||
                                        (cAuth.isNotEmpty &&
                                            _authUid.trim().isNotEmpty &&
                                            cAuth == _authUid.trim());

                                    return ListTile(
                                      leading: const Icon(
                                        Icons.person,
                                        color: _accentCyan,
                                      ),
                                      title: Text(
                                        '${entry['text']}',
                                        style: const TextStyle(
                                          color: Colors.white,
                                        ),
                                      ),
                                      trailing: canDel
                                          ? IconButton(
                                              icon: const Icon(
                                                Icons.delete_outline,
                                                color: Colors.redAccent,
                                                size: 20,
                                              ),
                                              onPressed: () => _deleteComment(
                                                postId,
                                                cId,
                                                cData,
                                              ),
                                            )
                                          : null,
                                    );
                                  },
                                );
                              }
                            }

                            if (subSnap.connectionState ==
                                ConnectionState.waiting) {
                              return const Center(
                                child: CircularProgressIndicator(
                                  color: _accentCyan,
                                ),
                              );
                            }

                            return const Center(
                              child: Text(
                                'لا توجد تعليقات بعد',
                                style: TextStyle(color: Colors.white54),
                              ),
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
                                hintStyle: const TextStyle(
                                  color: Colors.white38,
                                ),
                                contentPadding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 10,
                                ),
                                border: OutlineInputBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                                filled: true,
                                fillColor: _bgDark,
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          IconButton(
                            icon: const Icon(Icons.send, color: _accentCyan),
                            onPressed: () async {
                              final text = commentController.text.trim();
                              if (text.isEmpty) return;
                              final now = DateTime.now();
                              if (_lastCommentSentAt != null &&
                                  now.difference(_lastCommentSentAt!) <
                                      _commentRateLimit) {
                                _showSnack(
                                  'انتظر بضع ثوان قبل ارسال تعليق اخر',
                                  backgroundColor: Colors.orange.shade800,
                                );
                                return;
                              }
                              _lastCommentSentAt = now;

                              final messageId = '${now.microsecondsSinceEpoch}';
                              final postRef = _firestore
                                  .collection('announcements')
                                  .doc(postId);
                              await postRef
                                  .collection('comments')
                                  .doc(messageId)
                                  .set({
                                'messageId': messageId,
                                'text': text,
                                'userId': _userId,
                                'authUid': _authUid,
                                'userName': _userName,
                                'createdAtIso': now.toUtc().toIso8601String(),
                                'createdAt': FieldValue.serverTimestamp(),
                              });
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
            ),
          ),
        );
      },
    ).whenComplete(() => commentController.dispose());
  }

  Widget _buildCircleIcon(
    IconData icon,
    Color color,
    VoidCallback onPressed, {
    required label,
  }) {
    return GestureDetector(
      onTap: onPressed,
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          color: _cardDark,
          shape: BoxShape.circle,
          border: Border.all(color: color.withValues(alpha: 0.65)),
          boxShadow: [
            BoxShadow(
              color: color.withValues(alpha: 0.2),
              blurRadius: 8,
            ),
          ],
        ),
        child: Icon(icon, color: color, size: 20),
      ),
    );
  }

  Widget _buildRadarMediaLayer(post, {required cacheWidth}) {
    final rawB64 = post['image'];
    final decodedBytes = _decodeBase64Image(rawB64);
    if (decodedBytes != null && decodedBytes.isNotEmpty) {
      return Image.memory(
        decodedBytes,
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        cacheWidth: cacheWidth > 0 ? cacheWidth : null,
      );
    }
    final imageUrl = '${post['image_url'] ?? ''}'.trim();
    if (_isValidStreamUrl(imageUrl)) {
      return Image.network(
        imageUrl,
        fit: BoxFit.cover,
        width: double.infinity,
        height: double.infinity,
        cacheWidth: cacheWidth > 0 ? cacheWidth : null,
        errorBuilder: (_, __, ___) => Container(color: _cardDark),
      );
    }
    return Container(
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment.center,
          radius: 1.1,
          colors: [Color(0xFF0E383A), _cardDark, _bgDark],
        ),
      ),
    );
  }

  Widget _buildRadarSideAction({
    required IconData icon,
    required label,
    required VoidCallback onTap,
    required Color glowColor,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 46,
            height: 46,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: _cardDark.withValues(alpha: 0.92),
              border: Border.all(
                color: glowColor.withValues(alpha: 0.7),
                width: 1.4,
              ),
              boxShadow: [
                BoxShadow(
                  color: glowColor.withValues(alpha: 0.26),
                  blurRadius: 12,
                ),
              ],
            ),
            child: Icon(icon, color: glowColor, size: 21),
          ),
          const SizedBox(height: 4),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
            decoration: BoxDecoration(
              color: _bgDark.withValues(alpha: 0.9),
              borderRadius: BorderRadius.circular(8),
              border: Border.all(color: Colors.white12),
            ),
            child: Text(
              '$label',
              style: const TextStyle(
                color: Colors.white,
                fontSize: 10,
                fontWeight: FontWeight.bold,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildRadarTikTokPost(post, {Key? key, required cacheWidth}) {
    final postId = '${post['id'] ?? ''}'.trim();
    final isLiked = postId.isNotEmpty && _likedPostIds.contains(postId);
    final title = '${post['title'] ?? ''}'.trim();
    final content = '${post['content'] ?? ''}'.trim();
    final tag = '${post['tag'] ?? ''}'.trim();
    final likes = (post['likes'] is int)
        ? post['likes']
        : int.tryParse('${post['likes'] ?? 0}') ?? 0;
    final commentsCount = (post['comments'] is int)
        ? post['comments']
        : int.tryParse('${post['comments'] ?? 0}') ?? 0;

    final authorUid =
        '${post['authorUid'] ?? post['author_uid'] ?? ''}'.trim();
    final canDelete = _isAdmin ||
        (authorUid.isNotEmpty &&
            _authUid.trim().isNotEmpty &&
            authorUid == _authUid.trim());

    return Container(
      key: key,
      color: _bgDark,
      child: Stack(
        fit: StackFit.expand,
        children: [
          _buildRadarMediaLayer(post, cacheWidth: cacheWidth),
          AnimatedBuilder(
            animation: _hudSweepController,
            builder: (_, __) => IgnorePointer(
              child: CustomPaint(
                painter: _RadarFeedHudPainter(
                  _hudSweepController.value * 2 * pi,
                ),
              ),
            ),
          ),
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Colors.black.withValues(alpha: 0.58),
                  Colors.transparent,
                  Colors.black.withValues(alpha: 0.82),
                  Colors.black.withValues(alpha: 0.97),
                ],
                stops: const [0.0, 0.34, 0.70, 1.0],
              ),
            ),
          ),
          Positioned(
            left: 14,
            bottom: 22,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildRadarSideAction(
                  icon: isLiked
                      ? Icons.thumb_up_rounded
                      : Icons.thumb_up_alt_outlined,
                  glowColor: isLiked ? Colors.lightGreenAccent : _accentCyan,
                  label: '$likes',
                  onTap: () => _toggleLike(post),
                ),
                const SizedBox(height: 12),
                _buildRadarSideAction(
                  icon: Icons.comment_rounded,
                  glowColor: Colors.white,
                  label: '$commentsCount',
                  onTap: () => _showComments(post),
                ),
                const SizedBox(height: 12),
                _buildRadarSideAction(
                  icon: Icons.share_rounded,
                  glowColor: _accentBlue,
                  label: 'مشاركة',
                  onTap: () => _sharePost(post),
                ),
                if (canDelete) ...[
                  const SizedBox(height: 12),
                  _buildRadarSideAction(
                    icon: Icons.delete_outline,
                    glowColor: Colors.redAccent,
                    label: 'حذف',
                    onTap: () => _deletePost(post),
                  ),
                ],
              ],
            ),
          ),
          Positioned(
            right: 14,
            left: 78,
            bottom: 20,
            child: Container(
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: _cardDark.withValues(alpha: 0.9),
                borderRadius: BorderRadius.circular(18),
                border: Border.all(color: _accentCyan.withValues(alpha: 0.35)),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: 0.5),
                    blurRadius: 16,
                  ),
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Container(
                        width: 8,
                        height: 8,
                        decoration: const BoxDecoration(
                          shape: BoxShape.circle,
                          color: _accentCyan,
                        ),
                      ),
                      const SizedBox(width: 6),
                      if (tag.isNotEmpty)
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 3,
                          ),
                          decoration: BoxDecoration(
                            color: _accentBlue.withValues(alpha: 0.25),
                            borderRadius: BorderRadius.circular(8),
                            border: Border.all(
                              color: _accentCyan.withValues(alpha: 0.55),
                            ),
                          ),
                          child: Text(
                            '#$tag',
                            style: const TextStyle(
                              color: _accentCyan,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                    ],
                  ),
                  if (title.isNotEmpty) ...[
                    const SizedBox(height: 8),
                    Text(
                      title,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 16,
                        fontWeight: FontWeight.bold,
                        height: 1.32,
                      ),
                    ),
                  ],
                  if (content.isNotEmpty) ...[
                    const SizedBox(height: 6),
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 100),
                      child: SingleChildScrollView(
                        child: Text(
                          content,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 13,
                            height: 1.45,
                          ),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _toggleLike(post) async {
    final postId = '${post['id'] ?? ''}'.trim();
    if (postId.isEmpty) return;

    if (_likedPostIds.contains(postId)) {
      _showSnack(
        'لقد سجلت اعجابك بهذا المنشور مسبقا',
        backgroundColor: _cardDark,
      );
      return;
    }

    try {
      final updated = List.from(_likedPostIds)..add(postId);
      if (!_isDisposed && mounted) {
        setState(() => _likedPostIds = updated);
      }
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(
        _likedPostsKey,
        updated.map((e) => '$e').toList(),
      );
      await _firestore.collection('announcements').doc(postId).update({
        'likes': FieldValue.increment(1),
      });
    } catch (e, st) {
      _logError('toggleLike', e, st);
    }
  }

  void _sharePost(post) {
    final title = '${post['title'] ?? ''}'.trim();
    final content = '${post['content'] ?? ''}'.trim();
    final text = [title, content].where((s) => s.isNotEmpty).join('\n');
    if (text.isNotEmpty) {
      Share.share(text);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_checkingAccountGate || _checkingOnboarding) {
      return Directionality(
        textDirection: TextDirection.rtl,
        child: const Scaffold(
          backgroundColor: _bgDark,
          body: Center(
            child: CircularProgressIndicator(color: _accentCyan),
          ),
        ),
      );
    }

    if (_requiresAccountCreation) {
      return _AccountCreationGateScreen(
        initialAvatar: _avatarBytes,
        initialName: _userName,
        initialPin: _sessionSecretPinDisplay,
        pickAvatar: _pickAvatarBytes,
        onSubmit: _completeMandatoryAccountCreation,
      );
    }

    if (_showHelpGuide) {
      return HelpScreen(
        onFinished: () async {
          if (!_isDisposed && mounted) {
            setState(() => _showHelpGuide = false);
          }
          await _requestStartupPermissions();
        },
      );
    }

    final activeStation = _currentStationName();
    final targetCacheWidth =
        (MediaQuery.of(context).size.width *
                MediaQuery.of(context).devicePixelRatio)
            .round();
    final activePageController = _controllerForCategory(_selectedCategory);

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _surfaceDark,
          elevation: 0,
          leading: PopupMenuButton(
            icon: const Icon(Icons.menu, color: Colors.white),
            onSelected: (value) =>
                setState(() => _selectedCategory = '$value'),
            itemBuilder: (context) => _dynamicCategories
                .map((cat) => PopupMenuItem(value: cat, child: Text('$cat')))
                .toList(),
          ),
          title: GestureDetector(
            onLongPress: _showAdminLoginDialog,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                _buildCircleIcon(
                  Icons.warning,
                  _isSosActive ? Colors.greenAccent : Colors.redAccent,
                  _toggleSos,
                  label: 'SOS',
                ),
                const SizedBox(width: 8),
                _buildCircleIcon(
                  Icons.radar,
                  _accentCyan,
                  () {
                    Navigator.push(
                      context,
                      MaterialPageRoute(
                        builder: (context) => const RadarScreen(),
                      ),
                    );
                  },
                  label: 'الرادار',
                ),
                const SizedBox(width: 8),
                _buildCircleIcon(
                  Icons.radio,
                  _isRadioActive ? _accentCyan : _accentBlue,
                  _openRadioModal,
                  label: 'الراديو',
                ),
              ],
            ),
          ),
          actions: [
            IconButton(
              icon: _avatarBytes != null
                  ? CircleAvatar(
                      radius: 15,
                      backgroundImage: MemoryImage(_avatarBytes!),
                    )
                  : const Icon(
                      Icons.account_circle,
                      color: _accentCyan,
                      size: 28,
                    ),
              onPressed: _openFullScreenAccount,
            ),
            if (_isAdmin) ...[
              IconButton(
                icon: Icon(
                  Icons.drafts,
                  color: _hasSavedDraft ? Colors.amberAccent : Colors.white70,
                  size: 24,
                ),
                onPressed: _openPostStudio,
              ),
              IconButton(
                icon: const Icon(
                  Icons.add_circle,
                  color: _accentCyan,
                  size: 28,
                ),
                onPressed: _openPostStudio,
              ),
            ],
          ],
        ),
        bottomNavigationBar: BottomNavigationBar(
          currentIndex: _currentIndex,
          onTap: (index) {
            setState(() => _currentIndex = index);
            if (index == 1) {
              _openFriendsInboxModal();
            } else if (index == 2) {
              _openDevicesStatusSheet();
            }
          },
          backgroundColor: _surfaceDark,
          selectedItemColor: _accentBlue,
          unselectedItemColor: Colors.grey,
          type: BottomNavigationBarType.fixed,
          items: [
            const BottomNavigationBarItem(
              icon: Icon(Icons.campaign),
              label: 'المنشورات',
            ),
            BottomNavigationBarItem(
              icon: Stack(
                clipBehavior: Clip.none,
                children: [
                  Icon(
                    Icons.chat,
                    color: (_unreadMessagesCount > 0 || _friendsList.isNotEmpty)
                        ? _accentCyan
                        : null,
                  ),
                  if (_unreadMessagesCount > 0)
                    Positioned(
                      top: -5,
                      left: -7,
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 5,
                          vertical: 1,
                        ),
                        decoration: BoxDecoration(
                          color: _sosRed,
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          _unreadMessagesCount > 99
                              ? '99+'
                              : '$_unreadMessagesCount',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 9.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              label: _unreadMessagesCount > 0
                  ? 'الدردشة ($_unreadMessagesCount)'
                  : 'الدردشة',
            ),
            BottomNavigationBarItem(
              icon: Icon(
                Icons.devices,
                color: _missingCriticalPermission ? Colors.amberAccent : null,
              ),
              label: 'الاجهزة',
            ),
          ],
        ),
        body: Stack(
          children: [
            StreamBuilder(
              stream: _firestore
                  .collection('announcements')
                  .orderBy('created_at', descending: true)
                  .limit(_postsPageLimit)
                  .snapshots(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(
                    child: CircularProgressIndicator(color: _accentCyan),
                  );
                }
                final docs = snapshot.data?.docs ?? const [];
                final posts = [];
                for (final doc in docs) {
                  final map = {};
                  doc.data().forEach((k, v) => map['$k'] = v);
                  map['id'] = doc.id;
                  posts.add(map);
                }
                final filteredPosts = posts.where((post) {
                  if (_selectedCategory == 'الكل') return true;
                  return '${post['tag'] ?? 'الكل'}' == _selectedCategory;
                }).toList();

                if (filteredPosts.isEmpty) {
                  return const Center(
                    child: Text(
                      'لا توجد منشورات',
                      style: TextStyle(color: Colors.white70),
                    ),
                  );
                }

                return PageView.builder(
                  key: ValueKey('posts_pageview_$_selectedCategory'),
                  controller: activePageController,
                  scrollDirection: Axis.vertical,
                  itemCount: filteredPosts.length,
                  itemBuilder: (context, index) {
                    return _buildRadarTikTokPost(
                      filteredPosts[index],
                      key: ValueKey('post_${filteredPosts[index]['id']}'),
                      cacheWidth: targetCacheWidth,
                    );
                  },
                );
              },
            ),
            Positioned(
              top: 12,
              right: 14,
              child: GestureDetector(
                onTap: _openFullScreenAccount,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: _cardDark.withValues(alpha: 0.94),
                    borderRadius: BorderRadius.circular(18),
                    border: Border.all(
                      color: _isAdmin
                          ? _accentBlue
                          : _accentCyan.withValues(alpha: 0.45),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.35),
                        blurRadius: 8,
                      ),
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
                          : const Icon(
                              Icons.person,
                              color: _accentCyan,
                              size: 15,
                            ),
                      if (_userName.isNotEmpty) ...[
                        const SizedBox(width: 6),
                        Text(
                          _userName,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 11,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ],
                      if (_isAdmin) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: _accentBlue.withValues(alpha: 0.25),
                            borderRadius: BorderRadius.circular(6),
                          ),
                          child: const Text(
                            'ادارة',
                            style: TextStyle(
                              color: _accentCyan,
                              fontSize: 9.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
            if (_isRadioActive)
              Positioned(
                top: 12,
                left: 14,
                right: 130,
                child: GestureDetector(
                  onTap: _openRadioModal,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 7,
                    ),
                    decoration: BoxDecoration(
                      color: _cardDark.withValues(alpha: 0.95),
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(color: _accentBlue),
                    ),
                    child: Row(
                      children: [
                        if (_isRadioLoading)
                          const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: _accentCyan,
                            ),
                          )
                        else
                          const Icon(
                            Icons.radio,
                            color: _accentCyan,
                            size: 18,
                          ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'الاذاعة: $activeStation',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        GestureDetector(
                          onTap: _stopRadioPlayback,
                          child: const Icon(
                            Icons.stop_circle_outlined,
                            color: Colors.redAccent,
                            size: 18,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            Positioned(
              top: 52,
              right: 12,
              left: 12,
              child: SizedBox(
                height: 34,
                child: ListView.separated(
                  scrollDirection: Axis.horizontal,
                  itemCount: _dynamicCategories.length,
                  separatorBuilder: (_, __) => const SizedBox(width: 8),
                  itemBuilder: (context, index) {
                    final cat = '${_dynamicCategories[index]}';
                    final selected = cat == _selectedCategory;
                    return GestureDetector(
                      onTap: () => setState(() => _selectedCategory = cat),
                      child: Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 6,
                        ),
                        decoration: BoxDecoration(
                          color: selected
                              ? _accentBlue.withValues(alpha: 0.92)
                              : _cardDark.withValues(alpha: 0.9),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(
                            color: selected ? _accentCyan : Colors.white12,
                          ),
                          boxShadow: selected
                              ? [
                                  BoxShadow(
                                    color: _accentBlue.withValues(alpha: 0.35),
                                    blurRadius: 8,
                                  ),
                                ]
                              : null,
                        ),
                        child: Center(
                          child: Text(
                            cat,
                            style: TextStyle(
                              color: selected ? Colors.white : Colors.white70,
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
            if (_unreadMessagesCount > 0 && _latestIncomingSenderName != null)
              Positioned(
                top: _isSosActive ? 142 : 94,
                right: 14,
                left: 14,
                child: GestureDetector(
                  onTap: _openFriendsInboxModal,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: _cardDark.withValues(alpha: 0.96),
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: _accentCyan),
                      boxShadow: [
                        BoxShadow(
                          color: _accentCyan.withValues(alpha: 0.2),
                          blurRadius: 10,
                        ),
                      ],
                    ),
                    child: Row(
                      children: [
                        const Icon(
                          Icons.mark_chat_unread_rounded,
                          color: _accentCyan,
                          size: 19,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'رسالة جديدة من $_latestIncomingSenderName${_latestIncomingPreview != null && _latestIncomingPreview!.isNotEmpty ? ": $_latestIncomingPreview" : ""}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 7,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: _sosRed,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            '$_unreadMessagesCount',
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (_missingCriticalPermission)
              Positioned(
                bottom: 18,
                right: 14,
                left: 78,
                child: GestureDetector(
                  onTap: openAppSettings,
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 12,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: Colors.orange.shade900.withValues(alpha: 0.94),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.amberAccent),
                    ),
                    child: const Row(
                      children: [
                        Icon(
                          Icons.settings,
                          color: Colors.amberAccent,
                          size: 18,
                        ),
                        SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            'بعض اذونات الموقع او البلوتوث مقيدة - اضغط لفتح الاعدادات',
                            style: TextStyle(
                              color: Colors.white,
                              fontSize: 11.5,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            if (_isSosActive)
              Positioned(
                top: 94,
                right: 14,
                left: 14,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 9,
                  ),
                  decoration: BoxDecoration(
                    color: _sosRed.withValues(alpha: 0.95),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: Colors.white38),
                  ),
                  child: Row(
                    children: [
                      const Icon(
                        Icons.warning_amber_rounded,
                        color: Colors.white,
                        size: 20,
                      ),
                      const SizedBox(width: 8),
                      const Expanded(
                        child: Text(
                          'وضع الطوارئ SOS نشط (صوت + اهتزاز + فلاش)',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 12,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ),
                      TextButton(
                        onPressed: _toggleSos,
                        child: const Text(
                          'ايقاف',
                          style: TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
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
}

class _FullScreenConversationWrapper extends StatelessWidget {
  final String ownerUserId;
  final String ownerName;
  final TrustedContact friend;
  final bool allowMessages;
  final bool messagesFromFriendsOnly;
  final List<String> blockedUsers;
  final Future<void> Function() onBlockFriend;

  const _FullScreenConversationWrapper({
    required this.ownerUserId,
    required this.ownerName,
    required this.friend,
    required this.allowMessages,
    required this.messagesFromFriendsOnly,
    required this.blockedUsers,
    required this.onBlockFriend,
  });

  static const _bgDark = Color(0xFF121212);
  static const _surfaceDark = Color(0xFF181818);
  static const _cardDark = Color(0xFF1E1E1E);
  static const _accentCyan = Color(0xFF00E5FF);
  static const _sosRed = Color(0xFFD32F2F);

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _surfaceDark,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_forward_ios, color: Colors.white),
            onPressed: () => Navigator.pop(context),
          ),
          title: Row(
            children: [
              const CircleAvatar(
                radius: 17,
                backgroundColor: _cardDark,
                child: Icon(Icons.person, color: _accentCyan, size: 19),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      friend.displayName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Colors.white,
                        fontSize: 15,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Text(
                      friend.friendId,
                      style: const TextStyle(
                        color: Colors.white54,
                        fontSize: 11,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
          actions: [
            PopupMenuButton<String>(
              icon: const Icon(Icons.more_vert, color: Colors.white),
              color: _cardDark,
              onSelected: (value) async {
                if (value == 'copy_id') {
                  Clipboard.setData(ClipboardData(text: friend.friendId));
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('تم نسخ معرف الصديق')),
                  );
                } else if (value == 'block') {
                  await onBlockFriend();
                  if (context.mounted) Navigator.pop(context);
                }
              },
              itemBuilder: (_) => const [
                PopupMenuItem<String>(
                  value: 'copy_id',
                  child: Text(
                    'نسخ معرف الصديق',
                    style: TextStyle(color: Colors.white),
                  ),
                ),
                PopupMenuItem<String>(
                  value: 'block',
                  child: Text(
                    'حظر هذا المستخدم',
                    style: TextStyle(color: _sosRed),
                  ),
                ),
              ],
            ),
          ],
        ),
        body: FriendsChatScreen(
          ownerUserId: ownerUserId,
          ownerName: ownerName,
          friend: friend,
          allowMessages: allowMessages,
          messagesFromFriendsOnly: messagesFromFriendsOnly,
          blockedUsers: blockedUsers,
        ),
      ),
    );
  }
}

class _AccountCreationGateScreen extends StatefulWidget {
  final Uint8List? initialAvatar;
  final String initialName;
  final String initialPin;
  final Future<Uint8List?> Function() pickAvatar;
  final Future<bool> Function({
    required String name,
    required String pin,
    required Uint8List avatarBytes,
  }) onSubmit;

  const _AccountCreationGateScreen({
    required this.initialAvatar,
    required this.initialName,
    required this.initialPin,
    required this.pickAvatar,
    required this.onSubmit,
  });

  @override
  State<_AccountCreationGateScreen> createState() =>
      _AccountCreationGateScreenState();
}

class _AccountCreationGateScreenState
    extends State<_AccountCreationGateScreen> {
  static const _bgDark = Color(0xFF121212);
  static const _surfaceDark = Color(0xFF181818);
  static const _cardDark = Color(0xFF1E1E1E);
  static const _accentBlue = Color(0xFF1E88E5);
  static const _accentCyan = Color(0xFF00E5FF);
  static const _sosRed = Color(0xFFD32F2F);

  late final TextEditingController _nameCtrl;
  late final TextEditingController _pinCtrl;
  Uint8List? _avatarBytes;
  bool _obscurePin = false;
  bool _submitting = false;
  String? _errorText;

  @override
  void initState() {
    super.initState();
    _nameCtrl = TextEditingController(text: widget.initialName);
    _pinCtrl = TextEditingController(text: widget.initialPin);
    _avatarBytes = widget.initialAvatar;
  }

  @override
  void dispose() {
    _nameCtrl.dispose();
    _pinCtrl.dispose();
    super.dispose();
  }

  Future<void> _handleSelectAvatar() async {
    if (_submitting) return;
    final picked = await widget.pickAvatar();
    if (picked != null && picked.isNotEmpty && mounted) {
      setState(() {
        _avatarBytes = picked;
        _errorText = null;
      });
    }
  }

  Future<void> _handleCreate() async {
    if (_submitting) return;
    final name = _nameCtrl.text.trim();
    final pin = _pinCtrl.text.trim();

    if (_avatarBytes == null || _avatarBytes!.isEmpty) {
      setState(() => _errorText = 'اختيار صورة للحساب مطلوب للمتابعة');
      return;
    }
    if (name.length < 2) {
      setState(() => _errorText = 'اكتب اسماً لا يقل عن حرفين');
      return;
    }
    if (pin.length < 4) {
      setState(() => _errorText = 'الرمز السري يجب أن يكون 4 رموز على الأقل');
      return;
    }

    setState(() {
      _submitting = true;
      _errorText = null;
    });

    final ok = await widget.onSubmit(
      name: name,
      pin: pin,
      avatarBytes: _avatarBytes!,
    );

    if (!mounted) return;
    setState(() => _submitting = false);
    if (!ok) {
      setState(
        () => _errorText = 'تعذر إتمام إنشاء الحساب، تحقق من الاسم والاتصال',
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _surfaceDark,
          elevation: 0,
          centerTitle: true,
          title: const Text(
            'إنشاء حساب جديد',
            style: TextStyle(
              color: Colors.white,
              fontSize: 17,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(20),
            child: Container(
              padding: const EdgeInsets.all(20),
              decoration: BoxDecoration(
                color: _cardDark,
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: _accentCyan.withValues(alpha: 0.3)),
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Text(
                    'أكمل بيانات حسابك للدخول إلى التطبيق',
                    style: TextStyle(
                      color: Colors.white70,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 18),
                  GestureDetector(
                    onTap: _handleSelectAvatar,
                    child: Stack(
                      alignment: Alignment.bottomLeft,
                      children: [
                        CircleAvatar(
                          radius: 48,
                          backgroundColor: _bgDark,
                          backgroundImage: _avatarBytes != null
                              ? MemoryImage(_avatarBytes!)
                              : null,
                          child: _avatarBytes == null
                              ? const Icon(
                                  Icons.person_add_alt_1,
                                  color: _accentCyan,
                                  size: 40,
                                )
                              : null,
                        ),
                        Container(
                          padding: const EdgeInsets.all(8),
                          decoration: const BoxDecoration(
                            color: _accentBlue,
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(
                            Icons.camera_alt,
                            color: Colors.white,
                            size: 16,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed: _handleSelectAvatar,
                    child: Text(
                      _avatarBytes != null ? 'تغيير الصورة' : 'اختر صورة للحساب',
                      style: const TextStyle(
                        color: _accentCyan,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  TextField(
                    controller: _nameCtrl,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(
                      labelText: 'اسم الحساب',
                      labelStyle: TextStyle(color: _accentCyan),
                      enabledBorder: UnderlineInputBorder(
                        borderSide: BorderSide(color: Colors.white24),
                      ),
                      focusedBorder: UnderlineInputBorder(
                        borderSide: BorderSide(color: _accentCyan),
                      ),
                    ),
                  ),
                  const SizedBox(height: 14),
                  TextField(
                    controller: _pinCtrl,
                    obscureText: _obscurePin,
                    style: const TextStyle(color: Colors.white),
                    decoration: InputDecoration(
                      labelText: 'الرمز السري (4 رموز على الأقل)',
                      labelStyle: const TextStyle(color: _accentCyan),
                      enabledBorder: const UnderlineInputBorder(
                        borderSide: BorderSide(color: Colors.white24),
                      ),
                      focusedBorder: const UnderlineInputBorder(
                        borderSide: BorderSide(color: _accentCyan),
                      ),
                      suffixIcon: IconButton(
                        icon: Icon(
                          _obscurePin ? Icons.visibility_off : Icons.visibility,
                          color: _accentCyan,
                        ),
                        onPressed: () =>
                            setState(() => _obscurePin = !_obscurePin),
                      ),
                    ),
                  ),
                  if (_errorText != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      _errorText!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: _sosRed,
                        fontSize: 12.5,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _accentBlue,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: _submitting ? null : _handleCreate,
                      child: _submitting
                          ? const SizedBox(
                              width: 20,
                              height: 20,
                              child: CircularProgressIndicator(
                                strokeWidth: 2,
                                color: Colors.white,
                              ),
                            )
                          : const Text(
                              'إنشاء الحساب والدخول',
                              style: TextStyle(
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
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
    );
  }
}

class _RadarFeedHudPainter extends CustomPainter {
  final angle;
  const _RadarFeedHudPainter(this.angle);

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height * 0.44);
    final maxR = min(size.width, size.height) * 0.44;

    final ringPaint = Paint()
      ..color = const Color(0xFF00E5FF).withValues(alpha: 0.08)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    canvas.drawCircle(center, maxR * 0.45, ringPaint);
    canvas.drawCircle(center, maxR * 0.85, ringPaint);

    final sweepPaint = Paint()
      ..shader = SweepGradient(
        center: Alignment.center,
        endAngle: pi / 3,
        colors: [
          Colors.transparent,
          const Color(0xFF1E88E5).withValues(alpha: 0.11),
        ],
        transform: GradientRotation(angle),
      ).createShader(Rect.fromCircle(center: center, radius: maxR));

    canvas.drawCircle(center, maxR, sweepPaint);
  }

  @override
  bool shouldRepaint(covariant _RadarFeedHudPainter oldDelegate) =>
      oldDelegate.angle != angle;
}
