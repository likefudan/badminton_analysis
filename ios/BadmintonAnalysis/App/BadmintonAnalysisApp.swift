import BackgroundTasks
import SwiftUI
import UIKit
import UserNotifications

@main
struct BadmintonAnalysisApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var app = AppState()
    @StateObject private var store = VideoStore()
    @StateObject private var uploads = UploadManager.shared
    @StateObject private var jobs = DeviceJobs.shared
    @AppStorage("uiStyle") private var style = "night"

    var body: some Scene {
        WindowGroup {
            RootView()
                .id(style) // rebuild every screen when the style is switched
                .tint(style == "native" ? Color.blue : style == "night" ? Night.yellow : Color.accentColor)
                .preferredColorScheme(style == "night" ? .dark : nil)
                .environmentObject(app)
                .environmentObject(store)
                .environmentObject(uploads)
                .environmentObject(jobs)
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    static let refreshTask = "dev.llmat.badmintonanalysis.refresh"

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        SelfTest.startIfAsked()
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTask, using: nil) { task in
            Self.scheduleRefresh()
            let work = Task { await VideoStore.backgroundCheck(); task.setTaskCompleted(success: true) }
            task.expirationHandler = { work.cancel() }
        }
        // Recordings analysed on the phone: go on with a paused one while the phone charges.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: DeviceJobs.laterTask, using: .main) { task in
            MainActor.assumeIsolated { DeviceJobs.shared.runLater(task) }
        }
        // Reconnect to the background upload session (iOS may have relaunched us for its events).
        MainActor.assumeIsolated { UploadManager.shared.resume() }
        return true
    }

    /// iOS woke the app because background uploads finished: keep the handler until the session's
    /// events are delivered (UploadManager calls it), so the next parts / 「complete」 can be sent.
    func application(_ application: UIApplication, handleEventsForBackgroundURLSession identifier: String, completionHandler: @escaping () -> Void) {
        guard identifier == UploadManager.sessionId else { completionHandler(); return }
        MainActor.assumeIsolated {
            UploadManager.shared.backgroundCompletion = completionHandler
            UploadManager.shared.resume()
        }
    }

    /// Ask iOS for an occasional background check, to notify when the Mac finishes a clip.
    static func scheduleRefresh() {
        let r = BGAppRefreshTaskRequest(identifier: refreshTask)
        r.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(r)
    }

    // Show notifications while the app is open too.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
