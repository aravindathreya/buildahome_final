package buildahome.buildahome

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import androidx.work.BackoffPolicy
import androidx.work.Constraints
import androidx.work.ExistingWorkPolicy
import androidx.work.NetworkType
import androidx.work.OneTimeWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

object OfflineUploadBackgroundState {
  @Volatile
  var isForegroundActive: Boolean = false

  @Volatile
  var isBackgroundWorkerRunning: Boolean = false
}

object OfflineUploadScheduler {
  private const val UNIQUE_WORK_NAME = "bil77_offline_upload_drain"
  private const val TAG = "OfflineUploadBg"

  fun schedule(context: Context) {
    val constraints = Constraints.Builder()
      .setRequiredNetworkType(NetworkType.CONNECTED)
      .build()
    val request = OneTimeWorkRequestBuilder<OfflineUploadBackgroundWorker>()
      .setConstraints(constraints)
      .setBackoffCriteria(BackoffPolicy.EXPONENTIAL, 30, TimeUnit.SECONDS)
      .build()
    WorkManager.getInstance(context).enqueueUniqueWork(
      UNIQUE_WORK_NAME,
      ExistingWorkPolicy.KEEP,
      request
    )
    Log.d(TAG, "Scheduled WorkManager drain ($UNIQUE_WORK_NAME)")
  }

  fun cancel(context: Context) {
    WorkManager.getInstance(context).cancelUniqueWork(UNIQUE_WORK_NAME)
    Log.d(TAG, "Cancelled WorkManager drain ($UNIQUE_WORK_NAME)")
  }
}

class OfflineUploadBackgroundWorker(
  appContext: Context,
  workerParams: WorkerParameters
) : Worker(appContext, workerParams) {

  companion object {
    private const val TAG = "OfflineUploadBg"
    private const val WORKER_CHANNEL = "buildahome/offline_upload_bg_worker"
    private const val DART_ENTRYPOINT = "offlineUploadBackgroundMain"
    private val activeWorkerLock = AtomicBoolean(false)
  }

  override fun doWork(): Result {
    if (OfflineUploadBackgroundState.isForegroundActive) {
      Log.d(TAG, "App is in foreground; skipping background drain")
      return Result.success()
    }
    if (!activeWorkerLock.compareAndSet(false, true)) {
      Log.d(TAG, "Another background upload worker is active; skipping duplicate")
      return Result.success()
    }

    OfflineUploadBackgroundState.isBackgroundWorkerRunning = true
    val mainHandler = Handler(Looper.getMainLooper())
    val completionLatch = CountDownLatch(1)
    var engine: FlutterEngine? = null
    var workerStatus = "retry"
    var startupFailed = false

    try {
      val initLatch = CountDownLatch(1)
      mainHandler.post {
        try {
          val loader = FlutterInjector.instance().flutterLoader()
          loader.startInitialization(applicationContext)
          loader.ensureInitializationComplete(applicationContext, null)

          val bgEngine = FlutterEngine(applicationContext)
          engine = bgEngine

          MethodChannel(
            bgEngine.dartExecutor.binaryMessenger,
            WORKER_CHANNEL
          ).setMethodCallHandler { call, result ->
            if (call.method == "complete") {
              workerStatus = call.argument<String>("status") ?: "done"
              result.success(null)
              completionLatch.countDown()
            } else {
              result.notImplemented()
            }
          }

          val appBundlePath = loader.findAppBundlePath()
          bgEngine.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(appBundlePath, DART_ENTRYPOINT)
          )
        } catch (t: Throwable) {
          Log.e(TAG, "Failed starting headless FlutterEngine", t)
          startupFailed = true
          completionLatch.countDown()
        } finally {
          initLatch.countDown()
        }
      }

      initLatch.await(30, TimeUnit.SECONDS)
      if (startupFailed) {
        return Result.retry()
      }

      val finishedInTime = completionLatch.await(9, TimeUnit.MINUTES)
      if (!finishedInTime) {
        Log.w(TAG, "Background upload pass timed out; scheduling retry")
        return Result.retry()
      }
      Log.d(TAG, "Background upload pass completed with status=$workerStatus")
      return if (workerStatus == "done") Result.success() else Result.retry()
    } catch (t: Throwable) {
      Log.e(TAG, "Background upload worker error", t)
      return Result.retry()
    } finally {
      val destroyLatch = CountDownLatch(1)
      val createdEngine = engine
      if (createdEngine != null) {
        mainHandler.post {
          try {
            createdEngine.destroy()
          } catch (t: Throwable) {
            Log.w(TAG, "Error destroying headless FlutterEngine", t)
          } finally {
            destroyLatch.countDown()
          }
        }
        try {
          destroyLatch.await(10, TimeUnit.SECONDS)
        } catch (_: InterruptedException) {}
      }
      OfflineUploadBackgroundState.isBackgroundWorkerRunning = false
      activeWorkerLock.set(false)
    }
  }
}
