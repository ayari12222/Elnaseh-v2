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
import 'package:image_picker/image_picker.dart';

import 'friend_sync_service.dart';
import 'radar_screen.dart';
import 'social_accounts_screen.dart';
import '../post_studio_screen.dart';
import '../services/guest_identity_service.dart';

class HomeScreenV9 extends StatefulWidget {
  const HomeScreenV9({super.key});

  @override
  State createState() => _HomeScreenV9State();
}

class _HomeScreenV9State extends State {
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

  static const Color _bgDark = Color(0xFF0C0F14);
  static const Color _surfaceDark = Color(0xFF151A22);
  static const Color _cardDark = Color(0xFF1D2430);
  static const Color _accentBlue = Color(0xFF1E88E5);
  static const Color _accentCyan = Color(0xFF00E5FF);
  static const Color _sosRed = Color(0xFFD32F2F);

  static final List _radioPresets = [
    {'name': 'إذاعة القرآن الكريم - السعودية', 'url': 'https://stream.radiojar.com/8s5u5t6tvzuvv'},
    {'name': 'إذاعة الرياض', 'url': 'https://stream.radiojar.com/2x5z8n9tvzuvv'},
    {'name': 'إذاعة نداء الإسلام', 'url': 'https://stream.radiojar.com/4g6w9p7tvzuvv'},
    {'name': 'موزاييك FM - تونس', 'url': 'https://radio.mosaiquefm.net/mosalive'},
    {'name': 'الإذاعة الوطنية - تونس', 'url': 'https://rtstream.radionationale.tn/live'},
    {'name': 'إذاعة الشباب - تونس', 'url': 'https://rtstream.radiojeunes.tn/live'},
  ];

  int _currentIndex = 0;
  int _activeRadioIndex = 0;
  String _selectedCategory = 'الكل';
  String _userName = '';
  String _userId = '';
  String _secretPin = '';
  Uint8List? _avatarBytes;

  String _radarVisibilityMode = 'all';
  List _friendsList = [];
  List _radarOpenFriends = [];
  bool _allowMessages = true;
  bool _messagesFriendsOnly = false;
  List _blockedUsers = [];

  final PageController _pageController = PageController();
  final ImagePicker _picker = ImagePicker();

  bool _isSosActive = false;
  bool _isFlashOn = false;
  bool _isTogglingSos = false;
  bool _isRadioActive = false;
  bool _isRadioLoading = false;
  bool _hasSavedDraft = false;
  bool _isAdmin = false;

  List _radioFrequencies = [
    'إذاعة القرآن الكريم - السعودية',
    'إذاعة الرياض',
    'موزاييك FM - تونس',
  ];

  List _radioUrls = [
    'https://stream.radiojar.com/8s5u5t6tvzuvv',
    'https://stream.radiojar.com/2x5z8n9tvzuvv',
    'https://radio.mosaiquefm.net/mosalive',
  ];

  List _dynamicCategories = ['الكل'];

  Timer? _flashTimer;
  Timer? _vibrationTimer;

  final AudioPlayer _audioPlayer = AudioPlayer();
  final AudioPlayer _radioPlayer = AudioPlayer();
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  @override
  void initState() {
    super.initState();
    _loadAccountSettings();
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

  Future<void> _syncHomeWithFriendService({
    required String accountId,
    required String accountName,
    required String visibilityMode,
    required List friends,
    required List openRadarFriends,
    required List blockedUsers,
  }) async {
    try {
      final syncSvc = FriendSyncService();
      final cleanId =
          accountId.trim().isNotEmpty ? accountId.trim().toUpperCase() : 'NS-6844';
      final cleanName =
          accountName.trim().isNotEmpty ? accountName.trim() : 'احمد 12';

      syncSvc.updateAccountIdentity(
        accountId: cleanId,
        accountName: cleanName,
      );

      final blockedLower = blockedUsers
          .map((e) => e.toString().trim().toLowerCase())
          .where((e) => e.isNotEmpty)
          .toSet();
      final openLower = openRadarFriends
          .map((e) => e.toString().trim().toLowerCase())
          .where((e) => e.isNotEmpty)
          .toSet();

      final items = [];
      for (final rawFriend in friends) {
        final fName = rawFriend.toString().trim();
        if (fName.isEmpty) continue;
        final lower = fName.toLowerCase();
        final isBlocked = blockedLower.contains(lower);
        final isAllowedByEye = !isBlocked && openLower.contains(lower);
        final visibleNow = visibilityMode == 'none'
            ? false
            : (visibilityMode == 'all' ? !isBlocked : isAllowedByEye);

        items.add({
          'id': fName.toUpperCase(),
          'name': fName,
          'radarVisible': visibleNow,
          'friendAllowedMe': !isBlocked,
        });
      }

      await syncSvc.syncFriendsToRadar(
        externalFriends: items.isEmpty ? null : items,
      );
    } catch (_) {}
  }

  String _normalizeForSort(String input) {
    return input
        .trim()
        .toLowerCase()
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ة', 'ه')
        .replaceAll('ؤ', 'و')
        .replaceAll('ئ', 'ي');
  }

  void _sortFriendsAlphabetically(List list) {
    list.sort((a, b) {
      final sa = _normalizeForSort(a.toString());
      final sb = _normalizeForSort(b.toString());
      return sa.compareTo(sb);
    });
  }

  String _normalizeAccountName(String name) {
    return name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  Future _isAccountNameTakenByOther(String displayName, String currentUserId) async {
    final normalized = _normalizeAccountName(displayName);
    if (normalized.isEmpty) return false;
    try {
      final doc = await _firestore
          .collection('elnaseh_usernames')
          .doc(normalized)
          .get()
          .timeout(const Duration(seconds: 6));
      if (!doc.exists) return false;
      final data = doc.data() as Map?;
      final ownerUserId = (data?['userId'] ?? '').toString().trim().toUpperCase();
      final activeId = currentUserId.trim().toUpperCase();
      if (ownerUserId.isNotEmpty && activeId.isNotEmpty && ownerUserId == activeId) {
        return false;
      }
      return true;
    } catch (_) {
      return false;
    }
  }

  Future _claimAccountNameInCloud({
    required String displayName,
    required String userId,
    required String secretPin,
    required String avatarBase64,
  }) async {
    final normalized = _normalizeAccountName(displayName);
    if (normalized.isEmpty) return;
    try {
      await _firestore
          .collection('elnaseh_usernames')
          .doc(normalized)
          .set({
        'userId': userId,
        'displayName': displayName.trim(),
        'normalizedName': normalized,
        'secretPin': secretPin,
        'avatarBase64': avatarBase64,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true)).timeout(const Duration(seconds: 6));
    } catch (_) {}
  }

  Uint8List? _decodeBase64Image(dynamic rawImage) {
    if (rawImage == null) return null;
    final String str = rawImage.toString().trim();
    if (str.isEmpty) return null;
    try {
      final String cleanBase64 = str.contains(',') ? str.split(',').last : str;
      if (cleanBase64.length < 40) return null;
      return base64Decode(cleanBase64);
    } catch (_) {
      return null;
    }
  }

  String _extractPinFromMap(Map data) {
    const keys = [
      'secretPin',
      'secret_pin',
      'pin',
      'userPin',
      'user_pin',
      'accountPin',
      'account_pin',
      'password',
    ];
    for (final k in keys) {
      final val = (data[k] ?? '').toString().trim();
      if (val.isNotEmpty) return val;
    }
    return '';
  }

  String _extractPinFromPrefs(SharedPreferences prefs) {
    const keys = [
      _secretPinKey,
      'elnaseh_secret_pin',
      'secret_pin',
      'secretPin',
      'user_pin',
      'userPin',
      'account_pin',
      'accountPin',
      'pin',
    ];
    for (final k in keys) {
      final val = (prefs.getString(k) ?? '').toString().trim();
      if (val.isNotEmpty) return val;
    }
    for (final key in prefs.getKeys()) {
      final lower = key.toLowerCase();
      if (lower.contains('pin')) {
        final raw = prefs.get(key);
        if (raw != null && raw.toString().trim().isNotEmpty) {
          return raw.toString().trim();
        }
      }
    }
    return '';
  }

  Future _loadAccountSettings() async {
    try {
      final account = await GuestIdentityService.instance.loadOrCreateAudienceAccount();
      final rawIdentity = await GuestIdentityService.instance.readRawIdentity();
      final Map rawMap = rawIdentity is Map ? rawIdentity : const {};
      final prefs = await SharedPreferences.getInstance();

      String resolvedName = (rawMap['displayName'] ?? account.displayName).toString().trim();
      if (resolvedName.isEmpty) {
        resolvedName = (prefs.getString(_userNameKey) ?? prefs.getString('userName') ?? '').trim();
      }
      if (resolvedName.isEmpty) {
        resolvedName = 'أحمد';
      }

      final String resolvedId = (rawMap['userId'] ?? account.userId).toString().trim();

      String resolvedPin = _extractPinFromMap(rawMap);
      if (resolvedPin.isEmpty) {
        resolvedPin = (GuestIdentityService.instance.cachedSecretPin ?? '').trim();
      }
      if (resolvedPin.isEmpty) {
        resolvedPin = _extractPinFromPrefs(prefs);
      }

      final String rawAvatarFromFile = (rawMap['avatarBase64'] ?? '').toString().trim();
      final String rawAvatarFromPrefs = (prefs.getString(_avatarKey) ?? '').toString().trim();
      final Uint8List? resolvedAvatar =
          _decodeBase64Image(rawAvatarFromFile) ?? _decodeBase64Image(rawAvatarFromPrefs);

      final String encodedAvatar = (resolvedAvatar != null && resolvedAvatar.isNotEmpty)
          ? base64Encode(resolvedAvatar)
          : '';

      await GuestIdentityService.instance.saveIdentityDetails(
        displayName: resolvedName,
        avatarBase64: encodedAvatar,
        secretPin: resolvedPin,
      );
      await prefs.setString(_userNameKey, resolvedName);
      await prefs.setString('userName', resolvedName);
      if (resolvedPin.isNotEmpty) {
        await prefs.setString(_secretPinKey, resolvedPin);
      }
      if (encodedAvatar.isNotEmpty) {
        await prefs.setString(_avatarKey, encodedAvatar);
      }

      final savedVis = (prefs.getString('radarVisibilityMode') ?? 'all').trim();
      final savedFriends = prefs.getStringList(_friendsListKey) ?? [];
      final savedOpenRadar = prefs.getStringList(_radarOpenFriendsKey) ?? [];
      final allowMsg = prefs.getBool(_allowMessagesKey) ?? true;
      final friendsOnly = prefs.getBool(_messagesFromFriendsOnlyKey) ?? false;
      final blocked = prefs.getStringList(_blockedUsersKey) ?? [];

      final cleanedFriends = savedFriends
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
      _sortFriendsAlphabetically(cleanedFriends);
      final cleanedOpenRadar = savedOpenRadar
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
      final cleanedBlocked = blocked
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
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

      if (mounted) {
        setState(() {
          _userName = resolvedName;
          _userId = resolvedId;
          _secretPin = resolvedPin;
          if (resolvedAvatar != null) _avatarBytes = resolvedAvatar;
          _radarVisibilityMode = resolvedVisMode;
          _friendsList = cleanedFriends;
          _radarOpenFriends = cleanedOpenRadar;
          _allowMessages = allowMsg;
          _messagesFriendsOnly = friendsOnly;
          _blockedUsers = cleanedBlocked;
        });
      }
    } catch (_) {}
  }

  Future _pickAvatarBytes() async {
    try {
      final XFile? file = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 75,
        maxWidth: 600,
      );
      if (file == null) return null;
      return await file.readAsBytes();
    } catch (_) {
      return null;
    }
  }

  Future _openFullScreenAccount() async {
    await _loadAccountSettings();
    if (!mounted) return;

    final nameCtrl = TextEditingController(text: _userName);
    final friendInputCtrl = TextEditingController();
    final blockInputCtrl = TextEditingController();
    final pinCtrl = TextEditingController(text: _secretPin);

    Uint8List? tempAvatar = _avatarBytes;
    String tempVis = _radarVisibilityMode;
    List tempFriends = List.from(_friendsList);
    _sortFriendsAlphabetically(tempFriends);
    List tempOpenRadar = List.from(_radarOpenFriends);
    bool tempAllowMsg = _allowMessages;
    bool tempFriendsOnly = _messagesFriendsOnly;
    List tempBlocked = List.from(_blockedUsers);
    bool obscurePin = true;

    Navigator.push(
      context,
      MaterialPageRoute(
        fullscreenDialog: true,
        builder: (ctx) => StatefulBuilder(
          builder: (context, setScreenState) {
            void addFriendValue() {
              final val = friendInputCtrl.text.trim();
              if (val.isEmpty) return;
              final exists = tempFriends.any((f) => f.toString().toLowerCase() == val.toLowerCase());
              if (!exists) {
                setScreenState(() {
                  tempFriends.add(val);
                  _sortFriendsAlphabetically(tempFriends);
                  if (tempVis == 'all') tempOpenRadar.add(val);
                  friendInputCtrl.clear();
                });
              }
            }

            void addBlockedValue(String rawVal) {
              final val = rawVal.trim();
              if (val.isEmpty) return;
              final exists = tempBlocked.any((item) => item.toString().toLowerCase() == val.toLowerCase());
              if (!exists) {
                setScreenState(() {
                  tempBlocked.add(val);
                  tempFriends.removeWhere((f) => f.toString().toLowerCase() == val.toLowerCase());
                  _sortFriendsAlphabetically(tempFriends);
                  tempOpenRadar.removeWhere((f) => f.toString().toLowerCase() == val.toLowerCase());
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
                        final cleanName = nameCtrl.text.trim().isNotEmpty
                            ? nameCtrl.text.trim()
                            : _userName;

                        if (cleanName.trim().length < 2) {
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(content: Text('اكتب اسماً لا يقل عن حرفين'), backgroundColor: _sosRed),
                            );
                          }
                          return;
                        }

                        final bool nameTaken = await _isAccountNameTakenByOther(cleanName, _userId);
                        if (nameTaken) {
                          if (mounted) {
                            ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                content: Text('هذا الاسم محجوز لحساب آخر، اختر اسماً آخر'),
                                backgroundColor: _sosRed,
                              ),
                            );
                          }
                          return;
                        }

                        final enteredPin = pinCtrl.text.trim();
                        final updatedPin = enteredPin.isNotEmpty ? enteredPin : _secretPin;
                        final cleanFriends = tempFriends.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
                        _sortFriendsAlphabetically(cleanFriends);
                        final cleanOpenRadar = tempOpenRadar.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
                        final cleanBlocked = tempBlocked.map((e) => e.toString().trim()).where((e) => e.isNotEmpty).toList();
                        final upperAllowed = cleanOpenRadar.map((e) => e.toUpperCase()).toList();
                        final encodedAvatar = (tempAvatar != null && tempAvatar!.isNotEmpty)
                            ? base64Encode(tempAvatar!)
                            : '';

                        await GuestIdentityService.instance.saveIdentityDetails(
                          displayName: cleanName,
                          avatarBase64: encodedAvatar,
                          secretPin: updatedPin,
                        );

                        await _claimAccountNameInCloud(
                          displayName: cleanName,
                          userId: _userId,
                          secretPin: updatedPin,
                          avatarBase64: encodedAvatar,
                        );

                        final prefs = await SharedPreferences.getInstance();
                        await prefs.setString(_userNameKey, cleanName);
                        await prefs.setString('userName', cleanName);
                        if (updatedPin.isNotEmpty) {
                          await prefs.setString(_secretPinKey, updatedPin);
                        }
                        if (encodedAvatar.isNotEmpty) {
                          await prefs.setString(_avatarKey, encodedAvatar);
                        }
                        await prefs.setString('radarVisibilityMode', tempVis);
                        await prefs.setStringList(_friendsListKey, cleanFriends.map((e) => e.toString()).toList());
                        await prefs.setStringList(_radarOpenFriendsKey, cleanOpenRadar.map((e) => e.toString()).toList());
                        await prefs.setStringList('allowedRadarFriendIds', upperAllowed.map((e) => e.toString()).toList());
                        await prefs.setBool(_allowMessagesKey, tempAllowMsg);
                        await prefs.setBool(_messagesFromFriendsOnlyKey, tempFriendsOnly);
                        await prefs.setStringList(_blockedUsersKey, cleanBlocked.map((e) => e.toString()).toList());

                        await _syncHomeWithFriendService(
                          accountId: _userId,
                          accountName: cleanName,
                          visibilityMode: tempVis,
                          friends: cleanFriends,
                          openRadarFriends: cleanOpenRadar,
                          blockedUsers: cleanBlocked,
                        );

                        if (mounted) {
                          setState(() {
                            _userName = cleanName;
                            _avatarBytes = tempAvatar;
                            _secretPin = updatedPin;
                            _radarVisibilityMode = tempVis;
                            _friendsList = cleanFriends;
                            _radarOpenFriends = cleanOpenRadar;
                            _allowMessages = tempAllowMsg;
                            _messagesFriendsOnly = tempFriendsOnly;
                            _blockedUsers = cleanBlocked;
                          });
                        }
                        if (ctx.mounted) Navigator.pop(ctx);
                        if (mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                            const SnackBar(content: Text('تم حفظ إعدادات الحساب'), backgroundColor: _cardDark),
                          );
                        }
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
                              'معرّف الحساب: $_userId',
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
                              labelText: 'الرمز السري للحساب',
                              hintText: 'رمز الحساب الحالي',
                              hintStyle: const TextStyle(color: Colors.white38, fontSize: 12),
                              labelStyle: const TextStyle(color: _accentCyan),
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
                          DropdownButton(
                            value: tempVis,
                            isExpanded: true,
                            dropdownColor: _cardDark,
                            style: const TextStyle(color: Colors.white, fontSize: 13),
                            items: const [
                              DropdownMenuItem(value: 'all', child: Text('الرادار مفتوح للجميع')),
                              DropdownMenuItem(value: 'selected', child: Text('الرادار حسب اختياري للأصدقاء')),
                              DropdownMenuItem(value: 'none', child: Text('الرادار مغلق للجميع')),
                            ],
                            onChanged: (val) {
                              if (val != null) setScreenState(() => tempVis = val.toString());
                            },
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
                          Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              const Text(
                                'قائمة الأصدقاء',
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
                                'فتح قائمة الأصدقاء والرادار',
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
                                if (context.mounted) {
                                  setScreenState(() {
                                    tempVis = _radarVisibilityMode;
                                    tempFriends = List.from(_friendsList);
                                    _sortFriendsAlphabetically(tempFriends);
                                    tempOpenRadar = List.from(_radarOpenFriends);
                                    tempBlocked = List.from(_blockedUsers);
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
                                    hintText: 'إضافة صديق للقائمة...',
                                    hintStyle: TextStyle(color: Colors.white38),
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(backgroundColor: _accentBlue),
                                onPressed: addFriendValue,
                                child: const Text('إضافة', style: TextStyle(color: Colors.white)),
                              ),
                            ],
                          ),
                          const SizedBox(height: 12),
                          if (tempFriends.isEmpty)
                            const Text(
                              'لا يوجد أصدقاء في القائمة حالياً',
                              style: TextStyle(color: Colors.white54, fontSize: 12),
                            )
                          else
                            ...tempFriends.map((friend) {
                              final friendName = friend.toString();
                              final isRadarOpen = tempVis == 'all'
                                  ? true
                                  : (tempVis == 'none' ? false : tempOpenRadar.contains(friendName));
                              return Container(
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
                                            if (!tempOpenRadar.contains(friendName)) tempOpenRadar.add(friendName);
                                          } else {
                                            tempOpenRadar.removeWhere((x) => x.toString() == friendName);
                                          }
                                        });
                                      },
                                    ),
                                    TextButton(
                                      onPressed: () => addBlockedValue(friendName),
                                      child: const Text(
                                        'حظر',
                                        style: TextStyle(color: Colors.redAccent, fontWeight: FontWeight.bold),
                                      ),
                                    ),
                                  ],
                                ),
                              );
                            }).toList(),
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
                            title: const Text('رسائل الأصدقاء فقط', style: TextStyle(color: Colors.white, fontSize: 13)),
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
                                    hintText: 'حظر اسم أو معرف...',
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
                              children: tempBlocked.map((b) {
                                final label = b.toString();
                                return Chip(
                                  backgroundColor: _bgDark,
                                  side: BorderSide(color: _sosRed.withValues(alpha: 0.6)),
                                  label: Text(label, style: const TextStyle(color: Colors.white, fontSize: 12)),
                                  deleteIcon: const Icon(Icons.close, size: 16, color: Colors.redAccent),
                                  onDeleted: () {
                                    setScreenState(() {
                                      tempBlocked.removeWhere((x) => x.toString() == label);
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

  Future _checkDraftStatus() async {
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
      if (mounted) setState(() => _hasSavedDraft = found);
    } catch (_) {}
  }

  Future _openPostStudio() async {
    await Navigator.push(context, MaterialPageRoute(builder: (context) => const PostStudioScreen()));
    await _checkDraftStatus();
  }

  Future _deletePost(Map post) async {
    final String? postId = post['id']?.toString();
    if (postId == null || postId.isEmpty) return;

    final bool? confirmed = await showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _cardDark,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('حذف المنشور', style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold)),
          content: const Text('هل أنت متأكد من حذف هذا المنشور نهائياً؟', style: TextStyle(color: Colors.white70)),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('إلغاء', style: TextStyle(color: Colors.grey))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: _sosRed, foregroundColor: Colors.white),
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('حذف'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;

    try {
      await _firestore.collection('announcements').doc(postId).delete();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('تم حذف المنشور بنجاح'), backgroundColor: _cardDark),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر حذف المنشور: $e'), backgroundColor: _sosRed),
        );
      }
    }
  }

  Future _loadRadioSettings() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final savedList = prefs.getStringList(_radioFreqsKey);
      final savedUrls = prefs.getStringList(_radioUrlsKey);
      final savedIndex = prefs.getInt(_activeRadioIndexKey);
      if (mounted) {
        setState(() {
          if (savedList != null && savedList.length == 3) _radioFrequencies = savedList;
          if (savedUrls != null && savedUrls.length == 3) _radioUrls = savedUrls;
          if (savedIndex != null && savedIndex >= 0 && savedIndex < 3) _activeRadioIndex = savedIndex;
        });
      }
    } catch (_) {}
  }

  Future _saveRadioSettings(List freqs, List urls, int activeIdx) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_radioFreqsKey, freqs.map((e) => e.toString()).toList());
      await prefs.setStringList(_radioUrlsKey, urls.map((e) => e.toString()).toList());
      await prefs.setInt(_activeRadioIndexKey, activeIdx);
    } catch (_) {}
  }

  Future _stopRadioPlayback() async {
    try {
      await _radioPlayer.stop();
    } catch (_) {}
    if (mounted) {
      setState(() {
        _isRadioActive = false;
        _isRadioLoading = false;
      });
    }
  }

  Future _playSelectedRadio(int index) async {
    if (index < 0 || index >= _radioUrls.length) return;
    final String streamUrl = _radioUrls[index].toString().trim();
    final String stationName = _radioFrequencies[index].toString().trim();

    if (_isSosActive) await _toggleSos();

    if (mounted) {
      setState(() {
        _activeRadioIndex = index;
        _isRadioActive = true;
        _isRadioLoading = true;
      });
    }

    if (streamUrl.isEmpty) {
      if (mounted) {
        setState(() => _isRadioLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('أدخل رابط بث للإذاعة: $stationName'), backgroundColor: _sosRed),
        );
      }
      return;
    }

    try {
      await _radioPlayer.stop();
      await _radioPlayer.setVolume(1.0);
      await _radioPlayer.play(UrlSource(streamUrl)).timeout(const Duration(seconds: 12));
      if (mounted) {
        setState(() => _isRadioLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('جاري تشغيل إذاعة: $stationName'), backgroundColor: _accentBlue),
        );
      }
    } catch (_) {
      if (mounted) {
        setState(() => _isRadioLoading = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تعذر تشغيل بث "$stationName"'), backgroundColor: _sosRed),
        );
      }
    }
  }

  Future _fetchCategories() async {
    try {
      final QuerySnapshot snapshot = await _firestore.collection('categories').orderBy('createdAt').get();
      final List fetchedCats = ['الكل'];
      for (var doc in snapshot.docs) {
        final data = doc.data() as Map?;
        if (data != null && data['name'] != null) fetchedCats.add(data['name'].toString());
      }
      if (mounted) setState(() => _dynamicCategories = fetchedCats);
    } catch (e) {
      debugPrint("Categories Error: $e");
    }
  }

  void _showAdminLoginDialog() {
    final controller = TextEditingController();
    showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _cardDark,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          title: const Text('دخول الإدارة', style: TextStyle(color: _accentCyan, fontWeight: FontWeight.bold)),
          content: TextField(
            controller: controller,
            obscureText: true,
            style: const TextStyle(color: Colors.white),
            decoration: const InputDecoration(hintText: 'أدخل الرمز السري', hintStyle: TextStyle(color: Colors.white38)),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('إلغاء', style: TextStyle(color: Colors.white54))),
            ElevatedButton(
              style: ElevatedButton.styleFrom(backgroundColor: _accentBlue),
              onPressed: () async {
                final String entered = controller.text.trim();
                final bool isValid = entered.isNotEmpty && (_secretPin.isEmpty || entered == _secretPin);
                if (isValid && mounted) {
                  setState(() {
                    _secretPin = entered;
                    _isAdmin = true;
                  });
                  final prefs = await SharedPreferences.getInstance();
                  await prefs.setString(_secretPinKey, entered);
                  await GuestIdentityService.instance.saveIdentityDetails(secretPin: entered);
                }
                if (ctx.mounted) Navigator.pop(ctx);
                if (isValid) await _checkDraftStatus();
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(isValid ? 'تم تفعيل صلاحيات الإدارة' : 'رمز خاطئ'),
                      backgroundColor: isValid ? Colors.green.shade700 : _sosRed,
                    ),
                  );
                }
              },
              child: const Text('دخول', style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    ).then((_) => controller.dispose());
  }

  void _startFlashLoop() {
    _flashTimer?.cancel();
    _flashTimer = Timer.periodic(const Duration(milliseconds: 350), (_) async {
      if (!_isSosActive) return;
      try {
        if (_isFlashOn) {
          await TorchLight.disableTorch();
          _isFlashOn = false;
        } else {
          await TorchLight.enableTorch();
          _isFlashOn = true;
        }
      } catch (_) {}
    });
  }

  Future _pulseVibration() async {
    if (!_isSosActive) return;
    try {
      await Vibration.vibrate(duration: 850);
    } catch (_) {}
  }

  void _startVibrationLoop() {
    _vibrationTimer?.cancel();
    _pulseVibration();
    _vibrationTimer = Timer.periodic(const Duration(milliseconds: 1050), (_) {
      if (!_isSosActive) return;
      _pulseVibration();
    });
  }

  Future _toggleSos() async {
    if (_isTogglingSos) return;
    _isTogglingSos = true;

    try {
      if (!_isSosActive) {
        if (_isRadioActive) await _stopRadioPlayback();
        if (mounted) setState(() => _isSosActive = true);

        try {
          await _audioPlayer.stop();
          await _audioPlayer.setReleaseMode(ReleaseMode.loop);
          await _audioPlayer.setVolume(1.0);
          await _audioPlayer.play(AssetSource(_sosSoundAsset));
        } catch (_) {}

        _startVibrationLoop();
        _startFlashLoop();
      } else {
        _flashTimer?.cancel();
        _flashTimer = null;
        _vibrationTimer?.cancel();
        _vibrationTimer = null;

        try {
          await _audioPlayer.stop();
        } catch (_) {}
        try {
          await Vibration.cancel();
        } catch (_) {}
        try {
          await TorchLight.disableTorch();
        } catch (_) {}

        _isFlashOn = false;
        if (mounted) setState(() => _isSosActive = false);
      }
    } finally {
      _isTogglingSos = false;
    }
  }

  void _openRadioModal() {
    final nameControllers = List.generate(3, (i) => TextEditingController(text: _radioFrequencies[i].toString()));
    final urlControllers = List.generate(3, (i) => TextEditingController(text: _radioUrls[i].toString()));
    int tempSelected = _activeRadioIndex;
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
                        const Row(
                          children: [
                            Icon(Icons.radio, color: _accentBlue, size: 25),
                            SizedBox(width: 8),
                            Text('إذاعات السعودية وتونس (3 قنوات)', style: TextStyle(color: Colors.white, fontSize: 16, fontWeight: FontWeight.bold)),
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
                    const Text('اختيار سريع لإذاعة في القناة المحددة:', style: TextStyle(color: Colors.white70, fontSize: 12)),
                    const SizedBox(height: 8),
                    Wrap(
                      spacing: 8,
                      runSpacing: 8,
                      children: _radioPresets.map((preset) {
                        return ActionChip(
                          backgroundColor: _bgDark,
                          side: const BorderSide(color: _accentBlue),
                          label: Text(
                            preset['name']?.toString() ?? '',
                            style: const TextStyle(color: Colors.white, fontSize: 11, fontWeight: FontWeight.bold),
                          ),
                          onPressed: () {
                            setModalState(() {
                              nameControllers[tempSelected].text = preset['name']?.toString() ?? '';
                              urlControllers[tempSelected].text = preset['url']?.toString() ?? '';
                              tempActive = true;
                            });
                          },
                        );
                      }).toList(),
                    ),
                    const SizedBox(height: 14),
                    ...List.generate(3, (index) {
                      final bool isChosen = tempSelected == index;
                      return Container(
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
                                Radio(
                                  value: index,
                                  groupValue: tempSelected,
                                  activeColor: _accentBlue,
                                  onChanged: (val) {
                                    if (val != null) {
                                      setModalState(() {
                                        tempSelected = int.tryParse(val.toString()) ?? index;
                                        tempActive = true;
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
                                    controller: nameControllers[index],
                                    onChanged: (_) {
                                      if (!tempActive) {
                                        setModalState(() {
                                          tempSelected = index;
                                          tempActive = true;
                                        });
                                      }
                                    },
                                    style: const TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.bold),
                                    decoration: const InputDecoration(
                                      isDense: true,
                                      hintText: 'اسم الإذاعة أو الموجة...',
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
                          tempActive ? 'حفظ وتشغيل الإذاعة المختارة' : 'حفظ الاختيار وإيقاف البث',
                          style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold),
                        ),
                        onPressed: () async {
                          final updatedNames = List.generate(3, (i) {
                            final txt = nameControllers[i].text.trim();
                            return txt.isEmpty ? _radioFrequencies[i].toString() : txt;
                          });
                          final updatedUrls = List.generate(3, (i) {
                            final txt = urlControllers[i].text.trim();
                            return txt.isEmpty ? _radioUrls[i].toString() : txt;
                          });
                          if (mounted) {
                            setState(() {
                              _radioFrequencies = updatedNames;
                              _radioUrls = updatedUrls;
                              _activeRadioIndex = tempSelected;
                            });
                          }
                          await _saveRadioSettings(updatedNames, updatedUrls, tempSelected);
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
            );
          },
        );
      },
    );
  }

  void _showComments(Map post) {
    final TextEditingController commentController = TextEditingController();
    final List comments = List.from(post['comments_list'] ?? const []);

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(20))),
      builder: (context) {
        return StatefulBuilder(
          builder: (context, setModalState) {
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
                        child: comments.isEmpty
                            ? const Center(child: Text('لا توجد تعليقات بعد', style: TextStyle(color: Colors.white54)))
                            : ListView.builder(
                                itemCount: comments.length,
                                itemBuilder: (context, index) {
                                  return ListTile(
                                    leading: const Icon(Icons.person, color: _accentCyan),
                                    title: Text(comments[index].toString(), style: const TextStyle(color: Colors.white)),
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
                              style: const TextStyle(color: Colors.white),
                              decoration: InputDecoration(
                                hintText: 'أضف تعليقاً...',
                                hintStyle: const TextStyle(color: Colors.white38),
                                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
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
                              if (text.isNotEmpty) {
                                await _firestore.collection('announcements').doc(post['id']).update({
                                  'comments_list': FieldValue.arrayUnion([text]),
                                  'comments': FieldValue.increment(1),
                                });
                                setModalState(() {
                                  comments.add(text);
                                  commentController.clear();
                                });
                              }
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
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final String badgeName = _userName;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _surfaceDark,
          elevation: 0,
          leading: PopupMenuButton(
            icon: const Icon(Icons.menu, color: Colors.white),
            onSelected: (value) => setState(() => _selectedCategory = value.toString()),
            itemBuilder: (context) => _dynamicCategories
                .map((cat) => PopupMenuItem(value: cat.toString(), child: Text(cat.toString())))
                .toList(),
          ),
          title: GestureDetector(
            onLongPress: _showAdminLoginDialog,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              mainAxisSize: MainAxisSize.min,
              children: [
                _buildCircleIcon(Icons.shield, Colors.blueAccent, () {}),
                const SizedBox(width: 6),
                _buildCircleIcon(Icons.warning, Colors.redAccent, _toggleSos),
                const SizedBox(width: 6),
                _buildCircleIcon(Icons.radar, _accentCyan, () {
                  Navigator.push(context, MaterialPageRoute(builder: (context) => const RadarScreen()));
                }),
                const SizedBox(width: 6),
                _buildCircleIcon(FontAwesomeIcons.bluetoothB, Colors.blue, () {}),
                const SizedBox(width: 6),
                _buildCircleIcon(Icons.notifications, Colors.amberAccent, () {}),
              ],
            ),
          ),
          actions: [
            IconButton(
              tooltip: 'الحساب',
              icon: _avatarBytes != null
                  ? CircleAvatar(
                      radius: 15,
                      backgroundImage: MemoryImage(_avatarBytes!),
                    )
                  : const Icon(Icons.account_circle, color: _accentCyan, size: 28),
              onPressed: _openFullScreenAccount,
            ),
            if (_isAdmin) ...[
              IconButton(
                tooltip: 'المسودة',
                icon: Icon(Icons.drafts, color: _hasSavedDraft ? Colors.amberAccent : Colors.white70, size: 24),
                onPressed: _openPostStudio,
              ),
              IconButton(
                tooltip: 'نشر جديد',
                icon: const Icon(Icons.add_circle, color: _accentCyan, size: 28),
                onPressed: _openPostStudio,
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
            BottomNavigationBarItem(icon: Icon(Icons.devices), label: 'الأجهزة'),
          ],
        ),
        body: Stack(
          children: [
            StreamBuilder(
              stream: _firestore.collection('announcements').orderBy('created_at', descending: true).snapshots(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return const Center(child: CircularProgressIndicator(color: _accentCyan));
                }
                if (!snapshot.hasData || snapshot.data!.docs.isEmpty) {
                  return const Center(child: Text('لا توجد منشورات', style: TextStyle(color: Colors.white70)));
                }

                final filteredDocs = snapshot.data!.docs.where((doc) {
                  if (_selectedCategory == 'الكل') return true;
                  final data = doc.data() as Map?;
                  return ((data?['tag']) ?? 'الكل').toString() == _selectedCategory;
                }).toList();

                if (filteredDocs.isEmpty) {
                  return const Center(child: Text('لا توجد منشورات في هذا القسم', style: TextStyle(color: Colors.white70)));
                }

                return PageView.builder(
                  controller: _pageController,
                  scrollDirection: Axis.vertical,
                  itemCount: filteredDocs.length,
                  itemBuilder: (context, index) {
                    final rawDocData = filteredDocs[index].data() as Map?;
                    final post = Map.from(rawDocData ?? const {});
                    post['id'] = filteredDocs[index].id;
                    return _buildPost(post);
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
                    color: _surfaceDark.withValues(alpha: 0.92),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: _accentCyan.withValues(alpha: 0.25)),
                    boxShadow: [
                      BoxShadow(color: Colors.black.withValues(alpha: 0.4), blurRadius: 8),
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
                      color: _cardDark.withValues(alpha: 0.95),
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
                                ? 'جاري تشغيل: ${_radioFrequencies[_activeRadioIndex]}'
                                : 'الإذاعة: ${_radioFrequencies[_activeRadioIndex]}',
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
                    FloatingActionButton(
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
                            _isSosActive ? 'إيقاف' : 'SOS',
                            style: const TextStyle(fontWeight: FontWeight.bold, color: Colors.white, fontSize: 19),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    GestureDetector(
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
                              color: Colors.black.withValues(alpha: 0.55),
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
                              _isRadioActive ? _radioFrequencies[_activeRadioIndex].toString() : 'راديو',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(color: Colors.white, fontSize: 9, fontWeight: FontWeight.bold),
                            ),
                          ],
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

  Widget _buildCircleIcon(IconData icon, Color color, VoidCallback onPressed) {
    return GestureDetector(
      onTap: onPressed,
      child: Container(
        padding: const EdgeInsets.all(8),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          gradient: LinearGradient(
            colors: [color.withValues(alpha: 0.55), Colors.black.withValues(alpha: 0.85)],
          ),
          border: Border.all(color: Colors.white.withValues(alpha: 0.25)),
        ),
        child: Icon(icon, color: Colors.white, size: 19),
      ),
    );
  }

  Widget _buildPost(Map post) {
    final Uint8List? base64Bytes = _decodeBase64Image(post['image']);
    final String imageUrl = (post['image_url'] ?? '').toString().trim();

    Widget rawImage;
    if (imageUrl.isNotEmpty) {
      rawImage = Image.network(
        imageUrl,
        fit: BoxFit.cover,
        filterQuality: FilterQuality.high,
        errorBuilder: (_, __, ___) => base64Bytes != null
            ? Image.memory(base64Bytes, fit: BoxFit.cover, gaplessPlayback: true, filterQuality: FilterQuality.high)
            : const Icon(Icons.broken_image, color: Colors.white54, size: 48),
      );
    } else if (base64Bytes != null) {
      rawImage = Image.memory(base64Bytes, fit: BoxFit.cover, gaplessPlayback: true, filterQuality: FilterQuality.high);
    } else {
      rawImage = const Icon(Icons.image_not_supported, color: Colors.white38, size: 48);
    }

    return Stack(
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
                    Colors.black.withValues(alpha: 0.75),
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
                  await _firestore.collection('announcements').doc(post['id']).update({'likes': FieldValue.increment(1)});
                },
                child: _buildActionButton(Icons.favorite, (post['likes'] ?? 0).toString(), Colors.redAccent),
              ),
              const SizedBox(height: 16),
              GestureDetector(
                onTap: () => _showComments(post),
                child: _buildActionButton(Icons.comment, (post['comments'] ?? 0).toString(), Colors.white),
              ),
              const SizedBox(height: 16),
              GestureDetector(
                onTap: () => Share.share(post['content'] ?? ''),
                child: _buildActionButton(Icons.share, 'مشاركة', Colors.white),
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
            color: Colors.black.withValues(alpha: 0.35),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.5),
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
