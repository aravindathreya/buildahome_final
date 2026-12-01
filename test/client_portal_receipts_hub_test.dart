import 'package:buildAhome/client_portal/client_portal_hub.dart';
import 'package:buildAhome/models/workflow_document.dart';
import 'package:buildAhome/services/office_documents_service.dart';
import 'package:buildAhome/services/receipts_agreements_service.dart';
import 'package:flutter_test/flutter_test.dart';

ReceiptsAgreementsResult _result({bool canView = true, int docs = 2}) {
  return ReceiptsAgreementsResult(
    canView: canView,
    projectId: '1662',
    groups: [
      ReceiptsAgreementsGroup(
        id: 'receipts',
        label: 'Receipts',
        documents: List.generate(
          docs,
          (i) => WorkflowDocumentUpload(
            id: 'receipt_$i',
            documentKey: 'receipt:$i',
            name: 'r$i.pdf',
            url: 'https://example.com/r$i.pdf',
            sectionId: 'receipts',
            sectionLabel: 'Receipts',
            categoryId: 'receipts_and_agreements',
            categoryLabel: 'Receipts and Agreements',
          ),
        ),
      ),
    ],
  );
}

OfficeDocumentsResult _office({bool canView = true, int docs = 2}) {
  return OfficeDocumentsResult(
    canView: canView,
    projectId: '1662',
    documents: List.generate(
      docs,
      (i) => WorkflowDocumentUpload(
        id: 'office_$i',
        documentKey: 'office:$i',
        name: 'd$i.pdf',
        url: 'https://example.com/d$i.pdf',
        sectionId: 'all_approved_docs',
        sectionLabel: 'Project documents',
        categoryId: 'office_documents',
        categoryLabel: 'Office Documents',
      ),
    ),
  );
}

void main() {
  test('portal "No project linked" message is detected for old clients', () {
    expect(isNoSopProjectMessage('No project linked to this client'), isTrue);
    expect(isNoSopProjectMessage('Exception: HTTP 404 No project linked'),
        isTrue);
    expect(isNoSopProjectMessage('Please log in again'), isFalse);
    expect(isNoSopProjectMessage(null), isFalse);
  });

  test('old-client hub keeps office, receipts and catalog; drops SOP rows', () {
    final items = buildClientPortalHubItems(
      null,
      includeKyc: true,
      role: 'Client',
      erpReceipts: _result(docs: 0),
      erpOfficeDocuments: _office(docs: 0),
    );
    final legacy = legacyProjectHubItems(items);
    expect(legacy.map((i) => i.kind), containsAll([
      ClientPortalHubKind.officeDocuments,
      ClientPortalHubKind.receipts,
    ]));
    expect(legacy.any((i) => i.kind == ClientPortalHubKind.kyc), isFalse);
    expect(legacy.any((i) => i.isProjectStep), isFalse);
  });

  test('ERP receipts row shows when canView, even if empty', () {
    final items = buildClientPortalHubItems(
      null,
      includeKyc: false,
      role: 'Admin',
      erpReceipts: _result(docs: 0),
    );
    final receipts =
        items.where((i) => i.kind == ClientPortalHubKind.receipts).toList();
    expect(receipts, hasLength(1));
    expect(receipts.single.isErpReceipts, isTrue);
    expect(receipts.single.badgeCount, 0);
  });

  test('ERP receipts row shows when canView and total > 0', () {
    final items = buildClientPortalHubItems(
      null,
      includeKyc: false,
      role: 'Admin',
      erpReceipts: _result(),
    );
    final receipts =
        items.where((i) => i.kind == ClientPortalHubKind.receipts).toList();
    expect(receipts, hasLength(1));
    expect(receipts.single.isErpReceipts, isTrue);
    expect(receipts.single.badgeCount, 2);
    expect(receipts.single.subtitle, 'Receipts');
  });

  test('ERP receipts row hidden when not allowed', () {
    final items = buildClientPortalHubItems(
      null,
      includeKyc: false,
      role: 'Admin',
      erpReceipts: _result(canView: false),
    );
    expect(items.where((i) => i.kind == ClientPortalHubKind.receipts), isEmpty);
  });

  test('no ERP result keeps library behaviour (no receipts without library)',
      () {
    final items =
        buildClientPortalHubItems(null, includeKyc: false, role: 'Admin');
    expect(
        items.where((i) => i.kind == ClientPortalHubKind.receipts), isEmpty);
  });

  test('ERP office documents row shows for Client on old projects', () {
    final items = buildClientPortalHubItems(
      null,
      includeKyc: false,
      role: 'Client',
      erpOfficeDocuments: _office(),
    );
    final office = items
        .where((i) => i.kind == ClientPortalHubKind.officeDocuments)
        .toList();
    expect(office, hasLength(1));
    expect(office.single.isErpOfficeDocuments, isTrue);
    expect(office.single.badgeCount, 2);
    expect(office.single.title, 'Office Documents');
  });

  test('ERP office documents row hidden for Site Engineer', () {
    final items = buildClientPortalHubItems(
      null,
      includeKyc: false,
      role: 'Site Engineer',
      erpOfficeDocuments: _office(),
    );
    expect(
      items.where((i) => i.kind == ClientPortalHubKind.officeDocuments),
      isEmpty,
    );
  });
}
