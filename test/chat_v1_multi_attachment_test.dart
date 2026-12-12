import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker_platform_interface/image_picker_platform_interface.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:buildAhome/chat_v1/chat_v1_api.dart';
import 'package:buildAhome/chat_v1/chat_v1_controller.dart';
import 'package:buildAhome/chat_v1/chat_v1_models.dart';
import 'package:buildAhome/chat_v1/chat_v1_pending_attachments.dart';
import 'package:buildAhome/chat_v1/chat_v1_socket.dart';
import 'package:buildAhome/chat_v1/chat_v1_theme.dart';
import 'package:buildAhome/chat_v1/screens/chat_v1_conversation_screen.dart';
import 'package:buildAhome/chat_v1/widgets/chat_v1_composer.dart';

import 'chat_v1_socket_recovery_test.dart' show FakeSocket;

/// 1x1 transparent PNG.
final Uint8List _png = Uint8List.fromList([137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 1, 0, 0, 0, 1, 8, 6, 0, 0, 0, 31, 21, 196, 137, 0, 0, 0, 13, 73, 68, 65, 84, 120, 156, 99, 248, 207, 192, 240, 31, 0, 5, 0, 1, 255, 137, 153, 61, 29, 0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]);

late Directory _tmp;

String _file(String name, List<int> bytes) {
  final f = File('${_tmp.path}/$name')..writeAsBytesSync(bytes);
  return f.path;
}

class _FakeImagePicker extends ImagePickerPlatform
    with MockPlatformInterfaceMixin {
  List<XFile> multi = [];
  int multiCalls = 0;
  int singleCalls = 0;

  @override
  Future<List<XFile>> getMultiImageWithOptions({
    MultiImagePickerOptions options = const MultiImagePickerOptions(),
  }) async {
    multiCalls++;
    return multi;
  }

  @override
  Future<XFile?> getImageFromSource({
    required ImageSource source,
    ImagePickerOptions options = const ImagePickerOptions(),
  }) async {
    singleCalls++;
    return null;
  }

  @override
  Future<LostDataResponse> getLostData() async => LostDataResponse.empty();
}

class _FakeFilePicker extends FilePicker with MockPlatformInterfaceMixin {
  FilePickerResult? result;
  final List<Map<String, Object?>> calls = [];

  @override
  Future<FilePickerResult?> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    bool allowCompression = false,
    int compressionQuality = 0,
    bool allowMultiple = false,
    bool withData = false,
    bool withReadStream = false,
    bool lockParentWindow = false,
    bool readSequential = false,
  }) async {
    calls.add({'type': type, 'allowMultiple': allowMultiple});
    return result;
  }
}

class _Api extends ChatV1Api {
  _Api() : super.forTesting();

  final List<String> uploads = [];
  final List<String> sentBodies = [];
  final List<List<Map<String, dynamic>>> attached = [];
  final Set<String> failUploadNames = {};
  bool failAttachOnce = false;
  int _msgSeq = 100;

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
      {String? upToMessageId}) async {}

  @override
  Future<Map<String, dynamic>?> uploadDiscussionAttachment({
    required List<int> bytes,
    required String fileName,
  }) async {
    uploads.add(fileName);
    if (failUploadNames.contains(fileName)) {
      throw ChatV1ApiException('Network error');
    }
    return {'url': '/files/$fileName', 'filename': fileName};
  }

  @override
  Future<Map<String, dynamic>> sendMessage(
    String conversationId, {
    required String body,
    String contentType = 'text',
    int? parentMessageId,
    List<int>? mentionedUserIds,
  }) async {
    sentBodies.add(body);
    return {
      'id': ++_msgSeq,
      'conversation_id': 1,
      'sender_id': 7,
      'sender_name': 'Priya Rao',
      'body': body,
      'created_at': DateTime.utc(2026, 12, 12, 10).toIso8601String(),
    };
  }

  @override
  Future<void> attachMessageFiles(
    String messageId,
    List<Map<String, dynamic>> attachments,
  ) async {
    if (failAttachOnce) {
      failAttachOnce = false;
      throw ChatV1ApiException('Attach failed');
    }
    attached.add(attachments);
  }

  @override
  Future<List<Map<String, dynamic>>> getMessageAttachments(
          String messageId) async =>
      [];

  @override
  Future<dynamic> get(String path, {Map<String, String>? query}) async =>
      <String, dynamic>{};

  @override
  Future<dynamic> post(String path,
      {Map<String, dynamic>? body, Map<String, String>? query}) async =>
      <String, dynamic>{};
}

Future<_Api> _mount(WidgetTester tester) async {
  final api = _Api();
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
  await tester.pumpAndSettle();
  return api;
}

/// Lets real dart:io file reads finish inside the widget test.
Future<void> _realIo(WidgetTester tester) async {
  await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 200)));
  await tester.pumpAndSettle();
}

Future<void> _openAttachOption(WidgetTester tester, String label) async {
  await tester.tap(find.byType(AttachmentButton));
  await tester.pumpAndSettle();
  await tester.tap(find.text(label));
  await tester.pumpAndSettle();
  await _realIo(tester);
}

Finder get _tray => find.byKey(const ValueKey('chat-pending-attachments'));

Future<void> _tapSend(WidgetTester tester) async {
  // Let snackbars (e.g. 'Too large') disappear so they don't cover Send.
  ScaffoldMessenger.of(tester.element(find.byType(ChatComposer)))
      .clearSnackBars();
  await tester.pumpAndSettle();
  await tester.tap(find.byIcon(Icons.send_rounded));
  await tester.pump();
  await _realIo(tester);
  await _realIo(tester);
}

void main() {
  late _FakeImagePicker images;
  late _FakeFilePicker files;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    _tmp = Directory.systemTemp.createTempSync('bil66_');
    images = _FakeImagePicker();
    ImagePickerPlatform.instance = images;
    files = _FakeFilePicker();
    FilePicker.platform = files;
  });

  tearDown(() {
    try {
      _tmp.deleteSync(recursive: true);
    } catch (_) {}
  });

  test('pending kind detection by extension', () {
    expect(ChatV1PendingAttachment.kindForName('a.JPG'),
        ChatV1PendingKind.image);
    expect(ChatV1PendingAttachment.kindForName('b.mov'),
        ChatV1PendingKind.video);
    expect(ChatV1PendingAttachment.kindForName('c.pdf'),
        ChatV1PendingKind.document);
  });

  testWidgets('gallery: multiple photos are staged, removable, sent as one message',
      (tester) async {
    final api = await _mount(tester);
    images.multi = [
      XFile(_file('p1.png', _png)),
      XFile(_file('p2.png', _png)),
      XFile(_file('p3.png', _png)),
    ];
    await _openAttachOption(tester, 'Gallery');
    expect(images.multiCalls, 1);
    expect(_tray, findsOneWidget);
    expect(find.text('3 attachments'), findsOneWidget);
    // Nothing is sent until Send is tapped.
    expect(api.uploads, isEmpty);
    expect(api.sentBodies, isEmpty);
    // Send is visible although the text field is empty.
    expect(find.byIcon(Icons.send_rounded), findsOneWidget);

    // Remove the second photo.
    await tester.tap(find.byKey(const ValueKey('chat-pending-remove-p2')));
    await tester.pumpAndSettle();
    expect(find.text('2 attachments'), findsOneWidget);

    await _tapSend(tester);
    expect(api.uploads, ['p1.png', 'p3.png']);
    expect(api.sentBodies.length, 1);
    expect(api.attached.length, 1);
    expect(api.attached.single.map((a) => a['file_name']), ['p1.png', 'p3.png']);
    expect(_tray, findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('videos: gallery allows multiple videos, oversize ones skipped',
      (tester) async {
    final api = await _mount(tester);
    final big = File('${_tmp.path}/big.mp4');
    big.openSync(mode: FileMode.write)
      ..truncateSync(101 * 1024 * 1024)
      ..closeSync();
    files.result = FilePickerResult([
      PlatformFile(name: 'v1.mp4', size: 3, path: _file('v1.mp4', [1, 2, 3])),
      PlatformFile(name: 'v2.mov', size: 2, path: _file('v2.mov', [1, 2])),
      PlatformFile(
          name: 'big.mp4', size: 101 * 1024 * 1024, path: big.path),
    ]);
    await _openAttachOption(tester, 'Video');
    await tester.tap(find.text('Choose from gallery'));
    await tester.pumpAndSettle();
    await _realIo(tester);
    expect(files.calls.single['type'], FileType.video);
    expect(files.calls.single['allowMultiple'], true);
    expect(find.text('2 attachments'), findsOneWidget);
    expect(find.textContaining('Too large, not added: big.mp4'), findsOneWidget);

    await _tapSend(tester);
    expect(api.uploads, ['v1.mp4', 'v2.mov']);
    expect(api.sentBodies.length, 1);
    expect(api.attached.single.length, 2);
    expect(api.attached.single.first['content_type'], 'video/mp4');
    expect(_tray, findsNothing);
  });

  testWidgets('documents: multiple documents staged and sent together with caption',
      (tester) async {
    final api = await _mount(tester);
    files.result = FilePickerResult([
      PlatformFile(name: 'a.pdf', size: 3, path: _file('a.pdf', [1, 2, 3])),
      PlatformFile(name: 'b.xlsx', size: 2, path: _file('b.xlsx', [4, 5])),
    ]);
    await _openAttachOption(tester, 'Document');
    expect(files.calls.single['allowMultiple'], true);
    expect(find.text('2 attachments'), findsOneWidget);

    // Add more from gallery afterwards: appended to the same tray.
    images.multi = [XFile(_file('extra.png', _png))];
    await _openAttachOption(tester, 'Gallery');
    expect(find.text('3 attachments'), findsOneWidget);

    await tester.enterText(find.byType(TextField).first, 'Site docs');
    await tester.pumpAndSettle();
    await _tapSend(tester);
    expect(api.uploads, ['a.pdf', 'b.xlsx', 'extra.png']);
    expect(api.sentBodies, ['Site docs']);
    expect(api.attached.single.length, 3);
    expect(_tray, findsNothing);
  });

  testWidgets('partial upload failure sends nothing and keeps all files for retry',
      (tester) async {
    final api = await _mount(tester);
    api.failUploadNames.add('b.pdf');
    files.result = FilePickerResult([
      PlatformFile(name: 'a.pdf', size: 3, path: _file('a.pdf', [1, 2, 3])),
      PlatformFile(name: 'b.pdf', size: 2, path: _file('b.pdf', [4, 5])),
    ]);
    await _openAttachOption(tester, 'Document');
    await _tapSend(tester);
    expect(api.sentBodies, isEmpty);
    expect(api.attached, isEmpty);
    expect(find.text('2 attachments'), findsOneWidget);
    expect(find.text('Failed'), findsOneWidget);

    // Retry: the already uploaded file is not uploaded again.
    api.failUploadNames.clear();
    api.uploads.clear();
    await _tapSend(tester);
    expect(api.uploads, ['b.pdf']);
    expect(api.sentBodies.length, 1);
    expect(api.attached.single.length, 2);
    expect(_tray, findsNothing);
  });

  testWidgets('attach failure: retry re-links without posting a duplicate message',
      (tester) async {
    final api = await _mount(tester);
    api.failAttachOnce = true;
    files.result = FilePickerResult([
      PlatformFile(name: 'a.pdf', size: 3, path: _file('a.pdf', [1, 2, 3])),
      PlatformFile(name: 'b.pdf', size: 2, path: _file('b.pdf', [4, 5])),
    ]);
    await _openAttachOption(tester, 'Document');
    await _tapSend(tester);
    expect(api.sentBodies.length, 1);
    expect(api.attached, isEmpty);
    expect(find.text('2 attachments'), findsOneWidget);

    await _tapSend(tester);
    expect(api.sentBodies.length, 1);
    expect(api.attached.single.length, 2);
    expect(api.uploads.length, 2);
    expect(_tray, findsNothing);
  });

  testWidgets('removing every staged file hides the tray and Send',
      (tester) async {
    await _mount(tester);
    files.result = FilePickerResult([
      PlatformFile(name: 'a.pdf', size: 3, path: _file('a.pdf', [1, 2, 3])),
    ]);
    await _openAttachOption(tester, 'Document');
    expect(find.text('1 attachment'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('chat-pending-remove-p1')));
    await tester.pumpAndSettle();
    expect(_tray, findsNothing);
    expect(find.byIcon(Icons.send_rounded), findsNothing);
  });
}
