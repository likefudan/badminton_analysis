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
    @ObservedObject private var language = AppLanguage.shared

    var body: some Scene {
        WindowGroup {
            RootView()
                .tint(Night.tint)
                .dynamicTypeSize(...DynamicTypeSize.accessibility1)   // 再大一行只剩几个字，排不下
                .preferredColorScheme(.dark)   // 只有深色一种样子，不跟系统的浅色模式走
                .environmentObject(app)
                .environmentObject(store)
                .environmentObject(jobs)
                .environment(\.locale, language.locale)
        }
    }
}

final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        SelfTest.startIfAsked()
        PerfTest.startIfAsked()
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
