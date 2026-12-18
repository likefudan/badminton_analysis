// Port of src/badminton/tracking.py (step 2a): a stable id and a clean floor position over
// time for every player. See the Python file for the reasoning behind each rule.
import Foundation

/// 2x2 covariance (m^2) stored as (xx, xy, yx, yy).
public typealias Cov2 = SIMD4<Double>

public struct Track {
    public var id: Int
    public var side: Int  // 0 near, 1 far
    public var rawXY: [Point]  // foot point as detected, NaN when not seen
    public var xy: [Point]  // cleaned ground position, NaN in long gaps
    public var seen: [Bool]
    public var airborne: [Bool]
    public var detIndex: [Int]  // row in the step-1 arrays, -1 when not seen
    public var name: String = ""
    public var measCov: [Cov2]?  // NaN where interpolated / unknown
    public var description: String = ""  // what they wear, e.g. 白衣黑短裤白鞋 (Identity)
}

public struct Tracking {
    public var timeS: [Double]
    public var frame: [Int]
    public var tracks: [Track] = []
    public var cuts: [Bool]
    public var identity: [IdentityReport]? = nil  // Identity.relabel's report: near half, far half
}

public enum PlayerTracker {
    public static let maxSpeed = 8.0
    public static let reacquireS = 3.0
    public static let settleS = 0.3
    public static let samePersonHist = 0.25
    public static let bridgeMaxSpeed = 5.0
    public static let maxGapS = 0.8
    public static let airborneRatio = 1.06
    static let shoulders = [5, 6], ankles = [15, 16]
    static let kptThr = 0.3
    public static let kptSigmaPx = 4.0
    public static let parkedS = 0.5
    public static let parkedRadiusM = 0.4
    public static let outsideM = 0.3
    public static let glitchMaxS = 0.6

    /// Bhattacharyya-style distance in [0, 1]; 0.5 when either is unknown. In float32, as numpy
    /// computes it on the float32 histograms.
    static func histDistance(_ a: [Float]?, _ b: [Float]?) -> Double {
        guard let a, let b, !a.contains(where: \.isNaN), !b.contains(where: \.isNaN) else { return 0.5 }
        let s = pairwiseSumF(zip(a, b).map { ($0 * $1).squareRoot() })
        return Double(max(Float(0), Float(1) - s).squareRoot())
    }

    /// numpy's pairwise summation for float32 (blocks of 8 partial sums, split above 128).
    static func pairwiseSumF(_ v: [Float]) -> Float {
        func rec(_ lo: Int, _ n: Int) -> Float {
            if n < 8 {
                var r: Float = -0.0
                for i in 0..<n { r += v[lo + i] }
                return r
            } else if n <= 128 {
                var r = [Float](repeating: 0, count: 8)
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
        return rec(0, v.count)
    }

    /// Minimum-cost matching for tiny matrices: every permutation, in itertools order.
    static func assign(_ cost: [[Double]]) -> [(Int, Int)] {
        let nT = cost.count, nD = cost.first?.count ?? 0
        var best = Double.infinity, bestPairs: [(Int, Int)] = []
        func perms(_ n: Int, _ r: Int, _ body: ([Int]) -> Void) {
            var cur: [Int] = [], used = [Bool](repeating: false, count: n)
            func go() {
                if cur.count == r { body(cur); return }
                for k in 0..<n where !used[k] { used[k] = true; cur.append(k); go(); cur.removeLast(); used[k] = false }
            }
            go()
        }
        if nT >= nD {
            perms(nT, nD) { perm in
                var c = 0.0
                for (d, t) in perm.enumerated() { c += cost[t][d] }
                if c < best { best = c; bestPairs = perm.enumerated().map { ($1, $0) } }
            }
        } else {
            perms(nD, nT) { perm in
                var c = 0.0
                for (t, d) in perm.enumerated() { c += cost[t][d] }
                if c < best { best = c; bestPairs = perm.enumerated().map { ($0, $1) } }
            }
        }
        return bestPairs
    }

    final class Live {
        let side: Int
        var det: [Int]
        var lastXY: Point? = nil
        var lastT: Double? = nil
        var vel = Point(0, 0)
        var hist: [Float]? = nil
        var pending: [(Int, Int)] = []
        var pendingXY: Point? = nil
        var pendingT: Double? = nil
        var pendingSince: Double? = nil
        var settledT: Double? = nil

        init(side: Int, F: Int) { self.side = side; det = Array(repeating: -1, count: F) }

        func refuse(_ i: Int, _ p: Int, _ xy: Point, _ t: Double) -> Bool {
            if let pxy = pendingXY, let pt = pendingT, (xy - pxy).norm > maxSpeed * (t - pt) + 0.5 { pending = [] }
            if pending.isEmpty { pendingSince = t }
            pending.append((i, p))
            pendingXY = xy; pendingT = t
            return t - pendingSince! >= settleS
        }

        func predict(_ t: Double) -> Point { lastXY! + vel * min(t - lastT!, maxGapS) }

        func update(_ xy: Point, _ t: Double, _ h: [Float]?) {
            if let lxy = lastXY, let lt = lastT, t > lt {
                var v = (xy - lxy) / (t - lt)
                if v.norm > maxSpeed { v = Point(0, 0) }
                vel = 0.5 * vel + 0.5 * v
            }
            lastXY = xy; lastT = t
            if let h, !h.contains(where: \.isNaN) {
                hist = hist.map { zip($0, h).map { Float(0.8) * $0 + Float(0.2) * $1 } } ?? h
            }
        }
    }

    /// Stable ids for the players in step 1's output (track_players). `features` (F, P) are
    /// optional torso colour histograms and `cuts` (F,) edit cuts (both from Appearance). When the
    /// skeleton has what everyone wears (`data.clothes`), the ids are then fixed over the whole video
    /// by clothes (Identity.relabel) unless `useClothes` is false.
    public static func track(_ data: SkeletonData, calib: CourtCalibration?, playersPerSide: Int = 2,
                             features: [[[Float]?]]? = nil, appearanceWeight: Double = 1.5,
                             cuts cutsIn: [Bool]? = nil, useClothes: Bool = true) -> Tracking {
        let t = data.timeS, F = t.count
        var cuts = cutsIn ?? Array(repeating: false, count: F)
        var live: [Live] = []
        for i in 0..<F {
            let ti = t[i]
            if cuts[i] { for tr in live { tr.lastXY = nil; tr.vel = Point(0, 0) } }
            for s in [0, 1] {
                let dets = (0..<data.slots).filter { data.valid[i][$0] && data.side[i][$0] == s && data.courtXY[i][$0].isFinite }
                var tracks = live.indices.filter { live[$0].side == s }
                while tracks.count < min(playersPerSide, dets.count) {
                    live.append(Live(side: s, F: F)); tracks.append(live.count - 1)
                }
                if dets.isEmpty || tracks.isEmpty { continue }
                var cost = Array(repeating: Array(repeating: 0.0, count: dets.count), count: tracks.count)
                for (a, k) in tracks.enumerated() {
                    let tr = live[k]
                    for (b, p) in dets.enumerated() {
                        var geo = 0.0
                        if tr.lastXY != nil, let lt = tr.lastT {
                            let reach = maxSpeed * min(ti - lt, maxGapS) + 0.5
                            geo = (data.courtXY[i][p] - tr.predict(ti)).norm / reach
                        }
                        let app = histDistance(tr.hist, features?[i][p])
                        cost[a][b] = geo + appearanceWeight * app
                    }
                }
                pairs: for (a, b) in assign(cost) {
                    let tr = live[tracks[a]], p = dets[b]
                    let feat = features?[i][p]
                    let xy = data.courtXY[i][p]
                    if let lxy = tr.lastXY, let lt = tr.lastT, ti - lt < reacquireS {
                        let reach = maxSpeed * (ti - lt) + 0.5
                        if (xy - lxy).norm > reach && histDistance(tr.hist, feat) > samePersonHist {
                            if !tr.refuse(i, p, xy, ti) { continue pairs }
                            let since = tr.pendingSince!
                            let others = live.filter { $0 !== tr && $0.lastT != nil }
                            let moved = others.map { o in
                                (!o.pending.isEmpty && o.pendingT! >= since) || (o.settledT.map { $0 >= since } ?? false)
                            }
                            let carriedOn = zip(others, moved).filter { $0.0.lastT! >= since && !$0.1 }.count
                            let half = Int((Double(others.count - 1) / 2).rounded(.down))  // Python's //
                            if !moved.contains(true) || carriedOn > half { continue pairs }
                            tr.settledT = ti
                            cuts[tr.pending[0].0] = true
                            for (k, q) in tr.pending.dropLast() { tr.det[k] = q }
                            tr.lastXY = nil; tr.vel = Point(0, 0)
                        }
                    }
                    tr.pending = []; tr.pendingXY = nil
                    tr.det[i] = p
                    tr.update(xy, ti, feat)
                }
            }
        }
        var out = Tracking(timeS: t, frame: data.frame, cuts: cuts)
        out.tracks = sortedByPlace(live.map { finish($0, data, calib, cuts) })
        for n in out.tracks.indices { out.tracks[n].id = n + 1 }
        if useClothes && data.hasClothes && !out.tracks.isEmpty {
            return Identity.relabel(out, data, clothes: data.clothes, calib: calib, playersPerSide: playersPerSide)
        }
        return out
    }

    /// The order of the ids: near players first, then far; left to right by mean position (stable sort).
    static func sortedByPlace(_ tracks: [Track]) -> [Track] {
        func key(_ tr: Track) -> Double {
            let fin = tr.xy.filter { $0.x.isFinite || $0.y.isFinite }
            if fin.isEmpty { return 0 }
            let xs = tr.xy.map(\.x).filter { !$0.isNaN }
            return xs.isEmpty ? .nan : xs.reduce(0, +) / Double(xs.count)
        }
        let keyed = tracks.enumerated().map { ($0.offset, $0.element, key($0.element)) }
        return keyed.sorted { a, b in
            if a.1.side != b.1.side { return a.1.side < b.1.side }
            if a.2 < b.2 { return true }
            if b.2 < a.2 { return false }
            return a.0 < b.0
        }.map(\.1)
    }

    // MARK: ground position

    static func finish(_ tr: Live, _ data: SkeletonData, _ calib: CourtCalibration?, _ cuts: [Bool]) -> Track {
        let t = data.timeS, F = t.count
        let seen = tr.det.map { $0 >= 0 }
        var raw = Array(repeating: Point.nan, count: F)
        for i in 0..<F where seen[i] { raw[i] = data.courtXY[i][tr.det[i]] }
        var airborne = Array(repeating: false, count: F)
        if let calib { airborne = airborneByScale(raw, tr.det, data, calib) }
        let parked = parkedOutside(raw, seen, t)
        var ground = (0..<F).map { seen[$0] && !airborne[$0] && !parked[$0] }
        let glitch = glitchIslands(raw, ground, t, cuts)
        for i in 0..<F { ground[i] = ground[i] && !glitch[i]; airborne[i] = airborne[i] || (seen[i] && !ground[i]) }
        let fast = speedOutliers(raw, airborne.map { !$0 }, t, cuts)
        for i in 0..<F { airborne[i] = airborne[i] || (seen[i] && fast[i]) }
        let good = (0..<F).map { seen[$0] && !airborne[$0] }
        let xy = bridge(raw, good, t, cuts)
        let cov = calib.map { measurementCov(raw, good, $0) }
        return Track(id: 0, side: tr.side, rawXY: raw, xy: xy, seen: seen, airborne: (0..<F).map { airborne[$0] && seen[$0] },
                     detIndex: tr.det, measCov: cov)
    }

    public static func measurementCov(_ xy: [Point], _ good: [Bool], _ calib: CourtCalibration, sigmaPx: Double = kptSigmaPx) -> [Cov2] {
        var cov = Array(repeating: Cov2(.nan, .nan, .nan, .nan), count: xy.count)
        let e = 0.5
        for i in xy.indices where good[i] && xy[i].isFinite {
            let img = calib.toImage(xy[i])
            let cx = (calib.toCourt(img + Point(e, 0)) - calib.toCourt(img - Point(e, 0))) / (2 * e)
            let cy = (calib.toCourt(img + Point(0, e)) - calib.toCourt(img - Point(0, e))) / (2 * e)
            // J = [[cx.x, cy.x], [cx.y, cy.y]]; cov = sigma^2 J J^T
            let s2 = sigmaPx * sigmaPx
            let xx = cx.x * cx.x + cy.x * cy.x, xyv = cx.x * cx.y + cy.x * cy.y, yy = cx.y * cx.y + cy.y * cy.y
            cov[i] = Cov2(s2 * xx, s2 * xyv, s2 * xyv, s2 * yy)
        }
        return cov
    }

    public static func bodyScaleRatio(_ kp: [Point], _ sc: [Double], _ foot: Point, _ calib: CourtCalibration) -> Double {
        let sh = shoulders.filter { sc[$0] >= kptThr }, an = ankles.filter { sc[$0] >= kptThr }
        if sh.isEmpty || an.isEmpty || !foot.isFinite { return .nan }
        let height = an.map { kp[$0].y }.reduce(0, +) / Double(an.count) - sh.map { kp[$0].y }.reduce(0, +) / Double(sh.count)
        let a = calib.toImage(foot - Point(0.5, 0)), b = calib.toImage(foot + Point(0.5, 0))
        let px = (b - a).norm
        return px > 0 ? height / px : .nan
    }

    static func airborneByScale(_ raw: [Point], _ det: [Int], _ data: SkeletonData, _ calib: CourtCalibration,
                                windowS: Double = 6.0, uprightPct: Double = 80) -> [Bool] {
        let F = raw.count, t = data.timeS
        var r = Array(repeating: Double.nan, count: F)
        for i in 0..<F where det[i] >= 0 {
            r[i] = bodyScaleRatio(data.keypoints[i][det[i]], data.scores[i][det[i]], raw[i], calib)
        }
        var out = Array(repeating: false, count: F)
        if r.filter({ $0.isFinite }).count < 5 { return out }
        for i in 0..<F where r[i].isFinite {
            let lo = PyMath.searchSorted(t, t[i] - windowS / 2, right: false)
            let hi = PyMath.searchSorted(t, t[i] + windowS / 2, right: true)
            out[i] = r[i] > airborneRatio * PyMath.nanPercentile(r[lo..<hi], uprightPct)
        }
        return out
    }

    static func parkedOutside(_ raw: [Point], _ seen: [Bool], _ t: [Double]) -> [Bool] {
        var out = Array(repeating: false, count: raw.count)
        let outside = raw.indices.map { i -> Bool in
            let x = raw[i].x, y = raw[i].y
            return seen[i] && (x < -outsideM || x > Court.width + outsideM || y < -outsideM || y > Court.length + outsideM)
        }
        let idx = outside.indices.filter { outside[$0] }
        var k = 0
        while k < idx.count {
            var m = k
            var total = raw[idx[k]]
            while m + 1 < idx.count && t[idx[m + 1]] - t[idx[m]] <= maxGapS &&
                    (raw[idx[m + 1]] - total / Double(m - k + 1)).norm <= parkedRadiusM {
                m += 1
                total += raw[idx[m]]
            }
            if t[idx[m]] - t[idx[k]] >= parkedS {
                for j in idx[k]...idx[m] { out[j] = outside[j] }
            }
            k = m + 1
        }
        return out
    }

    static func segments(_ cuts: [Bool]) -> [Int] {
        var s = 0
        return cuts.map { s += $0 ? 1 : 0; return s }
    }

    static func glitchIslands(_ raw: [Point], _ good: [Bool], _ t: [Double], _ cuts: [Bool]) -> [Bool] {
        var out = Array(repeating: false, count: raw.count)
        let idx = good.indices.filter { good[$0] }
        if idx.count < 3 { return out }
        let seg = segments(cuts)
        var starts: [Int] = []
        for k in 0..<idx.count - 1 {
            let a = idx[k], b = idx[k + 1]
            if (raw[b] - raw[a]).norm > maxSpeed * (t[b] - t[a]) + 0.3 && seg[b] == seg[a] { starts.append(k) }
        }
        if starts.count < 2 { return out }
        for (a, b) in zip(starts.dropLast(), starts.dropFirst()) {
            let lo = idx[a + 1], hi = idx[b]
            if t[hi] - t[lo] <= glitchMaxS {
                let before = raw[idx[a]], after = raw[idx[b + 1]]
                let gap = t[idx[b + 1]] - t[idx[a]]
                if (after - before).norm <= maxSpeed * gap + 0.3 { for j in lo...hi { out[j] = true } }
            }
        }
        return out
    }

    static func speedOutliers(_ raw: [Point], _ ground: [Bool], _ t: [Double], _ cuts: [Bool]) -> [Bool] {
        var out = Array(repeating: false, count: raw.count)
        var last: Int? = nil
        let seg = segments(cuts)
        for i in raw.indices where ground[i] {
            if let l = last, seg[i] == seg[l] {
                let dt = t[i] - t[l]
                if dt <= maxGapS && (raw[i] - raw[l]).norm > maxSpeed * dt + 0.3 { out[i] = true; continue }
            }
            last = i
        }
        return out
    }

    static func bridge(_ raw: [Point], _ good: [Bool], _ t: [Double], _ cuts: [Bool]) -> [Point] {
        var xy = Array(repeating: Point.nan, count: raw.count)
        let idx = good.indices.filter { good[$0] }
        for i in idx { xy[i] = raw[i] }
        let seg = segments(cuts)
        for (a, b) in zip(idx.dropLast(), idx.dropFirst()) where b - a > 1 && t[b] - t[a] <= maxGapS && seg[a] == seg[b]
            && (raw[b] - raw[a]).norm <= bridgeMaxSpeed * (t[b] - t[a]) {
            for k in a + 1..<b {
                let w = (t[k] - t[a]) / (t[b] - t[a])
                xy[k] = (1 - w) * raw[a] + w * raw[b]
            }
        }
        for i in cuts.indices where cuts[i] { xy[i] = .nan }
        return xy
    }

    /// Source tag of each floor position (position_sources).
    public static func positionSources(_ tr: Track) -> [String] {
        tr.xy.indices.map { i in
            let have = tr.xy[i].isFinite
            if have && tr.seen[i] && !tr.airborne[i] { return Provenance.measured }
            return have ? Provenance.interpolated : ""
        }
    }
}

public enum Provenance {
    public static let measured = "measured", interpolated = "interpolated", derived = "derived", manual = "manual"
    public static let all = [measured, interpolated, derived, manual]
    public static let labelZH = [measured: "实测", interpolated: "插值", derived: "推算", manual: "人工"]
    public static let meaningZH = [measured: "模型在这一帧直接检测到的", interpolated: "短暂丢失后补出来的",
                                   derived: "用几何或运动规律算出来的", manual: "人工标注或确认的"]

    public static func legend() -> JSON {
        .object(all.map { ($0, .string("\(labelZH[$0]!)：\(meaningZH[$0]!)")) })
    }

    /// Fraction of each kind ("" = no value).
    public static func share(_ sources: [String]) -> [String: Double] {
        let items = sources.filter { !$0.isEmpty }
        let n = items.count
        return Dictionary(uniqueKeysWithValues: all.map { k in
            (k, n > 0 ? PyMath.round(Double(items.filter { $0 == k }.count) / Double(n), 4) : 0.0)
        })
    }
}
