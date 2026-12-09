import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var uploads: UploadManager
    @EnvironmentObject var jobs: DeviceJobs
    @Environment(\.scenePhase) private var phase
    @State private var rootTab = DemoData.arg("-demoRoot") ?? "videos"

    var body: some View {
        Group {
            switch app.phase {
            case .loading:
                ProgressView()
            case .signedOut:
                LoginView()
            case .signedIn:
                // 等批准的账号也进主界面：能在手机上分析自己的录像，批准后才看得到别人分享的
                if app.me?.isActive == true || app.me?.canAnalyzeOnPhone == true { main } else { PendingView() }
            }
        }
        .task { await app.start() }
        .onChange(of: phase) { _, p in
            guard app.phase == .signedIn else { return }
            if p == .active {
                uploads.resume()
                jobs.appBecameActive()
                Task { await app.refreshMe(); await store.refresh() }
            } else if p == .background {
                store.stop()
                jobs.appWentToBackground()
                AppDelegate.scheduleRefresh()
            }
        }
        .onChange(of: app.phase) { _, p in
            if p == .signedIn { uploads.resume(); jobs.pump() }
            if p == .signedOut { store.videos = []; store.loaded = false }
        }
    }

    @ViewBuilder
    private var main: some View {
        if Theme.isNight { NightHomeView() } else { tabs }
    }

    private var tabs: some View {
        TabView(selection: $rootTab) {
            VideoListView().tabItem { Label("录像", systemImage: "video") }.tag("videos")
            SettingsView().tabItem { Label("设置", systemImage: "gearshape") }.tag("settings")
        }
    }
}

/// New accounts wait until an admin approves them on the website (成员).
struct PendingView: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(app.me?.status == "disabled" ? "这个账号已停用" : "等管理员批准", systemImage: "hourglass")
                            .font(.headline)
                        Text(app.me?.status == "disabled"
                             ? "请联系管理员。"
                             : "新账号要管理员在网站的「成员」里批准后才能用。批准后下拉或点下面的按钮刷新。")
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 6)
                    Button("刷新") { Task { await app.refreshMe() } }
                }
                AccountSection()
            }
            .refreshable { await app.refreshMe() }
            .navigationTitle("Badminton Analysis")
        }
    }
}
