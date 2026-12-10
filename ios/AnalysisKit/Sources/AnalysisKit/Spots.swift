// What the app's 「跑位」 page draws on the half court besides the heat map (<video>.spots.json):
// where each player stood at every one of their strokes, where they stood when an opponent hit,
// how the rally time splits over a 3 x 3 grid of their half, and, for a doubles pair, where the
// two usually stood in each formation. The app only (the Mac pipeline has no such file); the numbers
// come from the same smoothed positions and the same in-play frames as movement.json and
// positioning.json, so they agree with those.
import Foundation

public enum Spots {
    public static let schema = 1

    /// `smoothed`: one position list per track, as `PeopleAnalysis.Result.smoothed` (movement.json's);
    /// `strokes`: the entries of strokes.json (`frame`, `time_s`, `player_id`, `side`, `group`, `type`).
    public static func json(tracking: Tracking, smoothed: [[Point]], inPlay: [Bool], strokes: [JSON]) -> JSON {
        let t = tracking.timeS, F = t.count
        var players: [(String, JSON)] = []
        for (k, tr) in tracking.tracks.enumerated() where k < smoothed.count {
            let pos = smoothed[k]
            let sideName = tr.side == 0 ? "near" : "far"
            func at(_ stroke: JSON) -> Point? {
                guard let f = stroke["frame"]?.int, let i = nearest(tracking.frame, f), i < pos.count, pos[i].isFinite else { return nil }
                return pos[i]
            }
            var hits: [JSON] = [], ready: [Point] = []
            for s in strokes {
                if s["player_id"]?.int == tr.id {
                    guard let p = at(s) else { continue }
                    hits.append(.object([("xy", xy(p)), ("t", .double(PyMath.round(s["time_s"]?.double ?? 0, 2))),
                                         ("group", .string(s["group"]?.string ?? "")), ("type", .string(s["type"]?.string ?? ""))]))
                } else if let side = s["side"]?.string, side != sideName {
                    if let p = at(s) { ready.append(p) }
                }
            }
            // rally time over front / mid / back x left / centre / right, from the player's view
            var grid = Array(repeating: [0, 0, 0], count: 3), n = 0
            for i in 0..<min(F, pos.count) where inPlay[i] && pos[i].isFinite {
                let (depth, across) = local(pos[i], tr.side)
                grid[third(depth, Court.netY)][third(across, Court.width)] += 1
                n += 1
            }
            var o: [(String, JSON)] = [("side", .string(sideName)),
                                       ("grid", .array(grid.map { row in .array(row.map { .r1(n > 0 ? 100 * Double($0) / Double(n) : 0) }) })),
                                       ("hits", .array(hits)), ("ready", .array(ready.map(xy)))]
            if !ready.isEmpty {
                let m = ready.reduce(Point(0, 0)) { $0 + $1 } / Double(ready.count)
                o.append(("ready_mean", xy(m)))
            }
            players.append((String(tr.id), .object(o)))
        }

        var pairs: [JSON] = []
        for side in [0, 1] {
            let tracks = tracking.tracks.filter { $0.side == side }
            guard tracks.count == 2 else { continue }
            // the same positions and thresholds as Positioning.analysePairs, so the shares match positioning.json
            let a = Movement.smoothTrack(tracks[0].xy, t).0, b = Movement.smoothTrack(tracks[1].xy, t).0
            let ok = (0..<F).filter { inPlay[$0] && a[$0].isFinite && b[$0].isFinite }
            guard !ok.isEmpty else { continue }
            func angle(_ i: Int) -> Double { atan2(abs(b[i].y - a[i].y), abs(b[i].x - a[i].x)) * (180.0 / Double.pi) }
            let ids = (String(tracks[0].id), String(tracks[1].id))
            /// One formation: the frames it holds in, and whether `a` has the first role (left / front) in a frame.
            func formation(_ frames: [Int], _ aFirst: (Int) -> Bool, _ names: (String, String)) -> JSON {
                var o: [(String, JSON)] = [("pct", .r1(100 * Double(frames.count) / Double(ok.count)))]
                guard !frames.isEmpty else { return .object(o) }
                var first = Point(0, 0), second = Point(0, 0), dist = 0.0, aCount = 0
                for i in frames {
                    let af = aFirst(i)
                    first = first + (af ? a[i] : b[i]); second = second + (af ? b[i] : a[i])
                    dist += hypot(b[i].x - a[i].x, b[i].y - a[i].y)
                    if af { aCount += 1 }
                }
                let n = Double(frames.count)
                let share = 100 * Double(aCount) / n
                o += [("\(names.0)_xy", xy(first / n)), ("\(names.1)_xy", xy(second / n)),
                      ("\(names.0)_share", .object([(ids.0, .r1(share)), (ids.1, .r1(100 - share))])),
                      ("spacing_m", .r1(dist / n))]
                return .object(o)
            }
            let sbs = formation(ok.filter { angle($0) < Positioning.sideBySideDeg },
                                { side == 0 ? a[$0].x < b[$0].x : a[$0].x > b[$0].x }, ("left", "right"))
            let fb = formation(ok.filter { angle($0) > Positioning.frontBackDeg },
                               { side == 0 ? a[$0].y > b[$0].y : a[$0].y < b[$0].y }, ("front", "back"))
            pairs.append(.object([("ids", .ints([tracks[0].id, tracks[1].id])), ("side", .string(side == 0 ? "near" : "far")),
                                  ("side_by_side", sbs), ("front_back", fb)]))
        }
        return .object([("schema", .int(schema)), ("players", .object(players)), ("pairs", .array(pairs))])
    }

    static func xy(_ p: Point) -> JSON { .array([.r2(p.x), .r2(p.y)]) }

    /// (how far from the net, how far from the player's left side line), metres.
    static func local(_ p: Point, _ side: Int) -> (Double, Double) {
        side == 0 ? (Court.netY - p.y, p.x) : (p.y - Court.netY, Court.width - p.x)
    }

    /// Which third of `length` a distance falls in; outside the court counts as the nearest third.
    static func third(_ v: Double, _ length: Double) -> Int { min(max(Int((v / (length / 3)).rounded(.down)), 0), 2) }

    /// Index of the entry of the ascending `frames` closest to `f`.
    static func nearest(_ frames: [Int], _ f: Int) -> Int? {
        guard !frames.isEmpty else { return nil }
        var lo = 0, hi = frames.count - 1
        while lo < hi {
            let mid = (lo + hi) / 2
            if frames[mid] < f { lo = mid + 1 } else { hi = mid }
        }
        if lo > 0, abs(frames[lo - 1] - f) <= abs(frames[lo] - f) { return lo - 1 }
        return lo
    }
}
