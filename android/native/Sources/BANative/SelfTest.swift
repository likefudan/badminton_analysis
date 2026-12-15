import AnalysisKit
import Foundation

/// The app's own check that the Swift analysis runs inside it: AnalysisKit's PeopleAnalysisTests
/// (testWrapperMatchesGolden) on the synthetic doubles match from its golden fixtures (synthetic.json,
/// written by scripts/export_golden.py). The detections go through PeopleAnalysis the way the frame
/// pass feeds it; the rallies of movement.json must equal the golden ones, and the bundled resources
/// (the pro reference, the coach texts) must load.
enum SelfTest {
    static func run(_ arg: JSON) throws -> JSON {
        guard let path = arg["fixture"]?.string else { throw BridgeError("selfTest needs {\"fixture\": path}") }
        let t0 = Date()
        let g = try JSON.parse(String(decoding: try Data(contentsOf: URL(fileURLWithPath: path)), as: UTF8.self))
        let cj = g["calibration"]!
        let pts = cj["image_points"]!.array!.map { ($0.array![0].string!, point($0.array![1])) }
        let size = ints(cj["frame_size"]!)
        var lens: Lens? = nil
        if let l = cj["lens"]?.array, l.count == 2 { lens = Lens(k1: l[0].double!, k2: l[1].double!) }
        let calib = try CourtCalibration(imagePoints: pts, frameSize: (size[0], size[1]), lens: lens)
        var opts = PeopleAnalysis.Options()
        opts.appearance = false
        let people = try PeopleAnalysis(calib: calib, fps: g["fps"]!.double!, frameSize: calib.frameSize, options: opts)
        guard let filter = people.boxFilter() else { throw BridgeError("no box filter") }
        let raw = g["raw"]!.array!
        for (i, r) in raw.enumerated() {
            let pose = PoseResult(bboxes: r["bboxes"]!.array!.map(box), keypoints: r["keypoints"]!.array!.map { $0.array!.map(point) },
                                  scores: r["scores"]!.array!.map { $0.array!.map { $0.double! } })
            let keep = filter(pose.bboxes)
            people.add(frameIndex: 2 * i, pose: pose.select(keep.indices.filter { keep[$0] }))
        }
        let res = people.finish(names: [1: "小王"])
        let files = PeopleAnalysis.files(res, stem: "IMG_1", video: "IMG_1.MOV", court: "IMG_1.court.json")
        let movement = try JSON.parse(String(decoding: files["IMG_1.movement.json"]!, as: UTF8.self))
        let got = movement["rallies"]!, want = g["movement"]!["rallies"]!
        let same = close(got, want, tol: 1e-9)
        let reference = Technique.bundledReference() != nil
        let ms = Date().timeIntervalSince(t0) * 1000
        return .object([
            ("ok", .bool(same && reference && res.playersPerSide == 2)),
            ("frames", .int(2 * raw.count)), ("rallies", .int(got.array?.count ?? 0)),
            ("rallies_match_golden", .bool(same)), ("bundled_reference", .bool(reference)),
            ("players_per_side", .int(res.playersPerSide)), ("player_1_name", movement["players"]?.array?.first?["name"] ?? .null),
            ("ms", .double((ms * 10).rounded() / 10)),
        ])
    }

    static func point(_ j: JSON) -> Point { let a = j.array!; return Point(a[0].double!, a[1].double!) }
    static func box(_ j: JSON) -> Box { let a = j.array!.map { $0.double! }; return Box(a[0], a[1], a[2], a[3]) }
    static func ints(_ j: JSON) -> [Int] { j.array!.map { $0.int ?? Int($0.double!) } }

    /// The same structure, numbers within tol * max(1, |b|).
    static func close(_ a: JSON, _ b: JSON, tol: Double) -> Bool {
        switch (a, b) {
        case let (.array(x), .array(y)): return x.count == y.count && zip(x, y).allSatisfy { close($0, $1, tol: tol) }
        case let (.object(x), .object(y)):
            return x.count == y.count && zip(x, y).allSatisfy { $0.0 == $1.0 && close($0.1, $1.1, tol: tol) }
        default:
            if let u = a.double, let v = b.double { return u == v || (u.isNaN && v.isNaN) || abs(u - v) <= tol * max(1, abs(v)) }
            return a == b
        }
    }
}
