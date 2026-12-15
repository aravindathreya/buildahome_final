import UIKit
import UserNotifications
import BackgroundTasks
import Flutter

@main
@objc class AppDelegate: FlutterAppDelegate {
  private let bgTaskIdentifier = "com.buildahome.buildahome"
  private var isBackgroundWorkerRunning = false
  private var activeBackgroundEngine: FlutterEngine?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplicationLaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if #available(iOS 13.0, *) {
      BGTaskScheduler.shared.register(forTaskWithIdentifier: bgTaskIdentifier, using: nil) { task in
        guard let processingTask = task as? BGProcessingTask else {
          task.setTaskCompleted(success: false)
          return
        }
        self.handleOfflineUploadBackgroundTask(task: processingTask)
      }
    }
    let launched = super.application(application, didFinishLaunchingWithOptions: launchOptions)
    if let controller = window?.rootViewController as? FlutterViewController {
      let channel = FlutterMethodChannel(
        name: "buildahome/notification_settings",
        binaryMessenger: controller.binaryMessenger
      )
      channel.setMethodCallHandler { call, result in
        if call.method == "open" {
          self.openNotificationSettings(result: result)
        } else if call.method == "enabled" {
          UNUserNotificationCenter.current().getNotificationSettings { settings in
            let on = settings.authorizationStatus == .authorized
              || settings.authorizationStatus == .provisional
            DispatchQueue.main.async {
              result(on)
            }
          }
        } else {
          result(FlutterMethodNotImplemented)
        }
      }

      let offlineBgChannel = FlutterMethodChannel(
        name: "buildahome/offline_upload_bg",
        binaryMessenger: controller.binaryMessenger
      )
      offlineBgChannel.setMethodCallHandler { call, result in
        switch call.method {
        case "schedule":
          self.scheduleOfflineUploadBackgroundTask()
          result(true)
        case "cancel":
          self.cancelOfflineUploadBackgroundTask()
          result(true)
        case "isBackgroundRunning":
          result(self.isBackgroundWorkerRunning)
        default:
          result(FlutterMethodNotImplemented)
        }
      }
    }
    return launched
  }

  private func scheduleOfflineUploadBackgroundTask() {
    if #available(iOS 13.0, *) {
      let request = BGProcessingTaskRequest(identifier: bgTaskIdentifier)
      request.requiresNetworkConnectivity = true
      request.requiresExternalPower = false
      do {
        try BGTaskScheduler.shared.submit(request)
      } catch {
        NSLog("[OfflineUploadBg] Failed to submit BGProcessingTaskRequest: \(error)")
      }
    }
  }

  private func cancelOfflineUploadBackgroundTask() {
    if #available(iOS 13.0, *) {
      BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: bgTaskIdentifier)
    }
  }

  @available(iOS 13.0, *)
  private func handleOfflineUploadBackgroundTask(task: BGProcessingTask) {
    if isBackgroundWorkerRunning {
      task.setTaskCompleted(success: true)
      return
    }
    isBackgroundWorkerRunning = true
    let engine = FlutterEngine(name: "offline_upload_bg")
    activeBackgroundEngine = engine
    var completed = false

    let finish: (Bool) -> Void = { success in
      DispatchQueue.main.async {
        if completed { return }
        completed = true
        self.activeBackgroundEngine?.destroyContext()
        self.activeBackgroundEngine = nil
        self.isBackgroundWorkerRunning = false
        task.setTaskCompleted(success: success)
      }
    }

    task.expirationHandler = {
      self.scheduleOfflineUploadBackgroundTask()
      finish(false)
    }

    let workerChannel = FlutterMethodChannel(
      name: "buildahome/offline_upload_bg_worker",
      binaryMessenger: engine.binaryMessenger
    )
    workerChannel.setMethodCallHandler { call, result in
      if call.method == "complete" {
        let args = call.arguments as? [String: Any]
        let status = args?["status"] as? String ?? "done"
        result(nil)
        if status == "retry" {
          self.scheduleOfflineUploadBackgroundTask()
        }
        finish(status == "done")
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    let ran = engine.run(withEntrypoint: "offlineUploadBackgroundMain")
    if !ran {
      scheduleOfflineUploadBackgroundTask()
      finish(false)
      return
    }
    GeneratedPluginRegistrant.register(with: engine)
  }

  private func openNotificationSettings(result: @escaping FlutterResult) {
    let urlString: String
    if #available(iOS 16.0, *) {
      urlString = UIApplication.openNotificationSettingsURLString
    } else {
      urlString = UIApplicationOpenSettingsURLString
    }
    guard let url = URL(string: urlString) else {
      result(false)
      return
    }
    UIApplication.shared.open(url, options: [:]) { opened in
      result(opened)
    }
  }
}
