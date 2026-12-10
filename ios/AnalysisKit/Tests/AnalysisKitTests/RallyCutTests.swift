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

    // ---- one list of rallies: the points table's (the same cases as tests/test_cut.py)

    static let points = try! JSON.parse("""
    {"rallies": [
      {"n": 1, "start_s": 3.0, "end_s": 9.0, "dead_ball": false},
      {"n": 0, "start_s": 12.0, "end_s": 12.4, "dead_ball": true},
      {"n": 2, "start_s": 15.0, "end_s": 21.0, "dead_ball": false},
      {"n": 0, "start_s": 30.0, "end_s": 36.0, "dead_ball": true, "program": {"dead_ball": false}},
      {"n": 3, "start_s": 40.0, "end_s": 40.5, "dead_ball": false, "program": {"dead_ball": true}}]}
    """)
    static let movement = try! JSON.parse(#"{"rallies": [{"start_s": 2.0, "end_s": 38.0}]}"#)

    func testRalliesComeFromThePointsTable() throws {
        let s = try RallyCut.source(movement: Self.movement, points: Self.points)
        XCTAssertEqual(s.rallies.map(\.0), [3, 15, 30])
        XCTAssertEqual(s.rallies.map(\.1), [9, 21, 36])
        XCTAssertEqual(s.postS, 2)
        XCTAssertTrue(s.fromHits)
        // no hits found: the rallies seen in how the players move
        for p in [nil, try JSON.parse("{}"), try JSON.parse(#"{"rallies": []}"#),
                  try JSON.parse(#"{"rallies": [{"start_s": 12.0, "end_s": 12.4, "dead_ball": true}]}"#)] as [JSON?] {
            let m = try RallyCut.source(movement: Self.movement, points: p)
            XCTAssertEqual(m.rallies.map(\.0), [2]); XCTAssertEqual(m.rallies.map(\.1), [38])
            XCTAssertEqual(m.postS, 1); XCTAssertFalse(m.fromHits)
        }
        XCTAssertTrue(try RallyCut.source(movement: nil, points: nil).rallies.isEmpty)
    }

    func testRalliesThatOverlapAreRefused() throws {
        try RallyCut.check([(1, 2), (2, 2)])
        XCTAssertThrowsError(try RallyCut.check([(1, 5), (4.9, 8)]))
        XCTAssertThrowsError(try RallyCut.source(movement: try JSON.parse(#"{"rallies": [{"start_s": 10.0, "end_s": 12.0}, {"start_s": 1.0, "end_s": 2.0}]}"#), points: nil))
        XCTAssertThrowsError(try RallyCut.check([(3, 2)]))
    }

    func testEveryRallyIsInTheVideoOnce() throws {
        let s = try RallyCut.source(movement: Self.movement, points: Self.points)
        let clips = RallyCut.plan(s.rallies, durationS: 60, postS: s.postS)
        XCTAssertEqual(clips.map(\.startS), [1, 13, 28])
        XCTAssertEqual(clips.map(\.endS), [11, 23, 38])
        XCTAssertEqual(clips.flatMap { $0.labels.map(\.number) }, [1, 2, 3])
        for (a, b) in zip(clips, clips.dropFirst()) { XCTAssertLessThanOrEqual(a.endS, b.startS) }
    }

    func testCutJSONRoundTrip() throws {
        let s = try RallyCut.source(movement: Self.movement, points: Self.points)
        let back = RallyCut.source(cut: try JSON.parse(RallyCut.json(s, durationS: 60).serialized(indent: 1)))
        XCTAssertEqual(back?.0.rallies.map(\.0), [3, 15, 30])
        XCTAssertEqual(back?.0.rallies.map(\.1), [9, 21, 36])
        XCTAssertEqual(back?.0.postS, 2)
        XCTAssertEqual(back?.1, 60)
        XCTAssertNil(RallyCut.source(cut: Self.movement))
    }
}
