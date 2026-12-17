import AnalysisKit
import Foundation

/// FrameReader against the Mac: decodes the first frames, writes the wanted ones as raw BGR.
/// arg {"video": path, "frames": [n...], "out": dir, "start_s"?: s}
enum DecodeCheck {
    static func run(_ arg: JSON) throws -> JSON {
        guard let video = arg["video"]?.string, let out = arg["out"]?.string else { throw BridgeError("decodeCheck needs video, out") }
        let wanted = Set((arg["frames"]?.array ?? []).compactMap(\.int))
        let last = wanted.max() ?? 0
        let t0 = now()
        let r = try FrameReader(path: video, startS: arg["start_s"]?.double ?? 0)
        var pts: [JSON] = []
        while let (i, f) = try r.next() {
            if wanted.contains(i) {
                try Data(f.data).write(to: URL(fileURLWithPath: "\(out)/decoded_\(i).bgr"))
                pts.append(.object([("frame", .int(i)), ("pts", .double(f.pts))]))
            }
            if i >= last { break }
        }
        let ms = now() - t0
        return .object([("width", .int(r.width)), ("height", .int(r.height)), ("fps", .double(r.fps)), ("duration_s", .double(r.durationS)),
                        ("frames_estimate", .int(r.frameCountEstimate)), ("rotation", .int(r.rotation)), ("read", .int(r.index + 1)),
                        ("ms_per_frame", .double(ms / Double(max(1, r.index + 1)))),
                        ("samples", .array(FrameReader.sampleStats(path: video).map { .double($0) })), ("written", .array(pts))])
    }
}
