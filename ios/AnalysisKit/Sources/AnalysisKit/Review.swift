// The AI report's input (review.py: build_summary, summary_text, build_prompt, request_json, and
// points.digest / digest_text): numbers and text only. The website asks the model with its own key
// once <stem>.review.request.json is uploaded; the phone writes the same file as the Mac.
import Foundation

public enum Review {
    public static let defaultModel = "claude-sonnet-5-5"
    public static let maxTokens = 16000
    public static let schema = 1
    static let trackedWarnPct = 90.0, lowCameraM = 2.5, smallSampleRallies = 10, smallSampleInPlayS = 300.0
    static let shuttleSeparationPct = 15.0
    static let sideZh = ["near": "近端", "far": "远端"]

    // MARK: Python formatting

    /// f"{v:g}"
    static func g(_ v: Double) -> String { String(format: "%g", v) }
    /// f"{v:.{digits}f}"
    static func f(_ v: Double, _ digits: Int = 1) -> String { String(format: "%.\(digits)f", v) }
    static func gj(_ j: JSON?) -> String {
        if case let .int(i)? = j { return String(i) }
        return g(j?.double ?? 0)
    }

    // MARK: helpers on JSON

    static func num(_ j: JSON?) -> Double { j?.double ?? 0 }
    static func obj(_ j: JSON?) -> [(String, JSON)] { if case let .object(o)? = j { return o }; return [] }

    /// An ordered dict like Python's: assigning an existing key keeps its place.
    struct ODict {
        var items: [(String, JSON)] = []
        subscript(key: String) -> JSON? {
            get { items.first { $0.0 == key }?.1 }
            set {
                if let i = items.firstIndex(where: { $0.0 == key }) {
                    if let v = newValue { items[i].1 = v } else { items.remove(at: i) }
                } else if let v = newValue { items.append((key, v)) }
            }
        }
        var json: JSON { .object(items) }
    }

    /// json.dumps(..., sort_keys=True)
    static func sortKeys(_ j: JSON) -> JSON {
        switch j {
        case let .object(o): return .object(o.map { ($0.0, sortKeys($0.1)) }.sorted { Array($0.0.unicodeScalars.map(\.value)).lexicographicallyPrecedes($1.0.unicodeScalars.map(\.value)) })
        case let .array(a): return .array(a.map(sortKeys))
        default: return j
        }
    }

    /// compact(): drop raw grids and long arrays, round floats, file paths to their names.
    static func compact(_ j: JSON, maxList: Int = 40) -> JSON {
        switch j {
        case let .object(o):
            return .object(o.filter { !["heatmap", "counts", "x_edges", "y_edges", "rally_frames", "rally_zone_frames"].contains($0.0) && !$0.0.hasPrefix("_") }
                .map { ($0.0, compact($0.1, maxList: maxList)) })
        case let .array(a):
            if a.count > maxList { return .string("（\(a.count) 项，已省略）") }
            return .array(a.map { compact($0, maxList: maxList) })
        case let .double(d): return .double(d.isFinite ? PyMath.round(d, 2) : d)
        case let .string(s):
            if s.range(of: #"^(/|~|\.{1,2}/|[A-Za-z]:[\\/])"#, options: .regularExpression) != nil {
                return .string(s.split(omittingEmptySubsequences: false, whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? s)
            }
            return j
        default: return j
        }
    }

    static func heatmapCentroid(_ hm: JSON?) -> Point? {
        guard let counts = hm?["counts"]?.array, let xe = hm?["x_edges"]?.array?.map({ $0.double ?? .nan }),
              let ye = hm?["y_edges"]?.array?.map({ $0.double ?? .nan }) else { return nil }
        let c = counts.map { ($0.array ?? []).map { $0.double ?? 0 } }
        guard c.count == ye.count - 1, c.allSatisfy({ $0.count == xe.count - 1 }) else { return nil }
        let total = c.reduce(0) { $0 + $1.reduce(0, +) }
        guard total > 0 else { return nil }
        var xc: [Double] = [], yc: [Double] = []
        for k in 0..<(xe.count - 1) { xc.append((xe[k] + xe[k + 1]) / 2) }
        for k in 0..<(ye.count - 1) { yc.append((ye[k] + ye[k + 1]) / 2) }
        var sx = 0.0, sy = 0.0
        // numpy: (c.sum(0) * xc).sum() / c.sum(), (c.sum(1) * yc).sum() / c.sum()
        var colSum = [Double](repeating: 0, count: xc.count)
        for row in c { for (k, v) in row.enumerated() { colSum[k] += v } }
        for k in xc.indices { sx += colSum[k] * xc[k] }
        for (r, row) in c.enumerated() { sy += row.reduce(0, +) * yc[r] }
        return Point(sx / total, sy / total)
    }

    // MARK: shuttle

    /// shuttle_stats(): from the per-frame shuttle rows.
    public static func shuttleStats(_ rows: [ShuttleRow], fps: Double, rallies: [(Double, Double)], offsetS: Double = 0) -> JSON? {
        guard !rows.isEmpty, fps > 0 else { return nil }
        let n = (rows.map(\.frame).max() ?? 0) + 1
        var vis = [Bool](repeating: false, count: n)
        for r in rows { vis[r.frame] = r.visible != 0 }
        let t = (0..<n).map { Double($0) / fps + offsetS }
        func runs(_ m: [Bool]) -> [Int] {  // lengths of the runs of true
            var out: [Int] = [], k = 0
            for v in m { if v { k += 1 } else if k > 0 { out.append(k); k = 0 } }
            if k > 0 { out.append(k) }
            return out
        }
        let gaps = runs(vis.map { !$0 }).map { Double($0) / fps }
        var per: [JSON] = []
        for (a, b) in rallies {
            let idx = (0..<n).filter { t[$0] >= a && t[$0] <= b }
            if idx.isEmpty { per.append(.null); continue }
            let sub = idx.map { vis[$0] }
            let g = runs(sub.map { !$0 }).map { Double($0) / fps }
            per.append(.object([("detected_pct", .double(PyMath.round(100 * Double(sub.filter { $0 }.count) / Double(sub.count), 1))),
                                ("longest_gap_s", .double(g.isEmpty ? 0.0 : PyMath.round(g.max()!, 2)))]))
        }
        return .object([("frames", .int(n)), ("fps", .double(PyMath.round(fps, 3))),
                        ("detected_pct", .double(PyMath.round(100 * Double(vis.filter { $0 }.count) / Double(n), 1))),
                        ("longest_gap_s", .double(gaps.isEmpty ? 0.0 : PyMath.round(gaps.max()!, 2))), ("per_rally", .array(per))])
    }

    // MARK: points

    static let counted = ["high", "manual"]

    /// points.digest()
    public static func pointsDigest(_ doc: JSON) -> JSON {
        var rows: [JSON] = []
        for r in doc["rallies"]?.array ?? [] {
            if r["dead_ball"]?.bool == true { continue }
            let ok = counted.contains(r["confidence"]?.string ?? "")
            let last = r["last_hit"]
            var row: [(String, JSON)] = [
                ("n", r["n"] ?? .null), ("start_s", r["start_s"] ?? .null), ("end_s", r["end_s"] ?? .null), ("hits", r["hits"] ?? .null),
                ("winner_side", ok ? (r["winner_side"] ?? .null) : .null), ("ending", ok ? (r["ending"] ?? .null) : .null),
                ("error", ok ? (r["error"] ?? .null) : .null), ("shuttle_lay", ok ? (r["clues"]?["shuttle_lay"] ?? .null) : .null),
                ("by_person", .bool(r["confidence"]?.string == "manual")),
            ]
            if r["let"]?.bool == true { row.append(("let", .bool(true))) }
            row.append(("last_hit", .object(["player_id", "side", "type", "needs_review"].map { ($0, last?[$0] ?? .null) })))
            rows.append(.object(row))
        }
        var out: [(String, JSON)] = [("format", doc["format"] ?? .null), ("rallies_total", doc["rallies_total"] ?? .null),
                                     ("rallies_judged", doc["rallies_judged"] ?? .null), ("rallies_labelled", doc["rallies_labelled"] ?? .int(0))]
        if let n = doc["let_rallies"], (n.int ?? 0) > 0 { out.append(("let_rallies", n)) }
        out += [("sides", doc["sides"] ?? .null), ("players", doc["players"] ?? .null), ("rallies", .array(rows))]
        return .object(out)
    }

    static func kinds(_ counts: JSON?) -> String {
        let items = obj(counts).enumerated().sorted { a, b in
            let x = -num(a.element.1), y = -num(b.element.1)
            return x != y ? x < y : a.offset < b.offset
        }.map { "\($0.element.0) \(gj($0.element.1))" }
        return items.isEmpty ? "无" : items.joined(separator: "、")
    }

    /// points.digest_text()
    static func pointsText(_ d: JSON) -> [String] {
        let lab = d["rallies_labelled"]?.int ?? 0
        var lines = ["【回合和得失分】按击球切出 \(gj(d["rallies_total"])) 个回合，其中 \(gj(d["rallies_judged"])) 个判出了谁赢"
            + (lab != 0 ? "，\(lab) 个是球友在结果页上自己标的谁赢" : "")
            + ((d["let_rallies"]?.int ?? 0) > 0 ? "，\(d["let_rallies"]!.int!) 个是球友标的无效回合（重发球，没有输赢）" : "")
            + "（程序的办法：死球后谁弯腰捡球、在哪捡；球在界内，它所在半场丢分；明显界外，它所在半场得分。没看到捡球的不判）。"
            + "没判出的回合不能当成平分，也不能据此说谁赢了这场。击球类型是模型认的（每回合第一拍按规则算发球），「没把握」的单独列出、只是猜的大类，说的时候要和有把握的分开。"]
        for (side, s) in obj(d["sides"]) {
            lines.append("- \(sideZh[side] ?? side)：判出的回合里得 \(gj(s["points"])) 分（自己打出制胜球 \(gj(s["winners"]))，"
                + "对方失误 \(gj(s["opponent_errors"]))，其中主动失误 \(gj(s["opponent_unforced_errors"]))）")
        }
        for p in d["players"]?.array ?? [] {
            let name = p["name"]?.string ?? ""
            let who = name.isEmpty ? "\(gj(p["id"])) 号" : name
            lines.append("- \(who)（\(sideZh[p["side"]?.string ?? ""] ?? "?")）：\(gj(p["hits"])) 拍，"
                + "有把握的：\(kinds(p["strokes"]))；另有 \(gj(p["hits_unsure"])) 拍类型没把握，按最可能的大类猜是：\(kinds(p["strokes_guess"]))。制胜球 \(gj(p["winners"]))，"
                + "失误 \(gj(p["errors"]))（主动 \(gj(p["unforced_errors"]))，受迫 \(gj(p["forced_errors"]))）")
        }
        for r in d["rallies"]?.array ?? [] {
            guard let ws = r["winner_side"]?.string, !ws.isEmpty else { continue }
            let last = r["last_hit"]
            var how = "制胜球"
            if r["ending"]?.string != "winner" {
                let kind = r["error"]?["kind"]?.string ?? ""
                how = (kind == "unforced" ? "主动失误" : kind == "forced" ? "受迫失误" : kind)
                if let h = r["error"]?["how"]?.string, !h.isEmpty { how += "（\(h)）" }
            }
            let byPerson = r["by_person"]?.bool == true
            lines.append("- 回合 \(gj(r["n"]))（\(f(num(r["start_s"]), 0))–\(f(num(r["end_s"]), 0)) 秒，\(gj(r["hits"])) 拍）：\(sideZh[ws] ?? ws)得分"
                + (byPerson ? "（人标的）" : "") + "，"
                + "最后一拍 \(pyStr(last?["player_id"])) 号 \(pyStr(last?["type"]))\(last?["needs_review"]?.bool == true ? "（类型没把握，是猜的）" : "")，\(how)")
        }
        return lines
    }

    /// str() of a JSON value the way an f-string prints it (None, ints, strings).
    static func pyStr(_ j: JSON?) -> String {
        switch j {
        case nil, .null?: return "None"
        case let .string(s)?: return s
        case let .int(i)?: return String(i)
        case let .double(d)?: return JSON.pyFloat(d)
        case let .bool(b)?: return b ? "True" : "False"
        default: return j!.serialized(indent: nil)
        }
    }

    // MARK: summary

    /// build_summary(): `extras` = other analysis JSONs by name (positioning), `shuttle` = shuttleStats,
    /// `points` = pointsDigest.
    public static func buildSummary(movement: JSON, source: String, extras: [(String, JSON)] = [], calib: CourtCalibration? = nil,
                                    shuttle: JSON? = nil, points: JSON? = nil, technique: JSON? = nil) -> JSON {
        let inPlay = num(movement["in_play_s"]), duration = num(movement["duration_s"])
        let raw = movement["rallies"]?.array ?? []
        let lengths = raw.map { PyMath.round(num($0["end_s"]) - num($0["start_s"]), 2) }
        let mvPlayers = movement["players"]?.array ?? []
        var players: [JSON] = []
        for p in mvPlayers {
            let ips = num(p["in_play_s"])
            let mins = ips != 0 ? ips / 60 : 0
            var q: [(String, JSON)] = [
                ("id", p["id"] ?? .null), ("name", p["name"] ?? .null), ("side", p["side"] ?? .string("")),
                ("distance_m", .double(PyMath.round(num(p["distance_m"]), 1))),
                ("tracked_in_play_s", .double(PyMath.round(ips, 1))),
                ("tracked_pct", .double(inPlay != 0 ? PyMath.round(100 * ips / inPlay, 1) : 0)),
                ("mean_speed_mps", .double(PyMath.round(num(p["mean_speed_mps"]), 2))),
                ("max_speed_mps", .double(PyMath.round(num(p["max_speed_mps"]), 2))),
                ("sprints", .int(Int(num(p["sprints"])))),
                ("sprints_per_min", .double(mins != 0 ? PyMath.round(num(p["sprints"]) / mins, 2) : 0)),
                ("distance_per_min_m", .double(mins != 0 ? PyMath.round(num(p["distance_m"]) / mins, 1) : 0)),
                ("zones_pct", .object(obj(p["zones_pct"]).map { ($0.0, .double(PyMath.round(num($0.1), 1))) })),
                ("airborne_frames", .int(Int(num(p["airborne_frames"])))),
            ]
            if let calib, let c = heatmapCentroid(p["heatmap"]) {
                let cov = PlayerTracker.measurementCov([c], [true], calib)[0]
                q.append(("position_sigma", .object([("along_m", .double(PyMath.round(cov[3].squareRoot(), 2))),
                                                     ("across_m", .double(PyMath.round(cov[0].squareRoot(), 2))),
                                                     ("assumed_keypoint_error_px", .double(PlayerTracker.kptSigmaPx))])))
            }
            players.append(.object(q))
        }
        var rallies: [JSON] = []
        let perRally = shuttle?["per_rally"]?.array ?? []
        for (i, (r, length)) in zip(raw, lengths).enumerated() {
            var row: [(String, JSON)] = [
                ("n", .int(i + 1)), ("start_s", .double(PyMath.round(num(r["start_s"]), 1))), ("end_s", .double(PyMath.round(num(r["end_s"]), 1))),
                ("length_s", .double(PyMath.round(length, 1))),
                ("pause_before_s", i > 0 ? .double(PyMath.round(num(r["start_s"]) - num(raw[i - 1]["end_s"]), 1)) : .null),
            ]
            var ps: [JSON] = []
            for p in mvPlayers {
                let d = (p["rally_distances_m"]?.array ?? []).map { $0.double ?? .nan }
                if i < d.count {
                    ps.append(.object([("name", p["name"] ?? .null), ("distance_m", .double(PyMath.round(d[i], 1))),
                                       ("speed_mps", .double(length > 0 ? PyMath.round(d[i] / length, 2) : 0))]))
                }
            }
            row.append(("players", .array(ps)))
            if i < perRally.count, let pr = perRally[i]["detected_pct"] { row.append(("shuttle_detected_pct", pr)) }
            rallies.append(.object(row))
        }
        var longest: Int? = nil
        for (k, l) in lengths.enumerated() where longest == nil || l > lengths[longest!] { longest = k }
        let sorted = lengths.sorted()
        let median = sorted.isEmpty ? 0 : (sorted.count % 2 == 1 ? sorted[sorted.count / 2] : (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2)
        let mean = lengths.isEmpty ? 0 : lengths.reduce(0, +) / Double(lengths.count)
        let format = players.count == 2 ? "单打" : players.count == 4 ? "双打" : "\(players.count) 人"
        let match: JSON = .object([
            ("format", .string(format)), ("duration_s", .double(PyMath.round(duration, 1))), ("in_play_s", .double(PyMath.round(inPlay, 1))),
            ("in_play_pct", .double(duration != 0 ? PyMath.round(100 * inPlay / duration, 1) : 0)),
            ("rallies", .int(rallies.count)),
            ("rally_mean_s", .double(lengths.isEmpty ? 0 : PyMath.round(mean, 1))),
            ("rally_median_s", .double(lengths.isEmpty ? 0 : PyMath.round(median, 1))),
            ("rally_longest", longest.map { .object([("n", .int($0 + 1)), ("length_s", .double(PyMath.round(lengths[$0], 1)))]) } ?? .null),
        ])
        var camera: JSON? = nil
        if let calib, let cam = try? Camera.from(calib) {
            var c: [(String, JSON)] = [("height_m", .double(PyMath.round(cam.center.z, 2)))]
            if calib.reprojectionErrorPx >= 0.05 { c.append(("reprojection_error_px", .double(PyMath.round(calib.reprojectionErrorPx, 1)))) }
            camera = .object(c)
        }
        var s = ODict()
        s["schema"] = .int(schema); s["source"] = .string(source); s["match"] = match; s["players"] = .array(players)
        s["rallies"] = .array(rallies); s["comparisons"] = .array(comparisons(players))
        s["definitions"] = .object([("sprint_speed_mps", .double(Movement.sprintSpeed)), ("sprint_min_s", .double(Movement.sprintMinS)),
                                    ("rally_active_speed_mps", .double(Movement.activeSpeed)), ("rally_pause_min_s", .double(Movement.pauseMinS))])
        if let camera { s["camera"] = camera }
        if let sc = movement["shuttle_check"], sc != .null, sc != .object([]) { s["shuttle_check"] = sc }
        if let shuttle { s["shuttle"] = .object(obj(shuttle).filter { $0.0 != "per_rally" }) }
        if !extras.isEmpty { s["extras"] = .object(extras.map { ($0.0, compact($0.1)) }) }
        if let technique, !(technique["players"]?.array ?? []).isEmpty { s["technique"] = technique }
        if let points, !(points["players"]?.array ?? []).isEmpty { s["points"] = points }
        s["caveats"] = .array(caveats(s.json).map { .string($0) })
        return s.json
    }

    static let metrics: [(String, String, String, Int)] = [("distance_m", "跑动距离", "米", 1), ("distance_per_min_m", "每分钟跑动", "米/分钟", 1),
                                                           ("mean_speed_mps", "平均速度", "米/秒", 2), ("max_speed_mps", "最高速度", "米/秒", 2),
                                                           ("sprints", "冲刺次数", "次", 0)]

    static func comparisons(_ players: [JSON]) -> [JSON] {
        guard players.count >= 2 else { return [] }
        var out: [JSON] = []
        func add(_ label: String, _ unit: String, _ digits: Int, _ values: ODict) {
            let vals = values.items.map { ($0.0, num($0.1)) }
            var hi = vals[0], lo = vals[0]
            for v in vals { if v.1 > hi.1 { hi = v }; if v.1 < lo.1 { lo = v } }
            let diff = PyMath.round(hi.1 - lo.1, digits)
            func r(_ x: Double) -> JSON { digits == 0 ? .int(Int(x.rounded())) : .double(PyMath.round(x, digits)) }
            out.append(.object([("metric", .string(label)), ("unit", .string(unit)),
                                ("values", .object(vals.map { ($0.0, r($0.1)) })),
                                ("highest", diff != 0 ? .string(hi.0) : .null),
                                ("diff", digits == 0 ? .int(Int(diff)) : .double(diff)),
                                ("diff_pct", lo.1 > 0 ? .double(PyMath.round(100 * diff / lo.1, 1)) : .null)]))
        }
        for (key, label, unit, digits) in metrics {
            var v = ODict()
            for p in players { v[p["name"]?.string ?? ""] = p[key] }
            add(label, unit, digits, v)
        }
        for (z, label) in [("front", "前场时间比例"), ("back", "后场时间比例")] {
            if players.allSatisfy({ $0["zones_pct"]?[z] != nil }) {
                var v = ODict()
                for p in players { v[p["name"]?.string ?? ""] = p["zones_pct"]?[z] }
                add(label, "%", 1, v)
            }
        }
        return out
    }

    static func caveats(_ s: JSON) -> [String] {
        let m = s["match"], d = s["definitions"]
        let hasTech = s["technique"] != nil
        var out: [String] = []
        if let pts = s["points"] {
            out.append((hasTech ? "击球类型是模型认的，只有近端球员有动作数字；" : "击球类型是模型认的；")
                + "没有比分；\(gj(pts["rallies_total"])) 个回合里只有 \(gj(pts["rallies_judged"])) 个判出了谁赢（看死球后谁在哪捡球），其余不知道。")
        } else if hasTech {
            out.append("击球类型是模型认的，只有近端球员有动作数字；没有比分、没有落点、不知道每个回合谁赢。")
        } else {
            out.append("数据里只有跑动和站位：没有比分、没有每一拍的击球类型和落点、不知道每个回合谁赢。")
        }
        out.append("回合是按球员动作切的（有人超过 \(g(num(d?["rally_active_speed_mps"]))) 米/秒算回合中，都慢于它超过 "
            + "\(g(num(d?["rally_pause_min_s"]))) 秒算死球）：回合开头常漏 1–2 秒，慢节奏的相持可能被切成两段，"
            + "捡球时跑动快也可能被算进回合。回合数和回合长度是估计值。")
        let nR = m?["rallies"]?.int ?? 0, ips = num(m?["in_play_s"])
        if nR < smallSampleRallies || ips < smallSampleInPlayS {
            out.append("样本小：只有 \(nR) 个回合、回合内 \(g(ips)) 秒，结论只代表这一段，不代表平时水平。")
        }
        let players = s["players"]?.array ?? []
        for p in players where num(p["tracked_pct"]) < trackedWarnPct {
            out.append("\(pyStr(p["name"])) 在回合内只有 \(g(num(p["tracked_pct"])))% 的时间被跟踪到（\(g(num(p["tracked_in_play_s"]))) / "
                + "\(g(ips)) 秒），丢失的时间不计距离，跑动距离偏小；和别人比较时看每分钟跑动和平均速度。")
        }
        for p in players {
            if let sg = p["position_sigma"] {
                let side = p["side"]?.string ?? ""
                out.append("\(pyStr(p["name"]))（\(sideZh[side] ?? side)）位置误差约：沿球场方向 \(g(num(sg["along_m"]))) 米、"
                    + "横向 \(g(num(sg["across_m"]))) 米（1 倍标准差，按脚踝关键点 \(g(num(sg["assumed_keypoint_error_px"]))) 像素误差、"
                    + "在其平均站位处换算）。")
            }
        }
        let sig = players.filter { $0["position_sigma"] != nil }
        if !sig.isEmpty {
            var worst = sig[0]
            for p in sig where num(p["position_sigma"]?["along_m"]) > num(worst["position_sigma"]?["along_m"]) { worst = p }
            let a = num(worst["position_sigma"]?["along_m"])
            if a >= 0.3 {
                out.append("\(pyStr(worst["name"])) 的前后位置误差大，前中后场比例、最高速度和冲刺次数都会被误差抬高或搅乱，"
                    + "前后方向上小于约 \(f(2 * a, 1)) 米（2 倍标准差）的位置差别不要解读。")
            }
        } else if players.contains(where: { $0["side"]?.string == "far" }) {
            out.append("远端球员离相机远，位置精度低于近端（没有给球场标定，算不出具体数值）；远端的最高速度和冲刺次数可能偏高。")
        }
        if let cam = s["camera"], num(cam["height_m"]) < lowCameraM {
            out.append("相机高度约 \(g(num(cam["height_m"]))) 米，低于建议的 2.5–4 米：远端一个像素对应的地面距离大，"
                + "跳起时脚的位置换算偏差也大。")
        }
        let air = players.filter { num($0["airborne_frames"]) != 0 }
        if !air.isEmpty {
            out.append("腾空或异常帧（" + air.map { "\(pyStr($0["name"])) \(gj($0["airborne_frames"])) 帧" }.joined(separator: "，")
                + "）不用脚的位置，改用前后插值；这些帧附近的速度不可靠。腾空帧数不等于起跳次数。")
        }
        if let c = s["shuttle_check"] {
            let a = num(c["in_play_shuttle_moving_pct"]), b = num(c["dead_shuttle_moving_pct"])
            var txt = "和羽毛球轨迹对照：\(g(num(c["agreement_pct"])))% 的帧一致；回合内球在飞 \(g(a))%，死球时间球在飞 \(g(b))%。"
            if abs(a - b) < shuttleSeparationPct { txt += "两者几乎一样，说明羽毛球轨迹目前分不出回合和死球，不能用来验证回合切分。" }
            out.append(txt)
        }
        if let sh = s["shuttle"] {
            var parts: [String] = []
            if sh["detected_pct"] != nil {
                parts.append("羽毛球在 \(g(num(sh["detected_pct"])))% 的帧里被检测到，最长连续丢失 \(g(num(sh["longest_gap_s"]))) 秒")
            }
            if sh["audited_accuracy_pct"] != nil { parts.append("人工核对的位置正确率约 \(g(num(sh["audited_accuracy_pct"])))%") }
            out.append(parts.joined(separator: "；") + "。「检测到」不等于「位置正确」；轨迹有缺口，没有据此统计拍数、击球点或落点。")
        }
        return out
    }

    // MARK: text

    public static func summaryText(_ s: JSON) -> String {
        let m = s["match"]
        var lines: [String] = []
        let source = s["source"]?.string ?? ""
        var head = "【比赛】\(source.isEmpty ? "未命名" : source)｜\(pyStr(m?["format"]))｜视频 \(f(num(m?["duration_s"]))) 秒｜回合内 \(f(num(m?["in_play_s"]))) 秒"
            + "（\(f(num(m?["in_play_pct"]), 0))%）｜\(gj(m?["rallies"])) 个回合｜平均 \(f(num(m?["rally_mean_s"]))) 秒，中位数 \(f(num(m?["rally_median_s"]))) 秒"
        if let l = m?["rally_longest"], l != .null {
            head += "｜最长是第 \(gj(l["n"])) 回合 \(f(num(l["length_s"]))) 秒"
        }
        lines.append(head)
        let d = s["definitions"]
        lines.append("【指标】所有统计只算回合内时间。冲刺 = 速度超过 \(g(num(d?["sprint_speed_mps"]))) 米/秒并持续 \(g(num(d?["sprint_min_s"]))) 秒以上。"
            + "前/中/后场 = 自己半场从球网到底线三等分；左/右按球员面向球网的方向。时间是视频里的秒数。"
            + "回合里每人的速度 = 该回合的距离 ÷ 回合长度，跟踪丢失时偏低。")
        if let cam = s["camera"] {
            var t = "【相机】高度约 \(g(num(cam["height_m"]))) 米"
            if cam["reprojection_error_px"] != nil { t += "；球场标定重投影误差 \(g(num(cam["reprojection_error_px"]))) 像素" }
            lines.append(t)
        }
        lines.append("【球员】")
        for p in s["players"]?.array ?? [] {
            let z = p["zones_pct"]
            let side = p["side"]?.string ?? ""
            var t = "- \(pyStr(p["name"]))（\(pyStr(p["id"])) 号，\(sideZh[side] ?? side)）：跑动 \(f(num(p["distance_m"]))) 米；"
                + "回合内被跟踪 \(f(num(p["tracked_in_play_s"]))) 秒（覆盖 \(f(num(p["tracked_pct"]), 0))%）；每分钟 \(f(num(p["distance_per_min_m"]))) 米；"
                + "平均 \(f(num(p["mean_speed_mps"]), 2)) 米/秒；最高 \(f(num(p["max_speed_mps"]), 2)) 米/秒；"
                + "冲刺 \(gj(p["sprints"])) 次（\(f(num(p["sprints_per_min"]), 2)) 次/分钟）"
            if !obj(z).isEmpty {
                t += "；站位 前 \(f(num(z?["front"])))% / 中 \(f(num(z?["mid"])))% / 后 \(f(num(z?["back"])))%，"
                    + "左 \(f(num(z?["left"])))% / 右 \(f(num(z?["right"])))%"
            }
            t += "；腾空或异常帧 \(gj(p["airborne_frames"]))"
            if let sg = p["position_sigma"] {
                t += "；位置误差 前后 \(g(num(sg["along_m"]))) 米、左右 \(g(num(sg["across_m"]))) 米"
            }
            lines.append(t)
        }
        lines.append("【回合】")
        for r in s["rallies"]?.array ?? [] {
            var t = "- 第 \(gj(r["n"])) 回合 \(f(num(r["start_s"])))–\(f(num(r["end_s"]))) 秒，长 \(f(num(r["length_s"]))) 秒"
            if let pb = r["pause_before_s"], pb != .null { t += "，之前停了 \(f(num(pb))) 秒" }
            let ps = r["players"]?.array ?? []
            if !ps.isEmpty {
                t += "：" + ps.map { "\(pyStr($0["name"])) \(f(num($0["distance_m"]))) 米（\(f(num($0["speed_mps"]), 2)) 米/秒）" }.joined(separator: "，")
            }
            if let sd = r["shuttle_detected_pct"] { t += "；球被检测到 \(f(num(sd), 0))%" }
            lines.append(t)
        }
        let comps = s["comparisons"]?.array ?? []
        if !comps.isEmpty {
            lines.append("【对比】")
            for c in comps {
                let unitName = c["unit"]?.string ?? ""
                let digits = unitName == "次" ? 0 : (unitName == "米/秒" ? 2 : 1)
                let pct = unitName == "%"
                let unit = pct ? "%" : " \(unitName)"
                var t = "- \(pyStr(c["metric"]))：" + obj(c["values"]).map { "\($0.0) \(f(num($0.1), digits))\(unit)" }.joined(separator: "，")
                if let hi = c["highest"]?.string, !hi.isEmpty {
                    t += "；\(hi) 高 \(f(num(c["diff"]), digits))\(pct ? " 个百分点" : unit)"
                    if let dp = c["diff_pct"], dp != .null, unitName != "%", unitName != "次" { t += "（\(f(num(dp), 0))%）" }
                } else {
                    t += "；相同"
                }
                lines.append(t)
            }
        }
        if let t = s["technique"] { lines += techniqueText(t) }
        if let pts = s["points"] { lines += pointsText(pts) }
        for (name, extra) in obj(s["extras"]) {
            lines.append("【其他分析：\(name)】")
            lines.append(sortKeys(extra).serialized(indent: nil))
        }
        lines.append("【数据质量】")
        lines += (s["caveats"]?.array ?? []).map { "- " + ($0.string ?? "") }
        return lines.joined(separator: "\n")
    }

    static let systemPrompt = """
    你是一位羽毛球教练，帮业余球友复盘比赛。你看不到视频，手里只有程序从视频里算出来的数字（跑动、速度、站位、回合时间）。请只根据这些数字写点评，用简体中文，语气像球友之间说话，直接、具体。

    必须遵守：
    1. 只用给出的数字。数据里没有比分、没有落点、不知道回合谁赢，不要写比分或胜负，也不要猜。只有数据里有「【击球动作】」时才可以谈具体的击球，而且只谈那里列出的类型、时间和数字；没有这一部分就不要写出任何一次具体的击球（杀球、吊球、挑球等）。可以说「这组数字常见于某种打法」，但要明说这是推测。
    2. 每个判断都带上它依据的数字和单位；提到回合时写编号和时间，例如「第 2 回合（40.1–52.3 秒）」。
    3. 「数据质量」里列出的问题要当真：受影响的数字要么不用，要么用的时候在同一句里说明不确定。差别小于误差的不要解读。
    4. 不要重新计算或改动给出的数字，不要补出数据里没有的数字。
    5. 不写客套话，不重复数据表。
    """

    static let reportRequest = """
    请按下面的结构写点评，用 Markdown，五个二级标题的文字照抄，顺序不变：

    ## 比赛概况
    三四句话：这一段打了多久、多少回合、节奏如何、两边（或各人）跑动上最大的差别。

    ## 球员跑动画像
    每位球员一个三级标题（### 名字），写他的跑动特点：跑动量、速度、冲刺、前中后场和左右站位，各自对应的数字。

    ## 三条观察
    正好三条，编号 1–3。每条：先一句结论，再给出依据的数字，至少一条要引用具体回合（编号和时间）。

    ## 三个练习建议
    正好三条，编号 1–3。每条：练什么、怎么练（组数或时间）、为什么（对应上面哪条观察或哪个数字）。如果依据的数字不可靠，要说明这条建议的把握不大。

    ## 数据不确定的地方
    逐条列出哪些数字不可靠、为什么、对上面哪些结论有影响；再用一句话说，要让下一次点评更准，录像或数据上最该补什么。
    """

    static let techniqueRequest = """
    数据里有「【击球动作】」。在「三个练习建议」之前加一个二级标题「## 击球动作」：每位有数据的球员两三句，只谈超出职业范围的拍数多的那几项（击球点、两脚间距、膝角、躯干前倾、吊球像不像杀球），引用一两个例子的时间，说这在动作上可能意味着什么。要说明击球类型是模型认的、业余和职业单打转播的机位不同，所以这些只是提示，不是定论；拍数少于 3 的组不要下结论。
    """

    /// technique_text(): 【击球动作】, per player and stroke group the noted numbers next to the pros.
    static func techniqueText(_ t: JSON) -> [String] {
        let names = obj(t["metric_names"])
        var lines = ["【击球动作】程序认出的击球类型（模型判断，可能有错）和每一拍的动作数字。只分析近端球员；"
            + "长度单位是「躯干长」（两肩中点到两髋中点），角度是画面里看到的角度。"
            + (t["has_reference"]?.bool == true
                ? "「职业」是 FineBadminton 14 场职业单打转播里近端球员的中位数；「超出职业范围」= 低于职业第 10 或高于第 90 百分位。"
                : "没有职业参考。")]
        for p in t["players"]?.array ?? [] {
            let name = p["name"]?.string ?? ""
            let who = name.isEmpty ? "\(pyStr(p["id"])) 号" : name
            lines.append("- \(who)：")
            for (g, gd) in obj(p["groups"]) {
                var parts: [String] = []
                for (k, m) in obj(gd["metrics"]) {
                    guard let med = m["median"], med != .null else { continue }
                    var txt = "\(names.first { $0.0 == k }?.1.string ?? k) 中位数 \(f(num(med), 2))"
                    if let pm = m["pro_median"], pm != .null { txt += "（职业 \(f(num(pm), 2))）" }
                    let out = m["outside_pro_range"]?.int ?? 0
                    if out != 0 { txt += "，\(out) 拍超出职业范围" }
                    parts.append(txt)
                }
                lines.append("  - \(g) \(gj(gd["n"])) 拍" + (parts.isEmpty ? "" : "：" + parts.joined(separator: "；")))
            }
            for e in p["examples"]?.array ?? [] {
                let notes = (e["notes"]?.array ?? []).map { $0.string ?? "" }
                lines.append("  - 例：\(f(num(e["time_s"]))) 秒 \(pyStr(e["type"]))：" + notes.joined(separator: "；"))
            }
        }
        if let sk = t["skipped"]?.int, sk != 0 { lines.append("- 另有 \(sk) 拍关节看不清或类型可能判错，没有算。") }
        return lines
    }

    static let pointsRequest = """
    数据里有「【回合和得失分】」。在「三个练习建议」之前加一个二级标题「## 得失分」：先说一共多少回合、其中多少个判出了谁赢；再说每位球员各类击球的次数（先说有把握的；没把握的拍按猜的大类另说一句，明确说是猜的，不要和有把握的加在一起）、制胜球和失误（主动、受迫）各几次，引用回合编号和时间。判出的回合少于一半时要明说这些数只是一部分回合，不能代表整场，也不要据此说谁赢。失误记在「程序找到的最后一拍」的人头上，最后一拍漏掉时会记错人，这一点要提一句。
    """

    static let askRequest = """
    下面是球友的追问。根据上面的数据（以及你之前写的点评，如果有）回答，规则不变：只用给出的数字，带单位，引用回合编号和时间；数据答不了的就直说答不了，并说明需要什么数据。

    追问：{question}
    """

    /// build_prompt(): (system, user), without an earlier session.
    public static func prompt(_ summary: JSON) -> (String, String) {
        var parts = ["下面是这场比赛的统计摘要（程序计算，不含视频和图片）。", "", summaryText(summary), "", reportRequest]
        if summary["technique"] != nil { parts += ["", techniqueRequest] }
        if summary["points"] != nil { parts += ["", pointsRequest] }
        return (systemPrompt, parts.joined(separator: "\n"))
    }

    /// request_json(): what the website needs to ask for the review.
    public static func requestJSON(_ summary: JSON, model: String = defaultModel) -> JSON {
        let (system, user) = prompt(summary)
        return .object([("schema", .int(schema)), ("model", .string(model)), ("max_tokens", .int(maxTokens)),
                        ("system", .string(system)), ("user", .string(user)), ("ask", .string(askRequest)),
                        ("title", summary["source"] ?? .string(""))])
    }
}
