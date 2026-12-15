import AnalysisKit
import Foundation

/// TrackNetV3 (fine-tuned tracknet-ft-v1) on LiteRT: input (batch, 27, 288, 512) = the median background
/// and 8 frames, RGB 0...1 planes; output (batch, 8, 288, 512) heatmaps. The iPhone's TrackNetModel with
/// float32 input (the .tflite models keep float32 I/O, also in their fp16 versions).
final class TrackNetRunner {
    static let planeSize = ShuttleNet.height * ShuttleNet.width
    static let pictureSize = 3 * planeSize
    let model: LiteRTModel
    let batch: Int
    var ms = 0.0, windows = 0

    init(model: LiteRTModel) throws {
        guard model.inputs.count == 1, model.inputs[0].shape.count == 4, model.inputs[0].shape[1] == 3 * (ShuttleNet.seqLen + 1),
              model.inputs[0].shape[2] == ShuttleNet.height, model.inputs[0].shape[3] == ShuttleNet.width,
              model.outputs.count == 1, model.outputs[0].shape[1] == ShuttleNet.seqLen else {
            throw BridgeError("找球模型的形状不对：\(model.inputs.map(\.shape)) -> \(model.outputs.map(\.shape))")
        }
        self.model = model
        batch = model.inputs[0].shape[0]
    }

    /// A 512x288 RGB picture as the model's three planes (R, G, B), 0...1 (shuttle.chw; TrackNetModel.planes).
    static func picture(_ img: RGBImage) -> [Float] {
        var out = [Float](repeating: 0, count: pictureSize)
        let n = planeSize
        img.data.withUnsafeBufferPointer { s in
            out.withUnsafeMutableBufferPointer { o in
                for i in 0..<n {
                    o[i] = Float(s[3 * i]) / 255
                    o[n + i] = Float(s[3 * i + 1]) / 255
                    o[2 * n + i] = Float(s[3 * i + 2]) / 255
                }
            }
        }
        return out
    }

    /// Runs up to `batch` windows (9 pictures each: background, then 8 frames). Returns per window its 8
    /// heatmaps. A short call is padded with its last window, as the Mac does.
    func run(_ windowsIn: [[[Float]]]) throws -> [[[Float]]] {
        precondition(!windowsIn.isEmpty && windowsIn.count <= batch)
        let t0 = now()
        let k = windowsIn.count, per = (ShuttleNet.seqLen + 1) * Self.pictureSize
        try model.write(input: 0) { dst in
            for b in 0..<batch {
                for (p, pic) in windowsIn[min(b, k - 1)].enumerated() {
                    precondition(pic.count == Self.pictureSize)
                    pic.withUnsafeBufferPointer { s in
                        UnsafeMutableBufferPointer(rebasing: dst[(b * per + p * Self.pictureSize)...]).baseAddress!
                            .update(from: s.baseAddress!, count: Self.pictureSize)
                    }
                }
            }
        }
        try model.run()
        let n = Self.planeSize
        let out = try model.read(output: 0) { o in
            (0..<k).map { b in (0..<ShuttleNet.seqLen).map { j in Array(o[((b * ShuttleNet.seqLen + j) * n)..<((b * ShuttleNet.seqLen + j + 1) * n)]) } }
        }
        ms += now() - t0
        windows += k
        return out
    }
}

/// YOLOX-m (cut before NMS, with decoding) + RTMPose-m on LiteRT, with rtmlib's pre- and post-processing
/// from AnalysisKit: the iPhone's PersonModels with float32 inputs. Pose batches of 1 and 4 (2 or 3 people
/// go in the batch of 4, the rest of it zeros).
final class PersonRunner {
    let detector: LiteRTModel
    let pose: [Int: LiteRTModel]  // batch -> model
    let detInput: (Int, Int)  // width, height
    var detMs = 0.0, poseMs = 0.0, prepMs = 0.0, frames = 0, persons = 0

    init(detector: LiteRTModel, pose: [LiteRTModel]) throws {
        let s = detector.inputs[0].shape
        guard s.count == 4, s[1] == 3, detector.outputs.count == 2 else { throw BridgeError("检测模型的形状不对：\(s)") }
        self.detector = detector
        detInput = (s[3], s[2])
        var p: [Int: LiteRTModel] = [:]
        for m in pose {
            let i = m.inputs[0].shape
            guard i.count == 4, i[1] == 3, i[2] == PoseModel.inputHeight, i[3] == PoseModel.inputWidth, m.outputs.count == 2 else {
                throw BridgeError("骨架模型的形状不对：\(i)")
            }
            p[i[0]] = m
        }
        guard p[1] != nil, p[4] != nil else { throw BridgeError("要有 1 人和 4 人一批的骨架模型") }
        self.pose = p
    }

    func callAsFunction(_ img: PixelImage, roi: (Int, Int, Int, Int)?, filter: BoxFilter?) throws -> PoseResult {
        try callAsFunction(img, prepared: prepareDetection(img, roi: roi), filter: filter)
    }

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

    struct DetectionInput {
        let planes: [Float]  // 3 x H x W, B, G, R, 0...255, letterboxed with grey 114
        let letterbox: (ratio: Double, width: Int, height: Int)
        let origin: (Int, Int)
        let prepMs: Double
    }

    /// The letterbox, planes B, G, R: only reads `img`, so it can run on any thread.
    func prepareDetection(_ img: PixelImage, roi: (Int, Int, Int, Int)?) -> DetectionInput {
        let t0 = now()
        let (x0, y0, x1, y1) = roi ?? (0, 0, img.width, img.height)
        let (iw, ih) = detInput
        let lb = Detector.letterbox(imageWidth: x1 - x0, imageHeight: y1 - y0, inputWidth: iw, inputHeight: ih)
        let resized = ImageOps.resizeLinear(img, roi: (x0, y0, x1, y1), width: lb.width, height: lb.height)
        var planes = [Float](repeating: 114, count: 3 * iw * ih)
        planes.withUnsafeMutableBufferPointer { p in
            resized.withUnsafeBufferPointer { r in
                for c in 0..<3 {
                    for y in 0..<lb.height {
                        let row = p.baseAddress! + (c * ih + y) * iw
                        var s = r.baseAddress! + y * lb.width * 3 + c
                        for x in 0..<lb.width { row[x] = Float(s.pointee); s += 3 }
                    }
                }
            }
        }
        return DetectionInput(planes: planes, letterbox: lb, origin: (x0, y0), prepMs: now() - t0)
    }

    func detect(_ input: DetectionInput) throws -> [Box] {
        let t1 = now()
        try detector.write(input: 0) { dst in
            input.planes.withUnsafeBufferPointer { dst.baseAddress!.update(from: $0.baseAddress!, count: min(dst.count, $0.count)) }
        }
        try detector.run()
        let t2 = now()
        let n = detector.outputs[0].shape[1], classes = detector.outputs[1].shape[2]
        var boxes: [Box] = [], scores: [Double] = []
        try detector.read(output: 1) { s in
            try detector.read(output: 0) { b in
                for a in 0..<n {
                    let sc = Double(s[a * classes])  // class 0: person
                    if sc > Detector.scoreThr {
                        boxes.append(Box(Double(b[4 * a]), Double(b[4 * a + 1]), Double(b[4 * a + 2]), Double(b[4 * a + 3])))
                        scores.append(sc)
                    }
                }
            }
        }
        var found = Detector.personBoxes(boxes, scores, ratio: input.letterbox.ratio)
        let (x0, y0) = input.origin
        for i in found.indices { found[i] += Box(Double(x0), Double(y0), Double(x0), Double(y0)) }
        detMs += t2 - t1
        prepMs += input.prepMs
        return found
    }

    // MARK: pose

    /// rtmlib's (value - mean) / std in float64, then float32, for every 8-bit value of B, G and R.
    private static let normalised: [[Float]] = (0..<3).map { c in
        let mean = [PoseModel.mean.0, PoseModel.mean.1, PoseModel.mean.2][c], std = [PoseModel.std.0, PoseModel.std.1, PoseModel.std.2][c]
        return (0..<256).map { Float((Double($0) - mean) / std) }
    }

    func estimate(_ img: PixelImage, _ boxes: [Box]) throws -> PoseResult {
        var kps: [[Point]] = [], scs: [[Double]] = []
        let W = PoseModel.inputWidth, H = PoseModel.inputHeight, plane = W * H
        var crop = [UInt8](repeating: 0, count: W * H * 3)
        var i = 0
        while i < boxes.count {
            let chunk = Array(boxes[i..<min(i + 4, boxes.count)])
            let batch = chunk.count == 1 ? 1 : 4
            let m = pose[batch]!
            let t0 = now()
            var cs: [(Point, Point)] = []
            try m.write(input: 0) { p in
                for j in p.indices { p[j] = 0 }  // unused slots of the batch
                for (k, box) in chunk.enumerated() {
                    let (center, scale) = PoseModel.centerScale(box)
                    cs.append((center, scale))
                    let mat = PoseModel.warpMatrix(center: center, scale: scale)
                    crop.withUnsafeMutableBufferPointer { cb in
                        let cp = cb.baseAddress!
                        ImageOps.warpAffineLinear(img, mat, width: W, height: H) { x, y, b, g, r in
                            let o = (y * W + x) * 3
                            cp[o] = b; cp[o + 1] = g; cp[o + 2] = r
                        }
                        let base = p.baseAddress! + k * 3 * plane
                        Self.normalised[0].withUnsafeBufferPointer { lb in
                        Self.normalised[1].withUnsafeBufferPointer { lg in
                        Self.normalised[2].withUnsafeBufferPointer { lr in
                            for q in 0..<plane {
                                base[q] = lb[Int(cp[3 * q])]
                                base[plane + q] = lg[Int(cp[3 * q + 1])]
                                base[2 * plane + q] = lr[Int(cp[3 * q + 2])]
                            }
                        } } }
                    }
                }
            }
            let t1 = now()
            try m.run()
            let t2 = now()
            let K = m.outputs[0].shape[1], wx = m.outputs[0].shape[2], wy = m.outputs[1].shape[2]
            try m.read(output: 0) { sx in
                try m.read(output: 1) { sy in
                    for (k, (center, scale)) in cs.enumerated() {
                        let (kp, sc) = PoseModel.decode(simccX: Array(sx[(k * K * wx)..<((k + 1) * K * wx)]),
                                                        simccY: Array(sy[(k * K * wy)..<((k + 1) * K * wy)]),
                                                        keypoints: K, center: center, scale: scale)
                        kps.append(kp); scs.append(sc)
                    }
                }
            }
            prepMs += t1 - t0
            poseMs += t2 - t1
            i += 4
        }
        return PoseResult(bboxes: boxes, keypoints: kps, scores: scs)
    }
}

/// Milliseconds since some fixed point.
func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e6 }

/// BST-CG-AP (bst_CG_AP_JnB_bone, MIT) on LiteRT, float32 on the CPU (scripts/android/convert_bst.py): one clip
/// a call (Strokes.Clip) -> the softmax of the 35 classes. The iPhone's BSTModel.
final class BSTRunner {
    let model: LiteRTModel
    init(path: String) throws {
        model = try LiteRTModel(path: path, accelerator: .cpu)  // small: the CPU gives PyTorch's numbers
        guard model.inputs.count == 4, model.inputs[3].isInt32 else { throw BridgeError("击球类型模型的输入不对") }
    }

    func probs(_ clip: Strokes.Clip) throws -> [Double] {
        func fill(_ i: Int, _ v: [Float]) throws {
            try model.write(input: i) { dst in
                for k in 0..<dst.count { dst[k] = k < v.count ? v[k] : 0 }
            }
        }
        try fill(0, clip.pose); try fill(1, clip.shuttle); try fill(2, clip.pos)
        try model.writeInt32(input: 3, [Int32(clip.length)])
        try model.run()
        return try model.read(output: 0) { $0.map(Double.init) }
    }
}
