import 'package:flutter/material.dart';

import '../app_navigator.dart';
import '../services/offline/offline_upload_queue.dart';

/// Small floating status pill for queued uploads. Hidden when the queue is
/// empty, so screens look exactly as before when nothing is waiting.
class OfflineUploadBannerHost extends StatelessWidget {
  const OfflineUploadBannerHost({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Stack(
      textDirection: TextDirection.ltr,
      children: [
        child,
        Positioned(
          left: 0,
          right: 0,
          bottom: 0,
          child: SafeArea(
            top: false,
            child: AnimatedBuilder(
              animation: OfflineUploads.instance,
              builder: (context, _) {
                final groups = OfflineUploads.instance.groups;
                if (groups.isEmpty) return const SizedBox.shrink();
                return _OfflinePill(groups: groups);
              },
            ),
          ),
        ),
      ],
    );
  }
}

String offlineGroupStatusLabel(OfflineGroup g, {required bool online}) {
  switch (g.status) {
    case OfflineStepStatus.uploading:
      return 'Uploading';
    case OfflineStepStatus.uploaded:
      return 'Uploaded';
    case OfflineStepStatus.failed:
      return 'Failed – tap to retry';
    case OfflineStepStatus.waiting:
      if (g.pausedForLogin) return 'Waiting for you to sign in again';
      return online ? 'Waiting to upload' : 'Waiting for network';
  }
}

class _OfflinePill extends StatelessWidget {
  const _OfflinePill({required this.groups});
  final List<OfflineGroup> groups;

  @override
  Widget build(BuildContext context) {
    final q = OfflineUploads.instance;
    final failed = groups.where((g) => g.status == OfflineStepStatus.failed).length;
    final uploading =
        groups.where((g) => g.status == OfflineStepStatus.uploading).length;
    final waiting = groups
        .where((g) => g.status == OfflineStepStatus.waiting)
        .length;
    final uploaded =
        groups.where((g) => g.status == OfflineStepStatus.uploaded).length;
    String text;
    Color color;
    IconData icon;
    if (failed > 0) {
      text = '${failed} upload${failed == 1 ? '' : 's'} failed – tap to retry';
      color = const Color(0xFFB3261E);
      icon = Icons.error_outline;
    } else if (uploading > 0) {
      text = 'Uploading ${uploading}…';
      color = const Color(0xFF1F4E79);
      icon = Icons.cloud_upload_outlined;
    } else if (waiting > 0) {
      text = q.online
          ? '${waiting} waiting to upload'
          : '${waiting} waiting for network';
      color = const Color(0xFF8A5A00);
      icon = q.online ? Icons.schedule : Icons.wifi_off_rounded;
    } else {
      text = '${uploaded} uploaded';
      color = const Color(0xFF1E7B34);
      icon = Icons.cloud_done_outlined;
    }
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: const EdgeInsets.only(bottom: 72),
        child: Material(
          color: color,
          borderRadius: BorderRadius.circular(20),
          elevation: 3,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                borderRadius: BorderRadius.circular(20),
                onTap: () => showOfflineUploadsSheet(context),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    14,
                    8,
                    (failed == 0 && uploading == 0 && waiting == 0 && uploaded > 0)
                        ? 6
                        : 14,
                    8,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(icon, size: 18, color: Colors.white),
                      const SizedBox(width: 8),
                      Text(
                        text,
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 13,
                          decoration: TextDecoration.none,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (failed == 0 && uploading == 0 && waiting == 0 && uploaded > 0)
                InkWell(
                  borderRadius: BorderRadius.circular(20),
                  onTap: () => OfflineUploads.instance.clearUploaded(),
                  child: const Padding(
                    padding: EdgeInsets.fromLTRB(4, 8, 10, 8),
                    child: Icon(Icons.close, size: 16, color: Colors.white),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> showOfflineUploadsSheet(BuildContext context) {
  final navContext = globalNavigatorKey.currentContext ?? context;
  if (Navigator.maybeOf(navContext) == null) return Future<void>.value();
  return showModalBottomSheet<void>(
    context: navContext,
    isScrollControlled: true,
    builder: (sheetContext) {
      return SafeArea(
        child: AnimatedBuilder(
          animation: OfflineUploads.instance,
          builder: (context, _) {
            final groups = OfflineUploads.instance.groups;
            final online = OfflineUploads.instance.online;
            return ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.of(context).size.height * 0.7,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const Padding(
                    padding: EdgeInsets.fromLTRB(16, 16, 16, 8),
                    child: Text(
                      'Uploads saved on this phone',
                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
                    ),
                  ),
                  if (groups.isEmpty)
                    const Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('Nothing waiting.'),
                    ),
                  Flexible(
                    child: ListView.separated(
                      shrinkWrap: true,
                      itemCount: groups.length,
                      separatorBuilder: (_, __) => const Divider(height: 1),
                      itemBuilder: (context, index) {
                        final g = groups[index];
                        final label = offlineGroupStatusLabel(g, online: online);
                        final failed = g.status == OfflineStepStatus.failed;
                        final reason = g.lastError == kOfflinePausedLogin
                            ? null
                            : g.lastError;
                        return ListTile(
                          leading: Icon(
                            failed
                                ? Icons.error_outline
                                : g.status == OfflineStepStatus.uploaded
                                    ? Icons.cloud_done_outlined
                                    : Icons.cloud_upload_outlined,
                            color: failed ? const Color(0xFFB3261E) : null,
                          ),
                          title: Text(g.title),
                          subtitle: Text(
                            failed && (reason ?? '').isNotEmpty
                                ? '${label}\n${reason}'
                                : label,
                          ),
                          onTap: failed
                              ? () => OfflineUploads.instance.retryGroup(g.groupId)
                              : null,
                          trailing: g.status == OfflineStepStatus.uploaded
                              ? null
                              : IconButton(
                                  tooltip: 'Remove',
                                  icon: const Icon(Icons.delete_outline),
                                  onPressed: () => OfflineUploads.instance
                                      .discardGroup(g.groupId),
                                ),
                        );
                      },
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(8),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      children: [
                        if (groups.any((g) => g.status == OfflineStepStatus.uploaded))
                          TextButton(
                            onPressed: () => OfflineUploads.instance.clearUploaded(),
                            child: const Text('Clear completed'),
                          ),
                        TextButton(
                          onPressed: () => Navigator.of(sheetContext).pop(),
                          child: const Text('Close'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            );
          },
        ),
      );
    },
  );
}
