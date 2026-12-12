import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';

import 'chat_v1_theme.dart';

enum ChatV1PendingKind { image, video, document }

/// One file staged in the chat composer before Send (web chat parity:
/// several files are uploaded and attached to ONE message).
class ChatV1PendingAttachment {
  ChatV1PendingAttachment({
    required this.id,
    required this.name,
    required this.size,
    this.path,
    this.bytes,
  }) : kind = kindForName(name);

  final String id;
  String name;
  final int size;
  final String? path;
  Uint8List? bytes;
  final ChatV1PendingKind kind;

  /// Filled once the file reached storage, so a retry never re-uploads it.
  String? uploadedUrl;
  String? uploadedName;
  String? error;
  bool uploading = false;

  bool get isUploaded => (uploadedUrl ?? '').isNotEmpty;

  static const _imageExt = {
    'jpg',
    'jpeg',
    'png',
    'gif',
    'webp',
    'bmp',
    'heic',
    'heif'
  };
  static const _videoExt = {'mp4', 'mov', 'm4v', 'webm', '3gp', 'mkv', 'avi'};

  static String extensionOf(String name) {
    final dot = name.lastIndexOf('.');
    if (dot < 0 || dot == name.length - 1) return '';
    return name.substring(dot + 1).toLowerCase();
  }

  static ChatV1PendingKind kindForName(String name) {
    final ext = extensionOf(name);
    if (_imageExt.contains(ext)) return ChatV1PendingKind.image;
    if (_videoExt.contains(ext)) return ChatV1PendingKind.video;
    return ChatV1PendingKind.document;
  }

  String get sizeLabel {
    if (size <= 0) return '';
    if (size < 1024 * 1024) return '\${(size / 1024).toStringAsFixed(0)} KB';
    return '\${(size / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

/// Horizontal tray of staged attachments shown above the composer.
class ChatV1PendingAttachmentsBar extends StatelessWidget {
  final List<ChatV1PendingAttachment> items;
  final ValueChanged<String>? onRemove;
  final bool enabled;

  const ChatV1PendingAttachmentsBar({
    super.key,
    required this.items,
    this.onRemove,
    this.enabled = true,
  });

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const SizedBox.shrink();
    final dark = ChatV1Theme.isDark(context);
    return Container(
      key: const ValueKey('chat-pending-attachments'),
      margin: const EdgeInsets.fromLTRB(11, 4, 11, 0),
      padding: const EdgeInsets.fromLTRB(8, 6, 8, 6),
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF2A2F36) : const Color(0xFFF0F2F5),
        borderRadius: BorderRadius.circular(18),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 4),
            child: Text(
              items.length == 1
                  ? '1 attachment'
                  : '\${items.length} attachments',
              style: TextStyle(
                color: ChatV1Theme.textSecondary(context),
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
          SizedBox(
            height: 92,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              itemCount: items.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) => _PendingTile(
                item: items[index],
                onRemove: enabled && onRemove != null
                    ? () => onRemove!(items[index].id)
                    : null,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PendingTile extends StatelessWidget {
  final ChatV1PendingAttachment item;
  final VoidCallback? onRemove;

  const _PendingTile({required this.item, this.onRemove});

  Widget _preview(BuildContext context) {
    final muted = ChatV1Theme.textMuted(context);
    if (item.kind == ChatV1PendingKind.image) {
      Widget fallback(Object e, StackTrace? s) =>
          Icon(Icons.broken_image_rounded, color: muted, size: 28);
      if (item.bytes != null) {
        return Image.memory(item.bytes!,
            fit: BoxFit.cover, errorBuilder: (_, e, s) => fallback(e, s));
      }
      final path = item.path;
      if (path != null && path.isNotEmpty) {
        return Image.file(File(path),
            fit: BoxFit.cover,
            cacheWidth: 200,
            errorBuilder: (_, e, s) => fallback(e, s));
      }
    }
    final icon = item.kind == ChatV1PendingKind.video
        ? Icons.videocam_rounded
        : (ChatV1PendingAttachment.extensionOf(item.name) == 'pdf'
            ? Icons.picture_as_pdf_rounded
            : Icons.insert_drive_file_rounded);
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, color: muted, size: 26),
        const SizedBox(height: 2),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 4),
          child: Text(
            item.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: TextStyle(color: muted, fontSize: 9.5),
          ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final failed = (item.error ?? '').isNotEmpty;
    return SizedBox(
      width: 76,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: Stack(
              clipBehavior: Clip.none,
              children: [
                Positioned.fill(
                  child: Container(
                    clipBehavior: Clip.antiAlias,
                    decoration: BoxDecoration(
                      color: ChatV1Theme.card(context),
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(
                        color: failed
                            ? Colors.redAccent
                            : ChatV1Theme.border(context),
                      ),
                    ),
                    child: _preview(context),
                  ),
                ),
                if (item.uploading)
                  const Positioned.fill(
                    child: Center(
                      child: SizedBox(
                        width: 22,
                        height: 22,
                        child: CircularProgressIndicator(strokeWidth: 2.4),
                      ),
                    ),
                  ),
                if (failed && !item.uploading)
                  const Positioned(
                    left: 3,
                    bottom: 3,
                    child: Icon(Icons.error_rounded,
                        color: Colors.redAccent, size: 18),
                  ),
                if (onRemove != null)
                  Positioned(
                    right: -6,
                    top: -6,
                    child: GestureDetector(
                      key: ValueKey('chat-pending-remove-\${item.id}'),
                      onTap: onRemove,
                      child: Container(
                        width: 22,
                        height: 22,
                        decoration: const BoxDecoration(
                          color: Colors.black87,
                          shape: BoxShape.circle,
                        ),
                        child: const Icon(Icons.close,
                            color: Colors.white, size: 14),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 2),
          Text(
            failed ? 'Failed' : item.sizeLabel,
            maxLines: 1,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: failed
                  ? Colors.redAccent
                  : ChatV1Theme.textSecondary(context),
              fontSize: 10,
            ),
          ),
        ],
      ),
    );
  }
}
