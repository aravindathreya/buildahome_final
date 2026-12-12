import 'package:flutter_test/flutter_test.dart';
import 'package:buildAhome/services/receipts_agreements_service.dart';

void main() {
  test('receipts use the formatted IST timestamp for display', () {
    final result = parseReceiptsAgreementsPayload({
      'groups': [
        {
          'id': 'agreements',
          'label': 'Agreements',
          'documents': [
            {
              'doc_id': 2,
              'name': 'Agreement.pdf',
              'url': 'https://x/files/a.pdf',
              'uploaded_at_iso': '2026-01-01T10:00:00',
              'uploaded_at_display': '01-Jan-2026 10:00 AM',
            },
          ],
        },
      ],
    }, projectId: '15');
    expect(result.groups.single.documents.single.uploadedAt,
        '01-Jan-2026 10:00 AM');
  });

  test('receipts payload parses groups and hides empty tabs', () {
    final result = parseReceiptsAgreementsPayload({
      'success': true,
      'project_id': 1289,
      'can_view': true,
      'groups': [
        {
          'id': 'receipts',
          'label': 'Receipts',
          'documents': [
            {'doc_id': 2, 'name': 'b.pdf', 'url': 'https://x/files/b.pdf'},
            {'doc_id': 1, 'name': 'a.pdf', 'url': 'https://x/files/a.pdf'},
          ],
        },
        {'id': 'agreements', 'label': 'Agreements', 'documents': []},
      ],
    }, projectId: '1289');
    expect(result.total, 2);
    expect(result.nonEmptyGroups.map((g) => g.id), ['receipts']);
    expect(result.groups.first.documents.first.name, 'b.pdf');
  });
}
