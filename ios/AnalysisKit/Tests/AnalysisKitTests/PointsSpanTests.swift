import XCTest
@testable import AnalysisKit

/// Rally spans set by hand on the result page (Points.applySpans).
final class PointsSpanTests: XCTestCase {
    let fps = 30.0

    func hit(_ t: Double, _ side: String) -> Points.Stroke {
        Points.Stroke(json: .object([("frame", .int(Int(t * 30))), ("time_s", .double(t)), ("side", .string(side)), ("group", .string("高远"))]))
    }

    func run(_ ts: [Double], rally: Bool? = true) -> Points.Run {
        Points.Run(hits: ts.enumerated().map { hit($1, $0 % 2 == 0 ? "near" : "far") }, rally: rally, serve: true, seen: false)
    }

    func testNoSpansKeepsRuns() {
        let runs = [run([1, 2, 3]), run([10, 11])]
        let (out, user) = Points.applySpans(runs, [])
        XCTAssertEqual(out.map { $0.hits.map(\.frame) }, runs.map { $0.hits.map(\.frame) })
        XCTAssertEqual(user.compactMap { $0 }.count, 0)
    }

    func testStartEarlierTakesTheServe() {
        // the serve at 9 s was left out of the rally from 10 s (a run of its own, not a rally)
        let runs = [run([9], rally: false), run([10, 11, 12, 13])]
        let span = Points.UserSpan(startS: 8.5, endS: 14)
        let (out, user) = Points.applySpans(runs, [span])
        XCTAssertEqual(out.count, 1)
        XCTAssertEqual(out[0].hits.count, 5)
        XCTAssertEqual(out[0].rally, true)
        XCTAssertEqual(user, [span])
    }

    func testShorterSpanLeavesTheRest() {
        // two points glued together: the user keeps the first; the rest (3 hits) stays a rally, 2 hits would not
        let runs = [run([1, 2, 3, 4, 6, 7, 8])]
        let (out, user) = Points.applySpans(runs, [Points.UserSpan(startS: 0.5, endS: 4.5)])
        XCTAssertEqual(out.map(\.hits.count), [4, 3])
        XCTAssertEqual(out.map(\.rally), [true, true])
        XCTAssertNotNil(user[0])
        XCTAssertNil(user[1])
        let (out2, _) = Points.applySpans([run([1, 2, 3, 4, 6, 7])], [Points.UserSpan(startS: 0.5, endS: 4.5)])
        XCTAssertEqual(out2.map(\.rally), [true, false])
    }

    func testEmptySpanMakesNoRally() {
        let runs = [run([1, 2, 3])]
        let (out, user) = Points.applySpans(runs, [Points.UserSpan(startS: 20, endS: 25)])
        XCTAssertEqual(out.count, 1)
        XCTAssertNil(user[0])
    }
}
