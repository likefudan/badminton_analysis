// Stroke type of every hit (strokes.py). The app runs BST (Core ML) on the clips built here
// and hands back its probabilities; the rest (which of the hitter's classes, serves by rule,
// 直线 / 对角, 平高 / 高远, the optional physics model) is here.
import Foundation

public enum Strokes {
    public static let shuttlesetTypes = ["放小球", "擋小球", "殺球", "點扣", "挑球", "防守回挑",
                                         "長球", "平球", "後場抽平球", "切球", "過渡切球", "推球",
                                         "撲球", "防守回抽", "勾球", "發短球", "發長球"]
    public static let nTypes = 17
    public static let nClassesFull = 2 * nTypes + 1
    public static let unknown = 2 * nTypes
    public static let names: [String: (String, String, String)] = [
        "放小球": ("放网", "放网", "net shot"), "擋小球": ("挡网", "抽挡", "net block"),
        "殺球": ("杀球", "杀球", "smash"), "點扣": ("点杀", "杀球", "wrist smash"),
        "挑球": ("挑球", "挑球", "lift"), "防守回挑": ("防守挑球", "挑球", "defensive lift"),
        "長球": ("高远球", "高远/平高", "clear"), "平球": ("平抽", "抽挡", "drive"),
        "後場抽平球": ("后场抽平", "抽挡", "rear-court drive"), "切球": ("吊球", "吊球", "drop"),
        "過渡切球": ("过渡吊球", "吊球", "passive drop"), "推球": ("推球", "推扑", "push"),
        "撲球": ("扑球", "推扑", "net kill"), "防守回抽": ("防守抽球", "抽挡", "defensive drive"),
        "勾球": ("勾对角", "勾对角", "cross-court net shot"), "發短球": ("发短球", "发球", "short serve"),
        "發長球": ("发长球", "发球", "long serve"),
    ]
    public static let unknownName = ("未知", "未知", "unknown")
    public static let flatClear = ("平高球", "高远/平高", "flat clear")
    public static let crossM = 2.0, straightM = 1.2, flatClearMPS = 8.0, nextHitMaxS = 2.5
    public static let outsideKeep = 0.15
    public static let gapFill = 3
    public static let reviewProb = 0.5, reviewOK = 0.6
    public static let serveMaxM = 5.3, shortServeReplyM = 4.2
    public static let serves = [15, 16]
    public static let physicsFeatures = ["from_net_m", "reply_from_net_m", "flight_s", "overhead", "across_m"]
    public static let physicsClasses = ["net shot", "push", "lift", "drive", "smash", "drop", "clear"]
    public static let overheadBH = 1.05
    public static let wPhysics = 1.0
    /// DShuttleNet class of each ShuttleSet type (stroke_model.SHUTTLESET_TO_CLASS), by name.
    static let shuttlesetClass: [String: String] = [
        "發短球": "short serve", "發長球": "long serve", "放小球": "net shot", "擋小球": "net shot", "勾球": "net shot",
        "推球": "push", "撲球": "push", "挑球": "lift", "防守回挑": "lift", "平球": "drive", "後場抽平球": "drive",
        "防守回抽": "drive", "殺球": "smash", "點扣": "smash", "切球": "drop", "過渡切球": "drop", "長球": "clear",
    ]
    static let physicsName: [String: String] = ["net shot": "放网", "push": "推球", "lift": "挑球", "drive": "平抽",
                                                "smash": "杀球", "drop": "吊球", "clear": "高远球"]

    public static func typeNames(_ cls: Int) -> (String, String, String) {
        cls == unknown ? unknownName : names[shuttlesetTypes[cls % nTypes]]!
    }

    /// (n, 35) -> (n, 18): the hitter's 17 types then unknown, renormalised.
    public static func hitterProbs(_ probs: [[Double]], sides: [String?]) -> [[Double]] {
        zip(probs, sides).map { p, s in
            var out = (0..<nTypes).map { j -> Double in
                let far = p[j], near = p[nTypes + j]
                return s == "far" ? far : (s == "near" ? near : max(far, near))
            }
            out.append(p[unknown])
            let sum = out.reduce(0, +)
            return out.map { $0 / sum }
        }
    }

    // MARK: BST clips

    public static let seqLen = 30, nJoints = 17
    static let bonePairs = [(0, 1), (0, 2), (1, 2), (1, 3), (2, 4), (3, 5), (4, 6), (5, 7), (7, 9), (6, 8), (8, 10),
                            (5, 6), (5, 11), (6, 12), (11, 12), (11, 13), (13, 15), (12, 14), (14, 16)]

    /// One hit's input for BST: pose (30, 2, 72), shuttle (30, 2), pos (30, 2, 2), flattened row-major.
    public struct Clip {
        public var pose: [Float], shuttle: [Float], pos: [Float]
        public var length: Int
        public var okShare: Double
    }

    public static func sampleFrames(_ hit: Int, fps: Double, frames n: Int) -> [Int] {
        let step = fps / 30
        return (0..<seqLen).map { Int((Double(hit) + Double($0 - seqLen / 2) * step).rounded(.toNearestOrEven)) }.filter { $0 >= 0 && $0 < n }
    }

    static func normalizeJoints(_ kp: [Point], _ b: Box) -> [Point] {
        let tl = Point(b[0], b[1]), br = Point(b[2], b[3])
        let diag = (br - tl).norm
        let half = (br - tl) / 2 / diag
        return kp.map { p in
            Point(p.x != 0 ? (p.x - tl.x) / diag : 0, p.y != 0 ? (p.y - tl.y) / diag : 0) - half
        }
    }

    static func courtPosition(_ ankles: [Point], _ calib: CourtCalibration) -> Point {
        let a = calib.toCourt(ankles[0]), b = calib.toCourt(ankles[1])
        let m = (a + b) / 2
        return Point(m.x / Court.width, 1.0 - m.y / Court.length)
    }

    static func bridge(_ a: inout [[Double]], _ haveIn: [Bool], maxGap: Int) -> [Bool] {
        var have = haveIn
        let idx = haveIn.indices.filter { haveIn[$0] }
        for (lo, hi) in zip(idx, idx.dropFirst()) where hi - lo > 1 && hi - lo <= maxGap + 1 {
            for k in lo + 1..<hi {
                let w = Double(k - lo) / Double(hi - lo)
                a[k] = zip(a[lo], a[hi]).map { (1 - w) * $0 + w * $1 }
                have[k] = true
            }
        }
        return have
    }

    /// build_clip: dets = per player (far first, then near) the detection in each sample's skeleton row.
    public static func buildClip(_ data: SkeletonData, rows: [Int], dets: [[Int]], frames: [Int], shuttle: [Point],
                                 calib: CourtCalibration) -> Clip {
        let w = Double(data.frameSize.0), h = Double(data.frameSize.1)
        let n = frames.count
        var joints = [[[Point]]](repeating: [[Point]](repeating: [Point](repeating: Point(0, 0), count: nJoints), count: 2), count: n)
        var pos = [[Point]](repeating: [Point(0, 0), Point(0, 0)], count: n)
        var have = [[Bool]](repeating: [false, false], count: n)
        for (m, det) in dets.enumerated() {
            for t in 0..<n {
                let r = rows[t], d = det[t]
                if r < 0 || d < 0 { continue }
                let kp = data.keypoints[r][d]
                joints[t][m] = normalizeJoints(kp, data.bbox[r][d])
                pos[t][m] = courtPosition([kp[15], kp[16]], calib)
                have[t][m] = true
            }
            let margin = max(outsideKeep, 0.01)
            var flat: [[Double]] = []
            var hv: [Bool] = []
            for t in 0..<n {
                let p = pos[t][m]
                let inside = p.x > -margin && p.y > -margin && p.x < 1 + margin && p.y < 1 + margin
                hv.append(have[t][m] && inside)
                let pc = Point(min(max(p.x, 0), 1), min(max(p.y, 0), 1))
                flat.append(joints[t][m].flatMap { [$0.x, $0.y] } + [pc.x, pc.y])
            }
            hv = bridge(&flat, hv, maxGap: gapFill)
            for t in 0..<n {
                have[t][m] = hv[t]
                joints[t][m] = (0..<nJoints).map { Point(flat[t][2 * $0], flat[t][2 * $0 + 1]) }
                pos[t][m] = Point(flat[t][2 * nJoints], flat[t][2 * nJoints + 1])
            }
        }
        let ok = have.map { $0[0] && $0[1] }
        var sh = frames.map { f -> Point in let p = shuttle[f]; return Point(p.x.isFinite ? p.x / w : 0, p.y.isFinite ? p.y / h : 0) }
        for t in 0..<n where !ok[t] {
            joints[t] = [[Point]](repeating: [Point](repeating: Point(0, 0), count: nJoints), count: 2)
            pos[t] = [Point(0, 0), Point(0, 0)]; sh[t] = Point(0, 0)
        }
        // make_seq_len_same: n <= 30 here, zero-padded; then the bones
        var pose = [Float](repeating: 0, count: seqLen * 2 * 72)
        var posF = [Float](repeating: 0, count: seqLen * 4), shF = [Float](repeating: 0, count: seqLen * 2)
        for t in 0..<min(n, seqLen) {
            for m in 0..<2 {
                let j = joints[t][m]
                var v: [Double] = j.flatMap { [$0.x, $0.y] }
                for (s, e) in bonePairs {
                    let a = j[s], b = j[e]
                    v += [a.x != 0 && b.x != 0 ? b.x - a.x : 0, a.y != 0 && b.y != 0 ? b.y - a.y : 0]
                }
                for k in 0..<72 { pose[(t * 2 + m) * 72 + k] = Float(v[k]) }
                posF[(t * 2 + m) * 2] = Float(pos[t][m].x); posF[(t * 2 + m) * 2 + 1] = Float(pos[t][m].y)
            }
            shF[t * 2] = Float(sh[t].x); shF[t * 2 + 1] = Float(sh[t].y)
        }
        return Clip(pose: pose, shuttle: shF, pos: posF, length: n,
                    okShare: n > 0 ? Double(ok.filter { $0 }.count) / Double(n) : 0)
    }

    // MARK: per hit

    /// A hit as the stroke step sees it.
    public struct HitIn {
        public var frame: Int, playerID: Int?, side: String?
        var row = -1
        public init(frame: Int, playerID: Int?, side: String?) { self.frame = frame; self.playerID = playerID; self.side = side }
    }

    static func nextInRally(_ hits: [HitIn], _ i: Int, fps: Double) -> HitIn? {
        if i + 1 >= hits.count { return nil }
        let a = hits[i], b = hits[i + 1]
        if Double(b.frame - a.frame) > nextHitMaxS * fps { return nil }
        if let sa = a.side, let sb = b.side, sa == sb { return nil }
        return b
    }

    static func sideName(_ s: Int) -> String { s == 0 ? "near" : "far" }

    static func pickOpponent(_ hits: [HitIn], _ i: Int, fps: Double, tracks: [Track], sideOf: [Int: String]) -> Int? {
        let h = hits[i]
        if let nxt = nextInRally(hits, i, fps: fps), let pid = nxt.playerID, sideOf[pid] != h.side { return pid }
        let others = tracks.filter { sideName($0.side) != h.side }
        guard !others.isEmpty else { return nil }
        func seen(_ t: Track) -> Int { let a = max(0, h.row - 15), b = min(t.seen.count, h.row + 15); return a < b ? t.seen[a..<b].filter { $0 }.count : 0 }
        var best = others[0]
        for t in others.dropFirst() where seen(t) > seen(best) { best = t }
        return best.id
    }

    static func position(_ t: Track, _ row: Int) -> Point? {
        guard row >= 0 && row < t.xy.count else { return nil }
        let p = t.xy[row]
        return p.isFinite ? p : nil
    }

    static func rallyStart(_ hits: [HitIn], _ i: Int, fps: Double) -> Bool {
        i == 0 || Double(hits[i].frame - hits[i - 1].frame) > Hits.rallyGapS * fps
    }

    static func fromNet(_ t: Track, _ row: Int) -> Double? { position(t, row).map { abs($0.y - Court.netY) } }

    /// 0 (发短球) / 1 (发长球) for a serve from the front, -1 when the hitter was not placed, nil when not a serve.
    static func serveRule(_ hits: [HitIn], _ i: Int, fps: Double, byID: [Int: Track]) -> Int? {
        let h = hits[i]
        if !rallyStart(hits, i, fps: fps) { return nil }
        guard let pid = h.playerID, let t = byID[pid], let d = fromNet(t, h.row) else { return -1 }
        if d > serveMaxM { return nil }
        var r: Double? = nil
        if let nxt = nextInRally(hits, i, fps: fps), let np = nxt.playerID, let nt = byID[np] { r = fromNet(nt, nxt.row) }
        return r != nil && r! > shortServeReplyM ? 1 : 0
    }

    static func physicsFeatureRow(_ hits: [HitIn], _ i: Int, fps: Double, byID: [Int: Track], upright: [Int: [Double]],
                                  data: SkeletonData, shuttle: [Point]) -> [Double] {
        let h = hits[i]
        var out = [Double](repeating: .nan, count: physicsFeatures.count)
        guard let pid = h.playerID, let t = byID[pid], h.row >= 0 else { return out }
        let row = h.row
        let a = position(t, row)
        if let a = a { out[0] = abs(a.y - Court.netY) }
        let d = t.detIndex[row], f = h.frame
        let seen = shuttle[max(0, f - 3)..<min(shuttle.count, f + 1)].filter { $0.x.isFinite }
        let body = upright[t.id]?[row] ?? .nan
        if d >= 0, let last = seen.last, body > 0 { out[3] = (data.bbox[row][d][3] - last.y) / body >= overheadBH ? 1 : 0 }
        if let nxt = nextInRally(hits, i, fps: fps), nxt.side != h.side, let np = nxt.playerID, let nt = byID[np], nxt.row >= 0,
           let b = position(nt, nxt.row) {
            out[1] = abs(b.y - Court.netY); out[2] = Double(nxt.frame - f) / fps
            if let a = a { out[4] = abs(b.x - a.x) }
        }
        return out
    }

    static func attributes(_ hits: [HitIn], _ i: Int, fps: Double, byID: [Int: Track], typeName: String) -> [(String, JSON)] {
        if typeName == "发短球" || typeName == "发长球" { return [] }
        let h = hits[i]
        guard let nxt = nextInRally(hits, i, fps: fps), let hp = h.playerID, let ht = byID[hp], let np = nxt.playerID,
              let nt = byID[np], let a = position(ht, h.row), let b = position(nt, nxt.row) else { return [] }
        let across = abs(b.x - a.x)
        let direction = across >= crossM ? "对角" : (across <= straightM ? "直线" : "")
        var out: [(String, JSON)] = [("direction", .object([("value", direction.isEmpty ? .null : .string(direction)),
                                                            ("across_m", .r2(across)), ("source", .string(Provenance.derived))]))]
        if typeName == "高远球" {
            let t = Double(nxt.frame - h.frame) / fps
            let speed = t > 0 ? (b - a).norm / t : .nan
            out.append(("length", .object([("value", .string(speed >= flatClearMPS ? "平高" : "高远")),
                                           ("ground_speed_mps", .r1(speed)), ("flight_s", .r2(t)),
                                           ("source", .string(Provenance.derived))])))
        }
        return out
    }

    /// The stroke step before the model: hits sorted, each with its skeleton row, and one BST clip each.
    public struct Prepared {
        public var hits: [HitIn]
        public var clips: [Clip]
        public var opponents: [Int?]
        var byID: [Int: Track]
        var shuttle: [Point]
    }

    public static func prepare(_ data: SkeletonData, _ tracking: Tracking, hits hitsIn: [HitIn], shuttle shuttleIn: [Point],
                               calib: CourtCalibration, fps: Double) -> Prepared {
        let frames = data.frame
        let nFrames = frames[frames.count - 1] + 1
        var rowOf = [Int](repeating: -1, count: nFrames)
        for (i, f) in frames.enumerated() { rowOf[f] = i }
        if frames.count > 1 && PyMath.median(zip(frames.dropFirst(), frames).map { Double($0 - $1) }) > 1 {
            var first = 0
            for x in 0..<nFrames {
                while first < frames.count && frames[first] < x { first += 1 }
                let near = min(max(first, 1), frames.count - 1)
                let left = frames[near - 1]
                let pick = x - left <= frames[near] - x ? near - 1 : near
                rowOf[x] = abs(frames[pick] - x) <= 1 ? pick : -1
            }
        }
        var byID: [Int: Track] = [:], sideOf: [Int: String] = [:]
        for t in tracking.tracks { byID[t.id] = t; sideOf[t.id] = sideName(t.side) }
        var hits = hitsIn.sorted { $0.frame < $1.frame }
        for i in hits.indices {
            hits[i].row = rowOf[min(hits[i].frame, nFrames - 1)]
            if hits[i].side == nil, let pid = hits[i].playerID, let s = sideOf[pid] { hits[i].side = s }
        }
        var shuttle = shuttleIn
        if shuttle.count < nFrames { shuttle += [Point](repeating: .nan, count: nFrames - shuttle.count) }
        var clips: [Clip] = [], opps: [Int?] = []
        for i in hits.indices {
            let h = hits[i]
            let opp = pickOpponent(hits, i, fps: fps, tracks: tracking.tracks, sideOf: sideOf)
            let fr = sampleFrames(h.frame, fps: fps, frames: nFrames)
            let rows = fr.map { rowOf[$0] }
            var pair: [String: [Int]] = [:]
            for tid in [h.playerID, opp] {
                if let tid = tid, let t = byID[tid] { pair[sideName(t.side)] = rows.map { $0 >= 0 ? t.detIndex[$0] : -1 } }
            }
            let none = [Int](repeating: -1, count: fr.count)
            clips.append(buildClip(data, rows: rows, dets: [pair["far"] ?? none, pair["near"] ?? none], frames: fr,
                                   shuttle: shuttle, calib: calib))
            opps.append(opp)
        }
        return Prepared(hits: hits, clips: clips, opponents: opps, byID: byID, shuttle: shuttle)
    }

    /// classify_hits after the model: `probs` (n, 35) are BST's softmax for the prepared clips
    /// (the mean over the models). `physics`: the optional physics model.
    public static func classify(_ p: Prepared, probs: [[Double]], data: SkeletonData, fps: Double,
                                physics: TreeModel? = nil, wPhys: Double = wPhysics) -> [JSON] {
        let hits = p.hits
        let mine = hitterProbs(probs, sides: hits.map(\.side))
        var phys = [[Double]](repeating: [Double](repeating: .nan, count: physicsClasses.count), count: hits.count)
        if let physics = physics, !hits.isEmpty, wPhys > 0 {
            var upright: [Int: [Double]] = [:]
            for t in p.byID.values {
                var bh = [Double](repeating: .nan, count: t.detIndex.count)
                for r in t.detIndex.indices where t.detIndex[r] >= 0 { let b = data.bbox[r][t.detIndex[r]]; bh[r] = b[3] - b[1] }
                upright[t.id] = Hits.uprightHeight(bh)
            }
            phys = physics.proba(hits.indices.map { physicsFeatureRow(hits, $0, fps: fps, byID: p.byID, upright: upright, data: data, shuttle: p.shuttle) })
        }
        let physOfType = shuttlesetTypes.map { physicsClasses.firstIndex(of: shuttlesetClass[$0]!) ?? -1 }

        func withPhysics(_ pr: [Double], _ i: Int, _ which: [Int]) -> [Double] {
            if !phys[i].allSatisfy({ $0.isFinite }) { return pr }
            var q = Array(pr[0..<which.count])
            let allowed = which.indices.map { which[$0] >= 0 || q[$0] > 0 }
            let nAllowed = allowed.filter { $0 }.count
            if pr.count > which.count && nAllowed > 0 {
                let extra = pr[which.count...].reduce(0, +) / Double(nAllowed)
                for j in q.indices where allowed[j] { q[j] += extra }
            }
            for j in q.indices { q[j] *= pow(which[j] >= 0 ? phys[i][which[j]] : 1 / Double(physicsClasses.count), wPhys) }
            let s = q.reduce(0, +)
            if !(s > 0) { return pr }
            return q.map { $0 / s } + [Double](repeating: 0, count: pr.count - which.count)
        }

        var out: [JSON] = []
        for i in hits.indices {
            let h = hits[i], c = p.clips[i], opp = p.opponents[i]
            var serve = serveRule(hits, i, fps: fps, byID: p.byID)
            let noServe = serve == nil
            if serve == -1 { serve = nil }
            var unknownAhead = false
            var k: Int, prob: Double, alts: [JSON]
            if let sv = serve {
                k = serves[sv]; prob = 1.0
                alts = [.object([("type", .string(typeNames(serves[1 - sv]).0)), ("prob", .double(0.0))])]
            } else {
                var pr = mine[i]
                if noServe {
                    for s in serves { pr[s] = 0 }
                    let sum = max(pr.reduce(0, +), 1e-9)
                    pr = pr.map { $0 / sum }
                }
                pr = withPhysics(pr, i, physOfType)
                let order = pr.indices.sorted { pr[$0] != pr[$1] ? pr[$0] > pr[$1] : $0 < $1 }.filter { $0 != nTypes }
                k = order[0]; prob = pr[k]
                alts = order.dropFirst().prefix(2).map { .object([("type", .string(typeNames($0).0)), ("prob", .double(PyMath.round(pr[$0], 3)))]) }
                unknownAhead = pr[nTypes] > prob
            }
            let cls = k == nTypes ? unknown : k + (h.side == "far" ? 0 : nTypes)
            var (name, group, en) = typeNames(cls)
            let attrs = attributes(hits, i, fps: fps, byID: p.byID, typeName: name)
            if attrs.first(where: { $0.0 == "length" })?.1["value"]?.string == "平高" { (name, group, en) = flatClear }
            let physOK = phys[i].allSatisfy { $0.isFinite }
            var physJSON: JSON = .null
            if serve == nil && physOK {
                let m = phys[i].indices.max { phys[i][$0] < phys[i][$1] || (phys[i][$0] == phys[i][$1] && $0 > $1) }!
                physJSON = .object([("kind", .string(physicsName[physicsClasses[m]]!)), ("prob", .double(PyMath.round(phys[i][m], 3)))])
            }
            out.append(.object([
                ("frame", .int(h.frame)), ("time_s", .double(PyMath.round(Double(h.frame) / fps, 3))),
                ("player_id", h.playerID.map { .int($0) } ?? .null), ("side", h.side.map { .string($0) } ?? .null),
                ("opponent_id", opp.map { .int($0) } ?? .null),
                ("type", .string(name)), ("group", .string(group)), ("type_en", .string(en)),
                ("shuttleset_type", k == nTypes ? .null : .string(shuttlesetTypes[k])),
                ("prob", .double(PyMath.round(prob, 3))), ("alternatives", .array(alts)), ("attributes", .object(attrs)),
                ("ok_share", .r2(c.okShare)),
                ("model", .string(serve != nil ? "rule" : "bst" + (physOK ? "+physics" : ""))),
                ("physics", physJSON),
                ("needs_review", .bool(serve == nil && (prob < reviewProb || unknownAhead || c.okShare < reviewOK))),
            ]))
        }
        return out
    }

    /// strokes_json
    public static func json(_ results: [JSON], fps: Double, video: String = "", names: [Int: String] = [:], weights: [String] = []) -> JSON {
        let rows: [JSON] = results.map { r in
            guard case var .object(o) = r else { return r }
            let pid = r["player_id"]?.int
            o.append(("player_name", .string(pid.flatMap { names[$0] } ?? "")))
            return .object(o)
        }
        return .object([("schema", .string("badminton.strokes/1")), ("video", .string(video)), ("fps", .double(fps)),
                        ("inputs", .object([])), ("weights", .array(weights.map { .string($0) })),
                        ("rules", .object([("cross_m", .double(crossM)), ("straight_m", .double(straightM)), ("flat_clear_mps", .double(flatClearMPS))])),
                        ("not_covered", .array(["劈杀", "劈吊", "收吊", "搓球"].map { .string($0) })), ("strokes", .array(rows))])
    }
}
