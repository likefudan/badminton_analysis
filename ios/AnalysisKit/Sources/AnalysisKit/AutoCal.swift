// Port of src/badminton/autocal.py: find the painted court lines and fit the court model.
//
// Same steps, constants and order as the Python file (read its docstrings for the why):
// line mask -> centre lines -> probabilistic Hough -> lines merged -> grouped by vanishing
// point -> lines assigned to model lines -> homographies scored on the mask -> the best refined
// on the line pixels -> optional lens fit. Sorting follows numpy's argsort (introsort, not
// stable) and sums follow numpy's pairwise summation, because ties decide which candidates are
// kept. The image operations are in AutoCalImage.swift.
import CLapack
import Foundation

/// 3 x 3 matrix as three rows.
public struct M3: Equatable {
    public var r0: SIMD3<Double>, r1: SIMD3<Double>, r2: SIMD3<Double>
    public init(_ r0: SIMD3<Double>, _ r1: SIMD3<Double>, _ r2: SIMD3<Double>) { self.r0 = r0; self.r1 = r1; self.r2 = r2 }
    public init(_ m: Matrix) {
        r0 = SIMD3(m[0, 0], m[0, 1], m[0, 2]); r1 = SIMD3(m[1, 0], m[1, 1], m[1, 2]); r2 = SIMD3(m[2, 0], m[2, 1], m[2, 2])
    }
    public static let identity = M3(SIMD3(1, 0, 0), SIMD3(0, 1, 0), SIMD3(0, 0, 1))
    public static func diag(_ a: Double, _ b: Double, _ c: Double) -> M3 { M3(SIMD3(a, 0, 0), SIMD3(0, b, 0), SIMD3(0, 0, c)) }
    @inlinable public subscript(_ i: Int, _ j: Int) -> Double {
        get { i == 0 ? r0[j] : i == 1 ? r1[j] : r2[j] }
        set { if i == 0 { r0[j] = newValue } else if i == 1 { r1[j] = newValue } else { r2[j] = newValue } }
    }
    public var transposed: M3 { M3(SIMD3(r0.x, r1.x, r2.x), SIMD3(r0.y, r1.y, r2.y), SIMD3(r0.z, r1.z, r2.z)) }
    @inlinable public static func * (m: M3, v: SIMD3<Double>) -> SIMD3<Double> {
        SIMD3((m.r0 * v).sum(), (m.r1 * v).sum(), (m.r2 * v).sum())
    }
    public static func * (a: M3, b: M3) -> M3 {
        let t = b.transposed
        return M3(SIMD3((a.r0 * t.r0).sum(), (a.r0 * t.r1).sum(), (a.r0 * t.r2).sum()),
                  SIMD3((a.r1 * t.r0).sum(), (a.r1 * t.r1).sum(), (a.r1 * t.r2).sum()),
                  SIMD3((a.r2 * t.r0).sum(), (a.r2 * t.r1).sum(), (a.r2 * t.r2).sum()))
    }
    public static func / (m: M3, s: Double) -> M3 { M3(m.r0 / s, m.r1 / s, m.r2 / s) }
    /// Row vector times matrix (l @ M).
    @inlinable static func rowTimes(_ l: SIMD3<Double>, _ m: M3) -> SIMD3<Double> { l.x * m.r0 + l.y * m.r1 + l.z * m.r2 }
    public var matrix: Matrix { Matrix([[r0.x, r0.y, r0.z], [r1.x, r1.y, r1.z], [r2.x, r2.y, r2.z]]) }
    public var inverse: M3? { matrix.inverse.map(M3.init) }
    public var isFinite: Bool { (0..<3).allSatisfy { r0[$0].isFinite && r1[$0].isFinite && r2[$0].isFinite } }
}

@inlinable func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
    SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

// MARK: - numpy behaviour that decides ties

enum NumPy {
    @inline(__always) static func less(_ a: Double, _ b: Double) -> Bool { a < b || (b != b && a == a) }

    /// np.argsort(v) with the default kind: numpy's introsort (aquicksort), NaN last.
    static func argsort(_ v: [Double]) -> [Int] {
        var t = Array(0..<v.count)
        let num = v.count
        if num < 2 { return t }
        var stack: [(Int, Int, Int)] = []  // (pl, pr, depth)
        var pl = 0, pr = num - 1
        var cdepth = 0
        var u = num
        while u > 1 { u >>= 1; cdepth += 1 }
        cdepth *= 2
        while true {
            var sorted = false
            if cdepth < 0 {
                heapsort(v, &t, pl, pr - pl + 1)
                sorted = true
            }
            if !sorted {
                while pr - pl > 15 {  // SMALL_QUICKSORT
                    let pm = pl + ((pr - pl) >> 1)
                    if less(v[t[pm]], v[t[pl]]) { t.swapAt(pm, pl) }
                    if less(v[t[pr]], v[t[pm]]) { t.swapAt(pr, pm) }
                    if less(v[t[pm]], v[t[pl]]) { t.swapAt(pm, pl) }
                    let vp = v[t[pm]]
                    var pi = pl, pj = pr - 1
                    t.swapAt(pm, pj)
                    while true {
                        repeat { pi += 1 } while less(v[t[pi]], vp)
                        repeat { pj -= 1 } while less(vp, v[t[pj]])
                        if pi >= pj { break }
                        t.swapAt(pi, pj)
                    }
                    let pk = pr - 1
                    t.swapAt(pi, pk)
                    cdepth -= 1
                    if pi - pl < pr - pi {
                        stack.append((pi + 1, pr, cdepth))
                        pr = pi - 1
                    } else {
                        stack.append((pl, pi - 1, cdepth))
                        pl = pi + 1
                    }
                }
                var pi = pl + 1
                while pi <= pr {
                    let vi = t[pi], vpv = v[vi]
                    var pj = pi, pk = pi - 1
                    while pj > pl && less(vpv, v[t[pk]]) { t[pj] = t[pk]; pj -= 1; pk -= 1 }
                    t[pj] = vi
                    pi += 1
                }
            }
            guard let top = stack.popLast() else { break }
            pl = top.0; pr = top.1; cdepth = top.2
        }
        return t
    }

    private static func heapsort(_ v: [Double], _ t: inout [Int], _ start: Int, _ nIn: Int) {
        var n = nIn
        func a(_ i: Int) -> Int { t[start + i - 1] }  // 1-based
        func set(_ i: Int, _ x: Int) { t[start + i - 1] = x }
        var l = n >> 1
        while l > 0 {
            let tmp = a(l)
            var i = l, j = l << 1
            while j <= n {
                if j < n && less(v[a(j)], v[a(j + 1)]) { j += 1 }
                if less(v[tmp], v[a(j)]) { set(i, a(j)); i = j; j += j } else { break }
            }
            set(i, tmp)
            l -= 1
        }
        while n > 1 {
            let tmp = a(n)
            set(n, a(1))
            n -= 1
            var i = 1, j = 2
            while j <= n {
                if j < n && less(v[a(j)], v[a(j + 1)]) { j += 1 }
                if less(v[tmp], v[a(j)]) { set(i, a(j)); i = j; j += j } else { break }
            }
            set(i, tmp)
        }
    }

    /// np.sum of a contiguous float64 array: pairwise in blocks of 8.
    static func sum(_ v: UnsafeBufferPointer<Double>) -> Double {
        let n = v.count
        if n < 8 {
            var r = -0.0
            for x in v { r += x }
            return r
        }
        if n <= 128 {
            var r = (v[0], v[1], v[2], v[3], v[4], v[5], v[6], v[7])
            var i = 8
            while i < n - (n % 8) {
                r.0 += v[i]; r.1 += v[i + 1]; r.2 += v[i + 2]; r.3 += v[i + 3]
                r.4 += v[i + 4]; r.5 += v[i + 5]; r.6 += v[i + 6]; r.7 += v[i + 7]
                i += 8
            }
            var res = ((r.0 + r.1) + (r.2 + r.3)) + ((r.4 + r.5) + (r.6 + r.7))
            while i < n { res += v[i]; i += 1 }
            return res
        }
        var n2 = n / 2
        n2 -= n2 % 8
        return sum(UnsafeBufferPointer(rebasing: v[0..<n2])) + sum(UnsafeBufferPointer(rebasing: v[n2..<n]))
    }

    static func sum(_ v: [Double]) -> Double { v.withUnsafeBufferPointer { sum($0) } }

    /// Sum along axis 0 of a 2-D array (one element per row): numpy adds row by row.
    static func axis0Sum(_ v: [Double]) -> Double { v.reduce(0, +) }

    /// argmax: the first largest value.
    static func argmax(_ v: [Double]) -> Int {
        var b = 0
        for i in 1..<v.count where v[i] > v[b] || (v[i].isNaN && !v[b].isNaN) { b = i; if v[i].isNaN { break } }
        return b
    }
}

// MARK: - automatic calibration

public struct AutoCalibrationError: Error, CustomStringConvertible {
    public let description: String
    public var result: AutoCalibration? = nil
    public init(_ d: String, result: AutoCalibration? = nil) { description = d; self.result = result }
}

public struct AutoCalibration {
    public let calib: CourtCalibration
    public let confidence: Double  // share of the visible court lines that lie on white pixels
    public let meanDistancePx: Double
    public let linesFound: Int
    public let linesVisible: Int
    public let candidates: Int
}

public enum AutoCal {
    public static let refWidth = 1920.0
    public static let minConfidence = 0.7
    static let minLines = 6
    static let minLensK = 0.004
    static let lensGain = 0.9

    /// What one search found on the way (for the golden tests; nil in the app).
    public struct Trace {
        public var maskPixels = 0, centrePixels = 0
        public var hough: [(Int, Int, Int, Int)] = []
        var lines: [ImageLine] = []
        public var families: [[Int]] = []
        public var candidates = 0
        public var confidence: Double?
        public var error: String?
    }
    nonisolated(unsafe) public static var trace: ((Trace) -> Void)?

    // MARK: court model

    static let segments: [(Point, Point)] = Court.lines().filter { !($0.0.y == Court.netY && $0.1.y == Court.netY) }
    static let along: [Bool] = segments.map { $0.0.x == $0.1.x }
    static let longX: [Double] = Array(Set(zip(segments, along).filter { $0.1 }.map { $0.0.0.x })).sorted()
    static let crossY: [Double] = Array(Set(zip(segments, along).filter { !$0.1 }.map { $0.0.0.y })).sorted()
    static let segmentEnds: [Point] = segments.flatMap { [$0.0, $0.1] }
    static let corners = [Point(0, 0), Point(Court.width, 0), Point(Court.width, Court.length), Point(0, Court.length)]

    /// Points every 0.1 m along the painted lines (np.linspace per line) and the line of each.
    static let (samples, sampleLine): ([Point], [Int]) = {
        var pts: [Point] = [], idx: [Int] = []
        for (i, (a, b)) in segments.enumerated() {
            let n = max(2, Int(((b - a).norm / 0.1).rounded(.toNearestOrEven)) + 1)
            let div = Double(n - 1), delta = b - a
            for k in 0..<n {
                // every segment is axis-aligned, so numpy takes its `step == 0` branch: (k / div) * delta
                pts.append(k == n - 1 ? b : (Double(k) / div) * delta + a)
                idx.append(i)
            }
        }
        return (pts, idx)
    }()
    static let lastSample: [Bool] = (0..<sampleLine.count).map { (i: Int) -> Bool in
        if i == sampleLine.count - 1 { return true }
        return sampleLine[i + 1] != sampleLine[i]
    }

    // MARK: image side

    /// uint8 mask (0/255) of white or yellow structures about as thin as a court line.
    public static func lineMask(_ frame: ByteImage, scale: Double? = nil) -> ByteImage {
        let scale = scale ?? Double(frame.width) / refWidth
        let white = AutoCalImage.minGR(frame)
        let k = Int((17 * scale).rounded(.toNearestOrEven)) | 1
        let top = AutoCalImage.topHat(white, max(k, 5))
        var mask = ByteImage(width: frame.width, height: frame.height, channels: 1)
        for i in mask.data.indices where top.data[i] > 25 && white.data[i] > 100 { mask.data[i] = 255 }
        return mask
    }

    struct ImageLine {
        var abc: SIMD3<Double>
        var p0: Point, p1: Point
        var support: Double
        var mid: Point { (p0 + p1) / 2 }
        var direction: Point { Point(-abc.y, abc.x) }
    }

    /// Total least squares line through weighted points.
    static func fitLine(_ pts: [Point], _ wts: [Double]) -> SIMD3<Double> {
        // numpy: c = (pts * wts[:, None]).sum(0) / wts.sum(); q = (pts - c) * sqrt(wts)[:, None]
        var c = Point(0, 0)
        for (p, w) in zip(pts, wts) { c += p * w }
        c /= NumPy.sum(wts)
        var q = [Double]()
        q.reserveCapacity(2 * pts.count)
        for (p, w) in zip(pts, wts) { let d = p - c, r = w.squareRoot(); q.append(d.x * r); q.append(d.y * r) }
        var out = [0.0, 0.0]
        if ak_svd_last_vector_2col(q, pts.count, &out) != 0 {
            // the same LAPACK routine as numpy.linalg.svd, so also the same sign: that decides which
            // end of a line is its start, and the pixels a stretch covers truncate from there
            return SIMD3(out[0], out[1], -(out[0] * c.x + out[1] * c.y))
        }
        var sxx = 0.0, sxy = 0.0, syy = 0.0
        for (p, w) in zip(pts, wts) { let d = p - c; sxx += w * d.x * d.x; sxy += w * d.x * d.y; syy += w * d.y * d.y }
        // eigenvector of the smaller eigenvalue of [[sxx, sxy], [sxy, syy]]
        let tr = sxx + syy, det = sxx * syy - sxy * sxy
        let lam = tr / 2 - max(0, tr * tr / 4 - det).squareRoot()
        var n = abs(sxy) > 1e-300 ? Point(sxy, lam - sxx) : (sxx <= syy ? Point(1, 0) : Point(0, 1))
        if abs(sxy) > 1e-300 {
            let alt = Point(lam - syy, sxy)  // the better conditioned of the two forms
            if alt.norm > n.norm { n = alt }
        }
        n /= n.norm
        return SIMD3(n.x, n.y, -(n.x * c.x + n.y * c.y))
    }

    /// Long straight lines in the mask, strongest first.
    static func detectLines(_ mask: ByteImage, maxLines: Int = 60, scale scaleIn: Double? = nil) -> [ImageLine] {
        let scale = scaleIn ?? Double(mask.width) / refWidth
        let segs = AutoCalImage.houghLinesP(AutoCalImage.centreLines(mask), threshold: Int(40 * scale),
                                            minLineLength: 50 * scale, maxLineGap: 12 * scale)
        if segs.isEmpty { return [] }
        let ends = segs.map { (Point(Double($0.0), Double($0.1)), Point(Double($0.2), Double($0.3))) }
        let length = ends.map { ($0.1 - $0.0).norm }
        let tol = 3.0 * scale
        var groups: [(abc: SIMD3<Double>, ends: [(Point, Point)], len: [Double])] = []
        for i in NumPy.argsort(length.map { -$0 }) {
            let e = ends[i]
            var placed = false
            for g in groups.indices {
                let a = groups[g].abc
                let d0 = abs(e.0.x * a.x + e.0.y * a.y + a.z), d1 = abs(e.1.x * a.x + e.1.y * a.y + a.z)
                if max(d0, d1) <= tol { groups[g].ends.append(e); groups[g].len.append(length[i]); placed = true; break }
            }
            if !placed {
                let d = (e.1 - e.0) / length[i]
                let n = Point(-d.y, d.x)
                groups.append((SIMD3(n.x, n.y, -(n.x * e.0.x + n.y * e.0.y)), [e], [length[i]]))
            }
        }
        var lines: [ImageLine] = []
        for g in groups {
            let pts = g.ends.flatMap { [$0.0, $0.1] }
            let wts = g.len.flatMap { [$0, $0] }
            let abc = fitLine(pts, wts)
            let d = Point(-abc.y, abc.x)
            let t = pts.map { $0.x * d.x + $0.y * d.y }
            let tmin = t.min()!, tmax = t.max()!
            var cover = [Bool](repeating: false, count: Int(tmax - tmin) + 2)
            for e in g.ends {
                let u = Int(e.0.x * d.x + e.0.y * d.y - tmin), v = Int(e.1.x * d.x + e.1.y * d.y - tmin)
                for k in min(u, v)...max(u, v) where k < cover.count { cover[k] = true }
            }
            func foot(_ s: Double) -> Point { d * s - Point(abc.x, abc.y) * abc.z }
            lines.append(ImageLine(abc: abc, p0: foot(tmin), p1: foot(tmax), support: Double(cover.filter { $0 }.count)))
        }
        lines = lines.filter { $0.support >= 80 * scale }
        let order = lines.indices.sorted { lines[$0].support != lines[$1].support ? lines[$0].support > lines[$1].support : $0 < $1 }
        return Array(order.prefix(maxLines).map { lines[$0] })
    }

    // MARK: line groups

    /// Groups of lines that meet in one vanishing point: [(vp, line indices)], biggest first.
    static func families(_ lines: [ImageLine], maxFamilies: Int = 3, angleDeg: Double = 2.0) -> [(SIMD3<Double>, [Int])] {
        let n = lines.count
        let mid = lines.map(\.mid), dirs = lines.map(\.direction), weight = lines.map(\.support)
        let c0 = Point(NumPy.axis0Sum(mid.map(\.x)) / Double(n), NumPy.axis0Sum(mid.map(\.y)) / Double(n))
        var s0 = 0.0
        for m in mid { s0 = max(s0, abs(m.x - c0.x), abs(m.y - c0.y)) }
        s0 += 1.0
        let Ln = lines.map { SIMD3($0.abc.x, $0.abc.y, ($0.abc.z + $0.abc.x * c0.x + $0.abc.y * c0.y) / s0) }
        let midn = mid.map { ($0 - c0) / s0 }
        var free = [Bool](repeating: true, count: n)
        var out: [(SIMD3<Double>, [Int])] = []
        let cosTol = cos(angleDeg * Double.pi / 180)
        for _ in 0..<maxFamilies {
            let idx = Array((0..<n).filter { free[$0] }.prefix(30))
            if idx.count < 2 { break }
            var vps: [SIMD3<Double>] = []
            for i in 0..<idx.count { for j in (i + 1)..<idx.count {
                let v = cross(Ln[idx[i]], Ln[idx[j]])
                let norm = (v * v).sum().squareRoot()
                if norm > 1e-9 { vps.append(v / norm) }
            } }
            var bestScore = -Double.infinity, best = 0
            var bestInl: [Bool] = []
            for (h, vp) in vps.enumerated() {
                var inl = [Bool](repeating: false, count: n)
                var sc = [Double](repeating: 0, count: n)
                for l in 0..<n {
                    var to = Point(vp.x, vp.y) - vp.z * midn[l]
                    to /= to.norm + 1e-12
                    inl[l] = abs(to.x * dirs[l].x + to.y * dirs[l].y) > cosTol && free[l]
                    sc[l] = inl[l] ? weight[l] : 0
                }
                let s = NumPy.sum(sc)
                if s > bestScore { bestScore = s; best = h; bestInl = inl }
            }
            if vps.isEmpty { break }
            let members = (0..<n).filter { bestInl[$0] }
            if members.count < 2 { break }
            let vp = vps[best]
            out.append((SIMD3(vp.x * s0 + vp.z * c0.x, vp.y * s0 + vp.z * c0.y, vp.z), members))
            for m in members { free[m] = false }
        }
        return out
    }

    /// Position of each line of one group after the horizon is sent to infinity.
    static func offsets(_ lines: [ImageLine], _ members: [Int], horizon: SIMD3<Double>, origin: Point, unit: Double) -> [Double] {
        let Ln = members.map { m -> SIMD3<Double> in
            let a = lines[m].abc
            return SIMD3(a.x, a.y, (a.z + a.x * origin.x + a.y * origin.y) / unit)
        }
        var hn = SIMD3(horizon.x, horizon.y, (horizon.z + horizon.x * origin.x + horizon.y * origin.y) / unit)
        hn = hn / hn.z
        let R = Ln.map { SIMD3($0.x - hn.x * $0.z, $0.y - hn.y * $0.z, $0.z) }
        var nrm = R.map { Point($0.x, $0.y) / Point($0.x, $0.y).norm }
        let ref = nrm[0]
        for i in nrm.indices where nrm[i].x * ref.x + nrm[i].y * ref.y < 0 { nrm[i] = -nrm[i] }
        var u = Point(NumPy.axis0Sum(nrm.map(\.x)) / Double(nrm.count), NumPy.axis0Sum(nrm.map(\.y)) / Double(nrm.count))
        u /= u.norm
        return R.map { -$0.z / ($0.x * u.x + $0.y * u.y) }
    }

    struct Assignment {
        var lines: [(Int, Double)]  // image line index -> court coordinate, in dict order
        var score: Double
    }

    /// Ways to read one group of image lines as the model lines at court coordinates `model`.
    static func assignments(_ lines: [ImageLine], _ members: [Int], _ rho: [Double], _ model: [Double],
                            tolM: Double, keep: Int = 40) -> [Assignment] {
        let n = members.count
        if n < 2 { return [] }
        var weight = members.map { lines[$0].support }
        let med = PyMath.median(weight)
        weight = weight.map { min($0 / med, 1.0) }
        var pairs: [(Int, Int)] = []
        for i in 0..<n { for j in 0..<n where i != j { pairs.append((i, j)) } }
        var mpairs: [(Int, Int)] = []
        for a in 0..<model.count { for b in (a + 1)..<model.count { mpairs.append((a, b)) } }
        let K = model.count
        var scores: [Double] = []
        var nearAll: [[Int]] = [], rminAll: [[Double]] = [], matchedAll: [[Bool]] = [], hitCount: [Int] = []
        var insideBuf = [Double](repeating: 0, count: n), residBuf = [Double](repeating: 0, count: n)
        for (I, J) in pairs {
            for (ma, mb) in mpairs {
                let A = model[ma], B = model[mb]
                let alpha = (rho[J] - rho[I]) / (B - A)
                if !(abs(alpha) > 1e-9) { continue }
                let beta = rho[I] - alpha * A
                var near = [Int](repeating: 0, count: n), rmin = [Double](repeating: 0, count: n)
                var matched = [Bool](repeating: false, count: n)
                var hit = [Bool](repeating: false, count: K)
                for l in 0..<n {
                    let coord = (rho[l] - beta) / alpha
                    var bk = 0, br = abs(coord - model[0])
                    for k in 1..<K { let r = abs(coord - model[k]); if r < br || (br.isNaN && !r.isNaN) { br = r; bk = k } }
                    near[l] = bk; rmin[l] = br
                    matched[l] = br < tolM
                    if matched[l] { hit[bk] = true }
                    let inside = coord > model[0] + tolM && coord < model[K - 1] - tolM && !matched[l]
                    insideBuf[l] = inside ? weight[l] : 0
                    residBuf[l] = matched[l] ? br : 0
                }
                let hits = hit.filter { $0 }.count
                let s = Double(hits) - 0.5 * NumPy.sum(insideBuf) - 0.5 * NumPy.sum(residBuf) / tolM / Double(n)
                scores.append(s)
                nearAll.append(near); rminAll.append(rmin); matchedAll.append(matched); hitCount.append(hits)
            }
        }
        var out: [Assignment] = []
        var seen = Set<[Int]>()
        for h in NumPy.argsort(scores.map { -$0 }) {
            if hitCount[h] < 2 { break }
            var chosen: [(Int, Int, Double)] = []  // (model k, line li, residual), dict order
            for li in 0..<n where matchedAll[h][li] {
                let k = nearAll[h][li], r = rminAll[h][li]
                if let at = chosen.firstIndex(where: { $0.0 == k }) {
                    if r < chosen[at].2 { chosen[at] = (k, li, r) }
                } else {
                    chosen.append((k, li, r))
                }
            }
            var pairs: [(line: Int, k: Int)] = chosen.map { (line: members[$0.1], k: $0.0) }
            pairs.sort { (a, b) -> Bool in a.line != b.line ? a.line < b.line : a.k < b.k }
            var key: [Int] = []
            for p in pairs { key.append(p.line); key.append(p.k) }
            if !seen.contains(key) {
                seen.insert(key)
                out.append(Assignment(lines: chosen.map { (members[$0.1], model[$0.0]) }, score: scores[h]))
                if out.count >= keep { break }
            }
        }
        return out
    }

    /// Court -> image homography from the crossings of the assigned lines.
    static func homography(_ lines: [ImageLine], _ along: Assignment, _ across: Assignment) -> M3? {
        var img: [Point] = [], court: [Point] = []
        for (i, x) in along.lines {
            for (j, y) in across.lines {
                let p = cross(lines[i].abc, lines[j].abc)
                if abs(p.z) < 1e-9 { return nil }
                img.append(Point(p.x / p.z, p.y / p.z))
                court.append(Point(x, y))
            }
        }
        guard let H = Homography.fit(court, img) else { return nil }
        return M3(H.m)
    }

    // MARK: scoring

    /// Court points through a court -> image homography: pixels and depth sign (positive = in front).
    static func project(_ H: M3, _ pts: [Point]) -> ([Point], [Double]) {
        let centre = (H * SIMD3(Court.width / 2, Court.length / 2, 1)).z
        let sgn: Double = centre > 0 ? 1 : centre < 0 ? -1 : 0
        var uv = [Point](), depth = [Double]()
        uv.reserveCapacity(pts.count); depth.reserveCapacity(pts.count)
        for p in pts {
            let q = H * SIMD3(p.x, p.y, 1)
            depth.append(q.z * sgn)
            let safe = abs(q.z) < 1e-12 ? 1e-12 : q.z
            uv.append(Point(q.x / safe, q.y / safe))
        }
        return (uv, depth)
    }

    struct Overlap {
        var on = 0.0, off = 0.0, total = 0.0
        var lineOn: [Double] = [], lineTotal: [Double] = []
        var meanDist = 0.0, visible = 0.0
    }

    /// How well the projected court lines lie on the mask (autocal._overlap for one homography).
    static func overlap(_ H: M3, _ dist: FloatImage, _ tol: Double, use: [Bool]? = nil, valid: [Bool]? = nil,
                        perLine: Bool = true) -> Overlap {
        let w = dist.width, h = dist.height
        let (uv, depth) = project(H, samples)
        let N = samples.count
        var step = [Double](repeating: 0, count: N)
        for i in 0..<(N - 1) { step[i] = (uv[i + 1] - uv[i]).norm }
        step[N - 1] = step[N - 2]
        for i in 0..<N where lastSample[i] && i > 0 { step[i] = (uv[i] - uv[i - 1]).norm }
        var vis = 0
        var sm = [Double](repeating: 0, count: N), st = [Double](repeating: 0, count: N), sd = [Double](repeating: 0, count: N)
        let cap = 0.05 * Double(w)
        for i in 0..<N {
            let u = uv[i]
            var visible = depth[i] > 0 && u.x >= 0 && u.x <= Double(w - 1) && u.y >= 0 && u.y <= Double(h - 1)
            if let use { visible = visible && use[i] }
            func idx(_ v: Double, _ hi: Int) -> Int {
                let f = v.isNaN ? 0 : v.isInfinite ? (v > 0 ? Double.greatestFiniteMagnitude : -Double.greatestFiniteMagnitude) : v
                return Int(min(max(f, 0), Double(hi - 1)).rounded(.toNearestOrEven))
            }
            let ix = idx(u.x, w), iy = idx(u.y, h)
            if let valid { visible = visible && valid[iy * w + ix] }
            if visible { vis += 1 }
            let s = visible ? (step[i].isNaN ? step[i] : min(step[i], cap)) : 0.0
            let d = Double(dist.data[iy * w + ix])
            let match = min(max(1.5 - d / tol, 0), 1)
            st[i] = s; sm[i] = s * match; sd[i] = s * min(d, 4 * tol)
        }
        var o = Overlap()
        o.on = NumPy.sum(sm); o.total = NumPy.sum(st); o.off = o.total - o.on
        o.meanDist = NumPy.sum(sd) / max(o.total, 1e-9)
        o.visible = Double(vis) / Double(N)
        if perLine {
            o.lineOn = (0..<segments.count).map { l in NumPy.sum((0..<N).filter { sampleLine[$0] == l }.map { sm[$0] }) }
            o.lineTotal = (0..<segments.count).map { l in NumPy.sum((0..<N).filter { sampleLine[$0] == l }.map { st[$0] }) }
        }
        return o
    }

    /// The same court with the axes named as court.py wants them (y = 0 near, x = 0 on the left).
    static func canonical(_ Hin: M3) -> M3 {
        var H = Hin
        func flip(_ H: M3, _ fx: Bool, _ fy: Bool) -> M3 {
            var S = M3.identity
            if fx { S[0, 0] = -1; S[0, 2] = Court.width }
            if fy { S[1, 1] = -1; S[1, 2] = Court.length }
            return H * S
        }
        let (_, depth) = project(H, [Point(Court.width / 2, 0), Point(Court.width / 2, Court.length)])
        if depth[0] > depth[1] { H = flip(H, true, true) }
        let (p, _) = project(H, [Point(Court.width / 2, Court.length / 2), Point(Court.width / 2 + 0.1, Court.length / 2),
                                 Point(Court.width / 2, Court.length / 2 + 0.1)])
        let ex = p[1] - p[0], ey = p[2] - p[0]
        if ex.x * ey.y - ex.y * ey.x > 0 { H = flip(H, true, false) }
        return abs(H[2, 2]) > 1e-12 ? H / H[2, 2] : H
    }

    /// True for homographies that a real camera above the floor could produce.
    static func plausible(_ H: M3, _ size: (Int, Int)) -> Bool {
        let w = Double(size.0), h = Double(size.1)
        let T = M3(SIMD3(1, 0, -w / 2), SIMD3(0, 1, -h / 2), SIMD3(0, 0, 1))
        var G = T * H
        var fro = 0.0
        for i in 0..<3 { fro += G[i, 0] * G[i, 0] + G[i, 1] * G[i, 1] }
        G = G / fro.squareRoot()
        let h1 = SIMD3(G[0, 0], G[1, 0], G[2, 0]), h2 = SIMD3(G[0, 1], G[1, 1], G[2, 1]), tt = SIMD3(G[0, 2], G[1, 2], G[2, 2])
        let a = (h1.x * h2.x + h1.y * h2.y, h1.x * h1.x + h1.y * h1.y - h2.x * h2.x - h2.y * h2.y)
        let b = (h1.z * h2.z, h1.z * h1.z - h2.z * h2.z)
        let invF2 = -(a.0 * b.0 + a.1 * b.1) / (a.0 * a.0 + a.1 * a.1)
        let f = 1 / invF2.squareRoot()
        let k = SIMD3(1 / f, 1 / f, 1)
        let r1 = h1 * k, r2 = h2 * k, t = tt * k
        let n1 = (r1 * r1).sum().squareRoot(), n2 = (r2 * r2).sum().squareRoot()
        let skew = abs((r1 * r2).sum()) / (n1 * n2)
        let ratio = n1 / n2
        let normal = cross(r1 / n1, r2 / n2)
        let height = abs((normal * t).sum()) / ((n1 + n2) / 2)
        var ok = invF2 > 0 && f > 0.25 * w && f < 8 * w && height > 0.3 && height < 60
        ok = ok && skew < 0.3 && ratio > 0.7 && ratio < 1.4
        return ok && f.isFinite
    }

    // MARK: refinement

    @inline(__always) static func segmentDistance(_ p: Point, _ a: Point, _ d: Point, _ dd: Double) -> Double {
        let q = p - a
        let t = min(max((q.x * d.x + q.y * d.y) / dd, 0), 1)
        return (p - (a + t * d)).norm
    }

    /// Nearest projected court line (index, distance) of every point; -1 / inf when none is in front.
    static func assign(_ points: [Point], _ H: M3) -> ([Int], [Double]) {
        let (ends, depth) = project(H, segmentEnds)
        var best = [Double](repeating: .infinity, count: points.count)
        var which = [Int](repeating: -1, count: points.count)
        for i in 0..<segments.count {
            if min(depth[2 * i], depth[2 * i + 1]) <= 0 { continue }
            let a = ends[2 * i], d = ends[2 * i + 1] - a
            let dd = max(d.x * d.x + d.y * d.y, 1e-9)
            for k in points.indices {
                let dist = segmentDistance(points[k], a, d, dd)
                if dist < best[k] { best[k] = dist; which[k] = i }
            }
        }
        return (which, best)
    }

    /// Solve A x = b (Gaussian elimination with partial pivoting); nil when singular.
    static func solve(_ Ain: [Double], _ bIn: [Double], _ n: Int) -> [Double]? {
        var A = Ain, b = bIn
        for c in 0..<n {
            var p = c
            for r in (c + 1)..<n where abs(A[r * n + c]) > abs(A[p * n + c]) { p = r }
            if A[p * n + c] == 0 || !A[p * n + c].isFinite { return nil }
            if p != c { for k in 0..<n { A.swapAt(c * n + k, p * n + k) }; b.swapAt(c, p) }
            for r in (c + 1)..<n {
                let f = A[r * n + c] / A[c * n + c]
                if f == 0 { continue }
                for k in c..<n { A[r * n + k] -= f * A[c * n + k] }
                b[r] -= f * b[c]
            }
        }
        var x = [Double](repeating: 0, count: n)
        for r in stride(from: n - 1, through: 0, by: -1) {
            var s = b[r]
            for k in (r + 1)..<n { s -= A[r * n + k] * x[k] }
            x[r] = s / A[r * n + r]
        }
        return x
    }

    /// Levenberg-Marquardt with Huber weights and a numeric Jacobian (autocal._lm).
    static func lm(_ fn: ([Double]) -> [Double], _ thetaIn: [Double], _ wts: [Double], huber: Double, iters: Int = 12) -> [Double] {
        var theta = thetaIn
        let n = theta.count
        var lam = 1e-3
        for _ in 0..<iters {
            let r0 = fn(theta)
            let m = r0.count
            var rob = [Double](repeating: 1, count: m)
            for i in 0..<m {
                let raw = abs(r0[i] / wts[i])
                rob[i] = (raw <= huber ? 1.0 : huber / max(raw, 1e-12)).squareRoot()
            }
            var J = [Double](repeating: 0, count: m * n)  // column-major: J[k * m + i]
            for k in 0..<n {
                var dth = theta
                let eps = 1e-6 * max(1.0, abs(theta[k]))
                dth[k] += eps
                let r1 = fn(dth)
                for i in 0..<m { J[k * m + i] = (r1[i] - r0[i]) / eps * rob[i] }
            }
            let rw = (0..<m).map { r0[$0] * rob[$0] }
            var A = [Double](repeating: 0, count: n * n), g = [Double](repeating: 0, count: n)
            for a in 0..<n {
                for b in a..<n {
                    var s = 0.0
                    for i in 0..<m { s += J[a * m + i] * J[b * m + i] }
                    A[a * n + b] = s; A[b * n + a] = s
                }
                var s = 0.0
                for i in 0..<m { s += J[a * m + i] * rw[i] }
                g[a] = s
            }
            var cost0 = 0.0
            for v in rw { cost0 += v * v }
            var improved = false
            var step = [Double](repeating: 0, count: n)
            for _ in 0..<8 {
                var M = A
                for i in 0..<n { M[i * n + i] += lam * (A[i * n + i] + 1e-12) }
                guard let s = solve(M, g.map { -$0 }, n) else { lam *= 10; continue }
                step = s
                let trial = (0..<n).map { theta[$0] + s[$0] }
                let r1 = fn(trial)
                var c1 = 0.0, finite = true
                for i in 0..<m { let v = r1[i] * rob[i]; if !v.isFinite { finite = false }; c1 += v * v }
                if finite && c1 < cost0 {
                    theta = trial; lam /= 3; improved = true
                    break
                }
                lam *= 10
            }
            if !improved || step.map(abs).max()! < 1e-7 { break }
        }
        return theta
    }

    static let Tc = M3(SIMD3(1 / Court.length, 0, -Court.width / 2 / Court.length), SIMD3(0, 1 / Court.length, -0.5), SIMD3(0, 0, 1))
    static let TcInv = Tc.inverse!
    static let linesNorm: [SIMD3<Double>] = segments.map { M3.rowTimes(cross(SIMD3($0.0.x, $0.0.y, 1), SIMD3($0.1.x, $0.1.y, 1)), TcInv) }
    static func Ti(_ w: Double, _ h: Double) -> M3 { M3(SIMD3(2 / w, 0, -1), SIMD3(0, 2 / w, -h / w), SIMD3(0, 0, 1)) }
    static func toH(_ th: [Double]) -> M3 { M3(SIMD3(th[0], th[1], th[2]), SIMD3(th[3], th[4], th[5]), SIMD3(th[6], th[7], 1)) }

    /// Fit the homography to the stroke-centre pixels next to the projected lines.
    static func refine(_ Hc: M3, _ points: [Point], _ size: (Int, Int), radii: [Double] = [12, 8, 5, 3], scale scaleIn: Double? = nil) -> M3 {
        let w = Double(size.0), h = Double(size.1)
        let scale = scaleIn ?? w / refWidth
        let ti = Ti(w, h), tiInv = ti.inverse!
        let Hn = ti * Hc * TcInv
        if abs(Hn[2, 2]) < 1e-9 { return Hc }
        let Hs = Hn / Hn[2, 2]
        var theta = [Hs.r0.x, Hs.r0.y, Hs.r0.z, Hs.r1.x, Hs.r1.y, Hs.r1.z, Hs.r2.x, Hs.r2.y]
        let pnAll = points.map { ti * SIMD3($0.x, $0.y, 1) }
        for (ri, radius) in (radii + Array(repeating: radii.last!, count: 4)).enumerated() {
            _ = ri
            let r = radius * scale
            let Hnow = tiInv * toH(theta) * Tc
            let before = theta
            let (which, best) = assign(points, Hnow)
            var pn: [SIMD3<Double>] = [], wh: [Int] = []
            for k in points.indices where best[k] <= r { pn.append(pnAll[k]); wh.append(which[k]) }
            if pn.count < 30 || Set(wh).count < 4 { break }
            var counts = [Double](repeating: 0, count: segments.count)
            for x in wh { counts[x] += 1 }
            let wts = wh.map { 1.0 / counts[$0].squareRoot() }
            let huber = 1.5 * scale * 2 / w
            theta = lm({ th in
                guard let Hinv = toH(th).inverse else { return [Double](repeating: .nan, count: pn.count) }
                let L = linesNorm.map { l -> SIMD3<Double> in let v = M3.rowTimes(l, Hinv); return v / (v.x * v.x + v.y * v.y).squareRoot() }
                return (0..<pn.count).map { (L[wh[$0]] * pn[$0]).sum() * wts[$0] }
            }, theta, wts, huber: huber)
            let a = project(tiInv * toH(theta) * Tc, corners).0, b = project(tiInv * toH(before) * Tc, corners).0
            var moved = 0.0
            for (p, q) in zip(a, b) { moved = max(moved, abs(p.x - q.x), abs(p.y - q.y)) }
            if radius == radii.last! && moved < 0.05 { break }
        }
        return tiInv * toH(theta) * Tc
    }

    // MARK: lens

    /// First guess of the lens distortion from the line pieces alone: (k1, gain).
    static func coarseK1(_ mask: ByteImage, maxSegments: Int = 400) -> (Double, Double) {
        let w = mask.width, h = mask.height
        let scale = Double(w) / refWidth
        let segs = AutoCalImage.houghLinesP(AutoCalImage.centreLines(mask), threshold: Int(40 * scale),
                                            minLineLength: 50 * scale, maxLineGap: 12 * scale)
        if segs.count < 8 { return (0, 1) }
        var ends = segs.map { (Point(Double($0.0), Double($0.1)), Point(Double($0.2), Double($0.3))) }
        var length = ends.map { ($0.1 - $0.0).norm }
        let keep = Array(NumPy.argsort(length.map { -$0 }).prefix(maxSegments))
        ends = keep.map { ends[$0] }; length = keep.map { length[$0] }
        let n = ends.count
        let centre = Point(Double(w) / 2, Double(h) / 2), R = (Double(w * w + h * h)).squareRoot() / 2
        let r2 = ends.map { e -> Double in let m = (e.0 + e.1) / 2; let r = (m - centre).norm / R; return r * r }
        let tol = 2.0 * scale
        func score(_ k: Double) -> Double {
            guard let lens = Lens(k1: k) else { return -.infinity }
            let u = ends.map { (lens.undistort($0.0, (w, h)), lens.undistort($0.1, (w, h))) }
            var nn = [Point](), c = [Double]()
            for e in u {
                let d = e.1 - e.0
                let v = Point(-d.y, d.x) / d.norm
                nn.append(v); c.append(-(v.x * e.0.x + v.y * e.0.y))
            }
            var terms = [Double](repeating: 0, count: n * n)
            for i in 0..<n {
                for j in 0..<n where i != j {
                    let d0 = abs(nn[i].x * u[j].0.x + nn[i].y * u[j].0.y + c[i])
                    let d1 = abs(nn[i].x * u[j].1.x + nn[i].y * u[j].1.y + c[i])
                    let dist = max(d0, d1) / (1 + k * r2[j])
                    let q = dist / tol
                    terms[i * n + j] = length[i] * length[j] * exp(-(q * q))
                }
            }
            return NumPy.sum(terms)
        }
        let base = score(0)
        if base <= 0 { return (0, 1) }
        let grid = PyMath.linspace(-0.2, 0.8, 51)
        var best = grid[NumPy.argmax(grid.map(score))]
        let fine = PyMath.linspace(best - 0.02, best + 0.02, 21)
        best = fine[NumPy.argmax(fine.map(score))]
        return (best, score(best) / base)
    }

    /// Fit homography and lens together to the line pixels of the recorded picture.
    static func refineLens(_ Hc: M3, _ lensIn: Lens?, _ points: [Point], _ size: (Int, Int), terms: Int = 1,
                           radii: [Double] = [8, 5, 3, 3]) -> (M3, Lens) {
        let w = Double(size.0), h = Double(size.1)
        let scale = w / refWidth
        let lens = lensIn ?? Lens(k1: 0)!
        let ti = Ti(w, h), tiInv = ti.inverse!
        let Hn = ti * Hc * TcInv
        if abs(Hn[2, 2]) < 1e-9 { return (Hc, lens) }
        let Hs = Hn / Hn[2, 2]
        var theta = [Hs.r0.x, Hs.r0.y, Hs.r0.z, Hs.r1.x, Hs.r1.y, Hs.r1.z, Hs.r2.x, Hs.r2.y] + Array([lens.k1, lens.k2].prefix(terms))
        let pnAll = points.map { p -> Point in let q = ti * SIMD3(p.x, p.y, 1); return Point(q.x, q.y) }
        let diag2 = 1 + (h / w) * (h / w)
        let r2All = pnAll.map { ($0.x * $0.x + $0.y * $0.y) / diag2 }
        func unpack(_ th: [Double]) -> (M3, Double, Double) {
            let k = Array(th[8...]) + Array([lens.k1, lens.k2][terms...])
            return (toH(th), k[0], k[1])
        }
        for radius in radii {
            let (Hm, k1, k2) = unpack(theta)
            guard let now = Lens(k1: k1, k2: k2) else { break }
            let Hnow = tiInv * Hm * Tc
            let flat = points.map { now.undistort($0, size) }
            let (which, best) = assign(flat, Hnow)
            var pn: [Point] = [], r2: [Double] = [], wh: [Int] = []
            for k in points.indices where best[k] <= radius * scale { pn.append(pnAll[k]); r2.append(r2All[k]); wh.append(which[k]) }
            if pn.count < 30 || Set(wh).count < 4 { break }
            var counts = [Double](repeating: 0, count: segments.count)
            for x in wh { counts[x] += 1 }
            let wts = wh.map { 1.0 / counts[$0].squareRoot() }
            theta = lm({ th in
                let (Hm, k1, k2) = unpack(th)
                guard Lens(k1: k1, k2: k2) != nil, let Hinv = Hm.inverse else { return [Double](repeating: .infinity, count: pn.count) }
                let L = linesNorm.map { l -> SIMD3<Double> in let v = M3.rowTimes(l, Hinv); return v / (v.x * v.x + v.y * v.y).squareRoot() }
                return (0..<pn.count).map { i in
                    let g = 1 + k1 * r2[i] + k2 * r2[i] * r2[i]
                    let l = L[wh[i]]
                    return ((l.x * pn[i].x + l.y * pn[i].y) + l.z / g) * wts[i]
                }
            }, theta, wts, huber: 1.5 * scale * 2 / w, iters: 20)
        }
        let (Hm, k1, k2) = unpack(theta)
        return (tiInv * Hm * Tc, Lens(k1: k1, k2: k2) ?? lens)
    }

    // MARK: top level

    struct Summary {
        var confidence: Double, meanDist: Double, found: [Bool], seen: [Bool], score: Double
    }

    /// Final quality numbers for one homography (a model line may not claim a stroke that an
    /// earlier line already lies on).
    static func summary(_ H: M3, _ dist: FloatImage, _ tol: Double, _ valid: [Bool]? = nil) -> Summary {
        let (uv, _) = project(H, samples)
        let (ends, endDepth) = project(H, segmentEnds)
        var own = [Bool](repeating: true, count: samples.count)
        for i in 0..<segments.count where min(endDepth[2 * i], endDepth[2 * i + 1]) > 0 {
            let a = ends[2 * i], d = ends[2 * i + 1] - a
            let dd = max(d.x * d.x + d.y * d.y, 1e-9)
            for k in samples.indices where sampleLine[k] > i {
                own[k] = own[k] && segmentDistance(uv[k], a, d, dd) > 2 * tol
            }
        }
        let o = overlap(H, dist, tol, use: own, valid: valid)
        let seen = o.lineTotal.map { $0 > 20 * tol }
        let found = (0..<segments.count).map { seen[$0] && o.lineOn[$0] >= 0.5 * o.lineTotal[$0] }
        return Summary(confidence: o.on / max(o.total, 1e-9), meanDist: o.meanDist, found: found, seen: seen,
                       score: o.on - 0.5 * o.off)
    }

    /// Image positions of the named markers whose two lines were both found.
    static func markerPoints(_ H: M3, _ found: [Bool], _ lens: Lens?, _ size: (Int, Int)) -> [(String, Point)] {
        func r3(_ v: Double) -> Double { PyMath.round(v, 3) }
        var segAlong = Set<Double>(), segAcross = Set<Double>()
        for (i, s) in segments.enumerated() where found[i] {
            if along[i] { segAlong.insert(r3(s.0.x)) } else { segAcross.insert(r3(s.0.y)) }
        }
        var names = Court.markers.filter { segAlong.contains(r3($0.1.x)) && segAcross.contains(r3($0.1.y)) }
        let xs = Set(names.map(\.1.x)), ys = Set(names.map(\.1.y))
        if names.count < 4 || min(xs.count, ys.count) < 2 { names = Court.markers.filter { $0.1.y != Court.netY } }
        var (uv, _) = project(H, names.map(\.1))
        if let lens { uv = uv.map { lens.distort($0, size) } }
        return zip(names, uv).map { ($0.0.0, Point(PyMath.round($0.1.x, 2), PyMath.round($0.1.y, 2))) }
    }

    struct Found {
        var H: M3  // court -> straightened pixels of the (downscaled) frame
        var lens: Lens?
        var summary: Summary
        var candidates: Int
        var ok: Bool {
            let f = summary.found
            let fa = zip(f, along).filter { $0.0 && $0.1 }.count, fc = zip(f, along).filter { $0.0 && !$0.1 }.count
            return summary.confidence >= minConfidence && f.filter { $0 }.count >= minLines && fa >= 2 && fc >= 2
        }
    }

    /// Stroke-centre pixels (x, y) in row-major order.
    static func centrePoints(_ mask: ByteImage) -> [Point] {
        let c = AutoCalImage.centreLines(mask)
        var pts: [Point] = []
        for y in 0..<c.height { for x in 0..<c.width where c.data[y * c.width + x] != 0 { pts.append(Point(Double(x), Double(y))) } }
        if pts.count > 40000 {  // Python draws 40000 at random (numpy rng 0); here every k-th: rarely needed
            let step = Double(pts.count) / 40000
            pts = (0..<40000).map { pts[Int(Double($0) * step)] }
        }
        return pts
    }

    static func distance(_ mask: ByteImage) -> FloatImage {
        var inv = mask
        for i in inv.data.indices { inv.data[i] = 255 - inv.data[i] }
        return AutoCalImage.distanceTransform(inv)
    }

    /// The court in a frame without lens distortion: (court -> image, summary, candidates).
    static func search(_ frame: ByteImage, hint: Point?, refineTop: Int, valid: [Bool]? = nil,
                       scale scaleIn: Double? = nil) throws -> (M3, Summary, Int) {
        let w = frame.width, h = frame.height
        let scale = scaleIn ?? Double(w) / refWidth
        let tol = 3.0 * scale
        let mask = lineMask(frame, scale: scale)
        var tr = Trace()
        defer { trace?(tr) }
        if trace != nil {
            tr.maskPixels = mask.data.filter { $0 != 0 }.count
            let c = AutoCalImage.centreLines(mask)
            tr.centrePixels = c.data.filter { $0 != 0 }.count
            tr.hough = AutoCalImage.houghLinesP(c, threshold: Int(40 * scale), minLineLength: 50 * scale, maxLineGap: 12 * scale)
        }
        let lines = detectLines(mask, scale: scale)
        tr.lines = lines
        let fams = lines.count >= 4 ? families(lines) : []
        tr.families = fams.map(\.1)
        if fams.count < 2 { tr.error = "画面里找不到两个方向的球场线"; throw AutoCalibrationError(tr.error!) }
        let dist = distance(mask)
        let origin = Point(NumPy.axis0Sum(lines.map(\.mid.x)) / Double(lines.count), NumPy.axis0Sum(lines.map(\.mid.y)) / Double(lines.count))
        var cands: [M3] = []
        for a in 0..<fams.count {
            for b in (a + 1)..<fams.count {
                let (vpA, memA) = fams[a], (vpB, memB) = fams[b]
                var horizon = cross(vpA, vpB)
                let hn = (horizon.x * horizon.x + horizon.y * horizon.y).squareRoot()
                if hn < 1e-12 { continue }
                horizon /= hn
                let rhoA = offsets(lines, memA, horizon: horizon, origin: origin, unit: Double(w))
                let rhoB = offsets(lines, memB, horizon: horizon, origin: origin, unit: Double(w))
                for ((m1, r1), (m2, r2)) in [((memA, rhoA), (memB, rhoB)), ((memB, rhoB), (memA, rhoA))] {
                    let al = assignments(lines, m1, r1, longX, tolM: 0.15)
                    let ac = assignments(lines, m2, r2, crossY, tolM: 0.22)
                    for u in al { for v in ac {
                        if let H = homography(lines, u, v), H.isFinite { cands.append(H) }
                    } }
                }
            }
        }
        tr.candidates = cands.count
        if cands.isEmpty { tr.error = "检测到的线拼不出一个球场"; throw AutoCalibrationError(tr.error!) }
        var score = cands.map { H -> Double in
            let o = overlap(H, dist, 3 * tol, valid: valid, perLine: false)
            if o.visible < 0.25 || !plausible(H, (w, h)) { return -.infinity }
            return o.on - 0.5 * o.off
        }
        if let hint {
            for (i, H) in cands.enumerated() {
                guard let inv = H.inverse else { score[i] = -.infinity; continue }
                let q = inv * SIMD3(hint.x, hint.y, 1)
                let xy = abs(q.z) > Double(Float.ulpOfOne) ? Point(q.x / q.z, q.y / q.z) : Point(0, 0)
                if !(xy.x >= -0.2 && xy.x <= Court.width + 0.2 && xy.y >= -0.2 && xy.y <= Court.length + 0.2) { score[i] = -.infinity }
            }
        }
        let points = centrePoints(mask)
        var best: (M3, Summary)? = nil
        var tried: [[Point]] = []
        for i in NumPy.argsort(score.map { -$0 }) {
            if !score[i].isFinite || tried.count >= refineTop { break }
            let H0 = canonical(cands[i])
            let c0 = project(H0, corners).0
            if tried.contains(where: { t in zip(c0, t).map { max(abs($0.0.x - $0.1.x), abs($0.0.y - $0.1.y)) }.max()! < 6 * tol }) { continue }
            tried.append(c0)
            let H1 = canonical(refine(H0, points, (w, h), scale: scale))
            let s = summary(H1, dist, tol, valid)
            if !plausible(H1, (w, h)) { continue }
            if best == nil || s.score > best!.1.score { best = (H1, s) }
        }
        guard let best else {
            tr.error = hint != nil ? "提示点不在任何找到的球场里" : "检测到的线拼不出一个球场"
            throw AutoCalibrationError(tr.error!)
        }
        tr.confidence = best.1.confidence
        return (best.0, best.1, cands.count)
    }

    /// The court in a frame whose lens is known (nil = no distortion).
    static func find(_ frame: ByteImage, hint hintIn: Point?, lens: Lens?, refineTop: Int) throws -> Found {
        let (flat, A, valid) = AutoCalImage.rectify(frame, lens)
        var hint = hintIn
        if let h = hintIn, let lens {
            let u = lens.undistort(h, (frame.width, frame.height))
            let q = A.inverse! * SIMD3(u.x, u.y, 1)
            hint = Point(q.x / q.z, q.y / q.z)
        }
        let (H, s, n) = try search(flat, hint: hint, refineTop: refineTop, valid: valid, scale: Double(frame.width) / refWidth)
        return Found(H: A * H, lens: lens, summary: s, candidates: n)
    }

    /// Score a court + lens from `refineLens` the same way as a plain search result.
    static func withLens(_ frame: ByteImage, _ Hc: M3, _ lens: Lens?, _ candidates: Int) -> Found? {
        let scale = Double(frame.width) / refWidth
        let (flat, A, valid) = AutoCalImage.rectify(frame, lens)
        let mask = lineMask(flat, scale: scale)
        let dist = distance(mask)
        let points = centrePoints(mask)
        let size = (flat.width, flat.height)
        let H1 = canonical(refine(canonical(A.inverse! * Hc), points, size, scale: scale))
        if !plausible(H1, size) { return nil }
        let s = summary(H1, dist, 3.0 * scale, valid)
        return Found(H: A * H1, lens: lens, summary: s, candidates: candidates)
    }

    static func strokeDistance(_ f: Found, _ points: [Point], _ size: (Int, Int)) -> [Double] {
        let flat = f.lens.map { l in points.map { l.undistort($0, size) } } ?? points
        return assign(flat, f.H).1
    }

    /// Is the court with a lens model enough of an improvement to believe the lens?
    static func clearlyBetter(_ new: Found, _ old: Found?, _ points: [Point], _ size: (Int, Int)) -> Bool {
        guard let old else { return true }
        if new.ok && !old.ok { return true }
        if !new.ok || new.summary.found.filter({ $0 }).count < old.summary.found.filter({ $0 }).count - 1 { return false }
        if new.summary.confidence < old.summary.confidence - 0.02 { return false }
        let r = 6.0 * Double(size.0) / refWidth
        let dn = strokeDistance(new, points, size), dold = strokeDistance(old, points, size)
        var a: [Double] = [], b: [Double] = []
        for i in points.indices where dn[i] < r || dold[i] < r { a.append(min(dn[i], r)); b.append(min(dold[i], r)) }
        if a.count < 200 { return false }
        return NumPy.sum(a) / Double(a.count) <= lensGain * (NumPy.sum(b) / Double(b.count))
    }

    /// The best court with a lens estimated from the lines, or `plain` when no lens is called for.
    static func estimateLens(_ frame: ByteImage, _ plain: Found?, hint: Point?, refineTop: Int, coarse: Bool = true) -> Found? {
        let size = (frame.width, frame.height)
        let mask = lineMask(frame)
        let points = centrePoints(mask)
        var starts: [Found] = plain.map { [$0] } ?? []
        let (k0, gain) = coarse ? coarseK1(mask) : (0, 1)
        if abs(k0) >= 0.03 && gain > 1.2, let l = Lens(k1: k0), let f = try? find(frame, hint: hint, lens: l, refineTop: refineTop) {
            starts.append(f)
        }
        var best = plain, bar = plain
        if let plain {
            if let again = withLens(frame, refineLens(plain.H, nil, points, size, terms: 0).0, nil, plain.candidates),
               (again.ok ? 1 : 0) >= (plain.ok ? 1 : 0), again.summary.score > plain.summary.score {
                bar = again
            }
        }
        for start in starts {
            var (Hc, lens) = refineLens(start.H, start.lens, points, size)
            if abs(lens.k1) < minLensK { continue }
            guard let cand = withLens(frame, Hc, lens, start.candidates), clearlyBetter(cand, bar, points, size) else { continue }
            best = cand; bar = cand
            (Hc, lens) = refineLens(Hc, lens, points, size, terms: 2)
            if let c2 = withLens(frame, Hc, lens, start.candidates), clearlyBetter(c2, bar, points, size) { best = c2; bar = c2 }
        }
        return best
    }

    /// Find the court in a BGR frame (autocal.auto_calibrate with lens="auto"). Throws when unsure;
    /// the error then carries the best court found, which must not be used as the calibration.
    public static func calibrate(_ frameIn: ByteImage, hint hintIn: Point? = nil, refineTop: Int = 6) throws -> AutoCalibration {
        let fullW = frameIn.width, fullH = frameIn.height
        let shrink = min(1.0, refWidth / Double(fullW))
        var frame = frameIn, hint = hintIn
        if shrink < 1 {
            frame = AutoCalImage.resizeArea(frameIn, width: Int((Double(fullW) * shrink).rounded(.toNearestOrEven)),
                                            height: Int((Double(fullH) * shrink).rounded(.toNearestOrEven)))
            hint = hintIn.map { $0 * shrink }
        }
        var plain: Found? = nil
        var failure: Error? = nil
        do { plain = try find(frame, hint: hint, lens: nil, refineTop: refineTop) } catch { failure = error }
        guard let best = estimateLens(frame, plain, hint: hint, refineTop: refineTop) else {
            throw failure ?? AutoCalibrationError("检测到的线拼不出一个球场")
        }
        let res = try result(best, shrink, (fullW, fullH))
        if !best.ok {
            let s = best.summary
            throw AutoCalibrationError(
                "结果不可靠（线条重合度 \(Int((s.confidence * 100).rounded(.toNearestOrEven)))%，只对上 \(s.found.filter { $0 }.count)/\(s.seen.filter { $0 }.count) 条线）",
                result: res)
        }
        return res
    }

    static func result(_ f: Found, _ shrink: Double, _ full: (Int, Int)) throws -> AutoCalibration {
        let S = M3.diag(1 / shrink, 1 / shrink, 1)
        let calib = try CourtCalibration(imagePoints: markerPoints(S * f.H, f.summary.found, f.lens, full), frameSize: full, lens: f.lens)
        return AutoCalibration(calib: calib, confidence: f.summary.confidence, meanDistancePx: f.summary.meanDist / shrink,
                               linesFound: f.summary.found.filter { $0 }.count, linesVisible: f.summary.seen.filter { $0 }.count,
                               candidates: f.candidates)
    }
}
