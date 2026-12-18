// Port of src/badminton/clothes.py: what each player wears, in words a person would use
// (白衣黑短裤白鞋). For every detected person the pixels of four body parts found from the pose
// keypoints (torso, thighs, shins, shoes) are put into a few colour names plus "skin"; the result
// per detection is a (4 parts x 12) histogram, flattened to 48 floats (NaN for parts not seen).
// See the Python file for the reasoning behind each rule.
import Foundation

public enum Clothes {
    public static let names = ["黑", "白", "灰", "红", "橙", "黄", "绿", "蓝", "紫", "粉", "棕"]
    public static let nc = 11
    public static let skin = 11  // extra histogram bin
    public static let bins = 12  // nc + 1
    public static let parts = 4  // torso, thigh, shin, shoe
    public static let size = 48  // parts * bins
    static let lSh = 5, rSh = 6, lHip = 11, rHip = 12, lKn = 13, rKn = 14, lAn = 15, rAn = 16
    static let kptThr = 0.3
    public static let defaultWhite = 200.0

    // MARK: pixels to colour names

    /// name_pixels for one HSV pixel (OpenCV ranges): 0..<nc a name, `skin`, -1 floor.
    static func name(_ h: Int, _ s: Int, _ v: Int, floor: (Int, Int, Int)?, white: Double) -> Int {
        if let (fh, fs, fv) = floor {
            let a = abs(h - fh)
            if min(a, 180 - a) < 10 && abs(s - fs) < 60 && abs(v - fv) < 60 { return -1 }
        }
        let dark = Double(v) < max(50.0, 0.25 * white)
        let grey = s < 45 || (s < 70 && v < 90)
        let chrom = !grey && !dark
        if chrom && h <= 22 && s >= 35 && s <= 175 && v >= 80 { return skin }
        if !chrom && !dark { return Double(v) >= 0.78 * white ? 1 : 2 }
        if dark && !(s >= 150 && v >= 30) { return 0 }
        var hb = h <= 7 ? 3 : h <= 19 ? 4 : h <= 33 ? 5 : h <= 85 ? 6 : h <= 128 ? 7 : h <= 150 ? 8 : h <= 164 ? 9 : 3
        if hb == 4 && v < 150 { hb = 10 }  // dark orange is brown
        if hb == 9 && v < 140 { hb = 8 }  // dark pink-purple is purple
        if hb == 3 && h >= 160 && v >= 170 && s >= 90 { hb = 9 }  // bright magenta-red: hot pink
        if hb == 3 && s < 110 && v > 170 { hb = 9 }  // pale red: pink
        return hb
    }

    /// _to_hsv for one pixel: float32 gains, clipped, truncated to 8 bits, then cv2's HSV.
    static func hsv(_ img: PixelImage, _ x: Int, _ y: Int, _ gains: [Float]?) -> (Int, Int, Int) {
        var (b, g, r) = img.bgr(x, y)
        if let gains {
            func ch(_ v: Int, _ k: Float) -> Int { Int(min(Float(255), max(Float(0), Float(v) * k))) }
            b = ch(b, gains[0]); g = ch(g, gains[1]); r = ch(r, gains[2])
        }
        return Appearance.hsv(b: b, g: g, r: r)
    }

    /// np.linspace(a, b, n) for a court line: one coordinate does not change, so numpy takes its
    /// zero-step path, i / (n - 1) * delta + start.
    static func lineSamples(_ a: Point, _ b: Point, _ n: Int) -> [Point] {
        let delta = b - a, div = Double(n - 1)
        var out = (0..<n).map { i -> Point in
            let f = Double(i) / div
            return delta.x == 0 || delta.y == 0 ? Point(f * delta.x + a.x, f * delta.y + a.y)
                : Point(Double(i) * (delta.x / div) + a.x, Double(i) * (delta.y / div) + a.y)
        }
        out[n - 1] = b
        return out
    }

    /// white_reference: (b, g, r) of the white court lines, the brightest pixel within 4 px of points
    /// sampled along every line, median over the points. nil when too few lines are in the picture.
    public static func whiteReference(_ img: PixelImage, calib: CourtCalibration) -> [Double]? {
        let W = img.width, H = img.height
        var vals: [[Double]] = []
        for (a, b) in Court.lines() {
            for p in lineSamples(a, b, 25) {
                let q = calib.toImage(p)
                guard q.x.isFinite && q.y.isFinite else { continue }
                let xi = Int(q.x.rounded(.toNearestOrEven)), yi = Int(q.y.rounded(.toNearestOrEven))
                guard 4 <= xi && xi < W - 4 && 4 <= yi && yi < H - 4 else { continue }
                var best = (-1, 0, 0, 0)
                for y in yi - 4...yi + 4 {
                    for x in xi - 4...xi + 4 {
                        let (bb, gg, rr) = img.bgr(x, y)
                        if bb + gg + rr > best.0 { best = (bb + gg + rr, bb, gg, rr) }
                    }
                }
                vals.append([Double(best.1), Double(best.2), Double(best.3)])
            }
        }
        guard vals.count > 20 else { return nil }
        return (0..<3).map { c in PyMath.median(vals.map { $0[c] }) }
    }

    /// balance_gains: channel gains that make the lines neutral, only for a warm cast; nil otherwise.
    public static func balanceGains(_ white: [Double]) -> [Double]? {
        let b = white[0], g = white[1], r = white[2]
        if r / max(b, 1.0) < 1.15 { return nil }
        let m = (b + g + r) / 3
        return [b, g, r].map { min(1.6, max(0.6, m / max($0, 1.0))) }
    }

    /// The colour correction of one video, fixed from its first frame with court lines (clothes.Light).
    public struct Light {
        public var gains: [Double]? = nil
        public var white = Clothes.defaultWhite
        public var done = false
        public init() {}

        var gainsF: [Float]? { gains.map { $0.map { Float($0) } } }

        public mutating func update(_ img: PixelImage, calib: CourtCalibration?) {
            guard !done, let calib, let ref = Clothes.whiteReference(img, calib: calib) else { return }
            gains = Clothes.balanceGains(ref)
            white = gains != nil ? (ref[0] + ref[1] + ref[2]) / 3 : ref.max()!
            done = true
        }
    }

    // MARK: body parts

    /// _strip: grid of points along a->b (fractions t0..t1), halfW px to each side; nil when short.
    static func strip(_ a: Point, _ b: Point, _ halfW: Double, _ t0: Double, _ t1: Double, _ n: Int = 7, _ m: Int = 5) -> [Point]? {
        let d = b - a
        let L = hypot(d.x, d.y)
        if L < 2 { return nil }
        let u = d / L
        let perp = Point(-u.y, u.x)
        let ts = PyMath.linspace(t0, t1, n), ws = PyMath.linspace(-halfW, halfW, m)
        var out: [Point] = []
        out.reserveCapacity(n * m)
        for t in ts { for w in ws { out.append((a + t * d) + w * perp) } }
        return out
    }

    /// _quad: grid inside the quadrilateral (lsh, rsh, rhip, lhip), shrunk towards its centre.
    static func quad(_ pts: [Point], shrink: Double = 0.25, n: Int = 9) -> [Point] {
        let c = (((pts[0] + pts[1]) + pts[2]) + pts[3]) / 4
        let q = pts.map { c + ($0 - c) * (1 - shrink) }
        let u = PyMath.linspace(0, 1, n)
        var out: [Point] = []
        out.reserveCapacity(n * n)
        for i in 0..<n {
            let top = q[0] + u[i] * (q[1] - q[0]), bot = q[3] + u[i] * (q[2] - q[3])
            for j in 0..<n { out.append(top + u[j] * (bot - top)) }
        }
        return out
    }

    /// part_points: image points to look at for each part (nil where the keypoints are not seen).
    static func partPoints(_ kp: [Point], _ sc: [Double]) -> [[Point]?] {
        let ok = sc.map { $0 >= kptThr }
        var out: [[Point]?] = [nil, nil, nil, nil]
        if ok[lSh] && ok[rSh] && ok[lHip] && ok[rHip] { out[0] = quad([kp[lSh], kp[rSh], kp[rHip], kp[lHip]]) }
        var hipw: Double? = nil
        if ok[lHip] && ok[rHip] { let d = kp[lHip] - kp[rHip]; hipw = hypot(d.x, d.y) }
        var legs: [[Point]] = [[], [], []]
        var any = [false, false, false]
        for (hip, kn, an) in [(lHip, lKn, lAn), (rHip, rKn, rAn)] {
            if ok[hip] && ok[kn] {
                let dt = kp[kn] - kp[hip]
                let thigh = hypot(dt.x, dt.y)
                let w = 0.18 * ((hipw.map { $0 != 0 } ?? false) ? hipw! : 0.5 * thigh)
                if let s = strip(kp[hip], kp[kn], max(1.0, w), 0.15, 0.75) { legs[0] += s; any[0] = true }
            }
            if ok[kn] && ok[an] {
                let ds = kp[an] - kp[kn]
                let shin = hypot(ds.x, ds.y)
                if let s = strip(kp[kn], kp[an], max(1.0, 0.08 * shin), 0.3, 0.8) { legs[1] += s; any[1] = true }
                if let s = strip(kp[an], kp[an] + 0.3 * (kp[an] - kp[kn]), max(1.0, 0.09 * shin), 0.15, 0.6, 4, 5) {
                    legs[2] += s; any[2] = true
                }
            }
        }
        for k in 0..<3 where any[k] { out[k + 1] = legs[k] }
        return out
    }

    /// _clip_pts: rounded (half to even) points inside the picture.
    static func pixels(_ pts: [Point], _ W: Int, _ H: Int) -> [(Int, Int)] {
        pts.compactMap { p in
            guard p.x.isFinite && p.y.isFinite else { return nil }
            let x = Int(p.x.rounded(.toNearestOrEven)), y = Int(p.y.rounded(.toNearestOrEven))
            return x >= 0 && x < W && y >= 0 && y < H ? (x, y) : nil
        }
    }

    /// frame_clothes: (N) x 48 float32 histograms for the people of one frame; NaN for parts not seen.
    public static func frame(_ img: PixelImage, boxes: [Box], keypoints: [[Point]], scores: [[Double]], light: Light) -> [[Float]] {
        let n = boxes.count, W = img.width, H = img.height
        var out = Array(repeating: [Float](repeating: .nan, count: size), count: n)
        if n == 0 { return out }
        let gains = light.gainsF
        // floor_points: beside each person's feet, clipped into the picture
        var fp: [Point] = []
        for b in boxes {
            let w = b[2] - b[0], y = b[3] - 0.02 * (b[3] - b[1])
            fp += [Point(b[0] - 0.6 * w, y), Point(b[2] + 0.6 * w, y)]
        }
        let clipped = fp.map { p in Point(min(max(p.x, 0), Double(W - 1)), min(max(p.y, 0), Double(H - 1))) }
        let fpx = pixels(clipped, W, H)
        var floor: (Int, Int, Int)? = nil
        if !fpx.isEmpty {
            let hsvs = fpx.map { hsv(img, $0.0, $0.1, gains) }
            func med(_ v: [Int]) -> Int { Int(PyMath.median(v.map(Double.init))) }
            floor = (med(hsvs.map(\.0)), med(hsvs.map(\.1)), med(hsvs.map(\.2)))
        }
        for i in 0..<n {
            for (j, pts) in partPoints(keypoints[i], scores[i]).enumerated() {
                guard let pts else { continue }
                let px = pixels(pts, W, H)
                if px.isEmpty { continue }
                var counts = [Int](repeating: 0, count: bins)
                var total = 0
                for (x, y) in px {
                    let (h, s, v) = hsv(img, x, y, gains)
                    let k = name(h, s, v, floor: floor, white: light.white)
                    if k >= 0 { counts[k] += 1; total += 1 }
                }
                if total >= 4 {
                    for k in 0..<bins { out[i][j * bins + k] = Float(Double(counts[k]) / Double(total)) }
                }
            }
        }
        return out
    }

    // MARK: words

    /// numpy's pairwise sum (blocks of 8 partial sums, split above 128) for float64.
    static func pairwiseSum(_ v: ArraySlice<Double>) -> Double {
        let lo0 = v.startIndex
        func rec(_ lo: Int, _ n: Int) -> Double {
            if n < 8 {
                var r = -0.0
                for i in 0..<n { r += v[lo + i] }
                return r
            } else if n <= 128 {
                var r = [Double](repeating: 0, count: 8)
                for j in 0..<8 { r[j] = v[lo + j] }
                var i = 8
                while i < n - (n % 8) {
                    for j in 0..<8 { r[j] += v[lo + i + j] }
                    i += 8
                }
                var res = ((r[0] + r[1]) + (r[2] + r[3])) + ((r[4] + r[5]) + (r[6] + r[7]))
                while i < n { res += v[lo + i]; i += 1 }
                return res
            } else {
                var n2 = n / 2
                n2 -= n2 % 8
                return rec(lo, n2) + rec(lo + n2, n - n2)
            }
        }
        return rec(lo0, v.count)
    }

    /// _colour: the main colour of one part's histogram (12 values), nil when not seen.
    static func colour(_ h: ArraySlice<Double>?, lightGrey: Bool = true) -> String? {
        guard let h, h.allSatisfy(\.isFinite) else { return nil }
        let names12 = h.prefix(nc)
        let total = pairwiseSum(names12)
        if total <= 0 { return nil }
        let c = names12.map { $0 / total }
        let order = c.indices.sorted { c[$0] > c[$1] || (c[$0] == c[$1] && $0 < $1) }
        if Set([names[order[0]], names[order[1]]]) == Set(["白", "灰"]) && c[order[1]] >= 0.3 {
            return lightGrey ? "浅灰" : "白"
        }
        return names[order[0]]
    }

    static func part(_ p: [Double], _ j: Int) -> ArraySlice<Double> { p[j * bins..<(j + 1) * bins] }

    /// describe: words for one player from their 48-value clothes averaged over the video. White and
    /// grey shown together become 浅灰 (shoes: 白). `colours` overrides some parts ({part: name}).
    public static func describe(_ proto: [Double], colours: [Int: String] = [:]) -> String {
        var top = colour(part(proto, 0)), bottom = colour(part(proto, 1))
        let shin = colour(part(proto, 2)), origBottom = bottom
        var shoe = colour(part(proto, 3), lightGrey: false)
        if let c = colours[0] { top = c }
        if let c = colours[1] { bottom = c }
        if let c = colours[3] { shoe = c }
        var long: Bool? = nil
        let shinPart = part(proto, 2)
        if shinPart.allSatisfy(\.isFinite) {
            let s = shinPart[shinPart.startIndex + nc]
            long = s < 0.1 || (s < 0.35 && shin != nil && shin == origBottom)
        }
        var words = "\(top ?? "?")衣\(bottom ?? "?")" + (long == true ? "长裤" : long == false ? "短裤" : "裤")
        if let shoe { words += "\(shoe)鞋" }
        return words
    }

    /// describe_apart: words for two people that come out the same with describe(): on the part
    /// (top, bottom or shoes) where they differ most, each gets the colour they have more of.
    public static func describeApart(_ a: [Double], _ b: [Double]) -> (String, String) {
        let wa = describe(a), wb = describe(b)
        if wa != wb { return (wa, wb) }
        var best: (Double, Int, String, String)? = nil
        for j in [0, 1, 3] {
            let pa = part(a, j), pb = part(b, j)
            guard pa.allSatisfy(\.isFinite) && pb.allSatisfy(\.isFinite) else { continue }
            let sa = max(pairwiseSum(pa.prefix(nc)), 1e-9), sb = max(pairwiseSum(pb.prefix(nc)), 1e-9)
            let diff = (0..<nc).map { pa[pa.startIndex + $0] / sa - pb[pb.startIndex + $0] / sb }
            var ca = 0, cb = 0
            for k in 1..<nc {
                if diff[k] > diff[ca] { ca = k }
                if diff[k] < diff[cb] { cb = k }
            }
            if ca != cb && (best == nil || diff[ca] - diff[cb] > best!.0) {
                best = (diff[ca] - diff[cb], j, names[ca], names[cb])
            }
        }
        guard let best else { return (wa, wb) }
        return (describe(a, colours: [best.1: best.2]), describe(b, colours: [best.1: best.3]))
    }
}
