import Accelerate
import AnalysisKit
import AVFoundation
import CoreGraphics
import CoreVideo
import UIKit
import VideoToolbox

/// The rally videos on the phone, as the Mac's `badminton cut` (cut.py) makes them with ffmpeg and the
/// node re-encodes them for the web (node.web_video):
///
/// * `rallies.mp4`: the whole match with only the rallies left (the rallies of the points table, each padded 2 s before and 2 s after;
///   clips less than 1 s apart are joined);
/// * `longest.mp4`: the longest three rallies;
/// * "回合 3/20 · 12 秒" on a dark pill in the top-left corner while that rally plays;
/// * H.264 at most 1080 lines high, 6 Mbit/s, AAC 128 kbit/s stereo, SDR BT.709, moov atom first.
///
/// Decoding, scaling and encoding use the phone's media engines (AVAssetReader, VTPixelTransferSession,
/// AVAssetWriter); the label is drawn on the CPU, so nothing needs the GPU (not allowed in the background).
final class RallyVideoWriter {
    static let maxHeight = 1080
    static let videoBitrate = 6_000_000
    static let audioBitrate = 128_000

    /// The whole recording kept on the phone (full.mp4, the result page's main video): 720 lines, HEVC 2 Mbit/s,
    /// about 150 MB for 10 minutes.
    static let fullHeight = 720
    static let fullBitrate = 2_000_000

    let video: URL
    /// Presentation time of frame 0: rally times (frame / fps) are counted from it.
    let firstPTS: Double
    private let stopped: () -> Bool
    private let maxHeight: Int
    private let bitrate: Int
    private let hevc: Bool

    init(video: URL, firstPTS: Double, maxHeight: Int = RallyVideoWriter.maxHeight, bitrate: Int = RallyVideoWriter.videoBitrate,
         hevc: Bool = false, stopped: @escaping () -> Bool) {
        self.video = video
        self.firstPTS = firstPTS
        self.maxHeight = maxHeight
        self.bitrate = bitrate
        self.hevc = hevc
        self.stopped = stopped
    }

    /// full.mp4: the whole recording from frame 0, so a time in the results is the same time in it. No label.
    func writeFull(durationS: Double, to out: URL, progress: @escaping (Double) -> Void) async throws {
        try await write([RallyCut.Clip(startS: 0, endS: durationS)], totalRallies: 0, to: out, progress: progress)
    }

    /// Writes the clips (times in the recording, from RallyCut.plan) to `out`, replacing it.
    /// `progress` gets 0…1 of the output's length.
    func write(_ clips: [RallyCut.Clip], totalRallies: Int, to out: URL, progress: @escaping (Double) -> Void) async throws {
        guard !clips.isEmpty else { throw AnalysisError("没有可剪的回合") }
        let asset = AVURLAsset(url: video)
        guard let vTrack = try await asset.loadTracks(withMediaType: .video).first else { throw AnalysisError("录像里没有视频轨") }
        let natural = try await vTrack.load(.naturalSize)
        let t = try await vTrack.load(.preferredTransform)
        let fps = Double(try await vTrack.load(.nominalFrameRate))
        let angle = Int((atan2(Double(t.b), Double(t.a)) * 180 / .pi).rounded())
        let rotation = ((angle % 360) + 360) % 360
        let (W, H) = rotation == 90 || rotation == 270 ? (Int(natural.height), Int(natural.width)) : (Int(natural.width), Int(natural.height))
        // ffmpeg scale=-2:'min(1080,ih)': the height capped, the width kept in proportion and even
        let outH = min(maxHeight, H) / 2 * 2
        let outW = max(2, Int((Double(W) * Double(outH) / Double(H) / 2).rounded()) * 2)
        let aTrack = await Self.decodableAudio(asset)

        let fm = FileManager.default
        let tmp = out.deletingLastPathComponent().appendingPathComponent(".writing." + out.lastPathComponent)
        try? fm.removeItem(at: tmp)
        let writer = try AVAssetWriter(outputURL: tmp, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let color: [String: Any] = [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2]
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitrate,
            AVVideoMaxKeyFrameIntervalDurationKey: hevc ? 1 : 2,   // full.mp4 is scrubbed: keyframes close together
            AVVideoExpectedSourceFrameRateKey: fps > 0 ? Int(fps.rounded()) : 30,
        ]
        if !hevc { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        let vIn = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: outW, AVVideoHeightKey: outH,
            AVVideoColorPropertiesKey: color,
            AVVideoCompressionPropertiesKey: compression,
        ])
        vIn.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: vIn, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: outW, kCVPixelBufferHeightKey as String: outH,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
        ])
        writer.add(vIn)
        var aIn: AVAssetWriterInput?
        if aTrack != nil {
            let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVNumberOfChannelsKey: 2, AVSampleRateKey: 48_000,
                AVEncoderBitRateKey: Self.audioBitrate,
            ])
            a.expectsMediaDataInRealTime = false
            writer.add(a)
            aIn = a
        }
        guard writer.startWriting() else { throw writer.error ?? AnalysisError("无法写视频") }
        writer.startSession(atSourceTime: .zero)
        var finished = false
        defer { if !finished { writer.cancelWriting(); try? fm.removeItem(at: tmp) } }

        let margin = (Double(outH) * 0.03).rounded()
        let total = clips.reduce(0) { $0 + $1.durationS }
        // Video and audio are fed by two loops running side by side, each reading its own track: the
        // writer interleaves the file in chunks and holds one input back until the other has caught up
        // to the chunk's end, so one loop feeding both in time order stalls when that point lies ahead.
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                var transfer: VTPixelTransferSession?
                VTPixelTransferSessionCreate(allocator: nil, pixelTransferSessionOut: &transfer)
                defer { if let s = transfer { VTPixelTransferSessionInvalidate(s) } }
                var rotated: CVPixelBuffer?
                if rotation != 0 {
                    CVPixelBufferCreate(nil, W, H, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey as String: [:]] as CFDictionary, &rotated)
                }
                var labels: [Int: CGImage] = [:]
                var offset = 0.0            // where this clip starts in the output
                var lastVideo = -1.0
                var lastReport = Date.distantPast
                for clip in clips {
                    let start = self.firstPTS + clip.startS
                    let reader = try AVAssetReader(asset: asset)
                    reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                                   duration: CMTime(seconds: clip.durationS, preferredTimescale: 600))
                    let vOut = AVAssetReaderTrackOutput(track: vTrack, outputSettings: [
                        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                        AVVideoColorPropertiesKey: color,  // HDR tone-mapped to SDR, as FrameReader reads it
                    ])
                    vOut.alwaysCopiesSampleData = false
                    reader.add(vOut)
                    guard reader.startReading() else { throw reader.error ?? AnalysisError("无法读取录像") }
                    defer { reader.cancelReading() }
                    while let sb = vOut.copyNextSampleBuffer() {
                        if self.stopped() { throw CancellationError() }
                        try Task.checkCancellation()
                        guard let src = CMSampleBufferGetImageBuffer(sb) else { continue }
                        let local = max(0, CMSampleBufferGetPresentationTimeStamp(sb).seconds - start)
                        let outT = offset + local
                        guard outT > lastVideo + 1e-4 && local < clip.durationS else { continue }
                        try await self.waitReady(vIn, writer)
                        guard let pool = adaptor.pixelBufferPool else { throw writer.error ?? AnalysisError("写视频失败") }
                        var dst: CVPixelBuffer?
                        CVPixelBufferPoolCreatePixelBuffer(nil, pool, &dst)
                        guard let dst else { throw AnalysisError("内存不足") }
                        let upright = rotation == 0 ? src : try Self.rotate(src, into: rotated!, rotation: rotation)
                        try Self.scale(upright, into: dst, session: transfer)
                        // the label of the rally playing now: the last one whose time has come
                        if let l = clip.labels.last(where: { $0.atS - clip.startS <= local + 1e-6 }) ?? clip.labels.first {
                            if labels[l.number] == nil {
                                labels[l.number] = Self.label(L10n.lang == "zh-Hans" ? RallyCut.labelText(number: l.number, lengthS: l.lengthS, total: totalRallies)
                                                              : String(localized: "回合 \(l.number)/\(totalRallies) · \(String(format: "%.0f", l.lengthS)) 秒"),
                                                              videoHeight: outH)
                            }
                            if let img = labels[l.number] { Self.draw(img, on: dst, margin: margin) }
                        }
                        let pts = CMTime(seconds: outT, preferredTimescale: 60_000)
                        guard adaptor.append(dst, withPresentationTime: pts) else { throw writer.error ?? AnalysisError("写视频帧失败") }
                        lastVideo = outT
                        if Date().timeIntervalSince(lastReport) > 0.5 {
                            lastReport = Date()
                            progress(min(1, max(lastVideo, 0) / max(total, 0.001)))
                        }
                    }
                    if reader.status == .failed { throw reader.error ?? AnalysisError("解码失败") }
                    offset += clip.durationS
                }
                vIn.markAsFinished()
            }
            if let aTrack, let aIn {
                group.addTask {
                    var offset = 0.0, audioEnd = 0.0
                    for clip in clips {
                        let start = self.firstPTS + clip.startS
                        let reader = try AVAssetReader(asset: asset)
                        reader.timeRange = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                                       duration: CMTime(seconds: clip.durationS, preferredTimescale: 600))
                        let aOut = AVAssetReaderTrackOutput(track: aTrack, outputSettings: Self.pcm)
                        aOut.alwaysCopiesSampleData = false
                        reader.add(aOut)
                        guard reader.startReading() else { throw reader.error ?? AnalysisError("无法读取录像") }
                        defer { reader.cancelReading() }
                        while let sb = aOut.copyNextSampleBuffer() {
                            if self.stopped() { throw CancellationError() }
                            try Task.checkCancellation()
                            let pts = CMSampleBufferGetPresentationTimeStamp(sb).seconds
                            let dur = CMSampleBufferGetDuration(sb).seconds
                            let outT = offset + (pts - start)
                            // keep the audio in order: drop what overlaps the previous clip's tail or lies outside this clip
                            guard outT >= audioEnd - 1e-3 && pts - start < clip.durationS && outT >= 0,
                                  let moved = Self.retimed(sb, by: offset - start) else { continue }
                            try await self.waitReady(aIn, writer)
                            guard aIn.append(moved) else { throw writer.error ?? AnalysisError("写声音失败") }
                            audioEnd = outT + (dur.isFinite ? dur : 0)
                        }
                        if reader.status == .failed { throw reader.error ?? AnalysisError("解码失败") }
                        offset += clip.durationS
                    }
                    aIn.markAsFinished()
                }
            }
            try await group.waitForAll()
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? AnalysisError("写视频失败") }
        finished = true
        try? fm.removeItem(at: out)
        try fm.moveItem(at: tmp, to: out)
        progress(1)
    }

    private func waitReady(_ input: AVAssetWriterInput, _ writer: AVAssetWriter) async throws {
        var waited = 0
        while !input.isReadyForMoreMediaData {
            if writer.status == .failed { throw writer.error ?? AnalysisError("写视频失败") }
            if stopped() { throw CancellationError() }
            waited += 1
            if waited > 30_000 { throw AnalysisError("写视频卡住了") }  // ~60 s
            try await Task.sleep(for: .milliseconds(2))
        }
    }

    // MARK: pieces

    private static let pcm: [String: Any] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
        AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false,
        AVNumberOfChannelsKey: 2, AVSampleRateKey: 48_000,
    ]

    /// The first audio track the phone can decode (the Mac keeps the first decodable one too: an
    /// iPhone with spatial audio adds an APAC track that is not always readable).
    private static func decodableAudio(_ asset: AVURLAsset) async -> AVAssetTrack? {
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio) else { return nil }
        for t in tracks {
            guard let r = try? AVAssetReader(asset: asset) else { continue }
            let o = AVAssetReaderTrackOutput(track: t, outputSettings: pcm)
            guard r.canAdd(o) else { continue }
            r.add(o)
            r.timeRange = CMTimeRange(start: .zero, duration: CMTime(seconds: 1, preferredTimescale: 600))
            defer { r.cancelReading() }
            if r.startReading(), o.copyNextSampleBuffer() != nil { return t }
        }
        return nil
    }

    private static func retimed(_ sb: CMSampleBuffer, by shift: Double) -> CMSampleBuffer? {
        var count: CMItemCount = 0
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: 0, arrayToFill: nil, entriesNeededOut: &count)
        var timing = [CMSampleTimingInfo](repeating: CMSampleTimingInfo(), count: max(1, count))
        CMSampleBufferGetSampleTimingInfoArray(sb, entryCount: count, arrayToFill: &timing, entriesNeededOut: &count)
        let d = CMTime(seconds: shift, preferredTimescale: 48_000)
        for i in 0..<Int(count) {
            timing[i].presentationTimeStamp = CMTimeAdd(timing[i].presentationTimeStamp, d)
            if timing[i].decodeTimeStamp.isValid { timing[i].decodeTimeStamp = CMTimeAdd(timing[i].decodeTimeStamp, d) }
        }
        var out: CMSampleBuffer?
        CMSampleBufferCreateCopyWithNewTiming(allocator: nil, sampleBuffer: sb, sampleTimingEntryCount: count,
                                              sampleTimingArray: &timing, sampleBufferOut: &out)
        return out
    }

    /// Turn the stored frame upright (a clip filmed in portrait or upside down), as FrameReader does.
    private static func rotate(_ src: CVPixelBuffer, into dst: CVPixelBuffer, rotation: Int) throws -> CVPixelBuffer {
        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }
        var s = vImage_Buffer(data: CVPixelBufferGetBaseAddress(src), height: vImagePixelCount(CVPixelBufferGetHeight(src)),
                              width: vImagePixelCount(CVPixelBufferGetWidth(src)), rowBytes: CVPixelBufferGetBytesPerRow(src))
        var d = vImage_Buffer(data: CVPixelBufferGetBaseAddress(dst), height: vImagePixelCount(CVPixelBufferGetHeight(dst)),
                              width: vImagePixelCount(CVPixelBufferGetWidth(dst)), rowBytes: CVPixelBufferGetBytesPerRow(dst))
        let turns: UInt8 = rotation == 90 ? UInt8(kRotate90DegreesClockwise) : rotation == 180 ? UInt8(kRotate180DegreesClockwise)
            : UInt8(kRotate270DegreesClockwise)
        var black: [UInt8] = [0, 0, 0, 255]
        let err = vImageRotate90_ARGB8888(&s, &d, turns, &black, vImage_Flags(kvImageNoFlags))
        if err != kvImageNoError { throw AnalysisError("旋转画面失败 \(err)") }
        return dst
    }

    /// Scale (or copy) into the encoder's buffer: the media engine's scaler, vImage when that fails.
    private static func scale(_ src: CVPixelBuffer, into dst: CVPixelBuffer, session: VTPixelTransferSession?) throws {
        if let session, VTPixelTransferSessionTransferImage(session, from: src, to: dst) == noErr { return }
        CVPixelBufferLockBaseAddress(src, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(src, .readOnly)
        }
        var s = vImage_Buffer(data: CVPixelBufferGetBaseAddress(src), height: vImagePixelCount(CVPixelBufferGetHeight(src)),
                              width: vImagePixelCount(CVPixelBufferGetWidth(src)), rowBytes: CVPixelBufferGetBytesPerRow(src))
        var d = vImage_Buffer(data: CVPixelBufferGetBaseAddress(dst), height: vImagePixelCount(CVPixelBufferGetHeight(dst)),
                              width: vImagePixelCount(CVPixelBufferGetWidth(dst)), rowBytes: CVPixelBufferGetBytesPerRow(dst))
        let err = vImageScale_ARGB8888(&s, &d, nil, vImage_Flags(kvImageNoFlags))
        if err != kvImageNoError { throw AnalysisError("缩放画面失败 \(err)") }
    }

    /// cut.render_label: white text on a translucent dark pill, font 3.5 % of the video's height.
    static func label(_ text: String, videoHeight: Int) -> CGImage? {
        let size = CGFloat(max(16, (Double(videoHeight) * 0.035).rounded()))
        let pad = (size * 0.45).rounded()
        let font = UIFont.systemFont(ofSize: size, weight: .regular)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: UIColor.white]
        let str = text as NSString
        let bounds = str.boundingRect(with: CGSize(width: 10_000, height: 10_000), options: [.usesLineFragmentOrigin], attributes: attrs, context: nil)
        let w = ceil(bounds.width) + 2 * pad, h = ceil(bounds.height) + 2 * pad
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let img = UIGraphicsImageRenderer(size: CGSize(width: w, height: h), format: format).image { _ in
            UIColor(white: 0, alpha: 150.0 / 255).setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: w, height: h), cornerRadius: pad).fill()
            str.draw(at: CGPoint(x: pad, y: pad), withAttributes: attrs)
        }
        return img.cgImage
    }

    /// The label over the frame's top-left corner.
    private static func draw(_ img: CGImage, on pb: CVPixelBuffer, margin: Double) {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb)
        guard let ctx = CGContext(data: CVPixelBufferGetBaseAddress(pb), width: w, height: h, bitsPerComponent: 8,
                                  bytesPerRow: CVPixelBufferGetBytesPerRow(pb), space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        // bitmap contexts count y from the bottom row
        ctx.draw(img, in: CGRect(x: margin, y: Double(h) - margin - Double(img.height), width: Double(img.width), height: Double(img.height)))
    }
}
