import Foundation

/// What 「完整性能测试」 found (PerfTest), kept as report.json and shown by PerfTestPage.
struct PerfReport: Codable {
    struct Video: Codable { var name = "", width = 0, height = 0, fps = 0.0, durationS = 0.0, hdr = false, sizeMB = 0.0
        var frames: Int? }
    /// One bar: a named time (seconds or ms, as the list says) and how much of a whole it is.
    struct Bar: Codable, Identifiable { var id: String { key }
        var key: String, label: String, value: Double, share: Double = 0, note: String = "" }
    /// One step of the frame pass.
    struct Step: Codable, Identifiable { var id: String { key }
        var key: String, label: String, line: String
        var calls = 0, perFrameMs = 0.0, medianMs = 0.0, p90Ms = 0.0, cpuShare: Double? }
    /// One line of the frame pass (a queue that does its frames one after another).
    struct Line: Codable, Identifiable { var id: String { key }
        var key: String, label: String
        var busy = 0.0               // share of the frame pass's wall time the line was working
        var itemMedianMs = 0.0, itemP90Ms = 0.0
        var queueMedianMs = 0.0      // from handed over to started
        var fullSeconds = 0.0        // time the line before it waited because this line was full
        var cpuShare: Double?        // of its busy time, the share the thread was on a CPU
    }
    struct Model: Codable, Identifiable { var id: String { key }
        var key: String, label: String, chip: String
        var calls = 0, medianMs = 0.0, p90Ms = 0.0, perFrameMs = 0.0
        var soloMs: Double?          // the same model alone (micro-benchmark, same compute units)
        var waitMs: Double?          // median call - alone: waiting for the chip (a guess)
        var cpuShare: Double?
    }
    struct Point: Codable { var t = 0.0, fps = 0.0, thermal = 0, cpuCores = 0.0, memoryMB = 0.0 }
    struct ThreadUse: Codable { var name = "", seconds = 0.0 }
    struct Decode: Codable { var bgraFrames = 0, bgraSeconds = 0.0, yuvFrames = 0, yuvSeconds = 0.0, thermal = "", error: String?
        var bgraFps: Double { bgraSeconds > 0 ? Double(bgraFrames) / bgraSeconds : 0 }
        var yuvFps: Double { yuvSeconds > 0 ? Double(yuvFrames) / yuvSeconds : 0 } }
    struct Bench: Codable { var model = "", units = "", medianMs = 0.0, p90Ms = 0.0, loadMs = 0.0, firstMs = 0.0, runs = 0, error: String? }
    struct Together: Codable { var model = "", soloMs = 0.0, togetherMs = 0.0, callsPerSecond = 0.0 }

    var created = Date()
    var device = "", app = "", modelsVersion = ""
    var singles = false, detectorOnGPU = false
    var battery: Double?, charging = false, lowPower = false
    var thermalStart = "", thermalAfterAnalysis = "", thermalAfterBench = "", thermalEnd = ""
    var video = Video()
    var totalSeconds = 0.0
    var stages: [Bar] = []          // seconds
    var finishSteps: [Bar] = []     // seconds
    var videoSteps: [Bar] = []      // seconds
    var framesSeconds = 0.0, framesFps = 0.0
    var lines: [Line] = []
    var steps: [Step] = []
    var models: [Model] = []
    var aneBusy: Double?            // share of the frame pass with at least one Neural Engine call open (an upper bound)
    var aneEstimate: Double?        // Σ calls × time alone / wall time (a guess at the Neural Engine's load)
    var aneConcurrency: Double?     // calls open at once, on average, while any is
    var gpuShrinkMsPerFrame: Double?, gpuShare: Double?
    var timeline: [Point] = []      // the frame pass, 5 s a point
    var thermalTime: [Bar] = []     // seconds in each state (the whole analysis)
    var cpuAvgCores = 0.0, cpuMaxCores = 0.0, cpuWatts: Double?
    var threads: [ThreadUse] = []
    var peakFootprintMB = 0.0, maxFootprintMB = 0.0, minAvailableMB = 0.0
    var decode: Decode?
    var bench: [Bench] = []
    var together: [Together] = []
    var conclusions: [String] = []
    var notes: [String] = []
    var deviceTiming = ""

    // MARK: building it from the trace

    struct Builder {
        let events: [PerfTrace.Event]
        let samples: [PerfSampler.Sample]
        let threads: [PerfSampler.ThreadUse]
        let t0: Double, t1: Double
        let frames: Int?
        let bench: [BenchResult]
        let together: [Together]

        static let stageNames: [(String, String)] = [
            ("stage.calibrate", "标定球场"), ("stage.background", "准备找球（背景中值）"), ("stage.frames", "逐帧找人和球"),
            ("stage.finish", "后处理（统计、击球、动作、截图）"), ("stage.shots", "截击球短片（和剪视频同时）"), ("stage.video", "剪视频"),
            ("models.load", "载入逐帧的模型（和标定同时）"),
        ]
        static let finishNames: [(String, String)] = [
            ("finish.readback", "读回逐帧结果"), ("finish.people", "跟踪球员"), ("finish.shuttle", "球路"), ("finish.hits", "找击球"),
            ("finish.bst.load", "载入击球类型模型"), ("finish.strokes", "击球类型（BST）"), ("finish.points", "回合得失分"),
            ("finish.technique", "击球动作"), ("finish.movement", "跑动和站位"), ("finish.cards", "画卡片"),
            ("finish.report", "AI 报告和教练报告的输入"), ("finish.pictures", "封面和球员编号图"),
        ]
        static let videoNames: [(String, String)] = [
            ("video.full", "全程视频 full.mp4（和逐帧同时）"), ("video.rallies", "回合精简版"), ("video.longest", "最长回合"),
        ]
        static let lineNames: [(String, String)] = [
            ("decode", "解码线（读帧、转正、分发）"), ("shuttle", "找球线（缩图、TrackNet、合并）"),
            ("people.prep", "找人 ① 检测的输入"), ("people.models", "找人 ② 检测 + 骨架 + 选球员"), ("people.post", "找人 ③ 颜色、缩略图、记录"),
        ]
        static let stepNames: [(String, String, String)] = [
            ("frame.read", "解码一帧", "decode"), ("frame.upright", "转正", "decode"), ("frame.commit", "存进度（先等各线做完）", "decode"),
            ("shuttle.shrink", "缩成 512×288", "shuttle"), ("tracknet.input", "拼 TrackNet 输入", "shuttle"),
            ("tracknet.predict", "TrackNet 推理", "shuttle"), ("tracknet.output", "取热图", "shuttle"), ("shuttle.merge", "合并、找峰、记录", "shuttle"),
            ("det.prep", "缩放 + letterbox", "people.prep"),
            ("det.predict", "检测推理", "people.models"), ("det.decode", "检测框解码", "people.models"),
            ("pose.prep", "裁人 + 归一化", "people.models"), ("pose.predict.b1", "骨架推理（1 人）", "people.models"),
            ("pose.predict.b2", "骨架推理（2 人）", "people.models"), ("pose.predict.b4", "骨架推理（4 人）", "people.models"),
            ("pose.decode", "骨架解码", "people.models"), ("people.select", "选球员", "people.models"),
            ("people.appearance", "衣服颜色、缩略图", "people.post"), ("people.log", "写记录", "people.post"),
        ]

        func fill(_ r: inout PerfReport) {
            var by: [String: [PerfTrace.Event]] = [:]
            for e in events { by[e.name, default: []].append(e) }
            func dur(_ e: PerfTrace.Event) -> Double { e.t1 - e.t0 }
            func total(_ name: String) -> Double { (by[name] ?? []).reduce(0) { $0 + dur($1) } }

            r.totalSeconds = (t1 - t0) / 1000
            let whole = max(t1 - t0, 1)
            r.stages = Self.stageNames.compactMap { k, l in
                by[k] == nil ? nil : Bar(key: k, label: l, value: total(k) / 1000, share: total(k) / whole)
            }
            let finish = max(total("stage.finish"), 1)
            r.finishSteps = Self.finishNames.compactMap { k, l in
                by[k] == nil ? nil : Bar(key: k, label: l, value: total(k) / 1000, share: total(k) / finish,
                                         note: k == "finish.strokes" ? "\(by["bst.clip"]?.count ?? 0) 拍" : "")
            }
            let video = max(total("stage.video"), 1)
            r.videoSteps = Self.videoNames.compactMap { k, l in
                by[k] == nil ? nil : Bar(key: k, label: l, value: total(k) / 1000, share: total(k) / video)
            }
            if by["stage.background"] != nil, by["stage.calibrate"] != nil {
                r.notes.append("标定球场和准备找球同时做，逐帧的模型也在这时载入；全程视频和逐帧同时写，截击球短片和剪视频同时做：各步加起来会超过整段时间。")
            }
            if let bg = by["stage.background"]?.first {
                let read = total("bg.read"), pick = total("bg.pick"), med = total("bg.median")
                r.notes.append(String(format: "准备找球 %.1f 秒：整段解码 %.1f 秒（%d 帧），取 %d 帧转成 512×288 %.1f 秒，逐像素中值 %.2f 秒",
                                      dur(bg) / 1000, read / 1000, by["bg.read"]?.count ?? 0, by["bg.pick"]?.count ?? 0, pick / 1000, med / 1000))
            }

            // the frame pass
            guard let fp = by["stage.frames"]?.first else { return }
            let fwall = max(dur(fp), 1)
            let nFrames = frames ?? by["frame.read"]?.count ?? 0
            let n = Double(max(nFrames, 1))
            r.framesSeconds = fwall / 1000
            r.framesFps = Double(nFrames) / (fwall / 1000)
            r.video.frames = nFrames
            func inPass(_ e: PerfTrace.Event) -> Bool { e.t0 >= fp.t0 - 1 && e.t1 <= fp.t1 + 1 }

            // lines; the decoding loop is the frame pass itself (its thread reads, turns and hands frames over)
            for (k, l) in Self.lineNames {
                var line = Line(key: k, label: l)
                if k == "decode" {
                    // 存进度 (every 15 s) mostly waits for the lines to finish what they have: counted as waiting
                    let work = total("frame.read") + total("frame.upright")
                    let blocked = total("wait.shuttle") + total("wait.people.prep") + total("frame.commit")
                    line.busy = work / fwall
                    line.itemMedianMs = Stats.median((by["frame.read"] ?? []).map(dur))
                    line.itemP90Ms = Stats.pct((by["frame.read"] ?? []).map(dur), 0.9)
                    line.fullSeconds = blocked / 1000
                } else {
                    let items = (by["line." + k] ?? []).filter(inPass)
                    guard !items.isEmpty else { continue }
                    // an item of the people line hands the frame to its next stage, waiting there when that one
                    // is full: that wait is the next stage's, not work of this one
                    let next = ["people.prep": "people.models", "people.models": "people.post"][k]
                    let handOff = next.map { total("wait." + $0) } ?? 0
                    let busy = max(0, items.reduce(0) { $0 + dur($1) } - handOff)
                    line.busy = busy / fwall
                    // per item without the hand-off wait (it happens at the end of the item, on the same thread)
                    let waits = (next.flatMap { by["wait." + $0] } ?? []).sorted { $0.t0 < $1.t0 }
                    var wi = 0
                    let own: [Double] = items.sorted { $0.t0 < $1.t0 }.map { it in
                        var w = 0.0
                        while wi < waits.count && waits[wi].t0 < it.t1 { if waits[wi].t0 >= it.t0 { w += dur(waits[wi]) }; wi += 1 }
                        return dur(it) - w
                    }
                    line.itemMedianMs = Stats.median(own)
                    line.itemP90Ms = Stats.pct(own, 0.9)
                    line.queueMedianMs = Stats.median(items.filter { $0.extra > 0 }.map { $0.t0 - $0.extra })
                    line.fullSeconds = total("wait." + k) / 1000
                    let cpu = items.filter { $0.cpu >= 0 }.reduce(0) { $0 + $1.cpu }
                    line.cpuShare = busy > 20 ? cpu / busy : nil
                }
                r.lines.append(line)
            }

            for (k, l, line) in Self.stepNames {
                guard let ev = by[k], !ev.isEmpty else { continue }
                let d = ev.map(dur)
                let withCPU = ev.filter { $0.cpu >= 0 }
                let cpu = withCPU.reduce(0) { $0 + $1.cpu }, busy = withCPU.reduce(0) { $0 + dur($1) }
                r.steps.append(Step(key: k, label: l, line: line, calls: ev.count, perFrameMs: d.reduce(0, +) / n,
                                    medianMs: Stats.median(d), p90Ms: Stats.pct(d, 0.9), cpuShare: busy > 20 ? cpu / busy : nil))
            }

            // models: the call in the analysis against the same model alone
            func solo(_ kind: BenchModel.Kind, batch: Int?, units: String) -> Double? {
                bench.first { $0.error == nil && $0.model.kind == kind && ($0.model.kind == .trackNet || $0.model.size == "m")
                    && (batch == nil || $0.model.batch == batch) && $0.units.name == units }?.medianMs
            }
            let ane = "神经引擎"
            let detChip = r.detectorOnGPU ? "GPU" : ane
            let modelKeys: [(String, String, String, BenchModel.Kind, Int?)] = [
                ("tracknet.predict", "TrackNet 找球", ane, .trackNet, nil), ("det.predict", "人体检测 YOLOX-m", detChip, .detector, nil),
                ("pose.predict.b1", "骨架 RTMPose-m · 1 人", ane, .pose, 1), ("pose.predict.b2", "骨架 RTMPose-m · 2 人", ane, .pose, 2),
                ("pose.predict.b4", "骨架 RTMPose-m · 4 人", ane, .pose, 4),
            ]
            var aneIntervals: [(Double, Double)] = []
            var aneEst = 0.0, aneEstKnown = true
            for (k, l, chip, kind, batch) in modelKeys {
                guard let ev = by[k], !ev.isEmpty else { continue }
                let d = ev.map(dur)
                let s = solo(kind, batch: batch, units: chip)
                var m = Model(key: k, label: l, chip: chip, calls: ev.count, medianMs: Stats.median(d), p90Ms: Stats.pct(d, 0.9),
                              perFrameMs: d.reduce(0, +) / n, soloMs: s)
                if let s { m.waitMs = max(0, m.medianMs - s) }
                let withCPU = ev.filter { $0.cpu >= 0 }
                let busy = withCPU.reduce(0) { $0 + dur($1) }
                m.cpuShare = busy > 20 ? withCPU.reduce(0) { $0 + $1.cpu } / busy : nil
                r.models.append(m)
                if chip == ane {
                    aneIntervals += ev.filter(inPass).map { ($0.t0, $0.t1) }
                    if let s { aneEst += s * Double(ev.filter(inPass).count) } else { aneEstKnown = false }
                }
            }
            if !aneIntervals.isEmpty {
                let union = Self.union(aneIntervals)
                r.aneBusy = union / fwall
                r.aneConcurrency = aneIntervals.reduce(0) { $0 + $1.1 - $1.0 } / max(union, 1)
                if aneEstKnown { r.aneEstimate = aneEst / fwall }
            }
            if let g = by["gpu.shrink"], !g.isEmpty {
                let gpu = g.reduce(0) { $0 + max(0, $1.extra) }
                r.gpuShrinkMsPerFrame = gpu / Double(g.count)
                r.gpuShare = gpu / fwall
            }

            // over time: frames read in each 5 s of the frame pass, with heat, CPU and memory then
            let reads = (by["frame.read"] ?? []).map(\.t1).sorted()
            var t = fp.t0, ri = 0
            while t + 2500 < fp.t1 {  // a last piece shorter than 2.5 s is left out (the end of the video drains the lines)
                let e = min(t + 5000, fp.t1)
                var k = 0
                while ri < reads.count && reads[ri] < e { if reads[ri] >= t { k += 1 }; ri += 1 }
                let ss = samples.filter { $0.t >= t && $0.t < e }
                r.timeline.append(Point(t: (t - fp.t0) / 1000, fps: Double(k) / ((e - t) / 1000),
                                        thermal: ss.map(\.thermal).max() ?? 0,
                                        cpuCores: ss.isEmpty ? 0 : ss.map(\.cpuCores).reduce(0, +) / Double(ss.count),
                                        memoryMB: ss.map(\.footprintMB).max() ?? 0))
                t = e
            }

            // the system, over the whole analysis
            let inRun = samples.filter { $0.t >= t0 && $0.t <= t1 }
            let names = ["正常", "微热", "热", "过热"]
            var stateMs = [Double](repeating: 0, count: 4)
            for (a, b) in zip(inRun, inRun.dropFirst()) { stateMs[min(3, max(0, a.thermal))] += b.t - a.t }
            r.thermalTime = (0..<4).filter { stateMs[$0] > 0 }.map { Bar(key: "\($0)", label: names[$0], value: stateMs[$0] / 1000, share: stateMs[$0] / whole) }
            let passSamples = samples.filter { $0.t >= fp.t0 && $0.t <= fp.t1 && $0.cpuCores > 0 }
            r.cpuAvgCores = passSamples.isEmpty ? 0 : passSamples.map(\.cpuCores).reduce(0, +) / Double(passSamples.count)
            r.cpuMaxCores = passSamples.map(\.cpuCores).max() ?? 0
            let watts = passSamples.compactMap(\.cpuWatts)
            r.cpuWatts = watts.isEmpty ? nil : watts.reduce(0, +) / Double(watts.count)
            r.maxFootprintMB = inRun.map(\.footprintMB).max() ?? 0
            r.minAvailableMB = inRun.map(\.availableMB).filter { $0 > 0 }.min() ?? 0
            r.threads = threads.prefix(15).map { ThreadUse(name: $0.name.isEmpty ? "（没有名字）" : $0.name, seconds: $0.cpuMs / 1000) }

            r.bench = bench.map { Bench(model: $0.model.label, units: $0.units.name, medianMs: $0.medianMs, p90Ms: $0.p90Ms,
                                        loadMs: $0.loadMs, firstMs: $0.firstMs, runs: $0.runs, error: $0.error) }
            r.together = together
            r.conclusions = Self.conclude(r)
        }

        static func union(_ iv: [(Double, Double)]) -> Double {
            let s = iv.sorted { $0.0 < $1.0 }
            var sum = 0.0, cur: (Double, Double)?
            for x in s {
                if let c = cur, x.0 <= c.1 { cur = (c.0, max(c.1, x.1)) }
                else { if let c = cur { sum += c.1 - c.0 }; cur = x }
            }
            if let c = cur { sum += c.1 - c.0 }
            return sum
        }

        /// The plain-words reading of the numbers (shown first in the report).
        static func conclude(_ r: PerfReport) -> [String] {
            var out: [String] = []
            let dur = max(r.video.durationS, 0.001)
            out.append(String(format: "整段 %.0f 秒，录像 %.0f 秒（%.2f 倍录像时长）；逐帧 %.1f 帧/秒。", r.totalSeconds, dur, r.totalSeconds / dur, r.framesFps))
            if let top = r.stages.max(by: { $0.value < $1.value }) {
                out.append(String(format: "最费时的一步是「%@」，占 %.0f%%。", top.label, top.share * 100))
            }
            let busiest = r.lines.max { $0.busy < $1.busy }
            if let b = busiest {
                out.append(String(format: "逐帧时最忙的是%@：%.0f%% 的时间在干活。", b.label, b.busy * 100))
            }
            if let busy = r.aneBusy {
                var s = String(format: "神经引擎上有模型调用的时间占逐帧的 %.0f%%（上限）", busy * 100)
                if let e = r.aneEstimate { s += String(format: "；按各模型单独跑的耗时估算，神经引擎约 %.0f%% 的时间在算（估算）", e * 100) }
                if let c = r.aneConcurrency { s += String(format: "；平均同时有 %.1f 个调用在排队或计算", c) }
                out.append(s + "。")
                let load = r.aneEstimate ?? busy
                if load > 0.8 {
                    out.append("神经引擎基本没有空闲：只换 CPU/GPU 上的步骤不会让逐帧变快，要减少模型的计算量（或把一个模型换到别的芯片上）。")
                } else if busy > 0.85 {
                    out.append("调用一直在排队，但按单独跑的耗时算神经引擎还有空当：瓶颈是一条线里串着的等待（小模型排在 TrackNet 后面），改流水线的排法还能快。")
                }
            }
            let waits = r.models.compactMap { m in m.waitMs.map { (m, $0) } }.filter { $0.1 > 1 }
            if !waits.isEmpty {
                out.append("模型调用比单独跑慢的部分（多半是在等神经引擎）：" + waits.map { String(format: "%@ %.1f ms（单独 %.1f）", $0.0.label, $0.0.medianMs, $0.0.soloMs ?? 0) }.joined(separator: "，") + "。")
            }
            if let d = r.decode, d.bgraFps > 0 {
                out.append(String(format: "只解码能到 %.0f 帧/秒（BGRA，和分析一样）/ %.0f 帧/秒（YUV 原样），是逐帧速度的 %.1f 倍：解码%@瓶颈。",
                                  d.bgraFps, d.yuvFps, d.bgraFps / max(r.framesFps, 0.1), d.bgraFps > r.framesFps * 1.5 ? "不是" : "接近"))
            }
            if r.timeline.count >= 8 {
                let k = min(6, r.timeline.count / 3)
                let first = Stats.median(r.timeline.dropLast().prefix(k).map(\.fps)), last = Stats.median(r.timeline.dropLast().suffix(k).map(\.fps))
                if first > 0 {
                    out.append(String(format: "前 %d 秒 %.1f 帧/秒，最后 %d 秒 %.1f 帧/秒（%+.0f%%）。", k * 5, first, k * 5, last, (last / first - 1) * 100))
                }
            }
            if !r.together.isEmpty {
                let used = r.together.reduce(0) { $0 + $1.callsPerSecond * $1.soloMs / 1000 }
                out.append(String(format: "三个模型同时在神经引擎上跑时，各自单独的耗时 × 每秒次数加起来是 %.2f 秒/秒：%@", used,
                                  used > 0.85 && used < 1.15 ? "神经引擎一次只算一个模型，轮流来（同时跑不会更快）。" :
                                  used >= 1.15 ? "比 1 大，说明有一部分能同时算。" : "比 1 小，同时跑时有额外的切换开销。"))
            }
            let hot = r.thermalTime.filter { $0.key == "2" || $0.key == "3" }.map(\.value).reduce(0, +)
            if hot > 0 {
                out.append(String(format: "有 %.0f 秒处在「热」或「过热」，iOS 会整机降频。", hot))
            }
            return out
        }
    }

    // MARK: as text (report.txt, 复制)

    var text: String {
        var s = "完整性能测试 \(ISO8601DateFormatter().string(from: created))\n"
        s += "设备：\(device)；App \(app)；模型 \(modelsVersion)\n"
        s += String(format: "录像：%@ %dx%d %.2f 帧/秒 %.1f 秒%@，%@，%.0f MB\n", video.name, video.width, video.height, video.fps, video.durationS,
                    video.hdr ? " HDR" : "", singles ? "单打" : "双打", video.sizeMB)
        s += "温度：开始 \(thermalStart) → 分析完 \(thermalAfterAnalysis) → 测完模型 \(thermalAfterBench)；"
        s += (battery.map { String(format: "电量 %.0f%%", $0 * 100) } ?? "") + (charging ? " 充电中" : "") + (lowPower ? " 低电量模式" : "") + "\n"
        if detectorOnGPU { s += "人体检测用 GPU（试验开关开着）\n" }
        s += "\n结论\n" + conclusions.map { "- " + $0 }.joined(separator: "\n") + "\n"
        s += String(format: "\n各步骤（共 %.1f 秒）\n", totalSeconds)
        for b in stages { s += String(format: "  %@ %.1f 秒 %.1f%%\n", b.label, b.value, b.share * 100) }
        s += "\n" + notes.joined(separator: "\n") + "\n"
        s += String(format: "\n逐帧：%d 帧 %.1f 秒 = %.1f 帧/秒\n", video.frames ?? 0, framesSeconds, framesFps)
        s += "线（忙的时间占比；每件中位/P90 ms；排队中位 ms；它满了让上一段等了多少秒；忙时 CPU 占比）\n"
        for l in lines {
            s += String(format: "  %@：忙 %.0f%%，%.1f / %.1f ms，排队 %.1f ms，满 %.1f 秒", l.label, l.busy * 100, l.itemMedianMs, l.itemP90Ms, l.queueMedianMs, l.fullSeconds)
            s += (l.cpuShare.map { String(format: "，CPU %.0f%%", $0 * 100) } ?? "") + "\n"
        }
        s += "步骤（每帧平均 ms；每次中位 / P90 ms；次数；CPU 占比）\n"
        for x in steps {
            s += String(format: "  [%@] %@：%.2f ms/帧；%.2f / %.2f ms；%d 次", x.line, x.label, x.perFrameMs, x.medianMs, x.p90Ms, x.calls)
            s += (x.cpuShare.map { String(format: "；CPU %.0f%%", $0 * 100) } ?? "") + "\n"
        }
        s += "模型（分析里每次中位 / P90；单独跑中位；差 = 等芯片，估算）\n"
        for m in models {
            s += String(format: "  %@ [%@]：%.1f / %.1f ms，%d 次，%.1f ms/帧", m.label, m.chip, m.medianMs, m.p90Ms, m.calls, m.perFrameMs)
            if let so = m.soloMs { s += String(format: "；单独 %.1f ms，多 %.1f ms", so, m.waitMs ?? 0) }
            s += (m.cpuShare.map { String(format: "；调用里 CPU %.0f%%", $0 * 100) } ?? "") + "\n"
        }
        if let a = aneBusy { s += String(format: "神经引擎有调用的时间 %.0f%%（上限）", a * 100) }
        if let e = aneEstimate { s += String(format: "；估算占用 %.0f%%", e * 100) }
        if let c = aneConcurrency { s += String(format: "；平均同时 %.2f 个调用", c) }
        s += "\n"
        if let g = gpuShrinkMsPerFrame { s += String(format: "GPU 缩图：每帧 GPU 时间 %.2f ms，占逐帧 %.1f%%\n", g, (gpuShare ?? 0) * 100) }
        s += String(format: "CPU：逐帧平均 %.1f 核，最高 %.1f 核", cpuAvgCores, cpuMaxCores) + (cpuWatts.map { String(format: "，约 %.1f 瓦", $0) } ?? "") + "\n"
        s += "线程（CPU 秒）：" + threads.map { String(format: "%@ %.1f", $0.name, $0.seconds) }.joined(separator: "；") + "\n"
        s += String(format: "内存：最高 %.0f MB（采样）/ %.0f MB（系统记录的峰值）；", maxFootprintMB, peakFootprintMB)
            + (minAvailableMB > 0 ? String(format: "最少可用 %.0f MB\n", minAvailableMB) : "可用内存没有读数\n")
        s += "发热：" + thermalTime.map { String(format: "%@ %.0f 秒", $0.label, $0.value) }.joined(separator: "，") + "\n"
        s += "随时间（秒：帧/秒，发热档，CPU 核，内存 MB）\n"
        for p in timeline { s += String(format: "  %4.0f：%.1f，%d，%.1f，%.0f\n", p.t, p.fps, p.thermal, p.cpuCores, p.memoryMB) }
        if !finishSteps.isEmpty {
            s += "后处理\n"
            for b in finishSteps { s += String(format: "  %@ %.2f 秒 %@\n", b.label, b.value, b.note) }
        }
        if !videoSteps.isEmpty {
            s += "剪视频\n"
            for b in videoSteps { s += String(format: "  %@ %.1f 秒\n", b.label, b.value) }
        }
        if let d = decode {
            s += String(format: "只解码（%@）：BGRA 转正 %d 帧 %.1f 秒 = %.0f 帧/秒；YUV 原样 %d 帧 %.1f 秒 = %.0f 帧/秒\n",
                        d.thermal, d.bgraFrames, d.bgraSeconds, d.bgraFps, d.yuvFrames, d.yuvSeconds, d.yuvFps)
        }
        if !bench.isEmpty {
            s += "单独测模型（中位 / P90 ms，加载 ms，首次 ms，次数）\n"
            for b in bench {
                s += "  \(b.model) [\(b.units)]：" + (b.error.map { "失败 \($0)" } ??
                    String(format: "%.1f / %.1f，加载 %.0f，首次 %.0f，%d 次", b.medianMs, b.p90Ms, b.loadMs, b.firstMs, b.runs)) + "\n"
            }
        }
        if !together.isEmpty {
            s += "神经引擎上三个模型同时跑（每次中位 ms：单独 → 一起；一起时每秒次数）\n"
            for t in together { s += String(format: "  %@：%.1f → %.1f ms，%.1f 次/秒\n", t.model, t.soloMs, t.togetherMs, t.callsPerSecond) }
        }
        s += "\ndevice_timing.txt\n" + deviceTiming + "\n"
        return s
    }
}
