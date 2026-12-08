// The image operations of automatic court calibration (autocal.py and lens.rectify), written
// the way OpenCV 5.0 does them so that the phone finds the same white lines as the Mac:
//
// * line mask: darkest colour channel, morphological top-hat with a square kernel (erode then
//   dilate, borders ignored), thresholds. Exact.
// * distance transform (DIST_L2, 3x3 mask: 0.955 / 1.3693 in 16-bit fixed point) and the 3x3
//   dilation that picks the ridge of the strokes. Exact.
// * probabilistic Hough transform (HoughLinesP): the same random order (cv::RNG seeded with
//   all ones), float trig table and fixed-point walk. Exact.
// * INTER_AREA downscale by an integer factor (4K -> 1920), BGR -> grey, Hanning window, phase
//   correlation (double precision here, float in OpenCV) and the per-pixel median of frames.
// * remap with bilinear interpolation for the straightened picture of an ultra-wide lens.
import Foundation

/// An 8-bit picture: BGR (3 channels) or grey (1).
public struct ByteImage {
    public var width: Int, height: Int, channels: Int
    public var data: [UInt8]

    public init(width: Int, height: Int, channels: Int, data: [UInt8]) {
        self.width = width; self.height = height; self.channels = channels; self.data = data
    }

    public init(width: Int, height: Int, channels: Int, fill: UInt8 = 0) {
        self.init(width: width, height: height, channels: channels,
                  data: [UInt8](repeating: fill, count: width * height * channels))
    }

    /// BGR copy of a camera frame.
    public init(bgr src: PixelImage) {
        self.init(width: src.width, height: src.height, channels: 3)
        let w = src.width, step = src.step, bpr = src.bytesPerRow, rgba = src.order == .rgba
        data.withUnsafeMutableBufferPointer { o in
            for y in 0..<src.height {
                var i = y * bpr, j = y * w * 3
                for _ in 0..<w {
                    o[j] = src.data[i + (rgba ? 2 : 0)]
                    o[j + 1] = src.data[i + 1]
                    o[j + 2] = src.data[i + (rgba ? 0 : 2)]
                    i += step; j += 3
                }
            }
        }
    }

    /// Run `body` with this picture as a PixelImage (BGR).
    public func withPixelImage<R>(_ body: (PixelImage) throws -> R) rethrows -> R {
        precondition(channels == 3)
        return try data.withUnsafeBufferPointer {
            try body(PixelImage(width: width, height: height, bytesPerRow: width * 3, order: .bgr, data: $0))
        }
    }
}

/// A float picture (one channel).
public struct FloatImage {
    public var width: Int, height: Int
    public var data: [Float]
    public init(width: Int, height: Int, data: [Float]) { self.width = width; self.height = height; self.data = data }
}

public enum AutoCalImage {
    // MARK: colour and size

    /// frame[..., 1:].min(axis=2): high only where both G and R are high (white and yellow lines).
    public static func minGR(_ img: ByteImage) -> ByteImage {
        precondition(img.channels == 3)
        var out = ByteImage(width: img.width, height: img.height, channels: 1)
        img.data.withUnsafeBufferPointer { s in
            out.data.withUnsafeMutableBufferPointer { o in
                for i in 0..<(img.width * img.height) { o[i] = min(s[3 * i + 1], s[3 * i + 2]) }
            }
        }
        return out
    }

    /// cv2.cvtColor(BGR2GRAY): OpenCV 5's 15-bit fixed point weights.
    public static func gray(_ img: ByteImage) -> ByteImage {
        precondition(img.channels == 3)
        var out = ByteImage(width: img.width, height: img.height, channels: 1)
        img.data.withUnsafeBufferPointer { s in
            out.data.withUnsafeMutableBufferPointer { o in
                for i in 0..<(img.width * img.height) {
                    let v = Int(s[3 * i]) * 3735 + Int(s[3 * i + 1]) * 19235 + Int(s[3 * i + 2]) * 9798
                    o[i] = UInt8((v + (1 << 14)) >> 15)
                }
            }
        }
        return out
    }

    /// cv2.resize(img, (dw, dh), interpolation=INTER_AREA). Whole-number factors (4K -> 1920)
    /// average k x k blocks as OpenCV does ((sum + 2) >> 2 for 2 x 2, rounded otherwise);
    /// other factors use area weights in double (close to, but not bit-exact with, OpenCV).
    public static func resizeArea(_ img: ByteImage, width dw: Int, height dh: Int) -> ByteImage {
        let sw = img.width, sh = img.height, cn = img.channels
        var out = ByteImage(width: dw, height: dh, channels: cn)
        let fx = Double(sw) / Double(dw), fy = Double(sh) / Double(dh)
        let kx = Int(fx.rounded()), ky = Int(fy.rounded())
        img.data.withUnsafeBufferPointer { s in
            out.data.withUnsafeMutableBufferPointer { o in
                if abs(fx - Double(kx)) < Double.ulpOfOne && abs(fy - Double(ky)) < Double.ulpOfOne && kx >= 1 && ky >= 1 {
                    let area = kx * ky
                    let scale = Float(1) / Float(area)
                    for y in 0..<dh {
                        for x in 0..<dw {
                            for c in 0..<cn {
                                var sum = 0
                                for j in 0..<ky {
                                    let row = (y * ky + j) * sw
                                    for i in 0..<kx { sum += Int(s[(row + x * kx + i) * cn + c]) }
                                }
                                let v = area == 4 ? (sum + 2) >> 2 : Int((Float(sum) * scale).rounded(.toNearestOrEven))
                                o[(y * dw + x) * cn + c] = UInt8(clamping: v)
                            }
                        }
                    }
                } else {
                    for y in 0..<dh {
                        let y0 = Double(y) * fy, y1 = y0 + fy
                        for x in 0..<dw {
                            let x0 = Double(x) * fx, x1 = x0 + fx
                            for c in 0..<cn {
                                var acc = 0.0
                                var sy = Int(y0)
                                while Double(sy) < y1 && sy < sh {
                                    let wy = min(y1, Double(sy + 1)) - max(y0, Double(sy))
                                    var sx = Int(x0)
                                    while Double(sx) < x1 && sx < sw {
                                        let wx = min(x1, Double(sx + 1)) - max(x0, Double(sx))
                                        acc += wx * wy * Double(s[(sy * sw + sx) * cn + c])
                                        sx += 1
                                    }
                                    sy += 1
                                }
                                o[(y * dw + x) * cn + c] = UInt8(clamping: Int((acc / (fx * fy)).rounded(.toNearestOrEven)))
                            }
                        }
                    }
                }
            }
        }
        return out
    }

    // MARK: morphology

    /// Minimum (erode) or maximum (dilate) over a k x k square, pixels outside ignored.
    static func rankFilter(_ img: ByteImage, _ k: Int, max useMax: Bool) -> ByteImage {
        let w = img.width, h = img.height, r = k / 2
        var tmp = [UInt8](repeating: 0, count: w * h)
        var out = ByteImage(width: w, height: h, channels: 1)
        img.data.withUnsafeBufferPointer { s in
            tmp.withUnsafeMutableBufferPointer { t in
                for y in 0..<h {
                    let row = y * w
                    for x in 0..<w {
                        var v: UInt8 = useMax ? 0 : 255
                        for i in max(0, x - r)...min(w - 1, x + r) {
                            let p = s[row + i]
                            v = useMax ? Swift.max(v, p) : Swift.min(v, p)
                        }
                        t[row + x] = v
                    }
                }
            }
        }
        tmp.withUnsafeBufferPointer { t in
            out.data.withUnsafeMutableBufferPointer { o in
                for y in 0..<h {
                    let lo = max(0, y - r), hi = min(h - 1, y + r)
                    for x in 0..<w {
                        var v: UInt8 = useMax ? 0 : 255
                        for j in lo...hi {
                            let p = t[j * w + x]
                            v = useMax ? Swift.max(v, p) : Swift.min(v, p)
                        }
                        o[y * w + x] = v
                    }
                }
            }
        }
        return out
    }

    /// cv2.morphologyEx(img, MORPH_TOPHAT, ones((k, k))): img minus its opening.
    public static func topHat(_ img: ByteImage, _ k: Int) -> ByteImage {
        let open = rankFilter(rankFilter(img, k, max: false), k, max: true)
        var out = img
        for i in out.data.indices { out.data[i] = img.data[i] &- open.data[i] }  // opening <= img
        return out
    }

    /// cv2.distanceTransform(mask, DIST_L2, 3): distance of every non-zero pixel to the nearest zero.
    public static func distanceTransform(_ mask: ByteImage) -> FloatImage {
        let w = mask.width, h = mask.height
        let HV = UInt32((Float(0.955) * 65536).rounded(.toNearestOrEven))
        let DIAG = UInt32((Float(1.3693) * 65536).rounded(.toNearestOrEven))
        let DMAX = UInt32.max - DIAG
        let step = w + 2
        var temp = [UInt32](repeating: DMAX, count: step * (h + 2))
        var out = FloatImage(width: w, height: h, data: [Float](repeating: 0, count: w * h))
        let scale = Float(1) / Float(1 << 16)
        mask.data.withUnsafeBufferPointer { s in
            temp.withUnsafeMutableBufferPointer { t in
                for i in 0..<h {
                    let cur = (i + 1) * step + 1, top = cur - step
                    var left = DMAX
                    for j in 0..<w {
                        if s[i * w + j] == 0 {
                            t[cur + j] = 0; left = 0
                        } else {
                            var m = min(t[top + j - 1] &+ DIAG, t[top + j] &+ HV)
                            m = min(m, t[top + j + 1] &+ DIAG)
                            m = min(m, left &+ HV)
                            t[cur + j] = m > DMAX ? DMAX : m
                            left = t[cur + j]
                        }
                    }
                }
                out.data.withUnsafeMutableBufferPointer { o in
                    for i in stride(from: h - 1, through: 0, by: -1) {
                        let cur = (i + 1) * step + 1, bottom = cur + step
                        var right = t[cur + w]
                        for j in stride(from: w - 1, through: 0, by: -1) {
                            var t0 = t[cur + j]
                            if t0 > HV {
                                var m = min(t[bottom + j + 1] &+ DIAG, t[bottom + j] &+ HV)
                                m = min(m, t[bottom + j - 1] &+ DIAG)
                                m = min(m, right &+ HV)
                                if m < t0 { t0 = m; t[cur + j] = t0 }
                            }
                            right = t[cur + j]
                        }
                        for j in 0..<w { o[i * w + j] = Float(t[cur + j]) * scale }
                    }
                }
            }
        }
        return out
    }

    /// autocal._centre_lines: pixels of the mask that are a local maximum of the distance
    /// transform (within 1e-3), i.e. the middle of each stroke.
    public static func centreLines(_ mask: ByteImage) -> ByteImage {
        let w = mask.width, h = mask.height
        let dist = distanceTransform(mask)
        let eps = Float(1e-3)
        var out = ByteImage(width: w, height: h, channels: 1)
        dist.data.withUnsafeBufferPointer { d in
            mask.data.withUnsafeBufferPointer { m in
                out.data.withUnsafeMutableBufferPointer { o in
                    for y in 0..<h {
                        let y0 = max(0, y - 1), y1 = min(h - 1, y + 1)
                        for x in 0..<w where m[y * w + x] != 0 {
                            var big = -Float.infinity
                            for yy in y0...y1 { for xx in max(0, x - 1)...min(w - 1, x + 1) { big = max(big, d[yy * w + xx]) } }
                            if d[y * w + x] >= big - eps { o[y * w + x] = 255 }
                        }
                    }
                }
            }
        }
        return out
    }

    // MARK: probabilistic Hough

    /// cv2.HoughLinesP(img, 1, pi/360, threshold, minLineLength, maxLineGap) -> (x0, y0, x1, y1).
    public static func houghLinesP(_ img: ByteImage, rho: Float = 1, theta thetaIn: Double = Double.pi / 360,
                                   threshold: Int, minLineLength: Double, maxLineGap: Double) -> [(Int, Int, Int, Int)] {
        let width = img.width, height = img.height
        let theta = Float(thetaIn)
        let irho = 1 / rho
        let lineLength = Int(minLineLength.rounded(.toNearestOrEven)), lineGap = Int(maxLineGap.rounded(.toNearestOrEven))
        var numangle = Int((Double.pi / Double(theta)).rounded(.down)) + 1
        if numangle > 1 && abs(Double.pi - Double(numangle - 1) * Double(theta)) < Double(theta) / 2 { numangle -= 1 }
        let numrho = Int((Float((width + height) * 2 + 1) / rho).rounded(.toNearestOrEven))
        var accum = [Int32](repeating: 0, count: numangle * numrho)
        var tab = [Float](repeating: 0, count: numangle * 2)
        for n in 0..<numangle {
            tab[2 * n] = Float(cos(Double(n) * Double(theta)) * Double(irho))
            tab[2 * n + 1] = Float(sin(Double(n) * Double(theta)) * Double(irho))
        }
        var mask = [UInt8](repeating: 0, count: width * height)
        var nz: [(Int, Int)] = []  // (x, y)
        for y in 0..<height { for x in 0..<width where img.data[y * width + x] != 0 { mask[y * width + x] = 1; nz.append((x, y)) } }
        var state: UInt64 = 0xFFFF_FFFF_FFFF_FFFF
        func next() -> UInt32 {
            state = UInt64(UInt32(truncatingIfNeeded: state)) &* 4164903690 &+ (state >> 32)
            return UInt32(truncatingIfNeeded: state)
        }
        @inline(__always) func rIndex(_ x: Int, _ y: Int, _ n: Int) -> Int {
            // OpenCV: cvRound(j * ttab[n*2] + i * ttab[n*2+1]) in float. On arm64 clang contracts it to
            // fma(j, cos, i * sin); the other two orders differ on a few segments of real recordings.
            let v = Float(x).multipliedFused(tab[2 * n], adding: Float(y) * tab[2 * n + 1])
            return Int(v.rounded(.toNearestOrEven)) + (numrho - 1) / 2
        }
        var lines: [(Int, Int, Int, Int)] = []
        let shift = 16
        var count = nz.count
        accum.withUnsafeMutableBufferPointer { acc in
            mask.withUnsafeMutableBufferPointer { m in
                while count > 0 {
                    defer { count -= 1 }
                    let idx = Int(next() % UInt32(count))
                    var maxVal = threshold - 1, maxN = 0
                    let (j, i) = nz[idx]
                    nz[idx] = nz[count - 1]
                    if m[i * width + j] == 0 { continue }
                    for n in 0..<numangle {
                        let r = n * numrho + rIndex(j, i, n)
                        acc[r] += 1
                        let val = Int(acc[r])
                        if maxVal < val { maxVal = val; maxN = n }
                    }
                    if maxVal < threshold { continue }
                    let a = -tab[maxN * 2 + 1], b = tab[maxN * 2]
                    var x0 = Int64(j), y0 = Int64(i), dx0: Int64, dy0: Int64
                    let xflag = abs(a) > abs(b)
                    if xflag {
                        dx0 = a > 0 ? 1 : -1
                        dy0 = Int64((b * Float(1 << shift) / abs(a)).rounded(.toNearestOrEven))
                        y0 = (y0 << shift) + (1 << (shift - 1))
                    } else {
                        dy0 = b > 0 ? 1 : -1
                        dx0 = Int64((a * Float(1 << shift) / abs(b)).rounded(.toNearestOrEven))
                        x0 = (x0 << shift) + (1 << (shift - 1))
                    }
                    var end = [(0, 0), (0, 0)]  // (x, y)
                    for k in 0..<2 {
                        var gap = 0
                        var x = x0, y = y0
                        let dx = k > 0 ? -dx0 : dx0, dy = k > 0 ? -dy0 : dy0
                        while true {
                            let j1: Int64, i1: Int64
                            if xflag { j1 = x; i1 = y >> shift } else { j1 = x >> shift; i1 = y }
                            if j1 < 0 || j1 >= width || i1 < 0 || i1 >= height { break }
                            if m[Int(i1) * width + Int(j1)] != 0 {
                                gap = 0
                                end[k] = (Int(j1), Int(i1))
                            } else {
                                gap += 1
                                if gap > lineGap { break }
                            }
                            x += dx; y += dy
                        }
                    }
                    let good = abs(end[1].0 - end[0].0) >= lineLength || abs(end[1].1 - end[0].1) >= lineLength
                    for k in 0..<2 {
                        var x = x0, y = y0
                        let dx = k > 0 ? -dx0 : dx0, dy = k > 0 ? -dy0 : dy0
                        while true {
                            let j1: Int64, i1: Int64
                            if xflag { j1 = x; i1 = y >> shift } else { j1 = x >> shift; i1 = y }
                            let o = Int(i1) * width + Int(j1)
                            if m[o] != 0 {
                                if good {
                                    for n in 0..<numangle { acc[n * numrho + rIndex(Int(j1), Int(i1), n)] -= 1 }
                                }
                                m[o] = 0
                            }
                            if Int(i1) == end[k].1 && Int(j1) == end[k].0 { break }
                            x += dx; y += dy
                        }
                    }
                    if good { lines.append((end[0].0, end[0].1, end[1].0, end[1].1)) }
                }
            }
        }
        return lines
    }

    // MARK: median of frames

    /// cv2.createHanningWindow((w, h), CV_32F).
    static func hanning(_ w: Int, _ h: Int) -> [Float] {
        let c0 = 2 * Double.pi / Double(w - 1), c1 = 2 * Double.pi / Double(h - 1)
        let wc = (0..<w).map { 0.5 * (1 - cos(c0 * Double($0))) }
        var out = [Float](repeating: 0, count: w * h)
        for i in 0..<h {
            let wr = 0.5 * (1 - cos(c1 * Double(i)))
            for j in 0..<w { out[i * w + j] = Float((wr * wc[j]).squareRoot()) }
        }
        return out
    }

    /// cv2.phaseCorrelate(a, b, window) -> ((dx, dy), response), the transform in double
    /// precision. Like OpenCV, `a` and `b` are multiplied by the window in place: median_frame
    /// passes the same first picture every time, so on the Mac it is windowed again with each call.
    static func phaseCorrelate(_ a: inout [Float], _ b: inout [Float], _ window: [Float], width w: Int, height h: Int) -> (Point, Double) {
        for i in a.indices { a[i] *= window[i]; b[i] *= window[i] }
        var fa = a.map { Complex(Double($0), 0) }
        var fb = b.map { Complex(Double($0), 0) }
        FFT.transform2D(&fa, width: w, height: h, inverse: false)
        FFT.transform2D(&fb, width: w, height: h, inverse: false)
        var c = [Complex](repeating: Complex(0, 0), count: w * h)
        for i in 0..<(w * h) {
            let p = fa[i] * fb[i].conjugate
            let mag = (p.re * p.re + p.im * p.im).squareRoot()
            c[i] = mag > 0 ? Complex(p.re / mag, p.im / mag) : Complex(0, 0)
        }
        FFT.transform2D(&c, width: w, height: h, inverse: true)
        // fftShift: the zero shift moves to the centre
        var s = [Double](repeating: 0, count: w * h)
        let cx = w / 2, cy = h / 2
        for y in 0..<h { for x in 0..<w { s[((y + cy) % h) * w + (x + cx) % w] = c[y * w + x].re } }
        var peak = 0
        for i in 1..<(w * h) where s[i] > s[peak] { peak = i }
        let px = peak % w, py = peak / w
        var sx = 0.0, sy = 0.0, sum = 0.0
        for y in max(0, py - 2)...min(h - 1, py + 2) {
            for x in max(0, px - 2)...min(w - 1, px + 2) {
                let v = s[y * w + x]
                sx += Double(x) * v; sy += Double(y) * v; sum += v
            }
        }
        let t = Point(sx / sum, sy / sum)
        return (Point(Double(w) / 2, Double(h) / 2) - t, sum / Double(w * h))
    }

    /// autocal.median_frame: per-pixel median of a few BGR frames, leaving out frames in which
    /// the picture moved against the first one; the first frame alone with fewer than 3 usable.
    public static func medianFrame(_ frames: [ByteImage], maxShiftPx: Double = 1.5) -> ByteImage {
        if frames.count < 3 { return frames[0] }
        func small(_ f: ByteImage) -> [Float] {
            let g = gray(f)
            return resizeArea(g, width: g.width / 2, height: g.height / 2).data.map(Float.init)
        }
        let sw = frames[0].width / 2, sh = frames[0].height / 2
        var first = small(frames[0])
        let window = hanning(sw, sh)
        var keep = [frames[0]]
        for f in frames.dropFirst() {
            var other = small(f)
            let (d, response) = phaseCorrelate(&first, &other, window, width: sw, height: sh)
            if 2 * d.norm <= maxShiftPx * Double(frames[0].width) / AutoCal.refWidth && response > 0.2 { keep.append(f) }
        }
        if keep.count < 3 { return frames[0] }
        var out = frames[0]
        let n = keep.count
        var v = [UInt8](repeating: 0, count: n)
        for i in out.data.indices {
            for k in 0..<n { v[k] = keep[k].data[i] }
            v.sort()
            out.data[i] = n % 2 == 1 ? v[n / 2] : UInt8((Int(v[n / 2 - 1]) + Int(v[n / 2])) / 2)
        }
        return out
    }

    // MARK: lens

    /// lens.rectify: the picture with the lens distortion removed, the matrix A taking its pixels
    /// to straightened pixels of the original, and which of its pixels show the original.
    public static func rectify(_ frame: ByteImage, _ lens: Lens?) -> (ByteImage, M3, [Bool]?) {
        guard let lens, !lens.isIdentity else { return (frame, .identity, nil) }
        let w = frame.width, h = frame.height
        var s = 1.0
        for r in PyMath.linspace(0.05, 1.0, 96) { s = max(s, lens.g(r) / r) }
        s = min(1.5, s)
        let W = Int((Double(w) * s).rounded(.up)), H = Int((Double(h) * s).rounded(.up))
        let ax = Double(w - W) / 2, ay = Double(h - H) / 2
        var out = ByteImage(width: W, height: H, channels: frame.channels)
        var valid = [Bool](repeating: false, count: W * H)
        let cn = frame.channels
        frame.data.withUnsafeBufferPointer { src in
            out.data.withUnsafeMutableBufferPointer { o in
                for y in 0..<H {
                    for x in 0..<W {
                        let p = lens.distort(Point(Double(x) + ax, Double(y) + ay), (w, h))
                        let fx = Float(p.x), fy = Float(p.y)
                        valid[y * W + x] = fx >= 0 && fx <= Float(w - 1) && fy >= 0 && fy <= Float(h - 1)
                        let ix = Int(fx.rounded(.down)), iy = Int(fy.rounded(.down))
                        let tx = fx - Float(ix), ty = fy - Float(iy)
                        for c in 0..<cn {
                            func px(_ xx: Int, _ yy: Int) -> Float {
                                xx < 0 || yy < 0 || xx >= w || yy >= h ? 0 : Float(src[(yy * w + xx) * cn + c])
                            }
                            let p00 = px(ix, iy), p01 = px(ix + 1, iy), p10 = px(ix, iy + 1), p11 = px(ix + 1, iy + 1)
                            let f0 = tx.multipliedFused(p01 - p00, adding: p00), f1 = tx.multipliedFused(p11 - p10, adding: p10)
                            let v = ty.multipliedFused(f1 - f0, adding: f0).rounded(.toNearestOrEven)
                            o[(y * W + x) * cn + c] = UInt8(max(0, min(255, v)))
                        }
                    }
                }
            }
        }
        let A = M3(SIMD3(1, 0, ax), SIMD3(0, 1, ay), SIMD3(0, 0, 1))
        return (out, A, valid)
    }
}

// MARK: - FFT (mixed radix, any length; for the phase correlation)

struct Complex {
    var re: Double, im: Double
    init(_ re: Double, _ im: Double) { self.re = re; self.im = im }
    static func + (a: Complex, b: Complex) -> Complex { Complex(a.re + b.re, a.im + b.im) }
    static func - (a: Complex, b: Complex) -> Complex { Complex(a.re - b.re, a.im - b.im) }
    static func * (a: Complex, b: Complex) -> Complex { Complex(a.re * b.re - a.im * b.im, a.re * b.im + a.im * b.re) }
    var conjugate: Complex { Complex(re, -im) }
}

/// Unnormalised DFT (sign -1 forward, +1 inverse) by recursive Cooley-Tukey over the prime
/// factors of the length, with one table of roots of unity per length.
final class FFT {
    let inverse: Bool
    private var roots: [Int: [Complex]] = [:]

    init(inverse: Bool) { self.inverse = inverse }

    private func table(_ n: Int) -> [Complex] {
        if let t = roots[n] { return t }
        let sign = inverse ? 1.0 : -1.0
        let t = (0..<n).map { k -> Complex in
            let a = sign * 2 * Double.pi * Double(k) / Double(n)
            return Complex(cos(a), sin(a))
        }
        roots[n] = t
        return t
    }

    func transform(_ x: [Complex]) -> [Complex] {
        let n = x.count
        if n <= 1 { return x }
        var p = 2
        while p * p <= n && n % p != 0 { p += 1 }
        if n % p != 0 { p = n }  // prime length: plain DFT
        let w = table(n)
        var out = [Complex](repeating: Complex(0, 0), count: n)
        if p == n {
            for k in 0..<n {
                var acc = Complex(0, 0)
                for j in 0..<n { acc = acc + x[j] * w[(j * k) % n] }
                out[k] = acc
            }
            return out
        }
        let m = n / p
        var subs: [[Complex]] = []
        for r in 0..<p { subs.append(transform(stride(from: r, to: n, by: p).map { x[$0] })) }
        for k in 0..<n {
            var acc = subs[0][k % m]
            for r in 1..<p { acc = acc + subs[r][k % m] * w[(r * k) % n] }
            out[k] = acc
        }
        return out
    }

    static func transform2D(_ data: inout [Complex], width w: Int, height h: Int, inverse: Bool) {
        let f = FFT(inverse: inverse)
        for y in 0..<h {
            let row = f.transform(Array(data[(y * w)..<((y + 1) * w)]))
            for x in 0..<w { data[y * w + x] = row[x] }
        }
        for x in 0..<w {
            let col = f.transform((0..<h).map { data[$0 * w + x] })
            for y in 0..<h { data[y * w + x] = col[y] }
        }
    }
}
