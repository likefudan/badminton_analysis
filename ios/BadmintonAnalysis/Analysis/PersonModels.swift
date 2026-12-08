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
    var detMs = 0.0, poseMs = 0.0, prepMs = 0.0, frames = 0, persons = 0

    init(units: MLComputeUnits = .cpuAndNeuralEngine) throws {
        self.units = units
        let all = ModelCatalog.all()
        guard let det = all.first(where: { $0.kind == .detector && $0.size == "m" }) else {
            throw AnalysisError("App 里没有 YOLOX-m 检测模型（先运行 ios/scripts/copy_models.sh 再编译）")
        }
        let poses = all.filter { $0.kind == .pose && $0.size == "m" }
        poseURLs = Dictionary(poses.map { ($0.batch, $0.url) }, uniquingKeysWith: { a, _ in a })
        for b in [1, 2, 4] where poseURLs[b] == nil {
            throw AnalysisError("App 里没有 RTMPose-m（\(b) 人一批）模型")
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = units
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
        frames += 1
        var boxes = try detect(img, roi: roi)
        if let filter, !boxes.isEmpty {
            let keep = filter(boxes)
            boxes = boxes.indices.filter { keep[$0] }.map { boxes[$0] }
        }
        if boxes.isEmpty { return .empty }
        persons += boxes.count
        return try estimate(img, boxes)
    }

    // MARK: detector

    private var detArray: MLMultiArray?

    func detect(_ img: PixelImage, roi: (Int, Int, Int, Int)?) throws -> [Box] {
        let t0 = now()
        let (x0, y0, x1, y1) = roi ?? (0, 0, img.width, img.height)
        let (iw, ih) = detInput
        let lb = Detector.letterbox(imageWidth: x1 - x0, imageHeight: y1 - y0, inputWidth: iw, inputHeight: ih)
        let resized = ImageOps.resizeLinear(img, roi: (x0, y0, x1, y1), width: lb.width, height: lb.height)
        if detArray == nil { detArray = try MLMultiArray(shape: [1, 3, NSNumber(value: ih), NSNumber(value: iw)], dataType: .float16) }
        let arr = detArray!
        let plane = iw * ih
        arr.withUnsafeMutableBytes { raw, strides in
            let p = raw.bindMemory(to: Float16.self)
            let cs = strides[1], ys = strides[2]
            for c in 0..<3 {
                for y in 0..<ih {
                    let row = c * cs + y * ys
                    if y < lb.height {
                        resized.withUnsafeBufferPointer { r in
                            for x in 0..<lb.width { p[row + x] = Float16(r[(y * lb.width + x) * 3 + c]) }
                        }
                        for x in lb.width..<iw { p[row + x] = 114 }
                    } else {
                        for x in 0..<iw { p[row + x] = 114 }
                    }
                }
            }
            _ = plane
        }
        let t1 = now()
        let out = try detector.prediction(from: MLDictionaryFeatureProvider(dictionary: ["input": arr]))
        let t2 = now()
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
        prepMs += t1 - t0
        detMs += t2 - t1
        return found
    }

    // MARK: pose

    func estimate(_ img: PixelImage, _ boxes: [Box]) throws -> PoseResult {
        var kps: [[Point]] = [], scs: [[Double]] = []
        var i = 0
        while i < boxes.count {
            let chunk = Array(boxes[i..<min(i + 4, boxes.count)])
            let batch = [1, 2, 4].first { $0 >= chunk.count }!
            let t0 = now()
            let arr = try MLMultiArray(shape: [NSNumber(value: batch), 3, NSNumber(value: PoseModel.inputHeight),
                                               NSNumber(value: PoseModel.inputWidth)], dataType: .float16)
            var cs: [(Point, Point)] = []
            let mean = [PoseModel.mean.0, PoseModel.mean.1, PoseModel.mean.2]
            let std = [PoseModel.std.0, PoseModel.std.1, PoseModel.std.2]
            arr.withUnsafeMutableBytes { raw, strides in
                let p = raw.bindMemory(to: Float16.self)
                for k in 0..<raw.count / 2 { p[k] = 0 }
                let st = strides
                for (k, box) in chunk.enumerated() {
                    let (center, scale) = PoseModel.centerScale(box)
                    cs.append((center, scale))
                    let m = PoseModel.warpMatrix(center: center, scale: scale)
                    ImageOps.warpAffineLinear(img, m, width: PoseModel.inputWidth, height: PoseModel.inputHeight) { x, y, b, g, r in
                        let o = k * st[0] + y * st[2] + x * st[3]
                        // rtmlib: (img - mean) / std on the BGR crop, in float64, then float32 -> float16
                        p[o] = Float16(Float((Double(b) - mean[0]) / std[0]))
                        p[o + st[1]] = Float16(Float((Double(g) - mean[1]) / std[1]))
                        p[o + 2 * st[1]] = Float16(Float((Double(r) - mean[2]) / std[2]))
                    }
                }
            }
            let t1 = now()
            let out = try poseModel(batch).prediction(from: MLDictionaryFeatureProvider(dictionary: ["input": arr]))
            let t2 = now()
            guard let sx = out.featureValue(for: "simcc_x")?.multiArrayValue,
                  let sy = out.featureValue(for: "simcc_y")?.multiArrayValue else { throw AnalysisError("骨架模型的输出不对") }
            for (k, (center, scale)) in cs.enumerated() {
                let (kp, sc) = PoseModel.decode(simccX: slice(sx, k), simccY: slice(sy, k), keypoints: sx.shape[1].intValue,
                                                center: center, scale: scale)
                kps.append(kp); scs.append(sc)
            }
            prepMs += t1 - t0
            poseMs += t2 - t1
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
