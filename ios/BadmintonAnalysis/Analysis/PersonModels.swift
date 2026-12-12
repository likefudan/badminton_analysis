import AnalysisKit
import CoreML
import Foundation

/// YOLOX-m (cut before NMS) + RTMPose-m on Core ML, with rtmlib's pre- and post-processing:
/// the same models the Mac converted (coreml_native.py), fed the same pixels (ImageOps).
/// The PoseEstimator.__call__ of pose.py.
final class PersonModels {
    let detector: MLModel
    let detInput: (Int, Int)  // width, height
    private var pose: [Int: MLModel] = [:]  // batch -> model (1, 2, 4)
    private let poseURLs: [Int: URL]
    let units: MLComputeUnits
    let detectorUnits: MLComputeUnits
    var detMs = 0.0, poseMs = 0.0, prepMs = 0.0, frames = 0, persons = 0
    /// detector input (letterbox) and pose crops; detPrepMs is counted when the frame's detection runs
    var detPrepMs = 0.0
    var allPrepMs: Double { prepMs + detPrepMs }

    /// Where the detector runs: the Neural Engine unless the setting 「检测用 GPU」 (UserDefaults
    /// detectorOnGPU, launch argument -detectorOnGPU YES) moves it to the GPU, where it can run at the
    /// same time as TrackNet and the pose model on the Neural Engine.
    static var detectorOnGPU: Bool { UserDefaults.standard.bool(forKey: "detectorOnGPU") }

    init(units: MLComputeUnits = .cpuAndNeuralEngine, detectorUnits: MLComputeUnits? = nil) throws {
        self.units = units
        self.detectorUnits = detectorUnits ?? (Self.detectorOnGPU ? .cpuAndGPU : units)
        let all = ModelCatalog.all()
        guard let det = all.first(where: { $0.kind == .detector && $0.size == "m" }) else {
            throw AnalysisError("还没有下载 YOLOX-m 检测模型")
        }
        let poses = all.filter { $0.kind == .pose && $0.size == "m" }
        poseURLs = Dictionary(poses.map { ($0.batch, $0.url) }, uniquingKeysWith: { a, _ in a })
        for b in [1, 2, 4] where poseURLs[b] == nil {
            throw AnalysisError("下载的模型里没有 RTMPose-m（\(b) 人一批）模型")
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = self.detectorUnits
        detector = try MLModel(contentsOf: det.url, configuration: cfg)
        let shape = detector.modelDescription.inputDescriptionsByName["input"]?.multiArrayConstraint?.shape.map(\.intValue) ?? [1, 3, 640, 640]
        detInput = (shape[3], shape[2])
        _ = try poseModel(4)
        _ = try poseModel(2)
        _ = try poseModel(1)
    }

    private func poseModel(_ batch: Int) throws -> MLModel {
        if let m = pose[batch] { return m }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = units
        let m = try MLModel(contentsOf: poseURLs[batch]!, configuration: cfg)
        pose[batch] = m
        return m
    }

    /// Detect people inside `roi`, drop boxes `filter` rejects, then estimate their pose.
    func callAsFunction(_ img: PixelImage, roi: (Int, Int, Int, Int)?, filter: BoxFilter?) throws -> PoseResult {
        try callAsFunction(img, prepared: prepareDetection(img, roi: roi), filter: filter)
    }

    /// The same with the detector's input made beforehand (`prepareDetection`, which may run on another
    /// thread while this one runs the models of the frame before).
    func callAsFunction(_ img: PixelImage, prepared: DetectionInput, filter: BoxFilter?) throws -> PoseResult {
        frames += 1
        var boxes = try detect(prepared)
        if let filter, !boxes.isEmpty {
            let keep = filter(boxes)
            boxes = boxes.indices.filter { keep[$0] }.map { boxes[$0] }
        }
        if boxes.isEmpty { return .empty }
        persons += boxes.count
        return try estimate(img, boxes)
    }

    // MARK: detector

    /// The detector's input for one frame: the letterboxed picture and where it came from.
    struct DetectionInput {
        let array: MLMultiArray
        let letterbox: (ratio: Double, width: Int, height: Int)
        let origin: (Int, Int)
        let prepMs: Double
    }

    /// The letterbox, planes B, G, R in float16: only reads `img` and the detector's input size, so it
    /// can run on any thread. Each call makes its own array (several frames are on the way at once).
    func prepareDetection(_ img: PixelImage, roi: (Int, Int, Int, Int)?) throws -> DetectionInput {
        let t0 = now()
        let (x0, y0, x1, y1) = roi ?? (0, 0, img.width, img.height)
        let (iw, ih) = detInput
        let lb = Detector.letterbox(imageWidth: x1 - x0, imageHeight: y1 - y0, inputWidth: iw, inputHeight: ih)
        let resized = ImageOps.resizeLinear(img, roi: (x0, y0, x1, y1), width: lb.width, height: lb.height)
        let arr = try MLMultiArray(shape: [1, 3, NSNumber(value: ih), NSNumber(value: iw)], dataType: .float16)
        // the letterbox: the resized picture top left, grey 114 elsewhere, planes B, G, R in float16
        arr.withUnsafeMutableBytes { raw, strides in
            let p = raw.bindMemory(to: Float16.self).baseAddress!
            let cs = strides[1], ys = strides[2]
            resized.withUnsafeBufferPointer { r in
                let src = r.baseAddress!
                for c in 0..<3 {
                    for y in 0..<ih {
                        let row = p + c * cs + y * ys
                        if y < lb.height {
                            var s = src + y * lb.width * 3 + c
                            for x in 0..<lb.width { row[x] = Float16(s.pointee); s += 3 }
                            for x in lb.width..<iw { row[x] = 114 }
                        } else {
                            for x in 0..<iw { row[x] = 114 }
                        }
                    }
                }
            }
        }
        return DetectionInput(array: arr, letterbox: lb, origin: (x0, y0), prepMs: now() - t0)
    }

    func detect(_ input: DetectionInput) throws -> [Box] {
        let arr = input.array, lb = input.letterbox, (x0, y0) = input.origin
        let t1 = now()
        let c1 = PerfTrace.on ? PerfTrace.threadCPU() : 0
        let out = try detector.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input": arr]))
        let t2 = now()
        if PerfTrace.on { PerfTrace.mark("det.predict", t1, t2, cpu: PerfTrace.threadCPU() - c1) }
        detPrepMs += input.prepMs
        guard let b = out.featureValue(for: "boxes")?.multiArrayValue, let s = out.featureValue(for: "scores")?.multiArrayValue else {
            throw AnalysisError("检测模型的输出不对")
        }
        let n = b.shape[1].intValue
        var boxes: [Box] = [], scores: [Double] = []
        boxes.reserveCapacity(64); scores.reserveCapacity(64)
        let bs = b.strides.map(\.intValue), ss = s.strides.map(\.intValue)
        let sv = values(s), bv = values(b)
        // only anchors above the score threshold matter (Detector.personBoxes thresholds first too)
        for a in 0..<n {
            let sc = sv(a * ss[1])
            if sc > Detector.scoreThr {
                let o = a * bs[1]
                boxes.append(Box(bv(o), bv(o + bs[2]), bv(o + 2 * bs[2]), bv(o + 3 * bs[2])))
                scores.append(sc)
            }
        }
        var found = Detector.personBoxes(boxes, scores, ratio: lb.ratio)
        for i in found.indices { found[i] += Box(Double(x0), Double(y0), Double(x0), Double(y0)) }
        detMs += t2 - t1
        if PerfTrace.on { PerfTrace.mark("det.decode", t2, now()) }
        return found
    }

    // MARK: pose

    /// rtmlib's (value - mean) / std of the crop, in float64, then float32 -> float16, for every 8-bit
    /// value of B, G and R: the same numbers as computing it per pixel.
    private static let normalised: [[Float16]] = (0..<3).map { c in
        let mean = [PoseModel.mean.0, PoseModel.mean.1, PoseModel.mean.2][c], std = [PoseModel.std.0, PoseModel.std.1, PoseModel.std.2][c]
        return (0..<256).map { Float16(Float((Double($0) - mean) / std)) }
    }
    private var poseArrays: [Int: MLMultiArray] = [:]

    func estimate(_ img: PixelImage, _ boxes: [Box]) throws -> PoseResult {
        var kps: [[Point]] = [], scs: [[Double]] = []
        var i = 0
        let W = PoseModel.inputWidth, H = PoseModel.inputHeight
        var crop = [UInt8](repeating: 0, count: W * H * 3)
        while i < boxes.count {
            let chunk = Array(boxes[i..<min(i + 4, boxes.count)])
            let batch = [1, 2, 4].first { $0 >= chunk.count }!
            let t0 = now()
            let arr: MLMultiArray
            if let a = poseArrays[batch] { arr = a } else {
                arr = try MLMultiArray(shape: [NSNumber(value: batch), 3, NSNumber(value: H), NSNumber(value: W)], dataType: .float16)
                poseArrays[batch] = arr
            }
            var cs: [(Point, Point)] = []
            arr.withUnsafeMutableBytes { raw, st in
                let p = raw.bindMemory(to: Float16.self).baseAddress!
                memset(raw.baseAddress!, 0, raw.count)  // unused slots of the batch
                Self.normalised[0].withUnsafeBufferPointer { lb in
                Self.normalised[1].withUnsafeBufferPointer { lg in
                Self.normalised[2].withUnsafeBufferPointer { lr in
                    for (k, box) in chunk.enumerated() {
                        let (center, scale) = PoseModel.centerScale(box)
                        cs.append((center, scale))
                        let m = PoseModel.warpMatrix(center: center, scale: scale)
                        crop.withUnsafeMutableBufferPointer { cb in
                            let cp = cb.baseAddress!
                            ImageOps.warpAffineLinear(img, m, width: W, height: H) { x, y, b, g, r in
                                let o = (y * W + x) * 3
                                cp[o] = b; cp[o + 1] = g; cp[o + 2] = r
                            }
                            for y in 0..<H {
                                for x in 0..<W {
                                    let o = k * st[0] + y * st[2] + x * st[3], q = cp + (y * W + x) * 3
                                    p[o] = lb[Int(q[0])]
                                    p[o + st[1]] = lg[Int(q[1])]
                                    p[o + 2 * st[1]] = lr[Int(q[2])]
                                }
                            }
                        }
                    }
                } } }
            }
            let t1 = now()
            let c1 = PerfTrace.on ? PerfTrace.threadCPU() : 0
            let out = try poseModel(batch).prediction(from: MLDictionaryFeatureProvider(dictionary: ["input": arr]))
            let t2 = now()
            if PerfTrace.on {
                PerfTrace.mark("pose.prep", t0, t1)
                PerfTrace.mark("pose.predict.b\(batch)", t1, t2, cpu: PerfTrace.threadCPU() - c1)
            }
            guard let sx = out.featureValue(for: "simcc_x")?.multiArrayValue,
                  let sy = out.featureValue(for: "simcc_y")?.multiArrayValue else { throw AnalysisError("骨架模型的输出不对") }
            for (k, (center, scale)) in cs.enumerated() {
                let (kp, sc) = PoseModel.decode(simccX: slice(sx, k), simccY: slice(sy, k), keypoints: sx.shape[1].intValue,
                                                center: center, scale: scale)
                kps.append(kp); scs.append(sc)
            }
            prepMs += t1 - t0
            poseMs += t2 - t1
            if PerfTrace.on { PerfTrace.mark("pose.decode", t2, now()) }
            i += 4
        }
        return PoseResult(bboxes: boxes, keypoints: kps, scores: scs)
    }

    /// Person k of a (batch, K, W) output as a flat row-major [Float].
    private func slice(_ a: MLMultiArray, _ k: Int) -> [Float] {
        let K = a.shape[1].intValue, W = a.shape[2].intValue
        let st = a.strides.map(\.intValue)
        let v = values(a)
        var out = [Float](repeating: 0, count: K * W)
        for j in 0..<K { for x in 0..<W { out[j * W + x] = Float(v(k * st[0] + j * st[1] + x * st[2])) } }
        return out
    }

    /// Element reader for a float16 or float32 multiarray (offset in elements).
    private func values(_ a: MLMultiArray) -> (Int) -> Double {
        switch a.dataType {
        case .float16:
            let p = a.dataPointer.assumingMemoryBound(to: Float16.self)
            return { Double(p[$0]) }
        case .float32:
            let p = a.dataPointer.assumingMemoryBound(to: Float.self)
            return { Double(p[$0]) }
        default:
            return { a[$0].doubleValue }
        }
    }
}
