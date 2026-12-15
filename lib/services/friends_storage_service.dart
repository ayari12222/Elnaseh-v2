import 'dart:convert';
import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../models/friend.dart';

class FriendsStorageService {
  FriendsStorageService._();
  static final FriendsStorageService instance = FriendsStorageService._();

  Future<File> _file() async {
    final dir = await getApplicationDocumentsDirectory();
    return File('${dir.path}/elnaseh_friends.json');
  }

  Future<List<Friend>> loadAll() async {
    try {
      final f = await _file();
      if (!await f.exists()) return [];
      final raw = await f.readAsString();
      if (raw.trim().isEmpty) return [];
      final decoded = jsonDecode(raw);
      if (decoded is! List) return [];
      return decoded
          .whereType<Map>()
          .map((m) => Friend.fromMap(Map<String, dynamic>.from(m)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<void> saveAll(List<Friend> friends) async {
    try {
      final f = await _file();
      await f.writeAsString(
        jsonEncode(friends.map((e) => e.toMap()).toList()),
        flush: true,
      );
    } catch (_) {}
  }
}
