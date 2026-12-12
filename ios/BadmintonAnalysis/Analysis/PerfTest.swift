import AnalysisKit
import AVFoundation
import CoreML
import Foundation
import UIKit

/// 「完整性能测试」 (developer page): the whole analysis of one recording, as 「分析录像」 does it, with
/// PerfTrace on, then a decoding-only pass over the same video and each model on its own. The report
/// says where the time goes: every step's wall time, each frame-pass step's time per call (median / p90),
/// how busy each line of the frame pass was and how long frames waited for it, how long a model call
/// waited for the Neural Engine, CPU (the app and each thread), memory, heat over time, the GPU time of
/// the shrinking, and a guess at the Neural Engine's load (iOS does not give it; it is worked out from
/// the models' times when they run alone, and said to be a guess).
///
/// It analyses into Documents/perftest/<run>/job (not one of the app's recordings: nothing is uploaded
/// or listed) and writes report.json, report.txt, events.csv, samples.csv and threads.csv next to it.
/// Timing does not change the analysis: its results are the same bytes as without the test.
///
/// Launch argument (for a phone started with devicectl, or the Simulator):
///     -perfTest /path/clip.mov [-perfTestSingles] [-perfTestNoBench]
@MainActor
final class PerfTest: ObservableObject {
    static let shared = PerfTest()

    @Published private(set) var running = false
    @Published private(set) var phase = ""
    @Published private(set) var detail = ""
    @Published private(set) var fraction = 0.0
    @Published private(set) var report: PerfReport?
    @Published private(set) var reportDir: URL?
    @Published private(set) var error: String?
    @Published var past: [URL] = []

    private var analysis: DeviceAnalysis?
    private var stopFlag = false

    static var root: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("perftest", isDirectory: true)
    }

    struct Options { var singles = false; var bench = true }

    func refreshPast() {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: Self.root, includingPropertiesForKeys: nil)) ?? []
        past = dirs.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("report.json").path) }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func open(_ dir: URL) {
        guard let d = try? Data(contentsOf: dir.appendingPathComponent("report.json")),
              let r = try? { let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601; return try dec.decode(PerfReport.self, from: d) }() else { return }
        report = r; reportDir = dir
    }

    /// Back to the start page (the report stays in past runs).
    func clearShown() { report = nil; reportDir = nil }

    func deleteAll() {
        try? FileManager.default.removeItem(at: Self.root)
        refreshPast()
        report = nil; reportDir = nil
    }

    func stop() {
        stopFlag = true
        analysis?.stop()
        phase = "正在停下…"
    }

    /// Runs the whole test on `video`. `ownsVideo`: the file is a copy made for the test (deleted afterwards).
    func start(video: URL, filename: String, options: Options, ownsVideo: Bool) {
        guard !running else { return }
        if DeviceJobs.shared.items.contains(where: \.active) {
            error = "有录像正在分析或排队，等它做完再测（两件事同时跑，数字就不准了）"
            return
        }
        running = true; stopFlag = false; error = nil; report = nil; reportDir = nil
        phase = "准备"; detail = ""; fraction = 0
        UIApplication.shared.isIdleTimerDisabled = true
        Task {
            defer {
                running = false
                UIApplication.shared.isIdleTimerDisabled = false
                if ownsVideo { try? FileManager.default.removeItem(at: video.deletingLastPathComponent()) }
                refreshPast()
            }
            do {
                let (r, dir) = try await run(video: video, filename: filename, options: options)
                report = r; reportDir = dir
                print("PERFTEST DONE \(dir.path)")
            } catch {
                self.error = error is CancellationError ? "已停止" : error.localizedDescription
                print("PERFTEST FAILED \(self.error ?? "")")
            }
        }
    }

    static func startIfAsked() {
        let args = ProcessInfo.processInfo.arguments
        guard let i = args.firstIndex(of: "-perfTest"), i + 1 < args.count else { return }
        let url = URL(fileURLWithPath: args[i + 1])
        var o = Options()
        o.singles = args.contains("-perfTestSingles")
        o.bench = !args.contains("-perfTestNoBench")
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))  // let the app's own start-up work settle
            print("PERFTEST start \(url.path) singles=\(o.singles) bench=\(o.bench)")
            shared.start(video: url, filename: url.lastPathComponent, options: o, ownsVideo: false)
        }
    }

    private func set(_ p: String, _ d: String = "", _ f: Double = 0) {
        if p != phase { print("PERFTEST phase \(p) \(d)") }  // for a run started with -perfTest from a Mac
        phase = p; detail = d; fraction = f
    }

    // MARK: the run

    private func run(video: URL, filename: String, options: Options) async throws -> (PerfReport, URL) {
        set("准备模型")
        try await ModelStore.shared.ensureReady()
        let stem = (filename as NSString).deletingPathExtension
        let stamp: String = { let f = DateFormatter(); f.dateFormat = "yyyyMMdd-HHmmss"; return f.string(from: Date()) }()
        let dir = Self.root.appendingPathComponent("\(stamp)-\(stem)", isDirectory: true)
        let jobDir = dir.appendingPathComponent("job", isDirectory: true)
        try FileManager.default.createDirectory(at: jobDir, withIntermediateDirectories: true)

        var r = PerfReport()
        r.created = Date()
        r.device = deviceName() + " · iOS " + UIDevice.current.systemVersion
        let app = Bundle.main.infoDictionary
        r.app = "\(app?["CFBundleShortVersionString"] as? String ?? "?") (\(app?["CFBundleVersion"] as? String ?? "?"))"
        r.modelsVersion = ModelStore.installedVersion ?? "?"
        r.singles = options.singles
        r.detectorOnGPU = PersonModels.detectorOnGPU
        UIDevice.current.isBatteryMonitoringEnabled = true
        r.battery = UIDevice.current.batteryLevel >= 0 ? Double(UIDevice.current.batteryLevel) : nil
        r.charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
        r.lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        r.thermalStart = thermalName()

        if let probe = try? await FrameReader(url: video) {
            r.video = .init(name: filename, width: probe.width, height: probe.height, fps: probe.fps, durationS: probe.durationS,
                            hdr: probe.isHDR, sizeMB: Double((try? FileManager.default.attributesOfItem(atPath: video.path)[.size] as? Int) ?? 0) / 1e6)
            probe.cancel()
        }

        // 1. the analysis, traced
        let trace = PerfTrace()
        let sampler = PerfSampler()
        sampler.start()
        PerfTrace.current = trace
        let a = DeviceAnalysis(dir: jobDir, video: video, filename: filename, singles: options.singles)
        analysis = a
        let t0 = now()
        var analysisError: Error?
        let report: (DeviceAnalysis.Progress) -> Void = { p in
            Task { @MainActor in
                PerfTest.shared.set("分析：" + p.step.label, p.detail, p.fraction)
            }
        }
        do {
            do {
                _ = try await Task.detached(priority: .userInitiated) { try await a.run(progress: report) }.value
            } catch let need as ManualCourtNeeded {
                // no sure court: take the near miss's guess as if placed by hand (as -selfTestVideo does)
                r.notes.append("球场没自动标定成功（\(need.message)），用了自动标定的猜测当手动标定")
                _ = try ManualCourt.save(dir: jobDir, stem: stem, points: ManualCourt.guess(jobDir))
                let again = DeviceAnalysis(dir: jobDir, video: video, filename: filename, singles: options.singles)
                analysis = again
                _ = try await Task.detached(priority: .userInitiated) { try await again.run(progress: report) }.value
            }
        } catch {
            analysisError = error
        }
        let t1 = now()
        PerfTrace.current = nil
        analysis = nil
        sampler.stop()
        r.thermalAfterAnalysis = thermalName()
        r.peakFootprintMB = PerfSampler.peakFootprintMB()
        if let e = analysisError {
            if e is CancellationError || stopFlag { throw CancellationError() }
            r.notes.append("分析出错：\(e.localizedDescription)")
        }
        let meta = FrameMeta.load(jobDir.appendingPathComponent("frames.json"))
        let timing = (try? FileManager.default.contentsOfDirectory(at: jobDir.appendingPathComponent("results"), includingPropertiesForKeys: nil))?
            .first { $0.lastPathComponent.hasSuffix(".device_timing.txt") }
        r.deviceTiming = timing.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
        let events = trace.all, samples = sampler.all

        // 2. decoding only, 3. each model alone and together (the phone is warm by now: the report says how warm)
        var bench: [BenchResult] = []
        var together: [PerfReport.Together] = []
        if options.bench && !stopFlag {
            set("只解码：读同一段录像")
            r.decode = await Self.decodeBench(video)
            r.decode?.thermal = thermalName()
            if !stopFlag {
                let used = Self.usedModels()
                var k = 0
                let total = max(1, used.reduce(0) { $0 + $1.units.filter { $0.value != .all }.count })
                for m in used {
                    for u in m.units where u.value != .all {
                        if stopFlag { break }
                        k += 1
                        set("单独测模型", "\(m.label) · \(u.name)", Double(k) / Double(total))
                        let res = await Task.detached(priority: .userInitiated) {
                            ModelBench.run(m, u, runs: u.value == .cpuAndNeuralEngine ? 40 : 15, budgetMs: u.value == .cpuAndNeuralEngine ? 6000 : 4000)
                        }.value
                        bench.append(res)
                    }
                }
                r.thermalAfterBench = thermalName()
            }
            if !stopFlag {
                set("模型一起跑", "TrackNet + 检测 + 骨架同时在神经引擎上")
                together = await Task.detached(priority: .userInitiated) { Self.togetherBench(seconds: 8) }.value
            }
        }
        if stopFlag { throw CancellationError() }

        set("整理报告")
        PerfReport.Builder(events: events, samples: samples, threads: sampler.threadUse, t0: t0, t1: t1,
                           frames: meta?.frames, bench: bench, together: together).fill(&r)
        r.thermalEnd = thermalName()
        try write(r, events: events, samples: samples, threads: sampler.threadUse, to: dir)
        // the job folder: the result files stay (to compare runs); the videos it made go (they take room)
        let fm = FileManager.default
        try? fm.removeItem(at: jobDir.appendingPathComponent(DeviceJobs.fullName))
        for u in (try? fm.contentsOfDirectory(at: jobDir.appendingPathComponent("results"), includingPropertiesForKeys: nil)) ?? []
        where u.pathExtension == "mp4" { try? fm.removeItem(at: u) }
        set("完成", "", 1)
        return (r, dir)
    }

    private func write(_ r: PerfReport, events: [PerfTrace.Event], samples: [PerfSampler.Sample],
                       threads: [PerfSampler.ThreadUse], to dir: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        try enc.encode(r).write(to: dir.appendingPathComponent("report.json"))
        try r.text.write(to: dir.appendingPathComponent("report.txt"), atomically: true, encoding: .utf8)
        let base = events.map(\.t0).min() ?? 0
        var csv = "name,t0_ms,t1_ms,cpu_ms,thread,extra_ms\n"
        csv.reserveCapacity(events.count * 48)
        for e in events {
            csv += "\(e.name),\(String(format: "%.3f", e.t0 - base)),\(String(format: "%.3f", e.t1 - base)),\(String(format: "%.3f", e.cpu)),\(e.thread),"
            csv += (e.extra < 0 ? "" : String(format: "%.3f", e.name.hasPrefix("line.") ? e.extra - base : e.extra)) + "\n"
        }
        try csv.write(to: dir.appendingPathComponent("events.csv"), atomically: true, encoding: .utf8)
        var sc = "t_ms,thermal,cpu_cores,footprint_mb,available_mb,cpu_watts\n"
        for s in samples {
            sc += String(format: "%.0f,%d,%.2f,%.0f,%.0f,", s.t - base, s.thermal, s.cpuCores, s.footprintMB, s.availableMB)
            sc += (s.cpuWatts.map { String(format: "%.2f", $0) } ?? "") + "\n"
        }
        try sc.write(to: dir.appendingPathComponent("samples.csv"), atomically: true, encoding: .utf8)
        var tc = "thread,cpu_ms\n"
        for t in threads { tc += "\"\(t.name.replacingOccurrences(of: "\"", with: "'"))\",\(String(format: "%.0f", t.cpuMs))\n" }
        try tc.write(to: dir.appendingPathComponent("threads.csv"), atomically: true, encoding: .utf8)
    }

    // MARK: benchmarks

    /// The models the analysis uses: TrackNet, YOLOX-m, RTMPose-m (1, 2, 4 a batch), the stroke-type model.
    nonisolated static func usedModels() -> [BenchModel] {
        ModelCatalog.all().filter { m in
            switch m.kind {
            case .trackNet: return true
            case .detector, .pose: return m.size == "m"
            case .other: return m.id.lowercased().hasPrefix("bst")
            case .inpaint: return false
            }
        }
    }

    /// TrackNet, the detector and the 4-person pose model each in a loop on a thread of its own, all on the
    /// Neural Engine, for `seconds`; then each alone for as long. Shows whether the Neural Engine runs them
    /// side by side or one after another.
    nonisolated static func togetherBench(seconds: Double) -> [PerfReport.Together] {
        let all = usedModels()
        let picks = [all.first { $0.kind == .trackNet }, all.first { $0.kind == .detector }, all.first { $0.kind == .pose && $0.batch == 4 }].compactMap { $0 }
        guard !picks.isEmpty else { return [] }
        var loaded: [(BenchModel, MLModel, MLFeatureProvider)] = []
        for m in picks {
            guard let model = try? ModelBench.load(m, .cpuAndNeuralEngine), let input = try? ModelBench.randomInput(model.modelDescription) else { continue }
            for _ in 0..<3 { _ = try? model.prediction(from: input) }
            loaded.append((m, model, input))
        }
        func loop(_ model: MLModel, _ input: MLFeatureProvider, until end: Double) -> [Double] {
            var t: [Double] = []
            while now() < end {
                let a = now()
                _ = try? model.prediction(from: input)
                t.append(now() - a)
            }
            return t
        }
        var solo: [Double] = []
        for (_, model, input) in loaded {
            let t = loop(model, input, until: now() + seconds * 1000 / Double(loaded.count))
            solo.append(Stats.median(t))
        }
        var together = [[Double]](repeating: [], count: loaded.count)
        let group = DispatchGroup(), lock = NSLock()
        let end = now() + seconds * 1000
        for (k, (_, model, input)) in loaded.enumerated() {
            group.enter()
            DispatchQueue.global(qos: .userInitiated).async {
                let t = loop(model, input, until: end)
                lock.lock(); together[k] = t; lock.unlock()
                group.leave()
            }
        }
        group.wait()
        return loaded.enumerated().map { k, x in
            let t = together[k]
            return PerfReport.Together(model: x.0.label, soloMs: solo[k], togetherMs: Stats.median(t),
                                       callsPerSecond: Double(t.count) / seconds)
        }
    }

    /// Decoding only: the frames as the analysis reads them (BGRA, BT.709, turned upright), and once more in
    /// the camera's own YUV (no colour conversion), at most 25 s each.
    nonisolated static func decodeBench(_ url: URL, maxS: Double = 25) async -> PerfReport.Decode {
        var d = PerfReport.Decode()
        do {
            let r = try await FrameReader(url: url)
            let t0 = now()
            while let (_, sb) = try r.nextSample() {
                _ = try r.upright(sb)
                d.bgraFrames += 1
                if now() - t0 > maxS * 1000 { break }
            }
            d.bgraSeconds = (now() - t0) / 1000
            r.cancel()
            let asset = AVURLAsset(url: url)
            if let track = try await asset.loadTracks(withMediaType: .video).first {
                let reader = try AVAssetReader(asset: asset)
                let out = AVAssetReaderTrackOutput(track: track, outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarFullRange])
                out.alwaysCopiesSampleData = false
                reader.add(out)
                reader.startReading()
                let t1 = now()
                while let sb = out.copyNextSampleBuffer() {
                    if CMSampleBufferGetImageBuffer(sb) != nil { d.yuvFrames += 1 }
                    if now() - t1 > maxS * 1000 { reader.cancelReading(); break }
                }
                d.yuvSeconds = (now() - t1) / 1000
            }
        } catch {
            d.error = error.localizedDescription
        }
        return d
    }
}

enum Stats {
    static func median(_ v: [Double]) -> Double { pct(v, 0.5) }
    static func pct(_ v: [Double], _ p: Double) -> Double {
        guard !v.isEmpty else { return 0 }
        let s = v.sorted()
        return s[min(s.count - 1, Int(Double(s.count - 1) * p + 0.5))]
    }
}
