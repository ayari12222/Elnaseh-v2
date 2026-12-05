import 'dart:convert';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import '../models/trusted_contact.dart';

class ContactsService {
  ContactsService._();
  static final ContactsService instance = ContactsService._();

  static const String _contactsPrefix = 'elnaseh_trusted_contacts_v1_';
  final FlutterSecureStorage _storage = const FlutterSecureStorage();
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

  Future<List<TrustedContact>> addOrUpdateContact({
    required String ownerUserId,
    required String friendId,
    required String displayName,
    bool isTrusted = true,
  }) async {
    final cleanedFriendId = friendId.trim().toUpperCase();
    final cleanedName = displayName.trim();

    if (cleanedFriendId.isEmpty) {
      throw ArgumentError('معرّف الصديق مطلوب');
    }
    if (cleanedName.isEmpty) {
      throw ArgumentError('اسم الصديق مطلوب');
    }

    final currentList = List<TrustedContact>.from(await loadContacts(ownerUserId));
    final index = currentList.indexWhere((c) => c.friendId == cleanedFriendId);

    if (index >= 0) {
      currentList[index] = currentList[index].copyWith(
        displayName: cleanedName,
        isTrusted: isTrusted,
      );
    } else {
      currentList.add(
        TrustedContact(
          friendId: cleanedFriendId,
          ownerUserId: ownerUserId,
          displayName: cleanedName,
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
