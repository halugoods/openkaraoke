import 'package:path/path.dart' as p;
import 'package:sqflite/sqflite.dart';

class RevenueEntry {
  final int? id;
  final String method; // 'qris' | 'cash'
  final int songs;
  final int amount;
  final String? txId;
  final int createdAt; // unix seconds

  const RevenueEntry({
    this.id,
    required this.method,
    required this.songs,
    required this.amount,
    this.txId,
    required this.createdAt,
  });

  Map<String, Object?> toMap() => {
        if (id != null) 'id': id,
        'method': method,
        'songs': songs,
        'amount': amount,
        'tx_id': txId,
        'created_at': createdAt,
      };

  static RevenueEntry fromMap(Map<String, Object?> m) => RevenueEntry(
        id: m['id'] as int?,
        method: m['method'] as String,
        songs: m['songs'] as int,
        amount: m['amount'] as int,
        txId: m['tx_id'] as String?,
        createdAt: m['created_at'] as int,
      );
}

abstract class KaraokeStorage {
  Future<String?> getSetting(String key);
  Future<void> setSetting(String key, String value);
  Future<void> insertRevenue(RevenueEntry entry);
  Future<List<RevenueEntry>> listRevenueSince(int sinceUnixSec);
}

class SqliteKaraokeStorage implements KaraokeStorage {
  Database? _db;

  Future<Database> _open() async {
    if (_db != null) return _db!;
    final dbPath = p.join(await getDatabasesPath(), 'nusa_karaoke.db');
    _db = await openDatabase(
      dbPath,
      version: 1,
      onCreate: (db, _) async {
        await db.execute(
          'CREATE TABLE settings (k TEXT PRIMARY KEY, v TEXT NOT NULL)',
        );
        await db.execute('''
          CREATE TABLE revenue_logs (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            method TEXT NOT NULL,
            songs INTEGER NOT NULL,
            amount INTEGER NOT NULL,
            tx_id TEXT,
            created_at INTEGER NOT NULL
          )
        ''');
        await db.execute(
          'CREATE INDEX idx_revenue_created ON revenue_logs(created_at DESC)',
        );
      },
    );
    return _db!;
  }

  @override
  Future<String?> getSetting(String key) async {
    final db = await _open();
    final rows = await db.query('settings', where: 'k = ?', whereArgs: [key], limit: 1);
    if (rows.isEmpty) return null;
    return rows.first['v'] as String;
  }

  @override
  Future<void> setSetting(String key, String value) async {
    final db = await _open();
    await db.insert(
      'settings',
      {'k': key, 'v': value},
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  @override
  Future<void> insertRevenue(RevenueEntry entry) async {
    final db = await _open();
    await db.insert('revenue_logs', entry.toMap());
  }

  @override
  Future<List<RevenueEntry>> listRevenueSince(int sinceUnixSec) async {
    final db = await _open();
    final rows = await db.query(
      'revenue_logs',
      where: 'created_at >= ?',
      whereArgs: [sinceUnixSec],
      orderBy: 'created_at DESC',
      limit: 200,
    );
    return rows.map(RevenueEntry.fromMap).toList();
  }
}

/// Simple in-memory store for deterministic unit tests.
class MemoryKaraokeStorage implements KaraokeStorage {
  final Map<String, String> _settings = {};
  final List<RevenueEntry> _logs = [];

  @override
  Future<String?> getSetting(String key) async => _settings[key];

  @override
  Future<void> setSetting(String key, String value) async => _settings[key] = value;

  @override
  Future<void> insertRevenue(RevenueEntry entry) async => _logs.insert(0, entry);

  @override
  Future<List<RevenueEntry>> listRevenueSince(int sinceUnixSec) async =>
      _logs.where((e) => e.createdAt >= sinceUnixSec).toList();
}
