import CoreML
import Foundation

/// Runs the per-frame model work of `badminton analyze` in a loop for a while,
/// to see the speed after the phone warms up:
/// every frame one detector call and one pose call (4 people, doubles),
/// every second frame one TrackNet call (2 windows per call, a window per frame).
/// Video decoding, tracking and the statistics are not included.
struct SustainedResult {
    struct Slice { let second: Int; let fps: Double; let thermal: String }
    var plan: [String] = []
    var slices: [Slice] = []
    var frames = 0
    var seconds = 0.0
    var fps: Double { seconds > 0 ? Double(frames) / seconds : 0 }
    /// Minutes for 10 minutes of 60 fps video at the speed of the last minute.
    var tenMinuteClipMinutes: Double {
        let tail = slices.suffix(6)
        let f = tail.isEmpty ? fps : tail.map(\.fps).reduce(0, +) / Double(tail.count)
        return f > 0 ? 36000 / f / 60 : 0
    }
    var error: String?
}

func thermalName(_ s: ProcessInfo.ThermalState = ProcessInfo.processInfo.thermalState) -> String {
    switch s {
    case .nominal: return "正常"
    case .fair: return "微热"
    case .serious: return "热"
    case .critical: return "过热"
    @unknown default: return "?"
    }
}

enum SustainedBench {
    static func run(models: [BenchModel], best: [String: Units], seconds: Double,
                    progress: @escaping (SustainedResult) -> Void) -> SustainedResult {
        var r = SustainedResult()
        func pick(_ k: BenchModel.Kind, batch: Int? = nil) -> BenchModel? {
            var c = models.filter { $0.kind == k }
            if c.contains(where: \.isDefault) { c = c.filter(\.isDefault) }
            if let batch, let m = c.first(where: { $0.batch == batch }) { return m }
            return c.max { $0.batch < $1.batch }
        }
        var steps: [(MLModel, MLFeatureProvider, Int)] = [] // model, input, run every N frames
        do {
            for (kind, every) in [(BenchModel.Kind.detector, 1), (.pose, 1), (.trackNet, 2)] {
                guard let m = pick(kind, batch: kind == .pose ? 4 : nil) else { continue }
                let u = best[m.id] ?? Units.all[3]
                let model = try ModelBench.load(m, u.value)
                let input = try ModelBench.randomInput(model.modelDescription)
                _ = try model.prediction(from: input)
                steps.append((model, input, every))
                r.plan.append("\(m.label) · \(u.name)" + (every > 1 ? " · 每 \(every) 帧一次" : ""))
            }
            if steps.isEmpty { r.error = "App 里没有模型"; return r }
            let start = now()
            var sliceStart = start, sliceFrames = 0, frame = 0
            while now() - start < seconds * 1000 {
                for (model, input, every) in steps where frame % every == 0 {
                    _ = try model.prediction(from: input)
                }
                frame += 1
                sliceFrames += 1
                let t = now()
                if t - sliceStart >= 10_000 {
                    r.slices.append(.init(second: Int((t - start) / 1000), fps: Double(sliceFrames) / (t - sliceStart) * 1000,
                                          thermal: thermalName()))
                    r.frames = frame
                    r.seconds = (t - start) / 1000
                    progress(r)
                    sliceStart = t
                    sliceFrames = 0
                }
            }
            r.frames = frame
            r.seconds = (now() - start) / 1000
        } catch {
            r.error = error.localizedDescription
        }
        return r
    }
}
