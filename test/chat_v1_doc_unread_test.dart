import 'package:buildAhome/chat_v1/chat_v1_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DOC request reads server unread state and unread message count', () {
    final doc = ChatV1DocRequest.fromJson({
      'id': 12,
      'description': 'First floor changes',
      'created_by_name': 'Client',
      'created_at': '2026-12-09T10:00:00Z',
      'updated_at': '2026-12-09T10:00:00Z',
      'unread': true,
      'unread_count': 3,
    });

    expect(doc.unread, isTrue);
    expect(doc.unreadCount, 3);
  });

  test('read DOC request contributes zero unread messages', () {
    final doc = ChatV1DocRequest.fromJson({
      'id': 13,
      'description': 'Already reviewed',
      'created_by_name': 'Client',
      'created_at': '2026-12-09T10:00:00Z',
      'updated_at': '2026-12-09T10:00:00Z',
      'unread': false,
      'unread_count': 0,
    });

    expect(doc.unread, isFalse);
    expect(doc.unreadCount, 0);
  });
}
