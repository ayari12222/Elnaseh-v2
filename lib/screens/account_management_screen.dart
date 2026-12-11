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

  final ImagePicker _picker = ImagePicker();
  final TextEditingController _searchFriendsCtrl = TextEditingController();
  final Random _secureRandom = Random.secure();

  Map _identityData = {};
  String _displayName = '';
  String _normalizedName = '';
  String _userId = '';
  String _pinHash = '';
  String _pinSalt = '';
  String _avatarBase64 = '';
  Uint8List? _avatarBytes;

  String _radarVisibilityMode = 'all';

  List _friends = [];
  String _friendSearchQuery = '';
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
    _loadAccountAndFriends();
  }

  @override
  void dispose() {
    _searchFriendsCtrl.dispose();
    super.dispose();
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
            for (final e in fDecoded) {
              if (e is Map) {
                final map = Map.from(e);
                map.putIfAbsent('canSeeMeOnRadar', () => true);
                loaded.add(map);
              }
            }
            _friends = loaded;
            _sortFriends();
          }
        }
      }
    } catch (_) {}

    await _syncWithFriendService();

    if (mounted) {
      setState(() => _loading = false);
    }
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
        'pinHash': _pinHash,
        'pinSalt': _pinSalt,
        'avatarBase64': _avatarBase64,
        'radarVisible': isVisible,
        'radarVisibilityMode': _radarVisibilityMode,
        'allowedRadarFriendIds': allowedIds,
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
    });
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
            ? 'اختر الأصدقاء المسموح لهم برؤيتك من القائمة بالأسفل'
            : 'أنت ظاهر الآن لـ $count من أصدقائك فقط على الرادار',
      );
    } else {
      _setFeedback('تم إخفاؤك عن الجميع على الرادار');
    }
  }

  Future<void> _toggleFriendRadarVisibility(int index) async {
    final cur = Map.from(_friends[index] as Map);
    if ((cur['blocked'] as bool?) ?? false) {
      _setFeedback('ارفع الحظر عن الصديق أولاً لتفعيل ظهوره', isError: true);
      return;
    }
    final currentCanSee = (cur['canSeeMeOnRadar'] as bool?) ?? false;
    cur['canSeeMeOnRadar'] = !currentCanSee;

    setState(() {
      _friends[index] = cur;
      if (!currentCanSee && _radarVisibilityMode != 'selected') {
        _radarVisibilityMode = 'selected';
      }
    });

    await _saveFriendsLocal();
    final count = _allowedRadarFriendIds.length;
    _setFeedback(
      !currentCanSee
          ? 'تم السماح لـ ${cur['name']} برؤيتك على الرادار ($count من ${_friends.length})'
          : 'تم إخفاء ظهورك عن ${cur['name']} على الرادار ($count من ${_friends.length})',
    );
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
    final currentCtrl = TextEditingController();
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
              'تغيير الرمز السري',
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
                      labelText: 'الرمز السري الحالي',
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
                      labelText: 'الرمز السري الجديد (حروف + أرقام، 6+)',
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
                      labelText: 'تأكيد الرمز السري الجديد',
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
                        () => dialogError = 'الرمز السري الحالي غير صحيح',
                      );
                      return;
                    }
                  }

                  final validationErr = _validateStrongPin(nextPin);
                  if (validationErr != null) {
                    setLocal(() => dialogError = validationErr);
                    return;
                  }

                  if (nextPin != conf) {
                    setLocal(
                      () => dialogError = 'تأكيد الرمز السري غير متطابق',
                    );
                    return;
                  }

                  final newSalt = _generateSecureSalt();
                  final newHash = _hashPin(nextPin, newSalt);

                  setState(() {
                    _pinSalt = newSalt;
                    _pinHash = newHash;
                  });

                  await _saveIdentityLocal();
                  await _syncCloudIdentity({
                    'pinHash': _pinHash,
                    'pinSalt': _pinSalt,
                  });

                  if (ctx.mounted) Navigator.pop(ctx);
                  _setFeedback('تم تغيير الرمز السري بنجاح');
                },
                child: const Text(
                  'حفظ الرمز',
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

  Future<void> _openAddFriendDialog() async {
    final nameCtrl = TextEditingController();
    final idCtrl = TextEditingController();
    bool allowRadar = true;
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
              'إضافة صديق',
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
                    labelText: 'اسم الصديق',
                    labelStyle: TextStyle(color: _cyanAccent),
                  ),
                ),
                const SizedBox(height: 10),
                TextField(
                  controller: idCtrl,
                  style: const TextStyle(color: Colors.white),
                  decoration: const InputDecoration(
                    labelText: 'المعرّف (مثل NS-1234)',
                    labelStyle: TextStyle(color: Colors.white60),
                  ),
                ),
                const SizedBox(height: 8),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  value: allowRadar,
                  activeColor: _cyanAccent,
                  title: const Text(
                    'السماح له برؤيتي على الرادار',
                    style: TextStyle(color: Colors.white, fontSize: 13),
                  ),
                  onChanged: (v) => setLocal(() => allowRadar = v),
                ),
                if (err != null) ...[
                  const SizedBox(height: 6),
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
                onPressed: () => Navigator.pop(ctx),
                child: const Text(
                  'إلغاء',
                  style: TextStyle(color: Colors.white54),
                ),
              ),
              ElevatedButton(
                style: ElevatedButton.styleFrom(backgroundColor: _accentRed),
                onPressed: () async {
                  final n = nameCtrl.text.trim();
                  if (n.isEmpty) {
                    setLocal(() => err = 'اكتب اسم الصديق أولاً');
                    return;
                  }
                  final suffix = _secureRandom.nextInt(9000) + 1000;
                  final friendId = idCtrl.text.trim().isNotEmpty
                      ? idCtrl.text.trim().toUpperCase()
                      : 'FR-$suffix';

                  setState(() {
                    _friends.add({
                      'id': friendId,
                      'name': n,
                      'blocked': false,
                      'pinned': false,
                      'canSeeMeOnRadar': allowRadar,
                    });
                    _sortFriends();
                  });
                  await _saveFriendsLocal();
                  if (ctx.mounted) Navigator.pop(ctx);
                  _setFeedback('تمت إضافة $n إلى قائمة الأصدقاء');
                },
                child: const Text(
                  'إضافة',
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    nameCtrl.dispose();
    idCtrl.dispose();
  }

  Future<void> _toggleFriendPin(int index) async {
    final cur = Map.from(_friends[index] as Map);
    final isPinned = (cur['pinned'] as bool?) ?? false;
    cur['pinned'] = !isPinned;
    setState(() {
      _friends[index] = cur;
      _sortFriends();
    });
    await _saveFriendsLocal();
    _setFeedback(
      !isPinned
          ? 'تم تثبيت ${cur['name']} في الأعلى'
          : 'تم إلغاء تثبيت ${cur['name']}',
    );
  }

  Future<void> _toggleFriendBlock(int index) async {
    final cur = Map.from(_friends[index] as Map);
    final isBlocked = (cur['blocked'] as bool?) ?? false;
    cur['blocked'] = !isBlocked;
    if (!isBlocked) {
      cur['canSeeMeOnRadar'] = false;
    }
    setState(() {
      _friends[index] = cur;
      _sortFriends();
    });
    await _saveFriendsLocal();
    _setFeedback(
      !isBlocked
          ? 'تم حظر ${cur['name']} وإخفاء ظهورك عنه'
          : 'تم رفع الحظر عن ${cur['name']}',
    );
  }

  Future<void> _removeFriend(int index) async {
    final map = _friends[index] is Map ? _friends[index] as Map : const {};
    final removedName = (map['name'] ?? '').toString();
    setState(() => _friends.removeAt(index));
    await _saveFriendsLocal();
    _setFeedback('تمت إزالة $removedName من الأصدقاء');
  }

  List get _filteredFriends {
    final q = _friendSearchQuery.trim().toLowerCase();
    if (q.isEmpty) return _friends;
    final result = [];
    for (final f in _friends) {
      if (f is Map) {
        final name = (f['name'] ?? '').toString().toLowerCase();
        final id = (f['id'] ?? '').toString().toLowerCase();
        if (name.contains(q) || id.contains(q)) {
          result.add(f);
        }
      }
    }
    return result;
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
    final visibleFriends = _filteredFriends;
    final allowedCount = _allowedRadarFriendIds.length;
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
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withValues(alpha: 0.35),
                          blurRadius: 14,
                          offset: const Offset(0, 6),
                        ),
                      ],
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
                              label:
                                  'الأصدقاء: $allowedCount/${_friends.length}',
                              color: Colors.lightGreenAccent,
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
                            'يراك فقط الأصدقاء المفعّلة لهم أيقونة العين بالأسفل',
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
                          subtitle: const Text(
                            'اختيار صورة جديدة من الهاتف وتحديثها',
                            style: TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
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
                          subtitle: const Text(
                            'تحديث الاسم الفريد وحجزه بدلاً من السابق',
                            style: TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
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
                            'تغيير الرمز السري',
                            style: TextStyle(color: Colors.white),
                          ),
                          subtitle: const Text(
                            'تحديث الرمز السري القوي وحفظ التشفير',
                            style: TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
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
                  const SizedBox(height: 22),
                  Container(
                    padding: const EdgeInsets.all(14),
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
                            Expanded(
                              child: Text(
                                'قائمة الأصدقاء ($allowedCount ظاهر من ${_friends.length})',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            TextButton.icon(
                              onPressed: _openAddFriendDialog,
                              icon: const Icon(
                                Icons.person_add,
                                color: _accentRed,
                                size: 18,
                              ),
                              label: const Text(
                                'إضافة صديق',
                                style: TextStyle(
                                  color: _accentRed,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if (_friends.isNotEmpty) ...[
                          const SizedBox(height: 8),
                          TextField(
                            controller: _searchFriendsCtrl,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                            onChanged: (val) =>
                                setState(() => _friendSearchQuery = val),
                            decoration: InputDecoration(
                              hintText: 'ابحث باسم الصديق أو المعرّف...',
                              hintStyle: const TextStyle(color: Colors.white38),
                              prefixIcon: const Icon(
                                Icons.search,
                                color: Colors.white54,
                                size: 20,
                              ),
                              filled: true,
                              fillColor: _bgDark,
                              contentPadding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 10,
                              ),
                              border: OutlineInputBorder(
                                borderRadius: BorderRadius.circular(12),
                                borderSide: BorderSide.none,
                              ),
                            ),
                          ),
                        ],
                        const SizedBox(height: 10),
                        if (visibleFriends.isEmpty)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(18),
                            decoration: BoxDecoration(
                              color: _bgDark,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: Center(
                              child: Text(
                                _friends.isEmpty
                                    ? 'لا يوجد أصدقاء مضافون بعد، اضغط "إضافة صديق" للبدء'
                                    : 'لا توجد نتائج مطابقة للبحث',
                                style: const TextStyle(
                                  color: Colors.white54,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          )
                        else
                          ...List.generate(visibleFriends.length, (i) {
                            final f = visibleFriends[i] as Map;
                            final actualIndex = _friends.indexOf(f);
                            final name = (f['name'] ?? '').toString();
                            final id = (f['id'] ?? '').toString();
                            final blocked = (f['blocked'] as bool?) ?? false;
                            final pinned = (f['pinned'] as bool?) ?? false;
                            final canSeeMe = !blocked &&
                                ((f['canSeeMeOnRadar'] as bool?) ?? false);

                            return Container(
                              margin: const EdgeInsets.only(bottom: 8),
                              decoration: BoxDecoration(
                                color: _bgDark,
                                borderRadius: BorderRadius.circular(14),
                                border: Border.all(
                                  color: pinned
                                      ? Colors.amberAccent.withValues(
                                          alpha: 0.4,
                                        )
                                      : Colors.white10,
                                ),
                              ),
                              child: ListTile(
                                leading: CircleAvatar(
                                  backgroundColor: blocked
                                      ? Colors.redAccent.withValues(alpha: 0.2)
                                      : (canSeeMe
                                          ? _cyanAccent.withValues(alpha: 0.2)
                                          : Colors.white10),
                                  child: Icon(
                                    blocked ? Icons.block : Icons.person,
                                    color: blocked
                                        ? Colors.redAccent
                                        : (canSeeMe
                                            ? _cyanAccent
                                            : Colors.white54),
                                  ),
                                ),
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
                                        style: TextStyle(
                                          color: blocked
                                              ? Colors.white54
                                              : Colors.white,
                                          fontWeight: FontWeight.bold,
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                subtitle: Text(
                                  blocked
                                      ? '$id • محظور'
                                      : (canSeeMe
                                          ? '$id • يراك على الرادار'
                                          : '$id • مخفي عنه على الرادار'),
                                  style: TextStyle(
                                    color: blocked
                                        ? Colors.redAccent
                                        : (canSeeMe
                                            ? Colors.lightGreenAccent
                                            : Colors.white54),
                                    fontSize: 12,
                                  ),
                                ),
                                trailing: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    IconButton(
                                      tooltip: canSeeMe
                                          ? 'إخفاء ظهوري عنه على الرادار'
                                          : 'السماح له برؤيتي على الرادار',
                                      icon: Icon(
                                        canSeeMe
                                            ? Icons.visibility
                                            : Icons.visibility_off,
                                        color: canSeeMe
                                            ? Colors.lightGreenAccent
                                            : Colors.white38,
                                      ),
                                      onPressed: actualIndex >= 0
                                          ? () => _toggleFriendRadarVisibility(
                                              actualIndex,
                                            )
                                          : null,
                                    ),
                                    IconButton(
                                      tooltip:
                                          pinned ? 'إلغاء التثبيت' : 'تثبيت',
                                      icon: Icon(
                                        pinned
                                            ? Icons.push_pin
                                            : Icons.push_pin_outlined,
                                        color: _cyanAccent,
                                      ),
                                      onPressed: actualIndex >= 0
                                          ? () => _toggleFriendPin(actualIndex)
                                          : null,
                                    ),
                                    IconButton(
                                      tooltip: blocked ? 'فك الحظر' : 'حظر',
                                      icon: Icon(
                                        blocked ? Icons.lock_open : Icons.block,
                                        color: Colors.amberAccent,
                                      ),
                                      onPressed: actualIndex >= 0
                                          ? () =>
                                              _toggleFriendBlock(actualIndex)
                                          : null,
                                    ),
                                    IconButton(
                                      tooltip: 'إزالة',
                                      icon: const Icon(
                                        Icons.delete_outline,
                                        color: Colors.redAccent,
                                      ),
                                      onPressed: actualIndex >= 0
                                          ? () => _removeFriend(actualIndex)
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
                ],
              ),
      ),
    );
  }
}
