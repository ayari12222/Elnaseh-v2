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
  static const Color _cardDark = Color(0xFF1E1E1E);
  static const Color _accentBlue = Color(0xFF1E88E5);
  static const Color _accentCyan = Color(0xFF00E5FF);
  static const Color _accentRed = Color(0xFFFE2C55);

  static const _demoFriendsSeed = [
    {
      'id': 'NS-2001',
      'name': 'سارة منصور',
      'radarOpen': true,
      'friendAllowedMe': true,
      'friendBlockedMe': false,
      'isDemo': true,
    },
    {
      'id': 'NS-2002',
      'name': 'يوسف التونسي',
      'radarOpen': false,
      'friendAllowedMe': false,
      'friendBlockedMe': false,
      'isDemo': true,
    },
    {
      'id': 'NS-2003',
      'name': 'مريم الزيدي',
      'radarOpen': true,
      'friendAllowedMe': true,
      'friendBlockedMe': false,
      'isDemo': true,
    },
    {
      'id': 'NS-2004',
      'name': 'كريم العبدلي',
      'radarOpen': false,
      'friendAllowedMe': true,
      'friendBlockedMe': false,
      'isDemo': true,
    },
  ];

  static const _demoRequestsSeed = [
    {
      'id': 'NS-3001',
      'name': 'ليلى بن عمر',
      'outgoing': false,
    },
    {
      'id': 'NS-3002',
      'name': 'آدم الساحلي',
      'outgoing': false,
    },
  ];

  late final TabController _tabController;
  final TextEditingController _searchCtrl = TextEditingController();
  final TextEditingController _quickAddCtrl = TextEditingController();

  String _accountId = 'NS-6640';
  String _accountName = 'احمد 12';
  String _searchQuery = '';
  bool _loading = true;

  var _friends = [];
  var _friendRequests = [];
  var _blocked = [];
  String _visibilityMode = 'all';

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
    _tabController.dispose();
    _searchCtrl.dispose();
    _quickAddCtrl.dispose();
    super.dispose();
  }

  Future _friendsJsonFile() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/elnaseh_friends.json');
  }

  String _normKey(String raw) {
    return raw.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  }

  bool _isFriendRadarOpenForMe(Map friend) {
    if (_visibilityMode == 'none') return false;
    final blockedByFriend = friend['friendBlockedMe'] == true;
    if (blockedByFriend) return false;
    final friendAllowsMe = friend['friendAllowedMe'] != false;
    if (!friendAllowsMe) return false;
    if (_visibilityMode == 'all') return true;
    return friend['radarOpen'] == true;
  }

  Future _refreshPeerRadarStatuses() async {
    try {
      final db = FirebaseFirestore.instance;
      for (final friend in _friends) {
        if (friend is! Map) continue;
        if (friend['isDemo'] == true) continue;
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
          final data = snap.data() as Map;
          final peerMode =
              (data['radarVisibilityMode'] ?? 'all').toString().trim();
          final rawAllowedIds = data['allowedRadarFriendIds'];
          final allowedIds = (rawAllowedIds is Iterable ? rawAllowedIds : const [])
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
        }
      }
    } catch (_) {}
  }

  Future _loadData() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final prefName = (prefs.getString('elnaseh_user_name_v1') ??
              prefs.getString('userName') ??
              '')
          .trim();
      if (prefName.isNotEmpty) _accountName = prefName;

      _visibilityMode =
          (prefs.getString('radarVisibilityMode') ?? 'all').trim();
      _blocked = (prefs.getStringList('elnaseh_blocked_users_v1') ?? [])
          .map((e) => e.toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();

      final openRadar =
          (prefs.getStringList('elnaseh_radar_open_friends_v1') ?? [])
              .map((e) => _normKey(e.toString()))
              .toSet();

      final Map merged = {};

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
                merged[key] = {
                  'id': id.isNotEmpty
                      ? id
                      : 'NS-${(key.hashCode.abs() % 9000) + 1000}',
                  'name': name.isNotEmpty ? name : id,
                  'radarOpen': item['canSeeMeOnRadar'] is bool
                      ? item['canSeeMeOnRadar']
                      : (openRadar.contains(_normKey(name)) ||
                          openRadar.contains(_normKey(id))),
                  'friendAllowedMe': item['friendAllowedMe'] != false,
                  'friendBlockedMe': item['friendBlockedMe'] == true,
                  'isDemo': item['isDemo'] == true,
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
        if (!merged.containsKey(key)) {
          merged[key] = {
            'id': key.startsWith('NS-') ? key : 'FR-$key',
            'name': name,
            'radarOpen': openRadar.contains(_normKey(name)),
            'friendAllowedMe': true,
            'friendBlockedMe': false,
            'isDemo': false,
          };
        }
      }

      final syncSvc = FriendSyncService();
      for (final rawId in syncSvc.radarFriendIds) {
        final id = rawId.toString().trim().toUpperCase();
        if (id.isEmpty) continue;
        if (!merged.containsKey(id)) {
          merged[id] = {
            'id': id,
            'name': id,
            'radarOpen': true,
            'friendAllowedMe': true,
            'friendBlockedMe': false,
            'isDemo': false,
          };
        }
      }

      final seededFlag = prefs.getBool('elnaseh_demo_4_seeded_v1') ?? false;
      if (!seededFlag) {
        for (final demo in _demoFriendsSeed) {
          final idKey = (demo['id'] ?? '').toString().toUpperCase();
          final nameKey = _normKey((demo['name'] ?? '').toString());
          final alreadyExists = merged.values.any((existing) {
            if (existing is! Map) return false;
            return (existing['id'] ?? '').toString().toUpperCase() == idKey ||
                _normKey((existing['name'] ?? '').toString()) == nameKey;
          });
          final isBlocked =
              _blocked.any((b) => _normKey(b.toString()) == nameKey);
          if (!alreadyExists && !isBlocked) {
            merged[idKey] = Map.from(demo);
          }
        }
        await prefs.setBool('elnaseh_demo_4_seeded_v1', true);
      }

      final rawRequests = prefs.getString('elnaseh_friend_requests_v1');
      if (rawRequests != null && rawRequests.trim().isNotEmpty) {
        final decodedReq = jsonDecode(rawRequests);
        if (decodedReq is Iterable) {
          _friendRequests = decodedReq
              .where((m) => m is Map)
              .map((m) => Map.from(m as Map))
              .toList();
        }
      } else {
        _friendRequests =
            _demoRequestsSeed.map((e) => Map.from(e as Map)).toList();
      }

      _friends = merged.values.toList()
        ..sort((a, b) => (a['name'] ?? '')
            .toString()
            .toLowerCase()
            .compareTo((b['name'] ?? '').toString().toLowerCase()));

      await _refreshPeerRadarStatuses();
      await _persistAndSync(syncCloud: false);
    } catch (_) {}

    if (mounted) setState(() => _loading = false);
  }

  Future _persistAndSync({bool syncCloud = true}) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final names = _friends
          .map((e) => (e is Map ? (e['name'] ?? '') : '').toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
      final openNames = _friends
          .where((e) => e is Map && e['radarOpen'] == true)
          .map((e) => (e['name'] ?? '').toString().trim())
          .where((e) => e.isNotEmpty)
          .toList();
      final allowedIds = _friends
          .where((e) => e is Map && e['radarOpen'] == true)
          .map((e) => (e['id'] ?? '').toString().trim().toUpperCase())
          .where((e) => e.isNotEmpty)
          .toList();

      await prefs.setStringList(
          'elnaseh_friends_list_v1', names.map((e) => e.toString()).toList());
      await prefs.setStringList('elnaseh_radar_open_friends_v1',
          openNames.map((e) => e.toString()).toList());
      await prefs.setStringList(
          'allowedRadarFriendIds', allowedIds.map((e) => e.toString()).toList());
      await prefs.setStringList(
          'elnaseh_blocked_users_v1', _blocked.map((e) => e.toString()).toList());
      await prefs.setString(
          'elnaseh_friend_requests_v1', jsonEncode(_friendRequests));

      final fFile = await _friendsJsonFile();
      final jsonList = _friends
          .where((e) => e is Map)
          .map((e) => {
                'id': e['id'],
                'name': e['name'],
                'canSeeMeOnRadar': e['radarOpen'] ?? true,
                'friendAllowedMe': e['friendAllowedMe'] ?? true,
                'friendBlockedMe': e['friendBlockedMe'] ?? false,
                'isDemo': e['isDemo'] ?? false,
                'blocked': false,
              })
          .toList();
      await fFile.writeAsString(jsonEncode(jsonList), flush: true);

      final syncSvc = FriendSyncService();
      syncSvc.updateAccountIdentity(
        accountId: _accountId,
        accountName: _accountName,
      );
      final payload = _friends.where((e) => e is Map).map((e) {
        final id = (e['id'] ?? '').toString().toUpperCase();
        final visibleNow = _isFriendRadarOpenForMe(e as Map);
        return {
          'id': id,
          'name': e['name'],
          'radarVisible': visibleNow,
          'friendAllowedMe': e['friendAllowedMe'] != false,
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
                openNames.map((e) => _normKey(e.toString())).toList(),
            'blockedUsers':
                _blocked.map((e) => _normKey(e.toString())).toList(),
            'updatedAt': FieldValue.serverTimestamp(),
          }, SetOptions(merge: true)).timeout(const Duration(seconds: 5));
        }
      }
    } catch (_) {}
  }

  Future _sendFriendRequest() async {
    final raw = _quickAddCtrl.text.trim();
    if (raw.isEmpty) return;
    final upper = raw.toUpperCase();
    final alreadyFriend = _friends.any(
      (f) =>
          f is Map &&
          (_normKey((f['name'] ?? '').toString()) == _normKey(raw) ||
              (f['id'] ?? '').toString().toUpperCase() == upper),
    );
    if (alreadyFriend) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('هذا الحساب موجود بالفعل في الأصدقاء')),
        );
      }
      return;
    }

    final existsReq = _friendRequests.any(
      (r) =>
          r is Map &&
          (_normKey((r['name'] ?? '').toString()) == _normKey(raw) ||
              (r['id'] ?? '').toString().toUpperCase() == upper),
    );

    if (!existsReq) {
      setState(() {
        _friendRequests.add({
          'id': upper.startsWith('NS-')
              ? upper
              : 'NS-${(raw.hashCode.abs() % 9000) + 1000}',
          'name': raw,
          'outgoing': true,
        });
        _blocked.removeWhere((b) => _normKey(b.toString()) == _normKey(raw));
      });
      _quickAddCtrl.clear();
      await _persistAndSync(syncCloud: false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('تم إرسال طلب صداقة إلى $raw')),
        );
      }
    }
  }

  Future _acceptFriendRequest(Map req) async {
    final name = (req['name'] ?? '').toString().trim();
    final id = (req['id'] ?? '').toString().trim().toUpperCase();
    if (name.isEmpty) return;

    setState(() {
      _friendRequests.remove(req);
      _blocked.removeWhere((b) => _normKey(b.toString()) == _normKey(name));
      final exists = _friends.any(
        (f) =>
            f is Map &&
            (_normKey((f['name'] ?? '').toString()) == _normKey(name) ||
                (f['id'] ?? '').toString().toUpperCase() == id),
      );
      if (!exists) {
        _friends.add({
          'id': id.isNotEmpty
              ? id
              : 'NS-${(name.hashCode.abs() % 9000) + 1000}',
          'name': name,
          'radarOpen': true,
          'friendAllowedMe': true,
          'friendBlockedMe': false,
          'isDemo': false,
        });
        _friends.sort((a, b) => (a['name'] ?? '')
            .toString()
            .toLowerCase()
            .compareTo((b['name'] ?? '').toString().toLowerCase()));
      }
    });
    await _persistAndSync();
  }

  Future _rejectFriendRequest(Map req) async {
    setState(() {
      _friendRequests.remove(req);
    });
    await _persistAndSync(syncCloud: false);
  }

  Future _toggleRadar(Map friend) async {
    setState(() {
      if (_visibilityMode != 'selected') {
        _visibilityMode = 'selected';
      }
      friend['radarOpen'] = !(friend['radarOpen'] == true);
    });
    await _persistAndSync();
  }

  Future _blockFriend(Map friend) async {
    final name = (friend['name'] ?? '').toString();
    setState(() {
      _friends.remove(friend);
      if (name.isNotEmpty &&
          !_blocked.any((b) => _normKey(b.toString()) == _normKey(name))) {
        _blocked.add(name);
      }
    });
    await _persistAndSync();
  }

  Future _unblockUser(String name) async {
    setState(() {
      _blocked.removeWhere((b) => _normKey(b.toString()) == _normKey(name));
      _friends.add({
        'id': 'NS-${(name.hashCode.abs() % 9000) + 1000}',
        'name': name,
        'radarOpen': true,
        'friendAllowedMe': true,
        'friendBlockedMe': false,
        'isDemo': false,
      });
    });
    await _refreshPeerRadarStatuses();
    await _persistAndSync();
  }

  Widget _buildAvatarBadge(String label) {
    final clean = label.trim();
    final initial = clean.isNotEmpty ? clean.characters.first : '?';
    return CircleAvatar(
      radius: 23,
      backgroundColor: _accentBlue.withOpacity(0.2),
      child: Text(
        initial,
        style: const TextStyle(
          color: _accentCyan,
          fontSize: 18,
          fontWeight: FontWeight.bold,
        ),
      ),
    );
  }

  Widget _buildFriendsList({required bool onlyRadarOpen}) {
    final q = _searchQuery.trim().toLowerCase();
    final items = _friends.where((f) {
      if (f is! Map) return false;
      final radarVisible = _isFriendRadarOpenForMe(f);
      if (onlyRadarOpen && !radarVisible) {
        return false;
      }
      if (q.isEmpty) return true;
      final n = (f['name'] ?? '').toString().toLowerCase();
      final id = (f['id'] ?? '').toString().toLowerCase();
      return n.contains(q) || id.contains(q);
    }).toList();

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
      separatorBuilder: (_, __) => const SizedBox(height: 8),
      itemBuilder: (_, idx) {
        final item = items[idx] as Map;
        final name = (item['name'] ?? '').toString();
        final id = (item['id'] ?? '').toString();
        final radarOpen = _isFriendRadarOpenForMe(item);
        final myPermissionOpen = item['radarOpen'] == true;
        final peerAllowsMe = item['friendAllowedMe'] != false;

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
                    const SizedBox(height: 2),
                    Text(
                      !peerAllowsMe
                          ? '$id • راداره مغلق عنك'
                          : (myPermissionOpen
                              ? '$id • الرادار مفتوح بينكما'
                              : '$id • رادارك مغلق عنه'),
                      style: TextStyle(
                        color: radarOpen
                            ? Colors.lightGreenAccent
                            : Colors.amberAccent,
                        fontSize: 11.5,
                      ),
                    ),
                  ],
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  backgroundColor: radarOpen
                      ? _accentRed
                      : Colors.white.withOpacity(0.08),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => unawaited(_toggleRadar(item)),
                child: Text(
                  radarOpen ? 'الرادار مفتوح' : 'الرادار مغلق',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 11.5,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              IconButton(
                tooltip: 'حظر',
                icon:
                    const Icon(Icons.block, color: Colors.amberAccent, size: 20),
                onPressed: () => unawaited(_blockFriend(item)),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildRequestsList() {
    final q = _searchQuery.trim().toLowerCase();
    final items = _friendRequests.where((r) {
      if (r is! Map) return false;
      if (q.isEmpty) return true;
      final n = (r['name'] ?? '').toString().toLowerCase();
      final id = (r['id'] ?? '').toString().toLowerCase();
      return n.contains(q) || id.contains(q);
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
        final req = items[idx] as Map;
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
                    const SizedBox(height: 2),
                    Text(
                      outgoing ? '$id • طلب صداقة مرسل' : '$id • طلب صداقة وارد',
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
              ],
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: _accentRed),
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => unawaited(_rejectFriendRequest(req)),
                child: Text(
                  outgoing ? 'إلغاء' : 'رفض',
                  style: const TextStyle(color: _accentRed, fontSize: 11.5),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildBlockedList() {
    final q = _searchQuery.trim().toLowerCase();
    final items = _blocked
        .where((b) => q.isEmpty || b.toString().toLowerCase().contains(q))
        .toList();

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
        final name = items[idx].toString();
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
                child: Text(
                  name,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 14,
                    fontWeight: FontWeight.bold,
                  ),
                ),
              ),
              OutlinedButton(
                style: OutlinedButton.styleFrom(
                  side: const BorderSide(color: _accentCyan),
                ),
                onPressed: () => unawaited(_unblockUser(name)),
                child: const Text(
                  'فك الحظر',
                  style: TextStyle(color: _accentCyan, fontSize: 12),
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
        _friends.where((f) => f is Map && _isFriendRadarOpenForMe(f)).length;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Scaffold(
        backgroundColor: _bgDark,
        appBar: AppBar(
          backgroundColor: _cardDark,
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
              Text(
                _accountName,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                ),
              ),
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
            ? const Center(child: CircularProgressIndicator(color: _accentCyan))
            : Column(
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
                    child: TextField(
                      controller: _searchCtrl,
                      onChanged: (v) => setState(() => _searchQuery = v),
                      style: const TextStyle(color: Colors.white, fontSize: 13),
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'بحث بالاسم أو المعرّف...',
                        hintStyle: const TextStyle(color: Colors.white38),
                        prefixIcon:
                            const Icon(Icons.search, color: Colors.white54),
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
                    padding: const EdgeInsets.fromLTRB(14, 4, 14, 6),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _quickAddCtrl,
                            style: const TextStyle(
                                color: Colors.white, fontSize: 13),
                            decoration: InputDecoration(
                              isDense: true,
                              hintText: 'إرسال طلب صداقة (اسم أو معرّف)...',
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
                            backgroundColor: _accentRed,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: () => unawaited(_sendFriendRequest()),
                          child: const Text(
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
