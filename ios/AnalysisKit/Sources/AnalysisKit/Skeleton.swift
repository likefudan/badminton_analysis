// Step 1's per-frame record (pipeline.py run_skeleton / the .skeleton.npz): for every processed
// frame f and person slot p the box, keypoints, foot point on the court and side of the net.
import Foundation

public struct SkeletonData {
    public var fps: Double
    public var frameSize: (Int, Int)
    public var slots: Int  // P
    public var frame: [Int] = []
    public var timeS: [Double] = []
    public var valid: [[Bool]] = []  // (F, P)
    public var bbox: [[Box]] = []  // NaN when not valid
    public var keypoints: [[[Point]]] = []  // (F, P, 17)
    public var scores: [[[Double]]] = []  // (F, P, 17), 0 when not valid
    public var courtXY: [[Point]] = []  // metres, NaN without calibration
    public var side: [[Int]] = []  // -1 when not valid
    /// (F, P, 48) what everyone wears (Clothes.frame), NaN where not seen; empty when not recorded
    public var clothes: [[[Float]]] = []

    /// Clothes for every frame and slot.
    public var hasClothes: Bool { clothes.count == count && count > 0 && clothes.allSatisfy { $0.count == slots } }

    public init(fps: Double, frameSize: (Int, Int), slots: Int) {
        self.fps = fps; self.frameSize = frameSize; self.slots = slots
    }

    public var count: Int { frame.count }

    /// pipeline._record + time_s = frame / fps.
    public mutating func record(frameIndex: Int, players: Players) {
        let P = slots, m = min(P, players.pose.count)
        frame.append(frameIndex)
        timeS.append(Double(frameIndex) / fps)
        valid.append((0..<P).map { $0 < m })
        bbox.append((0..<P).map { $0 < m ? players.pose.bboxes[$0] : Box(.nan, .nan, .nan, .nan) })
        keypoints.append((0..<P).map { $0 < m ? players.pose.keypoints[$0] : Array(repeating: .nan, count: 17) })
        scores.append((0..<P).map { $0 < m ? players.pose.scores[$0] : Array(repeating: 0, count: 17) })
        courtXY.append((0..<P).map { $0 < m ? players.courtXY[$0] : .nan })
        side.append((0..<P).map { $0 < m ? players.side[$0] : -1 })
    }

    /// Players per side as cli._tracking picks it for doubles: the 90th percentile of the most
    /// people seen on one half in a frame, clipped to 1...2.
    public func playersPerSide() -> Int {
        let counts = (0..<count).map { i in
            [0, 1].map { s in (0..<slots).filter { valid[i][$0] && side[i][$0] == s }.count }.max()!
        }
        if counts.isEmpty { return 2 }
        let p = Int(PyMath.percentile(counts.map(Double.init), 90))
        return min(2, max(1, p))
    }
}
