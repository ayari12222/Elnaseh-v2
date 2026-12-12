import 'dart:convert';
import 'package:path/path.dart';
import 'package:sqflite/sqflite.dart';

class SosLocalDatabase {
  static Database? _db;

  static Future<Database> get database async {
    if (_db != null) return _db!;
    final dbPath = await getDatabasesPath();
    final path = join(dbPath, 'elnaseh_emergency.db');

    _db = await openDatabase(
      path,
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE sos_logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            payload_json TEXT NOT NULL,
            is_sent INTEGER NOT NULL DEFAULT 0,
            created_at TEXT NOT NULL
          )
        ''');
      },
    );
    return _db!;
  }

  /// حفظ نداء الطوارئ محلياً أولاً
  static Future<int> saveSosPayload(Map<String, dynamic> payload) async {
    final db = await database;
    return db.insert('sos_logs', {
      'payload_json': jsonEncode(payload),
      'is_sent': 0,
      'created_at': DateTime.now().toIso8601String(),
    });
  }

  /// تعليم النداء بأنه أُرسل
  static Future<void> markAsSent(int id) async {
    final db = await database;
    await db.update(
      'sos_logs',
      {'is_sent': 1},
      where: 'id = ?',
      whereArgs: [id],
    );
  }
}
