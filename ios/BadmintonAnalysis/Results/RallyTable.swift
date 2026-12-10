import SwiftUI

/// 回合和得失分 (points.json), with the user's 「谁赢」 labels applied on the spot.
/// Port of the website's applyRallyLabels / pointsCard (cloud/public/app.js), which mirrors points.apply_labels.
struct RallyTable {
    struct Row {
        var raw: JSONValue
        var startS: Double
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

    static let counted: Set<String> = ["high", "manual"]

    init(doc: JSONValue, labels: [String: String]) {
        let fps = doc["fps"].double ?? 30
        let rallies = doc["rallies"].array
        rows = rallies.map { r in
            let base = r["program"].isNull ? r : r["program"]
            let last = r["last_hit"]
            return Row(raw: r, startS: r["start_s"].double ?? 0, hits: r["hits"].int ?? 0, lastFrame: last["frame"].int ?? 0,
                       lastSide: last["side"].string, lastPlayer: last["player_id"].string, lastType: last["type"].string ?? "",
                       lastNeedsReview: last["needs_review"].truthy, programDead: base["dead_ball"].truthy,
                       winnerSide: base["winner_side"].string, confidence: base["confidence"].string, deadBall: base["dead_ball"].truthy)
        }
        // A label belongs to the rally whose last hit is nearest (within 1.5 s).
        for (frameKey, winner) in labels {
            guard let frame = Int(frameKey), !rows.isEmpty else { continue }
            let best = rows.indices.min { abs(rows[$0].lastFrame - frame) < abs(rows[$1].lastFrame - frame) }!
            if Double(abs(rows[best].lastFrame - frame)) > 1.5 * fps { continue }
            rows[best].labelFrame = frame
            rows[best].labelWinner = winner
            rows[best].confidence = "manual"
            rows[best].deadBall = winner == "none"
            rows[best].winnerSide = winner == "none" ? nil : winner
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
        judged = real.filter { $0.winnerSide != nil && Self.counted.contains($0.confidence ?? "") }.count
        labelled = rows.filter { $0.labelFrame != nil }.count
    }
}
