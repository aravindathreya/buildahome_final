
import 'package:buildAhome/SalesSopCardsScreen.dart';
import 'package:flutter_test/flutter_test.dart';

// BIL-67: "10% & Bills" becomes "Project Payments" once the project is converted.
void main() {
  test('tab label switches only for the bills card after conversion', () {
    expect(
      salesSopCardLabel('bills_10_percent', '10% & Bills',
          projectConverted: false),
      '10% & Bills',
    );
    expect(
      salesSopCardLabel('bills_10_percent', '10% & Bills',
          projectConverted: true),
      'Project Payments',
    );
    expect(
      salesSopCardLabel('documents', 'Documents', projectConverted: true),
      'Documents',
    );
    expect(
      salesSopCardLabel('some_extra_card', null, projectConverted: true),
      'Some Extra Card',
    );
  });

  test('card header uses API title, renamed when converted', () {
    expect(
      salesSopCardHeaderTitle('bills_10_percent', '10% & bills', '10% & Bills',
          projectConverted: false),
      '10% & bills',
    );
    expect(
      salesSopCardHeaderTitle(
          'bills_10_percent', 'Project Payments', '10% & Bills',
          projectConverted: true),
      'Project Payments',
    );
    // Old server (no renamed title) but converted flag known.
    expect(
      salesSopCardHeaderTitle('bills_10_percent', '10% & bills', '10% & Bills',
          projectConverted: true),
      'Project Payments',
    );
    expect(
      salesSopCardHeaderTitle('documents', 'Documents', 'Documents',
          projectConverted: true),
      'Documents',
    );
  });

  test('converted flag is read from card responses', () {
    expect(
      salesSopCardPayloadIsConverted({'is_converted': true}),
      isTrue,
    );
    expect(
      salesSopCardPayloadIsConverted({'is_converted': 1}),
      isTrue,
    );
    expect(
      salesSopCardPayloadIsConverted({
        'card_key': 'bills_10_percent',
        'card': {'title': 'Project Payments'},
      }),
      isTrue,
    );
    expect(
      salesSopCardPayloadIsConverted({
        'card_key': 'bills_10_percent',
        'card': {'title': '10% & bills', 'is_converted': true},
      }),
      isTrue,
    );
    expect(
      salesSopCardPayloadIsConverted({'converted_project_id': 42}),
      isTrue,
    );
    expect(
      salesSopCardPayloadIsConverted({
        'is_converted': false,
        'converted_project_id': null,
        'card_key': 'bills_10_percent',
        'card': {'title': '10% & bills', 'is_converted': false},
      }),
      isFalse,
    );
    expect(
      salesSopCardPayloadIsConverted({'converted_project_id': 0}),
      isFalse,
    );
  });
}
