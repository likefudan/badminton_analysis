import SwiftUI

/// 夜场风格的首页：最新一场放最上面带比分，正在分析的排第二，其余是一行一段的列表，底部一个黄色按钮。
/// 没有底部标签栏，「我」从右上角头像进。录像都在这台手机上（DeviceJobs），不用登录。
struct NightHomeView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var jobs: DeviceJobs
    @StateObject private var summary = MatchSummary()
    @State private var showNew = DemoData.arg("-demoSheet") == "new"
    @State private var showMe = DemoData.arg("-demoSheet") == "me"
    @State private var path: [String] = DemoData.arg("-demoOpen").map { [$0] } ?? SelfTest.openActive

    private var unfinished: [DeviceJobs.Job] { jobs.unfinished }
    private var featured: Video? { store.videos.first }
    private var earlier: [Video] { Array(store.videos.dropFirst()) }
    private var isEmpty: Bool { store.videos.isEmpty && unfinished.isEmpty }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        header
                        if isEmpty {
                            NightEmptyHome { showNew = true }
                        } else {
                            if let f = featured {
                                NavigationLink(value: f.id) { NightFeaturedCard(video: f, info: summary.info[f.id]) }
                                    .buttonStyle(.plain)
                            }
                            inProgress
                            earlierList
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 130)
                }
                if !isEmpty { startButton }
            }
            .background(Night.bg.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { NightRecordingView(id: $0) }
            .fullScreenCover(isPresented: $showNew) { NightAnalyzeSheet().environmentObject(jobs) }
            .sheet(isPresented: $showMe) {
                NightMeView().environmentObject(app).environmentObject(store).environmentObject(jobs)
            }
            .task(id: featured.map { "\($0.id)|\(jobs.job($0.id)?.resultsVersion ?? 0)|\(jobs.job($0.id)?.rallyWinners?.hashValue ?? 0)" }) {
                if let f = featured { await summary.load(f) }
            }
        }
    }

    private var header: some View {
        HStack {
            Text("录像").font(.system(size: 34, weight: .bold)).foregroundStyle(Night.text)
            Spacer()
            Button { showMe = true } label: {
                Group {
                    if let c = NightMeView.initial(app.me) {
                        Text(c).font(.system(size: 16, weight: .semibold))
                    } else {
                        Image(systemName: "person.fill").font(.system(size: 17))
                    }
                }
                .foregroundStyle(Night.text)
                .frame(width: 44, height: 44)
                .background(Night.surface, in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 1))
            }
            .accessibilityLabel("我：占用空间、账号、帮助")
        }
        .frame(height: 44)
    }

    @ViewBuilder
    private var inProgress: some View {
        if !unfinished.isEmpty {
            VStack(spacing: 10) {
                ForEach(unfinished) { job in
                    NavigationLink(value: job.id) { NightJobRow(job: job) }.buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var earlierList: some View {
        if !earlier.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text("更早的").font(.system(size: 20, weight: .bold)).foregroundStyle(Night.text)
                    Spacer()
                    Text("\(earlier.count) 段").font(.system(size: 14)).foregroundStyle(Night.secondary)
                }
                ForEach(earlier) { v in
                    NavigationLink(value: v.id) { NightVideoRow(video: v) }.buttonStyle(.plain)
                }
            }
        }
    }

    private var startButton: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [Night.bg.opacity(0), Night.bg], startPoint: .top, endPoint: .bottom)
                .frame(height: 56).allowsHitTesting(false)
            Button { showNew = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "plus").font(.system(size: 17, weight: .bold))
                    Text("分析新录像").font(.system(size: 17, weight: .bold))
                }
                .foregroundStyle(Night.onYellow)
                .padding(.horizontal, 24)
                .frame(height: 52)
                .background(Night.yellow, in: Capsule())
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 12)
            .background(Night.bg)
        }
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
                        tag("最新", fg: Night.onYellow, bg: Night.yellow, weight: .bold)
                        tag(video.isDoubles ? "双打" : "单打", fg: Night.text, bg: Night.bg.opacity(0.7), weight: .semibold)
                    }
                    .padding(14)
                }
                .overlay(alignment: .bottomLeading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(video.displayTitle).font(.system(size: 22, weight: .bold)).foregroundStyle(Night.text).lineLimit(1)
                        Text(meta).font(.system(size: 13)).foregroundStyle(Night.hex(0xC9D3CE)).lineLimit(1)
                    }
                    .padding(.horizontal, 16).padding(.bottom, 12)
                }
            if let info, info.total > 0 {
                HStack(alignment: .top, spacing: 8) {
                    if info.judged > 0 {
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 0) {
                                Text("\(info.near)").foregroundStyle(Night.yellow)
                                Text(" : ").foregroundStyle(Night.dim)
                                Text("\(info.far)").foregroundStyle(Night.text)
                            }
                            .font(Night.num(26))
                            Text("判出的比分").font(.system(size: 12)).foregroundStyle(Night.secondary)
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

    private func tag(_ t: String, fg: Color, bg: Color, weight: Font.Weight) -> some View {
        Text(t).font(.system(size: 12, weight: weight)).foregroundStyle(fg)
            .padding(.horizontal, 10).padding(.vertical, 4)
            .background(bg, in: Capsule())
    }
}

/// 更早的录像：小封面、标题、一行说明。
struct NightVideoRow: View {
    let video: Video

    var body: some View {
        HStack(spacing: 12) {
            thumb
            VStack(alignment: .leading, spacing: 3) {
                Text(video.displayTitle).font(.system(size: 16, weight: .semibold)).foregroundStyle(Night.text).lineLimit(1)
                Text([Fmt.short(video.shotAt), video.isDoubles ? "双打" : "单打"].joined(separator: " · "))
                    .font(.system(size: 13)).foregroundStyle(Night.secondary).lineLimit(1)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Night.hex(0x5E6B65))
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
                Text(Fmt.clock(d)).font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(Night.text)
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
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 20)).foregroundStyle(Night.red)
                } else {
                    NightRing(progress: job.overall, color: job.state == .running ? Night.yellow : Night.dim)
                }
            }
            .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.displayTitle).font(.system(size: 16, weight: .semibold)).foregroundStyle(Night.text).lineLimit(1)
                Text(job.statusLine).font(.system(size: 13)).foregroundStyle(job.needsAttention ? Night.red : Night.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Night.hex(0x5E6B65))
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
        if needsCourt == true { return "没找到球场线，要你标一下" }
        switch state {
        case .queued: return redoOf != nil ? "重新分析：排队中" : "排队，前面的分析完就开始"
        case .failed: return "没分析成" + (error.map { "：" + $0 } ?? "")
        case .done, .uploading: return "分析完了"
        case .paused: return "暂停在「\(step.label)」"
        case .running:
            var s = (redoOf != nil ? "重新分析：" : "") + step.label
            if let e = etaSeconds { s += " · 约剩 \(max(1, Int((e / 60).rounded()))) 分钟" }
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
                Text("拍一段球，看清自己怎么打的").font(.system(size: 24, weight: .bold)).foregroundStyle(Night.text)
                Text("录像在这台 iPhone 上分析，不用登录，也不上传。").font(.system(size: 15)).foregroundStyle(Night.secondary)
            }
            NightFilmingTips()
            Button(action: start) {
                HStack(spacing: 8) { Image(systemName: "plus").font(.system(size: 17, weight: .bold)); Text("选一段录像来分析") }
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

    private func tip(_ n: Int, _ title: String, _ sub: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Text("\(n)").font(Night.num(15)).foregroundStyle(Night.yellow)
                .frame(width: 28, height: 28).background(Night.surface2, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.system(size: 16, weight: .semibold)).foregroundStyle(Night.text)
                Text(sub).font(.system(size: 14)).foregroundStyle(Night.secondary)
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
            ctx.fill(court, with: .color(Night.hex(0x10342A)))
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
            ctx.stroke(view, with: .color(Night.yellow), style: StrokeStyle(lineWidth: 1.5, dash: [4, 5]))
            let phone = CGRect(x: 159 * sx, y: 176 * sy, width: 32 * sx, height: 18 * sy)
            ctx.fill(Path(roundedRect: phone, cornerRadius: 4), with: .color(Night.yellow))
            ctx.fill(Path(ellipseIn: CGRect(x: 171 * sx, y: 181 * sy, width: 8 * sx, height: 8 * sx)), with: .color(Night.onYellow))
        }
        .background(Night.surface, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
        .accessibilityLabel("手机放在底线正后方的示意图")
    }
}
