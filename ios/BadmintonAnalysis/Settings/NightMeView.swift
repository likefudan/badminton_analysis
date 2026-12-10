import SwiftUI

/// 夜场风格的「我」（从首页右上角头像进）：这台手机上的录像占了多少空间、默认打法、可选的账号（只有 AI 教练要）、帮助。
/// App 不登录就能用，所以账号放在后面，占用空间放最前面。
struct NightMeView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var jobs: DeviceJobs
    @Environment(\.dismiss) private var dismiss
    @AppStorage("uploadMode") private var mode = "doubles"
    @AppStorage("uiStyle") private var style = "night"
    @AppStorage("detectorOnGPU") private var detectorOnGPU = false
    @State private var usage: Usage?
    @State private var ai: AIInfo?
    @State private var showLogin = false
    @State private var confirmDelete = false
    @State private var showBench = false
    @State private var error: String?
    @State private var path: [Page] = DemoData.arg("-demoMe").flatMap(Page.init(rawValue:)).map { [$0] } ?? []

    enum Page: String, Hashable { case storage, filming }

    /// 头像里的字：登录了用名字的第一个字。
    static func initial(_ me: Me?) -> String? {
        guard let me else { return nil }
        let n = (me.name?.isEmpty == false ? me.name : me.email) ?? ""
        return n.first.map { String($0).uppercased() }
    }

    struct Usage: Equatable {
        struct Item: Equatable, Identifiable { var id: String; var title: String; var sub: String; var bytes: Int64 }
        var videos: Int64 = 0      // 回合视频
        var data: Int64 = 0        // 数据、截图、逐帧结果
        var models: Int64 = 0
        var free: Int64?
        var items: [Item] = []
        var total: Int64 { videos + data + models }
    }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    profile
                    VStack(spacing: 8) { NightSectionTitle("占用空间"); storage }
                    VStack(spacing: 8) {
                        NightSectionTitle("分析")
                        NightGroup {
                            NightRow(title: "默认打法", sub: "选新录像时先选上这个") {
                                Picker("默认打法", selection: $mode) {
                                    Text("双打").tag("doubles")
                                    Text("单打").tag("singles")
                                }
                                .pickerStyle(.segmented).frame(width: 132)
                            }
                        }
                    }
                    VStack(spacing: 8) { NightSectionTitle("AI 教练（可选）"); account }
                    VStack(spacing: 8) {
                        NightSectionTitle("帮助")
                        NightGroup {
                            NavigationLink(value: Page.filming) { NightRow(icon: "camera", title: "怎么拍效果好") }
                            link("questionmark.circle", "帮助和反馈", "support.html")
                            link("hand.raised", "隐私政策", "privacy.html")
                            link("doc.text", "服务条款", "terms.html")
                            NightRow(icon: "info.circle", title: "版本") {
                                Text(Bundle.main.versionText).font(.system(size: 15)).foregroundStyle(Night.secondary)
                            }
                        }
                    }
                    // 开发工具只给开发版和超级管理员看：上架版里普通用户（和审核员）看不到
                    if SettingsView.isDebugBuild || app.me?.isOwner == true { developer }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 32)
            }
            .background(Night.bg.ignoresSafeArea())
            .navigationTitle("我")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(Night.bg, for: .navigationBar)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            .navigationDestination(for: Page.self) { page in
                Group {
                    switch page {
                    case .storage: NightStoragePage()
                    case .filming: filmingPage
                    }
                }
                .background(Night.bg.ignoresSafeArea())
                .navigationBarTitleDisplayMode(.inline)
                .toolbarBackground(Night.bg, for: .navigationBar)
            }
            .sheet(isPresented: $showLogin) { LoginSheet() }
            .fullScreenCover(isPresented: $showBench) {
                BenchmarkView()
                    .overlay(alignment: .topLeading) {
                        Button { showBench = false } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                            .padding(.leading, 16).padding(.top, 4)
                    }
            }
            .confirmationDialog("删除账号？", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("永久删除账号", role: .destructive) {
                    Task { do { try await app.deleteAccount() } catch { self.error = "删除失败：" + error.localizedDescription } }
                }
            } message: {
                Text("会删除你的账号和登录记录，删除后不能恢复。手机里的录像和分析结果不受影响。")
            }
            .task(id: Self.key(jobs)) { usage = await Self.measure(jobs) }
            .task(id: app.isSignedIn) {
                if app.isSignedIn { ai = try? await APIClient.shared.get(AIInfo.self, "/app/review") } else { ai = nil }
            }
        }
        .preferredColorScheme(.dark)
    }

    // MARK: 头像和一行概况

    private var profile: some View {
        HStack(spacing: 14) {
            Group {
                if let c = Self.initial(app.me) { Text(c).font(.system(size: 24, weight: .bold)) } else { Image(systemName: "person.fill").font(.system(size: 24)) }
            }
            .foregroundStyle(Night.onYellow)
            .frame(width: 60, height: 60).background(Night.yellow, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(app.isSignedIn ? (app.me?.name?.isEmpty == false ? app.me!.name! : app.me?.email ?? "已登录") : "这台 iPhone 上的录像")
                    .font(.system(size: 22, weight: .bold)).foregroundStyle(Night.text).lineLimit(1)
                Text(summary).font(.system(size: 14)).foregroundStyle(Night.secondary)
            }
        }
        .padding(.horizontal, 4)
    }

    private var summary: String {
        guard let latest = store.videos.first else { return "还没有分析过录像" }
        let day = latest.shotAt.formatted(.dateTime.month().day().locale(Locale(identifier: "zh_CN")))
        return "\(store.videos.count) 段录像 · 最近一次 \(day)"
    }

    // MARK: 占用空间

    private static func gb(_ n: Int64) -> (String, String) {
        let x = Double(n)
        if x >= 1e9 { return (String(format: "%.1f", x / 1e9), "GB") }
        return (String(format: "%.0f", x / 1e6), "MB")
    }

    @ViewBuilder
    private var storage: some View {
        if let u = usage {
            let total = Self.gb(u.total)
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(total.0).font(Night.num(34)).foregroundStyle(Night.text)
                        Text(total.1).font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.secondary)
                    }
                    Spacer()
                    if let f = u.free { Text("iPhone 还剩 \(Fmt.bytes(Int(f)))").font(.system(size: 13)).foregroundStyle(Night.secondary) }
                }
                .accessibilityElement(children: .combine)
                GeometryReader { g in
                    let w = g.size.width - 4, all = Double(max(1, u.total))
                    HStack(spacing: 2) {
                        Rectangle().fill(Night.yellow).frame(width: max(0, w * Double(u.videos) / all))
                        Rectangle().fill(Night.blue).frame(width: max(0, w * Double(u.data) / all))
                        Rectangle().fill(Night.hex(0x5E6B65))
                    }
                    .clipShape(Capsule())
                }
                .frame(height: 10)
                .accessibilityHidden(true)
                VStack(spacing: 8) {
                    legend(Night.yellow, "回合视频", u.videos)
                    legend(Night.blue, "数据和截图", u.data)
                    legend(Night.hex(0x5E6B65), "分析模型", u.models)
                }
            }
            .nightCard(padding: 16, radius: 20)
            if !u.items.isEmpty {
                NightGroup {
                    NavigationLink(value: Page.storage) {
                        NightRow(title: "按录像清理", sub: "相册里的原片不算在内，也不会被 App 删掉") {
                            HStack(spacing: 8) { Text("\(u.items.count) 段").font(.system(size: 15)).foregroundStyle(Night.secondary); NightChevron() }
                        }
                    }
                }
            }
        } else {
            HStack(spacing: 10) { ProgressView().tint(Night.secondary); Text("正在算…").font(.system(size: 14)).foregroundStyle(Night.secondary) }
                .nightCard(padding: 16, radius: 20)
        }
    }

    private func legend(_ c: Color, _ title: String, _ bytes: Int64) -> some View {
        HStack(spacing: 8) {
            Circle().fill(c).frame(width: 9, height: 9)
            Text(title).font(.system(size: 14)).foregroundStyle(Night.text)
            Spacer()
            Text(Fmt.bytes(Int(bytes))).font(.system(size: 14).monospacedDigit()).foregroundStyle(Night.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    /// 录像有增减、状态或结果变了就重新量。
    static func key(_ jobs: DeviceJobs) -> String {
        jobs.items.map { "\($0.id)\($0.state.rawValue)\($0.resultsVersion ?? 0)" }.joined()
    }

    /// 量每段录像的文件夹和模型文件夹有多大（在后台线程上数文件）。
    static func measure(_ jobs: DeviceJobs) async -> Usage {
        struct Folder: Sendable { var id: String; var title: String; var sub: String; var url: URL }
        let folders = jobs.items.sorted { ($0.finished ?? $0.created) > ($1.finished ?? $1.created) }.map { j in
            Folder(id: j.id, title: j.displayTitle,
                   sub: j.state == .done ? Fmt.short(j.finished ?? j.created) : (j.needsAttention ? "没分析成" : "还没分析完，里面有一份原片"),
                   url: jobs.dir(j))
        }
        let models = ModelStore.root
        return await Task.detached(priority: .utility) { () -> Usage in
            let fm = FileManager.default
            func size(_ dir: URL) -> (video: Int64, other: Int64) {
                var v: Int64 = 0, o: Int64 = 0
                guard let e = fm.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return (0, 0) }
                for case let f as URL in e {
                    guard let r = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), r.isRegularFile == true else { continue }
                    let n = Int64(r.fileSize ?? 0)
                    if ["mp4", "mov", "m4v"].contains(f.pathExtension.lowercased()) { v += n } else { o += n }
                }
                return (v, o)
            }
            var u = Usage()
            for f in folders {
                let s = size(f.url)
                u.videos += s.video
                u.data += s.other
                u.items.append(.init(id: f.id, title: f.title, sub: f.sub, bytes: s.video + s.other))
            }
            let m = size(models)
            u.models = m.video + m.other
            let home = URL(fileURLWithPath: NSHomeDirectory())
            u.free = (try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]))?.volumeAvailableCapacityForImportantUsage
            return u
        }.value
    }

    // MARK: 账号（只有 AI 教练要）

    @ViewBuilder
    private var account: some View {
        if app.isSignedIn, let me = app.me {
            NightGroup {
                NightRow(icon: "person.crop.circle", title: me.name?.isEmpty == false ? me.name! : (me.email ?? "已登录"),
                         sub: [me.email, me.via == "apple" ? "用 Apple 登录" : me.via == "demo" ? "演示账号" : "用 Google 登录"].compactMap { $0 }.joined(separator: " · ")) { EmptyView() }
                NightRow(icon: "sparkles", title: "这个月还能用", sub: quotaNote) {
                    if let q = ai?.quota, ai?.approved != false {
                        Text("\(max(0, q.reports.limit - q.reports.used)) 次报告 · \(max(0, q.asks.limit - q.asks.used)) 次追问")
                            .font(.system(size: 14)).foregroundStyle(Night.secondary)
                    }
                }
                Button { Task { await app.signOut() } } label: { NightRow(icon: "rectangle.portrait.and.arrow.right", title: "退出登录") { EmptyView() } }
                Button { confirmDelete = true } label: { NightRow(icon: "trash", title: "删除账号", color: Night.red) { EmptyView() } }
            }
            if let error { Text(error).font(.system(size: 13)).foregroundStyle(Night.red).padding(.horizontal, 4) }
            note("账号只用来生成 AI 报告。录像和分析结果都在这台手机里，退出登录或删除账号不会动它们。")
        } else {
            NightGroup {
                Button { showLogin = true } label: { NightRow(icon: "person.crop.circle", title: "登录", sub: "用 Apple 或 Google") }
            }
            note("不登录就能用。只有在 App 里让 AI 写报告（测试功能）要登录，并且要管理员给账号开通。那时 App 只把统计摘要（文字）、球员名字和你的提问发给服务器，不发视频。")
        }
    }

    private var quotaNote: String? {
        guard let ai else { return nil }
        if ai.approved == false { return "账号还没有开通 AI 报告，要管理员单独开" }
        if !ai.available { return "服务器暂时出不了 AI 报告" }
        return nil
    }

    private func note(_ t: String) -> some View {
        Text(t).font(.system(size: 13)).foregroundStyle(Night.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
    }

    // MARK: 帮助

    private func link(_ icon: String, _ title: String, _ page: String) -> some View {
        Link(destination: APIClient.site.appendingPathComponent(page)) {
            NightRow(icon: icon, title: title) {
                Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Night.hex(0x5E6B65))
            }
        }
    }

    private var filmingPage: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                PhoneBehindCourt().frame(height: 206)
                NightFilmingTips()
                Text("手机放得低、放在边线旁边，或者画面里有好几块场地的时候，程序容易把人和球认错。")
                    .font(.system(size: 14)).foregroundStyle(Night.secondary)
            }
            .padding(20)
        }
        .navigationTitle("怎么拍效果好")
    }

    // MARK: 开发者

    private var developer: some View {
        VStack(spacing: 8) {
            NightSectionTitle("开发者")
            NightGroup {
                NightRow(title: "界面风格", sub: "另外两种是旧界面") {
                    Picker("界面风格", selection: $style) {
                        Text("夜场").tag("night")
                        Text("球场绿").tag("court")
                        Text("原生").tag("native")
                    }
                    .pickerStyle(.segmented).frame(width: 190)
                }
                Button { showBench = true } label: { NightRow(title: "测速", sub: "Core ML 模型、解码") }
                NightRow(title: "试验：人体检测用 GPU", sub: "从下一段新分析起生效") {
                    Toggle("人体检测用 GPU", isOn: $detectorOnGPU).labelsHidden().tint(Night.yellow)
                }
            }
        }
    }
}

/// 「按录像清理」：每段录像占多少，从大到小，可以一段一段删。自己量、自己跟着录像的变化更新。
private struct NightStoragePage: View {
    @EnvironmentObject var jobs: DeviceJobs
    @State private var usage: NightMeView.Usage?
    @State private var removing: NightMeView.Usage.Item?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                Text("删掉一段，它的分析结果和回合视频就从这台手机上没了，不能恢复。相册里的原片不受影响，以后可以再分析一次。")
                    .font(.system(size: 14)).foregroundStyle(Night.secondary).padding(.horizontal, 4)
                if let u = usage {
                    if u.items.isEmpty {
                        Text("这台手机上没有录像。").font(.system(size: 15)).foregroundStyle(Night.secondary).padding(.horizontal, 4).padding(.top, 8)
                    } else {
                        NightGroup {
                            ForEach(u.items.sorted { $0.bytes > $1.bytes }) { item in
                                NightRow(title: item.title, sub: item.sub) {
                                    HStack(spacing: 2) {
                                        Text(Fmt.bytes(Int(item.bytes))).font(.system(size: 15).monospacedDigit()).foregroundStyle(Night.secondary)
                                        Button { removing = item } label: {
                                            Image(systemName: "trash").font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.red)
                                                .frame(width: 44, height: 44)
                                        }
                                        .accessibilityLabel("删除 \(item.title)")
                                    }
                                }
                            }
                        }
                    }
                } else {
                    ProgressView().tint(Night.secondary).frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(16)
        }
        .navigationTitle("按录像清理")
        .task(id: NightMeView.key(jobs)) { usage = await NightMeView.measure(jobs) }
        .confirmationDialog("删除「\(removing?.title ?? "")」？", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), titleVisibility: .visible) {
            Button("删除", role: .destructive) {
                if let id = removing?.id { Task { await jobs.remove(id) } }
                removing = nil
            }
        } message: {
            Text("分析结果和回合视频会从这台手机上删掉，不能恢复。相册里的原片不受影响。")
        }
    }
}
