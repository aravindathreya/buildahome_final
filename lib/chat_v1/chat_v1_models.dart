import 'package:flutter/material.dart';

import 'chat_v1_importance.dart';

enum ChatV1Filter { all, groups, tasks, unread }

enum ChatV1OpensAs { conversation, taskList, docList }

enum ChatV1MsgType {
  text,
  image,
  video,
  document,
  pdf,
  approval,
  workflow,
  differenceOfCost,
  purchaseOrder,
  indent,
  siteUpdate,
  system,
  pinned,
  taskAssignment,
}

enum ChatV1TaskStatus { pending, completed, rejected, inProgress }

class ChatV1ChatItem {
  final String id;
  final String title;
  final String subtitle;
  final String lastMessage;
  final DateTime lastActivity;
  final IconData icon;
  final Color accent;
  final int unread;
  final int mentions;
  final String? unreadMentionMessageId;
  final bool isFixed;
  final bool isPinned;
  final bool isMuted;
  final bool isOnline;
  final bool isTyping;
  final bool isDm;
  final bool isTaskHub;
  final ChatV1OpensAs opensAs;
  final String? initials;
  final String? conversationType;
  final String? contextType;
  final String? contextId;
  final int participantCount;
  final String? myRole;
  final String? hubKind; // 'tasks' | 'workflows'
  /// Server: view-only channel for this role (e.g. Billing in Upgrades & Additions).
  final bool readOnly;

  const ChatV1ChatItem({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.lastMessage,
    required this.lastActivity,
    required this.icon,
    required this.accent,
    this.unread = 0,
    this.mentions = 0,
    this.unreadMentionMessageId,
    this.isFixed = false,
    this.isPinned = false,
    this.isMuted = false,
    this.isOnline = false,
    this.isTyping = false,
    this.isDm = false,
    this.isTaskHub = false,
    this.opensAs = ChatV1OpensAs.conversation,
    this.initials,
    this.conversationType,
    this.contextType,
    this.contextId,
    this.participantCount = 0,
    this.myRole,
    this.hubKind,
    this.readOnly = false,
  });

  ChatV1ChatItem copyWith({
    int? unread,
    int? mentions,
    String? unreadMentionMessageId,
    bool mentionsSeen = false,
    bool? isPinned,
    bool? isMuted,
    bool? isTyping,
    String? lastMessage,
    DateTime? lastActivity,
  }) {
    return ChatV1ChatItem(
      id: id,
      title: title,
      subtitle: subtitle,
      lastMessage: lastMessage ?? this.lastMessage,
      lastActivity: lastActivity ?? this.lastActivity,
      icon: icon,
      accent: accent,
      unread: unread ?? this.unread,
      mentions: mentionsSeen ? 0 : (mentions ?? this.mentions),
      unreadMentionMessageId: mentionsSeen
          ? null
          : (unreadMentionMessageId ?? this.unreadMentionMessageId),
      isFixed: isFixed,
      isPinned: isPinned ?? this.isPinned,
      isMuted: isMuted ?? this.isMuted,
      isOnline: isOnline,
      isTyping: isTyping ?? this.isTyping,
      isDm: isDm,
      isTaskHub: isTaskHub,
      opensAs: opensAs,
      initials: initials,
      conversationType: conversationType,
      contextType: contextType,
      contextId: contextId,
      participantCount: participantCount,
      myRole: myRole,
      hubKind: hubKind,
      readOnly: readOnly,
    );
  }
}

class ChatV1Member {
  final String id;
  final String name;
  final String role;
  final String initials;
  final Color color;
  final bool online;
  final String? email;

  const ChatV1Member({
    required this.id,
    required this.name,
    required this.role,
    required this.initials,
    required this.color,
    this.online = false,
    this.email,
  });
}

class ChatV1Reaction {
  final String emoji;
  final int count;
  final bool mine;
  const ChatV1Reaction({
    required this.emoji,
    required this.count,
    this.mine = false,
  });
}

class ChatV1Mention {
  final String userId;
  final String? name;
  const ChatV1Mention({
    required this.userId,
    this.name,
  });
}

class ChatV1ReadSummary {
  final int readCount;
  final List<Map<String, dynamic>> reads;
  const ChatV1ReadSummary({
    this.readCount = 0,
    this.reads = const [],
  });

  factory ChatV1ReadSummary.empty() =>
      const ChatV1ReadSummary(readCount: 0, reads: []);
}

class ChatV1Message {
  final String id;
  final String authorId;
  final String authorName;
  final String authorInitials;
  final Color authorColor;
  final String body;
  final DateTime sentAt;
  final ChatV1MsgType type;
  final bool isMine;
  final bool delivered;
  final bool read;
  final bool edited;
  final bool isPinned;
  final String? replyPreview;
  final String? fileName;
  final String? fileMeta;
  final List<ChatV1Reaction> reactions;
  final Map<String, dynamic>? card;
  final String? parentMessageId;
  final bool isDeleted;
  final String? conversationId;
  final String? senderRole;
  final List<ChatV1Attachment> attachments;
  final List<ChatV1Mention> mentions;

  /// Distinguishes an authoritative empty API list from omitted metadata.
  final bool mentionsResolved;
  final ChatV1ReadSummary readSummary;

  const ChatV1Message({
    required this.id,
    required this.authorId,
    required this.authorName,
    required this.authorInitials,
    required this.authorColor,
    required this.body,
    required this.sentAt,
    required this.type,
    this.isMine = false,
    this.delivered = true,
    this.read = false,
    this.edited = false,
    this.isPinned = false,
    this.replyPreview,
    this.fileName,
    this.fileMeta,
    this.reactions = const [],
    this.card,
    this.parentMessageId,
    this.isDeleted = false,
    this.conversationId,
    this.senderRole,
    this.attachments = const [],
    this.mentions = const [],
    this.mentionsResolved = false,
    this.readSummary = const ChatV1ReadSummary(),
  });

  String get copyableText {
    final visible = ChatV1Importance.parse(body).body;
    if (visible.trim().isNotEmpty &&
        !visible.trim().toLowerCase().startsWith('uploaded:')) {
      return visible;
    }
    if (fileName != null && fileName!.isNotEmpty) return fileName!;
    return body;
  }

  ChatV1Message copyWith({
    List<ChatV1Attachment>? attachments,
    ChatV1MsgType? type,
    String? fileName,
    String? fileMeta,
    String? body,
    bool? edited,
    bool? isPinned,
    bool? isDeleted,
    bool? read,
    String? replyPreview,
    String? parentMessageId,
    List<ChatV1Reaction>? reactions,
    List<ChatV1Mention>? mentions,
    bool? mentionsResolved,
    ChatV1ReadSummary? readSummary,
  }) {
    return ChatV1Message(
      id: id,
      authorId: authorId,
      authorName: authorName,
      authorInitials: authorInitials,
      authorColor: authorColor,
      body: body ?? this.body,
      sentAt: sentAt,
      type: type ?? this.type,
      isMine: isMine,
      delivered: delivered,
      read: read ?? this.read,
      edited: edited ?? this.edited,
      isPinned: isPinned ?? this.isPinned,
      replyPreview: replyPreview ?? this.replyPreview,
      fileName: fileName ?? this.fileName,
      fileMeta: fileMeta ?? this.fileMeta,
      reactions: reactions ?? this.reactions,
      card: card,
      parentMessageId: parentMessageId ?? this.parentMessageId,
      isDeleted: isDeleted ?? this.isDeleted,
      conversationId: conversationId,
      senderRole: senderRole,
      attachments: attachments ?? this.attachments,
      mentions: mentions ?? this.mentions,
      mentionsResolved:
          mentionsResolved ?? (mentions != null || this.mentionsResolved),
      readSummary: readSummary ?? this.readSummary,
    );
  }
}

/// Add one reader to a sender's already-loaded message receipt.
/// Returns null for a message that does not belong to this sender or a reader
/// already present in its receipt list.
ChatV1Message? applyChatV1ReadReceipt(
  ChatV1Message message, {
  required String readerId,
  String? readAt,
}) {
  final uid = readerId.trim();
  if (!message.isMine || uid.isEmpty) return null;
  final current = message.readSummary;
  if (current.reads.any((row) => (row['user_id'] ?? '').toString() == uid)) {
    return null;
  }
  final reads = [
    ...current.reads,
    {
      'user_id': uid,
      if (readAt != null && readAt.isNotEmpty) 'read_at': readAt
    },
  ];
  final nextCount = current.readCount + 1;
  final count = reads.length > nextCount ? reads.length : nextCount;
  return message.copyWith(
    read: true,
    readSummary: ChatV1ReadSummary(readCount: count, reads: reads),
  );
}

class ChatV1Attachment {
  final String id;
  final String? messageId;
  final String fileName;
  final String contentType;
  final int fileSize;
  final String storagePath;

  /// Local-only bytes for instant preview before / without network.
  final List<int>? previewBytes;

  const ChatV1Attachment({
    required this.id,
    required this.fileName,
    required this.contentType,
    required this.storagePath,
    this.messageId,
    this.fileSize = 0,
    this.previewBytes,
  });

  bool get isImage {
    if (contentType.toLowerCase().startsWith('image/')) return true;
    final n = fileName.toLowerCase();
    return n.endsWith('.png') ||
        n.endsWith('.jpg') ||
        n.endsWith('.jpeg') ||
        n.endsWith('.webp') ||
        n.endsWith('.gif') ||
        n.endsWith('.heic') ||
        n.endsWith('.bmp');
  }

  bool get isVideo => contentType.toLowerCase().startsWith('video/');
  bool get isPdf =>
      contentType.toLowerCase().contains('pdf') ||
      fileName.toLowerCase().endsWith('.pdf');

  String get displayExt {
    final dot = fileName.lastIndexOf('.');
    if (dot < 0 || dot == fileName.length - 1) {
      if (isPdf) return 'PDF';
      if (isImage) return 'IMG';
      return 'FILE';
    }
    return fileName.substring(dot + 1).toUpperCase();
  }
}

/// Preview text for conversation list rows (avoids Dart records for SDK 2.17).
class ChatV1LastMessagePreview {
  final String label;
  final bool isEmpty;
  const ChatV1LastMessagePreview({
    required this.label,
    required this.isEmpty,
  });
}

/// Task row that opens a Difference of Cost chat, not a task conversation.
const String kChatV1DocCreatedContext = 'difference_of_cost';

class ChatV1TaskItem {
  final String id;
  final String title;
  final String category;
  final ChatV1TaskStatus status;
  final int unread;
  final int mentions;
  final String? unreadMentionMessageId;
  final int discussions;
  final String assignee;
  final String assigneeRole;
  final String assigneeInitials;
  final DateTime? lastActivity;
  final String? conversationId;
  final String? contextType;
  final String? contextId;
  final String? lastMessagePreview;
  final bool hasMessages;
  final bool isWorkflow;

  const ChatV1TaskItem({
    required this.id,
    required this.title,
    required this.category,
    required this.status,
    required this.assignee,
    this.assigneeRole = '',
    required this.assigneeInitials,
    this.lastActivity,
    this.unread = 0,
    this.mentions = 0,
    this.unreadMentionMessageId,
    this.discussions = 0,
    this.conversationId,
    this.contextType,
    this.contextId,
    this.lastMessagePreview,
    this.hasMessages = false,
    this.isWorkflow = false,
  });

  String get kindLabel {
    if (contextType == kChatV1DocCreatedContext) return 'Difference of Cost';
    return isWorkflow ? 'Workflow task' : 'Project task';
  }

  /// "Role · Name" when both exist; otherwise whichever is available.
  String get assigneeLabel {
    final name = assignee.trim();
    final role = assigneeRole.trim();
    if (name.isEmpty && role.isEmpty) return '';
    if (name.isEmpty) return role;
    if (role.isEmpty) return name;
    return '$role · $name';
  }

  ChatV1TaskItem copyWith({
    int? unread,
    int? mentions,
    String? unreadMentionMessageId,
    bool mentionsSeen = false,
    DateTime? lastActivity,
    String? lastMessagePreview,
    bool? hasMessages,
  }) {
    return ChatV1TaskItem(
      id: id,
      title: title,
      category: category,
      status: status,
      assignee: assignee,
      assigneeRole: assigneeRole,
      assigneeInitials: assigneeInitials,
      lastActivity: lastActivity ?? this.lastActivity,
      unread: unread ?? this.unread,
      mentions: mentionsSeen ? 0 : (mentions ?? this.mentions),
      unreadMentionMessageId: mentionsSeen
          ? null
          : (unreadMentionMessageId ?? this.unreadMentionMessageId),
      discussions: discussions,
      conversationId: conversationId,
      contextType: contextType,
      contextId: contextId,
      lastMessagePreview: lastMessagePreview ?? this.lastMessagePreview,
      hasMessages: hasMessages ?? this.hasMessages,
      isWorkflow: isWorkflow,
    );
  }
}

class ChatV1ErpTaskDetails {
  final String erpTaskId;
  final String title;
  final String status;
  final String statusDisplay;
  final String? category;
  final String? assignedToName;
  final String? assignedToRole;
  final String? dueDateDisplay;
  final String? noteResponseTitle;
  final List<ChatV1NoteResponseItem> noteItems;
  final List<ChatV1TaskFile> attachments;
  final String? responseAuthorName;
  final String? responseAuthorRole;
  final String? responseAtDisplay;

  const ChatV1ErpTaskDetails({
    required this.erpTaskId,
    required this.title,
    required this.status,
    required this.statusDisplay,
    this.category,
    this.assignedToName,
    this.assignedToRole,
    this.dueDateDisplay,
    this.noteResponseTitle,
    this.noteItems = const [],
    this.attachments = const [],
    this.responseAuthorName,
    this.responseAuthorRole,
    this.responseAtDisplay,
  });

  /// "Role · Name" when both exist; empty when neither is set.
  String get assigneeLabel {
    final name = assignedToName?.trim() ?? '';
    final role = assignedToRole?.trim() ?? '';
    if (name.isEmpty && role.isEmpty) return '';
    if (name.isEmpty) return role;
    if (role.isEmpty) return name;
    return '$role · $name';
  }
}

class ChatV1NoteResponseItem {
  final String label;
  final String value;
  final String comment;
  const ChatV1NoteResponseItem({
    required this.label,
    required this.value,
    this.comment = '',
  });
}

class ChatV1TaskFile {
  final String name;
  final String url;
  const ChatV1TaskFile({required this.name, required this.url});
}

class ChatV1ConvMeta {
  final String id;
  final String title;
  final String subtitle;
  final IconData icon;
  final Color accent;
  final List<ChatV1Member> members;
  final String description;
  final bool isTask;
  final ChatV1TaskItem? task;
  final String? pinnedBanner;
  final String? conversationType;
  final String? contextType;
  final String? contextId;
  final String? focusMessageId;
  final bool readOnly;

  const ChatV1ConvMeta({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.icon,
    required this.accent,
    required this.members,
    required this.description,
    this.isTask = false,
    this.task,
    this.pinnedBanner,
    this.conversationType,
    this.contextType,
    this.contextId,
    this.focusMessageId,
    this.readOnly = false,
  });
}

class ChatV1SearchHit {
  final String id;
  final String title;
  final String subtitle;
  final String category;
  final IconData icon;
  const ChatV1SearchHit({
    required this.id,
    required this.title,
    required this.subtitle,
    required this.category,
    required this.icon,
  });
}

enum ChatV1DocStatus { pending, approved, rejected }

class ChatV1DocMessage {
  final String id;
  final String author;
  final String body;
  final DateTime createdAt;
  final bool own;
  final List<ChatV1Attachment> attachments;

  const ChatV1DocMessage({
    required this.id,
    required this.author,
    required this.body,
    required this.createdAt,
    required this.own,
    this.attachments = const [],
  });

  factory ChatV1DocMessage.fromJson(Map<String, dynamic> raw) {
    final atts = <ChatV1Attachment>[];
    final rawAtts = raw['attachments'];
    if (rawAtts is List) {
      for (final a in rawAtts) {
        if (a is Map) {
          atts.add(ChatV1Attachment(
            id: (a['id'] ?? '').toString(),
            fileName: (a['file_name'] ?? a['name'] ?? 'file').toString(),
            contentType: (a['content_type'] ?? '').toString(),
            fileSize: a['file_size'] is num
                ? (a['file_size'] as num).toInt()
                : int.tryParse('${a['file_size']}') ?? 0,
            storagePath:
                (a['storage_path'] ?? a['url'] ?? a['path'] ?? '').toString(),
          ));
        }
      }
    }
    return ChatV1DocMessage(
      id: (raw['id'] ?? '').toString(),
      author: (raw['author'] ?? raw['author_name'] ?? '').toString(),
      body: (raw['body'] ?? raw['text'] ?? '').toString(),
      createdAt: parseChatDateTime(raw['created_at'] ?? raw['createdAt']) ??
          DateTime.now(),
      own: raw['own'] == true,
      attachments: atts,
    );
  }
}

/// Difference of Cost request from `/api/v1/chat/.../docs`.
class ChatV1DocRequest {
  final String id;
  final String? salesSopId;
  final String description;
  final double amount;
  final String notes;
  final String? pdfName;
  final String? pdfUrl;
  final String createdBy;
  final DateTime createdAt;
  final DateTime updatedAt;
  final ChatV1DocStatus status;
  final bool unread;
  final int unreadCount;
  final bool canApprove;
  final int messageCount;
  final List<ChatV1DocMessage> messages;
  final bool causesDelay;
  final String? delayActivityId;
  final String? delayActivityLabel;
  final int? delayDays;

  const ChatV1DocRequest({
    required this.id,
    required this.description,
    required this.amount,
    required this.createdBy,
    required this.createdAt,
    required this.updatedAt,
    this.salesSopId,
    this.notes = '',
    this.pdfName,
    this.pdfUrl,
    this.status = ChatV1DocStatus.pending,
    this.unread = false,
    this.unreadCount = 0,
    this.canApprove = false,
    this.messageCount = 0,
    this.messages = const [],
    this.causesDelay = false,
    this.delayActivityId,
    this.delayActivityLabel,
    this.delayDays,
  });

  String get statusLabel {
    switch (status) {
      case ChatV1DocStatus.pending:
        return 'Pending Approval';
      case ChatV1DocStatus.approved:
        return 'Approved';
      case ChatV1DocStatus.rejected:
        return 'Rejected';
    }
  }

  ChatV1DocRequest copyWith({
    String? description,
    double? amount,
    String? notes,
    String? pdfName,
    String? pdfUrl,
    DateTime? updatedAt,
    ChatV1DocStatus? status,
    bool? unread,
    bool? canApprove,
    int? messageCount,
    int? unreadCount,
    List<ChatV1DocMessage>? messages,
    bool? causesDelay,
    String? delayActivityId,
    String? delayActivityLabel,
    int? delayDays,
  }) {
    return ChatV1DocRequest(
      id: id,
      salesSopId: salesSopId,
      description: description ?? this.description,
      amount: amount ?? this.amount,
      notes: notes ?? this.notes,
      pdfName: pdfName ?? this.pdfName,
      pdfUrl: pdfUrl ?? this.pdfUrl,
      createdBy: createdBy,
      createdAt: createdAt,
      updatedAt: updatedAt ?? this.updatedAt,
      status: status ?? this.status,
      unread: unread ?? this.unread,
      unreadCount: unreadCount ?? this.unreadCount,
      canApprove: canApprove ?? this.canApprove,
      messageCount: messageCount ?? this.messageCount,
      messages: messages ?? this.messages,
      causesDelay: causesDelay ?? this.causesDelay,
      delayActivityId: delayActivityId ?? this.delayActivityId,
      delayActivityLabel: delayActivityLabel ?? this.delayActivityLabel,
      delayDays: delayDays ?? this.delayDays,
    );
  }

  factory ChatV1DocRequest.fromJson(Map<String, dynamic> raw) {
    final statusRaw = (raw['status'] ?? 'pending').toString().toLowerCase();
    ChatV1DocStatus status;
    if (statusRaw == 'approved') {
      status = ChatV1DocStatus.approved;
    } else if (statusRaw == 'rejected') {
      status = ChatV1DocStatus.rejected;
    } else {
      status = ChatV1DocStatus.pending;
    }
    final msgs = <ChatV1DocMessage>[];
    final rawMsgs = raw['messages'];
    if (rawMsgs is List) {
      for (final m in rawMsgs) {
        if (m is Map) {
          msgs.add(ChatV1DocMessage.fromJson(Map<String, dynamic>.from(m)));
        }
      }
    }
    final amountRaw = raw['amount'];
    double amount = 0;
    if (amountRaw is num) {
      amount = amountRaw.toDouble();
    } else {
      amount = double.tryParse(amountRaw?.toString() ?? '') ?? 0;
    }

    String createdBy = (raw['created_by_name'] ?? '').toString();
    if (createdBy.isEmpty) {
      final cb = raw['created_by'];
      if (cb is Map) {
        createdBy = (cb['name'] ?? '').toString();
      } else if (cb != null) {
        createdBy = cb.toString();
      }
    }

    final countRaw = raw['message_count'];
    int messageCount = msgs.length;
    if (countRaw is num) {
      messageCount = countRaw.toInt();
    } else if (countRaw != null) {
      messageCount = int.tryParse(countRaw.toString()) ?? msgs.length;
    }

    final delayMeta = raw['delay_meta'] is Map
        ? Map<String, dynamic>.from(raw['delay_meta'] as Map)
        : <String, dynamic>{};
    final causesDelay =
        raw['causes_delay'] == true || delayMeta['causes_delay'] == true;
    int? delayDays;
    final delayDaysRaw = raw['delay_days'] ?? delayMeta['delay_days'];
    if (delayDaysRaw is num) {
      delayDays = delayDaysRaw.toInt();
    } else if (delayDaysRaw != null) {
      delayDays = int.tryParse(delayDaysRaw.toString());
    }

    return ChatV1DocRequest(
      id: (raw['id'] ?? '').toString(),
      salesSopId: raw['sales_sop_id']?.toString(),
      description: (raw['description'] ?? '').toString(),
      amount: amount,
      notes: (raw['notes'] ?? '').toString(),
      pdfName: (raw['pdf_name'] ?? raw['pdfName'])?.toString(),
      pdfUrl: (raw['pdf_url'] ?? raw['pdfDataUrl'] ?? raw['pdf_data_url'])
          ?.toString(),
      createdBy: createdBy,
      createdAt: parseChatDateTime(raw['created_at'] ?? raw['createdAt']) ??
          DateTime.now(),
      updatedAt: parseChatDateTime(raw['updated_at'] ?? raw['updatedAt']) ??
          DateTime.now(),
      status: status,
      unread: raw['unread'] == true,
      unreadCount: int.tryParse((raw['unread_count'] ?? '0').toString()) ?? 0,
      canApprove: raw['can_approve'] == true,
      messageCount: messageCount,
      messages: msgs,
      causesDelay: causesDelay,
      delayActivityId:
          (raw['delay_activity_id'] ?? delayMeta['delay_activity_id'])
              ?.toString(),
      delayActivityLabel:
          (raw['delay_activity_label'] ?? delayMeta['delay_activity_label'])
              ?.toString(),
      delayDays: delayDays,
    );
  }
}

/// Same UTC-naive rule as [ChatV1Utils.parseDate], kept here to avoid a
/// circular import with chat_v1_utils.dart.
DateTime? parseChatDateTime(dynamic value) {
  if (value == null) return null;
  if (value is DateTime) return value;
  var raw = value.toString().trim();
  if (raw.isEmpty || raw.toLowerCase() == 'null') return null;
  if (raw.endsWith('Z') ||
      raw.endsWith('z') ||
      RegExp(r'[+-]\d{2}:?\d{2}$').hasMatch(raw)) {
    return DateTime.tryParse(raw);
  }
  if (raw.contains(' ') && !raw.contains('T')) {
    raw = raw.replaceFirst(' ', 'T');
  }
  return DateTime.tryParse('${raw}Z') ?? DateTime.tryParse(raw);
}


/// Single source of truth for the "Update and Doc" channel unread badge.
///
/// The conversation list already carries the DOC total for this viewer, and so
/// does the DOC list. They describe the SAME messages, so the badge must be one
/// of them, never their sum. [docsUnreadTotal] wins when the DOC list loaded
/// (it is refreshed after reads); otherwise keep what the server list said.
int resolveDocChannelUnread({
  required int serverChannelUnread,
  required int docsUnreadTotal,
  required bool docsLoaded,
}) {
  final value = docsLoaded ? docsUnreadTotal : serverChannelUnread;
  return value < 0 ? 0 : value;
}
