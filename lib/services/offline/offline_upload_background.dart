import 'dart:io';
import 'dart:ui' show DartPluginRegistrant;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import 'offline_upload_queue.dart';

/// Schedules/cancels OS-managed background execution for queued offline uploads
/// when the app is closed or backgrounded.
class OfflineBackgroundScheduler {
  OfflineBackgroundScheduler._();

  static const MethodChannel _channel =
      MethodChannel('buildahome/offline_upload_bg');

  @visibleForTesting
  static Future<void> Function()? debugSchedule;
  @visibleForTesting
  static Future<void> Function()? debugCancel;
  @visibleForTesting
  static Future<bool> Function()? debugIsBackgroundRunning;

  static bool get _isMobilePlatform =>
      !kIsWeb && (Platform.isAndroid || Platform.isIOS);

  static Future<void> schedule() async {
    if (debugSchedule != null) {
      try {
        await debugSchedule!();
      } catch (_) {}
      return;
    }
    if (!_isMobilePlatform) return;
    try {
      await _channel.invokeMethod<dynamic>('schedule');
    } on MissingPluginException {
      // Headless or unit test environment without host activity/plugin.
    } catch (e) {
      debugPrint('[OfflineUploads] background schedule failed: $e');
    }
  }

  static Future<void> cancel() async {
    if (debugCancel != null) {
      try {
        await debugCancel!();
      } catch (_) {}
      return;
    }
    if (!_isMobilePlatform) return;
    try {
      await _channel.invokeMethod<dynamic>('cancel');
    } on MissingPluginException {
      // Headless or unit test environment without host activity/plugin.
    } catch (e) {
      debugPrint('[OfflineUploads] background cancel failed: $e');
    }
  }

  static Future<bool> isBackgroundRunning() async {
    if (debugIsBackgroundRunning != null) {
      try {
        return await debugIsBackgroundRunning!();
      } catch (_) {
        return false;
      }
    }
    if (!_isMobilePlatform) return false;
    try {
      final res =
          await _channel.invokeMethod<bool>('isBackgroundRunning');
      return res ?? false;
    } on MissingPluginException {
      return false;
    } catch (_) {
      return false;
    }
  }
}

/// Headless Dart entrypoint invoked from Android WorkManager or iOS
/// BGTaskScheduler when network becomes available while the app is closed.
Future<void> runOfflineUploadBackgroundEntrypoint() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    DartPluginRegistrant.ensureInitialized();
  } catch (_) {}

  String status = 'retry';
  try {
    status = await OfflineUploads.instance.runBackgroundPass();
  } catch (e) {
    debugPrint('[OfflineUploads] background pass error: $e');
    status = 'retry';
  }

  const workerChannel = MethodChannel('buildahome/offline_upload_bg_worker');
  try {
    await workerChannel.invokeMethod<void>('complete', {'status': status});
  } catch (e) {
    debugPrint('[OfflineUploads] failed reporting background completion: $e');
  }
}
