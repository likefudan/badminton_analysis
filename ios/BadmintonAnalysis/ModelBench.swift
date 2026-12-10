import CoreML
import Foundation

/// One compiled Core ML model of the installed model version (ModelStore: downloaded and compiled on the phone).
struct BenchModel: Identifiable, Hashable {
    let id: String
    let url: URL

    /// What the model is for, read from the file name the Mac's model cache uses
    /// (coreml_native.py / shuttle.py).
    var kind: Kind {
        let n = id.lowercased()
        if n.contains("det_fp16") || n.contains("yolox") { return .detector }
        if n.contains("pose_fp16") || n.contains("rtmpose") { return .pose }
        if n.contains("tracknetv3_tracknet") { return .trackNet }
        if n.contains("inpaint") { return .inpaint }
        return .other
    }

    /// Batch size from a "_b<N>" part of the name, 1 if none.
    var batch: Int {
        let parts = id.lowercased().split(separator: "_")
        for p in parts where p.hasPrefix("b") && p.count <= 3 { if let n = Int(p.dropFirst()) { return n } }
        return 1
    }

    /// "m" (balanced, the Mac's default) or "tiny"/"s" (lightweight).
    var size: String {
        let n = id.lowercased()
        if n.hasPrefix("yolox_tiny") { return "tiny" }
        if n.hasPrefix("yolox_m") || n.hasPrefix("rtmpose-m") { return "m" }
        if n.hasPrefix("rtmpose-s") { return "s" }
        if n.hasPrefix("yolox_x") || n.hasPrefix("rtmpose-x") { return "x" }
        return ""
    }

    /// The models `badminton analyze` uses by default (--mode balanced).
    var isDefault: Bool { kind == .trackNet || kind == .inpaint || size == "m" }

    var label: String {
        switch kind {
        case .detector: return "人体检测 YOLOX-\(size)"
        case .pose: return "骨架 RTMPose-\(size)（\(batch) 人一批）"
        case .trackNet: return "TrackNet 找球（\(batch) 窗一批）"
        case .inpaint: return "补球轨迹"
        case .other: return id.lowercased().hasPrefix("bst") ? "击球类型 BST" : id
        }
    }

    /// Which compute units to time. The stroke-type model (BST, float32) runs on the CPU only in the
    /// analysis; on the GPU, Core ML's Metal compiler aborts the app on it (iPhone 16 Pro Max, iOS 27.2:
    /// an assertion in MPSGraphExecutable, which no `try` can catch), so it is not tried there.
    var units: [Units] { kind == .other ? [Units.all[0]] : Units.all }

    enum Kind: Int, Comparable {
        case detector, pose, trackNet, inpaint, other
        static func < (a: Kind, b: Kind) -> Bool { a.rawValue < b.rawValue }
    }
}

enum ModelCatalog {
    static func all() -> [BenchModel] {
        var found: [URL] = []
        guard let root = ModelStore.installedDir else { return [] }
        if let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) {
            for case let u as URL in e where u.pathExtension == "mlmodelc" {
                found.append(u)
                e.skipDescendants()
            }
        }
        return found
            .map { BenchModel(id: $0.deletingPathExtension().lastPathComponent, url: $0) }
            .sorted { ($0.kind, $0.isDefault ? 0 : 1, $0.batch, $0.id) < ($1.kind, $1.isDefault ? 0 : 1, $1.batch, $1.id) }
    }
}

struct Units: Hashable {
    let value: MLComputeUnits
    let name: String
    static let all: [Units] = [
        Units(value: .cpuOnly, name: "CPU"),
        Units(value: .cpuAndGPU, name: "GPU"),
        Units(value: .cpuAndNeuralEngine, name: "神经引擎"),
        Units(value: .all, name: "全部"),
    ]
}

struct BenchResult: Identifiable {
    let id = UUID()
    let model: BenchModel
    let units: Units
    var loadMs: Double = 0
    var firstMs: Double = 0
    var medianMs: Double = 0
    var p90Ms: Double = 0
    var runs: Int = 0
    var error: String?
}

func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

enum ModelBench {
    /// Loads `m` on `units` and times predictions on a random input:
    /// up to `runs` timed calls after 3 warm-up calls, at most ~`budgetMs` of timed work.
    static func run(_ m: BenchModel, _ units: Units, runs: Int = 30, budgetMs: Double = 8000) -> BenchResult {
        var r = BenchResult(model: m, units: units)
        do {
            let t0 = now()
            let model = try load(m, units.value)
            r.loadMs = now() - t0
            let input = try randomInput(model.modelDescription)
            let t1 = now()
            _ = try model.prediction(from: input)
            r.firstMs = now() - t1
            for _ in 0..<3 { _ = try model.prediction(from: input) }
            var times: [Double] = []
            let start = now()
            while times.count < runs && now() - start < budgetMs {
                let t = now()
                _ = try model.prediction(from: input)
                times.append(now() - t)
            }
            times.sort()
            r.runs = times.count
            r.medianMs = times[times.count / 2]
            r.p90Ms = times[min(times.count - 1, Int(Double(times.count) * 0.9))]
        } catch {
            r.error = error.localizedDescription
        }
        return r
    }

    static func load(_ m: BenchModel, _ units: MLComputeUnits) throws -> MLModel {
        let cfg = MLModelConfiguration()
        cfg.computeUnits = units
        return try MLModel(contentsOf: m.url, configuration: cfg)
    }

    /// Random values in [0, 1) for every input (multi-arrays and images).
    static func randomInput(_ desc: MLModelDescription) throws -> MLFeatureProvider {
        var dict: [String: MLFeatureValue] = [:]
        var seed: UInt32 = 12345
        func next() -> Float {
            seed = seed &* 1664525 &+ 1013904223
            return Float(seed >> 8) / Float(1 << 24)
        }
        for (name, d) in desc.inputDescriptionsByName {
            switch d.type {
            case .multiArray:
                guard let c = d.multiArrayConstraint else { continue }
                let arr = try MLMultiArray(shape: c.shape, dataType: c.dataType)
                let n = arr.count
                switch c.dataType {
                case .float16:
                    let p = arr.dataPointer.bindMemory(to: Float16.self, capacity: n)
                    for i in 0..<n { p[i] = Float16(next()) }
                case .float32:
                    let p = arr.dataPointer.bindMemory(to: Float.self, capacity: n)
                    for i in 0..<n { p[i] = next() }
                case .double:
                    let p = arr.dataPointer.bindMemory(to: Double.self, capacity: n)
                    for i in 0..<n { p[i] = Double(next()) }
                case .int32:
                    let p = arr.dataPointer.bindMemory(to: Int32.self, capacity: n)
                    for i in 0..<n { p[i] = Int32(next() * 255) }
                default:
                    break
                }
                dict[name] = MLFeatureValue(multiArray: arr)
            case .image:
                guard let c = d.imageConstraint else { continue }
                var pb: CVPixelBuffer?
                CVPixelBufferCreate(nil, c.pixelsWide, c.pixelsHigh, kCVPixelFormatType_32BGRA, nil, &pb)
                if let pb { dict[name] = MLFeatureValue(pixelBuffer: pb) }
            default:
                throw NSError(domain: "bench", code: 1, userInfo: [NSLocalizedDescriptionKey: "不支持的输入类型：\(name)"])
            }
        }
        return try MLDictionaryFeatureProvider(dictionary: dict)
    }
}
