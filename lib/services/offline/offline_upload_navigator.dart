import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../ClientPortalScreen.dart';
import '../../Dpr.dart';
import '../../InspectionRequest.dart';
import '../../MyTasksScreen.dart';
import '../../NotesAndComments.dart';
import '../../ProfileScreen.dart';
import '../../RequestDrawing.dart';
import '../../TestReportsScreen.dart';
import '../../UploadPaymentProofScreen.dart';
import '../../app_navigator.dart';
import '../../chat_v1/chat_v1_app.dart';
import '../../mobile_live_test_screen.dart';
import '../data_provider.dart';
import '../notification_navigator.dart';
import 'offline_upload_models.dart';

enum OfflineUploadNavKind {
  none,
  task,
  chat,
  docChat,
  indent,
  siteVisit,
  testReport,
  inspectionRequest,
  drawingRequest,
  dpr,
  notes,
  project,
  paymentProof,
  clientPortal,
  liveTest,
  profile,
}

class OfflineUploadNavTarget {
  const OfflineUploadNavTarget({
    required this.kind,
    this.taskId,
    this.projectId,
    this.projectName,
    this.conversationId,
    this.indentId,
  });

  final OfflineUploadNavKind kind;
  final String? taskId;
  final String? projectId;
  final String? projectName;
  final String? conversationId;
  final String? indentId;

  bool get isValid => kind != OfflineUploadNavKind.none;
}

/// Resolves and opens the originating task or upload screen when a user taps a
/// queued, uploading, failed, or completed offline upload chip or row.
class OfflineUploadNavigator {
  OfflineUploadNavigator._();

  @visibleForTesting
  static Future<bool> Function(BuildContext context, OfflineGroup group)?
      debugOpenHandler;

  static const Duration _tapDebounce = Duration(milliseconds: 1200);
  static bool _opening = false;
  static DateTime? _lastOpenedAt;

  @visibleForTesting
  static void resetDebounce() {
    _opening = false;
    _lastOpenedAt = null;
  }

  static String? _clean(dynamic raw) {
    final s = (raw ?? '').toString().trim();
    if (s.isEmpty || s.toLowerCase() == 'null') return null;
    if (s.contains('{{')) return null;
    return s;
  }

  static OfflineUploadNavTarget resolve(OfflineGroup group) {
    final nav = group.nav;
    final fields = <String, String>{};
    final urls = <String>[];
    for (final record in group.steps) {
      urls.add(record.step.url);
      for (final e in record.step.fields.entries) {
        final v = _clean(e.value);
        if (v != null && !fields.containsKey(e.key)) {
          fields[e.key] = v;
        }
      }
      final jb = record.step.jsonBody;
      if (jb is Map) {
        for (final e in jb.entries) {
          final v = _clean(e.value);
          final k = e.key.toString();
          if (v != null && !fields.containsKey(k)) {
            fields[k] = v;
          }
        }
      }
    }

    String? extractFromUrls(RegExp regex) {
      for (final u in urls) {
        final m = regex.firstMatch(u);
        if (m != null) {
          final v = _clean(m.group(1));
          if (v != null) return v;
        }
      }
      return null;
    }

    final taskId = _clean(nav['task_id']) ??
        _clean(nav['item_run_id']) ??
        _clean(fields['task_id']) ??
        _clean(fields['item_run_id']) ??
        _clean(fields['workflow_item_run_id']) ??
        extractFromUrls(RegExp(r'/(?:item-runs|item_runs|tasks)/(\d+)'));

    final projectId = _clean(nav['project_id']) ??
        _clean(fields['project_id']) ??
        _clean(fields['pr_id']) ??
        _clean(fields['sales_sop_id']);

    final projectName = _clean(nav['project_name']) ??
        _clean(fields['project_name']) ??
        _clean(fields['client_name']);

    final conversationId = _clean(nav['conversation_id']) ??
        _clean(fields['conversation_id']) ??
        extractFromUrls(RegExp(r'/conversations/(\d+)'));

    final indentId = _clean(nav['indent_id']) ?? _clean(fields['indent_id']);

    final kind = group.kind.trim().toLowerCase();
    switch (kind) {
      case 'workflow_upload':
      case 'multi_material_site_proof':
        return OfflineUploadNavTarget(
          kind: OfflineUploadNavKind.task,
          taskId: taskId,
          projectId: projectId,
          projectName: projectName,
        );
      case 'chat_message':
        return OfflineUploadNavTarget(
          kind: conversationId != null
              ? OfflineUploadNavKind.chat
              : OfflineUploadNavKind.docChat,
          conversationId: conversationId,
          projectId: projectId,
          projectName: projectName,
        );
      case 'doc_create':
      case 'doc_update':
      case 'doc_message':
        return OfflineUploadNavTarget(
          kind: conversationId != null
              ? OfflineUploadNavKind.chat
              : OfflineUploadNavKind.docChat,
          conversationId: conversationId,
          projectId: projectId,
          projectName: projectName,
        );
      case 'indent_file':
        return OfflineUploadNavTarget(
          kind: OfflineUploadNavKind.indent,
          indentId: indentId,
          projectId: projectId,
          projectName: projectName,
        );
      case 'site_visit_report':
        return OfflineUploadNavTarget(
          kind: OfflineUploadNavKind.siteVisit,
          projectId: projectId,
          projectName: projectName,
        );
      case 'test_report':
        return OfflineUploadNavTarget(
          kind: OfflineUploadNavKind.testReport,
          projectId: projectId,
          projectName: projectName,
        );
      case 'inspection_report':
        return OfflineUploadNavTarget(
          kind: OfflineUploadNavKind.inspectionRequest,
          projectId: projectId,
          projectName: projectName,
        );
      case 'drawing_request':
        return OfflineUploadNavTarget(
          kind: OfflineUploadNavKind.drawingRequest,
          projectId: projectId,
          projectName: projectName,
        );
      case 'dpr':
        return OfflineUploadNavTarget(
          kind: OfflineUploadNavKind.dpr,
          projectId: projectId,
          projectName: projectName,
        );
      case 'note':
      case 'note_file':
        return OfflineUploadNavTarget(
          kind: OfflineUploadNavKind.notes,
          projectId: projectId,
          projectName: projectName,
        );
      case 'document':
        return OfflineUploadNavTarget(
          kind: projectId != null
              ? OfflineUploadNavKind.project
              : OfflineUploadNavKind.clientPortal,
          projectId: projectId,
          projectName: projectName,
        );
      case 'payment_proof':
        return OfflineUploadNavTarget(
          kind: OfflineUploadNavKind.paymentProof,
          projectId: projectId,
          projectName: projectName,
        );
      case 'portal_document':
      case 'site_inspection':
        return OfflineUploadNavTarget(
          kind: OfflineUploadNavKind.clientPortal,
          projectId: projectId,
          projectName: projectName,
        );
      case 'live_test_upload':
        return const OfflineUploadNavTarget(
          kind: OfflineUploadNavKind.liveTest,
        );
      case 'profile_picture':
        return const OfflineUploadNavTarget(
          kind: OfflineUploadNavKind.profile,
        );
      default:
        return const OfflineUploadNavTarget(kind: OfflineUploadNavKind.none);
    }
  }

  static Future<bool> open(BuildContext context, OfflineGroup group) async {
    final now = DateTime.now();
    if (_opening ||
        (_lastOpenedAt != null && now.difference(_lastOpenedAt!) < _tapDebounce)) {
      return false;
    }

    _opening = true;
    _lastOpenedAt = now;
    try {
      if (debugOpenHandler != null) {
        return await debugOpenHandler!(context, group);
      }

      final target = resolve(group);
      if (!target.isValid) return false;

      final navContext = globalNavigatorKey.currentContext ?? context;
      final navigator = Navigator.maybeOf(navContext);
      if (navigator == null) return false;

      switch (target.kind) {
      case OfflineUploadNavKind.task:
        List<dynamic> tasks;
        try {
          tasks = await fetchTasksForCurrentUser();
        } catch (_) {
          tasks = List<dynamic>.from(DataProvider().cachedUserTasks);
        }
        if (tasks.isEmpty && DataProvider().cachedUserTasks.isNotEmpty) {
          tasks = List<dynamic>.from(DataProvider().cachedUserTasks);
        }
        final activeNav = globalNavigatorKey.currentState ?? navigator;
        if (!activeNav.mounted) return false;
        await activeNav.push(
          MaterialPageRoute(
            builder: (_) => MyTasksScreen(
              tasks: tasks,
              focusTaskId: target.taskId,
              onRefresh: fetchTasksForCurrentUser,
            ),
          ),
        );
        return true;

      case OfflineUploadNavKind.chat:
        return NotificationNavigator.open(navContext, {
          'type': 'chat',
          'conversation_id': target.conversationId,
          'title': group.title,
        });

      case OfflineUploadNavKind.docChat:
        await navigator.push(
          MaterialPageRoute(builder: (_) => const ChatV1App()),
        );
        return true;

      case OfflineUploadNavKind.indent:
        return NotificationNavigator.open(navContext, {
          'type': 'indent',
          'body': 'my indent',
          if (target.indentId != null) 'indent_id': target.indentId,
          if (target.projectId != null) 'project_id': target.projectId,
          if (target.projectName != null) 'project_name': target.projectName,
        });

      case OfflineUploadNavKind.siteVisit:
        return NotificationNavigator.open(navContext, {
          'type': 'site_visit',
          if (target.projectId != null) 'project_id': target.projectId,
          if (target.projectName != null) 'project_name': target.projectName,
        });

      case OfflineUploadNavKind.testReport:
        await navigator.push(
          MaterialPageRoute(
            builder: (_) => TestReportsScreen(
              fixedProjectId: target.projectId,
              projectFixed:
                  target.projectId != null && target.projectId!.isNotEmpty,
            ),
          ),
        );
        return true;

      case OfflineUploadNavKind.inspectionRequest:
        await navigator.push(
          MaterialPageRoute(
            builder: (_) => InspectionRequestLayout(
              fixedProjectId: target.projectId,
              projectFixed:
                  target.projectId != null && target.projectId!.isNotEmpty,
            ),
          ),
        );
        return true;

      case OfflineUploadNavKind.drawingRequest:
        await navigator.push(
          MaterialPageRoute(builder: (_) => RequestDrawingLayout()),
        );
        return true;

      case OfflineUploadNavKind.dpr:
        await navigator.push(
          MaterialPageRoute(
            builder: (_) => DprScreen(projectId: target.projectId),
          ),
        );
        return true;

      case OfflineUploadNavKind.notes:
        if (target.projectId != null && target.projectId!.isNotEmpty) {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString('project_id', target.projectId!);
        }
        final activeNav = globalNavigatorKey.currentState ?? navigator;
        if (!activeNav.mounted) return false;
        await activeNav.push(
          MaterialPageRoute(builder: (_) => const NotesAndComments()),
        );
        return true;

      case OfflineUploadNavKind.project:
        return NotificationNavigator.open(navContext, {
          'type': 'project',
          if (target.projectId != null) 'project_id': target.projectId,
          if (target.projectName != null) 'project_name': target.projectName,
        });

      case OfflineUploadNavKind.paymentProof:
        await navigator.push(
          MaterialPageRoute(
            builder: (_) => const UploadPaymentProofScreen(),
          ),
        );
        return true;

      case OfflineUploadNavKind.clientPortal:
        await navigator.push(
          MaterialPageRoute(builder: (_) => const ClientPortalScreen()),
        );
        return true;

      case OfflineUploadNavKind.liveTest:
        await navigator.push(
          MaterialPageRoute(builder: (_) => const MobileLiveTestScreen()),
        );
        return true;

      case OfflineUploadNavKind.profile:
        await navigator.push(
          MaterialPageRoute(builder: (_) => const ProfileScreen()),
        );
        return true;

      case OfflineUploadNavKind.none:
        return false;
      }
    } finally {
      _opening = false;
    }
  }
}
