// The pixel side of tracking.video_features: torso colour histograms (cv2 HSV, 16 x 8 bins)
// and the small grey thumbnails used to find edit cuts, computed from 8-bit frames the same
// way OpenCV does, so that the phone matches the Mac.
import Foundation

/// An 8-bit frame with 3 or 4 bytes per pixel. `order` tells where B, G and R are.
public struct PixelImage {
    public enum Order { case bgr, bgra, rgba }
    public let width: Int, height: Int, bytesPerRow: Int
    public let order: Order
    public let data: UnsafeBufferPointer<UInt8>

    public init(width: Int, height: Int, bytesPerRow: Int, order: Order, data: UnsafeBufferPointer<UInt8>) {
        self.width = width; self.height = height; self.bytesPerRow = bytesPerRow; self.order = order; self.data = data
    }

    var step: Int { order == .bgr ? 3 : 4 }

    /// (b, g, r) of a pixel.
    @inlinable func bgr(_ x: Int, _ y: Int) -> (Int, Int, Int) {
        let o = y * bytesPerRow + x * (order == .bgr ? 3 : 4)
        switch order {
        case .bgr, .bgra: return (Int(data[o]), Int(data[o + 1]), Int(data[o + 2]))
        case .rgba: return (Int(data[o + 2]), Int(data[o + 1]), Int(data[o]))
        }
    }
}

public enum Appearance {
    public static let hBins = 16, sBins = 8
    static let hsvShift = 12
    // calcHist's 8-bit lookup: bin = floor(value * bins / range)
    static let hLookup: [Int] = (0..<256).map { Int((Double($0) * (Double(hBins) / 180.0)).rounded(.down)) }
    static let sLookup: [Int] = (0..<256).map { Int((Double($0) * (Double(sBins) / 256.0)).rounded(.down)) }
    static let sdiv: [Int] = (0..<256).map { $0 == 0 ? 0 : Int((Double(255 << 12) / Double($0)).rounded(.toNearestOrEven)) }
    static let hdiv: [Int] = (0..<256).map { $0 == 0 ? 0 : Int((Double(180 << 12) / (6.0 * Double($0))).rounded(.toNearestOrEven)) }

    /// cv2.cvtColor(BGR2HSV) for one 8-bit pixel: H in 0..<180, S and V in 0...255.
    public static func hsv(b: Int, g: Int, r: Int) -> (Int, Int, Int) {
        let v = max(b, g, r), vmin = min(b, g, r)
        let diff = v - vmin
        let s = (diff * sdiv[v] + (1 << (hsvShift - 1))) >> hsvShift
        let vr = v == r ? -1 : 0, vg = v == g ? -1 : 0
        var h = (vr & (g - b)) + (~vr & ((vg & (b - r + 2 * diff)) + (~vg & (r - g + 4 * diff))))
        h = (h * hdiv[diff] + (1 << (hsvShift - 1))) >> hsvShift
        h += h < 0 ? 180 : 0
        return (h, s, v)
    }

    /// Torso box from shoulders and hips (tracking._torso_box), nil when too few are seen.
    public static func torsoBox(_ kp: [Point], _ sc: [Double], width: Int, height: Int) -> (Int, Int, Int, Int)? {
        let idx = [5, 6, 11, 12].filter { sc[$0] >= 0.3 }
        if idx.count < 3 { return nil }
        let pts = idx.map { kp[$0] }
        var x0 = pts.map(\.x).min()!, x1 = pts.map(\.x).max()!
        let y0 = pts.map(\.y).min()!, y1 = pts.map(\.y).max()!
        let pad = 0.1 * (x1 - x0)
        x0 += pad; x1 -= pad
        let ix0 = Int(max(0, x0)), ix1 = Int(min(Double(width), x1))
        let iy0 = Int(max(0, y0)), iy1 = Int(min(Double(height), y1))
        if ix1 - ix0 < 3 || iy1 - iy0 < 3 { return nil }
        return (ix0, iy0, ix1, iy1)
    }

    /// Normalised 16 x 8 H-S histogram (cv2.calcHist [0, 1], ranges [0, 180, 0, 256]) of a box,
    /// in float32 as the Python code keeps it.
    public static func histogram(_ img: PixelImage, _ box: (Int, Int, Int, Int)) -> [Float] {
        var h = [Float](repeating: 0, count: hBins * sBins)
        let (x0, y0, x1, y1) = box
        for y in y0..<y1 {
            for x in x0..<x1 {
                let (b, g, r) = img.bgr(x, y)
                let (hh, s, _) = hsv(b: b, g: g, r: r)
                let hi = hLookup[hh], si = sLookup[s]
                if hi < hBins && si < sBins { h[hi * sBins + si] += 1 }
            }
        }
        let total = h.reduce(0, +)
        let d = max(total, Float(1e-6))
        return h.map { $0 / d }
    }

    /// Torso histograms of the valid people of one processed frame (video_features, one row).
    public static func features(_ img: PixelImage, keypoints: [[Point]], scores: [[Double]], valid: [Bool]) -> [[Float]?] {
        valid.indices.map { p in
            guard valid[p], let box = torsoBox(keypoints[p], scores[p], width: img.width, height: img.height) else { return nil }
            return histogram(img, box)
        }
    }

    /// cv2.cvtColor(BGR2GRAY) for one pixel (fixed point, as OpenCV does for 8-bit).
    @inlinable public static func gray(b: Int, g: Int, r: Int) -> Int { (b * 1868 + g * 9617 + r * 4899 + (1 << 13)) >> 14 }

    /// 64 x 36 grey thumbnail: cv2.resize(gray, (64, 36), INTER_AREA), rounded to 8 bits.
    public static func thumbnail(_ img: PixelImage, width tw: Int = 64, height th: Int = 36) -> [Float] {
        let W = img.width, H = img.height
        var out = [Float](repeating: 0, count: tw * th)
        if W % tw == 0 && H % th == 0, let base = img.data.baseAddress {  // OpenCV's fast path for integer factors
            // the grey values summed block by block straight from the frame (no grey copy of a 4K frame)
            let sx = W / tw, sy = H / th, area = sx * sy, step = img.step
            let (bi, gi, ri) = img.order == .rgba ? (2, 1, 0) : (0, 1, 2)
            var sums = [Int](repeating: 0, count: tw)
            var grey = [Int32](repeating: 0, count: W)
            for ty in 0..<th {
                for i in 0..<tw { sums[i] = 0 }
                sums.withUnsafeMutableBufferPointer { sp in
                    grey.withUnsafeMutableBufferPointer { gp in
                        let gr = gp.baseAddress!
                        for y in ty * sy..<(ty + 1) * sy {
                            let p = base + y * img.bytesPerRow
                            // one row of grey values (a plain loop the compiler vectorises), then the block sums
                            for x in 0..<W {
                                let q = p + x * step
                                gr[x] = (Int32(q[bi]) &* 1868 &+ Int32(q[gi]) &* 9617 &+ Int32(q[ri]) &* 4899 &+ (1 << 13)) >> 14
                            }
                            for tx in 0..<tw {
                                var s: Int32 = 0
                                let g = gr + tx * sx
                                for i in 0..<sx { s &+= g[i] }
                                sp[tx] += Int(s)
                            }
                        }
                    }
                }
                for tx in 0..<tw { out[ty * tw + tx] = Float((Double(sums[tx]) / Double(area)).rounded(.toNearestOrEven)) }  // cvRound
            }
            return out
        }
        var g = [Int](repeating: 0, count: W * H)
        for y in 0..<H { for x in 0..<W { let (b, gg, r) = img.bgr(x, y); g[y * W + x] = gray(b: b, g: gg, r: r) } }
        // general INTER_AREA: each output pixel averages the input area it covers, partial pixels weighted
        let fx = Double(W) / Double(tw), fy = Double(H) / Double(th)
        func spans(_ n: Int, _ f: Double, _ limit: Int) -> [[(Int, Double)]] {
            (0..<n).map { o in
                let a = Double(o) * f, b = a + f
                var w: [(Int, Double)] = []
                var i = Int(a.rounded(.down))
                while Double(i) < b && i < limit {
                    let lo = max(a, Double(i)), hi = min(b, Double(i + 1))
                    if hi > lo { w.append((i, (hi - lo) / f)) }
                    i += 1
                }
                return w
            }
        }
        let xs = spans(tw, fx, W), ys = spans(th, fy, H)
        for ty in 0..<th { for tx in 0..<tw {
            var s = 0.0
            for (y, wy) in ys[ty] { for (x, wx) in xs[tx] { s += Double(g[y * W + x]) * wx * wy } }
            out[ty * tw + tx] = Float(min(255, max(0, s.rounded(.toNearestOrEven))))
        } }
        return out
    }

    /// Frames that differ from the previous one far more than usual (tracking.scene_cuts).
    public static func sceneCuts(_ thumbs: [[Float]], factor: Double = 4.0, minDiff: Double = 20.0) -> [Bool] {
        var cuts = [Bool](repeating: false, count: thumbs.count)
        if thumbs.count < 3 { return cuts }
        // float32 mean of |diff| over the thumbnail (numpy mean of a float32 array is float32)
        let d: [Double] = (1..<thumbs.count).map { i in
            let a = zip(thumbs[i], thumbs[i - 1]).map { abs($0 - $1) }
            return Double(PlayerTracker.pairwiseSumF(a) / Float(a.count))
        }
        let med = PyMath.median(d)
        for i in d.indices { cuts[i + 1] = d[i] > factor * med && d[i] > minDiff }
        return cuts
    }
}
