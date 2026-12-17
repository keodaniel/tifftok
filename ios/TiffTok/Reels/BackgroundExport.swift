import BackgroundTasks
import UIKit
import UserNotifications

/// Keeps a batch export going when Tiff leaves the app, as far as iOS allows.
///
/// iOS 26: a continued-processing task, which shows the system's progress UI and can run for minutes.
/// Older iOS: `beginBackgroundTask`, about 30 seconds. iPhones can't use the GPU in the background, so a
/// job may still stop there: the queue then waits and carries on by itself when the app is opened.
@MainActor
final class BackgroundExport {
    static let shared = BackgroundExport()

    /// Must match BGTaskSchedulerPermittedIdentifiers in project.yml.
    static var taskIdentifier: String { (Bundle.main.bundleIdentifier ?? "app") + ".reels-export" }

    /// Called when iOS takes the time back (or the person stops it from the system UI).
    var onExpire: (() -> Void)?

    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var continued: AnyObject?
    private var total = 0
    private var title = ""

    private init() {}

    /// Registers the continued-processing handler. Call once, at launch.
    static func register() {
        guard #available(iOS 26.0, *) else { return }
        BGTaskScheduler.shared.register(forTaskWithIdentifier: taskIdentifier, using: .main) { task in
            guard let task = task as? BGContinuedProcessingTask else {
                task.setTaskCompleted(success: false)
                return
            }
            MainActor.assumeIsolated { BackgroundExport.shared.attach(task) }
        }
    }

    func begin(total: Int, title: String) {
        self.total = total
        self.title = title
        UIApplication.shared.isIdleTimerDisabled = true
        if backgroundTask == .invalid {
            backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "ReelsExport") { [weak self] in
                MainActor.assumeIsolated {
                    self?.onExpire?()
                    self?.endBackgroundTask()
                }
            }
        }
        if #available(iOS 26.0, *), continued == nil, !DemoMode.isOn {
            let request = BGContinuedProcessingTaskRequest(
                identifier: Self.taskIdentifier, title: title, subtitle: "Starting")
            request.strategy = .fail
            // Not every phone or moment allows it; the foreground export carries on either way.
            try? BGTaskScheduler.shared.submit(request)
        }
    }

    /// `done` Reels finished, `fraction` of the current one.
    func update(done: Int, fraction: Double, subtitle: String) {
        guard #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask else { return }
        task.progress.totalUnitCount = Int64(max(total, 1) * 100)
        task.progress.completedUnitCount = Int64(done * 100) + Int64(max(0, min(1, fraction)) * 100)
        task.updateTitle(title, subtitle: subtitle)
    }

    /// The batch stopped. `saved` Reels made it; tell her when she isn't looking.
    func end(success: Bool, saved: Int, episodeId: String, albumName: String) {
        UIApplication.shared.isIdleTimerDisabled = false
        if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
            task.setTaskCompleted(success: success)
        }
        continued = nil
        endBackgroundTask()
        if saved > 0, UIApplication.shared.applicationState != .active {
            notify(saved: saved, episodeId: episodeId, albumName: albumName)
        }
    }

    /// Paused until the app is opened: tell her once, so she knows to come back.
    func paused(remaining: Int, episodeId: String) {
        UIApplication.shared.isIdleTimerDisabled = false
        if #available(iOS 26.0, *), let task = continued as? BGContinuedProcessingTask {
            task.setTaskCompleted(success: false)
        }
        continued = nil
        endBackgroundTask()
        let content = UNMutableNotificationContent()
        content.title = remaining == 1 ? "1 Reel still to save" : "\(remaining) Reels still to save"
        content.body = "Open \(AppInfo.name) and it carries on where it stopped."
        content.userInfo = ["episode_id": episodeId]
        post(content, id: "reels-paused-\(episodeId)")
    }

    @available(iOS 26.0, *)
    private func attach(_ task: BGContinuedProcessingTask) {
        continued = task
        task.progress.totalUnitCount = Int64(max(total, 1) * 100)
        task.expirationHandler = { [weak self] in
            Task { @MainActor in
                self?.onExpire?()
                self?.continued = nil
            }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    private func notify(saved: Int, episodeId: String, albumName: String) {
        let content = UNMutableNotificationContent()
        content.title = saved == 1 ? "1 Reel saved to Photos" : "\(saved) Reels saved to Photos"
        content.body = albumName.isEmpty ? "Ready to post." : "In the \(albumName) album, ready to post."
        content.sound = .default
        content.userInfo = ["episode_id": episodeId]
        post(content, id: "reels-saved-\(episodeId)")
    }

    private func post(_ content: UNMutableNotificationContent, id: String) {
        let request = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}
