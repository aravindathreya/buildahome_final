import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

import 'api_base.dart';
import 'api_http.dart';
import 'rbac_service.dart';

/// Returns true for Project Manager, Project Coordinator (PC),
/// Assistant Project Coordinator (APC), and QC Head — including aliases.
bool isMobileTeamTasksEligibleRole(String? role) {
  final raw = (role ?? '').trim();
  if (raw.isEmpty) return false;
  for (final candidate in <String>[
    raw,
    RBACService().normalizeRole(raw) ?? '',
  ]) {
    final normalized = candidate
        .toLowerCase()
        .trim()
        .replaceAll(RegExp(r'[_-]+'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ');
    if (normalized.isEmpty) continue;
    if (normalized == 'project manager' ||
        normalized == 'pm' ||
        normalized == 'project coordinator' ||
        normalized == 'project co ordinator' ||
        normalized == 'pc' ||
        normalized == 'assistant project coordinator' ||
        normalized == 'assistant project co ordinator' ||
        normalized == 'apc' ||
        normalized == 'apcc' ||
        normalized == 'qc head' ||
        normalized == 'qchead') {
      return true;
    }
  }
  return false;
}

class MobileTeamMember {
  final int userId;
  final String name;
  final String role;

  const MobileTeamMember({
    required this.userId,
    required this.name,
    required this.role,
  });

  String get displayName =>
      name.trim().isNotEmpty ? name.trim() : 'User #$userId';

  factory MobileTeamMember.fromJson(Map<String, dynamic> json) {
    final rawId = json['user_id'] ?? json['id'];
    final id =
        rawId is int ? rawId : int.tryParse(rawId?.toString() ?? '') ?? 0;
    return MobileTeamMember(
      userId: id,
      name: (json['name'] ?? '').toString().trim(),
      role: (json['role'] ?? '').toString().trim(),
    );
  }
}

class MobileTeamProject {
  final String projectId;
  final String projectName;

  const MobileTeamProject({
    required this.projectId,
    required this.projectName,
  });

  factory MobileTeamProject.fromJson(Map<String, dynamic> json) {
    final id = (json['project_id'] ?? json['id'] ?? '').toString().trim();
    final name = (json['project_name'] ?? json['name'] ?? '').toString().trim();
    return MobileTeamProject(
      projectId: id,
      projectName: name.isNotEmpty ? name : 'Project $id',
    );
  }
}

class MobileTeamTasksCounts {
  final int myPending;
  final int myCompleted;
  final int myTotal;
  final int teamPending;
  final int teamCompleted;
  final int teamTotal;
  final int combinedPending;
  final int combinedCompleted;
  final int combinedTotal;

  const MobileTeamTasksCounts({
    this.myPending = 0,
    this.myCompleted = 0,
    this.myTotal = 0,
    this.teamPending = 0,
    this.teamCompleted = 0,
    this.teamTotal = 0,
    this.combinedPending = 0,
    this.combinedCompleted = 0,
    this.combinedTotal = 0,
  });

  static int _asInt(dynamic v) {
    if (v is int) return v;
    if (v is num) return v.toInt();
    return int.tryParse(v?.toString() ?? '') ?? 0;
  }

  factory MobileTeamTasksCounts.fromJson(Map<String, dynamic>? json) {
    if (json == null) return const MobileTeamTasksCounts();
    return MobileTeamTasksCounts(
      myPending: _asInt(json['my_pending']),
      myCompleted: _asInt(json['my_completed']),
      myTotal: _asInt(json['my_total']),
      teamPending: _asInt(json['team_pending']),
      teamCompleted: _asInt(json['team_completed']),
      teamTotal: _asInt(json['team_total']),
      combinedPending: _asInt(json['combined_pending']),
      combinedCompleted: _asInt(json['combined_completed']),
      combinedTotal: _asInt(json['combined_total']),
    );
  }
}

/// Why loading team tasks failed. [statusCode] is the HTTP status when known.
class MobileTeamTasksException implements Exception {
  final String message;
  final int? statusCode;
  final String? detail;

  const MobileTeamTasksException(this.message, {this.statusCode, this.detail});

  /// Short reason for the UI. The server detail is only included when
  /// [verbose] (debug builds).
  String describe({bool verbose = false}) {
    final code = statusCode == null ? '' : 'HTTP $statusCode';
    final extra = verbose && (detail ?? '').isNotEmpty ? ': $detail' : '';
    return '$code$extra'.trim().isEmpty ? message : '$code$extra';
  }

  @override
  String toString() =>
      'MobileTeamTasksException: $message ${describe(verbose: true)}';
}

class MobileTeamTasksResponse {
  final bool eligible;
  final String role;
  final MobileTeamTasksCounts counts;
  final List<MobileTeamMember> teamMembers;
  final List<MobileTeamProject> projects;
  final List<Map<String, dynamic>> myTasks;
  final List<Map<String, dynamic>> teamTasks;

  /// Result for users that have no team (not eligible, 403, or no endpoint).
  static const MobileTeamTasksResponse noTeam = MobileTeamTasksResponse(
    eligible: false,
    role: '',
    counts: MobileTeamTasksCounts(),
    teamMembers: <MobileTeamMember>[],
    projects: <MobileTeamProject>[],
    myTasks: <Map<String, dynamic>>[],
    teamTasks: <Map<String, dynamic>>[],
  );

  const MobileTeamTasksResponse({
    required this.eligible,
    required this.role,
    required this.counts,
    required this.teamMembers,
    required this.projects,
    required this.myTasks,
    required this.teamTasks,
  });
}

class MobileTeamTasksService {
  static final MobileTeamTasksService _instance =
      MobileTeamTasksService._internal();
  factory MobileTeamTasksService() => _instance;
  MobileTeamTasksService._internal();

  /// Big hierarchies return thousands of tasks; give the server time.
  static const Duration _fetchTimeout = Duration(seconds: 60);

  static String _shortBody(String body) {
    final text = body.replaceAll(RegExp(r'\s+'), ' ').trim();
    return text.length <= 160 ? text : text.substring(0, 160);
  }

  Future<MobileTeamTasksResponse?> fetchTeamTasks({
    int limit = 1500,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final userId =
        (prefs.getString('userId') ?? prefs.getString('user_id') ?? '').trim();
    final apiToken = (prefs.getString('api_token') ?? '').trim();
    if (userId.isEmpty || apiToken.isEmpty) return null;

    final uri = Uri.parse('$kProductionApiBaseUrl/API/mobile/team-tasks')
        .replace(queryParameters: <String, String>{
      'user_id': userId,
      'api_token': apiToken,
      'status': 'all',
      'limit': limit.toString(),
    });

    final response = await ApiHttp.get(
      uri,
      headers: <String, String>{
        'X-Api-Token': apiToken,
        'Authorization': 'Bearer $apiToken',
      },
    ).timeout(_fetchTimeout);

    // 404 = server without the team-tasks endpoint, 403 = not allowed to have a
    // team: both mean "no team", not an error.
    if (response.statusCode == 404 || response.statusCode == 403) {
      return MobileTeamTasksResponse.noTeam;
    }
    if (response.statusCode < 200 || response.statusCode >= 300) {
      throw MobileTeamTasksException(
        'Unable to load team tasks',
        statusCode: response.statusCode,
        detail: _shortBody(response.body),
      );
    }

    final dynamic decoded = jsonDecode(response.body);
    if (decoded is! Map || decoded['success'] == false) {
      throw MobileTeamTasksException(
        decoded is Map && decoded['message'] != null
            ? decoded['message'].toString()
            : 'Unable to load team tasks',
        statusCode: response.statusCode,
      );
    }

    final map = Map<String, dynamic>.from(decoded);
    final role = (map['role'] ?? prefs.getString('role') ?? '').toString();
    final eligible = map.containsKey('eligible')
        ? map['eligible'] == true
        : isMobileTeamTasksEligibleRole(role);

    final countsMap = map['counts'] is Map
        ? Map<String, dynamic>.from(map['counts'] as Map)
        : null;

    final rawMembers = map['team_members'];
    final members = <MobileTeamMember>[];
    if (rawMembers is List) {
      for (final item in rawMembers) {
        if (item is Map) {
          final parsed =
              MobileTeamMember.fromJson(Map<String, dynamic>.from(item));
          if (parsed.userId > 0) members.add(parsed);
        }
      }
    }

    final rawProjects = map['projects'];
    final projects = <MobileTeamProject>[];
    if (rawProjects is List) {
      for (final item in rawProjects) {
        if (item is Map) {
          final parsed =
              MobileTeamProject.fromJson(Map<String, dynamic>.from(item));
          if (parsed.projectId.isNotEmpty) projects.add(parsed);
        }
      }
    }

    final myTasks = <Map<String, dynamic>>[];
    final rawMy = map['my_tasks'];
    if (rawMy is List) {
      for (final item in rawMy) {
        if (item is Map) {
          myTasks.add(Map<String, dynamic>.from(item));
        }
      }
    }

    final teamTasks = <Map<String, dynamic>>[];
    final rawTeam = map['team_tasks'];
    if (rawTeam is List) {
      for (final item in rawTeam) {
        if (item is Map) {
          final copy = Map<String, dynamic>.from(item);
          copy['is_team_task'] = true;
          copy['can_complete'] = true;
          teamTasks.add(copy);
        }
      }
    }

    return MobileTeamTasksResponse(
      eligible: eligible,
      role: role,
      counts: MobileTeamTasksCounts.fromJson(countsMap),
      teamMembers: members,
      projects: projects,
      myTasks: myTasks,
      teamTasks: teamTasks,
    );
  }

  /// Updates or completes an ERP or workflow task for self or a subordinate.
  Future<Map<String, dynamic>> updateOrCompleteTask({
    required int taskId,
    String status = 'completed',
    bool isWorkflowTask = false,
    String? workflowItemRunId,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    final userId =
        (prefs.getString('userId') ?? prefs.getString('user_id') ?? '').trim();
    final apiToken = (prefs.getString('api_token') ?? '').trim();
    if (userId.isEmpty || apiToken.isEmpty) {
      throw Exception('Missing credentials. Please log in again.');
    }

    final uri =
        Uri.parse('$kProductionApiBaseUrl/API/mobile/team-tasks/complete');
    final payload = <String, dynamic>{
      'user_id': userId,
      'api_token': apiToken,
      'task_id': taskId,
      'status': status,
      if (isWorkflowTask) 'is_workflow_task': true,
      if (workflowItemRunId != null && workflowItemRunId.trim().isNotEmpty)
        'workflow_item_run_id': workflowItemRunId.trim(),
    };

    final response = await ApiHttp.post(
      uri,
      headers: <String, String>{
        'Content-Type': 'application/json',
        'X-Api-Token': apiToken,
        'Authorization': 'Bearer $apiToken',
      },
      body: jsonEncode(payload),
    ).timeout(const Duration(seconds: 25));

    dynamic decoded;
    try {
      decoded = jsonDecode(response.body);
    } catch (_) {}

    if (response.statusCode == 404) {
      throw const _TeamTasksEndpointUnavailableException();
    }

    if (response.statusCode < 200 || response.statusCode >= 300) {
      final msg = decoded is Map && decoded['message'] != null
          ? decoded['message'].toString()
          : 'Unable to update task (code ${response.statusCode})';
      throw Exception(msg);
    }
    if (decoded is! Map || decoded['success'] == false) {
      final msg = decoded is Map && decoded['message'] != null
          ? decoded['message'].toString()
          : 'Failed to update task status';
      throw Exception(msg);
    }
    return Map<String, dynamic>.from(decoded);
  }
}

class _TeamTasksEndpointUnavailableException implements Exception {
  const _TeamTasksEndpointUnavailableException();
}
