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
            if let want = c["coach_levels"]?.string, case let .object(lv)? = c["levels"] {   // the same with levels chosen
                var levels: [Int: String] = [:]
                for (k, v) in lv { levels[Int(k)!] = v.string }
                assertSameText(CoachReport.document(doc, levels: levels).serialized(indent: 1), want, "\(name): coach with levels")
            }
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
