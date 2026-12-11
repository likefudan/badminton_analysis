import Foundation

/// Which parts of the recording go into the rally videos: port of src/badminton/cut.py's planning
/// (rallies_for_cut, check_rallies, plan_clips, longest, label_text). The phone writes `rallies.mp4`
/// (every rally, dead time cut out) and `longest.mp4` (the longest few rallies) from these clips, as
/// the Mac does with ffmpeg.
///
/// There is one list of rallies, the points table's (points.json: runs of hits), so the "回合 3/20"
/// burned into the video is the 回合 3 of the table. Only a recording with no points.json falls back
/// to movement.json's rallies, which come from how the players move.
public enum RallyCut {
    public static let preS = 2.0       // lead-in before each rally: the serve (and a motion-based start is 1-2 s late)
    public static let postS = 1.0      // tail after each rally: the shuttle landing and the reaction
    public static let hitPostS = 2.0   // ... when the rally ends at its last hit (points.json): the shuttle still has to come down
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
        public init(startS: Double, endS: Double, labels: [Label] = []) { self.startS = startS; self.endS = endS; self.labels = labels }
    }

    public struct Bad: Error, LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    /// The rallies the videos are cut from, and the tail to leave after each.
    public struct Source {
        public let rallies: [(Double, Double)]
        public let postS: Double
        public let fromHits: Bool   // from points.json (false: from movement.json)
    }

    /// Rallies happen one after another: each must end no earlier than it starts and start no
    /// earlier than the one before ended.
    public static func check(_ rallies: [(Double, Double)]) throws {
        for (i, r) in rallies.enumerated() {
            if r.1 < r.0 { throw Bad(message: "回合 \(i + 1) 的结束早于开始") }
            if i > 0, r.0 < rallies[i - 1].1 { throw Bad(message: "回合 \(i + 1) 和回合 \(i) 在时间上重叠") }
        }
    }

    /// With a points.json: its rallies that the program did not take for the shuttle being passed
    /// back, in the order (and so with the numbers) of the points table. Otherwise movement.json's.
    public static func source(movement: JSON?, points: JSON?) throws -> Source {
        func spans(_ doc: JSON?, _ keep: (JSON) -> Bool) -> [(Double, Double)] {
            (doc?["rallies"]?.array ?? []).compactMap { r in
                guard keep(r), let a = r["start_s"]?.double, let b = r["end_s"]?.double, !a.isNaN, !b.isNaN else { return nil }
                return (a, b)
            }
        }
        let hits = spans(points) { r in
            var base = r
            if let p = r["program"], p != .null { base = p }
            return base["dead_ball"]?.bool != true
        }
        if !hits.isEmpty {
            try check(hits)
            return Source(rallies: hits, postS: hitPostS, fromHits: true)
        }
        let moves = spans(movement) { _ in true }
        try check(moves)
        return Source(rallies: moves, postS: postS, fromHits: false)
    }

    /// cut.json, written next to the videos: which rallies they were cut from, so that a time in the
    /// recording can be found in them later (results made before this have none: see `source(cut:)`).
    public static func json(_ s: Source, durationS: Double?) -> JSON {
        .object([("schema", .string("badminton.cut/1")), ("source", .string(s.fromHits ? "points" : "movement")),
                 ("pre_s", .double(preS)), ("post_s", .double(s.postS)), ("merge_gap_s", .double(mergeGapS)), ("top", .int(top)),
                 ("duration_s", durationS.map { .double($0) } ?? .null),
                 ("rallies", .array(s.rallies.map { .array([.double($0.0), .double($0.1)]) }))])
    }

    public static func source(cut: JSON) -> (Source, Double?)? {
        guard cut["schema"]?.string == "badminton.cut/1", let rows = cut["rallies"]?.array, let post = cut["post_s"]?.double, !post.isNaN else { return nil }
        let rallies = rows.compactMap { r -> (Double, Double)? in
            guard let p = r.array, p.count == 2, let a = p[0].double, let b = p[1].double else { return nil }
            return (a, b)
        }
        guard rallies.count == rows.count, !rallies.isEmpty else { return nil }
        let d = cut["duration_s"]?.double
        return (Source(rallies: rallies, postS: post, fromHits: cut["source"]?.string == "points"), d.flatMap { $0.isNaN ? nil : $0 })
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
