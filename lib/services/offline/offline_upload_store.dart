/// SQLite storage for the offline upload queue.

import 'package:sqflite/sqflite.dart';

import 'offline_upload_models.dart';

abstract class OfflineUploadStore {
  Future<void> insertSteps(List<OfflineStepRecord> steps);
  Future<List<OfflineStepRecord>> allSteps();
  Future<void> updateStep(OfflineStepRecord step);
  Future<void> deleteGroup(String groupId);
}

class SqfliteOfflineUploadStore implements OfflineUploadStore {
  SqfliteOfflineUploadStore({
    DatabaseFactory? factory,
    Future<String> Function()? pathProvider,
  })  : _factory = factory,
        _pathProvider = pathProvider;

  final DatabaseFactory? _factory;
  final Future<String> Function()? _pathProvider;
  Database? _db;
  Future<Database>? _opening;

  static const String table = 'pending_uploads';

  Future<Database> _open() {
    if (_db != null) return Future.value(_db);
    return _opening ??= () async {
      final factory = _factory ?? databaseFactory;
      final pathProvider = _pathProvider;
      final path = pathProvider != null
          ? await pathProvider()
          : '${await factory.getDatabasesPath()}/bil77_offline_uploads.db';
      final db = await factory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, version) async {
            await db.execute('''
CREATE TABLE IF NOT EXISTS $table (
  id TEXT PRIMARY KEY,
  group_id TEXT NOT NULL,
  step_index INTEGER NOT NULL,
  user_id TEXT NOT NULL,
  kind TEXT NOT NULL,
  title TEXT NOT NULL,
  payload_json TEXT NOT NULL,
  status TEXT NOT NULL,
  attempts INTEGER NOT NULL DEFAULT 0,
  last_error TEXT,
  next_attempt_at INTEGER NOT NULL DEFAULT 0,
  created_at INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  result_json TEXT
)''');
            await db.execute(
              'CREATE INDEX IF NOT EXISTS idx_${table}_group ON $table (group_id, step_index)',
            );
          },
        ),
      );
      _db = db;
      return db;
    }();
  }

  @override
  Future<void> insertSteps(List<OfflineStepRecord> steps) async {
    final db = await _open();
    await db.transaction((txn) async {
      for (final step in steps) {
        await txn.insert(
          table,
          step.toRow(),
          conflictAlgorithm: ConflictAlgorithm.replace,
        );
      }
    });
  }

  @override
  Future<List<OfflineStepRecord>> allSteps() async {
    final db = await _open();
    final rows = await db.query(table, orderBy: 'created_at ASC, step_index ASC');
    return rows
        .map((r) => OfflineStepRecord.fromRow(Map<String, dynamic>.from(r)))
        .toList();
  }

  @override
  Future<void> updateStep(OfflineStepRecord step) async {
    final db = await _open();
    final row = step.toRow()..remove('id');
    await db.update(table, row, where: 'id = ?', whereArgs: [step.id]);
  }

  @override
  Future<void> deleteGroup(String groupId) async {
    final db = await _open();
    await db.delete(table, where: 'group_id = ?', whereArgs: [groupId]);
  }

  Future<void> close() async {
    final db = _db;
    _db = null;
    _opening = null;
    if (db != null) await db.close();
  }
}

/// In-memory store for tests.
class MemoryOfflineUploadStore implements OfflineUploadStore {
  final Map<String, OfflineStepRecord> _rows = {};

  @override
  Future<void> insertSteps(List<OfflineStepRecord> steps) async {
    for (final s in steps) {
      _rows[s.id] = OfflineStepRecord.fromRow(s.toRow());
    }
  }

  @override
  Future<List<OfflineStepRecord>> allSteps() async =>
      _rows.values.map((s) => OfflineStepRecord.fromRow(s.toRow())).toList();

  @override
  Future<void> updateStep(OfflineStepRecord step) async {
    if (_rows.containsKey(step.id)) {
      _rows[step.id] = OfflineStepRecord.fromRow(step.toRow());
    }
  }

  @override
  Future<void> deleteGroup(String groupId) async {
    _rows.removeWhere((_, s) => s.groupId == groupId);
  }
}
