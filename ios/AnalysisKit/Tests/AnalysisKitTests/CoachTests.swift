import XCTest
@testable import AnalysisKit

/// Findings.swift and CoachReport.swift against findings.py and coach_report.py
/// (scripts/export_golden_coach.py): findings.json and coach.json must be the same text, byte for byte.
final class CoachTests: XCTestCase {
    func run(_ cases: [JSON]) throws {
        for c in cases {
            let name = c["name"]?.string ?? "?"
            func opt(_ k: String) -> JSON? { c[k].flatMap { $0 == .null ? nil : $0 } }
            var sigma: [Int: JSON] = [:]
            if case let .object(s)? = opt("sigma") { for (k, v) in s { sigma[Int(k)!] = v } }
            let doc = Findings.find(movement: c["movement"]!, positioning: opt("positioning")?.array ?? [], strokes: opt("strokes"),
                                    points: opt("points"), technique: opt("technique"), sigma: sigma, source: name)
            assertSameText(doc.serialized(indent: 1), c["findings"]!.string!, "\(name): findings")
            let coach = CoachReport.document(doc)
            assertSameText(coach.serialized(indent: 1), c["coach"]!.string!, "\(name): coach")
            let probes = (c["probes"]?.array ?? []).compactMap(\.string)
            for (rep, chk) in zip(coach["reports"]?.array ?? [], c["checks"]?.array ?? []) {
                let (times, values) = CoachReport.allowedNumbers(doc, playerId: rep["player_id"]!)
                let bad = ([rep["text"]!.string!] + probes).map { CoachReport.checkNumbers($0, times: times, values: values) }
                let want = (chk["bad"]?.array ?? []).map { ($0.array ?? []).compactMap(\.string) }
                XCTAssertEqual(bad, want, "\(name): number check for player \(rep["player_id"]!)")
                XCTAssertEqual(bad.first, [], "\(name): the template report must pass its own check")
            }
        }
    }

    func assertSameText(_ a: String, _ b: String, _ what: String) {
        if a == b { return }
        let la = a.components(separatedBy: "\n"), lb = b.components(separatedBy: "\n")
        for (k, (x, y)) in zip(la, lb).enumerated() where x != y {
            XCTFail("\(what): line \(k + 1) differs\n  swift:  \(x.prefix(400))\n  python: \(y.prefix(400))")
            return
        }
        XCTFail("\(what): \(la.count) vs \(lb.count) lines")
    }

    func testFixtures() throws { try run(try Golden.load("coach")["cases"]!.array!) }

    func testRealRecordings() throws {
        guard let dir = ProcessInfo.processInfo.environment["BADMINTON_COACH_GOLDEN_DIR"] else {
            throw XCTSkip("BADMINTON_COACH_GOLDEN_DIR not set")
        }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        for f in files { try run(try Golden.loadFile(f)["cases"]!.array!) }
    }

    /// A results folder as the app has it (BADMINTON_COACH_RESULTS_DIR, files named <stem>.<name>) gives the
    /// prompt Python wrote next to it as prompt_all.txt.
    func testPromptFromResultFiles() throws {
        guard let dir = ProcessInfo.processInfo.environment["BADMINTON_COACH_RESULTS_DIR"] else {
            throw XCTSkip("BADMINTON_COACH_RESULTS_DIR not set")
        }
        let d = URL(fileURLWithPath: dir)
        let names = try FileManager.default.contentsOfDirectory(atPath: dir)
        func load(_ name: String) -> JSON? {
            guard let f = names.first(where: { $0.hasSuffix("." + name) }) else { return nil }
            return try? Golden.loadFile(d.appendingPathComponent(f))
        }
        let want = try String(contentsOf: d.appendingPathComponent("prompt_all.txt"), encoding: .utf8)
        XCTAssertEqual(CoachReport.promptAll(load: load), want)
    }

    /// The English and Traditional Chinese reports (the app in those languages): for every case, every
    /// player's report is filled in (no {field} left), has no Simplified-only wording, and passes its own
    /// number check against that language's drill library. The texts and drills have the same keys and ids.
    func testOtherLanguages() throws {
        for lang in [CoachLanguage.en, .zhHant] {
            let T = Findings.texts(lang), D = Findings.drills(lang)
            XCTAssertEqual(D["drills"]?.array?.map { $0["id"]! }, Findings.drills["drills"]?.array?.map { $0["id"]! }, "\(lang) drill ids")
            for key in ["saw", "why", "target", "good", "rules"] {
                guard case let .object(a)? = Findings.texts[key], case let .object(b)? = T[key] else { XCTFail("\(lang) \(key)"); continue }
                XCTAssertEqual(Set(a.map(\.0)), Set(b.map(\.0)), "\(lang) \(key) keys")
            }
            for c in try Golden.load("coach")["cases"]!.array! {
                func opt(_ k: String) -> JSON? { c[k].flatMap { $0 == .null ? nil : $0 } }
                var sigma: [Int: JSON] = [:]
                if case let .object(s)? = opt("sigma") { for (k, v) in s { sigma[Int(k)!] = v } }
                let doc = Findings.find(movement: c["movement"]!, positioning: opt("positioning")?.array ?? [], strokes: opt("strokes"),
                                        points: opt("points"), technique: opt("technique"), sigma: sigma, source: c["name"]?.string ?? "?")
                let coach = CoachReport.document(doc, lang: lang)
                // Player names in the test data are Chinese (甲, 乙…); a report may name the partner too.
                let names = (coach["reports"]?.array ?? []).compactMap { $0["name"]?.string }.filter { !$0.isEmpty }
                for rep in coach["reports"]?.array ?? [] {
                    let text = rep["text"]?.string ?? ""
                    XCTAssertFalse(text.contains("{") || text.contains("}"), "\(lang): unfilled field in\n\(text)")
                    if lang == .en {
                        let stripped = names.reduce(text) { $0.replacingOccurrences(of: $1, with: "") }
                        XCTAssertNil(stripped.range(of: "[\\u{4e00}-\\u{9fff}]", options: .regularExpression),
                                     "en: Chinese left in\n\(text)")
                    } else {
                        for zh in ["这", "们", "练", "场", "动", "数", "说", "时"] { XCTAssertFalse(text.contains(zh), "zh-Hant: \(zh) in\n\(text)") }
                    }
                    let (times, values) = CoachReport.allowedNumbers(doc, playerId: rep["player_id"]!, library: D)
                    XCTAssertEqual(CoachReport.checkNumbers(text, times: times, values: values), [], "\(lang): own number check\n\(text)")
                }
                XCTAssertFalse(coach["prompt_all"]?.string?.isEmpty ?? true)
            }
        }
        print(CoachReport.document(Findings.find(movement: try Golden.load("coach")["cases"]!.array![0]["movement"]!, positioning: [],
                                                 strokes: nil, points: nil, technique: nil, sigma: [:], source: "x"), lang: .en)["prompt_all"]?.string ?? "")
    }

    /// The bundled files are the ones Python reads.
    func testBundledFiles() throws {
        XCTAssertEqual(Findings.drills["drills"]?.array?.count ?? 0, 42)
        XCTAssertEqual(Findings.ruleOrder.filter { Findings.rule($0).tier == "C" }, [])
        let (system, user) = CoachReport.buildPrompt(.object([("name", .string("甲")), ("text", .string("草稿\n"))]), compact: true)
        XCTAssert(system.contains("数字") && user.hasSuffix("草稿\n"))
        let r = CoachReport.accept("你的杀球有 70% 得分。", doc: .object([]), report: .object([("text", .string("模板\n"))]))
        XCTAssertEqual(r.bad, ["70"]); XCTAssertEqual(r.text, "模板\n")
    }
}
