import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'app_theme.dart';

/// One staged bill (payment stage) from GET /API/get_payment_stages.
///
/// status is one of: 'schedule', 'pending', 'in review', 'paid'.
class PaymentStage {
  final String name;
  final String percentage;
  final double amount;
  final String status;
  final String statusLabel;
  final bool isDesignDevelopment;
  final int subStagesTotal;
  final int subStagesRaised;

  const PaymentStage({
    required this.name,
    required this.percentage,
    required this.amount,
    required this.status,
    required this.statusLabel,
    this.isDesignDevelopment = false,
    this.subStagesTotal = 0,
    this.subStagesRaised = 0,
  });

  factory PaymentStage.fromJson(Map<dynamic, dynamic> json) {
    final status = normalizePaymentStageStatus(json['status']);
    final label = (json['status_label'] ?? '').toString().trim();
    return PaymentStage(
      name: (json['name'] ?? '').toString().trim(),
      percentage: (json['percentage'] ?? '').toString().trim(),
      amount: _asDouble(json['amount']),
      status: status,
      statusLabel: status == 'schedule' ? 'Schedule' : (label.isEmpty ? paymentStageLabel(status) : label),
      isDesignDevelopment: json['is_design_development'] == true,
      subStagesTotal: _asInt(json['sub_stages_total']),
      subStagesRaised: _asInt(json['sub_stages_raised']),
    );
  }
}

double _asDouble(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString().replaceAll(',', '').trim() ?? '') ??
      0;
}

int _asInt(dynamic value) {
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString().trim() ?? '') ?? 0;
}

/// Lower-case status with underscores turned into spaces. Anything the app
/// does not know is treated as pending, so a new server word never breaks the
/// screen.
String normalizePaymentStageStatus(dynamic raw) {
  final value = (raw ?? '').toString().toLowerCase().trim().replaceAll('_', ' ');
  switch (value) {
    case 'paid':
    case 'in review':
    case 'pending':
    case 'schedule':
      return value;
    case 'not raised':
    case 'upcoming':
    case 'not due':
      return 'schedule';
    default:
      return 'pending';
  }
}

String paymentStageLabel(String status) {
  switch (normalizePaymentStageStatus(status)) {
    case 'paid':
      return 'Paid';
    case 'in review':
      return 'In review';
    case 'schedule':
      return 'Schedule';
    default:
      return 'Pending';
  }
}

/// Parsed response of /API/get_payment_stages.
class PaymentStagesResult {
  final bool allowed;
  final List<PaymentStage> stages;

  const PaymentStagesResult({required this.allowed, required this.stages});

  static const PaymentStagesResult none =
      PaymentStagesResult(allowed: false, stages: <PaymentStage>[]);

  int countWhere(String status) =>
      stages.where((s) => s.status == status).length;
}

/// Never throws: an old server, an error body or a denied role gives [none].
PaymentStagesResult parsePaymentStagesResponse(dynamic decoded) {
  if (decoded is! Map) return PaymentStagesResult.none;
  if (decoded['success'] == false) return PaymentStagesResult.none;
  if (decoded['allowed'] == false) return PaymentStagesResult.none;
  final raw = decoded['stages'];
  if (raw is! List) return PaymentStagesResult.none;
  final stages = <PaymentStage>[];
  for (final item in raw) {
    if (item is Map) stages.add(PaymentStage.fromJson(item));
  }
  return PaymentStagesResult(allowed: true, stages: stages);
}

String scheduleStageMatchKey(String name) {
  var text = name.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  const prefix = 'completion of ';
  if (text.startsWith(prefix)) {
    text = text.substring(prefix.length).trim();
  }
  return text;
}

const _scheduleSubStageSep = ' \u2014 ';

/// Puts payment stages into the existing Schedule list (same order, no
/// extra table). A work-task row that already represents a stage is reused.
/// Unraised stages are added with status Schedule. Amounts are not copied
/// onto the row. Non-SOP projects pass an empty [stages] list and are
/// unchanged.
List<dynamic> mergeScheduleTasksWithStages(
  List<dynamic>? tasks,
  List<PaymentStage> stages,
) {
  final existing = <Map<String, dynamic>>[];
  for (final raw in tasks ?? const []) {
    if (raw is Map) existing.add(Map<String, dynamic>.from(raw));
  }
  if (stages.isEmpty) return existing;

  final queues = <String, List<Map<String, dynamic>>>{};
  for (final item in existing) {
    final name = (item['task_name'] ?? '').toString();
    queues.putIfAbsent(scheduleStageMatchKey(name), () => []).add(item);
  }

  void consumeSubStages(String stageName) {
    final prefixes = <String>[
      '${stageName.trim()}$_scheduleSubStageSep',
      '${stageName.trim()} - ',
    ];
    for (final key in List<String>.from(queues.keys)) {
      queues[key]!.removeWhere(
        (item) => prefixes.any(
          (prefix) => (item['task_name'] ?? '').toString().startsWith(prefix),
        ),
      );
      if (queues[key]!.isEmpty) queues.remove(key);
    }
  }

  final out = <dynamic>[];
  for (final stage in stages) {
    final key = scheduleStageMatchKey(stage.name);
    final queue = queues[key];
    Map<String, dynamic>? matched;
    if (queue != null && queue.isNotEmpty) {
      matched = queue.removeAt(0);
      if (queue.isEmpty) queues.remove(key);
    }
    consumeSubStages(stage.name);
    if (matched != null) {
      out.add({
        ...matched,
        'payment_status': stage.status,
        'payment_status_label': stage.statusLabel,
      });
    } else {
      out.add({
        'task_name': stage.name,
        'start_date': '',
        'end_date': '',
        'sub_tasks': '',
        'progress': '',
        's_note': '',
        'payment_status': stage.status,
        'payment_status_label': stage.statusLabel,
      });
    }
  }
  for (final leftover in queues.values) {
    out.addAll(leftover);
  }
  return out;
}

/// "Payment stages" block under the construction schedule: every staged
/// bill in order, with its amount and status.
class PaymentStagesSection extends StatelessWidget {
  final List<PaymentStage> stages;
  final String title;
  /// Payments shows amounts in the milestone list instead. The Schedule
  /// screen uses this block and hides rupee amounts.
  final bool showAmounts;

  const PaymentStagesSection({
    super.key,
    required this.stages,
    this.title = 'Payment stages',
    this.showAmounts = false,
  });

  static final NumberFormat _rupees =
      NumberFormat.currency(locale: 'en_IN', symbol: '\u20B9', decimalDigits: 0);

  @override
  Widget build(BuildContext context) {
    if (stages.isEmpty) return const SizedBox.shrink();
    final paid = stages.where((s) => s.status == 'paid').length;
    return Column(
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
          '${stages.length} stages \u00B7 $paid paid',
          style: TextStyle(
            color: AppTheme.mutedGrey,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
        const SizedBox(height: 12),
        ...List.generate(stages.length, (index) => _card(stages[index], index)),
      ],
    );
  }

  Widget _card(PaymentStage stage, int index) {
    final style = paymentStageChipStyle(stage.status);
    final pct = stage.percentage.isEmpty ? '' : '${stage.percentage}%';
    final amount = (showAmounts && stage.amount > 0) ? _rupees.format(stage.amount) : '';
    final detail = [pct, amount].where((e) => e.isNotEmpty).join(' \u00B7 ');
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        color: AppTheme.darkBackgroundSecondary,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppTheme.border),
      ),
      child: Row(
        children: [
          SizedBox(
            width: 26,
            child: Text(
              '${index + 1}',
              style: TextStyle(
                color: AppTheme.mutedGrey,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  stage.name,
                  style: TextStyle(
                    color: AppTheme.darkTextPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                if (detail.isNotEmpty) ...[
                  const SizedBox(height: 3),
                  Text(
                    detail,
                    style: TextStyle(
                      color: AppTheme.mutedGrey,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
                if (stage.subStagesTotal > 0 && stage.status != 'paid') ...[
                  const SizedBox(height: 2),
                  Text(
                    '${stage.subStagesRaised} of ${stage.subStagesTotal} parts raised',
                    style: TextStyle(
                      color: AppTheme.mutedGrey,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ],
            ),
          ),
          const SizedBox(width: 10),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
            decoration: BoxDecoration(
              color: style.background,
              borderRadius: BorderRadius.circular(999),
            ),
            child: Text(
              stage.statusLabel,
              style: TextStyle(
                color: style.foreground,
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Chip colours.
class PaymentStageChipStyle {
  final Color background;
  final Color foreground;

  const PaymentStageChipStyle(this.background, this.foreground);
}

/// Chip colours, the same as the Payments screen for Paid / In review /
/// Pending; Schedule (not yet raised) is grey.
PaymentStageChipStyle paymentStageChipStyle(String status) {
  switch (normalizePaymentStageStatus(status)) {
    case 'paid':
      return PaymentStageChipStyle(
        Colors.green.withOpacity(0.15),
        Colors.green[800]!,
      );
    case 'in review':
      return PaymentStageChipStyle(
        const Color(0xFF312E81).withOpacity(0.45),
        const Color(0xFFC7D2FE),
      );
    case 'schedule':
      return PaymentStageChipStyle(
        const Color(0xFF9CA3AF).withOpacity(0.18),
        const Color(0xFF6B7280),
      );
    default:
      return PaymentStageChipStyle(
        Colors.red.withOpacity(0.15),
        Colors.red[700]!,
      );
  }
}
