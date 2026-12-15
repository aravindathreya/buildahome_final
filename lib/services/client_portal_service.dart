import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../user_facing_error.dart';
import 'offline/offline_upload_queue.dart';
import 'offline/offline_upload_steps.dart';
import 'offline/offline_chat_steps.dart' show offlineIsNetworkFailure;

class ClientPortalApiException implements Exception {
  final String message;
  final int statusCode;

  ClientPortalApiException(this.message, {required this.statusCode});

  bool get isUnauthorized => statusCode == 401;
  bool get isNotFound => statusCode == 404;

  @override
  String toString() => message;
}

/// JSON Client Portal API (`/api/client_portal/*`).
///
/// Auth: session cookie (role=Client) **or** `api_token` via query /
/// `X-Api-Token` / `Authorization: Bearer` / JSON body.
/// Aliases under `/API/client_portal/*` are tried as fallbacks.
class ClientPortalService {
  static const String baseUrl = 'https://office.buildahome.in';
  static const String _cookiePrefsKey = 'client_portal_session_cookie';

  static const List<String> sectionKeys = [
    'project',
    'documents',
    'floor_plan_elevation',
    'design_element',
    'site_preparation',
    'demolition',
    'site_inspection',
    'slots',
    'all_documents',
    'payment_proof',
  ];

  static final ClientPortalService _instance = ClientPortalService._();
  factory ClientPortalService() => _instance;
  ClientPortalService._();

  String? _sessionCookie;

  /// Super Admin "For me": attach current `project_id` so APIs return that
  /// client's portal instead of the staff user's (empty) client binding.
  int _clientImpersonationDepth = 0;

  bool get isImpersonatingClient => _clientImpersonationDepth > 0;

  void beginClientImpersonation() => _clientImpersonationDepth++;

  void endClientImpersonation() {
    if (_clientImpersonationDepth > 0) _clientImpersonationDepth--;
  }

  // ── Auth ──────────────────────────────────────────────────────────────────

  Future<String?> _apiToken() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('api_token')?.trim();
    if (token == null || token.isEmpty || token.toLowerCase() == 'null') {
      return null;
    }
    return token;
  }

  /// Project the user currently has open, for writes that must name it.
  Future<Map<String, String>> _selectedProjectFields() async {
    final prefs = await SharedPreferences.getInstance();
    final projectId = (prefs.getString('project_id') ?? '').trim();
    final salesSopId = (prefs.getString('sales_sop_id') ?? '').trim();
    return {
      if (projectId.isNotEmpty) 'project_id': projectId,
      if (salesSopId.isNotEmpty) 'sales_sop_id': salesSopId,
      ...await _impersonationQuery(),
    };
  }

  /// Project scope for staff impersonation of the selected client's portal.
  Future<Map<String, String>> _impersonationQuery() async {
    if (!isImpersonatingClient) return const {};
    final prefs = await SharedPreferences.getInstance();
    final projectId = (prefs.getString('project_id') ?? '').trim();
    final salesSopId = (prefs.getString('sales_sop_id') ?? '').trim();
    return {
      if (projectId.isNotEmpty) 'project_id': projectId,
      if (salesSopId.isNotEmpty) 'sales_sop_id': salesSopId,
      // Hints some backend builds accept for staff "view as client".
      'impersonate': '1',
      'as_client': '1',
    };
  }

  Future<Map<String, String>> _mergeQuery(Map<String, String>? query) async {
    final merged = <String, String>{
      ...await _impersonationQuery(),
      if (query != null) ...query,
    };
    return merged;
  }

  Future<void> _ensureCookieLoaded() async {
    if (_sessionCookie != null) return;
    final prefs = await SharedPreferences.getInstance();
    _sessionCookie = prefs.getString(_cookiePrefsKey);
  }

  Future<void> _persistCookieFrom(http.BaseResponse response) async {
    // Never adopt a client session cookie while Super Admin is impersonating —
    // that can stick the staff token to the wrong session afterward.
    if (isImpersonatingClient) return;
    final raw = response.headers['set-cookie'];
    if (raw == null || raw.isEmpty) return;
    final parts = raw.split(',');
    final kept = <String>[];
    for (final part in parts) {
      final first = part.split(';').first.trim();
      if (first.toLowerCase().startsWith('buildahome_session=')) {
        kept.add(first);
      }
    }
    if (kept.isEmpty) return;
    _sessionCookie = kept.join('; ');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_cookiePrefsKey, _sessionCookie!);
  }

  Future<Map<String, String>> _headers({
    required String apiToken,
    bool jsonBody = false,
    bool multipart = false,
  }) async {
    await _ensureCookieLoaded();
    final prefs = await SharedPreferences.getInstance();
    final projectId = (prefs.getString('project_id') ?? '').trim();
    final salesSopId = (prefs.getString('sales_sop_id') ?? '').trim();
    final headers = <String, String>{
      'Accept': 'application/json',
      'X-Api-Token': apiToken,
      'Authorization': 'Bearer $apiToken',
      'X-Requested-With': 'XMLHttpRequest',
      if (isImpersonatingClient && projectId.isNotEmpty)
        'X-Project-Id': projectId,
      if (isImpersonatingClient && salesSopId.isNotEmpty)
        'X-Sales-Sop-Id': salesSopId,
      if (isImpersonatingClient) 'X-Impersonate-Client': '1',
    };
    if (jsonBody) headers['Content-Type'] = 'application/json';
    // Skip client session cookie while impersonating — staff api_token +
    // project scope must win.
    if (!isImpersonatingClient &&
        _sessionCookie != null &&
        _sessionCookie!.isNotEmpty) {
      headers['Cookie'] = _sessionCookie!;
    }
    return headers;
  }

  List<String> _pathAliases(String path) {
    // Prefer /api/, fall back to /API/
    if (path.startsWith('/api/')) {
      return [path, path.replaceFirst('/api/', '/API/')];
    }
    if (path.startsWith('/API/')) {
      return [path, path.replaceFirst('/API/', '/api/')];
    }
    return [path];
  }

  Uri _uri(String path, {Map<String, String>? query, String? apiToken}) {
    final q = <String, String>{
      if (query != null) ...query,
      if (apiToken != null) 'api_token': apiToken,
    };
    return Uri.parse('$baseUrl$path')
        .replace(queryParameters: q.isEmpty ? null : q);
  }

  Map<String, dynamic> _decodeOrThrow(http.Response response) {
    Map<String, dynamic>? json;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) json = Map<String, dynamic>.from(decoded);
    } catch (_) {}

    if (response.statusCode == 401) {
      throw ClientPortalApiException(
        json?['message']?.toString() ?? 'Unauthorized',
        statusCode: 401,
      );
    }
    if (response.statusCode == 404) {
      final serverMessage = json?['message']?.toString().trim();
      throw ClientPortalApiException(
        (serverMessage != null && serverMessage.isNotEmpty)
            ? serverMessage
            : 'Not found',
        statusCode: 404,
      );
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw ClientPortalApiException(
        json?['message']?.toString() ??
            'Request failed (${response.statusCode})',
        statusCode: response.statusCode,
      );
    }
    if (json == null) {
      throw ClientPortalApiException(
        'Invalid response from server',
        statusCode: response.statusCode,
      );
    }
    if (json['success'] == false) {
      throw ClientPortalApiException(
        json['message']?.toString() ?? 'Request failed',
        statusCode: response.statusCode,
      );
    }
    return json;
  }

  Never _throwLastError(Object? lastError, String fallback) {
    if (lastError is ClientPortalApiException) throw lastError;
    throw Exception(
      userFacingError(lastError, fallback: fallback),
    );
  }

  Future<void> _cacheIdsFromPayload(Map<String, dynamic> payload) async {
    // Impersonation must not rewrite the staff-selected project from a
    // client-portal payload that may be empty or bound to another account.
    if (isImpersonatingClient) return;
    final prefs = await SharedPreferences.getInstance();
    final sopId = payload['sales_sop_id']?.toString();
    final convertedId = payload['converted_project_id']?.toString();
    final projectNumber = (payload['project_code'] ?? payload['project_number'])
        ?.toString()
        .trim();
    if (sopId != null && sopId.isNotEmpty) {
      await prefs.setString('sales_sop_id', sopId);
    }
    if (convertedId != null && convertedId.isNotEmpty) {
      await prefs.setString('project_id', convertedId);
    }
    if (projectNumber != null &&
        projectNumber.isNotEmpty &&
        projectNumber.toLowerCase() != 'null') {
      await prefs.setString('project_number', projectNumber);
      await prefs.setString('project_code', projectNumber);
    }
  }

  Future<Map<String, dynamic>> _get(
    String path, {
    Map<String, String>? query,
  }) async {
    final token = await _apiToken();
    if (token == null) {
      throw ClientPortalApiException(
        'Not authenticated. Please log in again.',
        statusCode: 401,
      );
    }
    final effectiveQuery = await _mergeQuery(query);

    Object? lastError;
    for (final alias in _pathAliases(path)) {
      try {
        final response = await http
            .get(
              _uri(
                alias,
                query: effectiveQuery.isEmpty ? null : effectiveQuery,
                apiToken: token,
              ),
              headers: await _headers(apiToken: token),
            )
            .timeout(const Duration(seconds: 25));
        await _persistCookieFrom(response);
        final json = _decodeOrThrow(response);
        await _cacheIdsFromPayload(json);
        return json;
      } catch (e) {
        lastError = e;
      }
    }
    _throwLastError(lastError, 'Unable to load client portal data');
  }

  Future<Map<String, dynamic>> _delete(
    String path, {
    Map<String, String>? query,
  }) async {
    final token = await _apiToken();
    if (token == null) {
      throw ClientPortalApiException(
        'Not authenticated. Please log in again.',
        statusCode: 401,
      );
    }
    final effectiveQuery = await _mergeQuery(query);

    Object? lastError;
    for (final alias in _pathAliases(path)) {
      try {
        final response = await http
            .delete(
              _uri(
                alias,
                query: effectiveQuery.isEmpty ? null : effectiveQuery,
                apiToken: token,
              ),
              headers: await _headers(apiToken: token),
            )
            .timeout(const Duration(seconds: 25));
        await _persistCookieFrom(response);
        if (response.statusCode == 204) {
          return {'success': true};
        }
        final json = _decodeOrThrow(response);
        await _cacheIdsFromPayload(json);
        return json;
      } catch (e) {
        lastError = e;
      }
    }
    _throwLastError(lastError, 'Could not remove payment proof');
  }

  Future<Map<String, dynamic>> _postJson(
    String path,
    Map<String, dynamic> body,
  ) async {
    final token = await _apiToken();
    if (token == null) {
      throw ClientPortalApiException(
        'Not authenticated. Please log in again.',
        statusCode: 401,
      );
    }
    final impersonation = await _impersonationQuery();
    final payload = <String, dynamic>{
      ...body,
      ...impersonation,
      'api_token': token,
    };

    Object? lastError;
    for (final alias in _pathAliases(path)) {
      try {
        final response = await http
            .post(
              _uri(
                alias,
                query: impersonation.isEmpty ? null : impersonation,
                apiToken: token,
              ),
              headers: await _headers(apiToken: token, jsonBody: true),
              body: jsonEncode(payload),
            )
            .timeout(const Duration(seconds: 30));
        await _persistCookieFrom(response);
        // tutorial_complete may return 204
        if (response.statusCode == 204) {
          return {'success': true};
        }
        final json = _decodeOrThrow(response);
        await _cacheIdsFromPayload(json);
        return json;
      } catch (e) {
        lastError = e;
      }
    }
    _throwLastError(lastError, 'Request failed');
  }

  /// Form body. Document upload and delete on this API read form fields.
  Future<Map<String, dynamic>> _postForm(
    String path,
    Map<String, String> fields,
  ) async {
    final token = await _apiToken();
    if (token == null) {
      throw ClientPortalApiException(
        'Not authenticated. Please log in again.',
        statusCode: 401,
      );
    }
    final impersonation = await _impersonationQuery();
    final payload = <String, String>{
      ...fields,
      ...impersonation,
      'api_token': token,
    };

    Object? lastError;
    for (final alias in _pathAliases(path)) {
      try {
        final response = await http
            .post(
              _uri(
                alias,
                query: impersonation.isEmpty ? null : impersonation,
                apiToken: token,
              ),
              headers: await _headers(apiToken: token),
              body: payload,
            )
            .timeout(const Duration(seconds: 30));
        await _persistCookieFrom(response);
        if (response.statusCode == 204) {
          return {'success': true};
        }
        final json = _decodeOrThrow(response);
        await _cacheIdsFromPayload(json);
        return json;
      } catch (e) {
        lastError = e;
      }
    }
    _throwLastError(lastError, 'Request failed');
  }

  Future<Map<String, dynamic>> _postMultipart(
    String path,
    Map<String, String> fields, {
    required String fileField,
    required File file,
    String? filename,
  }) async {
    final token = await _apiToken();
    if (token == null) {
      throw ClientPortalApiException(
        'Not authenticated. Please log in again.',
        statusCode: 401,
      );
    }
    final impersonation = await _impersonationQuery();
    final bil77ClientId = newOfflineId();
    Future<void> bil77Queue() => _bil77QueuePortalUpload(
          path: path,
          token: token,
          fields: fields,
          impersonation: impersonation,
          files: [file],
          fileField: fileField,
          clientId: bil77ClientId,
          kind: 'portal_document',
          title: 'Document upload',
        );
    if (!await OfflineUploads.instance.isOnline()) {
      await bil77Queue();
    }

    Object? lastError;
    for (final alias in _pathAliases(path)) {
      try {
        final request = http.MultipartRequest(
          'POST',
          _uri(
            alias,
            query: impersonation.isEmpty ? null : impersonation,
            apiToken: token,
          ),
        );
        request.headers.addAll(
          await _headers(apiToken: token, multipart: true),
        );
        request.fields.addAll({
          ...fields,
          ...impersonation,
          'api_token': token,
          'client_upload_id': bil77ClientId,
        });
        request.files.add(
          await http.MultipartFile.fromPath(
            fileField,
            file.path,
            filename: filename ?? file.path.split('/').last,
          ),
        );
        final streamed =
            await request.send().timeout(const Duration(seconds: 60));
        final response = await http.Response.fromStream(streamed);
        await _persistCookieFrom(response);
        final json = _decodeOrThrow(response);
        await _cacheIdsFromPayload(json);
        return json;
      } catch (e) {
        lastError = e;
      }
    }
    if (await _bil77PortalOffline(lastError)) {
      await bil77Queue();
    }
    _throwLastError(lastError, 'Upload failed');
  }

  Future<Map<String, dynamic>> _postMultipartMany(
    String path,
    Map<String, String> fields, {
    required String fileField,
    required List<File> files,
    String emptyFilesMessage =
        'Select at least one payment image or PDF to upload',
    Duration timeout = const Duration(seconds: 90),
  }) async {
    if (files.isEmpty) {
      throw ClientPortalApiException(
        emptyFilesMessage,
        statusCode: 400,
      );
    }

    final token = await _apiToken();
    if (token == null) {
      throw ClientPortalApiException(
        'Not authenticated. Please log in again.',
        statusCode: 401,
      );
    }
    final impersonation = await _impersonationQuery();
    final bil77ClientId = newOfflineId();
    Future<void> bil77Queue() => _bil77QueuePortalUpload(
          path: path,
          token: token,
          fields: fields,
          impersonation: impersonation,
          files: files,
          fileField: fileField,
          clientId: bil77ClientId,
          kind: path.contains('payment-proof')
              ? 'payment_proof'
              : 'portal_document',
          title: path.contains('payment-proof')
              ? 'Payment proof'
              : 'Document upload',
          timeoutSeconds: 600,
        );
    if (!await OfflineUploads.instance.isOnline()) {
      await bil77Queue();
    }

    Object? lastError;
    for (final alias in _pathAliases(path)) {
      try {
        final request = http.MultipartRequest(
          'POST',
          _uri(
            alias,
            query: impersonation.isEmpty ? null : impersonation,
            apiToken: token,
          ),
        );
        request.headers.addAll(
          await _headers(apiToken: token, multipart: true),
        );
        request.fields.addAll({
          ...fields,
          ...impersonation,
          'api_token': token,
          'client_upload_id': bil77ClientId,
        });
        for (final file in files) {
          request.files.add(
            await http.MultipartFile.fromPath(
              fileField,
              file.path,
              filename: file.path.split(Platform.pathSeparator).last,
            ),
          );
        }
        final streamed = await request.send().timeout(timeout);
        final response = await http.Response.fromStream(streamed);
        await _persistCookieFrom(response);
        final json = _decodeOrThrow(response);
        await _cacheIdsFromPayload(json);
        return json;
      } catch (e) {
        lastError = e;
      }
    }
    if (await _bil77PortalOffline(lastError)) {
      await bil77Queue();
    }
    _throwLastError(lastError, 'Upload failed');
  }

  // BIL-77: save a portal upload on the phone when there is no network.
  Future<void> _bil77QueuePortalUpload({
    required String path,
    required String token,
    required Map<String, String> fields,
    required Map<String, String> impersonation,
    required List<File> files,
    required String fileField,
    required String clientId,
    required String kind,
    required String title,
    int timeoutSeconds = 300,
  }) async {
    final request = http.MultipartRequest(
      'POST',
      _uri(path, query: impersonation.isEmpty ? null : impersonation, apiToken: token),
    );
    request.headers.addAll(await _headers(apiToken: token, multipart: true));
    request.fields.addAll({...fields, ...impersonation, 'api_token': token});
    await OfflineUploads.instance.enqueue(
      kind: kind,
      title: title,
      steps: [
        offlineMultipartStep(
          request,
          [
            for (final f in files)
              OfflineFileSource(f.path,
                  field: fileField,
                  filename: f.path.split(Platform.pathSeparator).last),
          ],
          success: '2xx_not_false',
          timeoutSeconds: timeoutSeconds,
        )..clientId = clientId,
      ],
    );
    throw const OfflineUploadQueued('portal');
  }

  Future<bool> _bil77PortalOffline(Object? lastError) async {
    if (lastError is ClientPortalApiException) return false;
    if (lastError != null &&
        (isConnectionError(lastError) || offlineIsNetworkFailure(lastError))) {
      return true;
    }
    return !await OfflineUploads.instance.isOnline();
  }

  // ── Reads ─────────────────────────────────────────────────────────────────

  /// GET /api/client_portal  (optional `?sections=a,b`)
  Future<Map<String, dynamic>> getPortal({List<String>? sections}) {
    return _get(
      '/api/client_portal',
      query: sections == null || sections.isEmpty
          ? null
          : {'sections': sections.join(',')},
    );
  }

  /// GET /api/client_portal/sections
  Future<Map<String, dynamic>> getAllSections() {
    return _get('/api/client_portal/sections');
  }

  /// GET /api/client_portal/sections/<key>
  Future<Map<String, dynamic>> getSection(String key) {
    return _get('/api/client_portal/sections/$key');
  }

  Future<Map<String, dynamic>> getDocuments() => getSection('documents');
  Future<Map<String, dynamic>> getFloorPlanElevation() =>
      getSection('floor_plan_elevation');
  Future<Map<String, dynamic>> getDesignElement() =>
      getSection('design_element');
  Future<Map<String, dynamic>> getSitePreparation() =>
      getSection('site_preparation');
  Future<Map<String, dynamic>> getDemolition() => getSection('demolition');
  Future<Map<String, dynamic>> getSiteInspection() =>
      getSection('site_inspection');
  Future<Map<String, dynamic>> getSlots() => getSection('slots');
  Future<Map<String, dynamic>> getAllDocuments() =>
      getSection('all_documents');
  Future<Map<String, dynamic>> getProject() => getSection('project');
  Future<Map<String, dynamic>> getPaymentProof() =>
      getSection('payment_proof');

  /// POST /api/client_portal/nt-bill/approve
  /// Completes the client task for this NT bill only.
  Future<Map<String, dynamic>> approveNtBill({
    int billingTaskId = 0,
    String? erpTaskId,
  }) {
    return _postJson('/api/client_portal/nt-bill/approve', {
      if (billingTaskId > 0) 'billing_task_id': billingTaskId,
      if (erpTaskId != null && erpTaskId.trim().isNotEmpty)
        'erp_task_id': erpTaskId.trim(),
    });
  }

  Map<String, dynamic> sectionOf(Map<String, dynamic> payload) {
    if (payload['section'] is Map) {
      return Map<String, dynamic>.from(payload['section'] as Map);
    }
    return <String, dynamic>{};
  }

  List<String> availableSectionsOf(Map<String, dynamic> payload) {
    final raw = payload['available_sections'];
    if (raw is! List) return List<String>.from(sectionKeys);
    return raw
        .map((e) => e?.toString().trim() ?? '')
        .where((e) => e.isNotEmpty)
        .toList();
  }

  // ── Mutations ─────────────────────────────────────────────────────────────

  /// POST /api/client_portal/payment-proof/upload
  /// multipart: repeat `payment_screenshot` for each file (fallback: `files`).
  /// Optional `stage_task_id` links the upload to a pending stage-proof task.
  /// The server waits for OpenAI, then returns `files` / `payment_proof_items`.
  Future<Map<String, dynamic>> uploadPaymentProofs(
    List<File> files, {
    int? stageTaskId,
  }) async {
    const openaiWait = Duration(seconds: 120);
    final fields = <String, String>{
      if (stageTaskId != null) 'stage_task_id': '$stageTaskId',
    };
    try {
      return await _postMultipartMany(
        '/api/client_portal/payment-proof/upload',
        fields,
        fileField: 'payment_screenshot',
        files: files,
        timeout: openaiWait,
      );
    } on ClientPortalApiException catch (e) {
      if (e.statusCode != 400) rethrow;
      if (!isStalePaymentProofStageError(e) &&
          !_looksLikeMissingFileField(e.message)) {
        rethrow;
      }
      return _postMultipartMany(
        '/api/client_portal/payment-proof/upload',
        fields,
        fileField: 'files',
        files: files,
        timeout: openaiWait,
      );
    }
  }

  /// POST /api/client_portal/payment-proof/delete (fallback: /remove, then DELETE).
  /// Identifies the file by `index` (serve URL `?index=`), filename, or url.
  Future<Map<String, dynamic>> deletePaymentProof({
    int? index,
    String? filename,
    String? url,
  }) async {
    final body = <String, dynamic>{
      if (index != null) 'index': index,
      if (filename != null && filename.trim().isNotEmpty)
        'filename': filename.trim(),
      if (url != null && url.trim().isNotEmpty) 'url': url.trim(),
    };
    if (body.isEmpty) {
      throw ClientPortalApiException(
        'Could not identify the payment proof to remove',
        statusCode: 400,
      );
    }

    Object? lastError;
    for (final path in const [
      '/api/client_portal/payment-proof/delete',
      '/api/client_portal/payment-proof/remove',
    ]) {
      try {
        return await _postJson(path, body);
      } catch (e) {
        lastError = e;
        if (e is ClientPortalApiException && e.isUnauthorized) rethrow;
        if (!_shouldTryDeleteFallback(e)) rethrow;
      }
    }

    final query = <String, String>{
      if (index != null) 'index': '$index',
      if (filename != null && filename.trim().isNotEmpty)
        'filename': filename.trim(),
    };
    try {
      return await _delete(
        '/api/client_portal/payment-proof',
        query: query.isEmpty ? null : query,
      );
    } catch (e) {
      lastError = e;
      if (e is ClientPortalApiException && e.isUnauthorized) rethrow;
    }
    _throwLastError(lastError, 'Could not remove payment proof');
  }

  static bool _shouldTryDeleteFallback(Object error) {
    if (error is! ClientPortalApiException) return true;
    return error.statusCode == 404 ||
        error.statusCode == 405 ||
        error.statusCode == 400;
  }

  static bool isStalePaymentProofStageError(Object error) {
    final message = error is ClientPortalApiException
        ? error.message
        : error.toString();
    final lower = message.toLowerCase();
    return lower.contains('select the stage this payment') ||
        lower.contains('stage this payment proof is for') ||
        lower.contains('stage_task_id');
  }

  static bool _looksLikeMissingFileField(String message) {
    final lower = message.toLowerCase();
    return lower.contains('payment_screenshot') ||
        lower.contains('no file') ||
        lower.contains('select at least one');
  }

  /// POST /api/client_portal/documents/upload
  /// multipart: `doc_key=aadhar` + field named after doc_key.
  Future<Map<String, dynamic>> uploadDocument({
    required String docKey,
    required File file,
  }) async {
    return _postMultipart(
      '/api/client_portal/documents/upload',
      {'doc_key': docKey},
      fileField: docKey,
      file: file,
    );
  }

  /// POST /api/client_portal/documents/upload
  /// multipart: `doc_key=custom` + `custom_doc_name` + `custom_doc_files`.
  Future<Map<String, dynamic>> uploadCustomDocuments({
    required String customDocName,
    required List<File> files,
  }) async {
    final name = customDocName.trim();
    if (name.isEmpty) {
      throw ClientPortalApiException(
        'Please enter a document name before uploading.',
        statusCode: 400,
      );
    }
    return _postMultipartMany(
      '/api/client_portal/documents/upload',
      {
        'doc_key': 'custom',
        'custom_doc_name': name,
      },
      fileField: 'custom_doc_files',
      files: files,
      emptyFilesMessage: 'Select at least one file to upload',
      timeout: const Duration(minutes: 10),
    );
  }

  /// POST /api/client_portal/documents/delete (fallback: /remove, then DELETE).
  ///
  /// The open project is sent with the file. Without it the server looks up
  /// the signed-in user as a client and answers 404 "No project linked".
  /// The file itself is matched by name, link, or index — the same fields
  /// the documents section returns.
  Future<Map<String, dynamic>> deleteCustomDocument({
    String? id,
    String? filename,
    String? customDocName,
    String? index,
    String? path,
    String? url,
  }) async {
    final scope = await _selectedProjectFields();
    final body = <String, String>{
      'doc_key': 'custom',
      ...scope,
    };
    void put(String key, String? value) {
      final text = value?.trim() ?? '';
      if (text.isEmpty || text.toLowerCase() == 'null') return;
      body[key] = text;
    }

    put('id', id);
    put('document_id', id);
    put('filename', filename);
    put('file_name', filename);
    put('custom_doc_name', customDocName);
    put('index', index);
    put('file_index', index);
    put('path', path);
    put('url', url);
    put('view_url', url);

    final parsed = url == null ? null : Uri.tryParse(url.trim());
    if (!body.containsKey('index')) {
      put('index', parsed?.queryParameters['index']);
      put('file_index', parsed?.queryParameters['index']);
    }
    if (!body.containsKey('path') && parsed != null && parsed.path.isNotEmpty) {
      put('path', parsed.hasScheme ? parsed.path : url);
    }

    if (body.length == 1 + scope.length) {
      throw ClientPortalApiException(
        'Could not identify the document to remove',
        statusCode: 400,
      );
    }

    Object? lastError;
    Future<Map<String, dynamic>?> attempt(
      Future<Map<String, dynamic>> Function() call,
    ) async {
      try {
        return await call();
      } catch (e) {
        lastError = e;
        if (e is ClientPortalApiException && e.isUnauthorized) rethrow;
        if (!_shouldTryDeleteFallback(e)) rethrow;
        return null;
      }
    }

    for (final path in const [
      '/api/client_portal/documents/delete',
      '/api/client_portal/documents/remove',
    ]) {
      final form = await attempt(() => _postForm(path, body));
      if (form != null) return form;
      final json = await attempt(() => _postJson(path, body));
      if (json != null) return json;
    }
    final removed = await attempt(
      () => _delete(
        '/api/client_portal/documents',
        query: body,
      ),
    );
    if (removed != null) return removed;
    final fileId = body['id'];
    if (fileId != null && fileId.isNotEmpty) {
      final byId = await attempt(
        () => _delete(
            '/api/client_portal/documents/${Uri.encodeComponent(fileId)}',
          query: body,
        ),
      );
      if (byId != null) return byId;
    }
    _throwLastError(lastError, 'Could not remove document');
  }

  /// POST /api/client_portal/documents/comment
  Future<Map<String, dynamic>> saveComment(String comment) {
    return _postJson('/api/client_portal/documents/comment', {
      'client_kyc_comment': comment,
    });
  }

  /// POST /api/client_portal/site-preparation
  /// Body: `{ "demolition_required": "yes"|"no", "borewell_required": "yes"|"no" }`
  Future<Map<String, dynamic>> saveSitePreparation({
    required bool demolitionRequired,
    required bool borewellRequired,
  }) {
    return _postJson('/api/client_portal/site-preparation', {
      'demolition_required': demolitionRequired ? 'yes' : 'no',
      'borewell_required': borewellRequired ? 'yes' : 'no',
    });
  }

  /// POST /api/client_portal/site-preparation/defer
  Future<Map<String, dynamic>> deferSitePreparation() {
    return _postJson('/api/client_portal/site-preparation/defer', {});
  }

  /// POST /api/client_portal/demolition
  Future<Map<String, dynamic>> saveDemolition({
    required bool demolitionRequired,
    String? completionDate,
    String? comment,
  }) {
    return _postJson('/api/client_portal/demolition', {
      'demolition_required': demolitionRequired ? 'yes' : 'no',
      if (completionDate != null) 'demolition_completion_date': completionDate,
      if (comment != null) 'demolition_comment': comment,
    });
  }

  /// POST /api/client_portal/site-inspection
  Future<Map<String, dynamic>> submitSiteInspection({
    required String presenceType,
    String? virtualConnectionDetails,
    required String slot1Date,
    required String slot1Period,
    required String slot2Date,
    required String slot2Period,
    required String slot3Date,
    required String slot3Period,
    required bool siteCleanedConfirmed,
    File? siteCleanedProof,
  }) async {
    final fields = <String, dynamic>{
      'presence_type': presenceType,
      if (virtualConnectionDetails != null &&
          virtualConnectionDetails.trim().isNotEmpty)
        'virtual_connection_details': virtualConnectionDetails.trim(),
      'slot1_date': slot1Date,
      'slot1_period': slot1Period,
      'slot2_date': slot2Date,
      'slot2_period': slot2Period,
      'slot3_date': slot3Date,
      'slot3_period': slot3Period,
      'site_cleaned_confirmed': siteCleanedConfirmed,
    };

    if (siteCleanedProof == null) {
      return _postJson('/api/client_portal/site-inspection', fields);
    }

    // Multipart when attaching proof.
    final token = await _apiToken();
    if (token == null) {
      throw ClientPortalApiException(
        'Not authenticated. Please log in again.',
        statusCode: 401,
      );
    }
    final bil77ClientId = newOfflineId();
    final bil77Impersonation = await _impersonationQuery();
    Future<void> bil77Queue() => _bil77QueuePortalUpload(
          path: '/api/client_portal/site-inspection',
          token: token,
          fields: fields.map((k, v) => MapEntry(k, v.toString())),
          impersonation: bil77Impersonation,
          files: [siteCleanedProof],
          fileField: 'site_cleaned_proof',
          clientId: bil77ClientId,
          kind: 'site_inspection',
          title: 'Site inspection booking',
        );
    if (!await OfflineUploads.instance.isOnline()) {
      await bil77Queue();
    }
    Object? lastError;
    for (final alias in _pathAliases('/api/client_portal/site-inspection')) {
      try {
        final request = http.MultipartRequest(
          'POST',
          _uri(alias, apiToken: token),
        );
        request.headers.addAll(
          await _headers(apiToken: token, multipart: true),
        );
        fields.forEach((k, v) {
          request.fields[k] = v.toString();
        });
        request.fields['api_token'] = token;
        request.fields['client_upload_id'] = bil77ClientId;
        request.files.add(
          await http.MultipartFile.fromPath(
            'site_cleaned_proof',
            siteCleanedProof.path,
          ),
        );
        final streamed =
            await request.send().timeout(const Duration(seconds: 60));
        final response = await http.Response.fromStream(streamed);
        await _persistCookieFrom(response);
        final json = _decodeOrThrow(response);
        await _cacheIdsFromPayload(json);
        return json;
      } catch (e) {
        lastError = e;
      }
    }
    if (await _bil77PortalOffline(lastError)) {
      await bil77Queue();
    }
    _throwLastError(lastError, 'Could not submit site inspection');
  }

  /// POST /api/client_portal/slots/select
  Future<Map<String, dynamic>> selectSlots(Map<String, dynamic> body) {
    return _postJson('/api/client_portal/slots/select', body);
  }

  /// POST /api/client_portal/slots/confirm
  Future<Map<String, dynamic>> confirmSlots(Map<String, dynamic> body) {
    return _postJson('/api/client_portal/slots/confirm', body);
  }

  /// POST /api/client_portal/tutorial_complete
  Future<void> completeTutorial() async {
    await _postJson('/api/client_portal/tutorial_complete', {});
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('client_portal_tutorial_done', true);
  }

  Future<String?> currentApiToken() => _apiToken();

  /// Headers so `/serve_sales_sop_payment/...` loads for Client + `api_token`.
  Future<Map<String, String>> authenticatedImageHeaders() async {
    final token = await _apiToken();
    await _ensureCookieLoaded();
    return {
      'Accept': '*/*',
      if (token != null) 'X-Api-Token': token,
      if (token != null) 'Authorization': 'Bearer $token',
      if (_sessionCookie != null && _sessionCookie!.isNotEmpty)
        'Cookie': _sessionCookie!,
    };
  }

  String serveUrl(String path, {String? apiToken}) {
    String resolved;
    if (path.startsWith('http://') || path.startsWith('https://')) {
      resolved = path;
    } else if (path.startsWith('/')) {
      resolved = '$baseUrl$path';
    } else {
      resolved = '$baseUrl/$path';
    }
    final token = apiToken?.trim() ?? '';
    if (token.isEmpty) return resolved;
    final uri = Uri.tryParse(resolved);
    if (uri == null || uri.queryParameters.containsKey('api_token')) {
      return resolved;
    }
    return uri.replace(
      queryParameters: {...uri.queryParameters, 'api_token': token},
    ).toString();
  }

  /// Session cookie for authenticated document URLs (e.g. `/serve_sales_sop_*`).
  Future<String?> sessionCookieHeader() async {
    await _ensureCookieLoaded();
    return _sessionCookie;
  }

  Future<void> clearSession() async {
    _sessionCookie = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_cookiePrefsKey);
  }
}
