import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'app_theme.dart';
import 'notifcations.dart';
import 'services/notification_service.dart';
import 'services/push/notification_permission_controller.dart';
import 'services/push/push_notification_service.dart';
import 'client_portal/client_portal_document_ui.dart';
import 'client_portal/client_portal_hub.dart';
import 'client_portal/client_portal_kyc_checklist.dart';
import 'client_portal/client_portal_kyc_document_screen.dart';
import 'client_portal/kyc_document_record.dart';
import 'documents_v1/documents_v1_home_screen.dart';
import 'documents_v1/office_documents_screen.dart';
import 'documents_v1/receipts_agreements_screen.dart';
import 'models/workflow_document.dart';
import 'SalesSopCardsScreen.dart';
import 'services/client_portal_service.dart';
import 'services/data_provider.dart';
import 'services/document_role_access.dart';
import 'services/mobile_documents.dart';
import 'services/mobile_documents_service.dart';
import 'services/office_documents_service.dart';
import 'services/receipts_agreements_service.dart';
import 'services/workflow_document_service.dart';
import 'widgets/open_shared_document.dart';
import 'widgets/skeleton_loader.dart';
import 'user_facing_error.dart';

/// Client Portal hub — documents (post 10% payment client access).
/// Previous payment screenshots live under Payments.
class ClientPortalScreen extends StatefulWidget {
  /// When true (Super Admin), load this project's client portal as the client.
  final bool impersonatingClient;

  const ClientPortalScreen({
    super.key,
    this.impersonatingClient = false,
  });

  @override
  State<ClientPortalScreen> createState() => _ClientPortalScreenState();
}

class _ClientPortalScreenState extends State<ClientPortalScreen> {
  final _portal = ClientPortalService();
  final _searchCtrl = TextEditingController();

  bool _loading = true;
  String? _error;
  Map<String, dynamic>? _project;
  bool _tutorialDone = false;
  WorkflowDocumentLibrary? _docLibrary;
  /// True while the document library is still loading and nothing is cached.
  /// KYC is pinned and can show immediately; other rows wait on this.
  bool _docsLoading = false;
  /// KYC hub row: Client + Super Admin only (not other staff roles).
  bool _canSeeKyc = false;
  String? _viewerRole;
  /// ERP Receipts and Agreements (same files as the ERP page). Null until
  /// loaded or when the request failed; then the library row is used.
  ReceiptsAgreementsResult? _erpReceipts;
  OfficeDocumentsResult? _erpOfficeDocuments;

  /// Old (non-Sales-SOP) client: the portal API has no Sales SOP for them, so
  /// the hub is built from the ERP project id in prefs (same id the legacy
  /// home uses) instead of showing "No project linked".
  bool _legacyProjectFallback = false;

  @override
  void initState() {
    super.initState();
    if (widget.impersonatingClient) {
      _portal.beginClientImpersonation();
    } else {
      unawaited(NotificationService.instance.ensureHydrated());
      unawaited(NotificationService.instance.sync());
      unawaited(PushNotificationService.instance.markAppReady());
      unawaited(
        NotificationPermissionController.instance.promptOnClientHome(),
      );
    }
    _searchCtrl.addListener(() {
      if (mounted) setState(() {});
    });
    _bootstrap();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    if (widget.impersonatingClient) {
      _portal.endClientImpersonation();
    }
    super.dispose();
  }

  Future<void> _bootstrap() async {
    setState(() {
      _loading = true;
      _error = null;
      _legacyProjectFallback = false;
    });
    try {
      final prefs = await SharedPreferences.getInstance();
      _viewerRole = prefs.getString('role');
      _canSeeKyc = roleCanSeeClientPortalKyc(_viewerRole);
      unawaited(_refreshErpReceipts(prefs));
      unawaited(_refreshErpOfficeDocuments(prefs));
      unawaited(
        MobileDocumentsService.instance.ensureLibrary(
          projectId: (prefs.getString('project_id') ?? '').trim(),
        ),
      );
      _tutorialDone = prefs.getBool('client_portal_tutorial_done') ?? false;
      if (widget.impersonatingClient) {
        final projectId = (prefs.getString('project_id') ?? '').trim();
        if (projectId.isEmpty) {
          if (!mounted) return;
          setState(() {
            _loading = false;
            _project = null;
            _error = 'Select a project before viewing as the client.';
          });
          return;
        }
        // Staff timelines / portal scope need sales_sop_id when available.
        final apiToken = (prefs.getString('api_token') ?? '').trim();
        if (apiToken.isNotEmpty) {
          await DataProvider().resolveSalesSopId(
            projectId: projectId,
            apiToken: apiToken,
          );
        }
      }

      // Prefer project section; fall back to full portal payload.
      Map<String, dynamic>? payload;
      Object? portalError;
      try {
        payload = await _portal.getProject();
      } catch (e) {
        try {
          payload = await _portal.getPortal(sections: const ['project']);
        } catch (e2) {
          portalError = e2;
        }
      }

      // Super Admin: client-portal APIs are client-session scoped and often
      // reject staff tokens. Fall back to prefs + workflow documents so For me
      // still shows this client's details instead of a hard error.
      if (payload == null && widget.impersonatingClient) {
        await _bootstrapImpersonationFallback(
          prefs: prefs,
          portalError: portalError,
        );
        return;
      }
      if (payload == null) {
        throw portalError ?? Exception('Unable to load client portal data');
      }

      final section = _portal.sectionOf(payload);
      // Section may be the project object itself, or nested under `project`.
      Map<String, dynamic> project = section;
      if (section['project'] is Map) {
        project = Map<String, dynamic>.from(section['project'] as Map);
      } else if (payload['project'] is Map) {
        project = Map<String, dynamic>.from(payload['project'] as Map);
      } else if (payload['sections'] is Map &&
          (payload['sections'] as Map)['project'] is Map) {
        project = Map<String, dynamic>.from(
          (payload['sections'] as Map)['project'] as Map,
        );
      }

      if (!mounted) return;

      if (project.isEmpty) {
        final msg = payload['message']?.toString() ?? '';
        if (widget.impersonatingClient) {
          await _bootstrapImpersonationFallback(
            prefs: prefs,
            portalError: msg.isEmpty ? portalError : msg,
          );
          return;
        }
        if (isNoSopProjectMessage(msg)) {
          if (await _bootstrapLegacyProjectFallback(prefs)) return;
          setState(() {
            _loading = false;
            _project = null;
            _error = null;
          });
          return;
        }
      }

      final name = project['client_name']?.toString();
      if (name != null && name.isNotEmpty) {
        await prefs.setString('client_name', name);
      }

      // Tutorial flag may also come from API.
      final apiTutorial = project['tutorial_completed'] == true ||
          section['tutorial_completed'] == true ||
          payload['tutorial_completed'] == true;
      if (apiTutorial) _tutorialDone = true;

      final cachedLibrary = _libraryFromMemory(prefs);
      setState(() {
        _loading = false;
        _project = project.isEmpty
            ? <String, dynamic>{'client_name': 'Your project'}
            : project;
        _docLibrary = cachedLibrary;
        _docsLoading = cachedLibrary == null;
      });
      unawaited(_refreshDocLibrary(prefs));
    } catch (e) {
      if (!mounted) return;
      if (widget.impersonatingClient) {
        final prefs = await SharedPreferences.getInstance();
        await _bootstrapImpersonationFallback(prefs: prefs, portalError: e);
        return;
      }
      final msg = userFacingError(e);
      if (isNoSopProjectMessage(msg)) {
        final prefs = await SharedPreferences.getInstance();
        if (await _bootstrapLegacyProjectFallback(prefs)) return;
        if (!mounted) return;
        setState(() {
          _loading = false;
          _project = null;
          _error = null;
        });
        return;
      }
      setState(() {
        _loading = false;
        _error = msg;
      });
    }
  }

  /// Old clients have a real ERP project (prefs `project_id`, set at login and
  /// used by LegacyClientHome) but no Sales SOP, so the client-portal API
  /// answers "No project linked". Build the hub from the ERP project instead.
  /// Returns false when prefs hold no project, so the caller keeps showing
  /// "No project linked".
  Future<bool> _bootstrapLegacyProjectFallback(SharedPreferences prefs) async {
    final projectId = (prefs.getString('project_id') ?? '').trim();
    if (projectId.isEmpty || projectId.toLowerCase() == 'null') return false;
    final clientName = (prefs.getString('client_name') ??
            prefs.getString('project_name') ??
            '')
        .trim();
    final library = await _loadDocLibrary(prefs);
    if (!mounted) return true;
    setState(() {
      _loading = false;
      _error = null;
      _tutorialDone = true;
      _legacyProjectFallback = true;
      _docLibrary = library;
      _docsLoading = false;
      _project = <String, dynamic>{
        'client_name': clientName.isNotEmpty ? clientName : 'Your project',
        'project_id': projectId,
        'legacy_project_fallback': true,
      };
    });
    // The fetches kicked off in _bootstrap key off the same prefs project id;
    // refresh them so the cards reflect this project.
    unawaited(_refreshErpReceipts(prefs));
    unawaited(_refreshErpOfficeDocuments(prefs));
    return true;
  }

  /// Loads the ERP Receipts and Agreements list for the selected project.
  /// On failure keeps the previous value (or null) so the hub falls back to
  /// the workflow-documents library row.
  Future<void> _refreshErpReceipts(SharedPreferences prefs) async {
    final projectId = (prefs.getString('project_id') ?? '').trim();
    if (projectId.isEmpty) return;
    final service = ReceiptsAgreementsService.instance;
    final cached = service.cached(projectId);
    if (cached != null && mounted && _erpReceipts == null) {
      setState(() => _erpReceipts = cached);
    }
    try {
      final result = await service.fetch(projectId, force: true);
      if (!mounted) return;
      setState(() => _erpReceipts = result);
    } catch (e) {
      debugPrint(
        '[ClientPortal] receipts_agreements fetch failed '
        'project=$projectId: $e',
      );
    }
  }

  Future<void> _refreshErpOfficeDocuments(SharedPreferences prefs) async {
    final projectId = (prefs.getString('project_id') ?? '').trim();
    if (projectId.isEmpty) return;
    final service = OfficeDocumentsService.instance;
    final cached = service.cached(projectId);
    if (cached != null && mounted && _erpOfficeDocuments == null) {
      setState(() => _erpOfficeDocuments = cached);
    }
    try {
      final result = await service.fetch(projectId, force: true);
      if (!mounted) return;
      setState(() => _erpOfficeDocuments = result);
    } catch (e) {
      debugPrint(
        '[ClientPortal] office_documents fetch failed '
        'project=$projectId: $e',
      );
    }
  }

  WorkflowDocumentLibrary? _libraryFromMemory(SharedPreferences prefs) {
    final projectId = (prefs.getString('project_id') ?? '').trim();
    final snapshot = MobileDocumentsService.instance.snapshotFor(
      projectId: projectId.isEmpty ? null : projectId,
    );
    if (!shouldUseMobileDocumentsSnapshot(snapshot)) return null;
    return snapshot!.library;
  }

  Future<void> _refreshDocLibrary(SharedPreferences prefs) async {
    try {
      final library = await _loadDocLibrary(prefs);
      if (!mounted) return;
      setState(() {
        _docsLoading = false;
        if (library != null) _docLibrary = library;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() => _docsLoading = false);
    }
  }

  Future<WorkflowDocumentLibrary?> _loadDocLibrary(
    SharedPreferences prefs,
  ) async {
    try {
      final prefsProject = (prefs.getString('project_id') ?? '').trim();
      await MobileDocumentsService.instance.ensureLibrary(
        projectId: prefsProject,
      );
      final snapshot = MobileDocumentsService.instance.snapshotFor(
        projectId: prefsProject.isEmpty ? null : prefsProject,
      );
      if (shouldUseMobileDocumentsSnapshot(snapshot)) {
        return snapshot!.library;
      }
      return await WorkflowDocumentService().fetchLibrary(
        projectId: prefsProject.isEmpty ? null : prefsProject,
      );
    } catch (_) {
      return null;
    }
  }

  Future<void> _bootstrapImpersonationFallback({
    required SharedPreferences prefs,
    Object? portalError,
  }) async {
    _canSeeKyc = roleCanSeeClientPortalKyc(prefs.getString('role'));
    _viewerRole = prefs.getString('role');
    final projectId = (prefs.getString('project_id') ?? '').trim();
    final clientName = (prefs.getString('client_name') ??
            prefs.getString('project_name') ??
            '')
        .trim();
    final salesSopId = (prefs.getString('sales_sop_id') ?? '').trim();

    final library = await _loadDocLibrary(prefs);
    if (!mounted) return;

    print(
      '[ClientPortal] impersonation fallback project=$projectId '
      'sop=$salesSopId name=$clientName portalError=$portalError',
    );

    setState(() {
      _loading = false;
      _error = null;
      _tutorialDone = true;
      _docLibrary = library;
      _project = <String, dynamic>{
        'client_name': clientName.isNotEmpty ? clientName : 'Client project',
        'project_id': projectId,
        if (salesSopId.isNotEmpty) 'sales_sop_id': salesSopId,
        'impersonation_fallback': true,
      };
    });
  }

  Future<void> _completeTutorial() async {
    try {
      await _portal.completeTutorial();
      if (!mounted) return;
      setState(() => _tutorialDone = true);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Welcome tour completed')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(userFacingError(e)),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.getBackgroundPrimary(context),
      appBar: AppBar(
        backgroundColor: AppTheme.getBackgroundSecondary(context),
        foregroundColor: AppTheme.darkTextPrimary,
        elevation: 0,
        title: Text(
          forMeDocRoleBucket(_viewerRole) == ForMeDocRoleBucket.client
              ? 'Documents'
              : 'Docs',
        ),
        actions: [
          if (!widget.impersonatingClient)
            ValueListenableBuilder<int>(
              valueListenable: NotificationService.instance.unreadCountNotifier,
              builder: (context, unread, _) {
                return Stack(
                  clipBehavior: Clip.none,
                  children: [
                    IconButton(
                      tooltip: 'Notifications',
                      icon: const Icon(Icons.notifications_outlined),
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute(
                            builder: (_) => const Notifications(),
                          ),
                        );
                      },
                    ),
                    if (unread > 0)
                      Positioned(
                        right: 6,
                        top: 6,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 1.5,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.redAccent,
                            borderRadius: BorderRadius.circular(10),
                          ),
                          constraints: const BoxConstraints(
                            minWidth: 16,
                            minHeight: 16,
                          ),
                          child: Text(
                            unread > 99 ? '99+' : '$unread',
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 10,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ),
                  ],
                );
              },
            ),
          IconButton(
            icon: const Icon(Icons.refresh_rounded),
            onPressed: _loading ? null : _bootstrap,
          ),
        ],
      ),
      body: SafeArea(child: _buildBody()),
    );
  }

  Widget _buildBody() {
    if (_loading) return const SkeletonListLoader(cardCount: 5);
    if (_error != null) {
      return _ErrorState(message: _error!, onRetry: _bootstrap);
    }
    if (_project == null) {
      return const _NoProjectState();
    }

    final sections = _visiblePortalSections;
    final pinned = sections.where((section) => section.isPinnedSpecial).toList();
    final catalog = sections.where((section) => section.isCatalog).toList();
    final steps = sections.where((section) => section.isProjectStep).toList();
    final waitingForDocuments = _docsLoading && _docLibrary == null;
    final q = _searchCtrl.text.trim().toLowerCase();
    final filteredCatalog = q.isEmpty
        ? catalog
        : catalog
            .where(
              (section) =>
                  section.title.toLowerCase().contains(q) ||
                  section.subtitle.toLowerCase().contains(q) ||
                  (section.journeyKey ?? '').toLowerCase().contains(q),
            )
            .toList();

    // Same card format as Docs (count badge + subtitle), including For Me.
    Widget hubCard(ClientPortalHubItem section) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 10),
        child: ClientPortalCategoryCard(
          icon: section.visual.icon,
          title: section.title,
          subtitle: section.subtitle,
          badgeCount: section.badgeCount,
          iconBg: section.visual.iconBg,
          iconFg: section.visual.iconFg,
          onTap: () => _openSection(section),
        ),
      );
    }

    return RefreshIndicator(
      color: AppTheme.navy,
      onRefresh: _bootstrap,
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
        children: [
          if (!_tutorialDone && !widget.impersonatingClient) ...[
            _TutorialBanner(onComplete: _completeTutorial),
            const SizedBox(height: 14),
          ],
          ...pinned.map(hubCard),
          if (waitingForDocuments) ...[
            if (pinned.isNotEmpty) const SizedBox(height: 8),
            const SkeletonListLoader(
              cardCount: 4,
              showSummary: false,
              shrinkWrap: true,
              padding: EdgeInsets.zero,
            ),
          ] else ...[
            if (catalog.isNotEmpty || q.isNotEmpty) ...[
              if (pinned.isNotEmpty) const SizedBox(height: 6),
              const ClientPortalSectionHeading(label: 'Document Categories'),
              const SizedBox(height: 10),
              ClientPortalSearchBar(
                controller: _searchCtrl,
                hint: 'Search all documents…',
              ),
              const SizedBox(height: 14),
              if (filteredCatalog.isEmpty)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 24),
                  child: Text(
                    q.isEmpty
                        ? 'No workflow documents yet.'
                        : 'No documents match your search.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: AppTheme.getTextSecondary(context),
                    ),
                  ),
                )
              else
                ...filteredCatalog.map(hubCard),
            ],
            if (steps.isNotEmpty && q.isEmpty) ...[
              if (pinned.isNotEmpty || catalog.isNotEmpty)
                const SizedBox(height: 6),
              const ClientPortalSectionHeading(label: 'Site'),
              const SizedBox(height: 10),
              ...steps.map(hubCard),
            ],
          ],
        ],
      ),
    );
  }

  /// KYC / site forms can change hub badges; document browsing should not
  /// force a full For me reload on back (that feels slow for Architectural).
  bool _shouldRefreshPortalOnReturn(ClientPortalHubKind kind) {
    switch (kind) {
      case ClientPortalHubKind.kyc:
      case ClientPortalHubKind.sitePrep:
      case ClientPortalHubKind.demolition:
      case ClientPortalHubKind.inspection:
        return true;
      case ClientPortalHubKind.officeDocuments:
      case ClientPortalHubKind.receipts:
      case ClientPortalHubKind.catalog:
        return false;
    }
  }

  Future<void> _pushPortalSection(
    Widget page, {
    required bool refreshOnReturn,
  }) async {
    await Navigator.push(
      context,
      MaterialPageRoute(builder: (_) => page),
    );
    if (!mounted || !refreshOnReturn) return;
    await _bootstrap();
  }

  void _openSection(ClientPortalHubItem section) {
    final refreshOnReturn = _shouldRefreshPortalOnReturn(section.kind);

    // ERP-backed Receipts and Agreements: same files as the ERP page.
    final erpReceipts = section.erpReceipts;
    if (section.kind == ClientPortalHubKind.receipts && erpReceipts != null) {
      _pushPortalSection(
        ReceiptsAgreementsScreen(
          projectId: erpReceipts.projectId,
          clientMode: true,
          initial: erpReceipts,
        ),
        refreshOnReturn: false,
      );
      return;
    }

    final erpOffice = section.erpOfficeDocuments;
    if (section.kind == ClientPortalHubKind.officeDocuments &&
        erpOffice != null) {
      _pushPortalSection(
        OfficeDocumentsScreen(
          projectId: erpOffice.projectId,
          clientMode: true,
          initial: erpOffice,
        ),
        refreshOnReturn: false,
      );
      return;
    }

    // Super Admin impersonation: avoid client-session-only portal APIs and
    // open staff-safe detail screens for this project instead.
    if (widget.impersonatingClient) {
      Widget page;
      switch (section.kind) {
        case ClientPortalHubKind.kyc:
          page = const SalesSopCardsScreen(
            initialCardKey: 'client_kyc',
            isClient: false,
          );
          break;
        case ClientPortalHubKind.officeDocuments:
        case ClientPortalHubKind.receipts:
        case ClientPortalHubKind.catalog:
          if (section.category != null) {
            page = DocumentsV1CategoryScreen(
              category: section.category!,
              clientMode: true,
              viewerRole: _viewerRole,
            );
          } else {
            page = const DocumentsV1HomeScreen(clientMode: true);
          }
          break;
        case ClientPortalHubKind.sitePrep:
          page = const SalesSopCardsScreen(
            initialCardKey: 'project_details',
            isClient: false,
          );
          break;
        case ClientPortalHubKind.demolition:
          page = const SalesSopCardsScreen(
            initialCardKey: 'project_details',
            isClient: false,
          );
          break;
        case ClientPortalHubKind.inspection:
          page = const SalesSopCardsScreen(
            initialCardKey: 'site_inspection',
            isClient: false,
          );
          break;
      }
      _pushPortalSection(page, refreshOnReturn: refreshOnReturn);
      return;
    }

    Widget page;
    switch (section.kind) {
      case ClientPortalHubKind.kyc:
        page = const _DocumentsKycScreen();
        break;
      case ClientPortalHubKind.officeDocuments:
      case ClientPortalHubKind.receipts:
        if (section.category != null) {
          page = DocumentsV1CategoryScreen(
            category: section.category!,
            clientMode: true,
            viewerRole: _viewerRole,
          );
        } else {
          page = ClientJourneyDocumentsScreen(
            title: section.title,
            journeyKey: section.journeyKey ?? section.id,
            clientMode: true,
          );
        }
        break;
      case ClientPortalHubKind.catalog:
        final category = section.category;
        if (category == null) return;
        page = DocumentsV1CategoryScreen(
          category: category,
          clientMode: true,
          viewerRole: _viewerRole,
        );
        break;
      case ClientPortalHubKind.sitePrep:
        page = const _SitePreparationScreen();
        break;
      case ClientPortalHubKind.demolition:
        page = const _DemolitionScreen();
        break;
      case ClientPortalHubKind.inspection:
        page = const _SiteInspectionScreen();
        break;
    }
    _pushPortalSection(page, refreshOnReturn: refreshOnReturn);
  }

  List<ClientPortalHubItem> get _visiblePortalSections {
    final items = buildClientPortalHubItems(
      _docLibrary,
      includeKyc: _canSeeKyc && !_legacyProjectFallback,
      role: _viewerRole,
      erpReceipts: _erpReceipts,
      erpOfficeDocuments: _erpOfficeDocuments,
    );
    return _legacyProjectFallback ? legacyProjectHubItems(items) : items;
  }
}

// ── Shared chrome ───────────────────────────────────────────────────────────

class _ErrorState extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _ErrorState({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final shown = situationError(
      message,
      fallback: 'Could not open this section. Please try again.',
    );
    final offline = isOfflineUserMessage(shown);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(
              offline ? Icons.wifi_off_rounded : Icons.info_outline_rounded,
              size: 56,
              color: AppTheme.getTextSecondary(context),
            ),
            const SizedBox(height: 16),
            Text(
              shown,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.w800,
                height: 1.35,
                color: AppTheme.getTextPrimary(context),
              ),
            ),
            const SizedBox(height: 20),
            ElevatedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh),
              label: const Text('Retry'),
              style: ElevatedButton.styleFrom(backgroundColor: AppTheme.navy),
            ),
          ],
        ),
      ),
    );
  }
}

class _NoProjectState extends StatelessWidget {
  const _NoProjectState();

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(28),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.home_work_outlined,
                size: 72,
                color: AppTheme.getPrimaryColor(context).withOpacity(0.45)),
            const SizedBox(height: 20),
            Text(
              'No project linked',
              style: TextStyle(
                fontSize: 20,
                fontWeight: FontWeight.w800,
                color: AppTheme.getTextPrimary(context),
              ),
            ),
            const SizedBox(height: 10),
            Text(
              'Your account is not linked to a project yet. Please contact buildAhome support.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 15,
                height: 1.4,
                color: AppTheme.getTextSecondary(context),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _TutorialBanner extends StatelessWidget {
  final VoidCallback onComplete;
  const _TutorialBanner({required this.onComplete});

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: const LinearGradient(
          colors: [AppTheme.primaryColorConstDark, AppTheme.navySoft],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          const Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'New here?',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w800,
                    fontSize: 15,
                  ),
                ),
                SizedBox(height: 4),
                Text(
                  'Mark the welcome tour as done when you are ready.',
                  style: TextStyle(color: Color(0xFFE4D4F7), fontSize: 12.5),
                ),
              ],
            ),
          ),
          const SizedBox(width: 10),
          TextButton(
            onPressed: onComplete,
            style: TextButton.styleFrom(
              backgroundColor: AppTheme.darkBackgroundSecondary,
              foregroundColor: AppTheme.darkTextPrimary,
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(10),
              ),
            ),
            child: const Text(
              'Got it',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
          ),
        ],
      ),
    );
  }
}

class _PortalScaffold extends StatelessWidget {
  final String title;
  final Widget body;
  final List<Widget>? actions;

  const _PortalScaffold({
    required this.title,
    required this.body,
    this.actions,
  });

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppTheme.getBackgroundPrimary(context),
      appBar: AppBar(
        backgroundColor: AppTheme.getBackgroundSecondary(context),
        foregroundColor: AppTheme.darkTextPrimary,
        elevation: 0,
        title: Text(
          title,
          style: TextStyle(
            color: AppTheme.darkTextPrimary,
            fontSize: 17,
            fontWeight: FontWeight.w800,
          ),
        ),
        actions: actions,
      ),
      body: SafeArea(child: body),
    );
  }
}

Future<void> _openDocumentInApp(
  BuildContext context,
  String? url, {
  String title = 'Document',
}) async {
  final trimmed = url?.trim() ?? '';
  if (trimmed.isEmpty) {
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(content: Text('Document not available yet')),
    );
    return;
  }
  final resolved = trimmed.startsWith('http')
      ? trimmed
      : ClientPortalService().serveUrl(trimmed);
  await openSharedDocument(
    context,
    url: resolved,
    fileName: title,
    clientMode: true,
    forceInApp: true,
  );
}

Widget _emptyDocHint(BuildContext context, String label) {
  return Container(
    width: double.infinity,
    padding: const EdgeInsets.all(18),
    decoration: BoxDecoration(
      color: AppTheme.darkBackgroundSecondary,
      borderRadius: BorderRadius.circular(14),
      border: Border.all(color: AppTheme.border),
    ),
    child: Column(
      children: [
        Icon(Icons.insert_drive_file_outlined,
            size: 36, color: AppTheme.getTextSecondary(context)),
        const SizedBox(height: 8),
        Text(
          '$label not uploaded yet',
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: AppTheme.getTextSecondary(context),
          ),
        ),
      ],
    ),
  );
}

Widget _docTile(
  BuildContext context, {
  required String title,
  String? url,
  IconData icon = Icons.description_outlined,
}) {
  final available = url != null && url.trim().isNotEmpty;
  return ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
    shape: RoundedRectangleBorder(
      borderRadius: BorderRadius.circular(12),
      side: BorderSide(color: AppTheme.border),
    ),
    tileColor: AppTheme.darkBackgroundSecondary,
    leading: Container(
      width: 40,
      height: 40,
      decoration: BoxDecoration(
        color: available ? const Color(0xFF143028) : const Color(0xFF2A2A2D),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Icon(
        icon,
        color: available ? const Color(0xFF34D399) : AppTheme.mutedGrey,
        size: 20,
      ),
    ),
    title: Text(
      title,
      style: TextStyle(
        fontWeight: FontWeight.w700,
        fontSize: 14,
        color: available ? AppTheme.darkTextPrimary : AppTheme.mutedGrey,
      ),
    ),
    subtitle: Text(
      available ? 'Tap to open' : 'Not available yet',
      style: const TextStyle(fontSize: 12),
    ),
    trailing: Icon(
      available ? Icons.visibility_outlined : Icons.lock_outline,
      size: 18,
      color: AppTheme.mutedGrey,
    ),
    onTap: available
        ? () => _openDocumentInApp(context, url, title: title)
        : null,
  );
}

// ── 1. KYC & Documents (checklist only) ─────────────────────────────────────

class _DocumentsKycScreen extends StatefulWidget {
  const _DocumentsKycScreen();

  @override
  State<_DocumentsKycScreen> createState() => _DocumentsKycScreenState();
}

class _DocumentsKycScreenState extends State<_DocumentsKycScreen> {
  final _portal = ClientPortalService();

  bool _loading = true;
  bool _saving = false;
  String? _error;
  Map<String, dynamic> _data = {};
  List _kycDocs = [];
  List _docTypes = [];

  @override
  void initState() {
    super.initState();
    _load();
  }

  String _labelForDocKey(String key) {
    switch (key) {
      case 'aadhar':
        return 'Aadhaar';
      case 'pan_card':
        return 'PAN card';
      case 'sale_deed':
        return 'Sale Deed';
      case 'ec':
        return 'EC';
      case 'khata':
        return 'Khata';
      case 'tax_receipt':
        return 'Tax Receipt';
      case 'layout_plan':
        return 'Layout Plan';
      default:
        return key
            .split('_')
            .map((p) => p.isEmpty ? p : '${p[0].toUpperCase()}${p.substring(1)}')
            .join(' ');
    }
  }

  bool _isCustomDocKey(String key) => key.trim().toLowerCase() == 'custom';

  String _docKeyOf(dynamic raw) {
    if (raw is Map) {
      return (raw['key'] ?? raw['doc_key'] ?? '').toString();
    }
    return raw?.toString() ?? '';
  }

  List _withoutCustomTypes(List docTypes) {
    return docTypes
        .where((raw) => !_isCustomDocKey(_docKeyOf(raw)))
        .toList();
  }

  Map<String, dynamic> _customConfig() {
    final raw = _data['custom_documents'];
    if (raw is Map) return Map<String, dynamic>.from(raw);
    return const {};
  }

  List<String> _customAcceptedExtensions() {
    final raw = _customConfig()['accepted_types'];
    if (raw is List && raw.isNotEmpty) {
      return raw
          .map((e) => e.toString().trim().toLowerCase().replaceFirst('.', ''))
          .where((e) => e.isNotEmpty)
          .toList();
    }
    return const ['pdf', 'png', 'jpg', 'jpeg', 'doc', 'docx'];
  }

  int _customMaxSizeMb() {
    final raw = _customConfig()['max_size_mb'];
    if (raw is num && raw > 0) return raw.round();
    final parsed = int.tryParse(raw?.toString() ?? '');
    if (parsed != null && parsed > 0) return parsed;
    return 225;
  }

  void _applyDocumentsData(
    Map<String, dynamic> data, {
    bool stopLoading = true,
    bool merge = false,
  }) {
    final resolved =
        merge ? <String, dynamic>{..._data, ...data} : Map<String, dynamic>.from(data);

    final existing = resolved['existing'] is List
        ? List.from(resolved['existing'] as List)
        : (resolved['client_kyc_documents'] is List
            ? List.from(resolved['client_kyc_documents'] as List)
            : _kycDocs);

    final uploaded = resolved['uploaded_types'] is List
        ? List.from(resolved['uploaded_types'] as List)
        : (_data['uploaded_types'] is List
            ? List.from(_data['uploaded_types'] as List)
            : <dynamic>[]);

    final mandatory = resolved['mandatory_docs'] is List
        ? List.from(resolved['mandatory_docs'] as List)
        : <dynamic>[];

    List docTypes;
    if (resolved['document_types'] is List &&
        (resolved['document_types'] as List).isNotEmpty) {
      docTypes = List.from(resolved['document_types'] as List);
    } else if (_docTypes.isNotEmpty) {
      docTypes = _docTypes;
    } else {
      docTypes = mandatory
          .map((e) => e.toString())
          .where((k) => k.isNotEmpty && !_isCustomDocKey(k))
          .map((k) => {'key': k, 'label': _labelForDocKey(k)})
          .toList();
    }

    setState(() {
      if (stopLoading) _loading = false;
      _error = null;
      _data = resolved;
      _kycDocs = existing;
      _docTypes = _withoutCustomTypes(docTypes);
      _data['uploaded_types'] = uploaded;
    });
  }

  Future<void> _load({bool showLoader = true}) async {
    if (showLoader) {
      setState(() {
        _loading = true;
        _error = null;
      });
    }
    try {
      final result = await _portal.getDocuments();
      if (!mounted) return;
      _applyDocumentsData(_portal.sectionOf(result));
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        if (showLoader || _data.isEmpty) {
          _error = userFacingError(e);
        }
      });
    }
  }

  Future<void> _upload(String docKey) async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['pdf', 'jpg', 'jpeg', 'png', 'webp'],
      withData: false,
    );
    if (picked == null || picked.files.isEmpty) return;
    final path = picked.files.first.path;
    if (path == null) return;

    setState(() => _saving = true);
    try {
      final result = await _portal.uploadDocument(
        docKey: docKey,
        file: File(path),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result['message']?.toString() ?? 'Uploaded successfully',
          ),
        ),
      );
      // Prefer updated section from response when present.
      if (result['section'] is Map) {
        _applyDocumentsData(
          Map<String, dynamic>.from(result['section'] as Map),
          stopLoading: false,
          merge: true,
        );
      } else {
        await _load(showLoader: false);
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(userFacingError(e)),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  void _openUploaded(String label, KycDocumentRecord record) {
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => ClientPortalKycDocumentScreen(
          label: label,
          record: record,
          onReplace: () => _upload(record.docKey),
        ),
      ),
    ).then((_) {
      if (mounted) _load(showLoader: false);
    });
  }

  Future<bool> _uploadCustom(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Please enter a document name before uploading.'),
        ),
      );
      return false;
    }

    final maxMb = _customMaxSizeMb();
    final maxBytes = maxMb * 1024 * 1024;
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: _customAcceptedExtensions(),
      allowMultiple: true,
      withData: false,
    );
    if (picked == null || picked.files.isEmpty) return false;

    final files = <File>[];
    for (final file in picked.files) {
      if (file.size > maxBytes) {
        if (!mounted) return false;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text('"${file.name}" exceeds the ${maxMb}MB limit.'),
            backgroundColor: Colors.red,
          ),
        );
        return false;
      }
      final path = file.path;
      if (path == null || path.isEmpty) continue;
      files.add(File(path));
    }
    if (files.isEmpty) return false;

    setState(() => _saving = true);
    try {
      final result = await _portal.uploadCustomDocuments(
        customDocName: trimmed,
        files: files,
      );
      if (!mounted) return false;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result['message']?.toString() ?? 'Uploaded successfully',
          ),
        ),
      );
      if (result['section'] is Map) {
        _applyDocumentsData(
          Map<String, dynamic>.from(result['section'] as Map),
          stopLoading: false,
          merge: true,
        );
      }
      await _load(showLoader: false);
      return true;
    } catch (e) {
      if (!mounted) return false;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(userFacingError(e)),
          backgroundColor: Colors.red,
        ),
      );
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<bool> _deleteCustom(KycDocumentRecord record) async {
    setState(() => _saving = true);
    try {
      final raw = record.raw;
      final result = await _portal.deleteCustomDocument(
        id: record.id,
        filename: record.filename,
        customDocName: record.customLabel,
        index: (raw['index'] ?? raw['file_index'])?.toString(),
        path: (raw['path'] ?? raw['storage_path'] ?? raw['file'])?.toString(),
        url: (raw['view_url'] ??
                raw['download_url'] ??
                raw['url'] ??
                raw['file_url'])
            ?.toString(),
      );
      if (!mounted) return false;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result['message']?.toString() ?? 'Document removed',
          ),
        ),
      );
      await _load(showLoader: false);
      return true;
    } catch (e) {
      if (!mounted) return false;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(userFacingError(e)),
          backgroundColor: Colors.red,
        ),
      );
      return false;
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final body = _loading
        ? const SkeletonListLoader(cardCount: 4)
        : _error != null
            ? _ErrorState(message: _error!, onRetry: () => _load())
            : ClientPortalKycChecklist(
                data: _data,
                docTypes: _docTypes,
                kycDocs: _kycDocs,
                saving: _saving,
                onUpload: _upload,
                onUploadCustom: _uploadCustom,
                onDeleteCustom: _deleteCustom,
                onOpenUploaded: _openUploaded,
              );

    return _PortalScaffold(
      title: 'KYC & Documents',
      body: body,
    );
  }
}

// ── 3. Floor plan & elevation ───────────────────────────────────────────────

class _FloorPlanElevationScreen extends StatefulWidget {
  const _FloorPlanElevationScreen();

  @override
  State<_FloorPlanElevationScreen> createState() =>
      _FloorPlanElevationScreenState();
}

class _FloorPlanElevationScreenState extends State<_FloorPlanElevationScreen> {
  final _portal = ClientPortalService();
  bool _loading = true;
  String? _error;
  Map<String, dynamic> _data = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _portal.getFloorPlanElevation();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _data = _portal.sectionOf(result);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = userFacingError(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = _data['final_status']?.toString() ??
        (_data['finalize_elevation_completed'] == true ? 'finalized' : 'pending');
    return _PortalScaffold(
      title: 'Floor Plan & Elevation',
      actions: [
        IconButton(onPressed: _load, icon: const Icon(Icons.refresh_rounded)),
      ],
      body: _loading
          ? const SkeletonListLoader(cardCount: 3)
          : _error != null
              ? _ErrorState(message: _error!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    Container(
                      padding: const EdgeInsets.all(14),
                      decoration: BoxDecoration(
                        color: status == 'finalized'
                            ? const Color(0xFF143028)
                            : const Color(0xFF2A2112),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            status == 'finalized'
                                ? Icons.verified_rounded
                                : Icons.hourglass_bottom_rounded,
                            color: status == 'finalized'
                                ? const Color(0xFF34D399)
                                : const Color(0xFFFBBF24),
                          ),
                          const SizedBox(width: 10),
                          Text(
                            status == 'finalized'
                                ? 'Elevation finalized'
                                : 'Drawings in progress',
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              color: AppTheme.darkTextPrimary,
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    _docTile(context,
                        title: 'Floor plan',
                        url: _data['floor_plan_url']?.toString(),
                        icon: Icons.map_outlined),
                    const SizedBox(height: 8),
                    _docTile(context,
                        title: 'Elevation',
                        url: _data['elevation_url']?.toString(),
                        icon: Icons.apartment_outlined),
                    const SizedBox(height: 8),
                    _docTile(context,
                        title: 'Framing drawing',
                        url: _data['framing_drawing_url']?.toString(),
                        icon: Icons.grid_on_outlined),
                  ],
                ),
    );
  }
}

// ── 4. Design element ───────────────────────────────────────────────────────

class _DesignElementScreen extends StatefulWidget {
  const _DesignElementScreen();

  @override
  State<_DesignElementScreen> createState() => _DesignElementScreenState();
}

class _DesignElementScreenState extends State<_DesignElementScreen> {
  final _portal = ClientPortalService();
  bool _loading = true;
  String? _error;
  Map<String, dynamic> _data = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _portal.getDesignElement();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _data = _portal.sectionOf(result);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = userFacingError(e);
      });
    }
  }

  List _asList(dynamic value) => value is List ? List.from(value) : [];

  Widget _docGroup(String title, List items) {
    if (items.isEmpty) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title,
                style: TextStyle(
                    fontWeight: FontWeight.w800, color: AppTheme.darkTextPrimary)),
            const SizedBox(height: 8),
            _emptyDocHint(context, title),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style: TextStyle(
                  fontWeight: FontWeight.w800, color: AppTheme.darkTextPrimary)),
          const SizedBox(height: 8),
          ...items.map((raw) {
            final doc = raw is Map
                ? Map<String, dynamic>.from(raw)
                : <String, dynamic>{'url': raw.toString()};
            final label = doc['name']?.toString() ??
                doc['title']?.toString() ??
                doc['label']?.toString() ??
                doc['document_label']?.toString() ??
                title;
            final url = doc['view_url']?.toString() ??
                doc['download_url']?.toString() ??
                doc['url']?.toString() ??
                doc['file_url']?.toString();
            return Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: _docTile(context, title: label, url: url),
            );
          }),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _PortalScaffold(
      title: 'Design Elements',
      actions: [
        IconButton(onPressed: _load, icon: const Icon(Icons.refresh_rounded)),
      ],
      body: _loading
          ? const SkeletonListLoader(cardCount: 3)
          : _error != null
              ? _ErrorState(message: _error!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    _docGroup('Vastu design',
                        _asList(_data['vastu_design_docs'])),
                    _docGroup(
                        'Elevation references',
                        _asList(_data['elevation_reference_design_docs'])),
                    _docGroup(
                        'Bylaws', _asList(_data['bylaws_design_docs'])),
                  ],
                ),
    );
  }
}

// ── 5. Site preparation ─────────────────────────────────────────────────────

class _SitePreparationScreen extends StatefulWidget {
  const _SitePreparationScreen();

  @override
  State<_SitePreparationScreen> createState() => _SitePreparationScreenState();
}

class _SitePreparationScreenState extends State<_SitePreparationScreen> {
  final _portal = ClientPortalService();
  bool _loading = true;
  bool _saving = false;
  String? _error;
  bool? _demolitionRequired;
  bool? _borewellRequired;
  bool _readonly = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _portal.getSitePreparation();
      final data = _portal.sectionOf(result);
      if (!mounted) return;
      setState(() {
        _loading = false;
        _demolitionRequired = _asBool(data['demolition_required']);
        _borewellRequired = _asBool(data['borewell_required']);
        _readonly = data['readonly'] == true ||
            data['questionnaire_readonly'] == true;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = userFacingError(e);
      });
    }
  }

  bool? _asBool(dynamic value) {
    if (value == null) return null;
    if (value is bool) return value;
    final s = value.toString().toLowerCase();
    if (s == 'true' || s == '1' || s == 'yes') return true;
    if (s == 'false' || s == '0' || s == 'no') return false;
    return null;
  }

  Future<void> _save() async {
    if (_demolitionRequired == null || _borewellRequired == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please answer both questions')),
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final result = await _portal.saveSitePreparation(
        demolitionRequired: _demolitionRequired!,
        borewellRequired: _borewellRequired!,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result['message']?.toString() ?? 'Questionnaire saved',
          ),
        ),
      );
      await _load();
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(userFacingError(e)),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _defer() async {
    setState(() => _saving = true);
    try {
      await _portal.deferSitePreparation();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Questionnaire deferred')),
      );
      Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(userFacingError(e)),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Widget _yesNo(String label, bool? value, ValueChanged<bool?> onChanged) {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.darkBackgroundSecondary,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label,
              style: TextStyle(
                  fontWeight: FontWeight.w700, color: AppTheme.darkTextPrimary)),
          const SizedBox(height: 8),
          Row(
            children: [
              ChoiceChip(
                label: const Text('Yes'),
                selected: value == true,
                onSelected: _readonly ? null : (_) => onChanged(true),
                selectedColor: const Color(0xFF3A2A55),
                labelStyle: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: value == true ? AppTheme.darkTextPrimary : AppTheme.mutedGrey,
                ),
              ),
              const SizedBox(width: 8),
              ChoiceChip(
                label: const Text('No'),
                selected: value == false,
                onSelected: _readonly ? null : (_) => onChanged(false),
                selectedColor: const Color(0xFF3A2A55),
                labelStyle: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: value == false ? AppTheme.darkTextPrimary : AppTheme.mutedGrey,
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return _PortalScaffold(
      title: 'Site Preparation',
      body: _loading
          ? const SkeletonListLoader(cardCount: 3)
          : _error != null
              ? _ErrorState(message: _error!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    Text(
                      _readonly
                          ? 'Your answers are locked. Contact support to change them.'
                          : 'Tell us what your site needs before we start.',
                      style: TextStyle(
                        color: AppTheme.getTextSecondary(context),
                        fontSize: 13.5,
                      ),
                    ),
                    const SizedBox(height: 16),
                    _yesNo(
                      'Is demolition required?',
                      _demolitionRequired,
                      (v) => setState(() => _demolitionRequired = v),
                    ),
                    _yesNo(
                      'Is a borewell required?',
                      _borewellRequired,
                      (v) => setState(() => _borewellRequired = v),
                    ),
                    if (!_readonly) ...[
                      const SizedBox(height: 8),
                      ElevatedButton(
                        onPressed: _saving ? null : _save,
                        style: ElevatedButton.styleFrom(
                          backgroundColor: AppTheme.navy,
                          foregroundColor: Colors.white,
                          minimumSize: const Size.fromHeight(48),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                        child: Text(_saving ? 'Saving…' : 'Save answers'),
                      ),
                      const SizedBox(height: 8),
                      TextButton(
                        onPressed: _saving ? null : _defer,
                        child: const Text('I will answer later'),
                      ),
                    ],
                  ],
                ),
    );
  }
}

// ── 6. Demolition ───────────────────────────────────────────────────────────

class _DemolitionScreen extends StatefulWidget {
  const _DemolitionScreen();

  @override
  State<_DemolitionScreen> createState() => _DemolitionScreenState();
}

class _DemolitionScreenState extends State<_DemolitionScreen> {
  final _portal = ClientPortalService();
  final _commentCtrl = TextEditingController();

  bool _loading = true;
  bool _saving = false;
  String? _error;
  bool _required = false;
  DateTime? _completionDate;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _commentCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _portal.getDemolition();
      final data = _portal.sectionOf(result);
      final dateRaw = data['demolition_completion_date']?.toString();
      DateTime? parsed;
      if (dateRaw != null && dateRaw.isNotEmpty) {
        parsed = DateTime.tryParse(dateRaw);
      }
      if (!mounted) return;
      final reqRaw = data['demolition_required']?.toString().toLowerCase();
      setState(() {
        _loading = false;
        _required = data['demolition_required'] == true ||
            reqRaw == 'true' ||
            reqRaw == 'yes' ||
            reqRaw == '1';
        _completionDate = parsed;
        _commentCtrl.text = data['demolition_comment']?.toString() ?? '';
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = userFacingError(e);
      });
    }
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _completionDate ?? DateTime.now().add(const Duration(days: 7)),
      firstDate: DateTime.now().subtract(const Duration(days: 30)),
      lastDate: DateTime.now().add(const Duration(days: 365 * 2)),
    );
    if (picked != null) setState(() => _completionDate = picked);
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    try {
      await _portal.saveDemolition(
        demolitionRequired: _required,
        completionDate: _completionDate == null
            ? null
            : DateFormat('yyyy-MM-dd').format(_completionDate!),
        comment: _commentCtrl.text.trim(),
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Demolition details saved')),
      );
      Navigator.pop(context);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(userFacingError(e)),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return _PortalScaffold(
      title: 'Demolition',
      body: _loading
          ? const SkeletonListLoader(cardCount: 3)
          : _error != null
              ? _ErrorState(message: _error!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    SwitchListTile.adaptive(
                      value: _required,
                      onChanged: (v) => setState(() => _required = v),
                      title: Text(
                        'Demolition required',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppTheme.darkTextPrimary,
                        ),
                      ),
                      activeColor: AppTheme.darkTextPrimary,
                      contentPadding: EdgeInsets.zero,
                    ),
                    const SizedBox(height: 8),
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(
                        'Completion date',
                        style: TextStyle(
                          fontWeight: FontWeight.w700,
                          color: AppTheme.darkTextPrimary,
                        ),
                      ),
                      subtitle: Text(
                        _completionDate == null
                            ? 'Not set'
                            : DateFormat('dd MMM yyyy').format(_completionDate!),
                      ),
                      trailing: const Icon(Icons.calendar_today_outlined),
                      onTap: _pickDate,
                    ),
                    const SizedBox(height: 8),
                    TextField(
                      controller: _commentCtrl,
                      maxLines: 4,
                      decoration: InputDecoration(
                        labelText: 'Comment',
                        filled: true,
                        fillColor: AppTheme.darkBackgroundPrimaryLight,
                        border: OutlineInputBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                    ),
                    const SizedBox(height: 16),
                    ElevatedButton(
                      onPressed: _saving ? null : _save,
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.navy,
                        foregroundColor: Colors.white,
                        minimumSize: const Size.fromHeight(48),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12),
                        ),
                      ),
                      child: Text(_saving ? 'Saving…' : 'Save'),
                    ),
                  ],
                ),
    );
  }
}

// ── 7. Site inspection ──────────────────────────────────────────────────────

class _SiteInspectionScreen extends StatefulWidget {
  const _SiteInspectionScreen();

  @override
  State<_SiteInspectionScreen> createState() => _SiteInspectionScreenState();
}

class _SiteInspectionScreenState extends State<_SiteInspectionScreen> {
  final _portal = ClientPortalService();
  final _virtualCtrl = TextEditingController();

  bool _loading = true;
  bool _saving = false;
  String? _error;
  Map<String, dynamic> _data = {};

  String _presenceType = 'at_site';
  bool _siteCleaned = false;
  File? _proofFile;

  final List<_SlotDraft> _slots = [
    _SlotDraft(),
    _SlotDraft(),
    _SlotDraft(),
  ];

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _virtualCtrl.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _portal.getSiteInspection();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _data = _portal.sectionOf(result);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = userFacingError(e);
      });
    }
  }

  Future<void> _pickSlotDate(int index) async {
    final min = DateTime.now().add(const Duration(hours: 48));
    final picked = await showDatePicker(
      context: context,
      initialDate: min,
      firstDate: DateTime(min.year, min.month, min.day),
      lastDate: DateTime.now().add(const Duration(days: 120)),
    );
    if (picked != null) setState(() => _slots[index].date = picked);
  }

  Future<void> _pickProof() async {
    final picked = await FilePicker.platform.pickFiles(
      type: FileType.custom,
      allowedExtensions: ['jpg', 'jpeg', 'png', 'webp', 'pdf'],
    );
    if (picked == null || picked.files.isEmpty) return;
    final path = picked.files.first.path;
    if (path == null) return;
    setState(() => _proofFile = File(path));
  }

  Future<void> _submit() async {
    for (final slot in _slots) {
      if (slot.date == null || slot.period == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Please choose 3 complete slots')),
        );
        return;
      }
    }

    final keys = _slots
        .map((s) =>
            '${DateFormat('yyyy-MM-dd').format(s.date!)}|${s.period}')
        .toSet();
    if (keys.length != 3) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('All 3 slots must be unique')),
      );
      return;
    }

    final min = DateTime.now().add(const Duration(hours: 48));
    for (final slot in _slots) {
      if (slot.date!.isBefore(DateTime(min.year, min.month, min.day))) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text('Slots must be at least 48 hours ahead')),
        );
        return;
      }
    }

    if (_presenceType == 'virtually' && _virtualCtrl.text.trim().isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
            content: Text('Add virtual meeting details (Zoom / Meet link)')),
      );
      return;
    }

    if (!_siteCleaned) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please confirm the site is cleaned')),
      );
      return;
    }

    setState(() => _saving = true);
    try {
      final result = await _portal.submitSiteInspection(
        presenceType: _presenceType,
        virtualConnectionDetails: _virtualCtrl.text.trim(),
        slot1Date: DateFormat('yyyy-MM-dd').format(_slots[0].date!),
        slot1Period: _slots[0].period!,
        slot2Date: DateFormat('yyyy-MM-dd').format(_slots[1].date!),
        slot2Period: _slots[1].period!,
        slot3Date: DateFormat('yyyy-MM-dd').format(_slots[2].date!),
        slot3Period: _slots[2].period!,
        siteCleanedConfirmed: _siteCleaned,
        siteCleanedProof: _proofFile,
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            result['message']?.toString() ??
                'Site inspection request submitted',
          ),
        ),
      );
      if (result['section'] is Map) {
        setState(() {
          _data = Map<String, dynamic>.from(result['section'] as Map);
        });
      } else {
        await _load();
      }
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(userFacingError(e)),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final canSubmit = _data['can_submit'] == true;
    final accepted = _data['accepted_slot'];
    final booking = _data['site_inspection_booking'] is Map
        ? Map<String, dynamic>.from(_data['site_inspection_booking'] as Map)
        : (_data['booking'] is Map
            ? Map<String, dynamic>.from(_data['booking'] as Map)
            : <String, dynamic>{});

    return DefaultTabController(
      length: 2,
      child: Scaffold(
        backgroundColor: AppTheme.getBackgroundPrimary(context),
        appBar: AppBar(
          backgroundColor: AppTheme.getBackgroundSecondary(context),
          foregroundColor: AppTheme.darkTextPrimary,
          elevation: 0,
          title: Text(
            'Site Inspection',
            style: TextStyle(
              color: AppTheme.darkTextPrimary,
              fontSize: 17,
              fontWeight: FontWeight.w800,
            ),
          ),
          actions: [
            IconButton(onPressed: _load, icon: const Icon(Icons.refresh_rounded)),
          ],
          bottom: TabBar(
            labelColor: AppTheme.darkTextPrimary,
            unselectedLabelColor: AppTheme.mutedGrey,
            indicatorColor: AppTheme.navy,
            tabs: [
              Tab(text: 'My Reports'),
              Tab(text: 'Book Slot'),
            ],
          ),
        ),
        body: _loading
            ? const SkeletonListLoader(cardCount: 4)
            : _error != null
                ? _ErrorState(message: _error!, onRetry: _load)
                : TabBarView(
                    children: [
                      _SiteInspectionReportsTab(data: _data),
                      _SiteInspectionBookSlotTab(
                        data: _data,
                        canSubmit: canSubmit,
                        accepted: accepted,
                        booking: booking,
                        presenceType: _presenceType,
                        virtualCtrl: _virtualCtrl,
                        slots: _slots,
                        siteCleaned: _siteCleaned,
                        proofFile: _proofFile,
                        saving: _saving,
                        onPresenceChanged: (v) => setState(() => _presenceType = v),
                        onSiteCleanedChanged: (v) => setState(() => _siteCleaned = v),
                        onProofPicked: _pickProof,
                        onPickSlotDate: _pickSlotDate,
                        onSlotPeriodChanged: (index, period) =>
                            setState(() => _slots[index].period = period),
                        onSubmit: _submit,
                      ),
                    ],
                  ),
      ),
    );
  }
}

class _SiteInspectionReportsTab extends StatelessWidget {
  final Map<String, dynamic> data;

  const _SiteInspectionReportsTab({required this.data});

  @override
  Widget build(BuildContext context) {
    return ClientJourneyDocumentsScreen(
      title: 'Inspection Reports',
      journeyKey: ClientJourneyKeys.inspection,
      clientMode: true,
      embedded: true,
      legacyReportUrl: data['site_inspection_report_url']?.toString() ??
          data['inspection_report_url']?.toString(),
      legacyProofUrl: data['site_cleaned_proof_url']?.toString(),
    );
  }
}

class _SiteInspectionBookSlotTab extends StatelessWidget {
  final Map<String, dynamic> data;
  final bool canSubmit;
  final dynamic accepted;
  final Map<String, dynamic> booking;
  final String presenceType;
  final TextEditingController virtualCtrl;
  final List<_SlotDraft> slots;
  final bool siteCleaned;
  final File? proofFile;
  final bool saving;
  final ValueChanged<String> onPresenceChanged;
  final ValueChanged<bool> onSiteCleanedChanged;
  final VoidCallback onProofPicked;
  final Future<void> Function(int index) onPickSlotDate;
  final void Function(int index, String period) onSlotPeriodChanged;
  final Future<void> Function() onSubmit;

  const _SiteInspectionBookSlotTab({
    required this.data,
    required this.canSubmit,
    required this.accepted,
    required this.booking,
    required this.presenceType,
    required this.virtualCtrl,
    required this.slots,
    required this.siteCleaned,
    required this.proofFile,
    required this.saving,
    required this.onPresenceChanged,
    required this.onSiteCleanedChanged,
    required this.onProofPicked,
    required this.onPickSlotDate,
    required this.onSlotPeriodChanged,
    required this.onSubmit,
  });

  @override
  Widget build(BuildContext context) {
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        const ClientPortalScreenHeader(
          title: 'Book a site inspection',
          subtitle: 'Choose 3 unique slots at least 48 hours from now',
        ),
        const SizedBox(height: 14),
        if (accepted != null) ...[
          Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: const Color(0xFF143028),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Text(
              'Accepted slot: $accepted',
              style: const TextStyle(
                fontWeight: FontWeight.w700,
                color: Color(0xFF34D399),
              ),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (booking.isNotEmpty) ...[
          Text(
            'Current booking',
            style: TextStyle(
              fontWeight: FontWeight.w800,
              color: AppTheme.darkTextPrimary,
            ),
          ),
          const SizedBox(height: 8),
          ...[
            if (booking['presence_type'] != null)
              'Presence: ${booking['presence_type']}',
            if (booking['slot1_display'] != null)
              'Slot 1: ${booking['slot1_display']}',
            if (booking['slot2_display'] != null)
              'Slot 2: ${booking['slot2_display']}',
            if (booking['slot3_display'] != null)
              'Slot 3: ${booking['slot3_display']}',
          ].map((line) => Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  line,
                  style: TextStyle(
                    fontSize: 13,
                    color: AppTheme.getTextSecondary(context),
                  ),
                ),
              )),
          if (booking['slot1_display'] == null)
            ...booking.entries
                .where((e) =>
                    e.value != null && e.value.toString().trim().isNotEmpty)
                .take(6)
                .map((e) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: Text(
                        '${e.key}: ${e.value}',
                        style: TextStyle(
                          fontSize: 13,
                          color: AppTheme.getTextSecondary(context),
                        ),
                      ),
                    )),
          const SizedBox(height: 12),
        ],
        if (canSubmit) ...[
          Row(
            children: [
              Expanded(
                child: ChoiceChip(
                  label: const Center(child: Text('At site')),
                  selected: presenceType == 'at_site',
                  onSelected: (_) => onPresenceChanged('at_site'),
                  selectedColor: const Color(0xFF3A2A55),
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: ChoiceChip(
                  label: const Center(child: Text('Virtually')),
                  selected: presenceType == 'virtually',
                  onSelected: (_) => onPresenceChanged('virtually'),
                  selectedColor: const Color(0xFF3A2A55),
                ),
              ),
            ],
          ),
          if (presenceType == 'virtually') ...[
            const SizedBox(height: 12),
            TextField(
              controller: virtualCtrl,
              decoration: InputDecoration(
                labelText: 'Virtual connection details',
                hintText: 'Zoom / Google Meet link',
                filled: true,
                fillColor: AppTheme.darkBackgroundPrimaryLight,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ],
          const SizedBox(height: 16),
          ...List.generate(3, (i) {
            final slot = slots[i];
            return Container(
              margin: const EdgeInsets.only(bottom: 10),
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.darkBackgroundSecondary,
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: AppTheme.border),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'Slot ${i + 1}',
                    style: TextStyle(
                      fontWeight: FontWeight.w800,
                      color: AppTheme.darkTextPrimary,
                    ),
                  ),
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    title: Text(
                      slot.date == null
                          ? 'Pick date'
                          : DateFormat('dd MMM yyyy').format(slot.date!),
                    ),
                    trailing: const Icon(Icons.calendar_today_outlined),
                    onTap: () => onPickSlotDate(i),
                  ),
                  Wrap(
                    spacing: 8,
                    children: [
                      for (final period in const [
                        {'key': 'morning', 'label': '10 AM'},
                        {'key': 'afternoon', 'label': '1 PM'},
                        {'key': 'evening', 'label': '4 PM'},
                      ])
                        ChoiceChip(
                          label: Text(period['label']!),
                          selected: slot.period == period['key'],
                          onSelected: (_) =>
                              onSlotPeriodChanged(i, period['key']!),
                          selectedColor: const Color(0xFF3A2A55),
                        ),
                    ],
                  ),
                ],
              ),
            );
          }),
          CheckboxListTile(
            value: siteCleaned,
            onChanged: (v) => onSiteCleanedChanged(v ?? false),
            contentPadding: EdgeInsets.zero,
            title: const Text(
              'I confirm the site is cleaned',
              style: TextStyle(fontWeight: FontWeight.w600),
            ),
            activeColor: AppTheme.darkTextPrimary,
            controlAffinity: ListTileControlAffinity.leading,
          ),
          OutlinedButton.icon(
            onPressed: onProofPicked,
            icon: const Icon(Icons.attach_file),
            label: Text(
              proofFile == null
                  ? 'Attach site cleaned proof'
                  : 'Proof attached',
            ),
          ),
          const SizedBox(height: 12),
          ElevatedButton(
            onPressed: saving ? null : onSubmit,
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.navy,
              foregroundColor: Colors.white,
              minimumSize: const Size.fromHeight(48),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: Text(saving ? 'Submitting…' : 'Submit booking'),
          ),
        ] else ...[
          const SizedBox(height: 16),
          Text(
            'A booking has already been submitted. You cannot resubmit.',
            style: TextStyle(
              color: AppTheme.getTextSecondary(context),
            ),
          ),
        ],
      ],
    );
  }
}

class _SlotDraft {
  DateTime? date;
  String? period;
}

// ── 8. All documents ────────────────────────────────────────────────────────

class _AllDocumentsScreen extends StatefulWidget {
  const _AllDocumentsScreen();

  @override
  State<_AllDocumentsScreen> createState() => _AllDocumentsScreenState();
}

class _AllDocumentsScreenState extends State<_AllDocumentsScreen> {
  final _portal = ClientPortalService();
  bool _loading = true;
  String? _error;
  Map<String, dynamic> _data = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final result = await _portal.getAllDocuments();
      if (!mounted) return;
      setState(() {
        _loading = false;
        _data = _portal.sectionOf(result);
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = userFacingError(e);
      });
    }
  }

  List<String> _urls(dynamic value) {
    if (value is List) {
      return value
          .map((e) {
            if (e is Map) {
              return (e['view_url'] ?? e['url'] ?? e['download_url'])
                      ?.toString()
                      .trim() ??
                  '';
            }
            return e?.toString().trim() ?? '';
          })
          .where((e) => e.isNotEmpty)
          .toList();
    }
    final single = value?.toString().trim() ?? '';
    return single.isEmpty ? <String>[] : [single];
  }

  Map<String, dynamic> get _docs {
    if (_data['documents'] is Map) {
      return Map<String, dynamic>.from(_data['documents'] as Map);
    }
    return _data;
  }

  @override
  Widget build(BuildContext context) {
    final docs = _docs;
    final proposalUrls = [
      ..._urls(docs['proposal_urls']),
      ..._urls(docs['proposal_url']),
    ];
    final paymentUrls = _urls(docs['payment_screenshot_urls'] ??
        docs['payment_screenshot_url']);
    final kyc = _data['client_kyc_documents'] is List
        ? List.from(_data['client_kyc_documents'] as List)
        : (_data['existing'] is List
            ? List.from(_data['existing'] as List)
            : []);

    return _PortalScaffold(
      title: 'All Documents',
      actions: [
        IconButton(onPressed: _load, icon: const Icon(Icons.refresh_rounded)),
      ],
      body: _loading
          ? const SkeletonListLoader(cardCount: 6)
          : _error != null
              ? _ErrorState(message: _error!, onRetry: _load)
              : ListView(
                  padding: const EdgeInsets.all(20),
                  children: [
                    if (proposalUrls.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _docTile(context, title: 'Proposal', url: null),
                      )
                    else
                      ...proposalUrls.asMap().entries.map((e) => Padding(
                            padding: const EdgeInsets.only(bottom: 8),
                            child: _docTile(
                              context,
                              title: proposalUrls.length == 1
                                  ? 'Proposal'
                                  : 'Proposal ${e.key + 1}',
                              url: e.value,
                            ),
                          )),
                    ...paymentUrls.asMap().entries.map((e) => Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _docTile(
                            context,
                            title: paymentUrls.length == 1
                                ? 'Payment screenshot'
                                : 'Payment screenshot ${e.key + 1}',
                            url: e.value,
                            icon: Icons.payments_outlined,
                          ),
                        )),
                    if (paymentUrls.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: _docTile(context,
                            title: 'Payment screenshot',
                            url: null,
                            icon: Icons.payments_outlined),
                      ),
                    ...[
                      {
                        'title': 'Costing sheet',
                        'url': docs['costing_sheet_url'],
                        'icon': Icons.calculate_outlined,
                      },
                      {
                        'title': 'Floor plan',
                        'url': docs['floor_plan_url'],
                        'icon': Icons.map_outlined,
                      },
                      {
                        'title': 'Elevation',
                        'url': docs['elevation_url'],
                        'icon': Icons.apartment_outlined,
                      },
                      // Area Statement is intentionally hidden from Client everywhere.
                      {
                        'title': 'Inspection report',
                        'url': docs['site_inspection_report_url'],
                        'icon': Icons.assignment_outlined,
                      },
                      {
                        'title': 'Agreement',
                        'url': docs['drafting_agreement_url'],
                        'icon': Icons.gavel_outlined,
                      },
                      {
                        'title': 'Soil test report',
                        'url': docs['soil_test_report_url'],
                        'icon': Icons.science_outlined,
                      },
                      {
                        'title': 'Framing drawing',
                        'url': docs['framing_drawing_url'],
                        'icon': Icons.grid_on_outlined,
                      },
                      {
                        'title': 'Booking form',
                        'url': docs['booking_form_url'],
                        'icon': Icons.edit_document,
                      },
                    ].map((entry) => Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _docTile(
                            context,
                            title: entry['title'] as String,
                            url: entry['url']?.toString(),
                            icon: entry['icon'] as IconData,
                          ),
                        )),
                    const SizedBox(height: 10),
                    Text(
                      'Client KYC',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        color: AppTheme.darkTextPrimary,
                      ),
                    ),
                    const SizedBox(height: 8),
                    if (kyc.isEmpty)
                      _emptyDocHint(context, 'KYC documents')
                    else
                      ...kyc.map((raw) {
                        final doc = raw is Map
                            ? Map<String, dynamic>.from(raw)
                            : <String, dynamic>{};
                        final title = doc['document_label']?.toString() ??
                            doc['document_type']?.toString() ??
                            doc['doc_type']?.toString() ??
                            doc['name']?.toString() ??
                            'KYC document';
                        final url = doc['view_url']?.toString() ??
                            doc['download_url']?.toString() ??
                            doc['url']?.toString() ??
                            doc['file_url']?.toString();
                        return Padding(
                          padding: const EdgeInsets.only(bottom: 8),
                          child: _docTile(context, title: title, url: url),
                        );
                      }),
                  ],
                ),
    );
  }
}
