import 'dart:io';

import 'package:buildAhome/chat_v1/chat_v1_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('DOC channel badge equals the DOC total, never server + DOC (8 not 16)', () {
    expect(
      resolveDocChannelUnread(
        serverChannelUnread: 8,
        docsUnreadTotal: 8,
        docsLoaded: true,
      ),
      8,
    );
  });

  test('repeated refreshes are idempotent', () {
    var badge = 8; // value from the conversation list
    for (var i = 0; i < 5; i++) {
      badge = resolveDocChannelUnread(
        serverChannelUnread: badge,
        docsUnreadTotal: 8,
        docsLoaded: true,
      );
    }
    expect(badge, 8);
  });

  test('badge drops after the DOC thread is read', () {
    expect(
      resolveDocChannelUnread(
        serverChannelUnread: 8,
        docsUnreadTotal: 5,
        docsLoaded: true,
      ),
      5,
    );
  });

  test('keeps the server value when the DOC list did not load', () {
    expect(
      resolveDocChannelUnread(
        serverChannelUnread: 8,
        docsUnreadTotal: 0,
        docsLoaded: false,
      ),
      8,
    );
  });

  test('never negative', () {
    expect(
      resolveDocChannelUnread(
        serverChannelUnread: -3,
        docsUnreadTotal: 0,
        docsLoaded: false,
      ),
      0,
    );
  });

  test('controller no longer adds a DOC delta onto the channel badge', () {
    final src = File('lib/chat_v1/chat_v1_controller.dart').readAsStringSync();
    expect(src.contains('item.unread + unreadDelta'), isFalse);
    expect(src.contains('resolveDocChannelUnread('), isTrue);
  });
}
