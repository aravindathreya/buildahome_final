import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import '../models/workflow_document.dart';
import 'api_http.dart';
import 'session_manager.dart';

/// Project documents + approved DOCs for the selected ERP project (old and new).
class OfficeDocumentsResult {
  final bool canView;
  final String projectId;
  final List<WorkflowDocumentUpload> documents;

  const OfficeDocumentsResult({
    required this.canView,
    required this.projectId,
    this.documents = const [],
  });

  int get total => documents.length;
}

/// GET /api/mobile/project/<id>/office_documents
class OfficeDocumentsService {
  OfficeDocumentsService._();
  static final OfficeDocumentsService instance = OfficeDocumentsService._();

  static const List<String> baseUrls = [
    'https://office.buildahome.in',
    'https://app.buildahome.in',
  ];
  static const Duration requestTimeout = Duration(seconds: 15);

  final Map<String, OfficeDocumentsResult> _cache = {};

  OfficeDocumentsResult? cached(String projectId) => _cache[projectId];

  Future<OfficeDocumentsResult> fetch(
    String projectId, {
    bool force = false,
  }) async {
    final pid = projectId.trim();
    if (pid.isEmpty) {
      throw Exception('Select a project first');
    }
    if (!force && _cache.containsKey(pid)) return _cache[pid]!;

    final prefs = await SharedPreferences.getInstance();
    final token = (prefs.getString('api_token') ?? '').trim();
    if (token.isEmpty || token.toLowerCase() == 'null') {
      throw Exception('Please log in again');
    }
    final userId =
        (prefs.getString('userId') ?? prefs.getString('user_id') ?? '').trim();
    final query = <String, String>{
      'api_token': token,
      if (userId.isNotEmpty) 'user_id': userId,
    };
    final headers = <String, String>{
      'Accept': 'application/json',
      'X-Api-Token': token,
      'Authorization': 'Bearer $token',
    };

    Object? lastError;
    for (final base in baseUrls) {
      for (final prefix in const ['api', 'API']) {
        final uri = Uri.parse(
          '$base/$prefix/mobile/project/${Uri.encodeComponent(pid)}/office_documents',
        ).replace(queryParameters: query);
        try {
          final response =
              await ApiHttp.get(uri, headers: headers).timeout(requestTimeout);
          if (response.statusCode == 403) {
            lastError = 'You cannot access this project';
            continue;
          }
          if (response.statusCode < 200 || response.statusCode >= 300) {
            lastError = 'HTTP ${response.statusCode}';
            continue;
          }
          final decoded = jsonDecode(response.body);
          if (decoded is! Map || decoded['success'] != true) {
            lastError = (decoded is Map ? decoded['message'] : null) ??
                'Unexpected response';
            continue;
          }
          final result = parseOfficeDocumentsPayload(
            Map<String, dynamic>.from(decoded),
            projectId: pid,
          );
          _cache[pid] = result;
          return result;
        } on SessionInvalidatedException {
          rethrow;
        } catch (e) {
          lastError = e;
        }
      }
    }
    throw Exception(
      'Could not load project documents${lastError == null ? '' : ' ($lastError)'}',
    );
  }
}

OfficeDocumentsResult parseOfficeDocumentsPayload(
  Map<String, dynamic> json, {
  required String projectId,
}) {
  final docs = <WorkflowDocumentUpload>[];
  final rawDocs = json['documents'];
  if (rawDocs is List) {
    for (final raw in rawDocs) {
      if (raw is! Map) continue;
      final doc = _documentFromJson(Map<String, dynamic>.from(raw));
      if (doc != null) docs.add(doc);
    }
  }
  return OfficeDocumentsResult(
    canView: json['can_view'] != false,
    projectId: (json['project_id'] ?? projectId).toString(),
    documents: docs,
  );
}

WorkflowDocumentUpload? _documentFromJson(Map<String, dynamic> map) {
  final url = (map['url'] ?? '').toString().trim();
  if (url.isEmpty) return null;
  final docId = (map['doc_id'] ?? map['id'] ?? '').toString();
  final source = (map['source'] ?? 'office').toString();
  final name = (map['name'] ?? map['filename'] ?? 'Document').toString();
  final uploadedIso = (map['uploaded_at_iso'] ?? '').toString().trim();
  final uploadedRaw = (map['uploaded_at'] ?? '').toString().trim();
  return WorkflowDocumentUpload(
    id: 'office_$docId',
    documentKey: 'office:$docId',
    name: name,
    url: url,
    contentType: map['content_type']?.toString(),
    isLatest: true,
    uploadedAt:
        (map['uploaded_at_display']?.toString().trim().isNotEmpty == true)
            ? map['uploaded_at_display'].toString().trim()
            : (uploadedIso.isNotEmpty
                ? uploadedIso
                : (uploadedRaw.isNotEmpty ? uploadedRaw : null)),
    uploadedBy: map['uploaded_by']?.toString(),
    status: 'uploaded',
    sectionId: 'all_approved_docs',
    sectionLabel:
        source == 'approved_doc' ? 'Approved DOC' : 'Project documents',
    categoryId: 'office_documents',
    categoryLabel: 'Office Documents',
    clientJourneyKey: 'office_documents',
    libraryGroupKey: 'office_documents',
    raw: map,
  );
}
