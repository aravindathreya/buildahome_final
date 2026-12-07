import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:intl/intl.dart';
import 'package:percent_indicator/linear_percent_indicator.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'app_theme.dart';
import 'payment_stages.dart';
import 'services/data_provider.dart';
import 'services/legacy_api_auth.dart';
import 'widgets/themed_scaffold.dart';
import 'user_facing_error.dart';

class TaskWidget extends StatelessWidget {
  const TaskWidget({super.key});

  @override
  Widget build(BuildContext context) {
    return const ThemedScaffold(
      title: 'Schedule',
      body: TaskScreenClass(),
    );
  }
}

enum TaskStatusFilter { all, inProgress, completed, upcoming }

class TaskScreenClass extends StatefulWidget {
  const TaskScreenClass({super.key});

  @override
  TaskScreen createState() => TaskScreen();
}

class TaskScreen extends State<TaskScreenClass> {
  List<dynamic>? _tasks;
  bool _isLoading = false;
  String? _errorMessage;
  TaskStatusFilter _selectedFilter = TaskStatusFilter.all;
  final TextEditingController _searchController = TextEditingController();
  String _searchQuery = '';
  String? _currentRole;
  // Same payment-stage list as the Payments screen (Sales SOP projects).
  List<PaymentStage> _milestoneStages = [];
  static const Duration _requestTimeout = Duration(seconds: 20);

  bool get _isSiteEngineer {
    final role = (_currentRole ?? DataProvider().currentRole ?? '')
        .trim()
        .toLowerCase();
    return role == 'site engineer';
  }

  @override
  void initState() {
    super.initState();
    _loadCurrentRole();
    _loadTasks();
    unawaited(_loadPaymentStages());
  }

  Future<void> _loadCurrentRole() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _currentRole = prefs.getString('role') ?? DataProvider().currentRole;
    });
  }

  Future<void> _loadPaymentStages() async {
    try {
      final projectId = await _ensureProjectId();
      if (projectId == null) return;
      final url =
          'https://office1.buildahome.in/API/get_payment_stages?project_id=$projectId${await legacyApiTokenQuery()}';
      final response = await http.get(Uri.parse(url)).timeout(_requestTimeout);
      if (response.statusCode != 200) return;
      final result = parsePaymentStagesResponse(jsonDecode(response.body));
      if (!mounted) return;
      setState(() => _milestoneStages = result.stages);
    } catch (e) {
      // Older server, no access, or offline: the work schedule still shows.
      print('[Scheduler] Payment schedule unavailable: $e');
    }
  }

  Future<void> _loadTasks({bool showLoader = true}) async {
    if (!mounted) return;
    unawaited(_loadPaymentStages());
    
    if (showLoader) {
      setState(() {
        _isLoading = true;
        _errorMessage = null;
      });
    }

    try {
      final projectId = await _ensureProjectId();
      if (projectId == null) {
        throw Exception('Project not selected. Please reopen the project and try again.');
      }

      // Check cache for non-Client users
      final dataProvider = DataProvider();
      final prefs = await SharedPreferences.getInstance();
      final role = prefs.getString('role');
      
      List<dynamic>? cachedData;
      if (role != null && role != 'Client' && dataProvider.cachedSchedule != null) {
        cachedData = dataProvider.cachedSchedule;
      }

      // Use cache if available and not initial load
      if (cachedData != null && !showLoader) {
        if (!mounted) return;
        setState(() {
          _tasks = cachedData;
          _isLoading = false;
        });
        
        // Still refresh in background
        _fetchScheduleFromApi(projectId, dataProvider);
        return;
      }

      // Fetch from API
      await _fetchScheduleFromApi(projectId, dataProvider);
    } on TimeoutException catch (e) {
      if (!mounted) return;
      print('[Scheduler] Request timed out: $e');
      setState(() {
        _errorMessage = 'Request timed out. Please try again.';
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _errorMessage = userFacingError(e);
        _isLoading = false;
      });
    }
  }

  Future<void> _fetchScheduleFromApi(String projectId, DataProvider dataProvider) async {
    try {
      final url = 'https://office.buildahome.in/API/get_all_tasks?project_id=$projectId&nt_toggle=0';
      print('[Scheduler] Loading tasks for project $projectId');
      final response = await http.get(Uri.parse(url)).timeout(_requestTimeout);
      print('[Scheduler] Response status: ${response.statusCode}');
      
      if (response.statusCode != 200) {
        throw Exception('Unable to fetch schedule right now.');
      }

      final decoded = jsonDecode(response.body);
      
      // Update cache for non-Client users
      final prefs = await SharedPreferences.getInstance();
      final role = prefs.getString('role');
      if (role != null && role != 'Client') {
        dataProvider.cachedSchedule = decoded is List ? decoded : [];
        dataProvider.lastScheduleLoad = DateTime.now();
      }

      if (!mounted) return;
      setState(() {
        _tasks = decoded is List ? decoded : [];
        _isLoading = false;
      });
    } catch (e) {
      if (!mounted) return;
      rethrow;
    }
  }

  Future<String?> _ensureProjectId({int retries = 5, Duration delay = const Duration(milliseconds: 300)}) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    String? projectId = prefs.getString('project_id');
    int attempts = 0;

    while ((projectId == null || projectId.isEmpty) && attempts < retries) {
      await Future.delayed(delay);
      prefs = await SharedPreferences.getInstance();
      projectId = prefs.getString('project_id');
      attempts++;
    }

    if (projectId == null || projectId.isEmpty) {
      print('[Scheduler] Project ID unavailable after ${attempts + 1} attempts');
      return null;
    }

    return projectId;
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Sales SOP: payment stages sit in this same list. No extra table.
    // Other projects have no stages, so the list is unchanged.
    final displayTasks = mergeScheduleTasksWithStages(_tasks, _milestoneStages);
    final stats = _computeStats(displayTasks);
    final filteredTasks = _filterTasks(displayTasks);
    final hasDisplayTasks = displayTasks.isNotEmpty;
    final showFilteredEmpty = !_isLoading &&
        _errorMessage == null &&
        hasDisplayTasks &&
        filteredTasks.isEmpty &&
        !_isSiteEngineer;
    final recentlyClosed = _recentlyClosedTasks(displayTasks);
    final ongoing = _ongoingTasks(displayTasks);
    final future = _futureTasks(displayTasks);

    return RefreshIndicator(
      color: AppTheme.getPrimaryColor(context),
      onRefresh: () => _loadTasks(showLoader: false),
      child: ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.fromLTRB(20, 24, 20, 32),
        children: [
          _buildHeader(theme),
          const SizedBox(height: 16),
          if (hasDisplayTasks) ...[
            _buildSummaryCards(stats),
            const SizedBox(height: 16),
            if (!_isSiteEngineer) ...[
              _buildFilterChips(),
              const SizedBox(height: 16),
              _buildSearchBar(),
              const SizedBox(height: 20),
            ],
          ],
          if (_errorMessage != null) _buildErrorCard(_errorMessage!),
          if (_isLoading && !hasDisplayTasks)
            _buildSkeletonLoader(),
          if (!_isLoading &&
              _errorMessage == null &&
              !hasDisplayTasks)
            _buildEmptyState(),
          if (showFilteredEmpty)
            _buildFilteredEmptyState(isSearchEmpty: _isSearching),
          if (!_isLoading &&
              _isSiteEngineer &&
              hasDisplayTasks) ...[
            _buildSiteEngineerSection(
              title: 'Recently closed',
              subtitle: 'Last 5 completed tasks',
              tasks: recentlyClosed,
              emptyLabel: 'No recently closed tasks yet.',
              accent: const Color(0xFF059669),
            ),
            const SizedBox(height: 22),
            _buildSiteEngineerSection(
              title: 'Ongoing',
              subtitle: 'Current in-progress tasks',
              tasks: ongoing,
              emptyLabel: 'No ongoing tasks right now.',
              accent: const Color(0xFFD97706),
            ),
            const SizedBox(height: 22),
            _buildSiteEngineerSection(
              title: 'Future',
              subtitle: 'Next 5 upcoming tasks',
              tasks: future,
              emptyLabel: 'No future tasks yet.',
              accent: const Color(0xFF9CA3AF),
            ),
          ] else if (!_isLoading && filteredTasks.isNotEmpty)
            ...List.generate(filteredTasks.length, (index) {
              final task = filteredTasks[index];
              return AnimatedWidgetSlide(
                direction: index % 2 == 0
                    ? SlideDirection.leftToRight
                    : SlideDirection.rightToLeft,
                duration: const Duration(milliseconds: 450),
                child: _taskItemFrom(task),
              );
            }),
        ],
      ),
    );
  }

  Widget _buildSiteEngineerSection({
    required String title,
    required String subtitle,
    required List<dynamic> tasks,
    required String emptyLabel,
    required Color accent,
  }) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: accent,
                shape: BoxShape.circle,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: TextStyle(
                      color: AppTheme.darkTextPrimary,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                      letterSpacing: -0.2,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    subtitle,
                    style: TextStyle(
                      color: AppTheme.mutedGrey,
                      fontSize: 12,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
            Text(
              '${tasks.length}',
              style: TextStyle(
                color: accent,
                fontSize: 13,
                fontWeight: FontWeight.w800,
              ),
            ),
          ],
        ),
        const SizedBox(height: 12),
        if (tasks.isEmpty)
          Container(
            width: double.infinity,
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
            margin: const EdgeInsets.only(bottom: 4),
            decoration: BoxDecoration(
              color: AppTheme.darkBackgroundSecondary,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppTheme.border),
            ),
            child: Text(
              emptyLabel,
              style: TextStyle(
                color: AppTheme.mutedGrey,
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          )
        else
          ...List.generate(tasks.length, (index) {
            final task = tasks[index];
            return AnimatedWidgetSlide(
              direction: index % 2 == 0
                  ? SlideDirection.leftToRight
                  : SlideDirection.rightToLeft,
              duration: const Duration(milliseconds: 450),
              child: _taskItemFrom(task),
            );
          }),
      ],
    );
  }

  List<dynamic> _recentlyClosedTasks(List<dynamic>? tasks) {
    if (tasks == null) return [];
    final closed = tasks.where((task) => _taskProgress(task) >= 0.99).toList();
    closed.sort((a, b) {
      final aDate = _parseTaskDate(a, const ['end_date', 'updated_at', 'completed_at']);
      final bDate = _parseTaskDate(b, const ['end_date', 'updated_at', 'completed_at']);
      if (aDate != null && bDate != null) return bDate.compareTo(aDate);
      if (aDate != null) return -1;
      if (bDate != null) return 1;
      return 0;
    });
    return closed.take(5).toList();
  }

  List<dynamic> _ongoingTasks(List<dynamic>? tasks) {
    if (tasks == null) return [];
    return tasks
        .where((task) {
          final progress = _taskProgress(task);
          return progress > 0.01 && progress < 0.99;
        })
        .toList();
  }

  List<dynamic> _futureTasks(List<dynamic>? tasks) {
    if (tasks == null) return [];
    final upcoming =
        tasks.where((task) => _taskProgress(task) <= 0.01).toList();
    upcoming.sort((a, b) {
      final aDate = _parseTaskDate(a, const ['start_date']);
      final bDate = _parseTaskDate(b, const ['start_date']);
      if (aDate != null && bDate != null) return aDate.compareTo(bDate);
      if (aDate != null) return -1;
      if (bDate != null) return 1;
      return 0;
    });
    return upcoming.take(5).toList();
  }

  DateTime? _parseTaskDate(dynamic task, List<String> keys) {
    if (task is! Map) return null;
    for (final key in keys) {
      final raw = task[key]?.toString().trim();
      if (raw == null || raw.isEmpty || raw.toLowerCase() == 'null') continue;
      final iso = DateTime.tryParse(raw);
      if (iso != null) return iso;
      try {
        return DateFormat('dd/MM/yyyy').parse(raw);
      } catch (_) {
        try {
          return DateFormat('yyyy-MM-dd').parse(raw);
        } catch (_) {}
      }
    }
    return null;
  }

  Widget _buildHeader(ThemeData theme) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          _isSiteEngineer ? 'All tasks' : 'Home construction schedule',
          style: TextStyle(
            color: AppTheme.darkTextPrimary,
            fontSize: 18,
            fontWeight: FontWeight.w800,
            letterSpacing: -0.2,
          ),
        ),
        SizedBox(height: 6),
        Text(
          _isSiteEngineer
              ? 'Recently closed, ongoing, and upcoming tasks for this project.'
              : 'Preview milestone timelines, monitor progress and stay aligned with buildAhome.',
          style: TextStyle(
            color: AppTheme.mutedGrey,
            fontSize: 13.5,
            fontWeight: FontWeight.w500,
            height: 1.35,
          ),
        ),
      ],
    );
  }

  Widget _buildSummaryCards(Map<String, int> stats) {
    final cards = [
      _SummaryCard(
        title: 'Total tasks',
        subtitle: 'Overall milestones',
        value: (stats['total'] ?? 0).toString(),
        icon: Icons.view_timeline,
        gradient: const [Color(0xFFE3F2FD), Color(0xFFC5E1F5)],
      ),
      _SummaryCard(
        title: 'In progress',
        subtitle: 'Actively tracked',
        value: (stats['inProgress'] ?? 0).toString(),
        icon: Icons.run_circle_outlined,
        valueColor: Colors.orange[700],
        gradient: const [Color(0xFFFFF3E0), Color(0xFFFFE0B2)],
      ),
      _SummaryCard(
        title: 'Upcoming',
        subtitle: 'Yet to begin',
        value: (stats['pending'] ?? 0).toString(),
        icon: Icons.pending_actions,
        valueColor: Colors.red[600],
        gradient: const [Color(0xFFFFEBEE), Color(0xFFFFCDD2)],
      ),
      _SummaryCard(
        title: 'Completed',
        subtitle: 'Signed off',
        value: (stats['completed'] ?? 0).toString(),
        icon: Icons.verified,
        valueColor: Colors.green[700],
        gradient: const [Color(0xFFE8F5E9), Color(0xFFC8E6C9)],
      ),
    ];

    return Wrap(
      spacing: 16,
      runSpacing: 16,
      children: cards,
    );
  }

  Widget _buildFilterChips() {
    return Wrap(
      spacing: 12,
      runSpacing: 12,
      children: TaskStatusFilter.values.map((filter) {
        final isSelected = _selectedFilter == filter;
        return ChoiceChip(
          label: Text(_filterLabel(filter)),
          selected: isSelected,
          selectedColor: AppTheme.getPrimaryColor(context),
          backgroundColor: AppTheme.getBackgroundSecondary(context),
          labelStyle: TextStyle(
            color: isSelected ? Colors.white : AppTheme.getTextPrimary(context),
            fontWeight: isSelected ? FontWeight.w600 : FontWeight.w500,
          ),
          onSelected: (value) {
            if (!value) return;
            setState(() => _selectedFilter = filter);
          },
        );
      }).toList(),
    );
  }

  Widget _buildSearchBar() {
    return TextField(
      controller: _searchController,
      onChanged: (value) => setState(() => _searchQuery = value),
      style: TextStyle(color: AppTheme.darkTextPrimary, fontWeight: FontWeight.w600),
      decoration: InputDecoration(
        hintText: 'Search tasks, notes or dates',
        hintStyle: const TextStyle(
          color: AppTheme.mutedGrey,
          fontWeight: FontWeight.w500,
        ),
        prefixIcon: const Icon(Icons.search_rounded, color: AppTheme.mutedGrey),
        suffixIcon: _searchQuery.isEmpty
            ? null
            : IconButton(
                icon: const Icon(Icons.close_rounded, color: AppTheme.mutedGrey),
                onPressed: () {
                  _searchController.clear();
                  setState(() => _searchQuery = '');
                },
              ),
        filled: true,
        fillColor: AppTheme.darkBackgroundPrimaryLight,
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: AppTheme.border),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: const BorderSide(color: AppTheme.navy, width: 1.5),
        ),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(14),
          borderSide: BorderSide(color: AppTheme.border),
        ),
      ),
    );
  }

  Widget _buildSkeletonLoader() {
    final width = MediaQuery.of(context).size.width;
    final summaryWidth = (width - 56) / 2;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _skeletonBar(width: 220, height: 20),
        const SizedBox(height: 8),
        _skeletonBar(width: width * 0.65, height: 14),
        const SizedBox(height: 24),
        Wrap(
          spacing: 16,
          runSpacing: 16,
          children: List.generate(
            3,
            (_) => Container(
              width: summaryWidth,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: AppTheme.getBackgroundSecondary(context),
                borderRadius: BorderRadius.circular(18),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _skeletonBar(width: 120, height: 14),
                  const SizedBox(height: 10),
                  _skeletonBar(width: 60, height: 24),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 20),
        ...List.generate(3, (_) => _buildSkeletonCard()),
      ],
    );
  }

  Widget _buildSkeletonCard() {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppTheme.getBackgroundSecondary(context),
        borderRadius: BorderRadius.circular(20),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              _skeletonBar(width: 40, height: 40, radius: 14),
              const SizedBox(width: 12),
              Expanded(child: _skeletonBar(height: 18)),
            ],
          ),
          const SizedBox(height: 12),
          _skeletonBar(width: 140, height: 12),
          const SizedBox(height: 8),
          _skeletonBar(width: double.infinity, height: 10),
        ],
      ),
    );
  }

  Widget _skeletonBar({double? width, double height = 14, double radius = 10}) {
    return Container(
      width: width,
      height: height,
      decoration: BoxDecoration(
        color: AppTheme.getBackgroundPrimaryLight(context),
        borderRadius: BorderRadius.circular(radius),
      ),
    );
  }

  Widget _buildErrorCard(String message) {
    return Container(
      margin: const EdgeInsets.only(bottom: 16),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Colors.red[50],
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: Colors.red.withOpacity(0.2)),
      ),
      child: Row(
        children: [
          Icon(Icons.error_outline, color: Colors.red[500]),
          const SizedBox(width: 12),
          Expanded(
            child: Text(
              message,
              style: TextStyle(color: Colors.red[700]),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyState() {
    return Container(
      padding: const EdgeInsets.all(32),
      decoration: BoxDecoration(
        color: AppTheme.getBackgroundSecondary(context),
        borderRadius: BorderRadius.circular(16),
      ),
      child: Column(
        children: [
          Icon(Icons.event_available, color: AppTheme.getPrimaryColor(context), size: 32),
          const SizedBox(height: 12),
          Text(
            'No scheduled tasks yet',
            style: TextStyle(color: AppTheme.getTextPrimary(context), fontWeight: FontWeight.w600),
          ),
          const SizedBox(height: 4),
          Text(
            'Tasks assigned to your project will appear here automatically.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.getTextSecondary(context), fontSize: 13),
          ),
        ],
      ),
    );
  }

  Widget _buildFilteredEmptyState({bool isSearchEmpty = false}) {
    return Container(
      padding: const EdgeInsets.all(28),
      decoration: BoxDecoration(
        color: AppTheme.getBackgroundSecondary(context),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppTheme.getPrimaryColor(context).withOpacity(0.08)),
      ),
      child: Column(
        children: [
          Icon(Icons.inbox_outlined, size: 36, color: AppTheme.getTextSecondary(context)),
          const SizedBox(height: 10),
          Text(
            isSearchEmpty ? 'No tasks match your search' : 'No tasks for this view',
            style: TextStyle(fontWeight: FontWeight.w600, color: AppTheme.getTextPrimary(context)),
          ),
          const SizedBox(height: 6),
          Text(
            isSearchEmpty ? 'Try a different keyword or clear the search.' : 'Try switching to a different filter to see other milestones.',
            textAlign: TextAlign.center,
            style: TextStyle(color: AppTheme.getTextSecondary(context)),
          ),
        ],
      ),
    );
  }

  Map<String, int> _computeStats(List<dynamic>? tasks) {
    if (tasks == null) return {'total': 0, 'completed': 0, 'inProgress': 0, 'pending': 0};
    int completed = 0;
    int inProgress = 0;
    int pending = 0;
    for (final task in tasks) {
      final ratio = _taskProgress(task);
      if (ratio >= 0.99) {
        completed++;
      } else if (ratio <= 0.01) {
        pending++;
      } else {
        inProgress++;
      }
    }
    return {
      'total': tasks.length,
      'completed': completed,
      'inProgress': inProgress,
      'pending': pending,
    };
  }

  List<dynamic> _filterTasks(List<dynamic>? tasks) {
    if (tasks == null) return [];
    List<dynamic> filtered;
    switch (_selectedFilter) {
      case TaskStatusFilter.all:
        filtered = tasks;
        break;
      case TaskStatusFilter.inProgress:
        filtered = tasks.where((task) => _taskProgress(task) > 0.01 && _taskProgress(task) < 0.99).toList();
        break;
      case TaskStatusFilter.completed:
        filtered = tasks.where((task) => _taskProgress(task) >= 0.99).toList();
        break;
      case TaskStatusFilter.upcoming:
        filtered = tasks.where((task) => _taskProgress(task) <= 0.01).toList();
        break;
    }

    if (!_isSearching) return filtered;
    final query = _searchQuery.trim().toLowerCase();
    return filtered.where((task) {
      final name = task['task_name']?.toString().toLowerCase() ?? '';
      final note = task['s_note']?.toString().toLowerCase() ?? '';
      final dates = '${task['start_date'] ?? ''} ${task['end_date'] ?? ''}'.toLowerCase();
      final payment = '${task['payment_status'] ?? ''} ${task['payment_status_label'] ?? ''}'.toLowerCase();
      return name.contains(query) || note.contains(query) || dates.contains(query) || payment.contains(query);
    }).toList();
  }

  TaskItem _taskItemFrom(dynamic task) {
    return TaskItem(
      task['task_name'].toString(),
      task['start_date'].toString(),
      task['end_date'].toString(),
      task['sub_tasks'].toString(),
      task['progress'].toString(),
      task['s_note'].toString(),
      paymentStatus: task['payment_status']?.toString(),
      paymentStatusLabel: task['payment_status_label']?.toString(),
    );
  }

  bool get _isSearching => _searchQuery.trim().isNotEmpty;

  double _taskProgress(dynamic task) {
    final total = task['sub_tasks']?.toString().split('^') ?? [];
    final done = task['progress']?.toString().split('|') ?? [];
    if (total.length <= 1) return 0;
    final ratio = (done.length - 1) / (total.length - 1);
    if (ratio.isNaN) return 0;
    return ratio.clamp(0.0, 1.0);
  }

  String _filterLabel(TaskStatusFilter filter) {
    switch (filter) {
      case TaskStatusFilter.all:
        return 'All';
      case TaskStatusFilter.inProgress:
        return 'In progress';
      case TaskStatusFilter.completed:
        return 'Completed';
      case TaskStatusFilter.upcoming:
        return 'Upcoming';
    }
  }
}

Color _iconOnChip(Color background) {
  return background.computeLuminance() > 0.45
      ? const Color(0xFF1C1C1E)
      : Colors.white;
}

class _SummaryCard extends StatelessWidget {
  final String title;
  final String subtitle;
  final String value;
  final IconData icon;
  final List<Color> gradient;
  final Color? valueColor;

  const _SummaryCard({
    required this.title,
    required this.subtitle,
    required this.value,
    required this.icon,
    required this.gradient,
    this.valueColor,
  });

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.of(context).size.width;
    final targetWidth = (width - 56) / 2;
    return Container(
      width: targetWidth < 120 ? double.infinity : targetWidth,
      padding: const EdgeInsets.all(18),
      decoration: BoxDecoration(
        color: AppTheme.darkBackgroundSecondary,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(color: AppTheme.border),
        boxShadow: const [
          BoxShadow(
            color: AppTheme.softShadow,
            blurRadius: 18,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: gradient.isNotEmpty
                      ? gradient.first
                      : const Color(0xFFEEF2FF),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(
                  icon,
                  size: 22,
                  color: _iconOnChip(
                    gradient.isNotEmpty
                        ? gradient.first
                        : const Color(0xFFEEF2FF),
                  ),
                ),
              ),
              const Spacer(),
              Text(
                value,
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w800,
                  color: valueColor ?? AppTheme.navy,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Text(
            title,
            style: TextStyle(
              fontSize: 14.5,
              fontWeight: FontWeight.w800,
              color: AppTheme.darkTextPrimary,
            ),
          ),
          const SizedBox(height: 4),
          Text(
            subtitle,
            style: const TextStyle(
              color: AppTheme.mutedGrey,
              fontSize: 12,
              fontWeight: FontWeight.w500,
            ),
          ),
        ],
      ),
    );
  }
}

class TaskItem extends StatefulWidget {
  final String _taskName;
  final String _startDate;
  final String _endDate;
  final String _subTasks;
  final String _progressStr;
  final String note;
  final String? paymentStatus;
  final String? paymentStatusLabel;

  TaskItem(this._taskName, this._startDate, this._endDate, this._subTasks, this._progressStr, this.note, {this.paymentStatus, this.paymentStatusLabel});

  @override
  TaskItemWidget createState() => TaskItemWidget(_taskName, _startDate, _endDate, _progressStr, _subTasks, note, paymentStatus: paymentStatus, paymentStatusLabel: paymentStatusLabel);
}

class TaskItemWidget extends State<TaskItem> {
  String _taskName;
  String _startDate;
  String _endDate;
  String _subTasks;
  String _progressStr;
  String note;
  String? paymentStatus;
  String? paymentStatusLabel;

  bool _expanded = false;
  late List<String> notes;

  TaskItemWidget(this._taskName, this._startDate, this._endDate, this._progressStr, this._subTasks, this.note, {this.paymentStatus, this.paymentStatusLabel});

  @override
  void initState() {
    super.initState();
    notes = note.split("|");
  }

  double _progress() {
    final total = _subTasks.split("^");
    final done = _progressStr.split("|");
    final percent = (done.length - 1) / (total.length - 1);
    if (percent.isNaN) return 0;
    return percent.clamp(0.0, 1.0);
  }

  @override
  Widget build(BuildContext context) {
    final progressValue = _progress();
    final isCompleted = progressValue >= 0.99;
    final isUpcoming = progressValue <= 0.01;
    var statusLabel = isCompleted
        ? 'Completed'
        : isUpcoming
            ? 'Upcoming'
            : 'In progress';
    var statusColor = isCompleted
        ? Colors.green[600]!
        : isUpcoming
            ? Colors.red[600]!
            : Colors.orange[600]!;
    var statusIcon = isCompleted ? Icons.check : (isUpcoming ? Icons.pending : Icons.run_circle);
    final rawPayment = (paymentStatus ?? '').trim();
    if (rawPayment.isNotEmpty) {
      final status = normalizePaymentStageStatus(rawPayment);
      statusLabel = status == 'schedule'
          ? 'Schedule'
          : ((paymentStatusLabel ?? '').trim().isEmpty
              ? paymentStageLabel(status)
              : paymentStatusLabel!.trim());
      switch (status) {
        case 'paid':
          statusColor = Colors.green[600]!;
          statusIcon = Icons.check;
          break;
        case 'in review':
          statusColor = const Color(0xFF4F46E5);
          statusIcon = Icons.hourglass_top;
          break;
        case 'schedule':
          statusColor = Colors.grey[600]!;
          statusIcon = Icons.event_note;
          break;
        default:
          statusColor = Colors.red[600]!;
          statusIcon = Icons.pending;
      }
    }

    return Container(
      margin: const EdgeInsets.symmetric(vertical: 8),
      decoration: BoxDecoration(
        color: AppTheme.getBackgroundSecondary(context),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: AppTheme.getPrimaryColor(context).withOpacity(0.06)),
      ),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(20),
          onTap: () => setState(() => _expanded = !_expanded),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: statusColor.withOpacity(0.12),
                        borderRadius: BorderRadius.circular(14),
                      ),
                      child: Icon(statusIcon, color: statusColor, size: 20),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _taskName,
                            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 4),
                          Text(
                            _formatDateRange(_startDate, _endDate),
                            style: TextStyle(color: AppTheme.getTextSecondary(context), fontSize: 13),
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      decoration: BoxDecoration(
                        color: statusColor.withOpacity(0.15),
                        borderRadius: BorderRadius.circular(30),
                      ),
                      child: Text(
                        statusLabel,
                        style: TextStyle(color: statusColor, fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Icon(_expanded ? Icons.expand_less : Icons.expand_more, color: AppTheme.getTextSecondary(context)),
                  ],
                ),
                AnimatedSize(
                  duration: const Duration(milliseconds: 250),
                  curve: Curves.easeInOut,
                  child: _expanded
                      ? Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: Column(
                            children: [
                              _buildProgressSection(progressValue),
                              const SizedBox(height: 12),
                              _buildSubTaskList(),
                            ],
                          ),
                        )
                      : const SizedBox(),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildProgressSection(double progressValue) {
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.backgroundPrimaryLight,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text('Progress', style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
          const SizedBox(height: 8),
          LinearPercentIndicator(
            lineHeight: 10,
            percent: progressValue,
            animation: true,
            animationDuration: 600,
            barRadius: const Radius.circular(8),
            backgroundColor: Colors.grey[300],
            progressColor: AppTheme.getPrimaryColor(context),
          ),
          const SizedBox(height: 6),
          Text('${(progressValue * 100).round()}% complete', style: TextStyle(color: AppTheme.getTextSecondary(context), fontSize: 12)),
        ],
      ),
    );
  }

  Widget _buildSubTaskList() {
    final subTasks = _subTasks.split("^");
    final entries = subTasks.where((element) => element.trim().isNotEmpty).toList();
    if (entries.isEmpty) {
      return Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppTheme.getBackgroundSecondary(context),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: AppTheme.getPrimaryColor(context).withOpacity(0.05)),
        ),
        child: Text(
          'No sub-tasks defined for this milestone.',
          style: TextStyle(color: AppTheme.getTextSecondary(context), fontSize: 13),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.getBackgroundSecondary(context),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.getPrimaryColor(context).withOpacity(0.05)),
      ),
      child: Column(
        children: List.generate(entries.length, (index) {
          final parts = entries[index].split("|");
          if (parts.length < 3) return const SizedBox.shrink();
          final taskLabel = parts[0];
          final start = _formatInlineDate(parts[1]);
          final end = _formatInlineDate(parts[2]);
          final noteLine = notes.length > index && notes[index].trim().isNotEmpty ? notes[index].trim() : null;
          return Padding(
            padding: EdgeInsets.only(top: index == 0 ? 0 : 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.radio_button_checked, size: 18, color: AppTheme.getPrimaryColor(context).withOpacity(0.7)),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '$taskLabel',
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                          ),
                          Text(
                            '$start • $end',
                            style: TextStyle(color: AppTheme.getTextSecondary(context), fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                if (noteLine != null)
                  Padding(
                    padding: const EdgeInsets.only(left: 26, top: 4),
                    child: Text(
                      'buildAhome: $noteLine',
                      style: TextStyle(color: AppTheme.getTextSecondary(context), fontSize: 12),
                    ),
                  ),
              ],
            ),
          );
        }),
      ),
    );
  }

  String _formatDateRange(String start, String end) {
    final startLabel = _formatInlineDate(start);
    final endLabel = _formatInlineDate(end);
    if (startLabel == null && endLabel == null) return 'Schedule not set';
    if (startLabel != null && endLabel != null) return '$startLabel • $endLabel';
    return startLabel ?? endLabel!;
  }

  String? _formatInlineDate(String raw) {
    if (raw.trim().isEmpty) return null;
    try {
      final date = DateTime.parse(raw);
      return DateFormat('dd MMM').format(date);
    } catch (_) {
      return null;
    }
  }
}

enum SlideDirection { leftToRight, rightToLeft, topToBottom, bottomToTop }

class AnimatedWidgetSlide extends StatefulWidget {
  final Widget child;
  final SlideDirection direction;
  final Duration duration;

  const AnimatedWidgetSlide({
    super.key,
    required this.child,
    required this.direction,
    required this.duration,
  });

  @override
  _AnimatedWidgetSlideState createState() => _AnimatedWidgetSlideState();
}

class _AnimatedWidgetSlideState extends State<AnimatedWidgetSlide> with SingleTickerProviderStateMixin {
  late AnimationController _animationController;
  late Animation<Offset> _slideAnimation;

  @override
  void initState() {
    super.initState();
    _animationController = AnimationController(
      vsync: this,
      duration: widget.duration,
    );

    switch (widget.direction) {
      case SlideDirection.leftToRight:
        _slideAnimation = Tween<Offset>(begin: const Offset(-1.0, 0.0), end: Offset.zero).animate(CurvedAnimation(parent: _animationController, curve: Curves.easeIn));
        break;
      case SlideDirection.rightToLeft:
        _slideAnimation = Tween<Offset>(begin: const Offset(1.0, 0.0), end: Offset.zero).animate(CurvedAnimation(parent: _animationController, curve: Curves.easeIn));
        break;
      case SlideDirection.topToBottom:
        _slideAnimation = Tween<Offset>(begin: const Offset(0.0, -1.0), end: Offset.zero).animate(CurvedAnimation(parent: _animationController, curve: Curves.easeInOut));
        break;
      case SlideDirection.bottomToTop:
        _slideAnimation = Tween<Offset>(begin: const Offset(0.0, 1.0), end: Offset.zero).animate(CurvedAnimation(parent: _animationController, curve: Curves.easeInOut));
        break;
    }

    _animationController.forward();
  }

  @override
  Widget build(BuildContext context) {
    return SlideTransition(
      position: _slideAnimation,
      child: widget.child,
    );
  }

  @override
  void dispose() {
    _animationController.dispose();
    super.dispose();
  }
}

