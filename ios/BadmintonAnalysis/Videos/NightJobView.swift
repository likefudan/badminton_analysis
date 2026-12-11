import SwiftUI

/// 一段还没分析完的录像：进度圆环、每一步做到哪、暂停或继续。
/// 自动标定没找到球场时请人自己标；别的原因没分析成时说清楚停在哪一步、可以再试。
struct NightJobView: View {
    let job: DeviceJobs.Job
    @EnvironmentObject var jobs: DeviceJobs
    @State private var confirmRemove = false
    @State private var placingCourt = false
    @State private var showDetail = false
    @State private var showPerf = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                if job.needsCourt == true {
                    problem(tag: "停在「标定球场」", title: "找不到完整的球场线",
                            text: String(localized: "程序要先认出球场的边线，才能算每个人的位置和距离。这段录像里它没认出来，常见的原因是底线被挡住，或者球场没有全在画面里。\n\n你可以自己把球场的几个角在画面上拖到位，大约一分钟，然后接着分析。"))
                    Button("自己标球场，再分析") { placingCourt = true }.buttonStyle(NightPrimaryButtonStyle())
                    remove("删除这段录像")
                    detail
                } else if job.state == .failed {
                    problem(tag: "没分析成", title: "停在「\(job.step.label)」这一步", text: job.error ?? String(localized: "出错了，没有更多说明。"))
                    Button("再试一次") { jobs.resume(job.id) }.buttonStyle(NightPrimaryButtonStyle())
                    if ManualCourt.frame(jobs.dir(job)) != nil {
                        Button("自己标球场") { placingCourt = true }.buttonStyle(NightOutlineButtonStyle(height: 52)).frame(maxWidth: .infinity)
                    }
                    remove("删除这段录像")
                    detail
                } else {
                    progress
                }
            }
            .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 40)
        }
        .background(Night.bg.ignoresSafeArea())
        .navigationTitle(job.displayTitle)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $placingCourt) {
            ManualCourtView(dir: jobs.dir(job), stem: job.stem) { jobs.courtPlaced(job.id) }
        }
        .confirmationDialog("删除这次分析？", isPresented: $confirmRemove, titleVisibility: .visible) {
            Button("删除", role: .destructive) { Task { await jobs.remove(job.id) } }
        } message: {
            Text("App 里拷的原片和分析到一半的结果都会删掉，相册里的原片不受影响。")
        }
        .task {
            // 截图用
            if DemoData.arg("-demoSheet") == "court" { placingCourt = true }
            #if DEBUG
            if DemoData.arg("-demoPerf") == job.id { PerfMonitor.shared.fillDemo(job.id) }
            if DemoData.arg("-demoSheet") == "perf" { showPerf = true }
            #endif
            while !Task.isCancelled {  // 小表盘每秒读一次发热、CPU、内存
                PerfMonitor.shared.tick()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private var meta: String {
        var parts = [L10n.singles(job.singles)]
        if let d = job.meta["duration"] { parts.append(Fmt.dur(d)) }
        if let h = job.meta["height"] {
            parts.append((h >= 2160 ? "4K" : "\(Int(h))p") + (job.meta["fps"].map { String(localized: " \(Int($0.rounded())) 帧") } ?? ""))
        }
        return parts.joined(separator: " · ")
    }

    // MARK: 正在分析、排队、暂停

    private var progress: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(spacing: 16) {
                // 圆环两边四个小表盘一直在；详细的性能面板点下面的按钮才展开
                HStack(spacing: 0) {
                    VStack(spacing: 18) {
                        NightPerfDial(kind: .speed, jobId: job.id)
                        NightPerfDial(kind: .thermal, jobId: job.id)
                    }
                    .frame(maxWidth: .infinity)
                    ZStack {
                        NightRing(progress: job.overall, size: 176, width: 12, color: job.state == .running ? Night.tint : Night.dim)
                        HStack(alignment: .firstTextBaseline, spacing: 2) {
                            Text("\(Int((job.overall * 100).rounded()))").font(Night.num(56)).foregroundStyle(Night.text)
                            Text("%").font(.system(size: 20, weight: .semibold)).foregroundStyle(Night.secondary)
                        }
                    }
                    VStack(spacing: 18) {
                        NightPerfDial(kind: .cpu, jobId: job.id)
                        NightPerfDial(kind: .memory, jobId: job.id)
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(.top, 8)
                VStack(spacing: 4) {
                    Text(headline).font(.system(size: 22, weight: .bold)).foregroundStyle(Night.text).multilineTextAlignment(.center)
                    Text(subline).font(.system(size: 14)).foregroundStyle(Night.secondary).multilineTextAlignment(.center)
                    Text(meta + (job.redoOf != nil ? String(localized: " · 重新分析") : "")).font(.system(size: 13)).foregroundStyle(Night.dim).padding(.top, 2)
                }
            }
            .frame(maxWidth: .infinity)
            VStack(spacing: 8) {
                Button { withAnimation(.snappy(duration: 0.2)) { showPerf.toggle() } } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "gauge.with.dots.needle.33percent").font(.system(size: 13, weight: .semibold))
                        Text("性能详情").font(.system(size: 14, weight: .semibold))
                        Image(systemName: showPerf ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(Night.secondary)
                    .frame(maxWidth: .infinity, minHeight: 44)
                }
                if showPerf { NightPerfPanel(jobId: job.id) }
            }
            steps
            Text("手机发热是正常的。被系统停下的话，回到 App 或者充电时会从停下的地方接着分析。")
                .font(.system(size: 13)).foregroundStyle(Night.secondary)
            HStack(spacing: 12) {
                if job.state == .running {
                    Button("暂停") { jobs.pause(job.id) }.buttonStyle(NightOutlineButtonStyle(height: 52))
                } else if job.state == .paused {
                    Button("继续") { jobs.resume(job.id) }.buttonStyle(NightPrimaryButtonStyle(height: 52))
                }
                Button("取消分析") { confirmRemove = true }
                    .buttonStyle(NightOutlineButtonStyle(color: Night.red, height: 52))
            }
        }
    }

    private var headline: String {
        switch job.state {
        case .queued: return String(localized: "排队中")
        case .paused: return String(localized: "暂停了")
        default:
            if let e = job.etaSeconds { return String(localized: "大约还要 \(max(1, Int((e / 60).rounded()))) 分钟") }
            return job.step.label
        }
    }

    private var subline: String {
        switch job.state {
        case .queued: return String(localized: "前面的录像分析完就开始")
        case .paused: return job.note ?? String(localized: "点「继续」从停下的地方接着分析")
        default: return job.note ?? String(localized: "可以锁屏或去用别的 App，锁屏上能看到进度")
        }
    }

    // MARK: 每一步

    private var steps: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(DeviceJobs.steps, id: \.self) { s in
                let status = job.steps[s.rawValue] ?? "pending"
                HStack(alignment: .top, spacing: 12) {
                    icon(status).frame(width: 20, height: 20)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(s.label)
                            .font(.system(size: 15, weight: status == "running" ? .semibold : .regular))
                            .foregroundStyle(status == "pending" || status == "skipped" ? Night.dim : Night.text)
                        if status == "running" || status == "failed", let d = job.stepDetail[s.rawValue], !d.isEmpty {
                            Text(d).font(.system(size: 13)).foregroundStyle(status == "failed" ? Night.red : Night.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    if status == "done", let t = job.stepSeconds[s.rawValue], t >= 1 {
                        Text(Fmt.dur(t)).font(.system(size: 13).monospacedDigit()).foregroundStyle(Night.dim)
                    } else if status == "skipped" {
                        Text("跳过").font(.system(size: 13)).foregroundStyle(Night.dim)
                    }
                }
                .padding(.vertical, 7)
                .accessibilityElement(children: .combine)
            }
        }
        .nightCard(padding: 16, radius: 20)
    }

    @ViewBuilder
    private func icon(_ status: String) -> some View {
        switch status {
        case "done": Image(systemName: "checkmark.circle.fill").font(.system(size: 17)).foregroundStyle(Night.green).accessibilityLabel("做完了")
        case "running": NightRing(progress: job.fraction, size: 17, width: 3, color: job.state == .running ? Night.tint : Night.dim)
        case "failed": Image(systemName: "xmark.circle.fill").font(.system(size: 17)).foregroundStyle(Night.red).accessibilityLabel("出错")
        case "skipped": Image(systemName: "minus.circle").font(.system(size: 17)).foregroundStyle(Night.dim)
        default: Image(systemName: "circle").font(.system(size: 17)).foregroundStyle(Night.muted).accessibilityLabel("还没开始")
        }
    }

    // MARK: 出了问题

    private func problem(tag: LocalizedStringKey, title: LocalizedStringKey, text: String) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 24)).foregroundStyle(Night.red)
                .frame(width: 56, height: 56).background(Night.red.opacity(0.14), in: Circle())
                .padding(.top, 8)
            VStack(alignment: .leading, spacing: 6) {
                Text(tag).font(.system(size: 13, weight: .semibold)).foregroundStyle(Night.red)
                Text(title).font(.system(size: 26, weight: .bold)).foregroundStyle(Night.text)
                Text(meta).font(.system(size: 13)).foregroundStyle(Night.dim)
            }
            Text(text).font(.system(size: 16)).foregroundStyle(Night.soft).lineSpacing(3)
                .textSelection(.enabled)
        }
    }

    private func remove(_ title: LocalizedStringKey) -> some View {
        Button(title) { confirmRemove = true }
            .font(.system(size: 16, weight: .semibold)).foregroundStyle(Night.red)
            .frame(maxWidth: .infinity, minHeight: 48)
    }

    private var detail: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button { withAnimation(.snappy(duration: 0.2)) { showDetail.toggle() } } label: {
                HStack(spacing: 6) {
                    Text("看技术细节").font(.system(size: 14, weight: .semibold))
                    Image(systemName: showDetail ? "chevron.up" : "chevron.down").font(.system(size: 11, weight: .semibold))
                }
                .foregroundStyle(Night.secondary)
                .frame(maxWidth: .infinity, minHeight: 44)
            }
            if showDetail {
                if !job.detail.isEmpty {
                    Text(job.detail).font(.system(size: 13)).foregroundStyle(Night.secondary).textSelection(.enabled)
                }
                steps
            }
        }
    }
}
