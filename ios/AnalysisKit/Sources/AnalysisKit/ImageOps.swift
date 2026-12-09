// The two pixel operations in front of the models, written the way OpenCV does them, so that
// the phone feeds the detector and the pose model (nearly) the same pixels as the Mac:
//
// * `resizeLinear`: cv2.resize(INTER_LINEAR) on 8-bit BGR, used by rtmlib's YOLOX.preprocess
//   (the letterbox). OpenCV's classic fixed-point separable kernel (11-bit weights). The Mac's
//   OpenCV 5.0 gives the same bytes for whole 1080p and 4K frames into 640 (1/3, 1/6), but rounds
//   other scales (the court crop) differently: up to 2 grey levels on a quarter to a third of the
//   values. Not traced further; the detector does not notice a difference that small.
// * `warpAffineLinear`: cv2.warpAffine(INTER_LINEAR, BORDER_CONSTANT 0) on 8-bit BGR, used by
//   rtmlib's RTMPose top_down_affine. OpenCV 5's float kernel: inverted matrix in float, source
//   coordinates and bilinear blend with fused multiply-adds, rounded half to even. Identical inside
//   the frame; a few crop pixels that straddle the frame edge can differ by 1.
import Foundation

public enum ImageOps {
    /// cv2.resize(src[y0:y1, x0:x1], (dw, dh), interpolation=INTER_LINEAR) -> BGR bytes (dw * dh * 3).
    public static func resizeLinear(_ src: PixelImage, roi: (Int, Int, Int, Int)? = nil, width dw: Int, height dh: Int) -> [UInt8] {
        let (x0, y0, x1, y1) = roi ?? (0, 0, src.width, src.height)
        let sw = x1 - x0, sh = y1 - y0
        var out = [UInt8](repeating: 0, count: dw * dh * 3)
        if sw <= 0 || sh <= 0 || dw <= 0 || dh <= 0 { return out }
        let step = src.step, rgba = src.order == .rgba
        let one = 2048  // INTER_RESIZE_COEF_SCALE
        func table(_ n: Int, _ size: Int, _ inv: Double, clampEdges: Bool) -> ([Int], [Int32], [Int32]) {
            let scale = 1.0 / inv
            var ofs = [Int](repeating: 0, count: n), a0 = [Int32](repeating: 0, count: n), a1 = a0
            for d in 0..<n {
                var f = Float((Double(d) + 0.5) * scale - 0.5)
                var s = Int(f.rounded(.down))
                f -= Float(s)
                if clampEdges {
                    if s < 0 { f = 0; s = 0 }
                    if s >= size - 1 { f = 0; s = size - 1 }
                }
                ofs[d] = s
                a0[d] = Int32(((1 - f) * Float(one)).rounded(.toNearestOrEven))
                a1[d] = Int32((f * Float(one)).rounded(.toNearestOrEven))
            }
            return (ofs, a0, a1)
        }
        let (xo, xa0, xa1) = table(dw, sw, Double(dw) / Double(sw), clampEdges: true)
        let (yo, ya0, ya1) = table(dh, sh, Double(dh) / Double(sh), clampEdges: false)
        // horizontal pass of one source row: dw * 3 ints in units of 1/2048; two rows kept (the
        // vertical pass needs rows yo and yo + 1, and consecutive output rows often share them)
        guard let base = src.data.baseAddress else { return out }
        let (ci0, ci1, ci2) = rgba ? (2, 1, 0) : (0, 1, 2)  // where B, G and R are
        var rows = [[Int32]](repeating: [Int32](repeating: 0, count: dw * 3), count: 2)
        var rowOf = [-1, -1]
        var lastUsed = 0
        func hrow(_ y: Int) -> Int {
            if rowOf[0] == y { return 0 }
            if rowOf[1] == y { return 1 }
            let slot = 1 - lastUsed
            rowOf[slot] = y
            let line = base + (y0 + y) * src.bytesPerRow + x0 * step
            rows[slot].withUnsafeMutableBufferPointer { rp in
                let r = rp.baseAddress!
                for x in 0..<dw {
                    let s = xo[x]
                    let p = line + s * step
                    if s + 1 >= sw {
                        r[x * 3] = Int32(p[ci0]) * Int32(one); r[x * 3 + 1] = Int32(p[ci1]) * Int32(one); r[x * 3 + 2] = Int32(p[ci2]) * Int32(one)
                    } else {
                        let q = p + step, a0 = xa0[x], a1 = xa1[x]
                        r[x * 3] = Int32(p[ci0]) * a0 + Int32(q[ci0]) * a1
                        r[x * 3 + 1] = Int32(p[ci1]) * a0 + Int32(q[ci1]) * a1
                        r[x * 3 + 2] = Int32(p[ci2]) * a0 + Int32(q[ci2]) * a1
                    }
                }
            }
            return slot
        }
        let n = dw * 3
        out.withUnsafeMutableBufferPointer { o in
            for y in 0..<dh {
                let ya = min(max(yo[y], 0), sh - 1), yb = min(max(yo[y] + 1, 0), sh - 1)
                let i0 = hrow(ya)
                lastUsed = i0
                let i1 = hrow(yb)
                lastUsed = i1
                let b0 = Int64(ya0[y]), b1 = Int64(ya1[y])
                rows[i0].withUnsafeBufferPointer { r0 in
                    rows[i1].withUnsafeBufferPointer { r1 in
                        let d = o.baseAddress! + y * n
                        for i in 0..<n {
                            let v = (Int64(r0[i]) * b0 + Int64(r1[i]) * b1 + (1 << 21)) >> 22
                            d[i] = UInt8(clamping: v)
                        }
                    }
                }
            }
        }
        return out
    }

    /// cv2.warpAffine(src, M, (w, h), flags=INTER_LINEAR) with a zero border -> BGR bytes (w * h * 3).
    /// `m`: the 2x3 matrix taking frame pixels to output pixels (as PoseModel.warpMatrix gives it).
    public static func warpAffineLinear(_ src: PixelImage, _ m: [[Double]], width W: Int, height H: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: W * H * 3)
        warpAffineLinear(src, m, width: W, height: H) { x, y, b, g, r in
            let o = (y * W + x) * 3
            out[o] = b; out[o + 1] = g; out[o + 2] = r
        }
        return out
    }

    /// The same, handing each output pixel (x, y, b, g, r) to `put`.
    public static func warpAffineLinear(_ src: PixelImage, _ mIn: [[Double]], width W: Int, height H: Int,
                                        put: (Int, Int, UInt8, UInt8, UInt8) -> Void) {
        // invert in double as cv::warpAffine does without WARP_INVERSE_MAP, then use it in float
        var M = [mIn[0][0], mIn[0][1], mIn[0][2], mIn[1][0], mIn[1][1], mIn[1][2]]
        var D = M[0] * M[4] - M[1] * M[3]
        D = D != 0 ? 1.0 / D : 0
        let a11 = M[4] * D, a22 = M[0] * D
        M[0] = a11; M[1] *= -D; M[3] *= -D; M[4] = a22
        let b1 = -M[0] * M[2] - M[1] * M[5], b2 = -M[3] * M[2] - M[4] * M[5]
        M[2] = b1; M[5] = b2
        let f = M.map { Float($0) }
        let sw = src.width, sh = src.height, step = src.step, rgba = src.order == .rgba
        let bpr = src.bytesPerRow, data = src.data
        @inline(__always) func fetch(_ x: Int, _ y: Int) -> (Float, Float, Float) {
            if x < 0 || y < 0 || x >= sw || y >= sh { return (0, 0, 0) }
            let o = y * bpr + x * step
            let b = Float(data[o + (rgba ? 2 : 0)]), g = Float(data[o + 1]), r = Float(data[o + (rgba ? 0 : 2)])
            return (b, g, r)
        }
        for y in 0..<H {
            let mx = Float(y) * f[1] + f[2], my = Float(y) * f[4] + f[5]
            for x in 0..<W {
                let sx = f[0].multipliedFused(Float(x), adding: mx), sy = f[3].multipliedFused(Float(x), adding: my)
                let ix = Int(sx.rounded(.down)), iy = Int(sy.rounded(.down))
                let ax = sx - Float(ix), ay = sy - Float(iy)
                let p00 = fetch(ix, iy), p01 = fetch(ix + 1, iy), p10 = fetch(ix, iy + 1), p11 = fetch(ix + 1, iy + 1)
                func blend(_ a: Float, _ b: Float, _ c: Float, _ d: Float) -> UInt8 {
                    let f0 = ax.multipliedFused(b - a, adding: a), f1 = ax.multipliedFused(d - c, adding: c)
                    let v = ay.multipliedFused(f1 - f0, adding: f0).rounded(.toNearestOrEven)
                    return UInt8(max(0, min(255, v)))
                }
                put(x, y, blend(p00.0, p01.0, p10.0, p11.0), blend(p00.1, p01.1, p10.1, p11.1), blend(p00.2, p01.2, p10.2, p11.2))
            }
        }
    }
}

extension Float {
    /// a * b + c with one rounding (the FMA OpenCV's NEON kernels use).
    @inlinable func multipliedFused(_ b: Float, adding c: Float) -> Float { c.addingProduct(self, b) }
}
