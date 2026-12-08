import XCTest
@testable import AnalysisKit

/// Review.swift against review.py (scripts/export_golden_review.py): the summary and the request for
/// the AI report must be the same text, byte for byte.
final class ReviewTests: XCTestCase {
    func run(_ cases: [JSON]) throws {
        for c in cases {
            let name = c["name"]?.string ?? "?"
            var calib: CourtCalibration? = nil
            if let t = c["court_json"]?.string { calib = try CourtCalibration.load(json: Data(t.utf8)) }
            let movement = c["movement"]!
            var shuttle: JSON? = nil
            if let rows = c["rows"]?.array, let fps = c["fps"]?.double {
                let r = rows.map { a -> ShuttleRow in let v = a.array!.map { $0.int! }; return ShuttleRow(v[0], v[1], v[2], v[3]) }
                let rallies = (movement["rallies"]?.array ?? []).map { ($0["start_s"]!.d, $0["end_s"]!.d) }
                shuttle = Review.shuttleStats(r, fps: fps, rallies: rallies)
            }
            var extras: [(String, JSON)] = []
            if let p = c["positioning"], p != .null { extras.append(("positioning", p)) }
            let points = c["points"].flatMap { $0 == .null ? nil : Review.pointsDigest($0) }
            let technique = c["technique"].flatMap { $0 == .null ? nil : Technique.digest($0) }
            let summary = Review.buildSummary(movement: movement, source: c["source"]!.string!, extras: extras, calib: calib,
                                              shuttle: shuttle, points: points, technique: technique)
            assertSameText(summary.serialized(indent: 1), c["summary"]!.string!, "\(name): summary")
            assertSameText(Review.requestJSON(summary).serialized(indent: 1), c["request"]!.string!, "\(name): request")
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

    func testFixtures() throws { try run(try Golden.load("review")["cases"]!.array!) }

    func testRealRecordings() throws {
        guard let dir = ProcessInfo.processInfo.environment["BADMINTON_REVIEW_GOLDEN_DIR"] else {
            throw XCTSkip("BADMINTON_REVIEW_GOLDEN_DIR not set")
        }
        let files = try FileManager.default.contentsOfDirectory(at: URL(fileURLWithPath: dir), includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
        for f in files { try run(try Golden.loadFile(f)["cases"]!.array!) }
    }
}
