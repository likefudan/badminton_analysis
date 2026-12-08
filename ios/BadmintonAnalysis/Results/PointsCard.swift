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

struct PointsCard: View {
    let video: Video
    let doc: JSONValue
    let names: [String: String]
    let edit: Bool
    @EnvironmentObject var model: ResultModel
    @State private var open = false
    @State private var error: String?

    var body: some View {
        let d = RallyTable(doc: doc, labels: model.rallyLabels)
        if !d.players.isEmpty && !d.rows.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                SectionTitle("回合和得失分")
                Text(summary(d)).font(.footnote).foregroundStyle(.secondary)
                GridTable(header: [""] + d.players.map(who), rows: tableRows(d)) { r, c in
                    c > 0 && tableRows(d)[r][0] == "主动失误" && !tableRows(d)[r][c].isEmpty
                }
                DisclosureGroup(isExpanded: $open) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(d.rows.indices, id: \.self) { i in
                            let r = d.rows[i]
                            if !(r.programDead && r.labelFrame == nil) { rallyRow(d, r) }
                        }
                    }
                    .padding(.top, 6)
                } label: {
                    Text(edit ? "每个回合：点谁赢（点时间跳到视频）" : "每个回合（点时间跳到视频）").font(.subheadline)
                }
                .onAppear { open = edit && d.judged < d.total }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            }
            .card()
        }
    }

    private func who(_ p: RallyTable.Player) -> String { names[p.id] ?? p.raw["name"].string ?? "\(p.id) 号" }

    private func sideName(_ d: RallyTable, _ side: String) -> String {
        let ps = d.players.filter { $0.side == side }.map(who)
        return (side == "near" ? "近端" : "远端") + (ps.isEmpty ? "" : "（\(ps.joined(separator: "、"))）")
    }

    private func summary(_ d: RallyTable) -> String {
        var s = "\(d.total) 个回合，判出谁赢的 \(d.judged) 个"
        if d.labelled > 0 { s += "（\(d.labelled) 个是\(edit ? "你" : "手动")标的）" }
        if d.judged > 0 { s += "：\(sideName(d, "near")) \(d.sides["near"] ?? 0) 分，\(sideName(d, "far")) \(d.sides["far"] ?? 0) 分" }
        s += "。程序是看死球后谁弯腰捡球、在哪捡推出来的，没看到捡球的回合不判"
        s += edit ? "；下面每个回合可以自己点谁赢。" : "。"
        s += "击球类型是模型认的，每回合第一拍按规则算发球"
        let guessed = d.players.contains { !$0.raw["strokes_guess"].object.isEmpty }
        s += guessed ? "；「+n?」是模型没把握、按最可能的大类猜的次数。" : "。"
        return s
    }

    private func tableRows(_ d: RallyTable) -> [[String]] {
        let sure = { (p: RallyTable.Player, g: String) in p.raw["strokes"][g].int ?? 0 }
        let guess = { (p: RallyTable.Player, g: String) in p.raw["strokes_guess"][g].int ?? 0 }
        var groups: [String] = []
        for p in d.players {
            for g in Array(p.raw["strokes"].object.keys) + Array(p.raw["strokes_guess"].object.keys) where !groups.contains(g) { groups.append(g) }
        }
        let total = { (g: String) in d.players.reduce(0) { $0 + sure($1, g) + guess($1, g) } }
        groups.sort { total($0) > total($1) }
        let hasGuess = d.players.contains { !$0.raw["strokes_guess"].object.isEmpty }
        let blank = { (n: Int) in n == 0 ? "" : String(n) }
        var rows: [[String]] = [["击球"] + d.players.map { String($0.raw["hits"].int ?? 0) }]
        for g in groups {
            rows.append([g] + d.players.map { p in blank(sure(p, g)) + (guess(p, g) > 0 ? " +\(guess(p, g))?" : "") })
        }
        rows.append([hasGuess ? "其中没把握（+?）" : "类型没把握"] + d.players.map { blank($0.raw["hits_unsure"].int ?? 0) })
        rows.append(["制胜球"] + d.players.map { blank($0.winners) })
        rows.append(["主动失误"] + d.players.map { blank($0.unforced) })
        rows.append(["受迫失误"] + d.players.map { blank($0.forced) })
        return rows
    }

    @ViewBuilder
    private func rallyRow(_ d: RallyTable, _ r: RallyTable.Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Button(Fmt.clock(r.startS)) { model.seek(video, r.startS + 1.5) }.font(.subheadline.monospacedDigit())
                Text(text(d, r)).font(.subheadline)
            }
            if edit {
                HStack {
                    ForEach([("near", "近端赢"), ("far", "远端赢"), ("none", "不算")], id: \.0) { w, t in
                        let on = r.labelWinner == w
                        Button(t) { Task { await label(r.labelFrame ?? r.lastFrame, on ? nil : w) } }
                            .buttonStyle(.soft(on ? Theme.accent : .secondary)).controlSize(.mini)
                    }
                }
            }
        }
    }

    private func text(_ d: RallyTable, _ r: RallyTable.Row) -> String {
        let nameOf = { (id: String?) -> String in
            if let p = d.players.first(where: { $0.id == id }) { return who(p) }
            return "\(id ?? "?") 号"
        }
        var t: String
        if r.deadBall { t = "不算回合" }
        else if let w = r.winnerSide, RallyTable.counted.contains(r.confidence ?? "") {
            let how = r.ending == "winner" ? "制胜球"
                : r.ending == "error" ? (r.errorKind == "unforced" ? "主动失误" : "受迫失误") + (r.errorHow.map { "（\($0)）" } ?? "") : ""
            t = "回合 \(r.n) · \(r.hits) 拍：\(w == "near" ? "近端" : "远端")得分：\(nameOf(r.lastPlayer)) \(r.lastNeedsReview ? "" : r.lastType + " ")\(how)"
        } else { t = "回合 \(r.n) · \(r.hits) 拍：没判出谁赢" }
        if r.labelFrame != nil { t += edit ? " · 你标的" : " · 手动标的" }
        else if r.confidence == "high" { t += " · 程序看到捡球" }
        return t
    }

    private func label(_ frame: Int, _ winner: String?) async {
        let before = model.rallyLabels
        if let winner { model.rallyLabels[String(frame)] = winner } else { model.rallyLabels[String(frame)] = nil }
        let item: [String: Any] = winner.map { ["frame": frame, "winner": $0] } ?? ["frame": frame, "delete": true]
        do {
            try await APIClient.shared.data("/videos/\(video.id)/rally-labels", method: "PUT", json: ["items": [item]])
            error = nil
        } catch {
            model.rallyLabels = before
            self.error = "没存上：" + error.localizedDescription
        }
    }
}
