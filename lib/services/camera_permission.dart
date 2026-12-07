import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../app_theme.dart';
import 'location_service.dart';
import 'permission_disclosure.dart';

const MethodChannel _cameraSettingsChannel =
    MethodChannel('buildahome/notification_settings');

/// Asks for camera access before the camera is opened.
///
/// On Android, tapping "Allow" on the disclosure popup opens the app's
/// system Settings page directly (matching the Profile permission buttons)
/// and waits for the user to return. On iOS, requests once first when
/// undetermined so iOS exposes the Camera/Microphone toggles in Settings.
Future<bool> ensureCameraPermission(
  BuildContext context, {
  bool includeMicrophone = false,
}) async {
  if (!Platform.isAndroid && !Platform.isIOS) return true;
  if (await _hasRequiredAccess(includeMicrophone: includeMicrophone)) {
    return true;
  }

  var acceptedDisclosure = false;
  try {
    final needsPrompt = await _willShowSystemPrompt(Permission.camera) ||
        (includeMicrophone &&
            await _willShowSystemPrompt(Permission.microphone));
    print(
      '[CameraPermission] needsPrompt=$needsPrompt includeMicrophone=$includeMicrophone',
    );
    if (needsPrompt) {
      if (!context.mounted) return false;
      final settingsDone = Completer<void>();
      var startedFromCallback = false;
      acceptedDisclosure = await showPermissionDisclosure(
        includeMicrophone
            ? PermissionDisclosure.cameraAndMicrophone
            : PermissionDisclosure.camera,
        context: context,
        onAccepted: Platform.isAndroid
            ? () async {
                startedFromCallback = true;
                try {
                  await _openSettingsAndWaitForReturn();
                } finally {
                  if (!settingsDone.isCompleted) settingsDone.complete();
                }
              }
            : null,
      );
      print('[CameraPermission] acceptedDisclosure=$acceptedDisclosure');
      if (!acceptedDisclosure) return false;

      if (Platform.isAndroid) {
        if (!startedFromCallback) {
          await Future<void>.delayed(const Duration(milliseconds: 450));
        }
        if (startedFromCallback) {
          await settingsDone.future;
        } else {
          await _openSettingsAndWaitForReturn();
        }
        return _hasRequiredAccess(
          includeMicrophone: includeMicrophone,
          retryAfterResume: true,
        );
      }

      // Wait for the disclosure dialog route to finish closing before
      // requesting on iOS.
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }

    if (Platform.isIOS) {
      final cameraAllowed = await _requestIfNeeded(Permission.camera);
      final microphoneAllowed =
          includeMicrophone ? await _requestIfNeeded(Permission.microphone) : true;
      if (cameraAllowed && microphoneAllowed) return true;
    }
  } catch (e) {
    print('[CameraPermission] error: $e');
  }

  var cameraMissing = true;
  var microphoneMissing = includeMicrophone;
  try {
    final camStatus = await Permission.camera.status;
    cameraMissing = !_isAllowed(camStatus);
    if (includeMicrophone) {
      final micStatus = await Permission.microphone.status;
      microphoneMissing = !_isAllowed(micStatus);
    }
  } catch (_) {}

  if (!cameraMissing && !microphoneMissing) return true;

  // The user already tapped "Allow" on our Camera access disclosure, yet
  // permission is still not granted. Take them straight to the phone's App
  // Settings page.
  if (acceptedDisclosure) {
    await Future<void>.delayed(const Duration(milliseconds: 250));
    await _openSettingsAndWaitForReturn();
    return _hasRequiredAccess(
      includeMicrophone: includeMicrophone,
      retryAfterResume: true,
    );
  }

  if (context is! Element || !context.mounted) return false;

  final promptSettingsDone = Completer<void>();
  var promptStartedFromCallback = false;
  final openSettings = await _promptToOpenSettings(
    context,
    cameraMissing: cameraMissing,
    microphoneMissing: microphoneMissing,
    onAccepted: Platform.isAndroid
        ? () async {
            promptStartedFromCallback = true;
            try {
              await _openSettingsAndWaitForReturn();
            } finally {
              if (!promptSettingsDone.isCompleted) {
                promptSettingsDone.complete();
              }
            }
          }
        : null,
  );
  if (openSettings != true) return false;
  if (Platform.isAndroid) {
    if (!promptStartedFromCallback) {
      await Future<void>.delayed(const Duration(milliseconds: 450));
    }
    if (promptStartedFromCallback) {
      await promptSettingsDone.future;
    } else {
      await _openSettingsAndWaitForReturn();
    }
    return _hasRequiredAccess(
      includeMicrophone: includeMicrophone,
      retryAfterResume: true,
    );
  }
  // Wait for the alert dialog route to finish closing so iOS does not
  // ignore opening Settings.
  await Future<void>.delayed(const Duration(milliseconds: 400));
  await _openSettingsAndWaitForReturn();
  return _hasRequiredAccess(
    includeMicrophone: includeMicrophone,
    retryAfterResume: true,
  );
}

Future<bool> _hasRequiredAccess({
  required bool includeMicrophone,
  bool retryAfterResume = false,
}) async {
  Future<bool> checkOnce() async {
    try {
      final cameraOk = _isAllowed(await Permission.camera.status);
      if (!includeMicrophone) return cameraOk;
      return cameraOk && _isAllowed(await Permission.microphone.status);
    } catch (_) {
      return false;
    }
  }

  if (await checkOnce()) return true;
  if (!retryAfterResume) return false;
  await Future<void>.delayed(const Duration(milliseconds: 200));
  return checkOnce();
}

/// Settings opens on top of the app. The listener is attached first so the
/// background transition is not missed, then we wait until the user returns.
Future<void> _openSettingsAndWaitForReturn() async {
  final completer = Completer<void>();
  final leftForeground = Completer<bool>();
  var sawBackground = false;
  final observer = _ResumeObserver(
    onChange: (state) {
      if (state == AppLifecycleState.inactive ||
          state == AppLifecycleState.hidden ||
          state == AppLifecycleState.paused ||
          state == AppLifecycleState.detached) {
        sawBackground = true;
        if (!leftForeground.isCompleted) leftForeground.complete(true);
        return;
      }
      if (state == AppLifecycleState.resumed &&
          sawBackground &&
          !completer.isCompleted) {
        completer.complete();
      }
    },
  );
  WidgetsBinding.instance.addObserver(observer);
  try {
    var transitioned = false;
    if (Platform.isAndroid) {
      var nativeOpened = false;
      try {
        nativeOpened =
            (await _cameraSettingsChannel.invokeMethod<bool>('openAppDetails')) ==
                true;
      } catch (e) {
        print('[CameraPermission] openAppDetails channel error: $e');
        nativeOpened = false;
      }
      print('[CameraPermission] openAppDetails result=$nativeOpened');
      if (nativeOpened) {
        transitioned = await leftForeground.future.timeout(
          const Duration(milliseconds: 700),
          onTimeout: () => false,
        );
      }
      print('[CameraPermission] after openAppDetails transitioned=$transitioned');
    }

    if (!transitioned) {
      var bgOpened = false;
      try {
        bgOpened = await LocationService.openBackgroundLocationSettings();
      } catch (e) {
        print('[CameraPermission] openBackgroundLocationSettings error: $e');
        bgOpened = false;
      }
      print(
        '[CameraPermission] fallback openBackgroundLocationSettings=$bgOpened',
      );
      if (bgOpened) {
        transitioned = await leftForeground.future.timeout(
          const Duration(milliseconds: 700),
          onTimeout: () => false,
        );
        print(
          '[CameraPermission] after openBackgroundLocationSettings transitioned=$transitioned',
        );
      }
    }

    if (!transitioned) {
      var permOpened = false;
      try {
        permOpened = await openAppSettings();
      } catch (e) {
        print('[CameraPermission] openAppSettings error: $e');
      }
      print('[CameraPermission] fallback openAppSettings=$permOpened');
    }

    await completer.future.timeout(const Duration(seconds: 3), onTimeout: () {});
    if (!completer.isCompleted && sawBackground) {
      await completer.future.timeout(
        const Duration(minutes: 5),
        onTimeout: () {},
      );
    }
  } finally {
    WidgetsBinding.instance.removeObserver(observer);
    if (!completer.isCompleted) completer.complete();
  }
}

class _ResumeObserver extends WidgetsBindingObserver {
  final void Function(AppLifecycleState state) onChange;

  _ResumeObserver({required this.onChange});

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    onChange(state);
  }
}

Future<bool> _willShowSystemPrompt(Permission permission) async {
  final status = await permission.status;
  return !_isAllowed(status) &&
      !status.isPermanentlyDenied &&
      !status.isRestricted;
}

Future<bool> _requestIfNeeded(Permission permission) async {
  var status = await permission.status;
  if (_isAllowed(status)) return true;
  if (status.isPermanentlyDenied || status.isRestricted) return false;
  status = await permission.request();
  return _isAllowed(status);
}

bool _isAllowed(PermissionStatus status) =>
    status.isGranted || status.isLimited;

Future<bool?> _promptToOpenSettings(
  BuildContext context, {
  required bool cameraMissing,
  required bool microphoneMissing,
  Future<void> Function()? onAccepted,
}) {
  final String message;
  if (cameraMissing && microphoneMissing) {
    message =
        'Camera and microphone access are required to record video. Open Settings and allow both for this app.';
  } else if (microphoneMissing) {
    message =
        'Microphone access is required to record video. Open Settings and allow the microphone for this app.';
  } else {
    message =
        'Camera access is required to take photos. Open Settings and allow the camera for this app.';
  }

  return showDialog<bool>(
    context: context,
    useRootNavigator: true,
    builder: (dialogContext) {
      return AlertDialog(
        backgroundColor: AppTheme.darkBackgroundSecondary,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Row(
          children: [
            Icon(
              Icons.photo_camera_rounded,
              color: Color(0xFFEA580C),
              size: 24,
            ),
            SizedBox(width: 12),
            Expanded(
              child: Text(
                'Permission required',
                style: TextStyle(
                  color: AppTheme.darkTextPrimary,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
          ],
        ),
        content: Text(
          message,
          style: const TextStyle(
            color: AppTheme.mutedGrey,
            fontWeight: FontWeight.w500,
            height: 1.4,
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text(
              'Cancel',
              style: TextStyle(
                color: AppTheme.mutedGrey,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          ElevatedButton(
            onPressed: () {
              print(
                '[CameraPermission] Open Settings tapped hasOnAccepted=${onAccepted != null}',
              );
              Navigator.of(dialogContext).pop(true);
              final openSettings = onAccepted;
              if (openSettings == null) return;
              unawaited(
                Future<void>.delayed(
                  const Duration(milliseconds: 400),
                  openSettings,
                ),
              );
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
            child: const Text('Open Settings'),
          ),
        ],
      );
    },
  );
}
