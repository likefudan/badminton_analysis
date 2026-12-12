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
        return data.withUnsafeBufferPointer { p in
            RGBImage.blockAverage(p.baseAddress!, bytesPerRow: width * 3, step: 3, channels: (0, 1, 2), width: w, height: h, k: k)
        }
    }

    /// The k x k block average of OpenCV's INTER_AREA fast path (k = 2: (a + b + c + d + 2) >> 2;
    /// otherwise sum * float(1 / k^2), rounded half to even), from any 8-bit layout: `channels` = where
    /// R, G and B are in a pixel of `step` bytes. Output RGB, w x h.
    static func blockAverage(_ src: UnsafePointer<UInt8>, bytesPerRow: Int, step: Int, channels: (Int, Int, Int),
                             width w: Int, height h: Int, k: Int) -> RGBImage {
        var out = [UInt8](repeating: 0, count: w * h * 3)
        // two passes per output row, both plain loops the compiler vectorises: add the k source rows
        // byte by byte (all channels), then add k pixels of that sum per channel
        let n = w * k * step
        var rows = [Int32](repeating: 0, count: n)
        let scale = Float(1) / Float(k * k)
        let (ri, gi, bi) = channels
        out.withUnsafeMutableBufferPointer { o in
            rows.withUnsafeMutableBufferPointer { rp in
                let acc = rp.baseAddress!
                for y in 0..<h {
                    let s0 = src + y * k * bytesPerRow
                    for i in 0..<n { acc[i] = Int32(s0[i]) }
                    for dy in 1..<k {
                        let s = s0 + dy * bytesPerRow
                        for i in 0..<n { acc[i] &+= Int32(s[i]) }
                    }
                    let d = o.baseAddress! + y * w * 3
                    for x in 0..<w {
                        var r: Int32 = 0, g: Int32 = 0, b: Int32 = 0
                        var a = acc + x * k * step
                        for _ in 0..<k { r &+= a[ri]; g &+= a[gi]; b &+= a[bi]; a += step }
                        if k == 2 {
                            d[3 * x] = UInt8(truncatingIfNeeded: (r &+ 2) >> 2)
                            d[3 * x + 1] = UInt8(truncatingIfNeeded: (g &+ 2) >> 2)
                            d[3 * x + 2] = UInt8(truncatingIfNeeded: (b &+ 2) >> 2)
                        } else {
                            d[3 * x] = UInt8(max(0, min(255, (Float(r) * scale).rounded(.toNearestOrEven))))
                            d[3 * x + 1] = UInt8(max(0, min(255, (Float(g) * scale).rounded(.toNearestOrEven))))
                            d[3 * x + 2] = UInt8(max(0, min(255, (Float(b) * scale).rounded(.toNearestOrEven))))
                        }
                    }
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
        return data.withUnsafeBufferPointer { p in
            RGBImage.horizontal(p.baseAddress!, width: width, height: height, bytesPerRow: width * 3, step: 3, channels: (0, 1, 2), outW: outW)
        }
    }

    /// Pillow's horizontal pass from any 8-bit layout (see blockAverage) to RGB.
    static func horizontal(_ src: UnsafePointer<UInt8>, width: Int, height: Int, bytesPerRow: Int, step: Int,
                           channels: (Int, Int, Int), outW: Int) -> RGBImage {
        let c = FlatCoeffs(width, outW)
        var out = [UInt8](repeating: 0, count: outW * height * 3)
        let half = Int32(1) << (precisionBits - 1)
        let (ri, gi, bi) = channels
        out.withUnsafeMutableBufferPointer { o in
            c.withPointers { start, taps, kk, maxTaps in
                for y in 0..<height {
                    let row = src + y * bytesPerRow
                    var d = o.baseAddress! + y * outW * 3
                    for x in 0..<outW {
                        var s = row + start[x] * step
                        let k = kk + x * maxTaps
                        var r = half, g = half, b = half
                        for i in 0..<taps[x] {
                            let wt = k[i]
                            r &+= Int32(s[ri]) &* wt; g &+= Int32(s[gi]) &* wt; b &+= Int32(s[bi]) &* wt
                            s += step
                        }
                        d[0] = clip8(r); d[1] = clip8(g); d[2] = clip8(b)
                        d += 3
                    }
                }
            }
        }
        return RGBImage(width: outW, height: height, data: out)
    }

    func passVertical(_ outH: Int) -> RGBImage {
        if outH == height { return self }
        let c = FlatCoeffs(height, outH)
        let n = width * 3
        var out = [UInt8](repeating: 0, count: width * outH * 3)
        var acc = [Int32](repeating: 0, count: n)
        let half = Int32(1) << (RGBImage.precisionBits - 1)
        data.withUnsafeBufferPointer { sp in
            out.withUnsafeMutableBufferPointer { o in
                acc.withUnsafeMutableBufferPointer { ap in
                    c.withPointers { start, taps, kk, maxTaps in
                        let a = ap.baseAddress!
                        for y in 0..<outH {
                            for i in 0..<n { a[i] = half }
                            let k = kk + y * maxTaps
                            for t in 0..<taps[y] {
                                let s = sp.baseAddress! + (start[y] + t) * n, wt = k[t]
                                for i in 0..<n { a[i] &+= Int32(s[i]) &* wt }
                            }
                            let d = o.baseAddress! + y * n
                            for i in 0..<n { d[i] = RGBImage.clip8(a[i]) }
                        }
                    }
                }
            }
        }
        return RGBImage(width: width, height: outH, data: out)
    }

    /// pillowCoeffs laid out flat: per output pixel its first input pixel, number of taps and
    /// `maxTaps` weights (zero-padded).
    struct FlatCoeffs {
        var start: [Int], taps: [Int], weights: [Int32], maxTaps: Int
        init(_ inSize: Int, _ outSize: Int) {
            let cs = RGBImage.pillowCoeffs(inSize, outSize)
            maxTaps = max(1, cs.map { $0.1.count }.max() ?? 1)
            start = cs.map(\.0); taps = cs.map { $0.1.count }
            weights = [Int32](repeating: 0, count: cs.count * maxTaps)
            for (j, c) in cs.enumerated() { for (i, w) in c.1.enumerated() { weights[j * maxTaps + i] = w } }
        }
        func withPointers<T>(_ body: (UnsafePointer<Int>, UnsafePointer<Int>, UnsafePointer<Int32>, Int) -> T) -> T {
            start.withUnsafeBufferPointer { s in taps.withUnsafeBufferPointer { t in weights.withUnsafeBufferPointer { w in
                body(s.baseAddress!, t.baseAddress!, w.baseAddress!, maxTaps)
            } } }
        }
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

    /// np.median(np.stack(imgs), axis=0).astype(np.uint8), by counting: for each byte a histogram of the
    /// 256 values, then the (n-1)/2-th and n/2-th smallest from it. The same bytes as sorting each column
    /// (`medianSorted`), about 50 times faster; the picture is split into slices done on all cores.
    public static func median(_ imgs: [RGBImage]) -> RGBImage {
        precondition(!imgs.isEmpty)
        let n = imgs.count, len = imgs[0].data.count
        precondition(imgs.allSatisfy { $0.data.count == len })
        var out = [UInt8](repeating: 0, count: len)
        let lo = (n - 1) / 2, hi = n / 2  // the two middle ranks (the same one when n is odd)
        let slices = max(1, min(64, len / 1024))
        let cols = imgs.map(\.data)
        out.withUnsafeMutableBufferPointer { o in
            let dst = o.baseAddress!
            DispatchQueue.concurrentPerform(iterations: slices) { s in
                let a = s * len / slices, b = (s + 1) * len / slices
                var h = [Int32](repeating: 0, count: 256)
                h.withUnsafeMutableBufferPointer { hp in
                    for i in a..<b {
                        for k in 0..<256 { hp[k] = 0 }
                        for j in 0..<n { hp[Int(cols[j][i])] += 1 }
                        var c = 0, vlo = -1, vhi = 0
                        for v in 0..<256 {
                            c += Int(hp[v])
                            if vlo < 0 && c > lo { vlo = v }
                            if c > hi { vhi = v; break }
                        }
                        dst[i] = n % 2 == 1 ? UInt8(vhi) : UInt8((Double(vlo) + Double(vhi)) / 2)
                    }
                }
            }
        }
        return RGBImage(width: imgs[0].width, height: imgs[0].height, data: out)
    }

    /// The median by sorting each column (what `median` did before; kept to check it against).
    public static func medianSorted(_ imgs: [RGBImage]) -> RGBImage {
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
        // a local maximum of cv2.dilate with a square kernel (outside the picture does not count): only
        // the few pixels at or above the threshold need their neighbourhood looked at
        var cand: [(Float, Int)] = []
        v.withUnsafeBufferPointer { p in
            for y in 0..<h {
                let y0 = max(0, y - radius), y1 = min(h - 1, y + radius)
                for x in 0..<w {
                    let val = p[y * w + x]
                    if val < thr { continue }
                    let x0 = max(0, x - radius), x1 = min(w - 1, x + radius)
                    var m = -Float.infinity
                    for yy in y0...y1 { for xx in x0...x1 { m = max(m, p[yy * w + xx]) } }
                    if val >= m { cand.append((val, y * w + x)) }
                }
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
        // the same sums in the same order per value as before, through pointers (no bounds checks)
        acc.withUnsafeMutableBufferPointer { a in
            for j in 0..<k {
                buf[k - 1 - j][j].withUnsafeBufferPointer { p in
                    if count < n {
                        for i in 0..<len { a[i] += Double(p[i]) }
                    } else {
                        let wt = w[n - 1 - j]
                        for i in 0..<len { a[i] += Double(p[i]) * wt }
                    }
                }
            }
        }
        // the reference sums float32 maps and divides: float32 result
        if count < n { let c = Float(count); return acc.map { Float(Float($0) / c) } }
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
            acc.withUnsafeMutableBufferPointer { a in
                for j in 0..<k where f + j < n {
                    buf[k - 1 - j][f + j].withUnsafeBufferPointer { p in for i in 0..<len { a[i] += Double(p[i]) } }
                }
            }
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
            guard let base = px.data.baseAddress else { return }
            for y in 0..<px.height {
                var s = base + y * px.bytesPerRow
                var d = o.baseAddress! + y * px.width * 3
                for _ in 0..<px.width {
                    d[0] = s[ri]; d[1] = s[gi]; d[2] = s[bi]
                    d += 3; s += step
                }
            }
        }
        self.init(width: px.width, height: px.height, data: out)
    }

    /// `modelInput()` of the decoded frame, without first copying the whole (4K) frame: when the frame
    /// is shrunk by a whole factor that divides both sides, the k x k blocks are averaged straight from
    /// the frame's pixels (`blockAverage`, the arithmetic of `shrinkArea`); a frame that is not shrunk
    /// first (1080p and smaller) goes straight into Pillow's horizontal pass. The result is identical.
    public static func modelInput(_ px: PixelImage) -> RGBImage {
        let k = min(px.width / (2 * ShuttleNet.width), px.height / (2 * ShuttleNet.height))
        let step = px.step
        let ch = px.order == .rgba ? (0, 1, 2) : (2, 1, 0)
        let W = ShuttleNet.width, H = ShuttleNet.height
        guard let base = px.data.baseAddress else { return RGBImage(px).modelInput() }
        if k >= 2 {
            guard px.width % k == 0, px.height % k == 0 else { return RGBImage(px).modelInput() }
            return blockAverage(base, bytesPerRow: px.bytesPerRow, step: step, channels: ch,
                                width: px.width / k, height: px.height / k, k: k).resizeBicubic(W, H)
        }
        // resizeBicubic's order: vertical first when the height shrinks much more than the width
        let dh = px.height - H, dw = px.width - W
        if (dh > 0 && dh > dw * 2) || px.width == W { return RGBImage(px).modelInput() }
        return horizontal(base, width: px.width, height: px.height, bytesPerRow: px.bytesPerRow, step: step, channels: ch, outW: W)
            .passVertical(H)
    }
}

/// The steps `RGBImage.modelInput(_ px:)` takes for a frame of a given size, for running them
/// elsewhere (the app does them on the GPU) with exactly the same arithmetic: an optional k x k block
/// average (`blockTable`), then Pillow's two bicubic passes in Pillow's order (`flatCoeffs`).
/// nil for a frame that needs OpenCV's generic area resampling (a side not divisible by k).
public struct ModelInputPlan: Equatable {
    public enum Step: Equatable {
        case block(k: Int)  // w x h -> w/k x h/k
        case horizontal(outW: Int)
        case vertical(outH: Int)
    }
    public let steps: [Step]

    public init?(width: Int, height: Int) {
        var w = width, h = height
        var steps: [Step] = []
        let k = min(w / (2 * ShuttleNet.width), h / (2 * ShuttleNet.height))
        if k >= 2 {
            guard w % k == 0, h % k == 0 else { return nil }
            steps.append(.block(k: k))
            w /= k; h /= k
        }
        let outW = ShuttleNet.width, outH = ShuttleNet.height
        let dh = h - outH, dw = w - outW
        let hor: [Step] = w == outW ? [] : [.horizontal(outW: outW)]
        let ver: [Step] = h == outH ? [] : [.vertical(outH: outH)]
        if !(outW == w && outH == h) { steps += dh > 0 && dh > dw * 2 ? ver + hor : hor + ver }
        self.steps = steps
    }

    /// The steps run on the CPU (RGBImage's own passes): the same picture as `modelInput`.
    public func run(_ img: RGBImage) -> RGBImage {
        var img = img
        for s in steps {
            switch s {
            case .block(let k): img = img.shrinkArea(k)
            case .horizontal(let w): img = img.passHorizontal(w)
            case .vertical(let h): img = img.passVertical(h)
            }
        }
        return img
    }
}

extension RGBImage {
    /// Pillow's fixed-point bicubic weights for `inSize` -> `outSize`, flat: per output pixel its first
    /// input pixel and number of taps, and `maxTaps` weights (zero-padded); clip with `>> precision`.
    public static func flatCoeffs(_ inSize: Int, _ outSize: Int) -> (start: [Int32], taps: [Int32], weights: [Int32], maxTaps: Int, precision: Int32) {
        let c = FlatCoeffs(inSize, outSize)
        return (c.start.map { Int32($0) }, c.taps.map { Int32($0) }, c.weights, c.maxTaps, precisionBits)
    }

    /// The block average's result for every possible sum of a k x k block (0 ... 255 k²): the same
    /// arithmetic as `blockAverage`.
    public static func blockTable(_ k: Int) -> [UInt8] {
        let scale = Float(1) / Float(k * k)
        return (0...(255 * k * k)).map { s -> UInt8 in
            let r = Int32(s)
            if k == 2 { return UInt8(truncatingIfNeeded: (r &+ 2) >> 2) }
            return UInt8(max(0, min(255, (Float(r) * scale).rounded(.toNearestOrEven))))
        }
    }
}
