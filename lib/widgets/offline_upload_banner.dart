import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../app_navigator.dart';
import '../services/offline/offline_upload_navigator.dart';
import '../services/offline/offline_upload_queue.dart';

final ValueNotifier<bool> _offlineSheetOpen = ValueNotifier<bool>(false);
int _offlineAuthScreenCount = 0;
final ValueNotifier<int> _offlineAuthScreenDepth = ValueNotifier<int>(0);

void _publishOfflineAuthDepth() {
  final phase = SchedulerBinding.instance.schedulerPhase;
  if (phase == SchedulerPhase.idle ||
      phase == SchedulerPhase.postFrameCallbacks) {
    _offlineAuthScreenDepth.value = _offlineAuthScreenCount;
  } else {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _offlineAuthScreenDepth.value = _offlineAuthScreenCount;
    });
  }
}

/// Small floating status pill for queued uploads. Hidden when the queue is
/// empty, signed out, on login/auth screens, keyboard is open, or a queue
/// sheet is open.
class OfflineUploadBannerHost extends StatelessWidget {
  const OfflineUploadBannerHost({super.key, required this.child});

  final Widget child;

  static void enterAuthScreen() {
    _offlineAuthScreenCount++;
    _publishOfflineAuthDepth();
  }

  static void leaveAuthScreen() {
    if (_offlineAuthScreenCount > 0) {
      _offlineAuthScreenCount--;
    }
    _publishOfflineAuthDepth();
  }

  @visibleForTesting
  static void debugResetAuthSuppression() {
    _offlineAuthScreenCount = 0;
    _offlineAuthScreenDepth.value = 0;
  }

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
              animation: Listenable.merge([
                _offlineSheetOpen,
                _offlineAuthScreenDepth,
              ]),
              builder: (context, _) {
                if (_offlineSheetOpen.value ||
                    _offlineAuthScreenDepth.value > 0 ||
                    _offlineAuthScreenCount > 0 ||
                    MediaQuery.viewInsetsOf(context).bottom > 0) {
                  return const SizedBox.shrink();
                }
                return AnimatedBuilder(
                  animation: OfflineUploads.instance,
                  builder: (context, _) {
                    final groups = OfflineUploads.instance.groups;
                    if (groups.isEmpty) return const SizedBox.shrink();
                    return _OfflinePill(groups: groups);
                  },
                );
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
      final waitingGroups =
          groups.where((g) => g.status == OfflineStepStatus.waiting);
      final pausedLogin = waitingGroups.every((g) => g.pausedForLogin);
      if (pausedLogin) {
        text = 'Sign in to resume uploads';
        color = const Color(0xFF8A5A00);
        icon = Icons.lock_outline;
      } else {
        text = q.online
            ? '${waiting} waiting to upload'
            : '${waiting} waiting for network';
        color = const Color(0xFF8A5A00);
        icon = q.online ? Icons.schedule : Icons.wifi_off_rounded;
      }
    } else {
      text = '${uploaded} uploaded';
      color = const Color(0xFF1E7B34);
      icon = Icons.cloud_done_outlined;
    }
    OfflineGroup? pickPrimaryNavigable() {
      for (final status in const [
        OfflineStepStatus.failed,
        OfflineStepStatus.uploading,
        OfflineStepStatus.waiting,
        OfflineStepStatus.uploaded,
      ]) {
        for (final g in groups) {
          if (g.status == status &&
              OfflineUploadNavigator.resolve(g).isValid) {
            return g;
          }
        }
      }
      return null;
    }

    final primaryNavigable = pickPrimaryNavigable();
    final showFailedClose = failed > 0;
    final showUploadedClose =
        failed == 0 && uploading == 0 && waiting == 0 && uploaded > 0;
    final showClose = showFailedClose || showUploadedClose;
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
                onTap: () {
                  if (primaryNavigable != null) {
                    OfflineUploadNavigator.open(context, primaryNavigable);
                  } else if (failed > 0) {
                    for (final g in groups) {
                      if (g.status == OfflineStepStatus.failed) {
                        OfflineUploads.instance.retryGroup(g.groupId);
                      }
                    }
                  } else if (waiting > 0) {
                    OfflineUploads.instance.kick(force: true);
                  } else if (showUploadedClose) {
                    OfflineUploads.instance.clearUploaded();
                  }
                },
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    14,
                    8,
                    showClose ? 6 : 14,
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
              if (showClose)
                Semantics(
                  button: true,
                  label:
                      showFailedClose ? 'Dismiss failed uploads' : 'Dismiss',
                  child: InkWell(
                    borderRadius: BorderRadius.circular(20),
                    onTap: () {
                      if (showFailedClose) {
                        OfflineUploads.instance.clearFailed();
                      } else {
                        OfflineUploads.instance.clearUploaded();
                      }
                    },
                    child: const Padding(
                      padding: EdgeInsets.fromLTRB(4, 8, 10, 8),
                      child: Icon(Icons.close, size: 16, color: Colors.white),
                    ),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

Future<void> showOfflineUploadsSheet(BuildContext context) async {
  final navContext = globalNavigatorKey.currentContext ?? context;
  if (Navigator.maybeOf(navContext) == null) return;
  _offlineSheetOpen.value = true;
  try {
    await showModalBottomSheet<void>(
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
                        final isUploaded =
                            g.status == OfflineStepStatus.uploaded;
                        final canOpen =
                            OfflineUploadNavigator.resolve(g).isValid;
                        final reason = g.lastError == kOfflinePausedLogin
                            ? null
                            : g.lastError;
                        final statusColor = failed
                            ? const Color(0xFFB3261E)
                            : isUploaded
                                ? const Color(0xFF1E7B34)
                                : g.status == OfflineStepStatus.uploading
                                    ? const Color(0xFF1F4E79)
                                    : const Color(0xFF8A5A00);
                        return ListTile(
                          leading: Icon(
                            failed
                                ? Icons.error_outline
                                : isUploaded
                                    ? Icons.cloud_done_outlined
                                    : Icons.cloud_upload_outlined,
                            color: statusColor,
                          ),
                          title: Text(g.title),
                          subtitle: Text(
                            failed && (reason ?? '').isNotEmpty
                                ? '${label}\n${reason}'
                                : label,
                          ),
                          onTap: () {
                            if (canOpen) {
                              Navigator.of(sheetContext).pop();
                              OfflineUploadNavigator.open(navContext, g);
                            } else if (failed) {
                              OfflineUploads.instance.retryGroup(g.groupId);
                            } else if (g.status == OfflineStepStatus.waiting) {
                              OfflineUploads.instance.kick(force: true);
                            }
                          },
                          trailing: isUploaded
                              ? (canOpen
                                  ? const Icon(Icons.chevron_right)
                                  : null)
                              : Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    if (failed)
                                      IconButton(
                                        tooltip: 'Retry',
                                        icon: const Icon(Icons.refresh),
                                        onPressed: () => OfflineUploads.instance
                                            .retryGroup(g.groupId),
                                      ),
                                    IconButton(
                                      tooltip: 'Remove',
                                      icon: const Icon(Icons.delete_outline),
                                      onPressed: () => OfflineUploads.instance
                                          .discardGroup(g.groupId),
                                    ),
                                  ],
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
                        if (groups.any((g) => g.status == OfflineStepStatus.waiting))
                          TextButton(
                            onPressed: () =>
                                OfflineUploads.instance.kick(force: true),
                            child: const Text('Upload now'),
                          ),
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
  } finally {
    _offlineSheetOpen.value = false;
  }
}
