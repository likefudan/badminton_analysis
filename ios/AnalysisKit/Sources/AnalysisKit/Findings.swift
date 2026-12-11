// Coach findings (findings.py): what the short coach report is allowed to say. The program decides
// the conclusions from the numbers the earlier steps wrote; CoachReport.swift only words them.
// Same thresholds, gates and tie-breaks as the Python file, so the phone and the Mac say the same.
import Foundation

/// The language a coach report is worded in. Simplified Chinese is the one the Mac (coach_report.py) writes.
public enum CoachLanguage: String, Sendable {
    case zhHans = "zh-Hans", en, zhHant = "zh-Hant"
}

public enum Findings {
    public static let schema = "badminton.findings/1"

    // gates
    static let minRallies = 10, minInPlayS = 300.0, floorRallies = 4, floorInPlayS = 120.0
    static let minTrackedPct = 90.0, sigmaK = 2.0, minDiffPct = 10.0, halfSlack = 5.0
    static let exampleMinS = 4.0, maxExamples = 3, maxImprovements = 2
    static let tierWeight = ["A": 1.0, "B": 0.7]
    // thresholds
    static let m1BackPct = 35.0, m1PartnerDiff = 15.0, m1GoodBackPct = 25.0
    static let m2SidePct = 62.0
    static let m3FrontPct = 10.0, m3OppDiff = 10.0, m3GoodFrontPct = 20.0
    static let m4DropPct = 15.0, m4GoodDropPct = 5.0, m4MinRallies = 9
    static let m5LongPctl = 75.0, m5DiffPct = 25.0, m5MinLong = 4
    static let d1TransitionPct = 35.0, d1GoodPct = 25.0
    static let d2ClosePct = 25.0, d2GoodPct = 5.0
    static let d3ZonePct = 40.0
    static let d4SwapsPerMin = 1.0, d4BackPct = 50.0, d4GoodSwapsPerMin = 2.0
    static let d5SharePct = 65.0, d5MinHits = 30, d5GoodBand = (45.0, 55.0)
    static let s1DownPct = 35.0, s1Min = 8, s1GoodPct = 60.0
    static let sMinStrokes = 5, sGoodSharePct = 70.0, s3BadSharePct = 66.7
    static let pMinJudged = 10
    static let p1MinUnforced = 3.0, p1Share = 0.5, p1GoodRatio = 2.0, p1MinWinners = 3.0
    static let p2Hits = 3, p2LostPct = 60.0, p2Min = 6

    static let overhead = ["杀球", "高远/平高", "吊球"], downward = ["杀球", "吊球"]
    static let netGroups = ["放网", "勾对角", "挑球", "推扑"]
    static let counted = ["high", "manual"]
    static let other = ["near": "far", "far": "near"]
    public static let zoneZh = ["front_left": "前场左侧", "front_right": "前场右侧", "mid_left": "中场左侧", "mid_right": "中场右侧",
                                "back_left": "后场左侧", "back_right": "后场右侧"]
    static let pairZones = ["front_left", "front_right", "mid_left", "mid_right", "back_left", "back_right"]
    static let ruleOrder = ["M1", "M2", "M3", "M4", "M5", "D1", "D2", "D3", "D4", "D5", "S1", "S2", "S3", "S4", "P1", "P2"]
    static let pairRules = ["D1", "D2", "D3", "D4", "D5"]

    // MARK: the shared files

    static func bundled(_ name: String) -> JSON {
        guard let url = Bundle.module.url(forResource: name, withExtension: "json"), let d = try? Data(contentsOf: url),
              let j = try? JSON.parse(String(decoding: d, as: UTF8.self)) else { return .object([]) }
        return j
    }
    /// coach_drills.json: what to practise for each finding.
    public static let drills: JSON = bundled("coach_drills")
    /// coach_texts.json: every wording of the report, and the rule table.
    public static let texts: JSON = bundled("coach_texts")
    /// The same two files in English and Traditional Chinese (coach_texts.en.json, …): the same keys, ids
    /// and numbers, only the words differ. The findings themselves are the same in every language.
    static let textsEn: JSON = bundled("coach_texts.en"), textsHant: JSON = bundled("coach_texts.zh-Hant")
    static let drillsEn: JSON = bundled("coach_drills.en"), drillsHant: JSON = bundled("coach_drills.zh-Hant")
    public static func texts(_ lang: CoachLanguage) -> JSON {
        switch lang { case .zhHans: texts; case .en: textsEn; case .zhHant: textsHant }
    }
    public static func drills(_ lang: CoachLanguage) -> JSON {
        switch lang { case .zhHans: drills; case .en: drillsEn; case .zhHant: drillsHant }
    }

    struct Rule { let title: String, strength: String?, category: String, tier: String, trainable: Double, scale: Double }
    static func rule(_ id: String) -> Rule {
        let a = texts["rules"]?[id]?.array ?? []
        guard a.count == 6 else { return Rule(title: id, strength: nil, category: id, tier: "C", trainable: 0, scale: 1) }
        return Rule(title: a[0].string ?? id, strength: a[1].string, category: a[2].string ?? "", tier: a[3].string ?? "C",
                    trainable: num(a[4]) ?? 0, scale: num(a[5]) ?? 1)
    }

    /// drills_for: the default drill first, then the others that fit.
    public static func drillsFor(_ rule: String, _ fmt: String, library: JSON = drills) -> [String] {
        let first = library["primary"]?[rule]?[fmt]?.string
        let rest = (library["drills"]?.array ?? []).filter { d in
            (d["findings"]?.array ?? []).contains(.string(rule)) && (d["formats"]?.array ?? []).contains(.string(fmt)) && d["id"]?.string != first
        }.compactMap { $0["id"]?.string }
        return (first.map { [$0] } ?? []) + rest
    }

    // MARK: Python-like helpers

    /// round(x, n) on a float, keeping the sign of zero (json writes -0.0).
    static func rnd(_ x: Double, _ n: Int) -> Double {
        guard x.isFinite else { return x }
        return Double(String(format: "%.\(n)f", x)) ?? x
    }
    static func r1(_ x: Double) -> Double { rnd(x, 1) }
    static func pct(_ a: Double, _ b: Double) -> Double { b != 0 ? r1(100.0 * a / b) : 0.0 }
    static func pct(_ a: Int, _ b: Int) -> Double { pct(Double(a), Double(b)) }
    /// A number, or nil for missing / null / anything else.
    static func num(_ j: JSON?) -> Double? {
        switch j { case let .double(d)?: return d; case let .int(i)?: return Double(i); default: return nil }
    }
    static func truthy(_ j: JSON?) -> Bool {
        switch j {
        case nil, .null?: return false
        case let .bool(b)?: return b
        case let .int(i)?: return i != 0
        case let .double(d)?: return d != 0
        case let .string(s)?: return !s.isEmpty
        case let .array(a)?: return !a.isEmpty
        case let .object(o)?: return !o.isEmpty
        }
    }
    static func D(_ x: Double?) -> JSON { x.map { .double($0) } ?? .null }
    static func DS(_ x: [Double]?) -> JSON { x.map { .array($0.map { .double($0) }) } ?? .null }
    static func B(_ x: Bool?) -> JSON { x.map { .bool($0) } ?? .null }
    static func pairs(_ x: [[Int]]) -> JSON { .array(x.map { .array($0.map { .int($0) }) }) }
    static func rows(_ j: JSON?) -> [[Int]]? {
        guard let a = j?.array else { return nil }
        return a.map { ($0.array ?? []).map { $0.int ?? 0 } }
    }

    // MARK: what the rules read

    struct Context {
        let movement: JSON
        let players: [JSON]
        let pairs: [JSON]
        let points: JSON?
        let technique: JSON?
        let sigma: [Int: JSON]
        let library: JSON
        let inPlayS: Double
        let rallies: [(start: Double, end: Double)]
        let lengths: [Double]
        let doubles: Bool, singles: Bool
        var half = 0
        var halfTimeS = Double.infinity
        let hits: [JSON]
        let small: Bool, tooShort: Bool

        init(movement: JSON, positioning: [JSON], strokes: JSON?, points: JSON?, technique: JSON?, sigma: [Int: JSON], library: JSON) {
            self.movement = movement
            players = movement["players"]?.array ?? []
            pairs = positioning.filter { $0["formation_pct"] != nil }
            let pts: JSON? = (truthy(points) && points?["rallies"] != nil && points?["rallies"] != .null) ? points : nil
            self.points = pts
            self.technique = technique
            self.sigma = sigma.filter { truthy($0.value) }
            self.library = library
            inPlayS = num(movement["in_play_s"]) ?? 0.0
            rallies = (movement["rallies"]?.array ?? []).map { (num($0["start_s"]) ?? 0, num($0["end_s"]) ?? 0) }
            lengths = rallies.map { $0.end - $0.start }
            let near = players.filter { $0["side"]?.string == "near" }.count, far = players.filter { $0["side"]?.string == "far" }.count
            doubles = near == 2 && far == 2
            singles = near == 1 && far == 1
            let total = lengths.reduce(0, +)
            var run = 0.0
            for (i, length) in lengths.enumerated() {
                run += length
                if run >= total / 2 { half = i + 1; break }
            }
            half = min(max(half, 1), max(rallies.count - 1, 1))
            halfTimeS = half < rallies.count ? rallies[half].start : .infinity
            let dead: [(Double, Double)] = (pts?["rallies"]?.array ?? []).filter { truthy($0["dead_ball"]) }
                .map { (num($0["start_s"]) ?? 0, num($0["end_s"]) ?? 0) }
            hits = (strokes?["strokes"]?.array ?? []).filter { s in
                guard let pid = s["player_id"], pid != .null else { return false }
                let t = num(s["time_s"]) ?? 0
                return !dead.contains { $0.0 <= t && t <= $0.1 }
            }
            small = rallies.count < minRallies || inPlayS < minInPlayS
            tooShort = rallies.count < floorRallies || inPlayS < floorInPlayS
        }

        func trackedPct(_ p: JSON) -> Double { pct(num(p["in_play_s"]) ?? 0.0, inPlayS) }
        func partner(_ p: JSON) -> JSON? {
            let mates = players.filter { $0["side"] == p["side"] && $0["side"] != nil && $0["id"] != p["id"] }
            return mates.count == 1 ? mates[0] : nil
        }
        func pair(_ p: JSON) -> JSON? {
            guard let id = p["id"] else { return nil }
            return pairs.first { ($0["ids"]?.array ?? []).contains(id) }
        }
        func sg(_ p: JSON) -> JSON? { p["id"]?.int.flatMap { sigma[$0] } }
        /// Per-rally rows summed over the first and the second half.
        func halves(_ rows: [[Int]]?) -> [[Int]]? {
            guard let rows, !rows.isEmpty, rows.count == rallies.count, rows.count >= 2 else { return nil }
            let width = rows[0].count
            return [Array(rows[..<half]), Array(rows[half...])].map { part in (0..<width).map { k in part.reduce(0) { $0 + $1[k] } } }
        }
        /// Start times of the rallies where the score is highest, in time order.
        func examples(_ n: Int = maxExamples, _ scoreOf: (Int) -> Double?) -> [Double] {
            var scored: [(Double, Int)] = []
            for i in rallies.indices where lengths[i] >= exampleMinS {
                if let s = scoreOf(i), s > 0 { scored.append((s, i)) }
            }
            scored.sort { $0.0 != $1.0 ? $0.0 > $1.0 : $0.1 < $1.1 }
            return scored.prefix(n).map(\.1).sorted().map { r1(rallies[$0].start) }
        }
        func inFirstHalf(_ j: JSON, _ key: String) -> Bool { (num(j[key]) ?? 0) < halfTimeS }
    }

    /// zone_share_shifted: share (%) of the heatmap's positions in a zone with the zone line moved.
    public static func zoneShareShifted(_ heatmap: JSON?, side: String, what: String, shiftM: Double) -> Double? {
        guard let counts = heatmap?["counts"]?.array, let xe = heatmap?["x_edges"]?.array?.map({ num($0) ?? .nan }),
              let ye = heatmap?["y_edges"]?.array?.map({ num($0) ?? .nan }) else { return nil }
        var total = 0.0, inside = 0.0
        let third = Court.netY / 3
        for (j, row) in counts.enumerated() {
            guard j + 1 < ye.count else { break }
            let yc = (ye[j] + ye[j + 1]) / 2
            let depth = side == "near" ? Court.netY - yc : yc - Court.netY
            for (i, cell) in (row.array ?? []).enumerated() {
                guard let c = num(cell), c != 0, i + 1 < xe.count else { continue }
                let xc = (xe[i] + xe[i + 1]) / 2
                let fromLeft = side == "near" ? xc : Court.width - xc
                total += c
                switch what {
                case "back": if depth >= 2 * third + shiftM { inside += c }
                case "front": if depth < third + shiftM { inside += c }
                default: if fromLeft < Court.width / 2 + shiftM { inside += c }
                }
            }
        }
        return total != 0 ? pct(inside, total) : nil
    }

    static func spread(_ times: [Double], _ n: Int = maxExamples) -> [Double] {
        let t = times.sorted()
        if t.count <= n { return t.map(r1) }
        return (0..<n).map { k in r1(t[Int((Double(k * (t.count - 1)) / Double(n - 1)).rounded(.toNearestOrEven))]) }
    }

    struct Check {
        var rule: String, value: JSON, threshold: JSON, unit: String
        var fired = false, good = false, excess = 0.0
        var numbers: [(String, JSON)] = []
        var gates: [(String, Bool?)] = []
        var examples: [Double] = []
        var target: (String, JSON)? = nil
        var variant = "", neverFar = false, shared = false
    }

    // MARK: movement rules

    static func ruleM1(_ c: Context, _ p: JSON) -> Check? {
        let z = p["zones_pct"]
        guard let back = num(z?["back"]) else { return nil }
        let rws = rows(p["rally_zone_frames"]), h = c.halves(rws), sg = c.sg(p), side = p["side"]?.string ?? ""
        let mate = c.doubles ? c.partner(p) : nil
        let usable = (rws?.count ?? 0) == c.rallies.count && !(rws ?? []).isEmpty
        guard let mate else {
            let robust = sg.flatMap { zoneShareShifted(p["heatmap"], side: side, what: "back", shiftM: sigmaK * (num($0["along_m"]) ?? 0)) }
            let halfVals = h.map { $0.map { pct($0[2], $0[4]) } }
            let fired = back >= m1BackPct, good = back <= m1GoodBackPct
            let error: Bool? = robust.map { fired ? $0 >= m1BackPct : true }
            let halves: Bool? = halfVals.map { $0.allSatisfy { fired ? $0 >= m1BackPct - halfSlack : $0 <= m1GoodBackPct + halfSlack } }
            let ex = usable && fired ? c.examples { i in rws![i][4] != 0 ? pct(rws![i][2], rws![i][4]) : nil } : []
            return Check(rule: "M1", value: z!["back"]!, threshold: .double(m1BackPct), unit: "%", fired: fired, good: good,
                         excess: fired ? back - m1BackPct : m1GoodBackPct - back,
                         numbers: [("back_pct", z!["back"]!), ("mid_pct", z?["mid"] ?? .null), ("back_pct_halves", DS(halfVals)),
                                   ("back_pct_if_line_moved", D(robust))],
                         gates: [("error", error), ("halves", halves)], examples: ex,
                         target: ("back_pct_below", .double(m1BackPct - 5.0)), variant: "singles", neverFar: true)
        }
        guard let mback = num(mate["zones_pct"]?["back"]) else { return nil }
        let diff = r1(back - mback)
        var robust: Double? = nil
        if let sg, let msg = c.sg(mate) {
            let own = zoneShareShifted(p["heatmap"], side: side, what: "back", shiftM: sigmaK * (num(sg["along_m"]) ?? 0))
            let oth = zoneShareShifted(mate["heatmap"], side: mate["side"]?.string ?? "", what: "back", shiftM: -sigmaK * (num(msg["along_m"]) ?? 0))
            if let own, let oth { robust = r1(own - oth) }
        }
        let mrows = rows(mate["rally_zone_frames"]), mh = c.halves(mrows)
        var halfVals: [Double]? = nil
        if let h, let mh { halfVals = zip(h, mh).map { r1(pct($0[2], $0[4]) - pct($1[2], $1[4])) } }
        let fired = diff >= m1PartnerDiff
        var ex: [Double] = []
        if fired, usable, let rws, let mrows, rws.count == mrows.count {
            ex = c.examples { i in rws[i][4] != 0 && mrows[i][4] != 0 ? pct(rws[i][2], rws[i][4]) - pct(mrows[i][2], mrows[i][4]) : nil }
        }
        return Check(rule: "M1", value: .double(diff), threshold: .double(m1PartnerDiff), unit: "个百分点", fired: fired,
                     excess: diff - m1PartnerDiff,
                     numbers: [("back_pct", z!["back"]!), ("partner_back_pct", mate["zones_pct"]!["back"]!), ("diff_pct", .double(diff)),
                               ("partner", mate["name"] ?? .null), ("diff_pct_halves", DS(halfVals)), ("diff_pct_if_lines_moved", D(robust))],
                     gates: [("error", robust.map { $0 >= minDiffPct }), ("halves", halfVals.map { $0.allSatisfy { $0 >= m1PartnerDiff - halfSlack } })],
                     examples: ex, target: ("diff_pct_below", .double(minDiffPct)), variant: "doubles")
    }

    static func ruleM2(_ c: Context, _ p: JSON) -> Check? {
        let z = p["zones_pct"]
        guard c.singles, let left = num(z?["left"]) else { return nil }
        let side = left >= (num(z?["right"]) ?? 0.0) ? "left" : "right"
        guard let shareJ = z?[side], let share = num(shareJ) else { return nil }
        let h = c.halves(rows(p["rally_zone_frames"]))
        let halfVals = h.map { $0.map { side == "left" ? pct($0[3], $0[4]) : pct($0[4] - $0[3], $0[4]) } }
        var robust: Double? = nil
        if let sg = c.sg(p),
           let l = zoneShareShifted(p["heatmap"], side: p["side"]?.string ?? "", what: "left",
                                    shiftM: (side == "left" ? -1.0 : 1.0) * sigmaK * (num(sg["across_m"]) ?? 0)) {
            robust = side == "left" ? l : r1(100.0 - l)
        }
        let fired = share >= m2SidePct
        return Check(rule: "M2", value: shareJ, threshold: .double(m2SidePct), unit: "%", fired: fired, excess: share - m2SidePct,
                     numbers: [("side", .string(side)), ("side_pct", shareJ), ("side_pct_halves", DS(halfVals)), ("side_pct_if_line_moved", D(robust))],
                     gates: [("error", robust.map { $0 >= m2SidePct }), ("halves", halfVals.map { $0.allSatisfy { $0 >= m2SidePct - halfSlack } })],
                     target: ("side_pct_below", .double(m2SidePct - 5.0)))
    }

    static func ruleM3(_ c: Context, _ p: JSON) -> Check? {
        let z = p["zones_pct"]
        guard let frontJ = z?["front"], let front = num(frontJ) else { return nil }
        let rws = rows(p["rally_zone_frames"]), h = c.halves(rws), sg = c.sg(p), side = p["side"]?.string ?? ""
        let mate = c.doubles ? c.partner(p) : nil
        let mfrontJ = mate?["zones_pct"]?["front"], mfront = num(mfrontJ)
        let halfVals = h.map { $0.map { pct($0[0], $0[4]) } }
        func shifted(_ k: Double) -> Double? {
            sg.flatMap { zoneShareShifted(p["heatmap"], side: side, what: "front", shiftM: k * sigmaK * (num($0["along_m"]) ?? 0)) }
        }
        let low = front <= m3FrontPct, high = front >= m3GoodFrontPct
        var numbers: [(String, JSON)] = [("front_pct", frontJ), ("front_pct_halves", DS(halfVals))]
        var error: Bool? = nil, halves: Bool? = nil
        var fired = low, good = high
        if let mate, let mfront {
            let diff = r1(mfront - front)
            var robust: Double? = nil
            if sg != nil, let msg = c.sg(mate) {
                let own = shifted(1)
                let oth = zoneShareShifted(mate["heatmap"], side: mate["side"]?.string ?? "", what: "front", shiftM: -sigmaK * (num(msg["along_m"]) ?? 0))
                if let own, let oth { robust = r1(oth - own) }
            }
            let mh = c.halves(rows(mate["rally_zone_frames"]))
            var diffHalves: [Double]? = nil
            if let h, let mh { diffHalves = zip(h, mh).map { r1(pct($1[0], $1[4]) - pct($0[0], $0[4])) } }
            fired = low && diff >= m3OppDiff
            good = high
            numbers += [("partner", mate["name"] ?? .null), ("partner_front_pct", mfrontJ!), ("diff_pct", .double(diff)),
                        ("diff_pct_halves", DS(diffHalves)), ("diff_pct_if_lines_moved", D(robust))]
            if fired {
                error = robust.map { $0 >= minDiffPct }
                halves = diffHalves.map { $0.allSatisfy { $0 >= m3OppDiff - halfSlack } }
            }
        }
        if (fired && mfront == nil) || good {
            let moved = shifted(fired ? 1 : -1)
            numbers.append(("front_pct_if_line_moved", D(moved)))
            error = moved.map { fired ? $0 <= m3FrontPct : $0 >= m3GoodFrontPct }
            halves = halfVals.map { $0.allSatisfy { fired ? $0 <= m3FrontPct + halfSlack : $0 >= m3GoodFrontPct - halfSlack } }
        }
        var ex: [Double] = []
        if fired, let rws, !rws.isEmpty, rws.count == c.rallies.count {
            ex = c.examples { i in rws[i][4] != 0 ? 100.0 - pct(rws[i][0], rws[i][4]) : nil }
        }
        return Check(rule: "M3", value: frontJ, threshold: .double(m3FrontPct), unit: "%", fired: fired, good: good,
                     excess: fired ? m3FrontPct - front : front - m3GoodFrontPct, numbers: numbers,
                     gates: fired || good ? [("error", error), ("halves", halves)] : [], examples: ex,
                     target: ("front_pct_above", .double(m3FrontPct + 5.0)), variant: mfront == nil ? "singles" : "doubles", neverFar: true)
    }

    static func ruleM4(_ c: Context, _ p: JSON) -> Check? {
        let d = (p["rally_distances_m"]?.array ?? []).map { num($0) ?? 0 }
        let n = c.rallies.count
        guard d.count == n, n >= 3 else { return nil }
        let k = n / 3
        var speeds: [Double] = []
        for (a, b) in [(0, k), (k, n - k), (n - k, n)] {
            let t = c.lengths[a..<b].reduce(0, +)
            speeds.append(t > 0 ? rnd(d[a..<b].reduce(0, +) / t, 2) : 0.0)
        }
        let first = speeds[0], mid = speeds[1], last = speeds[2]
        guard first > 0 else { return nil }
        let drop = r1(100.0 * (first - last) / first)
        let fired = drop >= m4DropPct, good = drop <= m4GoodDropPct
        let trend = fired ? (mid <= first && last <= mid) : true
        return Check(rule: "M4", value: .double(drop), threshold: .double(m4DropPct), unit: "%", fired: fired, good: good,
                     excess: fired ? drop - m4DropPct : m4GoodDropPct - drop,
                     numbers: [("speed_first_mps", .double(first)), ("speed_mid_mps", .double(mid)), ("speed_last_mps", .double(last)),
                               ("drop_pct", .double(drop)), ("rallies_per_third", .int(k))],
                     gates: [("sample", n >= m4MinRallies), ("halves", trend)], target: ("drop_pct_below", .double(m4DropPct - 5.0)))
    }

    // MARK: points rules

    static func judged(_ c: Context) -> [JSON] {
        (c.points?["rallies"]?.array ?? []).filter {
            !truthy($0["dead_ball"]) && truthy($0["winner_side"]) && counted.contains($0["confidence"]?.string ?? "")
        }
    }
    static func pointsSample(_ c: Context) -> Bool {
        let total = num(c.points?["rallies_total"]) ?? 0, j = num(c.points?["rallies_judged"]) ?? 0
        return j >= Double(pMinJudged) && 2 * j > total
    }
    static func percentile(_ values: [Double], _ q: Double) -> Double {
        let v = values.sorted()
        let pos = Double(v.count - 1) * q / 100.0
        let lo = Int(pos), hi = min(lo + 1, v.count - 1)
        return v[lo] + (v[hi] - v[lo]) * (pos - Double(lo))
    }
    static func len(_ r: JSON) -> Double { (num(r["end_s"]) ?? 0) - (num(r["start_s"]) ?? 0) }

    static func ruleM5(_ c: Context, _ p: JSON) -> Check? {
        guard let pts = c.points else { return nil }
        let real = (pts["rallies"]?.array ?? []).filter { !truthy($0["dead_ball"]) }
        let jd = judged(c)
        guard real.count >= 4, !jd.isEmpty else { return nil }
        let cut = rnd(percentile(real.map(len), m5LongPctl), 1)
        let long = jd.filter { len($0) > cut }, short = jd.filter { len($0) <= cut }
        guard !long.isEmpty, !short.isEmpty else { return nil }
        func won(_ rs: [JSON]) -> Int { rs.filter { $0["winner_side"] == p["side"] }.count }
        let wl = pct(won(long), long.count), ws = pct(won(short), short.count)
        let diff = r1(wl - ws)
        let fired = diff <= -m5DiffPct, good = diff >= m5DiffPct
        let lost = long.filter { $0["winner_side"] != p["side"] }.map { num($0["start_s"]) ?? 0 }
        return Check(rule: "M5", value: .double(diff), threshold: .double(-m5DiffPct), unit: "个百分点", fired: fired, good: good,
                     excess: abs(diff) - m5DiffPct,
                     numbers: [("long_over_s", .double(cut)), ("long_judged", .int(long.count)), ("long_won", .int(won(long))),
                               ("long_win_pct", .double(wl)), ("short_judged", .int(short.count)), ("short_won", .int(won(short))),
                               ("short_win_pct", .double(ws)), ("diff_pct", .double(diff))],
                     gates: [("sample", pointsSample(c) && long.count >= m5MinLong)], examples: fired ? spread(lost) : [],
                     target: ("long_win_pct_above", .double(r1(ws - m5DiffPct + 5.0))), shared: true)
    }

    static func ruleP1(_ c: Context, _ p: JSON) -> Check? {
        guard let pts = c.points, let row = (pts["players"]?.array ?? []).first(where: { $0["id"] == p["id"] }) else { return nil }
        let unforcedJ = row["unforced_errors"] ?? .int(0), winnersJ = row["winners"] ?? .int(0)
        let unforced = num(unforcedJ) ?? 0, winners = num(winnersJ) ?? 0
        let side = p["side"]?.string ?? ""
        let lostJ: JSON = other[side].flatMap { pts["sides"]?[$0]?["points"] } ?? .int(0)
        let lost = num(lostJ) ?? 0
        let fired = unforced >= p1MinUnforced && unforced >= p1Share * lost
        let good = winners >= p1MinWinners && winners >= p1GoodRatio * unforced
        let mine = judged(c).filter {
            $0["ending"]?.string == "error" && $0["error"]?["kind"]?.string == "unforced" && $0["last_hit"]?["player_id"] == p["id"]
        }
        var kinds: [(String, Int)] = []
        for r in mine where !truthy(r["last_hit"]?["needs_review"]) {
            let g = r["last_hit"]?["group"]?.string ?? ""
            if let i = kinds.firstIndex(where: { $0.0 == g }) { kinds[i].1 += 1 } else { kinds.append((g, 1)) }
        }
        var top: (String, Int)? = nil
        for k in kinds.sorted(by: { Array($0.0.unicodeScalars.map(\.value)).lexicographicallyPrecedes($1.0.unicodeScalars.map(\.value)) })
        where top == nil || k.1 > top!.1 { top = k }
        let focus: (String, Int)? = top.flatMap { $0.1 >= 2 && Double(2 * $0.1) >= unforced ? $0 : nil }
        let halves = [mine.filter { (num($0["end_s"]) ?? 0) < c.halfTimeS }.count, mine.filter { (num($0["end_s"]) ?? 0) >= c.halfTimeS }.count]
        let share = lost != 0 ? rnd(unforced / lost, 2) : 0.0
        var target: JSON = .double(max(unforced - 2, 1))
        if case let .int(u) = unforcedJ { target = .int(max(u - 2, 1)) }
        return Check(rule: "P1", value: unforcedJ, threshold: .int(Int(p1MinUnforced)), unit: "次", fired: fired, good: good,
                     excess: fired ? share - p1Share : 0.0,
                     numbers: [("unforced_errors", unforcedJ), ("forced_errors", row["forced_errors"] ?? .int(0)), ("winners", winnersJ),
                               ("side_points_lost", lostJ), ("share_of_lost", .double(share)),
                               ("focus_group", focus.map { .string($0.0) } ?? .null), ("focus_count", .int(focus?.1 ?? 0)),
                               ("unforced_halves", .array(halves.map { .int($0) })),
                               ("rallies_judged", pts["rallies_judged"] ?? .int(0)), ("rallies_total", pts["rallies_total"] ?? .int(0))],
                     gates: [("sample", pointsSample(c)), ("halves", fired ? halves.allSatisfy { $0 >= 1 } : true)],
                     examples: fired ? spread(mine.map { num($0["end_s"]) ?? 0 }) : [], target: ("unforced_errors_below", target))
    }

    static func ruleP2(_ c: Context, _ p: JSON) -> Check? {
        guard c.points != nil else { return nil }
        let short = judged(c).filter { (num($0["hits"]) ?? 0) <= Double(p2Hits) }
        guard !short.isEmpty else { return nil }
        let lost = short.filter { $0["winner_side"] != p["side"] }
        let lostPct = pct(lost.count, short.count)
        let fired = lostPct >= p2LostPct, good = 100.0 - lostPct >= p2LostPct
        let halves: [[Int]] = [true, false].map { first in
            [lost, short].map { rs in rs.filter { ((num($0["end_s"]) ?? 0) < c.halfTimeS) == first }.count }
        }
        let ok = halves.allSatisfy { an in
            an[1] >= 2 && (fired ? pct(an[0], an[1]) >= p2LostPct - 2 * halfSlack : 100.0 - pct(an[0], an[1]) >= p2LostPct - 2 * halfSlack)
        }
        return Check(rule: "P2", value: .double(lostPct), threshold: .double(p2LostPct), unit: "%", fired: fired, good: good,
                     excess: abs(lostPct - 50.0) - (p2LostPct - 50.0),
                     numbers: [("short_rallies", .int(short.count)), ("short_lost", .int(lost.count)), ("short_won", .int(short.count - lost.count)),
                               ("short_lost_pct", .double(lostPct)), ("max_hits", .int(p2Hits)), ("lost_of_short_halves", pairs(halves))],
                     gates: [("sample", pointsSample(c) && short.count >= p2Min), ("halves", fired || good ? ok : true)],
                     examples: fired ? spread(lost.map { num($0["start_s"]) ?? 0 }) : [],
                     target: ("short_lost_pct_below", .double(p2LostPct - 10.0)), shared: true)
    }

    // MARK: doubles rules

    static func usable(_ c: Context, _ r: [[Int]]?) -> [[Int]]? { (r?.isEmpty == false && r!.count == c.rallies.count) ? r : nil }

    static func ruleD1(_ c: Context, _ p: JSON) -> Check? {
        guard let rep = c.pair(p), let f = rep["formation_pct"], let transJ = f["transition"], let trans = num(transJ) else { return nil }
        let rws = rows(rep["rally_frames"]), h = c.halves(rws)
        let halfVals = h.map { $0.map { pct($0[0] - $0[1] - $0[2], $0[0]) } }
        let fired = trans >= d1TransitionPct, good = trans <= d1GoodPct
        var ex: [Double] = []
        if fired, let r = usable(c, rws) { ex = c.examples { i in r[i][0] != 0 ? pct(r[i][0] - r[i][1] - r[i][2], r[i][0]) : nil } }
        return Check(rule: "D1", value: transJ, threshold: .double(d1TransitionPct), unit: "%", fired: fired, good: good,
                     excess: fired ? trans - d1TransitionPct : d1GoodPct - trans,
                     numbers: [("transition_pct", transJ), ("front_back_pct", f["front_back"] ?? .null), ("side_by_side_pct", f["side_by_side"] ?? .null),
                               ("transition_pct_halves", DS(halfVals)), ("pair_seen_pct", .double(pct(num(rep["analysed_s"]) ?? 0.0, c.inPlayS)))],
                     gates: [("halves", halfVals.map { $0.allSatisfy { fired ? $0 >= d1TransitionPct - halfSlack : $0 <= d1GoodPct + halfSlack } })],
                     examples: ex, target: ("transition_pct_below", .double(d1TransitionPct - 5.0)), shared: true)
    }

    static func gapZone(_ zones: JSON?) -> String {
        var best = pairZones[0], bestV = -Double.infinity
        for k in pairZones { let v = num(zones?[k]) ?? 0.0; if v > bestV { best = k; bestV = v } }
        return best
    }

    static func ruleD2(_ c: Context, _ p: JSON) -> Check? {
        guard let rep = c.pair(p), let closeJ = rep["spacing_m"]?["too_close_pct"], let close = num(closeJ) else { return nil }
        let rws = rows(rep["rally_frames"]), h = c.halves(rws)
        let halfVals = h.map { $0.map { pct($0[3], $0[0]) } }
        let gap = gapZone(rep["open_court"]?["biggest_gap_zone_pct"])
        let fired = close >= d2ClosePct, good = close <= d2GoodPct
        var ex: [Double] = []
        if fired, let r = usable(c, rws) { ex = c.examples { i in r[i][0] != 0 ? pct(r[i][3], r[i][0]) : nil } }
        return Check(rule: "D2", value: closeJ, threshold: .double(d2ClosePct), unit: "%", fired: fired, good: good,
                     excess: fired ? close - d2ClosePct : d2GoodPct - close,
                     numbers: [("too_close_pct", closeJ), ("close_m", .double(1.5)), ("mean_spacing_m", rep["spacing_m"]?["mean"] ?? .null),
                               ("gap_zone", .string(gap)), ("too_close_pct_halves", DS(halfVals))],
                     gates: [("halves", halfVals.map { $0.allSatisfy { fired ? $0 >= d2ClosePct - halfSlack : $0 <= d2GoodPct + halfSlack } })],
                     examples: ex, target: ("too_close_pct_below", .double(d2ClosePct - 5.0)), shared: true)
    }

    static func ruleD3(_ c: Context, _ p: JSON) -> Check? {
        guard let rep = c.pair(p), let zones = rep["open_court"]?["biggest_gap_zone_pct"] else { return nil }
        let gap = gapZone(zones)
        let shareJ = zones[gap] ?? .double(0.0), share = num(shareJ) ?? 0.0
        let k = 4 + pairZones.firstIndex(of: gap)!
        let rws = rows(rep["rally_frames"]), h = c.halves(rws)
        let halfVals = h.map { $0.map { pct($0[k], $0[0]) } }
        let fired = share >= d3ZonePct
        var ex: [Double] = []
        if fired, let r = usable(c, rws) { ex = c.examples { i in r[i][0] != 0 ? pct(r[i][k], r[i][0]) : nil } }
        return Check(rule: "D3", value: shareJ, threshold: .double(d3ZonePct), unit: "%", fired: fired, excess: share - d3ZonePct,
                     numbers: [("gap_zone", .string(gap)), ("gap_zone_pct", shareJ), ("gap_zone_pct_halves", DS(halfVals))],
                     gates: [("halves", halfVals.map { $0.allSatisfy { $0 >= d3ZonePct - halfSlack } })],
                     examples: ex, target: ("gap_zone_pct_below", .double(d3ZonePct - 10.0)), neverFar: true, shared: true)
    }

    static func ruleD4(_ c: Context, _ p: JSON) -> Check? {
        guard let rep = c.pair(p), let mate = c.partner(p) else { return nil }
        let minutes = (num(rep["analysed_s"]) ?? 0.0) / 60.0
        guard minutes > 0, let swapsJ = rep["rotations"]?["front_back_swaps"], let swaps = num(swapsJ) else { return nil }
        let rate = rnd(swaps / minutes, 2)
        var backs: [(String, JSON)] = []  // a dict keyed by name, as in Python
        for q in [p, mate] {
            let name = q["name"]?.string ?? "", v = q["zones_pct"]?["back"] ?? .double(0.0)
            if let i = backs.firstIndex(where: { $0.0 == name }) { backs[i].1 = v } else { backs.append((name, v)) }
        }
        var stuck = backs[0]
        for b in backs where (num(b.1) ?? 0) > (num(stuck.1) ?? 0) { stuck = b }
        let fired = rate < d4SwapsPerMin && (num(stuck.1) ?? 0) >= d4BackPct
        let good = rate >= d4GoodSwapsPerMin
        let times = (rep["rotations"]?["front_back_swap_times_s"]?.array ?? []).map { num($0) ?? 0 }
        let halves = [times.filter { $0 < c.halfTimeS }.count, times.filter { $0 >= c.halfTimeS }.count]
        let halfMin = minutes / 2
        let rates = halves.map { rnd(Double($0) / halfMin, 2) }
        let ok = rates.allSatisfy { fired ? $0 < d4SwapsPerMin * 1.5 : $0 >= d4GoodSwapsPerMin * 0.5 }
        return Check(rule: "D4", value: .double(rate), threshold: .double(d4SwapsPerMin), unit: "次/分钟", fired: fired, good: good,
                     excess: fired ? d4SwapsPerMin - rate : rate - d4GoodSwapsPerMin,
                     numbers: [("front_back_swaps", swapsJ), ("swaps_per_min", .double(rate)), ("back_player", .string(stuck.0)),
                               ("back_player_back_pct", stuck.1), ("swaps_per_min_halves", DS(rates))],
                     gates: [("halves", fired || good ? ok : true)], target: ("swaps_per_min_above", .double(d4SwapsPerMin)), shared: true)
    }

    static func ruleD5(_ c: Context, _ p: JSON) -> Check? {
        guard let mate = c.partner(p), !c.hits.isEmpty else { return nil }
        let mine = c.hits.filter { $0["player_id"] == p["id"] }, theirs = c.hits.filter { $0["player_id"] == mate["id"] }
        let total = mine.count + theirs.count
        guard total > 0 else { return nil }
        let share = pct(mine.count, total)
        let top = max(share, r1(100.0 - share))
        let fired = top >= d5SharePct, good = d5GoodBand.0 <= share && share <= d5GoodBand.1
        let halves: [Double] = [true, false].map { first in
            let a = mine.filter { c.inFirstHalf($0, "time_s") == first }.count, b = theirs.filter { c.inFirstHalf($0, "time_s") == first }.count
            return pct(a, a + b)
        }
        let leader = share >= 50.0 ? p["name"] : mate["name"]
        let leadHalves = share >= 50.0 ? halves : halves.map { r1(100.0 - $0) }
        return Check(rule: "D5", value: .double(top), threshold: .double(d5SharePct), unit: "%", fired: fired, good: good,
                     excess: fired ? top - d5SharePct : 0.0,
                     numbers: [("hits", .int(mine.count)), ("partner_hits", .int(theirs.count)), ("share_pct", .double(share)),
                               ("leader", leader ?? .null), ("leader_share_pct", .double(top)), ("leader_share_pct_halves", DS(leadHalves))],
                     gates: [("sample", total >= d5MinHits), ("halves", fired ? leadHalves.allSatisfy { $0 >= d5SharePct - halfSlack } : true)],
                     target: ("leader_share_pct_below", .double(d5SharePct - 5.0)), shared: true)
    }

    // MARK: stroke rules

    static func ruleS1(_ c: Context, _ p: JSON) -> Check? {
        let sure = c.hits.filter { $0["player_id"] == p["id"] && !truthy($0["needs_review"]) && overhead.contains($0["group"]?.string ?? "") }
        guard !sure.isEmpty else { return nil }
        func isDown(_ s: JSON) -> Bool { downward.contains(s["group"]?.string ?? "") }
        let down = sure.filter(isDown)
        let share = pct(down.count, sure.count)
        let fired = share <= s1DownPct, good = share >= s1GoodPct
        let halves: [[Int]] = [true, false].map { first in
            let part = sure.filter { c.inFirstHalf($0, "time_s") == first }
            return [part.filter(isDown).count, part.count]
        }
        let ok = halves.allSatisfy { an in
            an[1] >= 2 && (fired ? pct(an[0], an[1]) <= s1DownPct + 2 * halfSlack : pct(an[0], an[1]) >= s1GoodPct - 2 * halfSlack)
        }
        let lifted = sure.filter { !isDown($0) }.map { num($0["time_s"]) ?? 0 }
        return Check(rule: "S1", value: .double(share), threshold: .double(s1DownPct), unit: "%", fired: fired, good: good,
                     excess: fired ? s1DownPct - share : share - s1GoodPct,
                     numbers: [("overhead", .int(sure.count)), ("downward", .int(down.count)),
                               ("smashes", .int(sure.filter { $0["group"]?.string == "杀球" }.count)),
                               ("drops", .int(sure.filter { $0["group"]?.string == "吊球" }.count)), ("clears", .int(sure.count - down.count)),
                               ("downward_pct", .double(share)), ("downward_of_overhead_halves", pairs(halves))],
                     gates: [("sample", sure.count >= s1Min), ("halves", fired || good ? ok : true)],
                     examples: fired ? spread(lifted) : [], target: ("downward_pct_above", .double(s1DownPct + 10.0)))
    }

    static func technique(_ c: Context, _ p: JSON, _ groups: [String]) -> [JSON] {
        guard truthy(c.technique) else { return [] }
        return (c.technique?["strokes"]?.array ?? []).filter {
            $0["player_id"] == p["id"] && $0["player_id"] != nil && truthy($0["ok"]) && !truthy($0["type_needs_review"])
                && groups.contains($0["group"]?.string ?? "")
        }
    }
    static func pctl(_ s: JSON, _ key: String) -> Double? { num(s["percentiles"]?[key]) }

    static func shareRule(_ c: Context, _ rule: String, _ strokes: [JSON], bad: (JSON) -> Bool, fine: (JSON) -> Bool,
                          numbers extra: [(String, JSON)], target: (String, JSON), badSharePct: Double = 50.0) -> Check? {
        guard !strokes.isEmpty else { return nil }
        let n = strokes.count, nb = strokes.filter(bad).count, nf = strokes.filter(fine).count
        let share = pct(nb, n)
        let fired = badSharePct == 50.0 ? share > badSharePct : share >= badSharePct
        let good = pct(nf, n) >= sGoodSharePct
        let halves: [[Int]] = [true, false].map { first in
            let part = strokes.filter { c.inFirstHalf($0, "time_s") == first }
            return [part.filter { fired ? bad($0) : fine($0) }.count, part.count]
        }
        let ok = halves.allSatisfy { $0[1] >= 2 && 5 * $0[0] >= 2 * $0[1] }
        return Check(rule: rule, value: .double(share), threshold: .double(badSharePct), unit: "%", fired: fired, good: good && !fired,
                     excess: fired ? share - badSharePct : pct(nf, n) - sGoodSharePct,
                     numbers: [("strokes", .int(n)), ("outside", .int(nb)), ("outside_pct", .double(share)), ("fine", .int(nf)),
                               ("fine_pct", .double(pct(nf, n))), ("of_strokes_halves", pairs(halves))] + extra,
                     gates: [("sample", n >= sMinStrokes), ("halves", fired || good ? ok : true)],
                     examples: fired ? spread(strokes.filter(bad).map { num($0["time_s"]) ?? 0 }) : [], target: target)
    }

    static func ruleS2(_ c: Context, _ p: JSON) -> Check? {
        let strokes = technique(c, p, overhead).filter { pctl($0, "contact_height") != nil }
        let heights = strokes.compactMap { num($0["metrics"]?["contact_height"]) }.sorted()
        let median: Double? = heights.isEmpty ? nil : rnd(heights[heights.count / 2], 2)
        return shareRule(c, "S2", strokes, bad: { pctl($0, "contact_height")! < 10 }, fine: { pctl($0, "contact_height")! >= 50 },
                         numbers: [("median_contact_height_torso", D(median))], target: ("outside_pct_below", .double(30.0)))
    }

    static func ruleS3(_ c: Context, _ p: JSON) -> Check? {
        let strokes = technique(c, p, netGroups).filter { pctl($0, "stance") != nil && pctl($0, "knee_deg") != nil }
        let narrow = strokes.filter { pctl($0, "stance")! < 10 }.count, straight = strokes.filter { pctl($0, "knee_deg")! > 90 }.count
        return shareRule(c, "S3", strokes, bad: { pctl($0, "stance")! < 10 || pctl($0, "knee_deg")! > 90 },
                         fine: { 10 <= pctl($0, "stance")! && pctl($0, "knee_deg")! <= 90 },
                         numbers: [("narrow_stance", .int(narrow)), ("straight_knee", .int(straight))],
                         target: ("outside_pct_below", .double(50.0)), badSharePct: s3BadSharePct)
    }

    static func ruleS4(_ c: Context, _ p: JSON) -> Check? {
        let strokes = technique(c, p, ["吊球"]).filter { pctl($0, "disguise") != nil }
        return shareRule(c, "S4", strokes, bad: { pctl($0, "disguise")! > 90 }, fine: { pctl($0, "disguise")! <= 50 },
                         numbers: [], target: ("outside_pct_below", .double(30.0)))
    }

    static func run(_ rule: String, _ c: Context, _ p: JSON) -> Check? {
        switch rule {
        case "M1": return ruleM1(c, p); case "M2": return ruleM2(c, p); case "M3": return ruleM3(c, p)
        case "M4": return ruleM4(c, p); case "M5": return ruleM5(c, p)
        case "D1": return ruleD1(c, p); case "D2": return ruleD2(c, p); case "D3": return ruleD3(c, p)
        case "D4": return ruleD4(c, p); case "D5": return ruleD5(c, p)
        case "S1": return ruleS1(c, p); case "S2": return ruleS2(c, p); case "S3": return ruleS3(c, p); case "S4": return ruleS4(c, p)
        case "P1": return ruleP1(c, p); case "P2": return ruleP2(c, p)
        default: return nil
        }
    }

    // MARK: from measurements to findings

    struct Row { var json: JSON; var rule: String, kind: String?, category: String, shown: Bool, score: Double }

    static func settle(_ c: Context, _ p: JSON, _ chk: Check) -> Row {
        let r = rule(chk.rule)
        var tier = r.tier
        let far = p["side"]?.string == "far"
        var gates = chk.gates
        if !gates.contains(where: { $0.0 == "sample" }) { gates.append(("sample", true)) }
        func set(_ k: String, _ v: Bool) { if let i = gates.firstIndex(where: { $0.0 == k }) { gates[i].1 = v } else { gates.append((k, v)) } }
        if pairRules.contains(chk.rule) && chk.rule != "D5" {
            let mate = c.partner(p)
            set("tracked", min(c.trackedPct(p), mate.map(c.trackedPct) ?? 0.0) >= minTrackedPct)
        } else if ["M1", "M2", "M3", "M4"].contains(chk.rule) {
            set("tracked", c.trackedPct(p) >= minTrackedPct)
        }
        var notes: [String] = []
        if far && chk.neverFar { tier = "C"; notes.append("far_absolute_position") }
        else if far && tier == "A" { tier = "B"; notes.append("far_side") }
        let unchecked = ["error", "halves"].filter { k in gates.contains { $0.0 == k && $0.1 == nil } }
        if tier == "A" && !unchecked.isEmpty { tier = "B"; notes.append("unchecked:" + unchecked.joined(separator: "+")) }
        if tier == "A" && c.small { tier = "B"; notes.append("small_sample") }
        let failed = gates.filter { $0.1 == false }.map(\.0)
        let kind: String? = chk.fired ? "improve" : (chk.good && r.strength != nil ? "strength" : nil)
        let shown = kind != nil && tierWeight[tier] != nil && failed.isEmpty && !c.tooShort
        let severity = rnd(1.0 + min(1.0, max(0.0, chk.excess) / r.scale), 2)
        let score = rnd(severity * (tierWeight[tier] ?? 0.0) * r.trainable, 3)
        let drills = kind == "improve" ? drillsFor(chk.rule, c.doubles ? "双打" : "单打", library: c.library) : []
        let json: JSON = .object([
            ("rule", .string(chk.rule)), ("variant", .string(chk.variant)), ("kind", kind.map { .string($0) } ?? .null),
            ("title", (kind != "strength" ? r.title : r.strength).map { .string($0) } ?? .null), ("category", .string(r.category)),
            ("tier", .string(tier)), ("player_id", p["id"] ?? .null), ("shared_with_partner", .bool(chk.shared)),
            ("value", chk.value), ("threshold", chk.threshold), ("unit", .string(chk.unit)),
            ("numbers", .object(chk.numbers)), ("examples_s", .array(chk.examples.map { .double($0) })),
            ("target", kind == "improve" ? chk.target.map { .object([$0]) } ?? .null : .null),
            ("gates", .object(gates.map { ($0.0, B($0.1)) })), ("failed_gates", .array(failed.map { .string($0) })),
            ("notes", .array(notes.map { .string($0) })), ("shown", .bool(shown)),
            ("severity", .double(severity)), ("score", .double(score)), ("drills", .array(drills.map { .string($0) })),
        ])
        return Row(json: json, rule: chk.rule, kind: kind, category: r.category, shown: shown, score: score)
    }

    static func pick(_ rows: [Row], _ kind: String, _ limit: Int) -> [Row] {
        var out: [Row] = [], seen = Set<String>()
        let sorted = rows.filter { $0.shown && $0.kind == kind }.sorted { $0.score != $1.score ? $0.score > $1.score : $0.rule < $1.rule }
        for r in sorted where !seen.contains(r.category) {
            seen.insert(r.category)
            out.append(r)
            if out.count == limit { break }
        }
        return out
    }

    /// {player id: position sigma} from a review summary (sigma_from_summary).
    public static func sigma(fromSummary summary: JSON?) -> [Int: JSON] {
        var out: [Int: JSON] = [:]
        for p in summary?["players"]?.array ?? [] {
            if let id = p["id"]?.int, let s = p["position_sigma"], truthy(s) { out[id] = s }
        }
        return out
    }

    /// find(): all measurements and the chosen findings for every player.
    public static func find(movement: JSON, positioning: [JSON] = [], strokes: JSON? = nil, points: JSON? = nil, technique: JSON? = nil,
                            sigma: [Int: JSON] = [:], source: String = "", library: JSON = drills) -> JSON {
        let c = Context(movement: movement, positioning: positioning, strokes: strokes, points: points, technique: technique,
                        sigma: sigma, library: library)
        var players: [JSON] = []
        for p in c.players {
            let rows = ruleOrder.compactMap { run($0, c, p) }.map { settle(c, p, $0) }
            let improvements = pick(rows, "improve", c.small ? 1 : maxImprovements)
            let taken = Set(improvements.map(\.category))
            let strength = pick(rows.filter { !taken.contains($0.category) }, "strength", 1).first ?? pick(rows, "strength", 1).first
            players.append(.object([
                ("id", p["id"] ?? .null), ("name", p["name"] ?? .null), ("side", p["side"] ?? .string("")),
                ("tracked_pct", .double(c.trackedPct(p))), ("position_sigma", c.sg(p) ?? .null),
                ("strength", strength.map { .string($0.rule) } ?? .null),
                ("improvements", .array(improvements.map { .string($0.rule) })), ("checks", .array(rows.map(\.json))),
            ]))
        }
        let duration = num(movement["duration_s"]) ?? 0.0
        let has: JSON = .object([
            ("positioning", .bool(!c.pairs.isEmpty)), ("strokes", .bool(!c.hits.isEmpty)), ("points", .bool(c.points != nil)),
            ("technique", .bool(truthy(technique))), ("sigma", .bool(!c.sigma.isEmpty)),
            ("per_rally", .bool(c.players.allSatisfy { $0["rally_zone_frames"] != nil })),
        ])
        let match: JSON = .object([
            ("minutes", .int(Int((duration / 60).rounded(.toNearestOrEven)))),
            ("format", .string(c.doubles ? "双打" : c.singles ? "单打" : "\(c.players.count) 人")),
            ("duration_s", movement["duration_s"] ?? .null), ("in_play_s", .double(c.inPlayS)), ("rallies", .int(c.rallies.count)),
            ("small_sample", .bool(c.small)), ("too_short", .bool(c.tooShort)),
            ("half_time_s", c.halfTimeS.isInfinite ? .null : .double(c.halfTimeS)), ("has", has),
        ])
        return .object([("schema", .string(schema)), ("source", .string(source)), ("match", match), ("players", .array(players))])
    }
}
