// Pick the shuttle's path among all of TrackNetV3's candidates (shuttle_path.py): static map,
// airspace mask, best-scoring path over time, still runs, flights over other courts, short gaps.
import Foundation

/// One candidate of a frame: heatmap pixels and its score (heatmap peak, or a reward when `scored`).
public struct ShuttleCandidate: Equatable {
    public var x: Double, y: Double, score: Double
    public init(_ x: Double, _ y: Double, _ score: Double) { self.x = x; self.y = y; self.score = score }
}

public enum ShuttlePath {
    public static let staticFrac = 0.05, staticSeconds = 1.0
    public static let staticCell = 8
    public static let minScore = 0.3
    public static let maxGap = 5
    public static let freeSpeed = 40.0, maxSpeed = 260.0, speedScale = 60.0
    public static let gapCost = 0.15
    public static let rewardOffset = 0.25
    public static let airHeightM = 9.0
    public static let stillExtent = 0.005, stillSeconds = 0.13
    public static let stillFrames = 8
    public static let groundMaxM = 50.0
    public static let gravity = 9.81
    public static let apexSeconds = 0.2, apexFit = 0.0015
    public static let awayRatio = 1.3, awayMarginM = 1.0
    public static let awayRounds = 3
    public static let awayRadius = 0.004
    public static let flightTol = 0.006

    /// Python's round() on a positive float -> Int (half to even).
    @inline(__always) static func pyRound(_ x: Double) -> Int { Int(x.rounded(.toNearestOrEven)) }

    public static func staticMinCount(_ rate: Double?) -> Int { pyRound(staticSeconds * (rate ?? 30.0)) }

    /// Grid of cells (8 heatmap pixels) where candidates sit too often, grown by one cell.
    public static func staticMap(_ candidates: [[ShuttleCandidate]], minCount: Int = 0, cell: Int = staticCell) -> [[Bool]] {
        let gh = 288 / cell + 1, gw = 512 / cell + 1
        var freq = [[Int]](repeating: [Int](repeating: 0, count: gw), count: gh)
        for c in candidates {
            var seen = Set<Int>()
            for p in c { seen.insert(Int((p.y / Double(cell)).rounded(.down)) * 1000 + Int((p.x / Double(cell)).rounded(.down))) }
            for k in seen { freq[k / 1000][k % 1000] += 1 }
        }
        let lim = staticFrac * Double(max(1, candidates.count))
        var hot = freq.map { $0.map { _ in false } }
        for y in 0..<gh { for x in 0..<gw { hot[y][x] = Double(freq[y][x]) > lim && freq[y][x] >= minCount } }
        var grown = hot
        for y in 0..<gh { for x in 0..<gw where hot[y][x] {
            if y + 1 < gh { grown[y + 1][x] = true }
            if y > 0 { grown[y - 1][x] = true }
            if x + 1 < gw { grown[y][x + 1] = true }
            if x > 0 { grown[y][x - 1] = true }
        } }
        return grown
    }

    static func isStatic(_ s: [[Bool]], _ x: Double, _ y: Double, cell: Int = staticCell) -> Bool {
        s[min(s.count - 1, Int(y / Double(cell)))][min(s[0].count - 1, Int(x / Double(cell)))]
    }

    /// The image of the volume above the court (plus margins) up to `height`: a convex polygon.
    public struct Airspace {
        public let hull: [Point]  // integer vertices, counter-clockwise; empty: everything
        public func contains(_ X: Double, _ Y: Double) -> Bool {
            guard hull.count >= 3 else { return true }
            let p = Point(Double(Int(X)), Double(Int(Y)))
            // cv2.fillConvexPoly also paints the outline: count pixels within half a pixel of an edge
            var inside = true
            for i in hull.indices {
                let a = hull[i], b = hull[(i + 1) % hull.count]
                let e = b - a, len = e.norm
                let cross = e.x * (p.y - a.y) - e.y * (p.x - a.x)
                if len > 0 && cross / len < -0.5 { inside = false; break }
            }
            return inside
        }
    }

    public static func airspace(_ cam: Camera, marginM: Double = 1.0, heightM: Double = airHeightM) -> Airspace {
        let (wi, _) = cam.size
        let w = Double(wi)
        var pts: [Point] = []
        for xv in PyMath.linspace(-marginM, Court.width + marginM, 9) {
            for yv in PyMath.linspace(-marginM - 1, Court.length + marginM + 1, 25) {
                for zv in PyMath.linspace(0, heightM, 10) {
                    let g = Vec3(xv, yv, zv)
                    if cam.depth(g) > 0.5 { pts.append(cam.project(g)) }
                }
            }
        }
        if pts.count < 4 { return Airspace(hull: []) }
        let clipped = pts.map { p -> Point in
            let x = Double(Float(min(max(p.x, -4 * w), 5 * w))), y = Double(Float(min(max(p.y, -4 * w), 5 * w)))
            return Point(x, y)
        }
        return Airspace(hull: convexHull(clipped).map { Point(Double(Int($0.x)), Double(Int($0.y))) })
    }

    /// Andrew's monotone chain, counter-clockwise in a y-down picture as seen with y up.
    static func convexHull(_ ptsIn: [Point]) -> [Point] {
        let pts = ptsIn.sorted { $0.x != $1.x ? $0.x < $1.x : $0.y < $1.y }
        guard pts.count > 2 else { return pts }
        func cross(_ o: Point, _ a: Point, _ b: Point) -> Double { (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x) }
        var lower: [Point] = [], upper: [Point] = []
        for p in pts {
            while lower.count >= 2 && cross(lower[lower.count - 2], lower[lower.count - 1], p) <= 0 { lower.removeLast() }
            lower.append(p)
        }
        for p in pts.reversed() {
            while upper.count >= 2 && cross(upper[upper.count - 2], upper[upper.count - 1], p) <= 0 { upper.removeLast() }
            upper.append(p)
        }
        return Array(lower.dropLast() + upper.dropLast())
    }

    /// How many times further the same shot moves between two processed frames than in 1080p at 30 fps.
    public static func speedUnit(_ frameWidth: Int, _ fps: Double?, _ frameStep: Int = 1) -> Double {
        let rate = fps.map { $0.rounded(.toNearestOrEven) / Double(frameStep) } ?? 30.0
        return (Double(frameWidth) / 1920) * (30.0 / rate)
    }

    /// Path state per processed frame: visible, x, y (video pixels).
    public typealias Path = [(v: Double, x: Double, y: Double)]

    /// choose_path: best-scoring path through the candidates (dynamic programming), taken
    /// as the best chain, then again on the frames it does not cover.
    public static func choosePath(_ candidates: [[ShuttleCandidate]], scale: (Double, Double), staticMap: [[Bool]]? = nil,
                                  mask: Airspace? = nil, speedUnit: Double = 1.0, scored: Bool = false) -> Path {
        let (sx, sy) = scale
        let free = freeSpeed * speedUnit, maxS = maxSpeed * speedUnit, sscale = speedScale * speedUnit
        let F = candidates.count
        var fr: [Int] = [], X: [Double] = [], Y: [Double] = [], rew: [Double] = []
        for (f, c) in candidates.enumerated() {
            for p in c {
                if !scored && p.score < minScore { continue }
                if let s = staticMap, isStatic(s, p.x, p.y) { continue }
                let x = p.x * sx, y = p.y * sy
                if let m = mask, !m.contains(x, y) { continue }
                fr.append(f); X.append(x); Y.append(y); rew.append(scored ? p.score : p.score - rewardOffset)
            }
        }
        var out: Path = Array(repeating: (0, 0, 0), count: F)
        let N = fr.count
        if N == 0 { return out }
        var best = rew, prev = [Int](repeating: -1, count: N)
        var lo = 0
        for i in 0..<N {
            let f = fr[i]
            while fr[lo] < f - maxGap { lo += 1 }
            var bestVal = -Double.infinity, bestJ = -1
            var any = false
            for j in lo..<N where fr[j] < f {
                let g = Double(f - fr[j])
                let dx = X[i] - X[j], dy = Y[i] - Y[j]
                let speed = (dx * dx + dy * dy).squareRoot() / g
                var val = -Double.infinity
                if speed <= maxS {
                    any = true
                    let over = max(0, speed - free) / sscale
                    val = best[j] - (over * over + gapCost * (g - 1)) + rew[i]
                }
                if bestJ < 0 || val > bestVal { bestVal = val; bestJ = j }
            }
            if bestJ < 0 || !any { continue }
            if bestVal > best[i] { best[i] = bestVal; prev[i] = bestJ }
        }
        var used = [Bool](repeating: false, count: F)
        var taken = [Bool](repeating: false, count: N)
        while true {
            var i = -1, v = -Double.infinity
            for k in 0..<N where !taken[k] && !used[fr[k]] && (i < 0 || best[k] > v) { i = k; v = best[k] }
            if i < 0 || !v.isFinite || v <= 0.5 { break }
            var chain: [Int] = []
            while i >= 0 && !used[fr[i]] { chain.append(i); i = prev[i] }
            if chain.count < 3 { for n in chain { taken[n] = true }; continue }
            for n in chain { out[fr[n]] = (1, X[n], Y[n]); used[fr[n]] = true; taken[n] = true }
            for k in 0..<N where used[fr[k]] { taken[k] = true }
        }
        return out
    }

    /// drop_still_runs: stretches of `minFrames` points or more that stay inside a box of
    /// `extent` pixels (and, with `onFloor`, whose pixel can be a point on the floor) are removed.
    public static func dropStillRuns(_ path: Path, extent: Double, minFrames: Int = stillFrames, maxGap: Int = maxGap,
                                     overlap: Bool = true, onFloor: ((Point) -> Bool)? = nil) -> Path {
        var out = path
        let seen = path.indices.filter { path[$0].v > 0 }
        var drop = [Bool](repeating: false, count: seen.count)
        var i = 0
        while i < seen.count {
            var lo = Point(path[seen[i]].x, path[seen[i]].y), hi = lo
            var j = i
            while j + 1 < seen.count && seen[j + 1] - seen[j] <= maxGap + 1 {
                let p = Point(path[seen[j + 1]].x, path[seen[j + 1]].y)
                let nlo = Point(min(lo.x, p.x), min(lo.y, p.y)), nhi = Point(max(hi.x, p.x), max(hi.y, p.y))
                if max(nhi.x - nlo.x, nhi.y - nlo.y) >= extent { break }
                lo = nlo; hi = nhi; j += 1
            }
            if j - i + 1 >= minFrames && (onFloor?((lo + hi) / 2) ?? true) {
                for k in i...j { drop[k] = true }
                i = overlap ? i + 1 : j + 1
            } else {
                i += 1
            }
        }
        for (k, f) in seen.enumerated() where drop[k] { out[f] = (0, 0, 0) }
        return out
    }

    /// floor_test: the pixel, taken as a point on the floor, is in front of the camera and within maxM of it.
    public static func floorTest(_ calib: CourtCalibration, _ cam: Camera, maxM: Double = groundMaxM) -> (Point) -> Bool {
        let eye = cam.center
        return { xy in
            let g = calib.toCourt(xy)
            return g.isFinite && cam.depth(Vec3(g.x, g.y, 0)) > 0 && ((g.x - eye.x) * (g.x - eye.x) + (g.y - eye.y) * (g.y - eye.y)).squareRoot() <= maxM
        }
    }

    static func rayBox(_ c: Vec3, _ dIn: Vec3, _ lo: Vec3, _ hi: Vec3) -> (Double, Double)? {
        var s0 = 0.0, s1 = Double.infinity
        var amax = -Double.infinity
        for k in 0..<3 {
            let d = abs(dIn[k]) < 1e-12 ? 1e-12 : dIn[k]
            let a = (lo[k] - c[k]) / d, b = (hi[k] - c[k]) / d
            amax = max(amax, min(a, b)); s1 = min(s1, max(a, b))
        }
        s0 = max(0.0, amax)
        return s1 > s0 ? (s0, s1) : nil
    }

    /// CourtDistance: how far along a pixel's ray the shuttle is, judged from gravity, and where
    /// that ray crosses this court's airspace.
    public struct CourtDistance {
        let calib: CourtCalibration, cam: Camera
        let lo: Vec3, hi: Vec3

        public init(_ calib: CourtCalibration, _ cam: Camera, marginM: Double = awayMarginM, heightM: Double = airHeightM) {
            self.calib = calib; self.cam = cam
            lo = Vec3(-marginM, -marginM - 1, 0)
            hi = Vec3(Court.width + marginM, Court.length + marginM + 1, heightM)
        }

        func ray(_ xy: Point) -> Vec3 {
            let uv = calib.undistort(xy)
            let d = cam.R.transposed * cam.kInv(uv)
            return d / d.norm
        }

        public func airspace(_ xy: Point) -> (Double, Double)? { rayBox(cam.center, ray(xy), lo, hi) }

        public func fromGravity(_ xy: Point, _ acc: Point) -> Double? {
            let c = cam.center, d = ray(xy)
            func pull(_ s: Double) -> Point {
                let p = c + s * d
                return (cam.project(p - Vec3(0, 0, 0.005)) - cam.project(p)) / 0.005 * gravity
            }
            let g = pull(1.0)
            let down = g / g.norm
            func along(_ v: Point) -> Double { v.x * down.x + v.y * down.y }
            let a = along(acc)
            if a <= 0 { return nil }
            var lo = 0.05, hi = 1000.0
            if along(pull(lo)) < a || along(pull(hi)) > a { return nil }
            for _ in 0..<50 {
                let mid = (lo * hi).squareRoot()
                if along(pull(mid)) > a { lo = mid } else { hi = mid }
            }
            return (lo * hi).squareRoot()
        }
    }

    static func chains(_ path: Path, maxGap: Int = maxGap) -> [[Int]] {
        let seen = path.indices.filter { path[$0].v > 0 }
        guard !seen.isEmpty else { return [] }
        var out: [[Int]] = [[seen[0]]]
        for f in seen.dropFirst() {
            if f - out[out.count - 1].last! > maxGap + 1 { out.append([f]) } else { out[out.count - 1].append(f) }
        }
        return out
    }

    /// Tops of flight: (frame, xy, acceleration px/s^2).
    static func flightTops(_ path: Path, rate: Double, width: Int) -> [(Int, Point, Point)] {
        let W = max(3, pyRound(apexSeconds * rate))
        var out: [(Int, Point, Point)] = []
        for ch in chains(path) {
            let inside = Set(ch)
            var best: (Int, Point, Point, Double)? = nil
            for k in ch {
                if k - W < ch[0] || k + W > ch[ch.count - 1] { continue }
                let win = (k - W...k + W).filter { inside.contains($0) }
                if Double(win.count) < 1.5 * Double(W) || path[k].y > win.map({ path[$0].y }).min()! { continue }
                let t = win.map { Double($0 - k) / rate }
                let cx = Poly.fit(t, win.map { path[$0].x }, 2), cy = Poly.fit(t, win.map { path[$0].y }, 2)
                var ss = 0.0
                for (i, f) in win.enumerated() {
                    let ex = path[f].x - Poly.val(cx, t[i]), ey = path[f].y - Poly.val(cy, t[i])
                    ss += ex * ex + ey * ey
                }
                let res = (ss / Double(win.count)).squareRoot()
                if res > apexFit * Double(width) { continue }
                let top = (k, Point(path[k].x, path[k].y), Point(2 * cx[0], 2 * cy[0]), res)
                if let b = best, k - b.0 <= W {
                    if res < b.3 { best = top }
                    continue
                }
                if let b = best { out.append((b.0, b.1, b.2)) }
                best = top
            }
            if let b = best { out.append((b.0, b.1, b.2)) }
        }
        return out
    }

    /// Frames of the path that belong to the same flight as frame k.
    static func flightAround(_ path: Path, _ k: Int, width: Int, maxGap: Int = maxGap) -> [Int] {
        let seen = path.indices.filter { path[$0].v > 0 }
        let i0 = seen.firstIndex { $0 >= k } ?? seen.count
        var frames = [k]
        for step in [1, -1] {
            var got = [k]
            var i = i0 + step
            while i >= 0 && i < seen.count && abs(seen[i] - got[got.count - 1]) <= maxGap + 1 {
                let f = seen[i]
                let recent = Array(got.suffix(6))
                let t = recent.map(Double.init)
                let deg = min(2, recent.count - 1)
                if deg >= 1 {
                    let px = Poly.val(Poly.fit(t, recent.map { path[$0].x }, deg), Double(f))
                    let py = Poly.val(Poly.fit(t, recent.map { path[$0].y }, deg), Double(f))
                    let last = path[recent[recent.count - 1]]
                    let move = Point(last.x - px, last.y - py).norm
                    if Point(path[f].x - px, path[f].y - py).norm > flightTol * Double(width) + 0.5 * move { break }
                }
                got.append(f)
                i += step
            }
            frames += got.dropFirst()
        }
        return frames.sorted()
    }

    /// Flights whose top is clearly not above this court: their frames.
    static func otherCourtFlights(_ path: Path, rate: Double, width: Int, dist: CourtDistance) -> [[Int]] {
        var out: [[Int]] = []
        for (k, xy, acc) in flightTops(path, rate: rate, width: width) {
            guard let span = dist.airspace(xy), let s = dist.fromGravity(xy, acc) else { continue }
            if s > span.1 * awayRatio || s < span.0 / awayRatio { out.append(flightAround(path, k, width: width)) }
        }
        return out
    }

    /// Linear interpolation over gaps of up to `maxGap` frames inside the path.
    static func fillShortGaps(_ path: Path, maxGap: Int = 3) -> Path {
        var out = path
        let seen = path.indices.filter { path[$0].v > 0 }
        for (a, b) in zip(seen, seen.dropFirst()) where b - a > 1 && b - a <= maxGap + 1 {
            for f in a + 1..<b {
                let w = Double(f - a) / Double(b - a)
                out[f] = (1, (1 - w) * path[a].x + w * path[b].x, (1 - w) * path[a].y + w * path[b].y)
            }
        }
        return out
    }

    /// rows_from_candidates: candidates per processed frame (every frameStep-th video frame) ->
    /// one row per video frame, and per row whether TrackNet saw it there (`measured`).
    public static func rowsFromCandidates(_ candidatesIn: [[ShuttleCandidate]], frameSize: (Int, Int), calib: CourtCalibration?,
                                          fps: Double?, frameStep: Int = 1, frames nFrames: Int? = nil,
                                          scored: Bool = false) -> (rows: [ShuttleRow], measured: [Bool]) {
        let (w, h) = frameSize
        var candidates = candidatesIn
        let staticGrid = scored ? nil : staticMap(candidates, minCount: staticMinCount(fps.map { $0 / Double(frameStep) }))
        let cam = calib.flatMap { try? Camera.from($0) }
        let mask = cam.map { airspace($0) }
        let scale = (Double(w) / 512, Double(h) / 288)
        let unit = speedUnit(w, fps, frameStep)
        var chosen = choosePath(candidates, scale: scale, staticMap: staticGrid, mask: mask, speedUnit: unit, scored: scored)
        if let calib = calib, let cam = cam {
            let rate = (fps.map { $0.rounded(.toNearestOrEven) } ?? 30.0) / Double(frameStep)
            let onFloor = floorTest(calib, cam)
            let still = { (p: Path) -> Path in
                dropStillRuns(p, extent: stillExtent * Double(w), minFrames: max(stillFrames, pyRound(stillSeconds * rate)), onFloor: onFloor)
            }
            chosen = still(chosen)
            let dist = CourtDistance(calib, cam)
            for _ in 0..<awayRounds {
                let away = otherCourtFlights(chosen, rate: rate, width: w, dist: dist)
                if away.isEmpty { break }
                for frames in away {
                    for f in frames {
                        let cx = chosen[f].x, cy = chosen[f].y
                        candidates[f] = candidates[f].filter {
                            let dx = $0.x * scale.0 - cx, dy = $0.y * scale.1 - cy
                            return !((dx * dx + dy * dy).squareRoot() < awayRadius * Double(w))
                        }
                    }
                }
                chosen = still(choosePath(candidates, scale: scale, staticMap: staticGrid, mask: mask, speedUnit: unit, scored: scored))
            }
        }
        let path = fillShortGaps(chosen)
        var rows: [ShuttleRow]
        if frameStep > 1 {
            rows = ShuttleCSV.expand(path.map { $0.x.rounded(.toNearestOrEven) }, path.map { $0.y.rounded(.toNearestOrEven) },
                                     path.map(\.v), step: frameStep, frames: nFrames ?? path.count * frameStep)
        } else {
            rows = path.enumerated().map { ShuttleRow($0.offset, Int($0.element.v), pyRound($0.element.x), pyRound($0.element.y)) }
        }
        let measured = rows.map { $0.frame % frameStep == 0 && chosen[$0.frame / frameStep].v > 0 }
        _ = h
        return (rows, measured)
    }
}
