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

  final Map<String, List<TrustedContact>> _cache = {};
  Map<String, Map<String, dynamic>>? _knownUsersCache;

  String _keyForOwner(String ownerUserId) => '$_contactsPrefix$ownerUserId';

  Future<List<TrustedContact>> loadContacts(String ownerUserId) async {
    if (_cache.containsKey(ownerUserId)) {
      return List.unmodifiable(_cache[ownerUserId]!);
    }

    final raw = await _storage.read(key: _keyForOwner(ownerUserId));
    if (raw == null || raw.trim().isEmpty) {
      _cache[ownerUserId] = [];
      return const [];
    }

    final List<dynamic> decoded = jsonDecode(raw) as List<dynamic>;
    final list = decoded
        .map((item) => TrustedContact.fromMap(item as Map<String, dynamic>))
        .toList();

    _cache[ownerUserId] = list;
    return List.unmodifiable(list);
  }

  Future>> _loadKnownUsers() async {
    if (_knownUsersCache != null) return _knownUsersCache!;
    final raw = await _storage.read(key: _knownUsersKey);
    if (raw == null || raw.trim().isEmpty) {
      _knownUsersCache = {};
      return _knownUsersCache!;
    }
    final decoded = jsonDecode(raw) as Map<String, dynamic>;
    _knownUsersCache = decoded.map(
      (k, v) => MapEntry(k.toUpperCase(), Map<String, dynamic>.from(v as Map)),
    );
    return _knownUsersCache!;
  }

  Future<void> _saveKnownUser(String key, Map<String, dynamic> userData) async {
    final map = await _loadKnownUsers();
    map[key.toUpperCase()] = userData;
    await _storage.write(key: _knownUsersKey, value: jsonEncode(map));
  }

  /// يبحث عن المستخدم في Firestore (elnaseh_usernames)
  /// يرجع null إذا لم يُعثر عليه، أو يرمي استثناءً إذا تعذّر الاتصال بالشبكة
  Future?> _queryRemoteUser(String query) async {
    final cleaned = query.trim();
    if (cleaned.isEmpty) return null;

    final upper = cleaned.toUpperCase();

    final directUpper = await _firestore
        .collection('elnaseh_usernames')
        .doc(upper)
        .get()
        .timeout(const Duration(seconds: 6));
    if (directUpper.exists && directUpper.data() != null) {
      return {'id': directUpper.id, ...directUpper.data()!};
    }

    final directRaw = await _firestore
        .collection('elnaseh_usernames')
        .doc(cleaned)
        .get()
        .timeout(const Duration(seconds: 6));
    if (directRaw.exists && directRaw.data() != null) {
      return {'id': directRaw.id, ...directRaw.data()!};
    }

    final queries = <Query>>[
      _firestore
          .collection('elnaseh_usernames')
          .where('code', isEqualTo: upper)
          .limit(1),
      _firestore
          .collection('elnaseh_usernames')
          .where('accountId', isEqualTo: upper)
          .limit(1),
      _firestore
          .collection('elnaseh_usernames')
          .where('username', isEqualTo: cleaned)
          .limit(1),
      _firestore
          .collection('elnaseh_usernames')
          .where('uid', isEqualTo: cleaned)
          .limit(1),
    ];

    for (final q in queries) {
      final snap = await q.get().timeout(const Duration(seconds: 6));
      if (snap.docs.isNotEmpty) {
        final doc = snap.docs.first;
        return {'id': doc.id, ...doc.data()};
      }
    }

    return null;
  }

  Future<List<TrustedContact>> addOrUpdateContact({
    required String ownerUserId,
    required String friendId,
    required String displayName,
    bool isTrusted = true,
  }) async {
    final cleanedFriendId = friendId.trim().toUpperCase();
    if (cleanedFriendId.isEmpty) {
      throw ArgumentError('معرّف الصديق مطلوب');
    }

    final currentList = List<TrustedContact>.from(await loadContacts(ownerUserId));

    try {
      // 1) التحقق عبر الإنترنت من elnaseh_usernames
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
      // المستخدم غير موجود فعلاً في قاعدة البيانات -> نرفض الإضافة
      rethrow;
    } on ArgumentError {
      rethrow;
    } catch (_) {
      // 2) في حال انقطاع الإنترنت أو تعذّر الوصول لـ Firestore:
      // نتحقق أولاً من الكاش المحلي، وإلا نحفظه محلياً ليُراجع تلقائياً عند عودة النت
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

  /// يراجع الأصدقاء المضافين محلياً عند عودة الإنترنت للتحقق من وجودهم في elnaseh_usernames
  Future<List<TrustedContact>> syncPendingContacts(String ownerUserId) async {
    final currentList = List<TrustedContact>.from(await loadContacts(ownerUserId));
    if (currentList.isEmpty) return const [];

    bool changed = false;
    final updatedList = <TrustedContact>[];

    for (final contact in currentList) {
      try {
        final remoteUser = await _queryRemoteUser(contact.friendId);
        if (remoteUser == null) {
          // لم يُعثر عليه في قاعدة البيانات بعد عودة النت -> إزالته كحساب غير مسجل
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
        // إذا انقطع النت أثناء المزامنة نُبقي النسخة المحلية كما هي دون خسارة
        updatedList.add(contact);
      }
    }

    if (changed) {
      await _saveList(ownerUserId, updatedList);
    }
    return List.unmodifiable(updatedList);
  }

  void _upsertLocalContact({
    required List<TrustedContact> list,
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

  Future<List<TrustedContact>> updateRadarSighting({
    required String ownerUserId,
    required String friendId,
    required double distanceMeters,
    DateTime? seenAt,
  }) async {
    final cleanedFriendId = friendId.trim().toUpperCase();
    final currentList = List<TrustedContact>.from(await loadContacts(ownerUserId));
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

  Future<List<TrustedContact>> removeContact({
    required String ownerUserId,
    required String friendId,
  }) async {
    final cleanedFriendId = friendId.trim().toUpperCase();
    final currentList = List<TrustedContact>.from(await loadContacts(ownerUserId))
      ..removeWhere((c) => c.friendId == cleanedFriendId);

    await _saveList(ownerUserId, currentList);
    return List.unmodifiable(currentList);
  }

  Future<void> _saveList(
    String ownerUserId,
    List<TrustedContact> contacts,
  ) async {
    final encoded = jsonEncode(contacts.map((c) => c.toMap()).toList());
    await _storage.write(key: _keyForOwner(ownerUserId), value: encoded);
    _cache[ownerUserId] = contacts;
  }
}
