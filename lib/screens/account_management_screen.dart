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

class MeshSearchNormalizer {
  static final RegExp _diacriticsRegex = RegExp(
    r'[\u064B-\u065F\u0670\u06D6-\u06ED]',
  );

  static String normalize(String input) {
    return input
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
        .replaceAll(RegExp(r'[^a-z0-9\u0600-\u06FF\s-]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
  }

  static int rankMatch({
    required String query,
    required String name,
    required String id,
  }) {
    final q = normalize(query);
    if (q.isEmpty) return 0;

    final n = normalize(name);
    final i = normalize(id);

    if (n == q || i == q) return 400;
    if (n.startsWith(q) || i.startsWith(q)) return 300;
    if (n.contains(' $q') || n.contains(q) || i.contains(q)) return 200;
    return -1;
  }
}

class AccountManagementScreen extends StatefulWidget {
  final String? initialOpenedPin;

  const AccountManagementScreen({
    super.key,
    this.initialOpenedPin,
  });

  @override
  State<AccountManagementScreen> createState() => _AccountManagementScreenState();
}

class _AccountManagementScreenState extends State<AccountManagementScreen> {
  static const Color _bgDark = Color(0xFF121212);
  static const Color _surfaceDark = Color(0xFF181818);
  static const Color _cardDark = Color(0xFF1E1E1E);
  static const Color _royalBlue = Color(0xFF1E88E5);
  static const Color _cyanAccent = Color(0xFF00E5FF);
  static const Color _accentRed = Color(0xFFFE2C55);
  static const int _maxDdmFriends = 10;

  final ImagePicker _picker = ImagePicker();
  final Random _secureRandom = Random.secure();
  final TextEditingController _userSearchCtrl = TextEditingController();
  final TextEditingController _friendSearchCtrl = TextEditingController();

  Map<String, dynamic> _identityData = {};
  String _displayName = '';
  String _normalizedName = '';
  String _userId = '';
  bool _hasPinConfigured = false;
  String _pinHash = '';
  String _pinSalt = '';
  String _avatarBase64 = '';
  Uint8List? _avatarBytes;

  String _radarVisibilityMode = 'all';
  List> _friends = [];
  int _pendingRequestsCount = 0;
  StreamSubscription? _requestsSub;

  bool _loading = true;
  bool _busy = false;
  bool _userSearching = false;
  String _friendSearchQuery = '';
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
    final opened = (widget.initialOpenedPin ?? '').trim();
    if (opened.isNotEmpty && _validateStrongPin(opened) == null) {
      _pinSalt = _generateSecureSalt();
      _pinHash = _hashPin(opened, _pinSalt);
      _hasPinConfigured = true;
    }
    _requestsSub = FriendRequestsService.instance.onChanges.listen((_) {
      if (!mounted) return;
      _refreshPendingCount();
    });
    _loadAccountAndFriends();
  }

  @override
  void dispose() {
    _requestsSub?.cancel();
    _userSearchCtrl.dispose();
    _friendSearchCtrl.dispose();
    super.dispose();
  }

  void _refreshPendingCount() {
    final count = FriendRequestsService.instance.incomingRequests
        .where((r) => r.status == FriendRequestStatus.pending)
        .length;
    setState(() => _pendingRequestsCount = count);
  }

  void _attachRequestsService() {
    final effectiveId = _userId.trim().toUpperCase();
    final effectiveName = _displayName.trim();
    if (effectiveId.isEmpty && effectiveName.isEmpty) return;

    FriendRequestsService.instance.attachToMesh(
      UserAccount(
        userId: effectiveId.isNotEmpty ? effectiveId : 'ACCOUNT',
        displayName: effectiveName.isNotEmpty ? effectiveName : effectiveId,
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

  String _normalizeName(String name) => MeshSearchNormalizer.normalize(name);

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

  bool _isBlockedById(String id) {
    final cleanId = id.trim().toUpperCase();
    if (cleanId.isEmpty) return false;
    return _friends.any(
      (f) =>
          (f['id'] ?? '').toString().trim().toUpperCase() == cleanId &&
          ((f['blocked'] as bool?) ?? false),
    );
  }

  List> get _blockedFriendsList {
    return _friends
        .where((f) => ((f['blocked'] as bool?) ?? false))
        .map((f) => Map<String, dynamic>.from(f))
        .toList();
  }

  List<String> get _blockedFriendIds {
    return _blockedFriendsList
        .map((m) => (m['id'] ?? '').toString().trim().toUpperCase())
        .where((id) => id.isNotEmpty)
        .toList();
  }

  List<String> get _allowedRadarFriendIds {
    final result = <String>[];
    for (final item in _friends) {
      final blocked = (item['blocked'] as bool?) ?? false;
      final canSee = (item['canSeeMeOnRadar'] as bool?) ?? false;
      final id = (item['id'] ?? '').toString().trim().toUpperCase();
      if (!blocked && canSee && id.isNotEmpty) {
        result.add(id);
      }
    }
    return result;
  }

  List> get _sosFriendsList {
    final list = >[];
    for (final item in _friends) {
      final blocked = (item['blocked'] as bool?) ?? false;
      final sosOn = (item['sosEnabled'] as bool?) ?? false;
      final id = (item['id'] ?? '').toString().trim().toUpperCase();
      if (!blocked && sosOn && id.isNotEmpty) {
        list.add(Map<String, dynamic>.from(item));
      }
    }
    return list;
  }

  List> get _ddmFriendsList {
    final list = >[];
    for (final item in _friends) {
      final blocked = (item['blocked'] as bool?) ?? false;
      final ddmOn = (item['deadManSwitchEnabled'] as bool?) ?? false;
      final id = (item['id'] ?? '').toString().trim().toUpperCase();
      if (!blocked && ddmOn && id.isNotEmpty && list.length < _maxDdmFriends) {
        list.add(Map<String, dynamic>.from(item));
      }
    }
    return list;
  }

  int get _activeSosCount => _sosFriendsList.length;

  int get _activeDdmCount => _ddmFriendsList.length;

  List<String> get _activeSosFriendIds => _sosFriendsList
      .map((m) => (m['id'] ?? '').toString().trim().toUpperCase())
      .where((id) => id.isNotEmpty)
      .toList();

  List<String> get _activeDdmFriendIds => _ddmFriendsList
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
      final effectiveId = _userId.trim().toUpperCase();
      final effectiveName = _displayName.trim();

      if (effectiveId.isNotEmpty || effectiveName.isNotEmpty) {
        syncSvc.updateAccountIdentity(
          accountId: effectiveId.isNotEmpty ? effectiveId : effectiveName,
          accountName:
              effectiveName.isNotEmpty ? effectiveName : effectiveId,
        );
      }

      final items = >[];
      for (final item in _friends) {
        final id = (item['id'] ?? '').toString().trim().toUpperCase();
        if (id.isEmpty) continue;
        final name = (item['name'] ?? id).toString().trim();
        final blocked = (item['blocked'] as bool?) ?? false;
        final canSee = !blocked && ((item['canSeeMeOnRadar'] as bool?) ?? false);
        final visibleNow = blocked
            ? false
            : (_radarVisibilityMode == 'none'
                ? false
                : (_radarVisibilityMode == 'all' ? true : canSee));

        items.add({
          'id': id,
          'name': name.isEmpty ? id : name,
          'blocked': blocked,
          'mutualBlock': blocked,
          'radarVisible': visibleNow,
          'friendAllowedMe': !blocked,
          'deadManSwitchEnabled':
              !blocked && ((item['deadManSwitchEnabled'] as bool?) ?? false),
          'sosEnabled': !blocked && ((item['sosEnabled'] as bool?) ?? false),
        });
      }

      await syncSvc.syncFriendsToRadar(
        externalFriends: items.isEmpty ? null : items,
      );
    } catch (_) {}
  }

  void _sortFriends() {
    _friends.sort((a, b) {
      final aBlocked = (a['blocked'] as bool?) ?? false;
      final bBlocked = (b['blocked'] as bool?) ?? false;
      if (aBlocked != bBlocked) {
        return aBlocked ? 1 : -1;
      }

      final aPinned = (a['pinned'] as bool?) ?? false;
      final bPinned = (b['pinned'] as bool?) ?? false;
      if (aPinned != bPinned) {
        return aPinned ? -1 : 1;
      }

      final nameA = _normalizeName((a['name'] ?? '').toString());
      final nameB = _normalizeName((b['name'] ?? '').toString());
      final byName = nameA.compareTo(nameB);
      if (byName != 0) return byName;

      final idA = (a['id'] ?? '').toString().toLowerCase();
      final idB = (b['id'] ?? '').toString().toLowerCase();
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
            _identityData = Map<String, dynamic>.from(decoded);
            _displayName = (decoded['displayName'] ?? '').toString().trim();
            _normalizedName =
                (decoded['normalizedName'] ?? '').toString().trim();
            if (_normalizedName.isEmpty && _displayName.isNotEmpty) {
              _normalizedName = _normalizeName(_displayName);
            }
            _userId = (decoded['userId'] ?? '').toString().trim().toUpperCase();
            _pinHash = (decoded['pinHash'] ?? '').toString().trim();
            _pinSalt = (decoded['pinSalt'] ?? '').toString().trim();
            _hasPinConfigured = _pinHash.isNotEmpty && _pinSalt.isNotEmpty;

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
            final loaded = >[];
            int ddmKept = 0;
            for (final e in fDecoded) {
              if (e is Map) {
                final map = Map<String, dynamic>.from(e);
                final blocked = (map['blocked'] as bool?) ?? false;
                map.putIfAbsent('canSeeMeOnRadar', () => !blocked);
                if (blocked) {
                  map['canSeeMeOnRadar'] = false;
                  map['sosEnabled'] = false;
                  map['deadManSwitchEnabled'] = false;
                }

                final wantsSos = (map['sosEnabled'] as bool?) ?? false;
                map['sosEnabled'] = !blocked && wantsSos;

                final wantsDdm = (map['deadManSwitchEnabled'] as bool?) ?? false;
                if (!blocked && wantsDdm && ddmKept < _maxDdmFriends) {
                  map['deadManSwitchEnabled'] = true;
                  ddmKept++;
                } else {
                  map['deadManSwitchEnabled'] = false;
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

      final updated = <String, dynamic>{
        ..._identityData,
        'userId': _userId,
        'displayName': _displayName,
        'normalizedName': _normalizedName.isNotEmpty
            ? _normalizedName
            : _normalizeName(_displayName),
        'pinHash': _pinHash,
        'pinSalt': _pinSalt,
        'hasPinConfigured': _hasPinConfigured,
        'avatarBase64': _avatarBase64,
        'radarVisible': isVisible,
        'radarVisibilityMode': _radarVisibilityMode,
        'allowedRadarFriendIds': allowedIds,
        'blockedFriendIds': _blockedFriendIds,
        'sosFriendIds': _activeSosFriendIds,
        'ddmFriendIds': _activeDdmFriendIds,
        'updatedAt': DateTime.now().toIso8601String(),
      };
      updated.remove('accountPin');
      updated.remove('openedPin');
      updated.remove('pin');
      updated.remove('secretPin');

      _identityData = updated;
      await f.writeAsString(jsonEncode(updated), flush: true);
    } catch (_) {}
  }

  Future<void> _syncCloudIdentity(Map<String, dynamic> fields) async {
    final docId = _normalizedName.isNotEmpty
        ? _normalizedName
        : _normalizeName(_displayName);
    if (docId.isEmpty) return;
    final sanitized = Map<String, dynamic>.from(fields)
      ..remove('pinHash')
      ..remove('pinSalt')
      ..remove('accountPin')
      ..remove('openedPin')
      ..remove('pin')
      ..remove('secretPin');
    try {
      await FirebaseFirestore.instance
          .collection('elnaseh_usernames')
          .doc(docId)
          .set({
        ...sanitized,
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
      'blockedFriendIds': _blockedFriendIds,
      'sosFriendIds': _activeSosFriendIds,
      'ddmFriendIds': _activeDdmFriendIds,
    });
  }

  List> _searchLocalFriends(String rawQuery) {
    final q = rawQuery.trim();
    if (q.isEmpty) return const [];
    final myId = _userId.trim().toUpperCase();
    final scored = <MapEntry<int, Map<String, dynamic>>>[];

    for (final f in _friends) {
      final id = (f['id'] ?? '').toString().trim().toUpperCase();
      if (id.isEmpty || id == myId || _isBlockedById(id)) continue;
      final name = (f['name'] ?? id).toString().trim();
      final score = MeshSearchNormalizer.rankMatch(
        query: q,
        name: name,
        id: id,
      );
      if (score >= 0) {
        scored.add(MapEntry(score, {
          ...f,
          'id': id,
          'name': name.isNotEmpty ? name : id,
        }));
      }
    }

    scored.sort((a, b) => b.key.compareTo(a.key));
    return scored.map((e) => e.value).toList();
  }

  Future?> _searchRealUsers(String rawQuery) async {
    final q = rawQuery.trim();
    if (q.isEmpty) return null;
    final norm = _normalizeName(q);
    final upper = q.toUpperCase();
    final myId = _userId.trim().toUpperCase();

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
        final blockedByRemote = (d['blockedFriendIds'] is List) &&
            (d['blockedFriendIds'] as List)
                .map((e) => e.toString().trim().toUpperCase())
                .contains(myId);
        if (id.isNotEmpty &&
            id != myId &&
            !_isBlockedById(id) &&
            !blockedByRemote) {
          return {
            'id': id,
            'name': name.isNotEmpty ? name : id,
            'avatar': (d['avatarBase64'] ??
                    d['photoUrl'] ??
                    d['avatarUrl'] ??
                    d['imageUrl'] ??
                    '')
                .toString()
                .trim(),
          };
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
        final blockedByRemote = (d['blockedFriendIds'] is List) &&
            (d['blockedFriendIds'] as List)
                .map((e) => e.toString().trim().toUpperCase())
                .contains(myId);
        if (id.isNotEmpty &&
            id != myId &&
            !_isBlockedById(id) &&
            !blockedByRemote) {
          return {
            'id': id,
            'name': name.isNotEmpty ? name : id,
            'avatar': (d['avatarBase64'] ??
                    d['photoUrl'] ??
                    d['avatarUrl'] ??
                    d['imageUrl'] ??
                    '')
                .toString()
                .trim(),
          };
        }
      }
    } catch (_) {}

    return null;
  }

  Future<void> _applyBlockStateToId(
    String targetId,
    String targetName,
    bool block,
  ) async {
    final cleanId = targetId.trim().toUpperCase();
    if (cleanId.isEmpty) return;

    final idx = _friends.indexWhere(
      (item) => (item['id'] ?? '').toString().trim().toUpperCase() == cleanId,
    );

    setState(() {
      if (idx >= 0) {
        final updated = Map<String, dynamic>.from(_friends[idx]);
        updated['blocked'] = block;
        if (block) {
          updated['canSeeMeOnRadar'] = false;
          updated['sosEnabled'] = false;
          updated['deadManSwitchEnabled'] = false;
        } else {
          updated['canSeeMeOnRadar'] = _radarVisibilityMode == 'all';
        }
        _friends[idx] = updated;
      } else if (block) {
        _friends.add({
          'id': cleanId,
          'name': targetName.trim().isNotEmpty ? targetName.trim() : cleanId,
          'blocked': true,
          'pinned': false,
          'canSeeMeOnRadar': false,
          'sosEnabled': false,
          'deadManSwitchEnabled': false,
        });
      }
    });

    await _saveFriendsLocal();
    _setFeedback(
      block
          ? 'تم حظر $targetName وإيقاف الظهور والتواصل المتبادل بينكما فقط'
          : 'تم فك الحظر عن $targetName',
    );
  }

  Future<void> _showFoundUserCard(Map<String, dynamic> found) async {
    final msgCtrl = TextEditingController();
    final tid = (found['id'] ?? '').toString().toUpperCase();
    final tname = (found['name'] ?? tid).toString();
    final avatarRaw = (found['avatar'] ?? '').toString();
    String? notice;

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
              'بيانات الحساب',
              style: TextStyle(color: Colors.white, fontSize: 16),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      CircleAvatar(
                        radius: 26,
                        backgroundColor: _bgDark,
                        backgroundImage: avatarRaw.isNotEmpty
                            ? (avatarRaw.startsWith('http')
                                ? NetworkImage(avatarRaw)
                                : MemoryImage(
                                    base64Decode(
                                      avatarRaw.contains(',')
                                          ? avatarRaw.split(',').last.trim()
                                          : avatarRaw.trim(),
                                    ),
                                  ))
                            : null,
                        child: avatarRaw.isEmpty
                            ? Text(
                                tname.isNotEmpty
                                    ? tname.characters.first
                                    : 'ح',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.bold,
                                ),
                              )
                            : null,
                      ),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              tname,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 15,
                              ),
                            ),
                            Text(
                              tid,
                              style: const TextStyle(
                                color: _cyanAccent,
                                fontSize: 12,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: msgCtrl,
                    style: const TextStyle(color: Colors.white, fontSize: 13),
                    decoration: const InputDecoration(
                      hintText:
                          'رسالة إلى الصندوق المخفي (طلبات الرسائل)...',
                      hintStyle: TextStyle(color: Colors.white38),
                    ),
                  ),
                  const SizedBox(height: 12),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _accentRed,
                        ),
                        onPressed: () async {
                          if (_isBlockedById(tid)) {
                            setLocal(() => notice = 'الحساب محظور');
                            return;
                          }
                          await FriendRequestsService.instance
                              .sendFriendRequest(
                            targetUserId: tid,
                            suggestedName: tname,
                          );
                          _userSearchCtrl.clear();
                          if (ctx.mounted) Navigator.pop(ctx);
                          _setFeedback('تم إرسال طلب صداقة إلى $tname');
                        },
                        child: const Text(
                          'إرسال طلب صداقة',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _royalBlue,
                        ),
                        onPressed: () {
                          if (_isBlockedById(tid)) {
                            setLocal(() => notice = 'الحساب محظور');
                            return;
                          }
                          final body = msgCtrl.text.trim().isNotEmpty
                              ? msgCtrl.text.trim()
                              : 'طلب رسالة من $_displayName';
                          setLocal(() => notice =
                              'تم إرسال الرسالة إلى الصندوق المخفي: $body');
                          _setFeedback(
                            'تم إرسال الرسالة إلى الصندوق المخفي لـ $tname',
                          );
                        },
                        child: const Text(
                          'إرسال رسالة',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                      ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.red.shade900,
                        ),
                        onPressed: () async {
                          await _applyBlockStateToId(tid, tname, true);
                          setLocal(() => notice = 'تم حظر $tname');
                        },
                        child: const Text(
                          'حظر',
                          style: TextStyle(color: Colors.white),
                        ),
                      ),
                    ],
                  ),
                  if (notice != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      notice!,
                      style: const TextStyle(
                        color: Colors.amberAccent,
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
                  'إغلاق',
                  style: TextStyle(color: Colors.white54),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    msgCtrl.dispose();
  }

  Future<void> _handleUserSearchSubmit() async {
    if (_userSearching) return;
    final raw = _userSearchCtrl.text.trim();
    if (raw.isEmpty) {
      _setFeedback('اكتب اسم المستخدم أو معرّفه أولاً', isError: true);
      return;
    }
    setState(() => _userSearching = true);
    final found = await _searchRealUsers(raw);
    if (!mounted) return;
    setState(() => _userSearching = false);

    if (found == null) {
      _setFeedback('لا يوجد حساب مطابق', isError: true);
      return;
    }

    await _showFoundUserCard(found);
  }

  Future<void> _toggleSosForFriendId(String friendId, bool enable) async {
    final targetId = friendId.trim().toUpperCase();
    final idx = _friends.indexWhere(
      (f) => (f['id'] ?? '').toString().trim().toUpperCase() == targetId,
    );
    if (idx < 0) return;

    final cur = Map<String, dynamic>.from(_friends[idx]);
    final name = (cur['name'] ?? targetId).toString();

    if (enable && ((cur['blocked'] as bool?) ?? false)) {
      _setFeedback(
        'ارفع الحظر عن $name أولاً لتفعيله في نداء الاستغاثة',
        isError: true,
      );
      return;
    }

    cur['sosEnabled'] = enable;
    setState(() => _friends[idx] = cur);
    await _saveFriendsLocal();
    _setFeedback(
      enable
          ? 'تم فتح نداء الاستغاثة لـ $name (مفتوح بدون حد)'
          : 'تم غلق نداء الاستغاثة عن $name',
    );
  }

  Future<void> _toggleDdmForFriendId(String friendId, bool enable) async {
    final targetId = friendId.trim().toUpperCase();
    final idx = _friends.indexWhere(
      (f) => (f['id'] ?? '').toString().trim().toUpperCase() == targetId,
    );
    if (idx < 0) return;

    final cur = Map<String, dynamic>.from(_friends[idx]);
    final name = (cur['name'] ?? targetId).toString();

    if (enable) {
      if ((cur['blocked'] as bool?) ?? false) {
        _setFeedback(
          'ارفع الحظر عن $name أولاً لتفعيل DDM',
          isError: true,
        );
        return;
      }
      final alreadyEnabled = (cur['deadManSwitchEnabled'] as bool?) ?? false;
      if (!alreadyEnabled && _activeDdmCount >= _maxDdmFriends) {
        _setFeedback(
          'لا يمكن إضافة صديق جديد إلى DDM؛ الحد الأقصى $_maxDdmFriends أصدقاء فقط',
          isError: true,
        );
        return;
      }
      cur['deadManSwitchEnabled'] = true;
    } else {
      cur['deadManSwitchEnabled'] = false;
    }

    setState(() => _friends[idx] = cur);
    await _saveFriendsLocal();
    _setFeedback(
      enable
          ? 'تم تفعيل DDM لـ $name ($_activeDdmCount/$_maxDdmFriends)'
          : 'تم إيقاف DDM عن $name ($_activeDdmCount/$_maxDdmFriends)',
    );
  }

  Future<void> _openPickSosFriendSheet() async {
    final candidates = _friends
        .where((f) =>
            !((f['blocked'] as bool?) ?? false) &&
            !((f['sosEnabled'] as bool?) ?? false))
        .toList();

    if (candidates.isEmpty) {
      _setFeedback(
        'لا يوجد أصدقاء إضافيون متاحون للاختيار، أضف أصدقاء أولاً',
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
                'اختر صديقاً لنداء الاستغاثة (المفعّل حالياً: $_activeSosCount • مفتوح بدون حد)',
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
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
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

  Future<void> _openPickDdmFriendSheet() async {
    if (_activeDdmCount >= _maxDdmFriends) {
      _setFeedback(
        'الحد الأقصى لـ DDM هو $_maxDdmFriends أصدقاء فقط؛ أوقف الميزة عن صديق أولاً',
        isError: true,
      );
      return;
    }

    final candidates = _friends
        .where((f) =>
            !((f['blocked'] as bool?) ?? false) &&
            !((f['deadManSwitchEnabled'] as bool?) ?? false))
        .toList();

    if (candidates.isEmpty) {
      _setFeedback(
        'لا يوجد أصدقاء إضافيون متاحون لتفعيل DDM',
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
                'اختر صديقاً لـ DDM ($_activeDdmCount/$_maxDdmFriends)',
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
                      leading: const Icon(
                        Icons.health_and_safety_outlined,
                        color: Colors.amberAccent,
                      ),
                      title: Text(
                        name,
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      subtitle: Text(
                        id,
                        style: const TextStyle(
                          color: Colors.white54,
                          fontSize: 12,
                        ),
                      ),
                      trailing: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.amber.shade800,
                        ),
                        onPressed: () async {
                          Navigator.pop(ctx);
                          await _toggleDdmForFriendId(id, true);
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
      _setFeedback('أنت الآن ظاهر على الرادار للجميع (باستثناء المحظورين)');
    } else if (mode == 'selected') {
      final count = _allowedRadarFriendIds.length;
      _setFeedback(
        count == 0
            ? 'اختر الأصدقاء المسموح لهم برؤيتك عبر زر السماح في شاشة الأصدقاء'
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
                          'avatarBase64': _avatarBase64,
                          'radarVisibilityMode': _radarVisibilityMode,
                          'allowedRadarFriendIds': _allowedRadarFriendIds,
                          'blockedFriendIds': _blockedFriendIds,
                          'sosFriendIds': _activeSosFriendIds,
                          'ddmFriendIds': _activeDdmFriendIds,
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

  Future<void> _openPinSecurityDialog({bool recoveryMode = false}) async {
    final currentCtrl = TextEditingController();
    final recoveryIdCtrl = TextEditingController();
    final newCtrl = TextEditingController();
    final confirmCtrl = TextEditingController();
    bool isRecovery = recoveryMode || !_hasPinConfigured;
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
            title: Text(
              isRecovery ? 'استعادة وتعيين PIN محلي' : 'تغيير PIN للحساب',
              style: const TextStyle(color: Colors.white, fontSize: 16),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (_hasPinConfigured && !isRecovery) ...[
                    TextField(
                      controller: currentCtrl,
                      obscureText: hideCurrent,
                      style: const TextStyle(color: Colors.white),
                      decoration: InputDecoration(
                        labelText: 'الرمز الحالي',
                        labelStyle: const TextStyle(color: Colors.white60),
                        suffixIcon: IconButton(
                          icon: Icon(
                            hideCurrent
                                ? Icons.visibility_off
                                : Icons.visibility,
                            color: Colors.white54,
                          ),
                          onPressed: () =>
                              setLocal(() => hideCurrent = !hideCurrent),
                        ),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ] else if (_hasPinConfigured && isRecovery) ...[
                    TextField(
                      controller: recoveryIdCtrl,
                      style: const TextStyle(color: Colors.white),
                      decoration: const InputDecoration(
                        labelText: 'تأكيد معرّف الحساب للاستعادة',
                        labelStyle: TextStyle(color: Colors.amberAccent),
                      ),
                    ),
                    const SizedBox(height: 8),
                  ],
                  TextField(
                    controller: newCtrl,
                    obscureText: hideNew,
                    style: const TextStyle(color: Colors.white),
                    decoration: InputDecoration(
                      labelText: 'الرمز الجديد (حروف + أرقام، 6+)',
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
                      labelText: 'تأكيد الرمز الجديد',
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
                  if (_hasPinConfigured) ...[
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerRight,
                      child: TextButton(
                        onPressed: () => setLocal(() {
                          isRecovery = !isRecovery;
                          dialogError = null;
                        }),
                        child: Text(
                          isRecovery
                              ? 'العودة للتحقق بالرمز الحالي'
                              : 'نسيت الرمز؟ استعادة عبر تأكيد المعرّف',
                          style: const TextStyle(
                            color: Colors.amberAccent,
                            fontSize: 12,
                          ),
                        ),
                      ),
                    ),
                  ],
                  if (dialogError != null) ...[
                    const SizedBox(height: 8),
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
                  final nextPin = newCtrl.text.trim();
                  final conf = confirmCtrl.text.trim();

                  if (_hasPinConfigured && !isRecovery) {
                    final cur = currentCtrl.text.trim();
                    if (_pinHash.isEmpty ||
                        _pinSalt.isEmpty ||
                        _hashPin(cur, _pinSalt) != _pinHash) {
                      setLocal(
                        () => dialogError = 'الرمز الحالي غير صحيح',
                      );
                      return;
                    }
                  } else if (_hasPinConfigured && isRecovery) {
                    final expectedId = _userId.trim().toUpperCase();
                    final enteredId = recoveryIdCtrl.text.trim().toUpperCase();
                    if (expectedId.isNotEmpty && enteredId != expectedId) {
                      setLocal(
                        () => dialogError =
                            'معرّف الحساب غير مطابق لتأكيد الاستعادة',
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
                      () => dialogError = 'تأكيد الرمز غير متطابق',
                    );
                    return;
                  }

                  final newSalt = _generateSecureSalt();
                  final newHash = _hashPin(nextPin, newSalt);

                  setState(() {
                    _pinSalt = newSalt;
                    _pinHash = newHash;
                    _hasPinConfigured = true;
                  });

                  await _saveIdentityLocal();
                  _attachRequestsService();

                  if (ctx.mounted) Navigator.pop(ctx);
                  _setFeedback(
                    isRecovery
                        ? 'تمت استعادة وتحديث PIN محلياً دون إظهاره لأحد'
                        : 'تم تحديث PIN محلياً دون إظهاره لأحد',
                  );
                },
                child: const Text(
                  'حفظ',
                  style: TextStyle(color: Colors.white),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    currentCtrl.dispose();
    recoveryIdCtrl.dispose();
    newCtrl.dispose();
    confirmCtrl.dispose();
  }

  Future<void> _openFriendsScreen({String? initialQuery}) async {
    _attachRequestsService();
    final updatedFriends = await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => FriendsListScreen(
          myUserId: _userId,
          myDisplayName: _displayName,
          initialFriends: List>.from(_friends),
          initialQuery: initialQuery ?? '',
          maxDdmFriends: _maxDdmFriends,
        ),
      ),
    );

    if (!mounted) return;
    _refreshPendingCount();

    if (updatedFriends is List) {
      int ddmKept = 0;
      final sanitized = >[];
      for (final item in updatedFriends) {
        if (item is Map) {
          final m = Map<String, dynamic>.from(item);
          final blocked = (m['blocked'] as bool?) ?? false;
          if (blocked) {
            m['canSeeMeOnRadar'] = false;
            m['sosEnabled'] = false;
            m['deadManSwitchEnabled'] = false;
          }

          final wantsSos = (m['sosEnabled'] as bool?) ?? false;
          m['sosEnabled'] = !blocked && wantsSos;

          final wantsDdm = (m['deadManSwitchEnabled'] as bool?) ?? false;
          if (!blocked && wantsDdm && ddmKept < _maxDdmFriends) {
            m['deadManSwitchEnabled'] = true;
            ddmKept++;
          } else {
            m['deadManSwitchEnabled'] = false;
          }

          sanitized.add(m);
        }
      }

      setState(() => _friends = sanitized);
      await _saveFriendsLocal();
      _setFeedback('تم حفظ تحديثات الأصدقاء والرادار والحظر وDDM');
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
    final ddmFriends = _ddmFriendsList;
    final ddmCount = ddmFriends.length;
    final blockedList = _blockedFriendsList;
    final localFriendMatches = _searchLocalFriends(_friendSearchQuery);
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
            'حسابي والتحكم',
            style: TextStyle(
              color: Colors.white,
              fontSize: 17,
              fontWeight: FontWeight.bold,
            ),
          ),
          actions: [
            TextButton(
              onPressed: _busy
                  ? null
                  : () async {
                      await _saveFriendsLocal();
                      _setFeedback('تم حفظ إعدادات الحساب والرادار والأصدقاء');
                    },
              child: const Text(
                'حفظ',
                style: TextStyle(
                  color: _cyanAccent,
                  fontWeight: FontWeight.bold,
                  fontSize: 14,
                ),
              ),
            ),
          ],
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
                                Icons.shield_outlined,
                                color: Colors.amberAccent,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Expanded(
                                child: Text(
                                  _hasPinConfigured
                                      ? 'حماية PIN مفعّلة محلياً (مخفي بالكامل عن الآخرين)'
                                      : 'لم يتم تعيين PIN محلي بعد',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 12.5,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              TextButton(
                                onPressed: () =>
                                    _openPinSecurityDialog(recoveryMode: false),
                                child: Text(
                                  _hasPinConfigured ? 'تغيير' : 'تعيين',
                                  style: const TextStyle(
                                    color: Colors.amberAccent,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                              ),
                              if (_hasPinConfigured)
                                TextButton(
                                  onPressed: () => _openPinSecurityDialog(
                                    recoveryMode: true,
                                  ),
                                  child: const Text(
                                    'استعادة',
                                    style: TextStyle(
                                      color: _cyanAccent,
                                      fontSize: 12,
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
                              label: 'الاستغاثة: $sosCount (مفتوح)',
                              color: Colors.redAccent,
                            ),
                            _buildStatPill(
                              icon: Icons.health_and_safety_outlined,
                              label: 'DDM: $ddmCount/$_maxDdmFriends',
                              color: Colors.amberAccent,
                            ),
                            _buildStatPill(
                              icon: Icons.block,
                              label: 'المحظورون: ${blockedList.length}',
                              color: Colors.orangeAccent,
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
                            const Text(
                              'قائمة الاصدقاء والبحث المفصول',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 15.5,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              '${_friends.length}',
                              style: const TextStyle(
                                color: _cyanAccent,
                                fontSize: 15.5,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 12),
                        SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              side: const BorderSide(
                                color: _cyanAccent,
                                width: 1.3,
                              ),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 13,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            onPressed: () => _openFriendsScreen(),
                            icon: const Icon(
                              Icons.people_alt,
                              color: _cyanAccent,
                            ),
                            label: Text(
                              _pendingRequestsCount > 0
                                  ? 'فتح قائمة الاصدقاء والرادار ($_pendingRequestsCount طلب)'
                                  : 'فتح قائمة الاصدقاء والرادار',
                              style: const TextStyle(
                                color: _cyanAccent,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        TextField(
                          controller: _friendSearchCtrl,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                          ),
                          onChanged: (v) =>
                              setState(() => _friendSearchQuery = v),
                          decoration: InputDecoration(
                            hintText:
                                'بحث الأصدقاء محلياً (عربي / إنجليزي / معرّف)...',
                            hintStyle: const TextStyle(
                              color: Colors.white38,
                              fontSize: 12.5,
                            ),
                            prefixIcon: const Icon(
                              Icons.person_search_outlined,
                              color: _cyanAccent,
                            ),
                            suffixIcon: _friendSearchQuery.isNotEmpty
                                ? IconButton(
                                    icon: const Icon(
                                      Icons.clear,
                                      color: Colors.white54,
                                    ),
                                    onPressed: () {
                                      _friendSearchCtrl.clear();
                                      setState(() => _friendSearchQuery = '');
                                    },
                                  )
                                : null,
                            filled: true,
                            fillColor: _bgDark,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                              borderSide: BorderSide.none,
                            ),
                          ),
                        ),
                        if (_friendSearchQuery.trim().isNotEmpty) ...[
                          const SizedBox(height: 8),
                          if (localFriendMatches.isEmpty)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 6),
                              child: Text(
                                'لا يوجد صديق مطابق في قائمتك المحلية',
                                style: TextStyle(
                                  color: Colors.white54,
                                  fontSize: 12,
                                ),
                              ),
                            )
                          else
                            ...localFriendMatches.take(4).map((m) {
                              final mName = (m['name'] ?? '').toString();
                              final mId = (m['id'] ?? '').toString();
                              return ListTile(
                                dense: true,
                                contentPadding: EdgeInsets.zero,
                                leading: const Icon(
                                  Icons.verified_user_outlined,
                                  color: Colors.lightGreenAccent,
                                  size: 18,
                                ),
                                title: Text(
                                  mName,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                subtitle: Text(
                                  mId,
                                  style: const TextStyle(
                                    color: Colors.white54,
                                    fontSize: 11,
                                  ),
                                ),
                                trailing: TextButton(
                                  onPressed: () =>
                                      _openFriendsScreen(initialQuery: mName),
                                  child: const Text(
                                    'فتح البطاقة',
                                    style: TextStyle(
                                      color: _cyanAccent,
                                      fontSize: 12,
                                    ),
                                  ),
                                ),
                              );
                            }),
                        ],
                        const SizedBox(height: 14),
                        Row(
                          children: [
                            ElevatedButton(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: _royalBlue,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 18,
                                  vertical: 12,
                                ),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(12),
                                ),
                              ),
                              onPressed: _userSearching
                                  ? null
                                  : () => unawaited(_handleUserSearchSubmit()),
                              child: _userSearching
                                  ? const SizedBox(
                                      width: 16,
                                      height: 16,
                                      child: CircularProgressIndicator(
                                        strokeWidth: 2,
                                        color: Colors.white,
                                      ),
                                    )
                                  : const Text(
                                      'بحث مستخدم',
                                      style: TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.bold,
                                      ),
                                    ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: TextField(
                                controller: _userSearchCtrl,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 13.5,
                                ),
                                textInputAction: TextInputAction.search,
                                onSubmitted: (_) =>
                                    unawaited(_handleUserSearchSubmit()),
                                decoration: const InputDecoration(
                                  hintText:
                                      'بحث المستخدمين بالاسم أو المعرّف...',
                                  hintStyle: TextStyle(
                                    color: Colors.white38,
                                    fontSize: 13,
                                  ),
                                  enabledBorder: UnderlineInputBorder(
                                    borderSide: BorderSide(
                                      color: _royalBlue,
                                      width: 1.5,
                                    ),
                                  ),
                                  focusedBorder: UnderlineInputBorder(
                                    borderSide: BorderSide(
                                      color: _cyanAccent,
                                      width: 2,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 18),
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: _cardDark,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: Colors.amberAccent.withValues(alpha: 0.35),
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
                                'DDM للأصدقاء (حتى $_maxDdmFriends أصدقاء فقط)',
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontSize: 15,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                            ElevatedButton.icon(
                              style: ElevatedButton.styleFrom(
                                backgroundColor: Colors.amber.shade800,
                              ),
                              onPressed: _openPickDdmFriendSheet,
                              icon: const Icon(
                                Icons.health_and_safety_outlined,
                                color: Colors.white,
                                size: 17,
                              ),
                              label: Text(
                                'اختيار ($ddmCount/$_maxDdmFriends)',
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
                          'مفعّل: $ddmCount من $_maxDdmFriends • حد أقصى 10 أصدقاء خاص بـ DDM وحدها',
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 11.5,
                          ),
                        ),
                        const SizedBox(height: 10),
                        if (ddmFriends.isEmpty)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(14),
                            decoration: BoxDecoration(
                              color: _bgDark,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Text(
                              'لم يتم تفعيل DDM لأي صديق بعد (الحد الأقصى 10 أصدقاء)',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 12.5,
                              ),
                            ),
                          )
                        else
                          ...ddmFriends.map((df) {
                            final name = (df['name'] ?? '').toString();
                            final id = (df['id'] ?? '').toString();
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
                                  color: Colors.amberAccent
                                      .withValues(alpha: 0.35),
                                ),
                              ),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.health_and_safety_outlined,
                                    color: Colors.amberAccent,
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
                                      _toggleDdmForFriendId(id, false),
                                    ),
                                    child: const Text(
                                      'إيقاف',
                                      style:
                                          TextStyle(color: Colors.amberAccent),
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
                            const Expanded(
                              child: Text(
                                'أصدقاء نداء الاستغاثة (مفتوح بدون حد)',
                                style: TextStyle(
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
                                'إضافة ($sosCount)',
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
                          'مفعّل: $sosCount • نداء الاستغاثة مفتوح بدون حد أقصى لعدد الأصدقاء',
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
                              'لم تقم باختيار أصدقاء بعد. اضغط إضافة لاختيار صديق من قائمة أصدقائك (بدون حد أقصى)',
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
                  Container(
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: _cardDark,
                      borderRadius: BorderRadius.circular(18),
                      border: Border.all(
                        color: Colors.orangeAccent.withValues(alpha: 0.35),
                      ),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'قائمة المحظورين',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                            Text(
                              '${blockedList.length}',
                              style: const TextStyle(
                                color: Colors.orangeAccent,
                                fontSize: 15,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 6),
                        const Text(
                          'الحظر متبادل وكامل بين الطرفين فقط دون التأثير على بقية الأشخاص',
                          style: TextStyle(
                            color: Colors.white60,
                            fontSize: 11.5,
                          ),
                        ),
                        const SizedBox(height: 10),
                        if (blockedList.isEmpty)
                          Container(
                            width: double.infinity,
                            padding: const EdgeInsets.all(12),
                            decoration: BoxDecoration(
                              color: _bgDark,
                              borderRadius: BorderRadius.circular(12),
                            ),
                            child: const Text(
                              'لا يوجد حسابات محظورة حالياً',
                              style: TextStyle(
                                color: Colors.white54,
                                fontSize: 12.5,
                              ),
                            ),
                          )
                        else
                          ...blockedList.map((bf) {
                            final bName = (bf['name'] ?? '').toString();
                            final bId = (bf['id'] ?? '').toString();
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
                                  color: Colors.orangeAccent
                                      .withValues(alpha: 0.35),
                                ),
                              ),
                              child: Row(
                                children: [
                                  const Icon(
                                    Icons.block,
                                    color: Colors.orangeAccent,
                                    size: 19,
                                  ),
                                  const SizedBox(width: 8),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          bName,
                                          style: const TextStyle(
                                            color: Colors.white,
                                            fontWeight: FontWeight.bold,
                                          ),
                                        ),
                                        Text(
                                          bId,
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
                                      _applyBlockStateToId(bId, bName, false),
                                    ),
                                    child: const Text(
                                      'فك الحظر',
                                      style: TextStyle(
                                        color: Colors.lightGreenAccent,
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
                            'كل المستخدمين القريبين أو المقترنين يرونك (ما عدا المحظورين)',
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
                            'يراك فقط الأصدقاء المسموح لهم عبر زر السماح في شاشة الأصدقاء',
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
                            'إدارة وتغيير واستعادة PIN',
                            style: TextStyle(color: Colors.white),
                          ),
                          trailing: const Icon(
                            Icons.chevron_left,
                            color: Colors.white54,
                          ),
                          onTap: _busy
                              ? null
                              : () =>
                                  _openPinSecurityDialog(recoveryMode: false),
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
  final List> initialFriends;
  final String initialQuery;
  final int maxDdmFriends;

  const FriendsListScreen({
    super.key,
    required this.myUserId,
    required this.myDisplayName,
    required this.initialFriends,
    this.initialQuery = '',
    this.maxDdmFriends = 10,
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

  late final TextEditingController _searchCtrl;
  final TextEditingController _hiddenMsgCtrl = TextEditingController();
  late List> _friends;
  List<FriendRequestItem> _incoming = [];
  final List> _hiddenInbox = [];
  final Set<String> _blockedIds = {};
  StreamSubscription? _requestsSub;
  late String _query;
  String? _bannerText;
  bool _bannerError = false;

  @override
  void initState() {
    super.initState();
    _query = widget.initialQuery;
    _searchCtrl = TextEditingController(text: _query);
    _friends = widget.initialFriends
        .map((e) => Map<String, dynamic>.from(e))
        .toList();
    for (final f in _friends) {
      if (f['blocked'] == true) {
        final bid = (f['id'] ?? '').toString().trim().toUpperCase();
        if (bid.isNotEmpty) _blockedIds.add(bid);
      }
    }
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
    _hiddenMsgCtrl.dispose();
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

  int _countActiveSos() {
    int count = 0;
    for (final item in _friends) {
      final blocked = (item['blocked'] as bool?) ?? false;
      final sosOn = (item['sosEnabled'] as bool?) ?? false;
      final id = (item['id'] ?? '').toString().trim().toUpperCase();
      if (!blocked && sosOn && id.isNotEmpty) {
        count++;
      }
    }
    return count;
  }

  int _countActiveDdm({String? excludeId}) {
    int count = 0;
    for (final item in _friends) {
      final blocked = (item['blocked'] as bool?) ?? false;
      final ddmOn = (item['deadManSwitchEnabled'] as bool?) ?? false;
      final id = (item['id'] ?? '').toString().trim().toUpperCase();
      if (excludeId != null && id == excludeId) continue;
      if (!blocked && ddmOn && id.isNotEmpty) {
        count++;
        if (count >= widget.maxDdmFriends) return widget.maxDdmFriends;
      }
    }
    return count;
  }

  Future<void> _toggleDdm(int index) async {
    if (index < 0 || index >= _friends.length) return;
    final cur = Map<String, dynamic>.from(_friends[index]);
    final id = (cur['id'] ?? '').toString().trim().toUpperCase();
    final name = (cur['name'] ?? id).toString();
    final currentlyOn = (cur['deadManSwitchEnabled'] as bool?) ?? false;

    if (!currentlyOn) {
      if ((cur['blocked'] as bool?) ?? false) {
        _showBanner(
          'ارفع الحظر عن $name أولاً لتفعيل DDM',
          isError: true,
        );
        return;
      }
      final activeOthers = _countActiveDdm(excludeId: id);
      if (activeOthers >= widget.maxDdmFriends) {
        _showBanner(
          'لا يمكن إضافة صديق جديد إلى DDM؛ الحد الأقصى ${widget.maxDdmFriends} أصدقاء فقط',
          isError: true,
        );
        return;
      }
    }

    final nextState = !currentlyOn;
    cur['deadManSwitchEnabled'] = nextState;
    setState(() => _friends[index] = cur);

    final total = _countActiveDdm();
    _showBanner(
      nextState
          ? 'تم تفعيل DDM لـ $name ($total من ${widget.maxDdmFriends})'
          : 'تم إيقاف DDM عن $name ($total من ${widget.maxDdmFriends})',
    );
  }

  Future<void> _openMessagePathForFriend(Map<String, dynamic> friend) async {
    final id = (friend['id'] ?? '').toString().trim().toUpperCase();
    final name = (friend['name'] ?? id).toString().trim();
    final blocked = (friend['blocked'] as bool?) ?? false;

    if (blocked || _blockedIds.contains(id)) {
      _showBanner(
        'المراسلة متوقفة مع $name لأن العلاقة محظورة بينكما فقط',
        isError: true,
      );
      return;
    }

    final ctrl = TextEditingController();
    await showDialog(
      context: context,
      builder: (ctx) => Directionality(
        textDirection: TextDirection.rtl,
        child: AlertDialog(
          backgroundColor: _cardDark,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(18),
          ),
          title: Text(
            'مراسلة $name',
            style: const TextStyle(color: Colors.white, fontSize: 16),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'المعرّف: $id',
                style: const TextStyle(color: _cyanAccent, fontSize: 12),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: ctrl,
                autofocus: true,
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: const InputDecoration(
                  hintText: 'اكتب رسالتك هنا...',
                  hintStyle: TextStyle(color: Colors.white38),
                ),
              ),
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
              style: ElevatedButton.styleFrom(backgroundColor: _royalBlue),
              onPressed: () {
                final text = ctrl.text.trim().isNotEmpty
                    ? ctrl.text.trim()
                    : 'رسالة إلى $name';
                _hiddenInbox.insert(0, {
                  'toId': id,
                  'toName': name,
                  'message': text,
                  'box': 'direct_friend_path',
                });
                Navigator.pop(ctx);
                _showBanner('تم إرسال الرسالة عبر مسار المراسلة إلى $name');
              },
              child: const Text(
                'إرسال',
                style: TextStyle(color: Colors.white),
              ),
            ),
          ],
        ),
      ),
    );
    ctrl.dispose();
  }

  Future<void> _toggleAllowRadar(int index) async {
    if (index < 0 || index >= _friends.length) return;
    final cur = Map<String, dynamic>.from(_friends[index]);
    final name = (cur['name'] ?? '').toString();
    final id = (cur['id'] ?? '').toString().trim().toUpperCase();

    if ((cur['blocked'] as bool?) ?? false) {
      _showBanner('ارفع الحظر عن $name أولاً لتفعيل السماح', isError: true);
      return;
    }

    final currentCanSee = (cur['canSeeMeOnRadar'] as bool?) ?? false;
    final nextCanSee = !currentCanSee;
    cur['canSeeMeOnRadar'] = nextCanSee;

    setState(() {
      _friends[index] = cur;
      if (nextCanSee && id.isNotEmpty) {
        _blockedIds.remove(id);
      }
    });

    _showBanner(
      nextCanSee ? 'تم تفعيل السماح لـ $name' : 'تم إغلاق السماح عن $name',
    );
  }

  Future<void> _toggleBlock(int index) async {
    if (index < 0 || index >= _friends.length) return;
    final cur = Map<String, dynamic>.from(_friends[index]);
    final id = (cur['id'] ?? '').toString().trim().toUpperCase();
    final name = (cur['name'] ?? id).toString();
    final blocked = (cur['blocked'] as bool?) ?? false;
    final nextBlocked = !blocked;

    cur['blocked'] = nextBlocked;
    if (nextBlocked) {
      cur['canSeeMeOnRadar'] = false;
      cur['sosEnabled'] = false;
      cur['deadManSwitchEnabled'] = false;
      if (id.isNotEmpty) _blockedIds.add(id);
    } else {
      if (id.isNotEmpty) _blockedIds.remove(id);
    }

    setState(() => _friends[index] = cur);
    _showBanner(
      nextBlocked
          ? 'تم حظر $name وإيقاف الظهور والتواصل المتبادل بينكما فقط'
          : 'تم فك الحظر عن $name',
    );
  }

  String _extractAvatarFromDoc(Map<String, dynamic> d) {
    final keys = [
      'avatarBase64',
      'photoUrl',
      'avatarUrl',
      'imageUrl',
      'profileImageUrl',
      'photo',
      'avatar',
    ];
    for (final k in keys) {
      final v = (d[k] ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  Future?> _searchRemoteUser(String rawQuery) async {
    final q = rawQuery.trim();
    if (q.isEmpty) return null;
    final norm = MeshSearchNormalizer.normalize(q);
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
        if (id.isNotEmpty && id != myId && !_blockedIds.contains(id)) {
          return {
            'id': id,
            'name': name.isNotEmpty ? name : id,
            'avatar': _extractAvatarFromDoc(d),
          };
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
        if (id.isNotEmpty && id != myId && !_blockedIds.contains(id)) {
          return {
            'id': id,
            'name': name.isNotEmpty ? name : id,
            'avatar': _extractAvatarFromDoc(d),
          };
        }
      }
    } catch (_) {}

    return null;
  }

  Widget _buildAccountAvatar(String avatarRaw, String name) {
    final clean = avatarRaw.trim();
    final initial =
        name.trim().isNotEmpty ? name.trim().characters.first : 'ح';
    if (clean.isNotEmpty) {
      try {
        final b64 = clean.contains(',') ? clean.split(',').last.trim() : clean;
        final bytes = base64Decode(b64);
        if (bytes.isNotEmpty) {
          return CircleAvatar(
            radius: 26,
            backgroundColor: _bgDark,
            backgroundImage: MemoryImage(bytes),
          );
        }
      } catch (_) {}
      if (clean.startsWith('http')) {
        return CircleAvatar(
          radius: 26,
          backgroundColor: _bgDark,
          backgroundImage: NetworkImage(clean),
          onBackgroundImageError: (_, __) {},
          child: const SizedBox.shrink(),
        );
      }
    }
    return CircleAvatar(
      radius: 26,
      backgroundColor: _royalBlue,
      child: Text(
        initial,
        style: const TextStyle(
          color: Colors.white,
          fontSize: 18,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  Future<void> _openSearchAndSendRequestDialog() async {
    final inputCtrl = TextEditingController();
    _hiddenMsgCtrl.clear();
    Map<String, dynamic>? foundUser;
    bool searching = false;
    bool sending = false;
    bool notFound = false;
    String? cardNotice;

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
              'بحث المستخدمين',
              style: TextStyle(color: Colors.white, fontSize: 16),
            ),
            content: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextField(
                    controller: inputCtrl,
                    autofocus: true,
                    style: const TextStyle(color: Colors.white),
                    decoration: const InputDecoration(
                      labelText: 'الاسم أو المعرّف',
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
                                notFound = false;
                                cardNotice = null;
                              });
                              final res = await _searchRemoteUser(inputCtrl.text);
                              setLocal(() {
                                searching = false;
                                foundUser = res;
                                notFound = (res == null);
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
                  if (notFound) ...[
                    const SizedBox(height: 12),
                    const Text(
                      'لا يوجد حساب',
                      style: TextStyle(
                        color: Colors.redAccent,
                        fontSize: 14,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ],
                  if (foundUser != null) ...[
                    const SizedBox(height: 12),
                    Container(
                      width: double.infinity,
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: _bgDark,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: _cyanAccent.withValues(alpha: 0.4),
                        ),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              _buildAccountAvatar(
                                (foundUser!['avatar'] ?? '').toString(),
                                (foundUser!['name'] ?? '').toString(),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Text(
                                      (foundUser!['name'] ?? '').toString(),
                                      style: const TextStyle(
                                        color: Colors.white,
                                        fontWeight: FontWeight.bold,
                                        fontSize: 15,
                                      ),
                                    ),
                                    Text(
                                      (foundUser!['id'] ?? '').toString(),
                                      style: const TextStyle(
                                        color: _cyanAccent,
                                        fontSize: 12,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ],
                          ),
                          const SizedBox(height: 10),
                          TextField(
                            controller: _hiddenMsgCtrl,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 13,
                            ),
                            decoration: const InputDecoration(
                              hintText:
                                  'رسالة تذهب للصندوق المخفي (طلبات الرسائل)...',
                              hintStyle: TextStyle(color: Colors.white38),
                            ),
                          ),
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: _accentRed,
                                ),
                                onPressed: sending
                                    ? null
                                    : () async {
                                        final tid = (foundUser!['id'] ?? '')
                                            .toString()
                                            .toUpperCase();
                                        if (_blockedIds.contains(tid)) {
                                          setLocal(() =>
                                              cardNotice = 'الحساب محظور');
                                          return;
                                        }
                                        setLocal(() => sending = true);
                                        await FriendRequestsService.instance
                                            .sendFriendRequest(
                                          targetUserId: tid,
                                          suggestedName:
                                              (foundUser!['name'] ?? '')
                                                  .toString(),
                                        );
                                        if (ctx.mounted) Navigator.pop(ctx);
                                        _showBanner(
                                          'تم إرسال طلب صداقة إلى ${foundUser!['name']}',
                                        );
                                      },
                                child: const Text(
                                  'إرسال طلب صداقة',
                                  style: TextStyle(color: Colors.white),
                                ),
                              ),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: _royalBlue,
                                ),
                                onPressed: () {
                                  final tid = (foundUser!['id'] ?? '')
                                      .toString()
                                      .toUpperCase();
                                  final tname =
                                      (foundUser!['name'] ?? tid).toString();
                                  if (_blockedIds.contains(tid)) {
                                    setLocal(() => cardNotice = 'الحساب محظور');
                                    return;
                                  }
                                  final msgText =
                                      _hiddenMsgCtrl.text.trim().isNotEmpty
                                          ? _hiddenMsgCtrl.text.trim()
                                          : 'طلب رسالة من ${widget.myDisplayName}';
                                  _hiddenInbox.insert(0, {
                                    'toId': tid,
                                    'toName': tname,
                                    'message': msgText,
                                    'box': 'hidden_requests',
                                  });
                                  _hiddenMsgCtrl.clear();
                                  setLocal(() => cardNotice =
                                      'أُرسلت إلى الصندوق المخفي (طلبات الرسائل)');
                                  _showBanner(
                                    'تم إرسال الرسالة إلى الصندوق المخفي لـ $tname',
                                  );
                                },
                                child: const Text(
                                  'إرسال رسالة',
                                  style: TextStyle(color: Colors.white),
                                ),
                              ),
                              ElevatedButton(
                                style: ElevatedButton.styleFrom(
                                  backgroundColor: Colors.red.shade900,
                                ),
                                onPressed: () {
                                  final tid = (foundUser!['id'] ?? '')
                                      .toString()
                                      .toUpperCase();
                                  final tname =
                                      (foundUser!['name'] ?? tid).toString();
                                  if (tid.isEmpty) return;
                                  setState(() {
                                    _blockedIds.add(tid);
                                    for (int i = 0; i < _friends.length; i++) {
                                      final item = _friends[i];
                                      if ((item['id'] ?? '')
                                              .toString()
                                              .trim()
                                              .toUpperCase() ==
                                          tid) {
                                        final updated =
                                            Map<String, dynamic>.from(item);
                                        updated['blocked'] = true;
                                        updated['canSeeMeOnRadar'] = false;
                                        updated['sosEnabled'] = false;
                                        updated['deadManSwitchEnabled'] = false;
                                        _friends[i] = updated;
                                      }
                                    }
                                  });
                                  setLocal(
                                      () => cardNotice = 'تم حظر $tname');
                                  _showBanner('تم حظر $tname');
                                },
                                child: const Text(
                                  'حظر',
                                  style: TextStyle(color: Colors.white),
                                ),
                              ),
                            ],
                          ),
                          if (cardNotice != null) ...[
                            const SizedBox(height: 8),
                            Text(
                              cardNotice!,
                              style: const TextStyle(
                                color: Colors.amberAccent,
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: sending ? null : () => Navigator.pop(ctx),
                child: const Text(
                  'إغلاق',
                  style: TextStyle(color: Colors.white54),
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
    final name =
        req.fromUserName.trim().isNotEmpty ? req.fromUserName.trim() : id;

    final exists = _friends.any(
      (f) => (f['id'] ?? '').toString().trim().toUpperCase() == id,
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
          'deadManSwitchEnabled': false,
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

  List> get _filtered {
    final q = _query.trim();
    if (q.isEmpty) return _friends;
    final scored = <MapEntry<int, Map<String, dynamic>>>[];
    for (final f in _friends) {
      final n = (f['name'] ?? '').toString();
      final id = (f['id'] ?? '').toString();
      final score = MeshSearchNormalizer.rankMatch(
        query: q,
        name: n,
        id: id,
      );
      if (score >= 0) {
        scored.add(MapEntry(score, f));
      }
    }
    scored.sort((a, b) => b.key.compareTo(a.key));
    return scored.map((e) => e.value).toList();
  }

  @override
  Widget build(BuildContext context) {
    final list = _filtered;
    final sosCount = _countActiveSos();
    final ddmCount = _countActiveDdm();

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
            'الأصدقاء (${_friends.length}) • DDM $ddmCount/${widget.maxDdmFriends}',
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15,
              fontWeight: FontWeight.bold,
            ),
          ),
          actions: [
            TextButton.icon(
              onPressed: _openSearchAndSendRequestDialog,
              icon: const Icon(Icons.person_search,
                  color: _cyanAccent, size: 18),
              label: const Text(
                'بحث المستخدمين',
                style:
                    TextStyle(color: _cyanAccent, fontWeight: FontWeight.bold),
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
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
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
            Container(
              margin: const EdgeInsets.only(bottom: 12),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: BoxDecoration(
                color: _cardDark,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: Colors.white12),
              ),
              child: Text(
                'الاستغاثة: $sosCount (مفتوح بدون حد) • DDM: $ddmCount/${widget.maxDdmFriends} (حد أقصى 10 لـ DDM فقط)',
                style: const TextStyle(
                  color: Colors.white70,
                  fontSize: 11.5,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (_hiddenInbox.isNotEmpty) ...[
              Container(
                margin: const EdgeInsets.only(bottom: 12),
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: _cardDark,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                      color: Colors.amberAccent.withValues(alpha: 0.4)),
                ),
                child: Text(
                  'الرسائل المرسلة عبر المسارات: ${_hiddenInbox.length}',
                  style: const TextStyle(
                    color: Colors.amberAccent,
                    fontSize: 12.5,
                    fontWeight: FontWeight.bold,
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
                hintText:
                    'بحث الأصدقاء محلياً بالاسم (عربي / إنجليزي) أو المعرّف...',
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
                    'لا يوجد أصدقاء مطابقون حالياً',
                    style: TextStyle(color: Colors.white54, fontSize: 13),
                  ),
                ),
              )
            else
              ...List.generate(list.length, (i) {
                final f = list[i];
                final actualIndex = _friends.indexOf(f);
                final name = (f['name'] ?? '').toString();
                final id = (f['id'] ?? '').toString();
                final blocked = (f['blocked'] as bool?) ?? false;
                final canSee =
                    !blocked && ((f['canSeeMeOnRadar'] as bool?) ?? false);
                final ddmOn =
                    !blocked && ((f['deadManSwitchEnabled'] as bool?) ?? false);

                return Container(
                  margin: const EdgeInsets.only(bottom: 10),
                  padding: const EdgeInsets.all(12),
                  decoration: BoxDecoration(
                    color: _cardDark,
                    borderRadius: BorderRadius.circular(14),
                    border: Border.all(
                      color: blocked
                          ? Colors.orangeAccent.withValues(alpha: 0.45)
                          : (ddmOn
                              ? Colors.amberAccent.withValues(alpha: 0.45)
                              : Colors.white10),
                    ),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Expanded(
                            child: Text(
                              name,
                              overflow: TextOverflow.ellipsis,
                              style: const TextStyle(
                                color: Colors.white,
                                fontWeight: FontWeight.bold,
                                fontSize: 14.5,
                              ),
                            ),
                          ),
                          Text(
                            blocked ? '$id • محظور' : id,
                            style: TextStyle(
                              color:
                                  blocked ? Colors.orangeAccent : _cyanAccent,
                              fontSize: 11.5,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(
                                color: blocked
                                    ? Colors.lightGreenAccent
                                    : Colors.redAccent,
                              ),
                            ),
                            onPressed: actualIndex >= 0
                                ? () => unawaited(_toggleBlock(actualIndex))
                                : null,
                            icon: Icon(
                              blocked ? Icons.lock_open : Icons.block,
                              size: 16,
                              color: blocked
                                  ? Colors.lightGreenAccent
                                  : Colors.redAccent,
                            ),
                            label: Text(
                              blocked ? 'فك الحظر' : 'حظر',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: blocked
                                    ? Colors.lightGreenAccent
                                    : Colors.redAccent,
                              ),
                            ),
                          ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(
                                color:
                                    canSee ? _cyanAccent : Colors.white24,
                              ),
                            ),
                            onPressed: actualIndex >= 0
                                ? () => unawaited(_toggleAllowRadar(actualIndex))
                                : null,
                            icon: Icon(
                              canSee ? Icons.radar : Icons.visibility_off,
                              size: 16,
                              color: canSee ? _cyanAccent : Colors.white54,
                            ),
                            label: Text(
                              canSee ? 'السماح: مفعل' : 'السماح',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: canSee ? _cyanAccent : Colors.white70,
                              ),
                            ),
                          ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              side: const BorderSide(color: _royalBlue),
                            ),
                            onPressed: () =>
                                unawaited(_openMessagePathForFriend(f)),
                            icon: const Icon(
                              Icons.chat_bubble_outline,
                              size: 16,
                              color: _royalBlue,
                            ),
                            label: const Text(
                              'مراسلة',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color: Colors.white,
                              ),
                            ),
                          ),
                          OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              side: BorderSide(
                                color: ddmOn
                                    ? Colors.amberAccent
                                    : Colors.white24,
                              ),
                            ),
                            onPressed: actualIndex >= 0
                                ? () => unawaited(_toggleDdm(actualIndex))
                                : null,
                            icon: Icon(
                              ddmOn
                                  ? Icons.health_and_safety
                                  : Icons.health_and_safety_outlined,
                              size: 16,
                              color:
                                  ddmOn ? Colors.amberAccent : Colors.white54,
                            ),
                            label: Text(
                              ddmOn ? 'DDM: مفعل' : 'DDM',
                              style: TextStyle(
                                fontSize: 12,
                                fontWeight: FontWeight.bold,
                                color:
                                    ddmOn ? Colors.amberAccent : Colors.white70,
                              ),
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                );
              }),
          ],
        ),
      ),
    );
  }
}
