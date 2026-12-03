import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app_theme.dart';

/// Choice made in the partial-delivery bottom sheet.
enum SiteProofPartialAction {
  keepOpen,
  closeTask,
}

/// One material line's ordered / received / remaining quantities for display.
class SiteProofQuantityBreakdown {
  final String materialName;
  final String orderedLabel;
  final String receivedLabel;
  final String remainingLabel;

  const SiteProofQuantityBreakdown({
    required this.materialName,
    required this.orderedLabel,
    required this.receivedLabel,
    required this.remainingLabel,
  });
}

/// Lightweight local cache for partial-delivery remaining labels so My Tasks
/// can immediately render the remaining-quantity card even when the task list
/// payload does not yet include remaining_quantity fields.
class SiteProofPartialDeliveryStore {
  static const String _prefsKey = 'site_proof_partial_remaining_v1';

  static String _key({String? taskId, String? itemRunId, String? indentId}) {
    final t = (taskId ?? '').trim();
    if (t.isNotEmpty) return 'task:$t';
    final r = (itemRunId ?? '').trim();
    if (r.isNotEmpty) return 'run:$r';
    final i = (indentId ?? '').trim();
    if (i.isNotEmpty) return 'indent:$i';
    return '';
  }

  static Future<Map<String, String>> _readAll() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_prefsKey);
      if (raw == null || raw.isEmpty) return {};
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        return decoded.map((k, v) => MapEntry(k.toString(), v.toString()));
      }
    } catch (_) {}
    return {};
  }

  static Future<void> _writeAll(Map<String, String> map) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_prefsKey, jsonEncode(map));
    } catch (_) {}
  }

  static Future<void> saveRemaining({
    String? taskId,
    String? itemRunId,
    String? indentId,
    required String remainingLabel,
  }) async {
    final trimmed = remainingLabel.trim();
    if (trimmed.isEmpty) return;
    final map = await _readAll();
    final t = (taskId ?? '').trim();
    final r = (itemRunId ?? '').trim();
    final i = (indentId ?? '').trim();
    if (t.isNotEmpty) map['task:$t'] = trimmed;
    if (r.isNotEmpty) map['run:$r'] = trimmed;
    if (i.isNotEmpty) map['indent:$i'] = trimmed;
    await _writeAll(map);
  }

  static Future<void> clear({
    String? taskId,
    String? itemRunId,
    String? indentId,
  }) async {
    final map = await _readAll();
    final t = (taskId ?? '').trim();
    final r = (itemRunId ?? '').trim();
    final i = (indentId ?? '').trim();
    var changed = false;
    if (t.isNotEmpty && map.remove('task:$t') != null) changed = true;
    if (r.isNotEmpty && map.remove('run:$r') != null) changed = true;
    if (i.isNotEmpty && map.remove('indent:$i') != null) changed = true;
    if (changed) {
      await _writeAll(map);
    }
  }

  static Future<String?> loadRemaining({
    String? taskId,
    String? itemRunId,
    String? indentId,
  }) async {
    final map = await _readAll();
    final t = (taskId ?? '').trim();
    if (t.isNotEmpty && (map['task:$t'] ?? '').isNotEmpty) {
      return map['task:$t'];
    }
    final r = (itemRunId ?? '').trim();
    if (r.isNotEmpty && (map['run:$r'] ?? '').isNotEmpty) {
      return map['run:$r'];
    }
    final i = (indentId ?? '').trim();
    if (i.isNotEmpty && (map['indent:$i'] ?? '').isNotEmpty) {
      return map['indent:$i'];
    }
    final fallbackKey = _key(
      taskId: taskId,
      itemRunId: itemRunId,
      indentId: indentId,
    );
    return map[fallbackKey];
  }

  /// Extracts remaining quantity label from a backend task map if present.
  static String? extractFromTask(Map task) {
    String pick(dynamic v) {
      final s = v?.toString().trim() ?? '';
      if (s.isEmpty) return '';
      final l = s.toLowerCase();
      if (l == 'null' || l == 'none' || l == '0' || l == '0.0') return '';
      return s;
    }

    Map<String, dynamic> meta = const {};
    if (task['spawn_meta'] is Map) {
      meta = Map<String, dynamic>.from(task['spawn_meta'] as Map);
    } else if (task['workflow_item_result'] is Map &&
        (task['workflow_item_result'] as Map)['spawn_meta'] is Map) {
      meta = Map<String, dynamic>.from(
        (task['workflow_item_result'] as Map)['spawn_meta'] as Map,
      );
    }

    final directLabel = pick(task['remaining_quantity_label']).isNotEmpty
        ? pick(task['remaining_quantity_label'])
        : pick(meta['remaining_quantity_label']);
    if (directLabel.isNotEmpty) return directLabel;

    final rawQty = pick(task['remaining_quantity']).isNotEmpty
        ? pick(task['remaining_quantity'])
        : (pick(task['remaining_qty']).isNotEmpty
            ? pick(task['remaining_qty'])
            : (pick(meta['remaining_quantity']).isNotEmpty
                ? pick(meta['remaining_quantity'])
                : pick(meta['remaining_qty'])));
    if (rawQty.isEmpty) return null;
    final parsed = double.tryParse(rawQty);
    if (parsed != null && parsed <= 0) return null;

    final unit = pick(task['unit']).isNotEmpty
        ? pick(task['unit'])
        : pick(meta['unit']);
    return unit.isEmpty ? rawQty : '$rawQty $unit';
  }
}

/// Shows the partial-quantity "Site Proof Submitted" bottom sheet.
/// If the user chooses "No, close this delivery task", prompts the
/// "Close Delivery Task?" confirmation dialog before returning [SiteProofPartialAction.closeTask].
Future<SiteProofPartialAction> showSiteProofPartialDeliverySheet(
  BuildContext context, {
  required List<SiteProofQuantityBreakdown> breakdowns,
  required String remainingSummary,
}) async {
  const accent = AppTheme.accentBlue;
  const primary = AppTheme.navy;

  final result = await showModalBottomSheet<SiteProofPartialAction>(
    context: context,
    isScrollControlled: true,
    isDismissible: false,
    enableDrag: false,
    backgroundColor: Colors.transparent,
    builder: (sheetContext) {
      final isDark = Theme.of(sheetContext).brightness == Brightness.dark;
      final bg = AppTheme.backgroundSecondary;
      final cardBg = isDark
          ? AppTheme.darkBackgroundPrimaryLight
          : AppTheme.lightBackgroundSecondary;
      final tintBg = accent.withValues(alpha: isDark ? 0.14 : 0.08);
      final textPrimary = AppTheme.textPrimary;
      final textSecondary = AppTheme.textSecondary;
      final borderColor = AppTheme.border;

      final rows = <Widget>[];
      for (final item in breakdowns) {
        if (rows.isNotEmpty) {
          rows.add(Divider(height: 22, color: borderColor));
        }
        if (breakdowns.length > 1 && item.materialName.isNotEmpty) {
          rows.add(
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  item.materialName,
                  style: TextStyle(
                    fontWeight: FontWeight.w800,
                    fontSize: 13.5,
                    color: textPrimary,
                  ),
                ),
              ),
            ),
          );
        }
        rows.add(_quantityRow(
          icon: Icons.layers_outlined,
          label: 'Ordered quantity',
          value: item.orderedLabel,
          textPrimary: textPrimary,
          textSecondary: textSecondary,
        ));
        rows.add(const SizedBox(height: 12));
        rows.add(_quantityRow(
          icon: Icons.local_shipping_outlined,
          label: 'Received quantity',
          value: item.receivedLabel,
          textPrimary: textPrimary,
          textSecondary: textSecondary,
        ));
        rows.add(const SizedBox(height: 12));
        rows.add(_quantityRow(
          icon: Icons.inventory_2_outlined,
          label: 'Remaining quantity',
          value: item.remainingLabel,
          textPrimary: textPrimary,
          textSecondary: textSecondary,
          valueColor: accent,
        ));
      }

      return Container(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.of(sheetContext).size.height * 0.92,
        ),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(28)),
        ),
        padding: const EdgeInsets.fromLTRB(22, 12, 22, 24),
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
                    color: AppTheme.mutedGrey.withValues(alpha: 0.45),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
                const SizedBox(height: 20),
                // Partial delivery package icon badge in project theme colors
                SizedBox(
                  width: 96,
                  height: 96,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Container(
                        width: 84,
                        height: 84,
                        decoration: BoxDecoration(
                          color: accent.withValues(alpha: isDark ? 0.2 : 0.13),
                          shape: BoxShape.circle,
                        ),
                      ),
                      const Icon(
                        Icons.inventory_2_outlined,
                        size: 40,
                        color: accent,
                      ),
                      Positioned(
                        right: 12,
                        bottom: 12,
                        child: Container(
                          width: 26,
                          height: 26,
                          decoration: BoxDecoration(
                            color: primary,
                            shape: BoxShape.circle,
                            border: Border.all(color: bg, width: 2),
                          ),
                          child: const Icon(
                            Icons.check_rounded,
                            size: 16,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  'Site Proof Submitted',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontSize: 22,
                    fontWeight: FontWeight.w800,
                    color: textPrimary,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Delivery has been recorded with partial quantity.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: textSecondary,
                    fontWeight: FontWeight.w600,
                    fontSize: 14,
                    height: 1.35,
                  ),
                ),
                const SizedBox(height: 18),
                // Quantity summary card
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: cardBg,
                    borderRadius: BorderRadius.circular(16),
                    border: Border.all(color: borderColor),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: rows,
                  ),
                ),
                const SizedBox(height: 14),
                // Prompt container
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: tintBg,
                    borderRadius: BorderRadius.circular(14),
                  ),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Will the remaining quantity be delivered later?',
                        style: TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 14,
                          color: textPrimary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'Choose how you want to proceed with this task.',
                        style: TextStyle(
                          fontWeight: FontWeight.w500,
                          fontSize: 12.5,
                          color: textSecondary,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 14),
                // Primary option: Yes, delivery is expected later
                Material(
                  color: primary,
                  borderRadius: BorderRadius.circular(16),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () => Navigator.of(sheetContext)
                        .pop(SiteProofPartialAction.keepOpen),
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      child: Row(
                        children: [
                          const Icon(
                            Icons.local_shipping_outlined,
                            color: Colors.white,
                            size: 24,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                const Text(
                                  'Yes, delivery is expected later',
                                  style: TextStyle(
                                    color: Colors.white,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 14.5,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'Keep this task open for the remaining $remainingSummary',
                                  style: TextStyle(
                                    color: Colors.white.withValues(alpha: 0.85),
                                    fontWeight: FontWeight.w500,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          const Icon(
                            Icons.chevron_right_rounded,
                            color: Colors.white,
                            size: 22,
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                const SizedBox(height: 10),
                // Secondary option: No, close this delivery task
                Material(
                  color: cardBg,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(16),
                    side: BorderSide(color: borderColor),
                  ),
                  child: InkWell(
                    borderRadius: BorderRadius.circular(16),
                    onTap: () async {
                      final confirmed = await showCloseDeliveryTaskDialog(
                        sheetContext,
                        remainingSummary: remainingSummary,
                      );
                      if (confirmed && sheetContext.mounted) {
                        Navigator.of(sheetContext)
                            .pop(SiteProofPartialAction.closeTask);
                      }
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 16,
                        vertical: 14,
                      ),
                      child: Row(
                        children: [
                          Icon(
                            Icons.check_circle_outline_rounded,
                            color: textPrimary,
                            size: 24,
                          ),
                          const SizedBox(width: 14),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'No, close this delivery task',
                                  style: TextStyle(
                                    color: textPrimary,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 14.5,
                                  ),
                                ),
                                const SizedBox(height: 3),
                                Text(
                                  'Close the task now. Remaining $remainingSummary will be marked as not received',
                                  style: TextStyle(
                                    color: textSecondary,
                                    fontWeight: FontWeight.w500,
                                    fontSize: 12.5,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(width: 8),
                          Icon(
                            Icons.chevron_right_rounded,
                            color: textSecondary,
                            size: 22,
                          ),
                        ],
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

  return result ?? SiteProofPartialAction.keepOpen;
}

Widget _quantityRow({
  required IconData icon,
  required String label,
  required String value,
  required Color textPrimary,
  required Color textSecondary,
  Color? valueColor,
}) {
  return Row(
    children: [
      Icon(icon, color: textSecondary, size: 20),
      const SizedBox(width: 12),
      Expanded(
        child: Text(
          label,
          style: TextStyle(
            fontWeight: FontWeight.w600,
            fontSize: 14,
            color: textPrimary,
          ),
        ),
      ),
      Text(
        value,
        style: TextStyle(
          fontWeight: FontWeight.w800,
          fontSize: 14.5,
          color: valueColor ?? textPrimary,
        ),
      ),
    ],
  );
}

/// Shows the "Close Delivery Task?" confirmation dialog in project theme colors.
/// Returns `true` if the user taps "Yes, Close Task", otherwise `false`.
Future<bool> showCloseDeliveryTaskDialog(
  BuildContext context, {
  required String remainingSummary,
}) async {
  const accent = AppTheme.accentBlue;
  const primary = AppTheme.navy;

  final confirmed = await showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (dialogContext) {
      final isDark = Theme.of(dialogContext).brightness == Brightness.dark;
      final bg = AppTheme.backgroundSecondary;
      final textPrimary = AppTheme.textPrimary;
      final textSecondary = AppTheme.textSecondary;
      final borderColor = AppTheme.border;
      final tintBg = accent.withValues(alpha: isDark ? 0.16 : 0.09);

      return Dialog(
        backgroundColor: bg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(24),
        ),
        insetPadding: const EdgeInsets.symmetric(horizontal: 24),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 20),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Align(
                alignment: Alignment.topRight,
                child: InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => Navigator.of(dialogContext).pop(false),
                  child: Padding(
                    padding: const EdgeInsets.all(4),
                    child: Icon(
                      Icons.close_rounded,
                      color: textSecondary,
                      size: 22,
                    ),
                  ),
                ),
              ),
              Container(
                width: 64,
                height: 64,
                decoration: BoxDecoration(
                  color: const Color(0xFFDC2626)
                      .withValues(alpha: isDark ? 0.2 : 0.12),
                  shape: BoxShape.circle,
                ),
                child: const Icon(
                  Icons.error_outline_rounded,
                  color: Color(0xFFDC2626),
                  size: 34,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'Close Delivery Task?',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                  color: textPrimary,
                ),
              ),
              const SizedBox(height: 10),
              RichText(
                textAlign: TextAlign.center,
                text: TextSpan(
                  style: TextStyle(
                    fontSize: 13.5,
                    height: 1.45,
                    color: textSecondary,
                    fontWeight: FontWeight.w500,
                  ),
                  children: [
                    const TextSpan(
                      text:
                          'Are you sure you want to close this delivery task? '
                          'This task will be marked as completed, and the remaining ',
                    ),
                    TextSpan(
                      text: remainingSummary,
                      style: const TextStyle(
                        color: accent,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                    const TextSpan(
                      text: ' will be recorded as not to be delivered.',
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 12,
                ),
                decoration: BoxDecoration(
                  color: tintBg,
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Row(
                  children: [
                    const Icon(
                      Icons.inventory_2_outlined,
                      color: accent,
                      size: 20,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Remaining quantity',
                        style: TextStyle(
                          fontWeight: FontWeight.w600,
                          fontSize: 13.5,
                          color: textPrimary,
                        ),
                      ),
                    ),
                    Text(
                      remainingSummary,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                        color: accent,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 18),
              Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: () => Navigator.of(dialogContext).pop(false),
                      style: OutlinedButton.styleFrom(
                        foregroundColor: textPrimary,
                        side: BorderSide(color: borderColor),
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: const Text(
                        'Keep Task Open',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: ElevatedButton(
                      onPressed: () => Navigator.of(dialogContext).pop(true),
                      style: ElevatedButton.styleFrom(
                        backgroundColor: primary,
                        foregroundColor: Colors.white,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(vertical: 13),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      child: const Text(
                        'Yes, Close Task',
                        style: TextStyle(fontWeight: FontWeight.w800),
                      ),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      );
    },
  );

  return confirmed == true;
}
