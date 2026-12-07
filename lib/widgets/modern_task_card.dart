import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app_theme.dart';

const Color kTaskNavy = AppTheme.navy;
const Color kTaskMuted = Color(0xFFA8B3C7);
Color get kTaskBorder => AppTheme.border;
const Color kTaskSoftShadow = Color(0x14000000);
Color get kTaskCardSurface => AppTheme.darkBackgroundSecondary;

class TaskStatusStyle {
  final Color color;
  final Color background;
  final IconData icon;

  const TaskStatusStyle({
    required this.color,
    required this.background,
    required this.icon,
  });
}

TaskStatusStyle taskStatusStyle(String status) {
  switch (status.toLowerCase().replaceAll(' ', '_')) {
    case 'completed':
    case 'done':
    case 'finished':
    case 'skipped':
    case 'approved':
      return TaskStatusStyle(
        color: AppTheme.iconBoxInk(const Color(0xFF34D399)),
        background: AppTheme.iconBoxFill(
          const Color(0xFF14352B),
          const Color(0xFF34D399),
        ),
        icon: Icons.check_circle_outline_rounded,
      );
    case 'in_progress':
      return TaskStatusStyle(
        color: AppTheme.iconBoxInk(const Color(0xFFFBBF24)),
        background: AppTheme.iconBoxFill(
          const Color(0xFF3A2F14),
          const Color(0xFFFBBF24),
        ),
        icon: Icons.timelapse_rounded,
      );
    case 'ready':
      return TaskStatusStyle(
        color: AppTheme.iconBoxInk(const Color(0xFF60A5FA)),
        background: AppTheme.iconBoxFill(
          const Color(0xFF1A2A45),
          const Color(0xFF60A5FA),
        ),
        icon: Icons.bolt_rounded,
      );
    case 'waiting_approval':
      return TaskStatusStyle(
        color: AppTheme.iconBoxInk(const Color(0xFFA5B4FC)),
        background: AppTheme.iconBoxFill(
          AppTheme.darkBackgroundPrimaryLight,
          const Color(0xFFA5B4FC),
        ),
        icon: Icons.rate_review_outlined,
      );
    case 'scheduled':
      return TaskStatusStyle(
        color: AppTheme.darkTextPrimary,
        background: AppTheme.darkBackgroundPrimaryLight,
        icon: Icons.schedule_rounded,
      );
    case 'cancelled':
    case 'rejected':
      return TaskStatusStyle(
        color: AppTheme.iconBoxInk(const Color(0xFFF87171)),
        background: AppTheme.iconBoxFill(
          const Color(0xFF3F1D24),
          const Color(0xFFF87171),
        ),
        icon: Icons.cancel_outlined,
      );
    case 'not_started':
      return TaskStatusStyle(
        color: AppTheme.iconBoxInk(const Color(0xFFA8B3C7)),
        background: AppTheme.darkBackgroundPrimary,
        icon: Icons.hourglass_empty_rounded,
      );
    default:
      return TaskStatusStyle(
        color: AppTheme.iconBoxInk(const Color(0xFFA8B3C7)),
        background: AppTheme.darkBackgroundPrimaryLight,
        icon: Icons.pending_actions_outlined,
      );
  }
}

Color taskAccentColor(int index) {
  const accents = [
    Color(0xFFB45309),
    Color(0xFFC2410C),
    Color(0xFF047857),
    Color(0xFF243463),
    Color(0xFFB91C1C),
    Color(0xFF2563EB),
  ];
  return accents[index % accents.length];
}

IconData taskConstructionIcon(int index) {
  const icons = [
    Icons.foundation_rounded,
    Icons.construction_rounded,
    Icons.architecture_rounded,
    Icons.handyman_rounded,
    Icons.home_work_outlined,
    Icons.plumbing_rounded,
    Icons.electrical_services_rounded,
    Icons.square_foot_rounded,
  ];
  return icons[index % icons.length];
}

/// Sentence-cases a UI label: first character upper, remainder lower.
String toSentenceCaseLabel(String value) {
  final cleaned = value.replaceAll('_', ' ').trim();
  if (cleaned.isEmpty) return cleaned;
  final lower = cleaned.toLowerCase();
  return lower[0].toUpperCase() + lower.substring(1);
}

String formatTaskStatusLabel(String value) => toSentenceCaseLabel(value);

class ModernTaskStatusPill extends StatelessWidget {
  final String status;
  final String? displayLabel;
  final Color? color;
  final Color? background;
  final double maxWidth;

  const ModernTaskStatusPill({
    super.key,
    required this.status,
    this.displayLabel,
    this.color,
    this.background,
    this.maxWidth = 92,
  });

  @override
  Widget build(BuildContext context) {
    final style = taskStatusStyle(status);
    final fg = color ?? style.color;
    final bg = background ?? style.background;
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(
          color: bg,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: 5,
              height: 5,
              decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
            Flexible(
              child: Text(
                formatTaskStatusLabel(displayLabel ?? status),
                style: TextStyle(
                  color: fg,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                softWrap: false,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

const List<Map<String, dynamic>> kTaskStatusOptions = [
  {
    'value': 'pending',
    'label': 'Pending',
    'color': Color(0xFFB45309),
    'icon': Icons.pending,
  },
  {
    'value': 'in_progress',
    'label': 'In progress',
    'color': Color(0xFF2563EB),
    'icon': Icons.work,
  },
  {
    'value': 'completed',
    'label': 'Completed',
    'color': Color(0xFF047857),
    'icon': Icons.check_circle,
  },
  {
    'value': 'cancelled',
    'label': 'Cancelled',
    'color': Color(0xFFB91C1C),
    'icon': Icons.cancel,
  },
];

class TaskStatusChipSet extends StatelessWidget {
  final String currentStatus;
  final ValueChanged<String>? onStatusSelected;
  final bool enabled;
  /// Optional custom status values (e.g. workflow `allowed_statuses`).
  /// When null, uses [kTaskStatusOptions].
  final List<String>? statuses;

  const TaskStatusChipSet({
    super.key,
    required this.currentStatus,
    this.onStatusSelected,
    this.enabled = true,
    this.statuses,
  });

  List<Map<String, dynamic>> get _options {
    if (statuses == null || statuses!.isEmpty) return kTaskStatusOptions;

    return statuses!.map((raw) {
      final normalized = raw.toLowerCase().replaceAll(' ', '_');
      for (final option in kTaskStatusOptions) {
        if (option['value'] == normalized) {
          return {
            ...option,
            // Keep the API value as provided (may use spaces or underscores).
            'value': raw,
            'label': formatTaskStatusLabel(option['label'] as String),
          };
        }
      }
      final style = taskStatusStyle(normalized);
      return {
        'value': raw,
        'label': formatTaskStatusLabel(raw),
        'color': style.color,
        'icon': style.icon,
      };
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final normalized = currentStatus.toLowerCase().replaceAll(' ', '_');
    final options = _options;

    return Wrap(
      spacing: 8,
      runSpacing: 8,
      children: options.map((statusData) {
        final value = statusData['value'] as String;
        final label = formatTaskStatusLabel(
          statusData['label'] as String? ?? value,
        );
        final color = statusData['color'] as Color;
        final icon = statusData['icon'] as IconData;
        final selected =
            normalized == value.toLowerCase().replaceAll(' ', '_');

        return FilterChip(
          selected: selected,
          showCheckmark: false,
          label: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                icon,
                size: 15,
                color: selected ? Colors.white : color,
              ),
              const SizedBox(width: 6),
              Text(
                label,
                style: TextStyle(
                  color: selected ? Colors.white : AppTheme.darkTextPrimary,
                  fontSize: 12.5,
                  fontWeight: selected ? FontWeight.w700 : FontWeight.w600,
                ),
              ),
            ],
          ),
          selectedColor: color,
          backgroundColor: color.withOpacity(0.08),
          side: BorderSide(
            color: selected ? color : color.withOpacity(0.28),
            width: 1,
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
          visualDensity: VisualDensity.compact,
          onSelected: !enabled
              ? null
              : (_) {
                  if (!selected) {
                    onStatusSelected?.call(value);
                  }
                },
        );
      }).toList(),
    );
  }
}

class ModernTaskCard extends StatelessWidget {
  final String title;
  final String? subtitle;
  final String? projectName;
  /// Indent material (+ qty/unit) shown on the card front when present.
  final String? materialLabel;
  final String? assigneeName;
  final String? dateLabel;
  /// Main Critical duration text, e.g. "7 days" or "12 hours".
  final String? durationLabel;
  final String status;
  final String? statusLabel;
  final int accentIndex;
  final bool isSelected;
  final VoidCallback? onTap;
  final Widget? menu;
  final Widget? footer;
  final EdgeInsetsGeometry margin;
  /// Fills the card with the icon tile tint and drops the outline and left stripe.
  final bool tintedBackground;
  /// When set, the card can be swiped right to mark complete (swipe-to-pay).
  /// Return `true` if the complete action succeeded.
  final Future<bool> Function()? onSwipeComplete;
  final String swipeCompleteLabel;

  const ModernTaskCard({
    super.key,
    required this.title,
    required this.status,
    this.subtitle,
    this.projectName,
    this.materialLabel,
    this.assigneeName,
    this.dateLabel,
    this.durationLabel,
    this.statusLabel,
    this.accentIndex = 0,
    this.isSelected = false,
    this.onTap,
    this.menu,
    this.footer,
    this.margin = const EdgeInsets.only(bottom: 12),
    this.tintedBackground = false,
    this.onSwipeComplete,
    this.swipeCompleteLabel = 'Swipe to complete',
  });

  @override
  Widget build(BuildContext context) {
    final accent = taskAccentColor(accentIndex);
    final style = taskStatusStyle(status);
    final icon = taskConstructionIcon(accentIndex);
    final iconBackground = accent.withValues(alpha: 0.16);
    final hasMeta = (assigneeName != null && assigneeName!.trim().isNotEmpty) ||
        (dateLabel != null && dateLabel!.trim().isNotEmpty);

    final card = Container(
      decoration: BoxDecoration(
        color: kTaskCardSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: isSelected
              ? const Color(0xFF2563EB)
              : kTaskBorder.withValues(alpha: tintedBackground ? 0.75 : 1),
          width: isSelected ? 1.5 : 1,
        ),
        boxShadow: const [
          BoxShadow(
            color: kTaskSoftShadow,
            blurRadius: 14,
            offset: Offset(0, 6),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: Stack(
          children: [
            if (!tintedBackground)
              Positioned(
                left: 0,
                top: 0,
                bottom: 0,
                child: Container(width: 4, color: accent),
              ),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!tintedBackground) const SizedBox(width: 4),
                Expanded(
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      onTap: onTap,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          10,
                          12,
                          menu != null ? 4 : 10,
                          12,
                        ),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  width: 36,
                                  height: 36,
                                  decoration: BoxDecoration(
                                    color: iconBackground,
                                    borderRadius: BorderRadius.circular(11),
                                  ),
                                  child:
                                      Icon(icon, color: accent, size: 18),
                                ),
                                const SizedBox(width: 8),
                                Expanded(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            child: Column(
                                              mainAxisSize: MainAxisSize.min,
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  title,
                                                  style: TextStyle(
                                                    color: AppTheme.darkTextPrimary,
                                                    fontSize: 14,
                                                    fontWeight: FontWeight.w700,
                                                    height: 1.25,
                                                  ),
                                                  maxLines: 2,
                                                  overflow:
                                                      TextOverflow.ellipsis,
                                                ),
                                                if (subtitle != null &&
                                                    subtitle!
                                                        .trim()
                                                        .isNotEmpty) ...[
                                                  const SizedBox(height: 2),
                                                  Text(
                                                    subtitle!.trim(),
                                                    style: const TextStyle(
                                                      color: kTaskMuted,
                                                      fontSize: 11.5,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                                    maxLines: 1,
                                                    overflow:
                                                        TextOverflow.ellipsis,
                                                  ),
                                                ],
                                                if (isSelected) ...[
                                                  const SizedBox(height: 4),
                                                  const _SelectedTaskBadge(),
                                                ],
                                              ],
                                            ),
                                          ),
                                          const SizedBox(width: 6),
                                          ModernTaskStatusPill(
                                            status: status,
                                            displayLabel: statusLabel,
                                            color: style.color,
                                            background: style.background,
                                          ),
                                        ],
                                      ),
                                      if (projectName != null &&
                                          projectName!
                                              .trim()
                                              .isNotEmpty) ...[
                                        const SizedBox(height: 5),
                                        Row(
                                          children: [
                                            const Icon(
                                              Icons.work_outline_rounded,
                                              size: 13.5,
                                              color: Color(0xFF3B82F6),
                                            ),
                                            const SizedBox(width: 5),
                                            Expanded(
                                              child: Text(
                                                'Project: $projectName',
                                                style: const TextStyle(
                                                  color: Color(0xFF3B82F6),
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                      if (materialLabel != null &&
                                          materialLabel!
                                              .trim()
                                              .isNotEmpty) ...[
                                        const SizedBox(height: 4),
                                        Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            const Padding(
                                              padding: EdgeInsets.only(top: 1.5),
                                              child: Icon(
                                                Icons.layers_outlined,
                                                size: 13.5,
                                                color: Color(0xFF22C55E),
                                              ),
                                            ),
                                            const SizedBox(width: 5),
                                            Expanded(
                                              child: Text(
                                                'Material: $materialLabel',
                                                style: const TextStyle(
                                                  color: Color(0xFF22C55E),
                                                  fontSize: 12,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                                maxLines: 2,
                                                overflow: TextOverflow.ellipsis,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                      if (durationLabel != null &&
                                          durationLabel!
                                              .trim()
                                              .isNotEmpty) ...[
                                        const SizedBox(height: 3),
                                        Text(
                                          'Complete in ${durationLabel!.trim()}',
                                          style: const TextStyle(
                                            color: Color(0xFFFBBF24),
                                            fontSize: 12,
                                            fontWeight: FontWeight.w800,
                                          ),
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                      if (hasMeta) ...[
                                        const SizedBox(height: 6),
                                        LayoutBuilder(
                                          builder: (context, constraints) {
                                            final hasAssignee =
                                                assigneeName != null &&
                                                    assigneeName!
                                                        .trim()
                                                        .isNotEmpty;
                                            final hasDate = dateLabel != null &&
                                                dateLabel!.trim().isNotEmpty;
                                            return Wrap(
                                              spacing: 8,
                                              runSpacing: 4,
                                              crossAxisAlignment:
                                                  WrapCrossAlignment.center,
                                              children: [
                                                if (hasAssignee)
                                                  _MetaChip(
                                                    icon: Icons
                                                        .person_outline_rounded,
                                                    label: assigneeName!,
                                                    maxWidth: constraints
                                                        .maxWidth,
                                                  ),
                                                if (hasAssignee && hasDate)
                                                  Text(
                                                    '|',
                                                    style: TextStyle(
                                                      color: kTaskMuted
                                                          .withValues(
                                                        alpha: 0.45,
                                                      ),
                                                      fontSize: 11,
                                                      fontWeight:
                                                          FontWeight.w600,
                                                    ),
                                                  ),
                                                if (hasDate)
                                                  _MetaChip(
                                                    icon: Icons
                                                        .calendar_today_outlined,
                                                    label: dateLabel!,
                                                    maxWidth: constraints
                                                        .maxWidth,
                                                  ),
                                              ],
                                            );
                                          },
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            if (footer != null) ...[
                              const SizedBox(height: 10),
                              footer!,
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                // Outside InkWell so the overflow menu stays tappable.
                if (menu != null)
                  Material(
                    color: Colors.transparent,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 6, right: 2),
                      child: menu!,
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );

    if (onSwipeComplete == null) {
      return Padding(padding: margin, child: card);
    }

    return Padding(
      padding: margin,
      child: SwipeToComplete(
        onComplete: onSwipeComplete!,
        label: swipeCompleteLabel,
        child: card,
      ),
    );
  }
}

/// Swipe-to-pay style gesture: drag the card right past a threshold to complete.
class SwipeToComplete extends StatefulWidget {
  final Widget child;
  final Future<bool> Function() onComplete;
  final String label;
  final double confirmationFraction;

  const SwipeToComplete({
    super.key,
    required this.child,
    required this.onComplete,
    this.label = 'Swipe to complete',
    this.confirmationFraction = 0.42,
  });

  @override
  State<SwipeToComplete> createState() => _SwipeToCompleteState();
}

class _SwipeToCompleteState extends State<SwipeToComplete>
    with TickerProviderStateMixin {
  static const Color _trackGreen = Color(0xFF047857);
  static const Color _trackGreenSoft = Color(0xFF059669);

  double _dragExtent = 0;
  double _maxExtent = 0;
  bool _armed = false;
  bool _completing = false;
  bool _succeeded = false;

  late final AnimationController _settleController;
  late final AnimationController _successController;
  Animation<double>? _settleAnimation;

  @override
  void initState() {
    super.initState();
    _settleController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 280),
    )..addListener(() {
        final anim = _settleAnimation;
        if (anim == null) return;
        _dragExtent = anim.value;
      });

    _successController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 520),
    );
  }

  @override
  void dispose() {
    _settleController.dispose();
    _successController.dispose();
    super.dispose();
  }

  double get _progress {
    if (_maxExtent <= 0) return 0;
    return (_dragExtent / _maxExtent).clamp(0.0, 1.0);
  }

  Future<void> _animateTo(double target, {Curve curve = Curves.easeOutCubic}) async {
    _settleAnimation = Tween<double>(begin: _dragExtent, end: target).animate(
      CurvedAnimation(parent: _settleController, curve: curve),
    );
    _settleController
      ..reset()
      ..duration = Duration(
        milliseconds: (220 + (_dragExtent - target).abs() * 0.4).round().clamp(180, 360),
      );
    await _settleController.forward();
  }

  Future<void> _onDragEnd(DragEndDetails details) async {
    if (_completing || _succeeded) return;

    final velocity = details.primaryVelocity ?? 0;
    final shouldComplete = _progress >= widget.confirmationFraction ||
        (velocity > 900 && _progress > 0.18);

    if (!shouldComplete) {
      _armed = false;
      await _animateTo(0);
      return;
    }

    await _confirmComplete();
  }

  Future<void> _confirmComplete() async {
    if (_completing || _succeeded) return;
    setState(() => _completing = true);

    HapticFeedback.mediumImpact();
    await _animateTo(_maxExtent, curve: Curves.easeOutQuart);
    unawaited(_successController.forward(from: 0));
    HapticFeedback.heavyImpact();

    final ok = await widget.onComplete();
    if (!mounted) return;

    if (ok) {
      setState(() {
        _succeeded = true;
        _completing = false;
      });
      // Brief hold so the check animation is visible before list refresh.
      await Future<void>.delayed(const Duration(milliseconds: 380));
      return;
    }

    setState(() => _completing = false);
    _armed = false;
    _successController.reset();
    await _animateTo(0);
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        _maxExtent = math.max(constraints.maxWidth, 1);
        return AnimatedBuilder(
          animation: Listenable.merge([_settleController, _successController]),
          builder: (context, _) {
        final progress = _progress;

        return ClipRRect(
          borderRadius: BorderRadius.circular(16),
          child: Stack(
            children: [
              // Green pay-track revealed behind the card.
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.centerLeft,
                      end: Alignment.centerRight,
                      colors: [
                        _trackGreen,
                        Color.lerp(_trackGreen, _trackGreenSoft, progress)!,
                      ],
                    ),
                  ),
                  child: Stack(
                    children: [
                      // Progress fill glow.
                      Align(
                        alignment: Alignment.centerLeft,
                        child: FractionallySizedBox(
                          widthFactor: progress.clamp(0.08, 1.0),
                          child: Container(
                            decoration: BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  Colors.white.withValues(alpha: 0.18),
                                  Colors.white.withValues(alpha: 0.0),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 18),
                        child: Row(
                          children: [
                            AnimatedBuilder(
                              animation: _successController,
                              builder: (context, _) {
                                final burst = Curves.elasticOut.transform(
                                  _successController.value.clamp(0.0, 1.0),
                                );
                                final scale = _succeeded || _completing
                                    ? 0.85 + (0.35 * burst)
                                    : 0.75 + (0.45 * progress);
                                return Transform.scale(
                                  scale: scale,
                                  child: Container(
                                    width: 34,
                                    height: 34,
                                    decoration: BoxDecoration(
                                      color: Colors.white.withValues(
                                        alpha: 0.2 + (0.25 * progress),
                                      ),
                                      shape: BoxShape.circle,
                                    ),
                                    child: Icon(
                                      Icons.check_rounded,
                                      color: Colors.white,
                                      size: 20 + (4 * progress),
                                    ),
                                  ),
                                );
                              },
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Opacity(
                                opacity: (0.35 + progress * 0.65).clamp(0.0, 1.0),
                                child: Text(
                                  _succeeded
                                      ? 'Completed'
                                      : _completing
                                          ? 'Completing…'
                                          : progress >= widget.confirmationFraction
                                              ? 'Release to complete'
                                              : widget.label,
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w800,
                                    letterSpacing: 0.1,
                                  ),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              // Swipe-to-complete, but yield immediately to vertical list scroll.
              RawGestureDetector(
                behavior: HitTestBehavior.deferToChild,
                gestures: {
                  _VerticalScrollFriendlyHorizontalDragRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                          _VerticalScrollFriendlyHorizontalDragRecognizer>(
                    () => _VerticalScrollFriendlyHorizontalDragRecognizer(),
                    (instance) {
                      instance
                        ..onStart = (_) {
                          if (_completing || _succeeded) return;
                          _settleController.stop();
                        }
                        ..onUpdate = (details) {
                          if (_completing || _succeeded) return;
                          final next = (_dragExtent + details.delta.dx)
                              .clamp(0.0, _maxExtent);
                          final crossed = !_armed &&
                              next / _maxExtent >=
                                  widget.confirmationFraction;
                          setState(() => _dragExtent = next);
                          if (crossed) {
                            _armed = true;
                            HapticFeedback.selectionClick();
                          } else if (next / _maxExtent <
                              widget.confirmationFraction * 0.85) {
                            _armed = false;
                          }
                        }
                        ..onEnd = _onDragEnd
                        ..onCancel = () {
                          if (_completing || _succeeded) return;
                          _armed = false;
                          unawaited(_animateTo(0));
                        };
                    },
                  ),
                },
                child: Transform.translate(
                  offset: Offset(_dragExtent, 0),
                  child: widget.child,
                ),
              ),
            ],
          ),
        );
          },
        );
      },
    );
  }
}

class _SelectedTaskBadge extends StatelessWidget {
  const _SelectedTaskBadge();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
      decoration: BoxDecoration(
        color: const Color(0xFF1A2A45),
        borderRadius: BorderRadius.circular(999),
      ),
      child: const Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(Icons.near_me_rounded, size: 10, color: Color(0xFF60A5FA)),
          SizedBox(width: 3),
          Text(
            'Selected',
            style: TextStyle(
              color: Color(0xFF60A5FA),
              fontSize: 10,
              fontWeight: FontWeight.w700,
              height: 1.1,
            ),
          ),
        ],
      ),
    );
  }
}

class _MetaChip extends StatelessWidget {
  final IconData icon;
  final String label;
  final double maxWidth;

  const _MetaChip({
    required this.icon,
    required this.label,
    this.maxWidth = 120,
  });

  @override
  Widget build(BuildContext context) {
    return ConstrainedBox(
      constraints: BoxConstraints(maxWidth: maxWidth),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 13, color: kTaskMuted),
          const SizedBox(width: 4),
          Flexible(
            child: Text(
              label,
              style: const TextStyle(
                color: kTaskMuted,
                fontSize: 11,
                fontWeight: FontWeight.w600,
              ),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              softWrap: false,
            ),
          ),
        ],
      ),
    );
  }
}

class TaskSummaryStatCard extends StatelessWidget {
  final String value;
  final String label;
  final IconData icon;
  final Color iconColor;
  final Color iconBg;
  final bool selected;
  final VoidCallback? onTap;

  const TaskSummaryStatCard({
    super.key,
    required this.value,
    required this.label,
    required this.icon,
    required this.iconColor,
    required this.iconBg,
    this.selected = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final card = Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
      decoration: BoxDecoration(
        color: kTaskCardSurface,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: selected ? iconColor : kTaskBorder,
          width: selected ? 1.5 : 1,
        ),
        boxShadow: const [
          BoxShadow(
            color: kTaskSoftShadow,
            blurRadius: 12,
            offset: Offset(0, 4),
          ),
        ],
      ),
      child: Row(
        children: [
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: AppTheme.iconBoxFill(iconBg, iconColor),
              borderRadius: BorderRadius.circular(10),
            ),
            child: Icon(
              icon,
              color: AppTheme.iconBoxInk(iconColor),
              size: 18,
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  value,
                  style: TextStyle(
                    color: AppTheme.darkTextPrimary,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                    height: 1.1,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  label,
                  style: const TextStyle(
                    color: kTaskMuted,
                    fontSize: 10.5,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ),
          ),
        ],
      ),
    );

    if (onTap == null) return card;

    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(16),
        child: card,
      ),
    );
  }
}

class TaskHelpBanner extends StatelessWidget {
  /// Temporarily hidden. Set to true to show the chat-with-expert banner again.
  static const bool visible = false;

  final VoidCallback? onChat;

  const TaskHelpBanner({super.key, this.onChat});

  @override
  Widget build(BuildContext context) {
    if (!visible) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.only(top: 8, bottom: 8),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: AppTheme.darkBackgroundPrimaryLight,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Row(
        children: [
          ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Image.asset(
              'assets/images/Good going.jpg',
              width: 54,
              height: 54,
              fit: BoxFit.cover,
              alignment: const Alignment(0, -0.4),
              errorBuilder: (_, __, ___) => Container(
                width: 54,
                height: 54,
                color: AppTheme.iconBoxFill(
                  const Color(0xFF1A2A45),
                  AppTheme.accentBlue,
                ),
                child: Icon(
                  Icons.support_agent,
                  color: AppTheme.iconBoxInk(AppTheme.accentBlue),
                ),
              ),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Need Help with a Task?',
                  style: TextStyle(
                    color: AppTheme.darkTextPrimary,
                    fontSize: 13.5,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                SizedBox(height: 3),
                Text(
                  'Our experts are here to support you at every step.',
                  style: TextStyle(
                    color: kTaskMuted,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w500,
                    height: 1.3,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Material(
            color: kTaskNavy,
            borderRadius: BorderRadius.circular(10),
            child: InkWell(
              onTap: onChat,
              borderRadius: BorderRadius.circular(10),
                child: const Padding(
                padding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                child: Text(
                  'Chat with\nExpert',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 11,
                    fontWeight: FontWeight.w700,
                    height: 1.2,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Lets the parent list win as soon as the finger moves more vertically than horizontally.
class _VerticalScrollFriendlyHorizontalDragRecognizer
    extends HorizontalDragGestureRecognizer {
  @override
  void handleEvent(PointerEvent event) {
    if (event is PointerMoveEvent) {
      final dx = event.delta.dx.abs();
      final dy = event.delta.dy.abs();
      if (dy > dx && dy > 1.2) {
        resolve(GestureDisposition.rejected);
        return;
      }
    }
    super.handleEvent(event);
  }
}
