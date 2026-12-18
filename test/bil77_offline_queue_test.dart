
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:buildAhome/app_navigator.dart';
import 'package:buildAhome/models/approved_po.dart';
import 'package:buildAhome/models/multi_material_site_proof.dart';
import 'package:buildAhome/services/multi_material_site_proof_service.dart';
import 'package:buildAhome/services/offline/offline_chat_steps.dart';
import 'package:buildAhome/services/offline/offline_upload_background.dart';
import 'package:buildAhome/services/offline/offline_upload_navigator.dart';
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
      await OfflineUploads.instance.isOnline();
      await OfflineUploads.instance.refresh();
    });

    tearDown(() async {
      OfflineBackgroundScheduler.debugSchedule = null;
      OfflineBackgroundScheduler.debugCancel = null;
      OfflineBackgroundScheduler.debugIsBackgroundRunning = null;
      OfflineUploadNavigator.debugOpenHandler = null;
      OfflineUploadNavigator.resetDebounce();
      OfflineUploadBannerHost.debugResetAuthSuppression();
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
        'banner pill inside MaterialApp.builder never shows lower popup and dismisses uploaded pill',
        (tester) async {
      fakeOffline = true;
      await OfflineUploads.instance.isOnline();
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

      expect(find.text('1 waiting for network'), findsOneWidget);
      await tester.tap(find.text('1 waiting for network'));
      await tester.pumpAndSettle();
      expect(find.text('Uploads saved on this phone'), findsNothing);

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

    test('enqueueing while offline does not burn an attempt or set backoff',
        () async {
      fakeOffline = true;
      await OfflineUploads.instance.enqueue(
        kind: 'chat_message',
        title: 'Chat file',
        steps: [
          OfflineStep(encoding: 'json', url: 'https://example.test/chat'),
        ],
      );
      final rows = await memStore.allSteps();
      expect(rows.length, 1);
      expect(rows.single.status, OfflineStepStatus.waiting);
      expect(rows.single.attempts, 0);
      expect(rows.single.nextAttemptAt, 0);
    });

    testWidgets(
        'pausedForLogin shows Sign in pill, hides when logged out, and tapping waiting chip forces upload without lower popup',
        (tester) async {
      await memStore.insertSteps([
        rec('auth1', 0, user: 'u42')
          ..status = OfflineStepStatus.waiting
          ..lastError = kOfflinePausedLogin,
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
      expect(find.text('Sign in to resume uploads'), findsOneWidget);

      // Logged out (Login screen) hides banner completely so nothing overlaps Login.
      OfflineUploads.instance.debugCredentials = () async =>
          const OfflineCredentials();
      await OfflineUploads.instance.refresh();
      await tester.pump();
      expect(find.text('Sign in to resume uploads'), findsNothing);

      // Restore signed-in user and replace with a waiting step in backoff.
      OfflineUploads.instance.debugCredentials = () async =>
          const OfflineCredentials(userId: 'u42', apiToken: 'tok42');
      await memStore.deleteGroup('auth1');
      await memStore.insertSteps([
        rec('w_backoff', 0, user: 'u42')
          ..status = OfflineStepStatus.waiting
          ..nextAttemptAt =
              DateTime.now().add(const Duration(minutes: 10)).millisecondsSinceEpoch,
      ]);
      await OfflineUploads.instance.refresh();
      await tester.pump();

      expect(find.text('1 waiting to upload'), findsOneWidget);
      await tester.tap(find.text('1 waiting to upload'));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      expect(find.text('Uploads saved on this phone'), findsNothing);
      final rows = await memStore.allSteps();
      expect(rows.single.status, OfflineStepStatus.uploaded);
    });

    test('enqueue offline schedules background drain and completion cancels it',
        () async {
      var scheduledCalls = 0;
      var cancelCalls = 0;
      OfflineBackgroundScheduler.debugSchedule = () async {
        scheduledCalls += 1;
      };
      OfflineBackgroundScheduler.debugCancel = () async {
        cancelCalls += 1;
      };

      fakeOffline = true;
      await OfflineUploads.instance.enqueue(
        kind: 'dpr',
        title: 'Offline photo',
        steps: [
          OfflineStep(encoding: 'form', url: 'https://example.test/dpr'),
        ],
      );
      expect(scheduledCalls, 1);

      fakeOffline = false;
      await OfflineUploads.instance.kick(force: true);
      expect(cancelCalls, greaterThanOrEqualTo(1));
      final rows = await memStore.allSteps();
      expect(rows.single.status, OfflineStepStatus.uploaded);
    });

    test('runBackgroundPass drains waiting uploads, cleans files and reports done or retry',
        () async {
      final srcDir = await Directory.systemTemp.createTemp('bil77_bg_pass');
      try {
        final f = File('${srcDir.path}${Platform.pathSeparator}site.jpg')
          ..writeAsStringSync('img');

        fakeOffline = true;
        final gid = await OfflineUploads.instance.enqueue(
          kind: 'site_visit_report',
          title: 'Site photo',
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

        // Still offline -> returns retry and keeps waiting file intact.
        expect(await OfflineUploads.instance.runBackgroundPass(), 'retry');
        expect((await memStore.allSteps()).single.status,
            OfflineStepStatus.waiting);
        expect(await File(copiedPath).exists(), isTrue);

        // Network returns while closed -> returns done, uploads and deletes copy.
        fakeOffline = false;
        expect(await OfflineUploads.instance.runBackgroundPass(), 'done');
        final rows = await memStore.allSteps();
        expect(rows.single.status, OfflineStepStatus.uploaded);
        expect(await File(copiedPath).exists(), isFalse);
        expect(
          await Directory('${tempRoot.path}${Platform.pathSeparator}$gid')
              .exists(),
          isFalse,
        );
      } finally {
        await srcDir.delete(recursive: true);
      }
    });

    test('kick skips overlapping run when background worker is already running',
        () async {
      OfflineBackgroundScheduler.debugIsBackgroundRunning = () async => true;
      await memStore.insertSteps([
        rec('bg_active', 0, user: 'u42')..status = OfflineStepStatus.waiting,
      ]);

      await OfflineUploads.instance.kick(force: true);
      final rows = await memStore.allSteps();
      expect(rows.single.status, OfflineStepStatus.waiting);
      expect(rows.single.attempts, 0);
    });

    test('OfflineUploadNavigator.resolve extracts task, chat, indent and ignores generic test',
        () {
      final wfGroup = OfflineGroup([
        OfflineStepRecord(
          id: 'wf_0',
          groupId: 'wf',
          stepIndex: 0,
          userId: 'u42',
          kind: 'workflow_upload',
          title: 'Slab pour proof',
          step: OfflineStep(
            encoding: 'multipart',
            url: 'https://office.buildahome.in/API/upload_task_proof',
            nav: const {'task_id': 'wf_42', 'project_id': '10'},
          ),
          status: OfflineStepStatus.waiting,
          attempts: 0,
          createdAt: 1000,
          updatedAt: 1000,
        ),
      ]);
      final wfTarget = OfflineUploadNavigator.resolve(wfGroup);
      expect(wfTarget.kind, OfflineUploadNavKind.task);
      expect(wfTarget.taskId, 'wf_42');
      expect(wfTarget.projectId, '10');

      final mmGroup = OfflineGroup([
        OfflineStepRecord(
          id: 'mm_0',
          groupId: 'mm',
          stepIndex: 0,
          userId: 'u42',
          kind: 'multi_material_site_proof',
          title: 'Site proof',
          step: OfflineStep(
            encoding: 'multipart',
            url: 'https://office.buildahome.in/API/workflow/item-runs/77/site-proof',
          ),
          status: OfflineStepStatus.waiting,
          attempts: 0,
          createdAt: 1000,
          updatedAt: 1000,
        ),
      ]);
      final mmTarget = OfflineUploadNavigator.resolve(mmGroup);
      expect(mmTarget.kind, OfflineUploadNavKind.task);
      expect(mmTarget.taskId, '77');

      final chatGroup = OfflineGroup([
        OfflineStepRecord(
          id: 'ch_0',
          groupId: 'ch',
          stepIndex: 0,
          userId: 'u42',
          kind: 'chat_message',
          title: 'Chat file',
          step: OfflineStep(
            encoding: 'json',
            url: 'https://office.buildahome.in/api/chat/conversations/99/messages',
          ),
          status: OfflineStepStatus.uploaded,
          attempts: 1,
          createdAt: 1000,
          updatedAt: 1000,
        ),
      ]);
      final chatTarget = OfflineUploadNavigator.resolve(chatGroup);
      expect(chatTarget.kind, OfflineUploadNavKind.chat);
      expect(chatTarget.conversationId, '99');

      final indGroup = OfflineGroup([
        OfflineStepRecord(
          id: 'in_0',
          groupId: 'in',
          stepIndex: 0,
          userId: 'u42',
          kind: 'indent_file',
          title: 'Indent file',
          step: OfflineStep(
            encoding: 'multipart',
            url: 'https://office.buildahome.in/API/indent_file_uplpoad',
            fields: const {'indent_id': '55'},
          ),
          status: OfflineStepStatus.waiting,
          attempts: 0,
          createdAt: 1000,
          updatedAt: 1000,
        ),
      ]);
      final indTarget = OfflineUploadNavigator.resolve(indGroup);
      expect(indTarget.kind, OfflineUploadNavKind.indent);
      expect(indTarget.indentId, '55');

      final testGroup = OfflineGroup([rec('t', 0, user: 'u42')]);
      expect(OfflineUploadNavigator.resolve(testGroup).isValid, isFalse);
    });

    testWidgets(
        'tapping pending, green completed, failed or multi-item chips opens target task/screen',
        (tester) async {
      final opened = <OfflineGroup>[];
      OfflineUploadNavigator.debugOpenHandler = (context, group) async {
        opened.add(group);
        return true;
      };

      OfflineStepRecord wfRec(String id, OfflineStepStatus st, {String title = 'Pour proof'}) =>
          OfflineStepRecord(
            id: '${id}_0',
            groupId: id,
            stepIndex: 0,
            userId: 'u42',
            kind: 'workflow_upload',
            title: title,
            step: OfflineStep(
              encoding: 'multipart',
              url: 'https://office.buildahome.in/API/workflow/item-runs/77/upload',
              nav: const {'task_id': '77', 'project_id': '10'},
            ),
            status: st,
            attempts: 0,
            createdAt: 1000,
            updatedAt: 1000,
          );

      // 1. Single pending item -> direct tap navigates to that task.
      await memStore.insertSteps([wfRec('g_wait', OfflineStepStatus.waiting)]);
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
      await tester.tap(find.text('1 waiting to upload'));
      await tester.pump();
      expect(opened.map((g) => g.groupId).toList(), ['g_wait']);

      // 2. Single green completed item -> direct tap ALSO navigates to that task,
      // and rapid repeat taps are debounced to a single navigation,
      // while the X icon still clears completed.
      OfflineUploadNavigator.resetDebounce();
      opened.clear();
      await memStore.deleteGroup('g_wait');
      await memStore.insertSteps([wfRec('g_done', OfflineStepStatus.uploaded)]);
      await OfflineUploads.instance.refresh();
      await tester.pump();

      await tester.tap(find.text('1 uploaded'));
      await tester.tap(find.text('1 uploaded'));
      await tester.tap(find.text('1 uploaded'));
      await tester.pump();
      expect(opened.map((g) => g.groupId).toList(), ['g_done']);

      await tester.tap(find.byIcon(Icons.close));
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();
      expect(find.text('1 uploaded'), findsNothing);

      // 3. Single red failed item -> direct tap navigates to that task.
      OfflineUploadNavigator.resetDebounce();
      opened.clear();
      await memStore.insertSteps([wfRec('g_fail', OfflineStepStatus.failed)]);
      await OfflineUploads.instance.refresh();
      await tester.pump();

      await tester.tap(find.text('1 upload failed – tap to retry'));
      await tester.pump();
      expect(opened.map((g) => g.groupId).toList(), ['g_fail']);

      // 4. Multiple items (pending + completed) -> tapping chip goes directly
      // to highest-priority navigable item with NO lower popup.
      OfflineUploadNavigator.resetDebounce();
      opened.clear();
      await memStore.deleteGroup('g_fail');
      await memStore.insertSteps([
        wfRec('g_multi_wait', OfflineStepStatus.waiting, title: 'Pending task'),
        wfRec('g_multi_done', OfflineStepStatus.uploaded, title: 'Completed task'),
      ]);
      await OfflineUploads.instance.refresh();
      await tester.pump();

      await tester.tap(find.text('1 waiting to upload'));
      await tester.pumpAndSettle();
      expect(find.text('Uploads saved on this phone'), findsNothing);
      expect(opened.map((g) => g.groupId).toList(), ['g_multi_wait']);
    });

    test('MultiMaterialSiteProofService builds offline fallback and queues full 5-step submit',
        () async {
      const po = ApprovedPo(
        indentId: 101,
        projectId: 10,
        projectName: 'Oakwood',
        projectNumber: 'PRJ-10',
        poNumber: 'PO-101',
        material: 'Cement',
        quantity: '50',
        unit: 'Bags',
        purpose: 'Slab',
        createdByName: 'Buyer',
        createdAt: '2026-12-15',
        billed: 0,
        status: 'approved_by_ph',
        statusLabel: 'Approved',
        vendorName: 'Vendor',
        hasPoDocument: false,
      );
      final fromPo = MultiMaterialSiteProofService.buildOfflineFallbackSession(
        indentId: '101',
        itemRunId: '555',
        task: const {'id': '900'},
        approvedPo: po,
      );
      expect(fromPo, isNotNull);
      expect(fromPo!.itemRunId, 555);
      expect(fromPo.materials.single.materialKey, '0|cement|bags');

      final fromTask = MultiMaterialSiteProofService.buildOfflineFallbackSession(
        indentId: '102',
        itemRunId: '',
        task: const {
          'id': '901',
          'workflow_item_run_id': '556',
          'spawn_meta': {'material': 'Steel', 'quantity': '2', 'unit': 'MT'},
        },
      );
      expect(fromTask, isNotNull);
      expect(fromTask!.itemRunId, 556);
      expect(fromTask.materials.single.materialKey, '0|steel|mt');

      final srcDir = await Directory.systemTemp.createTemp('bil77_mm_full');
      try {
        final deliv = File('${srcDir.path}${Platform.pathSeparator}deliv.jpg')
          ..writeAsStringSync('d');
        final veh = File('${srcDir.path}${Platform.pathSeparator}veh.jpg')
          ..writeAsStringSync('v');

        fakeOffline = true;
        final gid = await MultiMaterialSiteProofService.instance
            .enqueueFullOfflineSubmit(
          itemRunId: '555',
          title: 'Site proof · PO-101',
          materials: const [
            OfflineMaterialEntry(
              materialKey: '0|cement|bags',
              quantityReceivedToday: '25',
            ),
          ],
          commonFields: MultiMaterialCommonFields.fromJson(const {
            'measurement': '100',
            'measurement_unit': '100 SFT',
            'vehicle_number': 'KA01AB1234',
            'vehicle_type': 'Truck',
          }),
          deliveryFiles: [deliv],
          vehicleFiles: [veh],
          nav: const {'task_id': '900', 'item_run_id': '555', 'project_id': '10'},
        );
        final queued = (await memStore.allSteps())
            .where((r) => r.groupId == gid)
            .toList()
          ..sort((a, b) => a.stepIndex.compareTo(b.stepIndex));
        expect(queued.length, 5);
        expect(queued.map((r) => r.step.url).toList(), [
          endsWith('/site_proof/multi_material/555/material'),
          endsWith('/site_proof/multi_material/555/common'),
          endsWith('/site_proof/multi_material/555/common/upload'),
          endsWith('/site_proof/multi_material/555/vehicle/upload'),
          endsWith('/site_proof/multi_material/555/submit'),
        ]);

        fakeOffline = false;
        await OfflineUploads.instance.kick(force: true);
        final after = await memStore.allSteps();
        expect(after.every((r) => r.status == OfflineStepStatus.uploaded), isTrue);
      } finally {
        await srcDir.delete(recursive: true);
      }
    });

    testWidgets(
        'text-only chat message, chat edit, and task upload combine into 2 and 3 waiting for network',
        (tester) async {
      OfflineBackgroundScheduler.debugSchedule = () async {};
      OfflineBackgroundScheduler.debugCancel = () async {};
      OfflineBackgroundScheduler.debugIsBackgroundRunning = () async => false;
      fakeOffline = true;

      final textSteps = await buildChatMessageSteps(
        conversationId: 'c_42',
        body: 'Hello site team',
        files: const [],
      );
      expect(textSteps.length, 1);
      expect(textSteps.single.method, 'POST');
      expect(
        textSteps.single.url,
        contains('/api/v1/chat/conversations/c_42/messages'),
      );
      expect(textSteps.single.clientIdField, 'client_message_id');

      final editStep = buildChatEditMessageStep(
        messageId: 'm9',
        body: 'updated',
      );
      expect(editStep.method, 'PATCH');
      expect(editStep.url, contains('/api/v1/chat/messages/m9'));
      expect(editStep.jsonBody, {'body': 'updated'});

      await tester.runAsync(() async {
        await OfflineUploads.instance.isOnline();
        await OfflineUploads.instance.enqueue(
          kind: 'create_task',
          title: 'Create task: Check curing',
          steps: [
            OfflineStep(
              encoding: 'form',
              url: 'https://office.buildahome.in/API/create_task',
              fields: {'note': 'Check curing'},
            ),
          ],
          nav: const {'kind': 'my_tasks'},
        );
        await OfflineUploads.instance.enqueue(
          kind: 'chat_message',
          title: 'Chat message: Hello site team',
          steps: textSteps,
          nav: const {'kind': 'chat', 'conversation_id': 'c_42'},
        );
      });

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: globalNavigatorKey,
          builder: (_, child) => OfflineUploadBannerHost(child: child!),
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );
      await tester.pump();
      expect(find.text('2 waiting for network'), findsOneWidget);

      await tester.runAsync(() async {
        await OfflineUploads.instance.enqueue(
          kind: 'chat_edit',
          title: 'Edit message',
          steps: [editStep],
          nav: const {'kind': 'chat', 'conversation_id': 'c_42'},
        );
      });
      await tester.pump();
      expect(find.text('3 waiting for network'), findsOneWidget);
    });

    testWidgets(
        'failed pill shows close button that dismisses failed uploads and leaves waiting uploads intact',
        (tester) async {
      OfflineBackgroundScheduler.debugSchedule = () async {};
      OfflineBackgroundScheduler.debugCancel = () async {};
      OfflineBackgroundScheduler.debugIsBackgroundRunning = () async => false;

      final srcDir = Directory.systemTemp.createTempSync('bil77_clear_fail');
      addTearDown(() {
        if (srcDir.existsSync()) {
          srcDir.deleteSync(recursive: true);
        }
      });
      final failSrc = File('${srcDir.path}${Platform.pathSeparator}fail.jpg')
        ..writeAsStringSync('failed-bytes');

      late String failGroupId;
      late String copiedPath;
      await tester.runAsync(() async {
        fakeOffline = true;
        await OfflineUploads.instance.isOnline();
        failGroupId = await OfflineUploads.instance.enqueue(
          kind: 'workflow_upload',
          title: 'Failed photo',
          steps: [
            OfflineStep(
              encoding: 'multipart',
              url: 'https://example.test/fail',
              files: [OfflineFilePart(field: 'file', path: failSrc.path)],
            ),
          ],
        );
        final rows = await memStore.allSteps();
        final row = rows.single;
        copiedPath = row.step.files.single.path;
        row.status = OfflineStepStatus.failed;
        row.lastError = 'Server error 500';
        await memStore.updateStep(row);

        await OfflineUploads.instance.enqueue(
          kind: 'dpr',
          title: 'Waiting photo',
          steps: [
            OfflineStep(encoding: 'form', url: 'https://example.test/wait'),
          ],
        );
        await OfflineUploads.instance.refresh();
      });

      expect(File(copiedPath).existsSync(), isTrue);

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: globalNavigatorKey,
          builder: (_, child) => OfflineUploadBannerHost(child: child!),
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );
      await tester.pump();

      expect(find.text('1 upload failed – tap to retry'), findsOneWidget);
      expect(find.byIcon(Icons.close), findsOneWidget);

      await tester.tap(find.byIcon(Icons.close));
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        if (OfflineUploads.instance.failedCount == 0 &&
            !File(copiedPath).existsSync()) {
          break;
        }
      }
      await tester.pumpAndSettle();

      expect(
        OfflineUploads.instance.failedCount,
        0,
        reason: 'groups after close tap: '
            '${OfflineUploads.instance.groups.map((g) => '${g.groupId}:${g.status}').toList()}',
      );
      expect(find.text('1 upload failed – tap to retry'), findsNothing);
      expect(find.text('1 waiting for network'), findsOneWidget);
      expect(File(copiedPath).existsSync(), isFalse);
      expect(
        Directory('${tempRoot.path}${Platform.pathSeparator}$failGroupId')
            .existsSync(),
        isFalse,
      );
      expect(
        OfflineUploads.instance.groups.map((g) => g.groupId).toList(),
        hasLength(1),
      );
    });

    testWidgets(
        'auth screen suppression and onLoggedOut hide the offline banner pill',
        (tester) async {
      await memStore.insertSteps([
        OfflineStepRecord(
          id: 'paused_0',
          groupId: 'paused_login',
          stepIndex: 0,
          userId: 'u42',
          kind: 'workflow_upload',
          title: 'Task progress upload',
          step: OfflineStep(
            encoding: 'multipart',
            url: 'https://office.buildahome.in/API/workflow/item-runs/77/upload',
          ),
          status: OfflineStepStatus.waiting,
          attempts: 1,
          lastError: kOfflinePausedLogin,
          createdAt: 1000,
          updatedAt: 1000,
        ),
      ]);
      await OfflineUploads.instance.refresh();

      await tester.pumpWidget(
        MaterialApp(
          navigatorKey: globalNavigatorKey,
          builder: (_, child) => OfflineUploadBannerHost(child: child!),
          home: const Scaffold(body: SizedBox.shrink()),
        ),
      );
      await tester.pump();
      expect(find.text('Sign in to resume uploads'), findsOneWidget);

      OfflineUploadBannerHost.enterAuthScreen();
      await tester.pump();
      expect(find.text('Sign in to resume uploads'), findsNothing);

      OfflineUploadBannerHost.leaveAuthScreen();
      await tester.pump();
      expect(find.text('Sign in to resume uploads'), findsOneWidget);

      OfflineUploads.instance.onLoggedOut();
      await tester.pump();
      expect(OfflineUploads.instance.groups, isEmpty);
      expect(find.text('Sign in to resume uploads'), findsNothing);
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
