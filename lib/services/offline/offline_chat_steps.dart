import '../../user_facing_error.dart';
import 'offline_upload_queue.dart';

/// Helpers that put chat / Difference of Cost file sends into the offline queue.
///
/// A chat file send is: upload the file(s) to
/// /API/upload_discussion_attachment, then create the message, then link the
/// files. Each part becomes one queue step, in that order. Steps that already
/// finished online are skipped, and their server results are carried forward.

const String _chatBase = 'https://office.buildahome.in';

Map<String, String> _chatHeaders({bool json = false}) => {
      'Accept': 'application/json',
      'X-Requested-With': 'XMLHttpRequest',
      if (json) 'Content-Type': 'application/json',
      'X-Api-Token': kOfflineTokenPlaceholder,
      'Authorization': 'Bearer ' + kOfflineTokenPlaceholder,
    };

String _chatUploadUrl() =>
    _chatBase + '/API/upload_discussion_attachment?api_token=' + kOfflineTokenPlaceholder;

String _chatApiUrl(String path) =>
    _chatBase + path + '?api_token=' + kOfflineTokenPlaceholder;

/// One file of a chat send.
class OfflineChatFile {
  OfflineChatFile({
    required this.name,
    this.bytes,
    this.path,
    this.size = 0,
    this.contentType,
    this.uploadedUrl,
    this.uploadedName,
  });

  final String name;
  final List<int>? bytes;
  final String? path;
  final int size;
  final String? contentType;

  /// Set when the file was already uploaded online.
  String? uploadedUrl;
  String? uploadedName;

  bool get isUploaded => (uploadedUrl ?? '').isNotEmpty;
}

/// True when [e] is a network failure worth queueing.
bool offlineIsNetworkFailure(Object e) {
  if (isConnectionError(e)) return true;
  final s = e.toString();
  if (isOfflineUserMessage(s)) return true;
  if (s.contains('SocketException') ||
      s.contains('NetworkUnavailableException') ||
      s.contains('ClientException') ||
      s.contains('TimeoutException') ||
      s.contains('HandshakeException') ||
      s.contains('Connection closed') ||
      s.contains('Connection reset') ||
      s.contains('Failed host lookup')) {
    return true;
  }
  return false;
}

/// True when the action should be queued: no network, or [e] is a network error.
Future<bool> offlineShouldQueue(Object? e) async {
  if (e != null && offlineIsNetworkFailure(e)) return true;
  try {
    return !await OfflineUploads.instance.isOnline();
  } catch (_) {
    return false;
  }
}

Future<OfflineStep> _uploadStep(OfflineChatFile f) async {
  String path;
  if (f.path != null && f.path!.isNotEmpty && (f.bytes == null)) {
    path = f.path!;
  } else {
    path = await OfflineUploads.instance.saveBytes(f.bytes ?? const <int>[], f.name);
  }
  return OfflineStep(
    encoding: 'multipart',
    url: _chatUploadUrl(),
    fields: {'api_token': kOfflineTokenPlaceholder},
    headers: _chatHeaders(),
    files: [OfflineFilePart(field: 'attachment', path: path, filename: f.name)],
    success: 'chat_upload',
    clientIdField: null,
    timeoutSeconds: 300,
    label: 'Upload ' + f.name,
  );
}

OfflineStep _jsonStep(
  String method,
  String path,
  dynamic body, {
  String? clientIdField,
  String? clientId,
  String? label,
}) {
  final step = OfflineStep(
    encoding: 'json',
    method: method,
    url: _chatApiUrl(path),
    headers: _chatHeaders(json: true),
    jsonBody: body,
    success: '2xx_not_false',
    clientIdField: clientIdField,
    clientIdIn: 'json',
    clientId: clientId,
    timeoutSeconds: 60,
    label: label,
  );
  return step;
}

/// Builds the steps for a conversation message with files.
///
/// [existingMessageId] is set when the message was already created online and
/// only linking the files is left.
Future<List<OfflineStep>> buildChatMessageSteps({
  required String conversationId,
  required String body,
  int? parentMessageId,
  List<int>? mentionedUserIds,
  required List<OfflineChatFile> files,
  String? existingMessageId,
  String? clientMessageId,
}) async {
  final steps = <OfflineStep>[];
  final uploadIndex = <int, int>{}; // file index -> step index
  for (var i = 0; i < files.length; i++) {
    if (files[i].isUploaded) continue;
    uploadIndex[i] = steps.length;
    steps.add(await _uploadStep(files[i]));
  }
  String messageRef;
  if (existingMessageId != null && existingMessageId.isNotEmpty) {
    messageRef = existingMessageId;
  } else {
    final sendIndex = steps.length;
    steps.add(_jsonStep(
      'POST',
      '/api/v1/chat/conversations/' + conversationId + '/messages',
      {
        'body': body,
        'content_type': 'text',
        if (parentMessageId != null) 'parent_message_id': parentMessageId,
        if (mentionedUserIds != null) 'mentioned_user_ids': mentionedUserIds,
      },
      clientIdField: 'client_message_id',
      clientId: clientMessageId ?? newOfflineId(),
      label: 'Send message',
    ));
    messageRef = '{{s' + sendIndex.toString() + r'.$msg_id}}';
  }
  if (files.isNotEmpty) {
    steps.add(_jsonStep(
      'POST',
      '/api/v1/chat/messages/' + messageRef + '/attachments',
      {
        'attachments': [
          for (var i = 0; i < files.length; i++)
            {
              'file_name': files[i].isUploaded
                  ? (files[i].uploadedName ?? files[i].name)
                  : '{{s' + uploadIndex[i].toString() + r'.$chat_filename}}',
              'storage_path': files[i].isUploaded
                  ? files[i].uploadedUrl
                  : '{{s' + uploadIndex[i].toString() + r'.$chat_url}}',
              'content_type': files[i].contentType ?? 'application/octet-stream',
              'file_size': files[i].size > 0 ? files[i].size : (files[i].bytes?.length ?? 0),
            },
        ],
      },
      label: 'Attach files',
    ));
  }
  return steps;
}

/// Builds a step to edit an existing chat message's text body.
OfflineStep buildChatEditMessageStep({
  required String messageId,
  required String body,
}) {
  return _jsonStep(
    'PATCH',
    '/api/v1/chat/messages/' + messageId,
    {'body': body},
    label: 'Edit message',
  );
}

/// Builds the steps for a Difference of Cost thread message with a file.
Future<List<OfflineStep>> buildDocMessageSteps({
  required String docId,
  required String body,
  required OfflineChatFile file,
  String? clientMessageId,
}) async {
  final steps = <OfflineStep>[];
  var name = file.name;
  dynamic storage;
  if (file.isUploaded) {
    name = file.uploadedName ?? file.name;
    storage = file.uploadedUrl;
  } else {
    steps.add(await _uploadStep(file));
    storage = r'{{s0.$chat_url}}';
    name = r'{{s0.$chat_filename}}';
  }
  steps.add(_jsonStep(
    'POST',
    '/api/v1/chat/docs/' + docId + '/messages',
    {
      'body': body,
      'attachments': [
        {
          'file_name': name,
          'storage_path': storage,
          'content_type': file.contentType ?? 'application/octet-stream',
          'file_size': file.size > 0 ? file.size : (file.bytes?.length ?? 0),
        },
      ],
    },
    clientIdField: 'client_message_id',
    clientId: clientMessageId ?? newOfflineId(),
    label: 'Send DOC message',
  ));
  return steps;
}

/// Builds the steps for creating or updating a Difference of Cost with a PDF.
Future<List<OfflineStep>> buildDocPdfSteps({
  required bool update,
  required String id,
  required Map<String, dynamic> body,
  required OfflineChatFile pdf,
}) async {
  final steps = <OfflineStep>[];
  final b = Map<String, dynamic>.from(body);
  if (pdf.isUploaded) {
    b['pdf_url'] = pdf.uploadedUrl;
    b['pdf_name'] = pdf.uploadedName ?? pdf.name;
  } else {
    steps.add(await _uploadStep(pdf));
    b['pdf_url'] = r'{{s0.$chat_url}}';
    b['pdf_name'] = r'{{s0.$chat_filename}}';
  }
  steps.add(_jsonStep(
    update ? 'PATCH' : 'POST',
    update ? '/api/v1/chat/docs/' + id : '/api/v1/chat/sales-sop/' + id + '/docs',
    b,
    clientIdField: update ? null : 'client_upload_id',
    label: update ? 'Update DOC' : 'Create DOC',
  ));
  return steps;
}
