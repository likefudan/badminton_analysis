import AnalysisKit
import CoreGraphics
import CoreMedia
import CoreVideo
import Foundation

/// Automatic court calibration of a recording, the way the Mac node does it
/// (node.auto_calibrate_video + `badminton calibrate --auto --time T`):
///
/// * moments tried: 1 s, then 50 %, 25 %, 75 %, 10 %, 90 % of the recording (those after 2 s);
/// * at each, 5 frames half a second apart, their per-pixel median (players walk away, lines stay);
/// * AnalysisKit.AutoCal on the median; stop at the first fit of 85 % or better, else keep the
///   one with the highest confidence (in whole percent, as the node reads it from the log).
final class CourtAutoCalibration {
    static let fractions = [0.5, 0.25, 0.75, 0.1, 0.9]
    static let goodConfidence = 85
    /// SelfTest -selfTestManualCourt: treat every fit as unsure, to exercise the calibration by hand.
    static var forceManual = false

    struct Attempt {
        var timeS: Double
        var confidencePct: Int?  // nil = failed
        var message: String
        var seconds: Double
    }

    struct Result {
        var calibration: AutoCalibration
        var courtJSON: Data
        var timeS: Double
        var confidencePct: Int
        var attempts: [Attempt]
        var preview: CGImage?  // the first frame of the chosen moment with the court drawn on it
        var summary: String { String(localized: "采用第 \(fmt(timeS)) 秒的画面，线条重合度 \(confidencePct)%") }
    }

    let video: URL
    private(set) var cancelled = false
    init(video: URL) { self.video = video }
    func cancel() { cancelled = true }

    func run(progress: @escaping (String, Double) -> Void) async throws -> Result {
        let probe = try await FrameReader(url: video)
        let fps = probe.fps > 0 ? probe.fps : 30
        let frames = probe.frameCountEstimate
        probe.cancel()
        let duration = Double(frames) / fps
        var times = [1.0]
        for f in Self.fractions where duration * f > 2.0 { times.append(PyRound.round1(duration * f)) }
        let last = frames - 1
        var attempts: [Attempt] = []
        var best: (pct: Int, res: AutoCalibration, t: Double, first: ByteImage)?
        var lastError = ""
        // for placing the points by hand when nothing passes: the median picture (players walked
        // away) of the most promising moment, and the court it nearly found there
        var forHand: (pct: Int, median: ByteImage, guess: CourtCalibration?, t: Double)?
        for (n, t) in times.enumerated() {
            if cancelled { throw CancellationError() }
            let note = best.map { String(localized: "；目前最好 \($0.pct)%") } ?? ""
            progress(String(localized: "第 \(n + 1)/\(times.count) 次，用第 \(fmt(t)) 秒的画面\(note)"), Double(n) / Double(times.count))
            let t0 = Date()
            let idx = min(Int(t * fps), last)
            let wanted = (0..<5).map { idx + Int((Double($0) * 0.5 * fps).rounded(.toNearestOrEven)) }.filter { $0 <= last }
            let images = try await readFrames(wanted, fps: fps)
            if images.isEmpty { lastError = String(localized: "读不到第 \(fmt(t)) 秒的画面"); continue }
            let (outcome, med): (Swift.Result<AutoCalibration, Error>, ByteImage) = await Task.detached(priority: .userInitiated) {
                let med = AutoCalImage.medianFrame(images)
                return (Swift.Result { try AutoCal.calibrate(med) }, med)
            }.value
            let secs = Date().timeIntervalSince(t0)
            var result = outcome
            if Self.forceManual, case .success(let res) = outcome {
                result = .failure(AutoCalibrationError("（测试）当作没把握", result: res))
            }
            switch result {
            case .success(let res):
                let pct = Int((res.confidence * 100).rounded(.toNearestOrEven))
                attempts.append(Attempt(timeS: t, confidencePct: pct,
                                        message: "置信度 \(pct)%，对上 \(res.linesFound)/\(res.linesVisible) 条线，离白线 \(String(format: "%.1f", res.meanDistancePx)) 像素"
                                            + (res.calib.lens.map { String(format: "，镜头 k1=%.4f", $0.k1) } ?? ""),
                                        seconds: secs))
                if best == nil || pct > best!.pct { best = (pct, res, t, images[0]) }
                if pct >= Self.goodConfidence { break }
            case .failure(let e):
                lastError = String(localized: "自动标定失败：\(String(describing: e))")
                let near = (e as? AutoCalibrationError)?.result
                let pct = near.map { Int(($0.confidence * 100).rounded(.toNearestOrEven)) } ?? -1
                if forHand == nil || pct > forHand!.pct { forHand = (pct, med, near?.calib, t) }
                attempts.append(Attempt(timeS: t, confidencePct: nil, message: lastError, seconds: secs))
            }
            if let b = best, b.pct >= Self.goodConfidence { break }
        }
        guard let best else {
            if let h = forHand {
                throw ManualCourtNeeded(message: String(localized: "自动标定球场失败（试了录像里的 \(times.count) 个时刻）。\(lastError)"),
                                        frame: h.median, guess: h.guess, timeS: h.t)
            }
            throw AnalysisError("自动标定球场失败（试了录像里的 \(times.count) 个时刻）。\(lastError)\n请确认整片球场（四条边线和两条底线）都在画面里。")
        }
        let json = Data(best.res.calib.jsonValue().serialized(indent: 2).utf8)
        return Result(calibration: best.res, courtJSON: json, timeS: best.t, confidencePct: best.pct, attempts: attempts,
                      preview: Self.preview(best.first, best.res.calib))
    }

    /// The frames with these indices (frame number = presentation time x fps, rounded, as OpenCV
    /// counts them when it seeks), upright and in SDR, as BGR.
    private func readFrames(_ wanted: [Int], fps: Double) async throws -> [ByteImage] {
        guard let first = wanted.first else { return [] }
        let reader = try await FrameReader(url: video, startS: max(0, (Double(first) - 2) / fps))
        defer { reader.cancel() }
        var out: [ByteImage] = []
        var k = 0
        while k < wanted.count, let (_, sb) = try reader.nextSample() {
            let n = Int((CMSampleBufferGetPresentationTimeStamp(sb).seconds * fps).rounded())
            if n < wanted[k] { continue }
            let pb = try reader.upright(sb)
            CVPixelBufferLockBaseAddress(pb, .readOnly)
            let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
            let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
            let img = ByteImage(bgr: PixelImage(width: w, height: h, bytesPerRow: bpr, order: .bgra,
                                                data: UnsafeBufferPointer(start: base, count: bpr * h)))
            CVPixelBufferUnlockBaseAddress(pb, .readOnly)
            while k < wanted.count && n >= wanted[k] { out.append(img); k += 1 }
        }
        return out
    }

    /// The frame with the calibrated court lines drawn in green (as `calibrate --auto` saves its preview).
    static func preview(_ img: ByteImage, _ calib: CourtCalibration) -> CGImage? {
        let w = img.width, h = img.height
        var rgba = [UInt8](repeating: 255, count: w * h * 4)
        for i in 0..<(w * h) {
            rgba[4 * i] = img.data[3 * i + 2]; rgba[4 * i + 1] = img.data[3 * i + 1]; rgba[4 * i + 2] = img.data[3 * i]
        }
        guard let ctx = CGContext(data: &rgba, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setStrokeColor(CGColor(red: 0, green: 1, blue: 0, alpha: 1))
        ctx.setLineWidth(max(2, CGFloat(w) / 960))
        for (a, b) in Court.lines() {
            for s in 0..<24 {  // short pieces: the lines bend with a lens
                let p = calib.toImage(a + (b - a) * (Double(s) / 24)), q = calib.toImage(a + (b - a) * (Double(s + 1) / 24))
                ctx.move(to: CGPoint(x: p.x, y: p.y)); ctx.addLine(to: CGPoint(x: q.x, y: q.y))
            }
        }
        ctx.strokePath()
        return ctx.makeImage()
    }
}

/// Automatic calibration found no court: the person places the markers by hand (ManualCourtView)
/// on this picture, starting from `guess` when there is one.
struct ManualCourtNeeded: Error, LocalizedError {
    var message: String
    var frame: ByteImage
    var guess: CourtCalibration?
    var timeS: Double
    var errorDescription: String? { message }
}

private func fmt(_ t: Double) -> String { t == t.rounded() ? String(Int(t)) : String(format: "%.1f", t) }

/// Python's round(x, 1) for the attempt times.
enum PyRound {
    static func round1(_ x: Double) -> Double { Double(String(format: "%.1f", x)) ?? x }
}
