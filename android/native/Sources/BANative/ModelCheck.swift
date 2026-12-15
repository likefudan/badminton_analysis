import AnalysisKit
import Foundation

/// The model runners against the Mac (scripts/android/make_model_fixture.py): the same frames through
/// PersonRunner (AnalysisKit's pre/post-processing + LiteRT) and the same TrackNet windows through
/// TrackNetRunner, compared with onnxruntime / PyTorch float32 on the Mac.
/// arg: {"fixture": dir, "models": {"tracknet", "yolox", "pose_b1", "pose_b4": paths}, "accelerator": "cpu"|"gpu"|"npu"|"best"}
enum ModelCheck {
    static func run(_ arg: JSON) throws -> JSON {
        guard let dir = arg["fixture"]?.string, let m = arg["models"] else { throw BridgeError("modelCheck needs fixture and models") }
        let accel = arg["accelerator"]?.string ?? "cpu"
        func load(_ key: String) throws -> (LiteRTModel, Double) {
            guard let p = m[key]?.string else { throw BridgeError("no model \(key)") }
            let t0 = now()
            let model = accel == "best" ? try LiteRTModel.best(path: p)
                : try LiteRTModel(path: p, accelerator: LiteRTModel.Accelerator(rawValue: accel) ?? .cpu)
            return (model, now() - t0)
        }
        let man = try JSON.parse(String(decoding: try Data(contentsOf: URL(fileURLWithPath: "\(dir)/manifest.json")), as: UTF8.self))
        var report: [(String, JSON)] = [("accelerator", .string(accel))]

        // people
        let (det, detLoad) = try load("yolox"), (p1, _) = try load("pose_b1"), (p4, _) = try load("pose_b4")
        let people = try PersonRunner(detector: det, pose: [p1, p4])
        var maxBox = 0.0, maxKp = 0.0, maxScore = 0.0, kpOver1 = 0, kps = 0, countsSame = true
        var perFrame: [JSON] = []
        for f in man["people"]!.array! {
            let w = f["width"]!.int!, h = f["height"]!.int!
            let bytes = try Data(contentsOf: URL(fileURLWithPath: "\(dir)/\(f["file"]!.string!)"))
            let t0 = now()
            let res = try bytes.withUnsafeBytes { raw -> PoseResult in
                let img = PixelImage(width: w, height: h, bytesPerRow: w * 3, order: .bgr, data: raw.bindMemory(to: UInt8.self))
                return try people(img, roi: nil, filter: nil)
            }
            let ms = now() - t0
            let wantBoxes = f["boxes"]!.array!, wantKps = f["keypoints"]!.array!, wantScores = f["scores"]!.array!
            if wantBoxes.count != res.count { countsSame = false }
            for i in 0..<min(res.count, wantBoxes.count) {
                let wb = wantBoxes[i].array!.map { $0.double! }
                for c in 0..<4 { maxBox = max(maxBox, abs(res.bboxes[i][c] - wb[c])) }
                for (k, kp) in res.keypoints[i].enumerated() {
                    let wk = wantKps[i].array![k].array!.map { $0.double! }
                    let d = max(abs(kp.x - wk[0]), abs(kp.y - wk[1]))
                    maxKp = max(maxKp, d); kps += 1
                    if d > 1 { kpOver1 += 1 }
                    maxScore = max(maxScore, abs(res.scores[i][k] - wantScores[i].array![k].double!))
                }
            }
            perFrame.append(.object([("people", .int(res.count)), ("want", .int(wantBoxes.count)), ("ms", .double(round1(ms)))]))
        }
        report += [
            ("people_counts_same", .bool(countsSame)), ("box_max_px", .double(round4(maxBox))),
            ("keypoint_max_px", .double(round4(maxKp))), ("keypoints_over_1px", .int(kpOver1)), ("keypoints", .int(kps)),
            ("score_max_diff", .double(round4(maxScore))), ("frames", .array(perFrame)),
            ("detector_accelerated", .bool(det.fullyAccelerated)), ("detector_load_ms", .double(round1(detLoad))),
            ("det_ms", .double(round1(people.detMs))), ("pose_ms", .double(round1(people.poseMs))), ("prep_ms", .double(round1(people.prepMs))),
        ]

        // TrackNet
        let (tn, tnLoad) = try load("tracknet")
        let runner = try TrackNetRunner(model: tn)
        let t = man["tracknet"]!
        let nWin = t["windows"]!.int!
        let pics = try Data(contentsOf: URL(fileURLWithPath: "\(dir)/\(t["pictures"]!.string!)"))
        let want = try Data(contentsOf: URL(fileURLWithPath: "\(dir)/\(t["heatmaps"]!.string!)"))
        let picBytes = ShuttleNet.width * ShuttleNet.height * 3
        let windows: [[[Float]]] = (0..<nWin).map { b in
            (0..<(ShuttleNet.seqLen + 1)).map { p in
                let o = (b * (ShuttleNet.seqLen + 1) + p) * picBytes
                return TrackNetRunner.picture(RGBImage(width: ShuttleNet.width, height: ShuttleNet.height, data: [UInt8](pics[o..<(o + picBytes)])))
            }
        }
        var outs: [[[Float]]] = []
        var i = 0
        while i < nWin { outs += try runner.run(Array(windows[i..<min(i + runner.batch, nWin)])); i += runner.batch }
        var maxHm: Float = 0, flipped = 0, above = 0, peakSame = 0, peaks = 0
        let n = TrackNetRunner.planeSize
        want.withUnsafeBytes { raw in
            let w = raw.bindMemory(to: UInt16.self)
            for b in 0..<nWin {
                for j in 0..<ShuttleNet.seqLen {
                    let got = outs[b][j], off = (b * ShuttleNet.seqLen + j) * n
                    var gBest = (Float(-1), 0), wBest = (Float(-1), 0)
                    for q in 0..<n {
                        let wv = Float(Float16(bitPattern: w[off + q]))
                        maxHm = max(maxHm, abs(got[q] - wv))
                        if (got[q] > 0.5) != (wv > 0.5) { flipped += 1 }
                        if wv > 0.5 { above += 1 }
                        if got[q] > gBest.0 { gBest = (got[q], q) }
                        if wv > wBest.0 { wBest = (wv, q) }
                    }
                    if wBest.0 > 0.5 {
                        peaks += 1
                        let dx = abs(gBest.1 % ShuttleNet.width - wBest.1 % ShuttleNet.width), dy = abs(gBest.1 / ShuttleNet.width - wBest.1 / ShuttleNet.width)
                        if dx <= 1 && dy <= 1 { peakSame += 1 }
                    }
                }
            }
        }
        report += [
            ("tracknet_accelerated", .bool(tn.fullyAccelerated)), ("tracknet_load_ms", .double(round1(tnLoad))),
            ("tracknet_ms_per_call", .double(round1(runner.ms / Double(max(1, (nWin + runner.batch - 1) / runner.batch))))),
            ("heatmap_max_diff", .double(Double(maxHm))), ("heatmap_pixels_flipped_at_half", .int(flipped)),
            ("heatmap_pixels_above_half", .int(above)), ("ball_peaks_within_1px", .int(peakSame)), ("ball_peaks", .int(peaks)),
        ]
        return .object(report)
    }

    static func round1(_ v: Double) -> Double { (v * 10).rounded() / 10 }
    static func round4(_ v: Double) -> Double { (v * 1e4).rounded() / 1e4 }
}
