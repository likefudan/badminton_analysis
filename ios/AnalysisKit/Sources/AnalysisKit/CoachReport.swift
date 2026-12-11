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
    public static func systemPrompt(_ lang: CoachLanguage, compact: Bool = false) -> String {
        Findings.texts(lang)[compact ? "system_compact" : "system"]?.string ?? ""
    }

    /// A sentence of the report that is written in code: the Simplified Chinese one as given (the same
    /// as coach_report.py, byte for byte), else the language's "ui" entry of coach_texts.<lang>.json.
    static func ui(_ lang: CoachLanguage, _ key: String, _ zh: String) -> String {
        lang == .zhHans ? zh : Findings.texts(lang)["ui"]?[key]?.string ?? zh
    }
    static func ui(_ lang: CoachLanguage, _ key: String, _ zh: String, _ f: [String: String]) -> String {
        lang == .zhHans ? zh : fill(ui(lang, key, zh), f)
    }
    /// A finding's title in the language (findings carry the Simplified Chinese one).
    static func title(_ r: JSON, _ lang: CoachLanguage) -> JSON {
        guard lang != .zhHans, let rule = r["rule"]?.string, let a = Findings.texts(lang)["rules"]?[rule]?.array, a.count >= 2 else {
            return r["title"] ?? .null
        }
        return (r["kind"]?.string == "strength" ? a[1] : a[0]).string.map(JSON.string) ?? r["title"] ?? .null
    }
    /// A player's default name ("球员 2") in the language; a real name is kept.
    static func name(_ j: JSON?, _ lang: CoachLanguage) -> String {
        let s = j.flatMap(g) ?? ""
        guard lang != .zhHans, let r = s.range(of: #"^球员\s?(\d+)$"#, options: .regularExpression) else { return s }
        return fill(ui(lang, "player", "球员 {n}"), ["n": String(s[r].filter(\.isNumber))])
    }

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

    static func fields(_ r: JSON, _ lang: CoachLanguage = .zhHans) -> [String: String] {
        var out: [String: String] = [:]
        guard case let .object(n)? = r["numbers"] else { return out }
        for (k, v) in n { if let s = g(v) { out[k] = s } }
        if let z = r["numbers"]?["gap_zone"]?.string {
            out["gap_zone_zh"] = lang == .zhHans ? Findings.zoneZh[z] ?? z : Findings.texts(lang)["ui"]?["zones"]?[z]?.string ?? z
        }
        if let s = r["numbers"]?["side"]?.string {
            out["side_zh"] = lang == .zhHans ? sideHalfZh[s] ?? s : Findings.texts(lang)["ui"]?["sides"]?[s]?.string ?? s
        }
        if lang != .zhHans {   // the names of other players in the sentence (partner, leader…)
            for k in ["partner", "back_player", "leader"] { if let v = out[k] { out[k] = name(.string(v), lang) } }
        }
        return out
    }

    /// What was seen, worded for the finding's tier.
    static func sentence(_ r: JSON, _ lang: CoachLanguage = .zhHans) -> String {
        let T = Findings.texts(lang)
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
        var text = fill(tpl, fields(r, lang))
        if r["tier"]?.string == "B" && !strokeRule {
            text = lang == .zhHans ? "按程序量到的数，" + String(text.dropLast()) + "，这一条把握不算大。"
                : ui(lang, "tier_b", "", ["text": String(text.dropLast())])
        }
        return text
    }

    static func rstrip(_ s: String, _ c: Character) -> String {
        var s = s
        while s.last == c { s.removeLast() }
        return s
    }

    public static func drillText(_ d: JSON, _ lang: CoachLanguage = .zhHans) -> String {
        if lang != .zhHans {
            let stepEnd = Character(ui(lang, "step_end", "。"))
            let steps = (d["steps"]?.array ?? []).map { rstrip($0.string ?? "", stepEnd) }.joined(separator: ui(lang, "step_sep", "，"))
            return ui(lang, "drill", "", ["name": d["name"]?.string ?? "", "people": d["people"]?.string ?? "", "steps": steps,
                                          "volume": d["volume"]?.string ?? "", "cue": d["cues"]?.array?.first?.string ?? ""])
        }
        let steps = (d["steps"]?.array ?? []).map { rstrip($0.string ?? "", "。") }.joined(separator: "，")
        let cue = d["cues"]?.array?.first?.string ?? ""
        return "练「\(d["name"]?.string ?? "")」（\(d["people"]?.string ?? "")）：\(steps)。\(d["volume"]?.string ?? "")；要点是\(cue)。"
    }

    static func target(_ r: JSON, _ lang: CoachLanguage = .zhHans) -> String {
        guard case let .object(t)? = r["target"], let (key, v) = t.first else { return "" }
        return fill(Findings.texts(lang)["target"]?[key]?.string ?? "", ["v": g(v) ?? ""])
    }

    static func notes(_ doc: JSON, _ p: JSON, _ used: [JSON], _ lang: CoachLanguage = .zhHans) -> [String] {
        var out: [String] = []
        let rules = used.map { $0["rule"]?.string ?? "" }
        if rules.contains(where: { $0.hasPrefix("S") || $0.hasPrefix("P") || $0 == "M5" || $0 == "D5" }) {
            out.append(ui(lang, "note_model", "击球类型、击球人和动作数字是程序认的，可能有错。"))
        }
        let far = p["side"]?.string == "far"
        if far && !used.isEmpty { out.append(ui(lang, "note_far", "你在远离手机的半场，位置误差比近端大，位置类的结论只作参考。")) }
        if let sg = p["position_sigma"], Findings.truthy(sg), !far,
           rules.contains(where: { ["M1", "M2", "M3"].contains($0) || $0.hasPrefix("D") }) {
            let m = sg["along_m"].flatMap(g) ?? ""
            out.append(ui(lang, "note_sigma", "站位由脚的位置换算，前后方向误差约 \(m) 米。", ["m": m]))
        }
        if doc["match"]?["small_sample"]?.bool == true { out.append(ui(lang, "note_small", "样本小，结论只代表这一段。")) }
        return Array(out.prefix(maxNotes))
    }

    static func player(_ doc: JSON, _ id: JSON) -> JSON? { (doc["players"]?.array ?? []).first { $0["id"] == id } }
    static func drill(_ id: String, _ library: JSON) -> JSON? { (library["drills"]?.array ?? []).first { $0["id"]?.string == id } }

    /// One player's report as blocks, and as text.
    public static func buildReport(_ doc: JSON, playerId: JSON, library: JSON? = nil, lang: CoachLanguage = .zhHans) -> JSON {
        let library = library ?? Findings.drills(lang)
        let T = Findings.texts(lang)
        guard let m = doc["match"], let p = player(doc, playerId) else { return .null }
        let checks = p["checks"]?.array ?? []
        func byRule(_ k: String?) -> JSON? { k.flatMap { k in checks.first { $0["rule"]?.string == k } } }
        let strength = byRule(p["strength"]?.string)
        let improvements = (p["improvements"]?.array ?? []).compactMap { byRule($0.string) }
        let head: String
        if !improvements.isEmpty {
            let titles = improvements.map { title($0, lang).string ?? "" }
            head = lang == .zhHans ? "最该练的是：" + titles.joined(separator: "、")
                : ui(lang, "head_improve", "", ["titles": titles.joined(separator: ui(lang, "list_sep", "、"))])
        } else if let strength {
            let t = title(strength, lang).string ?? ""
            head = lang == .zhHans ? "\(t)，这次没有足够可靠的改进点" : ui(lang, "head_strength", "", ["title": t])
        } else {
            head = ui(lang, "head_none", "这段录像没有足够可靠的发现")
        }
        let minutes = m["minutes"].flatMap(g) ?? "", rallies = m["rallies"].flatMap(g) ?? ""
        let summary: String
        if lang == .zhHans {
            summary = "这段约 \(minutes) 分钟的\(m["format"]?.string ?? "")切出 \(rallies) 个回合，\(head)。"
        } else {
            let fmt = m["format"]?.string ?? ""
            let format = Findings.texts(lang)["ui"]?["formats"]?[fmt]?.string ?? fmt.replacingOccurrences(of: " 人", with: "")
            summary = ui(lang, "summary", "", ["minutes": minutes, "format": format, "rallies": rallies, "head": head])
        }
        var items: [JSON] = []
        for r in improvements {
            let d = r["drills"]?.array?.first?.string.flatMap { drill($0, library) }
            let rule = r["rule"]?.string ?? ""
            // split up: one big literal is too slow for the type checker on Linux
            let examples: [JSON] = (r["examples_s"]?.array ?? []).map { (e: JSON) -> JSON in .string(mmss(Findings.num(e) ?? 0)) }
            let tier: JSON = r["tier"] ?? .null
            let drillId: JSON = d?["id"] ?? .null
            let drillLine: String = d.map { drillText($0, lang) } ?? ""
            let why: String = T["why"]?[rule]?.string ?? ""
            var fields: [(String, JSON)] = [("rule", .string(rule)), ("title", title(r, lang)), ("tier", tier)]
            fields.append(("saw", .string(sentence(r, lang))))
            fields.append(("examples", .array(examples)))
            fields.append(("why", .string(why)))
            fields.append(("drill_id", drillId))
            fields.append(("drill", .string(drillLine)))
            fields.append(("target", .string(target(r, lang))))
            items.append(.object(fields))
        }
        let tooShort = m["too_short"]?.bool == true, far = p["side"]?.string == "far"
        var hint = ""
        if improvements.isEmpty && !tooShort {
            hint = far ? ui(lang, "hint_far", "换到靠近手机的半场录一段，位置和动作的数字才可靠。")
                : ui(lang, "hint_label", "在结果页上标出每个回合谁赢，得失分类的发现才会出现；多录几场也有帮助。")
        } else if tooShort {
            hint = ui(lang, "hint_short", "录像太短。录满一局（十分钟左右）再分析。")
        }
        let used = improvements + (strength.map { [$0] } ?? [])
        let strengthJ: JSON = strength.map {
            .object([("rule", $0["rule"] ?? .null), ("title", title($0, lang)), ("tier", $0["tier"] ?? .null), ("text", .string(sentence($0, lang)))])
        } ?? .null
        var rep: [(String, JSON)] = [
            ("player_id", p["id"] ?? .null), ("name", lang == .zhHans ? p["name"] ?? .null : .string(name(p["name"], lang))),
            ("side", p["side"] ?? .null), ("summary", .string(summary)),
            ("strength", strengthJ), ("improvements", .array(items)), ("hint", .string(hint)),
            ("notes", .array(notes(doc, p, used, lang).map { .string($0) })),
        ]
        rep.append(("text", .string(render(.object(rep), lang: lang))))
        return .object(rep)
    }

    /// The report as Markdown: five fixed blocks, empty ones left out.
    public static func render(_ rep: JSON, lang: CoachLanguage = .zhHans) -> String {
        if lang != .zhHans { return renderOther(rep, lang) }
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

    /// render() in English or Traditional Chinese: the same five blocks, the words from coach_texts.<lang>.json.
    static func renderOther(_ rep: JSON, _ lang: CoachLanguage) -> String {
        let sp = ui(lang, "sentence_sep", "")   // between sentences: " " in English, nothing in Chinese
        func join(_ parts: [String]) -> String { parts.filter { !$0.isEmpty }.joined(separator: sp) }
        var lines = [rep["summary"]?.string ?? "", ""]
        if let s = rep["strength"], s != .null { lines += [ui(lang, "block_good", "", ["text": s["text"]?.string ?? ""]), ""] }
        let items = rep["improvements"]?.array ?? []
        for (k, it) in items.enumerated() {
            let n = items.count > 1 ? " \(k + 1)" : ""
            let examples = (it["examples"]?.array ?? []).compactMap(\.string)
            let ex = examples.isEmpty ? "" : ui(lang, "examples", "", ["times": examples.joined(separator: ui(lang, "list_sep", "、"))])
            let body = join([it["saw"]?.string ?? "", ex, it["why"]?.string ?? "", it["drill"]?.string ?? ""])
            lines += [ui(lang, "block_fix", "", ["n": n, "title": it["title"]?.string ?? "", "text": body]), ""]
        }
        if !items.isEmpty {
            let goals = items.map { $0["target"]?.string ?? "" }.joined(separator: ui(lang, "goal_sep", "；"))
            lines += [ui(lang, "block_goal", "", ["goals": goals]), ""]
        }
        if let h = rep["hint"]?.string, !h.isEmpty { lines += [h, ""] }
        let notes = (rep["notes"]?.array ?? []).compactMap(\.string)
        if !notes.isEmpty { lines += [ui(lang, "block_notes", "", ["notes": join(notes)])] }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
    }

    /// (system, user) asking a model to reword one player's template report.
    public static func buildPrompt(_ report: JSON, compact: Bool = false, lang: CoachLanguage = .zhHans) -> (system: String, user: String) {
        (systemPrompt(lang, compact: compact),
         ui(lang, "prompt_user", "球员：\(report["name"].flatMap(g) ?? "")\n\n报告草稿：\n\n\(report["text"]?.string ?? "")",
            ["name": report["name"].flatMap(g) ?? "", "draft": report["text"]?.string ?? ""]))
    }

    /// One text to paste into the person's own chat model: the rules, then every player's draft.
    public static func buildPromptAll(_ reports: [JSON], compact: Bool = false, lang: CoachLanguage = .zhHans) -> String {
        systemPrompt(lang, compact: compact) + "\n\n" + ui(lang, "prompt_all", "下面有几位球员就写几份，每份前面写球员的名字。") + "\n\n"
            + reports.map { buildPrompt($0, compact: compact, lang: lang).user }.joined(separator: playerBreak) + "\n"
    }

    /// <stem>.coach.json (build_document): every player's report with its prompt, and one prompt for all.
    /// In another language than Simplified Chinese (the app's language) the same, worded in that language.
    public static func document(_ doc: JSON, library: JSON? = nil, lang: CoachLanguage = .zhHans) -> JSON {
        let library = library ?? Findings.drills(lang)
        var reports: [JSON] = []
        for p in doc["players"]?.array ?? [] {
            guard case var .object(rep) = buildReport(doc, playerId: p["id"] ?? .null, library: library, lang: lang) else { continue }
            let (system, user) = buildPrompt(.object(rep), lang: lang)
            rep.append(("prompt", .object([("system", .string(system)), ("user", .string(user)), ("max_tokens", .int(maxTokens))])))
            let (times, values) = allowedNumbers(doc, playerId: p["id"] ?? .null, library: library)
            let sortedTimes = times.sorted { Array($0.unicodeScalars.map(\.value)).lexicographicallyPrecedes($1.unicodeScalars.map(\.value)) }
            rep.append(("allowed", .object([("times", .array(sortedTimes.map { .string($0) })),
                                            ("values", .array(Set(values).sorted().map { .double($0) }))])))
            reports.append(.object(rep))
        }
        return .object([("schema", .string(schema)), ("source", doc["source"] ?? .string("")), ("match", doc["match"] ?? .null),
                        ("reports", .array(reports)), ("prompt_all", .string(buildPromptAll(reports, lang: lang)))])
    }

    /// The prompt for all players from a recording's result files (short names: movement.json, …):
    /// coach.json's when the analysis wrote one, else worked out from the older files.
    public static func promptAll(load: (String) -> JSON?, lang: CoachLanguage = .zhHans) -> String? {
        document(load: load, lang: lang)?["prompt_all"]?.string
    }

    /// coach.json from a recording's result files: the one the analysis wrote, else (older results, or one
    /// written before the reports carried their allowed numbers) worked out from the other files.
    /// The analysis writes it in Simplified Chinese: in another language it is always worked out again.
    public static func document(load: (String) -> JSON?, lang: CoachLanguage = .zhHans) -> JSON? {
        if lang == .zhHans, let c = load("coach.json"), let reports = c["reports"]?.array, !reports.isEmpty,
           reports.allSatisfy({ $0["allowed"] != nil }), c["prompt_all"]?.string?.isEmpty == false { return c }
        guard let movement = load("movement.json"), !(movement["players"]?.array ?? []).isEmpty else { return nil }
        let findings = Findings.find(movement: movement, positioning: load("positioning.json")?.array ?? [],
                                     strokes: load("strokes.json"), points: load("points.json"), technique: load("technique.json"),
                                     sigma: Findings.sigma(fromSummary: load("review.summary.json")))
        return document(findings, lang: lang)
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
    /// In another language pass that language's library (Findings.drills(lang)): its numbers are the same.
    public static func allowedNumbers(_ doc: JSON, playerId: JSON, library: JSON = Findings.drills) -> (times: Set<String>, values: [Double]) {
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
        let (times, values) = allowedNumbers(doc, playerId: report["player_id"] ?? .null, library: library)
        let bad = checkNumbers(modelText, times: times, values: values)
        return (bad.isEmpty ? modelText.trimmingCharacters(in: .whitespacesAndNewlines) + "\n" : report["text"]?.string ?? "", bad)
    }
}
