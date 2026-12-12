import 'package:buildAhome/MyTasksScreen.dart';
import 'package:buildAhome/services/mobile_team_tasks_service.dart';
import 'package:buildAhome/widgets/team_tasks_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('team tasks role + helpers', () {
    test('Team Tasks is disabled for all roles including PM / PC / APC / QC Head', () {
      expect(isMobileTeamTasksEligibleRole('Project Manager'), isFalse);
      expect(isMobileTeamTasksEligibleRole('Project Coordinator'), isFalse);
      expect(isMobileTeamTasksEligibleRole('Assistant Project Coordinator'),
          isFalse);
      expect(isMobileTeamTasksEligibleRole('apc'), isFalse);
      expect(isMobileTeamTasksEligibleRole('QC Head'), isFalse);
      expect(isMobileTeamTasksEligibleRole('qc head'), isFalse);
      expect(isMobileTeamTasksEligibleRole('qc_head'), isFalse);
      expect(isMobileTeamTasksEligibleRole('QC'), isFalse);
      expect(isMobileTeamTasksEligibleRole('Site Engineer'), isFalse);
      expect(isMobileTeamTasksEligibleRole('Client'), isFalse);
      expect(isMobileTeamTasksEligibleRole(''), isFalse);
      expect(isMobileTeamTasksEligibleRole(null), isFalse);
    });

    test('filterProjectPendingTasksForViewer keeps pending project tasks with own completable and others view-only', () {
      final filtered = filterProjectPendingTasksForViewer(
        [
          {
            'id': 1,
            'project_id': '100',
            'assigned_to': '50',
            'status': 'pending',
            'created_at': '2026-12-08T10:00:00',
          },
          {
            'id': 2,
            'project_id': '100',
            'assigned_to': '99',
            'status': 'pending',
            'is_assigned_to_me': false,
            'view_only': true,
            'can_complete': true,
            'can_complete_workflow_task': true,
            'can_approve_workflow_task': true,
            'created_at': '2026-12-09T11:00:00',
          },
          {
            'id': 5,
            'project_id': '100',
            'assigned_to': '99',
            'status': 'pending',
            'can_complete': true,
            'created_at': '2026-12-09T10:30:00',
          },
          {
            'id': 3,
            'project_id': '100',
            'assigned_to': '50',
            'status': 'completed',
            'created_at': '2026-12-09T12:00:00',
          },
          {
            'id': 4,
            'project_id': '200',
            'assigned_to': '99',
            'status': 'pending',
            'created_at': '2026-12-09T12:00:00',
          },
        ],
        userId: '50',
        projectId: '100',
      );

      expect(filtered.map((t) => (t as Map)['id']).toList(), [1, 2, 5]);
      final own = filtered[0] as Map<String, dynamic>;
      final other = filtered[1] as Map<String, dynamic>;
      final fallbackOther = filtered[2] as Map<String, dynamic>;

      expect(isTaskViewOnly(own), isFalse);
      expect(own['is_assigned_to_me'], isTrue);
      expect(own['view_only'], isFalse);

      expect(isTaskViewOnly(other), isTrue);
      expect(other['is_assigned_to_me'], isFalse);
      expect(other['view_only'], isTrue);
      expect(other['can_complete'], isFalse);
      expect(other['can_mark_complete'], isFalse);
      expect(other['can_update_workflow_task'], isFalse);
      expect(other['can_complete_workflow_task'], isFalse);
      expect(other['can_approve_workflow_task'], isFalse);

      expect(isTaskViewOnly(fallbackOther), isTrue);
      expect(fallbackOther['can_complete'], isFalse);
    });

    test('indent approval stage and title come from the task note', () {
      final task = <String, dynamic>{
        'note': 'Check indent\nIndent ID: 64936\nIndent Stage: unapproved\n',
      };
      expect(indentApproveStageLabel(task), 'Unapproved');
      expect(
        indentApproveCardTitle(task, '64936', fallback: 'x'),
        'Indent ID: 64936',
      );
      expect(
          indentApproveCardTitle(task, '', fallback: 'Fallback'), 'Fallback');
      expect(
        indentApproveStageLabel({'note': 'Indent Stage: approved_by_qs'}),
        'Approved by qs',
      );
      expect(indentApproveStageLabel({'note': 'nothing'}), isNull);
    });

    test('team member and project JSON parse', () {
      final m = MobileTeamMember.fromJson({
        'user_id': '12',
        'name': ' Manoj Kumar D ',
        'role': 'Site Engineer'
      });
      expect(m.userId, 12);
      expect(m.displayName, 'Manoj Kumar D');
      final p = MobileTeamProject.fromJson(
          {'project_id': 1378, 'project_name': 'Sheela Chandra - 1378'});
      expect(p.projectId, '1378');
      final c = MobileTeamTasksCounts.fromJson(
          {'combined_pending': 87, 'my_pending': 58, 'team_pending': 29});
      expect(c.combinedPending, c.myPending + c.teamPending);
    });
  });

  group('team tasks errors', () {
    test('exception shows the HTTP code, server detail only when verbose', () {
      const e = MobileTeamTasksException(
        'Unable to load team tasks',
        statusCode: 500,
        detail: 'Internal Server Error',
      );
      expect(e.describe(), 'HTTP 500');
      expect(e.describe(verbose: true), 'HTTP 500: Internal Server Error');
      expect(
        const MobileTeamTasksException('Boom').describe(),
        'Boom',
      );
    });

    test('noTeam response hides the Team tab', () {
      expect(MobileTeamTasksResponse.noTeam.eligible, isFalse);
      expect(MobileTeamTasksResponse.noTeam.teamTasks, isEmpty);
      expect(MobileTeamTasksResponse.noTeam.teamMembers, isEmpty);
    });
  });

  group('team tasks widgets', () {
    testWidgets('toggle reports taps and shows both counts', (tester) async {
      bool? last;
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: TaskScopeToggle(
            myLabel: 'My tasks (58)',
            teamLabel: 'Team tasks (29)',
            teamSelected: true,
            onChanged: (v) => last = v,
          ),
        ),
      ));
      expect(find.text('My tasks (58)'), findsOneWidget);
      expect(find.text('Team tasks (29)'), findsOneWidget);
      await tester.tap(find.text('My tasks (58)'));
      expect(last, isFalse);
      await tester.tap(find.text('Team tasks (29)'));
      expect(last, isTrue);
    });

    testWidgets('picker returns the chosen option', (tester) async {
      TaskPickOption? picked;
      await tester.pumpWidget(MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TaskDropdownChip(
              icon: Icons.groups_2_outlined,
              label: 'Team',
              onTap: () async {
                picked = await showTaskPickerSheet(
                  context,
                  title: 'Team member',
                  selectedId: null,
                  options: const [
                    TaskPickOption(id: null, label: 'All team members'),
                    TaskPickOption(id: '12', label: 'Manoj Kumar D'),
                  ],
                );
              },
            ),
          ),
        ),
      ));
      await tester.tap(find.text('Team'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Manoj Kumar D'));
      await tester.pumpAndSettle();
      expect(picked?.id, '12');
    });
  });
}
