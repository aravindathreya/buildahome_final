import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../services/data_provider.dart';
import '../services/offline/offline_read_cache.dart';
import '../user_facing_error.dart';
import 'chat_v1_api.dart';
import 'chat_v1_mapper.dart';
import 'chat_v1_utils.dart';

/// Chat state for one project row: unread total, latest message, and the
/// conversation to land in when the row is tapped.
class ChatProjectSummary {
  final String projectId;
  final String? salesSopId;
  final int unread;

  /// Same shape as a conversation's `last_message` so list previews match.
  final Map<String, dynamic>? lastMessage;
  final DateTime? lastActivity;

  /// Conversation row to open (`id`, `title`, ...), or empty when unknown.
  final Map<String, dynamic> conversation;

  const ChatProjectSummary({
    required this.projectId,
    required this.unread,
    this.salesSopId,
    this.lastMessage,
    this.lastActivity,
    this.conversation = const {},
  });

  DateTime get activityAt =>
      lastActivity ?? DateTime.fromMillisecondsSinceEpoch(0);

  bool get hasActivity => activityAt.millisecondsSinceEpoch > 0;

  String get preview {
    final last = lastMessage ?? conversation['last_message'];
    if (last != null) {
      final formatted = ChatV1Mapper.formatLastMessagePreview(last);
      if (!formatted.isEmpty) return formatted.label;
    }
    for (final key in const [
      'last_message_preview',
      'last_message_text',
      'preview',
    ]) {
      final text = conversation[key]?.toString().trim() ?? '';
      if (text.isNotEmpty && text.toLowerCase() != 'null') return text;
    }
    return '';
  }

  /// Row from `GET /api/v1/chat/project_summaries`.
  static ChatProjectSummary? fromJson(Map<String, dynamic> raw) {
    final projectId = _string(raw['project_id'] ?? raw['erp_project_id']);
    final salesSopId = _string(raw['sales_sop_id']);
    if (projectId == null && salesSopId == null) return null;

    final last = raw['last_message'] is Map
        ? Map<String, dynamic>.from(raw['last_message'] as Map)
        : null;
    final openId = _string(raw['open_conversation_id']) ??
        _string(last?['conversation_id']);
    final openTitle = _string(raw['open_conversation_title']) ??
        _string(last?['conversation_title']);

    return ChatProjectSummary(
      projectId: projectId ?? salesSopId!,
      salesSopId: salesSopId,
      unread: int.tryParse(raw['unread_count']?.toString() ?? '') ?? 0,
      lastMessage: last,
      lastActivity: ChatV1Utils.parseDate(
        raw['last_message_at'] ?? last?['created_at'],
      ),
      conversation: openId == null
          ? const {}
          : {
              'id': openId,
              if (openTitle != null) 'title': openTitle,
              if (last != null) 'last_message': last,
            },
    );
  }

  static ChatProjectSummary fromUnreadHint(
    String key,
    ChatProjectUnread hint,
  ) {
    return ChatProjectSummary(
      projectId: key,
      unread: hint.unread,
      lastActivity: hint.lastActivity,
      conversation: hint.conversation,
    );
  }

  static String? _string(dynamic raw) {
    final text = raw?.toString().trim() ?? '';
    if (text.isEmpty || text.toLowerCase() == 'null') return null;
    return text;
  }

  Map<String, dynamic> toJson() {
    final openId = _string(conversation['id']);
    final openTitle = _string(conversation['title']);
    return {
      'project_id': projectId,
      if (salesSopId != null) 'sales_sop_id': salesSopId,
      'unread_count': unread,
      if (lastMessage != null) 'last_message': lastMessage,
      if (lastActivity != null)
        'last_message_at': lastActivity!.toIso8601String(),
      if (openId != null) 'open_conversation_id': openId,
      if (openTitle != null) 'open_conversation_title': openTitle,
    };
  }
}

/// Parsed `GET /api/v1/chat/project_summaries` payload.
class ChatProjectSummaryPayload {
  final int totalUnread;
  final Map<String, ChatProjectSummary> byKey;

  const ChatProjectSummaryPayload({
    required this.totalUnread,
    required this.byKey,
  });

  /// Null when the body is not a project summary response.
  static ChatProjectSummaryPayload? parse(dynamic data) {
    if (data is! Map) return null;
    final rows = data['projects'];
    if (rows is! List) return null;
    final byKey = <String, ChatProjectSummary>{};
    var sum = 0;
    for (final row in rows) {
      if (row is! Map) continue;
      final summary =
          ChatProjectSummary.fromJson(Map<String, dynamic>.from(row));
      if (summary == null) continue;
      sum += summary.unread;
      byKey[summary.projectId] = summary;
      final sop = summary.salesSopId;
      if (sop != null) byKey.putIfAbsent(sop, () => summary);
    }
    final total = int.tryParse(data['total_unread']?.toString() ?? '');
    return ChatProjectSummaryPayload(totalUnread: total ?? sum, byKey: byKey);
  }
}

/// Unread chat counts for the staff dashboard badge and the chat project list.
///
/// Reads `GET /api/v1/chat/project_summaries`. Until the server ships it,
/// falls back to scanning the member conversation list.
class ChatProjectSummaryStore {
  ChatProjectSummaryStore._();
  static final ChatProjectSummaryStore instance = ChatProjectSummaryStore._();

  static const String path = '${ChatV1Api.chatPrefix}/project_summaries';
  static const Duration _minInterval = Duration(seconds: 20);

  final ValueNotifier<int> totalUnread = ValueNotifier<int>(0);
  final ValueNotifier<Map<String, ChatProjectSummary>> byKey =
      ValueNotifier<Map<String, ChatProjectSummary>>(const {});

  DateTime? _lastLoad;
  Future<void>? _inFlight;
  Timer? _debounce;
  bool _endpointMissing = false;
  bool _prewarmInFlight = false;

  Future<void> refresh({bool force = false}) {
    final running = _inFlight;
    if (running != null) return running;
    final last = _lastLoad;
    if (!force &&
        last != null &&
        DateTime.now().difference(last) < _minInterval) {
      return Future.value();
    }
    final future = _load().whenComplete(() => _inFlight = null);
    _inFlight = future;
    return future;
  }

  /// A chat message arrived somewhere; refresh once the burst settles.
  void scheduleRefresh() {
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 2), () {
      unawaited(refresh(force: true));
    });
  }

  ChatProjectSummary? forProject(dynamic project) {
    if (project is! Map) return null;
    final map = byKey.value;
    if (map.isEmpty) return null;
    ChatProjectSummary? best;
    for (final id in _projectKeys(project)) {
      final hit = map[id];
      if (hit == null) continue;
      if (best == null ||
          hit.unread > best.unread ||
          (hit.unread == best.unread && hit.activityAt.isAfter(best.activityAt))) {
        best = hit;
      }
    }
    return best;
  }

  void recordRead(String? salesSopId, int count) {
    final sop = (salesSopId ?? '').trim();
    if (sop.isEmpty || count <= 0) return;
    final map = byKey.value;
    final existing = map[sop];
    if (existing == null || existing.unread <= 0) {
      totalUnread.value = (totalUnread.value - count).clamp(0, 1 << 30);
      return;
    }
    final delta = count.clamp(0, existing.unread);
    final updated = ChatProjectSummary(
      projectId: existing.projectId,
      salesSopId: existing.salesSopId,
      unread: existing.unread - delta,
      lastMessage: existing.lastMessage,
      lastActivity: existing.lastActivity,
      conversation: existing.conversation,
    );
    final next = Map<String, ChatProjectSummary>.from(map);
    next[existing.projectId] = updated;
    if (existing.salesSopId != null) next[existing.salesSopId!] = updated;
    byKey.value = next;
    totalUnread.value = (totalUnread.value - delta).clamp(0, 1 << 30);
  }

  void clear() {
    _debounce?.cancel();
    _lastLoad = null;
    _endpointMissing = false;
    totalUnread.value = 0;
    byKey.value = const {};
  }

  Future<void> hydrateFromCache() async {
    if (byKey.value.isNotEmpty) return;
    final prefs = await SharedPreferences.getInstance();
    final role = (prefs.getString('role') ?? '').trim();
    final userId =
        (prefs.getString('userId') ?? prefs.getString('user_id') ?? '').trim();
    if (role.isEmpty || role == 'Client' || userId.isEmpty) return;
    final raw = await OfflineReadCache.instance.getChatSummaries(userId);
    if (raw == null) return;
    final parsed = ChatProjectSummaryPayload.parse(raw);
    if (parsed == null) return;
    byKey.value = parsed.byKey;
    totalUnread.value = parsed.totalUnread;
    final dp = DataProvider();
    for (final summary in parsed.byKey.values) {
      final sop = summary.salesSopId?.trim() ?? '';
      if (sop.isNotEmpty && summary.projectId.isNotEmpty) {
        dp.rememberSalesSopMapping(summary.projectId, sop);
      }
    }
  }

  Future<void> _load() async {
    final prefs = await SharedPreferences.getInstance();
    final role = (prefs.getString('role') ?? '').trim();
    final userId =
        (prefs.getString('userId') ?? prefs.getString('user_id') ?? '').trim();
    if (role.isEmpty || role == 'Client') return;
    await hydrateFromCache();
    try {
      final payload = await _loadFromEndpoint() ?? await _loadFromConversations();
      byKey.value = payload.byKey;
      totalUnread.value = payload.totalUnread;
      _lastLoad = DateTime.now();
      if (userId.isNotEmpty && payload.byKey.isNotEmpty) {
        final seenProjects = <String>{};
        final rows = <Map<String, dynamic>>[];
        final sopMappings = <String, String>{};
        final dp = DataProvider();
        for (final summary in payload.byKey.values) {
          if (seenProjects.add(summary.projectId)) {
            rows.add(summary.toJson());
          }
          final sop = summary.salesSopId?.trim() ?? '';
          if (sop.isNotEmpty && summary.projectId.isNotEmpty) {
            sopMappings[summary.projectId] = sop;
            dp.rememberSalesSopMapping(summary.projectId, sop);
          }
        }
        unawaited(
          OfflineReadCache.instance.putChatSummaries(userId, {
            'total_unread': payload.totalUnread,
            'projects': rows,
          }),
        );
        if (sopMappings.isNotEmpty) {
          unawaited(
            OfflineReadCache.instance.putSalesSopMappings(userId, sopMappings),
          );
        }
        unawaited(_prewarmTopProjects(userId, payload.byKey.values));
      }
    } catch (e) {
      debugPrint('[ChatSummaries] refresh failed: $e');
    }
  }

  Future<void> _prewarmTopProjects(
    String userId,
    Iterable<ChatProjectSummary> summaries,
  ) async {
    if (_prewarmInFlight) return;
    _prewarmInFlight = true;
    try {
      final bySop = <String, ChatProjectSummary>{};
      for (final s in summaries) {
        final sop = (s.salesSopId ?? '').trim();
        if (sop.isEmpty || sop.toLowerCase() == 'null') continue;
        final existing = bySop[sop];
        if (existing == null || s.activityAt.isAfter(existing.activityAt)) {
          bySop[sop] = s;
        }
      }
      final ranked = bySop.values.toList()
        ..sort((a, b) => b.activityAt.compareTo(a.activityAt));

      for (final summary in ranked.take(8)) {
        final activeUserId =
            (await ChatV1Api.instance.getUserId() ?? '').trim();
        if (activeUserId != userId) break;
        final sop = summary.salesSopId!.trim();
        final cached = await OfflineReadCache.instance.getChatProject(userId, sop);
        if (cached != null) continue;
        try {
          final rows = await ChatV1Api.instance.listConversations(
            contextType: 'sales_sop',
            contextId: sop,
          );
          if (rows.isEmpty) continue;
          await OfflineReadCache.instance.putChatProject(userId, sop, {
            'conversations': rows,
            'tasks': const [],
            'workflows': const [],
            'members': const [],
            'dms': const [],
          });
        } catch (e) {
          if (isConnectionError(e)) break;
        }
      }
    } catch (_) {
    } finally {
      _prewarmInFlight = false;
    }
  }

  Future<ChatProjectSummaryPayload?> _loadFromEndpoint() async {
    if (_endpointMissing) return null;
    try {
      final data = await ChatV1Api.instance.get(path);
      final payload = ChatProjectSummaryPayload.parse(data);
      if (payload == null) _endpointMissing = true;
      return payload;
    } on ChatV1ApiException catch (e) {
      if (e.statusCode == 404 || e.statusCode == 405) _endpointMissing = true;
      debugPrint('[ChatSummaries] $path unavailable: $e');
      return null;
    } catch (e) {
      debugPrint('[ChatSummaries] $path failed: $e');
      return null;
    }
  }

  Future<ChatProjectSummaryPayload> _loadFromConversations() async {
    final hints = await ChatV1Api.instance.unreadHintsByProjectKey();
    final summaries = {
      for (final entry in hints.entries)
        entry.key: ChatProjectSummary.fromUnreadHint(entry.key, entry.value),
    };
    var total = 0;
    for (final project in DataProvider().projects) {
      ChatProjectSummary? best;
      for (final id in _projectKeys(project)) {
        final hit = summaries[id];
        if (hit != null && (best == null || hit.unread > best.unread)) {
          best = hit;
        }
      }
      total += best?.unread ?? 0;
    }
    return ChatProjectSummaryPayload(totalUnread: total, byKey: summaries);
  }

  static Set<String> _projectKeys(dynamic project) {
    final keys = <String>{};
    if (project is! Map) return keys;
    for (final key in const [
      'id',
      'project_id',
      'sales_sop_id',
      'salesSopId',
      'sop_id',
      'sales_sop_project_id',
    ]) {
      final value = project[key]?.toString().trim() ?? '';
      if (value.isNotEmpty && value.toLowerCase() != 'null') keys.add(value);
    }
    final cached = DataProvider().cachedSalesSopId(project['id']?.toString());
    if (cached != null && cached.isNotEmpty) keys.add(cached);
    return keys;
  }
}
