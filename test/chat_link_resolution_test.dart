import 'package:buildahome/chat_v1/chat_v1_utils.dart';
import 'package:buildahome/widgets/open_shared_document.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('resolveMediaUrl preserves external links case-insensitively and unwraps office prefix', () {
    expect(
      ChatV1Utils.resolveMediaUrl('Https://meet.google.com/qnd-ghyv-hoh'),
      'https://meet.google.com/qnd-ghyv-hoh',
    );
    expect(
      ChatV1Utils.resolveMediaUrl('HTTPS://MEET.GOOGLE.COM/abc-defg-hij'),
      'https://MEET.GOOGLE.COM/abc-defg-hij',
    );
    expect(
      ChatV1Utils.resolveMediaUrl('meet.google.com/qnd-ghyv-hoh'),
      'https://meet.google.com/qnd-ghyv-hoh',
    );
    expect(
      ChatV1Utils.resolveMediaUrl('www.google.com/test'),
      'https://www.google.com/test',
    );
    expect(
      ChatV1Utils.resolveMediaUrl('https://office.buildahome.in/Https://meet.google.com/qnd-ghyv-hoh'),
      'https://meet.google.com/qnd-ghyv-hoh',
    );
    expect(
      ChatV1Utils.resolveMediaUrl('/files/chat/pic.jpg'),
      'https://office.buildahome.in/files/chat/pic.jpg',
    );
  });

  test('splitPlainTextLinks detects Https, meet.google.com, and www links cleanly', () {
    final pieces = splitPlainTextLinks('Join Https://meet.google.com/qnd-ghyv-hoh, or meet.google.com/abc-defg-hij now');
    final links = pieces.where((p) => p.isLink).map((p) => p.text).toList();
    expect(links, [
      'Https://meet.google.com/qnd-ghyv-hoh',
      'meet.google.com/abc-defg-hij',
    ]);
  });

  test('planSharedDocumentOpen opens external meet/web links outside app viewer', () {
    final p1 = planSharedDocumentOpen(url: 'Https://meet.google.com/qnd-ghyv-hoh');
    expect(p1.url, 'https://meet.google.com/qnd-ghyv-hoh');
    expect(p1.inApp, isFalse);

    final p2 = planSharedDocumentOpen(url: 'meet.google.com/qnd-ghyv-hoh');
    expect(p2.url, 'https://meet.google.com/qnd-ghyv-hoh');
    expect(p2.inApp, isFalse);

    final p3 = planSharedDocumentOpen(url: 'https://office.buildahome.in/Https://meet.google.com/qnd-ghyv-hoh');
    expect(p3.url, 'https://meet.google.com/qnd-ghyv-hoh');
    expect(p3.inApp, isFalse);

    final p4 = planSharedDocumentOpen(url: '/files/chat/pic.jpg');
    expect(p4.url, 'https://office.buildahome.in/files/chat/pic.jpg');
    expect(p4.inApp, isTrue);
  });
}
