// Port of src/badminton/players.py: pick the players on our court out of everyone the
// detector found, and pose.py's PoseResult.
import Foundation

public struct PoseResult {
    public var bboxes: [Box]  // frame pixels
    public var keypoints: [[Point]]  // (N, 17) COCO order, frame pixels
    public var scores: [[Double]]  // (N, 17)

    public init(bboxes: [Box], keypoints: [[Point]], scores: [[Double]]) {
        self.bboxes = bboxes; self.keypoints = keypoints; self.scores = scores
    }
    public static let empty = PoseResult(bboxes: [], keypoints: [], scores: [])
    public var count: Int { bboxes.count }
    public func select(_ idx: [Int]) -> PoseResult {
        PoseResult(bboxes: idx.map { bboxes[$0] }, keypoints: idx.map { keypoints[$0] }, scores: idx.map { scores[$0] })
    }
}

public enum Side: Int { case near = 0, far = 1 }

public struct Players {
    public var pose: PoseResult  // only the kept people
    public var courtXY: [Point]
    public var side: [Int]  // 0 near, 1 far, -1 unknown
    public var airborne: [Bool]?
}

public enum PlayerSelect {
    static let lAnkle = 15, rAnkle = 16
    static let shoulders = [5, 6]
    public static let jumpFrac = 0.5
    public static let jumpSteps = 5
    public static let minBodyM = 1.1
    public static let minBoxM = 1.4
    public static let jumpMemoryS = 1.0
    public static let jumpIoU = 0.3

    /// Image point where each person touches the floor: mean of the confident ankles, else box bottom centre.
    public static func footPoints(_ pose: PoseResult, kptThr: Double = 0.3) -> [Point] {
        (0..<pose.count).map { i in
            let good = [lAnkle, rAnkle].filter { pose.scores[i][$0] >= kptThr }
            if !good.isEmpty { return good.map { pose.keypoints[i][$0] }.reduce(Point(0, 0), +) / Double(good.count) }
            let b = pose.bboxes[i]
            return Point((b[0] + b[2]) / 2, b[3])
        }
    }

    /// Image pixels per metre of floor (across the court) at a court point.
    public static func floorScale(_ calib: CourtCalibration, _ xy: Point) -> Double {
        (calib.toImage(xy + Point(0.5, 0)) - calib.toImage(xy - Point(0.5, 0))).norm
    }

    /// Court point under each person if they are in the air over the play area, NaN otherwise.
    public static func landingPoints(_ calib: CourtCalibration, feet: [Point], boxes: [Box], heightPx: [Double],
                                     minHeightM: Double, sideMargin: Double, endMargin: Double) -> [Point] {
        var out = Array(repeating: Point.nan, count: feet.count)
        for frac in PyMath.linspace(jumpFrac / Double(jumpSteps), jumpFrac, jumpSteps) {
            for i in feet.indices where out[i].x.isNaN {
                let low = Point(feet[i].x, feet[i].y + frac * (boxes[i][3] - boxes[i][1]))
                let xy = calib.toCourt(low)
                let tall = heightPx[i] / floorScale(calib, xy) >= minHeightM  // false for NaN
                if Court.inPlayArea(xy, sideMargin: sideMargin, endMargin: endMargin) && tall { out[i] = xy }
            }
        }
        return out
    }

    static func bodyPx(_ pose: PoseResult, kptThr: Double = 0.3) -> [Double] {
        (0..<pose.count).map { i in
            let s = pose.scores[i], k = pose.keypoints[i]
            let sh = shoulders.filter { s[$0] >= kptThr }, an = [lAnkle, rAnkle].filter { s[$0] >= kptThr }
            if sh.isEmpty || an.isEmpty { return .nan }
            return an.map { k[$0].y }.reduce(0, +) / Double(an.count) - sh.map { k[$0].y }.reduce(0, +) / Double(sh.count)
        }
    }

    static func distanceOutsideCourt(_ p: Point) -> Double {
        let dx = max(0, max(-p.x, p.x - Court.width)), dy = max(0, max(-p.y, p.y - Court.length))
        return (dx * dx + dy * dy).squareRoot()
    }

    static func iou(_ a: Box, _ b: Box) -> Double {
        let w = max(0, min(a[2], b[2]) - max(a[0], b[0])), h = max(0, min(a[3], b[3]) - max(a[1], b[1]))
        let union = (a[2] - a[0]) * (a[3] - a[1]) + (b[2] - b[0]) * (b[3] - b[1]) - w * h
        return union > 0 ? w * h / max(union, 1e-9) : 0
    }

    /// Keep at most `playersPerSide` people on each half of the court (select_players).
    public static func select(_ pose: PoseResult, calib: CourtCalibration?, playersPerSide: Int = 2,
                              sideMargin: Double = 1.0, endMargin: Double = 2.0, minMeanScore: Double = 0.3,
                              stood: [Box]? = nil) -> Players {
        if pose.count == 0 { return Players(pose: pose, courtXY: [], side: []) }
        let meanScore = pose.scores.map { $0.reduce(0, +) / Double($0.count) }
        var keep = meanScore.map { $0 >= minMeanScore }
        guard let calib else {
            var idx = keep.indices.filter { keep[$0] }
            idx.sort { meanScore[$0] > meanScore[$1] || (meanScore[$0] == meanScore[$1] && $0 < $1) }
            idx = Array(idx.prefix(2 * playersPerSide))
            return Players(pose: pose.select(idx), courtXY: idx.map { _ in .nan }, side: idx.map { _ in -1 })
        }
        let feet = footPoints(pose)
        let xy = feet.map(calib.toCourt)
        let standing = xy.map { Court.inPlayArea($0, sideMargin: sideMargin, endMargin: endMargin) }
        var jumping = Array(repeating: false, count: pose.count)
        var landing = xy
        if let stood, !stood.isEmpty, !standing.allSatisfy({ $0 }) {
            landing = landingPoints(calib, feet: feet, boxes: pose.bboxes, heightPx: bodyPx(pose), minHeightM: minBodyM,
                                    sideMargin: sideMargin, endMargin: endMargin)
            for i in 0..<pose.count where !standing[i] && landing[i].x.isFinite {
                jumping[i] = stood.map { iou(pose.bboxes[i], $0) }.max()! >= jumpIoU
            }
        }
        for i in keep.indices { keep[i] = keep[i] && (standing[i] || jumping[i]) }
        let side = xy.map { $0.y < Court.netY ? 0 : 1 }
        let outside = (0..<pose.count).map { distanceOutsideCourt(jumping[$0] ? landing[$0] : xy[$0]) }
        var chosen: [Int] = []
        for s in [0, 1] {
            let cand = keep.indices.filter { keep[$0] && side[$0] == s }
            // standing on the court first; then deepest inside, then most confident (np.lexsort)
            let order = cand.sorted { a, b in
                if jumping[a] != jumping[b] { return !jumping[a] }
                if outside[a] != outside[b] { return outside[a] < outside[b] }
                if meanScore[a] != meanScore[b] { return -meanScore[a] < -meanScore[b] }
                return a < b
            }
            chosen += order.prefix(playersPerSide)
        }
        return Players(pose: pose.select(chosen), courtXY: chosen.map { xy[$0] }, side: chosen.map { side[$0] },
                       airborne: chosen.map { jumping[$0] })
    }

    /// Keep boxes whose bottom centre is near the court (court_box_filter).
    public static func courtBoxFilter(_ calib: CourtCalibration, sideMargin: Double = 1.5, endMargin: Double = 2.5) -> BoxFilter {
        { boxes in boxes.map { Court.inPlayArea(calib.toCourt(Point(($0[0] + $0[2]) / 2, $0[3])), sideMargin: sideMargin, endMargin: endMargin) } }
    }
}

/// select_players frame after frame, remembering where the players stood so that one of them
/// leaving the floor (a jump smash) is not taken for someone off the court.
public final class PlayerSelector {
    public let calib: CourtCalibration?
    public let playersPerSide: Int
    var stood: [(Double, Box)] = []

    public init(calib: CourtCalibration?, playersPerSide: Int = 2) {
        self.calib = calib; self.playersPerSide = playersPerSide
    }

    public func boxFilter(sideMargin: Double = 1.5, endMargin: Double = 2.5) -> BoxFilter? {
        guard let calib else { return nil }
        let onCourt = PlayerSelect.courtBoxFilter(calib, sideMargin: sideMargin, endMargin: endMargin)
        return { [unowned self] boxes in
            var out = onCourt(boxes)
            let stoodBoxes = self.stood.map(\.1)
            if !stoodBoxes.isEmpty && !out.allSatisfy({ $0 }) {
                let bottom = boxes.map { Point(($0[0] + $0[2]) / 2, $0[3]) }
                let landing = PlayerSelect.landingPoints(calib, feet: bottom, boxes: boxes, heightPx: boxes.map { $0[3] - $0[1] },
                                                         minHeightM: PlayerSelect.minBoxM, sideMargin: sideMargin, endMargin: endMargin)
                for i in boxes.indices where !out[i] && landing[i].x.isFinite {
                    out[i] = stoodBoxes.map { PlayerSelect.iou(boxes[i], $0) }.max()! >= PlayerSelect.jumpIoU
                }
            }
            return out
        }
    }

    public func callAsFunction(_ pose: PoseResult, timeS: Double) -> Players {
        stood = stood.filter { 0 <= timeS - $0.0 && timeS - $0.0 <= PlayerSelect.jumpMemoryS }
        let players = PlayerSelect.select(pose, calib: calib, playersPerSide: playersPerSide, stood: stood.map(\.1))
        if let air = players.airborne {
            for (b, a) in zip(players.pose.bboxes, air) where !a { stood.append((timeS, b)) }
        }
        return players
    }
}
