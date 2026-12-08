// Choose this court's shuttle among several heatmap peaks per frame, by whole flights
// (shuttle_tracks.py): tracklets, a 3D flight fitted to each, the path of shuttle_path over the
// peaks with tracklets above another court weighted down, then stretches that follow another
// court dropped.
import Foundation

public enum ShuttleTracks {
    public static let topK = 5
    public static let staticPeak = 0.3
    public static let peakMin = 0.05
    public static let linkGap = 4
    public static let firstStep = 0.04
    public static let linkTol = 0.004
    public static let linkSpeedTol = 0.35
    public static let minTrack = 4
    public static let strong = 0.5
    public static let fitMin = 8
    public static let fitMaxPoints = 40
    public static let lowRise = 0.07
    public static let moving = 0.001
    public static let fitRMS = 0.003
    public static let chainOwnPoints = 10
    public static let awayRun = 30
    public static let farFromHands = 1.5
    public static let handWindow = 3
    public static let teleportPiece = 15
    public static let awayAnchor = 6
    public static let g = 9.81
    public static let terminal = 6.8
    public static let depths = [4.0, 9.0, 18.0, 35.0]
    public static let ownMargin = 1.0
    public static let ownShare = 0.5
    public static let awayWeight = 0.15
    public static let maxZoom = 1.0
    public static let weakReward = 0.08
    public static let weakTrack = 6

    /// One point of a tracklet: processed frame, candidate index in that frame, video pixels, peak.
    public struct TrackPoint { public var f: Int, ci: Int, x: Double, y: Double, peak: Double }
    public typealias Tracklet = [TrackPoint]

    /// weak peaks per frame (x, y, peak) -> the top k at or above thr.
    static func frameCandidates(_ weak: [[(Double, Double, Double)]], k: Int = topK, thr: Double = peakMin) -> [[ShuttleCandidate]] {
        weak.map { w in Array(w.filter { $0.2 >= thr }.prefix(k)).map { ShuttleCandidate($0.0, $0.1, $0.2) } }
    }

    /// Greedy frame-to-frame linking with a polynomial prediction.
    public static func link(_ cands: [[ShuttleCandidate]], width: Int, fps: Double?) -> [Tracklet] {
        let per = fps.map { 60.0 / $0 } ?? 2.0
        let first = firstStep * Double(width) * per
        var active: [Tracklet] = [], done: [Tracklet] = []
        for (f, c) in cands.enumerated() {
            var pairs: [(Double, Int, Int)] = []
            for (ti, t) in active.enumerated() {
                let tail = t.suffix(6)
                let fr = tail.map { Double($0.f) }, xs = tail.map(\.x), ys = tail.map(\.y)
                let gap = Double(f) - fr[fr.count - 1]
                var pred: Point, gate: Double
                if t.count == 1 {
                    pred = Point(xs[0], ys[0]); gate = first * gap
                } else {
                    let deg = t.count < 4 ? 1 : 2
                    let tt = fr.map { $0 - fr[fr.count - 1] }
                    pred = Point(Poly.val(Poly.fit(tt, xs, deg), gap), Poly.val(Poly.fit(tt, ys, deg), gap))
                    let n = xs.count
                    let step = Point(xs[n - 1] - xs[n - 2], ys[n - 1] - ys[n - 2]).norm / max(fr[n - 1] - fr[n - 2], 1.0)
                    gate = linkTol * Double(width) + linkSpeedTol * step * gap
                }
                for (ci, p) in c.enumerated() {
                    let d = Point(p.x - pred.x, p.y - pred.y).norm
                    if d <= gate { pairs.append((d / gate - 0.3 * p.score, ti, ci)) }
                }
            }
            pairs.sort { $0.0 != $1.0 ? $0.0 < $1.0 : ($0.1 != $1.1 ? $0.1 < $1.1 : $0.2 < $1.2) }
            var usedT = Set<Int>(), usedC = Set<Int>()
            for (_, ti, ci) in pairs where !usedT.contains(ti) && !usedC.contains(ci) {
                usedT.insert(ti); usedC.insert(ci)
                active[ti].append(TrackPoint(f: f, ci: ci, x: c[ci].x, y: c[ci].y, peak: c[ci].score))
            }
            for ci in c.indices where !usedC.contains(ci) {
                active.append([TrackPoint(f: f, ci: ci, x: c[ci].x, y: c[ci].y, peak: c[ci].score)])
            }
            var keep: [Tracklet] = []
            for t in active { if f - t[t.count - 1].f <= linkGap { keep.append(t) } else { done.append(t) } }
            active = keep
        }
        return done + active
    }

    /// Fits shuttle flights (gravity + quadratic drag) seen by the calibrated camera.
    public struct FlightFit {
        let calib: CourtCalibration, cam: Camera
        let fps: Double, sub: Int
        let C: Vec3, lo: Vec3, hi: Vec3

        public init(_ calib: CourtCalibration, _ cam: Camera, fps: Double?, substeps: Int = 2) {
            self.calib = calib; self.cam = cam
            self.fps = fps ?? 30.0; self.sub = substeps
            C = cam.center
            lo = Vec3(-ownMargin, -ownMargin - 1, -0.3)
            hi = Vec3(Court.width + ownMargin, Court.length + ownMargin + 1, ShuttlePath.airHeightM + 3)
        }

        func ray(_ xy: Point) -> (Vec3, Point) {
            let uv = calib.undistort(xy)
            let d = cam.R.transposed * cam.kInv(uv)
            return (d / d.norm, uv)
        }

        func simulate(_ th: [Double], _ offs: [Int], into X: inout [Vec3]) {
            let dt = 1.0 / (fps * Double(sub)), k = g / (terminal * terminal)
            var P = Vec3(th[0], th[1], th[2]), V = Vec3(th[3], th[4], th[5])
            var f = 0, j = 0
            while j < offs.count {
                while f < offs[j] {
                    for _ in 0..<sub {
                        var A = -k * V.norm * V
                        A.z -= g
                        V = V + A * dt
                        P = P + V * dt
                    }
                    f += 1
                }
                X[j] = P
                j += 1
            }
        }

        @inline(__always) func project(_ X: Vec3) -> Point {
            let c = cam.R * X + cam.t
            let z = max(c.z, 1e-3)
            return Point((cam.f * c.x + cam.cx * c.z) / z, (cam.f * c.y + cam.cy * c.z) / z)
        }

        func residual(_ th: [Double], _ offs: [Int], _ U: [Point], _ X: inout [Vec3], _ r: inout [Double]) {
            simulate(th, offs, into: &X)
            for j in offs.indices {
                let p = project(X[j])
                r[2 * j] = p.x - U[j].x; r[2 * j + 1] = p.y - U[j].y
            }
        }

        /// Per track: (rms px, share of the best fit above this court, mean distance from the camera).
        public func fit(_ tracks: [Tracklet], iters: Int = 15) -> [(Double, Double, Double)] {
            tracks.map { fitOne($0, iters: iters) }
        }

        func fitOne(_ trackIn: Tracklet, iters: Int) -> (Double, Double, Double) {
            let t = Array(trackIn.prefix(fitMaxPoints))
            let rays = t.map { ray(Point($0.x, $0.y)) }
            let U = rays.map(\.1)
            let offs = t.map { $0.f - t[0].f }
            let n = offs.count, m = 2 * n
            let dur = Double(max(t[t.count - 1].f - t[0].f, 1)) / fps
            let d0 = rays[0].0, d1 = rays[n - 1].0
            let eps = [1e-3, 1e-3, 1e-3, 1e-2, 1e-2, 1e-2]
            var X = [Vec3](repeating: .zero, count: n)
            var r0 = [Double](repeating: 0, count: m), r1 = r0
            var results: [(cost: Double, th: [Double])] = []
            for s in depths {
                let p0 = C + s * d0, p1 = C + s * d1
                let v0 = (p1 - p0) / dur
                var th = [p0.x, p0.y, p0.z, v0.x, v0.y, v0.z]
                var lam = 1e-2
                residual(th, offs, U, &X, &r0)
                var cost = r0.reduce(0) { $0 + $1 * $1 }
                var J = [[Double]](repeating: [Double](repeating: 0, count: m), count: 6)
                for _ in 0..<iters {
                    residual(th, offs, U, &X, &r0)
                    for k in 0..<6 {
                        var tk = th; tk[k] += eps[k]
                        residual(tk, offs, U, &X, &r1)
                        for i in 0..<m { J[k][i] = (r1[i] - r0[i]) / eps[k] }
                    }
                    var H = Matrix(6, 6), gv = [Double](repeating: 0, count: 6)
                    for a in 0..<6 {
                        for b in a..<6 {
                            var s = 0.0
                            for i in 0..<m { s += J[a][i] * J[b][i] }
                            H[a, b] = s; H[b, a] = s
                        }
                        var s = 0.0
                        for i in 0..<m { s += J[a][i] * r0[i] }
                        gv[a] = s
                    }
                    for _ in 0..<4 {
                        var A = H
                        for k in 0..<6 { A[k, k] += lam * (H[k, k] + 1e-9) }
                        guard let sol = A.solve(gv) else { break }
                        let th2 = zip(th, sol).map { $0 - $1 }
                        residual(th2, offs, U, &X, &r1)
                        let c2 = r1.reduce(0) { $0 + $1 * $1 }
                        if c2.isFinite && c2 < cost && cam.depth(Vec3(th2[0], th2[1], th2[2])) > 0.3 {
                            th = th2; cost = c2
                            lam = max(lam / 3, 1e-7)
                            break
                        }
                        lam *= 10
                    }
                }
                results.append((cost, th))
            }
            var b = 0
            for i in 1..<results.count where results[i].cost < results[b].cost { b = i }
            simulate(results[b].th, offs, into: &X)
            var inside = 0.0, dist = 0.0
            for p in X {
                if p.x >= lo.x && p.x <= hi.x && p.y >= lo.y && p.y <= hi.y && p.z >= lo.z && p.z <= hi.z { inside += 1 }
                dist += (p - C).norm
            }
            return ((results[b].cost / Double(n)).squareRoot(), inside / Double(n), dist / Double(n))
        }
    }

    /// Whether to choose by flights at all: only with a calibration from a wide lens (phone).
    public static func judgesCourts(_ calib: CourtCalibration?) -> Bool {
        guard let calib = calib, let cam = try? Camera.from(calib) else { return false }
        return cam.focalPx / Double(calib.frameSize.0) < maxZoom
    }

    /// AWAY_WEIGHT for a tracklet whose best flight is mostly not above this court, else 1.
    public static func trackWeights(_ tracks: [Tracklet], calib: CourtCalibration?, cam: Camera?, fps: Double?) -> [Double] {
        var w = [Double](repeating: 1, count: tracks.count)
        guard let calib = calib, let cam = cam else { return w }
        let ff = FlightFit(calib, cam, fps: fps)
        for (i, t) in tracks.enumerated() where t.count >= fitMin {
            let (rms, inside, _) = ff.fitOne(t, iters: 15)
            if inside < ownShare && rms <= fitRMS * Double(calib.frameSize.0) { w[i] = awayWeight }
        }
        return w
    }

    /// Tracklets judged above another court that move but hardly rise or fall.
    static func surelyAway(_ tracks: [Tracklet], _ weights: [Double], frameSize: (Int, Int)) -> [Bool] {
        let w = Double(frameSize.0), h = Double(frameSize.1)
        return zip(tracks, weights).map { t, wt in
            if wt >= 1.0 || t.count < fitMin { return false }
            var steps: [Double] = []
            for (a, b) in zip(t, t.dropFirst()) {
                steps.append(Point(b.x - a.x, b.y - a.y).norm / Double(max(b.f - a.f, 1)))
            }
            let ys = t.map(\.y)
            return PyMath.median(steps) >= moving * w && ys.max()! - ys.min()! < lowRise * h
        }
    }

    /// This court's players' wrists: per video frame the wrists of every tracked player and
    /// their body heights (hands_from_skeleton).
    public struct Hands {
        public var wrists: [[Point]]  // (N, K)
        public var bodyH: [[Double]]  // (N, K)
    }

    public static func hands(_ data: SkeletonData, calib: CourtCalibration?, frames n: Int) -> Hands {
        var mx = 0
        for v in data.valid { mx = max(mx, v.filter { $0 }.count) }
        let perSide = data.valid.isEmpty ? 1 : max(1, Int((Double(mx) / 2).rounded(.toNearestOrEven)))
        let sig = Hits.playerSignals(data, PlayerTracker.track(data, calib: calib, playersPerSide: perSide), frames: n)
        var wr = [[Point]](repeating: [], count: n), bh = [[Double]](repeating: [], count: n)
        for p in sig {
            for i in 0..<n { wr[i] += [p.wrists[i].0, p.wrists[i].1]; bh[i] += [p.bodyH[i], p.bodyH[i]] }
        }
        return Hands(wrists: wr, bodyH: bh)
    }

    static func handDistance(_ tracks: [Tracklet], _ hands: Hands, frameStep: Int = 1, win: Int = handWindow) -> [Double] {
        let n = hands.wrists.count
        return tracks.map { t in
            var best = Double.infinity
            for off in -win...win {
                var m = Double.infinity
                for p in t {
                    let g = min(max(p.f * frameStep + off, 0), n - 1)
                    for (k, w) in hands.wrists[g].enumerated() {
                        let d = Point(w.x - p.x, w.y - p.y).norm / hands.bodyH[g][k]
                        if !d.isNaN { m = min(m, d) }
                    }
                }
                best = min(best, m)
            }
            return best
        }
    }

    /// rows_from_peaks: the shuttle row of every video frame from the heatmap peaks of each
    /// processed frame (weak peaks, heatmap pixels), choosing by tracklets.
    public static func rowsFromPeaks(_ weak: [[(Double, Double, Double)]], frameSize: (Int, Int), calib: CourtCalibration?,
                                     fps: Double?, frameStep: Int = 1, frames nFrames: Int? = nil,
                                     hands: Hands? = nil) -> (rows: [ShuttleRow], measured: [Bool]) {
        let (w, h) = frameSize
        let scale = (Double(w) / 512, Double(h) / 288)
        let rateFps = fps.map { $0 / Double(frameStep) }
        var cands = frameCandidates(weak)
        let grid = ShuttlePath.staticMap(cands.map { $0.filter { $0.score >= staticPeak } },
                                         minCount: ShuttlePath.staticMinCount(rateFps))
        cands = cands.map { c in c.filter { !ShuttlePath.isStatic(grid, $0.x, $0.y) } }
        let px = cands.map { c in c.map { ShuttleCandidate($0.x * scale.0, $0.y * scale.1, $0.score) } }
        var tracks = link(px, width: w, fps: rateFps)
        tracks = tracks.filter { t in t.count >= minTrack || t.map(\.peak).max()! >= strong }
        let cam = calib.flatMap { try? Camera.from($0) }
        var weights = trackWeights(tracks, calib: calib, cam: cam, fps: rateFps)
        var far = [Bool](repeating: false, count: tracks.count)
        if let hands = hands, !tracks.isEmpty {
            let hd = handDistance(tracks, hands, frameStep: frameStep)
            for i in tracks.indices {
                far[i] = hd[i].isFinite && hd[i] > farFromHands && tracks[i].count >= fitMin
                if far[i] { weights[i] = awayWeight }
            }
        }
        var reward = cands.map { c in c.map { $0.score >= ShuttlePath.minScore ? $0.score - ShuttlePath.rewardOffset : -Double.infinity } }
        for (t, wt) in zip(tracks, weights) {
            for p in t {
                var r = reward[p.f][p.ci]
                if !r.isFinite && t.count >= weakTrack { r = weakReward }
                reward[p.f][p.ci] = wt > 0 ? r * wt : -.infinity
            }
        }
        let nodes = zip(cands, reward).map { c, r in
            zip(c, r).filter { $0.1.isFinite }.map { ShuttleCandidate($0.0.x, $0.0.y, $0.1) }
        }
        var (rows, measured) = ShuttlePath.rowsFromCandidates(nodes, frameSize: frameSize, calib: calib, fps: fps,
                                                              frameStep: frameStep, frames: nFrames, scored: true)
        if chainOwnPoints > 0 && calib != nil {
            let sure = zip(surelyAway(tracks, weights, frameSize: frameSize), far).map { $0 || $1 }
            dropAwayChains(&rows, &measured, tracks, weights, frameStep: frameStep, sure: sure)
        }
        if teleportPiece > 0 {
            dropTeleports(&rows, &measured, maxPx: ShuttlePath.maxSpeed * ShuttlePath.speedUnit(w, fps, 1))
        }
        _ = h
        return (rows, measured)
    }

    static func dropTeleports(_ rows: inout [ShuttleRow], _ measured: inout [Bool], maxPx: Double) {
        let seen = rows.indices.filter { rows[$0].visible != 0 }
        if seen.count < 2 { return }
        var pieces: [([Int], Bool, Bool)] = []
        var cur = [seen[0]], cutBefore = [false]
        let lim = (ShuttlePath.maxGap + 1) * 2
        for (a, b) in zip(seen, seen.dropFirst()) {
            let g = rows[b].frame - rows[a].frame
            let dist = Point(Double(rows[b].x - rows[a].x), Double(rows[b].y - rows[a].y)).norm
            let jump = g <= lim && dist > maxPx * Double(g)
            if jump || g > lim {
                pieces.append((cur, cutBefore[cutBefore.count - 1], jump))
                cur = [b]; cutBefore.append(jump)
            } else {
                cur.append(b)
            }
        }
        pieces.append((cur, cutBefore[cutBefore.count - 1], false))
        for (idx, before, after) in pieces {
            let span = rows[idx[idx.count - 1]].frame - rows[idx[0]].frame + 1
            if (before || after) && span < teleportPiece {
                for i in idx { rows[i] = ShuttleRow(rows[i].frame, 0, 0, 0); measured[i] = false }
            }
        }
    }

    static func dropAwayChains(_ rows: inout [ShuttleRow], _ measured: inout [Bool], _ tracks: [Tracklet], _ weights: [Double],
                               frameStep: Int, sure: [Bool]?) {
        var kind: [Int: [(Double, Double, Int, Bool)]] = [:]
        for (ti, (t, wt)) in zip(tracks, weights).enumerated() where t.count >= fitMin {
            for p in t { kind[p.f, default: []].append((p.x, p.y, ti, wt >= 1.0)) }
        }
        let seen = rows.indices.filter { rows[$0].visible != 0 }
        guard !seen.isEmpty else { return }
        let gap = (ShuttlePath.maxGap + 1) * frameStep
        var runs: [[Int]] = [[seen[0]]]
        for i in seen.dropFirst() {
            if rows[i].frame - rows[runs[runs.count - 1].last!].frame <= gap { runs[runs.count - 1].append(i) } else { runs.append([i]) }
        }
        func drop(_ idx: [Int]) { for i in idx { rows[i] = ShuttleRow(rows[i].frame, 0, 0, 0); measured[i] = false } }
        for run in runs {
            var label: [(Int, Bool)?] = []
            for i in run {
                let r = rows[i]
                var hit: (Int, Bool)? = nil
                if r.frame % frameStep == 0 {
                    for (a, b, ti, own) in kind[r.frame / frameStep] ?? [] where abs(Double(r.x) - a) <= 2 && abs(Double(r.y) - b) <= 2 {
                        hit = (ti, own); break
                    }
                }
                label.append(hit)
            }
            let nOwn = label.filter { $0?.1 == true }.count, nAway = label.filter { $0?.1 == false }.count
            if nAway > 0 && nOwn < chainOwnPoints { drop(run); continue }
            guard awayRun > 0, let sure = sure else { continue }
            var used: [Int: Int] = [:]
            for q in label { if let q = q, q.1 { used[q.0, default: 0] += 1 } }
            let anchor = label.map { q -> Bool in if let q = q, q.1 { return used[q.0]! >= awayAnchor }; return false }
            var part: [Int] = []
            for k in 0...run.count {
                if k == run.count || anchor[k] {
                    if part.filter({ j in label[j].map { sure[$0.0] } ?? false }).count >= awayRun { drop(part.map { run[$0] }) }
                    part = []
                } else {
                    part.append(k)
                }
            }
        }
    }
}
