// Who won each rally, how it ended, and each player's strokes, points and errors (points.py).
import Foundation

public enum Points {
    public static let pickHandBH = 0.2, pickMinS = 0.15, pickAfterS = 0.5, pickWindowS = 15.0
    public static let inM = 0.3, outM = 0.9, farOffM = 5.0
    public static let afterS = 2.5, startS = 0.6, minFlightS = 0.2, downS = 0.15
    public static let trackOutM = 1.5, netZoneM = 0.6
    public static let deadBallHits = 2
    public static let linkS = 0.9, flyGapS = 3.0, flyShare = 0.5, moveWinS = 0.3, moveHPerS = 0.166
    public static let stillFromS = 0.8, stillToS = 0.05, stillMPS = 0.4, minPlayHits = 3
    public static let deadAfterS = 0.3, deadMaxS = 2.5, endGuardS = 0.05
    public static let seenHoleS = 0.3, startBackS = 2.5, startLeadS = 0.4
    public static let tailS = 0.7, tailHits = 2, mergeS = 0.6, feedS = 4.0, feedHits = 3  // tidyRuns
    public static let forcedS = 0.55
    public static let attackGroups = ["杀球", "推扑"]
    static let other = ["near": "far", "far": "near"]
    static let sideZH = ["near": "近端", "far": "远端"]
    public static let labelMatchS = 1.5
    static let counted = ["high", "manual"]

    @inline(__always) static func pyRound(_ x: Double) -> Int { Int(x.rounded(.toNearestOrEven)) }

    /// A stroke as strokes.json holds it (the fields used here).
    public struct Stroke {
        public var frame: Int, timeS: Double
        public var playerID: Int?, playerName: String
        public var side: String?, type: String?, group: String
        public var needsReview: Bool
        public init(json r: JSON) {
            frame = r["frame"]?.int ?? 0; timeS = r["time_s"]?.double ?? 0
            playerID = r["player_id"]?.int; playerName = r["player_name"]?.string ?? ""
            side = r["side"]?.string; type = r["type"]?.string; group = r["group"]?.string ?? ""
            needsReview = r["needs_review"]?.bool ?? false
        }
    }

    public static func splitRallies(_ strokes: [Stroke], fps: Double, gapS: Double = Hits.rallyGapS) -> [[Stroke]] {
        var out: [[Stroke]] = []
        for s in strokes.sorted(by: { $0.frame < $1.frame }) {
            if let l = out.last?.last, Double(s.frame - l.frame) <= gapS * fps { out[out.count - 1].append(s) } else { out.append([s]) }
        }
        return out
    }

    /// shuttle_moving: per video frame, is the shuttle on the move?
    static func shuttleMoving(_ xy: [Point], fps: Double, frameHeight: Double) -> [Bool] {
        let n = xy.count
        var c = [Double](repeating: 0, count: n + 1)
        for i in 0..<n {
            var step = 0.0
            if i > 0 {
                let dx = xy[i].x - xy[i - 1].x, dy = xy[i].y - xy[i - 1].y
                let d = (dx * dx + dy * dy).squareRoot()
                if d.isFinite { step = d }
            }
            c[i + 1] = c[i] + step
        }
        let k = max(1, Int(moveWinS * fps))
        let thr = moveHPerS * frameHeight / fps
        return (0..<n).map { i in (c[min(n, i + (k - 1) / 2 + 1)] - c[max(0, i - k / 2)]) / Double(k) > thr }
    }

    /// hitter_speeds: each hit's player's mean speed before it; nil without player tracks.
    static func hitterSpeeds(_ strokes: [Stroke], _ tracking: Tracking?) -> [Double]? {
        guard let tracking, !tracking.tracks.isEmpty else { return nil }
        let t = tracking.timeS
        var speed: [Int: [Double]] = [:]
        for k in tracking.tracks {
            let (_, vel) = Movement.smoothTrack(k.xy, t, cov: k.measCov)
            speed[k.id] = vel.map { ($0.x * $0.x + $0.y * $0.y).squareRoot() }
        }
        return strokes.map { s in
            guard let pid = s.playerID, let v = speed[pid] else { return .nan }
            let a = PyMath.searchSorted(t, s.timeS - stillFromS, right: false), b = PyMath.searchSorted(t, s.timeS - stillToS, right: false)
            var sum = 0.0, cnt = 0
            if a < b { for x in v[a..<b] where x.isFinite { sum += x; cnt += 1 } }
            return cnt > 0 ? sum / Double(cnt) : .nan
        }
    }

    struct Run { var hits: [Stroke], rally: Bool?, serve: Bool, seen: Bool }

    /// split_play: runs of hits between which the shuttle stayed in play.
    static func splitPlay(_ strokes: [Stroke], fps: Double, moving: [Bool], speeds: [Double]?) -> [Run] {
        let order = strokes.indices.sorted { (strokes[$0].frame, $0) < (strokes[$1].frame, $1) }
        let s = order.map { strokes[$0] }
        func live(_ a: Stroke, _ b: Stroke) -> Bool {
            let gap = Double(b.frame - a.frame)
            if gap <= linkS * fps { return true }
            if gap > flyGapS * fps { return false }
            let lo = min(max(a.frame, 0), moving.count), hi = min(max(b.frame, lo), moving.count)
            let on = moving[lo..<hi].filter { $0 }.count
            return hi > lo && Double(on) >= flyShare * Double(hi - lo)
        }
        var out: [Run] = [], i = 0
        while i < s.count {
            var j = i
            while j + 1 < s.count && live(s[j], s[j + 1]) { j += 1 }
            let g = Array(s[i...j])
            let crossed = zip(g, g.dropFirst()).contains { $0.side != $1.side }
            let serve = speeds.map { $0[order[i]] <= stillMPS } ?? true
            out.append(Run(hits: g, rally: g.count >= 2 && crossed && (serve || g.count >= minPlayHits), serve: serve,
                           seen: speeds != nil && serve))
            i = j + 1
        }
        return out
    }

    /// rally_start: where the shuttle is first seen on its way to the first hit found, less startLeadS.
    static func rallyStart(_ firstFrame: Int, _ floorFrame: Int, _ xy: [Point], fps: Double) -> Double {
        var first = firstFrame, miss = 0, f = firstFrame
        let lo = max(floorFrame, firstFrame - pyRound(startBackS * fps), 0)
        while f > lo {
            f -= 1
            if f < xy.count && xy[f].x.isFinite { first = f; miss = 0 } else {
                miss += 1
                if Double(miss) > seenHoleS * fps { break }
            }
        }
        return PyMath.round(max(Double(first) / fps - startLeadS, Double(floorFrame) / fps, 0.0), 3)
    }

    /// rally_end: where the shuttle stops moving after the last hit.
    static func rallyEnd(_ lastFrame: Int, _ nextFrame: Int?, moving: [Bool], fps: Double) -> Double {
        var f = lastFrame + pyRound(deadAfterS * fps)
        let stop = lastFrame + pyRound(deadMaxS * fps)
        while f < stop && f < moving.count && f >= 0 && moving[f] { f += 1 }
        var end = Double(f) / fps
        if let nextFrame { end = min(end, Double(nextFrame) / fps - endGuardS) }
        return PyMath.round(max(end, Double(lastFrame) / fps), 3)
    }

    /// run_spans: (start, end) of each run, a rally from rallyStart to rallyEnd, any other run from its first
    /// hit to its last; never before the run before ended.
    static func runSpans(_ runs: [Run], fps: Double, moving: [Bool], xy: [Point]) -> [(Double, Double)] {
        var out: [(Double, Double)] = []
        for (i, r) in runs.enumerated() {
            let g = r.hits
            var start = g[0].timeS, end = g[g.count - 1].timeS
            if r.rally == true {
                start = rallyStart(g[0].frame, out.last.map { Int($0.1 * fps) } ?? 0, xy, fps: fps)
                end = rallyEnd(g[g.count - 1].frame, i + 1 < runs.count ? runs[i + 1].hits[0].frame : nil, moving: moving, fps: fps)
            }
            if let before = out.last { start = max(start, before.1) }
            out.append((start, max(end, start)))
        }
        return out
    }

    /// tidy_runs: the last hits of a rally cut off as a run of their own join it, a rally cut in two (the second
    /// part without a serve seen) is one, and a short rally just before the next one is the shuttle passed to
    /// the server.
    static func tidyRuns(_ runs: [Run], fps: Double, moving: [Bool], xy: [Point]) -> [Run] {
        let sp = runSpans(runs, fps: fps, moving: moving, xy: xy)
        var out: [Run] = [], ends: [Double] = []
        for (r, (s, e)) in zip(runs, sp) {
            if let last = out.last, last.rally == true {
                let gap = s - ends[ends.count - 1]
                if (r.rally != true && r.hits.count <= tailHits && gap <= tailS) || (r.rally == true && !r.seen && gap <= mergeS) {
                    out[out.count - 1].hits += r.hits
                    ends[ends.count - 1] = e
                    continue
                }
            }
            out.append(r)
            ends.append(e)
        }
        let sp2 = runSpans(out, fps: fps, moving: moving, xy: xy)
        var nxt: Double? = nil
        for i in out.indices.reversed() where out[i].rally == true {
            if let n = nxt, out[i].hits.count <= feedHits, n - sp2[i].1 <= feedS {
                out[i].rally = false
                continue
            }
            nxt = sp2[i].0
        }
        return out
    }

    struct Spot {
        var courtXY: Point, half: String, outsideM: Double, isIn: Bool?
        var fields: [(String, JSON)] {
            [("court_xy", .doubles([PyMath.round(courtXY.x, 2), PyMath.round(courtXY.y, 2)])), ("half", .string(half)),
             ("outside_m", .r2(outsideM)), ("in", isIn.map { .bool($0) } ?? .null)]
        }
    }

    static func judgeSpot(_ p: Point, singles: Bool, inM: Double = inM, outM: Double = outM) -> Spot {
        let inset = singles ? Court.singlesInset : 0
        let outside = max(inset - p.x, p.x - (Court.width - inset), -p.y, p.y - Court.length, 0)
        return Spot(courtXY: p, half: p.y < Court.netY ? "near" : "far", outsideM: outside,
                    isIn: outside <= inM ? true : (outside > outM ? false : nil))
    }

    struct HandHeights { var id: Int, side: String, height: [Double], spot: [Point], down: [Bool] }

    static func handHeights(_ data: SkeletonData, _ tracking: Tracking) -> [HandHeights] {
        let n = data.count
        return tracking.tracks.map { tr in
            var hand = [Point](repeating: .nan, count: n)
            var boxH = [Double](repeating: .nan, count: n), feet = boxH
            for i in tr.detIndex.indices where tr.detIndex[i] >= 0 {
                let p = tr.detIndex[i], b = data.bbox[i][p]
                boxH[i] = b[3] - b[1]; feet[i] = b[3]
                let ok = [9, 10].filter { data.scores[i][p][$0] >= Hits.kptThr }
                if !ok.isEmpty {
                    var k = ok[0]
                    for q in ok.dropFirst() where data.keypoints[i][p][q].y > data.keypoints[i][p][k].y { k = q }
                    hand[i] = data.keypoints[i][p][k]
                }
            }
            let up = Hits.uprightHeight(boxH)
            let height = (0..<n).map { (feet[$0] - hand[$0].y) / up[$0] }
            return HandHeights(id: tr.id, side: tr.side == 0 ? "near" : "far", height: height, spot: hand, down: height.map { $0 < pickHandBH })
        }
    }

    struct Pickup { var frame: Int, timeS: Double, playerID: Int, playerSide: String, spot: Spot }

    static func findPickup(_ hands: [HandHeights], frames: [Int], fps: Double, _ f0: Int, _ f1: Int, calib: CourtCalibration,
                           singles: Bool) -> Pickup? {
        let lo = frames.firstIndex { $0 >= f0 } ?? frames.count, hi = frames.firstIndex { $0 >= f1 } ?? frames.count
        if hi - lo < 2 { return nil }
        let step = PyMath.median(zip(frames[(lo + 1)..<hi], frames[lo..<(hi - 1)]).map { Double($0 - $1) }) / fps
        let need = max(2, pyRound(pickMinS / step))
        var best: Pickup? = nil
        for h in hands {
            var run = 0
            for j in lo..<hi {
                run = h.down[j] ? run + 1 : 0
                if run >= need {
                    let a = j - run + 1
                    var b = a
                    while b < hi && h.down[b] { b += 1 }
                    var k = a
                    for q in a..<b where !h.height[q].isNaN && (h.height[k].isNaN || h.height[q] < h.height[k]) { k = q }
                    if best == nil || frames[a] < best!.frame {
                        best = Pickup(frame: frames[a], timeS: PyMath.round(Double(frames[a]) / fps, 2), playerID: h.id,
                                      playerSide: h.side, spot: judgeSpot(calib.toCourt(h.spot[k]), singles: singles))
                    }
                    break
                }
            }
        }
        return best
    }

    struct TrackEnd { var frame: Int, xy: Point, flightS: Double, descending: Bool, spot: Spot? }

    static func findTrackEnd(_ xy: [Point], _ f0: Int, _ f1In: Int, fps: Double) -> TrackEnd? {
        let f1 = min(f1In, xy.count, f0 + pyRound(afterS * fps))
        let run = f0 < f1 ? (f0..<f1).filter { xy[$0].x.isFinite } : []
        guard let first = run.first, let last = run.last, Double(first - f0) <= startS * fps,
              Double(last - first) >= minFlightS * fps else { return nil }
        let tail = run.filter { $0 >= last - max(2, pyRound(downS * fps)) }
        return TrackEnd(frame: last, xy: Point(PyMath.round(xy[last].x, 1), PyMath.round(xy[last].y, 1)),
                        flightS: PyMath.round(Double(last - f0) / fps, 2),
                        descending: tail.count >= 2 && xy[tail[tail.count - 1]].y > xy[tail[0]].y, spot: nil)
    }

    static func spotVote(_ s: Spot?) -> (String?, String?) {
        guard let s = s, s.outsideM <= farOffM, let isIn = s.isIn else { return (nil, nil) }
        return isIn ? (other[s.half], "界内") : (s.half, "出界")
    }

    static func errorKind(_ rally: [Stroke], fps: Double) -> String {
        if rally.count < 2 { return "unforced" }
        let last = rally[rally.count - 1], before = rally[rally.count - 2]
        if before.side == last.side { return "unforced" }
        let quick = Double(last.frame - before.frame) / fps < forcedS
        let attack = attackGroups.contains(before.group) && !before.needsReview
        return quick || attack ? "forced" : "unforced"
    }

    public struct Rally {
        var n = 0, startS: Double, endS: Double, hits: Int
        var serveSeen = false
        var deadBall: Bool
        var last: Stroke
        var pickup: Pickup?, trackEnd: TrackEnd?, shuttleLay: String?, nextFirstHitSide: String?
        var winner: String?, confidence: String?
        var ending: String? = nil, error: (String, String?)? = nil
        var errorKindIfLost: String
        var program: (String?, String?, Bool)
        /// Start and end set by hand on the result page (the rally's span then is exactly this).
        var edited: UserSpan? = nil
        /// 「无效回合」 set by hand: a let (the serve is played again). Still a rally (its hits count), but no one
        /// wins it: it stays out of the score and of the winners and errors.
        var isLet = false

        /// A person's call: near | far, none (not a rally) or let.
        mutating func call(_ w: String) {
            deadBall = w == "none"
            isLet = w == "let"
            winner = w == "none" || w == "let" ? nil : w
            confidence = "manual"
        }
    }

    /// A rally's start and end set by hand (seconds in the recording); `winner` near | far | none | let, or nil.
    /// Seconds kept between a hand-set span and the rallies next to it (the app keeps rallies this far apart too).
    static let userGapS = 0.1

    public struct UserSpan: Equatable {
        public var startS: Double, endS: Double, winner: String?
        public init(startS: Double, endS: Double, winner: String? = nil) { self.startS = startS; self.endS = endS; self.winner = winner }
    }

    /// The runs with the hand-set spans laid over them: the hits inside a span make that span's rally; what is
    /// left of a run that a span cut into stays a rally only with minPlayHits hits or more. Spans with no hit in
    /// them make no rally (there is no last hit to judge). Returns the runs in order and which span each one is.
    static func applySpans(_ runs: [Run], _ spans: [UserSpan]) -> ([Run], [UserSpan?]) {
        let sp = spans.filter { $0.endS > $0.startS }.sorted { $0.startS < $1.startS }
        guard !sp.isEmpty else { return (runs, runs.map { _ in nil }) }
        func which(_ s: Stroke) -> Int? { sp.firstIndex { $0.startS <= s.timeS && s.timeS <= $0.endS } }
        var pieces: [(Run, UserSpan?)] = []
        var inside: [Int: [Stroke]] = [:]
        for r in runs {
            guard r.hits.contains(where: { which($0) != nil }) else { pieces.append((r, nil)); continue }
            var cur: [Stroke] = []
            func flush() {
                if !cur.isEmpty {
                    pieces.append((Run(hits: cur, rally: (r.rally ?? true) && cur.count >= minPlayHits, serve: false, seen: false), nil))
                }
                cur = []
            }
            for h in r.hits {
                if let k = which(h) { inside[k, default: []].append(h); flush() } else { cur.append(h) }
            }
            flush()
        }
        for (k, hits) in inside {
            pieces.append((Run(hits: hits.sorted { $0.frame < $1.frame }, rally: true, serve: true, seen: false), sp[k]))
        }
        pieces.sort { $0.0.hits[0].frame < $1.0.hits[0].frame }
        return (pieces.map(\.0), pieces.map(\.1))
    }

    public static func judgeRallies(_ strokes: [Stroke], shuttle xy: [Point], calib: CourtCalibration, fps: Double, singles: Bool,
                                    data: SkeletonData?, tracking: Tracking?, spans: [UserSpan] = []) -> [Rally] {
        let moving = shuttleMoving(xy, fps: fps, frameHeight: Double(calib.frameSize.1))
        let found = moving.contains(true)
            ? tidyRuns(splitPlay(strokes, fps: fps, moving: moving, speeds: hitterSpeeds(strokes, tracking)), fps: fps, moving: moving, xy: xy)
            : splitRallies(strokes, fps: fps).map { Run(hits: $0, rally: nil, serve: true, seen: false) }
        let (runs, userOf) = applySpans(found, spans)
        // every hand-set span, also one with no hit in it (it makes no rally here, but the rallies next to it keep off it)
        let userSp = spans.filter { $0.endS > $0.startS }
        let groups = runs.map(\.hits)
        let hands = data != nil && tracking != nil ? handHeights(data!, tracking!) : []
        let frames = data?.frame ?? []
        let endFrame = frames.last.map { $0 + 1 } ?? xy.count
        var out: [Rally] = []
        for (i, g) in groups.enumerated() {
            let last = g[g.count - 1]
            let nxt = i + 1 < groups.count ? groups[i + 1] : nil
            let f1 = nxt?[0].frame ?? endFrame
            var pick: Pickup? = nil
            if !hands.isEmpty {
                pick = findPickup(hands, frames: frames, fps: fps, last.frame + pyRound(pickAfterS * fps),
                                  min(f1, last.frame + pyRound(pickWindowS * fps)), calib: calib, singles: singles)
            }
            var track = findTrackEnd(xy, last.frame, f1, fps: fps)
            if track != nil { track!.spot = judgeSpot(calib.toCourt(track!.xy), singles: singles, outM: trackOutM) }
            var (winner, whereLay) = spotVote(pick?.spot)
            var conf: String? = winner != nil ? "high" : nil
            if winner == nil, let t = track, t.descending, abs(PyMath.round(t.spot!.courtXY.y, 2) - Court.netY) >= netZoneM {
                (winner, whereLay) = spotVote(t.spot)
                conf = winner != nil ? "low" : nil
            }
            let side = last.side
            if winner != nil && whereLay == "出界" && side == winner { conf = "low" }
            let run = runs[i]
            var start = g[0].timeS, end = last.timeS
            if run.rally == true {
                start = rallyStart(g[0].frame, out.last.map { Int($0.endS * fps) } ?? 0, xy, fps: fps)
                end = rallyEnd(last.frame, nxt?[0].frame, moving: moving, fps: fps)
            }
            if let u = userOf[i] {
                // set by hand: exactly this span; the rally before gives way
                start = u.startS
                end = u.endS
                if let b = out.indices.last, out[b].endS > start - userGapS { out[b].endS = max(out[b].startS, start - userGapS) }
            } else {
                if let before = out.last { start = max(start, before.endS) }
                // a rally the program found stays userGapS clear of the hand-set spans either side of it
                if let e = userSp.filter({ $0.endS <= g[0].timeS }).map(\.endS).max() { start = max(start, min(e + userGapS, g[0].timeS)) }
                if let a = userSp.filter({ $0.startS >= last.timeS }).map(\.startS).min() { end = max(min(end, a - userGapS), last.timeS) }
            }
            var row = Rally(startS: start, endS: max(end, start), hits: g.count,
                            serveSeen: run.rally == true && run.seen,
                            deadBall: run.rally.map { !$0 } ?? (g.count <= deadBallHits && pick == nil && !hands.isEmpty), last: last,
                            pickup: pick, trackEnd: track, shuttleLay: whereLay, nextFirstHitSide: nxt?[0].side,
                            winner: winner, confidence: conf, errorKindIfLost: errorKind(g, fps: fps), program: (nil, nil, false))
            if row.deadBall { row.winner = nil; row.confidence = nil }
            row.program = (row.winner, row.confidence, row.deadBall)
            row.edited = userOf[i]
            out.append(row)
        }
        settle(&out)
        return out
    }

    static func settle(_ rallies: inout [Rally]) {
        var n = 0
        for i in rallies.indices {
            rallies[i].ending = nil; rallies[i].error = nil
            let r = rallies[i]
            if !r.deadBall, let w = r.winner, let side = r.last.side {
                if w == side { rallies[i].ending = "winner" }
                else { rallies[i].ending = "error"; rallies[i].error = (r.errorKindIfLost, how(r)) }
            }
            if !r.deadBall { n += 1 }
            rallies[i].n = r.deadBall ? 0 : n
        }
    }

    static func how(_ r: Rally) -> String? {
        guard let spot = r.pickup?.spot ?? r.trackEnd?.spot else { return nil }
        let (bySpot, whereLay) = spotVote(spot)
        if bySpot != r.winner { return nil }
        return whereLay == "出界" ? "出界" : (spot.half == r.last.side ? "没过网" : nil)
    }

    /// Calls a person made on the result page (frame of the rally's last hit, winner near / far / none / let).
    public static func applyLabels(_ rallies: inout [Rally], _ labels: [(frame: Int, winner: String)], fps: Double) -> Int {
        var used = 0
        for lab in labels {
            var bi = -1
            for (i, r) in rallies.enumerated() where bi < 0 || abs(r.last.frame - lab.frame) < abs(rallies[bi].last.frame - lab.frame) { bi = i }
            if bi < 0 || Double(abs(rallies[bi].last.frame - lab.frame)) > labelMatchS * fps { continue }
            // a span set by hand is a rally: 「不算」 on it is kept with the span (its winner "none"), so a "none"
            // called by frame before the span was set does not hide it
            if lab.winner == "none", let u = rallies[bi].edited, u.winner == nil { continue }
            used += 1
            rallies[bi].call(lab.winner)
        }
        settle(&rallies)
        return used
    }

    static func rallyJSON(_ r: Rally) -> JSON {
        func spotObj(_ head: [(String, JSON)], _ s: Spot?) -> [(String, JSON)] { head + (s?.fields ?? []) }
        let pick: JSON = r.pickup.map { p in
            .object(spotObj([("frame", .int(p.frame)), ("time_s", .double(p.timeS)), ("player_id", .int(p.playerID)),
                             ("player_side", .string(p.playerSide))], p.spot))
        } ?? .null
        let track: JSON = r.trackEnd.map { t in
            .object(spotObj([("frame", .int(t.frame)), ("xy_px", .doubles([t.xy.x, t.xy.y])), ("flight_s", .double(t.flightS)),
                             ("descending", .bool(t.descending))], t.spot))
        } ?? .null
        func s(_ v: String?) -> JSON { v.map { .string($0) } ?? .null }
        let last = r.last
        return .object([
            ("n", .int(r.n)), ("start_s", .double(r.startS)), ("end_s", .double(r.endS)), ("hits", .int(r.hits)),
            ("serve_seen", .bool(r.serveSeen)), ("dead_ball", .bool(r.deadBall)),
            ("last_hit", .object([("frame", .int(last.frame)), ("time_s", .double(last.timeS)), ("player_id", last.playerID.map { .int($0) } ?? .null),
                                  ("side", s(last.side)), ("type", s(last.type)), ("group", .string(last.group)), ("needs_review", .bool(last.needsReview))])),
            ("clues", .object([("pickup", pick), ("track_end", track), ("shuttle_lay", s(r.shuttleLay)), ("next_first_hit_side", s(r.nextFirstHitSide))])),
            ("winner_side", s(r.winner)), ("confidence", s(r.confidence)), ("ending", s(r.ending)),
            ("error", r.error.map { .object([("kind", .string($0.0)), ("how", s($0.1))]) } ?? .null),
            ("error_kind_if_lost", .string(r.errorKindIfLost)),
            ("program", .object([("winner_side", s(r.program.0)), ("confidence", s(r.program.1)), ("dead_ball", .bool(r.program.2))])),
        ] + (r.isLet ? [("let", JSON.bool(true))] : []) + (r.edited.map { u in [("edited", JSON.object([("start_s", .double(u.startS)), ("end_s", .double(u.endS)), ("winner_side", s(u.winner))]))] } ?? []))
    }

    static func countsJSON(_ d: [(String, Int)]) -> JSON { .object(d.map { ($0.0, .int($0.1)) }) }

    static func bump(_ d: inout [(String, Int)], _ k: String) {
        if let i = d.firstIndex(where: { $0.0 == k }) { d[i].1 += 1 } else { d.append((k, 1)) }
    }

    static func playerTable(_ strokes: [Stroke], _ rallies: [Rally], names: [Int: String]) -> JSON {
        struct P {
            var id: Int, name: String, side: String?, hits = 0, unsure = 0
            var strokes: [(String, Int)] = [], guess: [(String, Int)] = []
            var winners = 0, errors = 0, unforced = 0, forced = 0
            var winnersBy: [(String, Int)] = [], errorsBy: [(String, Int)] = []
        }
        let skip = rallies.filter(\.deadBall).map { ($0.startS, $0.endS) }
        var table: [Int: P] = [:]
        for s in strokes {
            guard let pid = s.playerID, !skip.contains(where: { $0.0 <= s.timeS && s.timeS <= $0.1 }) else { continue }
            var p = table[pid] ?? P(id: pid, name: (names[pid] ?? "").isEmpty ? s.playerName : names[pid]!, side: s.side)
            p.hits += 1
            if s.needsReview { p.unsure += 1; bump(&p.guess, s.group) } else { bump(&p.strokes, s.group) }
            table[pid] = p
        }
        for r in rallies {
            guard let pid = r.last.playerID, var p = table[pid], r.ending != nil, let c = r.confidence, counted.contains(c) else { continue }
            let group = r.last.group + (r.last.needsReview ? "?" : "")
            if r.ending == "winner" { p.winners += 1; bump(&p.winnersBy, group) }
            else {
                p.errors += 1
                if r.error?.0 == "unforced" { p.unforced += 1 } else { p.forced += 1 }
                bump(&p.errorsBy, group)
            }
            table[pid] = p
        }
        return .array(table.keys.sorted().map { k in
            let p = table[k]!
            return .object([("id", .int(p.id)), ("name", .string(p.name)), ("side", p.side.map { .string($0) } ?? .null),
                            ("hits", .int(p.hits)), ("hits_unsure", .int(p.unsure)), ("strokes", countsJSON(p.strokes)),
                            ("strokes_guess", countsJSON(p.guess)), ("winners", .int(p.winners)), ("errors", .int(p.errors)),
                            ("unforced_errors", .int(p.unforced)), ("forced_errors", .int(p.forced)),
                            ("winners_by_type", countsJSON(p.winnersBy)), ("errors_by_type", countsJSON(p.errorsBy))])
        })
    }

    static func sideTable(_ rallies: [Rally]) -> JSON {
        var t: [String: [Int]] = ["near": [0, 0, 0, 0], "far": [0, 0, 0, 0]]
        for r in rallies {
            guard let w = r.winner, let c = r.confidence, counted.contains(c) else { continue }
            t[w]![0] += 1
            if r.ending == "winner" { t[w]![1] += 1 }
            else if r.ending == "error" { t[w]![2] += 1; if r.error?.0 == "unforced" { t[w]![3] += 1 } }
        }
        return .object(["near", "far"].map { s in
            (s, .object(zip(["points", "winners", "opponent_errors", "opponent_unforced_errors"], t[s]!).map { ($0.0, .int($0.1)) }))
        })
    }

    static let howToRead = [
        "谁赢这一分是推出来的，不是看见的：看死球后是谁弯腰把球捡起来、在哪捡（站着用拍子把球挑起来的认不出）。球躺在界内，它所在的半场丢分；明显在界外，它所在的半场得分。",
        "confidence：manual = 人在结果页上点的；high = 看到了捡球；low = 没看到捡球，只按最后一拍之后球轨迹的终点猜（不可靠，不计入得分和失误）；都没有就不判。program 是程序自己的判断。",
        "最后一拍漏掉时，得分的一边通常还对，但制胜球或失误会记到错的人头上。",
        "主动失误 = 丢分的最后一拍，而且它接的那一拍不是杀球/推扑，来球间隔也不短于 forced_s 秒；否则算受迫失误。",
        "回合从发球算到球停下：两拍之间球一直在动才算连着，发球前的递球、捡球不算进去。start_s 是第一拍之前球最早被看到的时刻再往前 0.4 秒（发球那一拍常常认不到或认晚），end_s 是最后一拍之后球停下的时刻。dead_ball 的不是回合，是回合之间把球打回给对方，这些拍不计入统计。",
        "hits_unsure 是类型没把握的击球：不计入 strokes，按最可能的大类计入 strokes_guess（是猜的）。winners_by_type / errors_by_type 里带 ? 的大类也是猜的。",
        "每个回合的第一拍按规则算发球（击球人离网不超过 5.3 米时；长短看接发球的人站在哪），其余拍不会被认成发球。",
    ]

    public static func json(_ strokesJSON: [JSON], _ rallies: [Rally], fps: Double, video: String = "", inputs: JSON = .object([]),
                            names: [Int: String] = [:], singles: Bool) -> JSON {
        let strokes = strokesJSON.map(Stroke.init)
        let real = rallies.filter { !$0.deadBall }
        let lets = real.filter(\.isLet).count
        let letField: [(String, JSON)] = lets > 0 ? [("let_rallies", .int(lets))] : []
        let head: [(String, JSON)] = [
            ("schema", .string("badminton.points/1")), ("video", .string(video)), ("fps", .double(fps)), ("inputs", inputs),
            ("format", .string(singles ? "单打" : "双打")),
            ("rules", .object([("rally_gap_s", .double(Hits.rallyGapS)), ("forced_s", .double(forcedS)),
                               ("attack_groups", .array(attackGroups.map { .string($0) })), ("in_m", .double(inM)),
                               ("out_m", .double(outM)), ("pick_hand_bh", .double(pickHandBH))])),
            ("how_to_read", .array(howToRead.map { .string($0) })),
            ("rallies_total", .int(real.count)),
            ("rallies_judged", .int(real.filter { $0.confidence.map(counted.contains) ?? false }.count)),
            ("rallies_labelled", .int(rallies.filter { $0.confidence == "manual" }.count)),
            ("rallies_guessed", .int(real.filter { $0.confidence == "low" }.count)),
            ("dead_ball_runs", .int(rallies.count - real.count)),
        ]
        let tail: [(String, JSON)] = [
            ("sides", sideTable(real)), ("players", playerTable(strokes, rallies, names: names)),
            ("rallies", .array(rallies.map(rallyJSON))),
        ]
        return .object(head + letField + tail)
    }

    /// points.run on what the earlier steps produced.
    public static func run(strokes strokesJSON: [JSON], fps: Double, shuttle: [Point], data: SkeletonData, tracking: Tracking,
                           court: CourtCalibration, playersPerSide: Int, names: [Int: String] = [:],
                           labels: [(frame: Int, winner: String)] = [], spans: [UserSpan] = [], video: String = "") -> JSON {
        let strokes = strokesJSON.map(Stroke.init)
        var rallies = judgeRallies(strokes, shuttle: shuttle, calib: court, fps: fps, singles: playersPerSide == 1, data: data, tracking: tracking,
                                   spans: spans)
        if !labels.isEmpty { _ = applyLabels(&rallies, labels, fps: fps) }
        // a winner set together with a hand-set span wins over a call matched by the last hit's frame
        var byHand = false
        for i in rallies.indices {
            guard let w = rallies[i].edited?.winner else { continue }
            rallies[i].call(w)
            byHand = true
        }
        if byHand { settle(&rallies) }
        return json(strokesJSON, rallies, fps: fps, video: video, names: names, singles: playersPerSide == 1)
    }
}
