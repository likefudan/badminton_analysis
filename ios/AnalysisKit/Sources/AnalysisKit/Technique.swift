// Port of src/badminton/technique.py (逐拍分析): how each stroke was played — contact height, swing,
// body turn, jump, stance — per stroke type, compared with the pro reference the app ships
// (technique_ref_pro_near.json, built from FineBadminton-20K, Apache-2.0). Checked against
// scripts/export_golden_technique.py. See the Python module for what every number means.
import Foundation

public enum Technique {
    public static let schema = "badminton.technique/1"
    static let NOSE = 0, L_SH = 5, R_SH = 6, L_EL = 7, R_EL = 8, L_WR = 9, R_WR = 10
    static let L_HIP = 11, R_HIP = 12, L_KN = 13, R_KN = 14, L_AN = 15, R_AN = 16

    public static let overheadGroups = ["杀球", "高远/平高", "吊球"]
    public static let lowGroups = ["放网", "勾对角", "挑球", "推扑", "抽挡"]
    public static let groups = overheadGroups + lowGroups

    static let beforeS = 0.8, afterS = 0.4
    static let kptThr = 0.3
    static let minSeen = 0.7
    static let chainWin = (-0.5, 0.05)
    static let shuttleClear = 0.75
    static let contactSearchS = 0.25
    static let armSpeedS = 0.15
    static let shuttleNearT = 1.2
    static let wristPeakWin = (-0.15, 0.05)
    static let prepWin = (-0.6, -0.1)
    static let turnWin = (-0.6, 0.3)
    static let jumpBase = (-0.8, -0.5)
    static let jumpTop = (-0.15, 0.1)
    static let followS = 0.25
    static let prepSamples = 10
    static let minSmashes = 3
    static let rules: [(String, JSON)] = [("contact_low", .double(1.0)), ("turn_small", .double(0.25)), ("chain_tol_ms", .int(20))]
    static let contactLow = 1.0, turnSmall = 0.25, chainTolMs = 20.0

    public static let metricNames: [(String, String)] = [
        ("contact_height", "击球点高度（躯干长）"), ("elbow_deg", "击球时肘角（画面里）"),
        ("backswing_elbow", "引拍时肘高（躯干长）"), ("wrist_speed", "手腕最快速度（躯干长/秒）"),
        ("turn", "转体幅度"), ("jump", "起跳高度（躯干长）"), ("follow_through", "随挥幅度（躯干长）"),
        ("stance", "两脚间距（躯干长）"), ("knee_deg", "弯曲那条腿的膝角"), ("trunk_lean", "躯干前倾（度）"),
        ("disguise", "吊球像杀球的程度（越小越像）"),
    ]
    static let numeric = metricNames.map(\.0)
    static func metricName(_ k: String) -> String { metricNames.first { $0.0 == k }?.1 ?? k }
    public static let flagMetrics = ["contact_height", "stance", "knee_deg", "trunk_lean", "disguise"]

    static func isNoted(_ group: String, _ metric: String) -> Bool {
        flagMetrics.contains(metric) && !(group == "推扑" && metric == "contact_height")
    }

    static func isOverhead(_ g: String) -> Bool { overheadGroups.contains(g) }

    // MARK: numpy helpers

    /// numpy's sum of a float64 array: the identity 0.0 plus the pairwise sum (blocks of 8, unrolled),
    /// as np.sum / np.mean do it (so a sum of -0.0 is 0.0).
    static func npSum(_ a: ArraySlice<Double>) -> Double { 0.0 + pairwise(a) }

    static func pairwise(_ a: ArraySlice<Double>) -> Double {
        let n = a.count, s = a.startIndex
        if n < 8 {
            var r = -0.0
            for x in a { r += x }
            return r
        }
        if n <= 128 {
            var r = Array(a[s..<s + 8])
            var i = 8
            while i < n - n % 8 {
                for j in 0..<8 { r[j] += a[s + i + j] }
                i += 8
            }
            var res = ((r[0] + r[1]) + (r[2] + r[3])) + ((r[4] + r[5]) + (r[6] + r[7]))
            while i < n { res += a[s + i]; i += 1 }
            return res
        }
        var n2 = n / 2
        n2 -= n2 % 8
        return pairwise(a[s..<s + n2]) + pairwise(a[(s + n2)...])
    }

    /// Python's round(x, n) on a float, sign kept (round(-0.0001, 3) is -0.0, which json writes as -0.0).
    static func pyRound(_ x: Double, _ n: Int) -> Double {
        guard x.isFinite else { return x }
        return Double(String(format: "%.\(n)f", x)) ?? x
    }

    static func npMean(_ a: [Double]) -> Double { npSum(a[...]) / Double(a.count) }

    static func npStd(_ a: [Double]) -> Double {
        let m = npMean(a)
        let sq = a.map { ($0 - m) * ($0 - m) }
        return (npSum(sq[...]) / Double(a.count)).squareRoot()
    }

    static func median(_ v: [Double]) -> Double {
        let s = v.sorted(), n = s.count
        if n == 0 { return .nan }
        return n % 2 == 1 ? s[n / 2] : (s[n / 2 - 1] + s[n / 2]) / 2
    }

    /// np.interp(x, xp, fp, left, right) with numpy's arithmetic.
    static func interp(_ x: Double, _ xp: [Double], _ fp: [Double], left: Double? = nil, right: Double? = nil) -> Double {
        let n = xp.count
        if x.isNaN { return x }
        if x < xp[0] { return left ?? fp[0] }
        if x > xp[n - 1] { return right ?? fp[n - 1] }
        if x == xp[n - 1] { return fp[n - 1] }
        var lo = 0, hi = n - 1  // last j with xp[j] <= x
        while hi - lo > 1 {
            let mid = (lo + hi) / 2
            if xp[mid] <= x { lo = mid } else { hi = mid }
        }
        let j = lo
        if xp[j] == x { return fp[j] }
        let slope = (fp[j + 1] - fp[j]) / (xp[j + 1] - xp[j])
        var r = slope * (x - xp[j]) + fp[j]
        if r.isNaN {
            r = slope * (x - xp[j + 1]) + fp[j + 1]
            if r.isNaN && fp[j] == fp[j + 1] { r = fp[j] }
        }
        return r
    }

    /// np.argmin / np.argmax: first index of the smallest / largest (NaN wins, like numpy).
    static func argmin(_ v: [Double]) -> Int {
        var best = 0
        for i in v.indices {
            if v[i].isNaN { return i }
            if v[i] < v[best] { best = i }
        }
        return best
    }

    static func argmax(_ v: [Double]) -> Int {
        var best = 0
        for i in v.indices {
            if v[i].isNaN { return i }
            if v[i] > v[best] { best = i }
        }
        return best
    }

    static func npMax(_ v: [Double]) -> Double { v.contains(where: \.isNaN) ? .nan : v.max()! }
    static func npMin(_ v: [Double]) -> Double { v.contains(where: \.isNaN) ? .nan : v.min()! }

    static func degrees(_ r: Double) -> Double { r * (180.0 / Double.pi) }

    /// Angle at b in degrees (_angle).
    static func angle(_ a: Point, _ b: Point, _ c: Point) -> Double {
        let u = a - b, v = c - b
        let n = u.norm * v.norm
        if !n.isFinite || n == 0 { return .nan }
        let d = (u.x * v.x + u.y * v.y) / n
        return degrees(acos(min(max(d, -1), 1)))
    }

    static func mid(_ p: [Point], _ i: Int, _ j: Int) -> Point { (p[i] + p[j]) / 2 }

    static func between(_ t: [Double], _ lo: Double, _ hi: Double) -> [Bool] {
        let a = lo - 1e-9, b = hi + 1e-9
        return t.map { $0 >= a && $0 <= b }
    }

    static func at(_ t: [Double], _ s: Double) -> Int { argmin(t.map { abs($0 - s) }) }

    static func flat(_ m: [Bool]) -> [Int] { m.indices.filter { m[$0] } }

    /// (n, 2) -> (n,): np.linalg.norm(np.gradient(xy, axis=0), axis=-1) * fps.
    static func speed(_ xy: [Point], _ fps: Double) -> [Double] {
        let n = xy.count
        guard n >= 2 else { return Array(repeating: .nan, count: n) }
        var g = [Point](repeating: .zero, count: n)
        g[0] = xy[1] - xy[0]
        g[n - 1] = xy[n - 1] - xy[n - 2]
        if n > 2 { for i in 1..<n - 1 { g[i] = (xy[i + 1] - xy[i - 1]) / 2 } }
        return g.map { $0.norm * fps }
    }

    // MARK: smoothing

    /// Linear fill of the gaps of every joint (ends held), then a Savitzky-Golay smooth over ~0.1 s
    /// (fill_and_smooth). kp (n, 17), seen (n, 17); joints never seen stay NaN.
    public static func fillAndSmooth(_ kp: [[Point]], _ seen: [[Bool]], fps: Double) -> [[Point]] {
        var out = kp
        let n = kp.count
        guard n > 0 else { return out }
        var win = Int((0.1 * fps).rounded(.toNearestOrEven))
        win = max(5, win)
        if win % 2 == 0 { win += 1 }
        win = min(win, n % 2 == 1 ? n : n - 1)
        let coef: [Double]? = win >= 5 ? Movement.savgolCoeffs(window: win, order: 2) : nil
        let tt = (0..<n).map(Double.init)
        for j in 0..<17 {
            let ok = (0..<n).filter { seen[$0][j] && kp[$0][j].isFinite }
            if ok.isEmpty {
                for i in 0..<n { out[i][j] = .nan }
                continue
            }
            let xp = ok.map(Double.init)
            for d in 0..<2 {
                let fp = ok.map { kp[$0][j][d] }
                var col = tt.map { interp($0, xp, fp) }
                if let c = coef {
                    let h = win / 2
                    let pad = Array(repeating: col[0], count: h) + col + Array(repeating: col[n - 1], count: h)
                    for k in 0..<n {
                        var s = 0.0
                        for q in 0..<win { s += pad[k + q] * c[win - 1 - q] }
                        col[k] = s
                    }
                }
                for i in 0..<n { out[i][j][d] = col[i] }
            }
        }
        return out
    }

    // MARK: racket arm

    /// _track_pair: two points per frame whose labels may swap -> (racket, other) by continuity from k0.
    static func trackPair(_ P: [[Point]], _ S: [[Bool]], _ k0: Int, _ firstIsRacket: Bool) -> ([[Point]], [[Bool]]) {
        let n = P.count
        var out = [[Point]](repeating: [.nan, .nan], count: n)
        var outS = [[Bool]](repeating: [false, false], count: n)
        let order = firstIsRacket ? [0, 1] : [1, 0]
        out[k0] = [P[k0][order[0]], P[k0][order[1]]]
        outS[k0] = [S[k0][order[0]], S[k0][order[1]]]
        for step in [1, -1] {
            var last = out[k0]
            var prev: [Point] = [.nan, .nan]
            var k = k0 + step
            while k >= 0 && k < n {
                var pred = last
                for j in 0..<2 {
                    for d in 0..<2 where prev[j][d].isFinite { pred[j][d] = 2 * last[j][d] - prev[j][d] }
                }
                let pts = P[k]
                let ok = (0..<2).map { S[k][$0] && pts[$0].isFinite }
                var assigned: [Point] = [.nan, .nan]
                var got = [false, false]
                if ok[0] && ok[1] {
                    func nansum(_ a: Double, _ b: Double) -> Double { (a.isNaN ? 0 : a) + (b.isNaN ? 0 : b) }
                    let keep = nansum((pts[0] - pred[0]).norm, (pts[1] - pred[1]).norm)
                    let swap = nansum((pts[1] - pred[0]).norm, (pts[0] - pred[1]).norm)
                    assigned = keep <= swap ? pts : [pts[1], pts[0]]
                    got = [true, true]
                } else if ok[0] || ok[1] {
                    let p = pts[ok[0] ? 0 : 1]
                    let d = [(pred[0] - p).norm, (pred[1] - p).norm]
                    var slot = 0
                    if d[0].isFinite || d[1].isFinite {  // nanargmin
                        slot = d[0].isNaN ? 1 : (d[1].isNaN ? 0 : (d[1] < d[0] ? 1 : 0))
                    }
                    assigned[slot] = p
                    got = [slot == 0, slot == 1]
                }
                out[k] = assigned
                outS[k] = got
                for j in 0..<2 {
                    if got[j] { prev[j] = last[j]; last[j] = assigned[j] } else { prev[j] = .nan }
                }
                k += step
            }
        }
        return (out, outS)
    }

    /// assign_arms: R_SH / R_EL / R_WR become the racket arm (by the shuttle, height or speed at the
    /// hit, then continuity), plus the pose model's label of the racket wrist ("R" / "L" / "?").
    static func assignArms(_ kpIn: [[Point]], _ seenIn: [[Bool]], _ t: [Double], _ group: String,
                           _ shuttle: Point?) -> ([[Point]], [[Bool]], String) {
        var kp = kpIn, seen = seenIn
        let n = kp.count
        let both = (0..<n).map { seen[$0][L_WR] && seen[$0][R_WR] && kp[$0][L_WR].isFinite && kp[$0][R_WR].isFinite }
        let bi = flat(both)
        if bi.isEmpty { return (kp, seen, "?") }
        let k0 = bi[argmin(bi.map { abs(t[$0]) })]
        let wl = kp[k0][L_WR], wr = kp[k0][R_WR]
        var rIsRacket: Bool? = nil
        if let s = shuttle, s.isFinite {
            let dl = (wl - s).norm, dr = (wr - s).norm
            let torso = (mid(kp[k0], L_SH, R_SH) - mid(kp[k0], L_HIP, R_HIP)).norm
            let nearEnough = torso.isFinite && min(dl, dr) <= shuttleNearT * torso
            if nearEnough && min(dl, dr) <= shuttleClear * max(dl, dr) { rIsRacket = dr < dl }
        }
        if rIsRacket == nil && isOverhead(group) { rIsRacket = wr.y <= wl.y }
        if rIsRacket == nil {
            let nb = between(t, -armSpeedS, armSpeedS)
            let near = (0..<n).filter { nb[$0] && both[$0] }
            if near.count >= 2 {
                var moved = [0.0, 0.0]  // np.sum over axis 0 of an (m, 2) array: row after row
                for (a, b) in zip(near, near.dropFirst()) {
                    moved[0] += (kp[b][L_WR] - kp[a][L_WR]).norm
                    moved[1] += (kp[b][R_WR] - kp[a][R_WR]).norm
                }
                rIsRacket = moved[1] >= moved[0]
            } else {
                rIsRacket = wr.y <= wl.y
            }
        }
        let r = rIsRacket!
        let label = r ? "R" : "L"
        var chain: [Point]? = nil
        for (li, ri) in [(L_WR, R_WR), (L_EL, R_EL), (L_SH, R_SH)] {
            let P = (0..<n).map { [kp[$0][ri], kp[$0][li]] }
            let S = (0..<n).map { [seen[$0][ri], seen[$0][li]] }
            var first: Bool
            var k: Int
            if let ch = chain {
                let ok = (0..<n).filter { S[$0][0] && S[$0][1] && P[$0][0].isFinite && P[$0][1].isFinite && ch[$0].isFinite }
                if ok.isEmpty { continue }
                k = ok[argmin(ok.map { abs(t[$0]) })]
                first = (P[k][0] - ch[k]).norm <= (P[k][1] - ch[k]).norm
            } else {
                first = r
                k = k0
            }
            let (pair, pairS) = trackPair(P, S, k, first)
            for i in 0..<n {
                kp[i][ri] = pair[i][0]; kp[i][li] = pair[i][1]
                seen[i][ri] = pairS[i][0]; seen[i][li] = pairS[i][1]
            }
            chain = pair.map { $0[0] }
        }
        return (kp, seen, label)
    }

    // MARK: one stroke

    public struct Metrics {
        public var ok: Bool
        public var reason: String
        public var racketHand: String?
        public var metrics: [(String, JSON)] = []
        public var seenShare: Double?
        public var torsoPx: Double?
        public var prep: [[Point]]?  // (10, 17) preparation pose, for the disguise number

        mutating func set(_ k: String, _ v: JSON) {
            if let i = metrics.firstIndex(where: { $0.0 == k }) { metrics[i].1 = v } else { metrics.append((k, v)) }
        }

        func get(_ k: String) -> JSON? { metrics.first { $0.0 == k }?.1 }

        /// The fields stroke_metrics() returns, in its order (prep left out).
        var jsonFields: [(String, JSON)] {
            var o: [(String, JSON)] = [("ok", .bool(ok)), ("reason", .string(reason))]
            if let h = racketHand { o.append(("racket_hand", .string(h))) }
            o.append(("metrics", .object(metrics)))
            if let s = seenShare { o.append(("seen_share", .double(s))) }
            if let s = torsoPx { o.append(("torso_px", .double(s))) }
            return o
        }
    }

    static func num(_ v: Double?) -> JSON { v.map { .double($0) } ?? .null }

    /// stroke_metrics: the numbers of one stroke. kp (n, 17) with scores (n, 17) at t (s from the hit),
    /// sampled at `fps` (the skeleton's effective rate).
    public static func strokeMetrics(_ kpRaw0: [[Point]], _ sc: [[Double]], _ t0: [Double], fps: Double, group: String,
                                     shuttle: Point? = nil) -> Metrics {
        var t = t0
        let seen0 = sc.map { $0.map { $0 >= kptThr } }
        let (kpRaw, seen, hand) = assignArms(kpRaw0, seen0, t, group, shuttle)
        let wrist = R_WR, elbow = R_EL, shoulder = R_SH, otherSh = L_SH
        let core = [L_SH, R_SH, L_HIP, R_HIP]
        let kp = fillAndSmooth(kpRaw, seen, fps: fps)
        let n = kp.count
        if n < 5 || !kp.allSatisfy({ f in core.allSatisfy { f[$0].isFinite } }) {
            return Metrics(ok: false, reason: "击球前后没拍到这个人", racketHand: nil)
        }
        let need = core + [elbow, wrist]
        let seenShare = Double(seen.filter { f in need.allSatisfy { f[$0] } }.count) / Double(n)
        if seenShare < minSeen || !kp.allSatisfy({ f in need.allSatisfy { f[$0].isFinite } }) {
            return Metrics(ok: false, reason: "关节只有 \(String(format: "%.0f", seenShare * 100))% 的时间看得清", racketHand: hand,
                           seenShare: pyRound(seenShare, 2))
        }
        let up = -1.0
        let msh = kp.map { mid($0, L_SH, R_SH) }, mhip = kp.map { mid($0, L_HIP, R_HIP) }
        let torso = median(zip(msh, mhip).map { ($0 - $1).norm }.filter { !$0.isNaN })
        if !(torso > 0) { return Metrics(ok: false, reason: "量不出躯干长度", racketHand: nil) }
        var h = at(t, 0.0)
        var m = Metrics(ok: true, reason: "", racketHand: hand)
        var unclear = false
        if isOverhead(group) {
            let near = flat(between(t, -contactSearchS, contactSearchS))
            if near.isEmpty {
                unclear = true
                m.set("contact_shift_ms", .int(0)); m.set("contact_unclear", .bool(true))
            } else {
                let top = near[argmin(near.map { kp[$0][wrist].y })]
                if top == near.first! || top == near.last! {
                    unclear = true
                    m.set("contact_shift_ms", .int(0)); m.set("contact_unclear", .bool(true))
                } else {
                    h = top
                    m.set("contact_shift_ms", .int(Int((t[h] * 1000).rounded(.toNearestOrEven))))
                    m.set("contact_unclear", .bool(false))
                    let th = t[h]
                    t = t.map { $0 - th }
                }
            }
            if up * (kp[h][wrist].y - msh[h].y) < 0 && !unclear {
                return Metrics(ok: false, reason: "最高点时持拍手还在肩下面：多半不是高手位球，类型可能判错", racketHand: hand,
                               seenShare: pyRound(seenShare, 2))
            }
        }
        // contact_height is a numpy float in Python, so it is rounded the numpy way (below)
        m.set("contact_height", unclear ? .null : .double(up * (kp[h][wrist].y - msh[h].y) / torso))
        let sw = speed(kp.map { $0[wrist] }, fps)
        let chainM = between(t, chainWin.0, chainWin.1)
        let idx = flat(chainM)
        m.set("wrist_speed", idx.isEmpty ? .null : .double(npMax(idx.map { sw[$0] / torso })))

        if isOverhead(group) {
            m.set("elbow_deg", unclear ? .null : .double(angle(kp[h][shoulder], kp[h][elbow], kp[h][wrist])))
            let prep = flat(between(t, prepWin.0, prepWin.1))
            m.set("backswing_elbow", prep.isEmpty ? .null : .double(npMax(prep.map { up * (kp[$0][elbow].y - msh[$0].y) }) / torso))
            let parts: [(String, [Point])] = [("hip", mhip), ("shoulder", kp.map { $0[shoulder] }), ("elbow", kp.map { $0[elbow] })]
            let widx = unclear ? [] : flat(between(t, wristPeakWin.0, wristPeakWin.1))
            var peaks: [(String, Double)] = []
            if !idx.isEmpty {
                for (k, v) in parts {
                    let s = speed(v, fps)
                    peaks.append((k, t[idx[argmax(idx.map { s[$0] })]]))
                }
            }
            var early = false
            if !widx.isEmpty {
                peaks.append(("wrist", t[widx[argmax(widx.map { sw[$0] })]]))
                early = !idx.isEmpty && npMax(idx.map { sw[$0] }) > 1.2 * npMax(widx.map { sw[$0] })
                m.set("wrist_peak_early", .bool(early))
            }
            m.set("chain_ms", .object(peaks.map { ($0.0, .int(Int(($0.1 * 1000).rounded(.toNearestOrEven)))) }))
            if peaks.count == 4 && !early {
                let order = peaks.map(\.1)
                let tol = chainTolMs / 1000 + 0.5 / fps
                let inOrder = zip(order, order.dropFirst()).allSatisfy { $1 >= $0 - tol }
                m.set("chain_order_ok", .bool(inOrder && order[3] - order[0] >= 1.5 / fps))
            } else {
                m.set("chain_order_ok", .null)
            }
            let turn = flat(between(t, turnWin.0, turnWin.1))
            if turn.isEmpty {
                m.set("turn", .null)
            } else {
                let sx = turn.map { (kp[$0][shoulder].x - kp[$0][otherSh].x) / torso }
                m.set("turn", .double(npMax(sx) - npMin(sx)))
            }
            let ank = kp.map { ($0[L_AN].y + $0[R_AN].y) / 2 }
            let baseI = flat(between(t, jumpBase.0, jumpBase.1)), topI = flat(between(t, jumpTop.0, jumpTop.1))
            if ank.allSatisfy(\.isFinite) && !baseI.isEmpty && !topI.isEmpty {
                let base = median(baseI.map { ank[$0] })
                let top = npMin(topI.map { ank[$0] })
                let j = (base - top) / torso
                m.set("jump", .double(j > 0.0 ? j : 0.0))  // max(0.0, x), never -0.0
            } else {
                m.set("jump", .null)
            }
            let after = flat(between(t, 1e-9, followS))
            if t[n - 1] >= followS - 1 / fps && !after.isEmpty && !unclear {
                let dx = kp[h][wrist].x - kp[max(0, h - 2)][wrist].x
                let across: Double = dx > 0 ? 1 : (dx < 0 ? -1 : 1)
                m.set("follow_through", .double(npMax(after.map { across * (kp[$0][wrist].x - kp[h][wrist].x) }) / torso))
            } else {
                m.set("follow_through", .null)
            }
        } else {
            let a = kp[h][L_AN], b = kp[h][R_AN]
            m.set("stance", a.isFinite && b.isFinite ? .double((a - b).norm / torso) : .null)
            let knees = [(L_HIP, L_KN, L_AN), (R_HIP, R_KN, R_AN)].map { angle(kp[h][$0.0], kp[h][$0.1], kp[h][$0.2]) }.filter(\.isFinite)
            m.set("knee_deg", knees.isEmpty ? .null : .double(knees.min()!))
            let v = msh[h] - mhip[h]
            m.set("trunk_lean", .double(degrees(atan2(abs(v.x), -v.y))))
        }

        let sel = flat(between(t, prepWin.0, prepWin.1))
        if sel.count >= 2 {
            let ts = PyMath.linspace(prepWin.0, prepWin.1, prepSamples)
            var pose = [[Point]](repeating: [Point](repeating: .nan, count: 17), count: prepSamples)
            for j in 0..<17 {
                for d in 0..<2 {
                    let fp = (0..<n).map { (kp[$0][j][d] - mhip[$0][d]) / torso }
                    for (q, s) in ts.enumerated() { pose[q][j][d] = interp(s, t, fp) }
                }
            }
            m.prep = pose
        }
        m.metrics = m.metrics.map { k, v in
            guard case let .double(x) = v else { return (k, v) }
            return (k, .double(k == "contact_height" ? PyMath.npRound(x, 3) : pyRound(x, 3)))
        }
        m.seenShare = pyRound(seenShare, 2)
        m.torsoPx = pyRound(torso, 1)
        return m
    }

    /// [x0, y0, x1, y1] around every joint seen in the stroke window (player_box), nil under 4 joints.
    public static func playerBox(_ kp: [[Point]], _ sc: [[Double]]) -> [Int]? {
        var pts: [Point] = []
        for (f, s) in zip(kp, sc) { for j in 0..<17 where s[j] >= kptThr && f[j].isFinite { pts.append(f[j]) } }
        if pts.count < 4 { return nil }
        return [Int(pts.map(\.x).min()!.rounded(.down)), Int(pts.map(\.y).min()!.rounded(.down)),
                Int(pts.map(\.x).max()!.rounded(.up)), Int(pts.map(\.y).max()!.rounded(.up))]
    }

    // MARK: whole video

    /// stroke_window: the tracked player's keypoints and scores from 0.8 s before to 0.4 s after the hit,
    /// on the frames the skeleton was run on; t in seconds from the hit.
    static func strokeWindow(_ data: SkeletonData, rowOf: [Int], detIndex: [Int], hit: Int, fps: Double)
        -> ([[Point]], [[Double]], [Double]) {
        let lo = hit - Int((beforeS * fps).rounded(.toNearestOrEven)), hi = hit + Int((afterS * fps).rounded(.toNearestOrEven))
        var kp: [[Point]] = [], sc: [[Double]] = [], t: [Double] = []
        let nFrames = rowOf.count
        if lo <= hi {
            for f in lo...hi where f >= 0 && f < nFrames && rowOf[f] >= 0 {
                let r = rowOf[f]
                var k = [Point](repeating: .nan, count: 17), s = [Double](repeating: 0, count: 17)
                if r < detIndex.count, detIndex[r] >= 0 {
                    let d = detIndex[r]
                    k = data.keypoints[r][d]
                    s = data.scores[r][d]
                }
                kp.append(k); sc.append(s); t.append(Double(f - hit) / fps)
            }
        }
        return (kp, sc, t)
    }

    /// shuttle_at: median shuttle pixel position within 0.05 s of a frame.
    static func shuttleAt(_ px: [Point]?, frame: Int, fps: Double, halfS: Double = 0.05) -> Point? {
        guard let px else { return nil }
        let k = max(1, Int((halfS * fps).rounded(.toNearestOrEven)))
        let a = max(0, frame - k), b = min(px.count, frame + k + 1)
        guard a < b else { return nil }
        let seg = px[a..<b].filter(\.isFinite)
        if seg.isEmpty { return nil }
        return Point(median(seg.map(\.x)), median(seg.map(\.y)))
    }

    /// One analysed stroke (a row of technique.json).
    public struct Stroke {
        public var head: [(String, JSON)]  // frame … box
        public var playerID: Int
        public var group: String
        public var time: JSON
        public var type: String
        public var name: String
        public var m: Metrics
        public var notes: [String]? = nil
        public var percentiles: [(String, Int)]? = nil

        public var frame: Int { head.first { $0.0 == "frame" }?.1.int ?? 0 }
        public var box: [Int]? { head.first { $0.0 == "box" }?.1.array?.compactMap(\.int) }

        public var json: JSON {
            var o = head + m.jsonFields
            if let notes { o.append(("notes", .array(notes.map { .string($0) }))) }
            if let percentiles { o.append(("percentiles", .object(percentiles.map { ($0.0, .int($0.1)) }))) }
            return .object(o)
        }
    }

    /// analyse(): one result per stroke of the chosen groups and sides. `strokes` are the rows of
    /// strokes.json; `shuttle` pixel positions per video frame (NaN where not seen).
    public static func analyse(_ data: SkeletonData, tracking: Tracking, strokes: [JSON], fps: Double,
                               sides: [String] = ["near"], includeReview: Bool = false, reference: JSON? = nil,
                               shuttle: [Point]? = nil) -> [Stroke] {
        guard let lastFrame = data.frame.last else { return [] }
        var rowOf = [Int](repeating: -1, count: lastFrame + 1)
        for (i, f) in data.frame.enumerated() { rowOf[f] = i }
        let step = data.frame.count > 1 ? median(zip(data.frame.dropFirst(), data.frame).map { Double($0 - $1) }) : 1.0
        let fpsEff = fps / max(step, 1.0)
        var byID: [Int: Track] = [:]
        for tr in tracking.tracks where byID[tr.id] == nil { byID[tr.id] = tr }
        var out: [Stroke] = []
        let frames = data.frame.map(Double.init)
        for s in strokes {
            guard let g = s["group"]?.string, groups.contains(g), let side = s["side"]?.string, sides.contains(side),
                  includeReview || !(s["needs_review"]?.bool ?? false),
                  let pid = s["player_id"]?.int, let tr = byID[pid], let hit = s["frame"]?.int else { continue }
            let (kp, sc, t) = strokeWindow(data, rowOf: rowOf, detIndex: tr.detIndex, hit: hit, fps: fps)
            let m = strokeMetrics(kp, sc, t, fps: fpsEff, group: g, shuttle: shuttleAt(shuttle, frame: hit, fps: fps))
            let row = argmin(frames.map { abs($0 - Double(hit)) })
            let airborne: JSON = row < tr.airborne.count ? .bool(tr.airborne[row]) : .null
            let time = s["time_s"] ?? .double(pyRound(Double(hit) / fps, 3))
            let name = s["player_name"]?.string ?? ""
            let head: [(String, JSON)] = [
                ("frame", .int(hit)), ("time_s", time), ("player_id", .int(pid)), ("player_name", .string(name)),
                ("side", .string(side)), ("type", s["type"] ?? .null), ("group", .string(g)), ("type_prob", s["prob"] ?? .null),
                ("type_needs_review", .bool(s["needs_review"]?.bool ?? false)), ("airborne_at_hit", airborne),
                ("box", playerBox(kp, sc).map { .array($0.map { .int($0) }) } ?? .null),
            ]
            out.append(Stroke(head: head, playerID: pid, group: g, time: time, type: s["type"]?.string ?? "", name: name, m: m))
        }
        addDisguise(&out)
        for i in out.indices where out[i].m.ok {
            let (notes, pct) = flags(out[i].group, out[i].m.metrics, reference)
            out[i].notes = notes
            out[i].percentiles = pct
        }
        return out
    }

    /// add_disguise: per player, each drop's preparation against the mean smash preparation,
    /// over the smashes' own typical distance to it.
    static func addDisguise(_ rs: inout [Stroke]) {
        var order: [Int] = [], byPlayer: [Int: [Int]] = [:]
        for (i, r) in rs.enumerated() where r.m.prep != nil {
            if byPlayer[r.playerID] == nil { order.append(r.playerID) }
            byPlayer[r.playerID, default: []].append(i)
        }
        for pid in order {
            let mine = byPlayer[pid]!
            let smashes = mine.filter { rs[$0].group == "杀球" }.map { rs[$0].m.prep! }
            if smashes.count < minSmashes { continue }
            var mean = [[Point]](repeating: [Point](repeating: .nan, count: 17), count: prepSamples)
            for q in 0..<prepSamples {
                for j in 0..<17 {
                    for d in 0..<2 {  // np.nanmean over axis 0: plain sum in order
                        var s = 0.0, c = 0
                        for p in smashes where !p[q][j][d].isNaN { s += p[q][j][d]; c += 1 }
                        mean[q][j][d] = c > 0 ? s / Double(c) : .nan
                    }
                }
            }
            func dist(_ p: [[Point]]) -> Double {
                var v: [Double] = []
                for q in 0..<prepSamples { for j in 0..<17 { v.append((p[q][j] - mean[q][j]).norm) } }
                let ok = v.map { $0.isNaN ? 0 : $0 }
                return npSum(ok[...]) / Double(v.filter { !$0.isNaN }.count)
            }
            let spread = median(smashes.map(dist))
            if !(spread > 0) { continue }
            for i in mine where rs[i].group == "吊球" {
                rs[i].m.set("disguise", .double(pyRound(dist(rs[i].m.prep!) / spread, 2)))
            }
        }
    }

    // MARK: flags

    /// percentile_of: rough percentile of a value in a reference {p10, p25, p50, p75, p90}.
    public static func percentileOf(_ value: Double, _ ref: JSON) -> Double? {
        var ps: [Double] = [], vs: [Double] = []
        for p in [10, 25, 50, 75, 90] {
            if let v = ref["p\(p)"], v != .null, let d = v.double { ps.append(Double(p)); vs.append(d) }
        }
        if ps.count < 2 { return nil }
        if vs.last! == vs.first! { return 50.0 }
        return min(max(interp(value, vs, ps, left: 0, right: 100), 0), 100)
    }

    static func pyNumber(_ v: JSON) -> String {
        switch v {
        case let .int(i): return String(i)
        case let .double(d): return JSON.pyFloat(d)
        default: return v.serialized(indent: nil)
        }
    }

    /// flags_for: plain-language notes and per-metric percentiles.
    static func flags(_ group: String, _ m: [(String, JSON)], _ reference: JSON?) -> ([String], [(String, Int)]) {
        var notes: [String] = [], pct: [(String, Int)] = []
        func val(_ k: String) -> Double? { if case let .double(d)? = m.first(where: { $0.0 == k })?.1 { return d }; return nil }
        if isOverhead(group) && reference == nil {
            if let c = val("contact_height"), c < contactLow {
                notes.append("击球点偏低：手腕只高出肩 \(String(format: "%.2f", c)) 个躯干长")
            }
            if let tu = val("turn"), tu < turnSmall { notes.append("转体很少：肩线几乎没转过来") }
        }
        let ref = reference?["groups"]?[group]
        for (k, v) in m {
            guard let rk = ref?[k], !(group == "推扑" && k == "contact_height") else { continue }
            let x: Double
            switch v { case let .double(d): x = d; case let .int(i): x = Double(i); default: continue }
            guard let p = percentileOf(x, rk) else { continue }
            let rp = Int(p.rounded(.toNearestOrEven))
            pct.append((k, rp))
            if isNoted(group, k) && (p <= 10 || p >= 90) {
                let whereText = p <= 10 ? "偏低" : "偏高"
                notes.append("\(metricName(k)) \(pyNumber(v)) \(whereText)（参考的第 \(rp) 百分位，中位数 \(pyNumber(rk["p50"] ?? .null))）")
            }
        }
        return (notes, pct)
    }

    // MARK: files

    static func numbers(_ rs: [Stroke], _ k: String) -> [Double] {
        rs.compactMap { r -> Double? in
            switch r.m.get(k) { case let .double(d)?: return d; case let .int(i)?: return Double(i); default: return nil }
        }
    }

    /// summary(): per group, per player mean / std / n of every number and how steady they are.
    static func summary(_ results: [Stroke]) -> JSON {
        var out: [(String, JSON)] = []
        for g in groups {
            let rs = results.filter { $0.m.ok && $0.group == g }
            if rs.isEmpty { continue }
            let keys = numeric.filter { !numbers(rs, $0).isEmpty }
            var players: [(String, JSON)] = []
            var stds: [String: [(Int, Double)]] = [:]  // key -> (n, std) per player
            for pid in Set(rs.map(\.playerID)).sorted(by: { String($0) < String($1) }) {
                let mine = rs.filter { $0.playerID == pid }
                var pd: [(String, JSON)] = [("n", .int(mine.count)), ("name", .string(mine[0].name))]
                for k in keys {
                    let v = numbers(mine, k)
                    if v.isEmpty { continue }
                    let sd = pyRound(npStd(v), 3)
                    pd.append((k, .object([("mean", .double(pyRound(npMean(v), 3))), ("std", .double(sd)), ("n", .int(v.count))])))
                    stds[k, default: []].append((v.count, sd))
                }
                if isOverhead(g) {
                    let known = mine.compactMap { r -> Bool? in if case let .bool(b)? = r.m.get("chain_order_ok") { return b }; return nil }
                    if !known.isEmpty {
                        pd.append(("chain_order_ok_share", .double(pyRound(npMean(known.map { $0 ? 1.0 : 0.0 }), 2))))
                        pd.append(("chain_order_known", .int(known.count)))
                    }
                }
                players.append((String(pid), .object(pd)))
            }
            var steady: [(String, JSON)] = []
            for k in keys {
                let allv = numbers(rs, k)
                let within = (stds[k] ?? []).filter { $0.0 >= 3 }.map(\.1)
                if allv.count >= 6 && within.count >= 2 {
                    let sd = npStd(allv)
                    if sd > 0 { steady.append((k, .double(pyRound(npMean(within) / sd, 2)))) }
                }
            }
            out.append((g, .object([("n", .int(rs.count)), ("players", .object(players)), ("steadiness", .object(steady))])))
        }
        return .object(out)
    }

    /// reference_summary(): p10 / p50 / p90 (and n) of the noted numbers per group.
    static func referenceSummary(_ reference: JSON?) -> JSON {
        var out: [(String, JSON)] = []
        if case let .object(gs)? = reference?["groups"] {
            for (g, ms) in gs {
                guard case let .object(mm) = ms else { continue }
                var keep: [(String, JSON)] = []
                for (k, v) in mm where isNoted(g, k) {
                    guard case let .object(q) = v else { continue }
                    keep.append((k, .object(["p10", "p50", "p90", "n"].compactMap { name in q.first { $0.0 == name } })))
                }
                if !keep.isEmpty { out.append((g, .object(keep))) }
            }
        }
        return .object(out)
    }

    /// technique_json(): the whole technique.json.
    public static func json(_ results: [Stroke], fps: Double, video: String = "", inputs: JSON = .object([]),
                            reference: JSON? = nil, referenceName: String? = nil) -> JSON {
        .object([
            ("schema", .string(schema)), ("video", .string(video)), ("fps", .double(fps)), ("inputs", inputs),
            ("reference", referenceName.map { .string($0) } ?? .null), ("rules", .object(rules)),
            ("window_s", .array([.double(-beforeS), .double(afterS)])),
            ("metric_names", .object(metricNames.map { ($0.0, .string($0.1)) })),
            ("noted_metrics", .array(flagMetrics.map { .string($0) })),
            ("reference_summary", referenceSummary(reference)), ("summary", summary(results)),
            ("strokes", .array(results.map(\.json))),
        ])
    }

    /// The pro reference the app ships (technique_ref_pro_near.json, the same file as the Mac's).
    public static func bundledReference() -> JSON? {
        guard let url = Bundle.module.url(forResource: "technique_ref_pro_near", withExtension: "json"),
              let d = try? Data(contentsOf: url) else { return nil }
        return try? JSON.parse(String(decoding: d, as: UTF8.self))
    }
    public static let referenceFileName = "technique_ref_pro_near.json"

    // MARK: digest for the AI report

    /// digest(): the short version of a technique.json for review.py's summary.
    public static func digest(_ doc: JSON, maxExamples: Int = 4) -> JSON {
        let ref = doc["reference_summary"] ?? .object([])
        struct G { var n = 0; var values: [(String, [Double])] = []; var outside: [String: Int] = [:] }
        struct P { var id: JSON; var name: String; var side: JSON; var groups: [(String, G)] = []; var examples: [JSON] = [] }
        var players: [(String, P)] = []
        var skipped = 0
        for r in doc["strokes"]?.array ?? [] {
            guard r["ok"]?.bool == true else { skipped += 1; continue }
            let pidJ = r["player_id"] ?? .null
            let pid = pidJ.int.map(String.init) ?? pyNumber(pidJ)
            var pi = players.firstIndex { $0.0 == pid }
            if pi == nil {
                let nm = r["player_name"]?.string ?? ""
                players.append((pid, P(id: pidJ, name: nm, side: r["side"] ?? .null)))
                pi = players.count - 1
            }
            let group = r["group"]?.string ?? ""
            var p = players[pi!].1
            var gi = p.groups.firstIndex { $0.0 == group }
            if gi == nil { p.groups.append((group, G())); gi = p.groups.count - 1 }
            var g = p.groups[gi!].1
            g.n += 1
            for k in flagMetrics where isNoted(group, k) {
                if let v = r["metrics"]?[k] {
                    var x: Double? = nil
                    if case let .double(d) = v { x = d } else if case let .int(i) = v { x = Double(i) }
                    if let x {
                        if let vi = g.values.firstIndex(where: { $0.0 == k }) { g.values[vi].1.append(x) } else { g.values.append((k, [x])) }
                    }
                }
                if let pc = r["percentiles"]?[k]?.double, pc <= 10 || pc >= 90 { g.outside[k, default: 0] += 1 }
            }
            p.groups[gi!].1 = g
            if let notes = r["notes"]?.array, !notes.isEmpty, p.examples.count < maxExamples {
                p.examples.append(.object([("time_s", r["time_s"] ?? .null), ("type", r["type"] ?? .null), ("notes", .array(notes))]))
            }
            players[pi!].1 = p
        }
        let ps: [JSON] = players.map { _, p in
            let gs: [(String, JSON)] = p.groups.map { gname, g in
                let ms: [(String, JSON)] = g.values.map { k, v in
                    (k, .object([("median", .double(pyRound(median(v), 2))),
                                 ("pro_median", ref[gname]?[k]?["p50"] ?? .null),
                                 ("outside_pro_range", .int(g.outside[k] ?? 0))]))
                }
                return (gname, .object([("n", .int(g.n)), ("metrics", .object(ms))]))
            }
            return .object([("id", p.id), ("name", .string(p.name)), ("side", p.side), ("groups", .object(gs)),
                            ("examples", .array(p.examples))])
        }
        let hasRef: Bool = { if case let .object(o) = ref { return !o.isEmpty }; return false }()
        return .object([("players", .array(ps)), ("skipped", .int(skipped)), ("has_reference", .bool(hasRef)),
                        ("metric_names", .object(flagMetrics.map { ($0, .string(metricName($0))) }))])
    }
}
