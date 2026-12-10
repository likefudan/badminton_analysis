// The short coach report (coach_report.py): one per player, worded from the findings with the fixed
// sentences of coach_texts.json. Also the number check for a model's rewording and the short prompt.
import Foundation

public enum CoachReport {
    public static let schema = "badminton.coach_report/1"
    public static let maxTokens = 1500
    static let maxNotes = 2
    static let sideHalfZh = ["left": "左", "right": "右"]
    static let playerBreak = "\n\n———\n\n"

    static var T: JSON { Findings.texts }
    public static var systemPrompt: String { T["system"]?.string ?? "" }
    public static var systemPromptCompact: String { T["system_compact"]?.string ?? "" }

    static func g(_ j: JSON) -> String? {
        switch j {
        case let .int(i): return String(i)
        case let .double(d): return Review.g(d)
        case let .string(s): return s
        case let .bool(b): return b ? "True" : "False"
        default: return nil
        }
    }
    public static func mmss(_ t: Double) -> String {
        String(format: "%d:%02d", Int((t / 60).rounded(.down)), Int(t.truncatingRemainder(dividingBy: 60)))
    }

    /// str.format with named fields only.
    static func fill(_ tpl: String, _ f: [String: String]) -> String {
        var out = "", rest = Substring(tpl)
        while let a = rest.firstIndex(of: "{"), let b = rest[a...].firstIndex(of: "}") {
            out += rest[..<a]
            let key = String(rest[rest.index(after: a)..<b])
            out += f[key] ?? "{\(key)}"
            rest = rest[rest.index(after: b)...]
        }
        return out + rest
    }

    static func fields(_ r: JSON) -> [String: String] {
        var out: [String: String] = [:]
        guard case let .object(n)? = r["numbers"] else { return out }
        for (k, v) in n { if let s = g(v) { out[k] = s } }
        if let z = r["numbers"]?["gap_zone"]?.string { out["gap_zone_zh"] = Findings.zoneZh[z] ?? z }
        if let s = r["numbers"]?["side"]?.string { out["side_zh"] = sideHalfZh[s] ?? s }
        return out
    }

    /// What was seen, worded for the finding's tier.
    static func sentence(_ r: JSON) -> String {
        let rule = r["rule"]?.string ?? "", variant = r["variant"]?.string ?? ""
        var tpl: String
        if r["kind"]?.string == "strength" {
            tpl = T["good"]?[rule]?.string ?? ""
        } else {
            let v = T["saw"]?["\(rule)/\(variant)"]?.string ?? ""
            tpl = v.isEmpty ? (T["saw"]?["\(rule)/"]?.string ?? "") : v
        }
        let strokeRule = rule.hasPrefix("S")
        if strokeRule {  // stroke types are the model's: always "可能"
            for pair in T["maybe"]?.array ?? [] {
                if let a = pair.array?.first?.string, let b = pair.array?.last?.string, let range = tpl.range(of: a) {
                    tpl.replaceSubrange(range, with: b)
                    break
                }
            }
        }
        var text = fill(tpl, fields(r))
        if r["tier"]?.string == "B" && !strokeRule { text = "按程序量到的数，" + String(text.dropLast()) + "，这一条把握不算大。" }
        return text
    }

    static func rstrip(_ s: String, _ c: Character) -> String {
        var s = s
        while s.last == c { s.removeLast() }
        return s
    }

    /// A player's level, when they chose one; without it the drills read as written.
    public static let levels = ["入门", "熟练"]

    public static func drillText(_ d: JSON, level: String? = nil, library: JSON = Findings.drills) -> String {
        let steps = (d["steps"]?.array ?? []).map { rstrip($0.string ?? "", "。") }.joined(separator: "，")
        let cue = d["cues"]?.array?.first?.string ?? ""
        var text = "练「\(d["name"]?.string ?? "")」（\(d["people"]?.string ?? "")）：\(steps)。\(d["volume"]?.string ?? "")；要点是\(cue)。"
        if let level, levels.contains(level), let lv = library["levels"]?[d["id"]?.string ?? ""], lv != .null {
            text += level == "入门" ? "刚开始先这样做：" + (lv["easier"]?.string ?? "") : "想加难度就这样做：" + (lv["harder"]?.string ?? "")
        }
        return text
    }

    /// The drill a finding gets: the first one; for a beginner the first one not marked as not for beginners.
    static func pickDrill(_ ids: [String], level: String?, library: JSON) -> JSON? {
        var ids = ids
        if level == "入门" {
            let ok = ids.filter { library["levels"]?[$0]?["beginner"]?.bool != false }
            if !ok.isEmpty { ids = ok }
        }
        return ids.first.flatMap { drill($0, library) }
    }

    static func target(_ r: JSON) -> String {
        guard case let .object(t)? = r["target"], let (key, v) = t.first else { return "" }
        return fill(T["target"]?[key]?.string ?? "", ["v": g(v) ?? ""])
    }

    static func notes(_ doc: JSON, _ p: JSON, _ used: [JSON]) -> [String] {
        var out: [String] = []
        let rules = used.map { $0["rule"]?.string ?? "" }
        if rules.contains(where: { $0.hasPrefix("S") || $0.hasPrefix("P") || $0 == "M5" || $0 == "D5" }) {
            out.append("击球类型、击球人和动作数字是程序认的，可能有错。")
        }
        let far = p["side"]?.string == "far"
        if far && !used.isEmpty { out.append("你在远离手机的半场，位置误差比近端大，位置类的结论只作参考。") }
        if let sg = p["position_sigma"], Findings.truthy(sg), !far,
           rules.contains(where: { ["M1", "M2", "M3"].contains($0) || $0.hasPrefix("D") }) {
            out.append("站位由脚的位置换算，前后方向误差约 \(sg["along_m"].flatMap(g) ?? "") 米。")
        }
        if doc["match"]?["small_sample"]?.bool == true { out.append("样本小，结论只代表这一段。") }
        return Array(out.prefix(maxNotes))
    }

    static func player(_ doc: JSON, _ id: JSON) -> JSON? { (doc["players"]?.array ?? []).first { $0["id"] == id } }
    static func drill(_ id: String, _ library: JSON) -> JSON? { (library["drills"]?.array ?? []).first { $0["id"]?.string == id } }

    /// One player's report as blocks, and as text.
    public static func buildReport(_ doc: JSON, playerId: JSON, library: JSON = Findings.drills, level: String? = nil) -> JSON {
        guard let m = doc["match"], let p = player(doc, playerId) else { return .null }
        let level = level.flatMap { levels.contains($0) ? $0 : nil }
        let checks = p["checks"]?.array ?? []
        func byRule(_ k: String?) -> JSON? { k.flatMap { k in checks.first { $0["rule"]?.string == k } } }
        let strength = byRule(p["strength"]?.string)
        let improvements = (p["improvements"]?.array ?? []).compactMap { byRule($0.string) }
        let head: String
        if !improvements.isEmpty {
            head = "最该练的是：" + improvements.map { $0["title"]?.string ?? "" }.joined(separator: "、")
        } else if let strength {
            head = "\(strength["title"]?.string ?? "")，这次没有足够可靠的改进点"
        } else {
            head = "这段录像没有足够可靠的发现"
        }
        let summary = "这段约 \(m["minutes"].flatMap(g) ?? "") 分钟的\(m["format"]?.string ?? "")切出 \(m["rallies"].flatMap(g) ?? "") 个回合，\(head)。"
        var items: [JSON] = []
        for r in improvements {
            let d = pickDrill((r["drills"]?.array ?? []).compactMap(\.string), level: level, library: library)
            let rule = r["rule"]?.string ?? ""
            items.append(.object([
                ("rule", .string(rule)), ("title", r["title"] ?? .null), ("tier", r["tier"] ?? .null), ("saw", .string(sentence(r))),
                ("examples", .array((r["examples_s"]?.array ?? []).map { .string(mmss(Findings.num($0) ?? 0)) })),
                ("why", .string(T["why"]?[rule]?.string ?? "")), ("drill_id", d?["id"] ?? .null),
                ("drill", .string(d.map { drillText($0, level: level, library: library) } ?? "")), ("target", .string(target(r))),
            ]))
        }
        let tooShort = m["too_short"]?.bool == true, far = p["side"]?.string == "far"
        var hint = ""
        if improvements.isEmpty && !tooShort {
            hint = far ? "换到靠近手机的半场录一段，位置和动作的数字才可靠。" : "在结果页上标出每个回合谁赢，得失分类的发现才会出现；多录几场也有帮助。"
        } else if tooShort {
            hint = "录像太短。录满一局（十分钟左右）再分析。"
        }
        let used = improvements + (strength.map { [$0] } ?? [])
        let strengthJ: JSON = strength.map {
            .object([("rule", $0["rule"] ?? .null), ("title", $0["title"] ?? .null), ("tier", $0["tier"] ?? .null), ("text", .string(sentence($0)))])
        } ?? .null
        var rep: [(String, JSON)] = [
            ("player_id", p["id"] ?? .null), ("name", p["name"] ?? .null), ("side", p["side"] ?? .null), ("summary", .string(summary)),
            ("strength", strengthJ), ("improvements", .array(items)), ("hint", .string(hint)),
            ("notes", .array(notes(doc, p, used).map { .string($0) })),
        ]
        if let level { rep.append(("level", .string(level))) }
        rep.append(("text", .string(render(.object(rep)))))
        return .object(rep)
    }

    /// The report as Markdown: five fixed blocks, empty ones left out.
    public static func render(_ rep: JSON) -> String {
        var lines = [rep["summary"]?.string ?? "", ""]
        if let s = rep["strength"], s != .null { lines += ["**做得好的**　\(s["text"]?.string ?? "")", ""] }
        let items = rep["improvements"]?.array ?? []
        for (k, it) in items.enumerated() {
            let n = items.count > 1 ? " \(k + 1)" : ""
            let examples = (it["examples"]?.array ?? []).compactMap(\.string)
            let ex = examples.isEmpty ? "" : "例子：\(examples.joined(separator: "、"))。"
            lines += ["**最该改的\(n)：\(it["title"]?.string ?? "")**　\(it["saw"]?.string ?? "")\(ex)\(it["why"]?.string ?? "")\(it["drill"]?.string ?? "")", ""]
        }
        if !items.isEmpty { lines += ["**下次目标**　" + items.map { $0["target"]?.string ?? "" }.joined(separator: "；") + "。", ""] }
        if let h = rep["hint"]?.string, !h.isEmpty { lines += [h, ""] }
        let notes = (rep["notes"]?.array ?? []).compactMap(\.string)
        if !notes.isEmpty { lines += ["数据说明：" + notes.joined()] }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    /// (system, user) asking a model to reword one player's template report.
    public static func buildPrompt(_ report: JSON, compact: Bool = false) -> (system: String, user: String) {
        (compact ? systemPromptCompact : systemPrompt,
         "球员：\(report["name"].flatMap(g) ?? "")\n\n报告草稿：\n\n\(report["text"]?.string ?? "")")
    }

    /// One text to paste into the person's own chat model: the rules, then every player's draft.
    public static func buildPromptAll(_ reports: [JSON], compact: Bool = false) -> String {
        (compact ? systemPromptCompact : systemPrompt) + "\n\n下面有几位球员就写几份，每份前面写球员的名字。\n\n"
            + reports.map { buildPrompt($0, compact: compact).user }.joined(separator: playerBreak) + "\n"
    }

    /// <stem>.coach.json (build_document): every player's report with its prompt, and one prompt for all.
    /// levels: player id -> 入门 / 熟练, for the players who chose one.
    public static func document(_ doc: JSON, library: JSON = Findings.drills, levels: [Int: String] = [:]) -> JSON {
        var reports: [JSON] = []
        for p in doc["players"]?.array ?? [] {
            let level = p["id"]?.int.flatMap { levels[$0] }
            guard case var .object(rep) = buildReport(doc, playerId: p["id"] ?? .null, library: library, level: level) else { continue }
            let (system, user) = buildPrompt(.object(rep))
            rep.append(("prompt", .object([("system", .string(system)), ("user", .string(user)), ("max_tokens", .int(maxTokens))])))
            let (times, values) = allowedNumbers(doc, playerId: p["id"] ?? .null, library: library, level: JSON.object(rep)["level"]?.string)
            let sortedTimes = times.sorted { Array($0.unicodeScalars.map(\.value)).lexicographicallyPrecedes($1.unicodeScalars.map(\.value)) }
            rep.append(("allowed", .object([("times", .array(sortedTimes.map { .string($0) })),
                                            ("values", .array(Set(values).sorted().map { .double($0) }))])))
            reports.append(.object(rep))
        }
        return .object([("schema", .string(schema)), ("source", doc["source"] ?? .string("")), ("match", doc["match"] ?? .null),
                        ("reports", .array(reports)), ("prompt_all", .string(buildPromptAll(reports)))])
    }

    /// The prompt for all players from a recording's result files (short names: movement.json, …):
    /// coach.json's when the analysis wrote one, else worked out from the older files.
    public static func promptAll(load: (String) -> JSON?, levels: [Int: String] = [:]) -> String? {
        document(load: load, levels: levels)?["prompt_all"]?.string
    }

    /// coach.json from a recording's result files: the one the analysis wrote, else (older results, or one
    /// written before the reports carried their allowed numbers) worked out from the other files.
    /// With levels chosen (coach.json is written without them) the reports are made again from findings.json.
    public static func document(load: (String) -> JSON?, levels: [Int: String] = [:]) -> JSON? {
        let levels = levels.filter { CoachReport.levels.contains($0.value) }
        if !levels.isEmpty, let f = load("findings.json"), !(f["players"]?.array ?? []).isEmpty { return document(f, levels: levels) }
        if levels.isEmpty, let c = load("coach.json"), let reports = c["reports"]?.array, !reports.isEmpty,
           reports.allSatisfy({ $0["allowed"] != nil }), c["prompt_all"]?.string?.isEmpty == false { return c }
        guard let movement = load("movement.json"), !(movement["players"]?.array ?? []).isEmpty else { return nil }
        let findings = Findings.find(movement: movement, positioning: load("positioning.json")?.array ?? [],
                                     strokes: load("strokes.json"), points: load("points.json"), technique: load("technique.json"),
                                     sigma: Findings.sigma(fromSummary: load("review.summary.json")))
        return document(findings, levels: levels)
    }

    // MARK: the number check

    static let timeRe = try! NSRegularExpression(pattern: #"(?<![\d.:])(\d{1,3}):(\d{2})(?![\d:])"#)
    static let numRe = try! NSRegularExpression(pattern: #"(?<![\d.])\d+(?:\.\d+)?"#)

    /// (times like 6:12, other numbers) as written.
    public static func numbersIn(_ text: String) -> (times: [String], numbers: [String]) {
        let ns = text as NSString, all = NSRange(location: 0, length: ns.length)
        let times = timeRe.matches(in: text, range: all).map { ns.substring(with: $0.range) }
        let rest = timeRe.stringByReplacingMatches(in: text, range: all, withTemplate: " ")
        let rn = rest as NSString
        return (times, numRe.matches(in: rest, range: NSRange(location: 0, length: rn.length)).map { rn.substring(with: $0.range) })
    }

    static func collect(_ j: JSON?, _ out: inout [Double]) {
        switch j {
        case let .int(i)?: out.append(Double(i))
        case let .double(d)?: out.append(d)
        case let .string(s)?: out += numbersIn(s).numbers.compactMap(Double.init)
        case let .object(o)?: for (_, v) in o { collect(v, &out) }
        case let .array(a)?: for v in a { collect(v, &out) }
        default: break
        }
    }

    /// (example times, numbers) a report for this player may contain.
    public static func allowedNumbers(_ doc: JSON, playerId: JSON, library: JSON = Findings.drills, level: String? = nil) -> (times: Set<String>, values: [Double]) {
        guard let p = player(doc, playerId), let m = doc["match"] else { return ([], []) }
        var values: [Double] = [Findings.num(m["minutes"]) ?? 0, Findings.num(m["rallies"]) ?? 0]
        var times = Set<String>()
        collect(.string((doc["players"]?.array ?? []).map { $0["name"].flatMap(g) ?? "" }.joined(separator: " ")), &values)
        collect(p["position_sigma"], &values)
        let improvements = (p["improvements"]?.array ?? []).compactMap(\.string)
        for r in p["checks"]?.array ?? [] {
            let rule = r["rule"]?.string ?? ""
            if rule != p["strength"]?.string && !improvements.contains(rule) { continue }
            collect(r["numbers"], &values); collect(r["value"], &values); collect(r["target"], &values)
            for t in r["examples_s"]?.array ?? [] { times.insert(mmss(Findings.num(t) ?? 0)) }
            for id in r["drills"]?.array ?? [] {
                guard case let .object(d)? = id.string.flatMap({ drill($0, library) }) else { continue }
                collect(.object(d.filter { !["id", "source", "findings"].contains($0.0) }), &values)
                // the easier / harder way of doing it has numbers of its own
                if let level, levels.contains(level), case let .object(lv)? = id.string.flatMap({ library["levels"]?[$0] }) {
                    collect(.object(lv.filter { $0.0 != "beginner" }), &values)
                }
            }
        }
        if !improvements.isEmpty { values += (1...improvements.count).map(Double.init) }
        return (times, values)
    }

    /// Numbers in `text` that are in neither set (empty: the text passes).
    public static func checkNumbers(_ text: String, times: Set<String>, values: [Double]) -> [String] {
        let seen = numbersIn(text)
        var bad = seen.times.filter { !times.contains($0) }
        for tok in seen.numbers {
            let digits = tok.split(separator: ".", omittingEmptySubsequences: false).dropFirst().first?.count ?? 0
            guard let x = Double(tok) else { bad.append(tok); continue }
            let shown = String(format: "%.\(digits)f", x)
            if !values.contains(where: { String(format: "%.\(digits)f", $0) == shown }) { bad.append(tok) }
        }
        return bad
    }

    /// The model's text when its numbers check out, else the template report.
    public static func accept(_ modelText: String, doc: JSON, report: JSON, library: JSON = Findings.drills) -> (text: String, bad: [String]) {
        let (times, values) = allowedNumbers(doc, playerId: report["player_id"] ?? .null, library: library, level: report["level"]?.string)
        let bad = checkNumbers(modelText, times: times, values: values)
        return (bad.isEmpty ? modelText.trimmingCharacters(in: .whitespacesAndNewlines) + "\n" : report["text"]?.string ?? "", bad)
    }
}
