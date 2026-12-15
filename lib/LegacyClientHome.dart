import 'dart:async';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:percent_indicator/linear_percent_indicator.dart';
import 'package:intl/intl.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:shimmer/shimmer.dart';

import 'AnimationHelper.dart';
import 'AdminDashboard.dart';
import 'Gallery.dart' hide AnimatedWidgetSlide, SlideDirection;
import 'Payments.dart' hide AnimatedWidgetSlide, SlideDirection;
import 'MyTasksScreen.dart';
import 'RequestDrawing.dart';
import 'SiteVisitReports.dart';
import 'SlotsScreen.dart';
import 'app_theme.dart';
import 'ClientPortalScreen.dart';
import 'ProjectSituationShell.dart';
import 'AddDailyUpdate.dart';
import 'AttendanceScreen.dart';
import 'Dpr.dart';
import 'Drawings.dart' show Documents;
import 'InspectionRequest.dart';
import 'NotesAndComments.dart';
import 'ProjectFocusScreen.dart';
import 'Scheduler.dart' hide AnimatedWidgetSlide, SlideDirection;
import 'TechnicalSpecsScreen.dart';
import 'TestReportsScreen.dart';
import 'UploadPaymentProofScreen.dart';
import 'VirtualTour.dart';
import 'approved_pos_screen.dart';
import 'chat_v1/chat_v1_app.dart';
import 'checklist_categories.dart';
import 'indents_screen.dart';
import 'mobile_live_test_screen.dart';
import 'notifcations.dart';
import 'project_picker.dart';
import 'stock_report.dart';
import 'work_orders_screen.dart';
import 'services/mobile_live_test_access.dart';
import 'services/app_logout.dart';
import 'widgets/notification_permission_banner.dart';
import 'services/notification_service.dart';
import 'services/push/notification_permission_controller.dart';
import 'services/push/push_notification_service.dart';
import 'services/data_provider.dart';
import 'services/client_home_greeting.dart';
import 'services/mobile_quick_actions.dart';
import 'services/mobile_quick_actions_service.dart';

class LegacyClientHome extends StatefulWidget {
  final bool fromAdminDashboard;

  LegacyClientHome({Key? key, this.fromAdminDashboard = false}) : super(key: key);

  @override
  LegacyClientHomeState createState() => LegacyClientHomeState();
}

class LegacyClientHomeState extends State<LegacyClientHome> {
  String displayName = 'My Home';

  @override
  void initState() {
    super.initState();
    _loadDisplayName();
    unawaited(NotificationService.instance.ensureHydrated());
    unawaited(NotificationService.instance.sync());
    unawaited(PushNotificationService.instance.markAppReady());
    unawaited(
      NotificationPermissionController.instance.promptOnClientHome(),
    );
  }

  _loadDisplayName() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    String loadedUsername = ' ';
    if (prefs.containsKey("client_name")) {
      loadedUsername = prefs.getString('client_name') ?? ' ';
    } else {
      loadedUsername = prefs.getString('username') ?? ' ';
    }

    String name = clientHomeGreetingLabel(
      projectName: prefs.getString('project_name'),
      projectNumber: prefs.getString('project_number') ??
          prefs.getString('project_code'),
      fallback: _getDisplayName(loadedUsername),
      emptyDefault: 'Your',
    );
    if (mounted) {
      setState(() {
        displayName = name;
      });
    }
  }

  String _getDisplayName(String username) {
    if (username.isEmpty || username == ' ') {
      return 'Your';
    }
    try {
      String name = username.split('-')[0].trim();
      return name.isNotEmpty ? name : username.trim();
    } catch (e) {
      return username.trim().isNotEmpty ? username.trim() : 'Your';
    }
  }

  @override
  Widget build(BuildContext context) {
    return AppTheme.withFontSizeDelta(
      context,
      PopScope(
      canPop: !widget.fromAdminDashboard,
      onPopInvokedWithResult: (didPop, _) {
        if (didPop || !widget.fromAdminDashboard) return;
        final nav = Navigator.of(context);
        if (nav.canPop()) {
          nav.popUntil((route) => route.isFirst);
        }
      },
      child: Scaffold(
        backgroundColor: AppTheme.backgroundPrimary,
        body: SafeArea(
          child: Column(
            children: [
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      AppTheme.backgroundSecondary,
                      AppTheme.backgroundPrimaryLight,
                    ],
                  ),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.08),
                      blurRadius: 8,
                      offset: const Offset(0, 2),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    if (widget.fromAdminDashboard)
                      InkWell(
                        onTap: () {
                          final nav = Navigator.of(context);
                          if (nav.canPop()) {
                            // Skip intermediate screens (e.g. My Tasks) and
                            // return to the root admin/home dashboard.
                            nav.popUntil((route) => route.isFirst);
                          } else {
                            Navigator.pushReplacement(
                              context,
                              MaterialPageRoute(
                                  builder: (context) => AdminDashboard()),
                            );
                          }
                        },
                        borderRadius: BorderRadius.circular(12),
                        child: Container(
                          padding: const EdgeInsets.all(8),
                          decoration: BoxDecoration(
                            color: AppTheme.backgroundPrimary,
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(
                              color: AppTheme.primaryColorConst.withOpacity(0.3),
                              width: 1,
                            ),
                          ),
                          child: Icon(
                            Icons.arrow_back,
                            color: AppTheme.textPrimary,
                            size: 20,
                          ),
                        ),
                      ),
                    if (widget.fromAdminDashboard) const SizedBox(width: 12),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: AppTheme.primaryColorConst.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(
                        Icons.home_rounded,
                        color: AppTheme.primaryColorConst,
                        size: 24,
                      ),
                    ),
                    const SizedBox(width: 16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            displayName,
                            style: TextStyle(
                              fontSize: 18,
                              fontWeight: FontWeight.bold,
                              color: AppTheme.textPrimary,
                              letterSpacing: 0.5,
                            ),
                          ),
                          Text(
                            'Project Dashboard',
                            style: TextStyle(
                              fontSize: 12,
                              color: AppTheme.textSecondary,
                              fontWeight: FontWeight.w400,
                            ),
                          ),
                        ],
                      ),
                    ),
                    ValueListenableBuilder<int>(
                      valueListenable:
                          NotificationService.instance.unreadCountNotifier,
                      builder: (context, unread, _) {
                        return Stack(
                          clipBehavior: Clip.none,
                          children: [
                            IconButton(
                              tooltip: 'Notifications',
                              icon: const Icon(
                                Icons.notifications_outlined,
                                color: Colors.white,
                              ),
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
                    _LegacyLogoutButton(),
                  ],
                ),
              ),
              const NotificationPermissionBanner(),
              const Expanded(
                child: LegacyClientDashboardScreen(),
              ),
            ],
          ),
        ),
      ),
      ),
    );
  }
}
class LegacyClientDashboardScreen extends StatefulWidget {
  const LegacyClientDashboardScreen({Key? key}) : super(key: key);

  @override
  LegacyClientDashboardScreenState createState() {
    return LegacyClientDashboardScreenState();
  }
}

class LegacyClientDashboardScreenState extends State<LegacyClientDashboardScreen> {
  List dailyUpdateList = [];
  var username = ' ';
  var updatePostedOnDate = " ";
  var value = " ";
  String? completed;
  double docDelayDays = 0;
  int? totalDays;
  int? baseTotalDays;
  dynamic updateResponseBody;
  var blocked = false;
  var bolckReason = '';
  var location = '';
  var expanded = false;
  bool _isLoadingSummary = true;
  bool _isLoadingUpdates = true;
  bool _hasLoadedSummary = false;
  bool _hasLoadedUpdates = false;
  final TextEditingController _quickSearchController = TextEditingController();
  final FocusNode _quickSearchFocusNode = FocusNode();
  final ScrollController _scrollController = ScrollController();
  String _quickSearchQuery = '';

  @override
  void dispose() {
    _quickSearchController.dispose();
    _quickSearchFocusNode.dispose();
    _scrollController.dispose();
    MobileQuickActionsService.instance.revision
        .removeListener(_onQuickActionsChanged);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    MobileQuickActionsService.instance.revision
        .addListener(_onQuickActionsChanged);
    MobileQuickActionsService.instance
        .ensureSurface(MobileQuickActionSurface.projectHomeOld);
    // Load cached data (if available) without blocking the transition
    loadDataFromProvider();
    // Fetch fresh data asynchronously and preload project data for non-Client users
    _initializeData();
    
    // Add listener to scroll to top when search field is focused
    _quickSearchFocusNode.addListener(() {
      if (_quickSearchFocusNode.hasFocus) {
        // Wait for the next frame to ensure the scroll controller is attached
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (_scrollController.hasClients) {
            _scrollController.animateTo(
              0.0,
              duration: Duration(milliseconds: 300),
              curve: Curves.easeOut,
            );
          }
        });
      }
    });
  }

  void _onQuickActionsChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _initializeData() async {
    final prefs = await SharedPreferences.getInstance();
    var projectId = prefs.getString('project_id')?.trim();
    final role = prefs.getString('role');
    _sessionRole = role;

    if ((role ?? '').trim().toLowerCase() == 'client' &&
        (projectId == null || projectId.isEmpty)) {
      projectId = await DataProvider().ensureClientProjectSelected();
    }

    print('[LegacyClientHome] init project_id=$projectId role=$role');

    await DataProvider().openHome(force: false);
    if (!mounted) return;
    await loadDataFromProvider();
  }

  loadDataFromProvider() async {
    final dataProvider = DataProvider();

    // Load username first
    SharedPreferences prefs = await SharedPreferences.getInstance();
    String loadedUsername = ' ';
    if (prefs.containsKey("client_name")) {
      loadedUsername = prefs.getString('client_name') ?? ' ';
    } else {
      loadedUsername = prefs.getString('username') ?? ' ';
    }

    if (!mounted) return;

    final String nextLocation = dataProvider.clientProjectLocation ?? '';
    final String? nextCompletion = dataProvider.clientProjectCompletion;
    final double nextDocDelay = dataProvider.clientDocDelayDays;
    final bool nextBlocked = dataProvider.clientProjectBlocked ?? false;
    final String nextBlockReason = dataProvider.clientProjectBlockReason ?? '';
    final String nextValue = dataProvider.clientProjectValue ?? '';
    final dynamic nextUpdates = dataProvider.clientProjectUpdates;

    List<String> nextDailyUpdates = [];
    String nextUpdateDate = DateFormat("EEEE dd MMMM").format(DateTime.now()).toString();

    // Only process updates if data is loaded (not null)
    if (nextUpdates != null && nextUpdates is List && nextUpdates.isNotEmpty) {
      final first = nextUpdates[0];
      final dateOnly = first is Map
          ? (first['date']?.toString() ?? nextUpdateDate)
          : nextUpdateDate;
      final timeOnly =
          first is Map ? dprUploadTimeLabel(first['updated_at']) : null;
      nextUpdateDate =
          (timeOnly == null || timeOnly.isEmpty) ? dateOnly : '$dateOnly, $timeOnly';
      for (final update in nextUpdates) {
        final title = update['update_title']?.toString();
        if (title == null || title.isEmpty) continue;
        if (!nextDailyUpdates.contains(title)) {
          nextDailyUpdates.add(title);
        }
      }
      if (nextDailyUpdates.isEmpty) {
        nextDailyUpdates.add('Stay tuned for updates about your home');
      }
    } else if (nextUpdates == null) {
      // Data not loaded yet - keep empty list to show skeleton
      nextDailyUpdates = [];
    } else {
      // Data loaded but empty - show empty state message
      nextDailyUpdates.add('Stay tuned for updates about your home');
    }

    if (!mounted) return;

    setState(() {
      // Load client project data from provider
      location = nextLocation;
      completed = nextCompletion;
      docDelayDays = nextDocDelay;
      totalDays = dataProvider.clientTotalDays;
      baseTotalDays = dataProvider.clientBaseTotalDays;
      blocked = nextBlocked;
      bolckReason = nextBlockReason;
      value = nextValue;
      username = loadedUsername;
      _isLoadingSummary = false;
      _hasLoadedSummary = true;
    });

    setState(() {
      updateResponseBody = nextUpdates;
      dailyUpdateList = nextDailyUpdates;
      updatePostedOnDate = nextUpdateDate;
      _isLoadingUpdates = false;
      // Only mark as loaded if we have actual data OR if we got empty data (not null)
      // If nextUpdates is null, data hasn't loaded yet, so keep hasLoadedUpdates false to show skeleton
      _hasLoadedUpdates = nextUpdates != null;
    });
  }

  Future<void> reloadData({bool force = false}) async {
    if (!mounted) return;
    setState(() {
      _isLoadingSummary = true;
      _isLoadingUpdates = true;
    });
    final prefs = await SharedPreferences.getInstance();
    final projectId = prefs.getString('project_id')?.trim();
    if (projectId != null && projectId.isNotEmpty) {
      await DataProvider().loadProjectDataForProject(projectId);
    } else {
      await DataProvider().reloadData(force: force);
    }
    await loadDataFromProvider();
    if (force) {
      await MobileQuickActionsService.instance.ensureSurface(
        MobileQuickActionSurface.projectHomeOld,
        force: true,
      );
    }
  }

  Future<void> _navigateToWidget(Widget page) async {
    final prefs = await SharedPreferences.getInstance();
    final projectId = prefs.getString('project_id')?.trim();
    if (projectId == null || projectId.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Project not selected. Please reopen the project and try again.',
          ),
        ),
      );
      return;
    }

    // Keep project context warm, but don't block navigation on a full reload.
    unawaited(DataProvider().loadProjectDataForProject(projectId));
    if (!mounted) return;
    await Navigator.push(
      context,
      PageRouteBuilder(
        pageBuilder: (context, animation, secondaryAnimation) => page,
        transitionsBuilder: (context, animation, secondaryAnimation, child) {
          return FadeTransition(
            opacity: animation,
            child: SlideTransition(
              position: Tween<Offset>(
                begin: const Offset(0.3, 0.0),
                end: Offset.zero,
              ).animate(CurvedAnimation(
                parent: animation,
                curve: Curves.easeOutCubic,
              )),
              child: child,
            ),
          );
        },
        transitionDuration: Duration(milliseconds: 300),
      ),
    );
    if (!mounted) return;
    unawaited(reloadData(force: false));
  }

  bool get _shouldShowInitialSummarySkeleton => _isLoadingSummary && !_hasLoadedSummary;

  bool get _shouldShowInitialUpdatesSkeleton => _isLoadingUpdates && !_hasLoadedUpdates;

  bool get _shouldShowInitialPageSkeleton => _shouldShowInitialSummarySkeleton && _shouldShowInitialUpdatesSkeleton;

  bool get _isAnySectionLoading => _isLoadingSummary || _isLoadingUpdates;

  String _quickActionLabel(String title) {
    switch (title) {
      case 'My tasks':
        return 'Tasks';
      case 'Site Visit Reports':
        return 'Upcoming visits';
      default:
        return title;
    }
  }

  /// Role saved at sign-in (prefs `role`); only used for the few routes
  /// that differ between Client and staff.
  String? _sessionRole;

  Future<bool> _isClientSession() async {
    var role = _sessionRole;
    if (role == null || role.trim().isEmpty) {
      final prefs = await SharedPreferences.getInstance();
      role = prefs.getString('role');
    }
    return (role ?? '').trim().toLowerCase() == 'client';
  }

  /// Tiles painted when no Quick Actions list is saved for
  /// `project_home_old` yet. This is the original Old Project Home set; the
  /// rest of [getMenuItems] only shows when an admin enables it in
  /// Mobile -> Quick Actions.
  static const List<String> _defaultQuickActionTitles = [
    'For me',
    'Project Timeline',
    'Payments',
    'Upgrades and Additions Cost',
    'My tasks',
    'Slots',
    'Site Visit Reports',
    'Project Gallery',
    'Request Drawings',
  ];

  List<Map<String, dynamic>> _defaultQuickActions(
    List<Map<String, dynamic>> catalog,
  ) {
    return [
      for (final title in _defaultQuickActionTitles)
        ...catalog.where((item) => item['title'] == title).take(1),
    ];
  }

  /// Catalog of every quick action this home can open, by Flutter title.
  /// `kMobileQuickActionTitlesBySurface[projectHomeOld]` maps backend keys
  /// to these titles. There is no role/RBAC filter here: an action an admin
  /// enabled for a role in Mobile -> Quick Actions is shown to that role,
  /// Client included. To support a new action, add its title mapping in
  /// mobile_quick_actions.dart and one item here.
  List<Map<String, dynamic>> getMenuItems() {
    List<Map<String, dynamic>> menuItems = [];

    menuItems.add({
      'title': 'For me',
      'icon': Icons.dashboard_customize_rounded,
      'route': () => const ClientPortalScreen(),
    });

    menuItems.add({
      'title': 'Project Timeline',
      'icon': Icons.view_timeline_rounded,
      'route': () => ProjectSituationShell.timeline(),
    });

    menuItems.add({
      'title': 'Payments',
      'icon': Icons.payment,
      'route': () => PaymentTaskWidget(),
    });

    menuItems.add({
      'title': 'Upgrades and Additions Cost',
      'icon': Icons.receipt_long,
      'route': () => const PaymentTaskWidget(
            initialCategory: PaymentCategory.nonTender,
          ),
    });

    menuItems.add({
      'title': 'My tasks',
      'icon': Icons.pending_actions_rounded,
      'route': () async {
        final tasks = await fetchTasksForCurrentUser();
        return MyTasksScreen(
          title: 'All Tasks',
          tasks: tasks,
          onRefresh: fetchTasksForCurrentUser,
        );
      },
    });

    menuItems.add({
      'title': 'Slots',
      'icon': Icons.event_available_rounded,
      'route': () => const SlotsScreen(),
    });

    menuItems.add({
      'title': 'Site Visit Reports',
      'icon': Icons.event_available_outlined,
      'route': () async {
        final prefs = await SharedPreferences.getInstance();
        final projectId = prefs.getString('project_id');
        return SiteVisitReportsScreen(
          fixedProjectId: projectId,
          projectFixed: projectId != null && projectId.isNotEmpty,
        );
      },
    });

    menuItems.add({
      'title': 'Project Gallery',
      'icon': Icons.photo_library,
      'route': () => TimelineGallery(),
    });

    menuItems.add({
      'title': 'Request Drawings',
      'icon': Icons.architecture,
      'route': () => RequestDrawingLayout(),
    });

    // ---- Actions the new project home supports (UserDashboard). These only
    // appear when enabled for the role in Mobile -> Quick Actions.
    menuItems.add({
      'title': 'Scheduler',
      'icon': Icons.calendar_today_rounded,
      'route': () => const TaskWidget(),
    });

    menuItems.add({
      'title': 'Checklist',
      'icon': Icons.checklist,
      'route': () => ChecklistCategoriesLayout(),
    });

    menuItems.add({
      'title': 'Indents',
      'icon': Icons.request_quote,
      'route': () async {
        final prefs = await SharedPreferences.getInstance();
        final projectId = (DataProvider().clientProjectId ??
                prefs.getString('project_id') ??
                '')
            .trim();
        final projectName = (prefs.getString('client_name') ?? '').trim();
        return IndentsScreenLayout(
          initialProjectId: projectId.isEmpty ? null : projectId,
          initialProjectName: projectName.isEmpty ? null : projectName,
        );
      },
    });

    menuItems.add({
      'title': 'Create Indent',
      'icon': Icons.add_box_outlined,
      'route': () async {
        final prefs = await SharedPreferences.getInstance();
        return IndentsScreenLayout(
          initialTab: kIndentsCreateTab,
          initialProjectId: prefs.getString('project_id'),
          initialProjectName: prefs.getString('client_name'),
        );
      },
    });

    menuItems.add({
      'title': 'Approved POs',
      'icon': Icons.receipt_long_outlined,
      'route': () async {
        final prefs = await SharedPreferences.getInstance();
        final projectId = (DataProvider().clientProjectId ??
                prefs.getString('project_id') ??
                '')
            .trim();
        final projectName = (prefs.getString('client_name') ?? '').trim();
        return ApprovedPosScreenLayout(
          initialProjectId: projectId.isEmpty ? null : projectId,
          initialProjectName: projectName.isEmpty ? null : projectName,
        );
      },
    });

    menuItems.add({
      'title': 'Work orders',
      'icon': Icons.engineering_outlined,
      'route': () async {
        final prefs = await SharedPreferences.getInstance();
        return WorkOrdersScreenLayout(
          salesSopId: prefs.getString('sales_sop_id'),
          projectId: prefs.getString('project_id'),
          initialProjectName: prefs.getString('client_name'),
        );
      },
    });

    menuItems.add({
      'title': 'Updates',
      'icon': Icons.campaign_rounded,
      'route': () async {
        if (await _isClientSession()) return const DprScreen(title: 'Updates');
        final prefs = await SharedPreferences.getInstance();
        return AddDailyUpdate(
          initialProjectId: prefs.getString('project_id'),
          initialProjectName: prefs.getString('client_name'),
        );
      },
    });

    menuItems.add({
      'title': 'Upload proof',
      'icon': Icons.cloud_upload_rounded,
      'route': () async => UploadPaymentProofScreen(
            showPendingPayments: !(await _isClientSession()),
            allowUpload: true,
          ),
    });

    menuItems.add({
      'title': 'Documents',
      'icon': Icons.folder_copy_rounded,
      'route': () => Documents(),
    });

    menuItems.add({
      'title': '3D House Tour',
      'icon': Icons.view_in_ar_rounded,
      'route': () => const VirtualTourScreen(),
    });

    // Backend key `chatbox` (and its alias chat_v1). Clients use Chat V1,
    // staff open the project's Notes & Comments.
    menuItems.add({
      'title': 'Notes & Comments',
      'icon': Icons.forum_outlined,
      'route': () async {
        if (await _isClientSession()) return ChatV1App.openQuick();
        return NotesAndComments();
      },
    });

    menuItems.add({
      'title': 'Project Status',
      'icon': Icons.flag_outlined,
      'route': () => ProjectFocusScreen.openQuick(),
    });

    menuItems.add({
      'title': 'Inspection Requests',
      'icon': Icons.fact_check_outlined,
      'route': () async {
        final prefs = await SharedPreferences.getInstance();
        return InspectionRequestLayout(
          fixedProjectId: prefs.getString('project_id'),
          projectFixed: true,
        );
      },
    });

    menuItems.add({
      'title': 'Technical Specs',
      'icon': Icons.article_outlined,
      'route': () async {
        final prefs = await SharedPreferences.getInstance();
        return TechnicalSpecsScreen(
          fixedProjectId: prefs.getString('project_id'),
          fixedSalesSopId: prefs.getString('sales_sop_id'),
        );
      },
    });

    menuItems.add({
      'title': 'Stock Report',
      'icon': Icons.inventory,
      'route': () => const StockReportLayout(),
    });

    menuItems.add({
      'title': 'Attendance',
      'icon': Icons.fingerprint_rounded,
      'route': () => const AttendanceScreen(),
    });

    menuItems.add({
      'title': 'Test Reports',
      'icon': Icons.science,
      'route': () async {
        final prefs = await SharedPreferences.getInstance();
        final projectId = prefs.getString('project_id');
        return TestReportsScreen(
          fixedProjectId: projectId,
          projectFixed: projectId != null && projectId.isNotEmpty,
        );
      },
    });

    menuItems.add({
      'title': 'My Notifications',
      'icon': Icons.notifications_on,
      'route': () => Notifications(),
    });

    menuItems.add({
      'title': 'Projects',
      'icon': Icons.list,
      // Opened by _handleMenuTap through the project picker sheet.
      'route': () => const SizedBox.shrink(),
    });

    // Mobile Live Test stays behind its own access check (test tool).
    if (MobileLiveTestAccess.canEnable(_sessionRole)) {
      menuItems.add({
        'title': MobileLiveTestAccess.menuTitle,
        'icon': Icons.phonelink_setup_outlined,
        'route': () => const MobileLiveTestScreen(),
      });
    }

    return menuItems;
  }

  Widget build(BuildContext context) {
    final catalogItems = getMenuItems();
    final snapshot = MobileQuickActionsService.instance
        .snapshot(MobileQuickActionSurface.projectHomeOld);
    final resolved = resolveMobileQuickActions(
      surface: MobileQuickActionSurface.projectHomeOld,
      catalog: catalogItems,
      fallback: _defaultQuickActions(catalogItems),
      snapshot: snapshot,
    );
    final menuItems = snapshot?.configured == true
        ? List<Map<String, dynamic>>.from(resolved)
        : (resolved.any((item) => item['title'] == 'For me')
            ? List<Map<String, dynamic>>.from(resolved)
            : <Map<String, dynamic>>[
                catalogItems.firstWhere((item) => item['title'] == 'For me'),
                ...resolved,
              ]);
    if (snapshot?.configured != true) {
      if (!menuItems.any((item) => item['title'] == 'Project Timeline')) {
        final timeline = catalogItems.firstWhere(
          (item) => item['title'] == 'Project Timeline',
        );
        final portal = menuItems.indexWhere((item) => item['title'] == 'For me');
        menuItems.insert(portal >= 0 ? portal + 1 : 0, timeline);
      }
      for (final title in ['My tasks', 'Slots', 'Site Visit Reports']) {
        if (menuItems.any((item) => item['title'] == title)) continue;
        for (final item in catalogItems) {
          if (item['title'] == title) {
            menuItems.add(item);
            break;
          }
        }
      }
    }
    final quickSearchSection = Padding(
      padding: EdgeInsets.symmetric(horizontal: 0, vertical: 8),
      child: _buildQuickSearchSection(menuItems),
    );

    final dashboardContent = Container(
      decoration: BoxDecoration(
        color: AppTheme.backgroundPrimary,
      ),
      child: ListView(
        controller: _scrollController,
        children: <Widget>[
          AnimatedWidgetSlide(
              direction: SlideDirection.topToBottom, // Specify the slide direction
              duration: Duration(milliseconds: 300), // Adjust the duration as needed
              child: Column(
                children: [
                  // Welcome section with better styling
                ],
              )),
          Container(
            padding: EdgeInsets.symmetric(horizontal: 20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                SizedBox(height: 10),
                if (blocked == true)
                  Column(
                    children: [
                      Container(alignment: Alignment.centerLeft, child: Text("Project blocked", style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.red))),
                      Container(
                          alignment: Alignment.centerLeft,
                          margin: EdgeInsets.only(bottom: 15),
                          child: Text("Reason : " + bolckReason.toString(), style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.red))),
                    ],
                  ),
                // Progress Card with enhanced design
                _buildSummarySection(),
                SizedBox(height: 10),

                Padding(
                  padding: EdgeInsets.only(bottom: 16, top: 8),
                  child: Row(
                    children: [
                      Container(
                        width: 4,
                        height: 24,
                        decoration: BoxDecoration(
                          color: AppTheme.primaryColorConst,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      SizedBox(width: 12),
                      Text(
                        'Latest Updates',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.textPrimary,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                ),
                _buildUpdatesSection(),
                SizedBox(height: 10),
                quickSearchSection,
                SizedBox(height: 20),
                // Section header for Quick Actions
                Padding(
                  padding: EdgeInsets.only(bottom: 6, top: 8),
                  child: Row(
                    children: [
                      Container(
                        width: 4,
                        height: 24,
                        decoration: BoxDecoration(
                          color: AppTheme.primaryColorConst,
                          borderRadius: BorderRadius.circular(2),
                        ),
                      ),
                      SizedBox(width: 12),
                      Text(
                        'Quick Actions',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.textPrimary,
                          letterSpacing: 0.5,
                        ),
                      ),
                    ],
                  ),
                ),
                AnimatedWidgetSlide(
                    direction: SlideDirection.bottomToTop, // Specify the slide direction
                    duration: Duration(milliseconds: 300), // Adjust the duration as needed
                    child: Column(
                      children: [
                        Container(
                          margin: EdgeInsets.only(bottom: 20),
                          child: GridView.builder(
                            shrinkWrap: true,
                            physics: NeverScrollableScrollPhysics(),
                            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                              crossAxisCount: 3,
                              crossAxisSpacing: 10,
                              mainAxisSpacing: 10,
                              childAspectRatio: 0.85,
                            ),
                            itemCount: menuItems.length,
                            itemBuilder: (BuildContext context, int index) {
                              final item = menuItems[index];
                              return TweenAnimationBuilder<double>(
                                tween: Tween(begin: 0.0, end: 1.0),
                                duration: Duration(milliseconds: 300 + (index * 50)),
                                curve: Curves.easeOutBack,
                                builder: (context, scaleValue, child) {
                                  return Transform.scale(
                                    scale: scaleValue,
                                    child: Material(
                                      color: Colors.transparent,
                                      child: InkWell(
                                        onTap: () async {
                                          await _handleMenuTap(item);
                                        },
                                        borderRadius: BorderRadius.circular(16),
                                        child: Container(
                                          child: Column(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            children: [
                                              Container(
                                                padding: EdgeInsets.all(14),
                                                decoration: BoxDecoration(
                                                  gradient: LinearGradient(
                                                    begin: Alignment.topLeft,
                                                    end: Alignment.bottomRight,
                                                    colors: [
                                                      AppTheme.primaryColorConst.withOpacity(0.25),
                                                      AppTheme.primaryColorConst.withOpacity(0.15),
                                                    ],
                                                  ),
                                                  shape: BoxShape.circle,
                                                ),
                                                child: Icon(
                                                  item['icon'],
                                                  size: 28,
                                                  color: AppTheme.primaryColorConst,
                                                ),
                                              ),
                                              SizedBox(height: 8),
                                              Padding(
                                                padding: EdgeInsets.symmetric(horizontal: 4),
                                                child: Text(
                                                  _quickActionLabel(
                                                    item['title']?.toString() ?? '',
                                                  ),
                                                  textAlign: TextAlign.center,
                                                  style: TextStyle(
                                                    color: AppTheme.textPrimary,
                                                    fontSize: 12,
                                                    fontWeight: FontWeight.w600,
                                                  ),
                                                  maxLines: 2,
                                                  overflow: TextOverflow.ellipsis,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  );
                                },
                              );
                            },
                          ),
                        ),
                      ],
                    )),
                // Latest Updates Section
              ],
            ),
          ),
        ],
      ),
    );

    if (_shouldShowInitialPageSkeleton) {
      return _buildLoadingState();
    }

    return Stack(
      children: [
        dashboardContent,
        if (_isAnySectionLoading) _buildLoadingOverlay(),
      ],
    );
  }

  Widget _buildQuickSearchSection(List<Map<String, dynamic>> menuItems) {
    final searchItems = _buildSearchItems(menuItems);
    final query = _quickSearchQuery.trim();
    final hasQuery = query.isNotEmpty;
    final filteredItems = hasQuery ? searchItems.where((item) => item.matches(query)).toList() : <_DashboardSearchItem>[];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          'Find what you need',
          style: TextStyle(
            fontSize: 16,
            fontWeight: FontWeight.w600,
            color: AppTheme.textPrimary,
          ),
        ),
        SizedBox(height: 10),
        Container(
          decoration: BoxDecoration(
            color: AppTheme.backgroundSecondary,
            borderRadius: BorderRadius.circular(16),
            border: Border.all(color: AppTheme.primaryColorConst.withOpacity(0.1)),
          ),
          child: TextField(
            controller: _quickSearchController,
            focusNode: _quickSearchFocusNode,
            onTap: () async {
              // Scroll to top when search field is tapped
              // Use a small delay to ensure the scroll controller is ready
              await Future.delayed(Duration(milliseconds: 50));
              if (_scrollController.hasClients) {
                print("scrolling to bottom");
                _scrollController.animateTo(
                  _scrollController.position.maxScrollExtent + 110,
                  duration: Duration(milliseconds: 300),
                  curve: Curves.easeOut,
                );
              } else {
                // If controller not attached yet, wait for next frame
                WidgetsBinding.instance.addPostFrameCallback((_) {
                  if (_scrollController.hasClients && mounted) {
                    _scrollController.animateTo(
                      _scrollController.position.maxScrollExtent + 110,
                      duration: Duration(milliseconds: 300),
                      curve: Curves.easeOut,
                    );
                  }
                });
              }
            },
            onChanged: (value) {
              setState(() {
                _quickSearchQuery = value;
              });
            },
            decoration: InputDecoration(
              contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 0),
              prefixIcon: Icon(Icons.search, color: AppTheme.textSecondary),
              suffixIcon: _quickSearchQuery.isNotEmpty
                  ? IconButton(
                      icon: Icon(Icons.close, color: AppTheme.textSecondary),
                      onPressed: _clearQuickSearch,
                    )
                  : null,
              hintText: 'Search payments, gallery, scheduler…',
              border: InputBorder.none,
            ),
          ),
        ),
        AnimatedSwitcher(
          duration: Duration(milliseconds: 200),
          child: hasQuery
              ? Container(
                  key: ValueKey(query),
                  width: double.infinity,
                  margin: EdgeInsets.only(top: 12),
                  padding: EdgeInsets.symmetric(vertical: 6),
                  decoration: BoxDecoration(
                    color: AppTheme.backgroundSecondary.withOpacity(0.7),
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: AppTheme.primaryColorConst.withOpacity(0.12)),
                  ),
                  child: filteredItems.isEmpty
                      ? Padding(
                          padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                          child: Text(
                            'No shortcuts match "$query".',
                            style: TextStyle(color: AppTheme.textSecondary, fontSize: 13),
                          ),
                        )
                      : Column(
                          children: filteredItems
                              .map(
                                (item) => ListTile(
                                  dense: true,
                                  leading: Icon(item.icon, color: AppTheme.primaryColorConst),
                                  title: Text(
                                    item.title,
                                    style: TextStyle(
                                      color: AppTheme.textPrimary,
                                      fontWeight: FontWeight.w600,
                                      fontSize: 14,
                                    ),
                                  ),
                                  subtitle: item.subtitle != null
                                      ? Text(
                                          item.subtitle!,
                                          style: TextStyle(color: AppTheme.textSecondary, fontSize: 12),
                                        )
                                      : null,
                                  onTap: () async {
                                    await item.onSelected();
                                    _clearQuickSearch();
                                  },
                                ),
                              )
                              .toList(),
                        ),
                )
              : SizedBox.shrink(),
        ),
      ],
    );
  }

  void _clearQuickSearch() {
    _quickSearchController.clear();
    _quickSearchFocusNode.unfocus();
    setState(() {
      _quickSearchQuery = '';
    });
  }

  List<_DashboardSearchItem> _buildSearchItems(List<Map<String, dynamic>> menuItems) {
    final List<_DashboardSearchItem> items = [];

    for (final item in menuItems) {
      final title = item['title']?.toString() ?? '';
      if (title.isEmpty) continue;
      items.add(
        _DashboardSearchItem(
          title: title,
          icon: item['icon'] as IconData? ?? Icons.circle,
          keywords: [title],
          onSelected: () => _handleMenuTap(item),
        ),
      );
    }

    items.add(
      _DashboardSearchItem(
        title: 'Payments • Project',
        subtitle: 'Track tender milestones',
        icon: Icons.payments_rounded,
        keywords: ['payment', 'tender', 'project'],
        onSelected: () => _openPaymentCategory(PaymentCategory.tender),
      ),
    );

    items.add(
      _DashboardSearchItem(
        title: 'Payments • Upgrades and Additions Cost',
        subtitle: 'Monitor custom expenses',
        icon: Icons.receipt_long,
        keywords: [
          'payment',
          'non tender',
          'nt',
          'upwind',
          'additions',
          'expenses',
        ],
        onSelected: () => _openPaymentCategory(PaymentCategory.nonTender),
      ),
    );

    return items;
  }

  Future<void> _handleMenuTap(Map<String, dynamic> item) async {
    if (item['title']?.toString() == 'Projects') {
      await ProjectPickerScreen.show(context);
      return;
    }
    final routeResult = item['route']();
    final widget = routeResult is Future ? await routeResult : routeResult;
    if (widget is! Widget) return;
    await _navigateToWidget(widget);
  }

  Future<void> _openPaymentCategory(PaymentCategory category) async {
    await _navigateToWidget(PaymentTaskWidget(initialCategory: category));
  }

  String _wholeNumber(num value) {
    if (value == value.roundToDouble()) return value.round().toString();
    return value.toString();
  }

  String _dayWord(num count) => count == 1 ? 'day' : 'days';

  String? _percentText() {
    final raw = completed?.replaceAll('%', '').trim();
    if (raw == null || raw.isEmpty) return null;
    final value = double.tryParse(raw);
    if (value == null) return raw;
    return _wholeNumber(value);
  }

  int? _remainingDays() {
    final total = totalDays;
    final percent = double.tryParse(_percentText() ?? '');
    if (total == null || total < 0 || percent == null) return null;
    final completedDays = (total * percent.clamp(0.0, 100.0) / 100).round();
    final remaining = total - completedDays;
    return remaining < 0 ? 0 : remaining;
  }

  String _progressLabel() {
    final percent = _percentText();
    if (percent == null) return '';
    final duration = totalDays;
    if (duration == null || duration <= 0) return '$percent% Complete';
    return '$percent% · $duration days';
  }

  String? _pendingLabel() {
    final remaining = _remainingDays();
    if (remaining == null) return null;
    return '$remaining ${_dayWord(remaining)} pending';
  }

  Widget _buildSummarySection() {
    final summaryCard = TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: Duration(milliseconds: 600),
      curve: Curves.easeOut,
      child: _buildSummaryCardBody(),
      builder: (context, value, child) {
        return Transform.scale(
          scale: 0.95 + (0.05 * value),
          child: Opacity(
            opacity: value,
            child: child,
          ),
        );
      },
    );

    return _wrapSectionWithLoader(
      isLoading: _isLoadingSummary,
      hasLoaded: _hasLoadedSummary,
      skeleton: _buildSummarySkeleton(),
      borderRadius: BorderRadius.circular(20),
      margin: const EdgeInsets.only(bottom: 20),
      child: summaryCard,
    );
  }

  Widget _buildSummaryCardBody() {
    return Container(
      padding: EdgeInsets.all(24),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        gradient: LinearGradient(
          colors: [
            AppTheme.primaryColorConst.withOpacity(0.1),
            AppTheme.primaryColorConst.withOpacity(0.05),
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        border: Border.all(
          color: AppTheme.primaryColorConst.withOpacity(0.2),
          width: 1.5,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppTheme.primaryColorConst.withOpacity(0.2),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  Icons.trending_up_rounded,
                  color: AppTheme.primaryColorConst,
                  size: 24,
                ),
              ),
              SizedBox(width: 12),
              if (completed != null) ...[
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        "Construction Progress",
                        style: TextStyle(
                          fontSize: 14,
                          color: AppTheme.textSecondary,
                          fontWeight: FontWeight.w500,
                        ),
                      ),
                      SizedBox(height: 4),
                      Text(
                        _progressLabel(),
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.bold,
                          color: AppTheme.textPrimary,
                          letterSpacing: 0.5,
                        ),
                      ),
                      if (_pendingLabel() != null) ...[
                        SizedBox(height: 2),
                        Text(
                          _pendingLabel()!,
                          style: TextStyle(
                            fontSize: 13,
                            color: AppTheme.textPrimary,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                      if (docDelayDays > 0) ...[
                        SizedBox(height: 2),
                        Text(
                          '+${_wholeNumber(docDelayDays)} ${_dayWord(docDelayDays)} delay',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppTheme.textSecondary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                      if (docDelayDays > 0 &&
                          baseTotalDays != null &&
                          baseTotalDays! > 0) ...[
                        SizedBox(height: 2),
                        Text(
                          'Planned $baseTotalDays days',
                          style: TextStyle(
                            fontSize: 11.5,
                            color: AppTheme.textSecondary,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ] else ...[
                Expanded(
                  child: _buildCardSkeleton(height: 40, borderRadius: BorderRadius.circular(12)),
                ),
              ],
              Container(
                child: InkWell(
                  onTap: () async {
                    await launchUrl(Uri.parse(location), mode: LaunchMode.externalApplication);
                  },
                  borderRadius: BorderRadius.circular(12),
                  child: Visibility(
                    visible: location.isNotEmpty,
                    child: Container(
                      padding: EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      decoration: BoxDecoration(
                        color: AppTheme.backgroundSecondary,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.directions_outlined,
                            color: AppTheme.primaryColorConst,
                            size: 20,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: 20),
          if (completed != null) ...[
            Container(
              padding: EdgeInsets.only(top: 8, bottom: 8),
              child: LinearPercentIndicator(
                barRadius: Radius.circular(12),
                padding: EdgeInsets.all(0),
                lineHeight: 14.0,
                percent: (double.tryParse(completed!) ?? 0.0) / 100,
                animation: true,
                animationDuration: 1200,
                backgroundColor: AppTheme.backgroundPrimaryLight,
                clipLinearGradient: true,
                linearGradient: LinearGradient(
                  colors: [
                    AppTheme.primaryColorConst,
                    AppTheme.primaryColorConst.withOpacity(0.8),
                  ],
                ),
              ),
            ),
          ] else ...[
            _buildCardSkeleton(height: 14, borderRadius: BorderRadius.circular(12)),
          ],
        ],
      ),
    );
  }

  Widget _buildUpdatesSection() {
    final updatesCard = TweenAnimationBuilder<double>(
      tween: Tween(begin: 0.0, end: 1.0),
      duration: Duration(milliseconds: 700),
      curve: Curves.easeOut,
      child: _buildUpdatesCardBody(context),
      builder: (context, value, child) {
        return Transform.translate(
          offset: Offset(0, 20 * (1 - value)),
          child: Opacity(
            opacity: value,
            child: child,
          ),
        );
      },
    );

    return _wrapSectionWithLoader(
      isLoading: _isLoadingUpdates,
      hasLoaded: _hasLoadedUpdates,
      skeleton: _buildUpdatesSkeleton(),
      borderRadius: BorderRadius.circular(16),
      margin: const EdgeInsets.only(bottom: 20),
      child: updatesCard,
    );
  }

  Widget _buildUpdatesCardBody(BuildContext context) {
    // Show skeleton if data not loaded yet
    if (updateResponseBody == null && !_hasLoadedUpdates) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _buildCardSkeleton(height: 16, borderRadius: BorderRadius.circular(4)),
          SizedBox(height: 12),
          _buildCardSkeleton(height: 20, borderRadius: BorderRadius.circular(4)),
          SizedBox(height: 12),
          _buildCardSkeleton(height: 60, borderRadius: BorderRadius.circular(4)),
          SizedBox(height: 8),
          _buildCardSkeleton(height: 60, borderRadius: BorderRadius.circular(4)),
        ],
      );
    }
    
    return Container(
      padding: EdgeInsets.all(20),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(16),
        gradient: LinearGradient(
          colors: [
            AppTheme.backgroundSecondary,
            AppTheme.backgroundPrimaryLight,
          ],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        border: Border.all(
          color: AppTheme.primaryColorConst.withOpacity(0.3),
          width: 1,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.3),
            blurRadius: 10,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  updatePostedOnDate,
                  style: TextStyle(fontSize: 12, color: AppTheme.textSecondary),
                ),
              ),
            ],
          ),
          if (updateResponseBody != null && updateResponseBody is List && updateResponseBody.length > 0 && updateResponseBody[0] != null && updateResponseBody[0]['tradesmenMap'] != null)
            Container(
              alignment: Alignment.topLeft,
              padding: EdgeInsets.only(top: 12, bottom: 12),
              child: Text(
                parsedUpdateTradesmen(updateResponseBody[0]['tradesmenMap']),
                style: TextStyle(fontSize: 14, color: AppTheme.textPrimary),
              ),
            ),
          if (dailyUpdateList.isNotEmpty)
            ListView.builder(
              physics: NeverScrollableScrollPhysics(),
              shrinkWrap: true,
              itemCount: dailyUpdateList.length,
              itemBuilder: (BuildContext ctxt, int index) {
                return Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: <Widget>[
                      Expanded(
                        child: Text(
                          dailyUpdateList[index].toString(),
                          style: TextStyle(fontSize: 14, color: AppTheme.textPrimary),
                        ),
                      )
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _buildSummarySkeleton() {
    return _buildCardSkeleton(height: 170, borderRadius: BorderRadius.circular(20));
  }

  Widget _buildUpdatesSkeleton() {
    return _buildCardSkeleton(height: 220, borderRadius: BorderRadius.circular(16));
  }

  Widget _wrapSectionWithLoader({
    required bool isLoading,
    required bool hasLoaded,
    required Widget child,
    required Widget skeleton,
    required BorderRadius borderRadius,
    EdgeInsetsGeometry? margin,
  }) {
    Widget withMargin(Widget widget) {
      final padding = margin;
      if (padding == null) return widget;
      return Padding(
        padding: padding,
        child: widget,
      );
    }

    if (isLoading && !hasLoaded) {
      return withMargin(skeleton);
    }

    Widget content = child;

    if (isLoading && hasLoaded) {
      content = Stack(
        children: [
          child,
          Positioned.fill(
            child: IgnorePointer(
              child: ClipRRect(
                borderRadius: borderRadius,
                child: Container(
                  color: AppTheme.backgroundPrimary.withOpacity(0.65),
                  child: Center(
                    child: SizedBox(
                      height: 20,
                      width: 20,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        valueColor: AlwaysStoppedAnimation<Color>(AppTheme.primaryColorConst),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      );
    }

    return withMargin(content);
  }

  Widget _buildCardSkeleton({required double height, required BorderRadius borderRadius}) {
    return Shimmer.fromColors(
      baseColor: AppTheme.backgroundSecondary.withOpacity(0.4),
      highlightColor: Colors.white.withOpacity(0.35),
      child: Container(
        height: height,
        decoration: BoxDecoration(
          color: AppTheme.backgroundSecondary.withOpacity(0.4),
          borderRadius: borderRadius,
        ),
      ),
    );
  }

  Widget _buildLoadingState() {
    final baseColor = AppTheme.darkBackgroundSecondary;
    final highlightColor = AppTheme.darkBackgroundPrimaryLight;

    return Container(
      color: AppTheme.backgroundPrimary,
      child: ListView(
        padding: EdgeInsets.symmetric(horizontal: 20, vertical: 24),
        children: [
          _buildSkeletonCard(baseColor, highlightColor, height: 60, margin: EdgeInsets.only(bottom: 16)),
          _buildSkeletonCard(baseColor, highlightColor, height: 170, margin: EdgeInsets.only(bottom: 20)),
          _buildSkeletonCard(baseColor, highlightColor, height: 200, margin: EdgeInsets.only(bottom: 20)),
          _buildSkeletonGrid(baseColor, highlightColor),
        ],
      ),
    );
  }

  Widget _buildSkeletonCard(Color base, Color highlight, {double height = 120, EdgeInsets? margin}) {
    return Shimmer.fromColors(
      baseColor: base,
      highlightColor: highlight,
      child: Container(
        height: height,
        margin: margin ?? EdgeInsets.symmetric(vertical: 12),
        decoration: BoxDecoration(
          color: AppTheme.backgroundSecondary.withOpacity(0.4),
          borderRadius: BorderRadius.circular(18),
        ),
      ),
    );
  }

  Widget _buildSkeletonGrid(Color base, Color highlight) {
    return GridView.builder(
      shrinkWrap: true,
      physics: NeverScrollableScrollPhysics(),
      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
        crossAxisCount: 3,
        crossAxisSpacing: 10,
        mainAxisSpacing: 10,
        childAspectRatio: 0.85,
      ),
      itemCount: 6,
      itemBuilder: (_, __) {
        return Shimmer.fromColors(
          baseColor: base,
          highlightColor: highlight,
          child: Container(
            decoration: BoxDecoration(
              color: AppTheme.backgroundSecondary.withOpacity(0.4),
              borderRadius: BorderRadius.circular(16),
            ),
          ),
        );
      },
    );
  }

  Widget _buildLoadingOverlay() {
    return IgnorePointer(
      ignoring: true,
      child: Align(
        alignment: Alignment.topCenter,
        child: AnimatedOpacity(
          opacity: _isAnySectionLoading ? 1.0 : 0.0,
          duration: Duration(milliseconds: 200),
          child: Container(
            margin: EdgeInsets.only(top: 12),
            padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
            decoration: BoxDecoration(
              color: AppTheme.backgroundSecondary.withOpacity(0.9),
              borderRadius: BorderRadius.circular(24),
              border: Border.all(
                color: AppTheme.primaryColorConst.withOpacity(0.2),
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.12),
                  blurRadius: 6,
                  offset: Offset(0, 3),
                ),
              ],
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    valueColor: AlwaysStoppedAnimation<Color>(AppTheme.primaryColorConst),
                  ),
                ),
                SizedBox(width: 10),
                Text(
                  'Loading project data...',
                  style: TextStyle(
                    color: AppTheme.textPrimary,
                    fontSize: 12,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _DashboardSearchItem {
  final String title;
  final String? subtitle;
  final IconData icon;
  final List<String> keywords;
  final Future<void> Function() onSelected;

  _DashboardSearchItem({
    required this.title,
    required this.icon,
    required this.onSelected,
    this.subtitle,
    List<String>? keywords,
  }) : keywords = keywords ?? [title];

  bool matches(String query) {
    final lower = query.toLowerCase();
    if (title.toLowerCase().contains(lower)) return true;
    if (subtitle != null && subtitle!.toLowerCase().contains(lower)) return true;
    return keywords.any((keyword) => keyword.toLowerCase().contains(lower));
  }
}

String parsedUpdateTradesmen(dynamic tradesmenMap) {
  try {
    // Try parsing as JSON Map<String,int>
    final jsonMap = tradesmenMap.toString().trim();
    if (jsonMap == 'null' || jsonMap.isEmpty) {
      return '';
    }
    print("jsonMap: $jsonMap");
    // Try decode as JSON
    if (jsonMap.startsWith('{') && jsonMap.endsWith('}')) {
      final List<String> parsed = jsonMap.substring(1, jsonMap.length - 1).split(',');
      String result = '';
      int index = 0;
      for (final item in parsed) {
        final key = item.split(':')[0].trim();
        final value = item.split(':')[1].trim();
        if (index == parsed.length - 1) {
          result += '$value ${key}s';
        } else if (parsed.length > 2 && index == parsed.length - 2) {
          result += '$value ${key}s and ';
        } else {
          result += '$value ${key}s, ';
        }
        index++;
      }
      return 'Resources: $result';
    }
    return '';
  } catch (e) {
    return tradesmenMap.toString().trim() == 'null' ? '' : tradesmenMap.toString().trim();
  }
}

class _LegacyLogoutButton extends StatelessWidget {
  Future<void> _handleLogout(BuildContext context) async {
    // Show confirmation dialog
    final shouldLogout = await showDialog<bool>(
      context: context,
      builder: (BuildContext context) {
        return AlertDialog(
          backgroundColor: AppTheme.backgroundSecondary,
          title: Text(
            'Logout',
            style: TextStyle(
              color: AppTheme.textPrimary,
              fontWeight: FontWeight.bold,
            ),
          ),
          content: Text(
            'Are you sure you want to logout?',
            style: TextStyle(
              color: AppTheme.textSecondary,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: Text(
                'Cancel',
                style: TextStyle(
                  color: AppTheme.textSecondary,
                ),
              ),
            ),
            TextButton(
              onPressed: () => Navigator.of(context).pop(true),
              child: Text(
                'Logout',
                style: TextStyle(
                  color: Colors.red,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        );
      },
    );

    if (shouldLogout == true) {
      await AppLogout.logoutAndGoToLogin(context: context);
    }
  }

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: () => _handleLogout(context),
      borderRadius: BorderRadius.circular(12),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.red.withOpacity(0.1),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(
            color: Colors.red.withOpacity(0.3),
            width: 1.5,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(
              Icons.logout,
              color: Colors.red,
              size: 18,
            ),
            SizedBox(width: 6),
            Text(
              'Logout',
              style: TextStyle(
                fontSize: 13,
                fontWeight: FontWeight.w600,
                color: Colors.red,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
