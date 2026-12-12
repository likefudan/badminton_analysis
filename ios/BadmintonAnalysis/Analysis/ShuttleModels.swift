import Accelerate
import AnalysisKit
import CoreML
import Foundation

/// TrackNetV3 on Core ML (the Mac's converted tracknetv3_tracknet_fp16_b2, fine-tuned tracknet-ft-v1):
/// input "frames" (batch, 27, 288, 512) = the median background and 8 frames, RGB, 0...1, channels first;
/// output "heatmaps" (batch, 8, 288, 512). shuttle.track_shuttle's run_window, `batch` windows a call.
final class TrackNetModel {
    static let planeSize = ShuttleNet.height * ShuttleNet.width
    static let pictureSize = 3 * planeSize  // one picture: 3 planes

    let model: MLModel
    let batch: Int
    private let input: MLMultiArray
    private let inputIsHalf: Bool
    var ms = 0.0, windows = 0

    init(units: MLComputeUnits = .cpuAndNeuralEngine) throws {
        guard let m = ModelCatalog.all().first(where: { $0.kind == .trackNet }) else {
            throw AnalysisError("还没有下载 TrackNet 找球模型")
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = units
        model = try MLModel(contentsOf: m.url, configuration: cfg)
        let c = model.modelDescription.inputDescriptionsByName["frames"]?.multiArrayConstraint
        batch = c?.shape.first?.intValue ?? m.batch
        inputIsHalf = c?.dataType == .float16
        input = try MLMultiArray(shape: [NSNumber(value: batch), NSNumber(value: 3 * (ShuttleNet.seqLen + 1)),
                                         NSNumber(value: ShuttleNet.height), NSNumber(value: ShuttleNet.width)],
                                 dataType: inputIsHalf ? .float16 : .float32)
    }

    /// A 512x288 RGB picture as the model's three planes (R, G, B), 0...1 (shuttle.chw).
    static func planes(_ img: RGBImage) -> [Float] {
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

    /// A picture as the model's input stores it: its planes (`planes`) already in the input's number
    /// type (float16 or float32 bytes), converted once per frame instead of once per window it is in
    /// (8 times); the same conversion, so the same bytes.
    func picture(_ img: RGBImage) -> [UInt8] {
        var planes = Self.planes(img)
        let n = Self.pictureSize
        if !inputIsHalf {
            return planes.withUnsafeBytes { [UInt8]($0) }
        }
        var out = [UInt8](repeating: 0, count: n * 2)
        planes.withUnsafeMutableBufferPointer { src in
            out.withUnsafeMutableBytes { dst in
                var s = vImage_Buffer(data: src.baseAddress!, height: 1, width: vImagePixelCount(n), rowBytes: n * 4)
                var d = vImage_Buffer(data: dst.baseAddress!, height: 1, width: vImagePixelCount(n), rowBytes: n * 2)
                vImageConvert_PlanarFtoPlanar16F(&s, &d, 0)
            }
        }
        return out
    }

    /// For `GPUShrink`: the bytes `picture` stores for each byte value 0...255 (its first plane's first
    /// 256 numbers, from a picture whose red values are 0...255).
    var valueBytes: [UInt8] {
        var data = [UInt8](repeating: 0, count: Self.pictureSize)
        for v in 0..<256 { data[3 * v] = UInt8(v) }
        let pic = picture(RGBImage(width: ShuttleNet.width, height: ShuttleNet.height, data: data))
        return Array(pic.prefix(256 * (inputIsHalf ? 2 : 4)))
    }

    /// Runs up to `batch` windows; each window = 9 pictures (`picture`: background first, then 8 frames).
    /// Returns per window its 8 heatmaps. A short call is padded with its last window, as the Mac does.
    func run(_ windowsIn: [[[UInt8]]]) throws -> [[[Float]]] {
        precondition(!windowsIn.isEmpty && windowsIn.count <= batch)
        let t0 = now()
        let k = windowsIn.count
        let bytes = Self.pictureSize * (inputIsHalf ? 2 : 4)
        let per = (ShuttleNet.seqLen + 1) * bytes
        let base = input.dataPointer
        for b in 0..<batch {
            let w = windowsIn[min(b, k - 1)]
            for (p, pic) in w.enumerated() {
                precondition(pic.count == bytes)
                pic.withUnsafeBytes { src in base.advanced(by: b * per + p * bytes).copyMemory(from: src.baseAddress!, byteCount: bytes) }
            }
        }
        let p0 = now()
        let c0 = PerfTrace.on ? PerfTrace.threadCPU() : 0
        let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["frames": input]))
        let p1 = now()
        if PerfTrace.on {
            PerfTrace.mark("tracknet.input", t0, p0)
            PerfTrace.mark("tracknet.predict", p0, p1, cpu: PerfTrace.threadCPU() - c0)
        }
        guard let hm = out.featureValue(for: "heatmaps")?.multiArrayValue else { throw AnalysisError("找球模型的输出不对") }
        let n = Self.planeSize, maps = ShuttleNet.seqLen
        let st = hm.strides.map(\.intValue)
        var result: [[[Float]]] = []
        for b in 0..<k {
            var win: [[Float]] = []
            for j in 0..<maps {
                var m = [Float](repeating: 0, count: n)
                let off = b * st[0] + j * st[1]
                let contiguous = st[3] == 1 && st[2] == ShuttleNet.width
                m.withUnsafeMutableBufferPointer { dst in
                    if hm.dataType == .float16 && contiguous {
                        var s = vImage_Buffer(data: hm.dataPointer.advanced(by: off * 2), height: 1, width: vImagePixelCount(n), rowBytes: n * 2)
                        var d = vImage_Buffer(data: dst.baseAddress!, height: 1, width: vImagePixelCount(n), rowBytes: n * 4)
                        vImageConvert_Planar16FtoPlanarF(&s, &d, 0)
                    } else if hm.dataType == .float32 && contiguous {
                        dst.baseAddress!.update(from: hm.dataPointer.advanced(by: off * 4).assumingMemoryBound(to: Float.self), count: n)
                    } else {
                        for y in 0..<ShuttleNet.height {
                            for x in 0..<ShuttleNet.width {
                                dst[y * ShuttleNet.width + x] = hm[off + y * st[2] + x * st[3]].floatValue
                            }
                        }
                    }
                }
                win.append(m)
            }
            result.append(win)
        }
        ms += now() - t0
        windows += k
        if PerfTrace.on { PerfTrace.mark("tracknet.output", p1, now()) }
        return result
    }
}

/// BST-CG-AP (the released ShuttleSet weights, MIT) on Core ML: scripts/export_bst_coreml.py.
/// One clip a call (Strokes.Clip): "probs" = the softmax of the 35 classes, as strokes.bst_probs.
final class BSTModel {
    let model: MLModel
    private let pose: MLMultiArray, shuttle: MLMultiArray, pos: MLMultiArray, length: MLMultiArray

    init?() {
        guard let m = ModelCatalog.all().first(where: { $0.id.lowercased().hasPrefix("bst_") }) else { return nil }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = .cpuOnly  // small and float32: the CPU gives PyTorch's numbers
        guard let model = try? MLModel(contentsOf: m.url, configuration: cfg),
              let a = try? MLMultiArray(shape: [1, NSNumber(value: Strokes.seqLen), 2, 72], dataType: .float32),
              let b = try? MLMultiArray(shape: [1, NSNumber(value: Strokes.seqLen), 2], dataType: .float32),
              let c = try? MLMultiArray(shape: [1, NSNumber(value: Strokes.seqLen), 2, 2], dataType: .float32),
              let d = try? MLMultiArray(shape: [1], dataType: .int32) else { return nil }
        self.model = model
        pose = a; shuttle = b; pos = c; length = d
    }

    func probs(_ clip: Strokes.Clip) throws -> [Double] {
        func fill(_ arr: MLMultiArray, _ v: [Float]) {
            let p = arr.dataPointer.assumingMemoryBound(to: Float.self)
            for i in 0..<min(v.count, arr.count) { p[i] = v[i] }
            if v.count < arr.count { for i in v.count..<arr.count { p[i] = 0 } }
        }
        fill(pose, clip.pose); fill(shuttle, clip.shuttle); fill(pos, clip.pos)
        length.dataPointer.assumingMemoryBound(to: Int32.self)[0] = Int32(clip.length)
        let out = try model.prediction(from: MLDictionaryFeatureProvider(dictionary: ["pose": pose, "shuttle": shuttle, "pos": pos, "length": length]))
        guard let p = out.featureValue(for: "probs")?.multiArrayValue else { throw AnalysisError("击球类型模型的输出不对") }
        return (0..<p.count).map { p[$0].doubleValue }
    }
}
