import AnalysisKit
import CNDKMedia
import Foundation
#if canImport(Android)
import Android
#endif

/// Reads a recording frame by frame as 8-bit BGR, upright, the way the iPhone's FrameReader does
/// (AVFoundation there): the NDK's MediaExtractor + MediaCodec (the phone's hardware decoder), decoded
/// into an AImageReader (YUV 4:2:0 planes whatever the decoder's own layout), then converted with the
/// recording's YCbCr matrix and range, and turned by its rotation.
///
/// Not done yet: HDR (10-bit HLG / PQ) recordings are refused; the iPhone tone-maps them to SDR.
final class FrameReader {
    let path: String
    let width: Int, height: Int  // upright
    let storedWidth: Int, storedHeight: Int
    let fps: Double
    let durationS: Double
    let rotation: Int  // degrees clockwise applied to the stored frames
    let isHDR: Bool
    private(set) var index = -1

    private let fd: Int32
    private let extractor: OpaquePointer
    private let codec: OpaquePointer
    private let reader: OpaquePointer
    private var inputDone = false, outputDone = false
    private let matrix: YUV.Matrix
    private var lookahead: Frame?

    /// One decoded frame, upright BGR.
    final class Frame {
        let width: Int, height: Int
        let pts: Double  // seconds
        var data: [UInt8]
        init(width: Int, height: Int, pts: Double, data: [UInt8]) { self.width = width; self.height = height; self.pts = pts; self.data = data }
        func withPixels<T>(_ body: (PixelImage) throws -> T) rethrows -> T {
            try data.withUnsafeBufferPointer { try body(PixelImage(width: width, height: height, bytesPerRow: width * 3, order: .bgr, data: $0)) }
        }
        var byteImage: ByteImage { withPixels { ByteImage(bgr: $0) } }
    }

    /// `startS`: start at the key frame at or before this time (the frames before it are decoded and
    /// given too; callers skip them by their time, as DeviceAnalysis does).
    init(path: String, startS: Double = 0) throws {
        self.path = path
        fd = open(path, O_RDONLY)
        guard fd >= 0 else { throw BridgeError("打不开录像 \(path)") }
        let size = lseek(fd, 0, SEEK_END)
        guard let ex = AMediaExtractor_new() else { close(fd); throw BridgeError("MediaExtractor") }
        extractor = ex
        guard AMediaExtractor_setDataSourceFd(ex, fd, 0, off64_t(size)) == AMEDIA_OK else {
            AMediaExtractor_delete(ex); close(fd); throw BridgeError("读不了这个录像文件")
        }
        var track: Int? = nil, fmt: OpaquePointer? = nil, mime = ""
        for i in 0..<AMediaExtractor_getTrackCount(ex) {
            guard let f = AMediaExtractor_getTrackFormat(ex, i) else { continue }
            var m: UnsafePointer<CChar>?
            if AMediaFormat_getString(f, AMEDIAFORMAT_KEY_MIME, &m), let m, String(cString: m).hasPrefix("video/") {
                track = Int(i); fmt = f; mime = String(cString: m); break
            }
            AMediaFormat_delete(f)
        }
        guard let track, let fmt else { AMediaExtractor_delete(ex); close(fd); throw BridgeError("录像里没有视频轨") }
        defer { AMediaFormat_delete(fmt) }
        AMediaExtractor_selectTrack(ex, size_t(track))
        func int(_ k: UnsafePointer<CChar>!) -> Int32? { var v: Int32 = 0; return AMediaFormat_getInt32(fmt, k, &v) ? v : nil }
        let w = Int(int(AMEDIAFORMAT_KEY_WIDTH) ?? 0), h = Int(int(AMEDIAFORMAT_KEY_HEIGHT) ?? 0)
        storedWidth = w; storedHeight = h
        let rot = Int(int(AMEDIAFORMAT_KEY_ROTATION) ?? 0)
        rotation = ((rot % 360) + 360) % 360
        (width, height) = rotation == 90 || rotation == 270 ? (h, w) : (w, h)
        var dur: Int64 = 0
        durationS = AMediaFormat_getInt64(fmt, AMEDIAFORMAT_KEY_DURATION, &dur) ? Double(dur) / 1e6 : 0
        var rate: Float = 0
        var fr = 0.0
        if AMediaFormat_getFloat(fmt, AMEDIAFORMAT_KEY_FRAME_RATE, &rate), rate > 0 { fr = Double(rate) }
        else if let r = int(AMEDIAFORMAT_KEY_FRAME_RATE), r > 0 { fr = Double(r) }
        // the average rate, frames / duration (ffmpeg's avg_frame_rate, what the Mac's OpenCV reports)
        let count = FrameReader.sampleCount(ex)
        fps = durationS > 0 && count > 1 ? Double(count) / durationS : fr
        let transfer = int(AMEDIAFORMAT_KEY_COLOR_TRANSFER) ?? 0
        isHDR = transfer == 6 || transfer == 7  // COLOR_TRANSFER_ST2084 (PQ), COLOR_TRANSFER_HLG
        matrix = YUV.Matrix(standard: int(AMEDIAFORMAT_KEY_COLOR_STANDARD) ?? 0, range: int(AMEDIAFORMAT_KEY_COLOR_RANGE) ?? 0, height: h)
        if isHDR { AMediaExtractor_delete(ex); close(fd); throw BridgeError("暂时不支持 HDR 录像（安卓版还没做 HDR 转 SDR），请用 SDR 录像") }
        if startS > 0 { AMediaExtractor_seekTo(ex, Int64(startS * 1e6), AMEDIAEXTRACTOR_SEEK_PREVIOUS_SYNC) }
        else { AMediaExtractor_seekTo(ex, 0, AMEDIAEXTRACTOR_SEEK_CLOSEST_SYNC) }

        var r: OpaquePointer?
        guard AImageReader_new(Int32(w), Int32(h), Int32(AIMAGE_FORMAT_YUV_420_888.rawValue), 3, &r) == AMEDIA_OK, let r else {
            AMediaExtractor_delete(ex); close(fd); throw BridgeError("ImageReader")
        }
        reader = r
        var window: OpaquePointer?
        AImageReader_getWindow(r, &window)
        guard let c = AMediaCodec_createDecoderByType(mime) else {
            AImageReader_delete(r); AMediaExtractor_delete(ex); close(fd); throw BridgeError("这台手机解不了 \(mime) 的视频")
        }
        codec = c
        guard AMediaCodec_configure(c, fmt, window, nil, 0) == AMEDIA_OK, AMediaCodec_start(c) == AMEDIA_OK else {
            AMediaCodec_delete(c); AImageReader_delete(r); AMediaExtractor_delete(ex); close(fd); throw BridgeError("解码器启动失败")
        }
    }

    deinit {
        AMediaCodec_stop(codec)
        AMediaCodec_delete(codec)
        AImageReader_delete(reader)
        AMediaExtractor_delete(extractor)
        close(fd)
    }

    var frameCountEstimate: Int { Int((durationS * fps).rounded()) }

    /// For DecodeCheck: what the extractor gives from the start, without seeking first: [count, count with time < 0, first, last].
    static func sampleStats(path: String) -> [Double] {
        let fd = open(path, O_RDONLY); defer { close(fd) }
        guard let ex = AMediaExtractor_new() else { return [] }
        defer { AMediaExtractor_delete(ex) }
        AMediaExtractor_setDataSourceFd(ex, fd, 0, off64_t(lseek(fd, 0, SEEK_END)))
        for i in 0..<AMediaExtractor_getTrackCount(ex) {
            guard let f = AMediaExtractor_getTrackFormat(ex, i) else { continue }
            var m: UnsafePointer<CChar>?
            let video = AMediaFormat_getString(f, AMEDIAFORMAT_KEY_MIME, &m) && m.map { String(cString: $0).hasPrefix("video/") } == true
            AMediaFormat_delete(f)
            if video { AMediaExtractor_selectTrack(ex, i); break }
        }
        var n = 0.0, neg = 0.0, first = Double.nan, last = 0.0
        while true {
            let t = AMediaExtractor_getSampleTime(ex)
            if t == -1 { break }
            n += 1; if t < 0 { neg += 1 }
            if first.isNaN { first = Double(t) / 1e6 }
            last = Double(t) / 1e6
            if !AMediaExtractor_advance(ex) { break }
        }
        return [n, neg, first, last]
    }

    /// The number of samples (frames) of the selected track, read from where a fresh extractor starts: all of them,
    /// also those an edit list puts before time 0 (an iPhone .mov has some; seeking to 0 first lost them, and a seek
    /// from the end could find none: the count was 0 and the nominal 60 was used). Same as the Mac's avg_frame_rate
    /// and AVFoundation's nominalFrameRate. The caller seeks for decoding afterwards.
    private static func sampleCount(_ ex: OpaquePointer) -> Int {
        var n = 0
        while AMediaExtractor_getSampleTime(ex) != -1 {
            n += 1
            if !AMediaExtractor_advance(ex) { break }
        }
        return n
    }

    /// The next frame and its index, or nil at the end. A frame shown for less than half a frame
    /// interval is skipped (the iPhone's FrameReader.nextSample, as ffmpeg on the Mac).
    func next() throws -> (Int, Frame)? {
        let minGap = fps > 0 ? 0.5 / fps : 0
        while let f = try lookahead ?? decodeNext() {
            lookahead = try decodeNext()
            if let n = lookahead, minGap > 0, n.pts - f.pts < minGap { continue }
            index += 1
            return (index, f)
        }
        return nil
    }

    /// Decodes until one frame comes out (converted), or nil at the end of the stream.
    private func decodeNext() throws -> Frame? {
        while !outputDone {
            if !inputDone {
                let i = AMediaCodec_dequeueInputBuffer(codec, 2000)
                if i >= 0 {
                    var cap = 0
                    let buf = AMediaCodec_getInputBuffer(codec, Int(i), &cap)
                    let n = AMediaExtractor_readSampleData(extractor, buf, cap)
                    if n < 0 {
                        AMediaCodec_queueInputBuffer(codec, Int(i), 0, 0, 0, UInt32(AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM))
                        inputDone = true
                    } else {
                        AMediaCodec_queueInputBuffer(codec, Int(i), 0, Int(n), UInt64(max(0, AMediaExtractor_getSampleTime(extractor))), 0)
                        AMediaExtractor_advance(extractor)
                    }
                }
            }
            var info = AMediaCodecBufferInfo()
            let o = AMediaCodec_dequeueOutputBuffer(codec, &info, 2000)
            if o >= 0 {
                if info.flags & UInt32(AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) != 0 { outputDone = true }
                if info.size > 0 || info.flags & UInt32(AMEDIACODEC_BUFFER_FLAG_END_OF_STREAM) == 0 {
                    AMediaCodec_releaseOutputBuffer(codec, Int(o), true)
                    return try acquire(pts: Double(info.presentationTimeUs) / 1e6)
                }
                AMediaCodec_releaseOutputBuffer(codec, Int(o), false)
            } else if o != AMEDIACODEC_INFO_TRY_AGAIN_LATER && o != AMEDIACODEC_INFO_OUTPUT_FORMAT_CHANGED
                        && o != AMEDIACODEC_INFO_OUTPUT_BUFFERS_CHANGED {
                throw BridgeError("解码出错 \(o)")
            }
        }
        return nil
    }

    /// The frame the decoder just rendered into the reader, converted.
    private func acquire(pts: Double) throws -> Frame {
        var img: OpaquePointer?
        var waited = 0
        while true {
            let s = AImageReader_acquireNextImage(reader, &img)
            if s == AMEDIA_OK, img != nil { break }
            if s != AMEDIA_IMGREADER_NO_BUFFER_AVAILABLE { throw BridgeError("取解码画面出错 \(s.rawValue)") }
            waited += 1
            if waited > 3000 { throw BridgeError("等解码画面超时") }
            usleep(1000)
        }
        let image = img!
        defer { AImage_delete(image) }
        var planes: [(UnsafePointer<UInt8>, Int, Int)] = []  // data, row stride, pixel stride
        for p in 0..<3 {
            var data: UnsafeMutablePointer<UInt8>?
            var len: Int32 = 0, row: Int32 = 0, px: Int32 = 0
            AImage_getPlaneData(image, Int32(p), &data, &len)
            AImage_getPlaneRowStride(image, Int32(p), &row)
            AImage_getPlanePixelStride(image, Int32(p), &px)
            guard let data else { throw BridgeError("解码画面没有数据") }
            planes.append((UnsafePointer(data), Int(row), Int(px)))
        }
        var crop = AImageCropRect()
        if AImage_getCropRect(image, &crop) != AMEDIA_OK || crop.right <= crop.left {
            crop = AImageCropRect(left: 0, top: 0, right: Int32(storedWidth), bottom: Int32(storedHeight))
        }
        let w = min(storedWidth, Int(crop.right - crop.left)), h = min(storedHeight, Int(crop.bottom - crop.top))
        let (ow, oh) = rotation == 90 || rotation == 270 ? (h, w) : (w, h)
        var out = [UInt8](repeating: 0, count: ow * oh * 3)
        YUV.toBGR(y: planes[0], u: planes[1], v: planes[2], left: Int(crop.left), top: Int(crop.top), width: w, height: h,
                  matrix: matrix, rotation: rotation, into: &out)
        return Frame(width: ow, height: oh, pts: pts, data: out)
    }
}

/// YCbCr 4:2:0 -> BGR.
enum YUV {
    /// The conversion's coefficients in 1/2^14 (Kr/Kb of the standard, studio or full range).
    struct Matrix {
        let yOff: Int, yMul: Int, rV: Int, gU: Int, gV: Int, bU: Int
        /// MediaFormat COLOR_STANDARD_* (1 = BT.709, 2/4 = BT.601, 6 = BT.2020), COLOR_RANGE_* (1 = full, 2 = limited);
        /// unknown: BT.709 for HD sizes, BT.601 below, limited range (what Apple's and ffmpeg's defaults do).
        init(standard: Int32, range: Int32, height: Int) {
            let (kr, kb): (Double, Double)
            switch standard {
            case 1: (kr, kb) = (0.2126, 0.0722)
            case 2, 4, 3, 5: (kr, kb) = (0.299, 0.114)
            case 6, 7: (kr, kb) = (0.2627, 0.0593)
            default: (kr, kb) = height >= 720 ? (0.2126, 0.0722) : (0.299, 0.114)
            }
            let full = range == 1
            let ys = full ? 1.0 : 255.0 / 219.0, cs = full ? 1.0 : 255.0 / 224.0
            let kg = 1 - kr - kb
            let s = 16384.0
            yOff = full ? 0 : 16
            yMul = Int((ys * s).rounded())
            rV = Int((2 * (1 - kr) * cs * s).rounded())
            bU = Int((2 * (1 - kb) * cs * s).rounded())
            gU = Int((2 * (1 - kb) * kb / kg * cs * s).rounded())
            gV = Int((2 * (1 - kr) * kr / kg * cs * s).rounded())
        }
    }

    @inline(__always) static func clamp(_ v: Int) -> UInt8 { UInt8(truncatingIfNeeded: v < 0 ? 0 : (v > 255 ? 255 : v)) }

    static func toBGR(y: (UnsafePointer<UInt8>, Int, Int), u: (UnsafePointer<UInt8>, Int, Int), v: (UnsafePointer<UInt8>, Int, Int),
                      left: Int, top: Int, width w: Int, height h: Int, matrix m: Matrix, rotation: Int, into out: inout [UInt8]) {
        let (ow, oh) = rotation == 90 || rotation == 270 ? (h, w) : (w, h)
        let half = 1 << 13
        out.withUnsafeMutableBufferPointer { o in
            let op = o.baseAddress!
            for r in 0..<h {
                let yr = y.0 + (top + r) * y.1 + left * y.2
                let cr = (top + r) / 2
                let ur = u.0 + cr * u.1, vr = v.0 + cr * v.1
                // where pixel (c, r) of the stored frame lands: start and step in the output
                var at: Int, step: Int
                switch rotation {
                case 90: at = (0 * ow + (ow - 1 - r)) * 3; step = ow * 3          // (x, y) -> (h-1-y, x)
                case 180: at = ((oh - 1 - r) * ow + (ow - 1)) * 3; step = -3     // -> (w-1-x, h-1-y)
                case 270: at = ((oh - 1) * ow + r) * 3; step = -ow * 3            // -> (y, w-1-x)
                default: at = r * ow * 3; step = 3
                }
                for c in 0..<w {
                    let cc = (left + c) / 2
                    let yy = (Int(yr[c * y.2]) - m.yOff) * m.yMul
                    let uu = Int(ur[cc * u.2]) - 128, vv = Int(vr[cc * v.2]) - 128
                    op[at] = clamp((yy + m.bU * uu + half) >> 14)
                    op[at + 1] = clamp((yy - m.gU * uu - m.gV * vv + half) >> 14)
                    op[at + 2] = clamp((yy + m.rV * vv + half) >> 14)
                    at += step
                }
            }
        }
    }
}
