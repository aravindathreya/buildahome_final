import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/intl.dart';

import '../app_theme.dart';
import '../models/approved_po.dart';
import '../models/multi_material_site_proof.dart';
import '../services/camera_capture_recovery.dart';
import '../services/camera_permission.dart';
import '../services/location_service.dart';
import '../services/capture_time.dart';
import '../services/indent_units.dart';
import '../services/vehicle_types.dart';
import '../services/multi_material_site_proof_service.dart';
import '../widgets/location_required_dialog.dart';
import '../widgets/site_proof_partial_delivery_dialogs.dart';
import '../widgets/themed_scaffold.dart';
import '../user_facing_error.dart';
import '../services/offline/offline_chat_steps.dart' show offlineIsNetworkFailure;
import '../services/offline/offline_upload_queue.dart';

enum _WizardPhase { select, evidence, success }


class _LocalMedia {
  final File file;
  final bool isVideo;
  final DateTime? capturedAt;

  /// True once the immediate autosave upload succeeded (server has it).
  bool uploaded = false;

  /// In-flight immediate upload, awaited before submit.
  Future<void>? uploading;

  /// Server draft id/url so a later remove can detach the uploaded file.
  String? remoteId;
  String? remoteUrl;

  _LocalMedia({
    required this.file,
    required this.isVideo,
    this.capturedAt,
  });
}

class _MaterialDraft {
  final String materialKey;
  bool selected = false;
  String quantityReceivedToday = '';
  String comment = '';
  final List<_LocalMedia> photos = <_LocalMedia>[];
  final List<_LocalMedia> videos = <_LocalMedia>[];
  bool savedToServer = false;

  _MaterialDraft({required this.materialKey});
}

/// Multi-material site-proof:
/// 1) Select materials + quantity on each card
/// 2) Delivery proof (photo + video + measurement) + vehicle (Indian plate + media)
class MultiMaterialSiteProofScreen extends StatefulWidget {
  final String indentId;
  final String itemRunId;
  final Map<String, dynamic> task;
  final ApprovedPo? approvedPo;
  final Future<void> Function() onChanged;
  final Future<void> Function(String taskId)? onTaskFinished;

  /// Reopened after Android killed the app while the camera was open:
  /// go back to the evidence step and recover the photo/video.
  final bool restoreCapture;

  const MultiMaterialSiteProofScreen({
    super.key,
    required this.indentId,
    required this.itemRunId,
    required this.task,
    required this.onChanged,
    this.approvedPo,
    this.onTaskFinished,
    this.restoreCapture = false,
  });

  /// Reopens this screen from the dashboard after a camera restart.
  static Future<void> resumeAfterCameraRestart(
    BuildContext context,
    PendingCameraCapture pending,
  ) async {
    final extra = pending.extra;
    final indentId = extra['indent_id']?.toString().trim() ?? '';
    if (indentId.isEmpty) {
      await CameraCaptureRecovery.clearPending();
      return;
    }
    final taskRaw = extra['task'];
    final task = taskRaw is Map
        ? Map<String, dynamic>.from(taskRaw)
        : <String, dynamic>{};
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute(
        builder: (_) => MultiMaterialSiteProofScreen(
          indentId: indentId,
          itemRunId: extra['item_run_id']?.toString() ?? '',
          task: task,
          onChanged: () async {},
          restoreCapture: true,
        ),
      ),
    );
  }

  @override
  State<MultiMaterialSiteProofScreen> createState() =>
      _MultiMaterialSiteProofScreenState();
}

class _MultiMaterialSiteProofScreenState
    extends State<MultiMaterialSiteProofScreen> {
  final _service = MultiMaterialSiteProofService();
  final _searchController = TextEditingController();
  final _measurementController = TextEditingController();
  final _measurementUnitController = TextEditingController();
  final _vehicleNumberController = TextEditingController();
  final _driverNameController = TextEditingController();
  final _driverPhoneController = TextEditingController();
  final _vehicleCommentController = TextEditingController();
  final _siteCommentController = TextEditingController();

  MultiMaterialSiteProofSession? _session;
  final Map<String, _MaterialDraft> _drafts = {};
  List<String> _selectedOrder = [];
  _WizardPhase _phase = _WizardPhase.select;
  String _vehicleType = 'Truck';
  final List<_LocalMedia> _commonPhotos = [];
  final List<_LocalMedia> _commonVideos = [];
  final List<_LocalMedia> _vehiclePhotos = [];
  final List<_LocalMedia> _vehicleVideos = [];
  final List<MultiMaterialRemoteMedia> _remoteDeliveryMedia = [];
  final List<MultiMaterialRemoteMedia> _remoteVehicleMedia = [];
  final Set<String> _removingRemoteKeys = <String>{};

  Timer? _commonAutosaveTimer;
  bool _autosaving = false;
  bool _applyingSession = false;
  bool _loading = true;
  bool _offlineMode = false;
  bool _busy = false;
  String? _error;
  String? _selectValidation;

  bool _checkingLocation = true;
  bool _onSite = false;
  bool _siteConfigured = true;
  String? _locationError;
  bool _openSettingsHint = false;
  double? _distanceMeters;
  int _radiusMeters = 500;
  Future<void>? _locationCheckFuture;

  MultiMaterialSubmitResult? _submitResult;

  List<String> _vehicleTypes = List<String>.from(VehicleTypes.types);

  /// Loaded list plus the current value if it isn't in it (never drop a saved value).
  List<String> get _vehicleTypeOptions {
    final v = _vehicleType.trim();
    if (v.isEmpty || _vehicleTypes.contains(v)) return _vehicleTypes;
    return [..._vehicleTypes, v];
  }

  /// Measurement unit picked from the server list (session
  /// `measurement_unit_options`, else `/API/get_indent_units`).
  String _measurementUom = '';

  /// Used only if neither the session nor the server sends a default.
  static const _fallbackMeasurementUnit = 'SFT';

  List<String> get _serverMeasurementUnits {
    final fromSession = _session?.measurementUnitOptions ?? const <String>[];
    if (fromSession.isNotEmpty) return fromSession;
    return IndentUnits.units;
  }

  String get _defaultMeasurementUnit {
    final units = _serverMeasurementUnits;
    final fromServer = (_session?.measurementUnitDefault ?? '').trim();
    if (fromServer.isNotEmpty) return fromServer;
    if (units.contains(_fallbackMeasurementUnit)) {
      return _fallbackMeasurementUnit;
    }
    return units.isNotEmpty ? units.first : _fallbackMeasurementUnit;
  }

  String get _currentMeasurementUnit {
    final u = _measurementUom.trim();
    return u.isNotEmpty ? u : _defaultMeasurementUnit;
  }

  /// Server list plus the current value if missing (never drop a saved unit).
  List<String> get _measurementUnitOptions {
    final list = List<String>.from(_serverMeasurementUnits);
    final cur = _currentMeasurementUnit;
    if (cur.isNotEmpty && !list.contains(cur)) list.add(cur);
    return list;
  }

  @override
  void initState() {
    super.initState();
    VehicleTypes.load().then((list) {
      if (mounted) setState(() => _vehicleTypes = List<String>.from(list));
    });
    IndentUnits.load().then((_) {
      if (mounted) setState(() {});
    });
    _measurementController.addListener(_scheduleCommonAutosave);
    _measurementUnitController.addListener(_scheduleCommonAutosave);
    _vehicleNumberController.addListener(_scheduleCommonAutosave);
    _driverNameController.addListener(_scheduleCommonAutosave);
    _driverPhoneController.addListener(_scheduleCommonAutosave);
    _vehicleCommentController.addListener(_scheduleCommonAutosave);
    _siteCommentController.addListener(_scheduleCommonAutosave);
    _bootstrap();
  }

  @override
  void dispose() {
    _commonAutosaveTimer?.cancel();
    _measurementController.removeListener(_scheduleCommonAutosave);
    _measurementUnitController.removeListener(_scheduleCommonAutosave);
    _vehicleNumberController.removeListener(_scheduleCommonAutosave);
    _driverNameController.removeListener(_scheduleCommonAutosave);
    _driverPhoneController.removeListener(_scheduleCommonAutosave);
    _vehicleCommentController.removeListener(_scheduleCommonAutosave);
    _siteCommentController.removeListener(_scheduleCommonAutosave);
    _searchController.dispose();
    _measurementController.dispose();
    _measurementUnitController.dispose();
    _vehicleNumberController.dispose();
    _driverNameController.dispose();
    _driverPhoneController.dispose();
    _vehicleCommentController.dispose();
    _siteCommentController.dispose();
    super.dispose();
  }

  String get _itemRunId {
    final fromSession = _session?.itemRunId.toString() ?? '';
    if (fromSession.isNotEmpty && fromSession != '0') return fromSession;
    return widget.itemRunId.trim();
  }

  /// Vendor scoped to the opened task (spawn_meta / task fields).
  String? get _vendorId {
    final direct = widget.task['vendor_id']?.toString().trim() ?? '';
    if (direct.isNotEmpty) return direct;
    final meta = widget.task['spawn_meta'];
    if (meta is Map) {
      final v = meta['vendor_id']?.toString().trim() ?? '';
      if (v.isNotEmpty) return v;
    }
    final nested = widget.task['workflow_item_result'];
    if (nested is Map && nested['spawn_meta'] is Map) {
      final v =
          (nested['spawn_meta'] as Map)['vendor_id']?.toString().trim() ?? '';
      if (v.isNotEmpty) return v;
    }
    final ctx = widget.task['context'] ?? widget.task['context_json'];
    if (ctx is Map) {
      final v = ctx['vendor_id']?.toString().trim() ?? '';
      if (v.isNotEmpty) return v;
    }
    return null;
  }

  String get _subtitle {
    final po = widget.approvedPo;
    final parts = <String>[];
    final poNo =
        (po?.displayPoNumber() ?? _session?.poNumber ?? '').trim();
    if (poNo.isNotEmpty) parts.add(poNo);
    final project = (po?.projectName ?? _session?.projectName ?? '').trim();
    if (project.isNotEmpty) parts.add(project);
    final indent = widget.indentId.trim();
    if (indent.isNotEmpty) parts.add('#$indent');
    return parts.join(' · ');
  }

  List<MultiMaterialLine> get _materials => _session?.materials ?? const [];

  /// Materials that still have remaining quantity (partial deliveries).
  List<MultiMaterialLine> get _materialsWithRemaining {
    return _materials.where((m) {
      final remaining = m.remainingAsNumber;
      return remaining == null || remaining > 0.0001;
    }).toList();
  }

  List<MultiMaterialLine> get _filteredMaterials {
    final q = _searchController.text.trim().toLowerCase();
    final source = _materialsWithRemaining;
    if (q.isEmpty) return source;
    return source
        .where(
          (m) =>
              m.material.toLowerCase().contains(q) ||
              m.unit.toLowerCase().contains(q),
        )
        .toList();
  }

  List<MultiMaterialLine> get _selectedMaterials {
    return _selectedOrder
        .map((key) {
          try {
            return _materials.firstWhere((m) => m.materialKey == key);
          } catch (_) {
            return null;
          }
        })
        .whereType<MultiMaterialLine>()
        .toList();
  }

  _MaterialDraft _draftFor(String key) {
    return _drafts.putIfAbsent(key, () => _MaterialDraft(materialKey: key));
  }

  Future<MultiMaterialSiteProofSession?> _resolveOfflineSession() async {
    final cached = await _service.loadCachedSession(
      indentId: widget.indentId,
      itemRunId: widget.itemRunId,
    );
    if (cached != null && cached.itemRunId > 0) return cached;
    return MultiMaterialSiteProofService.buildOfflineFallbackSession(
      indentId: widget.indentId,
      itemRunId: widget.itemRunId,
      task: widget.task,
      approvedPo: widget.approvedPo,
    );
  }

  Future<void> _bootstrap() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    Future<void> finishWithSession(
      MultiMaterialSiteProofSession session, {
      required bool offline,
    }) async {
      _applySession(session);
      setState(() {
        _offlineMode = offline;
        _loading = false;
      });
      if (widget.restoreCapture) await _restoreLostCapture();
      await _refreshLocation(showFailureDialog: !offline);
    }

    final online = await OfflineUploads.instance.isOnline();
    if (!online) {
      final fallback = await _resolveOfflineSession();
      if (!mounted) return;
      if (fallback != null && fallback.itemRunId > 0) {
        await finishWithSession(fallback, offline: true);
        return;
      }
      setState(() {
        _loading = false;
        _error = 'No internet connection. Check your network and try again.';
      });
      return;
    }

    try {
      final session = await _service.fetchSession(
        indentId: widget.indentId,
        itemRunId: widget.itemRunId.isEmpty ? null : widget.itemRunId,
        vendorId: _vendorId,
      );
      if (!mounted) return;
      if (session.itemRunId <= 0) {
        setState(() {
          _loading = false;
          _error =
              'No open site-proof delivery for remaining materials. '
              'Backend must return a new/open item_run_id when quantities remain.';
        });
        return;
      }
      await finishWithSession(session, offline: false);
    } catch (e) {
      if (!mounted) return;
      final networkIssue = isConnectionError(e) ||
          offlineIsNetworkFailure(e) ||
          !(await OfflineUploads.instance.isOnline());
      if (networkIssue) {
        final fallback = await _resolveOfflineSession();
        if (!mounted) return;
        if (fallback != null && fallback.itemRunId > 0) {
          await finishWithSession(fallback, offline: true);
          return;
        }
      }
      setState(() {
        _loading = false;
        _error = userFacingError(e);
      });
    }
  }

  void _applySession(MultiMaterialSiteProofSession session) {
    _applyingSession = true;
    _session = session;
    _radiusMeters = session.nearSiteRadiusMeters;
    _measurementController.text = session.common.measurement;
    _measurementUnitController.text =
        _measurementQuantityFromStored(session.common.measurementUnit);
    _measurementUom =
        _measurementUnitFromStored(session.common.measurementUnit) ?? '';
    _vehicleNumberController.text = session.common.vehicleNumber;
    _driverNameController.text = session.common.driverName;
    _driverPhoneController.text = session.common.driverPhone;
    _vehicleCommentController.text = session.common.vehicleComment;
    _siteCommentController.text = session.common.siteComment;
    if (session.common.vehicleType.trim().isNotEmpty) {
      _vehicleType = session.common.vehicleType.trim();
    }

    _remoteDeliveryMedia
      ..clear()
      ..addAll(session.deliveryMedia);
    _remoteVehicleMedia
      ..clear()
      ..addAll(session.vehicleMedia);

    _selectedOrder = [];
    for (final line in session.materials) {
      final draft = _draftFor(line.materialKey);
      draft.selected = line.selected || line.completed;
      draft.quantityReceivedToday = line.quantityReceivedToday;
      draft.comment = line.comment;
      draft.savedToServer =
          line.completed || line.quantityReceivedToday.trim().isNotEmpty;
      if (draft.selected) _selectedOrder.add(line.materialKey);
    }

    // Auto-select when only one outstanding material (normal 1-line POs).
    final outstanding = session.materials.where((m) {
      final remaining = m.remainingAsNumber;
      if (remaining != null && remaining <= 0.0001) return false;
      return !m.completed;
    }).toList();
    if (_selectedOrder.isEmpty && outstanding.length == 1) {
      final line = outstanding.first;
      final draft = _draftFor(line.materialKey);
      draft.selected = true;
      if (draft.quantityReceivedToday.trim().isEmpty) {
        draft.quantityReceivedToday = '';
      }
      _selectedOrder = [line.materialKey];
    } else if (_selectedOrder.isEmpty && session.materials.length == 1) {
      final line = session.materials.first;
      final draft = _draftFor(line.materialKey);
      draft.selected = true;
      _selectedOrder = [line.materialKey];
    }
    _applyingSession = false;
  }

  void _scheduleCommonAutosave() {
    if (_applyingSession) return;
    if (_phase != _WizardPhase.evidence || _busy || _loading) return;
    if (_itemRunId.isEmpty) return;
    _commonAutosaveTimer?.cancel();
    _commonAutosaveTimer = Timer(const Duration(milliseconds: 900), () {
      unawaited(_autosaveCommonFields());
    });
  }

  Future<void> _autosaveCommonFields() async {
    if (!OfflineUploads.instance.online) return;
    if (_busy || _autosaving || _itemRunId.isEmpty) return;
    _autosaving = true;
    try {
      final fields = MultiMaterialCommonFields(
        measurement: _measurementController.text.trim(),
        measurementUnit: _storedMeasurementUnit(),
        siteComment: _siteCommentController.text.trim(),
        vehicleNumber: _normalizeVehicleNumber(
          _vehicleNumberController.text,
        ),
        vehicleType: _vehicleType,
        driverName: _driverNameController.text.trim(),
        driverPhone: _driverPhoneController.text.trim(),
        vehicleComment: _vehicleCommentController.text.trim(),
      );
      await _service.saveCommon(itemRunId: _itemRunId, fields: fields);
    } catch (_) {
      // Soft fail — user can still submit later.
    } finally {
      _autosaving = false;
    }
  }

  Future<void> _autosaveSelectedMaterials() async {
    if (!OfflineUploads.instance.online) return;
    if (_itemRunId.isEmpty) return;
    for (final line in _selectedMaterials) {
      final draft = _draftFor(line.materialKey);
      final err = _validateQuantity(line, draft);
      if (err != null) continue;
      try {
        await _service.saveMaterial(
          itemRunId: _itemRunId,
          materialKey: line.materialKey,
          quantityReceivedToday: draft.quantityReceivedToday.trim(),
          comment: draft.comment,
        );
        draft.savedToServer = true;
      } catch (_) {}
    }
  }

  Future<void> _refreshLocation({bool showFailureDialog = true}) async {
    final inFlight = _locationCheckFuture;
    if (inFlight != null) {
      await inFlight;
      return;
    }
    final future = _refreshLocationBody();
    _locationCheckFuture = future;
    try {
      await future;
    } finally {
      if (identical(_locationCheckFuture, future)) {
        _locationCheckFuture = null;
      }
    }
    if (showFailureDialog &&
        mounted &&
        !_checkingLocation &&
        !_onSite &&
        _siteConfigured) {
      final action = await showLocationRequiredDialog(context);
      if (action == LocationRequiredDialogResult.recheck && mounted) {
        await _refreshLocation();
      }
    }
  }

  Future<void> _refreshLocationBody() async {
    final session = _session;
    if (mounted) {
      setState(() {
        _checkingLocation = true;
        _locationError = null;
        _openSettingsHint = false;
      });
    }

    var onSite = _onSite;
    var siteConfigured = _siteConfigured;
    String? locationError;
    var openSettingsHint = false;
    double? distanceMeters = _distanceMeters;

    try {
      if (session == null) {
        onSite = true;
        siteConfigured = true;
        locationError = null;
      } else {
        final site = session.siteLocation;
        final available = session.siteLocationAvailable && site != null;
        if (!available) {
          siteConfigured = false;
          onSite = true;
          locationError = null;
          distanceMeters = null;
        } else {
          var result = await LocationService.checkProximityToSite(
            siteLatitude: site.latitude,
            siteLongitude: site.longitude,
            radiusMeters: _radiusMeters,
            actionLabel: 'continue',
          );
          if (!result.ok && kDebugMode && mounted) {
            final override = await _confirmDebugLocationOverride(
              result.error ?? 'Location check failed.',
            );
            if (override) {
              result = SiteProximityResult(
                ok: true,
                position: result.position,
                distanceMeters: result.distanceMeters,
              );
            }
          }
          siteConfigured = true;
          onSite = result.ok;
          distanceMeters = result.distanceMeters;
          locationError = result.ok ? null : result.error;
          openSettingsHint = result.openSettings;
        }
      }
    } catch (e) {
      siteConfigured = true;
      onSite = false;
      distanceMeters = null;
      locationError = 'Unable to get your current location.';
      openSettingsHint = true;
    } finally {
      if (mounted) {
        setState(() {
          _checkingLocation = false;
          _siteConfigured = siteConfigured;
          _onSite = onSite;
          _distanceMeters = distanceMeters;
          _locationError = locationError;
          _openSettingsHint = openSettingsHint;
        });
      }
    }
  }

  Future<bool> _confirmDebugLocationOverride(String message) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Debug: Override site check?'),
        content: Text(message),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Keep blocked'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Override'),
          ),
        ],
      ),
    );
    return result == true;
  }

  void _toggleMaterial(MultiMaterialLine line, bool? value) {
    final draft = _draftFor(line.materialKey);
    final selected = value ?? !draft.selected;
    setState(() {
      draft.selected = selected;
      _selectValidation = null;
      if (selected) {
        if (!_selectedOrder.contains(line.materialKey)) {
          _selectedOrder.add(line.materialKey);
        }
        if (draft.quantityReceivedToday.trim().isEmpty) {
          draft.quantityReceivedToday = '0';
        }
      } else {
        _selectedOrder.remove(line.materialKey);
      }
    });
  }

  String? _validateQuantity(MultiMaterialLine line, _MaterialDraft draft) {
    final qtyText = draft.quantityReceivedToday.trim();
    final qty = double.tryParse(qtyText.replaceAll(',', ''));
    if (qtyText.isEmpty || qty == null) {
      return 'Enter quantity for ${line.material}.';
    }
    if (qty <= 0) {
      return 'Quantity for ${line.material} must be greater than zero.';
    }
    final remaining = line.remainingAsNumber;
    if (remaining != null && qty > remaining + 0.0001) {
      return '${line.material}: cannot exceed remaining (${line.remainingQuantity} ${line.unit}).';
    }
    return null;
  }

  Future<void> _continueFromSelect() async {
    if (_checkingLocation || _locationCheckFuture != null) {
      if (mounted) {
        setState(() {
          _selectValidation = 'Still checking your location…';
        });
      }
      await (_locationCheckFuture ?? _refreshLocation(showFailureDialog: false));
      if (!mounted) return;
      if (_checkingLocation) return;
    }
    if (!_onSite && _siteConfigured) {
      final action = await showLocationRequiredDialog(context);
      if (action == LocationRequiredDialogResult.recheck && mounted) {
        await _refreshLocation();
      }
      return;
    }
    if (_selectedOrder.isEmpty) {
      setState(() => _selectValidation = 'Select at least one material.');
      return;
    }
    for (final line in _selectedMaterials) {
      final err = _validateQuantity(line, _draftFor(line.materialKey));
      if (err != null) {
        setState(() => _selectValidation = err);
        return;
      }
    }
    setState(() {
      _selectValidation = null;
      _busy = true;
    });
    try {
      await _autosaveSelectedMaterials();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _phase = _WizardPhase.evidence;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack(userFacingError(e), error: true);
    }
  }

  /// Generous cap so long temp / trailer / BH plates still fit.
  static const int _vehicleNumberMaxLength = 30;

  static final RegExp _measurementQuantityPattern = RegExp(
    r'^\d+(?:[.,]\d+)?$',
  );

  /// Trim and uppercase only. Keep spaces, hyphens and other characters
  /// so BH series, old plates, temp numbers, trailers, etc. all work.
  String _normalizeVehicleNumber(String raw) {
    return raw.trim().toUpperCase();
  }

  /// Pulls the numeric part from a stored value such as "450 Sqft" or "12.5 Sq. ft".
  String _measurementQuantityFromStored(String raw) {
    final match = RegExp(r'^(\d+(?:[.,]\d+)?)').firstMatch(raw.trim());
    return match?.group(1) ?? '';
  }

  /// Unit part of a stored value such as "450 SFT" or legacy "450 Sqft",
  /// matched to the server's spelling. Null when missing or unknown.
  String? _measurementUnitFromStored(String raw) {
    final match =
        RegExp(r'^\d+(?:[.,]\d+)?\s*(.*)$').firstMatch(raw.trim());
    final unit = (match?.group(1) ?? '').trim();
    if (unit.isEmpty) return null;
    final units = _serverMeasurementUnits;
    final lower = unit.toLowerCase();
    for (final u in units) {
      if (u.toLowerCase() == lower) return u;
    }
    const sqftAliases = {'sqft', 'sq ft', 'sq.ft', 'sq. ft', 'sq.ft.', 'sq. ft.'};
    if (sqftAliases.contains(lower.replaceAll(RegExp(r'\s+'), ' '))) {
      for (final u in units) {
        if (u.toLowerCase() == 'sft') return u;
      }
    }
    return null;
  }

  String _storedMeasurementUnit() {
    final qty = _measurementUnitController.text.trim();
    if (qty.isEmpty) return '';
    return '$qty $_currentMeasurementUnit';
  }

  bool _isValidMeasurementQuantity(String raw) {
    return _measurementQuantityPattern.hasMatch(raw.trim());
  }

  Future<void> _submitAll() async {
    final hasDeliveryPhoto = _commonPhotos.isNotEmpty ||
        _remoteDeliveryMedia.any((m) => !m.isVideo);
    final hasDeliveryVideo = _commonVideos.isNotEmpty ||
        _remoteDeliveryMedia.any((m) => m.isVideo);
    if (!hasDeliveryPhoto) {
      _snack('Add at least 1 delivery photo.', error: true);
      return;
    }
    if (!hasDeliveryVideo) {
      _snack('Add at least 1 delivery video.', error: true);
      return;
    }
    if (_measurementController.text.trim().isEmpty) {
      _snack('Measurement is required.', error: true);
      return;
    }
    final unitRaw = _measurementUnitController.text.trim();
    if (unitRaw.isEmpty) {
      _snack('Enter the measurement quantity.', error: true);
      return;
    }
    if (!_isValidMeasurementQuantity(unitRaw)) {
      _snack('Measurement quantity must be a number.', error: true);
      return;
    }
    if (_currentMeasurementUnit.trim().isEmpty) {
      _snack('Choose a measurement unit.', error: true);
      return;
    }

    final vehicleRaw = _normalizeVehicleNumber(_vehicleNumberController.text);
    if (vehicleRaw.isEmpty) {
      _snack('Vehicle number is required.', error: true);
      return;
    }
    if (vehicleRaw.length > _vehicleNumberMaxLength) {
      _snack('Vehicle number can be at most 30 characters.', error: true);
      return;
    }
    final hasVehiclePhoto = _vehiclePhotos.isNotEmpty ||
        _remoteVehicleMedia.any((m) => !m.isVideo);
    final hasVehicleVideo = _vehicleVideos.isNotEmpty ||
        _remoteVehicleMedia.any((m) => m.isVideo);
    if (!hasVehiclePhoto) {
      _snack('Add at least 1 vehicle photo.', error: true);
      return;
    }
    if (!hasVehicleVideo) {
      _snack('Add at least 1 vehicle video.', error: true);
      return;
    }

    final normalizedVehicle = vehicleRaw;
    final commonFields = MultiMaterialCommonFields(
      measurement: _measurementController.text.trim(),
      measurementUnit: _storedMeasurementUnit(),
      siteComment: _siteCommentController.text.trim(),
      vehicleNumber: normalizedVehicle,
      vehicleType: _vehicleType,
      driverName: _driverNameController.text.trim(),
      driverPhone: _driverPhoneController.text.trim(),
      vehicleComment: _vehicleCommentController.text.trim(),
    );

    Future<void> queueEntireProofOffline() async {
      final matEntries = <OfflineMaterialEntry>[
        for (final line in _selectedMaterials)
          OfflineMaterialEntry(
            materialKey: line.materialKey,
            quantityReceivedToday:
                _draftFor(line.materialKey).quantityReceivedToday.trim(),
            comment: _draftFor(line.materialKey).comment,
          ),
      ];
      final deliveryFiles = <_LocalMedia>[
        ..._commonPhotos,
        ..._commonVideos,
      ].where((m) => !m.uploaded).toList();
      final vehicleFiles = <_LocalMedia>[
        ..._vehiclePhotos,
        ..._vehicleVideos,
      ].where((m) => !m.uploaded).toList();

      final poTitle = _subtitle.trim().isNotEmpty
          ? 'Site proof · $_subtitle'
          : 'Site proof · Indent #${widget.indentId}';
      final nav = <String, String>{};
      final tid = (widget.task['id'] ?? '').toString().trim();
      if (tid.isNotEmpty) nav['task_id'] = tid;
      if (_itemRunId.isNotEmpty) nav['item_run_id'] = _itemRunId;
      final pid =
          (widget.task['project_id'] ?? widget.approvedPo?.projectId ?? '')
              .toString()
              .trim();
      if (pid.isNotEmpty && pid != '0') nav['project_id'] = pid;

      await _service.enqueueFullOfflineSubmit(
        itemRunId: _itemRunId,
        title: poTitle,
        materials: matEntries,
        commonFields: commonFields,
        deliveryFiles: deliveryFiles.map((m) => m.file).toList(),
        deliveryCapturedAts: deliveryFiles
            .map((m) => m.capturedAt)
            .whereType<DateTime>()
            .map(CaptureTime.toOffsetIso)
            .toList(),
        vehicleFiles: vehicleFiles.map((m) => m.file).toList(),
        vehicleCapturedAts: vehicleFiles
            .map((m) => m.capturedAt)
            .whereType<DateTime>()
            .map(CaptureTime.toOffsetIso)
            .toList(),
        nav: nav,
      );
      if (!mounted) return;
      setState(() => _busy = false);
      _snack(offlineQueuedMessage);
      Navigator.of(context).pop(true);
    }

    setState(() => _busy = true);
    if (!await OfflineUploads.instance.isOnline()) {
      await queueEntireProofOffline();
      return;
    }

    try {
      // 1) Save each material quantity only (no per-material media)
      for (final line in _selectedMaterials) {
        final draft = _draftFor(line.materialKey);
        await _service.saveMaterial(
          itemRunId: _itemRunId,
          materialKey: line.materialKey,
          quantityReceivedToday: draft.quantityReceivedToday.trim(),
          comment: draft.comment,
        );
        draft.savedToServer = true;
      }

      // 2) Delivery-level common fields
      await _service.saveCommon(itemRunId: _itemRunId, fields: commonFields);

      // Let in-flight autosave uploads finish so nothing goes up twice.
      await Future.wait([
        for (final m in [
          ..._commonPhotos,
          ..._commonVideos,
          ..._vehiclePhotos,
          ..._vehicleVideos,
        ])
          if (m.uploading != null) m.uploading!,
      ]);

      // 3) Delivery proof media (skip files the autosave already uploaded)
      final deliveryMedia = <_LocalMedia>[
        ..._commonPhotos,
        ..._commonVideos,
      ].where((m) => !m.uploaded).toList();
      if (deliveryMedia.isNotEmpty) {
        await _service.uploadCommonFiles(
          itemRunId: _itemRunId,
          files: deliveryMedia.map((m) => m.file).toList(),
          capturedAts: deliveryMedia
              .map((m) => m.capturedAt)
              .whereType<DateTime>()
              .map(CaptureTime.toOffsetIso)
              .toList(),
        );
      }

      // 4) Vehicle media
      final vehicleMedia = <_LocalMedia>[
        ..._vehiclePhotos,
        ..._vehicleVideos,
      ].where((m) => !m.uploaded).toList();
      if (vehicleMedia.isNotEmpty) {
        await _service.uploadVehicleFiles(
          itemRunId: _itemRunId,
          files: vehicleMedia.map((m) => m.file).toList(),
          capturedAts: vehicleMedia
              .map((m) => m.capturedAt)
              .whereType<DateTime>()
              .map(CaptureTime.toOffsetIso)
              .toList(),
        );
      }

      // 5) Submit
      final result = await _service.submit(itemRunId: _itemRunId);
      await widget.onChanged();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _submitResult = result;
      });
      await _showSubmitConfirmationAndExit(result);
    } on OfflineUploadQueued {
      await queueEntireProofOffline();
    } catch (e) {
      if (!mounted) return;
      if (isConnectionError(e) ||
          offlineIsNetworkFailure(e) ||
          !(await OfflineUploads.instance.isOnline())) {
        await queueEntireProofOffline();
        return;
      }
      setState(() => _busy = false);
      _snack(userFacingError(e), error: true);
    }
  }

  Future<void> _showSubmitConfirmationAndExit(
    MultiMaterialSubmitResult result,
  ) async {
    final remaining = result.hasRemainingMaterials;
    // Partial delivery keeps the task open unless the user chooses to close it.
    var markFinished = !remaining;
    final taskId = widget.task['id']?.toString().trim() ?? '';

    if (!mounted) return;
    if (markFinished) {
      await SiteProofPartialDeliveryStore.clear(
        taskId: taskId,
        itemRunId: _itemRunId,
        indentId: widget.indentId,
      );
      await _showFullQuantitySheet();
    } else {
      final breakdowns = _buildPartialBreakdowns();
      final remainingSummary = _buildRemainingSummary(breakdowns);
      final action = await showSiteProofPartialDeliverySheet(
        context,
        breakdowns: breakdowns,
        remainingSummary: remainingSummary,
      );
      if (action == SiteProofPartialAction.closeTask) {
        try {
          await _service.closeDeliveryTask(
            itemRunId: _itemRunId,
            taskId: taskId,
          );
        } catch (e) {
          if (mounted) {
            _snack(userFacingError(e), error: true);
          }
          return;
        }
        await SiteProofPartialDeliveryStore.clear(
          taskId: taskId,
          itemRunId: _itemRunId,
          indentId: widget.indentId,
        );
        markFinished = true;
      } else {
        await SiteProofPartialDeliveryStore.saveRemaining(
          taskId: taskId,
          itemRunId: _itemRunId,
          indentId: widget.indentId,
          remainingLabel: remainingSummary,
        );
      }
    }
    if (markFinished) {
      if (taskId.isNotEmpty) {
        await widget.onTaskFinished?.call(taskId);
      }
    }
    if (!mounted) return;
    Navigator.of(context).pop(true);
  }

  List<SiteProofQuantityBreakdown> _buildPartialBreakdowns() {
    final sessionMaterials = _session?.materials ?? const <MultiMaterialLine>[];
    final lines = sessionMaterials.isNotEmpty
        ? sessionMaterials
        : _selectedMaterials;
    final out = <SiteProofQuantityBreakdown>[];

    for (final line in lines) {
      final draft = _drafts[line.materialKey];
      final ordered = double.tryParse(line.orderedQuantity.trim());
      final prev =
          double.tryParse(line.previouslyReceivedQuantity.trim()) ?? 0;
      final today = draft == null
          ? 0.0
          : (double.tryParse(draft.quantityReceivedToday.trim()) ?? 0.0);
      final unit = line.unit.trim();

      final orderedText =
          ordered != null ? _fmtQty(ordered) : line.orderedQuantity.trim();
      final totalReceived = ordered != null
          ? (prev + today > ordered ? ordered : prev + today)
          : (prev + today);
      final receivedText = _fmtQty(totalReceived);

      double? rem;
      if (ordered != null) {
        rem = (ordered - totalReceived).clamp(0.0, double.infinity);
      } else {
        final parsedRem = double.tryParse(line.remainingQuantity.trim());
        if (parsedRem != null) {
          rem = (parsedRem - today).clamp(0.0, double.infinity);
        }
      }
      final remText = rem != null ? _fmtQty(rem) : line.remainingQuantity.trim();

      // If multiple materials exist, include ones that were updated or still have remaining qty.
      if (lines.length > 1 && today <= 0 && (rem == null || rem <= 0)) {
        continue;
      }

      out.add(SiteProofQuantityBreakdown(
        materialName: line.material,
        orderedLabel: '$orderedText $unit'.trim(),
        receivedLabel: '$receivedText $unit'.trim(),
        remainingLabel: '$remText $unit'.trim(),
      ));
    }

    if (out.isEmpty && _selectedMaterials.isNotEmpty) {
      final line = _selectedMaterials.first;
      final draft = _draftFor(line.materialKey);
      final unit = line.unit.trim();
      out.add(SiteProofQuantityBreakdown(
        materialName: line.material,
        orderedLabel: '${line.orderedQuantity.trim()} $unit'.trim(),
        receivedLabel: '${draft.quantityReceivedToday.trim()} $unit'.trim(),
        remainingLabel: '${line.remainingQuantity.trim()} $unit'.trim(),
      ));
    }
    return out;
  }

  String _buildRemainingSummary(List<SiteProofQuantityBreakdown> breakdowns) {
    if (breakdowns.isEmpty) return 'remaining quantity';
    if (breakdowns.length == 1) return breakdowns.first.remainingLabel;
    final parts = breakdowns
        .where((b) => b.remainingLabel.isNotEmpty && !b.remainingLabel.startsWith('0 '))
        .map((b) => '${b.materialName}: ${b.remainingLabel}')
        .toList();
    if (parts.isEmpty) return breakdowns.first.remainingLabel;
    return parts.join(', ');
  }

  String _fmtQty(double v) =>
      v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);

  Future<void> _showFullQuantitySheet() async {
    const accent = AppTheme.accentBlue;
    final rows = <Widget>[];
    for (final line in _selectedMaterials) {
      final draft = _draftFor(line.materialKey);
      final ordered = double.tryParse(line.orderedQuantity.trim());
      final prev =
          double.tryParse(line.previouslyReceivedQuantity.trim()) ?? 0;
      final today = double.tryParse(draft.quantityReceivedToday.trim()) ?? 0;
      final orderedText =
          ordered != null ? _fmtQty(ordered) : line.orderedQuantity.trim();
      final receivedText = ordered != null
          ? _fmtQty(prev + today > ordered ? ordered : prev + today)
          : draft.quantityReceivedToday.trim();
      final unit = line.unit.trim();
      if (rows.isNotEmpty) rows.add(const Divider(height: 20));
      if (_selectedMaterials.length > 1) {
        rows.add(Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            line.material,
            style: const TextStyle(fontWeight: FontWeight.w800),
          ),
        ));
      }
      rows.add(_sheetRow(
        Icons.layers_outlined,
        'Ordered quantity',
        '$orderedText $unit'.trim(),
      ));
      rows.add(const SizedBox(height: 12));
      rows.add(_sheetRow(
        Icons.local_shipping_outlined,
        'Received quantity',
        '$receivedText $unit'.trim(),
      ));
    }

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      isDismissible: false,
      enableDrag: false,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) {
        final cs = Theme.of(sheetContext).colorScheme;
        return Container(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.of(sheetContext).size.height * 0.9,
          ),
          decoration: BoxDecoration(
            color: Theme.of(sheetContext).scaffoldBackgroundColor,
            borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
          ),
          padding: const EdgeInsets.fromLTRB(24, 12, 24, 24),
          child: SafeArea(
            top: false,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: AppTheme.mutedGrey.withValues(alpha: 0.5),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  const SizedBox(height: 24),
                  Container(
                    width: 96,
                    height: 96,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.15),
                      shape: BoxShape.circle,
                    ),
                    alignment: Alignment.center,
                    child: Container(
                      width: 64,
                      height: 64,
                      decoration: const BoxDecoration(
                        color: accent,
                        shape: BoxShape.circle,
                      ),
                      child: const Icon(
                        Icons.check_rounded,
                        size: 40,
                        color: Colors.white,
                      ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    'Site Proof Submitted',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: cs.onSurface,
                    ),
                  ),
                  const SizedBox(height: 8),
                  const Text(
                    'The full quantity has been received and recorded successfully.',
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: AppTheme.mutedGrey,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                  const SizedBox(height: 20),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: cs.surface,
                      borderRadius: BorderRadius.circular(16),
                      border: Border.all(
                        color: AppTheme.mutedGrey.withValues(alpha: 0.3),
                      ),
                    ),
                    child: Column(
                      children: [
                        ...rows,
                        const Divider(height: 24),
                        Row(
                          children: [
                            const Icon(
                              Icons.check_circle_outline,
                              color: accent,
                              size: 22,
                            ),
                            const SizedBox(width: 12),
                            const Expanded(
                              child: Text(
                                'Status',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                            ),
                            Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 12,
                                vertical: 5,
                              ),
                              decoration: BoxDecoration(
                                color: accent,
                                borderRadius: BorderRadius.circular(20),
                              ),
                              child: const Text(
                                'Completed',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 13,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    height: 54,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: AppTheme.navy,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(16),
                        ),
                      ),
                      onPressed: () => Navigator.of(sheetContext).pop(),
                      child: const Text(
                        'Done',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _sheetRow(IconData icon, String label, String value) {
    return Row(
      children: [
        Icon(icon, color: AppTheme.mutedGrey, size: 22),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            label,
            style: const TextStyle(fontWeight: FontWeight.w600),
          ),
        ),
        Text(value, style: const TextStyle(fontWeight: FontWeight.w800)),
      ],
    );
  }

  Future<void> _uploadDeliveryMediaNow(List<_LocalMedia> mediaItems) async {
    if (mediaItems.isEmpty || _itemRunId.isEmpty) return;
    final files = mediaItems.map((m) => m.file).toList();
    final capturedAts = mediaItems
        .map((m) => m.capturedAt)
        .whereType<DateTime>()
        .map(CaptureTime.toOffsetIso)
        .toList();
    try {
      final body = await _service.uploadCommonFiles(
        itemRunId: _itemRunId,
        files: files,
        capturedAts: capturedAts,
      );
      _applyUploadedIds(mediaItems, body);
      for (final m in mediaItems) {
        m.uploaded = true;
      }
    } on OfflineUploadQueued {
      // BIL-77: saved on the phone; don't upload again on submit.
      for (final m in mediaItems) {
        m.uploaded = true;
      }
      if (!mounted) return;
      _snack(offlineQueuedMessage);
    } catch (e) {
      if (!mounted) return;
      _snack(
        'Could not autosave delivery media: ${userFacingError(e)}',
        error: true,
      );
    }
  }

  Future<void> _uploadVehicleMediaNow(List<_LocalMedia> mediaItems) async {
    if (mediaItems.isEmpty || _itemRunId.isEmpty) return;
    final files = mediaItems.map((m) => m.file).toList();
    final capturedAts = mediaItems
        .map((m) => m.capturedAt)
        .whereType<DateTime>()
        .map(CaptureTime.toOffsetIso)
        .toList();
    try {
      final body = await _service.uploadVehicleFiles(
        itemRunId: _itemRunId,
        files: files,
        capturedAts: capturedAts,
      );
      _applyUploadedIds(mediaItems, body);
      for (final m in mediaItems) {
        m.uploaded = true;
      }
    } on OfflineUploadQueued {
      // BIL-77: saved on the phone; don't upload again on submit.
      for (final m in mediaItems) {
        m.uploaded = true;
      }
      if (!mounted) return;
      _snack(offlineQueuedMessage);
    } catch (e) {
      if (!mounted) return;
      _snack(
        'Could not autosave vehicle media: ${userFacingError(e)}',
        error: true,
      );
    }
  }

  static const _slotDelivery = 'delivery';
  static const _slotVehicle = 'vehicle';

  /// JSON-safe copy of the task so the screen can be reopened after a restart.
  Map<String, dynamic> _taskForRestore() {
    try {
      final decoded = jsonDecode(jsonEncode(widget.task));
      if (decoded is Map) return Map<String, dynamic>.from(decoded);
    } catch (_) {}
    return <String, dynamic>{
      'id': widget.task['id']?.toString(),
      if (_vendorId != null) 'vendor_id': _vendorId,
    };
  }

  PendingCameraCapture _pendingCapture({
    required String slot,
    required bool isVideo,
  }) {
    return PendingCameraCapture.now(
      screen: CameraCaptureScreens.multiMaterialSiteProof,
      slot: slot,
      key: _itemRunId,
      isVideo: isVideo,
      extra: <String, dynamic>{
        'indent_id': widget.indentId,
        'item_run_id': _itemRunId,
        'task': _taskForRestore(),
      },
    );
  }

  /// After Android killed the app while the camera was open: show the
  /// evidence step again and add + upload the recovered photo/video.
  Future<void> _restoreLostCapture() async {
    final pending = await CameraCaptureRecovery.readPending();
    final files = await CameraCaptureRecovery.takeLostFilesFor(
      CameraCaptureScreens.multiMaterialSiteProof,
    );
    if (!mounted) return;
    if (_selectedOrder.isNotEmpty) {
      setState(() => _phase = _WizardPhase.evidence);
    }
    if (pending == null || files.isEmpty) return;
    final isVehicle = pending.slot == _slotVehicle;
    var added = 0;
    for (final picked in files) {
      final isVideo = pending.isVideo || _looksLikeVideo(picked.path);
      final media = await _stampCopy(picked, isVideo: isVideo);
      if (media == null || !mounted) continue;
      setState(() {
        if (isVehicle) {
          (isVideo ? _vehicleVideos : _vehiclePhotos).add(media);
        } else {
          (isVideo ? _commonVideos : _commonPhotos).add(media);
        }
      });
      _startUpload(media, vehicle: isVehicle);
      added++;
    }
    if (added > 0) {
      _snack(
        'The app restarted while the camera was open. Your '
        '${pending.isVideo ? 'video' : 'photo'} was recovered.',
      );
    }
  }

  static bool _looksLikeVideo(String path) {
    final lower = path.toLowerCase();
    return lower.endsWith('.mp4') ||
        lower.endsWith('.mov') ||
        lower.endsWith('.3gp') ||
        lower.endsWith('.mkv') ||
        lower.endsWith('.webm');
  }

  /// Copies the picked file to a capture-time stamped name.
  Future<_LocalMedia?> _stampCopy(XFile picked, {required bool isVideo}) async {
    try {
      final capturedAt = CaptureTime.nowLocal();
      final name = CaptureTime.stampFilename(isVideo: isVideo, at: capturedAt);
      final path =
          '${Directory.systemTemp.path}${Platform.pathSeparator}$name';
      final copied = await File(picked.path).copy(path);
      return _LocalMedia(
        file: copied,
        isVideo: isVideo,
        capturedAt: capturedAt,
      );
    } catch (e) {
      _snack(
        'Could not save the ${isVideo ? 'video' : 'photo'}: '
        '${userFacingError(e)}',
        error: true,
      );
      return null;
    }
  }

  /// Uploads right away when online; offline keeps media local so submit
  /// bundles everything into one atomic offline queue group.
  void _startUpload(_LocalMedia media, {required bool vehicle}) {
    if (!OfflineUploads.instance.online) return;
    media.uploading = vehicle
        ? _uploadVehicleMediaNow([media])
        : _uploadDeliveryMediaNow([media]);
  }

  bool get _proofLocked {
    if (_phase == _WizardPhase.success || _busy) return true;
    final status = (_session?.status ?? '').trim().toLowerCase();
    return status == 'submitted' ||
        status == 'completed' ||
        status == 'cancelled' ||
        status == 'skipped';
  }

  void _applyUploadedIds(
    List<_LocalMedia> mediaItems,
    Map<String, dynamic> body,
  ) {
    final uploaded = body['uploaded'];
    if (uploaded is! List) return;
    final entries = <Map<String, dynamic>>[];
    for (final row in uploaded) {
      if (row is Map) entries.add(Map<String, dynamic>.from(row));
    }
    for (var i = 0; i < mediaItems.length && i < entries.length; i++) {
      final row = entries[i];
      final id = (row['id'] ??
              row['document_id'] ??
              row['file_id'] ??
              '')
          .toString()
          .trim();
      final url = (row['url'] ??
              row['file_url'] ??
              row['path'] ??
              '')
          .toString()
          .trim();
      if (id.isNotEmpty) mediaItems[i].remoteId = id;
      if (url.isNotEmpty) mediaItems[i].remoteUrl = url;
    }
  }

  String _remoteKey(MultiMaterialRemoteMedia remote) {
    final id = remote.id.trim();
    if (id.isNotEmpty) return id;
    return remote.url.trim();
  }

  Future<void> _detachOnServer({
    String? mediaId,
    String? url,
    required bool vehicle,
  }) {
    return _service.removeMedia(
      itemRunId: _itemRunId,
      mediaId: mediaId,
      url: url,
      slot: vehicle ? 'vehicle' : 'delivery',
    );
  }

  Future<void> _removeLocalMedia(
    List<_LocalMedia> list,
    int index, {
    required bool vehicle,
  }) async {
    if (_proofLocked || index < 0 || index >= list.length) return;
    final media = list[index];
    setState(() => list.removeAt(index));
    if (media.uploading != null) {
      try {
        await media.uploading;
      } catch (_) {}
    }
    final id = (media.remoteId ?? '').trim();
    final url = (media.remoteUrl ?? '').trim();
    final needsServer = media.uploaded || id.isNotEmpty || url.isNotEmpty;
    if (!needsServer || _itemRunId.isEmpty) return;
    try {
      await _detachOnServer(
        mediaId: id.isEmpty ? null : id,
        url: url.isEmpty ? null : url,
        vehicle: vehicle,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        final insertAt = index <= list.length ? index : list.length;
        list.insert(insertAt, media);
      });
      _snack(
        'Could not remove the ${media.isVideo ? 'video' : 'photo'}: '
        '${userFacingError(e)}',
        error: true,
      );
    }
  }

  Future<void> _removeRemoteMedia(
    MultiMaterialRemoteMedia remote, {
    required bool vehicle,
  }) async {
    if (_proofLocked) return;
    final key = _remoteKey(remote);
    if (key.isEmpty || _removingRemoteKeys.contains(key)) return;
    final list = vehicle ? _remoteVehicleMedia : _remoteDeliveryMedia;
    final previousIndex = list.indexOf(remote);
    setState(() {
      _removingRemoteKeys.add(key);
      list.remove(remote);
    });
    try {
      await _detachOnServer(
        mediaId: remote.id.trim().isEmpty ? null : remote.id.trim(),
        url: remote.url.trim().isEmpty ? null : remote.url.trim(),
        vehicle: vehicle,
      );
    } catch (e) {
      if (!mounted) return;
      setState(() {
        final insertAt = previousIndex >= 0 && previousIndex <= list.length
            ? previousIndex
            : list.length;
        list.insert(insertAt, remote);
      });
      _snack(
        'Could not remove the ${remote.isVideo ? 'video' : 'photo'}: '
        '${userFacingError(e)}',
        error: true,
      );
    } finally {
      if (mounted) {
        setState(() => _removingRemoteKeys.remove(key));
      }
    }
  }

  Future<_LocalMedia?> _capturePhoto({required String slot}) async {
    if (!await ensureCameraPermission(context)) {
      _snack(
        'Camera access is needed to take a photo. Allow Camera for '
        'buildAhome in Settings > Apps > buildAhome > Permissions.',
        error: true,
      );
      return null;
    }
    if (!mounted) return null;
    final XFile? picked;
    try {
      // In-app camera on Android (can't be killed); falls back to the
      // phone's camera app with a pending record for restart recovery.
      picked = await CameraCaptureRecovery.capturePhoto(
        context,
        pending: _pendingCapture(slot: slot, isVideo: false),
        imageQuality: 88,
      );
    } catch (e) {
      _snack(_cameraErrorMessage(e, isVideo: false), error: true);
      return null;
    }
    if (picked == null) return null;
    return _stampCopy(picked, isVideo: false);
  }

  /// Records with the phone's own camera app. That app records the sound
  /// itself, so only Camera access is needed here; asking for Microphone too
  /// made Add video stop silently on phones (e.g. Redmi / HyperOS) where only
  /// Camera had been allowed.
  Future<_LocalMedia?> _recordVideo({required String slot}) async {
    if (!await ensureCameraPermission(context)) {
      _snack(
        'Camera access is needed to record a video. Allow Camera for '
        'buildAhome in Settings > Apps > buildAhome > Permissions.',
        error: true,
      );
      return null;
    }
    if (!mounted) return null;
    final XFile? picked;
    try {
      picked = await CameraCaptureRecovery.recordVideo(
        pending: _pendingCapture(slot: slot, isVideo: true),
        maxDuration: const Duration(seconds: 60),
      );
    } catch (e) {
      _snack(_cameraErrorMessage(e, isVideo: true), error: true);
      return null;
    }
    if (picked == null) return null;
    return _stampCopy(picked, isVideo: true);
  }

  Future<List<_LocalMedia>> _pickPhotos({
    required String slot,
    int? limit,
  }) async {
    final one = await _capturePhoto(slot: slot);
    return one == null ? const [] : [one];
  }

  Future<List<_LocalMedia>> _pickVideos({
    required String slot,
    int? limit,
  }) async {
    final one = await _recordVideo(slot: slot);
    return one == null ? const [] : [one];
  }

  Future<void> _appendMedia({
    required String slot,
    required bool video,
    required bool vehicle,
    required List<_LocalMedia> local,
    required int remoteCount,
    int? maxItems,
  }) async {
    final remaining =
        maxItems == null ? null : maxItems - local.length - remoteCount;
    if (remaining != null && remaining <= 0) return;
    final picked = video
        ? await _pickVideos(slot: slot, limit: remaining)
        : await _pickPhotos(slot: slot, limit: remaining);
    if (!mounted || picked.isEmpty) return;
    setState(() => local.addAll(picked));
    for (final media in picked) {
      _startUpload(media, vehicle: vehicle);
    }
  }

  String _cameraErrorMessage(Object error, {required bool isVideo}) {
    final what = isVideo ? 'record a video' : 'take a photo';
    if (error is PlatformException) {
      final blob =
          '${error.code} ${error.message ?? ''}'.toLowerCase();
      if (blob.contains('camera_access_denied') ||
          blob.contains('permission') ||
          blob.contains('denied')) {
        return 'Could not $what: camera access is blocked. Allow Camera for '
            'buildAhome in Settings > Apps > buildAhome > Permissions.';
      }
      if (blob.contains('no_available_camera') ||
          blob.contains('activity') ||
          blob.contains('no camera')) {
        return 'Could not $what: no camera app was found on this phone.';
      }
      final detail = (error.message ?? error.code).trim();
      return 'Could not $what${detail.isEmpty ? '' : ' ($detail)'}.';
    }
    return 'Could not $what: ${userFacingError(error)}';
  }

  void _snack(String message, {bool error = false}) {
    if (!mounted || message.trim().isEmpty) return;
    if (isLocationOrSiteDistanceError(message)) {
      showLocationRequiredDialog(context).then((action) {
        if (action == LocationRequiredDialogResult.recheck && mounted) {
          _refreshLocation();
        }
      });
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(message.trim()),
        backgroundColor: error ? Colors.red : Colors.green,
      ),
    );
  }

  void _goBack() {
    if (_busy) return;
    switch (_phase) {
      case _WizardPhase.select:
        Navigator.of(context).maybePop();
        break;
      case _WizardPhase.evidence:
        setState(() => _phase = _WizardPhase.select);
        break;
      case _WizardPhase.success:
        Navigator.of(context).pop();
        break;
    }
  }

  String? _remainingAfterThis(MultiMaterialLine line, String qtyText) {
    final remaining = line.remainingAsNumber;
    final qty = double.tryParse(qtyText.trim().replaceAll(',', ''));
    if (remaining == null || qty == null) return null;
    final after = remaining - qty;
    final formatted = after == after.roundToDouble()
        ? after.round().toString()
        : after.toStringAsFixed(2);
    return '$formatted ${line.unit}'.trim();
  }

  @override
  Widget build(BuildContext context) {
    return ThemedScaffold(
      title: 'Upload site proof for PO',
      automaticallyImplyLeading: false,
      leading: IconButton(
        icon: const Icon(Icons.arrow_back_rounded),
        onPressed: _busy ? null : _goBack,
      ),
      actions: [
        if (_phase == _WizardPhase.evidence)
          const Padding(
            padding: EdgeInsets.only(right: 12),
            child: Center(
              child: Text(
                '2 of 2',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13,
                  color: AppTheme.mutedGrey,
                ),
              ),
            ),
          ),
      ],
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? _ErrorPane(message: _error!, onRetry: _bootstrap)
              : Stack(
                  children: [
                    _buildPhaseBody(),
                    if (_busy)
                      Positioned.fill(
                        child: Container(
                          color: Colors.black26,
                          child: const Center(
                            child: CircularProgressIndicator(),
                          ),
                        ),
                      ),
                  ],
                ),
    );
  }

  Widget _buildPhaseBody() {
    switch (_phase) {
      case _WizardPhase.select:
        return _buildSelectPhase();
      case _WizardPhase.evidence:
        return _buildEvidencePhase();
      case _WizardPhase.success:
        return _buildSuccessPhase();
    }
  }

  Widget _buildOfflineNoticeBanner() {
    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: const Color(0xFF8A5A00).withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: const Color(0xFFD97706).withValues(alpha: 0.55),
        ),
      ),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            Icons.wifi_off_rounded,
            size: 18,
            color: Color(0xFFFBBF24),
          ),
          SizedBox(width: 10),
          Expanded(
            child: Text(
              'Offline mode — fill in details and capture photos/videos. '
              'Everything will upload and submit automatically when network returns.',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                height: 1.35,
              ),
            ),
          ),
        ],
      ),
    );
  }

  // ─── STEP 1: select + quantity ───────────────────────────────────────────

  Widget _buildSelectPhase() {
    final selectedCount = _selectedOrder.length;
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              if (_offlineMode) _buildOfflineNoticeBanner(),
              if (_subtitle.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    _subtitle,
                    style: const TextStyle(
                      color: AppTheme.mutedGrey,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                ),
              _GpsBanner(
                isChecking: _checkingLocation,
                onSite: _onSite,
                siteConfigured: _siteConfigured,
                error: _locationError,
                distanceMeters: _distanceMeters,
                radiusMeters: _radiusMeters,
                showOpenSettings: _openSettingsHint,
                onRecheck: _checkingLocation ? null : _refreshLocation,
                onOpenSettings: _openSettingsHint
                    ? () => LocationService.openRelevantLocationSettings()
                    : null,
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Text(
                    'Materials (${_materialsWithRemaining.length})',
                    style: TextStyle(
                      fontSize: 17,
                      fontWeight: FontWeight.w800,
                      color: AppTheme.darkTextPrimary,
                    ),
                  ),
                  const Spacer(),
                  Text(
                    '$selectedCount selected',
                    style: const TextStyle(
                      color: AppTheme.mutedGrey,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              const Text(
                'Tick materials and enter quantity received on each card.',
                style: TextStyle(
                  color: AppTheme.mutedGrey,
                  fontWeight: FontWeight.w600,
                  fontSize: 13,
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _searchController,
                onChanged: (_) => setState(() {}),
                decoration: _inputDecoration('Search materials').copyWith(
                  prefixIcon: const Icon(Icons.search),
                ),
              ),
              const SizedBox(height: 12),
              if (_materialsWithRemaining.isEmpty) ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: AppTheme.darkBackgroundPrimaryLight,
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: AppTheme.border),
                  ),
                  child: Text(
                    _materials.isEmpty
                        ? 'No materials found for this vendor/PO.'
                        : 'No remaining quantity for this vendor/batch. '
                            'Ordered/received totals below are scoped to this '
                            'task only (not sibling vendors).',
                    style: const TextStyle(
                      color: AppTheme.mutedGrey,
                      fontWeight: FontWeight.w600,
                      height: 1.35,
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                ..._materials.map(_buildSelectCard),
              ] else ...[
                ..._filteredMaterials.map(_buildSelectCard),
              ],
              if (_selectValidation != null) ...[
                const SizedBox(height: 8),
                Text(
                  _selectValidation!,
                  style: const TextStyle(
                    color: Color(0xFFB91C1C),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ],
            ],
          ),
        ),
        _BottomBar(
          child: SizedBox(
            width: double.infinity,
            height: 52,
            child: ElevatedButton(
              onPressed: (selectedCount == 0 ||
                      _checkingLocation ||
                      _busy)
                  ? null
                  : _continueFromSelect,
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.accentBlue,
                foregroundColor: Colors.white,
                disabledBackgroundColor: AppTheme.darkBackgroundPrimaryLight,
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                ),
              ),
              child: Text(
                selectedCount == 0
                    ? 'Select materials to continue'
                    : _checkingLocation
                        ? 'Still checking your location…'
                        : 'Continue ($selectedCount) →',
                style: const TextStyle(
                  fontWeight: FontWeight.w800,
                  fontSize: 16,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildSelectCard(MultiMaterialLine line) {
    final draft = _draftFor(line.materialKey);
    final selected = draft.selected;
    final remainingAfter =
        selected ? _remainingAfterThis(line, draft.quantityReceivedToday) : null;

    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          border: Border.all(
            color: selected ? AppTheme.accentBlue : AppTheme.border,
            width: selected ? 1.5 : 1,
          ),
          color: selected
              ? const Color(0xFF1E3A5F)
              : AppTheme.darkBackgroundSecondary,
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            InkWell(
              onTap: () => _toggleMaterial(line, !selected),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Checkbox(
                    value: selected,
                    onChanged: (v) => _toggleMaterial(line, v),
                  ),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          line.material,
                          style: TextStyle(
                            fontWeight: FontWeight.w800,
                            fontSize: 16,
                            color: AppTheme.darkTextPrimary,
                          ),
                        ),
                        const SizedBox(height: 4),
                        Text(
                          'Ordered: ${line.orderedQuantity} ${line.unit}'.trim(),
                          style: const TextStyle(
                            color: AppTheme.mutedGrey,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                        Text(
                          'Received: ${line.previouslyReceivedQuantity}  ·  Remaining: ${line.remainingQuantity}',
                          style: const TextStyle(
                            color: AppTheme.mutedGrey,
                            fontWeight: FontWeight.w600,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
            if (selected) ...[
              const SizedBox(height: 12),
              Text(
                'Quantity received today *',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: AppTheme.darkTextPrimary,
                ),
              ),
              const SizedBox(height: 8),
              _QuantityStepper(
                valueText: draft.quantityReceivedToday.isEmpty
                    ? '0'
                    : draft.quantityReceivedToday,
                unit: line.unit,
                onChanged: (next) {
                  setState(() {
                    draft.quantityReceivedToday = next;
                    _selectValidation = null;
                  });
                },
              ),
              if (remainingAfter != null) ...[
                const SizedBox(height: 8),
                Text(
                  'Remaining after this: $remainingAfter',
                  style: const TextStyle(
                    color: Color(0xFF34D399),
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                  ),
                ),
              ],
            ],
          ],
        ),
      ),
    );
  }

  // ─── STEP 2: selected materials summary + delivery + vehicle ─────────────

  Widget _buildEvidencePhase() {
    final materials = _selectedMaterials;
    return Column(
      children: [
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
            children: [
              if (_offlineMode) _buildOfflineNoticeBanner(),
              Text(
                'Evidence & delivery details',
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.darkTextPrimary,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Delivery proof needs at least 1 photo and 1 video, measurement, and vehicle details with photo and video. Capture photos and videos using the camera. Per-material photos are not required.',
                style: TextStyle(
                  color: AppTheme.mutedGrey,
                  fontWeight: FontWeight.w600,
                  height: 1.35,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Selected materials',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.darkTextPrimary,
                ),
              ),
              const SizedBox(height: 10),
              ...materials.map(_buildMaterialEvidenceCard),
              const SizedBox(height: 8),
              const Divider(height: 32),
              Text(
                'Delivery proof *',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.darkTextPrimary,
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Minimum 1 photo and 1 video captured with the camera.',
                style: TextStyle(
                  color: AppTheme.mutedGrey,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 12),
              _MediaRow(
                title: 'Delivery photo *',
                items: _commonPhotos,
                remoteItems: _remoteDeliveryMedia
                    .where((m) => !m.isVideo)
                    .toList(),
                addLabel: 'Add photo',
                onAdd: () => _appendMedia(
                  slot: _slotDelivery,
                  video: false,
                  vehicle: false,
                  local: _commonPhotos,
                  remoteCount: _remoteDeliveryMedia
                      .where((m) => !m.isVideo)
                      .length,
                ),
                allowRemove: !_proofLocked,
                onRemove: (i) => unawaited(
                  _removeLocalMedia(_commonPhotos, i, vehicle: false),
                ),
                onRemoveRemote: (remote) => unawaited(
                  _removeRemoteMedia(remote, vehicle: false),
                ),
              ),
              const SizedBox(height: 14),
              _MediaRow(
                title: 'Delivery video *',
                items: _commonVideos,
                remoteItems: _remoteDeliveryMedia
                    .where((m) => m.isVideo)
                    .toList(),
                addLabel: 'Add video',
                maxItems: 2,
                onAdd: () => _appendMedia(
                  slot: _slotDelivery,
                  video: true,
                  vehicle: false,
                  local: _commonVideos,
                  remoteCount: _remoteDeliveryMedia
                      .where((m) => m.isVideo)
                      .length,
                  maxItems: 2,
                ),
                allowRemove: !_proofLocked,
                onRemove: (i) => unawaited(
                  _removeLocalMedia(_commonVideos, i, vehicle: false),
                ),
                onRemoveRemote: (remote) => unawaited(
                  _removeRemoteMedia(remote, vehicle: false),
                ),
              ),
              const SizedBox(height: 20),
              const Text(
                'Measurement *',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _measurementController,
                decoration: _inputDecoration('e.g. Area levelled'),
              ),
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    child: TextField(
                      controller: _measurementUnitController,
                      keyboardType:
                          const TextInputType.numberWithOptions(decimal: true),
                      inputFormatters: [
                        FilteringTextInputFormatter.allow(RegExp(r'[0-9.,]')),
                      ],
                      decoration: _inputDecoration('e.g. 450'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  SizedBox(
                    width: 112,
                    child: DropdownButtonFormField<String>(
                      key: const ValueKey('measurement_unit_dropdown'),
                      value: _currentMeasurementUnit,
                      isExpanded: true,
                      items: _measurementUnitOptions
                          .map(
                            (u) => DropdownMenuItem(
                              value: u,
                              child: Text(
                                u,
                                overflow: TextOverflow.ellipsis,
                                style: const TextStyle(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: (v) {
                        if (v == null) return;
                        setState(() => _measurementUom = v);
                        _scheduleCommonAutosave();
                      },
                      decoration: _inputDecoration(null).copyWith(
                        contentPadding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 14,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              const Text(
                'Enter the quantity and pick the unit.',
                style: TextStyle(
                  color: AppTheme.mutedGrey,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 20),
              Text(
                'Vehicle details',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.darkTextPrimary,
                ),
              ),
              const SizedBox(height: 10),
              const Text(
                'Vehicle number *',
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _vehicleNumberController,
                textCapitalization: TextCapitalization.characters,
                maxLength: _vehicleNumberMaxLength,
                decoration: _inputDecoration('Vehicle number').copyWith(
                  counterText: '',
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Any format is allowed, including spaces and hyphens.',
                style: TextStyle(
                  color: AppTheme.mutedGrey,
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 10),
              DropdownButtonFormField<String>(
                value: _vehicleTypeOptions.contains(_vehicleType)
                    ? _vehicleType
                    : _vehicleTypeOptions.first,
                items: _vehicleTypeOptions
                    .map((t) => DropdownMenuItem(value: t, child: Text(t)))
                    .toList(),
                onChanged: (v) {
                  if (v == null) return;
                  setState(() => _vehicleType = v);
                  _scheduleCommonAutosave();
                },
                decoration: _inputDecoration('Vehicle type'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _driverNameController,
                decoration: _inputDecoration('Driver name'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _driverPhoneController,
                keyboardType: TextInputType.phone,
                decoration: _inputDecoration('Driver phone'),
              ),
              const SizedBox(height: 12),
              _MediaRow(
                title: 'Vehicle photo *',
                items: _vehiclePhotos,
                remoteItems: _remoteVehicleMedia
                    .where((m) => !m.isVideo)
                    .toList(),
                addLabel: 'Add photo',
                maxItems: 3,
                onAdd: () => _appendMedia(
                  slot: _slotVehicle,
                  video: false,
                  vehicle: true,
                  local: _vehiclePhotos,
                  remoteCount: _remoteVehicleMedia
                      .where((m) => !m.isVideo)
                      .length,
                  maxItems: 3,
                ),
                allowRemove: !_proofLocked,
                onRemove: (i) => unawaited(
                  _removeLocalMedia(_vehiclePhotos, i, vehicle: true),
                ),
                onRemoveRemote: (remote) => unawaited(
                  _removeRemoteMedia(remote, vehicle: true),
                ),
              ),
              const SizedBox(height: 14),
              _MediaRow(
                title: 'Vehicle video *',
                items: _vehicleVideos,
                remoteItems: _remoteVehicleMedia
                    .where((m) => m.isVideo)
                    .toList(),
                addLabel: 'Add video',
                maxItems: 2,
                onAdd: () => _appendMedia(
                  slot: _slotVehicle,
                  video: true,
                  vehicle: true,
                  local: _vehicleVideos,
                  remoteCount: _remoteVehicleMedia
                      .where((m) => m.isVideo)
                      .length,
                  maxItems: 2,
                ),
                allowRemove: !_proofLocked,
                onRemove: (i) => unawaited(
                  _removeLocalMedia(_vehicleVideos, i, vehicle: true),
                ),
                onRemoveRemote: (remote) => unawaited(
                  _removeRemoteMedia(remote, vehicle: true),
                ),
              ),
              const SizedBox(height: 20),
              Text(
                'Comments',
                style: TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w800,
                  color: AppTheme.darkTextPrimary,
                ),
              ),
              const SizedBox(height: 8),
              TextField(
                controller: _siteCommentController,
                maxLines: 3,
                decoration: _inputDecoration('Site / delivery comment'),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _vehicleCommentController,
                maxLines: 2,
                decoration: _inputDecoration('Vehicle comment (optional)'),
              ),
            ],
          ),
        ),
        _BottomBar(
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: _busy ? null : _goBack,
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                  child: const Text('Back'),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: ElevatedButton.icon(
                  onPressed: _busy ? null : _submitAll,
                  icon: const Icon(Icons.check_circle_outline),
                  label: const Text(
                    'Submit Proof',
                    style: TextStyle(fontWeight: FontWeight.w800),
                  ),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(0xFF059669),
                    foregroundColor: Colors.white,
                    minimumSize: const Size.fromHeight(52),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMaterialEvidenceCard(MultiMaterialLine line) {
    final draft = _draftFor(line.materialKey);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 12),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.darkBackgroundSecondary,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.border),
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  line.material,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 16,
                    color: AppTheme.darkTextPrimary,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  '${draft.quantityReceivedToday} / ${line.orderedQuantity} ${line.unit}'
                      .trim(),
                  style: const TextStyle(
                    color: AppTheme.mutedGrey,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildSuccessPhase() {
    final materials = _selectedMaterials;
    final remaining = _submitResult?.hasRemainingMaterials == true;
    return Padding(
      padding: const EdgeInsets.fromLTRB(24, 32, 24, 24),
      child: Column(
        children: [
          const Spacer(),
          Container(
            width: 88,
            height: 88,
            decoration: const BoxDecoration(
              color: Color(0xFF14532D),
              shape: BoxShape.circle,
            ),
            child: const Icon(
              Icons.check_rounded,
              size: 52,
              color: Color(0xFF34D399),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'Proof submitted successfully!',
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 22,
              fontWeight: FontWeight.w800,
              color: AppTheme.darkTextPrimary,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            'Site proof for PO #${widget.indentId} has been submitted.',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: AppTheme.mutedGrey,
              fontWeight: FontWeight.w600,
              height: 1.35,
            ),
          ),
          if (remaining) ...[
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(12),
              decoration: BoxDecoration(
                color: const Color(0xFF3A2F14),
                borderRadius: BorderRadius.circular(12),
                border: Border.all(color: const Color(0xFF854D0E)),
              ),
              child: const Text(
                'Some material quantities are still pending. You can submit another delivery for the remaining amounts.',
                style: TextStyle(
                  color: Color(0xFFFBBF24),
                  fontWeight: FontWeight.w700,
                  height: 1.35,
                ),
              ),
            ),
          ],
          const SizedBox(height: 20),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: AppTheme.darkBackgroundSecondary,
              borderRadius: BorderRadius.circular(14),
              border: Border.all(color: AppTheme.border),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${materials.length} material${materials.length == 1 ? '' : 's'} added',
                  style: const TextStyle(fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 8),
                ...materials.map((line) {
                  final draft = _draftFor(line.materialKey);
                  return Text(
                    '${line.material} · ${draft.quantityReceivedToday} ${line.unit}',
                    style: const TextStyle(
                      fontWeight: FontWeight.w600,
                      color: AppTheme.mutedGrey,
                    ),
                  );
                }),
              ],
            ),
          ),
          const Spacer(),
          if (remaining) ...[
            SizedBox(
              width: double.infinity,
              height: 52,
              child: ElevatedButton(
                onPressed: _busy ? null : _startAnotherRemainingDelivery,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.accentBlue,
                  foregroundColor: Colors.white,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                child: const Text(
                  'Add remaining materials',
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          SizedBox(
            width: double.infinity,
            height: 52,
            child: remaining
                ? OutlinedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: OutlinedButton.styleFrom(
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: const Text(
                      'Back to Home',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                    ),
                  )
                : ElevatedButton(
                    onPressed: () => Navigator.of(context).pop(),
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppTheme.accentBlue,
                      foregroundColor: Colors.white,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14),
                      ),
                    ),
                    child: const Text(
                      'Back to Home',
                      style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _startAnotherRemainingDelivery() async {
    setState(() {
      _busy = true;
      _submitResult = null;
      _selectedOrder = [];
      _drafts.clear();
      _commonPhotos.clear();
      _commonVideos.clear();
      _vehiclePhotos.clear();
      _vehicleVideos.clear();
      _remoteDeliveryMedia.clear();
      _remoteVehicleMedia.clear();
      _measurementController.clear();
      _measurementUnitController.clear();
      _measurementUom = '';
      _vehicleNumberController.clear();
      _driverNameController.clear();
      _driverPhoneController.clear();
      _vehicleCommentController.clear();
      _siteCommentController.clear();
    });
    try {
      final session = await _service.fetchSession(
        indentId: widget.indentId,
        itemRunId: _itemRunId.isEmpty ? null : _itemRunId,
        vendorId: _vendorId,
      );
      if (!mounted) return;
      _applySession(session);
      final stillOutstanding = session.materials.any((m) {
        final remaining = m.remainingAsNumber;
        return remaining == null || remaining > 0.0001;
      });
      if (!stillOutstanding) {
        setState(() => _busy = false);
        _snack('All materials are fully received.');
        return;
      }
      setState(() {
        _busy = false;
        _phase = _WizardPhase.select;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() => _busy = false);
      _snack(userFacingError(e), error: true);
    }
  }

  InputDecoration _inputDecoration(String? hint) {
    return InputDecoration(
      hintText: hint,
      filled: true,
      fillColor: AppTheme.darkBackgroundPrimaryLight,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: AppTheme.border),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: AppTheme.border),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: const BorderSide(color: AppTheme.accentBlue, width: 1.4),
      ),
    );
  }
}

// ─── shared widgets ──────────────────────────────────────────────────────────

class _ErrorPane extends StatelessWidget {
  final String message;
  final VoidCallback onRetry;

  const _ErrorPane({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              message,
              textAlign: TextAlign.center,
              style: const TextStyle(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 16),
            ElevatedButton(onPressed: onRetry, child: const Text('Retry')),
          ],
        ),
      ),
    );
  }
}

class _BottomBar extends StatelessWidget {
  final Widget child;

  const _BottomBar({required this.child});

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Container(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        decoration: BoxDecoration(
          color: AppTheme.darkBackgroundSecondary,
          border: Border(top: BorderSide(color: AppTheme.border)),
        ),
        child: child,
      ),
    );
  }
}

class _GpsBanner extends StatelessWidget {
  final bool isChecking;
  final bool onSite;
  final bool siteConfigured;
  final String? error;
  final double? distanceMeters;
  final int radiusMeters;
  final bool showOpenSettings;
  final Future<void> Function()? onRecheck;
  final Future<void> Function()? onOpenSettings;

  const _GpsBanner({
    required this.isChecking,
    required this.onSite,
    required this.siteConfigured,
    required this.error,
    required this.distanceMeters,
    required this.radiusMeters,
    required this.showOpenSettings,
    required this.onRecheck,
    required this.onOpenSettings,
  });

  @override
  Widget build(BuildContext context) {
    final hasError = siteConfigured && !onSite;
    final bg = isChecking
        ? const Color(0xFF1E3A5F)
        : hasError
            ? const Color(0xFF3F1D1D)
            : const Color(0xFF14532D);
    final border = isChecking
        ? const Color(0xFF3B82F6)
        : hasError
            ? const Color(0xFF7F1D1D)
            : const Color(0xFF166534);
    final ink = isChecking
        ? const Color(0xFF93C5FD)
        : hasError
            ? const Color(0xFFFCA5A5)
            : const Color(0xFF6EE7B7);

    String message;
    if (isChecking) {
      message = 'Checking your distance from the project site…';
    } else if (!siteConfigured) {
      message = 'Site location not provided — continuing without geofence.';
    } else if (!onSite) {
      message = error?.trim().isNotEmpty == true
          ? error!.trim()
          : 'Go to the project site to continue.';
    } else {
      message = 'You are on site';
    }

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (isChecking)
                const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              else
                Icon(
                  onSite ? Icons.location_on : Icons.lock_outline,
                  color: ink,
                  size: 20,
                ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  message,
                  style: TextStyle(
                    color: ink,
                    fontWeight: FontWeight.w700,
                    fontSize: 13,
                    height: 1.35,
                  ),
                ),
              ),
            ],
          ),
          if (!isChecking && onSite && distanceMeters != null) ...[
            const SizedBox(height: 6),
            Text(
              'About ${distanceMeters!.round()} m from site · ${radiusMeters}m radius',
              style: TextStyle(
                color: ink.withValues(alpha: 0.8),
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
          const SizedBox(height: 10),
          OutlinedButton.icon(
            onPressed: onRecheck,
            icon: const Icon(Icons.my_location, size: 16),
            label: const Text('Recheck location'),
            style: OutlinedButton.styleFrom(
              foregroundColor: ink,
              side: BorderSide(color: border),
              visualDensity: VisualDensity.compact,
            ),
          ),
          if (showOpenSettings && onOpenSettings != null)
            TextButton(
              onPressed: onOpenSettings,
              child: const Text('Open settings'),
            ),
        ],
      ),
    );
  }
}

class _QuantityStepper extends StatefulWidget {
  final String valueText;
  final String unit;
  final ValueChanged<String> onChanged;

  const _QuantityStepper({
    required this.valueText,
    required this.unit,
    required this.onChanged,
  });

  @override
  State<_QuantityStepper> createState() => _QuantityStepperState();
}

class _QuantityStepperState extends State<_QuantityStepper> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.valueText);
  }

  @override
  void didUpdateWidget(covariant _QuantityStepper oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.valueText != widget.valueText &&
        _controller.text != widget.valueText) {
      _controller.text = widget.valueText;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  double get _value =>
      double.tryParse(_controller.text.replaceAll(',', '')) ?? 0;

  void _bump(double delta) {
    final next = (_value + delta).clamp(0, 999999);
    final text = next == next.roundToDouble()
        ? next.round().toString()
        : next.toStringAsFixed(2);
    _controller.text = text;
    widget.onChanged(text);
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        _RoundIconButton(icon: Icons.remove, onPressed: () => _bump(-1)),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: TextField(
              controller: _controller,
              keyboardType:
                  const TextInputType.numberWithOptions(decimal: true),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 22,
                fontWeight: FontWeight.w800,
              ),
              onChanged: widget.onChanged,
              decoration: InputDecoration(
                suffixText: widget.unit,
                filled: true,
                fillColor: AppTheme.darkBackgroundPrimaryLight,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
        ),
        _RoundIconButton(icon: Icons.add, onPressed: () => _bump(1)),
      ],
    );
  }
}

class _RoundIconButton extends StatelessWidget {
  final IconData icon;
  final VoidCallback onPressed;

  const _RoundIconButton({required this.icon, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 48,
      height: 48,
      child: OutlinedButton(
        onPressed: onPressed,
        style: OutlinedButton.styleFrom(
          padding: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        child: Icon(icon),
      ),
    );
  }
}

class _MediaRow extends StatelessWidget {
  final String title;
  final List<_LocalMedia> items;
  final List<MultiMaterialRemoteMedia> remoteItems;
  final String addLabel;
  final Future<void> Function() onAdd;
  final ValueChanged<int> onRemove;
  final ValueChanged<MultiMaterialRemoteMedia>? onRemoveRemote;
  final bool allowRemove;
  final int? maxItems;

  const _MediaRow({
    required this.title,
    required this.items,
    required this.addLabel,
    required this.onAdd,
    required this.onRemove,
    this.onRemoveRemote,
    this.allowRemove = true,
    this.remoteItems = const [],
    this.maxItems,
  });

  @override
  Widget build(BuildContext context) {
    final totalCount = items.length + remoteItems.length;
    final canAdd = maxItems == null || totalCount < maxItems!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          title,
          style: TextStyle(
            fontWeight: FontWeight.w700,
            color: AppTheme.darkTextPrimary,
            fontSize: 13,
          ),
        ),
        const SizedBox(height: 8),
        SizedBox(
          height: 80,
          child: ListView(
            scrollDirection: Axis.horizontal,
            children: [
              ...remoteItems.map((remote) {
                final remoteThumb = remote.isVideo
                    ? Container(
                        width: 80,
                        height: 80,
                        color: AppTheme.darkBackgroundPrimaryLight,
                        child: const Column(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              Icons.play_circle_fill,
                              color: Colors.white,
                              size: 28,
                            ),
                            SizedBox(height: 4),
                            Text(
                              'Saved',
                              style: TextStyle(
                                color: Colors.white70,
                                fontSize: 10,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                          ],
                        ),
                      )
                    : Stack(
                        children: [
                          Image.network(
                            remote.url,
                            width: 80,
                            height: 80,
                            fit: BoxFit.cover,
                            errorBuilder: (_, __, ___) => Container(
                              width: 80,
                              height: 80,
                              color: AppTheme.darkBackgroundPrimaryLight,
                              child: const Icon(
                                Icons.image,
                                color: AppTheme.mutedGrey,
                              ),
                            ),
                          ),
                          Positioned(
                            bottom: 4,
                            left: 4,
                            child: Container(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 4,
                                vertical: 2,
                              ),
                              decoration: BoxDecoration(
                                color: Colors.black54,
                                borderRadius: BorderRadius.circular(4),
                              ),
                              child: const Text(
                                'Saved',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 9,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ),
                          ),
                        ],
                      );
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: remoteThumb,
                      ),
                      if (allowRemove && onRemoveRemote != null)
                        Positioned(
                          top: 4,
                          right: 4,
                          child: InkWell(
                            onTap: () => onRemoveRemote!(remote),
                            child: Container(
                              decoration: const BoxDecoration(
                                color: Colors.black54,
                                shape: BoxShape.circle,
                              ),
                              padding: const EdgeInsets.all(2),
                              child: const Icon(
                                Icons.close,
                                size: 14,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              }),
              ...List.generate(items.length, (index) {
                final item = items[index];
                return Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: Stack(
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(12),
                        child: item.isVideo
                            ? Container(
                                width: 80,
                                height: 80,
                                color: AppTheme.darkBackgroundPrimaryLight,
                                child: const Icon(
                                  Icons.play_circle_fill,
                                  color: Colors.white,
                                  size: 32,
                                ),
                              )
                            : Image.file(
                                item.file,
                                width: 80,
                                height: 80,
                                fit: BoxFit.cover,
                              ),
                      ),
                      if (allowRemove)
                        Positioned(
                          top: 4,
                          right: 4,
                          child: InkWell(
                            onTap: () => onRemove(index),
                            child: Container(
                              decoration: const BoxDecoration(
                                color: Colors.black54,
                                shape: BoxShape.circle,
                              ),
                              padding: const EdgeInsets.all(2),
                              child: const Icon(
                                Icons.close,
                                size: 14,
                                color: Colors.white,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                );
              }),
              if (canAdd)
                InkWell(
                  onTap: onAdd,
                  borderRadius: BorderRadius.circular(12),
                  child: Container(
                    width: 80,
                    height: 80,
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppTheme.accentBlue),
                      color: const Color(0xFF1E3A5F),
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        const Icon(Icons.add, color: AppTheme.accentBlue),
                        const SizedBox(height: 2),
                        Text(
                          addLabel,
                          textAlign: TextAlign.center,
                          style: const TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: AppTheme.accentBlue,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

