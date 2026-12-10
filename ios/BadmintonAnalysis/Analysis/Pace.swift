import Foundation

/// 这台手机分析得多快：用来在「新分析」里估一段录像要多久。
///
/// 两个来源：
/// * 分析完的录像：一共分析了多少帧、真正在跑的时间（不算暂停）。累计满 `minFrames` 帧才用。
///   删掉录像也留着（存在 UserDefaults）。4K 和 1080p 及以下分开记，同一档满了就用同一档的。
/// * 「测速」的持续测试：模型每秒能跑多少帧（不含解码和后面几步），只在没有足够的分析记录时用。
/// 两样都没有就不估。
enum Pace {
    static let minFrames = 2000.0
    /// 逐帧那一步大约占整个分析的这么多（DeviceJobs.Job.overall 的权重）。
    static let framesShare = 0.70

    enum Source { case history, benchmark }
    struct Estimate { var seconds: Double; var source: Source }

    private static var d: UserDefaults { .standard }
    private static func key(_ big: Bool) -> String { big ? "pace4k" : "paceHD" }
    static func isBig(height: Double?) -> Bool { min(height ?? 0, 99999) >= 2000 }

    /// [帧数, 秒]
    private static func totals(_ big: Bool) -> (frames: Double, seconds: Double) {
        // 启动参数（截图用）给的是字符串
        let a = (d.array(forKey: key(big)) ?? []).compactMap { ($0 as? NSNumber)?.doubleValue ?? ($0 as? String).flatMap(Double.init) }
        return a.count == 2 ? (a[0], a[1]) : (0, 0)
    }

    static func record(frames: Double, seconds: Double, height: Double?) {
        guard frames > 0, seconds > 0 else { return }
        let big = isBig(height: height)
        let t = totals(big)
        d.set([t.frames + frames, t.seconds + seconds], forKey: key(big))
    }

    /// 持续测试的结果：帧/秒（模型部分）。
    static var benchFps: Double? {
        get { let v = d.double(forKey: "paceBenchFps"); return v > 0 ? v : nil }
        set { d.set(newValue ?? 0, forKey: "paceBenchFps") }
    }

    static var analysedFrames: Double { totals(true).frames + totals(false).frames }

    /// 一段 `frames` 帧、`height` 高的录像大约要多少秒；没有依据时 nil。
    static func estimate(frames: Double, height: Double?) -> Estimate? {
        guard frames > 0 else { return nil }
        let big = isBig(height: height)
        let same = totals(big), other = totals(!big)
        if same.frames >= minFrames { return .init(seconds: frames * same.seconds / same.frames, source: .history) }
        let all = (frames: same.frames + other.frames, seconds: same.seconds + other.seconds)
        if all.frames >= minFrames {
            // 只有另一档的记录：4K 解码慢，按像素数大致换算一点（只换算解码那部分，约占三成）
            var perFrame = all.seconds / all.frames
            if other.frames >= minFrames && same.frames == 0 { perFrame *= big ? 1.3 : 1 / 1.3 }
            return .init(seconds: frames * perFrame, source: .history)
        }
        if let fps = benchFps {
            return .init(seconds: frames / fps / framesShare * (big ? 1.3 : 1), source: .benchmark)
        }
        return nil
    }

    /// 第一次用新版本：把手机上已经分析完的录像记进来（旧录像没有「真正在跑的时间」，
    /// 用 device_timing.txt 里逐帧那一步的时间加上后面几步的时间）。
    @MainActor static func seedOnce(_ jobs: DeviceJobs) {
        guard !d.bool(forKey: "paceSeeded") else { return }
        d.set(true, forKey: "paceSeeded")
        for job in jobs.items where job.state == .done {
            guard let frames = job.frames else { continue }
            if let busy = job.busySeconds { record(frames: frames, seconds: busy, height: job.meta["height"]); continue }
            let timing = jobs.resultURL(job.id, "\(job.stem).device_timing.txt").flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? ""
            guard let r = timing.range(of: #"逐帧分析 ([0-9.]+) 分钟"#, options: .regularExpression),
                  let minutes = Double(timing[r].dropFirst(5).split(separator: " ").first ?? "") else { continue }
            let after = DeviceJobs.steps.drop { $0 != .frames }.dropFirst().compactMap { job.stepSeconds[$0.rawValue] }.reduce(0, +)
            record(frames: frames, seconds: minutes * 60 + after, height: job.meta["height"])
        }
    }
}
