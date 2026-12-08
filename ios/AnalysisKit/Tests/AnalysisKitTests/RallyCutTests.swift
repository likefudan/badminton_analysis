import XCTest
@testable import AnalysisKit

/// Expected values printed by src/badminton/cut.py (plan_clips, longest, label_text) for the same input.
final class RallyCutTests: XCTestCase {
    let rallies: [(Double, Double)] = [(10, 20), (22.5, 30), (1, 3), (40, 45.5), (100, 118)]

    func testPlanAll() {
        let clips = RallyCut.plan(rallies, durationS: 119)
        XCTAssertEqual(clips.map(\.startS), [0, 8, 38, 98])
        XCTAssertEqual(clips.map(\.endS), [4, 31, 46.5, 119])
        XCTAssertEqual(clips[0].labels, [.init(number: 3, lengthS: 2, atS: 0)])
        XCTAssertEqual(clips[1].labels, [.init(number: 1, lengthS: 10, atS: 8), .init(number: 2, lengthS: 7.5, atS: 20.5)])
        XCTAssertEqual(clips[3].labels, [.init(number: 5, lengthS: 18, atS: 98)])
    }

    func testLongest() {
        let idx = RallyCut.longest(rallies, top: 3)
        XCTAssertEqual(idx, [0, 1, 4])
        let clips = RallyCut.plan(idx.map { rallies[$0] }, durationS: 119, numbers: idx.map { $0 + 1 })
        XCTAssertEqual(clips.map(\.startS), [8, 98])
        XCTAssertEqual(clips.map(\.endS), [31, 119])
        XCTAssertEqual(clips[1].labels.map(\.number), [5])
        XCTAssertEqual(RallyCut.longest(rallies, top: 0), [])
        XCTAssertEqual(RallyCut.plan([], durationS: 10), [])
    }

    func testLabel() {
        // half to even, like Python's "{:.0f}"
        XCTAssertEqual(RallyCut.labelText(number: 3, lengthS: 12.5, total: 20), "回合 3/20 · 12 秒")
        XCTAssertEqual(RallyCut.labelText(number: 3, lengthS: 13.5, total: 20), "回合 3/20 · 14 秒")
    }
}
