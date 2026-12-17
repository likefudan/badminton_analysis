import AnalysisKit
import Foundation

/// Automatic court calibration of a recording: the iPhone's CourtAutoCalibration (the Mac node's
/// auto_calibrate_video) with FrameReader on the NDK. Moments 1 s, then 50 / 25 / 75 / 10 / 90 % of the
/// recording; 5 frames half a second apart, their median, AutoCal; stop at 85 % or keep the best.
final class CourtAutoCalibration {
    static let fractions = [0.5, 0.25, 0.75, 0.1, 0.9]
    static let goodConfidence = 85

    struct Result {
        var calibration: AutoCalibration
        var courtJSON: Data
        var timeS: Double
        var confidencePct: Int
        var preview: ByteImage
        var summary: String { "采用第 \(fmt(timeS)) 秒的画面，线条重合度 \(confidencePct)%" }
    }

    let video: String
    var stopped: () -> Bool = { false }
    init(video: String) { self.video = video }

    func run(progress: (String, Double) -> Void) throws -> Result {
        let probe = try FrameReader(path: video)
        let fps = probe.fps > 0 ? probe.fps : 30
        let frames = probe.frameCountEstimate
        let duration = Double(frames) / fps
        var times = [1.0]
        for f in Self.fractions where duration * f > 2.0 { times.append(Double(String(format: "%.1f", duration * f)) ?? duration * f) }
        let last = frames - 1
        var best: (pct: Int, res: AutoCalibration, t: Double, first: ByteImage)?
        var lastError = ""
        var forHand: (pct: Int, median: ByteImage, guess: CourtCalibration?, t: Double)?
        for (n, t) in times.enumerated() {
            if stopped() { throw CancellationError() }
            let note = best.map { "；目前最好 \($0.pct)%" } ?? ""
            progress("第 \(n + 1)/\(times.count) 次，用第 \(fmt(t)) 秒的画面\(note)", Double(n) / Double(times.count))
            let idx = min(Int(t * fps), last)
            let wanted = (0..<5).map { idx + Int((Double($0) * 0.5 * fps).rounded(.toNearestOrEven)) }.filter { $0 <= last }
            let images = try readFrames(wanted, fps: fps)
            if images.isEmpty { lastError = "读不到第 \(fmt(t)) 秒的画面"; continue }
            let med = AutoCalImage.medianFrame(images)
            do {
                let res = try AutoCal.calibrate(med)
                let pct = Int((res.confidence * 100).rounded(.toNearestOrEven))
                if best == nil || pct > best!.pct { best = (pct, res, t, images[0]) }
                if pct >= Self.goodConfidence { break }
            } catch {
                lastError = "自动标定失败：\(String(describing: error))"
                let near = (error as? AutoCalibrationError)?.result
                let pct = near.map { Int(($0.confidence * 100).rounded(.toNearestOrEven)) } ?? -1
                if forHand == nil || pct > forHand!.pct { forHand = (pct, med, near?.calib, t) }
            }
        }
        guard let best else {
            if let h = forHand {
                throw ManualCourtNeeded(message: "自动标定球场失败（试了录像里的 \(times.count) 个时刻）。\(lastError)", frame: h.median, guess: h.guess, timeS: h.t)
            }
            throw BridgeError("自动标定球场失败（试了录像里的 \(times.count) 个时刻）。\(lastError)\n请确认整片球场（四条边线和两条底线）都在画面里。")
        }
        let json = Data(best.res.calib.jsonValue().serialized(indent: 2).utf8)
        return Result(calibration: best.res, courtJSON: json, timeS: best.t, confidencePct: best.pct, preview: Self.preview(best.first, best.res.calib))
    }

    /// The frames with these indices (presentation time x fps, rounded), upright BGR.
    private func readFrames(_ wanted: [Int], fps: Double) throws -> [ByteImage] {
        guard let first = wanted.first else { return [] }
        let reader = try FrameReader(path: video, startS: max(0, (Double(first) - 2) / fps))
        var out: [ByteImage] = []
        var k = 0
        while k < wanted.count, let (_, f) = try reader.next() {
            let n = Int((f.pts * fps).rounded())
            if n < wanted[k] { continue }
            let img = f.byteImage
            while k < wanted.count && n >= wanted[k] { out.append(img); k += 1 }
        }
        return out
    }

    /// The frame with the calibrated court lines in green (as `calibrate --auto` saves its preview).
    static func preview(_ img: ByteImage, _ calib: CourtCalibration) -> ByteImage {
        var out = img
        let w = max(2, Double(img.width) / 960)
        for (a, b) in Court.lines() {
            for s in 0..<24 {
                let p = calib.toImage(a + (b - a) * (Double(s) / 24)), q = calib.toImage(a + (b - a) * (Double(s + 1) / 24))
                RawPicture.line(&out, p, q, width: w, bgr: (0, 255, 0))
            }
        }
        return out
    }
}

/// Automatic calibration found no court: the person places the markers by hand on this picture.
struct ManualCourtNeeded: Error {
    var message: String
    var frame: ByteImage
    var guess: CourtCalibration?
    var timeS: Double
}

/// Court calibration by hand (the iPhone's ManualCourt): court.manual.bgr (the picture, for Swift),
/// court.manual.png (the same, for the app's page), court.guess.json (where the near miss put the markers),
/// court.manual.txt (the note once placed).
enum ManualCourt {
    static func prepare(dir: URL, _ need: ManualCourtNeeded) throws {
        try RawPicture.save(need.frame, to: dir.appendingPathComponent("court.manual.bgr"))
        try RawPicture.write(need.frame, to: dir.appendingPathComponent("court.manual.png"))
        let pts = need.guess.map(ManualCal.guess) ?? []
        let doc = JSON.object([("time_s", .double(need.timeS)), ("message", .string(need.message)),
                               ("points", .array(pts.map { .array([.string($0.0), .double($0.1.x), .double($0.1.y)]) }))])
        try Data(doc.serialized(indent: nil).utf8).write(to: dir.appendingPathComponent("court.guess.json"))
    }

    static func note(dir: URL) -> String? { try? String(contentsOf: dir.appendingPathComponent("court.manual.txt"), encoding: .utf8) }

    /// The court from the placed points, written where the analysis looks for it.
    static func save(dir: URL, stem: String, points: [(String, Point)]) throws -> CourtCalibration {
        let bgr = try RawPicture.read(dir.appendingPathComponent("court.manual.bgr"))
        let ordered = Court.markers.compactMap { m in points.first { $0.0 == m.0 } }
        let calib = try ManualCal.calibrate(bgr, points: ordered)
        try Data(calib.jsonValue().serialized(indent: 2).utf8).write(to: dir.appendingPathComponent("\(stem).court.json"))
        try RawPicture.write(CourtAutoCalibration.preview(bgr, calib), to: dir.appendingPathComponent("\(stem).court.png"))
        var line = "手动标定，\(ordered.count) 个点，平均误差 \(String(format: "%.1f", calib.reprojectionErrorPx)) 像素"
        if let l = calib.lens { line += String(format: "，镜头 k1=%.4f", l.k1) }
        try line.write(to: dir.appendingPathComponent("court.manual.txt"), atomically: true, encoding: .utf8)
        return calib
    }
}

func fmt(_ t: Double) -> String { t == t.rounded() ? String(Int(t)) : String(format: "%.1f", t) }
