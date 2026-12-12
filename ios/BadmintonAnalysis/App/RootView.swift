import SwiftUI

/// The app opens straight into the recordings on this phone: no account is needed. Signing in is
/// only for the optional AI report (ReviewTab, Settings).
struct RootView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var jobs: DeviceJobs
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var language = AppLanguage.shared

    var body: some View {
        // 换了语言后整页按新语言重建（「我」关上的时候，免得把正在选语言的那页也关掉）
        NightHomeView().id(language.homeLang)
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
