import 'package:flutter/material.dart';

import '../app_theme.dart';
import 'modern_task_card.dart';

/// Accent used by the My tasks / Team tasks hierarchy UI.
const Color kTaskPurple = Color(0xFF734CE8);

/// Segmented "My tasks (n)" / "Team tasks (n)" toggle.
class TaskScopeToggle extends StatelessWidget {
  final String myLabel;
  final String teamLabel;
  final bool teamSelected;
  final ValueChanged<bool> onChanged;

  const TaskScopeToggle({
    super.key,
    required this.myLabel,
    required this.teamLabel,
    required this.teamSelected,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    Widget segment({
      required String label,
      required IconData icon,
      required bool selected,
      required VoidCallback onTap,
    }) {
      return Expanded(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: onTap,
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            height: 38,
            decoration: BoxDecoration(
              color: selected ? kTaskPurple : Colors.transparent,
              borderRadius: BorderRadius.circular(999),
            ),
            alignment: Alignment.center,
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(
                  icon,
                  size: 16,
                  color: selected ? Colors.white : kTaskMuted,
                ),
                const SizedBox(width: 6),
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: selected ? Colors.white : kTaskMuted,
                      fontSize: 12.5,
                      fontWeight: selected ? FontWeight.w800 : FontWeight.w600,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: kTaskCardSurface,
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: kTaskBorder),
      ),
      child: Row(
        children: [
          segment(
            label: myLabel,
            icon: Icons.person_outline_rounded,
            selected: !teamSelected,
            onTap: () => onChanged(false),
          ),
          segment(
            label: teamLabel,
            icon: Icons.groups_2_outlined,
            selected: teamSelected,
            onTap: () => onChanged(true),
          ),
        ],
      ),
    );
  }
}

/// Rounded dropdown-style chip ("Team v", "Project v", "Filters").
class TaskDropdownChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool active;
  final bool showChevron;
  final VoidCallback? onTap;

  const TaskDropdownChip({
    super.key,
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.showChevron = true,
  });

  @override
  Widget build(BuildContext context) {
    final color = active ? kTaskPurple : AppTheme.darkTextPrimary;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(999),
        child: Container(
          height: 40,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            border: Border.all(
              color: active ? kTaskPurple : kTaskBorder,
              width: active ? 1.4 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 17, color: color),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: color,
                    fontSize: 12.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              if (showChevron) ...[
                const SizedBox(width: 4),
                Icon(Icons.keyboard_arrow_down_rounded, size: 18, color: color),
              ],
            ],
          ),
        ),
      ),
    );
  }
}

/// One row in [showTaskPickerSheet]. A null [id] means "All".
class TaskPickOption {
  final String? id;
  final String label;
  final String? caption;

  const TaskPickOption({this.id, required this.label, this.caption});
}

/// Bottom sheet list picker. Returns the chosen option, or null when dismissed.
Future<TaskPickOption?> showTaskPickerSheet(
  BuildContext context, {
  required String title,
  required List<TaskPickOption> options,
  required String? selectedId,
}) {
  return showModalBottomSheet<TaskPickOption>(
    context: context,
    backgroundColor: Colors.transparent,
    isScrollControlled: true,
    builder: (sheetContext) {
      final maxHeight = MediaQuery.of(sheetContext).size.height * 0.7;
      return Container(
        constraints: BoxConstraints(maxHeight: maxHeight),
        decoration: BoxDecoration(
          color: AppTheme.darkBackgroundSecondary,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(20)),
        ),
        child: SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(18, 14, 8, 8),
                child: Row(
                  children: [
                    Container(
                      width: 4,
                      height: 20,
                      decoration: BoxDecoration(
                        color: kTaskPurple,
                        borderRadius: BorderRadius.circular(2),
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Text(
                        title,
                        style: TextStyle(
                          color: AppTheme.darkTextPrimary,
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.close_rounded,
                        color: AppTheme.darkTextSecondary,
                      ),
                      onPressed: () => Navigator.pop(sheetContext),
                    ),
                  ],
                ),
              ),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  padding: const EdgeInsets.fromLTRB(18, 0, 18, 20),
                  itemCount: options.length,
                  itemBuilder: (context, index) {
                    final option = options[index];
                    final selected = option.id == selectedId;
                    return Container(
                      margin: const EdgeInsets.only(bottom: 8),
                      decoration: BoxDecoration(
                        color: selected
                            ? kTaskPurple.withValues(alpha: 0.12)
                            : AppTheme.darkBackgroundPrimary,
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: selected ? kTaskPurple : kTaskBorder,
                          width: selected ? 1.5 : 1,
                        ),
                      ),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => Navigator.pop(sheetContext, option),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 12,
                            ),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        option.label,
                                        style: TextStyle(
                                          color: AppTheme.darkTextPrimary,
                                          fontSize: 13.5,
                                          fontWeight: FontWeight.w700,
                                        ),
                                      ),
                                      if ((option.caption ?? '').isNotEmpty)
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(top: 2),
                                          child: Text(
                                            option.caption!,
                                            style: const TextStyle(
                                              color: kTaskMuted,
                                              fontSize: 11.5,
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                if (selected)
                                  const Icon(
                                    Icons.check_circle_rounded,
                                    color: kTaskPurple,
                                    size: 20,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}

/// Centered message used for team-tasks loading / error / empty states.
class TaskInlineMessage extends StatelessWidget {
  final IconData icon;
  final String title;
  final String message;
  final bool loading;
  final VoidCallback? onRetry;

  const TaskInlineMessage({
    super.key,
    required this.icon,
    required this.title,
    required this.message,
    this.loading = false,
    this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    return ListView(
      physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.fromLTRB(24, 48, 24, 28),
      children: [
        Center(
          child: loading
              ? const SizedBox(
                  width: 28,
                  height: 28,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.5,
                    color: kTaskPurple,
                  ),
                )
              : Icon(icon, size: 40, color: kTaskMuted),
        ),
        const SizedBox(height: 14),
        Text(
          title,
          textAlign: TextAlign.center,
          style: TextStyle(
            color: AppTheme.darkTextPrimary,
            fontSize: 15,
            fontWeight: FontWeight.w800,
          ),
        ),
        const SizedBox(height: 6),
        Text(
          message,
          textAlign: TextAlign.center,
          style: const TextStyle(
            color: kTaskMuted,
            fontSize: 12.5,
            fontWeight: FontWeight.w600,
            height: 1.35,
          ),
        ),
        if (onRetry != null) ...[
          const SizedBox(height: 16),
          Center(
            child: OutlinedButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded, size: 18),
              label: const Text('Retry'),
              style: OutlinedButton.styleFrom(
                foregroundColor: kTaskPurple,
                side: const BorderSide(color: kTaskPurple),
              ),
            ),
          ),
        ],
      ],
    );
  }
}

/// Stage shown under an indent approval card title, e.g. "Unapproved".
/// Read from `indent_stage` or the "Indent Stage: x" line in the task note.
String? indentApproveStageLabel(Map task) {
  var raw = task['indent_stage']?.toString().trim() ?? '';
  if (raw.isEmpty) {
    final match = RegExp(
      r'Indent Stage:\s*([A-Za-z0-9_]+)',
      caseSensitive: false,
    ).firstMatch(task['note']?.toString() ?? '');
    raw = match?.group(1)?.trim() ?? '';
  }
  if (raw.isEmpty || raw.toLowerCase() == 'null') return null;
  final spaced = raw.replaceAll('_', ' ').trim();
  if (spaced.isEmpty) return null;
  return spaced[0].toUpperCase() + spaced.substring(1).toLowerCase();
}

/// "Indent ID: 64936" card title for indent approval tasks.
String indentApproveCardTitle(
  Map task,
  String indentId, {
  required String fallback,
}) {
  final id = indentId.trim();
  if (id.isEmpty) return fallback;
  return 'Indent ID: $id';
}
