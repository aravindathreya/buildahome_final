import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import '../services/api_http.dart';
import '../services/session_manager.dart';
import 'chat_v1_utils.dart';

/// REST client for `/api/v1/chat` (ERP session cookie + mobile api_token).
class ChatV1Api {
  ChatV1Api._();

  /// Allows offline transports to override requests in integration tests.
  ChatV1Api.forTesting();
  static final ChatV1Api instance = ChatV1Api._();

  static const String baseUrl = 'https://office.buildahome.in';
  static const String chatPrefix = '/api/v1/chat';
  static const String _cookiePrefsKey = 'erp_session_cookie';

  String? _sessionCookie;

  Future<String?> getApiToken() async {
    final prefs = await SharedPreferences.getInstance();
    final token = prefs.getString('api_token')?.trim();
    if (token == null || token.isEmpty || token.toLowerCase() == 'null') {
      return null;
    }
    return token;
  }

  Future<String?> getUserId() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('userId') ?? prefs.getString('user_id');
  }

  Future<String?> getUserName() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('username');
  }

  Future<void> ensureCookieLoaded() async {
    if (_sessionCookie != null) return;
    final prefs = await SharedPreferences.getInstance();
    _sessionCookie = prefs.getString(_cookiePrefsKey) ??
        prefs.getString('client_portal_session_cookie');
  }

  /// Cookie header value for Socket.IO / authenticated requests.
  Future<String?> sessionCookie() async {
    await ensureCookieLoaded();
    return _sessionCookie;
  }

  Future<void> persistCookieFrom(http.BaseResponse response) async {
    final raw = response.headers['set-cookie'];
    if (raw == null || raw.isEmpty) return;
    final parts = raw.split(',');
    final kept = <String>[];
    for (final part in parts) {
      final first = part.split(';').first.trim();
      final lower = first.toLowerCase();
      if (lower.startsWith('buildahome_session=') ||
          lower.startsWith('session=') ||
          lower.startsWith('flask=')) {
        kept.add(first);
      }
    }
    if (kept.isEmpty) return;
    _sessionCookie = kept.join('; ');
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_cookiePrefsKey, _sessionCookie!);
  }

  /// Call after OTP verify (or any login) so chat can send the ERP cookie.
  Future<void> captureLoginCookies(http.BaseResponse response) =>
      persistCookieFrom(response);

  /// Drop in-memory + persisted ERP cookies on logout.
  Future<void> clearSession() async {
    _sessionCookie = null;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.remove(_cookiePrefsKey);
    } catch (_) {}
  }

  Future<Map<String, String>> _headers({bool jsonBody = false}) async {
    await ensureCookieLoaded();
    final token = await getApiToken();
    final headers = <String, String>{
      'Accept': 'application/json',
      'X-Requested-With': 'XMLHttpRequest',
    };
    if (jsonBody) headers['Content-Type'] = 'application/json';
    if (token != null) {
      headers['X-Api-Token'] = token;
      headers['Authorization'] = 'Bearer $token';
    }
    if (_sessionCookie != null && _sessionCookie!.isNotEmpty) {
      headers['Cookie'] = _sessionCookie!;
    }
    return headers;
  }

  Future<Uri> _uri(String path, {Map<String, String>? query}) async {
    final token = await getApiToken();
    final q = <String, String>{
      if (query != null) ...query,
      if (token != null) 'api_token': token,
    };
    return Uri.parse('$baseUrl$path')
        .replace(queryParameters: q.isEmpty ? null : q);
  }

  Future<dynamic> _decode(http.Response response) async {
    await persistCookieFrom(response);
    if (response.body.trim().isEmpty) {
      if (response.statusCode >= 200 && response.statusCode < 300) {
        return null;
      }
      throw ChatV1ApiException(
        'Invalid response (${response.statusCode})',
        statusCode: response.statusCode,
      );
    }
    Map<String, dynamic>? json;
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map) {
        json = Map<String, dynamic>.from(decoded);
      } else {
        return decoded;
      }
    } catch (_) {
      throw ChatV1ApiException(
        'Invalid response (${response.statusCode})',
        statusCode: response.statusCode,
      );
    }

    if (json['success'] == false) {
      throw ChatV1ApiException(
        json['message']?.toString() ?? 'Request failed',
        statusCode: response.statusCode,
      );
    }

    if (response.statusCode >= 400) {
      throw ChatV1ApiException(
        json['message']?.toString() ?? 'HTTP ${response.statusCode}',
        statusCode: response.statusCode,
      );
    }

    return json.containsKey('data') ? json['data'] : json;
  }

  Future<dynamic> get(
    String path, {
    Map<String, String>? query,
  }) async {
    try {
      final uri = await _uri(path, query: query);
      print('[ChatV1Api] GET ${uri.path}');
      final response = await ApiHttp.get(
        uri,
        headers: await _headers(),
      ).timeout(const Duration(seconds: 25));
      final q = Map<String, String>.from(uri.queryParameters)
        ..remove('api_token');
      final qLabel = q.isEmpty
          ? ''
          : '?${q.entries.map((e) => '${e.key}=${e.value}').join('&')}';
      print('[ChatV1Api] GET ${response.statusCode} $path$qLabel');
      return _decode(response);
    } on SessionInvalidatedException {
      rethrow;
    }
  }

  Future<dynamic> post(
    String path, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    try {
      final uri = await _uri(path, query: query);
      print('[ChatV1Api] POST ${uri.path}');
      final response = await ApiHttp.post(
        uri,
        headers: await _headers(jsonBody: true),
        body: body == null ? null : jsonEncode(body),
      ).timeout(const Duration(seconds: 25));
      print('[ChatV1Api] POST ${response.statusCode} $path');
      return _decode(response);
    } on SessionInvalidatedException {
      rethrow;
    }
  }

  Future<dynamic> patch(
    String path, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    try {
      final uri = await _uri(path, query: query);
      print('[ChatV1Api] PATCH $uri');
      final response = await ApiHttp.patch(
        uri,
        headers: await _headers(jsonBody: true),
        body: body == null ? null : jsonEncode(body),
      ).timeout(const Duration(seconds: 25));
      print('[ChatV1Api] PATCH ${response.statusCode} $path');
      return _decode(response);
    } on SessionInvalidatedException {
      rethrow;
    }
  }

  Future<dynamic> delete(
    String path, {
    Map<String, dynamic>? body,
    Map<String, String>? query,
  }) async {
    try {
      final uri = await _uri(path, query: query);
      print('[ChatV1Api] DELETE $uri');
      final response = await ApiHttp.delete(
        uri,
        headers: await _headers(jsonBody: true),
        body: body == null ? null : jsonEncode(body),
      ).timeout(const Duration(seconds: 25));
      print('[ChatV1Api] DELETE ${response.statusCode} $path');
      return _decode(response);
    } on SessionInvalidatedException {
      rethrow;
    }
  }

  // ── Conversations ────────────────────────────────────────────────────────

  /// Project chats for one sales SOP — the same `/api/v1/chat/conversations`
  /// list the web sidebar uses.
  ///
  /// Channels are `conversation_type=channel` rooms created on the web
  /// (General, Internal, Architectural, …). The mixed list is sorted by
  /// recent activity and paged, so a quiet channel disappears from mobile
  /// when it is not on page 1. This loads every page, then merges the
  /// channel-only query the web uses so those rooms always come through.
  Future<List<Map<String, dynamic>>> listConversations({
    required String contextType,
    required String contextId,
    int pageSize = 100,
  }) async {
    final scoped = <String, String>{
      'context_type': contextType,
      'context_id': contextId,
    };
    try {
      final results = await Future.wait([
        _listConversationPages(scoped, pageSize: pageSize),
        _listConversationPages(
          {...scoped, 'conversation_type': 'channel', 'skip_hydrate': '1'},
          pageSize: pageSize,
        ).catchError((Object e) {
          print('[ChatV1Api] Channel list warning (using mixed list): $e');
          return const <Map<String, dynamic>>[];
        }),
      ]);
      final mixed = results[0];
      final channels = results[1];
      return _mergeConversationRows([...channels, ...mixed]);
    } on ChatV1ApiException catch (e) {
      // Older servers block Client on context-scoped list even when they are
      // channel members. Fall back to membership list, then filter to this SOP.
      final accessDenied = (e.statusCode == 403) ||
          e.message.toLowerCase().contains('do not have access');
      if (!accessDenied || contextType != 'sales_sop') rethrow;
      print(
        '[ChatV1Api] Context list blocked ($e) — falling back to member conversations',
      );
      return listMemberConversationsForSalesSop(contextId, pageSize: pageSize);
    }
  }

  /// Conversations the auth user belongs to, filtered to one sales_sop.
  Future<List<Map<String, dynamic>>> listMemberConversationsForSalesSop(
    String salesSopId, {
    int pageSize = 100,
  }) async {
    List<Map<String, dynamic>> rows;
    try {
      final channels = await _listConversationPages(
        const {'conversation_type': 'channel'},
        pageSize: pageSize,
      );
      final groups = await _listConversationPages(
        const {'conversation_type': 'group'},
        pageSize: pageSize,
      );
      rows = _mergeConversationRows([...channels, ...groups]);
      // A server that ignores conversation_type answers with an empty list.
      // Page the full membership list so this project's channels still arrive.
      if (channels.isEmpty) {
        rows = _mergeConversationRows([
          ...rows,
          ...await _listConversationPages(const {}, pageSize: pageSize),
        ]);
      }
    } catch (e) {
      print(
        '[ChatV1Api] Typed member list failed ($e) — paging all conversations',
      );
      rows = await _listConversationPages(const {}, pageSize: pageSize);
    }
    final sid = salesSopId.trim();
    return rows.where((row) {
      final contextType = (row['context_type'] ?? '').toString();
      final contextId = (row['context_id'] ?? '').toString();
      final type = (row['conversation_type'] ?? '').toString().toLowerCase();
      if (contextType != 'sales_sop' || contextId != sid) return false;
      return type == 'channel' || type == 'group';
    }).toList();
  }

  static const int _maxConversationPages = 40;

  /// Walks `page` / `next_cursor` until the server has no further rows.
  /// Stops if a later page repeats ids (server ignored the page parameter).
  Future<List<Map<String, dynamic>>> _listConversationPages(
    Map<String, String> query, {
    int pageSize = 100,
    int? maxPages,
  }) async {
    final merged = <Map<String, dynamic>>[];
    final seen = <String>{};
    String? cursor;
    final pageLimit = maxPages ?? _maxConversationPages;
    for (var page = 1; page <= pageLimit; page++) {
      final data = await get(
        '$chatPrefix/conversations',
        query: {
          ...query,
          'page_size': '$pageSize',
          if (cursor == null) 'page': '$page',
          if (cursor != null) 'cursor': cursor,
        },
      );
      final rows = _asMapList(
        data,
        keys: const ['conversations', 'items', 'results'],
      );
      var added = 0;
      for (final row in rows) {
        final id = (row['id'] ?? row['conversation_id'] ?? '').toString();
        if (id.isNotEmpty && !seen.add(id)) continue;
        merged.add(row);
        added++;
      }
      if (rows.isEmpty || added == 0) break;
      final next = _nextCursor(data);
      final more = _hasAnotherPage(data, page, rows.length, pageSize) ||
          (next != null && next.isNotEmpty && next != cursor);
      if (!more) break;
      if (next != null && next.isNotEmpty && next != cursor) {
        cursor = next;
      } else if (rows.length < pageSize) {
        break;
      }
    }
    return merged;
  }

  List<Map<String, dynamic>> _mergeConversationRows(
    Iterable<Map<String, dynamic>> rows,
  ) {
    final byId = <String, Map<String, dynamic>>{};
    final noId = <Map<String, dynamic>>[];
    for (final row in rows) {
      final id = (row['id'] ?? row['conversation_id'] ?? '').toString();
      if (id.isEmpty) {
        noId.add(row);
      } else {
        byId.putIfAbsent(id, () => row);
      }
    }
    return [...byId.values, ...noId];
  }

  String? _nextCursor(dynamic data) {
    if (data is! Map) return null;
    final sources = <Map>[
      data,
      if (data['meta'] is Map) data['meta'] as Map,
      if (data['pagination'] is Map) data['pagination'] as Map,
    ];
    for (final src in sources) {
      for (final key in const ['next_cursor', 'nextCursor']) {
        final v = src[key]?.toString().trim();
        if (v != null && v.isNotEmpty && v.toLowerCase() != 'null') return v;
      }
    }
    return null;
  }

  bool _hasAnotherPage(
    dynamic data,
    int page,
    int rowCount,
    int pageSize,
  ) {
    if (data is Map) {
      final sources = <Map>[
        data,
        if (data['meta'] is Map) data['meta'] as Map,
        if (data['pagination'] is Map) data['pagination'] as Map,
      ];
      for (final src in sources) {
        final hasNext = src['has_next'] ?? src['has_more'] ?? src['hasNext'];
        if (hasNext is bool) return hasNext;
        if (hasNext is num) return hasNext != 0;
        final pages = src['pages'] ?? src['total_pages'] ?? src['page_count'];
        if (pages is num && pages > 0) return page < pages;
      }
    }
    return rowCount >= pageSize;
  }

  /// Unread chat totals keyed by sales SOP id and project id.
  /// One pass over the member conversation list, for the staff project picker.
  Future<Map<String, int>> unreadCountsByProjectKey() async {
    final hints = await unreadHintsByProjectKey();
    return {
      for (final entry in hints.entries) entry.key: entry.value.unread,
    };
  }

  /// Unread totals plus the conversation to open, keyed by every project id
  /// and sales SOP id the conversation row carries.
  ///
  /// Prefers `GET /conversations?has_unread=1` when the server supports it,
  /// then falls back to a short scan of the member list. The existing
  /// conversation payload already includes `unread_count`, `context_id`,
  /// `sales_sop_id`, and `project_id` — no extra office endpoint is required.
  Future<Map<String, ChatProjectUnread>> unreadHintsByProjectKey() async {
    final rows = <Map<String, dynamic>>[];
    try {
      rows.addAll(await _listConversationPages(
        const {'has_unread': '1'},
        pageSize: 100,
        maxPages: 5,
      ));
    } catch (e) {
      print(
        '[ChatV1Api] unread filter unavailable ($e) — scanning recent chats',
      );
    }
    try {
      rows.addAll(await _listConversationPages(
        const {},
        pageSize: 100,
        maxPages: 5,
      ));
    } catch (e) {
      if (rows.isEmpty) rethrow;
      print('[ChatV1Api] recent chat scan failed ($e)');
    }
    return ChatProjectUnread.fromConversationRows(rows);
  }

  int _rowUnread(Map<String, dynamic> row) => ChatProjectUnread.rowUnread(row);

  Future<List<Map<String, dynamic>>> listDirectConversations({
    int pageSize = 100,
  }) async {
    final data = await get(
      '$chatPrefix/conversations',
      query: {
        'conversation_type': 'direct',
        'page_size': '$pageSize',
      },
    );
    return _asMapList(data, keys: const ['conversations', 'items', 'results']);
  }

  Future<List<Map<String, dynamic>>> listTaskConversations(
    String salesSopId,
  ) async {
    final data =
        await get('$chatPrefix/sales-sop/$salesSopId/task-conversations');
    return _asMapList(data, keys: const [
      'conversations',
      'task_conversations',
      'items',
      'results',
    ]);
  }

  Future<List<Map<String, dynamic>>> listWorkflowConversations(
    String salesSopId, {
    List<String>? workflowRunIds,
  }) async {
    final query = <String, String>{};
    if (workflowRunIds != null && workflowRunIds.isNotEmpty) {
      query['workflow_run_ids'] = workflowRunIds.join(',');
    }
    final data = await get(
      '$chatPrefix/sales-sop/$salesSopId/workflow-conversations',
      query: query.isEmpty ? null : query,
    );
    return _asMapList(data, keys: const [
      'conversations',
      'workflow_conversations',
      'items',
      'results',
    ]);
  }

  Future<Map<String, dynamic>> getConversation(String conversationId) async {
    final data = await get('$chatPrefix/conversations/$conversationId');
    if (data is Map) return Map<String, dynamic>.from(data);
    throw ChatV1ApiException('Unexpected conversation response');
  }

  /// Deprecated for bulk conversation loads — use [listMessages] with
  /// `includeExtras: true`. Kept for single-message refresh after upload.
  @Deprecated('Prefer listMessages(includeExtras: true) for conversation loads')
  Future<List<Map<String, dynamic>>> getMessageAttachments(
    String messageId,
  ) async {
    final data = await get('$chatPrefix/messages/$messageId/attachments');
    return _asMapList(data, keys: const ['attachments', 'items', 'results']);
  }

  Future<Map<String, dynamic>?> getErpTaskDiscussionDetails({
    required String salesSopId,
    required String erpTaskId,
  }) async {
    final token = await getApiToken();
    final uri = Uri.parse('$baseUrl/API/erp_task_discussion_details').replace(
      queryParameters: {
        'sales_sop_id': salesSopId,
        'erp_task_id': erpTaskId,
        if (token != null) 'api_token': token,
      },
    );
    print('[ChatV1Api] GET $uri');
    final response = await ApiHttp.get(
      uri,
      headers: await _headers(),
    ).timeout(const Duration(seconds: 25));
    await persistCookieFrom(response);
    final decoded = jsonDecode(response.body);
    if (decoded is! Map) return null;
    final map = Map<String, dynamic>.from(decoded);
    if (map['success'] == false) {
      throw ChatV1ApiException(
        map['message']?.toString() ?? 'Failed to load task details',
      );
    }
    final task = map['task'];
    if (task is Map) return Map<String, dynamic>.from(task);
    return null;
  }

  Future<List<Map<String, dynamic>>> listMembers(String salesSopId) async {
    final data = await get('$chatPrefix/sales-sop/$salesSopId/members');
    return _asMapList(data,
        keys: const ['members', 'users', 'items', 'results']);
  }

  Future<Map<String, dynamic>> createConversation({
    required String conversationType,
    required String title,
    required String contextType,
    required dynamic contextId,
    required List<int> participantUserIds,
  }) async {
    final data = await post('$chatPrefix/conversations', body: {
      'conversation_type': conversationType,
      'title': title,
      'context_type': contextType,
      'context_id': contextId,
      'participant_user_ids': participantUserIds,
    });
    if (data is Map) return Map<String, dynamic>.from(data);
    throw ChatV1ApiException('Unexpected create conversation response');
  }

  Future<List<Map<String, dynamic>>> listMentionParticipants(
    String conversationId,
  ) async {
    final result = <Map<String, dynamic>>[];
    for (var page = 1;; page++) {
      final data = await get(
        '$chatPrefix/conversations/$conversationId/participants',
        query: {'page_size': '100', 'page': '$page'},
      );
      final rows = _asMapList(data, keys: const ['participants']);
      result.addAll(rows);
      if (rows.length < 100) return result;
    }
  }

  // ── Messages ─────────────────────────────────────────────────────────────

  Future<List<Map<String, dynamic>>> listMessages(
    String conversationId, {
    int pageSize = 50,
    String? beforeId,
    String? afterId,
    bool includeExtras = true,
  }) async {
    final query = <String, String>{
      'page_size': '$pageSize',
      if (includeExtras) 'include_extras': 'true',
    };
    if (beforeId != null) query['before_id'] = beforeId;
    if (afterId != null) query['after_id'] = afterId;
    final data = await get(
      '$chatPrefix/conversations/$conversationId/messages',
      query: query,
    );
    return _asMapList(data, keys: const ['messages', 'items', 'results']);
  }

  Future<Map<String, dynamic>> sendMessage(
    String conversationId, {
    required String body,
    String contentType = 'text',
    int? parentMessageId,
    List<int>? mentionedUserIds,
    String? clientMessageId,
  }) async {
    final data = await post(
      '$chatPrefix/conversations/$conversationId/messages',
      body: {
        'body': body,
        'content_type': contentType,
        if (parentMessageId != null) 'parent_message_id': parentMessageId,
        if (mentionedUserIds != null) 'mentioned_user_ids': mentionedUserIds,
        if (clientMessageId != null) 'client_message_id': clientMessageId,
      },
    );
    if (data is Map) {
      final msg = data['message'];
      if (msg is Map) return Map<String, dynamic>.from(msg);
      return Map<String, dynamic>.from(data);
    }
    throw ChatV1ApiException('Unexpected send message response');
  }

  /// Reply via dedicated endpoint (web parity).
  Future<Map<String, dynamic>> replyToMessage(
    String messageId, {
    required String body,
    String contentType = 'text',
  }) async {
    final data = await post(
      '$chatPrefix/messages/$messageId/reply',
      body: {
        'body': body,
        'content_type': contentType,
      },
    );
    if (data is Map) {
      final msg = data['message'];
      if (msg is Map) return Map<String, dynamic>.from(msg);
      return Map<String, dynamic>.from(data);
    }
    throw ChatV1ApiException('Unexpected reply response');
  }

  /// Share / copy message into the project General conversation.
  Future<Map<String, dynamic>> shareMessageToGeneral(String messageId) async {
    final data = await post('$chatPrefix/messages/$messageId/share-to-general');
    if (data is Map) return Map<String, dynamic>.from(data);
    throw ChatV1ApiException('Unexpected share-to-general response');
  }

  /// Undo "Mark as important": strips the caption and removes Important copies.
  Future<Map<String, dynamic>> unmarkMessageImportant(String messageId) async {
    final data = await post('$chatPrefix/messages/$messageId/unmark-important');
    if (data is Map) return Map<String, dynamic>.from(data);
    throw ChatV1ApiException('Unexpected unmark-important response');
  }

  Future<Map<String, dynamic>> pinMessage(String messageId) async {
    final data = await post('$chatPrefix/messages/$messageId/pin');
    if (data is Map) return Map<String, dynamic>.from(data);
    return <String, dynamic>{};
  }

  Future<void> unpinConversation(String conversationId) async {
    await delete('$chatPrefix/conversations/$conversationId/pin');
  }

  /// Best-effort. A missing endpoint must not block the local pin/mute/archive.
  Future<void> tryUpdateConversation({
    required String conversationId,
    bool? isPinned,
    bool? isMuted,
    bool? isArchived,
  }) async {
    try {
      await patch(
        '$chatPrefix/conversations/$conversationId',
        body: {
          if (isPinned != null) 'is_pinned': isPinned,
          if (isMuted != null) 'is_muted': isMuted,
          if (isArchived != null) 'is_archived': isArchived,
        },
      );
    } catch (_) {}
  }

  Future<void> tryLeaveConversation(String conversationId) async {
    try {
      await post('$chatPrefix/conversations/$conversationId/leave');
    } catch (_) {}
  }

  Future<Map<String, dynamic>> editMessage(
    String messageId, {
    required String body,
  }) async {
    final data = await patch(
      '$chatPrefix/messages/$messageId',
      body: {'body': body},
    );
    if (data is Map) {
      final msg = data['message'];
      if (msg is Map) return Map<String, dynamic>.from(msg);
      if (data['id'] != null || data['body'] != null) {
        return Map<String, dynamic>.from(data);
      }
    }
    // A successful save often returns only an acknowledgement, not the message.
    return const <String, dynamic>{};
  }

  Future<void> deleteMessage(String messageId) async {
    await delete('$chatPrefix/messages/$messageId');
  }

  /// Forward a message into other chats. Returns the server result:
  /// {results: [{conversation_id, ok, error, message}], forwarded_count, failed_count}.
  Future<Map<String, dynamic>> forwardMessage(
    String messageId,
    List<String> conversationIds,
  ) async {
    final data = await post(
      '$chatPrefix/messages/$messageId/forward',
      body: {
        'conversation_ids': [
          for (final id in conversationIds) int.tryParse(id) ?? id,
        ],
      },
    );
    if (data is Map) return Map<String, dynamic>.from(data);
    throw ChatV1ApiException('Unexpected forward response');
  }

  /// Who read a message (IST times from the server) and who has not opened it.
  Future<Map<String, dynamic>> getMessageInfo(String messageId) async {
    final data = await get('$chatPrefix/messages/$messageId/info');
    if (data is Map) return Map<String, dynamic>.from(data);
    throw ChatV1ApiException('Unexpected message info response');
  }

  Future<void> markConversationRead(
    String conversationId, {
    String? upToMessageId,
  }) async {
    await post(
      '$chatPrefix/conversations/$conversationId/read',
      body: {
        if (upToMessageId != null)
          'up_to_message_id': int.tryParse(upToMessageId) ?? upToMessageId,
      },
    );
  }

  Future<void> addReaction(String messageId, String emoji) async {
    await post('$chatPrefix/messages/$messageId/reactions', body: {
      'reaction': emoji,
      'emoji': emoji,
    });
  }

  Future<void> removeReaction(String messageId, String emoji) async {
    try {
      final uri = await _uri('$chatPrefix/messages/$messageId/reactions');
      await ApiHttp.delete(
        uri,
        headers: await _headers(jsonBody: true),
        body: jsonEncode({'reaction': emoji, 'emoji': emoji}),
      );
    } catch (_) {
      await post('$chatPrefix/messages/$messageId/reactions/remove', body: {
        'reaction': emoji,
        'emoji': emoji,
      });
    }
  }

  Future<List<Map<String, dynamic>>> search(String query) async {
    if (query.trim().isEmpty) return const [];
    try {
      final data = await get(
        '$chatPrefix/search',
        query: {'q': query.trim(), 'page_size': '40'},
      );
      return _asMapList(data, keys: const ['results', 'hits', 'items']);
    } catch (_) {
      return const [];
    }
  }

  Future<Map<String, dynamic>?> uploadDiscussionAttachment({
    required List<int> bytes,
    required String fileName,
  }) async {
    final token = await getApiToken();
    // Legacy /API/ routes authenticate from the query string. A bare POST is
    // redirected to the HTML login page, which is not JSON.
    final request = http.MultipartRequest(
      'POST',
      await _uri('/API/upload_discussion_attachment'),
    );
    request.followRedirects = false;
    final headers = await _headers();
    request.headers.addAll(headers);
    if (token != null) request.fields['api_token'] = token;
    request.files.add(http.MultipartFile.fromBytes(
      'attachment',
      bytes,
      filename: fileName,
    ));
    final streamed = await ApiHttp.send(request).timeout(
      // Videos can be large; allow more time than for photos/documents.
      Duration(seconds: bytes.length > 10 * 1024 * 1024 ? 300 : 60),
    );
    final response = await http.Response.fromStream(streamed);
    await persistCookieFrom(response);
    return decodeDiscussionUpload(response.statusCode, response.body);
  }

  Future<void> attachMessageFiles(
    String messageId,
    List<Map<String, dynamic>> attachments,
  ) async {
    await post('$chatPrefix/messages/$messageId/attachments', body: {
      'attachments': attachments,
    });
  }

  // ── Difference of Cost (DOC) ─────────────────────────────────────────────

  Future<List<Map<String, dynamic>>> listDocs(
    String salesSopId, {
    String? query,
    bool includeMessages = false,
  }) async {
    final q = <String, String>{
      if (query != null && query.trim().isNotEmpty) 'q': query.trim(),
      if (includeMessages) 'include_messages': '1',
    };
    final data = await get(
      '$chatPrefix/sales-sop/$salesSopId/docs',
      query: q.isEmpty ? null : q,
    );
    return _asMapList(data, keys: const ['docs', 'items', 'results']);
  }

  Future<List<Map<String, dynamic>>> listMainCriticalActivities(
    String salesSopId, {
    bool incompleteOnly = true,
  }) async {
    final data = await get(
      '$chatPrefix/sales-sop/$salesSopId/main-critical-activities',
      query: {
        'incomplete_only': incompleteOnly ? '1' : '0',
      },
    );
    return _asMapList(data, keys: const ['activities', 'items', 'results']);
  }

  Future<Map<String, dynamic>> createDoc(
    String salesSopId, {
    required String description,
    required num amount,
    String? notes,
    String? pdfName,
    String? pdfUrl,
    bool causesDelay = false,
    String? delayActivityId,
    String? delayActivityLabel,
    int? delayDays,
  }) async {
    final data = await post(
      '$chatPrefix/sales-sop/$salesSopId/docs',
      body: {
        'description': description,
        'amount': amount,
        if (notes != null && notes.isNotEmpty) 'notes': notes,
        if (pdfName != null && pdfName.isNotEmpty) 'pdf_name': pdfName,
        if (pdfUrl != null && pdfUrl.isNotEmpty) 'pdf_url': pdfUrl,
        'causes_delay': causesDelay,
        if (causesDelay &&
            delayActivityId != null &&
            delayActivityId.isNotEmpty)
          'delay_activity_id': delayActivityId,
        if (causesDelay &&
            delayActivityLabel != null &&
            delayActivityLabel.isNotEmpty)
          'delay_activity_label': delayActivityLabel,
        if (causesDelay && delayDays != null) 'delay_days': delayDays,
      },
    );
    if (data is Map) {
      final doc = data['doc'];
      if (doc is Map) return Map<String, dynamic>.from(doc);
      return Map<String, dynamic>.from(data);
    }
    throw ChatV1ApiException('Unexpected create DOC response');
  }

  /// Updates a Difference of Cost that the client has asked to clarify.
  /// Omit [pdfName] and [pdfUrl] to keep the current PDF. Pass empty strings
  /// to remove it.
  Future<Map<String, dynamic>> updateDoc(
    String docId, {
    required String description,
    required num amount,
    String? notes,
    String? pdfName,
    String? pdfUrl,
    bool causesDelay = false,
    String? delayActivityId,
    String? delayActivityLabel,
    int? delayDays,
  }) async {
    final data = await patch(
      '$chatPrefix/docs/$docId',
      body: {
        'description': description,
        'amount': amount,
        if (notes != null) 'notes': notes,
        if (pdfName != null) 'pdf_name': pdfName,
        if (pdfUrl != null) 'pdf_url': pdfUrl,
        'causes_delay': causesDelay,
        if (causesDelay &&
            delayActivityId != null &&
            delayActivityId.isNotEmpty)
          'delay_activity_id': delayActivityId,
        if (causesDelay &&
            delayActivityLabel != null &&
            delayActivityLabel.isNotEmpty)
          'delay_activity_label': delayActivityLabel,
        if (causesDelay && delayDays != null) 'delay_days': delayDays,
      },
    );
    if (data is Map) {
      final doc = data['doc'];
      if (doc is Map) return Map<String, dynamic>.from(doc);
      return Map<String, dynamic>.from(data);
    }
    throw ChatV1ApiException('Unexpected update DOC response');
  }

  Future<Map<String, dynamic>> getDoc(String docId) async {
    final data = await get('$chatPrefix/docs/$docId');
    if (data is Map) {
      final doc = data['doc'];
      if (doc is Map) return Map<String, dynamic>.from(doc);
      return Map<String, dynamic>.from(data);
    }
    throw ChatV1ApiException('Unexpected DOC response');
  }

  Future<List<Map<String, dynamic>>> listDocMessages(String docId) async {
    final data = await get('$chatPrefix/docs/$docId/messages');
    return _asMapList(data, keys: const ['messages', 'items', 'results']);
  }

  Future<Map<String, dynamic>> sendDocMessage(
    String docId, {
    required String body,
    List<Map<String, dynamic>>? attachments,
    List<int>? mentionedUserIds,
    String? clientMessageId,
  }) async {
    final data = await post(
      '$chatPrefix/docs/$docId/messages',
      body: {
        'body': body,
        if (attachments != null && attachments.isNotEmpty)
          'attachments': attachments,
        if (mentionedUserIds != null && mentionedUserIds.isNotEmpty)
          'mentioned_user_ids': mentionedUserIds,
        if (clientMessageId != null) 'client_message_id': clientMessageId,
      },
    );
    if (data is Map) {
      final msg = data['message'];
      if (msg is Map) return Map<String, dynamic>.from(msg);
      return Map<String, dynamic>.from(data);
    }
    throw ChatV1ApiException('Unexpected DOC message response');
  }

  Future<Map<String, dynamic>> approveDoc(String docId) async {
    final data = await post('$chatPrefix/docs/$docId/approve');
    if (data is Map) {
      final doc = data['doc'];
      if (doc is Map) return Map<String, dynamic>.from(doc);
      return Map<String, dynamic>.from(data);
    }
    throw ChatV1ApiException('Unexpected approve DOC response');
  }

  List<Map<String, dynamic>> _asMapList(
    dynamic data, {
    required List<String> keys,
  }) {
    if (data == null) return const [];
    if (data is List) {
      return data
          .whereType<Map>()
          .map((e) => Map<String, dynamic>.from(e))
          .toList();
    }
    if (data is Map) {
      for (final key in keys) {
        final nested = data[key];
        if (nested is List) {
          return nested
              .whereType<Map>()
              .map((e) => Map<String, dynamic>.from(e))
              .toList();
        }
      }
    }
    return const [];
  }
}

/// Unread chats for one project or sales SOP, plus the conversation to open.
class ChatProjectUnread {
  final int unread;
  final Map<String, dynamic> conversation;

  /// When the newest unread message on this project arrived.
  final DateTime? lastActivity;

  const ChatProjectUnread({
    required this.unread,
    required this.conversation,
    this.lastActivity,
  });

  DateTime get activityAt =>
      lastActivity ?? DateTime.fromMillisecondsSinceEpoch(0);

  String get conversationId =>
      (conversation['id'] ?? conversation['conversation_id'] ?? '')
          .toString()
          .trim();

  String get conversationTitle {
    final title =
        (conversation['title'] ?? conversation['name'] ?? '').toString().trim();
    if (title.isEmpty || title.toLowerCase() == 'null') return '';
    return title;
  }

  /// Groups unread conversation rows by every project / sales SOP id they carry.
  /// The kept conversation is the most recently active unread chat for that id.
  static Map<String, ChatProjectUnread> fromConversationRows(
    List<Map<String, dynamic>> rows,
  ) {
    final totals = <String, int>{};
    final counted = <String, Set<String>>{};
    final open = <String, Map<String, dynamic>>{};
    final activity = <String, DateTime>{};
    final withMessage = <String>{};
    for (final row in rows) {
      final contextType =
          (row['context_type'] ?? '').toString().trim().toLowerCase();
      if (contextType == 'erp_task' || contextType == 'workflow_item_run') {
        // Project Tasks has a separate badge; never add its unread count to
        // the project's message-thread total in the fallback summary.
        continue;
      }
      final unread = rowUnread(row);
      final when = _activityAt(row);
      final conversationId =
          (row['id'] ?? row['conversation_id'] ?? '').toString();
      for (final key in projectKeys(row)) {
        if (unread > 0 && conversationId.isNotEmpty) {
          final seen = counted.putIfAbsent(key, () => <String>{});
          if (seen.add(conversationId)) {
            totals[key] = (totals[key] ?? 0) + unread;
          }
        }
        // Prefer a conversation that actually has a message: an empty
        // channel (or one whose updated_at was bumped by a read) must not
        // replace the latest real message preview for the project.
        final hasMessage = _hasLastMessage(row);
        final previous = activity[key];
        final previousHasMessage = withMessage.contains(key);
        if (previous == null ||
            (hasMessage && !previousHasMessage) ||
            (hasMessage == previousHasMessage && !when.isBefore(previous))) {
          activity[key] = when;
          open[key] = row;
          if (hasMessage) withMessage.add(key);
        }
      }
    }
    final keys = <String>{...totals.keys, ...open.keys};
    return {
      for (final key in keys)
        if (open[key] != null)
          key: ChatProjectUnread(
            unread: totals[key] ?? 0,
            conversation: open[key]!,
            lastActivity: activity[key],
          ),
    };
  }

  static int rowUnread(Map<String, dynamic> row) {
    int read(dynamic raw) => int.tryParse(raw?.toString() ?? '') ?? 0;
    final sources = <Map<String, dynamic>>[row];
    for (final key in const ['membership', 'member', 'my_membership']) {
      final nested = row[key];
      if (nested is Map) sources.add(Map<String, dynamic>.from(nested));
    }
    for (final source in sources) {
      final unread = read(source['unread_count'] ?? source['unread']);
      if (unread > 0) return unread;
      final mentions = read(
        source['unread_mention_count'] ?? source['mention_count'],
      );
      if (mentions > 0) return mentions;
    }
    return 0;
  }

  /// Ids that can match a project-picker row: ERP project id and sales SOP id.
  static Set<String> projectKeys(Map<String, dynamic> row) {
    final keys = <String>{};
    void add(dynamic raw) {
      final id = raw?.toString().trim() ?? '';
      if (id.isEmpty || id.toLowerCase() == 'null') return;
      keys.add(id);
    }

    final contextType =
        (row['context_type'] ?? '').toString().trim().toLowerCase();
    if (contextType == 'sales_sop' ||
        contextType == 'project' ||
        contextType == 'erp_project') {
      add(row['context_id']);
    }
    for (final key in const [
      'sales_sop_id',
      'salesSopId',
      'sop_id',
      'sales_sop_project_id',
      'project_id',
      'erp_project_id',
      'erpProjectId',
    ]) {
      add(row[key]);
    }
    for (final nestedKey in const ['project', 'sales_sop']) {
      final nested = row[nestedKey];
      if (nested is! Map) continue;
      final map = Map<String, dynamic>.from(nested);
      for (final key in const [
        'id',
        'project_id',
        'erp_project_id',
        'sales_sop_id',
        'salesSopId',
        'sop_id',
        'sales_sop_project_id',
      ]) {
        add(map[key]);
      }
    }
    return keys;
  }

  static bool _hasLastMessage(Map<String, dynamic> row) {
    final last = row['last_message'];
    if (last is Map) return last.isNotEmpty;
    final at = row['last_message_at']?.toString().trim() ?? '';
    return at.isNotEmpty && at.toLowerCase() != 'null';
  }

  static DateTime _activityAt(Map<String, dynamic> row) {
    final raw = row['last_message_at'] ??
        (row['last_message'] is Map
            ? (row['last_message'] as Map)['created_at']
            : null) ??
        row['updated_at'];
    return ChatV1Utils.parseDate(raw) ?? DateTime.fromMillisecondsSinceEpoch(0);
  }
}

/// Storage URL returned by `/API/upload_discussion_attachment`.
String? discussionUploadUrl(Map<String, dynamic>? upload) {
  if (upload == null) return null;
  final direct = upload['url'] ?? upload['storage_path'] ?? upload['path'];
  if (direct != null && direct.toString().trim().isNotEmpty) {
    return direct.toString();
  }
  for (final key in const ['data', 'file']) {
    final nested = upload[key];
    if (nested is Map) {
      final url = nested['url'] ?? nested['storage_path'] ?? nested['path'];
      if (url != null && url.toString().trim().isNotEmpty) {
        return url.toString();
      }
    }
  }
  return null;
}

/// Parses an upload response.
///
/// A missing session is a Werkzeug redirect (`302` + HTML 3.2), not JSON.
/// Callers must not run [jsonDecode] on that body.
Map<String, dynamic>? decodeDiscussionUpload(int statusCode, String body) {
  if (statusCode == 301 ||
      statusCode == 302 ||
      statusCode == 303 ||
      statusCode == 307 ||
      statusCode == 401 ||
      statusCode == 403) {
    throw ChatV1ApiException(
      'Please sign in again to upload the file.',
      statusCode: statusCode,
    );
  }

  final trimmed = body.trim();
  if (trimmed.isEmpty || trimmed.startsWith('<')) {
    throw ChatV1ApiException(
      'File upload failed ($statusCode).',
      statusCode: statusCode,
    );
  }

  dynamic decoded;
  try {
    decoded = jsonDecode(body);
  } on FormatException {
    throw ChatV1ApiException(
      'File upload failed ($statusCode).',
      statusCode: statusCode,
    );
  }
  if (decoded is! Map) return null;
  final map = Map<String, dynamic>.from(decoded);
  if (map['success'] == false || statusCode >= 400) {
    throw ChatV1ApiException(
      map['message']?.toString() ?? 'File upload failed',
      statusCode: statusCode,
    );
  }
  return map;
}

class ChatV1ApiException implements Exception {
  final String message;
  final int? statusCode;
  ChatV1ApiException(this.message, {this.statusCode});

  @override
  String toString() => message;
}
