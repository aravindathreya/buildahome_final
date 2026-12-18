import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:buildAhome/chat_v1/chat_v1_controller.dart';
import 'package:buildAhome/chat_v1/chat_v1_project_summaries.dart';
import 'package:buildAhome/services/data_provider.dart';
import 'package:buildAhome/services/offline/offline_chat_steps.dart';
import 'package:buildAhome/services/offline/offline_read_cache.dart';
import 'package:buildAhome/user_facing_error.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUpAll(() {
    sqfliteFfiInit();
  });

  group('SqfliteOfflineReadCacheStore persistence & isolation', () {
    test('survives reopening (app restart) and enforces user isolation + clearAll',
        () async {
      final dir = await Directory.systemTemp.createTemp('read_cache_sqf');
      addTearDown(() async {
        if (await dir.exists()) await dir.delete(recursive: true);
      });
      final dbPath = '${dir.path}${Platform.pathSeparator}read_cache.db';

      var store = SqfliteOfflineReadCacheStore(
        factory: databaseFactoryFfi,
        pathProvider: () async => dbPath,
      );
      OfflineReadCache.instance.debugStore = store;
      addTearDown(() {
        OfflineReadCache.instance.debugStore = null;
      });

      await OfflineReadCache.instance.putProjects(
        'u1',
        projects: [
          {'id': '101', 'name': 'Villa Alpha', 'sales_sop_id': 'sop_101'},
        ],
        upcoming: [
          {'id': null, 'sales_sop_id': 'sop_999', 'is_upcoming': true},
        ],
      );
      await OfflineReadCache.instance.putUserTasks(
        'u1',
        [
          {'id': '-55', 'note': 'Upload photo', 'is_workflow_task': true},
        ],
      );
      await OfflineReadCache.instance.putSalesSopMappings('u1', {'101': 'sop_101'});
      await OfflineReadCache.instance.putChatSummaries('u1', {
        'total_unread': 4,
        'projects': [
          {'project_id': '101', 'sales_sop_id': 'sop_101', 'unread_count': 4},
        ],
      });
      await OfflineReadCache.instance.putChatProject('u1', 'sop_101', {
        'conversations': [
          {
            'id': 'c_gen',
            'title': 'General',
            'conversation_type': 'channel',
            'context_type': 'sales_sop',
            'context_id': 'sop_101',
          },
        ],
        'tasks': const [],
        'workflows': const [],
        'members': const [],
        'dms': const [],
      });
      await OfflineReadCache.instance.putChatMessages('u1', 'c_gen', [
        {
          'id': 'm1',
          'conversation_id': 'c_gen',
          'sender_id': 'u2',
          'sender_name': 'Asha',
          'text': 'Site ready',
          'created_at': '2026-12-15T10:00:00Z',
        },
      ]);
      await OfflineReadCache.instance.putWorkflowTaskDetail('u1', '55', {
        'workflow_status': 'in_progress',
        'workflow_actions': [
          {'type': 'photo', 'label': 'Upload Photo'},
        ],
      });

      // Reopen database to simulate full app restart.
      await store.close();
      store = SqfliteOfflineReadCacheStore(
        factory: databaseFactoryFfi,
        pathProvider: () async => dbPath,
      );
      OfflineReadCache.instance.debugStore = store;

      final projSnap = await OfflineReadCache.instance.getProjects('u1');
      expect(projSnap?.projects.length, 1);
      expect(projSnap?.upcoming.length, 1);
      expect(projSnap?.projects.first['name'], 'Villa Alpha');

      final tasksSnap = await OfflineReadCache.instance.getUserTasks('u1');
      expect(tasksSnap?.tasks.length, 1);
      expect(tasksSnap?.tasks.first['id'], '-55');

      expect(await OfflineReadCache.instance.getSalesSopMap('u1'), {'101': 'sop_101'});
      expect(
        (await OfflineReadCache.instance.getChatSummaries('u1'))?['total_unread'],
        4,
      );
      expect(
        (await OfflineReadCache.instance.getChatProject('u1', 'sop_101'))?['conversations'],
        hasLength(1),
      );
      expect(
        (await OfflineReadCache.instance.getChatMessages('u1', 'c_gen'))?.first['text'],
        'Site ready',
      );
      expect(
        (await OfflineReadCache.instance.getWorkflowTaskDetail('u1', '55'))?['workflow_status'],
        'in_progress',
      );

      // Different user must never see u1's cached data.
      expect(await OfflineReadCache.instance.getProjects('u2'), isNull);
      expect(await OfflineReadCache.instance.getUserTasks('u2'), isNull);
      expect(await OfflineReadCache.instance.getSalesSopMap('u2'), isEmpty);
      expect(await OfflineReadCache.instance.getChatMessages('u2', 'c_gen'), isNull);

      // Logout clearAll wipes everything.
      await OfflineReadCache.instance.clearAll();
      expect(await OfflineReadCache.instance.getProjects('u1'), isNull);
      expect(await OfflineReadCache.instance.getChatMessages('u1', 'c_gen'), isNull);
      await store.close();
    });
  });

  group('Space bounds & LRU eviction', () {
    late MemoryOfflineReadCacheStore mem;

    setUp(() {
      mem = MemoryOfflineReadCacheStore();
      OfflineReadCache.instance.debugStore = mem;
      OfflineReadCache.instance.debugMaxTotalBytesPerUser = null;
      OfflineReadCache.instance.debugMaxEntryBytes = null;
    });

    tearDown(() {
      OfflineReadCache.instance.debugStore = null;
      OfflineReadCache.instance.debugMaxTotalBytesPerUser = null;
      OfflineReadCache.instance.debugMaxEntryBytes = null;
    });

    test('caps chat messages at 50 per conversation and 20 conversations LRU',
        () async {
      // 75 messages -> only newest 50 preserved.
      final rows = List.generate(
        75,
        (i) => {
          'id': 'm_$i',
          'text': 'msg $i',
          'created_at': DateTime.utc(2026, 12, 1, 0, i).toIso8601String(),
        },
      );
      await OfflineReadCache.instance.putChatMessages('u1', 'conv_0', rows);
      final kept = await OfflineReadCache.instance.getChatMessages('u1', 'conv_0');
      expect(kept?.length, 50);
      expect(kept?.first['id'], 'm_25');
      expect(kept?.last['id'], 'm_74');

      // Write 24 conversations -> oldest 4 evicted, max 20 kept.
      for (var c = 1; c <= 23; c++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
        await OfflineReadCache.instance.putChatMessages('u1', 'conv_$c', [
          {'id': 'x_$c', 'text': 'hi $c', 'created_at': '2026-12-15T10:00:00Z'},
        ]);
      }
      expect(mem.bucketEntryCount('u1', 'chat_messages'), 20);
      expect(await OfflineReadCache.instance.getChatMessages('u1', 'conv_0'), isNull);
      expect(
        await OfflineReadCache.instance.getChatMessages('u1', 'conv_23'),
        isNotNull,
      );
    });

    test('caps chat_project at 25 and workflow_detail at 50', () async {
      for (var i = 0; i < 30; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        await OfflineReadCache.instance.putChatProject('u1', 'sop_$i', {
          'conversations': const [],
        });
      }
      expect(mem.bucketEntryCount('u1', 'chat_project'), 25);

      for (var i = 0; i < 55; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 1));
        await OfflineReadCache.instance.putWorkflowTaskDetail('u1', 'run_$i', {
          'workflow_status': 'pending',
        });
      }
      expect(mem.bucketEntryCount('u1', 'workflow_detail'), 50);
    });

    test('skips entries larger than maxEntryBytes (1 MB) and enforces byte cap',
        () async {
      final huge = List.filled(OfflineReadCache.maxEntryBytes + 100, 'a').join();
      await OfflineReadCache.instance.putChatProject('u1', 'huge_sop', {
        'blob': huge,
      });
      expect(
        await OfflineReadCache.instance.getChatProject('u1', 'huge_sop'),
        isNull,
      );

      // Tighten total cap to 1500 bytes and verify oldest evictable rows drop
      // while core metadata (projects) stays intact.
      OfflineReadCache.instance.debugMaxTotalBytesPerUser = 1500;
      await OfflineReadCache.instance.putProjects(
        'u1',
        projects: [
          {'id': '1', 'name': 'Core Project'},
        ],
        upcoming: const [],
      );
      for (var i = 0; i < 6; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 2));
        await OfflineReadCache.instance.putChatProject('u1', 'p_$i', {
          'pad': List.filled(400, 'z').join(),
        });
      }
      expect(mem.totalBytesForUser('u1'), lessThanOrEqualTo(1500));
      expect(await OfflineReadCache.instance.getProjects('u1'), isNotNull);
    });

    test('putUserTasks trims completed tasks instead of dropping oversized list',
        () async {
      OfflineReadCache.instance.debugMaxEntryBytes = 400;
      await OfflineReadCache.instance.putUserTasks('u1', [
        {'id': 'a1', 'status': 'pending', 'note': 'Active task stays'},
        {'id': 'c1', 'status': 'completed', 'note': List.filled(250, 'x').join()},
        {'id': 'c2', 'status': 'done', 'note': List.filled(250, 'y').join()},
      ]);
      final snap = await OfflineReadCache.instance.getUserTasks('u1');
      expect(snap, isNotNull);
      expect(snap!.tasks.any((t) => t['id'] == 'a1'), isTrue);
      expect(snap.tasks.length, lessThan(3));
    });
  });

  group('Provider & Chat hydration when offline', () {
    late MemoryOfflineReadCacheStore mem;

    setUp(() {
      mem = MemoryOfflineReadCacheStore();
      OfflineReadCache.instance.debugStore = mem;
      SharedPreferences.setMockInitialValues({
        'userId': 'u_staff',
        'role': 'Project Manager',
        'api_token': 'tok_123',
        'project_id': '101',
      });
      DataProvider().clearData();
      ChatProjectSummaryStore.instance.clear();
      ChatV1Controller.instance.clearSessionMemory();
    });

    tearDown(() {
      OfflineReadCache.instance.debugStore = null;
      OfflineReadCache.instance.debugMaxTotalBytesPerUser = null;
      OfflineReadCache.instance.debugMaxEntryBytes = null;
      DataProvider().clearData();
      ChatProjectSummaryStore.instance.clear();
      ChatV1Controller.instance.clearSessionMemory();
    });

    test('DataProvider hydrates projects, upcoming, sales_sop_id map, and tasks',
        () async {
      await OfflineReadCache.instance.putProjects(
        'u_staff',
        projects: [
          {'id': '101', 'name': 'Cached Villa', 'sales_sop_id': 'sop_101'},
        ],
        upcoming: [
          {'id': null, 'sales_sop_id': 'sop_upcoming', 'is_upcoming': true},
        ],
      );
      await OfflineReadCache.instance.putUserTasks(
        'u_staff',
        [
          {
            'id': '501',
            'project_id': '101',
            'assigned_to': 'u_staff',
            'note': 'Check slab curing',
          },
        ],
      );

      final dp = DataProvider();
      expect(await dp.hydrateProjectsFromCache(), isTrue);
      expect(dp.projects.length, 1);
      expect(dp.projects.first['name'], 'Cached Villa');
      expect(dp.upcomingSopProjects.length, 1);
      expect(dp.lastProjectsFromCache, isTrue);

      final resolvedSop = await dp.resolveSalesSopId(
        projectId: '101',
        apiToken: 'tok_123',
        useCache: false,
      );
      expect(resolvedSop, 'sop_101');

      expect(await dp.hydrateUserTasksFromCache(), isTrue);
      expect(dp.cachedUserTasks.length, 1);
      expect(dp.cachedUserTasks.first['note'], 'Check slab curing');
      expect(dp.lastUserTasksFromCache, isTrue);
    });

    test('ChatProjectSummaryStore.hydrateFromCache restores summaries offline',
        () async {
      await OfflineReadCache.instance.putChatSummaries('u_staff', {
        'total_unread': 7,
        'projects': [
          {
            'project_id': '101',
            'sales_sop_id': 'sop_101',
            'unread_count': 7,
            'open_conversation_id': 'c_1',
            'open_conversation_title': 'General',
            'last_message_at': '2026-12-15T09:00:00Z',
          },
        ],
      });

      final store = ChatProjectSummaryStore.instance;
      await store.hydrateFromCache();
      expect(store.totalUnread.value, 7);
      expect(store.byKey.value['101']?.unread, 7);
      expect(store.byKey.value['sop_101']?.conversation['id'], 'c_1');
    });

    test('ChatV1Controller shows cached groups & messages when offline',
        () async {
      await OfflineReadCache.instance.putChatProject('u_staff', 'sop_101', {
        'conversations': [
          {
            'id': 'c_general',
            'title': 'General',
            'conversation_type': 'channel',
            'context_type': 'sales_sop',
            'context_id': 'sop_101',
          },
          {
            'id': 'c_custom',
            'title': 'Electrical Team',
            'conversation_type': 'group',
            'context_type': 'sales_sop',
            'context_id': 'sop_101',
          },
        ],
        'tasks': [
          {
            'id': 'c_task_1',
            'title': 'Plumbing signoff',
            'context_type': 'erp_task',
            'context_id': '501',
          },
        ],
        'workflows': const [],
        'members': const [],
        'dms': const [],
      });
      await OfflineReadCache.instance.putChatMessages('u_staff', 'c_general', [
        {
          'id': 'msg_1',
          'conversation_id': 'c_general',
          'sender_id': 'u_other',
          'sender_name': 'Kiran',
          'text': 'Morning team',
          'created_at': '2026-12-15T08:00:00Z',
        },
      ]);

      final ctrl = ChatV1Controller.instance;
      // Network fails in test environment; cached groups must stay visible.
      await ctrl.loadProjectChat(salesSopIdOverride: 'sop_101');
      expect(ctrl.channels.map((c) => c.title).toList(), ['General']);
      expect(ctrl.customGroups.map((c) => c.title).toList(), ['Electrical Team']);
      expect(ctrl.taskConversations.length, 1);
      expect(ctrl.showingOfflineCache, isTrue);
      expect(ctrl.error, isNull);

      final hydratedMsgs = await ctrl.hydrateMessagesFromDisk(
        'c_general',
        currentUserId: 'u_staff',
      );
      expect(hydratedMsgs, isNotNull);
      expect(hydratedMsgs!.single.body, 'Morning team');
    });

    test('offlineIsNetworkFailure recognizes NetworkUnavailableException', () {
      expect(
        offlineIsNetworkFailure(const NetworkUnavailableException()),
        isTrue,
      );
    });

    test(
        'DataProvider.hydrateUserTasksFromCache falls back to all tasks when project scope missing',
        () async {
      await OfflineReadCache.instance.putUserTasks('u_staff', [
        {
          'id': '701',
          'project_id': '999',
          'assigned_to': 'u_staff',
          'note': 'Project 999 task from all cache',
        },
      ]);

      final dp = DataProvider();
      expect(
        await dp.hydrateUserTasksFromCache(
          projectId: '999',
          applyProjectId: true,
        ),
        isTrue,
      );
      expect(dp.cachedUserTasks.length, 1);
      expect(dp.cachedUserTasks.first['id'], '701');
    });

    test(
        'ChatV1Controller falls back to erpProjectIdOverride + summary store when chat_project not cached yet',
        () async {
      await OfflineReadCache.instance.putSalesSopMappings('u_staff', {
        '909': 'sop_909',
      });
      await OfflineReadCache.instance.putChatSummaries('u_staff', {
        'total_unread': 2,
        'projects': [
          {
            'project_id': '909',
            'sales_sop_id': 'sop_909',
            'unread_count': 2,
            'open_conversation_id': 'c_909_gen',
            'open_conversation_title': 'General',
            'last_message_at': '2026-12-15T11:00:00Z',
            'last_message': {
              'conversation_id': 'c_909_gen',
              'text': 'Concrete poured',
              'type': 'text',
              'sender_name': 'Ravi',
              'created_at': '2026-12-15T11:00:00Z',
            },
          },
        ],
      });
      await ChatProjectSummaryStore.instance.hydrateFromCache();

      final ctrl = ChatV1Controller.instance;
      await ctrl.loadProjectChat(erpProjectIdOverride: '909');
      expect(ctrl.salesSopId, 'sop_909');
      expect(ctrl.channels.map((c) => c.id).toList(), ['c_909_gen']);
      expect(ctrl.channels.first.title, 'General');
      expect(ctrl.showingOfflineCache, isTrue);
      expect(ctrl.error, isNull);
    });
  });
}
