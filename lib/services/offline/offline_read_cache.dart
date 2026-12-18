/// Size-bounded, user-scoped SQLite read cache for offline Project lists,
/// Tasks, Workflow task details, Chat groups/summaries, and recent messages.
/// Only lightweight JSON payloads are stored (never media binaries), with
/// per-bucket LRU limits, 30-day expiry, and an 8 MB per-user storage cap.

import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:sqflite/sqflite.dart';

class OfflineReadCacheEntry {
  final String userId;
  final String bucket;
  final String itemKey;
  final String payloadJson;
  final int byteSize;
  final int updatedAtMs;

  const OfflineReadCacheEntry({
    required this.userId,
    required this.bucket,
    required this.itemKey,
    required this.payloadJson,
    required this.byteSize,
    required this.updatedAtMs,
  });

  Map<String, dynamic> toRow() => {
        'user_id': userId,
        'bucket': bucket,
        'item_key': itemKey,
        'payload_json': payloadJson,
        'byte_size': byteSize,
        'updated_at': updatedAtMs,
      };

  static OfflineReadCacheEntry fromRow(Map<String, dynamic> row) {
    return OfflineReadCacheEntry(
      userId: (row['user_id'] ?? '').toString(),
      bucket: (row['bucket'] ?? '').toString(),
      itemKey: (row['item_key'] ?? '').toString(),
      payloadJson: (row['payload_json'] ?? '').toString(),
      byteSize: (row['byte_size'] as num?)?.toInt() ?? 0,
      updatedAtMs: (row['updated_at'] as num?)?.toInt() ?? 0,
    );
  }
}

abstract class OfflineReadCacheStore {
  Future<OfflineReadCacheEntry?> get(
    String userId,
    String bucket,
    String itemKey,
  );

  Future<void> put(
    OfflineReadCacheEntry entry, {
    required int maxEntriesInBucket,
    required int maxTotalBytesForUser,
    required int maxAgeMs,
  });

  Future<void> deleteUser(String userId);
  Future<void> clearAll();
}

const Set<String> _evictableBuckets = {
  'chat_messages',
  'workflow_detail',
  'chat_project',
};

class SqfliteOfflineReadCacheStore implements OfflineReadCacheStore {
  SqfliteOfflineReadCacheStore({
    DatabaseFactory? factory,
    Future<String> Function()? pathProvider,
  })  : _factory = factory,
        _pathProvider = pathProvider;

  final DatabaseFactory? _factory;
  final Future<String> Function()? _pathProvider;
  Database? _db;
  Future<Database>? _opening;

  static const String table = 'offline_read_cache';

  Future<Database> _open() {
    if (_db != null) return Future.value(_db);
    return _opening ??= () async {
      final factory = _factory ?? databaseFactory;
      final pathProvider = _pathProvider;
      final path = pathProvider != null
          ? await pathProvider()
          : '${await factory.getDatabasesPath()}/bil77_offline_read_cache.db';
      final db = await factory.openDatabase(
        path,
        options: OpenDatabaseOptions(
          version: 1,
          onCreate: (db, version) async {
            await db.execute('''
CREATE TABLE IF NOT EXISTS $table (
  user_id TEXT NOT NULL,
  bucket TEXT NOT NULL,
  item_key TEXT NOT NULL,
  payload_json TEXT NOT NULL,
  byte_size INTEGER NOT NULL,
  updated_at INTEGER NOT NULL,
  PRIMARY KEY (user_id, bucket, item_key)
)''');
            await db.execute(
              'CREATE INDEX IF NOT EXISTS idx_${table}_lru '
              'ON $table (user_id, bucket, updated_at)',
            );
          },
        ),
      );
      _db = db;
      return db;
    }();
  }

  @override
  Future<OfflineReadCacheEntry?> get(
    String userId,
    String bucket,
    String itemKey,
  ) async {
    final db = await _open();
    final rows = await db.query(
      table,
      where: 'user_id = ? AND bucket = ? AND item_key = ?',
      whereArgs: [userId, bucket, itemKey],
      limit: 1,
    );
    if (rows.isEmpty) return null;
    return OfflineReadCacheEntry.fromRow(Map<String, dynamic>.from(rows.first));
  }

  @override
  Future<void> put(
    OfflineReadCacheEntry entry, {
    required int maxEntriesInBucket,
    required int maxTotalBytesForUser,
    required int maxAgeMs,
  }) async {
    final db = await _open();
    final cutoffMs = entry.updatedAtMs - maxAgeMs;
    await db.transaction((txn) async {
      await txn.insert(
        table,
        entry.toRow(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );

      // 1. Prune expired rows in this bucket.
      if (maxAgeMs > 0) {
        await txn.delete(
          table,
          where: 'user_id = ? AND bucket = ? AND updated_at < ?',
          whereArgs: [entry.userId, entry.bucket, cutoffMs],
        );
      }

      // 2. Enforce per-bucket max entry count (oldest updated_at evicted first).
      if (maxEntriesInBucket > 0) {
        final bucketRows = await txn.query(
          table,
          columns: ['item_key'],
          where: 'user_id = ? AND bucket = ?',
          whereArgs: [entry.userId, entry.bucket],
          orderBy: 'updated_at DESC',
        );
        if (bucketRows.length > maxEntriesInBucket) {
          for (final extra in bucketRows.skip(maxEntriesInBucket)) {
            await txn.delete(
              table,
              where: 'user_id = ? AND bucket = ? AND item_key = ?',
              whereArgs: [
                entry.userId,
                entry.bucket,
                extra['item_key']?.toString() ?? '',
              ],
            );
          }
        }
      }

      // 3. Enforce per-user total byte budget across evictable buckets.
      if (maxTotalBytesForUser > 0) {
        final sumRows = await txn.rawQuery(
          'SELECT COALESCE(SUM(byte_size), 0) AS total FROM $table WHERE user_id = ?',
          [entry.userId],
        );
        var totalBytes = (sumRows.first['total'] as num?)?.toInt() ?? 0;
        if (totalBytes > maxTotalBytesForUser) {
          final candidates = await txn.query(
            table,
            columns: ['bucket', 'item_key', 'byte_size'],
            where:
                'user_id = ? AND bucket IN (${List.filled(_evictableBuckets.length, '?').join(',')})',
            whereArgs: [entry.userId, ..._evictableBuckets],
            orderBy: 'updated_at ASC',
          );
          for (final row in candidates) {
            if (totalBytes <= maxTotalBytesForUser) break;
            final b = row['bucket']?.toString() ?? '';
            final k = row['item_key']?.toString() ?? '';
            final sz = (row['byte_size'] as num?)?.toInt() ?? 0;
            // Keep the entry we just wrote unless there are no other candidates.
            if (b == entry.bucket && k == entry.itemKey && candidates.length > 1) {
              continue;
            }
            await txn.delete(
              table,
              where: 'user_id = ? AND bucket = ? AND item_key = ?',
              whereArgs: [entry.userId, b, k],
            );
            totalBytes -= sz;
          }
        }
      }
    });
  }

  @override
  Future<void> deleteUser(String userId) async {
    final db = await _open();
    await db.delete(table, where: 'user_id = ?', whereArgs: [userId]);
  }

  @override
  Future<void> clearAll() async {
    final db = await _open();
    await db.delete(table);
  }

  Future<void> close() async {
    final db = _db;
    _db = null;
    _opening = null;
    if (db != null) await db.close();
  }
}

/// In-memory store with the exact same LRU + age + byte budget eviction for tests.
class MemoryOfflineReadCacheStore implements OfflineReadCacheStore {
  final Map<String, OfflineReadCacheEntry> _rows = {};

  static String _key(String userId, String bucket, String itemKey) =>
      '$userId\u0000$bucket\u0000$itemKey';

  @visibleForTesting
  int entryCountForUser(String userId) =>
      _rows.values.where((e) => e.userId == userId).length;

  @visibleForTesting
  int bucketEntryCount(String userId, String bucket) =>
      _rows.values.where((e) => e.userId == userId && e.bucket == bucket).length;

  @visibleForTesting
  int totalBytesForUser(String userId) => _rows.values
      .where((e) => e.userId == userId)
      .fold<int>(0, (sum, e) => sum + e.byteSize);

  @override
  Future<OfflineReadCacheEntry?> get(
    String userId,
    String bucket,
    String itemKey,
  ) async {
    return _rows[_key(userId, bucket, itemKey)];
  }

  @override
  Future<void> put(
    OfflineReadCacheEntry entry, {
    required int maxEntriesInBucket,
    required int maxTotalBytesForUser,
    required int maxAgeMs,
  }) async {
    _rows[_key(entry.userId, entry.bucket, entry.itemKey)] = entry;
    final cutoffMs = entry.updatedAtMs - maxAgeMs;

    if (maxAgeMs > 0) {
      _rows.removeWhere(
        (_, e) =>
            e.userId == entry.userId &&
            e.bucket == entry.bucket &&
            e.updatedAtMs < cutoffMs,
      );
    }

    if (maxEntriesInBucket > 0) {
      final inBucket = _rows.values
          .where((e) => e.userId == entry.userId && e.bucket == entry.bucket)
          .toList()
        ..sort((a, b) => b.updatedAtMs.compareTo(a.updatedAtMs));
      if (inBucket.length > maxEntriesInBucket) {
        for (final extra in inBucket.skip(maxEntriesInBucket)) {
          _rows.remove(_key(extra.userId, extra.bucket, extra.itemKey));
        }
      }
    }

    if (maxTotalBytesForUser > 0) {
      var total = totalBytesForUser(entry.userId);
      if (total > maxTotalBytesForUser) {
        final candidates = _rows.values
            .where(
              (e) =>
                  e.userId == entry.userId &&
                  _evictableBuckets.contains(e.bucket),
            )
            .toList()
          ..sort((a, b) => a.updatedAtMs.compareTo(b.updatedAtMs));
        for (final candidate in candidates) {
          if (total <= maxTotalBytesForUser) break;
          if (candidate.bucket == entry.bucket &&
              candidate.itemKey == entry.itemKey &&
              candidates.length > 1) {
            continue;
          }
          _rows.remove(
            _key(candidate.userId, candidate.bucket, candidate.itemKey),
          );
          total -= candidate.byteSize;
        }
      }
    }
  }

  @override
  Future<void> deleteUser(String userId) async {
    _rows.removeWhere((_, e) => e.userId == userId);
  }

  @override
  Future<void> clearAll() async {
    _rows.clear();
  }
}

class CachedProjectsSnapshot {
  final List<dynamic> projects;
  final List<dynamic> upcoming;
  final DateTime updatedAt;

  const CachedProjectsSnapshot({
    required this.projects,
    required this.upcoming,
    required this.updatedAt,
  });
}

class CachedTasksSnapshot {
  final List<dynamic> tasks;
  final DateTime updatedAt;

  const CachedTasksSnapshot({
    required this.tasks,
    required this.updatedAt,
  });
}

class OfflineReadCache {
  OfflineReadCache._();

  static final OfflineReadCache instance = OfflineReadCache._();

  static const int maxEntryBytes = 4 * 1024 * 1024;
  static const int maxTotalBytesPerUser = 12 * 1024 * 1024;
  static const int maxChatProjects = 25;
  static const int maxChatMessageConversations = 20;
  static const int maxMessagesPerConversation = 50;
  static const int maxWorkflowDetails = 50;
  static const int maxTaskScopes = 25;
  static const Duration maxEntryAge = Duration(days: 30);

  @visibleForTesting
  OfflineReadCacheStore? debugStore;

  @visibleForTesting
  int? debugMaxTotalBytesPerUser;

  @visibleForTesting
  int? debugMaxEntryBytes;

  final SqfliteOfflineReadCacheStore _defaultStore =
      SqfliteOfflineReadCacheStore();

  OfflineReadCacheStore get _store => debugStore ?? _defaultStore;

  int get _effectiveMaxTotalBytes =>
      debugMaxTotalBytesPerUser ?? maxTotalBytesPerUser;

  int get _effectiveMaxEntryBytes => debugMaxEntryBytes ?? maxEntryBytes;

  DateTime _now() => DateTime.now();

  bool _isExpired(OfflineReadCacheEntry entry) {
    final ageMs = _now().millisecondsSinceEpoch - entry.updatedAtMs;
    return ageMs > maxEntryAge.inMilliseconds;
  }

  Future<void> _putJson(
    String userId,
    String bucket,
    String itemKey,
    Object payload, {
    required int maxEntriesInBucket,
  }) async {
    final uid = userId.trim();
    final key = itemKey.trim();
    if (uid.isEmpty || key.isEmpty) return;
    try {
      final encoded = jsonEncode(payload);
      final bytes = utf8.encode(encoded).length;
      if (bytes > _effectiveMaxEntryBytes) {
        debugPrint(
          '[OfflineReadCache] Skip oversized entry $bucket/$key ($bytes B)',
        );
        return;
      }
      await _store.put(
        OfflineReadCacheEntry(
          userId: uid,
          bucket: bucket,
          itemKey: key,
          payloadJson: encoded,
          byteSize: bytes,
          updatedAtMs: _now().millisecondsSinceEpoch,
        ),
        maxEntriesInBucket: maxEntriesInBucket,
        maxTotalBytesForUser: _effectiveMaxTotalBytes,
        maxAgeMs: maxEntryAge.inMilliseconds,
      );
    } catch (e) {
      debugPrint('[OfflineReadCache] put $bucket/$key failed: $e');
    }
  }

  Future<Map<String, dynamic>?> _getMap(
    String userId,
    String bucket,
    String itemKey,
  ) async {
    final uid = userId.trim();
    final key = itemKey.trim();
    if (uid.isEmpty || key.isEmpty) return null;
    try {
      final entry = await _store.get(uid, bucket, key);
      if (entry == null || _isExpired(entry)) return null;
      final decoded = jsonDecode(entry.payloadJson);
      if (decoded is Map) {
        return Map<String, dynamic>.from(decoded);
      }
    } catch (e) {
      debugPrint('[OfflineReadCache] get $bucket/$key failed: $e');
    }
    return null;
  }

  Future<OfflineReadCacheEntry?> _getEntry(
    String userId,
    String bucket,
    String itemKey,
  ) async {
    final uid = userId.trim();
    final key = itemKey.trim();
    if (uid.isEmpty || key.isEmpty) return null;
    try {
      final entry = await _store.get(uid, bucket, key);
      if (entry == null || _isExpired(entry)) return null;
      return entry;
    } catch (e) {
      debugPrint('[OfflineReadCache] getEntry $bucket/$key failed: $e');
      return null;
    }
  }

  // --- Projects ---

  Future<void> putProjects(
    String userId, {
    required List<dynamic> projects,
    required List<dynamic> upcoming,
  }) {
    return _putJson(
      userId,
      'projects',
      'list',
      {'projects': projects, 'upcoming': upcoming},
      maxEntriesInBucket: 1,
    );
  }

  Future<CachedProjectsSnapshot?> getProjects(String userId) async {
    final entry = await _getEntry(userId, 'projects', 'list');
    if (entry == null) return null;
    try {
      final decoded = jsonDecode(entry.payloadJson);
      if (decoded is! Map) return null;
      final rawProjects = decoded['projects'];
      final rawUpcoming = decoded['upcoming'];
      return CachedProjectsSnapshot(
        projects: rawProjects is List ? List<dynamic>.from(rawProjects) : [],
        upcoming: rawUpcoming is List ? List<dynamic>.from(rawUpcoming) : [],
        updatedAt: DateTime.fromMillisecondsSinceEpoch(entry.updatedAtMs),
      );
    } catch (e) {
      debugPrint('[OfflineReadCache] decode projects failed: $e');
      return null;
    }
  }

  // --- User Tasks (My Tasks / All Tasks) ---

  static String _taskScopeKey(String? projectScope) {
    final trimmed = projectScope?.trim() ?? '';
    return trimmed.isEmpty ? 'all' : 'project:$trimmed';
  }

  static const Set<String> _completedTaskStatuses = {
    'completed',
    'done',
    'finished',
    'skipped',
    'approved',
  };

  static bool _isCompletedTask(dynamic task) {
    if (task is! Map) return false;
    final raw = (task['workflow_status'] ?? task['status'] ?? '')
        .toString()
        .trim()
        .toLowerCase()
        .replaceAll(' ', '_');
    return _completedTaskStatuses.contains(raw);
  }

  List<dynamic> _fitTasksToEntryBudget(List<dynamic> tasks) {
    final limit = _effectiveMaxEntryBytes;
    if (utf8.encode(jsonEncode({'tasks': tasks})).length <= limit) {
      return tasks;
    }
    final active = <dynamic>[];
    final completed = <dynamic>[];
    for (final t in tasks) {
      if (_isCompletedTask(t)) {
        completed.add(t);
      } else {
        active.add(t);
      }
    }

    // Keep all active tasks and binary-search how many completed tasks fit.
    if (utf8.encode(jsonEncode({'tasks': active})).length <= limit) {
      var low = 0;
      var high = completed.length;
      var best = 0;
      while (low <= high) {
        final mid = (low + high) >> 1;
        final candidate = <dynamic>[...active, ...completed.take(mid)];
        if (utf8.encode(jsonEncode({'tasks': candidate})).length <= limit) {
          best = mid;
          low = mid + 1;
        } else {
          high = mid - 1;
        }
      }
      return <dynamic>[...active, ...completed.take(best)];
    }

    // Even active tasks exceed limit: binary-search the largest prefix that fits.
    var low = 0;
    var high = active.length;
    var best = 0;
    while (low <= high) {
      final mid = (low + high) >> 1;
      if (utf8.encode(jsonEncode({'tasks': active.take(mid).toList()})).length <=
          limit) {
        best = mid;
        low = mid + 1;
      } else {
        high = mid - 1;
      }
    }
    return active.take(best).toList();
  }

  Future<void> putUserTasks(
    String userId,
    List<dynamic> tasks, {
    String? projectScope,
  }) {
    final fitted = _fitTasksToEntryBudget(tasks);
    return _putJson(
      userId,
      'user_tasks',
      _taskScopeKey(projectScope),
      {'tasks': fitted},
      maxEntriesInBucket: maxTaskScopes,
    );
  }

  Future<CachedTasksSnapshot?> getUserTasks(
    String userId, {
    String? projectScope,
  }) async {
    final entry = await _getEntry(
      userId,
      'user_tasks',
      _taskScopeKey(projectScope),
    );
    if (entry == null) return null;
    try {
      final decoded = jsonDecode(entry.payloadJson);
      if (decoded is! Map) return null;
      final rawTasks = decoded['tasks'];
      return CachedTasksSnapshot(
        tasks: rawTasks is List ? List<dynamic>.from(rawTasks) : [],
        updatedAt: DateTime.fromMillisecondsSinceEpoch(entry.updatedAtMs),
      );
    } catch (e) {
      debugPrint('[OfflineReadCache] decode user_tasks failed: $e');
      return null;
    }
  }

  // --- ERP project_id -> sales_sop_id mappings ---

  Future<void> putSalesSopMappings(
    String userId,
    Map<String, String> mappings,
  ) async {
    if (mappings.isEmpty) return;
    final cleaned = <String, String>{};
    mappings.forEach((k, v) {
      final key = k.trim();
      final val = v.trim();
      if (key.isNotEmpty &&
          val.isNotEmpty &&
          val.toLowerCase() != 'null') {
        cleaned[key] = val;
      }
    });
    if (cleaned.isEmpty) return;
    final existing = await getSalesSopMap(userId);
    final merged = <String, String>{...existing, ...cleaned};
    await _putJson(
      userId,
      'sales_sop_map',
      'map',
      merged,
      maxEntriesInBucket: 1,
    );
  }

  Future<Map<String, String>> getSalesSopMap(String userId) async {
    final map = await _getMap(userId, 'sales_sop_map', 'map');
    if (map == null) return const {};
    final out = <String, String>{};
    map.forEach((k, v) {
      final key = k.trim();
      final val = v?.toString().trim() ?? '';
      if (key.isNotEmpty && val.isNotEmpty) {
        out[key] = val;
      }
    });
    return out;
  }

  // --- Chat summaries ---

  Future<void> putChatSummaries(
    String userId,
    Map<String, dynamic> rawPayload,
  ) {
    return _putJson(
      userId,
      'chat_summaries',
      'list',
      rawPayload,
      maxEntriesInBucket: 1,
    );
  }

  Future<Map<String, dynamic>?> getChatSummaries(String userId) {
    return _getMap(userId, 'chat_summaries', 'list');
  }

  // --- Chat project bundle (channels, groups, tasks, workflows, members, dms) ---

  Future<void> putChatProject(
    String userId,
    String salesSopId,
    Map<String, dynamic> bundle,
  ) {
    return _putJson(
      userId,
      'chat_project',
      salesSopId,
      bundle,
      maxEntriesInBucket: maxChatProjects,
    );
  }

  Future<Map<String, dynamic>?> getChatProject(
    String userId,
    String salesSopId,
  ) {
    return _getMap(userId, 'chat_project', salesSopId);
  }

  // --- Recent chat messages per conversation ---

  static DateTime _messageSortTime(Map<String, dynamic> row) {
    for (final key in const ['created_at', 'sent_at', 'updated_at']) {
      final raw = row[key]?.toString().trim() ?? '';
      if (raw.isEmpty) continue;
      final parsed = DateTime.tryParse(raw);
      if (parsed != null) return parsed;
    }
    return DateTime.fromMillisecondsSinceEpoch(0);
  }

  Future<void> putChatMessages(
    String userId,
    String conversationId,
    List<Map<String, dynamic>> rawRows,
  ) {
    final sorted = rawRows
        .map((row) => Map<String, dynamic>.from(row))
        .toList()
      ..sort((a, b) => _messageSortTime(a).compareTo(_messageSortTime(b)));
    final trimmed = sorted.length > maxMessagesPerConversation
        ? sorted.sublist(sorted.length - maxMessagesPerConversation)
        : sorted;
    return _putJson(
      userId,
      'chat_messages',
      conversationId,
      {'messages': trimmed},
      maxEntriesInBucket: maxChatMessageConversations,
    );
  }

  Future<List<Map<String, dynamic>>?> getChatMessages(
    String userId,
    String conversationId,
  ) async {
    final map = await _getMap(userId, 'chat_messages', conversationId);
    if (map == null) return null;
    final rawList = map['messages'];
    if (rawList is! List) return null;
    return rawList
        .whereType<Map>()
        .map((row) => Map<String, dynamic>.from(row))
        .toList();
  }

  // --- Workflow task detail (/API/workflow/item-runs/{runId}/actions) ---

  Future<void> putWorkflowTaskDetail(
    String userId,
    String runId,
    Map<String, dynamic> payload,
  ) {
    return _putJson(
      userId,
      'workflow_detail',
      runId,
      payload,
      maxEntriesInBucket: maxWorkflowDetails,
    );
  }

  Future<Map<String, dynamic>?> getWorkflowTaskDetail(
    String userId,
    String runId,
  ) {
    return _getMap(userId, 'workflow_detail', runId);
  }

  Future<void> clearUser(String userId) async {
    final uid = userId.trim();
    if (uid.isEmpty) return;
    try {
      await _store.deleteUser(uid);
    } catch (e) {
      debugPrint('[OfflineReadCache] clearUser failed: $e');
    }
  }

  Future<void> clearAll() async {
    try {
      await _store.clearAll();
    } catch (e) {
      debugPrint('[OfflineReadCache] clearAll failed: $e');
    }
  }
}
