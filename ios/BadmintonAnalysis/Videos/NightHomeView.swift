import SwiftUI

/// 首页：最新一场放最上面带比分，正在分析的排第二，其余是一行一段的列表，底部一个悬浮的主按钮。
/// 没有底部标签栏，「我」从右上角头像进。录像都在这台手机上（DeviceJobs），不用登录。
struct NightHomeView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var jobs: DeviceJobs
    @StateObject private var summary = MatchSummary()
    @State private var showNew = DemoData.arg("-demoSheet") == "new"
    @State private var showMe = DemoData.arg("-demoSheet") == "me"
    @State private var path: [String] = DemoData.arg("-demoOpen").map { [$0] } ?? SelfTest.openActive

    @State private var collapsed = false     // 往下滚时主按钮缩成一个加号
    @Namespace private var zoom              // 点一段录像，它的卡片放大成结果页
    @State private var titleGone = false     // 「录像」两个大字滚出去了
    @State private var renaming: Entry?
    @State private var newTitle = ""
    @State private var deleting: Entry?

    /// 左滑或长按的那一段。
    private struct Entry { var id: String; var title: String?; var filename: String; var shown: String; var finished: Bool }

    private var unfinished: [DeviceJobs.Job] { jobs.unfinished }
    private var featured: Video? { store.videos.first }
    private var earlier: [Video] { Array(store.videos.dropFirst()) }
    private var isEmpty: Bool { store.videos.isEmpty && unfinished.isEmpty }

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        header
                        if isEmpty {
                            NightEmptyHome { showNew = true }
                        } else {
                            if let f = featured {
                                NavigationLink(value: f.id) { NightFeaturedCard(video: f, info: summary.info[f.id]).matchedTransitionSource(id: f.id, in: zoom) }
                                    .buttonStyle(.plain)
                                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 24, style: .continuous))
                                    .contextMenu { menu(entry(f)) }
                            }
                            inProgress
                            earlierList
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 24)
            }
            .modifier(SwipeRows())
            .collapsesOnScroll($collapsed)
            .nightTopTitle(shown: titleGone) {
                Text("录像").font(.ui(size: 16, weight: .semibold)).foregroundStyle(Night.text)
                    .padding(.horizontal, 20).frame(height: 44).nightGlass(in: Capsule()).padding(.top, 4)
            }
            .overlay(alignment: .topTrailing) { meButton.padding(.trailing, 20).padding(.top, 2) }
            .nightGlassBar { if !isEmpty { startButton } }
            .background(Night.bg.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { NightRecordingView(id: $0).navigationTransition(.zoom(sourceID: $0, in: zoom)) }
            .fullScreenCover(isPresented: $showNew) { NightAnalyzeSheet().environmentObject(jobs) }
            .sheet(isPresented: $showMe, onDismiss: { AppLanguage.shared.settle() }) {
                NightMeSheet().environmentObject(app).environmentObject(store).environmentObject(jobs)
            }
            .task(id: featured.map(version)) { if let f = featured { await summary.load(f) } }
            .alert("改标题", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { e in
                TextField(e.filename, text: $newTitle)
                Button("保存") { jobs.rename(e.id, title: newTitle) }
                Button("取消", role: .cancel) {}
            } message: { e in
                Text("空着就用文件名 \(e.filename)。")
            }
            .alert(deleting?.finished == false ? "删除这次分析？" : "删除这段录像的分析结果？",
                   isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { e in
                Button("删除", role: .destructive) { Task { await jobs.remove(e.id) } }
                Button("取消", role: .cancel) {}
            } message: { e in
                Text(verbatim: e.shown + "\n") + (e.finished ? Text("结果和回合视频会从这台手机上删掉，不能恢复。相册里的原片不受影响。")
                                                   : Text("App 里拷的原片和分析到一半的结果都会删掉，相册里的原片不受影响。"))
            }
            .sensoryFeedback(trigger: jobs.items.count) { old, new in new < old ? .impact(weight: .medium) : nil }   // 删掉了一段
        }
    }

    /// 结果或判分变了，比分就要重读。
    private func version(_ v: Video) -> String {
        let j = jobs.job(v.id)
        return "\(v.id)|\(j?.resultsVersion ?? 0)|\(j?.rallyWinners?.hashValue ?? 0)|\(j?.rallyEdits?.count ?? 0)"
    }

    // MARK: 左滑和长按

    private func entry(_ v: Video) -> Entry { Entry(id: v.id, title: v.title, filename: v.filename, shown: v.displayTitle, finished: true) }
    private func entry(_ j: DeviceJobs.Job) -> Entry { Entry(id: j.id, title: j.title, filename: j.filename, shown: j.displayTitle, finished: false) }

    private func rename(_ e: Entry) { newTitle = e.title ?? ""; renaming = e }

    @ViewBuilder
    private func menu(_ e: Entry) -> some View {
        Button { rename(e) } label: { Label("改标题", systemImage: "pencil") }
        Button(role: .destructive) { deleting = e } label: { Label("删除", systemImage: "trash") }
    }

    /// 左滑出来的两个按钮。「删除」不标成 destructive：标了系统会先把这一行收掉，可还没确认呢。
    @ViewBuilder
    private func swipe(_ e: Entry) -> some View {
        Button { deleting = e } label: { Label("删除", systemImage: "trash") }.tint(Night.hex(0xB4483A))
        Button { rename(e) } label: { Label("改标题", systemImage: "pencil") }.tint(Night.hex(0x4A4A50))
    }

    private var header: some View {
        Text("录像").font(.ui(size: 34, weight: .bold)).foregroundStyle(Night.text)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .onGeometryChange(for: Bool.self) { $0.frame(in: .global).maxY < 84 } action: { titleGone = $0 }
    }

    /// 右上角的头像一直浮在那里，列表从它下面滚过去。
    private var meButton: some View {
        NightGlassCircle(size: 48, action: { showMe = true }) {
            if let c = NightMeView.initial(app.me) {
                Text(c).font(.ui(size: 16, weight: .semibold))
            } else {
                Image(systemName: "person.fill").font(.ui(size: 17))
            }
        }
        .accessibilityLabel("我：账号、存储空间、帮助")
    }

    @ViewBuilder
    private var inProgress: some View {
        if !unfinished.isEmpty {
            VStack(spacing: 10) {
                ForEach(unfinished) { job in
                    NavigationLink(value: job.id) { NightJobRow(job: job).matchedTransitionSource(id: job.id, in: zoom) }.buttonStyle(.plain)
                        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: 20, style: .continuous))
                        .contextMenu { menu(entry(job)) }
                        .swipeActions(allowsFullSwipe: false) { swipe(entry(job)) }
                }
            }
        }
    }

    @ViewBuilder
    private var earlierList: some View {
        if !earlier.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("更早的").font(.ui(size: 20, weight: .bold)).foregroundStyle(Night.text)
                    Spacer()
                    Text("\(earlier.count) 段").font(.ui(size: 14)).foregroundStyle(Night.secondary)
                }
                ForEach(earlier) { v in
                    NavigationLink(value: v.id) { NightVideoRow(video: v, info: summary.info[v.id]).matchedTransitionSource(id: v.id, in: zoom) }.buttonStyle(.plain)
                        .contextMenu { menu(entry(v)) }
                        .swipeActions(allowsFullSwipe: false) { swipe(entry(v)) }
                        .task(id: version(v)) { await summary.load(v) }
                }
            }
        }
    }

    /// 底部悬浮的主按钮：一块米白的玻璃。往下看列表时缩成右下角的加号，往回滚又展开。
    private var startButton: some View {
        HStack(spacing: 0) {
            if collapsed { Spacer(minLength: 0) }
            Button { showNew = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.ui(size: 18, weight: .bold))
                    if !collapsed { Text("分析新录像").font(.ui(size: 17, weight: .bold)).fixedSize().transition(.opacity) }
                }
                .foregroundStyle(Night.onAccent)
                .padding(.horizontal, collapsed ? 0 : 26)
                .frame(minWidth: 56).frame(height: 56)
                .contentShape(Capsule())
                .nightGlass(in: Capsule(), interactive: true, tint: Night.accent.opacity(0.82))
            }
            .buttonStyle(.plain)
            .accessibilityLabel("分析新录像")
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 2)
    }
}

/// 列表不是系统的 List，要 iOS 27 才能左滑；更早的系统用长按。
private struct SwipeRows: ViewModifier {
    func body(content: Content) -> some View {
        #if compiler(>=6.4)   // Xcode 27 才有这个接口，CI 上的 Xcode 可能旧一些
        if #available(iOS 27.0, *) { content.swipeActionsContainer() } else { content }
        #else
        content
        #endif
    }
}

/// 列表里点开的一段：分析完的是结果页，没分析完的是进度页；分析完的那一刻自己换成结果页。
struct NightRecordingView: View {
    let id: String
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var jobs: DeviceJobs
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        if store.video(id) != nil {
            NightResultView(videoId: id)
        } else if let job = jobs.job(id) {
            if job.state == .done {
                ProgressView().tint(Night.secondary).frame(maxWidth: .infinity, maxHeight: .infinity).background(Night.bg.ignoresSafeArea())
            } else {
                NightJobView(job: job)
            }
        } else {
            Night.bg.ignoresSafeArea().onAppear { dismiss() }
        }
    }
}

/// 最新一场：封面、标题、三个数字。
struct NightFeaturedCard: View {
    let video: Video
    let info: MatchSummary.Info?

    var body: some View {
        VStack(spacing: 0) {
            Color.clear
                .aspectRatio(16 / 9, contentMode: .fit)
                .overlay {
                    if let cover = video.coverName {
                        RemoteImage(videoId: video.id, name: cover, size: video.result(cover)?.size, contentMode: .fill)
                    } else { Night.surface2 }
                }
                .clipped()
                .overlay { LinearGradient(colors: [Night.bg.opacity(0), Night.bg.opacity(0.88)], startPoint: .center, endPoint: .bottom) }
                .overlay(alignment: .topLeading) {
                    HStack(spacing: 6) {
                        tag("最新", fg: Night.onAccent, bg: Night.accent, weight: .bold)
                        tag(video.isDoubles ? "双打" : "单打", fg: Night.text, bg: Night.bg.opacity(0.7), weight: .semibold)
                    }
                    .padding(14)
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(video.displayTitle).font(.ui(size: 22, weight: .bold)).foregroundStyle(Night.text).lineLimit(1)
                        Text(meta).font(.ui(size: 13)).foregroundStyle(Night.soft).lineLimit(1)
                    }
                    .padding(.horizontal, 16).padding(.bottom, 12)
                }
            if let info, info.total > 0 {
                HStack(alignment: .top, spacing: 8) {
                    if info.judged > 0 {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 0) {
                                Text("\(info.near)").foregroundStyle(Night.near)
                                Text(" : ").foregroundStyle(Night.dim)
                                Text("\(info.far)").foregroundStyle(Night.far)
                            }
                            .font(Night.num(26))
                            Text(info.judged < info.total ? "已判 \(info.judged)/\(info.total)" : "比分").font(.ui(size: 13)).foregroundStyle(Night.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    NightStat(value: "\(info.total)", label: "回合")
                    if info.longest > 0 { NightStat(value: "\(info.longest)", unit: "拍", label: "最长回合") }
                }
                .padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 16)
            }
        }
        .background(Night.surface)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .contentShape(RoundedRectangle(cornerRadius: 24))
    }

    private var meta: String {
        var parts = [Fmt.short(video.shotAt)]
        if let d = video.meta?["duration"].double { parts.append(Fmt.dur(d)) }
        return parts.joined(separator: " · ")
    }

    private func tag(_ t: LocalizedStringKey, fg: Color, bg: Color, weight: Font.Weight) -> some View {
        Text(t).font(.ui(size: 13, weight: weight)).foregroundStyle(fg)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(bg, in: Capsule())
    }
}

/// 更早的录像：小封面、标题、一行说明，右边是比分。
struct NightVideoRow: View {
    let video: Video
    var info: MatchSummary.Info?

    var body: some View {
        HStack(spacing: 12) {
            thumb
            VStack(alignment: .leading, spacing: 3) {
                Text(video.displayTitle).font(.ui(size: 16, weight: .semibold)).foregroundStyle(Night.text).lineLimit(1)
                Text([Fmt.short(video.shotAt), L10n.singles(!video.isDoubles)].joined(separator: " · "))
                    .font(.ui(size: 13)).foregroundStyle(Night.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            if let info, info.judged > 0 {
                VStack(alignment: .trailing, spacing: 1) {
                    HStack(spacing: 0) {
                        Text("\(info.near)").foregroundStyle(Night.near)
                        Text(" : ").foregroundStyle(Night.dim)
                        Text("\(info.far)").foregroundStyle(Night.far)
                    }
                    .font(Night.num(17))
                    if info.judged < info.total {
                        Text("已判 \(info.judged)/\(info.total)").font(.ui(size: 12).monospacedDigit()).foregroundStyle(Night.secondary)
                    }
                }
                .fixedSize()
                .accessibilityElement(children: .combine)
            } else {
                Image(systemName: "chevron.right").font(.ui(size: 13, weight: .semibold)).foregroundStyle(Night.faint)
            }
        }
        .frame(minHeight: 63)
        .contentShape(Rectangle())
    }

    private var thumb: some View {
        Group {
            if let cover = video.coverName {
                Color.clear.overlay { RemoteImage(videoId: video.id, name: cover, size: video.result(cover)?.size, contentMode: .fill) }
            } else {
                Night.surface2.overlay(Image(systemName: "video").foregroundStyle(Night.dim))
            }
        }
        .frame(width: 112, height: 63)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if let d = video.meta?["duration"].double {
                Text(Fmt.clock(d)).font(.ui(size: 12, weight: .semibold).monospacedDigit()).foregroundStyle(Night.text)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Night.bg.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
                    .padding(5)
            }
        }
    }
}

/// 还没分析完的一段：圆环进度、现在在做什么。点进去是进度页（暂停、继续、手动标球场、删除都在那里）。
struct NightJobRow: View {
    let job: DeviceJobs.Job

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Night.surface2)
                if job.needsAttention {
                    Image(systemName: "exclamationmark.triangle").font(.ui(size: 20)).foregroundStyle(Night.red)
                } else {
                    NightRing(progress: job.overall, color: job.state == .running ? Night.tint : Night.dim)
                }
            }
            .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.displayTitle).font(.ui(size: 16, weight: .semibold)).foregroundStyle(Night.text).lineLimit(1)
                Text(job.statusLine).font(.ui(size: 13)).foregroundStyle(job.needsAttention ? Night.red : Night.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.ui(size: 13, weight: .semibold)).foregroundStyle(Night.faint)
        }
        .nightCard(padding: 12, radius: 20)
        .contentShape(RoundedRectangle(cornerRadius: 20))
    }
}

extension DeviceJobs {
    /// 还没分析完的（分析完的就是列表里的录像了）。
    var unfinished: [Job] { items.filter { $0.state != .done }.sorted { $0.order < $1.order } }
}

extension DeviceJobs.Job {
    /// 要人动手才能继续：没分析成，或者自动标定没找到球场。
    var needsAttention: Bool { state == .failed || needsCourt == true }

    /// 列表里的一行说明。
    var statusLine: String {
        if needsCourt == true { return String(localized: "没找到球场线，要你标一下") }
        switch state {
        case .queued: return redoOf != nil ? String(localized: "重新分析：排队中") : String(localized: "排队，前面的分析完就开始")
        case .failed: return error.map { String(localized: "没分析成：\($0)") } ?? String(localized: "没分析成")
        case .done, .uploading: return String(localized: "分析完了")
        case .paused: return String(localized: "暂停在「\(step.label)」")
        case .running:
            var s = redoOf != nil ? String(localized: "重新分析：\(step.label)") : step.label
            if let e = etaSeconds { s += String(localized: " · 约剩 \(max(1, Int((e / 60).rounded()))) 分钟") }
            return s
        }
    }
}

/// 第一次打开：教怎么拍，一个按钮选录像。
struct NightEmptyHome: View {
    let start: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PhoneBehindCourt().frame(height: 206)
            VStack(alignment: .leading, spacing: 6) {
                Text("拍一段球，看清自己怎么打的").font(.ui(size: 24, weight: .bold)).foregroundStyle(Night.text)
                Text("录像在这台 iPhone 上分析，不用登录，也不上传。").font(.ui(size: 15)).foregroundStyle(Night.secondary)
            }
            NightFilmingTips()
            Button(action: start) {
                HStack(spacing: 8) { Image(systemName: "plus").font(.ui(size: 17, weight: .bold)); Text("选一段录像来分析") }
            }
            .buttonStyle(NightPrimaryButtonStyle())
            .padding(.top, 8)
        }
    }
}

/// 怎么拍效果好：三条。首页空的时候和「我」里都用。
struct NightFilmingTips: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            tip(1, "手机横着放在底线正后方", "架得越高越好，至少到胸口")
            tip(2, "整块球场都在画面里", "四条边线和球网都要看得到")
            tip(3, "用 4K 60 帧拍", "1080p 也能分析，球会更难找")
        }
    }

    private func tip(_ n: Int, _ title: LocalizedStringKey, _ sub: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(n)").font(Night.num(15)).foregroundStyle(Night.tint)
                .frame(width: 28, height: 28).background(Night.surface2, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.ui(size: 16, weight: .semibold)).foregroundStyle(Night.text)
                Text(sub).font(.ui(size: 14)).foregroundStyle(Night.secondary)
            }
        }
    }
}

/// 示意图：球场和放在底线正后方的手机。
struct PhoneBehindCourt: View {
    var body: some View {
        Canvas { ctx, size in
            let sx = size.width / 350, sy = size.height / 206
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: x * sx, y: y * sy) }
            var court = Path()
            court.move(to: p(125, 34)); court.addLine(to: p(225, 34)); court.addLine(to: p(287, 158)); court.addLine(to: p(63, 158)); court.closeSubpath()
            ctx.fill(court, with: .color(Night.court))
            var lines = court
            lines.move(to: p(175, 34)); lines.addLine(to: p(175, 158))
            lines.move(to: p(103, 78)); lines.addLine(to: p(247, 78))
            lines.move(to: p(82, 120)); lines.addLine(to: p(268, 120))
            ctx.stroke(lines, with: .color(Night.text.opacity(0.6)), lineWidth: 1.5)
            var net = Path(); net.move(to: p(94, 96)); net.addLine(to: p(256, 96))
            ctx.stroke(net, with: .color(Night.text), lineWidth: 2.5)
            var view = Path()
            view.move(to: p(175, 186)); view.addLine(to: p(72, 150))
            view.move(to: p(175, 186)); view.addLine(to: p(278, 150))
            ctx.stroke(view, with: .color(Night.tint), style: StrokeStyle(lineWidth: 1.5, dash: [4, 5]))
            let phone = CGRect(x: 159 * sx, y: 176 * sy, width: 32 * sx, height: 18 * sy)
            ctx.fill(Path(roundedRect: phone, cornerRadius: 4), with: .color(Night.tint))
            ctx.fill(Path(ellipseIn: CGRect(x: 171 * sx, y: 181 * sy, width: 8 * sx, height: 8 * sx)), with: .color(Night.onSide))
        }
        .background(Night.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityLabel("手机放在底线正后方的示意图")
    }
}
