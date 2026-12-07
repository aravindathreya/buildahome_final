import 'package:buildAhome/services/mobile_team_tasks_service.dart';
import 'package:buildAhome/widgets/team_tasks_header.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('team tasks role + helpers', () {
    test('PM / PC / APC / QC Head are eligible for the Team tab', () {
      expect(isMobileTeamTasksEligibleRole('Project Manager'), isTrue);
      expect(isMobileTeamTasksEligibleRole('Project Coordinator'), isTrue);
      expect(isMobileTeamTasksEligibleRole('Assistant Project Coordinator'),
          isTrue);
      expect(isMobileTeamTasksEligibleRole('apc'), isTrue);
      expect(isMobileTeamTasksEligibleRole('QC Head'), isTrue);
      expect(isMobileTeamTasksEligibleRole('qc head'), isTrue);
      expect(isMobileTeamTasksEligibleRole('qc_head'), isTrue);
      expect(isMobileTeamTasksEligibleRole('QC'), isFalse);
      expect(isMobileTeamTasksEligibleRole('Site Engineer'), isFalse);
      expect(isMobileTeamTasksEligibleRole('Client'), isFalse);
      expect(isMobileTeamTasksEligibleRole(''), isFalse);
      expect(isMobileTeamTasksEligibleRole(null), isFalse);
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
