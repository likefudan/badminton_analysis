import SwiftUI

/// 夜场风格的首页：最新一场放最上面带比分，正在分析的排第二，其余是一行一段的列表，底部一个黄色按钮。
/// 没有底部标签栏，「我」从右上角头像进。
struct NightHomeView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var store: VideoStore
    @EnvironmentObject var uploads: UploadManager
    @EnvironmentObject var jobs: DeviceJobs
    @StateObject private var summary = MatchSummary()
    @State private var showUpload = DemoData.arg("-demoSheet") == "upload"
    @State private var showMe = DemoData.arg("-demoRoot") == "settings"
    @State private var path: [String] = DemoData.arg("-demoOpen").map { [$0] } ?? []

    private var me: Me? { app.me }
    private var activeJobs: [DeviceJobs.Job] { jobs.items.filter { $0.state != .done } }
    private var jobVideoIds: Set<String> { Set(activeJobs.compactMap(\.videoId)) }
    private var featured: Video? { store.videos.first { $0.isDone } }
    private var busy: [Video] { store.videos.filter { (!$0.isUploaded || $0.isBusy) && !jobVideoIds.contains($0.id) } }
    private var earlier: [Video] { store.videos.filter { $0.id != featured?.id && $0.isUploaded && !$0.isBusy } }
    private var isEmpty: Bool { store.videos.isEmpty && activeJobs.isEmpty && uploads.items.isEmpty }
    private var canStart: Bool { me?.canStartAnalysis == true }

    var body: some View {
        NavigationStack(path: $path) {
            ZStack(alignment: .bottom) {
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        header
                        if !store.loaded && store.error == nil {
                            ProgressView().tint(Night.secondary).frame(maxWidth: .infinity).padding(.top, 80)
                        } else if isEmpty {
                            NightEmptyHome(canStart: canStart) { showUpload = true }
                        } else {
                            if let f = featured {
                                NavigationLink(value: f.id) { NightFeaturedCard(video: f, info: summary.info[f.id]) }
                                    .buttonStyle(.plain)
                            }
                            inProgress
                            earlierList
                        }
                        if let e = store.error {
                            Label("读取失败：" + e, systemImage: "exclamationmark.triangle")
                                .font(.footnote).foregroundStyle(Night.red)
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 4)
                    .padding(.bottom, 130)
                }
                .refreshable { await store.refresh() }
                if canStart && !isEmpty { startButton }
            }
            .background(Night.bg.ignoresSafeArea())
            .toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: String.self) { NightResultView(videoId: $0) }
            .sheet(isPresented: $showUpload) {
                UploadSheet(macAllowed: me?.canUpload == true).environmentObject(uploads).environmentObject(jobs)
            }
            .sheet(isPresented: $showMe) {
                SettingsView().environmentObject(app).environmentObject(uploads)
            }
            .task { await store.refresh() }
            .task(id: featured.map { "\($0.id)|\($0.results.count)" }) {
                if let f = featured { await summary.load(f) }
            }
        }
    }

    private var header: some View {
        HStack {
            Text("录像").font(.system(size: 34, weight: .bold)).foregroundStyle(Night.text)
            Spacer()
            Button { showMe = true } label: {
                Text(initial)
                    .font(.system(size: 16, weight: .semibold)).foregroundStyle(Night.text)
                    .frame(width: 44, height: 44)
                    .background(Night.surface, in: Circle())
                    .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 1))
            }
            .accessibilityLabel("我")
        }
        .frame(height: 44)
    }

    private var initial: String {
        let n = (me?.name?.isEmpty == false ? me?.name : me?.email) ?? ""
        return n.first.map { String($0).uppercased() } ?? "我"
    }

    @ViewBuilder
    private var inProgress: some View {
        if !activeJobs.isEmpty || !busy.isEmpty || !uploads.items.isEmpty {
            VStack(spacing: 10) {
                ForEach(activeJobs) { NightJobRow(job: $0) }
                ForEach(uploads.items) { item in
                    UploadRow(item: item).nightCard(padding: 14, radius: 20)
                }
                ForEach(busy) { v in
                    NavigationLink(value: v.id) { NightBusyRow(video: v) }.buttonStyle(.plain)
                }
            }
        }
    }

    @ViewBuilder
    private var earlierList: some View {
        if !earlier.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: .firstTextBaseline) {
                    Text(featured == nil ? "全部" : "更早的").font(.system(size: 20, weight: .bold)).foregroundStyle(Night.text)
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
            Button { showUpload = true } label: {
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
                Text(sub).font(.system(size: 13)).foregroundStyle(video.isFailed ? Night.red : Night.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Night.hex(0x5E6B65))
        }
        .frame(minHeight: 63)
        .contentShape(Rectangle())
    }

    private var thumb: some View {
        Group {
            if video.isFailed {
                Night.surface2.overlay(Image(systemName: "exclamationmark.triangle").font(.system(size: 20)).foregroundStyle(Night.red))
            } else if let cover = video.coverName {
                Color.clear.overlay { RemoteImage(videoId: video.id, name: cover, size: video.result(cover)?.size, contentMode: .fill) }
            } else {
                Night.surface2.overlay(Image(systemName: "video").foregroundStyle(Night.dim))
            }
        }
        .frame(width: 112, height: 63)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(alignment: .bottomTrailing) {
            if !video.isFailed, let d = video.meta?["duration"].double {
                Text(Fmt.clock(d)).font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(Night.text)
                    .padding(.horizontal, 5).padding(.vertical, 1)
                    .background(Night.bg.opacity(0.75), in: RoundedRectangle(cornerRadius: 6))
                    .padding(5)
            }
        }
    }

    private var sub: String {
        if video.isFailed { return "没分析成" + ((video.job?.error?.isEmpty == false) ? "：\(video.job!.error!)" : "") }
        var parts = [Fmt.short(video.shotAt), video.isDoubles ? "双打" : "单打"]
        if video.jobStatus == "archived" { parts.append("结果已清理") }
        return parts.joined(separator: " · ")
    }
}

/// 在这台手机上分析的一段：圆环进度、现在在做什么、暂停或继续。
struct NightJobRow: View {
    @EnvironmentObject var jobs: DeviceJobs
    let job: DeviceJobs.Job
    @State private var confirmRemove = false

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Night.surface2)
                if job.state == .failed {
                    Image(systemName: "exclamationmark.triangle").font(.system(size: 20)).foregroundStyle(Night.red)
                } else {
                    NightRing(progress: job.overall, color: job.state == .paused ? Night.dim : Night.yellow)
                }
            }
            .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(job.displayTitle).font(.system(size: 16, weight: .semibold)).foregroundStyle(Night.text).lineLimit(1)
                Text(status).font(.system(size: 13)).foregroundStyle(job.state == .failed ? Night.red : Night.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            if job.state == .running {
                round("pause.fill", "暂停") { jobs.pause(job.id) }
            } else if job.state == .paused || job.state == .failed {
                round("play.fill", job.state == .failed ? "重试" : "继续") { jobs.resume(job.id) }
            }
            if job.state != .running && job.state != .uploading {
                round("trash", "删除") { confirmRemove = true }
            }
        }
        .nightCard(padding: 12, radius: 20)
        .confirmationDialog("删除这次分析？", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("删除", role: .destructive) { Task { await jobs.remove(job.id) } }
        } message: {
            Text("App 里拷的原片和分析到一半的结果都会删掉，相册里的原片不受影响。")
        }
    }

    private var status: String {
        switch job.state {
        case .queued: return "排队，前面的分析完就开始"
        case .failed: return "没分析成：" + (job.error ?? "")
        case .done: return "分析完了"
        case .paused: return "暂停在「\(job.step.label)」" + (job.note.map { " · " + $0 } ?? "")
        case .uploading: return "正在上传结果"
        case .running:
            var s = job.step.label
            if let e = job.etaSeconds { s += " · 约剩 \(max(1, Int((e / 60).rounded()))) 分钟" }
            return s
        }
    }

    private func round(_ icon: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.text)
                .frame(width: 44, height: 44).background(Night.surface2, in: Circle())
        }
        .accessibilityLabel(label)
    }
}

/// 服务器上还在传或者还在处理的一段。
struct NightBusyRow: View {
    @EnvironmentObject var store: VideoStore
    let video: Video

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Night.surface2)
                NightRing(progress: video.overallProgress ?? 0)
            }
            .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 3) {
                Text(video.displayTitle).font(.system(size: 16, weight: .semibold)).foregroundStyle(Night.text).lineLimit(1)
                Text(store.statusText(video)).font(.system(size: 13)).foregroundStyle(Night.secondary).lineLimit(2)
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.right").font(.system(size: 13, weight: .semibold)).foregroundStyle(Night.hex(0x5E6B65))
        }
        .nightCard(padding: 12, radius: 20)
    }
}

/// 第一次打开：教怎么拍，一个按钮选录像。
struct NightEmptyHome: View {
    let canStart: Bool
    let start: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            PhoneBehindCourt().frame(height: 206)
            VStack(alignment: .leading, spacing: 6) {
                Text("拍一段球，看清自己怎么打的").font(.system(size: 24, weight: .bold)).foregroundStyle(Night.text)
                Text("录像在这台 iPhone 上分析。").font(.system(size: 15)).foregroundStyle(Night.secondary)
            }
            VStack(alignment: .leading, spacing: 16) {
                tip(1, "手机横着放在底线正后方", "架得越高越好，至少到胸口")
                tip(2, "整块球场都在画面里", "四条边线和球网都要看得到")
                tip(3, "用 4K 60 帧拍", "1080p 也能分析，球会更难找")
            }
            if canStart {
                Button(action: start) {
                    HStack(spacing: 8) { Image(systemName: "plus").font(.system(size: 17, weight: .bold)); Text("选一段录像来分析") }
                }
                .buttonStyle(NightPrimaryButtonStyle())
                .padding(.top, 8)
            }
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
private struct PhoneBehindCourt: View {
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
