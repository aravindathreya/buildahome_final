import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:buildAhome/ProjectTimelineScreen.dart';
import 'package:buildAhome/services/data_provider.dart';
import 'package:buildAhome/widgets/tentative_handover_card.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({
      'api_token': 'test-token',
      'role': 'Admin',
      'project_id': '1',
    });
  });

  tearDown(() {
    final dp = DataProvider();
    dp.resetProjectData();
    dp.currentRole = null;
  });

  testWidgets(
      'TentativeHandoverCard shows delay banner when delays exist and hides when 0',
      (tester) async {
    var tappedDelays = false;

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: TentativeHandoverCard(
              remainingDays: 364,
              progress: 0.25,
              percentLabel: '25%',
              delayLabel: '+12 days delayed',
              delayCount: 3,
              totalDelayDays: 12,
              onDelaysTap: () => tappedDelays = true,
            ),
          ),
        ),
      ),
    );

    expect(find.text('3 Delays'), findsOneWidget);
    expect(find.text('Total delay: +12 days'), findsOneWidget);
    expect(find.text('+12 days delayed'), findsOneWidget);

    await tester.tap(find.text('3 Delays'));
    await tester.pump();
    expect(tappedDelays, isTrue);

    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(
            child: TentativeHandoverCard(
              remainingDays: 364,
              progress: 0.25,
              percentLabel: '25%',
              delayCount: 0,
              totalDelayDays: 0,
            ),
          ),
        ),
      ),
    );

    expect(find.textContaining('Total delay:'), findsNothing);
    expect(find.text('Project Delay'), findsNothing);
  });

  testWidgets(
      'ProjectTimelineScreen keeps Main critical tasks + Tentative handover in one card and shows Delay overview + history',
      (tester) async {
    final dp = DataProvider();
    dp.resetProjectData();
    dp.currentRole = 'Admin';
    dp.clientProjectCompletion = '15';
    dp.clientTotalDays = 376;
    dp.clientBaseTotalDays = 364;
    dp.clientDocDelayDays = 12;
    dp.clientDelayCount = 3;
    dp.clientTotalDelayDays = 12;
    dp.clientDelayHistory = [
      {
        'id': 1,
        'index': 1,
        'title': 'Material delivery delay',
        'date': '2026-12-02',
        'date_display': '02 Dec 2026',
        'delay_days': 4,
        'activity_label': 'GF Slab',
        'status': 'approved',
        'notes': 'Cement vendor delay',
      },
      {
        'id': 2,
        'index': 2,
        'title': 'Weather-related delay',
        'date': '2026-12-05',
        'date_display': '05 Dec 2026',
        'delay_days': 3,
        'activity_label': 'GF Slab',
        'status': 'pending',
      },
      {
        'id': 3,
        'index': 3,
        'title': 'Site execution delay',
        'date': '2026-12-09',
        'date_display': '09 Dec 2026',
        'delay_days': 5,
        'activity_label': 'Plinth',
        'status': 'approved',
      },
    ];
    dp.clientCriticalTimelineTasks = [
      {
        'task_name': 'Footing Excavation',
        'timeline_status': 'Completed',
        'is_completed': true,
        'is_pending': false,
        'is_upcoming': false,
        'is_main_critical': true,
      },
      {
        'task_name': 'GF Slab Casting',
        'timeline_status': 'Pending',
        'is_completed': false,
        'is_pending': true,
        'is_upcoming': false,
        'is_main_critical': true,
      },
    ];
    dp.clientCriticalTimelineLoaded = true;

    await tester.pumpWidget(
      const MaterialApp(
        home: ProjectTimelineScreen(embedded: false, focusDelays: true),
      ),
    );
    await tester.pump(const Duration(milliseconds: 300));

    // Combined summary card keeps Main critical tasks and Tentative handover together.
    expect(find.text('Main critical tasks'), findsOneWidget);
    expect(find.text('Tentative handover'), findsOneWidget);

    // Delay overview + Delay history + Total accumulated delay.
    expect(find.text('Delay overview'), findsOneWidget);
    expect(find.text('3'), findsAtLeastNWidgets(1));
    expect(find.text('Delays'), findsOneWidget);
    expect(find.text('Total delay'), findsOneWidget);
    expect(find.text('Delay history'), findsOneWidget);
    expect(find.text('3 records'), findsOneWidget);
    expect(find.text('Material delivery delay'), findsOneWidget);
    expect(find.text('Weather-related delay'), findsOneWidget);
    expect(find.text('Site execution delay'), findsOneWidget);
    expect(find.text('+4 days'), findsOneWidget);
    expect(find.text('+3 days'), findsOneWidget);
    expect(find.text('+5 days'), findsOneWidget);
    expect(find.text('Total accumulated delay'), findsOneWidget);
    expect(find.text('+12 days'), findsNWidgets(2));

    // Tapping a delay card opens the detail bottom sheet.
    await tester.tap(find.text('Material delivery delay'));
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('Cement vendor delay'), findsOneWidget);
    expect(find.text('GF Slab'), findsOneWidget);
  });
}
