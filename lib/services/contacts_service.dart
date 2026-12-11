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
    if (raw == null || raw.trim().isEmpty) {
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

  Future _loadKnownUsers() async {
    if (_knownUsersCache != null) return _knownUsersCache;
    final raw = await _storage.read(key: _knownUsersKey);
    if (raw == null || raw.trim().isEmpty) {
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

  Future _queryRemoteUser(String query) async {
    final cleaned = query.trim();
    if (cleaned.isEmpty) return null;

    final upper = cleaned.toUpperCase();
    final col = _firestore.collection('elnaseh_usernames');

    final directUpper = await col.doc(upper).get().timeout(const Duration(seconds: 6));
    if (directUpper.exists && directUpper.data() != null) {
      final data = directUpper.data();
      return {'id': directUpper.id, ...?data};
    }

    final directRaw = await col.doc(cleaned).get().timeout(const Duration(seconds: 6));
    if (directRaw.exists && directRaw.data() != null) {
      final data = directRaw.data();
      return {'id': directRaw.id, ...?data};
    }

    final snapCode = await col.where('code', isEqualTo: upper).limit(1).get().timeout(const Duration(seconds: 6));
    if (snapCode.docs.isNotEmpty) {
      final doc = snapCode.docs.first;
      return {'id': doc.id, ...doc.data()};
    }

    final snapAccount = await col.where('accountId', isEqualTo: upper).limit(1).get().timeout(const Duration(seconds: 6));
    if (snapAccount.docs.isNotEmpty) {
      final doc = snapAccount.docs.first;
      return {'id': doc.id, ...doc.data()};
    }

    final snapUsername = await col.where('username', isEqualTo: cleaned).limit(1).get().timeout(const Duration(seconds: 6));
    if (snapUsername.docs.isNotEmpty) {
      final doc = snapUsername.docs.first;
      return {'id': doc.id, ...doc.data()};
    }

    final snapUid = await col.where('uid', isEqualTo: cleaned).limit(1).get().timeout(const Duration(seconds: 6));
    if (snapUid.docs.isNotEmpty) {
      final doc = snapUid.docs.first;
      return {'id': doc.id, ...doc.data()};
    }

    return null;
  }

  Future addOrUpdateContact({
    required String ownerUserId,
    required String friendId,
    required String displayName,
    bool isTrusted = true,
  }) async {
    final cleanedFriendId = friendId.trim().toUpperCase();
    if (cleanedFriendId.isEmpty) {
      throw ArgumentError('معرّف الصديق مطلوب');
    }

    final currentList = List.from(await loadContacts(ownerUserId));

    try {
      final remoteUser = await _queryRemoteUser(cleanedFriendId);

      if (remoteUser == null) {
        throw StateError(
          'هذا الحساب غير مسجل في التطبيق بعد. لا يمكن إضافة مستخدم غير موجود.',
        );
      }

      final verifiedId = (remoteUser['code'] ??
              remoteUser['accountId'] ??
              remoteUser['id'] ??
              cleanedFriendId)
          .toString()
          .trim()
          .toUpperCase();

      final verifiedName = (remoteUser['displayName'] ??
              remoteUser['name'] ??
              remoteUser['username'] ??
              displayName)
          .toString()
          .trim();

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
    } catch (_) {
      final knownUsers = await _loadKnownUsers();
      final cachedUser = knownUsers[cleanedFriendId];

      final fallbackName = (cachedUser?['displayName'] ??
              (displayName.trim().isNotEmpty ? displayName.trim() : cleanedFriendId))
          .toString()
          .trim();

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
    if (currentList.isEmpty) return const [];

    var changed = false;
    final updatedList = [];

    for (final contact in currentList) {
      try {
        final remoteUser = await _queryRemoteUser(contact.friendId);
        if (remoteUser == null) {
          changed = true;
          continue;
        }

        final verifiedName = (remoteUser['displayName'] ??
                remoteUser['name'] ??
                remoteUser['username'] ??
                contact.displayName)
            .toString()
            .trim();

        await _saveKnownUser(contact.friendId, {
          'id': contact.friendId,
          'displayName': verifiedName.isNotEmpty ? verifiedName : contact.displayName,
          'verified': true,
        });

        if (verifiedName.isNotEmpty && verifiedName != contact.displayName) {
          updatedList.add(contact.copyWith(displayName: verifiedName));
          changed = true;
        } else {
          updatedList.add(contact);
        }
      } catch (_) {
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
    final index = list.indexWhere((c) => c.friendId == friendId);
    if (index >= 0) {
      list[index] = list[index].copyWith(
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
    final index = currentList.indexWhere((c) => c.friendId == cleanedFriendId);

    if (index >= 0) {
      currentList[index] = currentList[index].copyWith(
        lastSeenAt: seenAt ?? DateTime.now(),
        lastKnownDistanceMeters: distanceMeters,
      );
      await _saveList(ownerUserId, currentList);
    }

    return List.unmodifiable(currentList);
  }

  Future removeContact({
    required String ownerUserId,
    required String friendId,
  }) async {
    final cleanedFriendId = friendId.trim().toUpperCase();
    final currentList = List.from(await loadContacts(ownerUserId))
      ..removeWhere((c) => c.friendId == cleanedFriendId);

    await _saveList(ownerUserId, currentList);
    return List.unmodifiable(currentList);
  }

  Future _saveList(
    String ownerUserId,
    List contacts,
  ) async {
    final encoded = jsonEncode(contacts.map((c) => c.toMap()).toList());
    await _storage.write(key: _keyForOwner(ownerUserId), value: encoded);
    _cache[ownerUserId] = contacts;
  }
}
