import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import '../models/user_account.dart';
import 'friend_requests_service.dart';
import 'friend_sync_service.dart';

class AccountManagementScreen extends StatefulWidget {
  const AccountManagementScreen({super.key});

  @override
  State<AccountManagementScreen> createState() =>
      _AccountManagementScreenState();
}

class _AccountManagementScreenState extends State<AccountManagementScreen> {
  static const Color _bgDark = Color(0xFF121212);
  static const Color _surfaceDark = Color(0xFF181818);
  static const Color _cardDark = Color(0xFF1E1E1E);
  static const Color _royalBlue = Color(0xFF1E88E5);
  static const Color _cyanAccent = Color(0xFF00E5FF);
  static const Color _accentRed = Color(0xFFFE2C55);
  static const int _maxSosFriends = 10;

  final ImagePicker _picker = ImagePicker();
  final Random _secureRandom = Random.secure();

  Map _identityData = {};
  String _displayName = '';
  String _normalizedName = '';
  String _userId = '';
  String _accountPin = '';
  bool _revealAccountPin = false;
  String _pinHash = '';
  String _pinSalt = '';
  String _avatarBase64 = '';
  Uint8List? _avatarBytes;

  String _radarVisibilityMode = 'all';
  List _friends = [];
  int _pendingRequestsCount = 0;
  StreamSubscription<void>? _requestsSub;

  bool _loading = true;
  bool _busy = false;
  String? _statusMessage;
  bool _statusIsError = false;

  static const Set<String> _weakPins = {
    '123456',
    '1234567',
    '12345678',
    '123456789',
    '1234567890',
    '000000',
    '111111',
    '222222',
    '333333',
    '444444',
    '555555',
    '666666',
    '777777',
    '888888',
    '999999',
    '654321',
    'abcdef',
    'qwerty',
    'password',
    'admin123',
  };

  @override
  void initState() {
    super.initState();
    _requestsSub = FriendRequestsService.instance.onChanges.listen((_) {
      if (!mounted) return;
      _refreshPendingCount();
    });
    _loadAccountAndFriends();
  }

  @override
  void dispose() {
    _requestsSub?.cancel();
    super.dispose();
  }

  void _refreshPendingCount() {
    final count = FriendRequestsService.instance.incomingRequests
        .where((r) => r.status == FriendRequestStatus.pending)
        .length;
    setState(() => _pendingRequestsCount = count);
  }

  void _attachRequestsService() {
    final effectiveId =
        _userId.trim().isNotEmpty ? _userId.trim().toUpperCase() : 'NS-6844';
    final effectiveName =
        _displayName.trim().isNotEmpty ? _displayName.trim() : 'احمد 11';

    FriendRequestsService.instance.attachToMesh(
      UserAccount(
        userId: effectiveId,
        displayName: effectiveName,
        pinHash: _pinHash,
        avatarBase64: _avatarBase64,
        createdAt: DateTime.now(),
      ),
    );
    _refreshPendingCount();
  }

  Uint8List? _decodeBase64(String raw) {
    try {
      final clean = raw.contains(',') ? raw.split(',').last.trim() : raw.trim();
      if (clean.isEmpty) return null;
      return base64Decode(clean);
    } catch (_) {
      return null;
    }
  }

  String _normalizeName(String name) {
    return name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  String _normalizeArabicForSort(String input) {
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

  String _generateSecureSalt() {
    final bytes = List<int>.generate(16, (_) => _secureRandom.nextInt(256));
    return base64UrlEncode(bytes);
  }

  String _hashPin(String pin, String salt) {
    return sha256.convert(utf8.encode('$salt:$pin')).toString();
  }

  String? _validateStrongPin(String pin) {
    if (pin.length < 6) {
      return 'الرمز السري يجب أن يكون 6 خانات على الأقل';
    }
    if (_weakPins.contains(pin.toLowerCase())) {
      return 'الرمز السري شائع وسهل التخمين، اختر رمزاً أقوى';
    }
    final hasLetter = RegExp(r'[A-Za-z\u0600-\u06FF]').hasMatch(pin);
    final hasDigit = RegExp(r'[0-9]').hasMatch(pin);
    if (!hasLetter || !hasDigit) {
      return 'الرمز السري يجب أن يجمع بين حروف وأرقام معاً';
    }
    if (RegExp(r'^(.)\1+$').hasMatch(pin)) {
      return 'الرمز السري ضعيف لأنه مكرر بنفس الخانة';
    }
    return null;
  }

  Future<File> _identityFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/elnaseh_audience_identity.json');
  }

  Future<File> _friendsFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/elnaseh_friends.json');
  }

  void _setFeedback(String message, {bool isError = false}) {
    if (!mounted) return;
    setState(() {
      _statusMessage = message;
      _statusIsError = isError;
    });
  }

  List get _allowedRadarFriendIds {
    final result = [];
    for (final item in _friends) {
      if (item is Map) {
        final blocked = (item['blocked'] as bool?) ?? false;
        final canSee = (item['canSeeMeOnRadar'] as bool?) ?? false;
        final id = (item['id'] ?? '').toString().trim().toUpperCase();
        if (!blocked && canSee && id.isNotEmpty) {
          result.add(id);
        }
      }
    }
    return result;
  }

  List get _sosFriendsList {
    final list = [];
    for (final item in _friends) {
      if (item is! Map) continue;
      final blocked = (item['blocked'] as bool?) ?? false;
      final sosOn = (item['sosEnabled'] as bool?) ?? false;
      final id = (item['id'] ?? '').toString().trim().toUpperCase();
      if (!blocked && sosOn && id.isNotEmpty && list.length < _maxSosFriends) {
        list.add(Map.from(item));
      }
    }
    return list;
  }

  int get _activeSosCount => _sosFriendsList.length;

  List<String> get _activeSosFriendIds => _sosFriendsList
      .map((m) => (m['id'] ?? '').toString().trim().toUpperCase())
      .where((id) => id.isNotEmpty)
      .toList();

  String _radarModeLabel() {
    switch (_radarVisibilityMode) {
      case 'selected':
        return 'أصدقاء محددون';
      case 'none':
        return 'مخفي';
      default:
        return 'ظاهر للجميع';
    }
  }

  Future<void> _syncWithFriendService() async {
    try {
      final syncSvc = FriendSyncService();
      final effectiveId =
          _userId.trim().isNotEmpty ? _userId.trim().toUpperCase() : 'NS-6844';
      final effectiveName =
          _displayName.trim().isNotEmpty ? _displayName.trim() : 'احمد 11';

      syncSvc.updateAccountIdentity(
        accountId: effectiveId,
        accountName: effectiveName,
      );

      final items = [];
      for (final item in _friends) {
        if (item is Map) {
          final id = (item['id'] ?? '').toString().trim().toUpperCase();
          if (id.isEmpty) continue;
          final name = (item['name'] ?? id).toString().trim();
          final blocked = (item['blocked'] as bool?) ?? false;
          final canSee = !blocked && ((item['canSeeMeOnRadar'] as bool?) ?? false);
          final visibleNow = _radarVisibilityMode == 'none'
              ? false
              : (_radarVisibilityMode == 'all' ? !blocked : canSee);

          items.add({
            'id': id,
            'name': name.isEmpty ? id : name,
            'radarVisible': visibleNow,
            'friendAllowedMe': !blocked,
          });
        }
      }

      await syncSvc.syncFriendsToRadar(
        externalFriends: items.isEmpty ? null : items,
      );
    } catch (_) {}
  }

  void _sortFriends() {
    _friends.sort((a, b) {
      final mapA = a is Map ? a : const {};
      final mapB = b is Map ? b : const {};

      final aPinned = (mapA['pinned'] as bool?) ?? false;
      final bPinned = (mapB['pinned'] as bool?) ?? false;
      if (aPinned != bPinned) {
        return aPinned ? -1 : 1;
      }

      final nameA = _normalizeArabicForSort((mapA['name'] ?? '').toString());
      final nameB = _normalizeArabicForSort((mapB['name'] ?? '').toString());
      final byName = nameA.compareTo(nameB);
      if (byName != 0) return byName;

      final idA = (mapA['id'] ?? '').toString().toLowerCase();
      final idB = (mapB['id'] ?? '').toString().toLowerCase();
      return idA.compareTo(idB);
    });
  }

  Future<void> _loadAccountAndFriends() async {
    if (mounted) setState(() => _loading = true);
    try {
      final f = await _identityFile();
      if (await f.exists()) {
        final raw = await f.readAsString();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Map) {
            _identityData = Map.from(decoded);
            _displayName = (decoded['displayName'] ?? '').toString().trim();
            _normalizedName =
                (decoded['normalizedName'] ?? '').toString().trim();
            if (_normalizedName.isEmpty && _displayName.isNotEmpty) {
              _normalizedName = _normalizeName(_displayName);
            }
            _userId = (decoded['userId'] ?? '').toString().trim().toUpperCase();
            _accountPin = (decoded['accountPin'] ??
                    decoded['pin'] ??
                    decoded['secretPin'] ??
                    '')
                .toString()
                .trim();
            _pinHash = (decoded['pinHash'] ?? '').toString().trim();
            _pinSalt = (decoded['pinSalt'] ?? '').toString().trim();
            _avatarBase64 = (decoded['avatarBase64'] ?? '').toString().trim();
            _avatarBytes = _decodeBase64(_avatarBase64);

            final savedMode =
                (decoded['radarVisibilityMode'] ?? '').toString().trim();
            if (savedMode == 'all' ||
                savedMode == 'selected' ||
                savedMode == 'none') {
              _radarVisibilityMode = savedMode;
            } else {
              final legacyVisible = (decoded['radarVisible'] as bool?) ?? true;
              _radarVisibilityMode = legacyVisible ? 'all' : 'none';
            }
          }
        }
      }

      final ff = await _friendsFile();
      if (await ff.exists()) {
        final fRaw = await ff.readAsString();
        if (fRaw.trim().isNotEmpty) {
          final fDecoded = jsonDecode(fRaw);
          if (fDecoded is List) {
            final loaded = [];
            int sosKept = 0;
            for (final e in fDecoded) {
              if (e is Map) {
                final map = Map.from(e);
                map.putIfAbsent('canSeeMeOnRadar', () => true);
                final blocked = (map['blocked'] as bool?) ?? false;
                final wantsSos = (map['sosEnabled'] as bool?) ?? false;
                if (!blocked && wantsSos && sosKept < _maxSosFriends) {
                  map['sosEnabled'] = true;
                  sosKept++;
                } else {
                  map['sosEnabled'] = false;
                }
                loaded.add(map);
              }
            }
            _friends = loaded;
            _sortFriends();
          }
        }
      }
    } catch (_) {}

    _attachRequestsService();
    await _syncWithFriendService();

    if (mounted) {
      setState(() => _loading = false);
    }
  }

  Future<void> _saveIdentityLocal() async {
    try {
      final f = await _identityFile();
      final allowedIds = _allowedRadarFriendIds;
      final bool isVisible = _radarVisibilityMode == 'all' ||
          (_radarVisibilityMode == 'selected' && allowedIds.isNotEmpty);

      final updated = {
        ..._identityData,
        'userId': _userId,
        'displayName': _displayName,
        'normalizedName': _normalizedName.isNotEmpty
            ? _normalizedName
            : _normalizeName(_displayName),
        'accountPin': _accountPin,
        'pinHash': _pinHash,
        'pinSalt': _pinSalt,
        'avatarBase64': _avatarBase64,
        'radarVisible': isVisible,
        'radarVisibilityMode': _radarVisibilityMode,
        'allowedRadarFriendIds': allowedIds,
        'sosFriendIds': _activeSosFriendIds,
        'updatedAt': DateTime.now().toIso8601String(),
      };
      _identityData = updated;
      await f.writeAsString(jsonEncode(updated), flush: true);
    } catch (_) {}
  }

  Future<void> _syncCloudIdentity(Map fields) async {
    final docId = _normalizedName.isNotEmpty
        ? _normalizedName
        : _normalizeName(_displayName);
    if (docId.isEmpty) return;
    try {
      await FirebaseFirestore.instance
          .collection('elnaseh_usernames')
          .doc(docId)
          .set({
        ...fields,
        'updatedAt': FieldValue.serverTimestamp(),
      }, SetOptions(merge: true)).timeout(const Duration(seconds: 6));
    } catch (_) {}
  }

  Future<void> _saveFriendsLocal() async {
    _sortFriends();
    try {
      final ff = await _friendsFile();
      await ff.writeAsString(jsonEncode(_friends), flush: true);
    } catch (_) {}
    await _saveIdentityLocal();
    await _syncWithFriendService();
    await _syncCloudIdentity({
      'radarVisibilityMode': _radarVisibilityMode,
      'allowedRadarFriendIds': _allowedRadarFriendIds,
      'sosFriendIds': _activeSosFriendIds,
    });
  }

  Future<void> _toggleSosForFriendId(String friendId, bool enable) async {
    final targetId = friendId.trim().toUpperCase();
    final idx = _friends.indexWhere(
      (f) => f is Map && (f['id'] ?? '').toString().trim().toUpperCase() == targetId,
    );
    if (idx < 0) return;

    final cur = Map.from(_friends[idx] as Map);
    final name = (cur['name'] ?? targetId).toString();

    if (enable) {
      if ((cur['blocked'] as bool?) ?? false) {
        _setFeedback(
          'ارفع الحظر عن $name أولاً لتفعيله في نداء الاستغاثة',
          isError: true,
        );
        return;
      }
      final alreadyEnabled = (cur['sosEnabled'] as bool?) ?? false;
      final currentCount = _activeSosCount;
      if (!alreadyEnabled && currentCount >= _maxSosFriends) {
        _setFeedback(
          'لا يمكن فتح الميزة للشخص الـ 11؛ الحد الأقصى $_maxSosFriends أصدقاء فقط',
          isError: true,
        );
        return;
      }
      cur['sosEnabled'] = true;
    } else {
      cur['sosEnabled'] = false;
    }

    setState(() => _friends[idx] = cur);
    await _saveFriendsLocal();
    _setFeedback(
      enable
          ? 'تم فتح نداء الاستغاثة لـ $name ($_activeSosCount/$_maxSosFriends)'
          : 'تم غلق نداء الاستغاثة عن $name ($_activeSosCount/$_maxSosFriends)',
    );
  }

  Future<void> _openPickSosFriendSheet() async {
    if (_activeSosCount >= _maxSosFriends) {
      _setFeedback(
        'الحد الأقصى لنداء الاستغاثة هو $_maxSosFriends أصدقاء؛ أغلق الميزة عن صديق أولاً',
        isError: true,
      );
      return;
    }

    final candidates = _friends
        .whereType()
        .where((f) =>
            !((f['blocked'] as bool?) ?? false) &&
            !((f['sosEnabled'] as bool?) ?? false))
        .toList();

    if (candidates.isEmpty) {
      _setFeedback(
        'لا يوجد أصدقاء إضافيون متاحون للاختيار، أضف أصدقاء من شاشة الأصدقاء أولاً',
        isError: true,
      );
      return;
    }

    await showModalBottomSheet(
      context: context,
      backgroundColor: _cardDark,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                'اختر صديقاً لنداء الاستغاثة ($_activeSosCount/$_maxSosFriends)',
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 15,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 10),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: candidates.length,
                  itemBuilder: (_, i) {
                    final f = candidates[i];
                    final name = (f['name'] ?? '').toString();
                    final id = (f['id'] ?? '').toString();
                    return ListTile(
                      leading: const Icon(Icons.person_add, color: _cyanAccent),
                      title: Text(
                        name,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      subtitle: Text(
                        id,
                        style: const TextStyle(color: Colors.white54, fontSize: 12),
                      ),
                      trailing: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _accentRed,
                        ),
                        onPressed: () async {
                          Navigator.pop(ctx);
                          await _toggleSosForFriendId(id, true);
                        },
                        child: const Text(
                          'تفعيل',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Future<void> _setRadarVisibilityMode(String mode) async {
    setState(() => _radarVisibilityMode = mode);
    await _saveIdentityLocal();
    await _syncWithFriendService();
    await _syncCloudIdentity({
      'radarVisibilityMode': _radarVisibilityMode,
      'allowedRadarFriendIds': _allowedRadarFriendIds,
    });

    if (mode == 'all') {
      _setFeedback('أنت الآن ظاهر على الرادار للجميع');
    } else if (mode == 'selected') {
      final count = _allowedRadarFriendIds.length;
      _setFeedback(
        count == 0
            ? 'اختر الأصدقاء المسموح لهم برؤيتك من شاشة الأصدقاء'
            : 'أنت ظاهر الآن لـ $count من أصدقائك فقط على الرادار',
      );
    } else {
      _setFeedback('تم إخفاؤك عن الجميع على الرادار');
    }
  }

  Future<void> _changeAvatar() async {
    if (_busy) return;
    try {
      final XFile? picked = await _picker.pickImage(
        source: ImageSource.gallery,
        imageQuality: 65,
        maxWidth: 512,
      );
      if (picked == null) return;
      final bytes = await picked.readAsBytes();
      final encoded = base64Encode(bytes);

      setState(() => _busy = true);
      _avatarBytes = bytes;
      _avatarBase64 = encoded;
      await _saveIdentityLocal();
      await _syncCloudIdentity({'avatarBase64': _avatarBase64});

      if (!mounted) return;
      setState(() => _busy = false);
      _setFeedback('تم تحديث صورة الملف الشخصي بنجاح');
    } catch (_) {
      if (!mounted) return;
      setState(() => _busy = false);
      _setFeedback('تعذر تغيير الصورة، حاول مرة أخرى', isError: true);
    }
  }

  Future<bool> _isNameTakenByOther(String newNormalized) async {
    if (newNormalized == _normalizedName) return false;
    try {
      final doc = await FirebaseFirestore.instance
          .collection('elnaseh_usernames')
          .doc(newNormalized)
          .get()
          .timeout(const Duration(seconds: 6));
      return doc.exists;
    } catch (_) {
      return false;
    }
  }

  Future<void> _openChangeNameDialog() async {
    final nameCtrl = TextEditingController(text: _displayName);
    String? err;
    bool savingName = false;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            backgroundColor: _cardDark,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            title: const Text(
              'تغيير اسم الحساب',
              style: TextStyle(color: Colors.white, fontSize: 16),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameCtrl,
                  autofocus: true,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    labelText: 'الاسم الجديد (غير مكرر)',
                    labelStyle: TextStyle(color: _cyanAccent),
                  ),
                ),
                if (err != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    err!,
                    style: const TextStyle(
                      color: Colors.redAccent,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: savingName ? null : () => Navigator.pop(ctx),
                child: const Text(
                  'إلغاء',
                  style: TextStyle(color: Colors.white54),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _royalBlue),
                onPressed: savingName
                    ? null
                    : () async {
                        final cleanName = nameCtrl.text.trim();
                        if (cleanName.length < 2) {
                          setLocal(() => err = 'اكتب اسماً لا يقل عن حرفين');
                          return;
                        }
                        final norm = _normalizeName(cleanName);
                        setLocal(() {
                          savingName = true;
                          err = null;
                        });

                        final taken = await _isNameTakenByOther(norm);
                        if (taken) {
                          setLocal(() {
                            savingName = false;
                            err = 'هذا الاسم محجوز مسبقاً، اختر اسماً آخر';
                          });
                          return;
                        }

                        final oldNorm = _normalizedName;
                        setState(() {
                          _displayName = cleanName;
                          _normalizedName = norm;
                        });

                        await _saveIdentityLocal();
                        await _syncWithFriendService();
                        await _syncCloudIdentity({
                          'displayName': cleanName,
                          'normalizedName': norm,
                          'userId': _userId,
                          'pinHash': _pinHash,
                          'pinSalt': _pinSalt,
                          'avatarBase64': _avatarBase64,
                          'radarVisibilityMode': _radarVisibilityMode,
                          'allowedRadarFriendIds': _allowedRadarFriendIds,
                          'sosFriendIds': _activeSosFriendIds,
                        });

                        if (oldNorm.isNotEmpty && oldNorm != norm) {
                          try {
                            await FirebaseFirestore.instance
                                .collection('elnaseh_usernames')
                                .doc(oldNorm)
                                .delete()
                                .timeout(const Duration(seconds: 5));
                          } catch (_) {}
                        }

                        if (ctx.mounted) Navigator.pop(ctx);
                        _setFeedback('تم تحديث اسم الحساب بنجاح');
                      },
                child: savingName
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : const Text(
                        'حفظ الاسم',
                        style: TextStyle(color: Colors.white),
                      ),
              ),
            ],
          ),
        ),
      ),
    );

    nameCtrl.dispose();
  }

  Future<void> _openChangePinDialog() async {
    final currentCtrl = TextEditingController(text: _accountPin);
    final newCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    bool hideCurrent = true;
    bool hideNew = true;
    bool hideConfirm = true;
    String? dialogError;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            backgroundColor: _cardDark,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            title: const Text(
              'تغيير الرقم السري للحساب',
              style: TextStyle(color: Colors.white, fontSize: 16),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: currentCtrl,
                    obscureText: hideCurrent,
                    style: const TextStyle(color: Colors.white),
                    decoration: InputDecoration(
                      labelText: 'الرقم السري الحالي',
                      labelStyle: const TextStyle(color: Colors.white60),
                      suffixIcon: IconButton(
                        icon: Icon(
                          hideCurrent ? Icons.visibility_off : Icons.visibility,
                          color: Colors.white54,
                        ),
                        onPressed: () =>
                            setLocal(() => hideCurrent = !hideCurrent),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: newCtrl,
                    obscureText: hideNew,
                    style: const TextStyle(color: Colors.white),
                    decoration: InputDecoration(
                      labelText: 'الرقم السري الجديد (حروف + أرقام، 6+)',
                      labelStyle: const TextStyle(color: _cyanAccent),
                      suffixIcon: IconButton(
                        icon: Icon(
                          hideNew ? Icons.visibility_off : Icons.visibility,
                          color: Colors.white54,
                        ),
                        onPressed: () => setLocal(() => hideNew = !hideNew),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: confirmCtrl,
                    obscureText: hideConfirm,
                    style: const TextStyle(color: Colors.white),
                    decoration: InputDecoration(
                      labelText: 'تأكيد الرقم السري الجديد',
                      labelStyle: const TextStyle(color: Colors.white60),
                      suffixIcon: IconButton(
                        icon: Icon(
                          hideConfirm ? Icons.visibility_off : Icons.visibility,
                          color: Colors.white54,
                        ),
                        onPressed: () =>
                            setLocal(() => hideConfirm = !hideConfirm),
                      ),
                    ),
                  ),
                  if (dialogError != null) ...[
                    const SizedBox(height: 10),
                    Text(
                      dialogError!,
                      style: const TextStyle(
                        color: Colors.redAccent,
                        fontSize: 12,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text(
                  'إلغاء',
                  style: TextStyle(color: Colors.white54),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _royalBlue),
                onPressed: () async {
                  final cur = currentCtrl.text.trim();
                  final nextPin = newCtrl.text.trim();
                  final conf = confirmCtrl.text.trim();

                  if (_pinHash.isNotEmpty && _pinSalt.isNotEmpty) {
                    if (_hashPin(cur, _pinSalt) != _pinHash) {
                      setLocal(
                        () => dialogError = 'الرقم السري الحالي غير صحيح',
                      );
                      return;
                    }
                  } else if (_accountPin.isNotEmpty && cur != _accountPin) {
                    setLocal(
                      () => dialogError = 'الرقم السري الحالي غير صحيح',
                    );
                    return;
                  }

                  final validationErr = _validateStrongPin(nextPin);
                  if (validationErr != null) {
                    setLocal(() => dialogError = validationErr);
                    return;
                  }

                  if (nextPin != conf) {
                    setLocal(
                      () => dialogError = 'تأكيد الرقم السري غير متطابق',
                    );
                    return;
                  }

                  final newSalt = _generateSecureSalt();
                  final newHash = _hashPin(nextPin, newSalt);

                  setState(() {
                    _accountPin = nextPin;
                    _pinSalt = newSalt;
                    _pinHash = newHash;
                  });

                  await _saveIdentityLocal();
                  await _syncCloudIdentity({
                    'pinHash': _pinHash,
                    'pinSalt': _pinSalt,
                  });

                  if (ctx.mounted) Navigator.pop(ctx);
                  _setFeedback('تم تحديث الرقم السري وحفظه بنجاح');
                },
                child: const Text(
                  'حفظ الرقم السري',
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    currentCtrl.dispose();
    newCtrl.dispose();
    confirmCtrl.dispose();
  }

  Future<void> _openFriendsScreen() async {
    _attachRequestsService();
    final updatedFriends = await Navigator.push<List>(
      context,
      MaterialPageRoute(
        builder: (_) => FriendsListScreen(
          myUserId: _userId,
          myDisplayName: _displayName,
          initialFriends: List.from(_friends),
          maxSosFriends: _maxSosFriends,
        ),
      ),
    );

    if (!mounted) return;
    _refreshPendingCount();

    if (updatedFriends != null) {
      int sosKept = 0;
      final sanitized = [];
      for (final item in updatedFriends) {
        if (item is Map) {
          final m = Map.from(item);
          final blocked = (m['blocked'] as bool?) ?? false;
          final wantsSos = (m['sosEnabled'] as bool?) ?? false;
          if (!blocked && wantsSos && sosKept < _maxSosFriends) {
            m['sosEnabled'] = true;
            sosKept++;
          } else {
            m['sosEnabled'] = false;
          }
          sanitized.add(m);
        }
      }

      setState(() => _friends = sanitized);
      await _saveFriendsLocal();
      _setFeedback('تم حفظ تحديثات الأصدقاء ونداء الاستغاثة');
    }
  }

  Widget _buildStatPill({
    required IconData icon,
    required String label,
    required Color color,
  }) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        color: _bgDark,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, color: color, size: 15),
          const SizedBox(width: 6),
          Text(
            label,
            style: TextStyle(
              color: color,
              fontSize: 11.5,
              fontWeight: FontWeight.bold,
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final allowedCount = _allowedRadarFriendIds.length;
    final sosFriends = _sosFriendsList;
    final sosCount = sosFriends.length;
    final radarColor = _radarVisibilityMode == 'none'
        ? Colors.amberAccent
        : _cyanAccent;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _surfaceDark,
          elevation: 0,
          title: const Text(
            'إدارة الحساب والصلاحيات',
            style: TextStyle(
              color: Colors.white,
              fontSize: 17,
              fontWeight: FontWeight.bold,
            ),
          ),
        ),
        body: _loading
            ? const Center(child: CircularProgressIndicator(color: _royalBlue))
            : ListView(
                padding: const EdgeInsets.all(16),
                children: [
                  Container(
                    padding: const EdgeInsets.all(18),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topRight,
                        end: Alignment.bottomLeft,
                        colors: [
                          _royalBlue.withValues(alpha: 0.16),
                          _cardDark,
                        ],
                      ),
                      borderRadius: BorderRadius.circular(20),
                      border: Border.all(
                        color: _cyanAccent.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            GestureDetector(
                              onTap: _changeAvatar,
                              child: Stack(
                                children: [
                                  Container(
                                    padding: const EdgeInsets.all(2.5),
                                    decoration: BoxDecoration(
                                      shape: BoxShape.circle,
                                      border: Border.all(
                                        color: _cyanAccent,
                                        width: 1.5,
                                      ),
                                    ),
                                    child: CircleAvatar(
                                      radius: 36,
                                      backgroundColor: _bgDark,
                                      backgroundImage: _avatarBytes != null
                                          ? MemoryImage(_avatarBytes!)
                                          : null,
                                      child: _avatarBytes == null
                                          ? const Icon(
                                              Icons.person,
                                              color: _cyanAccent,
                                              size: 36,
                                            )
                                          : null,
                                    ),
                                  ),
                                  Positioned(
                                    bottom: 0,
                                    left: 0,
                                    child: Container(
                                      width: 25,
                                      height: 25,
                                      decoration: const BoxDecoration(
                                        shape: BoxShape.circle,
                                        color: _royalBlue,
                                      ),
                                      child: const Icon(
                                        Icons.camera_alt,
                                        color: Colors.white,
                                        size: 13,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 14),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    _displayName.isNotEmpty
                                        ? _displayName
                                        : 'صاحب الحساب',
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 19,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  if (_userId.isNotEmpty) ...[
                                    const SizedBox(height: 6),
                                    GestureDetector(
                                      onTap: () {
                                        Clipboard.setData(
                                          ClipboardData(text: _userId),
                                        );
                                        _setFeedback('تم نسخ المعرّف: $_userId');
                                      },
                                      child: Container(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 10,
                                          vertical: 4,
                                        ),
                                        decoration: BoxDecoration(
                                          color: _bgDark,
                                          borderRadius: BorderRadius.circular(
                                            10,
                                          ),
                                          border: Border.all(
                                            color: Colors.white12,
                                          ),
                                        ),
                                        child: Row(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            const Icon(
                                              Icons.copy_rounded,
                                              color: _cyanAccent,
                                              size: 13,
                                            ),
                                            const SizedBox(width: 6),
                                            Text(
                                              _userId,
                                              style: const TextStyle(
                                                color: _cyanAccent,
                                                fontSize: 12,
                                                fontWeight: FontWeight.bold,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 10,
                          ),
                          decoration: BoxDecoration(
                            color: _bgDark,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(color: Colors.white12),
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Icons.key,
                                color: Colors.amberAccent,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _accountPin.isNotEmpty
                                      ? (_revealAccountPin
                                          ? 'الرقم السري للحساب: $_accountPin'
                                          : 'الرقم السري للحساب: ••••••')
                                      : 'الرقم السري للحساب: غير محفوظ محلياً بعد',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              if (_accountPin.isNotEmpty) ...[
                                IconButton(
                                  tooltip: _revealAccountPin ? 'إخفاء' : 'إظهار',
                                  icon: Icon(
                                    _revealAccountPin
                                        ? Icons.visibility_off
                                        : Icons.visibility,
                                    color: _cyanAccent,
                                    size: 20,
                                  ),
                                  onPressed: () => setState(
                                    () => _revealAccountPin = !_revealAccountPin,
                                  ),
                                ),
                                IconButton(
                                  tooltip: 'نسخ',
                                  icon: const Icon(
                                    Icons.copy,
                                    color: Colors.white70,
                                    size: 18,
                                  ),
                                  onPressed: () {
                                    Clipboard.setData(
                                      ClipboardData(text: _accountPin),
                                    );
                                    _setFeedback('تم نسخ الرقم السري للحساب');
                                  },
                                ),
                              ],
                              TextButton(
                                onPressed: _openChangePinDialog,
                                child: const Text(
                                  'تغيير',
                                  style: TextStyle(
                                    color: Colors.amberAccent,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(height: 14),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            _buildStatPill(
                              icon: Icons.radar,
                              label: 'الرادار: ${_radarModeLabel()}',
                              color: radarColor,
                            ),
                            _buildStatPill(
                              icon: Icons.people_alt_outlined,
                              label: 'الأصدقاء: ${_friends.length}',
                              color: Colors.lightGreenAccent,
                            ),
                            _buildStatPill(
                              icon: Icons.sos,
                              label: 'الاستغاثة: $sosCount/$_maxSosFriends',
                              color: Colors.redAccent,
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (_statusMessage != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 14,
                        vertical: 11,
                      ),
                      decoration: BoxDecoration(
                        color: (_statusIsError ? Colors.redAccent : Colors.green)
                            .withValues(alpha: 0.15),
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: (_statusIsError
                                  ? Colors.redAccent
                                  : Colors.greenAccent)
                              .withValues(alpha: 0.45),
                        ),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            _statusIsError
                                ? Icons.error_outline
                                : Icons.check_circle_outline,
                            color: _statusIsError
                                ? Colors.redAccent
                                : Colors.lightGreenAccent,
                            size: 18,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(
                              _statusMessage!,
                              style: TextStyle(
                                color: _statusIsError
                                    ? Colors.redAccent
                                    : Colors.lightGreenAccent,
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton.icon(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: _royalBlue,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 16,
                          vertical: 14,
                        ),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      onPressed: _openFriendsScreen,
                      icon: const Icon(Icons.people_alt, color: Colors.white),
                      label: Text(
                        _pendingRequestsCount > 0
                            ? 'فتح قائمة الأصدقاء (${_friends.length}) • طلبات جديدة ($_pendingRequestsCount)'
                            : 'فتح قائمة الأصدقاء (${_friends.length}) والطلبات',
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 14,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 18),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: _cardDark,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: Colors.redAccent.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            Expanded(
                              child: Text(
                                'أصدقاء نداء الاستغاثة (حتى $_maxSosFriends أصدقاء)',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: _accentRed,
                              ),
                              onPressed: _openPickSosFriendSheet,
                              icon: const Icon(
                                Icons.person_add_alt_1,
                                color: Colors.white,
                                size: 17,
                              ),
                              label: Text(
                                'إضافة ($sosCount/$_maxSosFriends)',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'مفعّل: $sosCount من $_maxSosFriends • يمكنك غلق أو فتح الميزة عن أي صديق (ولا يمكن إضافة شخص رقم 11)',
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 11.5,
                          ),
                        ),
                        const SizedBox(height: 10),
                        if (sosFriends.isEmpty)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: _bgDark,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Text(
                              'لم تقم باختيار أصدقاء بعد. اضغط إضافة لاختيار صديق من قائمة أصدقائك (بحد أقصى 10 أصدقاء)',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 12.5,
                              ),
                            ),
                          )
                        else
                          ...sosFriends.map((sf) {
                            final name = (sf['name'] ?? '').toString();
                            final id = (sf['id'] ?? '').toString();
                            return Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 8,
                              ),
                              decoration: BoxDecoration(
                                color: _bgDark,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: Colors.redAccent.withValues(alpha: 0.35),
                                ),
                              ),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.sos,
                                    color: Colors.redAccent,
                                    size: 20,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          name,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        Text(
                                          id,
                                          style: const TextStyle(
                                            color: Colors.white54,
                                            fontSize: 11.5,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  TextButton(
                                    onPressed: () => unawaited(
                                      _toggleSosForFriendId(id, false),
                                    ),
                                    child: const Text(
                                      'غلق الميزة',
                                      style: TextStyle(color: Colors.redAccent),
                                    ),
                                  ),
                                ],
                              ),
                            );
                          }),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  const Text(
                    'الظهور على الرادار والخصوصية',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    decoration: BoxDecoration(
                      color: _cardDark,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      children: [
                        RadioListTile<String>(
                          value: 'all',
                          groupValue: _radarVisibilityMode,
                          activeColor: _cyanAccent,
                          title: const Text(
                            'ظاهر للجميع',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: const Text(
                            'كل المستخدمين القريبين أو المقترنين يرونك',
                            style: TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                          ),
                          onChanged: (val) {
                            if (val != null) {
                              unawaited(_setRadarVisibilityMode(val));
                            }
                          },
                        ),
                        const Divider(color: Colors.white12, height: 1),
                        RadioListTile<String>(
                          value: 'selected',
                          groupValue: _radarVisibilityMode,
                          activeColor: _cyanAccent,
                          title: Text(
                            'أصدقاء محددون فقط ($allowedCount من ${_friends.length})',
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: const Text(
                            'يراك فقط الأصدقاء المفعّلون من شاشة الأصدقاء',
                            style: TextStyle(
                              color: _cyanAccent,
                              fontSize: 12,
                            ),
                          ),
                          onChanged: (val) {
                            if (val != null) {
                              unawaited(_setRadarVisibilityMode(val));
                            }
                          },
                        ),
                        const Divider(color: Colors.white12, height: 1),
                        RadioListTile<String>(
                          value: 'none',
                          groupValue: _radarVisibilityMode,
                          activeColor: Colors.amberAccent,
                          title: const Text(
                            'مخفي عن الجميع',
                            style: TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          subtitle: const Text(
                            'لا يظهر اسمك أو وجودك لأي شخص على الرادار',
                            style: TextStyle(
                              color: Colors.amberAccent,
                              fontSize: 12,
                            ),
                          ),
                          onChanged: (val) {
                            if (val != null) {
                              unawaited(_setRadarVisibilityMode(val));
                            }
                          },
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  const Text(
                    'صلاحيات الحساب والأمان',
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Container(
                    decoration: BoxDecoration(
                      color: _cardDark,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(color: Colors.white12),
                    ),
                    child: Column(
                      children: [
                        ListTile(
                          leading: const Icon(
                            Icons.photo_camera_outlined,
                            color: _cyanAccent,
                          ),
                          title: const Text(
                            'تغيير صورة الملف الشخصي',
                            style: TextStyle(color: Colors.white),
                          ),
                          trailing: const Icon(
                            Icons.chevron_left,
                            color: Colors.white54,
                          ),
                          onTap: _busy ? null : _changeAvatar,
                        ),
                        const Divider(color: Colors.white12, height: 1),
                        ListTile(
                          leading: const Icon(
                            Icons.badge_outlined,
                            color: Colors.lightGreenAccent,
                          ),
                          title: const Text(
                            'تغيير اسم الحساب',
                            style: TextStyle(color: Colors.white),
                          ),
                          trailing: const Icon(
                            Icons.chevron_left,
                            color: Colors.white54,
                          ),
                          onTap: _busy ? null : _openChangeNameDialog,
                        ),
                        const Divider(color: Colors.white12, height: 1),
                        ListTile(
                          leading: const Icon(
                            Icons.lock_reset,
                            color: Colors.amberAccent,
                          ),
                          title: const Text(
                            'تغيير الرقم السري',
                            style: TextStyle(color: Colors.white),
                          ),
                          trailing: const Icon(
                            Icons.chevron_left,
                            color: Colors.white54,
                          ),
                          onTap: _busy ? null : _openChangePinDialog,
                        ),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

class FriendsListScreen extends StatefulWidget {
  final String myUserId;
  final String myDisplayName;
  final List initialFriends;
  final int maxSosFriends;

  const FriendsListScreen({
    super.key,
    required this.myUserId,
    required this.myDisplayName,
    required this.initialFriends,
    this.maxSosFriends = 10,
  });

  @override
  State<FriendsListScreen> createState() => _FriendsListScreenState();
}

class _FriendsListScreenState extends State<FriendsListScreen> {
  static const Color _bgDark = Color(0xFF121212);
  static const Color _surfaceDark = Color(0xFF181818);
  static const Color _cardDark = Color(0xFF1E1E1E);
  static const Color _royalBlue = Color(0xFF1E88E5);
  static const Color _cyanAccent = Color(0xFF00E5FF);
  static const Color _accentRed = Color(0xFFFE2C55);

  final TextEditingController _searchCtrl = TextEditingController();
  late List _friends;
  List<FriendRequestItem> _incoming = [];
  StreamSubscription<void>? _requestsSub;
  String _query = '';
  String? _bannerText;
  bool _bannerError = false;

  @override
  void initState() {
    super.initState();
    _friends = List.from(widget.initialFriends);
    _reloadRequests();
    _requestsSub = FriendRequestsService.instance.onChanges.listen((_) {
      if (!mounted) return;
      _reloadRequests();
    });
  }

  @override
  void dispose() {
    _requestsSub?.cancel();
    _searchCtrl.dispose();
    super.dispose();
  }

  void _reloadRequests() {
    final list = FriendRequestsService.instance.incomingRequests
        .where((r) => r.status == FriendRequestStatus.pending)
        .toList();
    setState(() => _incoming = list);
  }

  void _showBanner(String text, {bool isError = false}) {
    setState(() {
      _bannerText = text;
      _bannerError = isError;
    });
  }

  int _countActiveSos({String? excludeId}) {
    int count = 0;
    for (final item in _friends) {
      if (item is! Map) continue;
      final blocked = (item['blocked'] as bool?) ?? false;
      final sosOn = (item['sosEnabled'] as bool?) ?? false;
      final id = (item['id'] ?? '').toString().trim().toUpperCase();
      if (excludeId != null && id == excludeId) continue;
      if (!blocked && sosOn && id.isNotEmpty) {
        count++;
        if (count >= widget.maxSosFriends) return widget.maxSosFriends;
      }
    }
    return count;
  }

  Future<void> _toggleSos(int index) async {
    if (index < 0 || index >= _friends.length) return;
    final cur = Map.from(_friends[index] as Map);
    final id = (cur['id'] ?? '').toString().trim().toUpperCase();
    final name = (cur['name'] ?? id).toString();
    final currentlyOn = (cur['sosEnabled'] as bool?) ?? false;

    if (!currentlyOn) {
      if ((cur['blocked'] as bool?) ?? false) {
        _showBanner(
          'ارفع الحظر عن $name أولاً لتفعيله في نداء الاستغاثة',
          isError: true,
        );
        return;
      }

      final activeOthers = _countActiveSos(excludeId: id);
      if (activeOthers >= widget.maxSosFriends) {
        _showBanner(
          'لا يمكن فتح الميزة للشخص الـ 11؛ الحد الأقصى ${widget.maxSosFriends} أصدقاء فقط',
          isError: true,
        );
        return;
      }
    }

    final nextState = !currentlyOn;
    cur['sosEnabled'] = nextState;
    setState(() => _friends[index] = cur);

    final total = _countActiveSos();
    _showBanner(
      nextState
          ? 'تم ربط $name بنداء الاستغاثة ($total من ${widget.maxSosFriends})'
          : 'تم إيقاف ربط $name بنداء الاستغاثة ($total من ${widget.maxSosFriends})',
    );
  }

  Future<void> _toggleRadar(int index) async {
    final cur = Map.from(_friends[index] as Map);
    if ((cur['blocked'] as bool?) ?? false) {
      _showBanner('ارفع الحظر عن الصديق أولاً لتفعيل ظهوره', isError: true);
      return;
    }
    final currentCanSee = (cur['canSeeMeOnRadar'] as bool?) ?? false;
    cur['canSeeMeOnRadar'] = !currentCanSee;
    setState(() => _friends[index] = cur);
    _showBanner(
      !currentCanSee
          ? 'تم السماح لـ ${cur['name']} برؤيتك على الرادار'
          : 'تم إخفاء ظهورك عن ${cur['name']} على الرادار',
    );
  }

  Future<void> _togglePin(int index) async {
    final cur = Map.from(_friends[index] as Map);
    cur['pinned'] = !((cur['pinned'] as bool?) ?? false);
    setState(() => _friends[index] = cur);
  }

  Future<void> _toggleBlock(int index) async {
    final cur = Map.from(_friends[index] as Map);
    final blocked = (cur['blocked'] as bool?) ?? false;
    cur['blocked'] = !blocked;
    if (!blocked) {
      cur['canSeeMeOnRadar'] = false;
      cur['sosEnabled'] = false;
    }
    setState(() => _friends[index] = cur);
    _showBanner(
      !blocked ? 'تم حظر ${cur['name']}' : 'تم رفع الحظر عن ${cur['name']}',
    );
  }

  Future<void> _removeFriend(int index) async {
    final cur = Map.from(_friends[index] as Map);
    final name = (cur['name'] ?? '').toString();
    setState(() => _friends.removeAt(index));
    _showBanner('تم إلغاء الصداقة مع $name');
  }

  Future?> _searchRealUser(String rawQuery) async {
    final q = rawQuery.trim();
    if (q.isEmpty) return null;
    final norm = q.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    final upper = q.toUpperCase();
    final myId = widget.myUserId.trim().toUpperCase();

    try {
      final byDoc = await FirebaseFirestore.instance
          .collection('elnaseh_usernames')
          .doc(norm)
          .get()
          .timeout(const Duration(seconds: 6));
      if (byDoc.exists && byDoc.data() != null) {
        final d = byDoc.data()!;
        final id = (d['userId'] ?? '').toString().trim().toUpperCase();
        final name = (d['displayName'] ?? q).toString().trim();
        if (id.isNotEmpty && id != myId) {
          return {'id': id, 'name': name.isNotEmpty ? name : id};
        }
      }

      final byId = await FirebaseFirestore.instance
          .collection('elnaseh_usernames')
          .where('userId', isEqualTo: upper)
          .limit(1)
          .get()
          .timeout(const Duration(seconds: 6));
      if (byId.docs.isNotEmpty) {
        final d = byId.docs.first.data();
        final id = (d['userId'] ?? '').toString().trim().toUpperCase();
        final name = (d['displayName'] ?? q).toString().trim();
        if (id.isNotEmpty && id != myId) {
          return {'id': id, 'name': name.isNotEmpty ? name : id};
        }
      }
    } catch (_) {}

    return null;
  }

  Future<void> _openSearchAndSendRequestDialog() async {
    final inputCtrl = TextEditingController();
    Map<String, String>? foundUser;
    bool searching = false;
    bool sending = false;
    String? err;

    await showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => Directionality(
          textDirection: TextDirection.rtl,
          child: AlertDialog(
            backgroundColor: _cardDark,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
            ),
            title: const Text(
              'بحث عن صديق وإرسال طلب',
              style: TextStyle(color: Colors.white, fontSize: 16),
            ),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: inputCtrl,
                  autofocus: true,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    labelText: 'الاسم أو المعرّف الحقيقي',
                    labelStyle: TextStyle(color: _cyanAccent),
                  ),
                ),
                const SizedBox(height: 10),
                SizedBox(
                  width: double.infinity,
                  child: OutlinedButton.icon(
                    onPressed: searching
                        ? null
                        : () async {
                            setLocal(() {
                              searching = true;
                              foundUser = null;
                              err = null;
                            });
                            final res = await _searchRealUser(inputCtrl.text);
                            setLocal(() {
                              searching = false;
                              foundUser = res;
                              if (res == null) {
                                err = 'لم يُعثر على حساب مسجل بهذا الاسم أو المعرّف';
                              }
                            });
                          },
                    icon: searching
                        ? const SizedBox(
                            width: 15,
                            height: 15,
                            child: CircularProgressIndicator(
                              strokeWidth: 2,
                              color: _cyanAccent,
                            ),
                          )
                        : const Icon(Icons.search, color: _cyanAccent),
                    label: const Text(
                      'بحث عن الحساب',
                      style: TextStyle(color: _cyanAccent),
                    ),
                  ),
                ),
                if (foundUser != null) ...[
                  const SizedBox(height: 10),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(10),
                    decoration: BoxDecoration(
                      color: _bgDark,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: Colors.lightGreenAccent.withValues(alpha: 0.4),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          foundUser!['name'] ?? '',
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        Text(
                          foundUser!['id'] ?? '',
                          style: const TextStyle(
                            color: _cyanAccent,
                            fontSize: 12,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (err != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    err!,
                    style: const TextStyle(
                      color: Colors.redAccent,
                      fontSize: 12,
                    ),
                  ),
                ],
              ],
            ),
            actions: [
              TextButton(
                onPressed: sending ? null : () => Navigator.pop(ctx),
                child: const Text(
                  'إلغاء',
                  style: TextStyle(color: Colors.white54),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _accentRed),
                onPressed: (foundUser == null || sending)
                    ? null
                    : () async {
                        setLocal(() => sending = true);
                        await FriendRequestsService.instance.sendFriendRequest(
                          targetUserId: foundUser!['id']!,
                          suggestedName: foundUser!['name']!,
                        );
                        if (ctx.mounted) Navigator.pop(ctx);
                        _showBanner(
                          'تم إرسال طلب الصداقة إلى ${foundUser!['name']} بانتظار موافقته',
                        );
                      },
                child: const Text(
                  'إرسال طلب صداقة',
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    inputCtrl.dispose();
  }

  Future<void> _acceptRequest(FriendRequestItem req) async {
    await FriendRequestsService.instance.acceptRequest(req);
    final id = req.fromUserId.trim().toUpperCase();
    final name = req.fromUserName.trim().isNotEmpty ? req.fromUserName.trim() : id;

    final exists = _friends.any(
      (f) => f is Map && (f['id'] ?? '').toString().trim().toUpperCase() == id,
    );
    if (!exists && id.isNotEmpty) {
      setState(() {
        _friends.add({
          'id': id,
          'name': name,
          'blocked': false,
          'pinned': false,
          'canSeeMeOnRadar': true,
          'sosEnabled': false,
        });
      });
    }
    _reloadRequests();
    _showBanner('تم قبول طلب الصداقة من $name');
  }

  Future<void> _rejectRequest(FriendRequestItem req) async {
    await FriendRequestsService.instance.rejectRequest(req);
    _reloadRequests();
    _showBanner('تم رفض طلب الصداقة من ${req.fromUserName}');
  }

  List get _filtered {
    final q = _query.trim().toLowerCase();
    if (q.isEmpty) return _friends;
    return _friends.where((f) {
      if (f is! Map) return false;
      final n = (f['name'] ?? '').toString().toLowerCase();
      final id = (f['id'] ?? '').toString().toLowerCase();
      return n.contains(q) || id.contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final list = _filtered;
    final sosCount = _countActiveSos();

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _surfaceDark,
          elevation: 0,
          leading: IconButton(
            icon: const Icon(Icons.arrow_forward, color: Colors.white),
            onPressed: () => Navigator.pop(context, _friends),
          ),
          title: Text(
            'الأصدقاء (${_friends.length}) • الاستغاثة $sosCount/${widget.maxSosFriends}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15.5,
              fontWeight: FontWeight.bold,
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: _openSearchAndSendRequestDialog,
              icon: const Icon(Icons.person_search, color: _cyanAccent, size: 18),
              label: const Text(
                'بحث وطلب',
                style: TextStyle(color: _cyanAccent, fontWeight: FontWeight.bold),
              ),
            ),
          ],
        ),
        body: ListView(
          padding: const EdgeInsets.all(14),
          children: [
            if (_bannerText != null) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: (_bannerError ? Colors.redAccent : Colors.green)
                      .withValues(alpha: 0.15),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: (_bannerError
                            ? Colors.redAccent
                            : Colors.greenAccent)
                        .withValues(alpha: 0.45),
                  ),
                ),
                child: Text(
                  _bannerText!,
                  style: TextStyle(
                    color: _bannerError
                        ? Colors.redAccent
                        : Colors.lightGreenAccent,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
            if (_incoming.isNotEmpty) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 14),
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: _cardDark,
                  borderRadius: BorderRadius.circular(16),
                  border: Border.all(color: _cyanAccent.withValues(alpha: 0.4)),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'طلبات الصداقة الواردة (${_incoming.length})',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ..._incoming.map(
                      (req) => Container(
                        margin: const EdgeInsets.only(bottom: 8),
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: _bgDark,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    req.fromUserName,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                  Text(
                                    req.fromUserId,
                                    style: const TextStyle(
                                      color: _cyanAccent,
                                      fontSize: 12,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            TextButton(
                              onPressed: () => unawaited(_rejectRequest(req)),
                              child: const Text(
                                'رفض',
                                style: TextStyle(color: Colors.redAccent),
                              ),
                            ),
                            ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: _royalBlue,
                              ),
                              onPressed: () => unawaited(_acceptRequest(req)),
                              child: const Text(
                                'قبول',
                                style: TextStyle(color: Colors.white),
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
            TextField(
              controller: _searchCtrl,
              style: const TextStyle(color: Colors.white, fontSize: 13),
              onChanged: (v) => setState(() => _query = v),
              decoration: InputDecoration(
                hintText: 'ابحث في أصدقائك بالاسم أو المعرّف...',
                hintStyle: const TextStyle(color: Colors.white38),
                prefixIcon: const Icon(Icons.search, color: Colors.white54),
                filled: true,
                fillColor: _cardDark,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(14),
                  borderSide: BorderSide.none,
                ),
              ),
            ),
            const SizedBox(height: 12),
            if (list.isEmpty)
              Container(
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: _cardDark,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: const Center(
                  child: Text(
                    'لا يوجد أصدقاء بعد؛ اضغط "بحث وطلب" لإرسال طلب لصديق يملك حساباً',
                    style: TextStyle(color: Colors.white54, fontSize: 13),
                  ),
                ),
              )
            else
              ...List.generate(list.length, (i) {
                final f = list[i] as Map;
                final actualIndex = _friends.indexOf(f);
                final name = (f['name'] ?? '').toString();
                final id = (f['id'] ?? '').toString();
                final blocked = (f['blocked'] as bool?) ?? false;
                final pinned = (f['pinned'] as bool?) ?? false;
                final canSee =
                    !blocked && ((f['canSeeMeOnRadar'] as bool?) ?? false);
                final sosOn = !blocked && ((f['sosEnabled'] as bool?) ?? false);

                return Container(
                  margin: const EdgeInsets.only(bottom: 8),
                  decoration: BoxDecoration(
                    color: _cardDark,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: sosOn
                          ? Colors.redAccent.withValues(alpha: 0.45)
                          : Colors.white10,
                    ),
                  ),
                  child: ListTile(
                    title: Row(
                      children: [
                        if (pinned) ...[
                          const Icon(
                            Icons.push_pin,
                            color: Colors.amberAccent,
                            size: 14,
                          ),
                          const SizedBox(width: 4),
                        ],
                        Expanded(
                          child: Text(
                            name,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.bold,
                            ),
                          ),
                        ),
                      ],
                    ),
                    subtitle: Text(
                      blocked
                          ? '$id • محظور'
                          : '$id • ${sosOn ? "مرتبط بالاستغاثة" : "غير مرتبط"}',
                      style: TextStyle(
                        color: blocked
                            ? Colors.redAccent
                            : (sosOn ? Colors.redAccent : Colors.white54),
                        fontSize: 12,
                      ),
                    ),
                    trailing: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        IconButton(
                          tooltip: sosOn
                              ? 'إغلاق نداء الاستغاثة لهذا الصديق'
                              : 'فتح نداء الاستغاثة لهذا الصديق (حد أقصى 10)',
                          icon: Icon(
                            sosOn ? Icons.sos : Icons.sos_outlined,
                            color: sosOn ? _accentRed : Colors.white38,
                          ),
                          onPressed: actualIndex >= 0
                              ? () => unawaited(_toggleSos(actualIndex))
                              : null,
                        ),
                        IconButton(
                          tooltip: canSee
                              ? 'إخفاء ظهوري عنه على الرادار'
                              : 'السماح له برؤيتي على الرادار',
                          icon: Icon(
                            canSee ? Icons.visibility : Icons.visibility_off,
                            color: canSee
                                ? Colors.lightGreenAccent
                                : Colors.white38,
                          ),
                          onPressed: actualIndex >= 0
                              ? () => unawaited(_toggleRadar(actualIndex))
                              : null,
                        ),
                        IconButton(
                          tooltip: pinned ? 'إلغاء التثبيت' : 'تثبيت',
                          icon: Icon(
                            pinned ? Icons.push_pin : Icons.push_pin_outlined,
                            color: _cyanAccent,
                          ),
                          onPressed: actualIndex >= 0
                              ? () => unawaited(_togglePin(actualIndex))
                              : null,
                        ),
                        IconButton(
                          tooltip: blocked ? 'فك الحظر' : 'حظر',
                          icon: Icon(
                            blocked ? Icons.lock_open : Icons.block,
                            color: Colors.amberAccent,
                          ),
                          onPressed: actualIndex >= 0
                              ? () => unawaited(_toggleBlock(actualIndex))
                              : null,
                        ),
                        IconButton(
                          tooltip: 'إلغاء الصداقة',
                          icon: const Icon(
                            Icons.delete_outline,
                            color: Colors.redAccent,
                          ),
                          onPressed: actualIndex >= 0
                              ? () => unawaited(_removeFriend(actualIndex))
                              : null,
                        ),
                      ],
                    ),
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}
