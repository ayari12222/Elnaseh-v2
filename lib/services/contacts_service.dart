import 'dart:convert';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../models/trusted_contact.dart';

class ContactsService {
  ContactsService._();
  static final ContactsService instance = ContactsService._();

  static const String _contactsPrefix = 'elnaseh_trusted_contacts_v1_';
  final FlutterSecureStorage _storage = const FlutterSecureStorage();
  final FirebaseFirestore _firestore = FirebaseFirestore.instance;
  final Map<String, List<TrustedContact>> _cache = {};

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

  /// يتحقق من أن المستخدم موجود فعلاً في مجموعة elnaseh_usernames في Firestore
  Future?> _findRegisteredUser(String query) async {
    final cleaned = query.trim();
    if (cleaned.isEmpty) return null;

    // 1) البحث المباشر بمعرف المستند (مطابق أو بأحرف كبيرة)
    final directDoc = await _firestore
        .collection('elnaseh_usernames')
        .doc(cleaned.toUpperCase())
        .get();
    if (directDoc.exists && directDoc.data() != null) {
      return {'id': directDoc.id, ...directDoc.data()!};
    }

    final rawDoc = await _firestore
        .collection('elnaseh_usernames')
        .doc(cleaned)
        .get();
    if (rawDoc.exists && rawDoc.data() != null) {
      return {'id': rawDoc.id, ...rawDoc.data()!};
    }

    // 2) البحث عبر الحقول الشائعة (code / accountId / username / uid)
    final candidateQueries = <Query>>[
      _firestore
          .collection('elnaseh_usernames')
          .where('code', isEqualTo: cleaned.toUpperCase())
          .limit(1),
      _firestore
          .collection('elnaseh_usernames')
          .where('accountId', isEqualTo: cleaned.toUpperCase())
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

    for (final q in candidateQueries) {
      final snap = await q.get();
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

    // التحقق الإلزامي من وجود المستخدم في قاعدة البيانات قبل الإضافة
    final registeredUser = await _findRegisteredUser(cleanedFriendId);
    if (registeredUser == null) {
      throw StateError(
        'هذا الحساب غير مسجل في التطبيق بعد. لا يمكن إضافة مستخدم غير موجود.',
      );
    }

    final verifiedId = (registeredUser['code'] ??
            registeredUser['accountId'] ??
            registeredUser['id'] ??
            cleanedFriendId)
        .toString()
        .trim()
        .toUpperCase();

    final verifiedName = (registeredUser['displayName'] ??
            registeredUser['name'] ??
            registeredUser['username'] ??
            displayName)
        .toString()
        .trim();

    if (verifiedName.isEmpty) {
      throw ArgumentError('اسم الصديق غير متوفر في الحساب المسجل');
    }

    final currentList = List<TrustedContact>.from(await loadContacts(ownerUserId));
    final index = currentList.indexWhere((c) => c.friendId == verifiedId);

    if (index >= 0) {
      currentList[index] = currentList[index].copyWith(
        displayName: verifiedName,
        isTrusted: isTrusted,
      );
    } else {
      currentList.add(
        TrustedContact(
          friendId: verifiedId,
          ownerUserId: ownerUserId,
          displayName: verifiedName,
          isTrusted: isTrusted,
          addedAt: DateTime.now(),
        ),
      );
    }

    await _saveList(ownerUserId, currentList);
    return List.unmodifiable(currentList);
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
