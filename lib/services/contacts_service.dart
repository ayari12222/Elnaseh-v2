import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../models/trusted_contact.dart';

class ContactsService {
  ContactsService._();
  static final ContactsService instance = ContactsService._();

  static const String _contactsPrefix = 'elnaseh_trusted_contacts_v1_';
  static const String _knownUsersKey = 'elnaseh_known_users_cache_v1';

  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;

  final Map _cache = {};
  var _knownUsersCache;

  String _keyForOwner(String ownerUserId) {
    return '$_contactsPrefix$ownerUserId';
  }

  Future loadContacts(String ownerUserId) async {
    if (_cache.containsKey(ownerUserId)) {
      return List.unmodifiable(_cache[ownerUserId]);
    }

    final raw = await _storage.read(key: _keyForOwner(ownerUserId));
    if (raw == null) {
      _cache[ownerUserId] = [];
      return const [];
    }
    if (raw.trim().isEmpty) {
      _cache[ownerUserId] = [];
      return const [];
    }

    final decoded = jsonDecode(raw);
    final list = [];
    for (final item in decoded) {
      list.add(TrustedContact.fromMap(item));
    }

    _cache[ownerUserId] = list;
    return List.unmodifiable(list);
  }

  Future isFriend(String ownerUserId, String targetUserId) async {
    final cleanTarget = targetUserId.trim().toUpperCase();
    if (cleanTarget.isEmpty) return false;
    final list = await loadContacts(ownerUserId);
    for (final c in list) {
      if (c.friendId.toString().trim().toUpperCase() == cleanTarget) {
        return true;
      }
    }
    return false;
  }

  Future _loadKnownUsers() async {
    if (_knownUsersCache != null) {
      return _knownUsersCache;
    }

    final raw = await _storage.read(key: _knownUsersKey);
    if (raw == null) {
      _knownUsersCache = {};
      return _knownUsersCache;
    }
    if (raw.trim().isEmpty) {
      _knownUsersCache = {};
      return _knownUsersCache;
    }

    _knownUsersCache = jsonDecode(raw);
    return _knownUsersCache;
  }

  Future _saveKnownUser(String key, Map userData) async {
    final map = await _loadKnownUsers();
    map[key.toUpperCase()] = userData;
    await _storage.write(key: _knownUsersKey, value: jsonEncode(map));
  }

  Map _mergeUserDoc(String docId, Map data) {
    final result = {};
    result['id'] = docId;
    for (final entry in data.entries) {
      result[entry.key] = entry.value;
    }
    return result;
  }

  String _extractAvatar(Map docData) {
    final keys = [
      'photoUrl',
      'avatarUrl',
      'imageUrl',
      'profileImageUrl',
      'photo',
      'avatar',
    ];
    for (final k in keys) {
      final v = (docData[k] ?? '').toString().trim();
      if (v.isNotEmpty) return v;
    }
    return '';
  }

  Future _queryRemoteUser(String query) async {
    final cleaned = query.trim();
    if (cleaned.isEmpty) {
      return null;
    }

    final upper = cleaned.toUpperCase();
    final col = _firestore.collection('elnaseh_usernames');

    final directUpper =
        await col.doc(upper).get().timeout(const Duration(seconds: 6));
    if (directUpper.exists) {
      final data = directUpper.data();
      if (data != null) {
        return _mergeUserDoc(directUpper.id, data);
      }
    }

    final directRaw =
        await col.doc(cleaned).get().timeout(const Duration(seconds: 6));
    if (directRaw.exists) {
      final data = directRaw.data();
      if (data != null) {
        return _mergeUserDoc(directRaw.id, data);
      }
    }

    final snapCode = await col
        .where('code', isEqualTo: upper)
        .limit(1)
        .get()
        .timeout(const Duration(seconds: 6));
    if (snapCode.docs.isNotEmpty) {
      final doc = snapCode.docs.first;
      return _mergeUserDoc(doc.id, doc.data());
    }

    final snapAccount = await col
        .where('accountId', isEqualTo: upper)
        .limit(1)
        .get()
        .timeout(const Duration(seconds: 6));
    if (snapAccount.docs.isNotEmpty) {
      final doc = snapAccount.docs.first;
      return _mergeUserDoc(doc.id, doc.data());
    }

    final snapUsername = await col
        .where('username', isEqualTo: cleaned)
        .limit(1)
        .get()
        .timeout(const Duration(seconds: 6));
    if (snapUsername.docs.isNotEmpty) {
      final doc = snapUsername.docs.first;
      return _mergeUserDoc(doc.id, doc.data());
    }

    final snapUid = await col
        .where('uid', isEqualTo: cleaned)
        .limit(1)
        .get()
        .timeout(const Duration(seconds: 6));
    if (snapUid.docs.isNotEmpty) {
      final doc = snapUid.docs.first;
      return _mergeUserDoc(doc.id, doc.data());
    }

    return null;
  }

  Future findAccountByNameOrId(String query) async {
    final cleaned = query.trim();
    if (cleaned.isEmpty) return null;

    try {
      final remote = await _queryRemoteUser(cleaned);
      if (remote != null && remote is Map) {
        final resolvedId = _pickId(remote, cleaned.toUpperCase());
        final resolvedName = _pickName(remote, '');
        return {
          'userId': resolvedId,
          'displayName': resolvedName.isNotEmpty ? resolvedName : resolvedId,
          'avatarUrl': _extractAvatar(remote),
        };
      }
    } catch (_) {}

    return null;
  }

  String _pickId(Map remoteUser, String fallbackId) {
    if (remoteUser['code'] != null &&
        remoteUser['code'].toString().trim().isNotEmpty) {
      return remoteUser['code'].toString().trim().toUpperCase();
    }
    if (remoteUser['accountId'] != null &&
        remoteUser['accountId'].toString().trim().isNotEmpty) {
      return remoteUser['accountId'].toString().trim().toUpperCase();
    }
    if (remoteUser['id'] != null &&
        remoteUser['id'].toString().trim().isNotEmpty) {
      return remoteUser['id'].toString().trim().toUpperCase();
    }
    return fallbackId;
  }

  String _pickName(Map remoteUser, String fallbackName) {
    if (remoteUser['displayName'] != null &&
        remoteUser['displayName'].toString().trim().isNotEmpty) {
      return remoteUser['displayName'].toString().trim();
    }
    if (remoteUser['name'] != null &&
        remoteUser['name'].toString().trim().isNotEmpty) {
      return remoteUser['name'].toString().trim();
    }
    if (remoteUser['username'] != null &&
        remoteUser['username'].toString().trim().isNotEmpty) {
      return remoteUser['username'].toString().trim();
    }
    return fallbackName.trim();
  }

  Future addOrUpdateContact({
    required String ownerUserId,
    required String friendId,
    required String displayName,
    bool isTrusted = true,
  }) async {
    final cleanedFriendId = friendId.trim().toUpperCase();
    if (cleanedFriendId.isEmpty) {
      throw ArgumentError('معرف الصديق مطلوب');
    }

    final currentList = List.from(await loadContacts(ownerUserId));

    try {
      final remoteUser = await _queryRemoteUser(cleanedFriendId);

      if (remoteUser == null) {
        throw StateError(
          'هذا الحساب غير مسجل في التطبيق بعد ولا يمكن اضافة مستخدم غير موجود',
        );
      }

      final verifiedId = _pickId(remoteUser, cleanedFriendId);
      final verifiedName = _pickName(remoteUser, displayName);

      if (verifiedName.isEmpty) {
        throw ArgumentError('اسم الصديق غير متوفر في الحساب المسجل');
      }

      await _saveKnownUser(verifiedId, {
        'id': verifiedId,
        'displayName': verifiedName,
        'verified': true,
      });

      _upsertLocalContact(
        list: currentList,
        ownerUserId: ownerUserId,
        friendId: verifiedId,
        displayName: verifiedName,
        isTrusted: isTrusted,
      );

      await _saveList(ownerUserId, currentList);
      return List.unmodifiable(currentList);
    } on StateError {
      rethrow;
    } on ArgumentError {
      rethrow;
    } catch (e) {
      final knownUsers = await _loadKnownUsers();
      final cachedUser = knownUsers[cleanedFriendId];

      var fallbackName = cleanedFriendId;
      if (cachedUser != null &&
          cachedUser['displayName'] != null &&
          cachedUser['displayName'].toString().trim().isNotEmpty) {
        fallbackName = cachedUser['displayName'].toString().trim();
      } else if (displayName.trim().isNotEmpty) {
        fallbackName = displayName.trim();
      }

      _upsertLocalContact(
        list: currentList,
        ownerUserId: ownerUserId,
        friendId: cleanedFriendId,
        displayName: fallbackName,
        isTrusted: isTrusted,
      );

      await _saveList(ownerUserId, currentList);
      return List.unmodifiable(currentList);
    }
  }

  Future syncPendingContacts(String ownerUserId) async {
    final currentList = List.from(await loadContacts(ownerUserId));
    if (currentList.isEmpty) {
      return const [];
    }

    var changed = false;
    final updatedList = [];

    for (final contact in currentList) {
      try {
        final remoteUser = await _queryRemoteUser(contact.friendId);
        if (remoteUser == null) {
          changed = true;
          continue;
        }

        final verifiedName = _pickName(remoteUser, contact.displayName);

        await _saveKnownUser(contact.friendId, {
          'id': contact.friendId,
          'displayName':
              verifiedName.isNotEmpty ? verifiedName : contact.displayName,
          'verified': true,
        });

        if (verifiedName.isNotEmpty && verifiedName != contact.displayName) {
          updatedList.add(contact.copyWith(displayName: verifiedName));
          changed = true;
        } else {
          updatedList.add(contact);
        }
      } catch (e) {
        updatedList.add(contact);
      }
    }

    if (changed) {
      await _saveList(ownerUserId, updatedList);
    }
    return List.unmodifiable(updatedList);
  }

  void _upsertLocalContact({
    required List list,
    required String ownerUserId,
    required String friendId,
    required String displayName,
    required bool isTrusted,
  }) {
    var foundIndex = -1;
    for (var i = 0; i < list.length; i++) {
      if (list[i].friendId == friendId) {
        foundIndex = i;
        break;
      }
    }

    if (foundIndex >= 0) {
      list[foundIndex] = list[foundIndex].copyWith(
        displayName: displayName,
        isTrusted: isTrusted,
      );
    } else {
      list.add(
        TrustedContact(
          friendId: friendId,
          ownerUserId: ownerUserId,
          displayName: displayName,
          isTrusted: isTrusted,
          addedAt: DateTime.now(),
        ),
      );
    }
  }

  Future updateRadarSighting({
    required String ownerUserId,
    required String friendId,
    required double distanceMeters,
    DateTime? seenAt,
  }) async {
    final cleanedFriendId = friendId.trim().toUpperCase();
    final currentList = List.from(await loadContacts(ownerUserId));

    for (var i = 0; i < currentList.length; i++) {
      if (currentList[i].friendId == cleanedFriendId) {
        currentList[i] = currentList[i].copyWith(
          lastSeenAt: seenAt ?? DateTime.now(),
          lastKnownDistanceMeters: distanceMeters,
        );
        await _saveList(ownerUserId, currentList);
        break;
      }
    }

    return List.unmodifiable(currentList);
  }

  Future removeContact({
    required String ownerUserId,
    required String friendId,
  }) async {
    final cleanedFriendId = friendId.trim().toUpperCase();
    final currentList = List.from(await loadContacts(ownerUserId));
    currentList.removeWhere((c) => c.friendId == cleanedFriendId);

    await _saveList(ownerUserId, currentList);
    return List.unmodifiable(currentList);
  }

  List _serializeContacts(List contacts) {
    final result = [];
    for (final c in contacts) {
      result.add(c.toMap());
    }
    return result;
  }

  Future _saveList(
    String ownerUserId,
    List contacts,
  ) async {
    final encoded = jsonEncode(_serializeContacts(contacts));
    await _storage.write(key: _keyForOwner(ownerUserId), value: encoded);
    _cache[ownerUserId] = contacts;
  }
}
