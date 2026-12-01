import 'package:flutter_test/flutter_test.dart';
import 'package:buildAhome/services/office_documents_service.dart';

void main() {
  test('office documents payload parses project docs and approved DOCs', () {
    final result = parseOfficeDocumentsPayload({
      'success': true,
      'project_id': 15,
      'can_view': true,
      'documents': [
        {
          'id': 3,
          'name': 'Site letter',
          'url': 'https://x/files/15_letter.pdf',
          'source': 'project_document',
        },
        {
          'id': 800000009,
          'name': 'Approved DOC.pdf',
          'url': 'https://x/files/doc_9.pdf',
          'source': 'approved_doc',
        },
      ],
    }, projectId: '15');
    expect(result.canView, isTrue);
    expect(result.total, 2);
    expect(result.documents.map((d) => d.name), ['Site letter', 'Approved DOC.pdf']);
    expect(result.documents.last.sectionLabel, 'Approved DOC');
  });
}
