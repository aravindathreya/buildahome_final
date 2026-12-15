import 'chat_v1_api.dart';
import '../services/offline/offline_upload_queue.dart';
import '../services/offline/offline_chat_steps.dart';
import 'chat_v1_models.dart';

/// Difference of Cost service — backed by `/api/v1/chat` DOC APIs (web sync).
class ChatV1DocStore {
  ChatV1DocStore._();
  static final ChatV1DocStore instance = ChatV1DocStore._();

  final _api = ChatV1Api.instance;

  Future<List<ChatV1DocRequest>> list(
    String salesSopId, {
    String? query,
  }) async {
    final rows = await _api.listDocs(salesSopId, query: query);
    return rows.map(ChatV1DocRequest.fromJson).toList();
  }

  Future<ChatV1DocRequest> getById(String docId) async {
    final raw = await _api.getDoc(docId);
    var doc = ChatV1DocRequest.fromJson(raw);
    if (doc.messages.isEmpty) {
      try {
        final msgs = await _api.listDocMessages(docId);
        if (msgs.isNotEmpty) {
          doc = doc.copyWith(
            messages: msgs.map(ChatV1DocMessage.fromJson).toList(),
            messageCount: msgs.length,
          );
        }
      } catch (_) {}
    }
    return doc;
  }

  Future<List<Map<String, dynamic>>> listMainCriticalActivities(
    String salesSopId, {
    bool incompleteOnly = true,
  }) {
    return _api.listMainCriticalActivities(
      salesSopId,
      incompleteOnly: incompleteOnly,
    );
  }

  Future<ChatV1DocRequest> create({
    required String salesSopId,
    required String description,
    required num amount,
    String notes = '',
    String? pdfName,
    List<int>? pdfBytes,
    bool causesDelay = false,
    String? delayActivityId,
    String? delayActivityLabel,
    int? delayDays,
  }) async {
    String? pdfUrl;
    var resolvedName = pdfName;
    final bil77HasPdf =
        pdfBytes != null && pdfName != null && pdfName.isNotEmpty;
    final bil77Body = <String, dynamic>{
      'description': description,
      'amount': amount,
      if (notes.isNotEmpty) 'notes': notes,
      'causes_delay': causesDelay,
        if (causesDelay && delayActivityId != null && delayActivityId.isNotEmpty)
          'delay_activity_id': delayActivityId,
        if (causesDelay &&
            delayActivityLabel != null &&
            delayActivityLabel.isNotEmpty)
          'delay_activity_label': delayActivityLabel,
        if (causesDelay && delayDays != null) 'delay_days': delayDays,
    };
    if (bil77HasPdf && !await OfflineUploads.instance.isOnline()) {
      await _bil77QueueDocPdf(
        update: false,
        id: salesSopId,
        body: bil77Body,
        pdfBytes: pdfBytes,
        pdfName: pdfName,
      );
    }
    try {
    if (pdfBytes != null && pdfName != null && pdfName.isNotEmpty) {
      final upload = await _api.uploadDiscussionAttachment(
        bytes: pdfBytes,
        fileName: pdfName,
      );
      pdfUrl = discussionUploadUrl(upload) ?? '';
      if (pdfUrl.isEmpty) {
        throw ChatV1ApiException('PDF upload failed');
      }
      resolvedName =
          (upload?['filename'] ?? upload?['file_name'] ?? pdfName).toString();
    }
    final raw = await _api.createDoc(
      salesSopId,
      description: description,
      amount: amount,
      notes: notes,
      pdfName: resolvedName,
      pdfUrl: pdfUrl,
      causesDelay: causesDelay,
      delayActivityId: delayActivityId,
      delayActivityLabel: delayActivityLabel,
      delayDays: delayDays,
    );
    return ChatV1DocRequest.fromJson(raw);
    } catch (e) {
      if (bil77HasPdf && e is! OfflineUploadQueued && await offlineShouldQueue(e)) {
        await _bil77QueueDocPdf(
          update: false,
          id: salesSopId,
          body: bil77Body,
          pdfBytes: pdfBytes,
          pdfName: pdfName,
          uploadedUrl: pdfUrl,
          uploadedName: resolvedName,
        );
      }
      rethrow;
    }
  }

  /// Saves changes to an existing Difference of Cost.
  /// A new PDF is uploaded only when [pdfBytes] is set. [clearPdf] removes
  /// the current file. Otherwise the existing PDF is left as it is.
  Future<ChatV1DocRequest> update({
    required String docId,
    required String description,
    required num amount,
    String notes = '',
    String? pdfName,
    List<int>? pdfBytes,
    bool clearPdf = false,
    bool causesDelay = false,
    String? delayActivityId,
    String? delayActivityLabel,
    int? delayDays,
  }) async {
    String? pdfUrl;
    String? resolvedName;
    final bil77HasPdf =
        pdfBytes != null && pdfName != null && pdfName.isNotEmpty;
    final bil77Body = <String, dynamic>{
      'description': description,
      'amount': amount,
      if (notes.isNotEmpty) 'notes': notes,
      'causes_delay': causesDelay,
        if (causesDelay && delayActivityId != null && delayActivityId.isNotEmpty)
          'delay_activity_id': delayActivityId,
        if (causesDelay &&
            delayActivityLabel != null &&
            delayActivityLabel.isNotEmpty)
          'delay_activity_label': delayActivityLabel,
        if (causesDelay && delayDays != null) 'delay_days': delayDays,
    };
    if (bil77HasPdf && !await OfflineUploads.instance.isOnline()) {
      await _bil77QueueDocPdf(
        update: true,
        id: docId,
        body: bil77Body,
        pdfBytes: pdfBytes,
        pdfName: pdfName,
      );
    }
    try {
    if (pdfBytes != null && pdfName != null && pdfName.isNotEmpty) {
      final upload = await _api.uploadDiscussionAttachment(
        bytes: pdfBytes,
        fileName: pdfName,
      );
      pdfUrl = discussionUploadUrl(upload) ?? '';
      if (pdfUrl.isEmpty) {
        throw ChatV1ApiException('PDF upload failed');
      }
      resolvedName =
          (upload?['filename'] ?? upload?['file_name'] ?? pdfName).toString();
    } else if (clearPdf) {
      resolvedName = '';
      pdfUrl = '';
    }
    final raw = await _api.updateDoc(
      docId,
      description: description,
      amount: amount,
      notes: notes,
      pdfName: resolvedName,
      pdfUrl: pdfUrl,
      causesDelay: causesDelay,
      delayActivityId: delayActivityId,
      delayActivityLabel: delayActivityLabel,
      delayDays: delayDays,
    );
    return ChatV1DocRequest.fromJson(raw);
    } catch (e) {
      if (bil77HasPdf && e is! OfflineUploadQueued && await offlineShouldQueue(e)) {
        await _bil77QueueDocPdf(
          update: true,
          id: docId,
          body: bil77Body,
          pdfBytes: pdfBytes,
          pdfName: pdfName,
          uploadedUrl: pdfUrl,
          uploadedName: resolvedName,
        );
      }
      rethrow;
    }
  }

  Future<void> _bil77QueueDocPdf({
    required bool update,
    required String id,
    required Map<String, dynamic> body,
    required List<int> pdfBytes,
    required String pdfName,
    String? uploadedUrl,
    String? uploadedName,
  }) async {
    final steps = await buildDocPdfSteps(
      update: update,
      id: id,
      body: body,
      pdf: OfflineChatFile(
        name: pdfName,
        bytes: pdfBytes,
        size: pdfBytes.length,
        contentType: 'application/pdf',
        uploadedUrl: uploadedUrl,
        uploadedName: uploadedName,
      ),
    );
    await OfflineUploads.instance.enqueue(
      kind: update ? 'doc_update' : 'doc_create',
      title: (update ? 'DOC update: ' : 'New DOC: ') + pdfName,
      steps: steps,
    );
    throw const OfflineUploadQueued('doc');
  }

  Future<ChatV1DocRequest> approve(String docId) async {
    final raw = await _api.approveDoc(docId);
    return ChatV1DocRequest.fromJson(raw);
  }

  Future<ChatV1DocMessage> sendMessage(
    String docId, {
    required String body,
    List<Map<String, dynamic>>? attachments,
    List<int>? mentionedUserIds,
    String? clientMessageId,
  }) async {
    final raw = await _api.sendDocMessage(
      docId,
      body: body,
      attachments: attachments,
      mentionedUserIds: mentionedUserIds,
      clientMessageId: clientMessageId,
    );
    return ChatV1DocMessage.fromJson(raw);
  }
}
