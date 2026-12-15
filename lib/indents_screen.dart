import 'package:buildAhome/edit_indent.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'widgets/confirmation.dart';
import 'providers/apis.dart';
import "ShowAlert.dart";
import 'package:intl/intl.dart';
import 'package:file_picker/file_picker.dart';
import 'dart:async';
import 'app_theme.dart';
import 'user_facing_error.dart';
import 'widgets/searchable_select.dart';
import 'widgets/full_screen_message.dart';
import 'widgets/full_screen_progress.dart';
import 'widgets/themed_scaffold.dart';
import 'services/data_provider.dart';
import 'services/indent_units.dart';
import 'services/indent_dimensions.dart';
import 'indent_proof.dart';
import 'indent_list_helpers.dart';
import 'services/offline/offline_upload_queue.dart';

const int kIndentsCreateTab = 0;
const int kIndentsViewOpenTab = 1;
const int kIndentsMyIndentsTab = 2;
const int kIndentsIndentProofTab = 3;

/// Action ids backend may send for PC/APC indent review tasks.
const Set<String> kIndentReviewApproveActionIds = {
  'indent_review_approve',
  'indent_pc_approve',
  'indent_apc_approve',
  'review_approve_indent',
};

bool isIndentReviewApproveScreenValue(dynamic value) {
  final normalized = value?.toString().trim().toLowerCase() ?? '';
  if (normalized.isEmpty) return false;
  return normalized == 'indents_view_open' ||
      normalized == 'indent_view_open' ||
      normalized == 'view_open_indents' ||
      normalized == 'view_open' ||
      normalized.contains('indents_view_open') ||
      normalized.contains('view_open_indent');
}

bool isIndentReviewApproveActionId(String? id) {
  final normalized = (id ?? '').trim();
  return kIndentReviewApproveActionIds.contains(normalized);
}

/// PC/APC task: review & approve a site-engineer indent in View Open.
bool isIndentReviewApproveTask(Map task) {
  final title =
      '${task['title'] ?? ''} ${task['s_title'] ?? ''} ${task['name'] ?? ''}'
          .toLowerCase();
  if (title.contains('site proof') || title.contains('indent proof')) {
    return false;
  }

  final category =
      '${task['category'] ?? ''} ${task['task_category'] ?? ''}'.toLowerCase();
  if (category.contains('check_approve_indent')) return true;

  for (final key in const [
    'native_screen',
    'wf_native_screen',
    'open_tab',
    'redirect_page',
    'action_id',
  ]) {
    if (key == 'action_id') {
      if (isIndentReviewApproveActionId(task[key]?.toString())) return true;
      continue;
    }
    if (isIndentReviewApproveScreenValue(task[key])) return true;
  }

  final actions = task['workflow_actions'] ??
      task['workflow_task_actions'] ??
      task['actions'];
  if (actions is List) {
    for (final raw in actions) {
      if (raw is! Map) continue;
      final action = Map<String, dynamic>.from(raw);
      if (isIndentReviewApproveActionId(action['id']?.toString())) {
        return true;
      }
      for (final key in const [
        'native_screen',
        'wf_native_screen',
        'open_tab',
        'redirect_page',
      ]) {
        if (isIndentReviewApproveScreenValue(action[key])) return true;
      }
    }
  }

  if (title.contains('review and approve the indent')) return true;
  if (title.contains('review') &&
      title.contains('approve') &&
      title.contains('indent') &&
      !title.contains('proof')) {
    return true;
  }
  return false;
}

Future<void> openIndentViewOpenScreen(
  BuildContext context, {
  required String indentId,
  String? projectId,
  String? projectName,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => IndentsScreenLayout(
        initialTab: kIndentsViewOpenTab,
        initialIndentId: indentId,
        initialProjectId: projectId,
        initialProjectName: projectName,
      ),
    ),
  );
}

Future<void> openIndentViewOpenFromTask(
  BuildContext context,
  Map task, {
  Map<String, dynamic>? action,
}) async {
  final indentId = indentProofIndentId(task, action: action)?.trim() ?? '';
  if (indentId.isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Missing indent id for this review task.'),
          backgroundColor: Colors.red,
        ),
      );
    }
    return;
  }
  final projectId = (task['project_id'] ?? task['projectId'] ?? '')
      .toString()
      .trim();
  final projectName = (task['project_name'] ?? task['client_name'] ?? '')
      .toString()
      .trim();
  await openIndentViewOpenScreen(
    context,
    indentId: indentId,
    projectId: projectId.isEmpty ? null : projectId,
    projectName: projectName.isEmpty ? null : projectName,
  );
}

Future<void> openIndentProofScreen(
  BuildContext context, {
  required String indentId,
}) {
  return Navigator.of(context).push(
    MaterialPageRoute(
      builder: (_) => IndentsScreenLayout(
        initialTab: kIndentsIndentProofTab,
        initialIndentId: indentId,
      ),
    ),
  );
}

Future<void> openIndentProofFromTask(
  BuildContext context,
  Map task, {
  Map<String, dynamic>? action,
}) async {
  final indentId = indentProofIndentId(task, action: action)?.trim() ?? '';
  if (indentId.isEmpty) {
    if (context.mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Missing indent id for indent proof.'),
          backgroundColor: Colors.red,
        ),
      );
    }
    return;
  }
  await openIndentProofScreen(context, indentId: indentId);
}

class IndentsScreenLayout extends StatelessWidget {
  final int initialTab;
  final String? initialProjectId;
  final String? initialProjectName;
  final String? initialIndentId;

  const IndentsScreenLayout({
    Key? key,
    this.initialTab = 0,
    this.initialProjectId,
    this.initialProjectName,
    this.initialIndentId,
  }) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return ThemedScaffold(
      title: 'Indents',
      body: SafeArea(
        child: IndentsScreen(
          initialTab: initialTab,
          initialProjectId: initialProjectId,
          initialProjectName: initialProjectName,
          initialIndentId: initialIndentId,
        ),
      ),
    );
  }
}

class IndentsScreen extends StatefulWidget {
  final int initialTab;
  final String? initialProjectId;
  final String? initialProjectName;
  final String? initialIndentId;

  const IndentsScreen({
    Key? key,
    this.initialTab = 0,
    this.initialProjectId,
    this.initialProjectName,
    this.initialIndentId,
  }) : super(key: key);

  @override
  IndentsScreenState createState() {
    return IndentsScreenState();
  }
}

class IndentsScreenState extends State<IndentsScreen> {
  late int selectedTab; // 0: Create, 1: View Open, 2: My Indents, 3: Indent Proof
  final GlobalKey<ViewOpenIndentsTabState> _viewOpenIndentsKey =
      GlobalKey<ViewOpenIndentsTabState>();
  String? _userRole;
  bool _roleLoaded = false;

  bool get _showIndentProofTab => showIndentProofTabForRole(_userRole);

  @override
  void initState() {
    super.initState();
    final tab = widget.initialTab;
    selectedTab = (tab >= 0 && tab <= kIndentsIndentProofTab) ? tab : 0;
    _loadRole();
  }

  Future<void> _loadRole() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _userRole = prefs.getString('role');
      _roleLoaded = true;
      if (!_showIndentProofTab && selectedTab == kIndentsIndentProofTab) {
        selectedTab = kIndentsMyIndentsTab;
      }
    });
  }

  void _refreshViewOpenIndents() {
    _viewOpenIndentsKey.currentState?.call();
  }

  @override
  Widget build(BuildContext context) {
    final showProofChip = _roleLoaded && _showIndentProofTab;
    return Column(
      children: [
        // Filter chip tabs
        Container(
          height: 100,
          padding: EdgeInsets.symmetric(horizontal: 15, vertical: 15),
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              _buildFilterChip('Create', 0),
              SizedBox(width: 10),
              _buildFilterChip('View Open', 1),
              SizedBox(width: 10),
              _buildFilterChip('My Indents', 2),
              if (showProofChip) ...[
                SizedBox(width: 10),
                _buildFilterChip('Indent Proof', 3),
              ],
            ],
          ),
        ),
        // Content based on selected tab
        Expanded(
          child: IndexedStack(
            index: selectedTab,
            children: [
              CreateIndentTab(
                onIndentCreated: _refreshViewOpenIndents,
                initialProjectId: widget.initialProjectId,
                initialProjectName: widget.initialProjectName,
              ),
              ViewOpenIndentsTab(
                key: _viewOpenIndentsKey,
                initialProjectId: widget.initialProjectId,
                initialProjectName: widget.initialProjectName,
                // Only focus/approve path — do not also feed Indent Proof.
                initialIndentId: widget.initialTab == kIndentsViewOpenTab
                    ? widget.initialIndentId
                    : null,
              ),
              MyIndentsTab(
                initialProjectId: widget.initialProjectId,
                initialProjectName: widget.initialProjectName,
                initialIndentId: widget.initialTab == kIndentsMyIndentsTab
                    ? widget.initialIndentId
                    : null,
              ),
              IndentProofTab(
                // Only auto-open proof detail when deeplink asked for proof tab.
                initialIndentId: widget.initialTab == kIndentsIndentProofTab
                    ? widget.initialIndentId
                    : null,
                initialProjectId: widget.initialProjectId,
                initialProjectName: widget.initialProjectName,
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildFilterChip(String label, int index) {
    final isSelected = selectedTab == index;
    return FilterChip(
      label: Text(label),
      selected: isSelected,
      onSelected: (selected) {
        setState(() {
          selectedTab = index;
        });
      },
      // Set width to 100%
      selectedColor: AppTheme.getPrimaryColor(context),
      checkmarkColor: Colors.white,
      backgroundColor: Theme.of(context).colorScheme.surface,
      labelStyle: TextStyle(
        color: isSelected ? Colors.white : AppTheme.getTextPrimary(context),
        fontWeight: isSelected ? FontWeight.bold : FontWeight.normal,
        fontSize: 14,
      ),
      padding: EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: BorderSide(
          color: isSelected 
              ? AppTheme.getPrimaryColor(context) 
              : AppTheme.getPrimaryColor(context).withOpacity(0.3),
          width: isSelected ? 2 : 1,
        ),
      ),
    );
  }
}

// Create Indent Tab
class CreateIndentTab extends StatefulWidget {
  final VoidCallback? onIndentCreated;
  final String? initialProjectId;
  final String? initialProjectName;

  const CreateIndentTab({
    Key? key,
    this.onIndentCreated,
    this.initialProjectId,
    this.initialProjectName,
  }) : super(key: key);

  @override
  CreateIndentTabState createState() {
    return CreateIndentTabState();
  }
}

class CreateIndentTabState extends State<CreateIndentTab> {
  var user_id;
  var selectedProject;
  var projectId;
  var selectedMaterial;
  var unit = 'Unit';
  var quantityTextController = new TextEditingController();
  var purposeTextController = new TextEditingController();
  var reasonCommentTextController = new TextEditingController();
  var diffCostTextController = new TextEditingController(text: '0');
  var approvalTaken = false;
  var attachedFileName = '';
  var attachedFile;
  var projects = [];
  var materials = [];

  // Upload progress tracking
  double uploadProgress = 0.0;
  String? uploadError;
  String? uploadErrorMessage;
  bool isUploading = false;

  // PageView and step management
  late PageController _pageController;
  int _currentStep = 0;
  final int _totalSteps = 6;

  // Material units list
  List<String> materialUnits = IndentUnits.units;

  // Server-controlled dimensions (e.g. Steel -> 8mm Dia TMT Bar). Empty = plain quantity.
  List<IndentDimension> dimensionOptions = [];
  final List<String?> dimRowLabels = [];
  final List<TextEditingController> dimRowQty = [];
  int _dimRequestId = 0;

  bool get _useDims => dimensionOptions.isNotEmpty;

  bool get _dimRowsValid =>
      dimRowLabels.isNotEmpty &&
      List.generate(dimRowLabels.length, (i) => i).every((i) =>
          dimRowLabels[i] != null &&
          (double.tryParse(dimRowQty[i].text.trim()) ?? 0) > 0);

  void _clearDimRows() {
    for (final c in dimRowQty) {
      c.dispose();
    }
    dimRowQty.clear();
    dimRowLabels.clear();
  }

  void _addDimRow() {
    dimRowLabels.add(null);
    dimRowQty.add(TextEditingController());
  }

  void _removeDimRow(int i) {
    dimRowQty[i].dispose();
    dimRowQty.removeAt(i);
    dimRowLabels.removeAt(i);
    if (dimRowLabels.isEmpty) _addDimRow();
    _syncDimTotal();
  }

  /// Keeps the existing quantity field = total of all rows (used by submit/preview).
  void _syncDimTotal() {
    if (!_useDims) return;
    final t = IndentDimensions.total(dimRowQty.map((c) => c.text).toList());
    quantityTextController.text = t > 0 ? IndentDimensions.formatNumber(t) : '';
  }

  Future<void> _loadDimensions(String material) async {
    final reqId = ++_dimRequestId;
    setState(() {
      dimensionOptions = [];
      _clearDimRows();
    });
    final dims = await IndentDimensions.forMaterial(material);
    if (!mounted || reqId != _dimRequestId || selectedMaterial != material) return;
    setState(() {
      dimensionOptions = dims;
      _clearDimRows();
      if (dims.isNotEmpty) {
        _addDimRow();
        quantityTextController.text = '';
      }
    });
  }

  String _dimShort(String label) {
    for (final d in dimensionOptions) {
      if (d.label == label) return d.shortLabel;
    }
    return label;
  }

  @override
  void initState() {
    super.initState();
    _pageController = PageController(initialPage: 0);
    call();
    loadProjects();
    loadMaterials();
    IndentUnits.load().then((u) {
      if (mounted) setState(() => materialUnits = u);
    });
  }

  @override
  void dispose() {
    _pageController.dispose();
    quantityTextController.dispose();
    _clearDimRows();
    purposeTextController.dispose();
    reasonCommentTextController.dispose();
    diffCostTextController.dispose();
    super.dispose();
  }

  void _nextStep() {
    if (_currentStep == 2 && _useDims && !_dimRowsValid) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text('Select a dimension and enter a quantity in every row'),
      ));
      return;
    }
    if (_currentStep == 0 && selectedProject == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select a project')),
      );
      return;
    }
    if (_currentStep < _totalSteps - 1) {
      _pageController.nextPage(
        duration: Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    }
  }

  void _previousStep() {
    if (_currentStep > 0) {
      _pageController.previousPage(
        duration: Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
    }
  }

  call() async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    user_id = prefs.getString('user_id');
  }

  bool get _projectLocked =>
      (widget.initialProjectId?.trim().isNotEmpty ?? false);

  void loadProjects() async {
    await DataProvider().loadProjects(force: false);
    if (!mounted) return;
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      projects = DataProvider().projects;
      if (_projectLocked) {
        _applyInitialProjectSelection();
        if (selectedProject == null) {
          _selectProject(
            prefs.getString('project_id'),
            prefs.getString('client_name'),
          );
        }
      }
    });
  }

  void _applyInitialProjectSelection() {
    _selectProject(widget.initialProjectId, widget.initialProjectName);
  }

  void _selectProject(String? rawId, String? rawName) {
    final id = rawId?.trim() ?? '';
    if (id.isEmpty) return;

    Map? match;
    for (final project in projects) {
      if (project is Map && project['id']?.toString().trim() == id) {
        match = project;
        break;
      }
    }

    if (match != null) {
      selectedProject = match;
      projectId = match['id'].toString();
      return;
    }

    final name = rawName?.trim() ?? '';
    selectedProject = {
      'id': id,
      'name': name.isNotEmpty ? name : 'Current project',
    };
    projectId = id;
  }

  String _projectLabel(dynamic project) {
    if (project is! Map) return project?.toString() ?? '';
    for (final key in const ['name', 'client_name', 'project_name']) {
      final text = project[key]?.toString().trim() ?? '';
      if (text.isNotEmpty && text.toLowerCase() != 'null') return text;
    }
    return 'Project';
  }

  Future<void> _pickProject() async {
    if (projects.isEmpty) {
      await DataProvider().loadProjects(force: true);
      if (!mounted) return;
      setState(() {
        projects = DataProvider().projects;
      });
    }
    if (!mounted) return;
    final result = await SearchableSelect.show(
      context: context,
      title: 'Select Project',
      items: projects,
      itemLabel: _projectLabel,
      selectedItem: selectedProject,
    );
    if (result is! Map || !mounted) return;
    setState(() {
      selectedProject = Map<String, dynamic>.from(result);
      projectId = result['id']?.toString();
    });
  }

  void loadMaterials() async {
    try {
      var url = "https://office.buildahome.in/API/get_materials";
      var response = await http.get(Uri.parse(url));
      if (response.statusCode == 200) {
        var res = jsonDecode(response.body);
        setState(() {
          materials = res['materials'] ?? [];
        });
      }
    } catch (e) {
      print('[CreateIndentTab] Error loading materials: $e');
    }
  }

  void getFile() async {
    try {
      var res = await FilePicker.platform.pickFiles(allowMultiple: false);
      var file = res?.files.first;
      if (file != null && file.path != null) {
        setState(() {
          attachedFile = file;
          var fileSplit = file.path?.split('/');
          attachedFileName = fileSplit != null && fileSplit.isNotEmpty
              ? fileSplit[fileSplit.length - 1]
              : 'Unknown file';
        });
      } else {
        setState(() {
          attachedFileName = '';
          attachedFile = null;
        });
      }
    } catch (e) {
      print('[CreateIndentTab] Error picking file: $e');
      if (mounted) {
        await Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => FullScreenMessage(
              title: 'Error',
              message: userFacingError(e, fallback: 'Failed to pick file.'),
              icon: Icons.error_outline,
              iconColor: Colors.red,
              buttonText: 'OK',
              onButtonPressed: () => Navigator.pop(context),
            ),
          ),
        );
      }
    }
  }

  bool _isNumeric(String str) {
    return double.tryParse(str) != null;
  }

  List<String> _getStepTitles() {
    return [
      'Comment',
      'Select Material',
      'Quantity & Unit',
      'Details',
      'Attachment',
      'Preview',
    ];
  }

  List<String> _getStepInstructions() {
    return [
      'Add an optional comment',
      'Select the material you need',
      'Enter quantity and select unit',
      'Enter difference cost, approval status, and purpose',
      'Add an attachment file (optional)',
      'Review all information before submitting',
    ];
  }

  bool _isStepCompleted(int stepIndex) {
    switch (stepIndex) {
      case 0:
        return reasonCommentTextController.text.trim().isNotEmpty ||
            _currentStep > 0;
      case 1:
        return selectedMaterial != null && selectedMaterial.isNotEmpty;
      case 2:
        return quantityTextController.text.trim().isNotEmpty && unit != 'Unit';
      case 3:
        return purposeTextController.text.trim().isNotEmpty;
      case 4:
        // Optional: green only after attached, or after user continues past it
        return attachedFileName.isNotEmpty || _currentStep > 4;
      case 5:
        // Preview step is completed if all required steps are completed
        return selectedProject != null &&
               selectedMaterial != null &&
               quantityTextController.text.trim().isNotEmpty &&
               unit != 'Unit' &&
               purposeTextController.text.trim().isNotEmpty;
      default:
        return false;
    }
  }

  Widget _buildStepIndicator() {
    final stepTitles = _getStepTitles();
    final stepInstructions = _getStepInstructions();
    
    return Container(
      padding: EdgeInsets.symmetric(horizontal: 12, vertical: 16),
      decoration: BoxDecoration(
        color: AppTheme.getBackgroundSecondary(context),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 4,
            offset: Offset(0, 2),
          ),
        ],
      ),
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: List.generate(_totalSteps, (index) {
            final isActive = index == _currentStep;
            final isCompleted = _isStepCompleted(index);
            final isLast = index == _totalSteps - 1;
            
            return Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Step circle and text
                Container(
                  width: MediaQuery.of(context).size.width / _totalSteps - 20,
                  constraints: BoxConstraints(minWidth: 80, maxWidth: 120),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 36,
                        height: 36,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: isCompleted
                              ? Colors.green
                              : isActive
                                  ? AppTheme.getPrimaryColor(context)
                                  : AppTheme.getBackgroundSecondary(context),
                          border: Border.all(
                            color: isCompleted
                                ? Colors.green
                                : isActive
                                    ? AppTheme.getPrimaryColor(context)
                                    : AppTheme.getTextSecondary(context).withOpacity(0.3),
                            width: 2.5,
                          ),
                        ),
                        child: Center(
                          child: isCompleted
                              ? Icon(Icons.check, color: Colors.white, size: 18)
                              : Text(
                                  '${index + 1}',
                                  style: TextStyle(
                                    color: isActive
                                        ? Colors.white
                                        : AppTheme.getTextSecondary(context),
                                    fontSize: 14,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                        ),
                      ),
                      SizedBox(height: 6),
                      // Step title
                      Text(
                        stepTitles[index],
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: isActive ? FontWeight.bold : FontWeight.w500,
                          color: isCompleted
                              ? Colors.green
                              : isActive
                                  ? AppTheme.getPrimaryColor(context)
                                  : AppTheme.getTextSecondary(context),
                        ),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      SizedBox(height: 3),
                      // Step instruction
                      Text(
                        stepInstructions[index],
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          fontSize: 9,
                          color: AppTheme.getTextSecondary(context),
                          height: 1.2,
                        ),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                    ],
                  ),
                ),
                // Connector line
                if (!isLast)
                  Container(
                    width: 20,
                    height: 2,
                    margin: EdgeInsets.only(top: 17, left: 4, right: 4),
                    decoration: BoxDecoration(
                      color: isCompleted
                          ? Colors.green
                          : AppTheme.getTextSecondary(context).withOpacity(0.2),
                    ),
                  ),
              ],
            );
          }),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      children: [
        // Horizontal step indicator at top
        _buildStepIndicator(),
        // PageView content
        Expanded(
          child: PageView(
            controller: _pageController,
            onPageChanged: (index) {
              setState(() {
                _currentStep = index;
              });
              // Retry dimensions on entering Quantity & Unit if none loaded yet.
              if (index == 2 && !_useDims && selectedMaterial != null && selectedMaterial.toString().isNotEmpty) {
                _loadDimensions(selectedMaterial.toString());
              }
            },
            children: [
              _buildStep2Comment(),
              _buildStep3Material(),
              _buildStep4QuantityUnit(),
              _buildStep5Details(),
              _buildStep6Attachment(),
              _buildStep7Preview(),
            ],
          ),
        ),
        // Navigation buttons
        _buildNavigationButtons(),
      ],
    );
  }

  Widget _buildNavigationButtons() {
    final showSkip = _currentStep == 0 &&
        selectedProject != null &&
        reasonCommentTextController.text.trim().isEmpty;
    return Container(
      padding: EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: AppTheme.getBackgroundSecondary(context),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.1),
            blurRadius: 8,
            offset: Offset(0, -2),
          ),
        ],
      ),
      child: Row(
        children: [
          if (_currentStep > 0)
            Expanded(
              child: Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: _previousStep,
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    padding: EdgeInsets.symmetric(vertical: 14),
                    decoration: BoxDecoration(
                      color: AppTheme.getBackgroundPrimary(context),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: AppTheme.getPrimaryColor(context).withOpacity(0.3),
                      ),
                    ),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Icon(
                          Icons.arrow_back,
                          color: AppTheme.getPrimaryColor(context),
                          size: 20,
                        ),
                        SizedBox(width: 8),
                        Text(
                          'Back',
                          style: TextStyle(
                            color: AppTheme.getPrimaryColor(context),
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          if (_currentStep > 0) SizedBox(width: 12),
          Expanded(
            flex: _currentStep == 0 ? 1 : 1,
            child: Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: isUploading
                    ? null
                    : (_currentStep == _totalSteps - 1
                        ? () async {
                            // Submit logic
                            await _handleSubmit();
                          }
                        : _nextStep),
                borderRadius: BorderRadius.circular(12),
                child: Container(
                  padding: EdgeInsets.symmetric(vertical: 14),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        AppTheme.getPrimaryColor(context),
                        AppTheme.primaryColorConstDark,
                      ],
                    ),
                    borderRadius: BorderRadius.circular(12),
                    boxShadow: [
                      BoxShadow(
                        color: AppTheme.getPrimaryColor(context).withOpacity(0.3),
                        blurRadius: 8,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (isUploading) ...[
                        SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                          ),
                        ),
                        SizedBox(width: 12),
                        Text(
                          'Submitting...',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ] else if (_currentStep == _totalSteps - 1) ...[
                        Icon(
                          Icons.cloud_upload,
                          color: Colors.white,
                          size: 20,
                        ),
                        SizedBox(width: 8),
                        Text(
                          'Submit',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                      ] else ...[
                        Text(
                          showSkip ? 'Skip' : 'Next',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        SizedBox(width: 8),
                        Icon(
                          showSkip ? Icons.skip_next : Icons.arrow_forward,
                          color: Colors.white,
                          size: 20,
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _handleSubmit() async {
    // Validation
    if (selectedProject == null) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => FullScreenMessage(
            title: 'Validation Error',
            message: 'Please select a project',
            icon: Icons.error_outline,
            iconColor: Colors.red,
            buttonText: 'OK',
            onButtonPressed: () => Navigator.pop(context),
          ),
        ),
      );
      return;
    }

    if (selectedMaterial == null || selectedMaterial.isEmpty) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => FullScreenMessage(
            title: 'Validation Error',
            message: 'Please select a material',
            icon: Icons.error_outline,
            iconColor: Colors.red,
            buttonText: 'OK',
            onButtonPressed: () => Navigator.pop(context),
          ),
        ),
      );
      _pageController.animateToPage(
        1,
        duration: Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
      return;
    }

    if (quantityTextController.text.trim() == '') {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => FullScreenMessage(
            title: 'Validation Error',
            message: 'Please enter quantity',
            icon: Icons.error_outline,
            iconColor: Colors.red,
            buttonText: 'OK',
            onButtonPressed: () => Navigator.pop(context),
          ),
        ),
      );
      _pageController.animateToPage(
        2,
        duration: Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
      return;
    }

    if (!_isNumeric(quantityTextController.text.trim())) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => FullScreenMessage(
            title: 'Validation Error',
            message: 'Please enter valid data for quantity',
            icon: Icons.error_outline,
            iconColor: Colors.red,
            buttonText: 'OK',
            onButtonPressed: () => Navigator.pop(context),
          ),
        ),
      );
      return;
    }

    if (unit == 'Unit') {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => FullScreenMessage(
            title: 'Validation Error',
            message: 'Please select a unit',
            icon: Icons.error_outline,
            iconColor: Colors.red,
            buttonText: 'OK',
            onButtonPressed: () => Navigator.pop(context),
          ),
        ),
      );
      _pageController.animateToPage(
        2,
        duration: Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
      return;
    }

    if (!_isNumeric(diffCostTextController.text.trim())) {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => FullScreenMessage(
            title: 'Validation Error',
            message: 'Please enter valid data for difference cost',
            icon: Icons.error_outline,
            iconColor: Colors.red,
            buttonText: 'OK',
            onButtonPressed: () => Navigator.pop(context),
          ),
        ),
      );
      return;
    }

    if (purposeTextController.text.trim() == '') {
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => FullScreenMessage(
            title: 'Validation Error',
            message: 'Please enter purpose for indent',
            icon: Icons.error_outline,
            iconColor: Colors.red,
            buttonText: 'OK',
            onButtonPressed: () => Navigator.pop(context),
          ),
        ),
      );
      _pageController.animateToPage(
        3,
        duration: Duration(milliseconds: 300),
        curve: Curves.easeInOut,
      );
      return;
    }

    if (!mounted) return;
    setState(() {
      isUploading = true;
      uploadProgress = 0.0;
      uploadError = null;
      uploadErrorMessage = null;
    });

    try {
      // Show progress dialog
      showUploadProgressDialog(0.0);

      DateTime now = DateTime.now();
      String formattedDate = DateFormat('EEEE d MMMM H:m').format(now);
      var url = 'https://office.buildahome.in/API/create_indent';
      final body = <String, String>{
        'project_id': projectId.toString(),
        'material': selectedMaterial.toString(),
        'quantity': quantityTextController.text.trim(),
        'unit': unit.toString(),
        'differenceCost': diffCostTextController.text.trim(),
        'purpose': _purposeWithDims(),
        'approvalTaken': approvalTaken ? '1' : '0',
        'user_id': user_id?.toString() ?? '',
        'timestamp': formattedDate,
      };
      final reasonComment = reasonCommentTextController.text.trim();
      if (reasonComment.isNotEmpty) {
        body['reason_comment'] = reasonComment;
      }
      var response = await http.post(Uri.parse(url), body: body).timeout(
        Duration(seconds: 30),
        onTimeout: () {
          throw TimeoutException('Request timeout');
        },
      );

      print(response.body);
      var responseBody = jsonDecode(response.body);
      
      if (responseBody['message'] == 'failure') {
        _dismissUploadDialog();
        if (!mounted) return;
        setState(() {
          isUploading = false;
        });
        Navigator.push(
          context,
          MaterialPageRoute(
            builder: (context) => FullScreenMessage(
              title: 'Error',
              message: 'Indent failed. ${responseBody['reason'] ?? 'Unknown error'}',
              icon: Icons.error_outline,
              iconColor: Colors.red,
              buttonText: 'OK',
              onButtonPressed: () => Navigator.pop(context),
            ),
          ),
        );
        return;
      }

      var indentId = responseBody['indent_id'];
      
      // Upload file if attached
      if (attachedFileName != '' && attachedFile != null && attachedFile.path != null) {
        showUploadProgressDialog(0.5);
        
        try {
          var uri = Uri.parse("https://office.buildahome.in/API/indent_file_uplpoad");
          var request = new http.MultipartRequest("POST", uri);
          var pic = await http.MultipartFile.fromPath("file", attachedFile.path);
          request.files.add(pic);
          request.fields['indent_id'] = indentId.toString();
          
          var fileResponse = await request.send().timeout(
            Duration(seconds: 60),
            onTimeout: () {
              throw TimeoutException('File upload timeout');
            },
          );
          
          var responseData = await fileResponse.stream.toBytes();
          var responseString = String.fromCharCodes(responseData);
          print(responseString);
        } catch (e) {
          print('[CreateIndentTab] File upload error: $e');
          // Continue even if file upload fails
          if (isConnectionError(e) || !await OfflineUploads.instance.isOnline()) {
            try {
              await OfflineUploads.instance.enqueue(
                kind: 'indent_file',
                title: 'Indent attachment',
                steps: [
                  OfflineStep(
                    encoding: 'multipart',
                    url: "https://office.buildahome.in/API/indent_file_uplpoad",
                    fields: {'indent_id': indentId.toString()},
                    files: [OfflineFilePart(field: 'file', path: attachedFile.path)],
                    success: 'indent_file',
                    clientIdField: 'client_upload_id',
                  ),
                ],
              );
              if (mounted) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(content: Text(offlineQueuedMessage)),
                );
              }
            } catch (_) {}
          }
        }
      }

      _dismissUploadDialog();
      if (!mounted) return;
      
      setState(() {
        isUploading = false;
        // Reset form
        selectedProject = null;
        projectId = null;
        selectedMaterial = null;
        dimensionOptions = [];
        _clearDimRows();
        unit = 'Unit';
        quantityTextController.text = '';
        purposeTextController.text = '';
        reasonCommentTextController.text = '';
        diffCostTextController.text = '0';
        approvalTaken = false;
        attachedFileName = '';
        attachedFile = null;
        _currentStep = 0;
      });
      
      // Reset to first page
      _pageController.jumpToPage(0);

      // Show success message
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => FullScreenMessage(
            title: 'Success',
            message: 'Indent added successfully',
            icon: Icons.check_circle,
            iconColor: Colors.green,
            buttonText: 'OK',
            onButtonPressed: () {
              Navigator.pop(context);
            },
          ),
        ),
      );

      // Refresh the View Open Indents tab
      if (widget.onIndentCreated != null) {
        widget.onIndentCreated!();
      }
    } catch (e) {
      print('[CreateIndentTab] Submit error: $e');
      _dismissUploadDialog();
      if (!mounted) return;
      setState(() {
        isUploading = false;
      });
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (context) => FullScreenMessage(
            title: 'Error',
            message: userFacingError(e, fallback: 'An error occurred.'),
            icon: Icons.error_outline,
            iconColor: Colors.red,
            buttonText: 'OK',
            onButtonPressed: () => Navigator.pop(context),
          ),
        ),
      );
    }
  }

  bool _uploadDialogShown = false;
  BuildContext? _uploadDialogContext;

  void showUploadProgressDialog(double progress) {
    if (!mounted) return;
    
    if (_uploadDialogShown && _uploadDialogContext != null) {
      try {
        if (Navigator.of(_uploadDialogContext!, rootNavigator: true).canPop()) {
          Navigator.of(_uploadDialogContext!, rootNavigator: true).pop();
        }
      } catch (e) {
        print('[CreateIndentTab] Error dismissing previous dialog: $e');
      }
      _uploadDialogShown = false;
      _uploadDialogContext = null;
    }
    
    Future.delayed(Duration(milliseconds: 100), () {
      if (!mounted) return;
      _uploadDialogShown = true;
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (dialogContext) {
            _uploadDialogContext = dialogContext;
            return FullScreenProgress(
              title: 'Submitting',
              message: progress < 0.5 ? 'Creating indent...' : 'Uploading file...',
              progress: progress,
            );
          },
        ),
      );
    });
  }

  void _dismissUploadDialog() {
    if (!mounted) return;
    if (_uploadDialogShown) {
      if (_uploadDialogContext != null) {
        try {
          if (Navigator.of(_uploadDialogContext!, rootNavigator: true).canPop()) {
            Navigator.of(_uploadDialogContext!, rootNavigator: true).pop();
          }
        } catch (e) {
          print('[CreateIndentTab] Error dismissing dialog: $e');
        }
        _uploadDialogContext = null;
      } else {
        try {
          if (Navigator.of(context, rootNavigator: true).canPop()) {
            Navigator.of(context, rootNavigator: true).pop();
          }
        } catch (e) {
          print('[CreateIndentTab] Error dismissing dialog (fallback): $e');
        }
      }
      _uploadDialogShown = false;
    }
  }

  Widget _buildStep2Comment() {
    final hasComment = reasonCommentTextController.text.trim().isNotEmpty;
    return SingleChildScrollView(
      padding: EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _buildSectionHeader(
            'Comment',
            Icons.comment_outlined,
            isCompleted: hasComment || _currentStep > 0,
            instruction: 'Add an optional comment. You can skip this step',
          ),
          if (_projectLocked && selectedProject != null) ...[
            SizedBox(height: 8),
            Text(
              _projectLabel(selectedProject),
              style: TextStyle(
                color: AppTheme.getTextSecondary(context),
                fontSize: 13,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          if (!_projectLocked) ...[
            SizedBox(height: 20),
            InkWell(
              onTap: _pickProject,
              borderRadius: BorderRadius.circular(16),
              child: Container(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 18),
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topLeft,
                    end: Alignment.bottomRight,
                    colors: [
                      AppTheme.getBackgroundSecondary(context),
                      AppTheme.getBackgroundPrimaryLight(context),
                    ],
                  ),
                  borderRadius: BorderRadius.circular(16),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.2),
                      blurRadius: 8,
                      offset: Offset(0, 4),
                    ),
                  ],
                ),
                child: Row(
                  children: [
                    Icon(
                      Icons.folder_special,
                      color: AppTheme.getPrimaryColor(context),
                      size: 20,
                    ),
                    SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        selectedProject != null
                            ? _projectLabel(selectedProject)
                            : 'Select a project',
                        style: TextStyle(
                          color: selectedProject != null
                              ? AppTheme.getTextPrimary(context)
                              : AppTheme.getTextSecondary(context),
                          fontSize: 16,
                          fontWeight: selectedProject != null
                              ? FontWeight.w500
                              : FontWeight.normal,
                        ),
                      ),
                    ),
                    Icon(
                      Icons.arrow_forward_ios,
                      color: AppTheme.getPrimaryColor(context),
                      size: 18,
                    ),
                  ],
                ),
              ),
            ),
          ],
          SizedBox(height: 20),
          Container(
            padding: EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  AppTheme.getBackgroundSecondary(context),
                  AppTheme.getBackgroundPrimaryLight(context),
                ],
              ),
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.2),
                  blurRadius: 8,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            child: TextFormField(
              controller: reasonCommentTextController,
              keyboardType: TextInputType.multiline,
              textCapitalization: TextCapitalization.sentences,
              minLines: 3,
              maxLines: 4,
              style: TextStyle(
                fontSize: 16,
                color: AppTheme.getTextPrimary(context),
              ),
              onChanged: (value) {
                setState(() {});
              },
              decoration: InputDecoration(
                hintText: 'Add an optional comment',
                hintStyle: TextStyle(color: AppTheme.getTextSecondary(context)),
                border: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStep3Material() {
    return SingleChildScrollView(
      padding: EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _buildSectionHeader(
            'Select Material',
            Icons.inventory_2,
            isCompleted: selectedMaterial != null && selectedMaterial.isNotEmpty,
            instruction: 'Choose the material you need from the list below',
          ),
          SizedBox(height: 20),
          InkWell(
            onTap: () async {
              final result = await SearchableSelect.show(
                context: context,
                title: 'Select Material',
                items: materials,
                selectedItem: selectedMaterial,
              );
              if (result != null) {
                final changed = result.toString() != selectedMaterial;
                setState(() {
                  selectedMaterial = result.toString();
                });
                if (changed) _loadDimensions(result.toString());
              }
            },
            borderRadius: BorderRadius.circular(16),
            child: Container(
              padding: EdgeInsets.symmetric(horizontal: 16, vertical: 18),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    AppTheme.getBackgroundSecondary(context),
                    AppTheme.getBackgroundPrimaryLight(context),
                  ],
                ),
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.2),
                    blurRadius: 8,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Text(
                      selectedMaterial != null && selectedMaterial.isNotEmpty
                          ? selectedMaterial
                          : 'Select a material',
                      style: TextStyle(
                        color: selectedMaterial != null && selectedMaterial.isNotEmpty
                            ? AppTheme.getTextPrimary(context)
                            : AppTheme.getTextSecondary(context),
                        fontSize: 16,
                        fontWeight: selectedMaterial != null && selectedMaterial.isNotEmpty
                            ? FontWeight.w500
                            : FontWeight.normal,
                      ),
                    ),
                  ),
                  Icon(
                    Icons.arrow_forward_ios,
                    color: AppTheme.getPrimaryColor(context),
                    size: 18,
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }


  /// Purpose sent to the server; with dimensions the breakdown is prefixed so it
  /// is stored on the indent (no schema change) and shown wherever purpose is.
  String _purposeWithDims() {
    final purpose = purposeTextController.text.trim();
    if (!_useDims || !_dimRowsValid) return purpose;
    final b = IndentDimensions.breakdown(
      dimRowLabels.map((e) => e ?? '').toList(),
      dimRowQty.map((c) => c.text).toList(),
      unit,
    );
    return 'Dimensions: $b (Total ${quantityTextController.text.trim()} $unit)\n$purpose';
  }

  BoxDecoration _cardDecoration() {
    return BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: [
          AppTheme.getBackgroundSecondary(context),
          AppTheme.getBackgroundPrimaryLight(context),
        ],
      ),
      borderRadius: BorderRadius.circular(16),
      boxShadow: [
        BoxShadow(
          color: Colors.black.withOpacity(0.2),
          blurRadius: 8,
          offset: Offset(0, 4),
        ),
      ],
    );
  }

  Widget _buildDimensionRows() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        for (var i = 0; i < dimRowLabels.length; i++)
          Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Row(
              children: [
                Expanded(
                  flex: 3,
                  child: Container(
                    padding: EdgeInsets.symmetric(horizontal: 12),
                    decoration: _cardDecoration(),
                    child: DropdownButtonHideUnderline(
                      child: DropdownButton<String>(
                        isExpanded: true,
                        value: dimRowLabels[i],
                        dropdownColor: AppTheme.getBackgroundSecondary(context),
                        hint: Text('Dimension',
                            style: TextStyle(color: AppTheme.getTextSecondary(context))),
                        selectedItemBuilder: (context) => dimensionOptions
                            .map((d) => Align(
                                  alignment: Alignment.centerLeft,
                                  child: Text(d.shortLabel,
                                      overflow: TextOverflow.ellipsis,
                                      style: TextStyle(
                                          color: AppTheme.getTextPrimary(context),
                                          fontSize: 15)),
                                ))
                            .toList(),
                        items: dimensionOptions
                            .map((d) => DropdownMenuItem<String>(
                                  value: d.label,
                                  child: Text(d.label,
                                      style: TextStyle(
                                          color: AppTheme.getTextPrimary(context))),
                                ))
                            .toList(),
                        onChanged: (v) => setState(() => dimRowLabels[i] = v),
                      ),
                    ),
                  ),
                ),
                SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: Container(
                    decoration: _cardDecoration(),
                    child: TextFormField(
                      controller: dimRowQty[i],
                      keyboardType: TextInputType.numberWithOptions(decimal: true),
                      style: TextStyle(fontSize: 15, color: AppTheme.getTextPrimary(context)),
                      onChanged: (_) => setState(_syncDimTotal),
                      decoration: InputDecoration(
                        hintText: 'Qty',
                        hintStyle: TextStyle(color: AppTheme.getTextSecondary(context)),
                        border: InputBorder.none,
                        contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 14),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  icon: Icon(Icons.remove_circle_outline, color: Colors.red.shade300),
                  tooltip: 'Remove',
                  onPressed: () => setState(() => _removeDimRow(i)),
                ),
              ],
            ),
          ),
        TextButton.icon(
          onPressed: () => setState(_addDimRow),
          icon: Icon(Icons.add, color: AppTheme.getPrimaryColor(context)),
          label: Text('Add',
              style: TextStyle(color: AppTheme.getPrimaryColor(context), fontWeight: FontWeight.w600)),
        ),
        SizedBox(height: 8),
      ],
    );
  }

  Widget _buildStep4QuantityUnit() {
    return SingleChildScrollView(
      padding: EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _buildSectionHeader(
            'Quantity & Unit',
            Icons.scale,
            isCompleted: quantityTextController.text.trim().isNotEmpty && unit != 'Unit',
            instruction: _useDims
                ? 'Choose a dimension and quantity for each row, then select the unit'
                : 'Enter the quantity and select the unit of measurement',
          ),
          SizedBox(height: 20),
          if (_useDims) _buildDimensionRows(),
          Row(
            children: [
              Expanded(
                flex: 2,
                child: Container(
                  padding: EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topLeft,
                      end: Alignment.bottomRight,
                      colors: [
                        AppTheme.getBackgroundSecondary(context),
                        AppTheme.getBackgroundPrimaryLight(context),
                      ],
                    ),
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: [
                      BoxShadow(
                        color: Colors.black.withOpacity(0.2),
                        blurRadius: 8,
                        offset: Offset(0, 4),
                      ),
                    ],
                  ),
                  child: TextFormField(
                    controller: quantityTextController,
                    readOnly: _useDims,
                    keyboardType: TextInputType.numberWithOptions(decimal: true),
                    style: TextStyle(
                      fontSize: 16,
                      color: AppTheme.getTextPrimary(context),
                    ),
                    onChanged: (value) {
                      setState(() {});
                    },
                    decoration: InputDecoration(
                      hintText: _useDims ? 'Total' : 'Quantity',
                      hintStyle: TextStyle(color: AppTheme.getTextSecondary(context)),
                      border: InputBorder.none,
                      contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                    ),
                  ),
                ),
              ),
              SizedBox(width: 12),
              Expanded(
                flex: 1,
                child: InkWell(
                  onTap: () {
                    showDialog(
                      context: context,
                      builder: (BuildContext context) {
                        return AlertDialog(
                          backgroundColor: AppTheme.getBackgroundSecondary(context),
                          title: Text(
                            'Select Unit',
                            style: TextStyle(color: AppTheme.getTextPrimary(context)),
                          ),
                          content: Container(
                            width: double.maxFinite,
                            child: ListView.builder(
                              shrinkWrap: true,
                              itemCount: materialUnits.length,
                              itemBuilder: (context, index) {
                                return ListTile(
                                  title: Text(
                                    materialUnits[index],
                                    style: TextStyle(color: AppTheme.getTextPrimary(context)),
                                  ),
                                  onTap: () {
                                    setState(() {
                                      unit = materialUnits[index];
                                    });
                                    Navigator.pop(context);
                                  },
                                );
                              },
                            ),
                          ),
                        );
                      },
                    );
                  },
                  borderRadius: BorderRadius.circular(16),
                  child: Container(
                    padding: EdgeInsets.symmetric(horizontal: 16, vertical: 18),
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topLeft,
                        end: Alignment.bottomRight,
                        colors: [
                          AppTheme.getBackgroundSecondary(context),
                          AppTheme.getBackgroundPrimaryLight(context),
                        ],
                      ),
                      borderRadius: BorderRadius.circular(16),
                      boxShadow: [
                        BoxShadow(
                          color: Colors.black.withOpacity(0.2),
                          blurRadius: 8,
                          offset: Offset(0, 4),
                        ),
                      ],
                    ),
                    child: Center(
                      child: Text(
                        unit,
                        style: TextStyle(
                          color: unit != 'Unit'
                              ? AppTheme.getTextPrimary(context)
                              : AppTheme.getTextSecondary(context),
                          fontSize: 16,
                          fontWeight: unit != 'Unit' ? FontWeight.w500 : FontWeight.normal,
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildStep5Details() {
    return SingleChildScrollView(
      padding: EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _buildSectionHeader(
            'Details',
            Icons.edit_note,
            isCompleted: purposeTextController.text.trim().isNotEmpty,
            instruction: 'Enter difference cost, approval status, and purpose for this indent',
          ),
          SizedBox(height: 20),
          Container(
            padding: EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  AppTheme.getBackgroundSecondary(context),
                  AppTheme.getBackgroundPrimaryLight(context),
                ],
              ),
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.2),
                  blurRadius: 8,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextFormField(
                  controller: diffCostTextController,
                  keyboardType: TextInputType.numberWithOptions(decimal: true),
                  style: TextStyle(
                    fontSize: 16,
                    color: AppTheme.getTextPrimary(context),
                  ),
                  decoration: InputDecoration(
                    hintText: 'Difference cost',
                    hintStyle: TextStyle(color: AppTheme.getTextSecondary(context)),
                    border: InputBorder.none,
                    contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: 16),
          Container(
            padding: EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  AppTheme.getBackgroundSecondary(context),
                  AppTheme.getBackgroundPrimaryLight(context),
                ],
              ),
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.2),
                  blurRadius: 8,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            child: Row(
              children: [
                Checkbox(
                  activeColor: AppTheme.getPrimaryColor(context),
                  value: approvalTaken,
                  onChanged: (value) {
                    setState(() {
                      approvalTaken = value!;
                    });
                  },
                ),
                Expanded(
                  child: Text(
                    'Approval taken',
                    style: TextStyle(
                      fontSize: 16,
                      color: AppTheme.getTextPrimary(context),
                    ),
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: 16),
          Container(
            padding: EdgeInsets.all(16),
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: [
                  AppTheme.getBackgroundSecondary(context),
                  AppTheme.getBackgroundPrimaryLight(context),
                ],
              ),
              borderRadius: BorderRadius.circular(16),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.2),
                  blurRadius: 8,
                  offset: Offset(0, 4),
                ),
              ],
            ),
            child: TextFormField(
              controller: purposeTextController,
              keyboardType: TextInputType.multiline,
              textCapitalization: TextCapitalization.sentences,
              maxLines: 4,
              style: TextStyle(
                fontSize: 16,
                color: AppTheme.getTextPrimary(context),
              ),
              onChanged: (value) {
                setState(() {});
              },
              decoration: InputDecoration(
                hintText: 'Purpose for indent',
                hintStyle: TextStyle(color: AppTheme.getTextSecondary(context)),
                border: InputBorder.none,
                contentPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 14),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStep6Attachment() {
    return SingleChildScrollView(
      padding: EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _buildSectionHeader(
            'Attachment',
            Icons.attach_file,
            isCompleted: attachedFileName.isNotEmpty || _currentStep > 4,
            instruction: 'Add an attachment file (optional). This step can be skipped',
          ),
          SizedBox(height: 20),
          InkWell(
            onTap: () async => getFile(),
            borderRadius: BorderRadius.circular(16),
            child: Container(
              padding: EdgeInsets.all(18),
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: [
                    AppTheme.getBackgroundSecondary(context),
                    AppTheme.getBackgroundPrimaryLight(context),
                  ],
                ),
                borderRadius: BorderRadius.circular(16),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withOpacity(0.2),
                    blurRadius: 8,
                    offset: Offset(0, 4),
                  ),
                ],
              ),
              child: Row(
                children: <Widget>[
                  Container(
                    padding: EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: AppTheme.getPrimaryColor(context).withOpacity(0.2),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Icon(
                      Icons.attach_file,
                      size: 24,
                      color: AppTheme.getPrimaryColor(context),
                    ),
                  ),
                  SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      attachedFileName.isNotEmpty
                          ? attachedFileName
                          : 'Add attachment (Optional)',
                      style: TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w600,
                        color: attachedFileName.isNotEmpty
                            ? AppTheme.getTextPrimary(context)
                            : AppTheme.getTextSecondary(context),
                      ),
                    ),
                  ),
                  if (attachedFileName.isNotEmpty)
                    IconButton(
                      icon: Icon(Icons.close, color: Colors.red),
                      onPressed: () {
                        setState(() {
                          attachedFileName = '';
                          attachedFile = null;
                        });
                      },
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildStep7Preview() {
    return SingleChildScrollView(
      padding: EdgeInsets.all(20),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          _buildSectionHeader(
            'Preview',
            Icons.preview,
            isCompleted: false,
            instruction: 'Review all information before submitting',
          ),
          SizedBox(height: 24),
          
          // Project Preview
          _buildPreviewCard(
            icon: Icons.folder_special,
            title: 'Project',
            content: selectedProject != null
                ? _projectLabel(selectedProject)
                : 'Not selected',
            isComplete: selectedProject != null,
          ),
          SizedBox(height: 16),

          _buildPreviewCard(
            icon: Icons.comment_outlined,
            title: 'Comment',
            content: reasonCommentTextController.text.trim().isNotEmpty
                ? reasonCommentTextController.text.trim()
                : 'None',
            isComplete: reasonCommentTextController.text.trim().isNotEmpty,
            isTextContent: true,
          ),
          SizedBox(height: 16),
          
          // Material Preview
          _buildPreviewCard(
            icon: Icons.inventory_2,
            title: 'Material',
            content: selectedMaterial != null && selectedMaterial.isNotEmpty
                ? selectedMaterial
                : 'Not selected',
            isComplete: selectedMaterial != null && selectedMaterial.isNotEmpty,
          ),
          SizedBox(height: 16),
          
          // Quantity & Unit Preview
          _buildPreviewCard(
            icon: Icons.scale,
            title: 'Quantity & Unit',
            content: quantityTextController.text.trim().isNotEmpty && unit != 'Unit'
                ? '${quantityTextController.text.trim()} $unit'
                : 'Not entered',
            isComplete: quantityTextController.text.trim().isNotEmpty && unit != 'Unit',
          ),
          SizedBox(height: 16),
          
          // Details Preview
          _buildPreviewCard(
            icon: Icons.edit_note,
            title: 'Details',
            content: 'Difference Cost: ${diffCostTextController.text.trim()}\n'
                'Approval Taken: ${approvalTaken ? 'Yes' : 'No'}\n'
                'Purpose: ${purposeTextController.text.trim().isNotEmpty ? purposeTextController.text.trim() : 'Not entered'}',
            isComplete: purposeTextController.text.trim().isNotEmpty,
            isTextContent: true,
          ),
          SizedBox(height: 16),
          
          // Attachment Preview
          _buildPreviewCard(
            icon: Icons.attach_file,
            title: 'Attachment',
            content: attachedFileName.isNotEmpty
                ? attachedFileName
                : 'No attachment',
            isComplete: attachedFileName.isNotEmpty,
          ),
        ],
      ),
    );
  }

  Widget _buildPreviewCard({
    required IconData icon,
    required String title,
    required String content,
    required bool isComplete,
    bool isTextContent = false,
  }) {
    return Container(
      padding: EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [
            AppTheme.getBackgroundSecondary(context),
            AppTheme.getBackgroundPrimaryLight(context),
          ],
        ),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isComplete
              ? Colors.green.withOpacity(0.3)
              : AppTheme.getPrimaryColor(context).withOpacity(0.2),
          width: 1.5,
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.1),
            blurRadius: 8,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                padding: EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: isComplete
                      ? Colors.green.withOpacity(0.2)
                      : AppTheme.getPrimaryColor(context).withOpacity(0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(
                  icon,
                  size: 20,
                  color: isComplete
                      ? Colors.green
                      : AppTheme.getPrimaryColor(context),
                ),
              ),
              SizedBox(width: 12),
              Expanded(
                child: Text(
                  title,
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                    color: AppTheme.getTextPrimary(context),
                  ),
                ),
              ),
              if (isComplete)
                Icon(
                  Icons.check_circle,
                  color: Colors.green,
                  size: 20,
                ),
            ],
          ),
          SizedBox(height: 12),
          if (isTextContent)
            Container(
              padding: EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: AppTheme.getBackgroundPrimary(context),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                content,
                style: TextStyle(
                  fontSize: 14,
                  color: AppTheme.getTextPrimary(context),
                  height: 1.5,
                ),
              ),
            )
          else
            Text(
              content,
              style: TextStyle(
                fontSize: 14,
                color: isComplete
                    ? AppTheme.getTextPrimary(context)
                    : AppTheme.getTextSecondary(context),
                fontWeight: isComplete ? FontWeight.w500 : FontWeight.normal,
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildSectionHeader(String title, IconData icon, {bool isCompleted = false, String? instruction}) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Container(
              padding: EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: isCompleted
                    ? Colors.green.withOpacity(0.2)
                    : AppTheme.getPrimaryColor(context).withOpacity(0.15),
                borderRadius: BorderRadius.circular(8),
              ),
              child: Icon(
                isCompleted ? Icons.check : icon,
                size: 20,
                color: isCompleted ? Colors.green : AppTheme.getPrimaryColor(context),
              ),
            ),
            SizedBox(width: 12),
            Expanded(
              child: Text(
                title,
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: isCompleted
                      ? Colors.green
                      : AppTheme.getTextPrimary(context),
                  letterSpacing: 0.5,
                ),
              ),
            ),
          ],
        ),
        if (instruction != null) ...[
          SizedBox(height: 8),
          Padding(
            padding: EdgeInsets.only(left: 44),
            child: Text(
              instruction,
              style: TextStyle(
                fontSize: 14,
                color: AppTheme.getTextSecondary(context),
                height: 1.4,
              ),
            ),
          ),
        ],
      ],
    );
  }
}

// View Open Indents Tab
class ViewOpenIndentsTab extends StatefulWidget {
  final String? initialProjectId;
  final String? initialProjectName;
  final String? initialIndentId;

  const ViewOpenIndentsTab({
    Key? key,
    this.initialProjectId,
    this.initialProjectName,
    this.initialIndentId,
  }) : super(key: key);

  @override
  ViewOpenIndentsTabState createState() {
    return ViewOpenIndentsTabState();
  }
}

class ViewOpenIndentsTabState extends State<ViewOpenIndentsTab> {
  var user_id;
  var indents = [];
  var current_user_name;
  var role;
  bool _loading = true;
  final _pager = IndentPagedListController();
  final _searchController = TextEditingController();
  final _scrollController = ScrollController();
  String? _focusIndentId;
  bool _didFocusScroll = false;
  bool _reportedMissingFocus = false;

  @override
  void initState() {
    super.initState();
    _pager.lockedProjectId = widget.initialProjectId;
    _focusIndentId = widget.initialIndentId?.trim();
    if ((_focusIndentId ?? '').isEmpty) _focusIndentId = null;
    _scrollController.addListener(_onScroll);
    call();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 240) {
      _loadMore();
    }
  }

  Future<void> _loadMore() async {
    if (_pager.loadingMore || !_pager.hasMore) return;
    if (_pager.serverPaged) {
      _pager.loadingMore = true;
      await call(reset: false);
      return;
    }
    setState(() {
      _pager.showMoreClient();
      indents = _pager.visible;
    });
  }

  void _onProjectSearch(String value) {
    _pager.search = value;
    setState(() {
      _pager.rebuildVisible(resetClientPage: true);
      indents = _pager.visible;
    });
  }

  call({bool reset = true}) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    user_id = prefs.getString('user_id');
    current_user_name = prefs.get('username');
    if (reset && mounted) {
      setState(() => _loading = true);
    }

    final query = <String, String>{
      'user_id': user_id.toString(),
      if (_pager.isLocked) 'project_id': widget.initialProjectId!.trim(),
      if (!_pager.isLocked && _pager.search.trim().isNotEmpty)
        'search': _pager.search.trim(),
      'limit': kIndentListPageSize.toString(),
      'offset': (reset ? 0 : _pager.offset).toString(),
    };
    final url = Uri.parse(
      'https://office.buildahome.in/API/get_unapproved_indents',
    ).replace(queryParameters: query);
    var response = await http.get(url);
    print(response.body);
    dynamic decoded = [];
    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      decoded = [];
    }
    if (mounted) {
      setState(() {
        _pager.acceptPage(parseIndentListResponse(decoded), reset: reset);
        indents = _pager.visible;
        _promoteFocusedIndent();
        role = prefs.get('role');
        _loading = false;
        _pager.loadingMore = false;
      });
      if (reset) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          _scrollToFocusedIndent();
        });
      }
    }
  }

  void _promoteFocusedIndent() {
    final focusId = _focusIndentId;
    if (focusId == null || focusId.isEmpty) return;
    final index = _pager.all.indexWhere(
      (row) => row is Map && row['id']?.toString().trim() == focusId,
    );
    if (index < 0) {
      if (!_pager.serverPaged || !_pager.hasMore) {
        _reportMissingFocus();
      }
      return;
    }
    if (index == 0) return;
    final item = _pager.all.removeAt(index);
    _pager.all.insert(0, item);
    _pager.rebuildVisible(resetClientPage: true);
    indents = _pager.visible;
  }

  void _reportMissingFocus() {
    if (_reportedMissingFocus) return;
    _reportedMissingFocus = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('This indent is no longer available.')),
      );
    });
  }

  void _scrollToFocusedIndent() {
    if (_didFocusScroll) return;
    final focusId = _focusIndentId;
    if (focusId == null || focusId.isEmpty) return;
    final key = GlobalObjectKey('view-open-indent-$focusId');
    final ctx = key.currentContext;
    if (ctx == null) return;
    _didFocusScroll = true;
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
      alignment: 0.08,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Container(
        height: MediaQuery.of(context).size.height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IndentProjectListHeader(
              title: 'Open indents',
              count: _pager.filteredCount,
              lockedProjectName: widget.initialProjectName,
              searchController:
                  _pager.isLocked ? null : _searchController,
              onSearchChanged: _onProjectSearch,
              onSearchCleared: () {
                _searchController.clear();
                _onProjectSearch('');
              },
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : indents.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              _pager.search.trim().isEmpty
                                  ? 'No open indents'
                                  : 'No open indents for this project',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: AppTheme.getTextSecondary(context),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        )
                      : ListView.builder(
                  controller: _scrollController,
                  padding: EdgeInsets.all(15),
                  itemCount: indents.length + (_pager.hasMore ? 1 : 0),
                  itemBuilder: (BuildContext ctxt, int Index) {
                    if (Index >= indents.length) {
                      return const IndentListLoadMoreTile();
                    }
                    final indentRow = indents[Index];
                    final indentId = indentRow is Map
                        ? indentRow['id']?.toString().trim() ?? ''
                        : '';
                    final isFocused =
                        _focusIndentId != null &&
                        _focusIndentId!.isNotEmpty &&
                        indentId == _focusIndentId;
                    return Container(
                        key: indentId.isEmpty
                            ? null
                            : GlobalObjectKey('view-open-indent-$indentId'),
                        margin: EdgeInsets.only(bottom: 20),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Theme.of(context).colorScheme.surface,
                              AppTheme.getBackgroundPrimaryLight(context),
                            ],
                          ),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: isFocused
                                ? AppTheme.accentBlue
                                : AppTheme.getPrimaryColor(context)
                                    .withOpacity(0.2),
                            width: isFocused ? 2.5 : 1.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: isFocused
                                  ? AppTheme.accentBlue.withOpacity(0.25)
                                  : Colors.black.withOpacity(0.15),
                              blurRadius: isFocused ? 14 : 10,
                              spreadRadius: 2,
                              offset: Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            if (isFocused)
                              Container(
                                width: double.infinity,
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 16,
                                  vertical: 8,
                                ),
                                decoration: const BoxDecoration(
                                  color: Color(0xFFEFF6FF),
                                  borderRadius: BorderRadius.only(
                                    topLeft: Radius.circular(18),
                                    topRight: Radius.circular(18),
                                  ),
                                ),
                                child: const Text(
                                  'Review this indent',
                                  style: TextStyle(
                                    color: Color(0xFF1D4ED8),
                                    fontWeight: FontWeight.w800,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ),
                            // Header with project name
                            Container(
                              padding: EdgeInsets.all(20),
                              decoration: BoxDecoration(
                                color: AppTheme.getPrimaryColor(context).withOpacity(0.1),
                                borderRadius: BorderRadius.only(
                                  topLeft: Radius.circular(20),
                                  topRight: Radius.circular(20),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    padding: EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: AppTheme.getPrimaryColor(context).withOpacity(0.2),
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Icon(
                                      Icons.folder_special,
                                      color: AppTheme.getPrimaryColor(context),
                                      size: 24,
                                    ),
                                  ),
                                  SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '${indents[Index]['project_name']}',
                                          style: TextStyle(
                                            fontSize: 18,
                                            fontWeight: FontWeight.bold,
                                            color: AppTheme.getTextPrimary(context),
                                          ),
                                        ),
                                        SizedBox(height: 4),
                                        Text(
                                          'Created by ${indents[Index]['created_by_user']}',
                                          style: TextStyle(
                                            color: AppTheme.getTextSecondary(context),
                                            fontSize: 12,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            
                            // Content
                            Padding(
                              padding: EdgeInsets.all(20),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Material Row
                                  _buildInfoRow(
                                    Icons.build,
                                    'Material',
                                    '${indents[Index]['material']}',
                                  ),
                                  SizedBox(height: 16),
                                  
                                  // Quantity Row
                                  _buildInfoRow(
                                    Icons.numbers,
                                    'Quantity',
                                    '${indents[Index]['quantity']} ${indents[Index]['unit']}',
                                  ),
                                  SizedBox(height: 16),
                                  
                                  // Purpose Row
                                  _buildInfoRow(
                                    Icons.description,
                                    'Purpose',
                                    '${indents[Index]['purpose']}',
                                  ),
                                  if (indentCreationComment(indents[Index])
                                      .isNotEmpty) ...[
                                    SizedBox(height: 16),
                                    _buildInfoRow(
                                      Icons.comment_outlined,
                                      indentCreationCommentHeading(
                                          indents[Index]),
                                      indentCreationComment(indents[Index]),
                                    ),
                                  ],
                                  SizedBox(height: 20),
                                  
                                  // Timestamp
                                  Container(
                                    padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: Theme.of(context).scaffoldBackgroundColor,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.access_time,
                                          size: 14,
                                          color: AppTheme.getTextSecondary(context),
                                        ),
                                        SizedBox(width: 6),
                                        Text(
                                          '${indents[Index]['timestamp']}',
                                          style: TextStyle(
                                            color: AppTheme.getTextSecondary(context),
                                            fontSize: 12,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            // Action Buttons
                            if (role != 'Site Engineer')
                              Container(
                                padding: EdgeInsets.all(20),
                                decoration: BoxDecoration(
                                      color: Theme.of(context).scaffoldBackgroundColor,
                                  borderRadius: BorderRadius.only(
                                    bottomLeft: Radius.circular(20),
                                    bottomRight: Radius.circular(20),
                                  ),
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: InkWell(
                                        onTap: () async {
                                          final editedIndent =
                                              await Navigator.push(
                                            context,
                                            MaterialPageRoute(
                                                builder: (context) =>
                                                    EditIndentLayout(
                                                        indents[Index])),
                                          );
                                          // Edited and approved: the card on this
                                          // screen still shows the Site Engineer's
                                          // old values, so drop it and reload.
                                          if (editedIndent != null && mounted) {
                                            setState(() {
                                              _pager.removeById(
                                                  editedIndent['id']);
                                              indents = _pager.visible;
                                            });
                                            call();
                                          }
                                        },
                                        borderRadius: BorderRadius.circular(12),
                                        child: Container(
                                          padding: EdgeInsets.symmetric(vertical: 12),
                                          decoration: BoxDecoration(
                                            color: AppTheme.getPrimaryColor(context),
                                            borderRadius: BorderRadius.circular(12),
                                          ),
                                          child: Row(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            children: [
                                              Icon(Icons.edit, color: Colors.white, size: 18),
                                              SizedBox(width: 6),
                                              Text(
                                                "Edit",
                                                style: TextStyle(
                                                  color: Colors.white,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    SizedBox(width: 12),
                                    Expanded(
                                      child: InkWell(
                                        onTap: () async {
                                          var response_for_confirmation =
                                              await showDialog(
                                                  barrierDismissible: false,
                                                  context: context,
                                                  builder: (BuildContext context) {
                                                    return Confirmation(
                                                        'Are you sure you want to reject this indent?');
                                                  });
                                          if (response_for_confirmation ==
                                              'Confirm') {
                                            showDialog(
                                                barrierDismissible: false,
                                                context: context,
                                                builder: (BuildContext context) {
                                                  return ShowAlert(
                                                      "Hang in there. We're adding this user to our records",
                                                      true);
                                                });
                                            await update_indent_status(
                                                'rejected',
                                                indents[Index]['id'].toString(),
                                                indents[Index]
                                                    ['created_by_user_id'],
                                                user_id,
                                                '${indents[Index]['quantity']} ${indents[Index]['unit']} ${indents[Index]['material']} Indent for project ${indents[Index]['project_name']} has been rejected by ${current_user_name}');
                                            setState(() {
                                              _pager.removeById(
                                                  indents[Index]['id']);
                                              indents = _pager.visible;
                                            });
                                            Navigator.of(context,
                                                    rootNavigator: true)
                                                .pop();
                                          }
                                        },
                                        borderRadius: BorderRadius.circular(12),
                                        child: Container(
                                          padding: EdgeInsets.symmetric(vertical: 12),
                                          decoration: BoxDecoration(
                                            color: Colors.red[500],
                                            borderRadius: BorderRadius.circular(12),
                                          ),
                                          child: Row(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            children: [
                                              Icon(Icons.close, color: Colors.white, size: 18),
                                              SizedBox(width: 6),
                                              Text(
                                                "Reject",
                                                style: TextStyle(
                                                  color: Colors.white,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    SizedBox(width: 12),
                                    Expanded(
                                      child: InkWell(
                                        onTap: () async {
                                          var response_for_confirmation =
                                              await showDialog(
                                                  barrierDismissible: false,
                                                  context: context,
                                                  builder: (BuildContext context) {
                                                    return Confirmation(
                                                        'Are you sure you want to approve this indent?');
                                                  });
                                          if (response_for_confirmation ==
                                              'Confirm') {
                                            showDialog(
                                                barrierDismissible: false,
                                                context: context,
                                                builder: (BuildContext context) {
                                                  return ShowAlert(
                                                      "Hang in there. We're adding this user to our records",
                                                      true);
                                                });
                                            await update_indent_status(
                                                'approved',
                                                indents[Index]['id'].toString(),
                                                indents[Index]
                                                    ['created_by_user_id'],
                                                user_id,
                                                '${indents[Index]['quantity']} ${indents[Index]['unit']} ${indents[Index]['material']} Indent for project ${indents[Index]['project_name']} has been approved by ${current_user_name}');
                                            setState(() {
                                              _pager.removeById(
                                                  indents[Index]['id']);
                                              indents = _pager.visible;
                                            });
                                            Navigator.of(context,
                                                    rootNavigator: true)
                                                .pop();
                                          }
                                        },
                                        borderRadius: BorderRadius.circular(12),
                                        child: Container(
                                          padding: EdgeInsets.symmetric(vertical: 12),
                                          decoration: BoxDecoration(
                                            color: Colors.green[500],
                                            borderRadius: BorderRadius.circular(12),
                                          ),
                                          child: Row(
                                            mainAxisAlignment: MainAxisAlignment.center,
                                            children: [
                                              Icon(Icons.check, color: Colors.white, size: 18),
                                              SizedBox(width: 6),
                                              Text(
                                                "Approve",
                                                style: TextStyle(
                                                  color: Colors.white,
                                                  fontWeight: FontWeight.w600,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              )
                          ],
                        ));
                  }),
            ),
          ],
        ));
  }

  Widget _buildInfoRow(IconData icon, String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: EdgeInsets.all(8),
          decoration: BoxDecoration(
                                          color: AppTheme.getPrimaryColor(context).withOpacity(0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            icon,
            size: 18,
            color: AppTheme.getPrimaryColor(context),
          ),
        ),
        SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                                                color: AppTheme.getTextSecondary(context),
                  fontWeight: FontWeight.w500,
                ),
              ),
              SizedBox(height: 4),
              Text(
                value,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.getTextPrimary(context),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

// My Indents Tab
class MyIndentsTab extends StatefulWidget {
  final String? initialProjectId;
  final String? initialProjectName;
  final String? initialIndentId;

  const MyIndentsTab({
    Key? key,
    this.initialProjectId,
    this.initialProjectName,
    this.initialIndentId,
  }) : super(key: key);

  @override
  MyIndentsTabState createState() {
    return MyIndentsTabState();
  }
}

class MyIndentsTabState extends State<MyIndentsTab> {
  var user_id;
  var indents = [];
  var current_user_name;
  var role;
  bool _loading = true;
  final _pager = IndentPagedListController();
  final _searchController = TextEditingController();
  final _scrollController = ScrollController();
  String? _focusIndentId;
  bool _didFocusScroll = false;
  bool _reportedMissingFocus = false;

  @override
  void initState() {
    super.initState();
    _pager.lockedProjectId = widget.initialProjectId;
    _focusIndentId = widget.initialIndentId?.trim();
    if ((_focusIndentId ?? '').isEmpty) _focusIndentId = null;
    _scrollController.addListener(_onScroll);
    call();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    if (_scrollController.position.pixels >=
        _scrollController.position.maxScrollExtent - 240) {
      _loadMore();
    }
  }

  Future<void> _loadMore() async {
    if (_pager.loadingMore || !_pager.hasMore) return;
    if (_pager.serverPaged) {
      _pager.loadingMore = true;
      await call(reset: false);
      return;
    }
    setState(() {
      _pager.showMoreClient();
      indents = _pager.visible;
    });
  }

  void _onProjectSearch(String value) {
    _pager.search = value;
    setState(() {
      _pager.rebuildVisible(resetClientPage: true);
      indents = _pager.visible;
    });
  }

  call({bool reset = true}) async {
    SharedPreferences prefs = await SharedPreferences.getInstance();
    user_id = prefs.getString('user_id');
    current_user_name = prefs.get('username');
    if (reset && mounted) {
      setState(() => _loading = true);
    }

    final query = <String, String>{
      'user_id': user_id.toString(),
      if (_pager.isLocked) 'project_id': widget.initialProjectId!.trim(),
      if (!_pager.isLocked && _pager.search.trim().isNotEmpty)
        'search': _pager.search.trim(),
      'limit': kIndentListPageSize.toString(),
      'offset': (reset ? 0 : _pager.offset).toString(),
    };
    final url = Uri.parse(
      'https://office.buildahome.in/API/get_my_indents',
    ).replace(queryParameters: query);
    var response = await http.get(url);
    print(response.body);
    dynamic decoded = [];
    try {
      decoded = jsonDecode(response.body);
    } catch (_) {
      decoded = [];
    }
    if (!mounted) return;
    setState(() {
      _pager.acceptPage(parseIndentListResponse(decoded), reset: reset);
      indents = _pager.visible;
      _promoteFocusedIndent();
      role = prefs.get('role');
      _loading = false;
      _pager.loadingMore = false;
    });
    if (reset) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _scrollToFocusedIndent();
      });
    }
  }

  void _promoteFocusedIndent() {
    final focusId = _focusIndentId;
    if (focusId == null || focusId.isEmpty) return;
    final index = _pager.all.indexWhere(
      (row) => row is Map && row['id']?.toString().trim() == focusId,
    );
    if (index < 0) {
      if (!_pager.serverPaged || !_pager.hasMore) {
        _reportMissingFocus();
      }
      return;
    }
    if (index == 0) return;
    final item = _pager.all.removeAt(index);
    _pager.all.insert(0, item);
    _pager.rebuildVisible(resetClientPage: true);
    indents = _pager.visible;
  }

  void _reportMissingFocus() {
    if (_reportedMissingFocus) return;
    _reportedMissingFocus = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('This indent is no longer available.')),
      );
    });
  }

  void _scrollToFocusedIndent() {
    if (_didFocusScroll) return;
    final focusId = _focusIndentId;
    if (focusId == null || focusId.isEmpty) return;
    final ctx = GlobalObjectKey('my-indent-$focusId').currentContext;
    if (ctx == null) return;
    _didFocusScroll = true;
    Scrollable.ensureVisible(
      ctx,
      duration: const Duration(milliseconds: 350),
      curve: Curves.easeOutCubic,
      alignment: 0.08,
    );
  }

  getIndentStatusColor(status) {
    if (status == 'Unapproved') {
      return Colors.yellow[900];
    } else if (status == 'Approved By Ph') {
      return Colors.green[600];
    } else {
      return Colors.blue[600];
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
        height: MediaQuery.of(context).size.height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            IndentProjectListHeader(
              title: 'My indents',
              count: _pager.filteredCount,
              lockedProjectName: widget.initialProjectName,
              searchController:
                  _pager.isLocked ? null : _searchController,
              onSearchChanged: _onProjectSearch,
              onSearchCleared: () {
                _searchController.clear();
                _onProjectSearch('');
              },
            ),
            Expanded(
              child: _loading
                  ? const Center(child: CircularProgressIndicator())
                  : indents.isEmpty
                      ? Center(
                          child: Padding(
                            padding: const EdgeInsets.all(24),
                            child: Text(
                              _pager.search.trim().isEmpty
                                  ? 'No indents'
                                  : 'No indents for this project',
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: AppTheme.getTextSecondary(context),
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        )
                      : ListView.builder(
                  controller: _scrollController,
                  padding: EdgeInsets.all(15),
                  itemCount: indents.length + (_pager.hasMore ? 1 : 0),
                  itemBuilder: (BuildContext ctxt, int Index) {
                    if (Index >= indents.length) {
                      return const IndentListLoadMoreTile();
                    }
                    final indentId = indents[Index] is Map
                        ? indents[Index]['id']?.toString().trim() ?? ''
                        : '';
                    return Container(
                        key: indentId.isEmpty
                            ? null
                            : GlobalObjectKey('my-indent-$indentId'),
                        margin: EdgeInsets.only(bottom: 20),
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topLeft,
                            end: Alignment.bottomRight,
                            colors: [
                              Theme.of(context).colorScheme.surface,
                              AppTheme.getBackgroundPrimaryLight(context),
                            ],
                          ),
                          borderRadius: BorderRadius.circular(20),
                          border: Border.all(
                            color: AppTheme.getPrimaryColor(context).withOpacity(0.2),
                            width: 1.5,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.15),
                              blurRadius: 10,
                              spreadRadius: 2,
                              offset: Offset(0, 4),
                            ),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            // Header with project name and status
                            Container(
                              padding: EdgeInsets.all(20),
                              decoration: BoxDecoration(
                                color: AppTheme.getPrimaryColor(context).withOpacity(0.1),
                                borderRadius: BorderRadius.only(
                                  topLeft: Radius.circular(20),
                                  topRight: Radius.circular(20),
                                ),
                              ),
                              child: Row(
                                children: [
                                  Container(
                                    padding: EdgeInsets.all(10),
                                    decoration: BoxDecoration(
                                      color: AppTheme.getPrimaryColor(context).withOpacity(0.2),
                                      borderRadius: BorderRadius.circular(12),
                                    ),
                                    child: Icon(
                                      Icons.folder_special,
                                      color: AppTheme.getPrimaryColor(context),
                                      size: 24,
                                    ),
                                  ),
                                  SizedBox(width: 12),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment: CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          '${indents[Index]['project_name']}',
                                          style: TextStyle(
                                            fontSize: 18,
                                            fontWeight: FontWeight.bold,
                                            color: AppTheme.getTextPrimary(context),
                                          ),
                                        ),
                                        SizedBox(height: 6),
                                        Container(
                                          padding: EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                                          decoration: BoxDecoration(
                                            color: getIndentStatusColor(indents[Index]['status']).withOpacity(0.2),
                                            borderRadius: BorderRadius.circular(12),
                                            border: Border.all(
                                              color: getIndentStatusColor(indents[Index]['status']).withOpacity(0.5),
                                              width: 1,
                                            ),
                                          ),
                                          child: Text(
                                            '${indents[Index]['status']}',
                                            style: TextStyle(
                                              color: getIndentStatusColor(indents[Index]['status']),
                                              fontSize: 12,
                                              fontWeight: FontWeight.bold,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            
                            // Content
                            Padding(
                              padding: EdgeInsets.all(20),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  // Material Row
                                  _buildInfoRow(
                                    Icons.build,
                                    'Material',
                                    '${indents[Index]['material']}',
                                  ),
                                  SizedBox(height: 16),
                                  
                                  // Quantity Row
                                  _buildInfoRow(
                                    Icons.numbers,
                                    'Quantity',
                                    '${indents[Index]['quantity']} ${indents[Index]['unit']}',
                                  ),
                                  SizedBox(height: 16),
                                  
                                  // Purpose Row
                                  _buildInfoRow(
                                    Icons.description,
                                    'Purpose',
                                    '${indents[Index]['purpose']}',
                                  ),
                                  SizedBox(height: 16),
                                  
                                  // Difference Cost Row
                                  _buildInfoRow(
                                    Icons.attach_money,
                                    'Difference Cost',
                                    '${indents[Index]['difference_cost']}',
                                  ),
                                  SizedBox(height: 16),
                                  
                                  // Approval Taken Row
                                  Row(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Container(
                                        padding: EdgeInsets.all(8),
                                        decoration: BoxDecoration(
                                          color: AppTheme.getPrimaryColor(context).withOpacity(0.1),
                                          borderRadius: BorderRadius.circular(8),
                                        ),
                                        child: Icon(
                                          Icons.check_circle,
                                          size: 18,
                                          color: indents[Index]['approval_taken'].toString() == '1'
                                              ? Colors.green
                                              : AppTheme.getTextSecondary(context),
                                        ),
                                      ),
                                      SizedBox(width: 12),
                                      Expanded(
                                        child: Column(
                                          crossAxisAlignment: CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              'Approval Taken',
                                              style: TextStyle(
                                                fontSize: 12,
                                                color: AppTheme.getTextSecondary(context),
                                                fontWeight: FontWeight.w500,
                                              ),
                                            ),
                                            SizedBox(height: 4),
                                            Text(
                                              indents[Index]['approval_taken'].toString() == '1' ? 'Yes' : 'No',
                                              style: TextStyle(
                                                fontSize: 16,
                                                fontWeight: FontWeight.w600,
                                                color: indents[Index]['approval_taken'].toString() == '1'
                                                    ? Colors.green
                                                    : AppTheme.getTextPrimary(context),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ],
                                  ),
                                  SizedBox(height: 20),
                                  
                                  // Timestamp
                                  Container(
                                    padding: EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                                    decoration: BoxDecoration(
                                      color: Theme.of(context).scaffoldBackgroundColor,
                                      borderRadius: BorderRadius.circular(8),
                                    ),
                                    child: Row(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        Icon(
                                          Icons.access_time,
                                          size: 14,
                                          color: AppTheme.getTextSecondary(context),
                                        ),
                                        SizedBox(width: 6),
                                        Text(
                                          'Created on ${indents[Index]['timestamp']}',
                                          style: TextStyle(
                                            color: AppTheme.getTextSecondary(context),
                                            fontSize: 12,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ));
                  }),
            ),
          ],
        ));
  }

  Widget _buildInfoRow(IconData icon, String label, String value) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: EdgeInsets.all(8),
          decoration: BoxDecoration(
                                          color: AppTheme.getPrimaryColor(context).withOpacity(0.1),
            borderRadius: BorderRadius.circular(8),
          ),
          child: Icon(
            icon,
            size: 18,
            color: AppTheme.getPrimaryColor(context),
          ),
        ),
        SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: TextStyle(
                  fontSize: 12,
                                                color: AppTheme.getTextSecondary(context),
                  fontWeight: FontWeight.w500,
                ),
              ),
              SizedBox(height: 4),
              Text(
                value,
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: AppTheme.getTextPrimary(context),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

