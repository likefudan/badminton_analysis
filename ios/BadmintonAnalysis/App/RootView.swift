import SwiftUI

/// The app opens straight into the recordings on this phone: no account is needed. Signing in is
/// only for the optional AI report (ReviewTab, Settings).
struct RootView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var jobs: DeviceJobs
    @Environment(\.scenePhase) private var phase

    var body: some View {
        Group {
            if Theme.isNight { NightHomeView() } else { tabs }
        }
        .task { await app.start(); jobs.pump() }
        .onChange(of: phase) { _, p in
            if p == .active {
                jobs.appBecameActive()
                if app.isSignedIn { Task { await app.refreshMe() } }
            } else if p == .background {
                jobs.appWentToBackground()
            }
        }
    }
}

extension RootView {
    /// 旧的两种界面风格（球场绿、苹果原生）用底部标签栏；夜场从右上角头像进「我」。
    private var tabs: some View {
        TabView {
            VideoListView()
                .tabItem { Label("录像", systemImage: "video") }
            SettingsView().tabItem { Label("设置", systemImage: "gearshape") }
        }
    }
}

/// Sign in with Apple or Google, as a sheet; closes itself once signed in.
struct LoginSheet: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        LoginView()
            .overlay(alignment: .topTrailing) {
                Button { dismiss() } label: { Image(systemName: "xmark.circle.fill").font(.title2).foregroundStyle(.secondary) }
                    .padding()
            }
            .onChange(of: app.isSignedIn) { _, yes in if yes { dismiss() } }
            .onAppear { app.error = nil }
    }
}
