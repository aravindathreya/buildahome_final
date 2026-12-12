import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:buildAhome/chat_v1/chat_v1_api.dart';
import 'package:buildAhome/chat_v1/chat_v1_controller.dart';
import 'package:buildAhome/chat_v1/chat_v1_models.dart';
import 'package:buildAhome/chat_v1/chat_v1_socket.dart';
import 'package:buildAhome/chat_v1/chat_v1_theme.dart';
import 'package:buildAhome/chat_v1/screens/chat_v1_conversation_screen.dart';

import 'chat_v1_socket_recovery_test.dart' show FakeSocket;

class _ReadApi extends ChatV1Api {
  final List<String?> readUpTo = [];

  _ReadApi() : super.forTesting();

  @override
  Future<List<Map<String, dynamic>>> listMessages(
    String conversationId, {
    int pageSize = 50,
    String? beforeId,
    String? afterId,
    bool includeExtras = true,
  }) async =>
      [];

  @override
  Future<Map<String, dynamic>> getConversation(String conversationId) async =>
      {'id': 1};

  @override
  Future<List<Map<String, dynamic>>> listMentionParticipants(
          String conversationId) async =>
      [];

  @override
  Future<void> markConversationRead(String conversationId,
      {String? upToMessageId}) async {
    readUpTo.add(upToMessageId);
  }
}

Map<String, dynamic> _row(int id, int sender) => {
      'id': id,
      'conversation_id': 1,
      'sender_id': sender,
      'sender_name': sender == 7 ? 'Priya Rao' : 'Aravind',
      'body': 'hello $id',
      'created_at': DateTime.utc(2026, 10, 5, 6, 30)
          .add(Duration(seconds: id))
          .toIso8601String(),
    };

void main() {
  testWidgets(
      'message from someone else while chat is open is marked read on the server',
      (tester) async {
    final api = _ReadApi();
    final raw = FakeSocket();
    final socket = ChatV1Socket.forTesting(
        socket: raw, tokenProvider: () async => 'offline-test-token');
    final ctrl = ChatV1Controller.instance;
    final oldId = ctrl.currentUserId;
    final oldName = ctrl.currentUserName;
    final oldCache = ctrl.cachedMessages('1');
    ctrl.currentUserId = '7';
    ctrl.currentUserName = 'Priya Rao';
    ctrl.putCachedMessages('1', []);
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      socket.disconnect();
      ctrl.currentUserId = oldId;
      ctrl.currentUserName = oldName;
      ctrl.putCachedMessages('1', oldCache ?? []);
    });
    await tester.pumpWidget(MaterialApp(
      theme: ChatV1Theme.data(dark: true),
      home: ChatV1ConversationScreen.forTesting(
        meta: const ChatV1ConvMeta(
          id: '1',
          title: 'General',
          subtitle: 'Project channel',
          icon: Icons.tag,
          accent: ChatV1Theme.accent,
          members: [],
          description: 'General project discussion',
        ),
        onOpenInfo: () {},
        api: api,
        socket: socket,
      ),
    ));
    await tester.pump();
    await tester.pump();
    await tester.pumpAndSettle();
    final before = api.readUpTo.length;

    void emit(int id, int sender) => raw.onevent({
          'data': [
            'message_created',
            {'conversation_id': 1, 'message': _row(id, sender)}
          ]
        });

    // My own message: nothing to mark.
    emit(20, 7);
    await tester.pumpAndSettle();
    expect(api.readUpTo.length, before);

    // A web read updates the sender's already-open phone in real time.
    raw.onevent({
      'data': [
        'message_read',
        {
          'conversation_id': 1,
          'message_id': 20,
          'user_id': 2,
          'read_at': '2026-10-05T12:00:00',
          'newly_marked': true,
        }
      ]
    });
    await tester.pumpAndSettle();
    var cachedOwn = ctrl.cachedMessages('1')!.singleWhere((m) => m.id == '20');
    expect(cachedOwn.read, isTrue);
    expect(cachedOwn.readSummary.readCount, 1);
    expect(cachedOwn.readSummary.reads.single['user_id'], '2');

    // Whole-conversation web reads include exact newly-read message IDs.
    emit(25, 7);
    await tester.pumpAndSettle();
    raw.onevent({
      'data': [
        'conversation_read',
        {
          'conversation_id': 1,
          'user_id': 3,
          'last_read_at': '2026-10-05T12:01:00',
          'read_message_ids': [25],
        }
      ]
    });
    await tester.pumpAndSettle();
    cachedOwn = ctrl.cachedMessages('1')!.singleWhere((m) => m.id == '25');
    expect(cachedOwn.readSummary.readCount, 1);
    expect(cachedOwn.readSummary.reads.single['user_id'], '3');

    // Someone else's message while open: read on the server, up to that id.
    emit(21, 2);
    await tester.pumpAndSettle();
    expect(api.readUpTo.length, before + 1);
    expect(api.readUpTo.last, '21');

    // A burst never loses the newest id.
    emit(22, 2);
    emit(23, 2);
    emit(24, 2);
    await tester.pumpAndSettle();
    expect(api.readUpTo.last, '24');
    expect(tester.takeException(), isNull);
  });
}
