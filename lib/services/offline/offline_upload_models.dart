/// Offline "send later" queue: data model for queued upload steps.
///
/// A user action that uploads photos/videos/files (and any follow-up calls
/// such as "save DPR" or "send chat message") is stored as one *group* of
/// ordered *steps*. The worker sends the steps of a group in order and keeps
/// each step's server reply so later steps can use values from it
/// (for example the note_id returned by post_comment).

import 'dart:convert';

enum OfflineStepStatus { waiting, uploading, uploaded, failed }

OfflineStepStatus offlineStatusFromString(String? raw) {
  switch ((raw ?? '').trim()) {
    case 'uploading':
      return OfflineStepStatus.uploading;
    case 'uploaded':
      return OfflineStepStatus.uploaded;
    case 'failed':
      return OfflineStepStatus.failed;
    default:
      return OfflineStepStatus.waiting;
  }
}

/// One file attached to a step. [path] points at the copy inside the app
/// support directory, never at the picker's cache file.
class OfflineFilePart {
  OfflineFilePart({
    required this.field,
    required this.path,
    this.filename,
    this.contentType,
  });

  final String field;
  final String path;
  final String? filename;

  /// "type/subtype", optional.
  final String? contentType;

  Map<String, dynamic> toJson() => {
        'field': field,
        'path': path,
        if (filename != null) 'filename': filename,
        if (contentType != null) 'content_type': contentType,
      };

  factory OfflineFilePart.fromJson(Map<String, dynamic> json) =>
      OfflineFilePart(
        field: (json['field'] ?? 'file').toString(),
        path: (json['path'] ?? '').toString(),
        filename: json['filename']?.toString(),
        contentType: json['content_type']?.toString(),
      );
}

/// Credential placeholders replaced with the *current* saved login at send
/// time, so a token refreshed after queueing is used.
const String kOfflineTokenPlaceholder = '{{api_token}}';
const String kOfflineUserPlaceholder = '{{user_id}}';

/// Placeholder for a value taken from an earlier step's reply:
/// `{{s0.note_id}}`, `{{s0.$filename.0}}` (filename of the first file
/// sent in step 0), `{{s0.$chat_url}}` (chat upload url),
/// `{{s0.$chat_filename}}`, `{{s1.id}}` / `{{s1.message.id}}`.
final RegExp kOfflinePlaceholder = RegExp(r'\{\{s(\d+)\.([^}]+)\}\}');

class OfflineStep {
  OfflineStep({
    required this.encoding,
    required this.url,
    this.method = 'POST',
    Map<String, String>? fields,
    Map<String, String>? headers,
    this.jsonBody,
    List<OfflineFilePart>? files,
    List<String>? sourcePaths,
    this.success = '2xx',
    this.clientIdField,
    this.clientIdIn = 'field',
    this.clientId,
    this.timeoutSeconds = 120,
    this.label,
    Map<String, String>? nav,
  })  : fields = fields ?? <String, String>{},
        headers = headers ?? <String, String>{},
        files = files ?? <OfflineFilePart>[],
        sourcePaths = sourcePaths ?? <String>[],
        nav = nav ?? <String, String>{};

  /// multipart | form | json
  final String encoding;
  final String method;
  final String url;
  final Map<String, String> fields;
  final Map<String, String> headers;

  /// JSON body for encoding == json (may contain placeholders).
  final dynamic jsonBody;
  final List<OfflineFilePart> files;

  /// Original device paths, used only while enqueueing (copied to [files]).
  final List<String> sourcePaths;

  /// 2xx | 2xx_not_false | text_success | chat_upload | indent_file
  final String success;

  /// Optional idempotency field, e.g. client_upload_id / client_message_id.
  final String? clientIdField;

  /// field | json | query
  final String clientIdIn;
  String? clientId;
  final int timeoutSeconds;
  final String? label;

  /// Optional screen/task/project metadata for tap-to-open navigation.
  final Map<String, String> nav;

  Map<String, dynamic> toJson() => {
        'encoding': encoding,
        'method': method,
        'url': url,
        'fields': fields,
        'headers': headers,
        if (jsonBody != null) 'json_body': jsonBody,
        'files': files.map((f) => f.toJson()).toList(),
        'success': success,
        if (clientIdField != null) 'client_id_field': clientIdField,
        'client_id_in': clientIdIn,
        if (clientId != null) 'client_id': clientId,
        'timeout_seconds': timeoutSeconds,
        if (label != null) 'label': label,
        if (nav.isNotEmpty) 'nav': nav,
      };

  factory OfflineStep.fromJson(Map<String, dynamic> json) => OfflineStep(
        encoding: (json['encoding'] ?? 'multipart').toString(),
        method: (json['method'] ?? 'POST').toString(),
        url: (json['url'] ?? '').toString(),
        fields: _stringMap(json['fields']),
        headers: _stringMap(json['headers']),
        jsonBody: json['json_body'],
        files: (json['files'] is List)
            ? (json['files'] as List)
                .whereType<Map>()
                .map((f) => OfflineFilePart.fromJson(Map<String, dynamic>.from(f)))
                .toList()
            : <OfflineFilePart>[],
        success: (json['success'] ?? '2xx').toString(),
        clientIdField: json['client_id_field']?.toString(),
        clientIdIn: (json['client_id_in'] ?? 'field').toString(),
        clientId: json['client_id']?.toString(),
        timeoutSeconds: (json['timeout_seconds'] is num)
            ? (json['timeout_seconds'] as num).toInt()
            : 120,
        label: json['label']?.toString(),
        nav: _stringMap(json['nav']),
      );

  OfflineStep copyWithFiles(
    List<OfflineFilePart> newFiles, {
    Map<String, String>? navOverride,
  }) =>
      OfflineStep(
        encoding: encoding,
        method: method,
        url: url,
        fields: Map<String, String>.from(fields),
        headers: Map<String, String>.from(headers),
        jsonBody: jsonBody,
        files: newFiles,
        success: success,
        clientIdField: clientIdField,
        clientIdIn: clientIdIn,
        clientId: clientId,
        timeoutSeconds: timeoutSeconds,
        label: label,
        nav: navOverride ?? Map<String, String>.from(nav),
      );
}

Map<String, String> _stringMap(dynamic raw) {
  if (raw is! Map) return <String, String>{};
  return raw.map((k, v) => MapEntry(k.toString(), v?.toString() ?? ''));
}

/// A stored step row.
class OfflineStepRecord {
  OfflineStepRecord({
    required this.id,
    required this.groupId,
    required this.stepIndex,
    required this.userId,
    required this.kind,
    required this.title,
    required this.step,
    required this.status,
    required this.attempts,
    required this.createdAt,
    required this.updatedAt,
    this.lastError,
    this.nextAttemptAt = 0,
    this.result,
  });

  final String id;
  final String groupId;
  final int stepIndex;
  final String userId;
  final String kind;
  final String title;
  OfflineStep step;
  OfflineStepStatus status;
  int attempts;
  String? lastError;
  int nextAttemptAt;
  final int createdAt;
  int updatedAt;

  /// Saved server reply: {status, body, json?, filename?}
  Map<String, dynamic>? result;

  String get resultBody => (result?['body'] ?? '').toString();

  Map<String, dynamic> toRow() => {
        'id': id,
        'group_id': groupId,
        'step_index': stepIndex,
        'user_id': userId,
        'kind': kind,
        'title': title,
        'payload_json': jsonEncode(step.toJson()),
        'status': status.name,
        'attempts': attempts,
        'last_error': lastError,
        'next_attempt_at': nextAttemptAt,
        'created_at': createdAt,
        'updated_at': updatedAt,
        'result_json': result == null ? null : jsonEncode(result),
      };

  factory OfflineStepRecord.fromRow(Map<String, dynamic> row) {
    Map<String, dynamic>? result;
    final rawResult = row['result_json'];
    if (rawResult is String && rawResult.isNotEmpty) {
      try {
        final decoded = jsonDecode(rawResult);
        if (decoded is Map) result = Map<String, dynamic>.from(decoded);
      } catch (_) {}
    }
    Map<String, dynamic> payload = {};
    try {
      final decoded = jsonDecode((row['payload_json'] ?? '{}').toString());
      if (decoded is Map) payload = Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return OfflineStepRecord(
      id: row['id'].toString(),
      groupId: row['group_id'].toString(),
      stepIndex: (row['step_index'] as num?)?.toInt() ?? 0,
      userId: (row['user_id'] ?? '').toString(),
      kind: (row['kind'] ?? '').toString(),
      title: (row['title'] ?? '').toString(),
      step: OfflineStep.fromJson(payload),
      status: offlineStatusFromString(row['status']?.toString()),
      attempts: (row['attempts'] as num?)?.toInt() ?? 0,
      lastError: row['last_error']?.toString(),
      nextAttemptAt: (row['next_attempt_at'] as num?)?.toInt() ?? 0,
      createdAt: (row['created_at'] as num?)?.toInt() ?? 0,
      updatedAt: (row['updated_at'] as num?)?.toInt() ?? 0,
      result: result,
    );
  }
}

/// One user action (all its steps), as shown in the UI.
class OfflineGroup {
  OfflineGroup(this.steps)
      : assert(steps.isNotEmpty, 'group needs at least one step');

  final List<OfflineStepRecord> steps;

  String get groupId => steps.first.groupId;
  String get title => steps.first.title;
  String get kind => steps.first.kind;
  String get userId => steps.first.userId;
  int get createdAt => steps.first.createdAt;

  OfflineStepStatus get status {
    if (steps.any((s) => s.status == OfflineStepStatus.failed)) {
      return OfflineStepStatus.failed;
    }
    if (steps.every((s) => s.status == OfflineStepStatus.uploaded)) {
      return OfflineStepStatus.uploaded;
    }
    if (steps.any((s) => s.status == OfflineStepStatus.uploading)) {
      return OfflineStepStatus.uploading;
    }
    return OfflineStepStatus.waiting;
  }

  String? get lastError {
    for (final s in steps) {
      if (s.status == OfflineStepStatus.failed && (s.lastError ?? '').isNotEmpty) {
        return s.lastError;
      }
    }
    for (final s in steps) {
      if ((s.lastError ?? '').isNotEmpty) return s.lastError;
    }
    return null;
  }

  bool get pausedForLogin =>
      steps.any((s) => s.status != OfflineStepStatus.uploaded && s.lastError == kOfflinePausedLogin);

  List<String> get filePaths => [
        for (final s in steps)
          for (final f in s.step.files) f.path,
      ];

  Map<String, String> get nav {
    final merged = <String, String>{};
    for (final s in steps) {
      for (final e in s.step.nav.entries) {
        final v = e.value.trim();
        if (v.isNotEmpty && (merged[e.key] ?? '').isEmpty) {
          merged[e.key] = v;
        }
      }
    }
    return merged;
  }
}

const String kOfflinePausedLogin = '__paused_login__';

List<OfflineGroup> groupOfflineSteps(List<OfflineStepRecord> rows) {
  final byGroup = <String, List<OfflineStepRecord>>{};
  for (final row in rows) {
    byGroup.putIfAbsent(row.groupId, () => <OfflineStepRecord>[]).add(row);
  }
  final groups = byGroup.values.map((list) {
    list.sort((a, b) => a.stepIndex.compareTo(b.stepIndex));
    return OfflineGroup(list);
  }).toList();
  groups.sort((a, b) {
    final c = a.createdAt.compareTo(b.createdAt);
    if (c != 0) return c;
    return a.groupId.compareTo(b.groupId);
  });
  return groups;
}
