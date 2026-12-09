import Foundation

/// Which parts of the recording go into the rally videos: port of src/badminton/cut.py's planning
/// (plan_clips, longest, label_text). The phone writes `rallies.mp4` (every rally, dead time cut
/// out) and `longest.mp4` (the longest few rallies) from these clips, as the Mac does with ffmpeg.
public enum RallyCut {
    public static let preS = 2.0       // lead-in before each rally: the motion-based start is 1-2 s late
    public static let postS = 1.0      // tail after each rally: the shuttle landing and the reaction
    public static let mergeGapS = 1.0  // padded clips closer than this are joined instead of jump-cut
    public static let top = 3          // the highlight reel: this many longest rallies

    public struct Label: Equatable {
        public let number: Int      // rally number counted from 1
        public let lengthS: Double  // rally length in seconds
        public let atS: Double      // time (in the recording) the label appears
    }

    public struct Clip: Equatable {
        public var startS: Double
        public var endS: Double
        public var labels: [Label]
        public var durationS: Double { endS - startS }
    }

    /// Pad each rally and join clips that touch. `numbers` are the rally numbers to show (default
    /// 1…N); pass them when `rallies` is a subset. Rallies are (start_s, end_s).
    public static func plan(_ rallies: [(Double, Double)], durationS: Double?, preS: Double = preS, postS: Double = postS,
                            mergeGapS: Double = mergeGapS, numbers: [Int]? = nil) -> [Clip] {
        let nums = numbers ?? rallies.indices.map { $0 + 1 }
        // Python's sorted() is stable: equal starts keep their order
        let items = zip(rallies, nums).enumerated().sorted { a, b in
            a.element.0.0 != b.element.0.0 ? a.element.0.0 < b.element.0.0 : a.offset < b.offset
        }.map(\.element)
        var clips: [Clip] = []
        for (r, n) in items {
            let a = max(0, r.0 - preS)
            var b = r.1 + postS
            if let d = durationS { b = min(b, d) }
            if b <= a { continue }
            let length = r.1 - r.0
            if var c = clips.last, a - c.endS < mergeGapS {
                // the label switches where the new rally's lead-in would have started
                c.labels.append(Label(number: n, lengthS: length, atS: max(a, c.labels[c.labels.count - 1].atS)))
                c.endS = max(c.endS, b)
                clips[clips.count - 1] = c
            } else {
                clips.append(Clip(startS: a, endS: b, labels: [Label(number: n, lengthS: length, atS: a)]))
            }
        }
        return clips
    }

    /// Indices of the `top` longest rallies, in match order.
    public static func longest(_ rallies: [(Double, Double)], top: Int) -> [Int] {
        let order = rallies.indices.sorted { i, j in
            let a = rallies[i].0 - rallies[i].1, b = rallies[j].0 - rallies[j].1
            return a != b ? a < b : i < j
        }
        return Array(order.prefix(max(0, top))).sorted()
    }

    /// "回合 3/20 · 12 秒" (Python's "{:.0f}" rounds half to even, as printf does).
    public static func labelText(number: Int, lengthS: Double, total: Int) -> String {
        "回合 \(number)/\(total) · \(String(format: "%.0f", lengthS)) 秒"
    }

    /// The rallies of a movement.json ("rallies": [{"start_s", "end_s"}, …]).
    public static func rallies(movement: JSON) -> [(Double, Double)] {
        (movement["rallies"]?.array ?? []).compactMap { r in
            guard let a = r["start_s"]?.double, let b = r["end_s"]?.double else { return nil }
            return (a, b)
        }
    }
}
