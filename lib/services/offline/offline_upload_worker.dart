/// Worker that sends queued upload steps when the network is back.

import 'dart:async';
import 'dart:convert';

import 'offline_upload_models.dart';
import 'offline_upload_store.dart';

class OfflineHttpFile {
  OfflineHttpFile({
    required this.field,
    required this.path,
    this.filename,
    this.contentType,
  });

  final String field;
  final String path;
  final String? filename;
  final String? contentType;
}

class OfflineHttpRequest {
  OfflineHttpRequest({
    required this.encoding,
    required this.method,
    required this.url,
    required this.fields,
    required this.headers,
    required this.files,
    required this.timeout,
    this.jsonBody,
  });

  final String encoding;
  final String method;
  final String url;
  final Map<String, String> fields;
  final Map<String, String> headers;
  final List<OfflineHttpFile> files;
  final Duration timeout;
  final dynamic jsonBody;
}

class OfflineHttpResponse {
  OfflineHttpResponse(this.statusCode, this.body);
  final int statusCode;
  final String body;
}

typedef OfflineTransport = Future<OfflineHttpResponse> Function(
  OfflineHttpRequest request,
);

class OfflineCredentials {
  const OfflineCredentials({this.userId = '', this.apiToken = ''});
  final String userId;
  final String apiToken;
  bool get signedIn => userId.trim().isNotEmpty || apiToken.trim().isNotEmpty;
}

enum _Outcome { ok, network, rejected, auth, missingFile }

class _StepOutcome {
  _StepOutcome(this.outcome, {this.reason, this.result});
  final _Outcome outcome;
  final String? reason;
  final Map<String, dynamic>? result;
}

/// Sends queued groups oldest first, one worker at a time.
class OfflineUploadWorker {
  OfflineUploadWorker({
    required this.store,
    required this.transport,
    required this.credentials,
    required this.fileExists,
    this.onChanged,
    this.onGroupUploaded,
    this.onLog,
    DateTime Function()? clock,
    this.maxServerErrorAttempts = 8,
    this.uploadedKeep = const Duration(hours: 24),
  }) : _clock = clock ?? DateTime.now;

  final OfflineUploadStore store;
  final OfflineTransport transport;
  final Future<OfflineCredentials> Function() credentials;
  final Future<bool> Function(String path) fileExists;
  final void Function()? onChanged;
  final Future<void> Function(OfflineGroup group)? onGroupUploaded;
  final void Function(String message)? onLog;
  final DateTime Function() _clock;
  final int maxServerErrorAttempts;
  final Duration uploadedKeep;

  bool _running = false;
  bool _rerun = false;
  Completer<void>? _activeRun;

  bool get isRunning => _running;

  int _now() => _clock().millisecondsSinceEpoch;

  /// Runs one pass. A second call while running is folded into one more pass
  /// and awaits its completion.
  Future<void> runOnce({bool force = false}) async {
    if (_running) {
      _rerun = true;
      await _activeRun?.future;
      return;
    }
    _running = true;
    final completer = Completer<void>();
    _activeRun = completer;
    try {
      do {
        _rerun = false;
        await _pass(force: force);
      } while (_rerun);
    } finally {
      _running = false;
      _activeRun = null;
      if (!completer.isCompleted) completer.complete();
    }
  }

  Future<void> _pass({required bool force}) async {
    final creds = await credentials();
    if (!creds.signedIn) {
      onLog?.call('skip pass: user signed out');
      return; // Logged out: keep everything, send nothing.
    }
    final all = await store.allSteps();
    final groups = groupOfflineSteps(all);
    for (final group in groups) {
      if (group.userId.isNotEmpty &&
          creds.userId.isNotEmpty &&
          group.userId != creds.userId) {
        continue; // Another user's queued uploads wait for that user.
      }
      if (group.status == OfflineStepStatus.uploaded) {
        final last = group.steps.map((s) => s.updatedAt).reduce((a, b) => a > b ? a : b);
        if (_now() - last > uploadedKeep.inMilliseconds) {
          await store.deleteGroup(group.groupId);
          onChanged?.call();
        }
        continue;
      }
      if (group.status == OfflineStepStatus.failed) continue;
      final pending = group.steps
          .where((s) => s.status != OfflineStepStatus.uploaded)
          .toList();
      if (!force && pending.any((s) => s.nextAttemptAt > _now())) {
        onLog?.call('backoff waiting for group ${group.groupId} (${group.kind})');
        continue;
      }

      var stopAll = false;
      for (final step in pending) {
        step.status = OfflineStepStatus.uploading;
        step.updatedAt = _now();
        await store.updateStep(step);
        onChanged?.call();

        final outcome = await _sendStep(group, step, creds);
        step.attempts += 1;
        step.updatedAt = _now();
        switch (outcome.outcome) {
          case _Outcome.ok:
            onLog?.call('uploaded ${group.kind} step ${step.stepIndex}');
            step.status = OfflineStepStatus.uploaded;
            step.result = outcome.result;
            step.lastError = null;
            step.nextAttemptAt = 0;
            await store.updateStep(step);
            onChanged?.call();
            break;
          case _Outcome.network:
            final wait = backoff(step.attempts);
            onLog?.call('network retry ${group.kind} step ${step.stepIndex} in ${wait.inSeconds}s: ${outcome.reason ?? ""}');
            step.status = OfflineStepStatus.waiting;
            step.lastError = null;
            step.nextAttemptAt = _now() + wait.inMilliseconds;
            await store.updateStep(step);
            onChanged?.call();
            stopAll = true; // Still offline: don't hammer the rest.
            break;
          case _Outcome.auth:
            onLog?.call('auth pause ${group.kind} step ${step.stepIndex}: ${outcome.reason ?? ""}');
            step.status = OfflineStepStatus.waiting;
            step.lastError = kOfflinePausedLogin;
            step.nextAttemptAt = 0;
            await store.updateStep(step);
            onChanged?.call();
            stopAll = true;
            break;
          case _Outcome.rejected:
            onLog?.call('rejected ${group.kind} step ${step.stepIndex}: ${outcome.reason ?? ""}');
            step.status = OfflineStepStatus.failed;
            step.lastError = outcome.reason ?? 'The server rejected this upload.';
            await store.updateStep(step);
            onChanged?.call();
            stopAll = false;
            break;
          case _Outcome.missingFile:
            onLog?.call('missing file ${group.kind} step ${step.stepIndex}');
            step.status = OfflineStepStatus.failed;
            step.lastError = 'The saved file is no longer on this phone.';
            await store.updateStep(step);
            onChanged?.call();
            break;
        }
        if (outcome.outcome != _Outcome.ok) break;
      }
      if (group.steps.every((s) => s.status == OfflineStepStatus.uploaded)) {
        try {
          await onGroupUploaded?.call(group);
        } catch (_) {}
      }
      if (stopAll) break;
    }
  }

  /// 30 s, 1 min, 2 min, 4 min ... capped at 15 min.
  static Duration backoff(int attempts) {
    final n = attempts < 1 ? 1 : attempts;
    var seconds = 30 * (1 << (n - 1 > 6 ? 6 : n - 1));
    if (seconds > 900) seconds = 900;
    return Duration(seconds: seconds);
  }

  Future<_StepOutcome> _sendStep(
    OfflineGroup group,
    OfflineStepRecord record,
    OfflineCredentials creds,
  ) async {
    final step = record.step;
    for (final f in step.files) {
      if (!await fileExists(f.path)) {
        return _StepOutcome(_Outcome.missingFile);
      }
    }
    final earlier = <int, Map<String, dynamic>>{};
    for (final s in group.steps) {
      if (s.status == OfflineStepStatus.uploaded && s.result != null) {
        earlier[s.stepIndex] = s.result!;
      }
    }
    String sub(String value) => resolvePlaceholders(value, earlier, creds);

    var url = sub(step.url);
    final fields = <String, String>{
      for (final e in step.fields.entries) e.key: sub(e.value),
    };
    final headers = <String, String>{
      for (final e in step.headers.entries) e.key: sub(e.value),
    };
    dynamic jsonBody = step.jsonBody == null
        ? null
        : _substituteJson(step.jsonBody, sub);
    final clientId = step.clientId;
    if (step.clientIdField != null && clientId != null && clientId.isNotEmpty) {
      if (step.clientIdIn == 'json') {
        if (jsonBody is Map) {
          jsonBody = Map<String, dynamic>.from(jsonBody)
            ..[step.clientIdField!] = clientId;
        }
      } else if (step.clientIdIn == 'query') {
        final uri = Uri.parse(url);
        url = uri.replace(queryParameters: {
          ...uri.queryParameters,
          step.clientIdField!: clientId,
        }).toString();
      } else {
        fields[step.clientIdField!] = clientId;
      }
    }

    OfflineHttpResponse response;
    onLog?.call('sending ${step.method} ${_redactUrl(url)} (${step.encoding})');
    try {
      response = await transport(OfflineHttpRequest(
        encoding: step.encoding,
        method: step.method,
        url: url,
        fields: fields,
        headers: headers,
        jsonBody: jsonBody,
        files: [
          for (final f in step.files)
            OfflineHttpFile(
              field: f.field,
              path: f.path,
              filename: f.filename,
              contentType: f.contentType,
            ),
        ],
        timeout: Duration(seconds: step.timeoutSeconds),
      ));
    } catch (e) {
      if (e.toString().contains('SessionInvalidated')) {
        return _StepOutcome(_Outcome.auth, reason: e.toString());
      }
      return _StepOutcome(_Outcome.network, reason: e.toString());
    }

    final code = response.statusCode;
    final body = response.body;
    onLog?.call('response $code for ${_redactUrl(url)}');
    if (code == 401 || _looksLikeLoginPage(code, body)) {
      return _StepOutcome(_Outcome.auth, reason: 'HTTP $code');
    }
    if (code == 408 || code == 429 || code >= 500) {
      if (record.attempts + 1 >= maxServerErrorAttempts) {
        return _StepOutcome(
          _Outcome.rejected,
          reason: 'The server could not save this (error $code). Tap retry.',
        );
      }
      return _StepOutcome(_Outcome.network, reason: 'HTTP $code');
    }
    final verdict = evaluateSuccess(step.success, code, body);
    if (!verdict.ok) {
      return _StepOutcome(_Outcome.rejected, reason: verdict.reason);
    }
    dynamic decoded;
    try {
      decoded = jsonDecode(body);
    } catch (_) {}
    return _StepOutcome(_Outcome.ok, result: {
      'status': code,
      'body': body.length > 200000 ? body.substring(0, 200000) : body,
      if (decoded != null) 'json': decoded,
      'filenames': [for (final f in step.files) f.filename ?? _basename(f.path)],
    });
  }
}

String _redactUrl(String raw) {
  return raw.replaceAll(RegExp(r'api_token=[^&]+'), 'api_token=***');
}

String _basename(String path) {
  final normalized = path.replaceAll('\\', '/');
  final idx = normalized.lastIndexOf('/');
  return idx < 0 ? normalized : normalized.substring(idx + 1);
}

bool _looksLikeLoginPage(int code, String body) {
  if (code >= 300 && code < 400) return true;
  final t = body.trimLeft().toLowerCase();
  return t.startsWith('<!doctype') || t.startsWith('<html');
}

class SuccessVerdict {
  SuccessVerdict(this.ok, [this.reason]);
  final bool ok;
  final String? reason;
}

String? _messageOf(dynamic decoded) {
  if (decoded is Map) {
    for (final key in const ['message', 'reason', 'error', 'detail']) {
      final v = decoded[key];
      if (v != null && v.toString().trim().isNotEmpty) return v.toString().trim();
    }
  }
  return null;
}

/// Decides whether a reply means the step was saved.
SuccessVerdict evaluateSuccess(String rule, int code, String body) {
  dynamic decoded;
  try {
    decoded = jsonDecode(body);
  } catch (_) {}
  final ok2xx = code >= 200 && code < 300;
  switch (rule) {
    case 'text_success':
      if (ok2xx && body.trim().toLowerCase() == 'success') {
        return SuccessVerdict(true);
      }
      return SuccessVerdict(false, _messageOf(decoded) ?? 'Upload failed ($code).');
    case 'indent_file':
      if (ok2xx && decoded is Map && decoded['message']?.toString() == 'success') {
        return SuccessVerdict(true);
      }
      return SuccessVerdict(false, 'The indent file was not saved ($code).');
    case 'dpr_saved':
      if (ok2xx && body.trim() == 'Image uploaded') return SuccessVerdict(true);
      return SuccessVerdict(false, _messageOf(decoded) ?? 'The daily update was not saved.');
    case 'chat_upload':
      if (decoded is Map && decoded['success'] == false) {
        return SuccessVerdict(false, _messageOf(decoded) ?? 'File upload failed.');
      }
      if (!ok2xx) {
        return SuccessVerdict(false, _messageOf(decoded) ?? 'File upload failed ($code).');
      }
      if (chatUploadUrl(decoded) == null) {
        return SuccessVerdict(false, 'File upload failed: no file link returned.');
      }
      return SuccessVerdict(true);
    case '2xx_not_false':
    case '2xx':
    default:
      if (!ok2xx) {
        return SuccessVerdict(false, _messageOf(decoded) ?? 'The server rejected this ($code).');
      }
      if (decoded is Map && decoded['success'] == false) {
        return SuccessVerdict(false, _messageOf(decoded) ?? 'The server rejected this.');
      }
      if (rule == '2xx_not_false' &&
          decoded is Map &&
          decoded['message']?.toString() == 'failed') {
        return SuccessVerdict(false, 'The server could not save this.');
      }
      return SuccessVerdict(true);
  }
}

String? chatUploadUrl(dynamic upload) {
  if (upload is! Map) return null;
  final direct = upload['url'] ?? upload['storage_path'] ?? upload['path'];
  if (direct != null && direct.toString().trim().isNotEmpty) {
    return direct.toString();
  }
  for (final key in const ['data', 'file']) {
    final nested = upload[key];
    if (nested is Map) {
      final url = nested['url'] ?? nested['storage_path'] ?? nested['path'];
      if (url != null && url.toString().trim().isNotEmpty) return url.toString();
    }
  }
  return null;
}

String? chatUploadFilename(dynamic upload) {
  if (upload is! Map) return null;
  final direct = upload['filename'] ?? upload['file_name'];
  if (direct != null && direct.toString().trim().isNotEmpty) {
    return direct.toString();
  }
  for (final key in const ['data', 'file']) {
    final nested = upload[key];
    if (nested is Map) {
      final name = nested['filename'] ?? nested['file_name'];
      if (name != null && name.toString().trim().isNotEmpty) return name.toString();
    }
  }
  return null;
}

dynamic _substituteJson(dynamic value, String Function(String) sub) {
  if (value is String) return sub(value);
  if (value is List) return value.map((v) => _substituteJson(v, sub)).toList();
  if (value is Map) {
    return value.map((k, v) => MapEntry(k.toString(), _substituteJson(v, sub)));
  }
  return value;
}

/// Replaces credential and earlier-step placeholders in [value].
String resolvePlaceholders(
  String value,
  Map<int, Map<String, dynamic>> earlier,
  OfflineCredentials creds,
) {
  var out = value
      .replaceAll(kOfflineTokenPlaceholder, creds.apiToken)
      .replaceAll(kOfflineUserPlaceholder, creds.userId);
  if (!out.contains('{{s')) return out;
  return out.replaceAllMapped(kOfflinePlaceholder, (m) {
    final idx = int.tryParse(m.group(1) ?? '') ?? -1;
    final path = m.group(2) ?? '';
    final result = earlier[idx];
    if (result == null) return '';
    final resolved = lookupResult(result, path);
    return resolved ?? '';
  });
}

String? lookupResult(Map<String, dynamic> result, String path) {
  if (path == r'$body') return result['body']?.toString();
  if (path.startsWith(r'$filename')) {
    final names = result['filenames'];
    final parts = path.split('.');
    final i = parts.length > 1 ? int.tryParse(parts[1]) ?? 0 : 0;
    if (names is List && i < names.length) return names[i]?.toString();
    return null;
  }
  final json = result['json'];
  if (path == r'$chat_url') return chatUploadUrl(json);
  if (path == r'$chat_filename') {
    final name = chatUploadFilename(json);
    if (name != null) return name;
    final names = result['filenames'];
    if (names is List && names.isNotEmpty) return names[0]?.toString();
    return null;
  }
  if (path == r'$msg_id') {
    if (json is Map) {
      final direct = json['id'] ?? json['message_id'];
      if (direct != null) return direct.toString();
      for (final key in const ['message', 'data']) {
        final nested = json[key];
        if (nested is Map) {
          final v = nested['id'] ?? nested['message_id'];
          if (v != null) return v.toString();
        }
      }
    }
    return null;
  }
  dynamic cur = json;
  for (final key in path.split('.')) {
    if (cur is Map && cur.containsKey(key)) {
      cur = cur[key];
    } else if (cur is Map && cur['data'] is Map && (cur['data'] as Map).containsKey(key)) {
      cur = (cur['data'] as Map)[key];
    } else if (cur is List && int.tryParse(key) != null && int.parse(key) < cur.length) {
      cur = cur[int.parse(key)];
    } else {
      return null;
    }
  }
  if (cur == null) return null;
  if (cur is Map || cur is List) return jsonEncode(cur);
  return cur.toString();
}
