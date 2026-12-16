import 'package:cloud_firestore/cloud_firestore.dart';

import 'account_service.dart';
import 'friends_chat_service.dart';

class FirebaseAccountDirectory {
  FirebaseAccountDirectory._();
  static final FirebaseAccountDirectory instance = FirebaseAccountDirectory._();

  static const String _collectionName = 'public_accounts';

  bool _connected = false;

  CollectionReference> _col() {
    return FirebaseFirestore.instance.collection(_collectionName);
  }

  Future<void> connect() async {
    if (_connected) return;
    _connected = true;

    AccountService.instance.configureDirectoryBridge(
      publishPublicProfile: publishAccount,
      lookupAccount: lookupAccount,
      syncAccounts: syncAccounts,
    );

    await AccountService.instance.loadExistingAccount();
    await AccountService.instance.publishCurrentPublicProfile();
    await FriendsChatService.instance.syncFromRemoteDirectory();
  }

  Future<void> publishAccount(RegisteredAccountEntry account) async {
    final id = account.userId.trim().toUpperCase();
    final name = account.displayName.trim();
    if (id.isEmpty || name.isEmpty) return;

    await _col().doc(id).set(
      <String, dynamic>{
        'userId': id,
        'displayName': name,
        'avatarBase64': account.avatarBase64.trim(),
        'updatedAt': DateTime.now().toIso8601String(),
      },
      SetOptions(merge: true),
    );
  }

  Future<RegisteredAccountEntry?> lookupAccount(
    String query, {
    bool strict = false,
  }) async {
    final cleaned = query.trim();
    if (cleaned.isEmpty) return null;

    final upperId = cleaned.toUpperCase();
    final byId = await _col().doc(upperId).get();
    if (byId.exists && byId.data() != null) {
      return RegisteredAccountEntry.fromJson(
        <String, dynamic>{
          ...byId.data()!,
          'userId': upperId,
          'source': 'firestore',
        },
      );
    }

    final snap = await _col().limit(100).get();
    final targetNorm = _normalize(cleaned, strict: strict);
    for (final doc in snap.docs) {
      final data = doc.data();
      final docId = (data['userId'] ?? doc.id).toString().trim().toUpperCase();
      final docName = (data['displayName'] ?? '').toString().trim();
      if (docId == upperId ||
          _normalize(docName, strict: strict) == targetNorm) {
        return RegisteredAccountEntry.fromJson(
          <String, dynamic>{
            ...data,
            'userId': docId,
            'source': 'firestore',
          },
        );
      }
    }

    return null;
  }

  Future<List<RegisteredAccountEntry>> syncAccounts() async {
    final snap = await _col().limit(100).get();
    final list = <RegisteredAccountEntry>[];
    for (final doc in snap.docs) {
      final data = doc.data();
      final id = (data['userId'] ?? doc.id).toString().trim().toUpperCase();
      final entry = RegisteredAccountEntry.fromJson(
        <String, dynamic>{
          ...data,
          'userId': id,
          'source': 'firestore',
        },
      );
      if (entry != null) {
        list.add(entry);
      }
    }
    return list;
  }

  String _normalize(String input, {bool strict = false}) {
    final base = input.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
    if (strict) return base;
    return base
        .replaceAll('أ', 'ا')
        .replaceAll('إ', 'ا')
        .replaceAll('آ', 'ا')
        .replaceAll('ى', 'ي')
        .replaceAll('ة', 'ه');
  }
}
