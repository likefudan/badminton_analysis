import XCTest
@testable import AnalysisKit

/// spots.json (the 「跑位」 page's stroke positions, ready positions, 3 x 3 grid and formations) on a
/// small made-up match where every answer can be worked out by hand.
final class SpotsTests: XCTestCase {
    private func track(_ id: Int, _ side: Int, _ xy: [Point]) -> Track {
        Track(id: id, side: side, rawXY: xy, xy: xy, seen: xy.map(\.isFinite), airborne: xy.map { _ in false }, detIndex: xy.indices.map { $0 })
    }

    func testNearestFrame() {
        XCTAssertEqual(Spots.nearest([0, 2, 4, 6], 3), 1)  // a tie goes to the earlier frame
        XCTAssertEqual(Spots.nearest([0, 2, 4, 6], 5), 2)
        XCTAssertEqual(Spots.nearest([0, 2, 4, 6], 100), 3)
        XCTAssertEqual(Spots.nearest([0, 2, 4, 6], -5), 0)
        XCTAssertNil(Spots.nearest([], 1))
    }

    func testThirdsFromThePlayersView() {
        // near player close to the net on their left; far player at the back on their left (large x)
        let near = Spots.local(Point(0.5, 6.0), 0), far = Spots.local(Point(5.6, 13.0), 1)
        XCTAssertEqual(Spots.third(near.0, Court.netY), 0); XCTAssertEqual(Spots.third(near.1, Court.width), 0)
        XCTAssertEqual(Spots.third(far.0, Court.netY), 2); XCTAssertEqual(Spots.third(far.1, Court.width), 0)
        XCTAssertEqual(Spots.third(-0.4, Court.netY), 0)  // outside the court: the nearest third
        XCTAssertEqual(Spots.third(99, Court.width), 2)
    }

    func testPlayersAndPairs() throws {
        // 9 frames (every 2nd video frame); frames 0...6 are in play. The gaps keep each stretch too short
        // for the smoothing to touch it, so the positions below are used as they are.
        let F = 9
        let t = (0..<F).map { Double($0) / 30 }, frame = (0..<F).map { $0 * 2 }
        let inPlay = (0..<F).map { $0 < 7 }
        let gap = Point.nan
        // near pair: side by side for 3 frames (1 on the left), then front and back for 3 (1 in front)
        let p1 = [Point(1.0, 3.0), Point(1.0, 3.0), Point(1.0, 3.0), gap, Point(3.0, 5.5), Point(3.0, 5.5), Point(3.0, 5.5), gap, Point(3, 3)]
        let p2 = [Point(5.0, 3.0), Point(5.0, 3.0), Point(5.0, 3.0), gap, Point(3.0, 1.5), Point(3.0, 1.5), Point(3.0, 1.5), gap, Point(3, 3)]
        let p3 = Array(repeating: Point(3.0, 10.0), count: F)
        let tracking = Tracking(timeS: t, frame: frame, tracks: [track(1, 0, p1), track(2, 0, p2), track(3, 1, p3)],
                                cuts: Array(repeating: false, count: F))
        func stroke(_ f: Int, _ id: Int, _ side: String) -> JSON {
            .object([("frame", .int(f)), ("time_s", .double(Double(f) / 60)), ("player_id", .int(id)), ("side", .string(side)),
                     ("group", .string("杀球")), ("type", .string("杀球"))])
        }
        let strokes = [stroke(2, 1, "near"), stroke(10, 3, "far"), stroke(9, 2, "near")]
        let doc = Spots.json(tracking: tracking, smoothed: [p1, p2, p3], inPlay: inPlay, strokes: strokes)

        let one = try XCTUnwrap(doc["players"]?["1"])
        XCTAssertEqual(one["side"]?.string, "near")
        // player 1 hit at frame 2 (index 1) from (1, 3); the far player hit at frame 10 (index 5), when player 1 was at (3, 5.5)
        XCTAssertEqual(one["hits"]?.array?.count, 1)
        XCTAssertEqual(one["hits"]?.array?.first?["xy"], .array([.double(1.0), .double(3.0)]))
        XCTAssertEqual(one["ready"], .array([.array([.double(3.0), .double(5.5)])]))
        XCTAssertEqual(one["ready_mean"], .array([.double(3.0), .double(5.5)]))
        // in play: 3 frames at depth 3.7 (mid), x 1.0 (left); 3 frames at depth 1.2 (front), x 3.0 (centre)
        XCTAssertEqual(one["grid"], .array([.array([.double(0.0), .double(50.0), .double(0.0)]),
                                           .array([.double(50.0), .double(0.0), .double(0.0)]),
                                           .array([.double(0.0), .double(0.0), .double(0.0)])]))
        // the far player never hit a ball of their own partner; both near strokes are opponents' strokes
        let three = try XCTUnwrap(doc["players"]?["3"])
        XCTAssertEqual(three["hits"]?.array?.count, 1)
        XCTAssertEqual(three["ready"]?.array?.count, 2)
        XCTAssertEqual(three["grid"]?.array?[1].array?[1], .double(100.0))

        // one pair (the near side; the far side has one player)
        let pairs = try XCTUnwrap(doc["pairs"]?.array)
        XCTAssertEqual(pairs.count, 1)
        let sbs = try XCTUnwrap(pairs[0]["side_by_side"]), fb = try XCTUnwrap(pairs[0]["front_back"])
        XCTAssertEqual(sbs["pct"], .double(50.0)); XCTAssertEqual(fb["pct"], .double(50.0))
        XCTAssertEqual(sbs["left_xy"], .array([.double(1.0), .double(3.0)]))
        XCTAssertEqual(sbs["right_xy"], .array([.double(5.0), .double(3.0)]))
        XCTAssertEqual(sbs["left_share"]?["1"], .double(100.0))
        XCTAssertEqual(sbs["spacing_m"], .double(4.0))
        XCTAssertEqual(fb["front_xy"], .array([.double(3.0), .double(5.5)]))  // the near side's net is at y = 6.7
        XCTAssertEqual(fb["back_xy"], .array([.double(3.0), .double(1.5)]))
        XCTAssertEqual(fb["front_share"]?["1"], .double(100.0)); XCTAssertEqual(fb["front_share"]?["2"], .double(0.0))
    }
}
