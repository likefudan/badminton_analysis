import PhotosUI
import SwiftUI

/// 「完整性能测试」 (开发者): pick a recording, the app analyses it the whole way with timing on, then decodes it
/// alone and times each model alone; the report shows where the time went. See PerfTest.
/// Developer page: its words are not in the string catalog (verbatim).
struct PerfTestPage: View {
    @ObservedObject private var test = PerfTest.shared
    @EnvironmentObject private var jobs: DeviceJobs
    @State private var picked: PhotosPickerItem?
    @State private var singles = false
    @State private var bench = true
    @State private var loading = false
    @State private var confirmDelete = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let r = test.report, !test.running {
                    PerfReportView(report: r, dir: test.reportDir)
                    Button { test.clearShown() } label: { Text(verbatim: "← 回到开始") }.foregroundStyle(Night.tint)
                } else {
                    start
                }
            }
            .padding(16)
        }
        .background(Night.bg)
        .navigationTitle(Text(verbatim: "完整性能测试"))
        .onAppear {
            test.refreshPast()
            // `-perfTestShowLatest`: open the newest report (screenshots, -demoMe perftest)
            if ProcessInfo.processInfo.arguments.contains("-perfTestShowLatest"), test.report == nil, let d = test.past.first { test.open(d) }
        }
        .onChange(of: picked) { _, item in
            guard let item else { return }
            picked = nil
            loading = true
            Task {
                defer { loading = false }
                guard let movie = try? await item.loadTransferable(type: PickedMovie.self) else { return }
                var o = PerfTest.Options(); o.singles = singles; o.bench = bench
                test.start(video: movie.url, filename: movie.originalName.isEmpty ? movie.url.lastPathComponent : movie.originalName,
                           options: o, ownsVideo: true)
            }
        }
    }

    @ViewBuilder private var start: some View {
        card {
            Text(verbatim: "用一段录像把完整分析跑一遍（和「分析录像」一样的每一步），同时记下每一步、每个模型调用、每条流水线的时间，系统的 CPU、内存和发热；再单独测「只解码」和每个模型。测完给出每一步的耗时条和瓶颈结论。")
                .font(.system(size: 14)).foregroundStyle(Night.soft)
            Text(verbatim: "计时不改变分析结果。测试的录像不会出现在录像列表里，也不上传；结果存在 App 的「文稿/perftest」里。整段要跑完，请保持亮屏、App 在前台。冷机测：先放凉手机。")
                .font(.system(size: 13)).foregroundStyle(Night.secondary)
        }
        if test.running {
            card {
                HStack { ProgressView().tint(Night.tint); Text(verbatim: test.phase).foregroundStyle(Night.text).font(.system(size: 15, weight: .semibold)) }
                if !test.detail.isEmpty { Text(verbatim: test.detail).font(.system(size: 13)).foregroundStyle(Night.secondary) }
                ProgressView(value: min(1, max(0, test.fraction))).tint(Night.tint)
                Button(role: .destructive) { test.stop() } label: { Text(verbatim: "停止") }
            }
        } else {
            card {
                Toggle(isOn: $singles) { Text(verbatim: "单打") }.tint(Night.green)
                Toggle(isOn: $bench) { Text(verbatim: "分析完再测「只解码」和单个模型（多 3–4 分钟）") }.tint(Night.green)
                if jobs.items.contains(where: \.active) {
                    Text(verbatim: "有录像正在分析或排队：等它做完再测。").font(.system(size: 13)).foregroundStyle(Night.red)
                }
                PhotosPicker(selection: $picked, matching: .videos, preferredItemEncoding: .current) {
                    Text(verbatim: loading ? "正在从相册拷原片…" : "选录像，开始测试")
                        .font(.system(size: 16, weight: .semibold)).foregroundStyle(Night.onAccent)
                        .frame(maxWidth: .infinity).padding(.vertical, 12)
                        .background(Night.accent, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
                .disabled(loading || jobs.items.contains(where: \.active))
                if let e = test.error { Text(verbatim: e).font(.system(size: 13)).foregroundStyle(Night.red) }
            }
            if !test.past.isEmpty {
                Text(verbatim: "以前的测试").font(.system(size: 13, weight: .semibold)).foregroundStyle(Night.secondary)
                card {
                    ForEach(test.past, id: \.self) { d in
                        Button { test.open(d) } label: {
                            HStack { Text(verbatim: d.lastPathComponent).font(.system(size: 14)).foregroundStyle(Night.text); Spacer()
                                Image(systemName: "chevron.right").foregroundStyle(Night.faint) }
                        }
                    }
                    Button(role: .destructive) { confirmDelete = true } label: { Text(verbatim: "删除全部测试结果") }
                        .confirmationDialog(Text(verbatim: "删除全部测试结果？"), isPresented: $confirmDelete) {
                            Button(role: .destructive) { test.deleteAll() } label: { Text(verbatim: "删除") }
                        }
                }
            }
        }
    }

    private func card<C: View>(@ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 10, content: c)
            .padding(14).frame(maxWidth: .infinity, alignment: .leading)
            .background(Night.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }
}

/// The report: conclusions first, then bars for the steps, the frame pass's lines and models, the system.
struct PerfReportView: View {
    let report: PerfReport
    let dir: URL?
    @State private var copied = false

    var body: some View {
        let r = report
        VStack(alignment: .leading, spacing: 14) {
            section("结论") {
                Text(verbatim: "\(r.video.name) · \(r.video.width)×\(r.video.height) · \(String(format: "%.0f", r.video.fps)) 帧/秒 · \(String(format: "%.0f", r.video.durationS)) 秒 · \(r.singles ? "单打" : "双打")")
                    .font(.system(size: 13)).foregroundStyle(Night.secondary)
                Text(verbatim: "\(r.device) · 开始时\(r.thermalStart) → 分析完\(r.thermalAfterAnalysis)")
                    .font(.system(size: 12)).foregroundStyle(Night.dim)
                ForEach(Array(r.conclusions.enumerated()), id: \.offset) { _, c in
                    Text(verbatim: "• " + c).font(.system(size: 14)).foregroundStyle(Night.text).fixedSize(horizontal: false, vertical: true)
                }
            }
            section(String(format: "各步骤 · 共 %.0f 秒", r.totalSeconds)) {
                ForEach(r.stages) { b in bar(b.label, b.share, String(format: "%.1f 秒", b.value)) }
                ForEach(Array(r.notes.enumerated()), id: \.offset) { _, n in Text(verbatim: n).font(.system(size: 12)).foregroundStyle(Night.secondary) }
            }
            section(String(format: "逐帧 · %.1f 帧/秒 · 每条线忙的时间", r.framesFps)) {
                ForEach(r.lines) { l in
                    bar(l.label, l.busy, String(format: "%.0f%%", l.busy * 100))
                    Text(verbatim: String(format: "每件 %.1f / %.1f ms（中位/P90）· 排队 %.1f ms · 满了让上一段等 %.1f 秒", l.itemMedianMs, l.itemP90Ms, l.queueMedianMs, l.fullSeconds)
                         + (l.cpuShare.map { String(format: " · CPU %.0f%%", $0 * 100) } ?? ""))
                        .font(.system(size: 11)).foregroundStyle(Night.dim).padding(.bottom, 4)
                }
            }
            section("模型调用（分析里 vs 单独跑）") {
                let maxMs = max(1, r.models.map(\.medianMs).max() ?? 1)
                ForEach(r.models) { m in
                    bar("\(m.label) · \(m.chip)", m.medianMs / maxMs, String(format: "%.1f ms", m.medianMs), sub: m.soloMs.map { $0 / maxMs })
                    Text(verbatim: String(format: "%d 次 · P90 %.1f · 每帧 %.1f ms", m.calls, m.p90Ms, m.perFrameMs)
                         + (m.soloMs.map { String(format: " · 单独 %.1f，多出 %.1f ms（等芯片，估算）", $0, m.waitMs ?? 0) } ?? ""))
                        .font(.system(size: 11)).foregroundStyle(Night.dim).padding(.bottom, 4)
                }
                if let a = r.aneBusy {
                    Text(verbatim: String(format: "神经引擎：有调用 %.0f%% 的时间（上限）", a * 100)
                         + (r.aneEstimate.map { String(format: "，估算在算 %.0f%%", $0 * 100) } ?? "")
                         + (r.aneConcurrency.map { String(format: "，平均同时 %.1f 个调用", $0) } ?? ""))
                        .font(.system(size: 13)).foregroundStyle(Night.soft)
                }
                if let g = r.gpuShrinkMsPerFrame {
                    Text(verbatim: String(format: "GPU（缩图）：每帧 %.2f ms，占 %.1f%%", g, (r.gpuShare ?? 0) * 100)).font(.system(size: 13)).foregroundStyle(Night.soft)
                }
            }
            section("逐帧的每一步（每帧平均 ms）") {
                let maxMs = max(0.1, r.steps.map(\.perFrameMs).max() ?? 1)
                ForEach(r.steps) { x in
                    bar(x.label, x.perFrameMs / maxMs, String(format: "%.2f", x.perFrameMs),
                        caption: String(format: "%@ · 每次 %.2f / %.2f ms · %d 次", x.line, x.medianMs, x.p90Ms, x.calls) + (x.cpuShare.map { String(format: " · CPU %.0f%%", $0 * 100) } ?? ""))
                }
            }
            if !r.timeline.isEmpty {
                section("随时间：帧/秒和发热") { PerfTimeline(points: r.timeline) }
            }
            section("系统") {
                line("CPU", String(format: "平均 %.1f 核，最高 %.1f 核", r.cpuAvgCores, r.cpuMaxCores) + (r.cpuWatts.map { String(format: "，约 %.1f 瓦", $0) } ?? ""))
                line("内存", String(format: "最高 %.0f MB，峰值 %.0f MB", r.maxFootprintMB, r.peakFootprintMB)
                     + (r.minAvailableMB > 0 ? String(format: "，最少可用 %.0f MB", r.minAvailableMB) : ""))
                line("发热", r.thermalTime.map { String(format: "%@ %.0f 秒", $0.label, $0.value) }.joined(separator: "，"))
                let maxT = max(0.1, r.threads.first?.seconds ?? 1)
                ForEach(Array(r.threads.prefix(8).enumerated()), id: \.offset) { _, t in bar(t.name, t.seconds / maxT, String(format: "%.1f 秒", t.seconds)) }
            }
            if !r.finishSteps.isEmpty || !r.videoSteps.isEmpty {
                section("后处理和剪视频") {
                    let maxS = max(0.01, (r.finishSteps + r.videoSteps).map(\.value).max() ?? 1)
                    ForEach(r.finishSteps + r.videoSteps) { b in bar(b.label + (b.note.isEmpty ? "" : "（\(b.note)）"), b.value / maxS, String(format: "%.2f 秒", b.value)) }
                }
            }
            if let d = r.decode {
                section("只解码") {
                    line("和分析一样（BGRA、转正）", String(format: "%.0f 帧/秒", d.bgraFps))
                    line("YUV 原样", String(format: "%.0f 帧/秒", d.yuvFps))
                    line("测时温度", d.thermal)
                }
            }
            if !r.bench.isEmpty {
                section("单独测模型（中位 ms）· 测完\(r.thermalAfterBench)") {
                    ForEach(Array(r.bench.enumerated()), id: \.offset) { _, b in
                        line("\(b.model) · \(b.units)", b.error ?? String(format: "%.1f（P90 %.1f）", b.medianMs, b.p90Ms))
                    }
                }
            }
            if !r.together.isEmpty {
                section("神经引擎上三个模型一起跑") {
                    ForEach(Array(r.together.enumerated()), id: \.offset) { _, t in
                        line(t.model, String(format: "单独 %.1f → 一起 %.1f ms", t.soloMs, t.togetherMs))
                    }
                }
            }
            HStack {
                Button { UIPasteboard.general.string = r.text; copied = true } label: { Text(verbatim: copied ? "已复制" : "复制报告文字") }
                Spacer()
                ShareLink(item: r.text) { Text(verbatim: "分享") }
            }.foregroundStyle(Night.tint)
            if let dir { Text(verbatim: "文件：文稿/perftest/\(dir.lastPathComponent)/（report.json、report.txt、events.csv…）").font(.system(size: 11)).foregroundStyle(Night.dim) }
        }
    }

    private func section<C: View>(_ title: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title).font(.system(size: 15, weight: .semibold)).foregroundStyle(Night.text)
            c()
        }
        .padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(Night.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private func line(_ k: String, _ v: String) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(verbatim: k).font(.system(size: 13)).foregroundStyle(Night.secondary)
            Spacer()
            Text(verbatim: v).font(.system(size: 13)).foregroundStyle(Night.text).monospacedDigit().multilineTextAlignment(.trailing)
        }
    }

    /// A labelled bar, `share` 0...1 of the row's width; `sub` a thinner second bar (the same model alone).
    private func bar(_ label: String, _ share: Double, _ value: String, sub: Double? = nil, caption: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                Text(verbatim: label).font(.system(size: 13)).foregroundStyle(Night.soft).lineLimit(1)
                Spacer()
                Text(verbatim: value).font(.system(size: 13, weight: .semibold)).foregroundStyle(Night.text).monospacedDigit()
            }
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Night.track)
                    Capsule().fill(Night.tint).frame(width: g.size.width * min(1, max(0.005, share)))
                    if let sub { Capsule().fill(Night.far).frame(width: g.size.width * min(1, max(0.005, sub)), height: 3).offset(y: 5) }
                }
            }.frame(height: 8)
            if let caption { Text(verbatim: caption).font(.system(size: 11)).foregroundStyle(Night.dim) }
        }
    }
}

/// Frames a second over the frame pass, each 5 s a column, coloured by how hot the phone said it was.
struct PerfTimeline: View {
    let points: [PerfReport.Point]
    var body: some View {
        let maxF = max(1, points.map(\.fps).max() ?? 1)
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { g in
                HStack(alignment: .bottom, spacing: 1) {
                    ForEach(Array(points.enumerated()), id: \.offset) { _, p in
                        Rectangle().fill(color(p.thermal)).frame(height: max(2, g.size.height * p.fps / maxF))
                    }
                }
            }.frame(height: 90)
            HStack(spacing: 10) {
                ForEach(0..<4) { k in HStack(spacing: 4) { Circle().fill(color(k)).frame(width: 7, height: 7)
                    Text(verbatim: ["正常", "微热", "热", "过热"][k]).font(.system(size: 11)).foregroundStyle(Night.dim) } }
                Spacer()
                Text(verbatim: String(format: "最高 %.1f 帧/秒", maxF)).font(.system(size: 11)).foregroundStyle(Night.dim)
            }
        }
    }
    private func color(_ t: Int) -> Color { [Night.green, Night.near, Color.orange, Night.red][min(3, max(0, t))] }
}
