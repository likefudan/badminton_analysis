import SwiftUI

/// 「我」（从首页右上角头像进）。第一层只是一张短菜单，一屏放得下：账号、存储空间、分析模型、默认打法、拍摄指南、帮助和反馈、语言、关于。
/// 细节都在第二层：账号和 AI 教练的额度、每段录像占多少空间、模型装没装好和版本、怎么拍、条款和版本、开发者工具。
struct NightMeView: View {
    #if DEBUG
    static let isDebugBuild = true
    #else
    static let isDebugBuild = false
    #endif

    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var jobs: DeviceJobs
    @Environment(\.dismiss) private var dismiss
    @AppStorage("uploadMode") private var mode = "doubles"
    @State private var usage: Usage?
    @State private var ai: AIInfo?
    @ObservedObject private var models = ModelStore.shared
    @ObservedObject private var language = AppLanguage.shared
    @State private var path: [Page] = DemoData.arg("-demoMe").flatMap(Page.init(rawValue:)).map { [$0] } ?? []

    enum Page: String, Hashable { case account, storage, models, speed, filming, about, licenses, developer, perftest }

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
                    NavigationLink(value: Page.account) { accountCard }
                    VStack(spacing: 8) {
                        NightSectionTitle("录像和分析")
                        NightGroup {
                            NavigationLink(value: Page.storage) {
                                NightRow(icon: "internaldrive", title: "存储空间") { trailing(usage.map { Fmt.bytes(Int($0.total)) }) }
                            }
                            NavigationLink(value: Page.models) {
                                NightRow(icon: "square.stack.3d.up", title: "分析模型") { trailing(modelsLine) }
                            }
                            NavigationLink(value: Page.speed) {
                                NightRow(icon: "speedometer", title: "测速") { trailing(Pace.benchFps.map { String(localized: "\(Int($0.rounded())) 帧/秒") } ?? String(localized: "没测过")) }
                            }
                            NightRow(icon: "person.2", title: "默认打法") {
                                Picker("默认打法", selection: $mode) {
                                    Text("双打").tag("doubles")
                                    Text("单打").tag("singles")
                                }
                                .pickerStyle(.menu).tint(Night.secondary)
                            }
                        }
                    }
                    VStack(spacing: 8) {
                        NightSectionTitle("帮助")
                        NightGroup {
                            NavigationLink(value: Page.filming) { NightRow(icon: "camera", title: "拍摄指南") }
                            link("questionmark.circle", "帮助和反馈", "support.html")
                        }
                    }
                    VStack(spacing: 8) {
                        NightSectionTitle("其他")
                        NightGroup {
                            NightRow(icon: "globe", title: "语言") {
                                Picker("语言", selection: Binding(get: { language.choice }, set: { language.set($0) })) {
                                    ForEach(AppLanguage.Choice.allCases) { Text(verbatim: AppLanguage.name($0)).tag($0) }
                                }
                                .pickerStyle(.menu).tint(Night.secondary)
                            }
                            NavigationLink(value: Page.about) {
                                NightRow(icon: "info.circle", title: "关于") { trailing(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) }
                            }
                            // 开发工具只给开发版和超级管理员看：上架版里普通用户（和审核员）看不到
                            if Self.isDebugBuild || app.me?.isOwner == true {
                                NavigationLink(value: Page.developer) { NightRow(icon: "hammer", title: "开发者") }
                            }
                        }
                    }
                }
                .buttonStyle(.plain)
                .padding(.horizontal, 16).padding(.top, 8).padding(.bottom, 32)
            }
            .background(Night.bg.ignoresSafeArea())
            .navigationTitle("我")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("完成") { dismiss() } } }
            .navigationDestination(for: Page.self) { page in
                Group {
                    switch page {
                    case .account: NightAccountPage()
                    case .storage: NightStoragePage()
                    case .models: NightModelsPage()
                    case .speed: NightSpeedPage()
                    case .filming: filmingPage
                    case .about: second("关于") { about }
                    case .licenses: NightLicensesPage()
                    case .developer: NightDeveloperPage()
                    case .perftest: PerfTestPage()
                    }
                }
                .background(Night.bg.ignoresSafeArea())
                .navigationBarTitleDisplayMode(.inline)
            }
            .task(id: Self.key(jobs) + "\(models.phase)") { usage = await Self.measure(jobs) }
            .task(id: app.isSignedIn) {
                if app.isSignedIn { ai = try? await APIClient.shared.get(AIInfo.self, "/app/review") } else { ai = nil }
            }
        }
        .preferredColorScheme(.dark)
    }

    /// 第二层的页面：一列内容加标题。
    private func second<Content: View>(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> Content) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) { content() }
                .buttonStyle(.plain)
                .padding(16)
        }
        .navigationTitle(title)
    }

    /// 一行右边的灰字加箭头。
    private func trailing(_ text: String?) -> some View {
        HStack(spacing: 8) {
            if let text { Text(text).font(.system(size: 15).monospacedDigit()).foregroundStyle(Night.secondary) }
            NightChevron()
        }
    }

    /// 「分析模型」那一行右边的字。
    private var modelsLine: String {
        switch models.phase {
        case .downloading: return String(localized: "下载中 \(Int(models.fraction * 100))%")
        case .installing: return String(localized: "准备中")
        default: return models.isReady ? (models.hasUpdate ? String(localized: "有更新") : String(localized: "已装好"))
            : (usage?.models ?? 0) > 0 ? String(localized: "没下完") : String(localized: "没下载")
        }
    }

    // MARK: 账号卡片（第一层最上面）

    private var accountCard: some View {
        HStack(spacing: 14) {
            Group {
                if let c = Self.initial(app.me) { Text(c).font(.system(size: 20, weight: .bold)) } else { Image(systemName: "person.fill").font(.system(size: 20)) }
            }
            .foregroundStyle(Night.text)
            .frame(width: 52, height: 52).background(Night.surface2, in: Circle())
            VStack(alignment: .leading, spacing: 3) {
                Text(app.isSignedIn ? (app.me?.name?.isEmpty == false ? app.me!.name! : app.me?.email ?? String(localized: "已登录")) : String(localized: "没有登录"))
                    .font(.system(size: 18, weight: .bold)).foregroundStyle(Night.text).lineLimit(1)
                Text(accountLine).font(.system(size: 13)).foregroundStyle(Night.secondary).lineLimit(2)
            }
            Spacer(minLength: 8)
            NightChevron()
        }
        .nightCard(padding: 16, radius: 20)
        .contentShape(RoundedRectangle(cornerRadius: 20))
    }

    private var accountLine: String {
        guard app.isSignedIn else { return String(localized: "不登录也能用，只有 AI 教练要登录") }
        if let q = ai?.quota, ai?.approved != false { return String(localized: "AI 教练 · 这个月还剩 \(max(0, q.reports.limit - q.reports.used)) 次报告") }
        if ai?.approved == false { return String(localized: "AI 教练还没有开通") }
        return app.me?.email ?? String(localized: "已登录")
    }

    // MARK: 占用空间（「存储空间」页也用）

    private static func gb(_ n: Int64) -> (String, String) {
        let x = Double(n)
        if x >= 1e9 { return (String(format: "%.1f", x / 1e9), "GB") }
        return (String(format: "%.0f", x / 1e6), "MB")
    }

    /// 总量、分段条、图例。条用深浅不同的灰，不占用代表球员的颜色。
    static func storageCard(_ u: Usage) -> some View {
        let total = gb(u.total)
        return VStack(alignment: .leading, spacing: 14) {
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
                    Rectangle().fill(Night.text).frame(width: max(0, w * Double(u.videos) / all))
                    Rectangle().fill(Night.secondary).frame(width: max(0, w * Double(u.data) / all))
                    Rectangle().fill(Night.faint)
                }
                .clipShape(Capsule())
            }
            .frame(height: 8)
            .accessibilityHidden(true)
            VStack(spacing: 8) {
                legend(Night.text, "回合视频", u.videos)
                legend(Night.secondary, "数据和截图", u.data)
                legend(Night.faint, "分析模型", u.models)
            }
        }
        .nightCard(padding: 16, radius: 20)
    }

    private static func legend(_ c: Color, _ title: LocalizedStringKey, _ bytes: Int64) -> some View {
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
                   sub: j.state == .done ? Fmt.short(j.finished ?? j.created) : (j.needsAttention ? String(localized: "没分析成") : String(localized: "还没分析完，里面有一份原片")),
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

    // MARK: 关于

    @ViewBuilder
    private var about: some View {
        NightGroup {
            link("hand.raised", "隐私政策", "privacy.html")
            link("doc.text", "服务条款", "terms.html")
            NavigationLink(value: Page.licenses) { NightRow(icon: "text.book.closed", title: "开源许可") }
            NightRow(icon: "number", title: "版本") {
                Text(Bundle.main.versionText).font(.system(size: 15)).foregroundStyle(Night.secondary)
            }
        }
    }

    // MARK: 帮助

    private func link(_ icon: String, _ title: LocalizedStringKey, _ page: String) -> some View {
        Link(destination: APIClient.site.appendingPathComponent(page)) {
            NightRow(icon: icon, title: title) {
                Image(systemName: "arrow.up.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Night.faint)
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
        .navigationTitle("拍摄指南")
    }
}

/// 「账号」：没登录时说清楚登录只为 AI 教练，登录后是额度、退出、删除账号。自己查额度。
private struct NightAccountPage: View {
    @EnvironmentObject var app: AppState
    @State private var ai: AIInfo?
    @State private var showLogin = DemoData.arg("-demoLoginSheet") != nil
    @State private var confirmDelete = false
    @State private var error: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) { account }
                .buttonStyle(.plain)
                .padding(16)
        }
        .navigationTitle("账号")
        .sheet(isPresented: $showLogin) { LoginSheet() }
        .confirmationDialog("删除账号？", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("永久删除账号", role: .destructive) {
                Task { do { try await app.deleteAccount() } catch { self.error = String(localized: "删除失败：\(error.localizedDescription)") } }
            }
        } message: {
            Text("会删除你的账号和登录记录，删除后不能恢复。手机里的录像和分析结果不受影响。")
        }
        .task(id: app.isSignedIn) {
            if app.isSignedIn { ai = try? await APIClient.shared.get(AIInfo.self, "/app/review") } else { ai = nil }
        }
    }

    @ViewBuilder
    private var account: some View {
        if app.isSignedIn, let me = app.me {
            NightGroup {
                NightRow(icon: "person.crop.circle", title: me.name?.isEmpty == false ? me.name! : (me.email ?? String(localized: "已登录")),
                         sub: [me.email, me.via == "apple" ? String(localized: "用 Apple 登录") : me.via == "demo" ? String(localized: "演示账号") : String(localized: "用 Google 登录")].compactMap { $0 }.joined(separator: " · ")) { EmptyView() }
                NightRow(icon: "sparkles", title: "AI 教练", sub: quotaNote ?? String(localized: "这个月还剩")) {
                    if let q = ai?.quota, ai?.approved != false {
                        Text("\(max(0, q.reports.limit - q.reports.used)) 次报告 · \(max(0, q.asks.limit - q.asks.used)) 次追问")
                            .font(.system(size: 14)).foregroundStyle(Night.secondary)
                    }
                }
            }
            note("账号只用来生成 AI 报告。录像和分析结果都在这台手机里，退出登录或删除账号不会动它们。")
            NightGroup {
                Button { Task { await app.signOut() } } label: { NightRow(icon: "rectangle.portrait.and.arrow.right", title: "退出登录") { EmptyView() } }
                Button { confirmDelete = true } label: { NightRow(icon: "trash", title: "删除账号", color: Night.red) { EmptyView() } }
            }
            .padding(.top, 12)
            if let error { Text(error).font(.system(size: 13)).foregroundStyle(Night.red).padding(.horizontal, 4) }
        } else {
            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("不登录就能用").font(.system(size: 22, weight: .bold)).foregroundStyle(Night.text)
                    Text("录像和分析结果都留在这台 iPhone 里。").font(.system(size: 15)).foregroundStyle(Night.secondary)
                }
                VStack(alignment: .leading, spacing: 14) {
                    fact("sparkles", "只有 AI 教练要登录", "在 App 里让 AI 写报告是测试功能，登录后还要管理员给账号开通。")
                    fact("doc.plaintext", "只发文字，不发视频", "那时 App 把统计摘要、球员名字和你的提问发给服务器，服务器再转给第三方 AI 模型服务（\(AIConsent.providers)）。第一次生成前会先问你同不同意。")
                }
                .nightCard(padding: 16, radius: 20)
                Button("用 Apple 或 Google 登录") { showLogin = true }.buttonStyle(NightPrimaryButtonStyle(height: 52))
            }
        }
    }

    private func fact(_ icon: String, _ title: LocalizedStringKey, _ sub: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: icon).font(.system(size: 17)).foregroundStyle(Night.secondary).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Night.text)
                Text(sub).font(.system(size: 14)).foregroundStyle(Night.secondary)
            }
        }
    }

    private var quotaNote: String? {
        guard let ai else { return nil }
        if ai.approved == false { return String(localized: "账号还没有开通 AI 报告，要管理员单独开") }
        if !ai.available { return String(localized: "服务器暂时出不了 AI 报告") }
        return nil
    }

    private func note(_ t: LocalizedStringKey) -> some View {
        Text(t).font(.system(size: 13)).foregroundStyle(Night.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 4)
    }
}

/// 「开源许可」：App 用到的第三方模型和数据的版权声明和许可证全文（MIT、Apache-2.0 要求随分发附上）。
/// 文字在 Licenses.txt 里（和仓库根目录的 NOTICE 对应）；换了模型要一起改。许可证原文是英文，不翻译。
private struct NightLicensesPage: View {
    private static let paragraphs: [String] = {
        guard let u = Bundle.main.url(forResource: "Licenses", withExtension: "txt"), let t = try? String(contentsOf: u, encoding: .utf8) else { return [] }
        return t.components(separatedBy: "\n\n").map { $0.trimmingCharacters(in: .newlines) }.filter { !$0.isEmpty }
    }()

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(Array(Self.paragraphs.enumerated()), id: \.offset) { _, p in
                    Text(verbatim: p).font(.system(size: 12, design: .monospaced)).foregroundStyle(Night.soft)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding(16)
        }
        .navigationTitle("开源许可")
    }
}

/// 「开发者」：只给开发版和超级管理员看。
private struct NightDeveloperPage: View {
    @AppStorage("detectorOnGPU") private var detectorOnGPU = false
    @State private var showBench = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) { developer }
                .buttonStyle(.plain)
                .padding(16)
        }
        .navigationTitle("开发者")
        .fullScreenCover(isPresented: $showBench) {
            BenchmarkView()
                .overlay(alignment: .topLeading) {
                    Button { showBench = false } label: { Image(systemName: "xmark.circle.fill").font(.title2) }
                        .padding(.leading, 16).padding(.top, 4)
                }
        }
    }

    @ViewBuilder
    private var developer: some View {
        NightGroup {
            NavigationLink(value: NightMeView.Page.perftest) {
                NightRow(icon: "gauge.with.dots.needle.67percent", title: "完整性能测试", sub: "完整分析一段录像，记下每一步的时间、CPU、内存和发热")
            }
            Button { showBench = true } label: { NightRow(icon: "speedometer", title: "详细测速", sub: String(localized: "逐个模型、解码")) }
            NightRow(icon: "cpu", title: "试验：人体检测用 GPU", sub: String(localized: "从下一段新分析起生效")) {
                Toggle("人体检测用 GPU", isOn: $detectorOnGPU).labelsHidden().tint(Night.green)
            }
        }
    }
}

/// 「存储空间」：总共占多少、分成哪几类，下面每段录像占多少，从大到小，可以一段一段删。自己量、自己跟着录像的变化更新。
/// 分析模型：装没装好、版本、占多少空间，可以在这里先下载或更新。
/// 只说「分析模型」这一整套和它的版本号，不列里面有哪些模型。
private struct NightModelsPage: View {
    @EnvironmentObject var jobs: DeviceJobs
    @ObservedObject private var models = ModelStore.shared
    @State private var bytes: Int64?
    @State private var note: String?

    /// 有录像正在分析时不换模型：它用着现在这一套。
    private var analysing: Bool { jobs.items.contains { $0.state == .running } }
    private func mb(_ n: Int64?) -> String { String(localized: "约 \(n.map { $0 > 0 ? max(1, $0 / 1_048_576) : 200 } ?? 200) MB") }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                status.nightCard(padding: 18, radius: 20)
                NightGroup {
                    NightRow(title: "版本") { value(ModelStore.installedVersion ?? "—") }
                    NightRow(title: "占用空间") { value(bytes.map { Fmt.bytes(Int($0)) } ?? "—") }
                }
                .padding(.top, 12)
                Text("录像在这台 iPhone 上分析，用的就是这一套分析模型。它不在安装包里，第一次分析前要下载一次；以后有新版本，新的分析开始前会自动换上，也可以在这里先更新。")
                    .font(.system(size: 13)).foregroundStyle(Night.secondary).padding(.horizontal, 4)
            }
            .padding(16)
        }
        .navigationTitle("分析模型")
        .task(id: models.phase) {
            bytes = await Self.measure()
            // 刚进来、暂停或装好以后都问一次：现在是哪个版本、还差多少
            if models.phase == .idle || models.phase == .ready { await models.check() }
        }
    }

    private func value(_ text: String) -> some View {
        Text(text).font(.system(size: 15).monospacedDigit()).foregroundStyle(Night.secondary).textSelection(.enabled)
    }

    @ViewBuilder private var status: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch models.phase {
            case .downloading:
                head("arrow.down.circle", Night.text, "正在下载", String(localized: "已下载 \(models.received / 1_048_576) / \(models.total / 1_048_576) MB，断了会接着下"))
                ProgressView(value: models.fraction).tint(Night.tint)
                Button("暂停下载") { models.cancel() }.buttonStyle(NightOutlineButtonStyle())
            case .installing:
                head("gearshape.2", Night.text, "正在手机上准备", String(localized: "下载好了，还要一两分钟"))
                ProgressView().tint(Night.secondary)
            case .checking:
                head("arrow.triangle.2.circlepath", Night.text, "正在检查", nil)
            case .failed(let message):
                head("exclamationmark.triangle", Night.red, "没有下载成", message)
                Button("再试一次") { get() }.buttonStyle(NightPrimaryButtonStyle(height: 50))
            case .idle, .ready:
                if !models.isReady, (bytes ?? 0) > 0 {
                    head("arrow.down.circle", Night.text, "下载了一部分", String(localized: "还差\(mb(models.pendingBytes))，会从停下的地方接着下。"))
                    Button("接着下载") { get() }.buttonStyle(NightPrimaryButtonStyle(height: 50))
                } else if !models.isReady {
                    head("arrow.down.circle", Night.text, "还没有下载", String(localized: "\(mb(models.pendingBytes))，建议连 Wi‑Fi。"))
                    Button("下载分析模型") { get() }.buttonStyle(NightPrimaryButtonStyle(height: 50))
                } else if models.hasUpdate {
                    head("arrow.up.circle", Night.text, "有新版本", analysing ? String(localized: "有录像正在分析，分析完再更新。") : String(localized: "\(mb(models.pendingBytes))，建议连 Wi‑Fi。现在这一套可以照常用。"))
                    Button("更新分析模型") { get() }.buttonStyle(NightPrimaryButtonStyle(height: 50)).disabled(analysing).opacity(analysing ? 0.4 : 1)
                } else {
                    head("checkmark.circle.fill", Night.green, "已全部装好", models.latestVersion == nil ? String(localized: "可以直接分析录像。") : String(localized: "已经是最新版本，可以直接分析录像。"))
                    Button("检查更新") { Task { note = await models.check() ? nil : String(localized: "现在连不上服务器，稍后再试。") } }
                        .buttonStyle(NightOutlineButtonStyle())
                }
            }
            if let note { Text(note).font(.system(size: 13)).foregroundStyle(Night.red) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func head(_ icon: String, _ color: Color, _ title: LocalizedStringKey, _ sub: String?) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: icon).font(.system(size: 30)).foregroundStyle(color).frame(width: 36)
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.system(size: 20, weight: .bold)).foregroundStyle(Night.text)
                if let sub { Text(sub).font(.system(size: 14)).foregroundStyle(Night.secondary).fixedSize(horizontal: false, vertical: true) }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func get() {
        note = nil
        Task {
            do { try await models.ensureReady(update: true) } catch is CancellationError {} catch {
                // 还没装过的时候，错误已经显示在上面那一块里
                if models.isReady { note = error.localizedDescription }
            }
        }
    }

    static func measure() async -> Int64 {
        let root = ModelStore.root
        return await Task.detached(priority: .utility) { () -> Int64 in
            var n: Int64 = 0
            guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: [.fileSizeKey, .isRegularFileKey]) else { return 0 }
            for case let f as URL in e {
                if let r = try? f.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey]), r.isRegularFile == true { n += Int64(r.fileSize ?? 0) }
            }
            return n
        }.value
    }
}

private struct NightStoragePage: View {
    @EnvironmentObject var jobs: DeviceJobs
    @State private var usage: NightMeView.Usage?
    @State private var removing: NightMeView.Usage.Item?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let u = usage {
                    NightMeView.storageCard(u)
                    NightSectionTitle("按录像清理").padding(.top, 12)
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
                    Text("删掉一段，它的分析结果和回合视频就从这台手机上没了，不能恢复。相册里的原片不算在内，也不会被 App 删掉，以后可以再分析一次。")
                        .font(.system(size: 13)).foregroundStyle(Night.secondary).padding(.horizontal, 4)
                } else {
                    ProgressView().tint(Night.secondary).frame(maxWidth: .infinity).padding(.top, 40)
                }
            }
            .padding(16)
        }
        .navigationTitle("存储空间")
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

extension Bundle {
    var versionText: String {
        let v = infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        let b = infoDictionary?["CFBundleVersion"] as? String ?? "?"
        return "\(v) (\(b))"
    }
}
