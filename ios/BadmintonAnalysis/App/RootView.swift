import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var uploads: UploadManager
    @EnvironmentObject var jobs: DeviceJobs
    @Environment(\.scenePhase) private var phase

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

    private var main: some View {
        TabView {
            VideoListView()
                .safeAreaInset(edge: .top) { if app.me?.isPending == true { PendingBanner() } }
                .tabItem { Label("录像", systemImage: "video") }
            SettingsView().tabItem { Label("设置", systemImage: "gearshape") }
        }
    }
}

/// Shown above the list while the account waits for approval: it can already analyse on this iPhone.
struct PendingBanner: View {
    @EnvironmentObject var app: AppState

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "hourglass").foregroundStyle(.secondary)
            Text("可以先在这台手机上分析自己的录像。管理员批准后，还能看到别人分享给你的录像。")
                .font(.footnote).foregroundStyle(.secondary)
            Spacer(minLength: 0)
            Button { Task { await app.refreshMe() } } label: { Image(systemName: "arrow.clockwise") }
                .font(.footnote)
        }
        .padding(.horizontal, 16).padding(.vertical, 8)
        .background(.bar)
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
