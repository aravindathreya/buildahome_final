/// Offline "send later" queue for photos, videos and files.
///
/// Screens call [OfflineUploads.guard] around their existing send code. When
/// the phone is online and the send works, nothing changes. When there is no
/// network, or the send fails because of the network, the files are copied
/// into the app's own storage and the request (plus any follow-up steps) is
/// saved in a local SQLite queue. It is sent automatically when the network
/// returns, on app start, on app resume and by a periodic timer.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart' show MediaType;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:flutter/material.dart' show SnackBar, Text;

import '../../app_navigator.dart';

import '../../user_facing_error.dart';
import 'offline_upload_background.dart';
import 'offline_upload_models.dart';
import 'offline_upload_store.dart';
import 'offline_upload_worker.dart';

export 'offline_upload_models.dart';
export 'offline_upload_worker.dart' show OfflineCredentials;

/// Thrown by [OfflineUploads.guard] after the action was saved to the queue.
/// Screens catch it and show [offlineQueuedMessage] instead of an error.
class OfflineUploadQueued implements Exception {
  const OfflineUploadQueued(this.groupId, {this.largeFile = false});
  final String groupId;
  final bool largeFile;

  @override
  String toString() => largeFile
      ? '$offlineQueuedMessage Large files can take a while to upload.'
      : offlineQueuedMessage;
}

const String offlineQueuedMessage =
    'No network. Saved on this phone and will upload automatically when the network is back.';

/// Warn when a queued file is bigger than this.
const int kOfflineLargeFileBytes = 50 * 1024 * 1024;

String newOfflineId() {
  final rnd = Random.secure();
  final bytes = List<int>.generate(16, (_) => rnd.nextInt(256));
  return bytes.map((b) => b.toRadixString(16).padLeft(2, '0')).join();
}

class OfflineUploads extends ChangeNotifier {
  OfflineUploads._();
  static final OfflineUploads instance = OfflineUploads._();

  final OfflineUploadStore _store = SqfliteOfflineUploadStore();
  OfflineUploadWorker? _worker;
  bool _started = false;
  Timer? _timer;
  final List<Timer> _reconnectTimers = [];
  // ignore: unused_field
  StreamSubscription<dynamic>? _connectivity;
  List<OfflineGroup> _groups = const [];
  bool _online = true;

  /// Test hooks.
  Future<bool> Function()? debugOnlineCheck;
  Future<Directory> Function()? debugStorageDir;
  http.Client Function()? debugHttpClient;
  @visibleForTesting
  OfflineUploadStore? debugStore;
  @visibleForTesting
  Future<OfflineCredentials> Function()? debugCredentials;

  OfflineUploadStore get _activeStore => debugStore ?? _store;

  Future<OfflineCredentials> _readCredentials() =>
      debugCredentials != null ? debugCredentials!() : _credentials();

  List<OfflineGroup> get groups => _groups;
  bool get online => _online;

  int get pendingCount => _groups
      .where((g) =>
          g.status == OfflineStepStatus.waiting ||
          g.status == OfflineStepStatus.uploading)
      .length;
  int get failedCount =>
      _groups.where((g) => g.status == OfflineStepStatus.failed).length;

  OfflineUploadWorker get _w {
    final store = _activeStore;
    if (_worker != null && identical(_worker!.store, store)) {
      return _worker!;
    }
    return _worker = OfflineUploadWorker(
      store: store,
      transport: _send,
      credentials: _readCredentials,
      fileExists: (path) => File(path).exists(),
      onChanged: () => unawaited(refresh()),
      onGroupUploaded: _cleanupGroupFiles,
      onLog: (msg) => debugPrint('[OfflineUploads] $msg'),
    );
  }

  void _cancelReconnectTimers() {
    for (final t in _reconnectTimers) {
      t.cancel();
    }
    _reconnectTimers.clear();
  }

  void _scheduleReconnectKicks() {
    _cancelReconnectTimers();
    unawaited(kick(force: true));
    for (final delay in const [
      Duration(seconds: 3),
      Duration(seconds: 8),
      Duration(seconds: 15),
    ]) {
      _reconnectTimers.add(Timer(delay, () {
        if (_online && pendingCount > 0) {
          unawaited(kick(force: true));
        }
      }));
    }
  }

  /// Starts listeners. Safe to call more than once. Never throws.
  Future<void> start() async {
    if (_started) return;
    _started = true;
    final bgRunning = await OfflineBackgroundScheduler.isBackgroundRunning();
    if (!bgRunning) {
      try {
        // After a crash or kill mid-upload, "uploading" rows go back to waiting.
        for (final s in await _activeStore.allSteps()) {
          if (s.status == OfflineStepStatus.uploading) {
            s.status = OfflineStepStatus.waiting;
            await _activeStore.updateStep(s);
          }
        }
      } catch (_) {}
    }
    await isOnline();
    try {
      _connectivity = Connectivity().onConnectivityChanged.listen((results) {
        final online = results.any((r) => r != ConnectivityResult.none);
        _online = online;
        notifyListeners();
        if (online) {
          _scheduleReconnectKicks();
        } else {
          _cancelReconnectTimers();
        }
      });
    } catch (_) {}
    _timer ??= Timer.periodic(const Duration(seconds: 15), (_) {
      if (pendingCount > 0 && _online) unawaited(kick());
    });
    await refresh();
    await _syncBackgroundSchedule();
    if (_online && pendingCount > 0 && !bgRunning) {
      _scheduleReconnectKicks();
    }
  }

  /// Called when the app comes back to the foreground.
  void onAppResumed() {
    unawaited(() async {
      await refresh();
      if (await isOnline() && pendingCount > 0) {
        _scheduleReconnectKicks();
      }
    }());
  }

  /// Called when the app moves to the background so the OS can drain pending
  /// uploads even if the user closes the app completely.
  void onAppPaused() {
    unawaited(_syncBackgroundSchedule());
  }

  Future<void> _syncBackgroundSchedule() async {
    try {
      final all = await _activeStore.allSteps();
      final hasPending = all.any((s) =>
          (s.status == OfflineStepStatus.waiting ||
              s.status == OfflineStepStatus.uploading) &&
          s.lastError != kOfflinePausedLogin);
      if (hasPending) {
        await OfflineBackgroundScheduler.schedule();
      } else {
        await OfflineBackgroundScheduler.cancel();
      }
    } catch (_) {}
  }

  /// Runs inside a headless background engine (WorkManager / BGTaskScheduler).
  /// Returns `'done'` if no retryable waiting uploads remain, or `'retry'`.
  Future<String> runBackgroundPass() async {
    try {
      for (final s in await _activeStore.allSteps()) {
        if (s.status == OfflineStepStatus.uploading) {
          s.status = OfflineStepStatus.waiting;
          await _activeStore.updateStep(s);
        }
      }
    } catch (_) {}
    try {
      await _w.runOnce(force: true);
    } catch (e) {
      debugPrint('[OfflineUploads] runBackgroundPass error: $e');
    }
    var hasRetryable = false;
    try {
      final creds = await _readCredentials();
      final all = await _activeStore.allSteps();
      hasRetryable = all.any((s) {
        final userMatch = s.userId.isEmpty ||
            creds.userId.isEmpty ||
            s.userId == creds.userId;
        return userMatch &&
            (s.status == OfflineStepStatus.waiting ||
                s.status == OfflineStepStatus.uploading) &&
            s.lastError != kOfflinePausedLogin;
      });
    } catch (_) {}
    final store = _activeStore;
    if (store is SqfliteOfflineUploadStore) {
      try {
        await store.close();
      } catch (_) {}
    }
    return hasRetryable ? 'retry' : 'done';
  }

  Future<void> kick({bool force = false}) async {
    if (await OfflineBackgroundScheduler.isBackgroundRunning()) {
      await refresh();
      return;
    }
    try {
      await _w.runOnce(force: force);
    } catch (e) {
      debugPrint('[OfflineUploads] kick error: $e');
    }
    await refresh();
    await _syncBackgroundSchedule();
  }

  /// Immediately clears in-memory queue state and stops reconnect timers on logout.
  void onLoggedOut() {
    _cancelReconnectTimers();
    if (_groups.isNotEmpty) {
      _groups = const [];
      notifyListeners();
    }
  }

  Future<void> refresh() async {
    try {
      final creds = await _readCredentials();
      if (!creds.signedIn) {
        _groups = const [];
        notifyListeners();
        return;
      }
      final all = await _activeStore.allSteps();
      _groups = groupOfflineSteps(all)
          .where((g) =>
              g.userId.isEmpty ||
              creds.userId.isEmpty ||
              g.userId == creds.userId)
          .toList();
      notifyListeners();
    } catch (_) {}
  }

  static Future<OfflineCredentials> _credentials() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final userId = (prefs.getString('userId') ?? prefs.getString('user_id') ?? '')
          .trim();
      final token = (prefs.getString('api_token') ?? '').trim();
      return OfflineCredentials(
        userId: userId.toLowerCase() == 'null' ? '' : userId,
        apiToken: token.toLowerCase() == 'null' ? '' : token,
      );
    } catch (_) {}
    return const OfflineCredentials();
  }

  Future<bool> isOnline() async {
    bool online;
    if (debugOnlineCheck != null) {
      online = await debugOnlineCheck!();
    } else {
      try {
        final results = await Connectivity().checkConnectivity();
        online = results.any((r) => r != ConnectivityResult.none);
      } catch (_) {
        online = true; // Unknown: try the normal send.
      }
    }
    if (_online != online) {
      _online = online;
      notifyListeners();
    }
    return online;
  }

  Future<Directory> _storageRoot() async {
    if (debugStorageDir != null) return debugStorageDir!();
    final base = await getApplicationSupportDirectory();
    final dir = Directory('${base.path}${Platform.pathSeparator}offline_uploads');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  /// Runs [send] normally. If the phone has no network, or [send] fails with
  /// a connection error, [steps] are saved to the queue and
  /// [OfflineUploadQueued] is thrown. Server rejections are rethrown as-is.
  ///
  /// [steps] is called only when queueing, so it may read current form values.
  Future<T> guard<T>({
    required String kind,
    required String title,
    required Future<T> Function() send,
    required Future<List<OfflineStep>> Function() steps,
    Map<String, String>? nav,
  }) async {
    if (!await isOnline()) {
      final groupId = await enqueue(
        kind: kind,
        title: title,
        steps: await steps(),
        nav: nav,
      );
      throw OfflineUploadQueued(groupId, largeFile: _lastEnqueueLarge);
    }
    try {
      return await send();
    } on OfflineUploadQueued {
      rethrow;
    } catch (e) {
      if (isConnectionError(e)) {
        final groupId = await enqueue(
          kind: kind,
          title: title,
          steps: await steps(),
          nav: nav,
        );
        throw OfflineUploadQueued(groupId, largeFile: _lastEnqueueLarge);
      }
      rethrow;
    }
  }

  bool _lastEnqueueLarge = false;

  /// Saves [steps] as one group. Files are copied into app storage.
  ///
  /// A step's files come from [OfflineStep.files] (field names set, paths on
  /// the phone or already in app storage) — source paths are copied.
  Future<String> enqueue({
    required String kind,
    required String title,
    required List<OfflineStep> steps,
    Map<String, String>? nav,
  }) async {
    final creds = await _readCredentials();
    final groupId = newOfflineId();
    final root = await _storageRoot();
    final dir = Directory('${root.path}${Platform.pathSeparator}$groupId');
    await dir.create(recursive: true);
    final now = DateTime.now().millisecondsSinceEpoch;
    var totalBytes = 0;
    final records = <OfflineStepRecord>[];
    for (var i = 0; i < steps.length; i++) {
      final step = steps[i];
      final copied = <OfflineFilePart>[];
      var n = 0;
      final inputs = <OfflineFilePart>[
        ...step.files,
        for (final source in step.sourcePaths)
          OfflineFilePart(field: 'files', path: source),
      ];
      for (final f in inputs) {
        final name = (f.filename ?? '').trim().isNotEmpty
            ? _safeName(f.filename!)
            : _safeName(f.path);
        String stored = f.path;
        if (!f.path.startsWith(root.path)) {
          stored = '${dir.path}${Platform.pathSeparator}s${i}_${n}_$name';
          await File(f.path).copy(stored);
        }
        try {
          totalBytes += await File(stored).length();
        } catch (_) {}
        copied.add(OfflineFilePart(
          field: f.field,
          path: stored,
          filename: f.filename ?? name,
          contentType: f.contentType,
        ));
        n++;
      }
      if (step.clientIdField != null && (step.clientId ?? '').isEmpty) {
        step.clientId = newOfflineId();
      }
      final stepNav = <String, String>{
        if (i == 0 && nav != null)
          for (final e in nav.entries)
            if (e.value.trim().isNotEmpty) e.key: e.value.trim(),
        ...step.nav,
      };
      records.add(OfflineStepRecord(
        id: '${groupId}_$i',
        groupId: groupId,
        stepIndex: i,
        userId: creds.userId,
        kind: kind,
        title: title,
        step: step.copyWithFiles(copied, navOverride: stepNav),
        status: OfflineStepStatus.waiting,
        attempts: 0,
        createdAt: now,
        updatedAt: now,
      ));
    }
    _lastEnqueueLarge = totalBytes > kOfflineLargeFileBytes;
    if (_lastEnqueueLarge) {
      try {
        globalScaffoldMessengerKey.currentState?.showSnackBar(SnackBar(
          content: Text('Large file (' +
              (totalBytes / (1024 * 1024)).toStringAsFixed(0) +
              ' MB) saved. It may take a while to upload.'),
        ));
      } catch (_) {}
    }
    await _activeStore.insertSteps(records);
    await refresh();
    await _syncBackgroundSchedule();
    if (await isOnline()) {
      unawaited(kick(force: true));
    }
    return groupId;
  }

  /// Writes [bytes] to app storage and returns the path (for chat files that
  /// only exist in memory).
  Future<String> saveBytes(List<int> bytes, String filename) async {
    final root = await _storageRoot();
    final dir = Directory('${root.path}${Platform.pathSeparator}incoming');
    if (!await dir.exists()) await dir.create(recursive: true);
    final path =
        '${dir.path}${Platform.pathSeparator}${newOfflineId()}_${_safeName(filename)}';
    await File(path).writeAsBytes(bytes, flush: true);
    return path;
  }

  static String _safeName(String pathOrName) {
    var name = pathOrName.replaceAll('\\', '/');
    final idx = name.lastIndexOf('/');
    if (idx >= 0) name = name.substring(idx + 1);
    name = name.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (name.isEmpty) name = 'file';
    if (name.length > 80) name = name.substring(name.length - 80);
    return name;
  }

  /// User tapped retry on a failed group.
  Future<void> retryGroup(String groupId) async {
    for (final s in await _activeStore.allSteps()) {
      if (s.groupId == groupId && s.status == OfflineStepStatus.failed) {
        s.status = OfflineStepStatus.waiting;
        s.lastError = null;
        s.nextAttemptAt = 0;
        s.attempts = 0;
        await _activeStore.updateStep(s);
      }
    }
    await refresh();
    await _syncBackgroundSchedule();
    await kick(force: true);
  }

  Future<void> _cleanupGroupFiles(OfflineGroup group) async {
    try {
      final root = await _storageRoot();
      for (final path in group.filePaths) {
        if (path.startsWith(root.path)) {
          try {
            final file = File(path);
            if (await file.exists()) await file.delete();
          } catch (_) {}
        }
      }
      final dir = Directory('${root.path}${Platform.pathSeparator}${group.groupId}');
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
  }

  /// Removes completed groups from the queue and cleans up any leftover files.
  Future<void> clearUploaded() async {
    final groups = groupOfflineSteps(await _activeStore.allSteps());
    for (final g in groups) {
      if (g.status == OfflineStepStatus.uploaded) {
        await _cleanupGroupFiles(g);
        await _activeStore.deleteGroup(g.groupId);
      }
    }
    await refresh();
    await _syncBackgroundSchedule();
  }

  /// Removes failed groups for the current user and cleans up their saved files.
  Future<void> clearFailed() async {
    final creds = await _readCredentials();
    final groups = groupOfflineSteps(await _activeStore.allSteps());
    for (final g in groups) {
      final userMatch = g.userId.isEmpty ||
          creds.userId.isEmpty ||
          g.userId == creds.userId;
      if (userMatch && g.status == OfflineStepStatus.failed) {
        await _cleanupGroupFiles(g);
        await _activeStore.deleteGroup(g.groupId);
      }
    }
    await refresh();
    await _syncBackgroundSchedule();
  }

  /// User removed a failed/waiting group (deletes its saved copies).
  Future<void> discardGroup(String groupId) async {
    final rows = (await _activeStore.allSteps()).where((s) => s.groupId == groupId).toList();
    if (rows.isNotEmpty) {
      await _cleanupGroupFiles(OfflineGroup(rows));
    } else {
      try {
        final root = await _storageRoot();
        final dir = Directory('${root.path}${Platform.pathSeparator}$groupId');
        if (await dir.exists()) await dir.delete(recursive: true);
      } catch (_) {}
    }
    await _activeStore.deleteGroup(groupId);
    await refresh();
    await _syncBackgroundSchedule();
  }

  Future<OfflineHttpResponse> _send(OfflineHttpRequest req) async {
    final client = debugHttpClient != null ? debugHttpClient!() : http.Client();
    try {
      final uri = Uri.parse(req.url);
      Map<String, String> headers = req.headers;
      final hasCookie = headers.keys.any((k) => k.toLowerCase() == 'cookie');
      if (!hasCookie && uri.host.toLowerCase().endsWith('buildahome.in')) {
        try {
          final prefs = await SharedPreferences.getInstance();
          final cookie = (prefs.getString('erp_session_cookie') ??
                  prefs.getString('client_portal_session_cookie') ??
                  '')
              .trim();
          if (cookie.isNotEmpty) {
            headers = {...headers, 'Cookie': cookie};
          }
        } catch (_) {}
      }
      http.Response response;
      if (req.encoding == 'multipart') {
        final request = http.MultipartRequest(req.method, uri);
        request.followRedirects = false;
        request.headers.addAll(headers);
        request.fields.addAll(req.fields);
        for (final f in req.files) {
          MediaType? type;
          final ct = f.contentType;
          if (ct != null && ct.contains('/')) {
            final parts = ct.split('/');
            type = MediaType(parts[0], parts[1]);
          }
          request.files.add(await http.MultipartFile.fromPath(
            f.field,
            f.path,
            filename: f.filename,
            contentType: type,
          ));
        }
        final streamed = await client.send(request).timeout(req.timeout);
        response = await http.Response.fromStream(streamed);
      } else if (req.encoding == 'json') {
        final encoded = req.jsonBody == null ? null : jsonEncode(req.jsonBody);
        final method = req.method.toUpperCase();
        if (method == 'PATCH') {
          response = await client
              .patch(uri, headers: headers, body: encoded)
              .timeout(req.timeout);
        } else if (method == 'PUT') {
          response = await client
              .put(uri, headers: headers, body: encoded)
              .timeout(req.timeout);
        } else {
          response = await client
              .post(uri, headers: headers, body: encoded)
              .timeout(req.timeout);
        }
      } else {
        response = await client
            .post(uri, headers: headers, body: req.fields)
            .timeout(req.timeout);
      }
      return OfflineHttpResponse(response.statusCode, response.body);
    } finally {
      client.close();
    }
  }
}

/// True when [error] means the action was saved for later.
bool isOfflineQueued(Object? error) => error is OfflineUploadQueued;
