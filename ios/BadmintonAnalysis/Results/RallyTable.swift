import SwiftUI

/// 回合和得失分 (points.json), with the user's 「谁赢」 labels applied on the spot.
/// Port of the website's applyRallyLabels / pointsCard (cloud/public/app.js), which mirrors points.apply_labels.
struct RallyTable {
    struct Row {
        var raw: JSONValue
        var startS: Double
        var endS: Double
        var hits: Int
        var lastFrame: Int
        var lastSide: String?
        var lastPlayer: String?
        var lastType: String
        var lastNeedsReview: Bool
        var programDead: Bool
        var winnerSide: String?
        var confidence: String?
        var deadBall: Bool
        var labelFrame: Int?
        var labelWinner: String?
        var n = 0
        var ending: String?          // winner | error
        var errorKind: String?       // unforced | forced
        var errorHow: String?
        /// The start and end were set by hand (the RallyEdit's id).
        var editId: String?
        /// The program's start and end before any hand-set one.
        var programStartS: Double
        var programEndS: Double
        /// false: a rally the program did not find (added by hand).
        var programFound = true
        /// 「无效回合」: a let, played again from the serve. A rally all the same (its hits count, it has a number),
        /// but no one won it: out of the score and of the serve check.
        var isLet = false

        /// A person's call: near | far, none (not a rally) or let.
        mutating func call(_ w: String) {
            labelWinner = w
            confidence = "manual"
            deadBall = w == "none"
            isLet = w == "let"
            winnerSide = w == "none" || w == "let" ? nil : w
        }
    }
    struct Player {
        var raw: JSONValue
        var id: String
        var side: String?
        var winners = 0, errors = 0, unforced = 0, forced = 0
    }

    var rows: [Row] = []
    var players: [Player] = []
    var sides: [String: Int] = ["near": 0, "far": 0]
    var total = 0, judged = 0, labelled = 0
    /// Rallies marked 「无效回合」 (counted in `total` and `judged`: someone looked at them).
    var lets = 0

    static let counted: Set<String> = ["high", "manual"]
    /// Rallies are at least this far apart (s): a span set by hand pushes the rallies next to it this far back.
    static let minGapS = 0.1

    /// `undone`: spans taken back since the results were made. `hitTimes`: every hit (s), to count those in a span not worked in yet.
    init(doc: JSONValue, labels: [String: String], edits: [RallyEdit] = [], undone: [RallyEdit] = [], hitTimes: [Double] = []) {
        let fps = doc["fps"].double ?? 30
        let rallies = doc["rallies"].array
        rows = rallies.map { r in
            let base = r["program"].isNull ? r : r["program"]
            let last = r["last_hit"]
            let a = r["start_s"].double ?? 0, b = r["end_s"].double ?? r["last_hit"]["time_s"].double ?? a
            return Row(raw: r, startS: a, endS: max(a, b), hits: r["hits"].int ?? 0, lastFrame: last["frame"].int ?? 0,
                       lastSide: last["side"].string, lastPlayer: last["player_id"].string, lastType: last["type"].string ?? "",
                       lastNeedsReview: last["needs_review"].truthy, programDead: base["dead_ball"].truthy,
                       winnerSide: base["winner_side"].string, confidence: base["confidence"].string, deadBall: base["dead_ball"].truthy,
                       programStartS: a, programEndS: max(a, b))
        }
        Self.takeBack(undone, from: &rows, hitTimes: hitTimes)
        Self.lay(edits, over: &rows, fps: fps, hitTimes: hitTimes)
        // A label belongs to the rally whose last hit is nearest (within 1.5 s).
        for (frameKey, winner) in labels {
            guard let frame = Int(frameKey), !rows.isEmpty else { continue }
            let best = rows.indices.min { abs(rows[$0].lastFrame - frame) < abs(rows[$1].lastFrame - frame) }!
            if Double(abs(rows[best].lastFrame - frame)) > 1.5 * fps { continue }
            // 「不算回合」 said before a span was set by hand there does not hide it: a span set by hand is a rally,
            // and 「不算」 on it afterwards is kept with the span (its winner "none")
            if winner == "none", rows[best].editId != nil || !rows[best].raw["edited"].isNull {
                let byHand = edits.first { $0.id == rows[best].editId }?.winner ?? rows[best].raw["edited"]["winner_side"].string
                if byHand == nil { continue }
            }
            rows[best].labelFrame = frame
            rows[best].call(winner)
        }
        // a winner set with a hand-set span (kept with the rally when its last hit changes), unless a call by frame is newer
        for i in rows.indices where rows[i].labelFrame == nil {
            let w = edits.first { $0.id == rows[i].editId }?.winner ?? rows[i].raw["edited"]["winner_side"].string
            guard let w else { continue }
            rows[i].call(w)
        }
        var n = 0
        for i in rows.indices {
            var r = rows[i]
            if r.deadBall { r.n = 0 } else { n += 1; r.n = n }
            if !r.deadBall, let w = r.winnerSide, let side = r.lastSide {
                if w == side { r.ending = "winner" } else {
                    r.ending = "error"
                    let orig = rallies.first { $0["last_hit"]["frame"].int == r.lastFrame }
                    let origErr = orig?["error"] ?? .null
                    let how = !origErr.isNull && orig?["winner_side"].string == w ? origErr["how"].string : nil
                    r.errorKind = r.raw["error_kind_if_lost"].string ?? origErr["kind"].string ?? "unforced"
                    r.errorHow = how
                }
            }
            rows[i] = r
        }
        players = doc["players"].array.map { Player(raw: $0, id: $0["id"].string ?? "?", side: $0["side"].string) }
        for r in rows where !r.deadBall {
            guard let w = r.winnerSide, Self.counted.contains(r.confidence ?? "") else { continue }
            sides[w, default: 0] += 1
            guard let e = r.ending, let i = players.firstIndex(where: { $0.id == r.lastPlayer }) else { continue }
            if e == "winner" { players[i].winners += 1 } else {
                players[i].errors += 1
                if r.errorKind == "forced" { players[i].forced += 1 } else { players[i].unforced += 1 }
            }
        }
        let real = rows.filter { !$0.deadBall }
        total = real.count
        judged = real.filter { ($0.winnerSide != nil || $0.isLet) && Self.counted.contains($0.confidence ?? "") }.count
        lets = real.filter(\.isLet).count
        labelled = rows.filter { $0.labelFrame != nil }.count
    }

    private static func worked(_ e: RallyEdit, in r: Row) -> Bool {
        let ed = r.raw["edited"]
        return abs((ed["start_s"].double ?? -9) - e.startS) < 0.01 && abs((ed["end_s"].double ?? -9) - e.endS) < 0.01
    }

    private static func count(_ hitTimes: [Double], _ a: Double, _ b: Double) -> Int { hitTimes.reduce(0) { $0 + (a <= $1 && $1 <= b ? 1 : 0) } }

    /// Spans worked into points.json and taken back since: the program's start and end again; a rally added by hand goes.
    static func takeBack(_ undone: [RallyEdit], from rows: inout [Row], hitTimes: [Double]) {
        for e in undone {
            guard let i = rows.firstIndex(where: { worked(e, in: $0) }) else { continue }
            guard let a = e.programStartS, let b = e.programEndS else { rows.remove(at: i); continue }
            rows[i].startS = a
            rows[i].endS = max(a, b)
            rows[i].programStartS = a
            rows[i].programEndS = max(a, b)
            if !hitTimes.isEmpty { rows[i].hits = count(hitTimes, a, b) }
        }
    }

    /// Hand-set starts and ends shown at once, before 「重跑后处理」 has worked them into points.json: the rally they
    /// overlap most takes the span, rallies mostly inside it go, the others give way; a span over no rally is a
    /// rally of its own (no hits found in it). A span already worked in (points.json has it as `edited`) is only marked.
    static func lay(_ edits: [RallyEdit], over rows: inout [Row], fps: Double, hitTimes: [Double] = []) {
        for e in edits.sorted(by: { $0.startS < $1.startS }) {
            func overlap(_ r: Row) -> Double { min(r.endS, e.endS) - max(r.startS, e.startS) }
            /// A rally next to the span gives way, to `minGapS` from it.
            func give(_ i: Int) {
                if rows[i].startS < e.startS { rows[i].endS = max(rows[i].startS, min(rows[i].endS, e.startS - minGapS)) }
                else { rows[i].startS = min(rows[i].endS, max(rows[i].startS, e.endS + minGapS)) }
            }
            let baked = rows.firstIndex { worked(e, in: $0) && abs($0.startS - e.startS) < 0.01 && abs($0.endS - e.endS) < 0.01 }
            if let b = baked {
                rows[b].editId = e.id
                if let a = e.programStartS { rows[b].programStartS = a }
                if let z = e.programEndS { rows[b].programEndS = z }
                rows[b].programFound = e.programStartS != nil
                for i in rows.indices where i != b && overlap(rows[i]) > -minGapS && !rows[i].deadBall { give(i) }
                continue
            }
            let touching = rows.indices.filter { overlap(rows[$0]) > -minGapS || (rows[$0].startS == rows[$0].endS && e.startS <= rows[$0].startS && rows[$0].startS <= e.endS) }
            // A rally added by hand only takes over a rally mostly inside it: one it just touches (the next rally's serve
            // a moment before its end) keeps its own last hit, which is where 谁赢了这一分 plays from.
            func mostlyIn(_ r: Row) -> Bool { let mid = (r.startS + r.endS) / 2; return e.startS <= mid && mid <= e.endS }
            let owners = e.programStartS == nil ? touching.filter { mostlyIn(rows[$0]) } : touching
            // the rally it covers most (a real rally before a run of hits between rallies)
            if let main = owners.max(by: { (!rows[$0].deadBall ? 1 : 0, overlap(rows[$0])) < (!rows[$1].deadBall ? 1 : 0, overlap(rows[$1])) }) {
                var drop: [Int] = []
                for i in touching where i != main {
                    let mid = (rows[i].startS + rows[i].endS) / 2
                    if e.startS <= mid && mid <= e.endS { rows[main].hits += rows[i].hits; drop.append(i) }
                    else { give(i) }
                }
                rows[main].startS = e.startS
                rows[main].endS = e.endS
                if !hitTimes.isEmpty { rows[main].hits = count(hitTimes, e.startS, e.endS) }
                rows[main].editId = e.id
                rows[main].programFound = e.programStartS != nil
                rows[main].deadBall = false     // set by hand: it is a rally
                for i in drop.sorted(by: >) { rows.remove(at: i) }
            } else {
                for i in touching { give(i) }
                let f = Int((e.endS * fps).rounded())
                rows.append(Row(raw: .null, startS: e.startS, endS: e.endS, hits: count(hitTimes, e.startS, e.endS), lastFrame: f, lastSide: nil, lastPlayer: nil,
                                lastType: "", lastNeedsReview: false, programDead: false, winnerSide: nil, confidence: nil,
                                deadBall: false, editId: e.id, programStartS: e.programStartS ?? e.startS, programEndS: e.programEndS ?? e.endS,
                                programFound: false))
            }
        }
        rows.sort { $0.startS < $1.startS }
    }
}

// MARK: checking the calls with the serve

extension RallyTable {
    /// A rally whose winner does not match the next rally's server: whoever wins a point serves the next one.
    struct ServeClash: Equatable {
        /// The rally the call is on (its last hit's frame) and the rally after it.
        var rally: Int, next: Int
        /// The next rally's number.
        var nextN: Int
        /// Who the rally was called for, and who hit the next rally's first hit (its serve).
        var won: String, served: String
    }

    /// Two rallies further apart than this are not compared: players may have changed ends (between games, or at 11 in a third).
    static let serveGapS = 60.0

    /// Each rally's server: the side of its first hit when the program saw it as a serve, by the rally's last hit's frame.
    /// `hits`: every hit as (time in s, side).
    func servers(hits: [(Double, String?)], fps: Double) -> [Int: String] {
        let hits = hits.sorted { $0.0 < $1.0 }
        var out: [Int: String] = [:]
        // only where the serve was seen (its hitter stood still before it): otherwise the first hit found may be the return
        for r in rows where !r.deadBall && r.hits > 0 && r.raw["serve_seen"].truthy {
            let last = r.raw.isNull ? r.endS : Double(r.lastFrame) / max(1, fps)
            guard let first = hits.first(where: { $0.0 >= r.startS - 0.3 && $0.0 <= last + 0.01 }), let side = first.1 else { continue }
            out[r.lastFrame] = side
        }
        return out
    }

    /// The rallies whose winner (counted calls only) is not the side that served the next rally, within `serveGapS`.
    /// A let is passed over: the same side serves again, so a point is compared with the serve after the let.
    func serveClashes(servers: [Int: String]) -> [ServeClash] {
        let real = rows.filter { !$0.deadBall && !$0.isLet }
        var out: [ServeClash] = []
        for (a, b) in zip(real, real.dropFirst()) {
            guard let won = a.winnerSide, Self.counted.contains(a.confidence ?? ""), let served = servers[b.lastFrame],
                  b.startS - a.endS <= Self.serveGapS, won != served else { continue }
            out.append(ServeClash(rally: a.lastFrame, next: b.lastFrame, nextN: b.n, won: won, served: served))
        }
        return out
    }
}
