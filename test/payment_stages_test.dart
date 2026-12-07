import 'package:buildAhome/Payments.dart' hide TaskItem;
import 'package:buildAhome/Scheduler.dart';
import 'package:buildAhome/payment_stages.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, dynamic> _stage(int i, String status, {String? label, bool dd = false, double amount = 210000}) => {
      'id': i,
      'name': 'Stage $i',
      'percentage': '3',
      'amount': amount,
      'status': status,
      'status_label': label ?? '',
      'is_design_development': dd,
    };

PaymentItem _item(String name, String status, {double percentage = 3, double? amount}) => PaymentItem(
      name: name,
      percentage: percentage,
      status: status,
      isTender: true,
      amountOverride: amount,
    );

void main() {
  group('parsePaymentStagesResponse', () {
    test('reads every stage in order and keeps amounts on Schedule stages', () {
      final body = {
        'success': true,
        'allowed': true,
        'stages': [for (var i = 1; i <= 32; i++) _stage(i, i == 1 ? 'in review' : 'schedule', dd: i == 1)],
      };
      final result = parsePaymentStagesResponse(body);
      expect(result.allowed, isTrue);
      expect(result.stages.length, 32);
      expect(result.stages.first.status, 'in review');
      expect(result.stages.first.statusLabel, 'In review');
      expect(result.stages.first.isDesignDevelopment, isTrue);
      expect(result.stages.last.name, 'Stage 32');
      expect(result.countWhere('schedule'), 31);
      expect(result.stages.last.statusLabel, 'Schedule');
      expect(result.stages.last.amount, 210000);
    });

    test('a denied role, an error body or an old server gives no stages', () {
      expect(parsePaymentStagesResponse({'success': true, 'allowed': false, 'stages': []}).stages, isEmpty);
      expect(parsePaymentStagesResponse({'success': false, 'message': 'x'}).allowed, isFalse);
      expect(parsePaymentStagesResponse('<html>404</html>').allowed, isFalse);
      expect(parsePaymentStagesResponse(null).stages, isEmpty);
      expect(parsePaymentStagesResponse([1, 2]).stages, isEmpty);
    });

    test('amount and percentage may arrive as text', () {
      final result = parsePaymentStagesResponse({
        'stages': [
          {'name': 'A', 'percentage': 9, 'amount': '1,20,000', 'status': 'PAID'},
        ],
      });
      expect(result.stages.single.amount, 120000);
      expect(result.stages.single.percentage, '9');
      expect(result.stages.single.status, 'paid');
    });
  });

  group('status words', () {
    test('Pending / In review / Paid / Schedule', () {
      expect(paymentStageLabel('pending'), 'Pending');
      expect(paymentStageLabel('in review'), 'In review');
      expect(paymentStageLabel('in_review'), 'In review');
      expect(paymentStageLabel('paid'), 'Paid');
      expect(paymentStageLabel('schedule'), 'Schedule');
      expect(paymentStageLabel('not raised'), 'Schedule');
      expect(paymentStageLabel('upcoming'), 'Schedule');
    });

    test('an unknown word shows as Pending instead of breaking', () {
      expect(normalizePaymentStageStatus('something new'), 'pending');
      expect(normalizePaymentStageStatus(null), 'pending');
    });

    test('the Payments screen helpers know the newer statuses', () {
      expect(isPaymentStatusPaid('paid'), isTrue);
      expect(isPaymentStatusInReview('in review'), isTrue);
      expect(isPaymentStatusInReview('In_Review'), isTrue);
      expect(isPaymentStatusInReview('pending'), isFalse);
      expect(isPaymentStatusPaid('in review'), isFalse);
      expect(isPaymentStatusScheduled('in review'), isFalse);
      expect(isPaymentStatusPending('pending'), isTrue);
      expect(isPaymentStatusScheduled('schedule'), isTrue);
      expect(isPaymentStatusScheduled('not raised'), isTrue);
      expect(isPaymentStatusScheduled('not due'), isTrue);
      expect(isPaymentStatusPending('schedule'), isFalse);
    });
  });

  group('mergePaymentItemsWithStages', () {
    test('non-SOP projects with no stages keep the existing list', () {
      final existing = [_item('Footing', 'pending', amount: 100)];
      final merged = mergePaymentItemsWithStages(existing, const []);
      expect(merged.length, 1);
      expect(merged.single.name, 'Footing');
      expect(merged.single.status, 'pending');
    });

    test('adds Schedule stages in order and does not duplicate a raised milestone', () {
      final existing = [
        _item('Design Development & Construction Advance', 'paid', percentage: 10, amount: 700000),
        _item('Completion of Footing', 'pending', percentage: 9, amount: 630000),
      ];
      final stages = [
        PaymentStage(
          name: 'Design Development & Construction Advance',
          percentage: '10',
          amount: 700000,
          status: 'paid',
          statusLabel: 'Paid',
          isDesignDevelopment: true,
        ),
        PaymentStage(
          name: 'Completion of Footing',
          percentage: '9',
          amount: 630000,
          status: 'pending',
          statusLabel: 'Pending',
        ),
        PaymentStage(
          name: 'Completion of Plinth Beam',
          percentage: '3',
          amount: 210000,
          status: 'schedule',
          statusLabel: 'Schedule',
        ),
      ];
      final merged = mergePaymentItemsWithStages(existing, stages);
      expect(merged.map((i) => i.name).toList(), [
        'Design Development & Construction Advance',
        'Completion of Footing',
        'Completion of Plinth Beam',
      ]);
      expect(merged.map((i) => i.status).toList(), ['paid', 'pending', 'schedule']);
      expect(merged[2].resolvedAmount(PaymentSummary(value: '0', totalPaid: '0', outstanding: '0', advance: 0)), 210000);
      expect(merged.where((i) => i.name == 'Completion of Footing').length, 1);
    });

    test('same-name stages are paired in order and sub-stage bills are not also listed', () {
      const name = 'Completion of Plastering to External Walls';
      final existing = [
        _item(name, 'paid', percentage: 2, amount: 140000),
        _item('Completion of Footing — Excavation', 'pending', percentage: 3, amount: 50000),
      ];
      final stages = [
        PaymentStage(name: name, percentage: '2', amount: 140000, status: 'paid', statusLabel: 'Paid'),
        PaymentStage(name: name, percentage: '2', amount: 140000, status: 'schedule', statusLabel: 'Schedule'),
        PaymentStage(name: 'Completion of Footing', percentage: '9', amount: 630000, status: 'pending', statusLabel: 'Pending'),
      ];
      final merged = mergePaymentItemsWithStages(existing, stages);
      expect(merged.map((i) => '${i.name}:${i.status}').toList(), [
        '$name:paid',
        '$name:schedule',
        'Completion of Footing:pending',
      ]);
      expect(merged.any((i) => i.name.contains('Excavation')), isFalse);
    });
  });

  group('PaymentStagesSection', () {
    testWidgets('lists every stage with its status and hides amounts by default', (tester) async {
      final stages = parsePaymentStagesResponse({
        'stages': [
          _stage(1, 'paid', dd: true),
          _stage(2, 'in review'),
          _stage(3, 'pending'),
          for (var i = 4; i <= 32; i++) _stage(i, 'schedule'),
        ],
      }).stages;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: PaymentStagesSection(stages: stages, title: 'Payment schedule')),
        ),
      ));
      expect(find.text('Payment schedule'), findsOneWidget);
      expect(find.text('32 stages \u00B7 1 paid'), findsOneWidget);
      expect(find.text('Paid'), findsOneWidget);
      expect(find.text('In review'), findsOneWidget);
      expect(find.text('Pending'), findsOneWidget);
      expect(find.text('Schedule'), findsWidgets);
      expect(find.text('Not raised'), findsNothing);
      expect(find.text('Stage 1'), findsOneWidget);
      expect(find.textContaining('\u20B9'), findsNothing);
      expect(find.text('3%'), findsWidgets);
    });

    testWidgets('can show amounts when asked (not used on the Schedule screen)', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: PaymentStagesSection(
              stages: [PaymentStage.fromJson(_stage(1, 'schedule'))],
              showAmounts: true,
            ),
          ),
        ),
      ));
      expect(find.text('3% \u00B7 \u20B92,10,000'), findsOneWidget);
      expect(find.text('Schedule'), findsOneWidget);
    });

    testWidgets('shows nothing when there are no stages', (tester) async {
      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(body: PaymentStagesSection(stages: [])),
      ));
      expect(find.text('Payment stages'), findsNothing);
    });
  });


  group('mergeScheduleTasksWithStages', () {
    test('non-SOP projects with no stages keep the work list unchanged', () {
      final tasks = [
        {'task_name': 'Footing', 'start_date': '2026-01-01', 'end_date': '2026-01-10', 'sub_tasks': 'a^b', 'progress': 'a|', 's_note': ''},
      ];
      final merged = mergeScheduleTasksWithStages(tasks, const []);
      expect(merged.length, 1);
      expect(merged.single['task_name'], 'Footing');
      expect(merged.single['payment_status'], isNull);
    });

    test('adds Schedule stages in order, reuses a matching work row, and does not duplicate it', () {
      final tasks = [
        {'task_name': 'Completion of Footing', 'start_date': '2026-01-01', 'end_date': '2026-01-10', 'sub_tasks': 'a^b', 'progress': 'a|', 's_note': 'ok'},
      ];
      final stages = [
        PaymentStage(name: 'Design Development & Construction Advance', percentage: '10', amount: 700000, status: 'paid', statusLabel: 'Paid', isDesignDevelopment: true),
        PaymentStage(name: 'Completion of Footing', percentage: '9', amount: 630000, status: 'pending', statusLabel: 'Pending'),
        PaymentStage(name: 'Completion of Plinth Beam', percentage: '3', amount: 210000, status: 'schedule', statusLabel: 'Schedule'),
      ];
      final merged = mergeScheduleTasksWithStages(tasks, stages);
      expect(merged.map((t) => t['task_name']).toList(), [
        'Design Development & Construction Advance',
        'Completion of Footing',
        'Completion of Plinth Beam',
      ]);
      expect(merged.map((t) => t['payment_status']).toList(), ['paid', 'pending', 'schedule']);
      expect(merged[1]['start_date'], '2026-01-01');
      expect(merged[1]['s_note'], 'ok');
      expect(merged[2]['payment_status_label'], 'Schedule');
      expect(merged[2].containsKey('amount'), isFalse);
      expect(merged.where((t) => t['task_name'] == 'Completion of Footing').length, 1);
    });

    test('matches Completion of X to a work task named X and folds sub-stage rows', () {
      final tasks = [
        {'task_name': 'Footing', 'start_date': '2026-01-01', 'end_date': '', 'sub_tasks': '', 'progress': '', 's_note': ''},
        {'task_name': 'Completion of Footing — Excavation', 'start_date': '', 'end_date': '', 'sub_tasks': '', 'progress': '', 's_note': ''},
      ];
      final stages = [
        PaymentStage(name: 'Completion of Footing', percentage: '9', amount: 630000, status: 'pending', statusLabel: 'Pending'),
      ];
      final merged = mergeScheduleTasksWithStages(tasks, stages);
      expect(merged.length, 1);
      expect(merged.single['task_name'], 'Footing');
      expect(merged.single['payment_status'], 'pending');
      expect(merged.any((t) => t['task_name'].toString().contains('Excavation')), isFalse);
    });
  });

  group('TaskItem payment status', () {
    testWidgets('uses the same card and shows Schedule with no amount', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TaskItem(
            'Completion of Plinth Beam',
            '',
            '',
            '',
            '',
            '',
            paymentStatus: 'schedule',
            paymentStatusLabel: 'Schedule',
          ),
        ),
      ));
      expect(find.text('Completion of Plinth Beam'), findsOneWidget);
      expect(find.text('Schedule'), findsOneWidget);
      expect(find.text('Upcoming'), findsNothing);
      expect(find.textContaining('₹'), findsNothing);
      expect(find.text('Payment schedule'), findsNothing);
    });

    testWidgets('an ordinary work row still shows Completed / Upcoming', (tester) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TaskItem('Footing', '2026-01-01', '2026-01-10', 'a^b', 'a|b|', ''),
        ),
      ));
      expect(find.text('Footing'), findsOneWidget);
      expect(find.text('Completed'), findsOneWidget);
      expect(find.text('Schedule'), findsNothing);
    });
  });
}
