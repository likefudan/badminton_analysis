// Port of src/badminton/positioning.py (step 3): doubles positioning report for each pair.
import Foundation

public enum Positioning {
    public static let frontBackDeg = 60.0
    public static let sideBySideDeg = 30.0
    public static let roleMinS = 0.5
    public static let closeM = 1.5, farM = 4.5
    public static let gridM = 0.25
    public static let zones: [(String, String)] = ["front", "mid", "back"].flatMap { d in ["left", "right"].map { (d, $0) } }
    public static let zoneZH = ["front": "前场", "mid": "中场", "back": "后场", "left": "左", "right": "右"]
    public static let pairColors = ("#ff9f1c", "#c77dff")

    static func halfGrid(_ side: Int) -> [Point] {
        let xs = PyMath.arange(gridM / 2, Court.width, gridM)
        let ys = side == 0 ? PyMath.arange(gridM / 2, Court.netY, gridM) : PyMath.arange(Court.netY + gridM / 2, Court.length, gridM)
        return ys.flatMap { y in xs.map { Point($0, y) } }  // meshgrid(xs, ys).ravel(): rows = y
    }

    static func zone(_ p: Point, _ side: Int) -> String {
        let depth = side == 0 ? Court.netY - p.y : p.y - Court.netY
        let d = min(max(Int((depth / (Court.netY / 3)).rounded(.down)), 0), 2)
        let left = side == 0 ? p.x < Court.width / 2 : p.x > Court.width / 2
        return "\(["front", "mid", "back"][d])_\(left ? "left" : "right")"
    }

    /// Indices where `role` switches to a value then held >= minS of valid time (_debounced_changes).
    static func debouncedChanges(_ role: [Int], _ valid: [Bool], _ t: [Double], _ minS: Double) -> [Int] {
        let idx = valid.indices.filter { valid[$0] }
        if idx.isEmpty { return [] }
        let dt = t.count > 1 ? PyMath.medianStep(t) : 0.0
        var changes: [Int] = [], current: Int? = nil
        var k = 0
        while k < idx.count {
            let r = role[idx[k]]
            var m = k
            while m + 1 < idx.count && role[idx[m + 1]] == r { m += 1 }
            let held = Double(m - k + 1) * dt
            if held >= minS || (current == nil && m == idx.count - 1) {
                if let c = current, r != c { changes.append(idx[k]) }
                current = r
            }
            k = m + 1
        }
        return changes
    }

    public struct Report {
        public var json: JSON
        public var series: (angle: [Double], dist: [Double], ok: [Bool], gapPt: [Point])?
    }

    /// a, b: smoothed positions of the two partners, NaN when unknown (pair_report).
    public static func pairReport(_ a: [Point], _ b: [Point], side: Int, t: [Double], inPlay: [Bool],
                                  ids: (Int, Int), names: (String, String)) -> Report {
        let F = t.count
        let ok = (0..<F).map { inPlay[$0] && a[$0].isFinite && b[$0].isFinite }
        let n = ok.filter { $0 }.count
        let dt = t.count > 1 ? PyMath.medianStep(t) : 0.0
        var base: [(String, JSON)] = [("ids", .ints([ids.0, ids.1])), ("names", .array([.string(names.0), .string(names.1)])),
                                      ("side", .string(side == 0 ? "near" : "far")), ("analysed_s", .r2(Double(n) * dt))]
        if n == 0 {
            base.append(("note", .string("回合内两人同时可见的时间为 0")))
            return Report(json: .object(base), series: nil)
        }
        let d = (0..<F).map { b[$0] - a[$0] }
        let dist = d.map { hypot($0.x, $0.y) }
        let angle = d.map { atan2(abs($0.y), abs($0.x)) * (180.0 / Double.pi) }
        let fb = (0..<F).map { ok[$0] && angle[$0] > frontBackDeg }
        let sbs = (0..<F).map { ok[$0] && angle[$0] < sideBySideDeg }
        let trans = (0..<F).map { ok[$0] && !fb[$0] && !sbs[$0] }
        let aFront = (0..<F).map { side == 0 ? a[$0].y > b[$0].y : a[$0].y < b[$0].y }
        let aLeft = (0..<F).map { side == 0 ? a[$0].x < b[$0].x : a[$0].x > b[$0].x }
        let fbChanges = debouncedChanges(aFront.map { $0 ? 1 : 0 }, fb, t, roleMinS)
        let lrChanges = debouncedChanges(aLeft.map { $0 ? 1 : 0 }, sbs, t, roleMinS)

        let grid = halfGrid(side)
        var gapDist = Array(repeating: Double.nan, count: F), gapPt = Array(repeating: Point.nan, count: F)
        var shareA = Array(repeating: Double.nan, count: F)
        for i in 0..<F where ok[i] {
            var best = -Double.infinity, bestK = 0, closerA = 0
            for (k, g) in grid.enumerated() {
                let da = hypot(g.x - a[i].x, g.y - a[i].y), db = hypot(g.x - b[i].x, g.y - b[i].y)
                let near = min(da, db)
                if near > best { best = near; bestK = k }  // np.argmax: first maximum
                if da < db { closerA += 1 }
            }
            gapDist[i] = best; gapPt[i] = grid[bestK]
            shareA[i] = Double(closerA) / Double(grid.count)
        }
        let okIdx = (0..<F).filter { ok[$0] }
        let zs = okIdx.map { zone(gapPt[$0], side) }
        let zonePct: [(String, JSON)] = zones.map { (dz, lz) in
            let key = "\(dz)_\(lz)"
            return (key, .r1(100 * Double(zs.filter { $0 == key }.count) / Double(n)))
        }
        let y0 = side == 0 ? 0.0 : Court.netY
        let xe = PyMath.linspace(0, Court.width, 13), ye = PyMath.linspace(y0, y0 + Court.netY, 14)
        let gapHist = PyMath.histogram2d(okIdx.map { gapPt[$0] }, xe, ye)
        func pct(_ m: [Bool]) -> JSON { .r1(100 * Double(m.filter { $0 }.count) / Double(n)) }
        let minutes = Double(n) * dt / 60
        let fbN = fb.filter { $0 }.count
        let okDist = okIdx.map { dist[$0] }
        let meanShare = okIdx.map { shareA[$0] }.reduce(0, +) / Double(n)
        func meanXY(_ p: [Point]) -> JSON {
            let s = okIdx.reduce(Point(0, 0)) { $0 + p[$1] } / Double(n)
            return .array([.r2(s.x), .r2(s.y)])
        }
        let swaps = fbChanges.count + lrChanges.count
        let frontA = 100 * Double((0..<F).filter { fb[$0] && aFront[$0] }.count) / Double(max(1, fbN))
        let frontB = 100 * Double((0..<F).filter { fb[$0] && !aFront[$0] }.count) / Double(max(1, fbN))
        let formation: JSON = .object([("front_back", pct(fb)), ("side_by_side", pct(sbs)), ("transition", pct(trans))])
        let frontTime: JSON = .object([(names.0, .r1(frontA)), (names.1, .r1(frontB))])
        let perMinute: JSON = minutes > 0 ? .r2(Double(swaps) / minutes) : .double(0)
        let rotations: JSON = .object([
            ("front_back_swaps", .int(fbChanges.count)), ("left_right_swaps", .int(lrChanges.count)),
            ("per_minute", perMinute),
            ("front_back_swap_times_s", .array(fbChanges.map { JSON.r2(t[$0]) })),
            ("left_right_swap_times_s", .array(lrChanges.map { JSON.r2(t[$0]) })),
        ])
        let close = (0..<F).map { ok[$0] && dist[$0] < closeM }
        let far = (0..<F).map { ok[$0] && dist[$0] > farM }
        let meanDist = okDist.reduce(0, +) / Double(n)
        let spacing: JSON = .object([
            ("mean", .r2(meanDist)), ("median", .r2(PyMath.median(okDist))),
            ("p10", .r2(PyMath.percentile(okDist, 10))), ("p90", .r2(PyMath.percentile(okDist, 90))),
            ("too_close_pct", pct(close)), ("too_far_pct", pct(far)),
        ])
        let heatA = Movement.heatmap(okIdx.map { a[$0] }, side: side)
        let heatB = Movement.heatmap(okIdx.map { b[$0] }, side: side)
        let position: JSON = .object([("mean_xy", .array([meanXY(a), meanXY(b)])), ("heatmap", .array([heatA, heatB]))])
        let gaps = okIdx.map { gapDist[$0] }
        let gapRows: [JSON] = (0..<ye.count - 1).map { j in JSON.ints((0..<xe.count - 1).map { gapHist[$0][j] }) }
        let gapHeat: JSON = .object([
            ("x_edges", .doubles(xe.map { PyMath.npRound($0, 3) })), ("y_edges", .doubles(ye.map { PyMath.npRound($0, 3) })),
            ("counts", .array(gapRows)),
        ])
        let openCourt: JSON = .object([
            ("mean_gap_m", .r2(gaps.reduce(0, +) / Double(n))), ("p90_gap_m", .r2(PyMath.percentile(gaps, 90))),
            ("biggest_gap_zone_pct", .object(zonePct)), ("heatmap", gapHeat),
        ])
        let coverage: JSON = .object([(names.0, .r1(100 * meanShare)), (names.1, .r1(100 * (1 - meanShare)))])
        var fields = base
        fields.append(("formation_pct", formation))
        fields.append(("front_time_pct", frontTime))
        fields.append(("rotations", rotations))
        fields.append(("spacing_m", spacing))
        fields.append(("position", position))
        fields.append(("open_court", openCourt))
        // per rally, frames with both partners seen: [all, front-back, side-by-side, close, biggest hole per zone]
        let zoneKeys = zones.map { "\($0.0)_\($0.1)" }
        var zoneIdx = Array(repeating: -1, count: F)
        for (k, i) in okIdx.enumerated() { zoneIdx[i] = zoneKeys.firstIndex(of: zs[k]) ?? -1 }
        let rallyFrames: [JSON] = PyMath.runs(inPlay).map { (s, e) in
            var c = Array(repeating: 0, count: 4 + zoneKeys.count)
            for i in s..<e {
                if ok[i] { c[0] += 1 }
                if fb[i] { c[1] += 1 }
                if sbs[i] { c[2] += 1 }
                if close[i] { c[3] += 1 }
                if zoneIdx[i] >= 0 { c[4 + zoneIdx[i]] += 1 }
            }
            return .ints(c)
        }
        fields.append(("rally_frames", .array(rallyFrames)))
        fields.append(("coverage_pct", coverage))
        let json: JSON = .object(fields)
        return Report(json: json, series: (angle, dist, ok, gapPt))
    }

    /// One report per half that has exactly two tracked players (analyse_pairs).
    public static func analysePairs(_ tracking: Tracking, inPlay: [Bool]) -> [Report] {
        let t = tracking.timeS
        var out: [Report] = []
        for side in [0, 1] {
            let tracks = tracking.tracks.filter { $0.side == side }
            if tracks.count != 2 { continue }
            let a = tracks[0], b = tracks[1]
            let pa = Movement.smoothTrack(a.xy, t).0, pb = Movement.smoothTrack(b.xy, t).0
            out.append(pairReport(pa, pb, side: side, t: t, inPlay: inPlay, ids: (a.id, b.id),
                                  names: (a.name.isEmpty ? "球员 \(a.id)" : a.name, b.name.isEmpty ? "球员 \(b.id)" : b.name)))
        }
        return out
    }

    /// The zone where the biggest hole usually was (first of the largest shares, as Python's max()).
    public static func biggestGapZone(_ rep: JSON) -> String? {
        guard case let .object(z)? = rep["open_court"]?["biggest_gap_zone_pct"] else { return nil }
        var best: (String, Double)? = nil
        for (k, v) in z { if let d = v.double, best == nil || d > best!.1 { best = (k, d) } }
        return best?.0
    }

    /// Text lines as positioning.summary_lines prints them.
    public static func summaryLines(_ rep: JSON) -> [String] {
        let names = (rep["names"]?.array ?? []).compactMap(\.string).joined(separator: " / ")
        guard let f = rep["formation_pct"], let r = rep["rotations"], let s = rep["spacing_m"], let o = rep["open_court"],
              let zone = biggestGapZone(rep), let cov = rep["coverage_pct"], case let .object(covs) = cov else {
            return ["\(names)：\(rep["note"]?.string ?? "")"]
        }
        let parts = zone.split(separator: "_").map(String.init)
        func v(_ j: JSON?, _ k: String) -> Double { j?[k]?.double ?? .nan }
        func f0(_ x: Double) -> String { String(format: "%.0f", x) }
        func f1(_ x: Double) -> String { String(format: "%.1f", x) }
        let near = rep["side"]?.string == "near"
        return [
            "\(names)（\(near ? "近端" : "远端")，回合内 \(f0(v(rep, "analysed_s"))) 秒）",
            "  站位：前后 \(f0(v(f, "front_back")))%，左右 \(f0(v(f, "side_by_side")))%，过渡 \(f0(v(f, "transition")))%",
            "  轮转：前后换位 \(r["front_back_swaps"]?.int ?? 0) 次，左右换位 \(r["left_right_swaps"]?.int ?? 0) 次（每分钟 \(f1(v(r, "per_minute"))) 次）",
            "  搭档间距：平均 \(f1(v(s, "mean"))) 米（太近 \(f0(v(s, "too_close_pct")))%，太远 \(f0(v(s, "too_far_pct")))% 的时间）",
            "  最大空当：平均离最近的人 \(f1(v(o, "mean_gap_m"))) 米，最常出现在\(zoneZH[parts[0]]!)\(zoneZH[parts[1]]!)侧（\(f0(v(o["biggest_gap_zone_pct"], zone)))% 的时间）",
            "  各自覆盖：" + covs.map { "\($0.0) \(f0($0.1.double ?? .nan))%" }.joined(separator: "，"),
        ]
    }
}
