import 'package:flutter_test/flutter_test.dart';

import 'package:buildAhome/chat_v1/chat_v1_importance.dart';

void main() {
  test('Forwarded caption is parsed and stripped from the visible text', () {
    final p = ChatV1Importance.parse('Forwarded \u00b7 Asha Rao\nslab done');
    expect(p.kind, 'forwarded');
    expect(p.by, 'Asha Rao');
    expect(p.body, 'slab done');
  });

  test('Attachment-only forward has an empty body', () {
    final p = ChatV1Importance.parse('Forwarded \u00b7 Asha Rao');
    expect(p.kind, 'forwarded');
    expect(p.body, '');
  });

  test('Normal text and the older captions are unchanged', () {
    expect(ChatV1Importance.parse('Forwarded the drawing').kind, '');
    expect(ChatV1Importance.parse('Marked as important \u00b7 Ravi\nx').kind,
        'marked');
    expect(ChatV1Importance.parse('Shared from General \u00b7 Ravi\nx').kind,
        'shared');
  });
}