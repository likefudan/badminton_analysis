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

    func rally(_ last: Double, edited: Points.UserSpan?) -> Points.Rally {
        var r = Points.Rally(startS: last - 5, endS: last + 1, hits: 4, deadBall: false, last: hit(last, "near"),
                             errorKindIfLost: "unforced", program: (nil, nil, false))
        r.edited = edited
        return r
    }

    func testNoneBeforeASpanDoesNotHideIt() {
        // 「不算」 said on a stretch, then the user adds a missed rally there: the rally stays
        var rs = [rally(10, edited: Points.UserSpan(startS: 5, endS: 11))]
        XCTAssertEqual(Points.applyLabels(&rs, [(frame: 300, winner: "none")], fps: fps), 0)
        XCTAssertFalse(rs[0].deadBall)
        XCTAssertEqual(rs[0].n, 1)
        // a near / far call still counts
        XCTAssertEqual(Points.applyLabels(&rs, [(frame: 300, winner: "far")], fps: fps), 1)
        XCTAssertEqual(rs[0].winner, "far")
        // without a hand-set span 「不算」 hides it as before
        var plain = [rally(10, edited: nil)]
        XCTAssertEqual(Points.applyLabels(&plain, [(frame: 300, winner: "none")], fps: fps), 1)
        XCTAssertTrue(plain[0].deadBall)
    }

    func testALetIsARallyOutOfTheScore() {
        // 无效回合: still rally 1 with its number, no one won it, and the rally after it is 2
        var rs = [rally(10, edited: nil), rally(20, edited: nil)]
        rs[0].winner = "far"; rs[0].confidence = "high"
        XCTAssertEqual(Points.applyLabels(&rs, [(frame: 300, winner: "let"), (frame: 600, winner: "near")], fps: fps), 2)
        XCTAssertTrue(rs[0].isLet)
        XCTAssertFalse(rs[0].deadBall)
        XCTAssertNil(rs[0].winner)
        XCTAssertNil(rs[0].ending)
        XCTAssertEqual(rs.map(\.n), [1, 2])
        let doc = Points.json([], rs, fps: fps, singles: true)
        XCTAssertEqual(doc["rallies_total"], .int(2))
        XCTAssertEqual(doc["rallies_judged"], .int(2))
        XCTAssertEqual(doc["let_rallies"], .int(1))
        XCTAssertEqual(doc["sides"]?["far"]?["points"], .int(0))
        XCTAssertEqual(doc["sides"]?["near"]?["points"], .int(1))
        XCTAssertEqual(doc["rallies"]?.array?[0]["let"], .bool(true))
        let d = Review.pointsDigest(doc)
        XCTAssertEqual(d["let_rallies"], .int(1))
        XCTAssertTrue(Review.pointsText(d)[0].contains("1 个是球友标的无效回合"))
        // called again for a side: no longer a let
        _ = Points.applyLabels(&rs, [(frame: 300, winner: "near")], fps: fps)
        XCTAssertFalse(rs[0].isLet)
        XCTAssertNil(Points.json([], rs, fps: fps, singles: true)["let_rallies"])
    }
}
