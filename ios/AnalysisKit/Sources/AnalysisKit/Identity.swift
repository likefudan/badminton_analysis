// Port of src/badminton/identity.py: who is who over the whole video, by what the players wear
// (majority rules). The tracker follows people frame to frame by position, which swaps doubles
// partners and can pick up someone at the side of the court; this step fixes the ids afterwards,
// with the whole video in view. See the Python file for the reasoning behind each rule.
import Foundation

/// identity.relabel's report for one half.
public struct IdentityReport: Equatable {
    public var status: String  // "ok", "same_dress" or "no_clothes"
    public var separation: Double?
    public var players: [String]
    public var droppedFrames: Int? = nil
    public var unassignedFrames: Int? = nil
}

public enum Identity {
    static let partW = [1.0, 1.0, 0.5, 0.7]  // torso, thigh, shin, shoe
    public static let sameDress = 0.12
    public static let nobody = 0.45
    public static let closeM = 1.2
    public static let gapS = 0.5
    static let iters = 15
    static let minRun = 3
    static let B = Clothes.bins

    /// clothes_distance: weighted mean over the parts seen in both of the Bhattacharyya distance;
    /// NaN when no part is seen in both.
    public static func distance(_ a: [Double], _ b: [Double]) -> Double {
        var d = [Double](repeating: 0, count: 4), w = [Double](repeating: 0, count: 4)
        var prod = [Double](repeating: 0, count: B)
        for j in 0..<4 {
            var ok = true
            for k in 0..<B where !(a[j * B + k].isFinite && b[j * B + k].isFinite) { ok = false; break }
            var bc = 0.0
            if ok {
                for k in 0..<B { prod[k] = (max(a[j * B + k], 0) * max(b[j * B + k], 0)).squareRoot() }
                bc = Clothes.pairwiseSum(prod[...])
            }
            d[j] = min(1, max(0, 1 - bc)).squareRoot()
            w[j] = ok ? partW[j] : 0
        }
        var sw = -0.0, num = -0.0
        for j in 0..<4 { sw += w[j] }
        for j in 0..<4 { num += d[j] * w[j] }
        return sw > 0 ? num / sw : .nan
    }

    /// _mean: nanmean over the rows (parts never seen stay NaN).
    static func mean(_ rows: [[Double]]) -> [Double] {
        var sum = [Double](repeating: 0, count: Clothes.size), cnt = [Int](repeating: 0, count: Clothes.size)
        for r in rows { for k in 0..<Clothes.size where !r[k].isNaN { sum[k] += r[k]; cnt[k] += 1 } }
        return (0..<Clothes.size).map { cnt[$0] > 0 ? sum[$0] / Double(cnt[$0]) : .nan }
    }

    static func hist(_ clothes: [[[Float]]], _ i: Int, _ p: Int) -> [Double] { clothes[i][p].map(Double.init) }

    static func partSeen(_ h: [Double], _ j: Int) -> Bool { (j * B..<(j + 1) * B).allSatisfy { h[$0].isFinite } }

    /// side_samples: clothes of the people standing on one half, frames with two of them and with
    /// one (and everyone of frames with more). Torso and thighs must be seen.
    static func sideSamples(_ data: SkeletonData, _ clothes: [[[Float]]], side: Int) -> (pairs: [([Double], [Double])], singles: [[Double]]) {
        var pairs: [([Double], [Double])] = [], singles: [[Double]] = [], crowd: [[Double]] = []
        for i in 0..<data.count {
            var on: [[Double]] = []
            for p in 0..<data.slots where data.valid[i][p] && data.side[i][p] == side {
                let xy = data.courtXY[i][p]
                guard xy.x >= -0.3 && xy.x <= Court.width + 0.3 && xy.y >= -0.3 && xy.y <= Court.length + 0.3 else { continue }
                let h = hist(clothes, i, p)
                if partSeen(h, 0) && partSeen(h, 1) { on.append(h) }
            }
            if on.count == 2 { pairs.append((on[0], on[1])) } else if on.count == 1 { singles.append(on[0]) } else if on.count > 2 { crowd += on }
        }
        return (pairs, singles + crowd)
    }

    static func nan9(_ x: Double) -> Double { x.isNaN ? 9 : x }

    /// prototypes: the clothes of the k players of a half (constrained 2-means, see the module doc).
    static func prototypes(_ pairs: [([Double], [Double])], _ singles: [[Double]], k: Int) -> [[Double]]? {
        if k == 1 {
            let all = pairs.flatMap { [$0.0, $0.1] } + singles
            return all.isEmpty ? nil : [mean(all)]
        }
        if pairs.isEmpty { return nil }
        var best = -1, bestD = -Double.infinity
        for (n, p) in pairs.enumerated() {
            let dd = distance(p.0, p.1)
            if !dd.isNaN && dd > bestD { bestD = dd; best = n }
        }
        if best < 0 { return nil }
        var proto = [pairs[best].0, pairs[best].1]
        for _ in 0..<iters {
            var g0: [[Double]] = [], g1: [[Double]] = []
            for (u, v) in pairs {
                let keep = nan9(distance(u, proto[0]) + distance(v, proto[1]))
                let swap = nan9(distance(u, proto[1]) + distance(v, proto[0]))
                if swap < keep { g0.append(v); g1.append(u) } else { g0.append(u); g1.append(v) }
            }
            for s in singles {
                if nan9(distance(s, proto[0])) <= nan9(distance(s, proto[1])) { g0.append(s) } else { g1.append(s) }
            }
            let new = [g0.isEmpty ? proto[0] : mean(g0), g1.isEmpty ? proto[1] : mean(g1)]
            // np.allclose(nan_to_num(new), nan_to_num(proto), atol=1e-6)
            var close = true
            for q in 0..<2 {
                for k in 0..<Clothes.size {
                    let a = new[q][k].isNaN ? 0 : new[q][k], b = proto[q][k].isNaN ? 0 : proto[q][k]
                    if !(abs(a - b) <= 1e-6 + 1e-5 * abs(b)) { close = false; break }
                }
                if !close { break }
            }
            if close { break }
            proto = new
        }
        return proto
    }

    /// _pieces: frames of one track split at gaps > gapS, edit cuts, and where another person on
    /// the same half comes within closeM (the stretch of closeness is a piece of its own).
    static func pieces(_ det: [Int], side: Int, _ data: SkeletonData, _ cuts: [Bool]) -> [[Int]] {
        let seen = det.indices.filter { det[$0] >= 0 }
        if seen.isEmpty { return [] }
        let close = seen.map { i -> Bool in
            let me = data.courtXY[i][det[i]]
            return (0..<data.slots).contains { p in
                p != det[i] && data.valid[i][p] && data.side[i][p] == side && (data.courtXY[i][p] - me).norm < closeM
            }
        }
        let t = data.timeS
        var out: [[Int]] = [], cur = [seen[0]]
        for a in 1..<seen.count {
            let i = seen[a], j = seen[a - 1]
            if t[i] - t[j] > gapS || close[a] != close[a - 1] || cuts[(j + 1)...i].contains(true) {
                out.append(cur)
                cur = []
            }
            cur.append(i)
        }
        out.append(cur)
        return out
    }

    /// _frame_labels: nearest player per clothes observation, -1 nobody (> nobody), -2 not seen.
    static func frameLabels(_ hs: [[Double]], _ proto: [[Double]]) -> [Int] {
        hs.map { h in
            let d = proto.map { distance(h, $0) }
            guard d.contains(where: { !$0.isNaN }) else { return -2 }
            var lab = 0
            for j in 1..<d.count where nan9(d[j]) < nan9(d[lab]) { lab = j }
            let m = d.filter { !$0.isNaN }.min()!
            return m <= nobody ? lab : -1
        }
    }

    /// _split_by_clothes: a piece where the clothes change for good (minRun observations in a row)
    /// is two people: split it there.
    static func splitByClothes(_ frames: [Int], _ det: [Int], _ clothes: [[[Float]]], _ proto: [[Double]]) -> [[Int]] {
        let lab = frameLabels(frames.map { hist(clothes, $0, det[$0]) }, proto)
        let obs = lab.indices.filter { lab[$0] != -2 }
        if obs.count < 2 * minRun { return [frames] }
        var runs: [(Int, Int, Int)] = []  // label, first obs, last obs
        for o in obs {
            if let last = runs.last, last.0 == lab[o] { runs[runs.count - 1].2 = o } else { runs.append((lab[o], o, o)) }
        }
        let keep = runs.filter { r in lab[r.1...r.2].filter { $0 == r.0 }.count >= minRun }
        var merged: [(Int, Int, Int)] = []
        for r in keep {
            if let last = merged.last, last.0 == r.0 { merged[merged.count - 1].2 = r.2 } else { merged.append(r) }
        }
        if merged.count < 2 { return [frames] }
        let cuts = merged.dropFirst().map(\.1)
        return zip([0] + cuts, cuts + [frames.count]).compactMap { a, b in b > a ? Array(frames[a..<b]) : nil }
    }

    final class Piece {
        let track: Int, frames: [Int], det: [Int], d: [Double], n: Int, t0: Double, t1: Double
        var who: Int? = nil
        init(track: Int, frames: [Int], det: [Int], d: [Double], n: Int, t0: Double, t1: Double) {
            self.track = track; self.frames = frames; self.det = det; self.d = d; self.n = n; self.t0 = t0; self.t1 = t1
        }
        var anyD: Bool { d.contains { !$0.isNaN } }
        var margin: Double {
            let f = d.filter { !$0.isNaN }
            return f.count >= 2 ? f.max()! - f.min()! : 0
        }
    }

    static func piece(_ t: Track, _ f: [Int], _ clothes: [[[Float]]], _ proto: [[Double]], _ timeS: [Double]) -> Piece {
        let hs = f.map { hist(clothes, $0, t.detIndex[$0]) }.filter { partSeen($0, 0) || partSeen($0, 1) }
        let d = proto.map { p -> Double in
            let dj = hs.map { distance($0, p) }.filter { !$0.isNaN }
            return dj.isEmpty ? .nan : PyMath.median(dj)
        }
        return Piece(track: t.id, frames: f, det: f.map { t.detIndex[$0] }, d: d, n: hs.count, t0: timeS[f[0]], t1: timeS[f[f.count - 1]])
    }

    static func words(_ proto: [[Double]]) -> [String] {
        if proto.count == 2 { let (a, b) = Clothes.describeApart(proto[0], proto[1]); return [a, b] }
        return proto.map { Clothes.describe($0) }
    }

    /// assign: new detections per player ([side][n] -> (F) det or -1) and a report per half.
    static func assign(_ tracking: Tracking, _ data: SkeletonData, _ clothes: [[[Float]]], playersPerSide k: Int)
        -> (dets: [(side: Int, n: Int, det: [Int])], report: [IdentityReport]) {
        let timeS = data.timeS, F = timeS.count
        let cuts = tracking.cuts.count == F ? tracking.cuts : Array(repeating: false, count: F)
        var out: [(side: Int, n: Int, det: [Int])] = [], report: [IdentityReport] = []
        for side in [0, 1] {
            let mine = tracking.tracks.enumerated().filter { $0.element.side == side }
                .sorted { $0.element.id < $1.element.id || ($0.element.id == $1.element.id && $0.offset < $1.offset) }.map(\.element)
            let (pairs, singles) = sideSamples(data, clothes, side: side)
            let proto = prototypes(pairs, singles, k: k)
            let sep: Double? = proto != nil && k == 2 ? distance(proto![0], proto![1]) : nil
            var rep = IdentityReport(status: "ok", separation: sep.flatMap { $0.isFinite ? PyMath.round($0, 3) : nil }, players: [])
            guard let proto, !(sep.map { !($0 >= sameDress) } ?? false) else {
                rep.status = proto != nil ? "same_dress" : "no_clothes"
                for (n, t) in mine.enumerated() { out.append((side, n, t.detIndex)) }
                if let proto { rep.players = words(proto) }
                report.append(rep)
                continue
            }
            rep.players = words(proto)
            var pcs: [Piece] = []
            for t in mine {
                for frames in pieces(t.detIndex, side: side, data, cuts) {
                    for f in splitByClothes(frames, t.detIndex, clothes, proto) { pcs.append(piece(t, f, clothes, proto, timeS)) }
                }
            }
            var busy = Array(repeating: [(Double, Double)](), count: k)
            func free(_ j: Int, _ p: Piece) -> Bool { busy[j].allSatisfy { p.t1 < $0.0 || p.t0 > $0.1 } }
            let evidence = pcs.enumerated().filter { $0.element.anyD }.sorted { a, b in
                let x = a.element, y = b.element
                if x.margin != y.margin { return x.margin > y.margin }
                if x.n != y.n { return x.n > y.n }
                if x.t0 != y.t0 { return x.t0 < y.t0 }
                return a.offset < b.offset
            }.map(\.element)
            var dropped = 0
            for p in evidence {
                if p.d.filter({ !$0.isNaN }).min()! > nobody { dropped += p.frames.count; continue }
                let order = p.d.indices.sorted { nan9(p.d[$0]) < nan9(p.d[$1]) || (nan9(p.d[$0]) == nan9(p.d[$1]) && $0 < $1) }
                for j in order {
                    if !(p.d[j] <= nobody) { break }
                    if free(j, p) { busy[j].append((p.t0, p.t1)); p.who = j; break }
                }
            }
            let blind = pcs.enumerated().filter { !$0.element.anyD }
                .sorted { $0.element.t0 < $1.element.t0 || ($0.element.t0 == $1.element.t0 && $0.offset < $1.offset) }.map(\.element)
            for p in blind {
                let nb = pcs.filter { $0.track == p.track && $0.who != nil }
                if nb.isEmpty { continue }
                var near = nb[0], bestGap = Double.infinity
                for q in nb {
                    let gap = min(abs(q.t0 - p.t1), abs(p.t0 - q.t1))
                    if gap < bestGap { bestGap = gap; near = q }
                }
                if free(near.who!, p) { busy[near.who!].append((p.t0, p.t1)); p.who = near.who }
            }
            for j in 0..<k {
                var det = Array(repeating: -1, count: F)
                for p in pcs where p.who == j { for (f, q) in zip(p.frames, p.det) { det[f] = q } }
                out.append((side, j, det))
            }
            rep.droppedFrames = dropped
            rep.unassignedFrames = pcs.filter { $0.who == nil }.reduce(0) { $0 + $1.frames.count } - dropped
            report.append(rep)
        }
        return (out, report)
    }

    /// relabel: `tracking` with its players' ids fixed by clothes; `identity` holds the report and
    /// each track's `description` the words for its clothes.
    public static func relabel(_ tracking: Tracking, _ data: SkeletonData, clothes: [[[Float]]], calib: CourtCalibration?,
                               playersPerSide: Int) -> Tracking {
        let (dets, report) = assign(tracking, data, clothes, playersPerSide: playersPerSide)
        let F = data.timeS.count
        let cuts = tracking.cuts.count == F ? tracking.cuts : Array(repeating: false, count: F)
        var out = Tracking(timeS: tracking.timeS, frame: tracking.frame, cuts: tracking.cuts)
        for (side, n, det) in dets where det.contains(where: { $0 >= 0 }) {
            let live = PlayerTracker.Live(side: side, F: F)
            live.det = det
            var t = PlayerTracker.finish(live, data, calib, cuts)
            let rep = report[side]
            t.description = n < rep.players.count ? rep.players[n] : ""
            if rep.status != "ok" || t.description.isEmpty {
                let hs = det.indices.filter { det[$0] >= 0 }.map { hist(clothes, $0, det[$0]) }
                t.description = hs.isEmpty ? "" : Clothes.describe(mean(hs))
            }
            out.tracks.append(t)
        }
        out.tracks = PlayerTracker.sortedByPlace(out.tracks)
        for n in out.tracks.indices { out.tracks[n].id = n + 1 }
        out.identity = report
        return out
    }
}
