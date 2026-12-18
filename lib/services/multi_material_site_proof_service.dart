import 'dart:convert';
import 'dart:io';

import 'package:http/http.dart' as http;
import 'package:http_parser/http_parser.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/approved_po.dart';
import '../models/multi_material_site_proof.dart';
import 'api_base.dart';
import 'api_http.dart';
import 'session_manager.dart';
import 'offline/offline_upload_queue.dart';
import 'offline/offline_upload_steps.dart';
import 'offline/offline_chat_steps.dart' show offlineIsNetworkFailure;
import '../user_facing_error.dart';

class OfflineMaterialEntry {
  const OfflineMaterialEntry({
    required this.materialKey,
    required this.quantityReceivedToday,
    this.comment = '',
  });

  final String materialKey;
  final String quantityReceivedToday;
  final String comment;
}

/// Client for the multi-material site-proof APIs.
class MultiMaterialSiteProofService {
  MultiMaterialSiteProofService._();
  static final MultiMaterialSiteProofService instance =
      MultiMaterialSiteProofService._();
  factory MultiMaterialSiteProofService() => instance;

  /// Same production host as single-material site-proof / workflow APIs.
  static const String baseUrl = kProductionApiBaseUrl;

  Future<MultiMaterialSiteProofSession> fetchSession({
    required String indentId,
    String? itemRunId,
    String? vendorId,
  }) async {
    final auth = await _authParams();
    final query = <String, String>{
      'api_token': auth.token,
      if (auth.userId.isNotEmpty) 'user_id': auth.userId,
      if ((itemRunId ?? '').trim().isNotEmpty)
        'item_run_id': itemRunId!.trim(),
      if ((vendorId ?? '').trim().isNotEmpty) 'vendor_id': vendorId!.trim(),
    };

    final body = await _getJson(
      pathSuffix: 'site_proof/multi_material/${indentId.trim()}',
      query: query,
      auth: auth,
    );

    final payload = body['data'] is Map
        ? Map<String, dynamic>.from(body['data'] as Map)
        : body;
    if (!payload.containsKey('indent_id') && indentId.trim().isNotEmpty) {
      payload['indent_id'] = int.tryParse(indentId.trim()) ?? indentId.trim();
    }
    if (!payload.containsKey('item_run_id') &&
        (itemRunId ?? '').trim().isNotEmpty) {
      payload['item_run_id'] =
          int.tryParse(itemRunId!.trim()) ?? itemRunId.trim();
    }
    await _saveSessionCache(
      indentId: indentId,
      itemRunId: itemRunId,
      payload: payload,
    );
    return MultiMaterialSiteProofSession.fromJson(payload);
  }

  static String _sessionCacheKey(String indentId, String? itemRunId) =>
      'mm_site_proof_session_v1_${indentId.trim()}_${(itemRunId ?? '').trim()}';

  static String _sessionIndentCacheKey(String indentId) =>
      'mm_site_proof_session_v1_${indentId.trim()}';

  Future<void> _saveSessionCache({
    required String indentId,
    String? itemRunId,
    required Map<String, dynamic> payload,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode(payload);
      await prefs.setString(_sessionIndentCacheKey(indentId), encoded);
      if ((itemRunId ?? '').trim().isNotEmpty) {
        await prefs.setString(_sessionCacheKey(indentId, itemRunId), encoded);
      }
    } catch (_) {}
  }

  Future<MultiMaterialSiteProofSession?> loadCachedSession({
    required String indentId,
    String? itemRunId,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      String? raw;
      if ((itemRunId ?? '').trim().isNotEmpty) {
        raw = prefs.getString(_sessionCacheKey(indentId, itemRunId));
      }
      raw ??= prefs.getString(_sessionIndentCacheKey(indentId));
      if (raw == null || raw.trim().isEmpty) return null;
      final decoded = jsonDecode(raw);
      if (decoded is! Map) return null;
      return MultiMaterialSiteProofSession.fromJson(
        Map<String, dynamic>.from(decoded),
      );
    } catch (_) {
      return null;
    }
  }

  static MultiMaterialSiteProofSession? buildOfflineFallbackSession({
    required String indentId,
    required String itemRunId,
    required Map<String, dynamic> task,
    ApprovedPo? approvedPo,
  }) {
    String pick(dynamic value) {
      final s = (value ?? '').toString().trim();
      if (s.isEmpty || s.toLowerCase() == 'null') return '';
      return s;
    }

    final parsedIndentId =
        int.tryParse(indentId.trim()) ?? approvedPo?.indentId ?? 0;
    final runStr = pick(itemRunId).isNotEmpty
        ? pick(itemRunId)
        : (pick(task['workflow_item_run_id']).isNotEmpty
            ? pick(task['workflow_item_run_id'])
            : (pick(task['item_run_id']).isNotEmpty
                ? pick(task['item_run_id'])
                : pick(approvedPo?.siteProofItemRunId)));
    final parsedRunId = int.tryParse(runStr) ?? 0;
    if (parsedRunId <= 0) return null;

    final lines = <MultiMaterialLine>[];
    String mkKey(int idx, String name, String unit) =>
        '$idx|${name.trim().toLowerCase()}|${unit.trim().toLowerCase()}';

    if (approvedPo != null && approvedPo.materials.isNotEmpty) {
      for (var i = 0; i < approvedPo.materials.length; i++) {
        final m = approvedPo.materials[i];
        if (m.material.trim().isEmpty) continue;
        final rem = m.remainingQuantity.trim().isNotEmpty
            ? m.remainingQuantity.trim()
            : m.quantity.trim();
        lines.add(MultiMaterialLine(
          materialKey: mkKey(i, m.material, m.unit),
          material: m.material.trim(),
          unit: m.unit.trim(),
          orderedQuantity: m.quantity.trim(),
          previouslyReceivedQuantity: m.previouslyReceivedQuantity.trim(),
          remainingQuantity: rem,
        ));
      }
    } else if (approvedPo != null && approvedPo.material.trim().isNotEmpty) {
      lines.add(MultiMaterialLine(
        materialKey: mkKey(0, approvedPo.material, approvedPo.unit),
        material: approvedPo.material.trim(),
        unit: approvedPo.unit.trim(),
        orderedQuantity: approvedPo.quantity.trim(),
        previouslyReceivedQuantity: '0',
        remainingQuantity: approvedPo.quantity.trim(),
      ));
    } else {
      Map<String, dynamic> meta = {};
      if (task['spawn_meta'] is Map) {
        meta = Map<String, dynamic>.from(task['spawn_meta'] as Map);
      } else if (task['workflow_item_result'] is Map &&
          (task['workflow_item_result'] as Map)['spawn_meta'] is Map) {
        meta = Map<String, dynamic>.from(
          (task['workflow_item_result'] as Map)['spawn_meta'] as Map,
        );
      }
      var mat = pick(task['material']).isNotEmpty
          ? pick(task['material'])
          : pick(meta['material']);
      var qty = pick(meta['quantity']).isNotEmpty
          ? pick(meta['quantity'])
          : pick(task['quantity']);
      var unit = pick(meta['unit']).isNotEmpty
          ? pick(meta['unit'])
          : pick(task['unit']);
      if (mat.isEmpty && task['workflow_project_indents'] is List) {
        final indents = task['workflow_project_indents'] as List;
        if (indents.isNotEmpty && indents.first is Map) {
          final first = Map<String, dynamic>.from(indents.first as Map);
          mat = pick(first['material']);
          if (qty.isEmpty) qty = pick(first['quantity']);
          if (unit.isEmpty) unit = pick(first['unit']);
        }
      }
      if (mat.isEmpty) {
        final note = [task['note'], task['s_note'], task['description']]
            .whereType<Object>()
            .map((e) => e.toString())
            .join('\n');
        final m = RegExp(r'Material:\s*(.+)', caseSensitive: false)
            .firstMatch(note);
        if (m != null) mat = pick(m.group(1));
      }
      if (mat.isEmpty) {
        mat = 'PO Material';
      }
      lines.add(MultiMaterialLine(
        materialKey: mkKey(0, mat, unit),
        material: mat,
        unit: unit,
        orderedQuantity: qty,
        previouslyReceivedQuantity: '0',
        remainingQuantity: qty,
      ));
    }

    final siteRaw =
        task['site_location'] ?? task['project_site_location'] ?? task['site'];
    MultiMaterialSiteLocation? siteLoc;
    if (siteRaw is Map) {
      siteLoc = MultiMaterialSiteLocation.fromJson(
        Map<String, dynamic>.from(siteRaw),
      );
    } else if (siteRaw is String && siteRaw.trim().isNotEmpty) {
      siteLoc = MultiMaterialSiteLocation.tryParse(siteRaw);
    }

    final projName = (approvedPo?.projectName ?? '').trim().isNotEmpty
        ? approvedPo!.projectName.trim()
        : pick(task['project_name']);
    final projNo = (approvedPo?.projectNumber ?? '').trim().isNotEmpty
        ? approvedPo!.projectNumber.trim()
        : pick(task['project_number']);
    final poNo = (approvedPo != null && approvedPo.poNumber.trim().isNotEmpty)
        ? approvedPo.displayPoNumber()
        : pick(task['po_number']);

    return MultiMaterialSiteProofSession(
      indentId: parsedIndentId,
      itemRunId: parsedRunId,
      projectName: projName,
      projectNumber: projNo,
      poNumber: poNo,
      siteProofFlow: 'multi',
      materialCount: lines.length,
      materials: lines,
      common: MultiMaterialCommonFields.fromJson(const {}),
      siteLocation: siteLoc,
      siteLocationAvailable: siteLoc != null,
      measurementUnitDefault: 'SFT',
      status: 'draft',
    );
  }

  /// Enqueues an entire offline site-proof submission (selected materials,
  /// common details, delivery media, vehicle media, and final submit) as a
  /// single ordered group that completes atomically when network returns.
  Future<String> enqueueFullOfflineSubmit({
    required String itemRunId,
    required String title,
    required List<OfflineMaterialEntry> materials,
    required MultiMaterialCommonFields commonFields,
    required List<File> deliveryFiles,
    List<String> deliveryCapturedAts = const [],
    required List<File> vehicleFiles,
    List<String> vehicleCapturedAts = const [],
    Map<String, String>? nav,
  }) async {
    final trimmedRun = itemRunId.trim();
    final jsonHeaders = <String, String>{
      'Accept': 'application/json',
      'Content-Type': 'application/json',
      'X-Api-Token': kOfflineTokenPlaceholder,
      'Authorization': 'Bearer $kOfflineTokenPlaceholder',
    };
    final multipartHeaders = <String, String>{
      'Accept': 'application/json',
      'X-Api-Token': kOfflineTokenPlaceholder,
      'Authorization': 'Bearer $kOfflineTokenPlaceholder',
    };

    final steps = <OfflineStep>[];

    for (final m in materials) {
      steps.add(OfflineStep(
        encoding: 'json',
        method: 'POST',
        url: '$baseUrl/API/site_proof/multi_material/$trimmedRun/material',
        headers: jsonHeaders,
        jsonBody: <String, dynamic>{
          'api_token': kOfflineTokenPlaceholder,
          'user_id': kOfflineUserPlaceholder,
          'material_key': m.materialKey,
          'quantity_received_today': m.quantityReceivedToday,
          if (m.comment.trim().isNotEmpty) 'comment': m.comment.trim(),
        },
        success: '2xx_not_false',
        timeoutSeconds: 60,
        label: 'Save material ${m.materialKey}',
      ));
    }

    steps.add(OfflineStep(
      encoding: 'json',
      method: 'POST',
      url: '$baseUrl/API/site_proof/multi_material/$trimmedRun/common',
      headers: jsonHeaders,
      jsonBody: <String, dynamic>{
        'api_token': kOfflineTokenPlaceholder,
        'user_id': kOfflineUserPlaceholder,
        ...commonFields.toRequestBody(),
      },
      success: '2xx_not_false',
      timeoutSeconds: 60,
      label: 'Save delivery & vehicle details',
    ));

    if (deliveryFiles.isNotEmpty) {
      steps.add(OfflineStep(
        encoding: 'multipart',
        method: 'POST',
        url: '$baseUrl/API/site_proof/multi_material/$trimmedRun/common/upload',
        headers: multipartHeaders,
        fields: <String, String>{
          'api_token': kOfflineTokenPlaceholder,
          'user_id': kOfflineUserPlaceholder,
          if (deliveryCapturedAts.isNotEmpty)
            'captured_at': deliveryCapturedAts.join(','),
        },
        files: [
          for (final f in deliveryFiles)
            OfflineFilePart(
              field: 'files',
              path: f.path,
              filename: f.path.split(Platform.pathSeparator).last,
            ),
        ],
        success: '2xx_not_false',
        clientIdField: 'client_upload_id',
        clientId: newOfflineId(),
        timeoutSeconds: 300,
        label: 'Upload delivery proof media',
      ));
    }

    if (vehicleFiles.isNotEmpty) {
      steps.add(OfflineStep(
        encoding: 'multipart',
        method: 'POST',
        url:
            '$baseUrl/API/site_proof/multi_material/$trimmedRun/vehicle/upload',
        headers: multipartHeaders,
        fields: <String, String>{
          'api_token': kOfflineTokenPlaceholder,
          'user_id': kOfflineUserPlaceholder,
          if (vehicleCapturedAts.isNotEmpty)
            'captured_at': vehicleCapturedAts.join(','),
        },
        files: [
          for (final f in vehicleFiles)
            OfflineFilePart(
              field: 'files',
              path: f.path,
              filename: f.path.split(Platform.pathSeparator).last,
            ),
        ],
        success: '2xx_not_false',
        clientIdField: 'client_upload_id',
        clientId: newOfflineId(),
        timeoutSeconds: 300,
        label: 'Upload vehicle media',
      ));
    }

    steps.add(OfflineStep(
      encoding: 'json',
      method: 'POST',
      url: '$baseUrl/API/site_proof/multi_material/$trimmedRun/submit',
      headers: jsonHeaders,
      jsonBody: const <String, dynamic>{
        'api_token': kOfflineTokenPlaceholder,
        'user_id': kOfflineUserPlaceholder,
      },
      success: '2xx_not_false',
      timeoutSeconds: 90,
      label: 'Submit site proof',
    ));

    return OfflineUploads.instance.enqueue(
      kind: 'multi_material_site_proof',
      title: title,
      nav: nav,
      steps: steps,
    );
  }

  Future<Map<String, dynamic>> saveMaterial({
    required String itemRunId,
    required String materialKey,
    required String quantityReceivedToday,
    String comment = '',
  }) async {
    return _postJson(
      pathSuffix: 'site_proof/multi_material/${itemRunId.trim()}/material',
      body: {
        'material_key': materialKey,
        'quantity_received_today': quantityReceivedToday,
        if (comment.trim().isNotEmpty) 'comment': comment.trim(),
      },
    );
  }

  Future<Map<String, dynamic>> uploadMaterialFiles({
    required String itemRunId,
    required String materialKey,
    required List<File> files,
    List<String> capturedAts = const [],
  }) async {
    if (files.isEmpty) {
      return const {'success': true, 'message': 'No files to upload'};
    }
    return _postMultipart(
      pathSuffix:
          'site_proof/multi_material/${itemRunId.trim()}/material/upload',
      fields: {
        'material_key': materialKey,
        if (capturedAts.isNotEmpty) 'captured_at': capturedAts.join(','),
      },
      files: files,
    );
  }

  Future<Map<String, dynamic>> saveCommon({
    required String itemRunId,
    required MultiMaterialCommonFields fields,
  }) async {
    return _postJson(
      pathSuffix: 'site_proof/multi_material/${itemRunId.trim()}/common',
      body: fields.toRequestBody(),
    );
  }

  Future<Map<String, dynamic>> uploadCommonFiles({
    required String itemRunId,
    required List<File> files,
    List<String> capturedAts = const [],
  }) async {
    if (files.isEmpty) {
      return const {'success': true, 'message': 'No files to upload'};
    }
    return _postMultipart(
      pathSuffix:
          'site_proof/multi_material/${itemRunId.trim()}/common/upload',
      fields: {
        if (capturedAts.isNotEmpty) 'captured_at': capturedAts.join(','),
      },
      files: files,
    );
  }

  Future<Map<String, dynamic>> uploadVehicleFiles({
    required String itemRunId,
    required List<File> files,
    List<String> capturedAts = const [],
  }) async {
    if (files.isEmpty) {
      return const {'success': true, 'message': 'No files to upload'};
    }
    return _postMultipart(
      pathSuffix:
          'site_proof/multi_material/${itemRunId.trim()}/vehicle/upload',
      fields: {
        if (capturedAts.isNotEmpty) 'captured_at': capturedAts.join(','),
      },
      files: files,
    );
  }

  Future<Map<String, dynamic>> removeMedia({
    required String itemRunId,
    String? mediaId,
    String? url,
    String? slot,
    String? materialKey,
  }) async {
    return _postJson(
      pathSuffix:
          'site_proof/multi_material/${itemRunId.trim()}/media/delete',
      body: {
        if (mediaId != null && mediaId.trim().isNotEmpty)
          'media_id': mediaId.trim(),
        if (url != null && url.trim().isNotEmpty) 'url': url.trim(),
        if (slot != null && slot.trim().isNotEmpty) 'slot': slot.trim(),
        if (materialKey != null && materialKey.trim().isNotEmpty)
          'material_key': materialKey.trim(),
      },
    );
  }

  Future<MultiMaterialSubmitResult> submit({
    required String itemRunId,
  }) async {
    final body = await _postJson(
      pathSuffix: 'site_proof/multi_material/${itemRunId.trim()}/submit',
      body: const {},
    );
    return MultiMaterialSubmitResult.fromJson(body);
  }

  /// Closes a partially-delivered site proof task when the remaining quantity
  /// will not be delivered.
  ///
  /// Tries:
  /// 1. `POST site_proof/multi_material/<itemRunId>/close`
  /// 2. `POST workflow/item-runs/<itemRunId>/complete`
  /// 3. `POST update_task_status` (when [taskId] is provided)
  Future<bool> closeDeliveryTask({
    required String itemRunId,
    String? taskId,
    String? actionId,
    String reason = 'not_received',
  }) async {
    final trimmedRun = itemRunId.trim();
    final trimmedTask = (taskId ?? '').trim();
    final trimmedAction = (actionId ?? '').trim();
    String? lastError;

    if (trimmedRun.isNotEmpty) {
      // 1) Dedicated site-proof close endpoint (marks remaining as not received
      //    and completes the task on the backend).
      try {
        await _postJson(
          pathSuffix: 'site_proof/multi_material/$trimmedRun/close',
          body: {
            'reason': reason,
            'close_remaining': true,
          },
        );
        return true;
      } on MultiMaterialSiteProofException catch (e) {
        lastError = e.message;
        if (e.statusCode != 404 && e.statusCode != 405 && e.statusCode != 501) {
          // Keep trying fallback endpoints only if not a hard auth error.
          if (e.statusCode == 401 || e.statusCode == 403) rethrow;
        }
      }

      // 2) Workflow item-run complete endpoint.
      try {
        await _postJson(
          pathSuffix: 'workflow/item-runs/$trimmedRun/complete',
          body: {
            if (trimmedAction.isNotEmpty) 'action_id': trimmedAction,
            'reason': reason,
            'close_remaining': true,
            'force_complete': true,
          },
        );
        return true;
      } on MultiMaterialSiteProofException catch (e) {
        lastError = e.message;
        if (e.statusCode == 401 || e.statusCode == 403) rethrow;
      }
    }

    // 3) ERP task status fallback (`POST /API/update_task_status`).
    if (trimmedTask.isNotEmpty) {
      final auth = await _authParams();
      final uri = Uri.parse('$baseUrl/API/update_task_status');
      try {
        final res = await ApiHttp.post(
          uri,
          body: {
            'task_id': trimmedTask,
            'status': 'completed',
            'api_token': auth.token,
          },
        ).timeout(const Duration(seconds: 25));
        final decoded = _tryDecodeMap(res.body);
        if (res.statusCode >= 200 &&
            res.statusCode < 300 &&
            decoded != null &&
            _truthy(decoded['success']) == true) {
          return true;
        }
        lastError = _messageFromBody(decoded) ??
            'Could not close task (${res.statusCode})';
      } on SessionInvalidatedException {
        rethrow;
      } catch (e) {
        lastError = userFacingError(e);
      }
    }

    throw MultiMaterialSiteProofException(
      lastError ?? 'Could not close this delivery task on the server.',
    );
  }

  Future<Map<String, dynamic>> _getJson({
    required String pathSuffix,
    required Map<String, String> query,
    required _AuthParams auth,
  }) async {
    final headers = <String, String>{
      'Accept': 'application/json',
      'X-Api-Token': auth.token,
      'Authorization': 'Bearer ${auth.token}',
    };

    int? lastStatus;
    String? lastMessage;

    for (final prefix in const ['API', 'api']) {
      final uri = Uri.parse('$baseUrl/$prefix/$pathSuffix')
          .replace(queryParameters: query);
      try {
        final res = await ApiHttp.get(uri, headers: headers)
            .timeout(const Duration(seconds: 30));
        lastStatus = res.statusCode;
        final decoded = _tryDecodeMap(res.body);

        if (res.statusCode == 401 || res.statusCode == 403) {
          lastMessage = _messageFromBody(decoded) ??
              (res.statusCode == 401
                  ? 'Invalid api token'
                  : 'You do not have permission');
          continue;
        }

        if (res.statusCode == 404) {
          throw MultiMaterialSiteProofException(
            _messageFromBody(decoded) ??
                'Multi-material site proof not found',
            statusCode: 404,
          );
        }

        if (res.statusCode < 200 ||
            res.statusCode >= 300 ||
            decoded == null) {
          lastMessage = _messageFromBody(decoded) ??
              'Could not load multi-material site proof (${res.statusCode})';
          continue;
        }

        if (_truthy(decoded['success']) == false) {
          lastMessage = _messageFromBody(decoded) ??
              'Could not load multi-material site proof';
          continue;
        }

        return decoded;
      } on SessionInvalidatedException {
        rethrow;
      } on MultiMaterialSiteProofException {
        rethrow;
      } catch (e) {
        lastMessage = userFacingError(e);
      }
    }

    throw MultiMaterialSiteProofException(
      lastMessage ?? 'Could not load multi-material site proof',
      statusCode: lastStatus,
    );
  }

  Future<Map<String, dynamic>> _postJson({
    required String pathSuffix,
    required Map<String, dynamic> body,
  }) async {
    final auth = await _authParams();
    final headers = <String, String>{
      'Accept': 'application/json',
      'Content-Type': 'application/json',
      'X-Api-Token': auth.token,
      'Authorization': 'Bearer ${auth.token}',
    };
    final payload = <String, dynamic>{
      'api_token': auth.token,
      if (auth.userId.isNotEmpty) 'user_id': auth.userId,
      ...body,
    };

    int? lastStatus;
    String? lastMessage;

    for (final prefix in const ['API', 'api']) {
      final uri = Uri.parse('$baseUrl/$prefix/$pathSuffix');
      try {
        final res = await ApiHttp.post(
          uri,
          headers: headers,
          body: jsonEncode(payload),
        ).timeout(const Duration(seconds: 45));
        lastStatus = res.statusCode;
        final decoded = _tryDecodeMap(res.body);

        if (res.statusCode == 401 || res.statusCode == 403) {
          lastMessage = _messageFromBody(decoded) ??
              (res.statusCode == 401
                  ? 'Invalid api token'
                  : 'You do not have permission');
          continue;
        }

        if (res.statusCode < 200 ||
            res.statusCode >= 300 ||
            decoded == null) {
          lastMessage = _messageFromBody(decoded) ??
              'Request failed (${res.statusCode})';
          continue;
        }

        if (_truthy(decoded['success']) == false) {
          lastMessage = _messageFromBody(decoded) ?? 'Request failed';
          continue;
        }

        return decoded;
      } on SessionInvalidatedException {
        rethrow;
      } on MultiMaterialSiteProofException {
        rethrow;
      } catch (e) {
        lastMessage = userFacingError(e);
      }
    }

    throw MultiMaterialSiteProofException(
      lastMessage ?? 'Request failed',
      statusCode: lastStatus,
    );
  }

  Future<Map<String, dynamic>> _postMultipart({
    required String pathSuffix,
    required Map<String, String> fields,
    required List<File> files,
  }) async {
    final auth = await _authParams();
    int? lastStatus;
    String? lastMessage;
    // BIL-77: one client id per upload action, sent online and on retry.
    final bil77ClientId = newOfflineId();
    var bil77NetFail = false;
    Future<void> bil77Queue() async {
      final request = http.MultipartRequest(
          'POST', Uri.parse('$baseUrl/API/$pathSuffix'));
      request.headers['Accept'] = 'application/json';
      request.headers['X-Api-Token'] = auth.token;
      request.headers['Authorization'] = 'Bearer ' + auth.token;
      request.fields['api_token'] = auth.token;
      if (auth.userId.isNotEmpty) {
        request.fields['user_id'] = auth.userId;
      }
      request.fields.addAll(fields);
      final nav = <String, String>{};
      void putNav(String key, String? val) {
        final s = (val ?? '').trim();
        if (s.isNotEmpty && s.toLowerCase() != 'null' && !nav.containsKey(key)) {
          nav[key] = s;
        }
      }
      putNav('task_id', fields['task_id']);
      putNav('item_run_id',
          fields['item_run_id'] ?? fields['workflow_item_run_id']);
      final runMatch = RegExp(r'item-runs/(\d+)').firstMatch(pathSuffix);
      if (runMatch != null) putNav('item_run_id', runMatch.group(1));
      putNav('project_id', fields['project_id']);

      await OfflineUploads.instance.enqueue(
        kind: 'multi_material_site_proof',
        title: 'Site proof upload',
        nav: nav,
        steps: [
          offlineMultipartStep(
            request,
            [
              for (final f in files)
                OfflineFileSource(f.path,
                    field: 'files',
                    filename: f.path.split(Platform.pathSeparator).last),
            ],
            success: '2xx_not_false',
            userId: auth.userId,
            timeoutSeconds: 300,
          )..clientId = bil77ClientId,
        ],
      );
      throw const OfflineUploadQueued('multi_material');
    }

    if (!await OfflineUploads.instance.isOnline()) {
      await bil77Queue();
    }
    for (final prefix in const ['API', 'api']) {
      final uri = Uri.parse('$baseUrl/$prefix/$pathSuffix');
      try {
        final request = http.MultipartRequest('POST', uri);
        request.fields['client_upload_id'] = bil77ClientId;
        request.headers['Accept'] = 'application/json';
        request.headers['X-Api-Token'] = auth.token;
        request.headers['Authorization'] = 'Bearer ${auth.token}';
        request.fields['api_token'] = auth.token;
        if (auth.userId.isNotEmpty) {
          request.fields['user_id'] = auth.userId;
        }
        request.fields.addAll(fields);

          for (final file in files) {
            if (!await file.exists()) {
              throw MultiMaterialSiteProofException(
                'Selected file is missing on device: ${file.path}',
              );
            }
            final name = file.path.split(Platform.pathSeparator).last;
            // Match single-material workflow uploads (field name `files`).
            // `files[]` is not seen by Flask as `files`, which caused
            // "at least one file is required".
            request.files.add(
              await http.MultipartFile.fromPath(
                'files',
                file.path,
                filename: name,
                contentType: _guessMediaType(name),
              ),
            );
          }

          if (request.files.isEmpty) {
            throw const MultiMaterialSiteProofException(
              'At least one file is required.',
            );
          }

          print(
            '[MultiMaterialSiteProof] upload '
            'path=$pathSuffix files=${request.files.length} '
            'fields=${request.fields.keys.toList()}',
          );

        final streamed =
            await ApiHttp.send(request).timeout(const Duration(seconds: 90));
        final res = await http.Response.fromStream(streamed);
        lastStatus = res.statusCode;
        final decoded = _tryDecodeMap(res.body);

        if (res.statusCode == 401 || res.statusCode == 403) {
          lastMessage = _messageFromBody(decoded) ??
              (res.statusCode == 401
                  ? 'Invalid api token'
                  : 'You do not have permission');
          continue;
        }

        if (res.statusCode < 200 ||
            res.statusCode >= 300 ||
            decoded == null) {
          lastMessage = _messageFromBody(decoded) ??
              'Upload failed (${res.statusCode})';
          continue;
        }

        if (_truthy(decoded['success']) == false) {
          lastMessage = _messageFromBody(decoded) ?? 'Upload failed';
          continue;
        }

        return decoded;
      } on SessionInvalidatedException {
        rethrow;
      } on MultiMaterialSiteProofException {
        rethrow;
      } catch (e) {
        if (isConnectionError(e) || offlineIsNetworkFailure(e)) {
          bil77NetFail = true;
        }
        lastMessage = userFacingError(e);
      }
    }

    if (bil77NetFail && lastStatus == null) {
      await bil77Queue();
    }
    throw MultiMaterialSiteProofException(
      lastMessage ?? 'Upload failed',
      statusCode: lastStatus,
    );
  }

  Future<_AuthParams> _authParams() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('api_token')?.trim() ?? '';
    if (token.isEmpty) {
      throw const MultiMaterialSiteProofException(
        'Not signed in',
        statusCode: 401,
      );
    }
    final userId =
        (prefs.getString('userId') ?? prefs.getString('user_id'))?.trim() ??
            '';
    return _AuthParams(token: token, userId: userId);
  }

  Map<String, dynamic>? _tryDecodeMap(String body) {
    try {
      final raw = jsonDecode(body);
      if (raw is Map) return Map<String, dynamic>.from(raw);
    } catch (_) {}
    return null;
  }

  String? _messageFromBody(Map<String, dynamic>? body) {
    if (body == null) return null;
    for (final key in const ['message', 'error', 'detail']) {
      final msg = body[key]?.toString().trim() ?? '';
      if (msg.isNotEmpty && msg.toLowerCase() != 'null') return msg;
    }
    final errors = body['errors'];
    if (errors is Map && errors.isNotEmpty) {
      final first = errors.values.first;
      if (first is List && first.isNotEmpty) {
        return first.first.toString();
      }
      return first.toString();
    }
    return null;
  }

  MediaType? _guessMediaType(String name) {
    final ext = name.contains('.')
        ? name.split('.').last.toLowerCase()
        : '';
    switch (ext) {
      case 'jpg':
      case 'jpeg':
        return MediaType('image', 'jpeg');
      case 'png':
        return MediaType('image', 'png');
      case 'webp':
        return MediaType('image', 'webp');
      case 'mp4':
        return MediaType('video', 'mp4');
      case 'mov':
        return MediaType('video', 'quicktime');
      case 'webm':
        return MediaType('video', 'webm');
      case 'm4v':
        return MediaType('video', 'x-m4v');
      default:
        return null;
    }
  }
}

class _AuthParams {
  final String token;
  final String userId;

  const _AuthParams({required this.token, required this.userId});
}

bool _truthy(dynamic value) {
  if (value is bool) return value;
  if (value is num) return value != 0;
  final text = value?.toString().trim().toLowerCase() ?? '';
  return text == '1' || text == 'true' || text == 'yes';
}
