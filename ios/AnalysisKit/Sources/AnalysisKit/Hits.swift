// When was the shuttle hit, and by whom (hits.py): kinks of the shuttle track and fast wrists
// near it give candidates; the hits are the set with the largest total evidence in which a
// rally's hits alternate between the two halves of the court.
import Foundation

public enum Hits {
    public static let windowS = 0.134, interpS = 0.2, gapMaxS = 0.47, minGapS = 0.27
    public static let rallyGapS = 2.5
    public static let minRallyHits = 2
    public static let sameSideMinS = 0.6, sameSideCost = 1.0
    public static let refBHFrac = 0.22
    public static let dvThr = 5.0, turnThr = 1.0, turnCos = 0.5, minSpeed = 0.5
    public static let weak = 0.4, kinkCap = 3.0
    public static let edgeBH = 0.7
    public static let edgeKink = ["start": 1.5, "end": 1.0]
    public static let edgeAfterS = 0.1
    public static let wristThr = 2.5, reachBH = 1.3, wristSyncS = 0.1
    public static let wKink = 1.0, wWrist = 0.5, wDist = 1.0, bias = 0.8
    public static let wModel = 2.0, wSide = 1.0, sideS = 0.2
    public static let kptThr = 0.3
    public static let refineS = 0.067, refineFitS = 0.27, refineGain = 4.0

    @inline(__always) static func pyRound(_ x: Double) -> Int { Int(x.rounded(.toNearestOrEven)) }

    // MARK: inputs

    public struct ShuttleTrack {
        public var xy: [Point]  // NaN where not seen; index = video frame
        public var source: [String]
        public var seen: [Bool] { xy.map { $0.x.isFinite } }
        public init(xy: [Point], source: [String]) { self.xy = xy; self.source = source }
    }

    /// load_shuttle on the rows of `badminton shuttle` (with their Source column).
    public static func shuttleTrack(_ rows: [ShuttleRow], measured: [Bool]?, frames nFrames: Int? = nil) -> ShuttleTrack {
        let n = max((rows.map(\.frame).max() ?? -1) + 1, nFrames ?? 0)
        var xy = [Point](repeating: .nan, count: n), src = [String](repeating: "", count: n)
        for (k, r) in rows.enumerated() where r.visible != 0 {
            xy[r.frame] = Point(Double(r.x), Double(r.y))
            src[r.frame] = measured.map { $0[k] ? Provenance.measured : Provenance.interpolated } ?? Provenance.measured
        }
        return ShuttleTrack(xy: xy, source: src)
    }

    public struct PlayerSignals {
        public var id: Int
        public var side: Int
        public var wrists: [(Point, Point)]
        public var bodyH: [Double]
        public var measured: [Bool]
        public var name: String = ""
        public var feet: [Point]
    }

    /// Wrists and body height of every tracked player on the video's frame axis.
    public static func playerSignals(_ data: SkeletonData, _ tracking: Tracking, frames n: Int) -> [PlayerSignals] {
        let frames = data.frame
        var out: [PlayerSignals] = []
        let stride = frames.count > 1 ? Int(PyMath.median(zip(frames.dropFirst(), frames).map { Double($0 - $1) })) : 1
        for tr in tracking.tracks {
            var w0 = [Point](repeating: .nan, count: n), w1 = w0, feet = w0
            var bh = [Double](repeating: .nan, count: n)
            for i in tr.detIndex.indices where tr.detIndex[i] >= 0 {
                let f = frames[i], p = tr.detIndex[i]
                if f >= n { continue }
                if data.scores[i][p][9] >= kptThr { w0[f] = data.keypoints[i][p][9] }
                if data.scores[i][p][10] >= kptThr { w1[f] = data.keypoints[i][p][10] }
                let b = data.bbox[i][p]
                bh[f] = b[3] - b[1]
                feet[f] = Point((b[0] + b[2]) / 2, b[3])
            }
            let measured = (0..<n).map { w0[$0].x.isFinite || w1[$0].x.isFinite }
            let g = max(2, 2 * stride)
            w0 = interpGaps(w0, maxGap: g); w1 = interpGaps(w1, maxGap: g)
            out.append(PlayerSignals(id: tr.id, side: tr.side, wrists: Array(zip(w0, w1)), bodyH: uprightHeight(bh),
                                     measured: measured, name: tr.name, feet: interpGaps(feet, maxGap: g)))
        }
        return out
    }

    /// np.interp(x, xp, fp) with xp increasing.
    static func interp(_ x: [Int], _ xp: [Int], _ fp: [Double]) -> [Double] {
        x.map { v in
            if v <= xp[0] { return fp[0] }
            if v >= xp[xp.count - 1] { return fp[fp.count - 1] }
            var lo = 0, hi = xp.count - 1
            while hi - lo > 1 { let m = (lo + hi) / 2; if xp[m] <= v { lo = m } else { hi = m } }
            let t = Double(v - xp[lo]) / Double(xp[hi] - xp[lo])
            return fp[lo] + t * (fp[hi] - fp[lo])
        }
    }

    /// Standing body height: 80th percentile of the box height in a 91-frame window.
    static func uprightHeight(_ bh: [Double], window: Int = 91) -> [Double] {
        let n = bh.count
        var out = [Double](repeating: .nan, count: n)
        guard bh.contains(where: { $0.isFinite }) else { return out }
        let h = window / 2
        for i in 0..<n {
            let seg = bh[max(0, i - h)..<min(n, i + h + 1)].filter { $0.isFinite }
            if !seg.isEmpty { out[i] = PyMath.percentile(seg, 80) }
        }
        let good = out.indices.filter { out[$0].isFinite }, bad = out.indices.filter { !out[$0].isFinite }
        if !bad.isEmpty { for (i, v) in zip(bad, interp(bad, good, good.map { out[$0] })) { out[i] = v } }
        return out
    }

    /// Linear interpolation over runs of NaN of up to maxGap frames (interior only).
    static func interpGaps(_ xy: [Point], maxGap: Int) -> [Point] {
        var out = xy
        let seen = xy.indices.filter { xy[$0].x.isFinite }
        for (a, b) in zip(seen, seen.dropFirst()) where b - a > 1 && b - a <= maxGap + 1 {
            for f in a + 1..<b {
                let w = Double(f - a) / Double(b - a)
                out[f] = (1 - w) * xy[a] + w * xy[b]
            }
        }
        return out
    }

    // MARK: signals

    /// Forget positions the track sits on for minFrames frames or more in total (same pixel).
    static func dropStatic(_ s: ShuttleTrack, minFrames: Int = 12) -> ShuttleTrack {
        var counts: [SIMD2<Int>: Int] = [:]
        func key(_ p: Point) -> SIMD2<Int> { SIMD2(Int(p.x.rounded(.toNearestOrEven)), Int(p.y.rounded(.toNearestOrEven))) }
        for p in s.xy where p.x.isFinite { counts[key(p), default: 0] += 1 }
        var out = s
        for i in s.xy.indices where s.xy[i].x.isFinite && counts[key(s.xy[i])]! >= minFrames { out.xy[i] = .nan; out.source[i] = "" }
        return out
    }

    static func localScale(_ players: [PlayerSignals], _ xy: [Point], frameH: Double) -> [Double] {
        let n = xy.count
        var out = [Double](repeating: refBHFrac * frameH, count: n)
        guard !players.isEmpty else { return out }
        let d = players.map { wristDistance($0, xy) }
        var ok = [Bool](repeating: false, count: n)
        for i in 0..<n {
            var k = 0
            for p in 1..<players.count where d[p][i] < d[k][i] { k = p }
            let near = players[k].bodyH[i]
            if d[k][i].isFinite && near.isFinite { out[i] = near; ok[i] = true }
        }
        let good = (0..<n).filter { ok[$0] }, bad = (0..<n).filter { !ok[$0] }
        if !good.isEmpty && !bad.isEmpty { for (i, v) in zip(bad, interp(bad, good, good.map { out[$0] })) { out[i] = v } }
        return out
    }

    /// >= 1 means "hit": velocity change or direction turn (body heights / s).
    static func kinkScore(_ vin: Point, _ vout: Point) -> Double {
        let sIn = vin.norm, sOut = vout.norm
        if min(sIn, sOut) < minSpeed { return 0 }
        var score = (vout - vin).norm / dvThr
        let cos = (vin.x * vout.x + vin.y * vout.y) / (sIn * sOut)
        if cos < turnCos { score = max(score, (1 - cos) * min(sIn, sOut) / turnThr) }
        return score
    }

    static func kinkSeries(_ s: ShuttleTrack, fps: Double, scale: [Double]) -> ([Double], [Bool]) {
        let n = s.xy.count
        let d = max(2, pyRound(windowS * fps))
        let xy = interpGaps(s.xy, maxGap: pyRound(interpS * fps))
        var score = [Double](repeating: 0, count: n)
        if n > 2 * d {
            for i in d..<(n - d) where xy[i - d].x.isFinite && xy[i].x.isFinite && xy[i + d].x.isFinite {
                let k = fps / Double(d) / scale[i]
                score[i] = kinkScore((xy[i] - xy[i - d]) * k, (xy[i + d] - xy[i]) * k)
            }
        }
        var inGap = [Bool](repeating: false, count: n)
        let seen = s.seen
        let idx = seen.indices.filter { seen[$0] }
        for (a, b) in zip(idx, idx.dropFirst()) {
            if !(2 <= b - a && Double(b - a) <= gapMaxS * fps) || a < 2 || b + 2 >= n { continue }
            if !(seen[a - 2] && seen[a - 1] && seen[a] && seen[b] && seen[b + 1] && seen[b + 2]) { continue }
            let mid = (a + b) / 2
            let k = fps / 2 / scale[mid]
            let sc = kinkScore((s.xy[a] - s.xy[a - 2]) * k, (s.xy[b + 2] - s.xy[b]) * k)
            if sc > score[a...b].max()! { score[mid] = sc; inGap[mid] = true }
        }
        return (score, inGap)
    }

    static func wristSpeed(_ p: PlayerSignals, fps: Double) -> [Double] {
        let n = p.wrists.count
        var out = [Double](repeating: 0, count: n)
        if n < 3 { return out }
        for i in 1..<(n - 1) {
            var v = 0.0
            for j in 0..<2 {
                let a = j == 0 ? p.wrists[i + 1].0 : p.wrists[i + 1].1, b = j == 0 ? p.wrists[i - 1].0 : p.wrists[i - 1].1
                var s = (a - b).norm * fps / 2
                if s.isNaN { s = 0 } else if s.isInfinite { s = Double.greatestFiniteMagnitude }
                v = max(v, s)
            }
            let r = v / p.bodyH[i]
            out[i] = r.isNaN ? 0 : (r.isInfinite ? (r > 0 ? Double.greatestFiniteMagnitude : -Double.greatestFiniteMagnitude) : r)
        }
        return out
    }

    static func wristDistance(_ p: PlayerSignals, _ xy: [Point]) -> [Double] {
        xy.indices.map { i in
            let a = (p.wrists[i].0 - xy[i]).norm, b = (p.wrists[i].1 - xy[i]).norm
            let d = min(a.isFinite ? a : .infinity, b.isFinite ? b : .infinity) / p.bodyH[i]
            return d.isFinite ? d : .infinity
        }
    }

    static func peaks(_ x: [Double], thr: Double, minGap: Int) -> [Int] {
        var out: [Int] = []
        var taken = [Bool](repeating: false, count: x.count)
        let order = x.indices.sorted { x[$0] != x[$1] ? x[$0] > x[$1] : $0 < $1 }
        for i in order {
            if x[i] < thr { break }
            if taken[max(0, i - minGap)..<min(x.count, i + minGap + 1)].contains(true) { continue }
            taken[i] = true
            out.append(i)
        }
        return out
    }

    // MARK: detection

    public struct Options {
        public var useWrist = true, alternate = true
        public var reachBH = Hits.reachBH, wristThr = Hits.wristThr, weak = Hits.weak
        public var wKink = Hits.wKink, wWrist = Hits.wWrist, wDist = Hits.wDist, bias = Hits.bias
        public var sameSideCost = Hits.sameSideCost
        public var classifier = "bounce"  // bounce, full, off
        public var model: TreeModel? = nil
        public var wModel = Hits.wModel
        public var sideModel: TreeModel? = nil
        public var wSide = Hits.wSide
        public var useSide = true
        public var refine = true
        public init() {}
    }

    public struct Candidate {
        public var frame: Int
        public var origin: String
        public var kink: Double
        public var inGap: Bool
        public var distBH: [Double]
        public var wrist: [Double]
        public var shuttleXY: Point?
        public var shuttleSource: String
        public var p: [String: Double] = [:]  // p_hit, p_bounce, p_none, p_near
    }

    static func candidates(_ s: ShuttleTrack, _ players: [PlayerSignals], fps: Double, frameH: Double, _ opts: Options) -> [Candidate] {
        let n = s.xy.count
        let gap = max(1, pyRound(minGapS * fps)), sync = max(1, pyRound(wristSyncS * fps))
        let xy = interpGaps(s.xy, maxGap: pyRound(gapMaxS * fps))
        let scale = localScale(players, xy, frameH: frameH)
        let (score, inGap) = kinkSeries(s, fps: fps, scale: scale)
        let speeds = players.map { wristSpeed($0, fps: fps) }, dists = players.map { wristDistance($0, xy) }
        func window(_ a: [Double], _ i: Int) -> ArraySlice<Double> { a[max(0, i - sync)..<min(a.count, i + sync + 1)] }
        var frames: [Int: String] = [:]
        for i in peaks(score, thr: opts.weak, minGap: max(1, gap / 2)) { frames[i] = "track" }
        var edge: [Int: Double] = [:]
        if !players.isEmpty {
            let seen = s.seen
            let lost = pyRound(gapMaxS * fps), after = max(1, pyRound(edgeAfterS * fps))
            let idx = seen.indices.filter { seen[$0] }
            var runs: [[Int]] = []
            for i in idx { if let l = runs.last?.last, i - l <= lost { runs[runs.count - 1].append(i) } else { runs.append([i]) } }
            for run in runs {
                let a = run[0], b = run[run.count - 1]
                if b - a < 3 { continue }
                for (i, j, kind) in [(a, min(a + 3, b), "start"), (b, max(b - 3, a), "end")] {
                    let speed = (xy[j] - xy[i]).norm * fps / Double(abs(j - i)) / scale[i]
                    let near = dists.map { $0[min(i, j)...max(i, j)].min()! }.min()!
                    let blocked = kind == "start" ? frames.keys.contains { i - gap < $0 && $0 <= i + after }
                                                  : frames.keys.contains { abs(i - $0) < gap }
                    if speed >= minSpeed && near <= edgeBH && !blocked { frames[i] = kind; edge[i] = edgeKink[kind]! }
                }
            }
        }
        if opts.useWrist {
            for k in players.indices {
                for i in peaks(speeds[k], thr: opts.wristThr, minGap: gap) {
                    if window(dists[k], i).min()! > opts.reachBH { continue }
                    if !frames.keys.contains(where: { abs(i - $0) < gap }) { frames[i] = "wrist" }
                }
            }
        }
        return frames.keys.sorted().map { i in
            let pos: Point? = xy[i].x.isFinite ? Point(PyMath.round(xy[i].x, 1), PyMath.round(xy[i].y, 1)) : nil
            return Candidate(frame: i, origin: frames[i]!, kink: edge[i] ?? score[i], inGap: inGap[i],
                             distBH: dists.map { window($0, i).min()! }, wrist: speeds.map { window($0, i).max()! },
                             shuttleXY: pos, shuttleSource: pos != nil ? (s.source[i].isEmpty ? Provenance.interpolated : s.source[i]) : "")
        }
    }

    /// > 0 means "player k hit the shuttle at candidate c" (k nil: nobody tracked).
    static func evidence(_ c: Candidate, _ k: Int?, _ o: Options) -> Double {
        var s = o.wKink * min(c.kink, kinkCap) - o.bias
        if o.classifier == "full", let p = c.p["p_hit"] { s += o.wModel * (2 * p - 1) }
        else if o.classifier == "bounce", let p = c.p["p_bounce"] { s -= o.wModel * p }
        guard let k = k else { return s }
        let d = c.distBH[k]
        if d > o.reachBH { return -.infinity }
        if o.useWrist { s += o.wWrist * min(c.wrist[k] / o.wristThr, 2.0) }
        return s - o.wDist * d
    }

    public struct Hit {
        public var frame: Int
        public var kink: Double = 0, inGap = false
        public var pHit: Double? = nil, pBounce: Double? = nil
        public var evidence: Double = 0
        public var shuttleXY: Point? = nil
        public var shuttleSource = ""
        public var wrist = 0.0, distBH = Double.nan
        public var player: Int? = nil  // index into the player signals
        public var playerID: Int? = nil
        public var side: String? = nil
        public var poseMeasured = false
        public var by = ""
        public var moved = 0
    }

    static func detect(_ s: ShuttleTrack, _ players: [PlayerSignals], fps: Double, frameH: Double, _ opts: Options,
                       frameW: Double?, axis: Point?) -> [Hit] {
        var cands = candidates(s, players, fps: fps, frameH: frameH, opts)
        if let m = opts.model, opts.classifier != "off", !cands.isEmpty {
            let X = candidateFeatures(cands, s, players, fps: fps, frameH: frameH, frameW: frameW ?? frameH * 16 / 9)
            for (r, row) in m.proba(X).enumerated() { for (k, name) in m.classes.enumerated() { cands[r].p["p_" + name] = row[k] } }
        }
        let gap = max(1, pyRound(minGapS * fps))
        let rallyGap = rallyGapS * fps, sameSide = sameSideMinS * fps
        var sides = Array(Set(players.map(\.side))).sorted()
        if sides.isEmpty { sides = [-1] }
        if opts.useSide, let sm = opts.sideModel, let axis = axis, sides == [0, 1], !cands.isEmpty {
            let pr = sm.proba(sideFeatures(cands, s, players, fps: fps, frameH: frameH, axis: axis))
            for r in cands.indices { cands[r].p["p_near"] = pr[r][0] }
        }
        var ev: [[(Double, Int?)]] = []
        for c in cands {
            var row: [(Double, Int?)] = []
            for sd in sides {
                let ks: [Int?] = sd >= 0 ? players.indices.filter { players[$0].side == sd }.map { $0 } : [nil]
                var bestE = -Double.infinity, bestK: Int? = nil, first = true
                for k in ks { let e = evidence(c, k, opts); if first || e > bestE { bestE = e; bestK = k; first = false } }
                if opts.useSide && sd >= 0, let pn = c.p["p_near"] {
                    bestE += opts.wSide * min(0.0, 2 * (sd == 0 ? pn : 1 - pn) - 1)
                }
                row.append((bestE, bestK))
            }
            ev.append(row)
        }
        let n = cands.count, S = sides.count
        var best = [[Double]](repeating: [Double](repeating: -.infinity, count: S), count: n)
        var prev = [[(Int, Int)?]](repeating: [(Int, Int)?](repeating: nil, count: S), count: n)
        for j in 0..<n {
            for si in 0..<S {
                let e = ev[j][si].0
                if !(e > 0) { continue }
                best[j][si] = e
                for i in 0..<j {
                    let dt = cands[j].frame - cands[i].frame
                    if dt < gap { continue }
                    for s0 in 0..<S {
                        var cost = 0.0
                        if opts.alternate && sides[si] >= 0 && s0 == si && Double(dt) <= rallyGap {
                            if Double(dt) < sameSide { continue }
                            cost = opts.sameSideCost
                        }
                        if best[i][s0] + e - cost > best[j][si] { best[j][si] = best[i][s0] + e - cost; prev[j][si] = (i, s0) }
                    }
                }
            }
        }
        var end: (Double, Int, Int)? = nil
        for j in 0..<n { for si in 0..<S where end == nil || best[j][si] > end!.0 { end = (best[j][si], j, si) } }
        guard let e0 = end, e0.0.isFinite else { return [] }
        var hits: [Hit] = []
        var node: (Int, Int)? = (e0.1, e0.2)
        while let (j, si) = node {
            let (e, k) = ev[j][si]
            let c = cands[j]
            var h = Hit(frame: c.frame, kink: c.kink, inGap: c.inGap, pHit: c.p["p_hit"], pBounce: c.p["p_bounce"], evidence: e,
                        shuttleXY: c.shuttleXY, shuttleSource: c.shuttleSource, player: k)
            if let k = k {
                let p = players[k]
                h.wrist = c.wrist[k]; h.distBH = c.distBH[k]; h.playerID = p.id; h.side = p.side == 0 ? "near" : "far"
                h.poseMeasured = p.measured[max(0, c.frame - 1)..<min(p.measured.count, c.frame + 2)].contains(true)
            }
            var parts: [String]
            if c.origin == "start" || c.origin == "end" { parts = ["track-" + c.origin] }
            else { parts = c.kink >= 1.0 ? ["track"] : (c.kink >= opts.weak ? ["track(weak)"] : []) }
            if opts.useWrist && k != nil && h.wrist >= opts.wristThr { parts.append("wrist") }
            h.by = parts.isEmpty ? "weak" : parts.joined(separator: "+")
            hits.append(h)
            node = prev[j][si]
        }
        return hits.reversed()
    }

    static func dropLoneHits(_ hits: [Hit], fps: Double, minHits: Int = minRallyHits) -> [Hit] {
        let gap = rallyGapS * fps
        var out: [Hit] = [], group: [Hit] = []
        for h in hits.sorted(by: { $0.frame < $1.frame }) {
            if let l = group.last, Double(h.frame - l.frame) > gap {
                if group.count >= minHits { out += group }
                group = []
            }
            group.append(h)
        }
        if group.count >= minHits { out += group }
        return out
    }

    /// Least-squares residual (sum over both coordinates) of pts on the columns of A (m x c).
    static func lstsqSSE(_ A: [[Double]], _ pts: [Point]) -> Double {
        let c = A[0].count
        var AtA = Matrix(c, c), atx = [Double](repeating: 0, count: c), aty = atx
        for (row, p) in zip(A, pts) {
            for a in 0..<c { for b in 0..<c { AtA[a, b] += row[a] * row[b] }; atx[a] += row[a] * p.x; aty[a] += row[a] * p.y }
        }
        guard let bx = AtA.solve(atx), let by = AtA.solve(aty) else { return .infinity }
        var s = 0.0
        for (row, p) in zip(A, pts) {
            var fx = 0.0, fy = 0.0
            for a in 0..<c { fx += row[a] * bx[a]; fy += row[a] * by[a] }
            s += (p.x - fx) * (p.x - fx) + (p.y - fy) * (p.y - fy)
        }
        return s
    }

    /// Move each hit to the frame where the shuttle's path bends most clearly.
    static func refineFrames(_ hits: [Hit], _ s: ShuttleTrack, fps: Double) -> [Hit] {
        let seen = s.seen, n = s.xy.count
        let r = max(1, pyRound(refineS * fps)), half = max(3, pyRound(refineFitS * fps))
        let order = hits.indices.sorted { hits[$0].frame < hits[$1].frame }
        let frames = order.map { hits[$0].frame }
        var out = hits
        for (pos, j) in order.enumerated() {
            let f = frames[pos]
            let lo = pos > 0 ? (frames[pos - 1] + f) / 2 + 1 : 0
            let hi = pos + 1 < frames.count ? (frames[pos + 1] + f) / 2 : n - 1
            var best = (refineGain, -1)
            let b0 = max(lo, f - r), b1 = min(hi, f + r)
            if b0 > b1 { continue }
            for b in b0...b1 {
                let i0 = max(lo, b - half), i1 = min(hi, b + half)
                if i0 > i1 { continue }
                let idx = (i0...i1).filter { $0 >= 0 && $0 < n && seen[$0] }
                if idx.filter({ $0 < b }).count < 3 || idx.filter({ $0 > b }).count < 3 { continue }
                let t = idx.map { Double($0 - b) }
                let pts = idx.map { s.xy[$0] }
                let one = t.map { [1, $0] }, two = t.map { [1, min($0, 0), max($0, 0)] }
                let q = lstsqSSE(one, pts) / max(lstsqSSE(two, pts), 1.0)
                if q > best.0 { best = (q, b) }
            }
            if best.1 >= 0 && best.1 != f { out[j].frame = best.1; out[j].moved = best.1 - f }
        }
        return out
    }

    /// Unit vector in the image from the near half to the far half along the middle of the court.
    public static func courtAxis(_ court: CourtCalibration?) -> Point? {
        guard let court = court else { return nil }
        let a = court.toImage(Point(Court.width / 2, Court.netY - 3)), b = court.toImage(Point(Court.width / 2, Court.netY + 3))
        let d = b - a, n = d.norm
        return n > 0 && n.isFinite ? d / n : nil
    }

    public struct Context {
        public var fps: Double, frameH: Double
        public var shuttle: ShuttleTrack
        public var players: [PlayerSignals]
        public var tracking: Tracking
        public var stride: Int
    }

    /// hits.run: the shuttle rows and the skeleton in, hits out.
    public static func run(rows: [ShuttleRow], measured: [Bool]?, data: SkeletonData, court: CourtCalibration?,
                           playersPerSide: Int, opts: Options = Options(), names: [Int: String] = [:],
                           tracking given: Tracking? = nil) -> ([Hit], Context) {
        let fps = data.fps, frameH = Double(data.frameSize.1)
        let shuttle = dropStatic(shuttleTrack(rows, measured: measured, frames: (data.frame.last ?? -1) + 1))
        let tracking = given ?? PlayerTracker.track(data, calib: court, playersPerSide: playersPerSide)
        var players = playerSignals(data, tracking, frames: shuttle.xy.count)
        for i in players.indices { players[i].name = names[players[i].id] ?? players[i].name }
        var hits = dropLoneHits(detect(shuttle, players, fps: fps, frameH: frameH, opts, frameW: Double(data.frameSize.0),
                                       axis: courtAxis(court)), fps: fps)
        if opts.refine { hits = refineFrames(hits, shuttle, fps: fps) }
        let stride = data.frame.count > 1 ? Int(PyMath.median(zip(data.frame.dropFirst(), data.frame).map { Double($0 - $1) })) : 1
        return (hits, Context(fps: fps, frameH: frameH, shuttle: shuttle, players: players, tracking: tracking, stride: stride))
    }

    /// hits_json: the saved form, every value with its source.
    public static func json(_ hits: [Hit], fps: Double, video: String = "", names: [Int: String] = [:]) -> JSON {
        let rows: [JSON] = hits.map { h in
            let src = Provenance.derived
            var e: [(String, JSON)] = [
                ("frame", .object([("value", .int(h.frame)), ("source", .string(src))])),
                ("time_s", .object([("value", .double(PyMath.round(Double(h.frame) / fps, 3))), ("source", .string(src))])),
                ("found_by", .string(h.by)),
            ]
            var sig: [(String, JSON)] = [("evidence", .r2(h.evidence)), ("kink", .r2(h.kink)), ("kink_across_gap", .bool(h.inGap)),
                                         ("wrist_speed_bh_per_s", .r2(h.wrist))]
            if let p = h.pHit { sig.append(("p_hit", .double(PyMath.round(p, 3)))) }
            if let p = h.pBounce { sig.append(("p_bounce", .double(PyMath.round(p, 3)))) }
            if h.moved != 0 { sig.append(("moved_to_track_bend_frames", .int(h.moved))) }
            e.append(("signals", .object(sig)))
            e.append(("shuttle_xy", .object([("value", h.shuttleXY.map { .doubles([$0.x, $0.y]) } ?? .null),
                                              ("source", h.shuttleSource.isEmpty ? .null : .string(h.shuttleSource))])))
            if let pid = h.playerID {
                e.append(("player", .object([("value", .int(pid)), ("name", .string(names[pid] ?? "")),
                                             ("side", h.side.map { .string($0) } ?? .null), ("source", .string(src)),
                                             ("wrist_distance_bh", .r2(h.distBH)),
                                             ("wrist_source", .string(h.poseMeasured ? Provenance.measured : Provenance.interpolated))])))
            } else {
                e.append(("player", .object([("value", .null), ("source", .null)])))
            }
            return .object(e)
        }
        return .object([("schema", .string("badminton.hits/1")), ("video", .string(video)), ("fps", .double(fps)),
                        ("sources", Provenance.legend()), ("hits", .array(rows))])
    }
}

// MARK: - trees (hit / bounce classifier, side model, physics model)

/// Gradient-boosted trees exported by scripts/train_*.py as JSON (hits.HitClassifier), evaluated here.
public struct TreeModel {
    struct Tree { var feature: [Int], threshold: [Double], left: [Int], right: [Int], value: [Double], missingLeft: [Bool], leaf: [Bool] }
    public let classes: [String]
    let columns: [Int]
    let baseline: [Double]
    let trees: [[Tree]]

    public init(json doc: JSON, features: [String]) throws {
        guard let fs = doc["features"]?.array?.compactMap(\.string), Set(fs).isSubset(of: Set(features)) else {
            throw CalibrationError(description: "model was trained on other features")
        }
        columns = fs.map { features.firstIndex(of: $0)! }
        baseline = (doc["baseline"]?.array ?? []).map { $0.double ?? 0 }
        classes = (doc["classes"]?.array ?? []).compactMap(\.string)
        func ints(_ j: JSON?) -> [Int] { (j?.array ?? []).map { $0.int ?? Int($0.double ?? 0) } }
        func dbls(_ j: JSON?) -> [Double] { (j?.array ?? []).map { $0.double ?? .nan } }
        func bools(_ j: JSON?) -> [Bool] { (j?.array ?? []).map { $0.bool ?? (($0.double ?? 0) != 0) } }
        trees = (doc["trees"]?.array ?? []).map { rnd in
            (rnd.array ?? []).map { t in
                Tree(feature: ints(t["feature"]), threshold: dbls(t["threshold"]), left: ints(t["left"]), right: ints(t["right"]),
                     value: dbls(t["value"]), missingLeft: bools(t["missing_left"]), leaf: bools(t["leaf"]))
            }
        }
    }

    /// (n, classes) probabilities.
    public func proba(_ Xall: [[Double]]) -> [[Double]] {
        Xall.map { xrow in
            let x = columns.map { xrow[$0] }
            var raw = baseline
            for rnd in trees {
                for (j, t) in rnd.enumerated() {
                    var node = 0
                    for _ in 0..<64 {
                        if t.leaf[node] { break }
                        let v = x[t.feature[node]]
                        let goLeft = v.isNaN ? t.missingLeft[node] : v <= t.threshold[node]
                        node = goLeft ? t.left[node] : t.right[node]
                    }
                    raw[j] += t.value[node]
                }
            }
            if raw.count == 1 { let p = 1 / (1 + exp(-raw[0])); return [p, 1 - p] }
            let m = raw.max()!
            let e = raw.map { exp($0 - m) }, s = e.reduce(0, +)
            return e.map { $0 / s }
        }
    }
}

extension Hits {
    public static let features: [String] = ["kink", "in_gap", "origin_track", "origin_start", "origin_end", "origin_wrist"]
        + [2, 4, 8].flatMap { d in ["speed_in", "speed_out", "cos", "vy_in", "vy_out"].map { "\($0)_\(d)" } }
        + ["seen_before", "seen_after", "seen_around", "run_before_s", "run_after_s"]
        + ["dist1", "dist2", "wrist_nearest", "wrist_reach_max", "n_reach", "n_close", "nearest_far",
           "height_bh", "body_h_frac", "x_frac", "y_frac", "prev_cand_s", "next_cand_s"]
    public static let sideFeatureNames = ["dist_near", "dist_far", "wrist_near", "wrist_far", "along_in", "along_out"]

    static func mean(_ a: ArraySlice<Bool>) -> Double { a.isEmpty ? .nan : Double(a.filter { $0 }.count) / Double(a.count) }

    static func candidateFeatures(_ cands: [Candidate], _ s: ShuttleTrack, _ players: [PlayerSignals], fps: Double,
                                  frameH: Double, frameW: Double) -> [[Double]] {
        let n = s.xy.count
        let xy = interpGaps(s.xy, maxGap: pyRound(interpS * fps))
        let seen = s.seen
        let scale = localScale(players, interpGaps(s.xy, maxGap: pyRound(gapMaxS * fps)), frameH: frameH)
        let k30 = fps / 30
        let frames = cands.map(\.frame)
        var runB = [Double](repeating: 0, count: n), runA = runB
        for i in 0..<n { runB[i] = seen[i] && i > 0 ? runB[i - 1] + 1 : (seen[i] ? 1 : 0) }
        for i in stride(from: n - 1, through: 0, by: -1) { runA[i] = seen[i] && i + 1 < n ? runA[i + 1] + 1 : (seen[i] ? 1 : 0) }
        return cands.enumerated().map { r, c in
            let i = c.frame
            var f: [Double] = [min(c.kink, 5.0), c.inGap ? 1 : 0] + ["track", "start", "end", "wrist"].map { c.origin == $0 ? 1 : 0 }
            for d30 in [2.0, 4.0, 8.0] {
                let d = max(1, pyRound(d30 * k30))
                var vals = [Double](repeating: .nan, count: 5)
                if d <= i && i < n - d && xy[i - d].x.isFinite && xy[i].x.isFinite && xy[i + d].x.isFinite {
                    let k = fps / Double(d) / scale[i]
                    let vi = (xy[i] - xy[i - d]) * k, vo = (xy[i + d] - xy[i]) * k
                    let si = vi.norm, so = vo.norm
                    vals = [si, so, si * so > 0 ? (vi.x * vo.x + vi.y * vo.y) / (si * so) : .nan, vi.y, vo.y]
                }
                f += vals
            }
            let w8 = pyRound(8 * k30), w20 = pyRound(20 * k30)
            f += [i > 0 ? mean(seen[max(0, i - w8)..<i]) : 0, i + 1 < n ? mean(seen[(i + 1)..<min(n, i + 1 + w8)]) : 0,
                  mean(seen[max(0, i - w20)..<min(n, i + w20 + 1)]),
                  min(runB[max(0, i - 1)], 2 * fps) / fps, min(runA[min(n - 1, i + 1)], 2 * fps) / fps]
            if !players.isEmpty && c.distBH.contains(where: { $0.isFinite }) {
                let o = c.distBH.indices.sorted { c.distBH[$0] != c.distBH[$1] ? c.distBH[$0] < c.distBH[$1] : $0 < $1 }
                let k = o[0], p = players[k]
                let reach = c.distBH.map { $0 <= reachBH }
                var height = Double.nan
                if xy[i].x.isFinite && p.feet[i].y.isFinite && p.bodyH[i] > 0 { height = (p.feet[i].y - xy[i].y) / p.bodyH[i] }
                let wr = c.wrist
                f += [min(c.distBH[o[0]], 5.0), o.count > 1 ? min(c.distBH[o[1]], 5.0) : 5.0, wr[k],
                      reach.contains(true) ? zip(wr, reach).filter { $0.1 }.map(\.0).max()! : 0,
                      Double(reach.filter { $0 }.count), Double(c.distBH.filter { $0 <= 0.6 }.count),
                      Double(p.side), height, p.bodyH[i] / frameH]
            } else {
                f += [Double](repeating: .nan, count: 9)
            }
            f += xy[i].x.isFinite ? [xy[i].x / frameW, xy[i].y / frameH] : [.nan, .nan]
            f += [r > 0 ? min(Double(i - frames[r - 1]) / fps, 3) : 3, r + 1 < frames.count ? min(Double(frames[r + 1] - i) / fps, 3) : 3]
            return f
        }
    }

    static func sideFeatures(_ cands: [Candidate], _ s: ShuttleTrack, _ players: [PlayerSignals], fps: Double,
                             frameH: Double, axis: Point) -> [[Double]] {
        let xy = interpGaps(s.xy, maxGap: pyRound(gapMaxS * fps))
        let n = xy.count
        let d = max(1, pyRound(sideS * fps))
        return cands.map { c in
            let i = c.frame
            var f: [(Double, Double)] = []
            for sd in [0, 1] {
                let ks = players.indices.filter { players[$0].side == sd }
                var k: Int? = nil
                for q in ks where k == nil || c.distBH[q] < c.distBH[k!] { k = q }
                f.append(k.map { (min(c.distBH[$0], 5.0), c.wrist[$0]) } ?? (5.0, 0.0))
            }
            var row = [f[0].0, f[1].0, f[0].1, f[1].1, .nan, .nan]
            let col = players.map { $0.bodyH[i] }.filter { $0.isFinite }
            let scale = col.isEmpty ? refBHFrac * frameH : col.reduce(0, +) / Double(col.count)
            if xy[i].x.isFinite {
                if i - d >= 0 && xy[i - d].x.isFinite { let v = xy[i] - xy[i - d]; row[4] = (v.x * axis.x + v.y * axis.y) / scale }
                if i + d < n && xy[i + d].x.isFinite { let v = xy[i + d] - xy[i]; row[5] = (v.x * axis.x + v.y * axis.y) / scale }
            }
            return row
        }
    }
}
