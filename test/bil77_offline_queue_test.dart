
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:buildAhome/app_navigator.dart';
import 'package:buildAhome/services/offline/offline_upload_models.dart';
import 'package:buildAhome/services/offline/offline_upload_queue.dart';
import 'package:buildAhome/services/offline/offline_upload_store.dart';
import 'package:buildAhome/services/offline/offline_upload_worker.dart';
import 'package:buildAhome/widgets/offline_upload_banner.dart';

OfflineStepRecord rec(
  String group,
  int index, {
  String user = 'u1',
  OfflineStep? step,
  int created = 1000,
}) {
  return OfflineStepRecord(
    id: group + '_' + index.toString(),
    groupId: group,
    stepIndex: index,
    userId: user,
    kind: 'test',
    title: 'Test ' + group,
    step: step ??
        OfflineStep(encoding: 'form', url: 'https://example.test/s' + index.toString()),
    status: OfflineStepStatus.waiting,
    attempts: 0,
    createdAt: created,
    updatedAt: created,
  );
}

void main() {
  setUpAll(() {
    sqfliteFfiInit();
  });

  group('store', () {
    test('memory store inserts, updates and deletes groups', () async {
      final store = MemoryOfflineUploadStore();
      await store.insertSteps([rec('g1', 0), rec('g1', 1), rec('g2', 0)]);
      expect((await store.allSteps()).length, 3);
      final s = (await store.allSteps()).firstWhere((r) => r.id == 'g1_1');
      s.status = OfflineStepStatus.failed;
      s.lastError = 'bad';
      await store.updateStep(s);
      final again = (await store.allSteps()).firstWhere((r) => r.id == 'g1_1');
      expect(again.status, OfflineStepStatus.failed);
      expect(again.lastError, 'bad');
      await store.deleteGroup('g1');
      final left = await store.allSteps();
      expect(left.length, 1);
      expect(left.first.groupId, 'g2');
    });

    test('sqflite store survives reopening (app restart)', () async {
      final dir = await Directory.systemTemp.createTemp('bil77_store');
      final path = dir.path + Platform.pathSeparator + 'q.db';
      var store = SqfliteOfflineUploadStore(
        factory: databaseFactoryFfi,
        pathProvider: () async => path,
      );
      final step = OfflineStep(
        encoding: 'multipart',
        url: 'https://example.test/upload',
        fields: {'note_id': '{{s0.note_id}}', 'api_token': kOfflineTokenPlaceholder},
        files: [OfflineFilePart(field: 'file', path: '/x/a.jpg', filename: 'a.jpg')],
        clientIdField: 'client_upload_id',
        clientId: 'cid1',
      );
      await store.insertSteps([rec('g1', 0), rec('g1', 1, step: step)]);
      await store.close();

      store = SqfliteOfflineUploadStore(
        factory: databaseFactoryFfi,
        pathProvider: () async => path,
      );
      final rows = await store.allSteps();
      expect(rows.length, 2);
      final second = rows.firstWhere((r) => r.stepIndex == 1);
      expect(second.step.fields['note_id'], '{{s0.note_id}}');
      expect(second.step.files.single.filename, 'a.jpg');
      expect(second.step.clientId, 'cid1');
      expect(second.status, OfflineStepStatus.waiting);
      await store.close();
      await dir.delete(recursive: true);
    });

    test('groups are ordered oldest first with steps in order', () async {
      final store = MemoryOfflineUploadStore();
      await store.insertSteps([
        rec('b', 1, created: 2000),
        rec('a', 0, created: 1000),
        rec('b', 0, created: 2000),
      ]);
      final groups = groupOfflineSteps(await store.allSteps());
      expect(groups.map((g) => g.groupId).toList(), ['a', 'b']);
      expect(groups[1].steps.map((s) => s.stepIndex).toList(), [0, 1]);
    });
  });

  group('worker', () {
    late MemoryOfflineUploadStore store;
    late List<OfflineHttpRequest> sent;
    late DateTime now;
    late List<Object> replies; // OfflineHttpResponse or exception

    OfflineUploadWorker worker({String user = 'u1'}) {
      return OfflineUploadWorker(
        store: store,
        credentials: () async => OfflineCredentials(userId: user, apiToken: 'tok'),
        fileExists: (p) async => !p.contains('missing'),
        clock: () => now,
        transport: (req) async {
          sent.add(req);
          final r = replies.isEmpty ? OfflineHttpResponse(200, '{"ok":true}') : replies.removeAt(0);
          if (r is OfflineHttpResponse) return r;
          throw r;
        },
      );
    }

    setUp(() {
      store = MemoryOfflineUploadStore();
      sent = [];
      replies = [];
      now = DateTime(2026, 12, 15, 10);
    });

    test('sends steps in order and carries results forward', () async {
      await store.insertSteps([
        rec('g', 0, step: OfflineStep(encoding: 'form', url: 'https://x/post', fields: {'api_token': '{{api_token}}'})),
        rec('g', 1,
            step: OfflineStep(
              encoding: 'multipart',
              url: 'https://x/file',
              fields: {'note_id': '{{s0.note_id}}'},
              clientIdField: 'client_upload_id',
              clientId: 'abc',
            )),
      ]);
      replies.add(OfflineHttpResponse(200, '{"message":"success","note_id":"77"}'));
      await worker().runOnce(force: true);
      expect(sent.length, 2);
      expect(sent[0].fields['api_token'], 'tok');
      expect(sent[1].fields['note_id'], '77');
      expect(sent[1].fields['client_upload_id'], 'abc');
      final rows = await store.allSteps();
      expect(rows.every((r) => r.status == OfflineStepStatus.uploaded), isTrue);
    });

    test('network error keeps step waiting with backoff, then retries', () async {
      await store.insertSteps([rec('g', 0), rec('g', 1)]);
      replies.add(const SocketException('offline'));
      await worker().runOnce(force: true);
      var rows = await store.allSteps();
      expect(rows[0].status, OfflineStepStatus.waiting);
      expect(rows[1].status, OfflineStepStatus.waiting);
      expect(sent.length, 1);
      expect(rows[0].nextAttemptAt, now.millisecondsSinceEpoch + 30000);
      // Not due yet without force.
      await worker().runOnce();
      expect(sent.length, 1);
      now = now.add(const Duration(seconds: 31));
      await worker().runOnce();
      rows = await store.allSteps();
      expect(rows.every((r) => r.status == OfflineStepStatus.uploaded), isTrue);
    });

    test('server rejection (4xx) marks failed with the reason', () async {
      await store.insertSteps([rec('g', 0), rec('g', 1)]);
      replies.add(OfflineHttpResponse(400, '{"success":false,"message":"File too large"}'));
      await worker().runOnce(force: true);
      final rows = await store.allSteps();
      expect(rows[0].status, OfflineStepStatus.failed);
      expect(rows[0].lastError, 'File too large');
      expect(rows[1].status, OfflineStepStatus.waiting);
      expect(groupOfflineSteps(rows).single.status, OfflineStepStatus.failed);
    });

    test('401 pauses for login and resumes after sign in', () async {
      await store.insertSteps([rec('g', 0)]);
      replies.add(OfflineHttpResponse(401, '{"message":"invalid token"}'));
      await worker().runOnce(force: true);
      var rows = await store.allSteps();
      expect(rows[0].status, OfflineStepStatus.waiting);
      expect(rows[0].lastError, kOfflinePausedLogin);
      await worker().runOnce(force: true);
      rows = await store.allSteps();
      expect(rows[0].status, OfflineStepStatus.uploaded);
    });

    test('other users queued uploads are not sent', () async {
      await store.insertSteps([rec('g', 0, user: 'other')]);
      await worker(user: 'u1').runOnce(force: true);
      expect(sent, isEmpty);
      await worker(user: 'other').runOnce(force: true);
      expect(sent.length, 1);
    });

    test('logged out sends nothing', () async {
      await store.insertSteps([rec('g', 0)]);
      final w = OfflineUploadWorker(
        store: store,
        credentials: () async => const OfflineCredentials(),
        fileExists: (p) async => true,
        transport: (req) async {
          sent.add(req);
          return OfflineHttpResponse(200, 'ok');
        },
      );
      await w.runOnce(force: true);
      expect(sent, isEmpty);
    });

    test('missing file marks failed', () async {
      await store.insertSteps([
        rec('g', 0,
            step: OfflineStep(
              encoding: 'multipart',
              url: 'https://x/u',
              files: [OfflineFilePart(field: 'file', path: '/missing.jpg')],
            )),
      ]);
      await worker().runOnce(force: true);
      final rows = await store.allSteps();
      expect(rows[0].status, OfflineStepStatus.failed);
      expect(sent, isEmpty);
    });

    test('5xx retries and fails after the attempt limit', () async {
      await store.insertSteps([rec('g', 0)]);
      for (var i = 0; i < 8; i++) {
        replies.add(OfflineHttpResponse(500, 'err'));
        await worker().runOnce(force: true);
      }
      final rows = await store.allSteps();
      expect(rows[0].status, OfflineStepStatus.failed);
    });

    test('chat upload result feeds url and filename to later steps', () async {
      final earlier = <int, Map<String, dynamic>>{
        0: {
          'json': jsonDecode('{"url":"/uploads/a.jpg","filename":"srv.jpg"}'),
          'filenames': ['a.jpg'],
        },
        1: {
          'json': jsonDecode('{"message":{"id":55}}'),
        },
      };
      const creds = OfflineCredentials(userId: 'u1', apiToken: 't');
      expect(resolvePlaceholders('{{s0.\$chat_url}}', earlier, creds), '/uploads/a.jpg');
      expect(resolvePlaceholders('{{s0.\$chat_filename}}', earlier, creds), 'srv.jpg');
      expect(resolvePlaceholders('/messages/{{s1.\$msg_id}}/attachments', earlier, creds),
          '/messages/55/attachments');
    });

    test('backoff grows and caps at 15 minutes', () {
      expect(OfflineUploadWorker.backoff(1), const Duration(seconds: 30));
      expect(OfflineUploadWorker.backoff(2), const Duration(minutes: 1));
      expect(OfflineUploadWorker.backoff(20), const Duration(minutes: 15));
    });
  });

  group('queue integration and banner', () {
    late Directory tempRoot;
    late MemoryOfflineUploadStore memStore;
    late bool fakeOffline;

    setUp(() async {
      tempRoot = await Directory.systemTemp.createTemp('bil77_q_int');
      memStore = MemoryOfflineUploadStore();
      fakeOffline = false;
      OfflineUploads.instance.debugStore = memStore;
      OfflineUploads.instance.debugCredentials = () async =>
          const OfflineCredentials(userId: 'u42', apiToken: 'tok42');
      OfflineUploads.instance.debugStorageDir = () async => tempRoot;
      OfflineUploads.instance.debugOnlineCheck = () async => !fakeOffline;
      OfflineUploads.instance.debugHttpClient =
          () => _FakeHttpClient(offline: () => fakeOffline);
      await OfflineUploads.instance.refresh();
    });

    tearDown(() async {
      OfflineUploads.instance.debugStore = null;
      OfflineUploads.instance.debugCredentials = null;
      OfflineUploads.instance.debugStorageDir = null;
      OfflineUploads.instance.debugOnlineCheck = null;
      OfflineUploads.instance.debugHttpClient = null;
      await OfflineUploads.instance.refresh();
      if (await tempRoot.exists()) {
        await tempRoot.delete(recursive: true);
      }
    });

    test('enqueue creates distinct step IDs, directories and file copies across groups',
        () async {
      fakeOffline = true;
      final srcDir = await Directory.systemTemp.createTemp('bil77_src');
      try {
        final f1 = File('${srcDir.path}${Platform.pathSeparator}first.jpg')
          ..writeAsStringSync('one');
        final f2 = File('${srcDir.path}${Platform.pathSeparator}second.jpg')
          ..writeAsStringSync('two');

        final g1 = await OfflineUploads.instance.enqueue(
          kind: 'dpr',
          title: 'First',
          steps: [
            OfflineStep(
              encoding: 'multipart',
              url: 'https://example.test/img',
              files: [OfflineFilePart(field: 'image', path: f1.path)],
            ),
            OfflineStep(
              encoding: 'form',
              url: 'https://example.test/save',
              fields: {'image': '{{s0.\$filename.0}}'},
            ),
          ],
        );
        final g2 = await OfflineUploads.instance.enqueue(
          kind: 'dpr',
          title: 'Second',
          steps: [
            OfflineStep(
              encoding: 'multipart',
              url: 'https://example.test/img',
              files: [OfflineFilePart(field: 'image', path: f2.path)],
            ),
          ],
        );

        expect(g1, isNot(equals(g2)));
        final rows = await memStore.allSteps();
        expect(rows.length, 3);
        expect(rows.map((r) => r.id).toSet(), {'${g1}_0', '${g1}_1', '${g2}_0'});

        final g1Step0 = rows.firstWhere((r) => r.id == '${g1}_0');
        final g2Step0 = rows.firstWhere((r) => r.id == '${g2}_0');
        final path1 = g1Step0.step.files.single.path;
        final path2 = g2Step0.step.files.single.path;
        expect(path1, contains('${Platform.pathSeparator}$g1${Platform.pathSeparator}s0_0_first.jpg'));
        expect(path2, contains('${Platform.pathSeparator}$g2${Platform.pathSeparator}s0_0_second.jpg'));
        expect(path1, isNot(contains(r'$groupId')));
        expect(path1, isNot(contains(r'$name')));
        expect(await File(path1).exists(), isTrue);
        expect(await File(path2).exists(), isTrue);
      } finally {
        await srcDir.delete(recursive: true);
      }
    });

    test('discardGroup deletes only target group files and leaves others intact',
        () async {
      final srcDir = await Directory.systemTemp.createTemp('bil77_disc');
      try {
        final f1 = File('${srcDir.path}${Platform.pathSeparator}a.jpg')
          ..writeAsStringSync('aaa');
        final f2 = File('${srcDir.path}${Platform.pathSeparator}b.jpg')
          ..writeAsStringSync('bbb');

        final g1 = await OfflineUploads.instance.enqueue(
          kind: 'note',
          title: 'Group 1',
          steps: [
            OfflineStep(
              encoding: 'multipart',
              url: 'https://example.test/u',
              files: [OfflineFilePart(field: 'file', path: f1.path)],
            ),
          ],
        );
        final g2 = await OfflineUploads.instance.enqueue(
          kind: 'note',
          title: 'Group 2',
          steps: [
            OfflineStep(
              encoding: 'multipart',
              url: 'https://example.test/u',
              files: [OfflineFilePart(field: 'file', path: f2.path)],
            ),
          ],
        );

        await OfflineUploads.instance.discardGroup(g1);
        final rows = await memStore.allSteps();
        expect(rows.map((r) => r.groupId).toList(), [g2]);
        expect(
          await Directory('${tempRoot.path}${Platform.pathSeparator}$g1').exists(),
          isFalse,
        );
        expect(
          await File(rows.single.step.files.single.path).exists(),
          isTrue,
        );
      } finally {
        await srcDir.delete(recursive: true);
      }
    });

    test('completing upload cleans up copied files on disk', () async {
      final srcDir = await Directory.systemTemp.createTemp('bil77_clean');
      try {
        final f = File('${srcDir.path}${Platform.pathSeparator}photo.jpg')
          ..writeAsStringSync('data');
        final g = await OfflineUploads.instance.enqueue(
          kind: 'site_visit_report',
          title: 'Report',
          steps: [
            OfflineStep(
              encoding: 'multipart',
              url: 'https://example.test/svr',
              files: [OfflineFilePart(field: 'attachment', path: f.path)],
            ),
          ],
        );
        final copiedPath =
            (await memStore.allSteps()).single.step.files.single.path;
        expect(await File(copiedPath).exists(), isTrue);

        await OfflineUploads.instance.kick(force: true);
        final rows = await memStore.allSteps();
        expect(rows.single.status, OfflineStepStatus.uploaded);
        expect(await File(copiedPath).exists(), isFalse);
        expect(
          await Directory('${tempRoot.path}${Platform.pathSeparator}$g').exists(),
          isFalse,
        );
      } finally {
        await srcDir.delete(recursive: true);
      }
    });

    test('clearUploaded removes uploaded groups and keeps waiting/failed groups',
        () async {
      await memStore.insertSteps([
        rec('up1', 0, user: 'u42')..status = OfflineStepStatus.uploaded,
        rec('wait1', 0, user: 'u42')..status = OfflineStepStatus.waiting,
        rec('fail1', 0, user: 'u42')..status = OfflineStepStatus.failed,
      ]);
      await OfflineUploads.instance.refresh();
      expect(OfflineUploads.instance.groups.length, 3);

      await OfflineUploads.instance.clearUploaded();
      final left = OfflineUploads.instance.groups.map((g) => g.groupId).toSet();
      expect(left, {'wait1', 'fail1'});
    });

    testWidgets(
        'banner pill inside MaterialApp.builder opens bottom sheet and dismisses uploaded pill',
        (tester) async {
      await memStore.insertSteps([
        rec('w1', 0, user: 'u42')..status = OfflineStepStatus.waiting,
      ]);
      await OfflineUploads.instance.refresh();

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: globalNavigatorKey,
          builder: (context, child) => OfflineUploadBannerHost(
            child: child ?? const SizedBox.shrink(),
          ),
          home: const Scaffold(body: Center(child: Text('Home'))),
        ),
      );
      await tester.pump();

      expect(find.text('1 waiting to upload'), findsOneWidget);
      await tester.tap(find.text('1 waiting to upload'));
      await tester.pumpAndSettle();

      expect(find.text('Uploads saved on this phone'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();

      // Switch to uploaded-only and verify close icon dismisses the pill.
      await memStore.deleteGroup('w1');
      await memStore.insertSteps([
        rec('done1', 0, user: 'u42')..status = OfflineStepStatus.uploaded,
      ]);
      await OfflineUploads.instance.refresh();
      await tester.pump();

      expect(find.text('1 uploaded'), findsOneWidget);
      await tester.tap(find.byIcon(Icons.close));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.text('1 uploaded'), findsNothing);
    });
  });
}

class _FakeHttpClient extends http.BaseClient {
  _FakeHttpClient({required this.offline});
  final bool Function() offline;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    if (offline()) {
      throw const SocketException('offline');
    }
    return http.StreamedResponse(
      Stream<List<int>>.fromIterable([utf8.encode('{"success":true}')]),
      200,
    );
  }
}
