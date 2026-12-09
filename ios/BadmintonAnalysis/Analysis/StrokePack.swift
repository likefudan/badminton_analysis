import AnalysisKit
import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import UIKit

/// The website's stroke-type labelling material (stroke_pack.py, `badminton annotate-strokes`), made on
/// the phone while the video is still here:
///
///   strokes.mp4         one clip per hit, all the same length, one after another (clip k starts at
///                       k * frames / fps s, a key frame at least every clip); every player has a white
///                       box with their number, the model's hitter a yellow one, the hit's frames a red edge;
///   strokes.state.json  the clips' layout and per hit the model's type, probability, alternatives,
///                       direction and whether it needs checking.
///
/// DeviceJobs uploads them to /videos/{id}/strokes/files/ and marks the labelling ready.
enum StrokePack {
    static let beforeS = 0.8, afterS = 0.6, width = 960
    static let types = ["放网", "挡网", "杀球", "点杀", "挑球", "防守挑球", "高远球", "平高球", "平抽", "后场抽平", "吊球",
                        "过渡吊球", "推球", "扑球", "防守抽球", "勾对角", "发短球", "发长球", "未知", "不是击球"]
    static let tags = ["劈杀", "劈吊", "收吊", "搓球", "直线", "对角"]
    static let clipName = "strokes.mp4", stateName = "strokes.state.json"

    /// player_boxes(): (track id, box) of every tracked player in the skeleton sample nearest to `frame` (searchsorted left).
    static func boxes(_ data: SkeletonData, _ tracking: Tracking, frame: Int) -> [(Int, Box)] {
        guard !data.frame.isEmpty else { return [] }
        var lo = 0, hi = data.frame.count
        while lo < hi { let m = (lo + hi) / 2; if data.frame[m] < frame { lo = m + 1 } else { hi = m } }
        let row = min(max(lo, 0), data.frame.count - 1)
        return tracking.tracks.compactMap { t in
            guard row < t.detIndex.count, t.detIndex[row] >= 0, row < data.bbox.count, t.detIndex[row] < data.bbox[row].count else { return nil }
            return (t.id, data.bbox[row][t.detIndex[row]])
        }
    }

    /// Writes strokes.mp4 and strokes.state.json into `dir`; returns them, or [] without strokes.
    static func make(video: URL, strokesDoc: JSON, data: SkeletonData, tracking: Tracking, fps: Double, nFrames: Int,
                     dir: URL, filename: String, stop: () -> Bool, progress: (Double) -> Void) async throws -> [URL] {
        let strokes = (strokesDoc["strokes"]?.array ?? []).sorted { ($0["frame"]?.int ?? 0) < ($1["frame"]?.int ?? 0) }
        if strokes.isEmpty { return [] }
        let reader = try await FrameReader(url: video)
        defer { reader.cancel() }
        let W = reader.width, H = reader.height
        let before = Int((beforeS * fps).rounded(.toNearestOrEven)), after = Int((afterS * fps).rounded(.toNearestOrEven))
        let nClip = before + after + 1
        var w = min(width, W); w -= w % 2
        var h = Int((Double(H) * Double(w) / Double(W)).rounded(.toNearestOrEven)); h -= h % 2
        let s = Double(w) / Double(W)

        let clipURL = dir.appendingPathComponent(clipName)
        try? FileManager.default.removeItem(at: clipURL)
        let writer = try AVAssetWriter(outputURL: clipURL, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true  // moov first, like -movflags +faststart
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: w, AVVideoHeightKey: h,
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 2_500_000, AVVideoMaxKeyFrameIntervalKey: nClip,
                                              AVVideoAllowFrameReorderingKey: false,
                                              AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: w, kCVPixelBufferHeightKey as String: h,
        ])
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? AnalysisError("写不了击球标注视频") }
        writer.startSession(atSourceTime: .zero)

        // the small frames still needed (clips overlap when hits are close together)
        var cache: [Int: CGImage] = [:]
        var next = 0, written = 0
        let total = strokes.count * nClip
        let ctx = StrokeShots.context
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        func clipFrames(_ k: Int) -> (Int, Int) { let f = strokes[k]["frame"]?.int ?? 0; return (f - before, f + after) }

        func emit(_ k: Int) async throws {
            let st = strokes[k]
            let (f0, _) = clipFrames(k)
            var last: CGImage? = nil
            for j in 0..<nClip {
                let f = f0 + j
                let img = cache[max(0, min(f, nFrames - 1))] ?? last  // before the start or after the end: the nearest frame
                last = img
                var pb: CVPixelBuffer?
                if let pool = adaptor.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) }
                guard let pb else { continue }
                draw(into: pb, img, w: w, h: h, boxes: boxes(data, tracking, frame: max(0, f)), scale: s,
                     hitter: st["player_id"]?.int, hitFrame: abs(j - before) <= 1)
                while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 2_000_000) }
                let t = CMTime(value: CMTimeValue(written) * 1000, timescale: CMTimeScale((fps * 1000).rounded()))
                if !adaptor.append(pb, withPresentationTime: t) { throw writer.error ?? AnalysisError("写击球标注视频失败") }
                written += 1
            }
            progress(Double(written) / Double(total))
        }

        let needed = Set(strokes.indices.flatMap { k -> [Int] in let (a, b) = clipFrames(k); return Array(max(0, a)...min(max(b, 0), nFrames - 1)) })
        let end = needed.max() ?? 0
        while let (i, sb) = try reader.nextSample() {
            if stop() { writer.cancelWriting(); throw CancellationError() }
            if i > end { break }
            if needed.contains(i) {
                let frame = CIImage(cvPixelBuffer: try reader.upright(sb))
                let small = frame.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: Double(h) / Double(H),
                                                                                    kCIInputAspectRatioKey: (Double(w) / Double(W)) / (Double(h) / Double(H))])
                    .cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
                cache[i] = ctx.createCGImage(small, from: CGRect(x: 0, y: 0, width: w, height: h), format: .BGRA8, colorSpace: space)
            }
            while next < strokes.count && clipFrames(next).1 <= i {
                try await emit(next)
                next += 1
                let keepFrom = next < strokes.count ? clipFrames(next).0 : Int.max
                for key in cache.keys where key < keepFrom - 1 { cache[key] = nil }
            }
        }
        while next < strokes.count { try await emit(next); next += 1 }  // clips past the last frame
        input.markAsFinished()
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? AnalysisError("写击球标注视频失败") }

        // strokes.state.json (stroke_pack.pack)
        let sideName = [0: "near", 1: "far"]
        var players: [String: JSON] = [:]
        for t in tracking.tracks {
            players[String(t.id)] = .object([("id", .int(t.id)), ("name", .string(t.name)), ("side", sideName[t.side].map(JSON.string) ?? .null)])
        }
        for r in strokes {
            if let pid = r["player_id"], pid != .null, let key = pid.int.map(String.init), players[key] == nil {
                players[key] = .object([("id", pid), ("name", .string(r["player_name"]?.string ?? "")), ("side", r["side"] ?? .null)])
            }
        }
        let sortedPlayers = players.values.sorted {
            let a = ($0["side"]?.string ?? "", $0["id"]?.int.map(String.init) ?? ""), b = ($1["side"]?.string ?? "", $1["id"]?.int.map(String.init) ?? "")
            return a < b
        }
        let rows: [JSON] = strokes.map { r in
            .object([
                ("frame", .int(r["frame"]?.int ?? 0)), ("time_s", r["time_s"] ?? .null), ("player_id", r["player_id"] ?? .null),
                ("player_name", .string(r["player_name"]?.string ?? "")), ("side", r["side"] ?? .null), ("type", r["type"] ?? .null),
                ("group", r["group"] ?? .null), ("prob", r["prob"] ?? .null), ("needs_review", .bool(r["needs_review"]?.bool ?? false)),
                ("direction", r["attributes"]?["direction"]?["value"] ?? .null),
                ("alternatives", r["alternatives"] ?? .array([])),
            ])
        }
        let state: JSON = .object([
            ("version", .int(1)), ("tool", .string("app StrokePack")), ("tool_version", .string(Bundle.main.appVersion)),
            ("video", .object([("file", .string(filename)), ("fps", .double(fps)), ("size", .array([.int(W), .int(H)]))])),
            ("clip", .object([("fps", .double(fps)), ("frames", .int(nClip)), ("hit", .int(before)), ("size", .array([.int(w), .int(h)]))])),
            ("schema", strokesDoc["schema"] ?? .null), ("types", .array(types.map(JSON.string))), ("tags", .array(tags.map(JSON.string))),
            ("players", .array(sortedPlayers)), ("strokes", .array(rows)),
        ])
        let stateURL = dir.appendingPathComponent(stateName)
        try Data(state.serialized(indent: nil).utf8).write(to: stateURL)
        return [clipURL, stateURL]
    }

    /// The small frame with every player's box and number (the hitter yellow) and, on the hit, a red edge.
    private static func draw(into pb: CVPixelBuffer, _ img: CGImage?, w: Int, h: Int, boxes: [(Int, Box)], scale s: Double,
                             hitter: Int?, hitFrame: Bool) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        guard let cg = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                                 bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                 bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        if let img { cg.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h)) } else { cg.setFillColor(gray: 0, alpha: 1); cg.fill(CGRect(x: 0, y: 0, width: w, height: h)) }
        cg.translateBy(x: 0, y: CGFloat(h))  // y from the top, as the boxes
        cg.scaleBy(x: 1, y: -1)
        UIGraphicsPushContext(cg)
        defer { UIGraphicsPopContext() }
        let yellow = UIColor(red: 1, green: 220 / 255, blue: 0, alpha: 1), white = UIColor(white: 235 / 255, alpha: 1)
        let font = UIFont.systemFont(ofSize: 15, weight: .bold)
        for (tid, b) in boxes {
            guard b[0].isFinite else { continue }
            let hit = tid == hitter
            let r = CGRect(x: (b[0] * s).rounded() - 4, y: (b[1] * s).rounded() - 4, width: ((b[2] - b[0]) * s).rounded() + 8, height: ((b[3] - b[1]) * s).rounded() + 8)
            cg.setStrokeColor((hit ? yellow : white).cgColor)
            cg.setLineWidth(hit ? 2 : 1)
            cg.stroke(r)
            let label = "\(tid)" as NSString
            let size = label.size(withAttributes: [.font: font])
            let ty = max(size.height + 4, r.minY - 4)
            UIColor.black.setFill()
            UIRectFill(CGRect(x: r.minX, y: ty - size.height - 2, width: size.width + 6, height: size.height + 4))
            label.draw(at: CGPoint(x: r.minX + 3, y: ty - size.height), withAttributes: [.font: font, .foregroundColor: hit ? yellow : white])
        }
        if hitFrame {
            cg.setStrokeColor(UIColor(red: 230 / 255, green: 40 / 255, blue: 40 / 255, alpha: 1).cgColor)
            cg.setLineWidth(6)
            cg.stroke(CGRect(x: 3, y: 3, width: w - 6, height: h - 6))
        }
    }
}

extension Bundle {
    var appVersion: String { (infoDictionary?["CFBundleShortVersionString"] as? String) ?? "" }
}
