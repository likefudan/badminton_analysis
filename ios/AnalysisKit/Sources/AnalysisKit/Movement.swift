// Port of src/badminton/movement.py (step 2b): movement statistics per player.
import Foundation

public enum Movement {
    public static let sprintSpeed = 3.0
    public static let sprintMinS = 0.3
    public static let activeSpeed = 1.5
    public static let pauseMinS = 2.5
    public static let rallyMinS = 1.5
    public static let smoothS = 0.5
    public static let heatCellM = 0.25
    public static let accelPSD = 10.0

    /// Savitzky-Golay convolution coefficients (np.convolve order).
    public static func savgolCoeffs(window: Int, order: Int, deriv: Int = 0) -> [Double] {
        let half = window / 2
        let x = (-half...half).map(Double.init)
        var A = Matrix(window, order + 1)
        for (i, v) in x.enumerated() { for j in 0...order { A[i, j] = pow(v, Double(j)) } }
        let At = A.transposed
        let pinv = (At * A).inverse! * At  // full column rank: pinv = (A^T A)^-1 A^T
        var fact = 1.0
        if deriv > 0 { for k in 1...deriv { fact *= Double(k) } }
        let c = (0..<window).map { pinv[deriv, $0] * fact }
        return c.reversed()
    }

    /// Constant-velocity Kalman filter + RTS smoother per continuous stretch (kalman_smooth).
    public static func kalmanSmooth(_ xy: [Point], _ t: [Double], _ cov: [Cov2], q: Double = accelPSD) -> ([Point], [Point]) {
        var pos = Array(repeating: Point.nan, count: xy.count), vel = pos
        let I2 = Matrix.identity(2)
        for (a, b) in PyMath.runs(xy.map(\.isFinite)) {
            let n = b - a
            if n < 2 {
                for k in a..<b { pos[k] = xy[k]; vel[k] = Point(0, 0) }
                continue
            }
            var R = (a..<b).map { c -> Matrix in let v = cov[c]; return Matrix([[v[0], v[1]], [v[2], v[3]]]) }
            let finite = R.map { $0.a.allSatisfy(\.isFinite) }
            var fallback: Matrix
            if R.contains(where: { $0.a.contains(where: \.isFinite) }) {
                fallback = Matrix(2, 2)
                for e in 0..<4 { fallback.a[e] = PyMath.median(R.map { $0.a[e] }.filter { !$0.isNaN }) }
            } else {
                fallback = 0.05 * I2
            }
            for k in 0..<n where !finite[k] { R[k] = 4 * fallback + 0.01 * I2 }
            var xs = [[Double]](), Ps = [Matrix](), xp = [[Double]](), Pp = [Matrix](), Fs = [Matrix]()
            var x = [xy[a].x, xy[a].y, 0, 0]
            var P = Matrix.diagonal([R[0][0, 0], R[0][1, 1], 9, 9])
            for k in 0..<n {
                if k > 0 {
                    let dt = t[a + k] - t[a + k - 1]
                    var F_ = Matrix.identity(4); F_[0, 2] = dt; F_[1, 3] = dt
                    var Q = Matrix(4, 4)
                    for d in 0..<2 {
                        Q[d, d] = dt * dt * dt / 3; Q[d, d + 2] = dt * dt / 2; Q[d + 2, d] = dt * dt / 2; Q[d + 2, d + 2] = dt
                    }
                    Q = q * Q
                    x = F_ * x
                    P = F_ * P * F_.transposed + Q
                    Fs.append(F_)
                }
                xp.append(x); Pp.append(P)
                let S = P.block(0, 0, 2, 2) + R[k]
                let K = P.block(0, 0, 4, 2) * S.inverse!
                let innov = [xy[a + k].x - x[0], xy[a + k].y - x[1]]
                let Kv = K * innov
                x = zip(x, Kv).map { $0 + $1 }
                P = P - K * P.block(0, 0, 2, 4)
                xs.append(x); Ps.append(P)
            }
            if n >= 2 {
                for k in stride(from: n - 2, through: 0, by: -1) {
                    let C = Ps[k] * Fs[k].transposed * Pp[k + 1].inverse!
                    let d = zip(xs[k + 1], xp[k + 1]).map { $0 - $1 }
                    xs[k] = zip(xs[k], C * d).map { $0 + $1 }
                    Ps[k] = Ps[k] + C * (Ps[k + 1] - Pp[k + 1]) * C.transposed
                }
            }
            for k in 0..<n { pos[a + k] = Point(xs[k][0], xs[k][1]); vel[a + k] = Point(xs[k][2], xs[k][3]) }
        }
        return (pos, vel)
    }

    /// Smoothed position and velocity (m/s), per continuous stretch (smooth_track).
    public static func smoothTrack(_ xy: [Point], _ t: [Double], windowS: Double = smoothS, cov: [Cov2]? = nil) -> ([Point], [Point]) {
        if let cov, cov.contains(where: { $0[0].isFinite || $0[1].isFinite || $0[2].isFinite || $0[3].isFinite }) {
            return kalmanSmooth(xy, t, cov)
        }
        var pos = Array(repeating: Point.nan, count: xy.count), vel = pos
        let dt = t.count > 1 ? PyMath.medianStep(t) : 1.0
        let win = max(5, Int((windowS / dt).rounded(.toNearestOrEven)) | 1)
        for (a, b) in PyMath.runs(xy.map(\.isFinite)) {
            let n = b - a, seg = Array(xy[a..<b])
            if n < 3 {
                for k in a..<b { pos[k] = xy[k]; vel[k] = Point(0, 0) }
                continue
            }
            let w = min(win, n % 2 == 1 ? n : n - 1)
            if w < 5 {
                let g = gradient(seg, Array(t[a..<b]))
                for k in 0..<n { pos[a + k] = seg[k]; vel[a + k] = g[k] }
                continue
            }
            let c0 = savgolCoeffs(window: w, order: 2, deriv: 0), c1 = savgolCoeffs(window: w, order: 2, deriv: 1)
            let h = w / 2
            var padded: [Point] = []
            if n > h {  // odd reflection: 2*x0 - x[h..1], ..., 2*x_{n-1} - x[n-2..n-1-h]
                for k in stride(from: h, through: 1, by: -1) { padded.append(2 * seg[0] - seg[k]) }
                padded += seg
                for k in 1...h { padded.append(2 * seg[n - 1] - seg[n - 1 - k]) }
            } else {
                padded = Array(repeating: seg[0], count: h) + seg + Array(repeating: seg[n - 1], count: h)
            }
            for k in 0..<n {
                var p = Point(0, 0), v = Point(0, 0)
                // np.convolve(padded, c, 'valid')[k] = sum_j padded[k + j] * c[w - 1 - j]
                for j in 0..<w { p += padded[k + j] * c0[w - 1 - j]; v += padded[k + j] * c1[w - 1 - j] }
                pos[a + k] = p; vel[a + k] = v / dt
            }
        }
        return (pos, vel)
    }

    /// np.gradient(seg, t, axis=0): second-order central differences inside, first-order at the ends.
    static func gradient(_ y: [Point], _ x: [Double]) -> [Point] {
        let n = y.count
        var g = Array(repeating: Point(0, 0), count: n)
        if n < 2 { return g }
        g[0] = (y[1] - y[0]) / (x[1] - x[0])
        g[n - 1] = (y[n - 1] - y[n - 2]) / (x[n - 1] - x[n - 2])
        if n > 2 {
            for i in 1..<n - 1 {
                let h1 = x[i] - x[i - 1], h2 = x[i + 1] - x[i]
                let a = -h2 / (h1 * (h1 + h2)), b = (h2 - h1) / (h1 * h2), c = h1 / (h2 * (h1 + h2))
                g[i] = a * y[i - 1] + b * y[i] + c * y[i + 1]
            }
        }
        return g
    }

    /// In-play mask from players' speeds (F, N), NaN = unknown (segment_rallies).
    public static func segmentRallies(_ speeds: [[Double]], _ t: [Double], breaks: [Bool]? = nil) -> [Bool] {
        var play = speeds.map { row in (row.map { $0.isFinite ? $0 : -1 }.max() ?? -.infinity) > activeSpeed }
        let brk = breaks ?? Array(repeating: false, count: play.count)
        for i in play.indices where brk[i] { play[i] = false }
        for (a, b) in PyMath.runs(play.map { !$0 }) {
            if a > 0 && b < play.count && t[b - 1] - t[a] < pauseMinS && !brk[a..<b].contains(true) {
                for k in a..<b { play[k] = true }
            }
        }
        for (a, b) in PyMath.runs(play) where t[b - 1] - t[a] < rallyMinS {
            for k in a..<b { play[k] = false }
        }
        return play
    }

    /// Depth zone (0 front, 1 mid, 2 back) and lateral side (0 left, 1 right) from the player's view.
    static func zone(_ p: Point, _ side: Int) -> (Int, Int) {
        let depth = side == 0 ? Court.netY - p.y : p.y - Court.netY
        let third = Court.netY / 3
        let z = min(max(Int((depth / third).rounded(.down)), 0), 2)
        let left = side == 0 ? p.x < Court.width / 2 : p.x > Court.width / 2
        return (z, left ? 0 : 1)
    }

    public static func heatmap(_ pts: [Point], side: Int, cell: Double = heatCellM, margin: Double = 1.0) -> JSON {
        let (y0, y1) = side == 0 ? (-margin, Court.netY) : (Court.netY, Court.length + margin)
        let xe = PyMath.arange(-margin, Court.width + margin + 1e-9, cell)
        let ye = PyMath.arange(y0, y1 + 1e-9, cell)
        let h = PyMath.histogram2d(pts, xe, ye)
        let rows: [JSON] = (0..<max(0, ye.count - 1)).map { j in .ints((0..<max(0, xe.count - 1)).map { h[$0][j] }) }
        return .object([("x_edges", .doubles(xe.map { PyMath.npRound($0, 3) })),
                        ("y_edges", .doubles(ye.map { PyMath.npRound($0, 3) })),
                        ("counts", .array(rows))])
    }

    public struct Result {
        public var json: JSON  // what movement.json holds
        public var inPlay: [Bool]
        public var smoothed: [([Point], [Point])]
    }

    static func playerStats(_ tr: Track, _ t: [Double], _ inPlay: [Bool], _ rallies: [(Int, Int)]) -> JSON {
        let (pos, vel) = smoothTrack(tr.xy, t, cov: tr.measCov)
        let F = t.count
        let speed = vel.map { ($0.x * $0.x + $0.y * $0.y).squareRoot() }
        let play = (0..<F).map { inPlay[$0] && pos[$0].isFinite }
        var steps = [Double](), inPlayS = 0.0
        for i in 0..<max(0, F - 1) {
            let ok = play[i + 1] && play[i]
            steps.append(ok ? (pos[i + 1] - pos[i]).norm : 0)
            if ok { inPlayS += t[i + 1] - t[i] }
        }
        let distance = steps.filter { !$0.isNaN }.reduce(0, +)
        let sprints = PyMath.runs((0..<F).map { play[$0] && speed[$0] > sprintSpeed }).filter { t[$0.1 - 1] - t[$0.0] >= sprintMinS }.count
        let zl = (0..<F).filter { play[$0] }.map { zone(pos[$0], tr.side) }
        let n = Double(max(1, zl.count))
        func pct(_ c: Int) -> Double { zl.isEmpty ? 0.0 : 100 * Double(c) / Double(zl.count) }
        let zones: [(String, Double)] = [
            ("front", pct(zl.filter { $0.0 == 0 }.count)), ("mid", pct(zl.filter { $0.0 == 1 }.count)),
            ("back", pct(zl.filter { $0.0 == 2 }.count)),
            ("left", 100 * Double(zl.filter { $0.1 == 0 }.count) / n), ("right", 100 * Double(zl.filter { $0.1 == 1 }.count) / n),
        ]
        let rallyD = rallies.map { (a, b) in PyMath.round(steps.isEmpty ? 0 : steps[a..<max(a, b - 1)].reduce(0, +), 2) }
        // per rally: frames in play with a position, as [front, mid, back, left, all] (findings.py)
        let rallyZ: [JSON] = rallies.map { (a, b) in
            var c = [0, 0, 0, 0, 0]
            for i in a..<max(a, b) where play[i] {
                let z = zone(pos[i], tr.side)
                if (0...2).contains(z.0) { c[z.0] += 1 }
                if z.1 == 0 { c[3] += 1 }
                c[4] += 1
            }
            return .ints(c)
        }
        let maxSpeed = play.contains(true) ? (0..<F).filter { play[$0] && !speed[$0].isNaN }.map { speed[$0] }.max() ?? .nan : 0.0
        let sources = Tracking.positionShare(tr, play)
        return .object([
            ("id", .int(tr.id)), ("name", .string(tr.name.isEmpty ? "球员 \(tr.id)" : tr.name)),
            ("side", .string(tr.side == 0 ? "near" : "far")),
            ("in_play_s", .r2(inPlayS)), ("distance_m", .r2(distance)),
            ("mean_speed_mps", inPlayS > 0 ? .r2(distance / inPlayS) : .double(0)),
            ("max_speed_mps", .r2(maxSpeed)), ("sprints", .int(sprints)),
            ("zones_pct", .object(zones.map { ($0.0, .r1($0.1)) })),
            ("airborne_frames", .int(tr.airborne.filter { $0 }.count)),
            ("rally_distances_m", .doubles(rallyD)), ("rally_zone_frames", .array(rallyZ)),
            ("heatmap", heatmap((0..<F).filter { play[$0] }.map { pos[$0] }, side: tr.side)),
            ("position_sources", .object(sources.map { ($0.0, .double($0.1)) })),
        ])
    }

    static let valueSources: [(String, String)] = [
        ("rallies", "derived"), ("in_play_s", "derived"), ("distance_m", "derived"), ("mean_speed_mps", "derived"),
        ("max_speed_mps", "derived"), ("sprints", "derived"), ("zones_pct", "derived"), ("rally_distances_m", "derived"),
        ("rally_zone_frames", "derived"), ("heatmap", "derived"), ("airborne_frames", "derived"), ("name", "manual"),
    ]

    /// movement.rally_frames: each rally (start_s, end_s) as a half-open range of rows of `t`.
    static func rallyFrames(_ t: [Double], _ rallies: [(Double, Double)]) -> [(Int, Int)] {
        rallies.map { r in
            let a = PyMath.searchSorted(t, r.0, right: false), b = PyMath.searchSorted(t, r.1, right: true)
            return (a, max(a, b))
        }
    }

    /// Rallies + per-player stats (movement.analyse). `rallies`: the recording's rallies as the hits
    /// give them (RallyCut.source(...).rallies when fromHits; points.program_rallies): in play is
    /// then from each rally's first hit to its last, and "rallies" are those same rallies. Without
    /// them the rallies are guessed from how the players move.
    public static func analyse(_ tracking: Tracking, rallies given: [(Double, Double)]? = nil) -> Result {
        let t = tracking.timeS
        let smoothed = tracking.tracks.map { smoothTrack($0.xy, t, cov: $0.measCov) }
        var inPlay: [Bool]
        let runs: [(Int, Int)]
        let spans: [JSON]
        let inPlayS: Double
        if let given, !given.isEmpty {
            runs = rallyFrames(t, given)
            inPlay = Array(repeating: false, count: t.count)
            for (a, b) in runs where b > a { for i in a..<b { inPlay[i] = true } }
            spans = given.map { .object([("start_s", .double($0.0)), ("end_s", .double($0.1))]) }
            inPlayS = runs.reduce(0.0) { $1.1 > $1.0 ? $0 + (t[$1.1 - 1] - t[$1.0]) : $0 }
        } else {
            let speeds = t.indices.map { i in smoothed.map { ($0.1[i].x * $0.1[i].x + $0.1[i].y * $0.1[i].y).squareRoot() } }
            inPlay = smoothed.isEmpty ? Array(repeating: false, count: t.count) : segmentRallies(speeds, t, breaks: tracking.cuts)
            runs = PyMath.runs(inPlay)
            spans = runs.map { .object([("start_s", .r2(t[$0.0])), ("end_s", .r2(t[$0.1 - 1]))]) }
            inPlayS = runs.reduce(0.0) { $0 + (t[$1.1 - 1] - t[$1.0]) }
        }
        let players = tracking.tracks.map { playerStats($0, t, inPlay, runs) }
        var fields: [(String, JSON)] = [
            ("duration_s", t.isEmpty ? .double(0) : .r2(t[t.count - 1] - t[0])),
            ("in_play_s", .r2(inPlayS)),
            ("rallies", .array(spans)),
            ("players", .array(players)),
            ("sources", .object([("legend", Provenance.legend()), ("values", .object(valueSources.map { ($0.0, .string($0.1)) }))])),
        ]
        if let given, !given.isEmpty { fields.append(("rallies_from", .string("points"))) }
        let json: JSON = .object(fields)
        return Result(json: json, inPlay: inPlay, smoothed: smoothed)
    }
}

extension Tracking {
    /// Share of the in-play positions that were measured / interpolated (movement._position_share).
    static func positionShare(_ tr: Track, _ play: [Bool]) -> [(String, Double)] {
        let src = PlayerTracker.positionSources(tr)
        let s = Provenance.share(src.indices.filter { play[$0] }.map { src[$0] })
        return [(Provenance.measured, s[Provenance.measured]!), (Provenance.interpolated, s[Provenance.interpolated]!)]
    }
}
