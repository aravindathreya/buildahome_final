package buildahome.buildahome

import android.content.Intent
import android.os.Build
import android.os.Bundle
import android.provider.Settings
import android.util.Log
import android.view.WindowManager
import androidx.annotation.NonNull
import androidx.core.view.WindowCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugins.GeneratedPluginRegistrant

class MainActivity: FlutterActivity() {
  override fun onCreate(savedInstanceState: Bundle?) {
    // Match Flutter's edge-to-edge layout so the native splash and first
    // Flutter frame share the same vertical center (avoids a top jump).
    WindowCompat.setDecorFitsSystemWindows(window, false)

    // Block screenshots / screen recording / recents preview for all views.
    window.setFlags(
      WindowManager.LayoutParams.FLAG_SECURE,
      WindowManager.LayoutParams.FLAG_SECURE
    )

    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
      // Android 12+ otherwise animates the splash upward on dismiss.
      splashScreen.setOnExitAnimationListener { splashScreenView ->
        splashScreenView.remove()
      }
    }

    super.onCreate(savedInstanceState)
  }

  override fun onStart() {
    super.onStart()
    OfflineUploadBackgroundState.isForegroundActive = true
  }

  override fun onStop() {
    OfflineUploadBackgroundState.isForegroundActive = false
    super.onStop()
  }

  override fun configureFlutterEngine(@NonNull flutterEngine: FlutterEngine) {
    GeneratedPluginRegistrant.registerWith(flutterEngine)
    MethodChannel(
      flutterEngine.dartExecutor.binaryMessenger,
      "buildahome/notification_settings"
    ).setMethodCallHandler { call, result ->
      when (call.method) {
        "enabled" -> {
          val enabled = androidx.core.app.NotificationManagerCompat
            .from(this)
            .areNotificationsEnabled()
          result.success(enabled)
        }
        "open" -> {
          runOnUiThread {
            val opened = openAppNotificationOrDetailsSettings()
            result.success(opened)
          }
        }
        "openAppDetails" -> {
          runOnUiThread {
            val opened = openAppDetailsSettings()
            result.success(opened)
          }
        }
        else -> result.notImplemented()
      }
    }
    MethodChannel(
      flutterEngine.dartExecutor.binaryMessenger,
      "buildahome/offline_upload_bg"
    ).setMethodCallHandler { call, result ->
      when (call.method) {
        "schedule" -> {
          OfflineUploadScheduler.schedule(applicationContext)
          result.success(true)
        }
        "cancel" -> {
          OfflineUploadScheduler.cancel(applicationContext)
          result.success(true)
        }
        "isBackgroundRunning" -> {
          result.success(OfflineUploadBackgroundState.isBackgroundWorkerRunning)
        }
        else -> result.notImplemented()
      }
    }
  }

  private fun openAppNotificationOrDetailsSettings(): Boolean {
    val notificationIntent = Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS).apply {
      putExtra(Settings.EXTRA_APP_PACKAGE, packageName)
      putExtra("app_package", packageName)
      putExtra("app_uid", applicationInfo.uid)
    }
    if (tryStartSettingsIntent(notificationIntent)) {
      return true
    }
    return openAppDetailsSettings()
  }

  private fun openAppDetailsSettings(): Boolean {
    val detailsIntent = Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS).apply {
      addCategory(Intent.CATEGORY_DEFAULT)
      data = android.net.Uri.fromParts("package", packageName, null)
    }
    return tryStartSettingsIntent(detailsIntent)
  }

  private fun tryStartSettingsIntent(intent: Intent): Boolean {
    return try {
      startActivity(intent)
      Log.d("BuildahomeSettings", "Started ${intent.action}")
      true
    } catch (e: Exception) {
      Log.w("BuildahomeSettings", "Direct startActivity failed for ${intent.action}: ${e.message}")
      try {
        intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        startActivity(intent)
        Log.d("BuildahomeSettings", "Started ${intent.action}")
        true
      } catch (e2: Exception) {
        Log.w("BuildahomeSettings", "Fallback startActivity failed for ${intent.action}: ${e2.message}")
        false
      }
    }
  }
}
