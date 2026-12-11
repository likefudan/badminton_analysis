import Accelerate
import AVFoundation
import CoreVideo

/// Reads a recording frame by frame as 8-bit BGRA, upright and in SDR, the way the Mac pipeline
/// sees it (video.read_frames on the original, or on the `badminton sdr` copy of an HDR clip):
///
/// * HDR (HLG / PQ / Dolby Vision) is tone-mapped to BT.709 SDR by AVFoundation (the Mac uses
///   ffmpeg's VideoToolbox scale_vt or zscale; the two tone curves are close, not identical).
/// * A clip filmed upside down or in portrait carries a rotation; the frames are turned the way a
///   player shows them (PR #71: video.upright_filter), so the court is the right way up.
final class FrameReader {
    let url: URL
    let width: Int, height: Int  // upright
    let fps: Double
    let durationS: Double
    let isHDR: Bool
    let rotation: Int  // degrees clockwise applied to the stored frames
    private let reader: AVAssetReader
    private let output: AVAssetReaderTrackOutput
    private var pool: CVPixelBufferPool?
    private(set) var index = -1

    /// `startS`: start decoding at this time (the frames before it are skipped by the decoder).
    init(url: URL, startS: Double = 0) async throws {
        self.url = url
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw AnalysisError("录像里没有视频轨")
        }
        let natural = try await track.load(.naturalSize)
        let t = try await track.load(.preferredTransform)
        fps = Double(try await track.load(.nominalFrameRate))
        durationS = try await asset.load(.duration).seconds
        let angle = Int((atan2(Double(t.b), Double(t.a)) * 180 / .pi).rounded())
        rotation = ((angle % 360) + 360) % 360
        let w = Int(natural.width), h = Int(natural.height)
        (width, height) = rotation == 90 || rotation == 270 ? (h, w) : (w, h)
        var hdr = false
        if let f = try await track.load(.formatDescriptions).first,
           let ext = CMFormatDescriptionGetExtensions(f) as? [CFString: Any],
           let tf = ext[kCVImageBufferTransferFunctionKey] as? String {
            hdr = tf == (kCVImageBufferTransferFunction_ITU_R_2100_HLG as String)
                || tf == (kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ as String)
        }
        isHDR = hdr
        reader = try AVAssetReader(asset: asset)
        var settings: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        // ask for BT.709 SDR: AVFoundation tone-maps HDR, and converts SDR with the BT.709 matrix
        settings[AVVideoColorPropertiesKey] = [
            AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
            AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
            AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
        ]
        output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        if startS > 0 {
            reader.timeRange = CMTimeRange(start: CMTime(seconds: startS, preferredTimescale: 600), duration: .positiveInfinity)
        }
        guard reader.startReading() else { throw reader.error ?? AnalysisError("无法读取录像") }
    }

    var frameCountEstimate: Int { Int((durationS * fps).rounded()) }

    /// The next decoded frame (stored orientation) and its index, or nil at the end.
    ///
    /// A frame shown for less than half a frame interval is skipped, as ffmpeg (the Mac) drops it: a
    /// clip cut without re-encoding (ffmpeg -c copy, a trim in Photos) starts in the middle of a GOP,
    /// and AVFoundation then gives the pre-roll frame a few milliseconds before the first real one.
    /// Without this, frame numbers counted here and frame numbers computed from the presentation
    /// time (a resumed run) are one apart.
    func nextSample() throws -> (Int, CMSampleBuffer)? {
        let minGap = fps > 0 ? 0.5 / fps : 0
        while let sb = lookahead ?? nextImageSample() {
            lookahead = nextImageSample()
            if let next = lookahead, minGap > 0,
               CMSampleBufferGetPresentationTimeStamp(next).seconds - CMSampleBufferGetPresentationTimeStamp(sb).seconds < minGap {
                continue
            }
            index += 1
            return (index, sb)
        }
        if reader.status == .failed { throw reader.error ?? AnalysisError("解码失败") }
        return nil
    }

    private var lookahead: CMSampleBuffer?

    private func nextImageSample() -> CMSampleBuffer? {
        while let sb = output.copyNextSampleBuffer() {
            if CMSampleBufferGetImageBuffer(sb) != nil { return sb }
        }
        return nil
    }

    /// The frame turned upright (the buffer itself when no turn is needed). A turned frame is a new
    /// buffer each call (from a pool), so several frames can be in flight at once (DeviceAnalysis).
    func upright(_ sb: CMSampleBuffer) throws -> CVPixelBuffer {
        guard let pb = CMSampleBufferGetImageBuffer(sb) else { throw AnalysisError("空帧") }
        if rotation == 0 { return pb }
        if pool == nil {
            let attrs: [String: Any] = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                                        kCVPixelBufferWidthKey as String: width, kCVPixelBufferHeightKey as String: height,
                                        kCVPixelBufferIOSurfacePropertiesKey as String: [:]]
            CVPixelBufferPoolCreate(nil, nil, attrs as CFDictionary, &pool)
        }
        var out: CVPixelBuffer?
        if let pool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &out) }
        guard let dst = out else { throw AnalysisError("内存不足") }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        CVPixelBufferLockBaseAddress(dst, [])
        defer {
            CVPixelBufferUnlockBaseAddress(dst, [])
            CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        }
        var s = vImage_Buffer(data: CVPixelBufferGetBaseAddress(pb), height: vImagePixelCount(CVPixelBufferGetHeight(pb)),
                              width: vImagePixelCount(CVPixelBufferGetWidth(pb)), rowBytes: CVPixelBufferGetBytesPerRow(pb))
        var d = vImage_Buffer(data: CVPixelBufferGetBaseAddress(dst), height: vImagePixelCount(height),
                              width: vImagePixelCount(width), rowBytes: CVPixelBufferGetBytesPerRow(dst))
        let turns: UInt8 = rotation == 90 ? UInt8(kRotate90DegreesClockwise) : rotation == 180 ? UInt8(kRotate180DegreesClockwise)
            : UInt8(kRotate270DegreesClockwise)
        var black: [UInt8] = [0, 0, 0, 255]
        let err = vImageRotate90_ARGB8888(&s, &d, turns, &black, vImage_Flags(kvImageNoFlags))
        if err != kvImageNoError { throw AnalysisError("旋转画面失败 \(err)") }
        return dst
    }

    func cancel() { reader.cancelReading() }
}

struct AnalysisError: LocalizedError {
    let message: String
    /// Literal messages are looked up in the string catalog (the person sees them).
    init(_ m: String.LocalizationValue) { message = String(localized: m) }
    var errorDescription: String? { message }
}
