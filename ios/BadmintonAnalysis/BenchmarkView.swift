import PhotosUI
import SwiftUI
import UIKit

@MainActor
final class BenchStore: ObservableObject {
    @Published var models = ModelCatalog.all()
    @Published var results: [BenchResult] = []
    @Published var sustained: SustainedResult?
    @Published var decode: DecodeResult?
    @Published var busy: String?

    var device: String {
        var u = utsname()
        uname(&u)
        let machine = withUnsafeBytes(of: &u.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return "\(machine) · iOS \(UIDevice.current.systemVersion)"
    }

    /// Fastest compute units per model, from the per-model table.
    var best: [String: Units] {
        var b: [String: BenchResult] = [:]
        for r in results where r.error == nil {
            if let o = b[r.model.id], o.medianMs <= r.medianMs { continue }
            b[r.model.id] = r
        }
        return b.mapValues(\.units)
    }

    func runModels() {
        busy = "测单个模型…"
        results = []
        UIApplication.shared.isIdleTimerDisabled = true
        let models = self.models
        Task.detached(priority: .userInitiated) {
            for m in models {
                for u in Units.all {
                    await MainActor.run { self.busy = "\(m.label) · \(u.name)" }
                    let r = ModelBench.run(m, u)
                    await MainActor.run { self.results.append(r) }
                }
            }
            await MainActor.run { self.busy = nil; UIApplication.shared.isIdleTimerDisabled = false }
        }
    }

    func runSustained(minutes: Int) {
        busy = "持续测试 \(minutes) 分钟，别锁屏…"
        sustained = nil
        UIApplication.shared.isIdleTimerDisabled = true
        let models = self.models, best = self.best
        Task.detached(priority: .userInitiated) {
            let r = SustainedBench.run(models: models, best: best, seconds: Double(minutes * 60)) { p in
                Task { @MainActor in self.sustained = p }
            }
            await MainActor.run {
                self.sustained = r; self.busy = nil; UIApplication.shared.isIdleTimerDisabled = false
                // 「新分析」估时间用（没有足够的分析记录时）：最后一分钟的速度
                if r.error == nil, r.tenMinuteClipMinutes > 0 { Pace.benchFps = 36000 / (r.tenMinuteClipMinutes * 60) }
            }
        }
    }

    func runDecode(_ item: PhotosPickerItem) {
        busy = "从相册拷原片…"
        decode = nil
        Task {
            do {
                guard let movie = try await item.loadTransferable(type: PickedMovie.self) else {
                    busy = nil; return
                }
                busy = "解码中…"
                let r = await Task.detached(priority: .userInitiated) { await DecodeBench.run(url: movie.url) }.value
                try? FileManager.default.removeItem(at: movie.url)
                decode = r
            } catch {
                decode = DecodeResult(error: error.localizedDescription)
            }
            busy = nil
        }
    }

    var report: String {
        var s = "Badminton Analysis 测速\n设备：\(device)\n温度：\(thermalName())\n"
        if !results.isEmpty {
            s += "\n单个模型（中位数 / P90 毫秒，加载毫秒）\n"
            for r in results {
                s += "- \(r.model.id) [\(r.units.name)]: "
                s += r.error.map { "失败 \($0)" } ??
                    String(format: "%.1f / %.1f ms，加载 %.0f ms，首次 %.0f ms，%d 次", r.medianMs, r.p90Ms, r.loadMs, r.firstMs, r.runs)
                s += "\n"
            }
        }
        if let t = sustained {
            s += "\n持续测试：\(t.plan.joined(separator: "；"))\n"
            s += String(format: "共 %d 帧 / %.0f 秒 = %.1f 帧/秒；10 分钟 60 帧录像约 %.0f 分钟\n", t.frames, t.seconds, t.fps, t.tenMinuteClipMinutes)
            for x in t.slices { s += String(format: "  %d 秒：%.1f 帧/秒，%@\n", x.second, x.fps, x.thermal) }
            if let e = t.error { s += "错误：\(e)\n" }
        }
        if let d = decode {
            s += "\n解码：\(d.width)x\(d.height) \(d.codec) \(String(format: "%.0f", d.nominalFps)) 帧，"
            s += String(format: "%.0f 秒，%.0f MB；解了 %d 帧 / %.1f 秒 = %.0f 帧/秒\n", d.durationS, d.sizeMB, d.frames, d.seconds, d.fps)
            if d.scaledFrames > 0 { s += String(format: "  解码并缩到 1920 宽：%d 帧 / %.1f 秒 = %.0f 帧/秒\n", d.scaledFrames, d.scaledSeconds, d.scaledFps) }
            if let e = d.error { s += "错误：\(e)\n" }
        }
        return s
    }
}

struct BenchmarkView: View {
    @StateObject private var store = BenchStore()
    @State private var minutes = 3
    @State private var picked: PhotosPickerItem?

    var body: some View {
        NavigationStack {
            List {
                Section("开发者") {
                    NavigationLink("在手机上分析球员") { AnalysisDevView() }
                }
                Section("设备") {
                    Text(store.device)
                    Text("模型 \(store.models.count) 个")
                }
                if let busy = store.busy {
                    Section { HStack { ProgressView(); Text(busy) } }
                }
                Section {
                    Button("1. 测每个模型（约 3–6 分钟）") { store.runModels() }
                        .disabled(store.busy != nil || store.models.isEmpty)
                    ForEach(store.results) { r in
                        HStack {
                            Text("\(r.model.label) · \(r.units.name)")
                            Spacer()
                            if let e = r.error { Text(e).foregroundStyle(.red).lineLimit(1) }
                            else { Text(String(format: "%.1f ms", r.medianMs)).monospacedDigit() }
                        }.font(.callout)
                    }
                } header: { Text("单个模型") } footer: {
                    if store.models.isEmpty { Text("还没有下载分析模型：先在「分析录像」里用手机分析一次（会自动下载）。") }
                }
                Section("持续测试（模拟分析时的发热降速）") {
                    Picker("时长", selection: $minutes) {
                        ForEach([1, 3, 5, 10], id: \.self) { Text("\($0) 分钟") }
                    }
                    Button("2. 开始持续测试") { store.runSustained(minutes: minutes) }
                        .disabled(store.busy != nil || store.models.isEmpty)
                    if let t = store.sustained {
                        Text(String(format: "%.1f 帧/秒 · 10 分钟录像约 %.0f 分钟", t.fps, t.tenMinuteClipMinutes))
                        ForEach(t.slices, id: \.second) { x in
                            Text(String(format: "%d 秒：%.1f 帧/秒 · %@", x.second, x.fps, x.thermal)).font(.caption).monospacedDigit()
                        }
                        if let e = t.error { Text(e).foregroundStyle(.red) }
                    }
                }
                Section("解码（选一段球场录像）") {
                    PhotosPicker("3. 从相册选录像", selection: $picked, matching: .videos, preferredItemEncoding: .current)
                        .disabled(store.busy != nil)
                    if let d = store.decode {
                        Text(String(format: "%dx%d %@ · %.0f 帧/秒解码", d.width, d.height, d.codec, d.fps))
                        if d.scaledFrames > 0 { Text(String(format: "缩到 1920 宽：%.0f 帧/秒", d.scaledFps)) }
                        if let e = d.error { Text(e).foregroundStyle(.red) }
                    }
                }
                Section("结果") {
                    Button("复制全部结果") { UIPasteboard.general.string = store.report }
                    ShareLink("分享结果", item: store.report)
                }
            }
            .navigationTitle("测速")
            .onChange(of: picked) { _, item in
                if let item { store.runDecode(item) }
                picked = nil
            }
        }
    }
}
