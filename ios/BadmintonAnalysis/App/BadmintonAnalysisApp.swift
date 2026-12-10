import BackgroundTasks
import SwiftUI
import UIKit
import UserNotifications

@main
struct BadmintonAnalysisApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @StateObject private var app = AppState()
    @StateObject private var store = VideoStore()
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
                .environmentObject(jobs)
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        SelfTest.startIfAsked()
        // Recordings analysed on the phone: go on with a paused one while the phone charges.
        BGTaskScheduler.shared.register(forTaskWithIdentifier: DeviceJobs.laterTask, using: .main) { task in
            MainActor.assumeIsolated { DeviceJobs.shared.runLater(task) }
        }
        return true
    }

    // Show notifications while the app is open too.
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
