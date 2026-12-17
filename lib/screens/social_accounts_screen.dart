import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'friend_sync_service.dart';

class SocialAccountsScreen extends StatefulWidget {
  final String? initialAccountId;
  final String? initialAccountName;

  const SocialAccountsScreen({
    super.key,
    this.initialAccountId,
    this.initialAccountName,
  });

  @override
  State<SocialAccountsScreen> createState() => _SocialAccountsScreenState();
}

class _SocialAccountsScreenState extends State<SocialAccountsScreen>
    with SingleTickerProviderStateMixin {
  static const Color _bgDark = Color(0xFF121212);
  static const Color _surfaceDark = Color(0xFF181818);
  static const Color _cardDark = Color(0xFF1E1E1E);
  static const Color _accentBlue = Color(0xFF1E88E5);
  static const Color _accentCyan = Color(0xFF00E5FF);
  static const Color _accentRed = Color(0xFFFE2C55);
  static const Color _accentGreen = Color(0xFF2ECC71);
  static const Color _accentAmber = Color(0xFFFFB300);
  static const int _maxDdmFriends = 10;

  static final RegExp _diacriticsRegex = RegExp(
    r'[\u064B-\u065F\u0670\u06D6-\u06ED]',
  );

  late final TabController _tabController;
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _quickAddCtrl = TextEditingController();

  String _accountId = '';
  String _accountName = '';
  String _searchQuery = '';
  String? _lookupBanner;
  bool _lookupBannerError = false;
  bool _loading = true;
  bool _lookupBusy = false;
  Timer? _bannerTimer;

  // ✅ أنواع صحيحة
  final List<Map<String, dynamic>> _friends = [];
  final List<Map<String, dynamic>> _friendRequests = [];
  final List<Map<String, String>> _blocked = [];
  final Map<String, List<Map<String, dynamic>>> _messagesByPeer = {};
  String _visibilityMode = 'all';

  // ✅ اشتراكات الاستماع المباشر
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _requestsSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _incomingReqSub;

  @override
  void initState() {
    super.initState();
    _tabController = TabController(length: 4, vsync: this);
    final initId = widget.initialAccountId;
    final initName = widget.initialAccountName;
    if (initId != null && initId.trim().isNotEmpty) {
      _accountId = initId.trim().toUpperCase();
    }
    if (initName != null && initName.trim().isNotEmpty) {
      _accountName = initName.trim();
    }
    unawaited(_loadData());
  }

  @override
  void dispose() {
    _bannerTimer?.cancel();
    _requestsSub?.cancel();
    _incomingReqSub?.cancel();
    _tabController.dispose();
    _searchCtrl.dispose();
    _quickAddCtrl.dispose();
    super.dispose();
  }

  Future<File> _friendsJsonFile() async {
    final dir = await getApplicationDocumentsDirectory();
    if (!await dir.exists()) {
      await dir.create(recursive: true);
    }
    return File('${dir.path}/elnaseh_friends.json');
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

  String _peerThreadKey({required String name, required String id}) {
    final cleanId = id.trim().toUpperCase();
    if (cleanId.isNotEmpty) return cleanId;
    return _normKey(name);
  }

  String _friendIdentityKey(Map<String, dynamic> friend) {
    final id = (friend['id'] ?? '').toString().trim().toUpperCase();
    final name = _normKey((friend['name'] ?? '').toString());
    if (id.isNotEmpty && name.isNotEmpty) return '$id|$name';
    if (id.isNotEmpty) return id;
    return name;
  }

  int _findFriendIndex(Map<String, dynamic> target) {
    final targetKey = _friendIdentityKey(target);
    final targetId = (target['id'] ?? '').toString().trim().toUpperCase();
    final targetName = _normKey((target['name'] ?? '').toString());

    for (int i = 0; i < _friends.length; i++) {
      final current = _friends[i];
      if (identical(current, target)) return i;
      if (targetKey.isNotEmpty && _friendIdentityKey(current) == targetKey) {
        return i;
      }
      final curId = (current['id'] ?? '').toString().trim().toUpperCase();
      final curName = _normKey((current['name'] ?? '').toString());
      if (targetId.isNotEmpty && curId.isNotEmpty && curId == targetId) {
        return i;
      }
      if (targetName.isNotEmpty && curName.isNotEmpty && curName == targetName) {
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

  void _setLookupNotice(String msg, {bool isError = false}) {
    _bannerTimer?.cancel();
    if (!mounted) return;
    setState(() {
      _lookupBanner = msg;
      _lookupBannerError = isError;
    });
    _bannerTimer = Timer(const Duration(seconds: 5), () {
      if (mounted) setState(() => _lookupBanner = null);
    });
  }

  bool _isBlockedLocally(String name, String id) {
    final nKey = _normKey(name);
    final iKey = _normKey(id);
    if (nKey.isEmpty && iKey.isEmpty) return false;
    for (final b in _blocked) {
      final bName = _normKey(b['name'] ?? '');
      final bId = _normKey(b['id'] ?? '');
      if (nKey.isNotEmpty && (bName == nKey || bId == nKey)) return true;
      if (iKey.isNotEmpty && (bName == iKey || bId == iKey)) return true;
    }
    return false;
  }

  bool _isFriendRadarOpenForMe(Map<String, dynamic> friend) {
    if (_visibilityMode == 'none') return false;
    final name = (friend['name'] ?? '').toString();
    final id = (friend['id'] ?? '').toString();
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

  Future<void> _refreshPeerRadarStatuses() async {
    try {
      final db = FirebaseFirestore.instance;
      for (final friend in _friends) {
        final name = (friend['name'] ?? '').toString().trim();
        final id = (friend['id'] ?? '').toString().trim().toUpperCase();
        final docKey = _normKey(name.isNotEmpty ? name : id);
        if (docKey.isEmpty) continue;

        final snap = await db
            .collection('elnaseh_usernames')
            .doc(docKey)
            .get()
            .timeout(const Duration(seconds: 4));

        if (snap.exists && snap.data() != null) {
          final data = snap.data()!;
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
        }
      }
    } catch (_) {}
  }

  Future<void> _loadData() async {
    try {
      final prefs = await SharedPreferences.getInstance();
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

      _visibilityMode =
          (prefs.getString('radarVisibilityMode') ?? 'all').trim();

      _blocked.clear();
      final rawBlocked = prefs.getString('elnaseh_blocked_users_v2');
      if (rawBlocked != null && rawBlocked.trim().isNotEmpty) {
        try {
          final decoded = jsonDecode(rawBlocked);
          if (decoded is Iterable) {
            for (final m in decoded) {
              if (m is Map) {
                final name = (m['name'] ?? '').toString().trim();
                final id = (m['id'] ?? '').toString().trim();
                if (name.isEmpty && id.isEmpty) continue;
                _blocked.add({'name': name, 'id': id});
              }
            }
          }
        } catch (_) {}
      } else {
        final legacy = prefs.getStringList('elnaseh_blocked_users_v1') ?? [];
        for (final b in legacy) {
          final label = b.toString().trim();
          if (label.isEmpty) continue;
          _blocked.add({'name': label, 'id': ''});
        }
      }

      final openRadar =
          (prefs.getStringList('elnaseh_radar_open_friends_v1') ?? [])
              .map((e) => _normKey(e.toString()))
              .toSet();

      final Map<String, Map<String, dynamic>> merged = {};
      int ddmKept = 0;

      final fFile = await _friendsJsonFile();
      if (await fFile.exists()) {
        final raw = await fFile.readAsString();
        if (raw.trim().isNotEmpty) {
          final decoded = jsonDecode(raw);
          if (decoded is Iterable) {
            for (final item in decoded) {
              if (item is Map) {
                final id = (item['id'] ?? '').toString().trim().toUpperCase();
                final name = (item['name'] ?? id).toString().trim();
                if (id.isEmpty && name.isEmpty) continue;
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
        }
      }

      final prefFriends = prefs.getStringList('elnaseh_friends_list_v1') ?? [];
      for (final rawFriend in prefFriends) {
        final name = rawFriend.toString().trim();
        if (name.isEmpty) continue;
        final key = name.toUpperCase();
        if (!merged.containsKey(key) && !_isBlockedLocally(name, key)) {
          merged[key] = {
            'id': key.startsWith('NS-') ? key : 'FR-$key',
            'name': name,
            'radarOpen': openRadar.contains(_normKey(name)),
            'friendAllowedMe': true,
            'friendBlockedMe': false,
            'sosEnabled': false,
            'deadManSwitchEnabled': false,
          };
        }
      }

      final syncSvc = FriendSyncService();
      for (final rawId in syncSvc.radarFriendIds) {
        final id = rawId.toString().trim().toUpperCase();
        if (id.isEmpty) continue;
        if (!merged.containsKey(id) && !_isBlockedLocally(id, id)) {
          merged[id] = {
            'id': id,
            'name': id,
            'radarOpen': true,
            'friendAllowedMe': true,
            'friendBlockedMe': false,
            'sosEnabled': false,
            'deadManSwitchEnabled': false,
          };
        }
      }

      final rawRequests = prefs.getString('elnaseh_friend_requests_v1');
      _friendRequests.clear();
      if (rawRequests != null && rawRequests.trim().isNotEmpty) {
        final decodedReq = jsonDecode(rawRequests);
        if (decodedReq is Iterable) {
          for (final m in decodedReq) {
            if (m is Map) {
              _friendRequests.add(Map<String, dynamic>.from(m));
            }
          }
        }
      }

      final rawMessages = prefs.getString('elnaseh_peer_messages_v1');
      _messagesByPeer.clear();
      if (rawMessages != null && rawMessages.trim().isNotEmpty) {
        final decodedMsgs = jsonDecode(rawMessages);
        if (decodedMsgs is Map) {
          decodedMsgs.forEach((k, v) {
            if (v is Iterable) {
              _messagesByPeer[k.toString()] = v
                  .whereType<Map>() // ✅ تم الإصلاح
                  .map((item) => Map<String, dynamic>.from(item))
                  .toList();
            }
          });
        }
      }

      _friends
        ..clear()
        ..addAll(merged.values)
        ..sort((a, b) => _normKey((a['name'] ?? '').toString())
            .compareTo(_normKey((b['name'] ?? '').toString())));

      await _refreshPeerRadarStatuses();
      await _persistAndSync(syncCloud: false);

      _startIncomingRequestsListener();
    } catch (_) {}

    if (mounted) setState(() => _loading = false);
  }

  void _startIncomingRequestsListener() {
    final docKey = _normKey(_accountName);
    if (docKey.isEmpty) return;
    _incomingReqSub?.cancel();
    _incomingReqSub = FirebaseFirestore.instance
        .collection('elnaseh_usernames')
        .doc(docKey)
        .collection('friend_requests')
        .snapshots()
        .listen((snap) {
      if (!mounted) return;
      bool changed = false;
      for (final doc in snap.docs) {
        final data = doc.data();
        final fromId = (data['fromId'] ?? '').toString().trim().toUpperCase();
        final fromName = (data['fromName'] ?? '').toString().trim();
        if (fromName.isEmpty && fromId.isEmpty) continue;
        if (_isBlockedLocally(fromName, fromId)) continue;

        final exists = _friendRequests.any((r) =>
            _normKey((r['name'] ?? '').toString()) == _normKey(fromName) ||
            (fromId.isNotEmpty &&
                (r['id'] ?? '').toString().toUpperCase() == fromId));
        if (!exists) {
          _friendRequests.add({
            'id': fromId,
            'name': fromName,
            'outgoing': false,
          });
          changed = true;
        }
      }
      if (changed) {
        setState(() {});
        unawaited(_persistAndSync(syncCloud: false));
      }
    }, onError: (_) {});
  }

  Future<void> _persistAndSync({bool syncCloud = true}) async {
    try {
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

      await prefs.setStringList('elnaseh_friends_list_v1', names);
      await prefs.setStringList('elnaseh_radar_open_friends_v1', openNames);
      await prefs.setStringList('allowedRadarFriendIds', allowedIds);
      await prefs.setString(
          'elnaseh_blocked_users_v2', jsonEncode(_blocked));
      await prefs.setString(
          'elnaseh_friend_requests_v1', jsonEncode(_friendRequests));
      await prefs.setString(
          'elnaseh_peer_messages_v1', jsonEncode(_messagesByPeer));

      final fFile = await _friendsJsonFile();
      final jsonList = _friends
          .map((e) => {
                'id': e['id'],
                'name': e['name'],
                'canSeeMeOnRadar': e['radarOpen'] == true,
                'friendAllowedMe': e['friendAllowedMe'] != false,
                'friendBlockedMe': e['friendBlockedMe'] == true,
                'sosEnabled': e['sosEnabled'] == true,
                'deadManSwitchEnabled': e['deadManSwitchEnabled'] == true,
                'blocked': false,
              })
          .toList();
      await fFile.writeAsString(jsonEncode(jsonList), flush: true);

      final syncSvc = FriendSyncService();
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
        final docKey = _normKey(_accountName);
        if (docKey.isNotEmpty) {
          await FirebaseFirestore.instance
              .collection('elnaseh_usernames')
              .doc(docKey)
              .set({
            'userId': _accountId,
            'displayName': _accountName,
            'normalizedName': docKey,
            'radarVisibilityMode': _visibilityMode,
            'allowedRadarFriendIds': allowedIds,
            'allowedRadarFriendNames':
                openNames.map((e) => _normKey(e)).toList(),
            'blockedUsers': _blocked
                .expand((b) => [
                      if ((b['name'] ?? '').isNotEmpty) _normKey(b['name']!),
                      if ((b['id'] ?? '').isNotEmpty) _normKey(b['id']!),
                    ])
                .toList(),
            'sosFriendIds': sosIds,
            'ddmFriendIds': ddmIds,
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true)).timeout(const Duration(seconds: 5));
        }
      }
    } catch (_) {}
  }

  // ✅ نوع الإرجاع صحيح
  Future<Map<String, dynamic>?> _findRealAccountByQuery(
      String rawQuery) async {
    final q = rawQuery.trim();
    if (q.isEmpty) return null;
    final norm = _normKey(q);
    final upper = q.toUpperCase();

    if (_isBlockedLocally(q, upper)) return null;

    final localMatches = <MapEntry<int, Map<String, dynamic>>>[];
    for (final f in _friends) {
      final name = (f['name'] ?? '').toString().trim();
      final id = (f['id'] ?? '').toString().trim().toUpperCase();
      if (_isBlockedLocally(name, id) || f['friendBlockedMe'] == true) {
        continue;
      }
      final score = _rankMatch(query: q, name: name, id: id);
      if (score >= 0) {
        localMatches.add(MapEntry(score, {
          'id': id,
          'name': name.isNotEmpty ? name : id,
          'inFriends': true,
        }));
      }
    }
    if (localMatches.isNotEmpty) {
      localMatches.sort((a, b) => b.key.compareTo(a.key));
      return localMatches.first.value;
    }

    try {
      final db = FirebaseFirestore.instance;
      final byDoc = await db
          .collection('elnaseh_usernames')
          .doc(norm)
          .get()
          .timeout(const Duration(seconds: 5));
      if (byDoc.exists && byDoc.data() != null) {
        final d = byDoc.data()!;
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

        if (!blockedByPeer && !_isBlockedLocally(name, id)) {
          return {
            'id': id,
            'name': name.isNotEmpty ? name : q,
            'inFriends': false,
          };
        }
      }

      final byId = await db
          .collection('elnaseh_usernames')
          .where('userId', isEqualTo: upper)
          .limit(1)
          .get()
          .timeout(const Duration(seconds: 5));
      if (byId.docs.isNotEmpty) {
        final d = byId.docs.first.data();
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

        if (!blockedByPeer && !_isBlockedLocally(name, id)) {
          return {
            'id': id,
            'name': name.isNotEmpty ? name : q,
            'inFriends': false,
          };
        }
      }
    } catch (_) {}

    return null;
  }

  Future<void> _openPeerChatSheet({
    required String peerName,
    required String peerId,
  }) async {
    final cleanName = peerName.trim();
    final cleanId = peerId.trim().toUpperCase();
    if (_isBlockedLocally(cleanName, cleanId)) {
      _setLookupNotice('المراسلة متوقفة بسبب الحظر المتبادل', isError: true);
      return;
    }

    final key = _peerThreadKey(name: cleanName, id: cleanId);
    final pair = [_accountId.trim().toUpperCase(), cleanId]..sort();
    final threadId = pair.join('_');
    final bool canUseCloud = cleanId.isNotEmpty && _accountId.isNotEmpty;

    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) {
          final inputCtrl = TextEditingController();
          final scrollCtrl = ScrollController();
          StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? chatSub;
          // ✅ نوع صحيح
          final List<Map<String, dynamic>> liveMessages = [];
          bool subStarted = false;

          void scrollToBottom() {
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (scrollCtrl.hasClients) {
                scrollCtrl.animateTo(
                  scrollCtrl.position.maxScrollExtent,
                  duration: const Duration(milliseconds: 200),
                  curve: Curves.easeOut,
                );
              }
            });
          }

          return StatefulBuilder(
            builder: (screenCtx, setScreenState) {
              if (canUseCloud && !subStarted) {
                subStarted = true;
                chatSub = FirebaseFirestore.instance
                    .collection('elnaseh_chats')
                    .doc(threadId)
                    .collection('messages')
                    .orderBy('createdAt', descending: false)
                    .snapshots()
                    .listen((snap) {
                  liveMessages.clear();
                  for (final d in snap.docs) {
                    final m = d.data();
                    liveMessages.add({
                      'text': (m['text'] ?? '').toString(),
                      'fromId': (m['fromId'] ?? '').toString(),
                      'fromName': (m['fromName'] ?? '').toString(),
                      'time': (m['timeLabel'] ?? '').toString(),
                    });
                  }
                  if (screenCtx.mounted) {
                    setScreenState(() {});
                    scrollToBottom();
                  }
                }, onError: (_) {});
              }

              final blockedNow = _isBlockedLocally(cleanName, cleanId);
              // ✅ نوع صحيح
              final localThread = List<Map<String, dynamic>>.from(
                _messagesByPeer[key] ?? const [],
              );
              final thread = canUseCloud ? liveMessages : localThread;

              Future<void> sendNow() async {
                final text = inputCtrl.text.trim();
                if (text.isEmpty) return;
                if (_isBlockedLocally(cleanName, cleanId)) {
                  _setLookupNotice(
                    'المراسلة متوقفة بسبب الحظر المتبادل',
                    isError: true,
                  );
                  if (screenCtx.mounted) setScreenState(() {});
                  return;
                }

                final entry = {
                  'text': text,
                  'fromId': _accountId,
                  'fromName': _accountName,
                  'time': TimeOfDay.now().format(context),
                };

                if (canUseCloud) {
                  try {
                    await FirebaseFirestore.instance
                        .collection('elnaseh_chats')
                        .doc(threadId)
                        .collection('messages')
                        .add({
                      'text': text,
                      'fromId': _accountId,
                      'fromName': _accountName,
                      'timeLabel': entry['time'],
                      'createdAt': FieldValue.serverTimestamp(),
                    }).timeout(const Duration(seconds: 5));
                  } catch (_) {}
                }

                setState(() {
                  _messagesByPeer.putIfAbsent(key, () => []).add(entry);
                });
                if (!canUseCloud && screenCtx.mounted) {
                  setScreenState(() {});
                }
                inputCtrl.clear();
                scrollToBottom();
                await _persistAndSync(syncCloud: false);
                _setLookupNotice(
                  'تم إرسال الرسالة إلى ${cleanName.isNotEmpty ? cleanName : cleanId}',
                );
              }

              return PopScope(
                canPop: true,
                onPopInvokedWithResult: (_, __) {
                  unawaited(chatSub?.cancel());
                  inputCtrl.dispose();
                  scrollCtrl.dispose();
                },
                child: Directionality(
                  textDirection: TextDirection.rtl,
                  child: Scaffold(
                    backgroundColor: _bgDark,
                    resizeToAvoidBottomInset: true,
                    appBar: AppBar(
                      backgroundColor: _surfaceDark,
                      elevation: 0,
                      leading: IconButton(
                        icon: const Icon(Icons.arrow_forward,
                            color: Colors.white),
                        onPressed: () async {
                          await chatSub?.cancel();
                          if (screenCtx.mounted) Navigator.pop(screenCtx);
                        },
                      ),
                      title: Row(
                        children: [
                          _buildAvatarBadge(
                            cleanName.isNotEmpty ? cleanName : cleanId,
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  cleanName.isNotEmpty ? cleanName : cleanId,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 15,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                                if (cleanId.isNotEmpty)
                                  Text(
                                    cleanId,
                                    style: const TextStyle(
                                      color: _accentCyan,
                                      fontSize: 11,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                    body: SafeArea(
                      top: false,
                      child: Column(
                        children: [
                          if (blockedNow)
                            Container(
                              width: double.infinity,
                              padding: const EdgeInsets.symmetric(
                                horizontal: 14,
                                vertical: 8,
                              ),
                              color: _accentRed.withOpacity(0.18),
                              child: const Text(
                                'المراسلة متوقفة بسبب الحظر المتبادل',
                                style: TextStyle(
                                  color: _accentRed,
                                  fontSize: 12,
                                  fontWeight: FontWeight.bold,
                                ),
                              ),
                            ),
                          Expanded(
                            child: thread.isEmpty
                                ? const Center(
                                    child: Text(
                                      'لا توجد رسائل سابقة مع هذا الحساب',
                                      style: TextStyle(
                                        color: Colors.white38,
                                        fontSize: 13,
                                      ),
                                    ),
                                  )
                                : ListView.separated(
                                    controller: scrollCtrl,
                                    padding: const EdgeInsets.fromLTRB(
                                        14, 14, 14, 16),
                                    itemCount: thread.length,
                                    separatorBuilder: (_, __) =>
                                        const SizedBox(height: 8),
                                    itemBuilder: (_, idx) {
                                      final m = thread[idx];
                                      final fromMe = (m['fromId'] ?? '')
                                              .toString()
                                              .toUpperCase() ==
                                          _accountId.toUpperCase();
                                      return Align(
                                        alignment: fromMe
                                            ? Alignment.centerLeft
                                            : Alignment.centerRight,
                                        child: Container(
                                          constraints: BoxConstraints(
                                            maxWidth:
                                                MediaQuery.of(screenCtx)
                                                        .size
                                                        .width *
                                                    0.78,
                                          ),
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 12,
                                            vertical: 9,
                                          ),
                                          decoration: BoxDecoration(
                                            color: fromMe
                                                ? _accentBlue.withOpacity(0.26)
                                                : _cardDark,
                                            borderRadius:
                                                BorderRadius.circular(14),
                                            border: Border.all(
                                              color: fromMe
                                                  ? _accentBlue
                                                      .withOpacity(0.45)
                                                  : Colors.white12,
                                            ),
                                          ),
                                          child: Column(
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                (m['text'] ?? '').toString(),
                                                style: const TextStyle(
                                                  color: Colors.white,
                                                  fontSize: 13.5,
                                                ),
                                              ),
                                              const SizedBox(height: 4),
                                              Text(
                                                (m['time'] ?? '').toString(),
                                                style: const TextStyle(
                                                  color: Colors.white54,
                                                  fontSize: 10.5,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      );
                                    },
                                  ),
                          ),
                          Container(
                            color: _surfaceDark,
                            padding: const EdgeInsets.fromLTRB(
                              12,
                              10,
                              12,
                              12,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: TextField(
                                    controller: inputCtrl,
                                    enabled: !blockedNow,
                                    textInputAction: TextInputAction.send,
                                    onSubmitted: (_) => unawaited(sendNow()),
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 13.5,
                                    ),
                                    decoration: InputDecoration(
                                      isDense: true,
                                      hintText: blockedNow
                                          ? 'المراسلة متوقفة'
                                          : 'اكتب رسالتك...',
                                      hintStyle: const TextStyle(
                                          color: Colors.white38),
                                      filled: true,
                                      fillColor: _cardDark,
                                      border: OutlineInputBorder(
                                        borderRadius:
                                            BorderRadius.circular(14),
                                        borderSide: BorderSide.none,
                                      ),
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 8),
                                ElevatedButton(
                                  style: ElevatedButton.styleFrom(
                                    backgroundColor: _accentBlue,
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 16,
                                      vertical: 12,
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14),
                                    ),
                                  ),
                                  onPressed: blockedNow
                                      ? null
                                      : () => unawaited(sendNow()),
                                  child: const Text(
                                    'إرسال',
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.bold,
                                      fontSize: 12.5,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          );
        },
      ),
    );
  }

  Future<void> _showFoundAccountDialog(Map<String, dynamic> found) async {
    final name = (found['name'] ?? '').toString().trim();
    final id = (found['id'] ?? '').toString().trim().toUpperCase();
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
              _buildAvatarBadge(name.isNotEmpty ? name : id),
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
            inFriends ? 'الحساب ضمن قائمة الأصدقاء' : 'تم العثور على الحساب',
            style: const TextStyle(
              color: _accentGreen,
              fontSize: 12.5,
              fontWeight: FontWeight.bold,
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
            TextButton(
              onPressed: () async {
                Navigator.pop(ctx);
                await _openPeerChatSheet(peerName: name, peerId: id);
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
                  Navigator.pop(ctx);
                  _quickAddCtrl.text = name.isNotEmpty ? name : id;
                  await _sendFriendRequest();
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
      _setLookupNotice('الحساب غير موجود', isError: true);
      return;
    }

    setState(() => _lookupBusy = true);
    final found = await _findRealAccountByQuery(raw);
    if (!mounted) return;
    setState(() => _lookupBusy = false);

    if (found == null) {
      _setLookupNotice('الحساب غير موجود', isError: true);
      return;
    }

    final foundName = (found['name'] ?? raw).toString();
    final foundId = (found['id'] ?? '').toString();
    _setLookupNotice(
      foundId.isNotEmpty
          ? 'تم العثور على الحساب: $foundName ($foundId)'
          : 'تم العثور على الحساب: $foundName',
      isError: false,
    );
    await _showFoundAccountDialog(found);
  }

  Future<void> _sendFriendRequest() async {
    if (_lookupBusy) return;
    final raw = _quickAddCtrl.text.trim();
    if (raw.isEmpty) {
      _setLookupNotice('الحساب غير موجود', isError: true);
      return;
    }
    final upper = raw.toUpperCase();
    if (_isBlockedLocally(raw, upper)) {
      _setLookupNotice('الحساب غير موجود', isError: true);
      return;
    }

    setState(() => _lookupBusy = true);
    final found = await _findRealAccountByQuery(raw);
    if (!mounted) return;
    setState(() => _lookupBusy = false);

    if (found == null) {
      _setLookupNotice('الحساب غير موجود', isError: true);
      return;
    }

    final resolvedName = (found['name'] ?? raw).toString().trim();
    final resolvedId = (found['id'] ?? '').toString().trim().toUpperCase();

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

    final targetDocKey = _normKey(resolvedName);
    if (targetDocKey.isNotEmpty && _accountId.isNotEmpty) {
      try {
        await FirebaseFirestore.instance
            .collection('elnaseh_usernames')
            .doc(targetDocKey)
            .collection('friend_requests')
            .doc(_accountId)
            .set({
          'fromId': _accountId,
          'fromName': _accountName,
          'createdAt': FieldValue.serverTimestamp(),
        }).timeout(const Duration(seconds: 5));
      } catch (_) {}
    }

    setState(() {
      _friendRequests.add({
        'id': resolvedId,
        'name': resolvedName,
        'outgoing': true,
      });
    });
    _quickAddCtrl.clear();
    await _persistAndSync(syncCloud: false);
    _setLookupNotice('تم إرسال طلب صداقة إلى $resolvedName');
  }

  Future<void> _acceptFriendRequest(Map<String, dynamic> req) async {
    final name = (req['name'] ?? '').toString().trim();
    final id = (req['id'] ?? '').toString().trim().toUpperCase();
    if (name.isEmpty && id.isEmpty) return;

    final myDocKey = _normKey(_accountName);
    final fromDocId = id.isNotEmpty ? id : _normKey(name);
    if (myDocKey.isNotEmpty && fromDocId.isNotEmpty) {
      try {
        await FirebaseFirestore.instance
            .collection('elnaseh_usernames')
            .doc(myDocKey)
            .collection('friend_requests')
            .doc(fromDocId)
            .delete()
            .timeout(const Duration(seconds: 4));
      } catch (_) {}
    }

    setState(() {
      _friendRequests.remove(req);
      _blocked.removeWhere((b) =>
          _normKey(b['name'] ?? '') == _normKey(name) ||
          (id.isNotEmpty && _normKey(b['id'] ?? '') == _normKey(id)));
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
    await _persistAndSync();
  }

  Future<void> _rejectFriendRequest(Map<String, dynamic> req) async {
    final outgoing = req['outgoing'] == true;
    final name = (req['name'] ?? '').toString().trim();
    final id = (req['id'] ?? '').toString().trim().toUpperCase();

    try {
      if (outgoing) {
        final targetKey = _normKey(name);
        if (targetKey.isNotEmpty && _accountId.isNotEmpty) {
          await FirebaseFirestore.instance
              .collection('elnaseh_usernames')
              .doc(targetKey)
              .collection('friend_requests')
              .doc(_accountId)
              .delete()
              .timeout(const Duration(seconds: 4));
        }
      } else {
        final myDocKey = _normKey(_accountName);
        final fromDocId = id.isNotEmpty ? id : _normKey(name);
        if (myDocKey.isNotEmpty && fromDocId.isNotEmpty) {
          await FirebaseFirestore.instance
              .collection('elnaseh_usernames')
              .doc(myDocKey)
              .collection('friend_requests')
              .doc(fromDocId)
              .delete()
              .timeout(const Duration(seconds: 4));
        }
      }
    } catch (_) {}

    setState(() {
      _friendRequests.remove(req);
    });
    await _persistAndSync(syncCloud: false);
  }

  Future<void> _toggleAllow(Map<String, dynamic> friend) async {
    final idx = _findFriendIndex(friend);
    if (idx < 0) return;
    final bound = _friends[idx];
    final name = (bound['name'] ?? '').toString();
    final id = (bound['id'] ?? '').toString();
    if (_isBlockedLocally(name, id) || bound['friendBlockedMe'] == true) {
      _setLookupNotice('ارفع الحظر أولاً لتفعيل السماح', isError: true);
      return;
    }
    final nextState = !(bound['radarOpen'] == true);
    setState(() {
      bound['radarOpen'] = nextState;
    });
    await _persistAndSync();
    _setLookupNotice(
      nextState ? 'تم تفعيل السماح لـ $name' : 'تم إيقاف السماح عن $name',
    );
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
    setState(() {
      bound['deadManSwitchEnabled'] = !currentlyOn;
    });
    await _persistAndSync();
    final totalNow = _countActiveDdm();
    _setLookupNotice(
      !currentlyOn
          ? 'تم تفعيل DDM لـ $name ($totalNow/$_maxDdmFriends)'
          : 'تم إيقاف DDM عن $name ($totalNow/$_maxDdmFriends)',
    );
  }

  Future<void> _openMessageForFriend(Map<String, dynamic> friend) async {
    final idx = _findFriendIndex(friend);
    final bound = idx >= 0 ? _friends[idx] : friend;
    final name = (bound['name'] ?? '').toString();
    final id = (bound['id'] ?? '').toString().trim().toUpperCase();
    await _openPeerChatSheet(peerName: name, peerId: id);
  }

  Future<void> _blockFriend(Map<String, dynamic> friend) async {
    final idx = _findFriendIndex(friend);
    if (idx < 0) return;
    final bound = _friends[idx];
    final name = (bound['name'] ?? '').toString().trim();
    final id = (bound['id'] ?? '').toString().trim().toUpperCase();
    final label = name.isNotEmpty ? name : id;
    setState(() {
      bound['radarOpen'] = false;
      bound['sosEnabled'] = false;
      bound['deadManSwitchEnabled'] = false;
      _friends.removeAt(idx);
      final already = _blocked.any((b) =>
          _normKey(b['name'] ?? '') == _normKey(name) ||
          (id.isNotEmpty && _normKey(b['id'] ?? '') == _normKey(id)));
      if (!already && (name.isNotEmpty || id.isNotEmpty)) {
        _blocked.add({'name': name, 'id': id});
      }
    });
    await _persistAndSync();
    _setLookupNotice(
      'تم حظر $label وإيقاف التواصل والظهور المتبادل بينكما فقط',
    );
  }

  Future<void> _unblockUser(Map<String, String> entry) async {
    final name = (entry['name'] ?? '').toString().trim();
    final id = (entry['id'] ?? '').toString().trim();
    setState(() {
      _blocked.removeWhere((b) =>
          _normKey(b['name'] ?? '') == _normKey(name) &&
          _normKey(b['id'] ?? '') == _normKey(id));
      final displayName = name.isNotEmpty ? name : id;
      if (displayName.isEmpty) return;
      final exists = _friends.any(
        (f) =>
            _normKey((f['name'] ?? '').toString()) == _normKey(displayName) ||
            (id.isNotEmpty &&
                (f['id'] ?? '').toString().toUpperCase() == id.toUpperCase()),
      );
      if (!exists) {
        _friends.add({
          'id': id,
          'name': displayName,
          'radarOpen': false,
          'friendAllowedMe': true,
          'friendBlockedMe': false,
          'sosEnabled': false,
          'deadManSwitchEnabled': false,
        });
      }
    });
    await _refreshPeerRadarStatuses();
    await _persistAndSync();
    _setLookupNotice('تم فك الحظر عن ${name.isNotEmpty ? name : id}');
  }

  Future<void> _changeVisibilityMode(String mode) async {
    setState(() => _visibilityMode = mode);
    await _persistAndSync();
    _setLookupNotice('تم تغيير وضع الظهور إلى: ${_visibilityLabel(mode)}');
  }

  String _visibilityLabel(String mode) {
    switch (mode) {
      case 'none':
        return 'لا أحد';
      case 'selected':
        return 'المحددون فقط';
      default:
        return 'الجميع';
    }
  }

  Widget _buildAvatarBadge(String label, {Color borderColor = _accentCyan}) {
    final clean = label.trim();
    final initial = clean.isNotEmpty ? clean.characters.first : '?';
    return Container(
      padding: const EdgeInsets.all(1.5),
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        border: Border.all(color: borderColor.withOpacity(0.55), width: 1.2),
      ),
      child: CircleAvatar(
        radius: 21,
        backgroundColor: _accentBlue.withOpacity(0.22),
        child: Text(
          initial,
          style: const TextStyle(
            color: Colors.white,
            fontSize: 16,
            fontWeight: FontWeight.bold,
          ),
        ),
      ),
    );
  }

  Widget _buildMetricChip(String label, Color color) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withOpacity(0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: color.withOpacity(0.35)),
      ),
      child: Text(
        label,
        style: TextStyle(
          color: color,
          fontSize: 11,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  Widget _buildVisibilitySelector() {
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
      child: Row(
        children: [
          const Text(
            'الظهور على الرادار:',
            style: TextStyle(color: Colors.white70, fontSize: 12),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: SegmentedButton<String>(
              style: SegmentedButton.styleFrom(
                backgroundColor: _cardDark,
                foregroundColor: Colors.white70,
                selectedForegroundColor: Colors.white,
                selectedBackgroundColor: _accentCyan.withOpacity(0.28),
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
          ),
        ],
      ),
    );
  }

  Widget _buildFriendsList({required bool onlyRadarOpen}) {
    final q = _searchQuery.trim();
    final scored = <MapEntry<int, Map<String, dynamic>>>[];

    for (final f in _friends) {
      final name = (f['name'] ?? '').toString();
      final id = (f['id'] ?? '').toString();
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
      return Center(
        child: Text(
          onlyRadarOpen
              ? 'لا يوجد أصدقاء ظاهرون على الرادار حالياً'
              : 'لا توجد حسابات مطابقة في القائمة',
          style: const TextStyle(color: Colors.white54, fontSize: 13),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 20),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (_, idx) {
        final item = items[idx];
        final name = (item['name'] ?? '').toString();
        final id = (item['id'] ?? '').toString();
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
                      ? _accentCyan.withOpacity(0.22)
                      : Colors.white10),
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  _buildAvatarBadge(
                    name,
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
                      backgroundColor: _accentRed.withOpacity(0.08),
                      side: const BorderSide(color: _accentRed),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () => unawaited(_blockFriend(item)),
                    icon:
                        const Icon(Icons.block, size: 15, color: _accentRed),
                    label: const Text(
                      'حظر',
                      style: TextStyle(
                        color: _accentRed,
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
                      backgroundColor: _accentBlue.withOpacity(0.1),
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
                ],
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildRequestsList() {
    final q = _searchQuery.trim();
    final items = _friendRequests.where((req) {
      if (q.isEmpty) return true;
      final n = (req['name'] ?? '').toString();
      final id = (req['id'] ?? '').toString();
      return _rankMatch(query: q, name: n, id: id) >= 0;
    }).toList();

    if (items.isEmpty) {
      return const Center(
        child: Text(
          'لا توجد طلبات صداقة حالياً',
          style: TextStyle(color: Colors.white54, fontSize: 13),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 20),
      itemCount: items.length,
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, idx) {
        final req = items[idx];
        final name = (req['name'] ?? '').toString();
        final id = (req['id'] ?? '').toString();
        final outgoing = req['outgoing'] == true;

        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          decoration: BoxDecoration(
            color: _cardDark,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: Colors.white10),
          ),
          child: Row(
            children: [
              _buildAvatarBadge(name),
              const SizedBox(width: 12),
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
                    if (id.isNotEmpty)
                      Text(
                        outgoing
                            ? '$id • طلب صداقة مرسل'
                            : '$id • طلب صداقة وارد',
                        style: const TextStyle(
                          color: _accentCyan,
                          fontSize: 11.5,
                        ),
                      ),
                  ],
                ),
              ),
              if (!outgoing) ...[
                ElevatedButton(
                  style: ElevatedButton.styleFrom(
                    backgroundColor: _accentBlue,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 10, vertical: 6),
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
              ],
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: _accentRed),
                  padding: const EdgeInsets.symmetric(
                      horizontal: 10, vertical: 6),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => unawaited(_rejectFriendRequest(req)),
                child: Text(
                  outgoing ? 'إلغاء' : 'رفض',
                  style:
                      const TextStyle(color: _accentRed, fontSize: 11.5),
                ),
              ),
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
      final name = (b['name'] ?? '');
      final id = (b['id'] ?? '');
      return _rankMatch(query: q, name: name, id: id) >= 0;
    }).toList();

    if (items.isEmpty) {
      return const Center(
        child: Text(
          'لا توجد حسابات محظورة',
          style: TextStyle(color: Colors.white54, fontSize: 13),
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.fromLTRB(14, 10, 14, 20),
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
              _buildAvatarBadge(label, borderColor: _accentRed),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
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
    final openCount =
        _friends.where((f) => _isFriendRadarOpenForMe(f)).length;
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
            IconButton(
              tooltip: 'تحديث حالة الرادار',
              icon: const Icon(Icons.refresh, color: _accentCyan),
              onPressed: () async {
                setState(() => _loading = true);
                await _refreshPeerRadarStatuses();
                await _persistAndSync(syncCloud: false);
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
            indicatorColor: _accentRed,
            labelColor: Colors.white,
            unselectedLabelColor: Colors.white54,
            tabs: [
              Tab(text: 'الأصدقاء ${_friends.length}'),
              Tab(text: 'الرادار $openCount'),
              Tab(text: 'الطلبات ${_friendRequests.length}'),
              Tab(text: 'المحظورون ${_blocked.length}'),
            ],
          ),
        ),
        body: _loading
            ? const Center(
                child: CircularProgressIndicator(color: _accentCyan))
            : Column(
                children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
                    child: Row(
                      children: [
                        _buildMetricChip(
                          'DDM $ddmCount/$_maxDdmFriends',
                          _accentAmber,
                        ),
                        const SizedBox(width: 8),
                        _buildMetricChip(
                          'الاستغاثة $sosCount (مفتوح)',
                          _accentRed,
                        ),
                        const SizedBox(width: 8),
                        _buildMetricChip(
                          'المحظورون ${_blocked.length}',
                          _accentCyan,
                        ),
                      ],
                    ),
                  ),
                  _buildVisibilitySelector(),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 6, 14, 6),
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _searchQuery = v),
                      style: const TextStyle(
                          color: Colors.white, fontSize: 13),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'بحث بالاسم أو المعرّف...',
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
                            onSubmitted: (val) =>
                                unawaited(_lookupAccountOnEnter(val)),
                            style: const TextStyle(
                                color: Colors.white, fontSize: 13),
                            decoration: InputDecoration(
                              isDense: true,
                              hintText:
                                  'إرسال طلب صداقة (اسم أو معرّف)...',
                              hintStyle:
                                  const TextStyle(color: Colors.white38),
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
                            backgroundColor: _accentRed,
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
                  if (_lookupBanner != null)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(14, 2, 14, 6),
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
                  Expanded(
                    child: TabBarView(
                      controller: _tabController,
                      children: [
                        _buildFriendsList(onlyRadarOpen: false),
                        _buildFriendsList(onlyRadarOpen: true),
                        _buildRequestsList(),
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
