import AnalysisKit
import AVFoundation
import CoreImage
import CoreVideo
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Pictures of the strokes the result page comments on (逐拍分析), as the Mac's stroke_shots.py makes
/// them: for every stroke of technique.json with a note,
///   * <stem>.shot.<frame>.jpg: backswing / hit / follow-through side by side, cut around the player;
///   * <stem>.shot.<frame>.mp4: the stroke as a short silent clip (the page plays it slowed down).
/// <frame> is the hit's frame, the same number as in technique.json, so the website and the app find
/// them without an index. Frames are counted by FrameReader from the start of the recording, as in
/// the frame pass, so frame numbers and the player's box (pixels of the upright frame) match.
enum StrokeShots {
    static let stillOffsetsS = [-0.3, 0.0, 0.2]  // backswing, hit, follow-through
    static let clipS = (-0.8, 0.5)               // the clip, from the hit
    static let panelHeight = 360
    static let clipHeight = 480
    static let gap = 4
    static let maxShots = 150

    struct Pick { let frame: Int; let box: [Int] }

    /// picked(): strokes with numbers, a note and a box, by frame, at most 150.
    static func picked(_ strokes: [Technique.Stroke]) -> [Pick] {
        let rows = strokes.compactMap { s -> Pick? in
            guard s.m.ok, !(s.notes ?? []).isEmpty, let b = s.box, b.count == 4 else { return nil }
            return Pick(frame: s.frame, box: b)
        }
        return Array(rows.sorted { $0.frame < $1.frame }.prefix(maxShots))
    }

    /// crop_box(): the part of the frame around a player's joints (the racket reaches about half a body
    /// above and beside them); even sizes, inside the frame. (x, y, w, h), y from the top.
    static func cropBox(_ box: [Int], width: Int, height: Int) -> (Int, Int, Int, Int) {
        let x0 = Double(box[0]), y0 = Double(box[1]), x1 = Double(box[2]), y1 = Double(box[3])
        let bh = max(y1 - y0, 20.0)
        var top = y0 - 0.45 * bh
        let bottom = y1 + 0.1 * bh
        var ch = bottom - top
        var cw = max((x1 - x0) + 0.9 * bh, 0.8 * ch)
        let cx = (x0 + x1) / 2
        ch = min(ch, Double(height)); cw = min(cw, Double(width))
        let left = min(max(cx - cw / 2, 0), Double(width) - cw)
        top = min(max(top, 0), Double(height) - ch)
        let w = Int(cw) / 2 * 2, h = Int(ch) / 2 * 2
        return (Int(left), Int(top), max(w, 2), max(h, 2))
    }

    /// _scaled(): the width of a w x h picture scaled to `height`, even.
    static func scaledWidth(_ w: Int, _ h: Int, to height: Int) -> Int {
        if h == height { return w }
        return max(2, Int((Double(w) * Double(height) / Double(h)).rounded(.toNearestOrEven)) / 2 * 2)
    }

    /// One stroke being cut out while the frames go by.
    final class Shot {
        let pick: Pick
        let first: Int, last: Int
        let crop: (Int, Int, Int, Int)
        let clipSize: (Int, Int)
        var stillFrames: [Int]
        var stills: [Int: CGImage] = [:]
        var writer: AVAssetWriter?
        var input: AVAssetWriterInput?
        var adaptor: AVAssetWriterInputPixelBufferAdaptor?
        var frames = 0
        var sawHit = false
        let clipURL: URL, stillURL: URL

        init(_ p: Pick, fps: Double, nFrames: Int, size: (Int, Int), dir: URL, stem: String) {
            pick = p
            let first = max(0, p.frame + Int((clipS.0 * fps).rounded(.toNearestOrEven)))
            let last = min(nFrames - 1, p.frame + Int((clipS.1 * fps).rounded(.toNearestOrEven)))
            self.first = first
            self.last = last
            crop = cropBox(p.box, width: size.0, height: size.1)
            let ch = min(clipHeight, crop.3 / 2 * 2)
            clipSize = (scaledWidth(crop.2, crop.3, to: ch), ch)
            stillFrames = stillOffsetsS.map { min(max(p.frame + Int(($0 * fps).rounded(.toNearestOrEven)), first), last) }
            clipURL = dir.appendingPathComponent("\(stem).shot.\(p.frame).mp4")
            stillURL = dir.appendingPathComponent("\(stem).shot.\(p.frame).jpg")
        }
    }

    static let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull(), .cacheIntermediates: false])

    /// The crop of a frame scaled to `size`, with its origin at 0, 0.
    static func cut(_ frame: CIImage, frameHeight: Int, crop: (Int, Int, Int, Int), size: (Int, Int)) -> CIImage {
        let (x, y, w, h) = crop
        let rect = CGRect(x: x, y: frameHeight - y - h, width: w, height: h)  // Core Image counts y from the bottom
        var img = frame.cropped(to: rect).transformed(by: CGAffineTransform(translationX: -CGFloat(x), y: -rect.minY))
        if (w, h) != size {
            let sy = Double(size.1) / Double(h), sx = Double(size.0) / Double(w)
            img = img.applyingFilter("CILanczosScaleTransform", parameters: [kCIInputScaleKey: sy, kCIInputAspectRatioKey: sx / sy])
        }
        return img.cropped(to: CGRect(x: 0, y: 0, width: size.0, height: size.1))
    }

    /// Writes the pictures and clips into `dir` and returns them (picture, clip per stroke).
    static func make(video: URL, strokes: [Technique.Stroke], fps: Double, nFrames: Int, dir: URL, stem: String,
                     stop: () -> Bool, progress: (Double) -> Void) async throws -> [URL] {
        let picks = picked(strokes)
        if picks.isEmpty { return [] }
        let reader = try await FrameReader(url: video)
        defer { reader.cancel() }
        let size = (reader.width, reader.height)
        let shots = picks.map { Shot($0, fps: fps, nFrames: nFrames, size: size, dir: dir, stem: stem) }
        let end = shots.map(\.last).max() ?? 0
        var next = 0  // first shot not finished yet
        var out: [URL] = []
        while let (i, sb) = try reader.nextSample() {
            if stop() { for s in shots { s.writer?.cancelWriting() }; throw CancellationError() }
            if i > end { break }
            while next < shots.count && shots[next].last < i {
                out += await finish(shots[next])
                next += 1
            }
            let active = shots[next...].filter { $0.first <= i && i <= $0.last }
            if active.isEmpty { continue }
            if i % 30 == 0 { progress(Double(i) / Double(max(1, end))) }
            // the writers first (waiting for an encoder may suspend), then everything that touches the
            // decoded frame inside an autorelease pool: without it every 4K frame of a clip (33 MB)
            // stayed alive until the pass ended, and at ~70 frames iOS reset its media services (-11819)
            for s in active { try await ready(s) }
            try autoreleasepool {
                let frame = CIImage(cvPixelBuffer: try reader.upright(sb))
                for s in active {
                    if i == s.pick.frame { s.sawHit = true }
                    if s.stillFrames.contains(i) && s.stills[i] == nil {
                        let w = scaledWidth(s.crop.2, s.crop.3, to: panelHeight)
                        let img = cut(frame, frameHeight: size.1, crop: s.crop, size: (w, panelHeight))
                        s.stills[i] = context.createCGImage(img, from: img.extent, format: .BGRA8,
                                                            colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
                    }
                    append(s, cut(frame, frameHeight: size.1, crop: s.crop, size: s.clipSize), index: i, fps: fps)
                }
            }
        }
        while next < shots.count { out += await finish(shots[next]); next += 1 }
        return out
    }

    /// Starts the stroke's clip writer on its first frame, and waits until its encoder takes a frame.
    private static func ready(_ s: Shot) async throws {
        if s.writer == nil {
            try? FileManager.default.removeItem(at: s.clipURL)
            let w = try AVAssetWriter(outputURL: s.clipURL, fileType: .mp4)
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: s.clipSize.0, AVVideoHeightKey: s.clipSize.1,
                AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 1_500_000, AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel],
            ])
            input.expectsMediaDataInRealTime = false
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: s.clipSize.0, kCVPixelBufferHeightKey as String: s.clipSize.1,
            ])
            w.add(input)
            guard w.startWriting() else { throw w.error ?? AnalysisError("写不了击球短片") }
            w.startSession(atSourceTime: .zero)
            s.writer = w; s.input = input; s.adaptor = adaptor
        }
        guard let w = s.writer, let input = s.input, w.status == .writing else { return }
        while !input.isReadyForMoreMediaData && w.status == .writing { try await Task.sleep(nanoseconds: 2_000_000) }
    }

    /// One frame of the stroke's clip (after `ready`).
    private static func append(_ s: Shot, _ img: CIImage, index: Int, fps: Double) {
        guard let w = s.writer, let adaptor = s.adaptor, w.status == .writing else { return }
        var pb: CVPixelBuffer?
        if let pool = adaptor.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &pb) }
        guard let pb else { return }
        context.render(img, to: pb)
        let t = CMTime(value: CMTimeValue(index - s.first) * 1000, timescale: CMTimeScale((fps * 1000).rounded()))
        if adaptor.append(pb, withPresentationTime: t) { s.frames += 1 }
    }

    /// Closes one stroke: the three pictures side by side as JPEG, and the clip.
    private static func finish(_ s: Shot) async -> [URL] {
        var out: [URL] = []
        guard s.sawHit else {
            s.writer?.cancelWriting()
            try? FileManager.default.removeItem(at: s.clipURL)
            return []
        }
        let panels = s.stillFrames.compactMap { s.stills[$0] }
        if panels.count == stillOffsetsS.count,
           let strip = strip(panels), let data = jpeg(strip, width: strip.width) {
            try? data.write(to: s.stillURL)
            out.append(s.stillURL)
        }
        if let w = s.writer, let input = s.input {
            input.markAsFinished()
            await w.finishWriting()
            if w.status == .completed && s.frames > 0 { out.append(s.clipURL) } else { try? FileManager.default.removeItem(at: s.clipURL) }
        }
        s.stills = [:]
        return out
    }

    /// The panels next to each other with a white gap (np.hstack with a white column).
    static func strip(_ panels: [CGImage]) -> CGImage? {
        let width = panels.map(\.width).reduce(0, +) + gap * (panels.count - 1)
        guard let ctx = CGContext(data: nil, width: width, height: panelHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: panelHeight))
        var x = 0
        for p in panels {
            ctx.draw(p, in: CGRect(x: x, y: 0, width: p.width, height: panelHeight))
            x += p.width + gap
        }
        return ctx.makeImage()
    }
}
