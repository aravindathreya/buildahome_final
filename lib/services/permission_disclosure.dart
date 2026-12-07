import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../app_navigator.dart';
import '../app_theme.dart';

enum PermissionDisclosure {
  location,
  backgroundLocation,
  camera,
  cameraAndMicrophone,
  notifications,
}

/// In-app disclosure shown right before a system permission prompt.
///
/// Google Play requires the disclosure to immediately precede the runtime
/// request and the system prompt must only appear after the user accepts.
/// Returns false when the user declines or no screen is available to show it,
/// in which case the caller must not request the permission.
Future<bool> showPermissionDisclosure(
  PermissionDisclosure kind, {
  BuildContext? context,
  Future<void> Function()? onAccepted,
}) {
  final pending = _pending[kind];
  if (pending != null) return pending;
  final future = _show(kind, context, onAccepted: onAccepted)
      .whenComplete(() => _pending.remove(kind));
  _pending[kind] = future;
  return future;
}

final Map<PermissionDisclosure, Future<bool>> _pending = {};

Future<bool> _show(
  PermissionDisclosure kind,
  BuildContext? context, {
  Future<void> Function()? onAccepted,
}) async {
  final target = (context != null && context.mounted)
      ? context
      : globalNavigatorKey.currentState?.overlay?.context;
  if (target == null || !target.mounted) return false;

  final content = _contentFor(kind);
  final accepted = await showDialog<bool>(
    context: target,
    useRootNavigator: true,
    barrierDismissible: false,
    builder: (dialogContext) {
      return AlertDialog(
        backgroundColor: AppTheme.darkBackgroundSecondary,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(content.icon, color: const Color(0xFFEA580C), size: 24),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                content.title,
                style: TextStyle(
                  color: AppTheme.darkTextPrimary,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
        ),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final paragraph in content.paragraphs)
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(
                    paragraph,
                    style: const TextStyle(
                      color: AppTheme.mutedGrey,
                      fontWeight: FontWeight.w500,
                      height: 1.4,
                    ),
                  ),
                ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () {
              print('[PermissionDisclosure] Not now tapped kind=$kind');
              Navigator.of(dialogContext, rootNavigator: true).pop(false);
            },
            child: const Text(
              'Not now',
              style: TextStyle(
                color: AppTheme.mutedGrey,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () {
              print(
                '[PermissionDisclosure] Allow tapped kind=$kind hasOnAccepted=${onAccepted != null}',
              );
              Navigator.of(dialogContext, rootNavigator: true).pop(true);
              final openSettings = onAccepted;
              if (openSettings == null) return;
              unawaited(_openSettingsAfterDialogCloses(openSettings));
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.navy,
              foregroundColor: Colors.white,
              elevation: 0,
              padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 16),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            child: const Text('Allow'),
          ),
        ],
      );
    },
  );
  print('[PermissionDisclosure] showDialog completed kind=$kind accepted=$accepted');
  return accepted ?? false;
}

/// The dialog route is still closing when Allow returns. Opening settings in
/// that moment does nothing, so wait until the popup is gone.
Future<void> _openSettingsAfterDialogCloses(
  Future<void> Function() openSettings,
) async {
  print('[PermissionDisclosure] waiting 400ms before calling onAccepted');
  await Future<void>.delayed(const Duration(milliseconds: 400));
  print('[PermissionDisclosure] calling onAccepted');
  await openSettings();
}

class _DisclosureContent {
  final IconData icon;
  final String title;
  final List<String> paragraphs;

  const _DisclosureContent({
    required this.icon,
    required this.title,
    required this.paragraphs,
  });
}

_DisclosureContent _contentFor(PermissionDisclosure kind) {
  switch (kind) {
    case PermissionDisclosure.location:
      return _DisclosureContent(
        icon: Icons.location_on_rounded,
        title: 'Location access',
        paragraphs: [
          'buildAhome collects your precise location when you mark attendance, '
              'upload site photos, videos or proofs, and complete site tasks.',
          Platform.isIOS
              ? 'It is used to confirm you are at the project site and is sent to '
                  'buildAhome along with your attendance or submission. While the '
                  'app is open and you are clocked in, location may update about '
                  'every 15 minutes until you check out. It is not collected while '
                  'the app is in the background.'
              : 'It is used to confirm you are at the project site and is sent to '
                  'buildAhome along with your attendance or submission. While you '
                  'are clocked in, your location is also shared with your employer '
                  'every 15 minutes until you check out.',
          'Location is not sold or shared with advertisers. You can turn it off '
              'at any time in your device settings.',
        ],
      );
    case PermissionDisclosure.backgroundLocation:
      return _DisclosureContent(
        icon: Icons.share_location_rounded,
        title: 'Background location',
        paragraphs: [
          'buildAhome collects location data to share your attendance location '
              'with your employer every 15 minutes while you are clocked in, '
              'even when the app is closed or not in use.',
          'Location sharing stops as soon as you check out. It is not sold or '
              'shared with advertisers.',
          Platform.isIOS
              ? 'On the next screen, choose "Change to Always Allow" to enable this.'
              : 'On the next screen, choose "Allow all the time" to enable this.',
        ],
      );
    case PermissionDisclosure.camera:
      return const _DisclosureContent(
        icon: Icons.photo_camera_rounded,
        title: 'Camera access',
        paragraphs: [
          'buildAhome uses your camera to take photos that you attach to site '
              'updates, reports, tasks, payment proofs, chats and your profile '
              'picture.',
          'Photos are only taken when you tap capture and are uploaded to '
              'buildAhome only when you submit them.',
        ],
      );
    case PermissionDisclosure.cameraAndMicrophone:
      return const _DisclosureContent(
        icon: Icons.videocam_rounded,
        title: 'Camera and microphone',
        paragraphs: [
          'buildAhome uses your camera and microphone to record videos that you '
              'attach to site updates and tasks. The microphone records audio '
              'only while a video is being recorded.',
          'Videos are uploaded to buildAhome only when you submit them.',
        ],
      );
    case PermissionDisclosure.notifications:
      return const _DisclosureContent(
        icon: Icons.notifications_active_rounded,
        title: 'Notifications',
        paragraphs: [
          'buildAhome sends notifications about your tasks, approvals, '
              'messages, payments and project updates.',
          'You can turn notifications off at any time in your device settings.',
        ],
      );
  }
}
