// What happens around TrackNetV3 for every frame (shuttle.py): the picture shrunk to the
// model's 512x288 exactly as on the Mac (OpenCV area averaging, then Pillow's bicubic), the
// median background, the sliding-window average of the 8-frame heatmaps, and the heatmap
// peaks that shuttle_tracks.swift chooses from. The model itself runs in the app (Core ML).
import Foundation

public enum ShuttleNet {
    public static let height = 288, width = 512
    public static let seqLen = 8  // TrackNet window
    public static let medianSamples = 300
    public static let weakMin: Float = 0.05
    public static let weakPeaks = 6
    public static let candidateThr: Float = 0.3

    /// 1, 2, ..., n/2, n/2, ..., 2, 1 normalised (ensemble_weight).
    public static func ensembleWeight(_ n: Int) -> [Double] {
        var w = [Double](repeating: 1, count: n)
        for i in 0..<Int((Double(n) / 2).rounded(.up)) { w[i] = Double(i + 1); w[n - i - 1] = Double(i + 1) }
        let s = w.reduce(0, +)
        return w.map { $0 / s }
    }
}

/// An 8-bit RGB picture, row-major, 3 bytes per pixel.
public struct RGBImage: Equatable {
    public var width: Int, height: Int
    public var data: [UInt8]
    public init(width: Int, height: Int, data: [UInt8]) {
        precondition(data.count == width * height * 3)
        self.width = width; self.height = height; self.data = data
    }

    /// Part (x0, y0, x1, y1) of the picture.
    public func crop(_ r: (Int, Int, Int, Int)) -> RGBImage {
        let (x0, y0, x1, y1) = r
        var out = [UInt8](repeating: 0, count: (x1 - x0) * (y1 - y0) * 3)
        var k = 0
        for y in y0..<y1 {
            let base = (y * width + x0) * 3
            for i in 0..<(x1 - x0) * 3 { out[k] = data[base + i]; k += 1 }
        }
        return RGBImage(width: x1 - x0, height: y1 - y0, data: out)
    }

    /// cv2.resize(..., (width / k, height / k), INTER_AREA). When both sides divide by k, OpenCV
    /// averages k x k blocks (sum * float(1 / k^2), round half to even); otherwise its generic
    /// area resampling with float weights (resizeAreaFast vs ResizeArea_Invoker in resize.cpp).
    public func shrinkArea(_ k: Int) -> RGBImage {
        let w = width / k, h = height / k
        if width % k != 0 || height % k != 0 { return resizeArea(w, h) }
        var out = [UInt8](repeating: 0, count: w * h * 3)
        let scale = Float(1) / Float(k * k)
        if k == 2 {  // OpenCV's 2x2 path: (a + b + c + d + 2) >> 2
            for y in 0..<h { for x in 0..<w { for c in 0..<3 {
                let a = (2 * y * width + 2 * x) * 3 + c
                let s = Int(data[a]) + Int(data[a + 3]) + Int(data[a + width * 3]) + Int(data[a + width * 3 + 3])
                out[(y * w + x) * 3 + c] = UInt8((s + 2) >> 2)
            } } }
            return RGBImage(width: w, height: h, data: out)
        }
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<3 {
                    var s = 0
                    for dy in 0..<k {
                        let row = ((y * k + dy) * width + x * k) * 3 + c
                        for dx in 0..<k { s += Int(data[row + dx * 3]) }
                    }
                    let v = (Float(s) * scale).rounded(.toNearestOrEven)
                    out[(y * w + x) * 3 + c] = UInt8(max(0, min(255, v)))
                }
            }
        }
        return RGBImage(width: w, height: h, data: out)
    }

    /// computeResizeAreaTab: (destination index, source index, weight) along one axis.
    static func areaTab(_ ssize: Int, _ dsize: Int, _ scale: Double) -> [(Int, Int, Float)] {
        var tab: [(Int, Int, Float)] = []
        for dx in 0..<dsize {
            let fsx1 = Double(dx) * scale, fsx2 = fsx1 + scale
            let cellWidth = min(scale, Double(ssize) - fsx1)
            var sx1 = Int(fsx1.rounded(.up))
            var sx2 = Int(fsx2.rounded(.down))
            sx2 = min(sx2, ssize - 1)
            sx1 = min(sx1, sx2)
            if Double(sx1) - fsx1 > 1e-3 { tab.append((dx, sx1 - 1, Float((Double(sx1) - fsx1) / cellWidth))) }
            if sx1 < sx2 { for sx in sx1..<sx2 { tab.append((dx, sx, Float(1.0 / cellWidth))) } }
            if fsx2 - Double(sx2) > 1e-3 {
                tab.append((dx, sx2, Float(min(min(fsx2 - Double(sx2), 1.0), cellWidth) / cellWidth)))
            }
        }
        return tab
    }

    /// OpenCV's generic INTER_AREA (ResizeArea_Invoker) for 8-bit, 3 channels.
    public func resizeArea(_ outW: Int, _ outH: Int) -> RGBImage {
        let scaleX = 1.0 / (Double(outW) / Double(width)), scaleY = 1.0 / (Double(outH) / Double(height))
        let xtab = RGBImage.areaTab(width, outW, scaleX), ytab = RGBImage.areaTab(height, outH, scaleY)
        let n = outW * 3
        var out = [UInt8](repeating: 0, count: outH * n)
        var buf = [Float](repeating: 0, count: n), sum = [Float](repeating: 0, count: n)
        @inline(__always) func store(_ row: Int) {
            for i in 0..<n {
                let v = sum[i].rounded(.toNearestOrEven)
                out[row * n + i] = UInt8(max(0, min(255, v)))
            }
        }
        var prevDy = ytab.first?.0 ?? 0
        for (dy, sy, beta) in ytab {
            for i in 0..<n { buf[i] = 0 }
            let row = sy * width * 3
            for (dx, sx, alpha) in xtab {
                let d = dx * 3, s = row + sx * 3
                buf[d] = buf[d] + Float(data[s]) * alpha
                buf[d + 1] = buf[d + 1] + Float(data[s + 1]) * alpha
                buf[d + 2] = buf[d + 2] + Float(data[s + 2]) * alpha
            }
            if dy != prevDy {
                store(prevDy)
                for i in 0..<n { sum[i] = beta * buf[i] }
                prevDy = dy
            } else {
                for i in 0..<n { sum[i] = sum[i] + beta * buf[i] }
            }
        }
        store(prevDy)
        return RGBImage(width: outW, height: outH, data: out)
    }

    /// Pillow's Image.resize(size, BICUBIC) for an RGB picture (libImaging/Resample.c): separable,
    /// support widened by the shrink factor, 22-bit fixed-point coefficients. Like Pillow, the
    /// vertical pass comes first when the height shrinks much more than the width.
    public func resizeBicubic(_ outW: Int, _ outH: Int) -> RGBImage {
        if outW == width && outH == height { return self }
        let dh = height - outH, dw = width - outW
        if dh > 0 && dh > dw * 2 {
            return passVertical(outH).passHorizontal(outW)
        }
        return passHorizontal(outW).passVertical(outH)
    }

    func passHorizontal(_ outW: Int) -> RGBImage {
        if outW == width { return self }
        let horiz = RGBImage.pillowCoeffs(width, outW)
        var out = [UInt8](repeating: 0, count: outW * height * 3)
        for y in 0..<height {
            let row = y * width * 3
            for x in 0..<outW {
                let (xmin, k) = horiz[x]
                for c in 0..<3 {
                    var ss = Int32(1) << (RGBImage.precisionBits - 1)
                    for i in 0..<k.count { ss &+= Int32(data[row + (xmin + i) * 3 + c]) &* k[i] }
                    out[(y * outW + x) * 3 + c] = RGBImage.clip8(ss)
                }
            }
        }
        return RGBImage(width: outW, height: height, data: out)
    }

    func passVertical(_ outH: Int) -> RGBImage {
        if outH == height { return self }
        let vert = RGBImage.pillowCoeffs(height, outH)
        var out = [UInt8](repeating: 0, count: width * outH * 3)
        for y in 0..<outH {
            let (ymin, k) = vert[y]
            for x in 0..<width {
                for c in 0..<3 {
                    var ss = Int32(1) << (RGBImage.precisionBits - 1)
                    for i in 0..<k.count { ss &+= Int32(data[((ymin + i) * width + x) * 3 + c]) &* k[i] }
                    out[(y * width + x) * 3 + c] = RGBImage.clip8(ss)
                }
            }
        }
        return RGBImage(width: width, height: outH, data: out)
    }

    static let precisionBits: Int32 = 32 - 8 - 2

    @inline(__always) static func clip8(_ ss: Int32) -> UInt8 {
        let v = ss >> precisionBits
        return UInt8(max(0, min(255, v)))
    }

    static func bicubic(_ xIn: Double) -> Double {
        let a = -0.5, x = abs(xIn)
        if x < 1 { return ((a + 2) * x - (a + 3)) * x * x + 1 }
        if x < 2 { return (((x - 5) * x + 8) * x - 4) * a }
        return 0
    }

    /// precompute_coeffs + normalize_coeffs_8bpc: per output pixel (first input pixel, weights).
    static func pillowCoeffs(_ inSize: Int, _ outSize: Int) -> [(Int, [Int32])] {
        let scale = Double(inSize) / Double(outSize)
        let filterscale = max(scale, 1.0)
        let support = 2.0 * filterscale
        var out: [(Int, [Int32])] = []
        for xx in 0..<outSize {
            let center = (Double(xx) + 0.5) * scale
            let ss = 1.0 / filterscale
            var xmin = Int(center - support + 0.5)
            if xmin < 0 { xmin = 0 }
            var xmax = Int(center + support + 0.5)
            if xmax > inSize { xmax = inSize }
            xmax -= xmin
            var k = [Double](repeating: 0, count: max(0, xmax))
            var ww = 0.0
            for x in 0..<max(0, xmax) {
                let w = bicubic((Double(x + xmin) - center + 0.5) * ss)
                k[x] = w; ww += w
            }
            if ww != 0 { for x in k.indices { k[x] /= ww } }
            let fixed = k.map { v -> Int32 in
                let s = v * Double(Int32(1) << precisionBits)
                return Int32(v < 0 ? -0.5 + s : 0.5 + s)
            }
            out.append((xmin, fixed))
        }
        return out
    }

    /// shuttle._resize(method="pil"): a picture more than 4x the model's size is first shrunk by a
    /// whole factor with area averaging, then Pillow's bicubic gives 512x288.
    public func modelInput(rect: (Int, Int, Int, Int)? = nil) -> RGBImage {
        var img = rect.map { crop($0) } ?? self
        let k = min(img.width / (2 * ShuttleNet.width), img.height / (2 * ShuttleNet.height))
        if k >= 2 { img = img.shrinkArea(k) }
        return img.resizeBicubic(ShuttleNet.width, ShuttleNet.height)
    }

    /// np.median(np.stack(imgs), axis=0).astype(np.uint8)
    public static func median(_ imgs: [RGBImage]) -> RGBImage {
        precondition(!imgs.isEmpty)
        let n = imgs.count, len = imgs[0].data.count
        var out = [UInt8](repeating: 0, count: len)
        var col = [UInt8](repeating: 0, count: n)
        for i in 0..<len {
            for j in 0..<n { col[j] = imgs[j].data[i] }
            col.sort()
            out[i] = n % 2 == 1 ? col[n / 2] : UInt8((Double(col[n / 2 - 1]) + Double(col[n / 2])) / 2)
        }
        return RGBImage(width: imgs[0].width, height: imgs[0].height, data: out)
    }

    /// Which frames median_background reads: every `step`-th of `n` frames.
    public static func medianFrames(frameCount n: Int, samples: Int = ShuttleNet.medianSamples) -> [Int] {
        let step = max(1, n / samples)
        return Array(stride(from: 0, to: n, by: step))
    }
}

/// One heatmap of 288 x 512 (row-major).
public struct Heatmap {
    public var v: [Float]
    public init(_ v: [Float]) { precondition(v.count == ShuttleNet.height * ShuttleNet.width); self.v = v }
    public static let w = ShuttleNet.width, h = ShuttleNet.height

    /// weak_peaks: local maxima (no larger value within `radius` in a square) at or above `thr`,
    /// highest first (ties in reading order), at most `k`, no two closer than `radius`. Rows (x, y, peak).
    public func weakPeaks(thr: Float = ShuttleNet.weakMin, k: Int = ShuttleNet.weakPeaks, radius: Int = 3) -> [(Double, Double, Double)] {
        let w = Heatmap.w, h = Heatmap.h
        // separable max filter (cv2.dilate with a square kernel; outside the picture does not count)
        var rowMax = [Float](repeating: 0, count: v.count)
        for y in 0..<h {
            let base = y * w
            for x in 0..<w {
                var m = -Float.infinity
                for xx in max(0, x - radius)...min(w - 1, x + radius) { m = max(m, v[base + xx]) }
                rowMax[base + x] = m
            }
        }
        var cand: [(Float, Int)] = []
        for y in 0..<h {
            for x in 0..<w {
                let val = v[y * w + x]
                if val < thr { continue }
                var m = -Float.infinity
                for yy in max(0, y - radius)...min(h - 1, y + radius) { m = max(m, rowMax[yy * w + x]) }
                if val >= m { cand.append((val, y * w + x)) }
            }
        }
        cand.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
        var out: [(Double, Double, Double)] = []
        let r2 = Double(radius * radius)
        for (val, i) in cand {
            let x = Double(i % w), y = Double(i / w)
            if out.allSatisfy({ (x - $0.0) * (x - $0.0) + (y - $0.1) * (y - $0.1) > r2 }) {
                out.append((x, y, Double(val)))
                if out.count == k { break }
            }
        }
        return out
    }

    /// blob_candidates: every 8-connected blob above `thr`: (x, y, peak, area, bbox area) with x, y
    /// the centre of its bounding box, largest bounding box first.
    public func blobCandidates(thr: Float = ShuttleNet.candidateThr) -> [[Double]] {
        let w = Heatmap.w, h = Heatmap.h
        var label = [Int32](repeating: -1, count: v.count)
        var out: [(Int, [Double])] = []
        var stack: [Int] = []
        var n: Int32 = 0
        for start in 0..<v.count where v[start] > thr && label[start] < 0 {
            label[start] = n
            stack.append(start)
            var x0 = Int.max, y0 = Int.max, x1 = -1, y1 = -1, area = 0
            var peak = -Float.infinity
            while let i = stack.popLast() {
                let x = i % w, y = i / w
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                area += 1; peak = max(peak, v[i])
                for dy in -1...1 { for dx in -1...1 {
                    let xx = x + dx, yy = y + dy
                    if xx < 0 || yy < 0 || xx >= w || yy >= h { continue }
                    let j = yy * w + xx
                    if label[j] < 0 && v[j] > thr { label[j] = n; stack.append(j) }
                } }
            }
            let bw = x1 - x0 + 1, bh = y1 - y0 + 1
            out.append((Int(n), [Double(Float(Double(x0) + Double(bw) / 2)), Double(Float(Double(y0) + Double(bh) / 2)),
                                 Double(peak), Double(area), Double(bw * bh)]))
            n += 1
        }
        out.sort { $0.1[4] != $1.1[4] ? $0.1[4] > $1.1[4] : $0.0 < $1.0 }
        return out.map(\.1)
    }
}

/// Averages per-window heatmaps of a sliding window (step 1) as the reference does
/// (_WindowEnsemble): weighted where all n windows cover a frame, a plain mean for the first
/// n-1 frames, and the reference's division by n-f for the last n-1.
public final class WindowEnsemble {
    public let n: Int
    let w: [Double]
    var buf: [[[Float]]] = []  // last n window outputs (n maps each), oldest first
    var count = 0

    public init(_ n: Int = ShuttleNet.seqLen) { self.n = n; self.w = ShuttleNet.ensembleWeight(n) }

    /// Add window k's output (n maps); returns the merged map of frame k.
    public func push(_ out: [[Float]]) -> [Float] {
        buf.append(out)
        if buf.count > n { buf.removeFirst() }
        count += 1
        let k = buf.count, len = out[0].count
        var acc = [Double](repeating: 0, count: len)
        if count < n {
            for j in 0..<k { let p = buf[k - 1 - j][j]; for i in 0..<len { acc[i] += Double(p[i]) } }
            // the reference sums float32 maps and divides: float32 result
            return acc.map { Float(Float($0) / Float(count)) }
        }
        for j in 0..<k {
            let p = buf[k - 1 - j][j], wt = w[n - 1 - j]
            for i in 0..<len { acc[i] += Double(p[i]) * wt }
        }
        return acc.map { Float($0) }
    }

    /// Merged maps of the last n-1 frames once the input has ended.
    public func flush() -> [[Float]] {
        var res: [[Float]] = []
        let k = buf.count
        guard k > 0 else { return res }
        let len = buf[0][0].count
        for f in 1..<n {
            var acc = [Double](repeating: 0, count: len)
            for j in 0..<k where f + j < n { let p = buf[k - 1 - j][f + j]; for i in 0..<len { acc[i] += Double(p[i]) } }
            res.append(acc.map { Float(Float($0) / Float(n - f)) })
        }
        return res
    }
}

/// Collects what the post-processing needs per frame: feed it the merged heatmap of every
/// frame in order (TrackNet windows through WindowEnsemble), then read `peaks` / `candidates`.
public final class ShuttleFrames {
    public private(set) var peaks: [[(Double, Double, Double)]] = []  // weak_peaks per frame
    public private(set) var candidates: [[[Double]]] = []  // blob_candidates per frame
    public let keepCandidates: Bool
    let ensemble = WindowEnsemble()
    var window: [[Float]] = []  // the last 8 model inputs are the app's; here only the merged maps

    public init(keepCandidates: Bool = false) { self.keepCandidates = keepCandidates }

    /// The heatmaps of the window that starts at the next frame (8 maps of 288 x 512).
    public func addWindow(_ heatmaps: [[Float]]) { add(merged: ensemble.push(heatmaps)) }

    /// After the last window; `frames` = how many frames the video gave (fewer than 8: the
    /// app padded the one window with the last frame, as the reference does).
    public func finish(frames: Int) {
        let rest = ensemble.flush()
        for m in (frames < ShuttleNet.seqLen ? Array(rest.prefix(max(0, frames - 1))) : rest) { add(merged: m) }
        if peaks.count > frames { peaks.removeLast(peaks.count - frames); if keepCandidates { candidates.removeLast(candidates.count - frames) } }
    }

    func add(merged: [Float]) {
        let hm = Heatmap(merged)
        peaks.append(hm.weakPeaks())
        if keepCandidates { candidates.append(hm.blobCandidates()) }
    }
}

/// Rows of the shuttle file (shuttle.write_csv): Frame, Visibility, X, Y, Source.
public struct ShuttleRow: Equatable {
    public var frame: Int, visible: Int, x: Int, y: Int
    public init(_ frame: Int, _ visible: Int, _ x: Int, _ y: Int) { self.frame = frame; self.visible = visible; self.x = x; self.y = y }
}

public enum ShuttleCSV {
    /// The file `badminton shuttle` writes; `measured` per row gives the Source column.
    public static func write(_ rows: [ShuttleRow], measured: [Bool]) -> String {
        var s = "Frame,Visibility,X,Y,Source\r\n"
        for (r, m) in zip(rows, measured) {
            let src = r.visible != 0 ? (m ? Provenance.measured : Provenance.interpolated) : ""
            s += "\(r.frame),\(r.visible),\(r.x),\(r.y),\(src)\r\n"
        }
        return s
    }

    /// (N, 2) pixels per video frame, NaN where not seen (bst.read_shuttle_csv).
    public static func positions(_ rows: [ShuttleRow], frames n: Int) -> [Point] {
        var out = [Point](repeating: .nan, count: n)
        for r in rows where r.visible != 0 && r.frame >= 0 && r.frame < n { out[r.frame] = Point(Double(r.x), Double(r.y)) }
        return out
    }

    /// expand_rows: results for every `step`-th frame -> one row per video frame.
    public static func expand(_ xs: [Double], _ ys: [Double], _ vis: [Double], step: Int, frames nFrames: Int) -> [ShuttleRow] {
        var rows: [ShuttleRow] = []
        let last = (xs.count - 1) * step
        guard xs.count > 0 else { return rows }
        for f in 0..<min(nFrames, last + 1) {
            let k = f / step, r = f % step
            if r == 0 {
                rows.append(ShuttleRow(f, Int(vis[k]), Int(xs[k]), Int(ys[k])))
            } else if vis[k] != 0 && vis[k + 1] != 0 {
                let a = Double(r) / Double(step)
                rows.append(ShuttleRow(f, 1, Int(((1 - a) * xs[k] + a * xs[k + 1]).rounded(.toNearestOrEven)),
                                       Int(((1 - a) * ys[k] + a * ys[k + 1]).rounded(.toNearestOrEven))))
            } else {
                rows.append(ShuttleRow(f, 0, 0, 0))
            }
        }
        return rows
    }
}

extension RGBImage {
    /// The whole decoded frame as RGB (BGR, BGRA or RGBA in).
    public init(_ px: PixelImage) {
        var out = [UInt8](repeating: 0, count: px.width * px.height * 3)
        let step = px.step
        let (ri, gi, bi) = px.order == .rgba ? (0, 1, 2) : (2, 1, 0)
        out.withUnsafeMutableBufferPointer { o in
            for y in 0..<px.height {
                let row = y * px.bytesPerRow
                var d = y * px.width * 3
                for x in 0..<px.width {
                    let s = row + x * step
                    o[d] = px.data[s + ri]; o[d + 1] = px.data[s + gi]; o[d + 2] = px.data[s + bi]
                    d += 3
                }
            }
        }
        self.init(width: px.width, height: px.height, data: out)
    }

    /// `modelInput()` of the decoded frame, without first copying the whole (4K) frame: when the frame
    /// is shrunk by a whole factor that divides both sides, the k x k blocks are averaged straight from
    /// the frame's pixels, with the same arithmetic as `shrinkArea`. The result is identical.
    public static func modelInput(_ px: PixelImage) -> RGBImage {
        let k = min(px.width / (2 * ShuttleNet.width), px.height / (2 * ShuttleNet.height))
        guard k >= 2, px.width % k == 0, px.height % k == 0 else { return RGBImage(px).modelInput() }
        let w = px.width / k, h = px.height / k, step = px.step
        let (ri, gi, bi) = px.order == .rgba ? (0, 1, 2) : (2, 1, 0)
        var out = [UInt8](repeating: 0, count: w * h * 3)
        let scale = Float(1) / Float(k * k)
        out.withUnsafeMutableBufferPointer { o in
            let src = px.data
            for y in 0..<h {
                for x in 0..<w {
                    var sr = 0, sg = 0, sb = 0
                    for dy in 0..<k {
                        var s = (y * k + dy) * px.bytesPerRow + x * k * step
                        for _ in 0..<k {
                            sr += Int(src[s + ri]); sg += Int(src[s + gi]); sb += Int(src[s + bi])
                            s += step
                        }
                    }
                    let d = (y * w + x) * 3
                    if k == 2 {
                        o[d] = UInt8((sr + 2) >> 2); o[d + 1] = UInt8((sg + 2) >> 2); o[d + 2] = UInt8((sb + 2) >> 2)
                    } else {
                        o[d] = UInt8(max(0, min(255, (Float(sr) * scale).rounded(.toNearestOrEven))))
                        o[d + 1] = UInt8(max(0, min(255, (Float(sg) * scale).rounded(.toNearestOrEven))))
                        o[d + 2] = UInt8(max(0, min(255, (Float(sb) * scale).rounded(.toNearestOrEven))))
                    }
                }
            }
        }
        return RGBImage(width: w, height: h, data: out).resizeBicubic(ShuttleNet.width, ShuttleNet.height)
    }
}
